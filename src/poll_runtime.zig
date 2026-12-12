//! zlstack SDK 客户端的 poller 注册表与事件多路复用运行时。
//!
//! 从 client.zig 原样迁出。所有可变 poller 状态在此处作为单一实例集中维护；
//! client.zig 重新导出公开入口。

const std = @import("std");
const zabi = @import("zlstack_abi");
const types = @import("types.zig");
const zlcore = @import("zlcore");
const client = @import("client.zig");
const spinlock = @import("spinlock.zig");
const sdk_clock = @import("clock.zig");
const EngineLifecycle = @import("engine_lifecycle.zig").EngineLifecycle;

const sock = zlcore.impl.socket;
const linux = std.os.linux;
const acquireSpinLock = spinlock.acquireSpinLock;
const monoNowNs = sdk_clock.monoNowNs;
const remainingPollTime = sdk_clock.remainingPollTime;

const SocketPollOps = struct {
    worker_id: u16 = 0,

    pub fn reap(self: *const @This()) ?@TypeOf(sock.reapOn(0).?) {
        return sock.reapOn(self.worker_id);
    }

    pub fn acceptBatch(_: *const @This(), listener_id: u64, max_count: usize, out: []u64) !usize {
        if (sock.shm.default_context.control_shm != null) {
            return sock.ipc_client.acceptBatchLocal(listener_id, max_count, out);
        }
        return sock.acceptBatch(listener_id, max_count, out);
    }

    pub fn peekPendingAcceptListenerId(_: *const @This()) ?u64 {
        return sock.peekPendingAcceptListenerId();
    }

    pub fn accept(_: *const @This(), listener_id: u64) !u64 {
        if (sock.shm.default_context.control_shm != null) return error.WouldBlock;
        return sock.accept(listener_id);
    }
};

pub fn createWakeFd() !i32 {
    const rc = linux.eventfd(0, linux.EFD.NONBLOCK | linux.EFD.CLOEXEC);
    return switch (linux.errno(rc)) {
        .SUCCESS => @intCast(rc),
        .NOMEM, .MFILE, .NFILE => error.OutOfMemory,
        else => error.BackendUnavailable,
    };
}

pub fn signalWakeFd(fd: i32) void {
    if (fd < 0) return;
    const value: u64 = 1;
    const bytes = std.mem.asBytes(&value);
    while (linux.errno(linux.write(fd, bytes.ptr, bytes.len)) == .INTR) {}
}

/// 进程内租约跟踪表（P0 数据面收口）：SDK 借出的每个零拷贝槽位在本
/// 进程登记归属；归还/提交时校验，拒绝双归还、伪造 lease_id、跨连接
/// 冒用。注：仅覆盖 slice 借用 API（recv_zerocopy/alloc_tx_buf 产出的
/// lease）；daemon RX 事件 handle 走遗留 zstack_buf_release 路径，由

// ============================================================================
// Poller 实体：真实注册的 handle 登记表（采集语义仍为全分片收割，
// 登记表用于句柄生命周期管理与非法指针检测）
// ============================================================================

const PollerEntry = struct {
    handle: u64,
    events: u32,
    user_data: ?*anyopaque,
};

/// 全局 poller 注册表——engine_destroy 时自动清理未销毁的 poller，（P0-2）
/// 防止调用方忘记 zstack_poller_destroy 导致内存泄漏。
const MAX_POLLERS = 64;
var g_pollers: [MAX_POLLERS]?*PollerObj = [_]?*PollerObj{null} ** MAX_POLLERS;
var g_pollers_lock: std.atomic.Mutex = .unlocked;

var next_poller_token: usize = 1;

pub fn registerPoller(p: *PollerObj) ?*anyopaque {
    client.g_engine.lockState();
    defer client.g_engine.lock.unlock();
    if (client.g_engine.tearing_down) return null;
    acquireSpinLock(&g_pollers_lock);
    defer g_pollers_lock.unlock();
    for (&g_pollers) |*slot| {
        if (slot.* == null) {
            p.token = next_poller_token;
            next_poller_token +%= 1;
            if (next_poller_token == 0) next_poller_token = 1;
            slot.* = p;
            return @ptrFromInt(p.token);
        }
    }
    return null;
}

pub fn detachPoller(slot: *?*PollerObj) void {
    const p = slot.* orelse return;
    slot.* = null;
    p.cancelled.store(true, .release);
    signalWakeFd(p.wake_fd);
    p.release();
}

pub fn destroyAllPollers() void {
    acquireSpinLock(&g_pollers_lock);
    defer g_pollers_lock.unlock();
    for (&g_pollers) |*slot| detachPoller(slot);
}

const PollerObj = struct {
    token: usize = 0,
    wake_fd: i32,
    refs: std.atomic.Value(u32) = .init(1),
    cancelled: std.atomic.Value(bool) = .init(false),
    next_source: std.atomic.Value(usize) = .init(0),
    next_udp: usize = 0,
    lock: std.atomic.Mutex = .unlocked,
    entries: std.ArrayListUnmanaged(PollerEntry) = .empty,

    pub fn lockState(self: *PollerObj) void {
        acquireSpinLock(&self.lock);
    }

    pub fn release(self: *PollerObj) void {
        if (self.refs.fetchSub(1, .acq_rel) != 1) return;
        self.entries.deinit(std.heap.c_allocator);
        _ = linux.close(self.wake_fd);
        std.heap.c_allocator.destroy(self);
    }

    pub fn upsert(self: *PollerObj, handle: u64, events: u32, user_data: ?*anyopaque, allow_insert: bool) types.zlstack_error_t {
        self.lockState();
        defer self.lock.unlock();
        for (self.entries.items) |*e| {
            if (e.handle == handle) {
                e.events = events;
                e.user_data = user_data;
                return @intFromEnum(zabi.Error.SUCCESS);
            }
        }
        if (!allow_insert) return @intFromEnum(zabi.Error.BAD_FD);
        self.entries.append(std.heap.c_allocator, .{
            .handle = handle,
            .events = events,
            .user_data = user_data,
        }) catch return @intFromEnum(zabi.Error.NO_MEMORY);
        return @intFromEnum(zabi.Error.SUCCESS);
    }

    pub fn remove(self: *PollerObj, handle: u64) bool {
        self.lockState();
        defer self.lock.unlock();
        for (self.entries.items, 0..) |e, i| {
            if (e.handle == handle) {
                _ = self.entries.orderedRemove(i);
                return true;
            }
        }
        return false;
    }
};

pub fn retainPoller(poller: ?*anyopaque) ?*PollerObj {
    const token = @intFromPtr(poller orelse return null);
    acquireSpinLock(&g_pollers_lock);
    defer g_pollers_lock.unlock();
    for (g_pollers) |slot| {
        const p = slot orelse continue;
        if (p.token == token) {
            _ = p.refs.fetchAdd(1, .monotonic);
            return p;
        }
    }
    return null;
}

var g_accept_poll_ordinal = std.atomic.Value(u64).init(0);

pub fn socketEventType(typ: anytype) u32 {
    // 与 <zstack_abi.h> ZLSTACK_EVENT_* 契约对齐：RESET=8 独立于 ERROR=5
    return switch (typ) {
        .accept_ready => 1,
        .recv_ready => 2,
        .send_ready => 3,
        .closed => 4,
        .err => 5,
        .reset => 8,
        .connected => 6,
        .udp_recv_ready => 7,
    };
}

/// 消费与导出 poll API 相同的排队事件。保持队列来源可注入，
/// 使测试无需依赖活跃 daemon 即可验证重新通知与多监听器公平性。
pub fn pollQueuedEvents(out_events: []types.zlstack_event_t, ops: anytype) usize {
    var count: usize = 0;
    while (count < out_events.len) {
        const ev = ops.reap() orelse break;
        if (ev.typ == .accept_ready) {
            if (ev.listener_id) |listener_id| {
                const accepted = acceptReadyIntoEvents(out_events[count..], listener_id, ops) catch |err| blk: {
                    if (err == error.ListenerMismatch) continue;
                    break :blk null;
                };
                if (accepted) |n| {
                    count += n;
                    if (n > 0) continue;
                }
            }
        }

        const conn_id = if (ev.conn_id) |id| id else (if (ev.listener_id) |id| id else 0);
        out_events[count] = .{
            .event_type = @enumFromInt(socketEventType(ev.typ)),
            .listener_id_lo32 = 0,
            .conn_id = conn_id,
            .data_len = @intCast(ev.data_len),
            .data = if (ev.data) |data| (if (data.len > 0) &data[0] else null) else null,
            .reserved = [_]u32{0} ** 8,
        };
        count += 1;
    }
    return count;
}

/// accept_ready 事件补充 listener 路由信息：SDK 事件仅携带 conn_id，
/// 多 listener 场景下消费者（如 tokio reactor）需要知道连接属于哪个
/// listener。正式契约（zlstack_abi.Event.listener_id_lo32）：交付新连接的
/// accept_ready 事件携带 listener_id 低 32 位，空通知与其余事件保持 0；
/// 布局 64 字节不变。
pub fn acceptReadyIntoEvents(out_events: []types.zlstack_event_t, listener_id: u64, ops: anytype) !?usize {
    if (out_events.len == 0) return 0;

    const listener_tag: u32 = @truncate(listener_id);
    var batch_buf: [32]u64 = undefined;
    const requested = @min(out_events.len, batch_buf.len);
    const accepted = ops.acceptBatch(listener_id, requested, batch_buf[0..requested]) catch |err| blk: {
        // 合并通知可能落后于 SHM FIFO 队头。此时应保留由该队头排队/路由的
        // 事件，而不是退化到可能越过环形队列条目的单监听器 UDS accept。
        if (err == error.ListenerMismatch) return error.ListenerMismatch;
        break :blk 0;
    };
    const delivered = @min(accepted, requested);
    if (delivered > 0) {
        for (batch_buf[0..delivered], 0..) |conn_id, i| {
            out_events[i] = .{
                .event_type = @enumFromInt(1), // ZLSTACK_EVENT_ACCEPT_READY
                .listener_id_lo32 = listener_tag, // listener_id 低 32 位
                .conn_id = conn_id,
                .data_len = 0,
                .data = null,
                .reserved = [_]u32{0} ** 8,
            };
        }
        return delivered;
    }

    const conn_id = ops.accept(listener_id) catch return null;
    out_events[0] = .{
        .event_type = @enumFromInt(1), // ZLSTACK_EVENT_ACCEPT_READY
        .listener_id_lo32 = listener_tag, // listener_id 低 32 位
        .conn_id = conn_id,
        .data_len = 0,
        .data = null,
        .reserved = [_]u32{0} ** 8,
    };
    return 1;
}

/// 在 waitOn 可能阻塞前对控制 accept 环做水平触发。每次 poll 调用的收割量
/// 刻意有界；环头提供监听器路由，下次调用从 FIFO 游标继续。
pub fn harvestPendingAcceptEvents(out_events: []types.zlstack_event_t, ops: anytype, max_count: usize) usize {
    const limit = @min(out_events.len, max_count);
    var count: usize = 0;
    while (count < limit) {
        const listener_id = ops.peekPendingAcceptListenerId() orelse break;
        const accepted = acceptReadyIntoEvents(out_events[count..limit], listener_id, ops) catch null;
        const n = accepted orelse break;
        if (n == 0) break;
        count += n;
    }
    return count;
}

pub fn shouldHarvestAcceptBeforeWait(output_capacity: usize, poll_ordinal: u64) bool {
    // 单槽 poll 无法同时返回 accept 与 RX 事件。交替决定哪个来源获得该槽位；
    // 更大的批次至少为排队事件保留一半，同时仍推进有界的 accept 进度。
    return output_capacity > 1 or (poll_ordinal & 1) == 0;
}

pub fn acceptHarvestQuantum(output_capacity: usize) usize {
    if (output_capacity <= 1) return output_capacity;
    return @min(8, @max(1, output_capacity / 4));
}

// ============================================================================
// 4. Poller 与事件多路复用
// ============================================================================

pub export fn zstack_poller_create() callconv(.c) ?*anyopaque {
    const p = std.heap.c_allocator.create(PollerObj) catch return null;
    const fd = createWakeFd() catch {
        std.heap.c_allocator.destroy(p);
        return null;
    };
    p.* = .{ .wake_fd = fd };
    return registerPoller(p) orelse {
        p.release();
        return null;
    };
}

pub export fn zstack_poller_destroy(poller: ?*anyopaque) callconv(.c) void {
    const token = @intFromPtr(poller orelse return);
    acquireSpinLock(&g_pollers_lock);
    defer g_pollers_lock.unlock();
    for (&g_pollers) |*slot| {
        if (slot.*) |p| {
            if (p.token == token) {
                detachPoller(slot);
                return;
            }
        }
    }
}

pub export fn zstack_poller_add(poller: ?*anyopaque, handle: u64, events: u32, user_data: ?*anyopaque) callconv(.c) types.zlstack_error_t {
    const p = retainPoller(poller) orelse return @intFromEnum(zabi.Error.INVALID);
    defer p.release();
    return p.upsert(handle, events, user_data, true);
}

pub export fn zstack_poller_mod(poller: ?*anyopaque, handle: u64, events: u32, user_data: ?*anyopaque) callconv(.c) types.zlstack_error_t {
    const p = retainPoller(poller) orelse return @intFromEnum(zabi.Error.INVALID);
    defer p.release();
    return p.upsert(handle, events, user_data, false);
}

pub export fn zstack_poller_del(poller: ?*anyopaque, handle: u64) callconv(.c) types.zlstack_error_t {
    const p = retainPoller(poller) orelse return @intFromEnum(zabi.Error.INVALID);
    defer p.release();
    return if (p.remove(handle)) @intFromEnum(zabi.Error.SUCCESS) else @intFromEnum(zabi.Error.BAD_FD);
}

pub fn checkPollSession() !void {
    switch (@as(sock.runtime.InitState, @enumFromInt(sock.runtime.default_runtime.init_state.load(.acquire)))) {
        .ready => {},
        .session_lost => return error.ConnectionResetByPeer,
        .closed => return error.BrokenPipe,
        else => return error.BackendUnavailable,
    }
}

pub fn harvestUdpEvents(p: *PollerObj, target: []types.zlstack_event_t) usize {
    p.lockState();
    defer p.lock.unlock();
    if (p.entries.items.len == 0) return 0;
    const start = p.next_udp % p.entries.items.len;
    const udp_val: u32 = @intFromEnum(zabi.EventType.udp_recv_ready);
    var total: usize = 0;
    for (0..p.entries.items.len) |offset| {
        const index = (start + offset) % p.entries.items.len;
        const entry = p.entries.items[index];
        const interested = (entry.events == udp_val) or
            ((entry.events & (@as(u32, 1) << (udp_val - 1))) != 0) or
            ((entry.events & (@as(u32, 1) << udp_val)) != 0);
        if (!interested or !sock.udpHasPending(entry.handle)) continue;
        target[total] = .{
            .event_type = .udp_recv_ready,
            .listener_id_lo32 = 0,
            .conn_id = entry.handle,
            .data_len = 0,
            .data = null,
            .reserved = [_]u32{0} ** 8,
        };
        total += 1;
        p.next_udp = index + 1;
        if (total == target.len) break;
    }
    return total;
}

pub fn harvestPollEvents(p: *PollerObj, target: []types.zlstack_event_t, workers: []const linux.pollfd, failure: *?anyerror) usize {
    var total: usize = 0;

    // SHM accept 环在边缘通知之后仍保持可读。
    if (sock.hasPendingAccepts()) {
        const ordinal = g_accept_poll_ordinal.fetchAdd(1, .monotonic);
        if (shouldHarvestAcceptBeforeWait(target.len, ordinal)) {
            const ops = SocketPollOps{ .worker_id = 0 };
            total = harvestPendingAcceptEvents(target, &ops, acceptHarvestQuantum(target.len));
        }
    }
    if (total == target.len) return total;

    // 将 UDP 作为固定轮转位置纳入，避免输出仅有一个事件时，
    // 繁忙的 TCP worker 无限期压制 UDP。
    const sources = workers.len + 1;
    const start = p.next_source.fetchAdd(1, .monotonic) % sources;
    const quota = if (workers.len > 1 or sock.shm.udpAnySubRingHasPending()) @min(32, target.len) else target.len;
    var capped_workers: u128 = 0;
    for (0..sources) |offset| {
        if (total == target.len) break;
        const index = (start + offset) % sources;
        const room = target[total..][0..@min(quota, target.len - total)];
        if (index == workers.len) {
            if (sock.shm.udpAnySubRingHasPending()) total += harvestUdpEvents(p, room);
            continue;
        }
        const worker: u16 = @intCast(index);
        const waited = if (workers[index].revents != 0) sock.waitOnReady(worker) else sock.waitOn(worker, 0);
        _ = waited catch |err| blk: {
            checkPollSession() catch |terminal| {
                failure.* = terminal;
                return total;
            };
            if (failure.* == null or failure.*.? == error.WouldBlock) failure.* = err;
            break :blk 0;
        };
        const ops = SocketPollOps{ .worker_id = worker };
        const harvested = pollQueuedEvents(room, &ops);
        total += harvested;
        if (harvested == quota) capped_workers |= @as(u128, 1) << @as(u7, @intCast(index));
    }

    if (total < target.len and sock.hasPendingAccepts()) {
        const ops = SocketPollOps{ .worker_id = 0 };
        total += harvestPendingAcceptEvents(target[total..], &ops, acceptHarvestQuantum(target.len - total));
    }
    // 所有来源都轮过一遍后，把剩余容量用于首轮配额耗尽且无需再次等待的 worker。
    while (total < target.len and capped_workers != 0) {
        const worker: u16 = @intCast(@ctz(capped_workers));
        capped_workers &= capped_workers - 1;
        const ops = SocketPollOps{ .worker_id = worker };
        total += pollQueuedEvents(target[total..], &ops);
    }
    return total;
}

pub fn waitForPollFds(fds: []linux.pollfd, deadline: ?i64, retry_rx: bool) !bool {
    if (deadline) |until| {
        if (monoNowNs() >= until) return false;
    }
    var timeout = if (deadline) |until| remainingPollTime(until) else linux.timespec{ .sec = 0, .nsec = std.time.ns_per_ms };
    if (retry_rx and (timeout.sec > 0 or timeout.nsec > std.time.ns_per_ms)) timeout = .{ .sec = 0, .nsec = std.time.ns_per_ms };
    const rc = linux.ppoll(fds.ptr, @intCast(fds.len), if (deadline != null or retry_rx) &timeout else null, null);
    switch (linux.errno(rc)) {
        .INTR => return true,
        .SUCCESS => {},
        else => return error.EpollWaitFailed,
    }
    for (fds) |fd| {
        if ((fd.revents & linux.POLL.NVAL) != 0) return error.EpollWaitFailed;
    }
    return rc != 0 or retry_rx;
}

pub fn pollEvents(p: *PollerObj, target: []types.zlstack_event_t, timeout_us: i32, session: EngineLifecycle.PollSession) !usize {
    const deadline = if (timeout_us > 0) monoNowNs() + @as(i64, timeout_us) * std.time.ns_per_us else null;
    const max_workers = sock.worker_epoll.g_worker_states.len;
    const count = @min(max_workers, session.worker_count);
    var fds: [max_workers + 2]linux.pollfd = undefined;
    for (fds[0..count], 0..) |*fd, i| {
        fd.* = .{ .fd = sock.worker_epoll.epollFdForWorker(@intCast(i)), .events = linux.POLL.IN, .revents = 0 };
    }
    fds[count] = .{ .fd = p.wake_fd, .events = linux.POLL.IN, .revents = 0 };
    fds[count + 1] = .{ .fd = session.shutdown_fd, .events = linux.POLL.IN, .revents = 0 };

    // 应用运行期间 daemon 可能抑制其 eventfd 写入。扫描环形队列前先声明休眠，
    // 并在 ppoll 期间保持该状态。
    if (timeout_us != 0) sock.shm.markAppSleeping();
    defer if (timeout_us != 0) sock.shm.clearAppSleeping();

    while (true) {
        try checkPollSession();
        if (p.cancelled.load(.acquire) or fds[count + 1].revents != 0) return error.BrokenPipe;
        var failure: ?anyerror = null;
        const total = harvestPollEvents(p, target, fds[0..count], &failure);
        if (total != 0) return total;
        if (failure) |err| return err;
        // Accept/UDP 状态为水平触发。若调用方没有匹配事件，
        // 就离开本轮，而不是在活跃环形队列之后睡眠。
        if (timeout_us == 0 or sock.hasPendingAccepts() or sock.shm.udpAnySubRingHasPending()) return 0;
        const should_retry = waitForPollFds(fds[0 .. count + 2], deadline, sock.shm.rxRingHasPending()) catch |err| {
            try checkPollSession();
            return err;
        };
        if (!should_retry) {
            try checkPollSession();
            return 0;
        }
    }
}

/// TCP 事件是进程级的；poller 注册表仅用于选择 UDP 就绪。
pub export fn zstack_poll_events(poller: ?*anyopaque, events: ?[*]types.zlstack_event_t, max_events: c_int, timeout_us: i32) callconv(.c) c_int {
    const p = retainPoller(poller) orelse return @intFromEnum(zabi.Error.INVALID);
    defer p.release();
    const ev_list = events orelse return @intFromEnum(zabi.Error.INVALID);
    if (max_events <= 0) return 0;
    const effective_timeout_us: i32 = if (timeout_us < 0) blk: {
        const configured_ms = client.g_poll_timeout_ms.load(.acquire);
        if (configured_ms < 0) break :blk timeout_us;
        break :blk std.math.mul(i32, configured_ms, 1000) catch std.math.maxInt(i32);
    } else timeout_us;
    const session = (client.g_engine.beginPoll() catch |err| return @intFromEnum(zabi.Error.fromZigError(err))) orelse return 0;
    defer client.g_engine.endPoll();

    const n = pollEvents(p, ev_list[0..@intCast(max_events)], effective_timeout_us, session) catch |err| {
        // 唤醒共享 UDS 注册刚刚消失的其他 SDK poller。
        if (sock.runtime.isSessionLost()) signalWakeFd(session.shutdown_fd);
        return @intFromEnum(zabi.Error.fromZigError(err));
    };
    if (sock.runtime.isSessionLost()) signalWakeFd(session.shutdown_fd);
    return @intCast(n);
}
