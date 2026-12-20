//! zlstack-sdk 原生 IPC 客户端与 C ABI 运行时实现。
//!
//! 提供 libzlstack_sdk.so 调用方（C/Rust/Go）与活跃 zlstackd daemon 之间，
//! 经 /var/run/zlstack.sock 与 HugePage SHM 通信的运行时桥接。

const std = @import("std");
const zabi = @import("zlstack_abi");
const types = @import("types.zig");
const zlcore = @import("zlcore");
const build_options = @import("build_options");

pub const sock = zlcore.impl.socket;
const sdk_clock = @import("clock.zig");
const spinlock = @import("spinlock.zig");
pub const acquireSpinLock = spinlock.acquireSpinLock;
pub const monoNowNs = sdk_clock.monoNowNs;
pub const remainingPollTime = sdk_clock.remainingPollTime;
pub const linux = std.os.linux;

// ============================================================================
// 子模块重导出（实现已拆分；公开名称仍可从本文件访问）
// ============================================================================
const poll_runtime = @import("poll_runtime.zig");
const dns_ops = @import("dns_ops.zig");
const udp_ops = @import("udp_ops.zig");
const legacy_abi = @import("legacy_abi.zig");
const ffi_hooks = @import("ffi_hooks.zig");
const logging = @import("logging.zig");

comptime {
    // 强制分析拆分后的模块，即使文件内没有调用方引用，
    // 也能让它们的 `export fn` 符号被发射。
    _ = poll_runtime;
    _ = dns_ops;
    _ = udp_ops;
    _ = legacy_abi;
    _ = ffi_hooks;
    _ = logging;
}

pub const createWakeFd = poll_runtime.createWakeFd;
pub const signalWakeFd = poll_runtime.signalWakeFd;
pub const registerPoller = poll_runtime.registerPoller;
pub const detachPoller = poll_runtime.detachPoller;
pub const destroyAllPollers = poll_runtime.destroyAllPollers;
pub const retainPoller = poll_runtime.retainPoller;
pub const socketEventType = poll_runtime.socketEventType;
pub const pollQueuedEvents = poll_runtime.pollQueuedEvents;
pub const acceptReadyIntoEvents = poll_runtime.acceptReadyIntoEvents;
pub const harvestPendingAcceptEvents = poll_runtime.harvestPendingAcceptEvents;
pub const shouldHarvestAcceptBeforeWait = poll_runtime.shouldHarvestAcceptBeforeWait;
pub const acceptHarvestQuantum = poll_runtime.acceptHarvestQuantum;
pub const checkPollSession = poll_runtime.checkPollSession;
pub const harvestUdpEvents = poll_runtime.harvestUdpEvents;
pub const harvestPollEvents = poll_runtime.harvestPollEvents;
pub const waitForPollFds = poll_runtime.waitForPollFds;
pub const pollEvents = poll_runtime.pollEvents;
pub const zstack_poller_create = poll_runtime.zstack_poller_create;
pub const zstack_poller_destroy = poll_runtime.zstack_poller_destroy;
pub const zstack_poller_add = poll_runtime.zstack_poller_add;
pub const zstack_poller_mod = poll_runtime.zstack_poller_mod;
pub const zstack_poller_del = poll_runtime.zstack_poller_del;
pub const zstack_poll_events = poll_runtime.zstack_poll_events;

pub const zstack_dns_resolve_start = dns_ops.zstack_dns_resolve_start;
pub const zstack_dns_resolve_poll = dns_ops.zstack_dns_resolve_poll;
pub const zstack_dns_resolve_cancel = dns_ops.zstack_dns_resolve_cancel;
pub const zstack_dns_resolve_aaaa_start = dns_ops.zstack_dns_resolve_aaaa_start;
pub const zstack_dns_resolve_aaaa_poll = dns_ops.zstack_dns_resolve_aaaa_poll;
pub const zstack_dns_resolve_close = dns_ops.zstack_dns_resolve_close;

pub const zstack_udp_bind = udp_ops.zstack_udp_bind;
pub const zstack_udp_close = udp_ops.zstack_udp_close;
pub const zstack_udp_sendto = udp_ops.zstack_udp_sendto;
pub const zstack_udp_recvfrom = udp_ops.zstack_udp_recvfrom;
pub const zstack_udp_sendto6 = udp_ops.zstack_udp_sendto6;
pub const zstack_udp_recvfrom6 = udp_ops.zstack_udp_recvfrom6;

pub const zstack_poll_one = legacy_abi.zstack_poll_one;
pub const zstack_poll = legacy_abi.zstack_poll;
pub const zstack_poll_on = legacy_abi.zstack_poll_on;
pub const zstack_poll_batch = legacy_abi.zstack_poll_batch;
pub const zstack_drive_once = legacy_abi.zstack_drive_once;
pub const zstack_drive_until_event = legacy_abi.zstack_drive_until_event;
pub const zstack_buf_release = legacy_abi.zstack_buf_release;
pub const zstack_buf_release_batch = legacy_abi.zstack_buf_release_batch;
pub const zstack_buf_pool_size = legacy_abi.zstack_buf_pool_size;
pub const zstack_buf_pool_available = legacy_abi.zstack_buf_pool_available;
pub const zstack_buf_capacity = legacy_abi.zstack_buf_capacity;

pub const __zlstack_runtime_ready = ffi_hooks.__zlstack_runtime_ready;
pub const zlstack_reap_on = ffi_hooks.zlstack_reap_on;
pub const zlstack_reap_on_batch = ffi_hooks.zlstack_reap_on_batch;
pub const zlstack_drive_once = ffi_hooks.zlstack_drive_once;
pub const zlstack_ipc_close_conn = ffi_hooks.zlstack_ipc_close_conn;

pub const emitLog = logging.emitLog;
pub const zstack_set_log_level = logging.zstack_set_log_level;
pub const zstack_set_logger = logging.zstack_set_logger;

/// 串行化进程级 SDK 引擎，并仅在请求的监听器成功创建后才提交就绪状态。
/// 绑定失败时会保留幂等初始化的核心运行时，便于调用方重试。
const engine_lifecycle = @import("engine_lifecycle.zig");
pub const EngineLifecycle = engine_lifecycle.EngineLifecycle;

pub const SocketLifecycleOps = struct {
    pub fn initRuntime(_: *const @This()) !void {
        sock.initRuntime() catch |err| {
            if (err == error.IpcSessionClosed) return error.BrokenPipe;
            if (err == error.IpcSessionLost) return error.ConnectionResetByPeer;
            if (err == error.UnsupportedUdpOwnershipProtocol or err == error.LayoutMismatch) {
                emitLog(1, "zlstack-sdk: incompatible daemon registration: {s}", .{@errorName(err)});
            }
            return err;
        };
    }

    pub fn listen(_: *const @This(), port: u16) !u64 {
        return sock.listenOnAllShards(port);
    }

    pub fn closeRuntime(_: *const @This()) void {
        acquireSpinLock(&g_lend_lock);
        const lends = g_lend_owned.count();
        g_lend_lock.unlock();
        const slices = g_leases.active_count.load(.acquire);
        const queries = dns_ops.activeQueryCount();
        const release_mappings = lends == 0 and slices == 0 and queries == 0;
        if (!release_mappings) {
            emitLog(1, "zlstack-sdk: retained mappings at shutdown: slices={d} lends={d} DNS queries={d}", .{ slices, lends, queries });
        }
        sock.ipc_client.destroyQuiescedRuntime(release_mappings);
    }
};

const SocketAcceptOps = struct {
    pub fn acceptBatch(_: *const @This(), listener_id: u64, max_count: usize, out: []u64) !usize {
        return sock.acceptBatch(listener_id, max_count, out);
    }

    pub fn accept(_: *const @This(), listener_id: u64) !u64 {
        return sock.accept(listener_id);
    }
};

pub var g_engine = EngineLifecycle{};

/// zlcore 引用计数守护，不经过本表。
pub var g_leases: zabi.lease.LeaseTracker = .init();

const LendKey = struct { queue_id: u32, token: u64 };
// 仅记录应用侧持有的租约；daemon 在发布后认领共享令牌。
pub var g_lend_owned: std.AutoHashMapUnmanaged(LendKey, void) = .empty;
var g_lend_lock: std.atomic.Mutex = .unlocked;

/// 带退避的自旋锁获取：短临界区先自旋 1024 次，之后让出（yield），避免高争用
/// 下 CPU 空烧与优先级反转。与 zlstack_abi.lease.SlotMutex 同纪律；此前 SDK
/// 各处 `while(!tryLock) spinLoopHint()` 为无回退忙等。
/// 单调递增墓秒时间戳（与 zlstack/src/common/os_compat.zig 同构的兼容层写法；
/// 本仓看不到那个模块，SDK 自带局部实现）
/// 租约校验可观测计数器（E2）：拒绝/登记失败只增计数，日志按“首次 + 每 1024 次”
/// 限流，避免应用 bug 高频触发时刷屏热路径；聚合值可判断校验是否在拒。
var g_lease_release_rejected: std.atomic.Value(u64) = std.atomic.Value(u64).init(0);
var g_lease_commit_rejected: std.atomic.Value(u64) = std.atomic.Value(u64).init(0);
pub var g_lease_borrow_rejected: std.atomic.Value(u64) = std.atomic.Value(u64).init(0);

pub fn registerLeaseBorrow(slot_index: u32, conn_id: u64, state: zabi.lease.LeaseState) ?u16 {
    const pid = @as(i32, @bitCast(std.os.linux.getpid()));
    if (g_leases.markBorrowed(slot_index, conn_id, pid, state, monoNowNs())) |gen| {
        return gen;
    } else {
        const n = g_lease_borrow_rejected.fetchAdd(1, .monotonic) + 1;
        if (n == 1 or n % 1024 == 0) {
            emitLog(1, "zlstack-sdk: lease tracker unavailable, borrow rejected slot={d} (total_rejects={d})", .{ slot_index, n });
        }
        return null;
    }
}

// ============================================================================
// 配置意图记录（client 模式：亲和性/连接上限等实际生效权在 daemon，
// SDK 保存调用意图供查询与后续控制面下发；不再是静默丢弃的 no-op）
// ============================================================================

// SDK 本地配置。daemon 拥有的开关不在此存储：其 setter 返回
// ZLSTACK_CONFIG_NOT_SUPPORTED，避免调用方把意图误认为已生效状态。

pub var g_poll_timeout_ms = std.atomic.Value(i32).init(-1);
var g_shutdown_cb: ?*const fn (?*anyopaque) callconv(.c) void = null;
var g_shutdown_cb_ud: ?*anyopaque = null;

/// 配置/回调全局的进程内锁（R3）：set_* 与回调注册/触发可被多线程调用，
/// 无锁读写是数据竞争；控制面低频，短临界区自旋锁即可。
var g_globals_lock: std.atomic.Mutex = .unlocked;

pub fn lockGlobals() void {
    acquireSpinLock(&g_globals_lock);
}

pub fn unlockGlobals() void {
    g_globals_lock.unlock();
}

pub fn tcpListen(engine: *EngineLifecycle, port: u16, out_listener: ?*u64, ops: anytype) i32 {
    const out = out_listener orelse return @intFromEnum(zabi.Error.INVALID);
    const listener_id = engine.listen(port, ops) catch |err| {
        return @intFromEnum(zabi.Error.fromZigError(err));
    };
    out.* = listener_id;
    return 0;
}

// ============================================================================
// 1. 生命周期与初始化
// ============================================================================

pub export fn zstack_engine_create(config: ?*const types.zlstack_config_t) callconv(.c) types.zlstack_error_t {
    const port: ?u16 = if (config) |cfg| (if (cfg.port > 0) cfg.port else null) else null;
    const rc = g_engine.create(port, &SocketLifecycleOps{});
    if (rc != @intFromEnum(zabi.Error.SUCCESS)) {
        if (port) |p| emitLog(0, "zlstack-sdk: failed to listen on port {d}", .{p});
    }
    return rc;
}

pub export fn zstack_engine_destroy() callconv(.c) void {
    if (!g_engine.beginShutdown()) return;
    g_engine.destroyRuntime(&SocketLifecycleOps{});
    acquireSpinLock(&g_lend_lock);
    g_lend_owned.deinit(std.heap.c_allocator);
    g_lend_owned = .empty;
    g_lend_lock.unlock();
    destroyAllPollers(); // P0-2: 清理未销毁的 poller
    g_engine.finishShutdown();
    // 生命周期回调：在状态复位后、调用方视角的“引擎已停”语义下触发一次。
    // 锁内取快照、锁外触发，避免回调内再调用 set_* 时自死锁。
    lockGlobals();
    const cb = g_shutdown_cb;
    const ud = g_shutdown_cb_ud;
    unlockGlobals();
    if (cb) |f| f(ud);
}

pub export fn zstack_is_initialized() callconv(.c) u8 {
    return if (g_engine.isInitialized()) 1 else 0;
}

/// client 模式语义：数据面可用（UDS/SHM 会话就绪）即视为运行中；
/// 与内嵌提供方的“事件循环线程存活”语义对齐到调用方可观测行为。
pub export fn zstack_is_running() callconv(.c) u8 {
    return @intFromBool(zstack_get_state() == 2);
}

/// 已建立的 SDK 会话在断开或优雅关闭时结束。
pub export fn zstack_get_socket_stats(out: ?*types.zstack_socket_stats_t) callconv(.c) types.zlstack_error_t {
    const p = out orelse return @intFromEnum(zabi.Error.INVALID);
    const snap = sock.getSocketStageSnapshot();
    p.* = .{
        .struct_size = @sizeOf(types.zstack_socket_stats_t),
        .version = 1,
        .tx_partial_writes = snap.tx_partial_writes,
        .accept_from_control_ring = snap.accept_from_control_ring,
        .accept_from_shm_ring = snap.accept_from_shm_ring,
        .accept_from_uds = snap.accept_from_uds,
    };
    return @intFromEnum(zabi.Error.SUCCESS);
}

pub export fn zstack_get_state() callconv(.c) u32 {
    g_engine.lockState();
    defer g_engine.lock.unlock();
    if (g_engine.shutdown_requested) return 4;
    if (!g_engine.initialized) return 0;
    return if (sock.runtime.isReady()) 2 else 4;
}

/// API 版本协商——返回 SDK ABI 版本号（由 build_options 注入，单一真相源）（P4-17）。
pub export fn zstack_get_api_version() callconv(.c) u32 {
    return build_options.api_version;
}

/// SDK 版本号——由 build.zig 依据版本注入（major*10000+minor*100+patch，（P4-17）
/// 如 0.2.0 = 200），不再在三处源码硬编码字面量。
pub export fn zstack_get_sdk_version() callconv(.c) u32 {
    return build_options.sdk_version;
}

pub export fn zstack_signal_shutdown() callconv(.c) void {
    zstack_engine_destroy();
}

/// 收到关闭请求后返回 0，超时则返回 1。
pub export fn zstack_wait_for_shutdown(timeout_ms: i32) callconv(.c) i32 {
    g_engine.lockState();
    if (g_engine.shutdown_requested or (g_engine.initialized and !sock.runtime.isReady())) {
        g_engine.lock.unlock();
        return 0;
    }
    if (timeout_ms == 0) {
        g_engine.lock.unlock();
        return 1;
    }
    g_engine.ensureShutdownFd() catch {
        g_engine.lock.unlock();
        return 1;
    };
    const copy = linux.fcntl(g_engine.shutdown_fd, linux.F.DUPFD_CLOEXEC, 0);
    g_engine.lock.unlock();
    if (linux.errno(copy) != .SUCCESS) return 1;
    const fd: i32 = @intCast(copy);
    defer _ = linux.close(fd);

    const deadline = monoNowNs() + @as(i64, timeout_ms) * std.time.ns_per_ms;
    var fds = [_]linux.pollfd{.{ .fd = fd, .events = linux.POLL.IN, .revents = 0 }};
    while (true) {
        var remaining = remainingPollTime(deadline);
        const rc = linux.ppoll(&fds, fds.len, if (timeout_ms < 0) null else &remaining, null);
        switch (linux.errno(rc)) {
            .INTR => continue,
            .SUCCESS => return if ((fds[0].revents & linux.POLL.IN) != 0) 0 else 1,
            else => return 1,
        }
    }
}

/// 注册关闭回调（v1: 单全局回调，与 <zstack_abi.h> 契约一致），由
/// zstack_engine_destroy 在 teardown 完成后触发。
pub export fn zstack_on_shutdown(cb: ?*const fn (?*anyopaque) callconv(.c) void, user_data: ?*anyopaque) callconv(.c) types.zlstack_error_t {
    lockGlobals();
    defer unlockGlobals();
    g_shutdown_cb = cb;
    g_shutdown_cb_ud = user_data;
    return @intFromEnum(zabi.Error.SUCCESS);
}

// ============================================================================
// 2. 端口绑定与连接接入
// ============================================================================

pub export fn zstack_tcp_listen(port: u16, out_listener: ?*u64) callconv(.c) i32 {
    return tcpListen(&g_engine, port, out_listener, &SocketLifecycleOps{});
}

pub export fn zstack_tcp_accept(listener: u64, out_conn: ?*u64) callconv(.c) i32 {
    const out = out_conn orelse return @intFromEnum(zabi.Error.INVALID);
    const cid = sock.accept(listener) catch |err| {
        return @intFromEnum(zabi.Error.fromZigError(err));
    };
    out.* = cid;
    return 0;
}

pub export fn zstack_tcp_connect(host: [*:0]const u8, port: u16, out_conn: ?*u64) callconv(.c) i32 {
    const out = out_conn orelse return @intFromEnum(zabi.Error.INVALID);
    if (port == 0) return @intFromEnum(zabi.Error.INVALID);
    const host_span = std.mem.span(host);
    // P1-6: 参数校验——空字符串和超长主机名拒绝
    if (host_span.len == 0) return @intFromEnum(zabi.Error.INVALID);
    if (host_span.len > 253) return @intFromEnum(zabi.Error.INVALID);
    const cid = sock.connect(host_span, port) catch |err| {
        return @intFromEnum(zabi.Error.fromZigError(err));
    };
    out.* = cid;
    return 0;
}

// ============================================================================
// 3. 零拷贝收发与缓冲区租约管理
// ============================================================================

const SocketRxOps = struct {
    pub fn recv(_: *@This(), conn: u64) !sock.ZcBuffer {
        return sock.recvZcTcp(conn);
    }

    pub fn release(_: *@This(), handle: *anyopaque) void {
        sock.releaseZcBuffer(handle);
    }
};

pub fn recvZeroCopyWith(conn: u64, out_buf: ?*types.zlstack_buf_t, ops: anytype) types.zlstack_error_t {
    const buf = out_buf orelse return @intFromEnum(zabi.Error.INVALID);
    if (conn == 0) return @intFromEnum(zabi.Error.BAD_FD);
    const zc = ops.recv(conn) catch |err| {
        return @intFromEnum(zabi.Error.fromZigError(err));
    };
    if (zc.data.len == 0) {
        buf.* = .{
            .ptr = null,
            .len = 0,
            .capacity = 0,
            .lease_id = 0,
            .flags = types.ZLSTACK_BUF_FLAG_FIN,
            .reserved = 0,
        };
        return @intFromEnum(zabi.Error.SUCCESS);
    }
    const slot_idx: u32 = @intCast(@intFromPtr(zc.handle) - 2);
    // zlcore 句柄约定：handle = buf_index + 2（伪指针）。槽位号由 daemon
    // 维护，本进程只负责登记归属；若未来 zlcore 改为直接传递 buf_index，
    // 删除这里的反解即可。
    const generation = registerLeaseBorrow(slot_idx, conn, .lent_rx) orelse {
        ops.release(zc.handle);
        return @intFromEnum(zabi.Error.NO_MEMORY);
    };
    const lease_id = zabi.lease.LeaseId.encode(generation, 0, slot_idx);
    buf.* = .{
        .ptr = @constCast(zc.data.ptr),
        .len = @intCast(zc.data.len),
        .capacity = @intCast(sock.shm.default_context.buffer_size),
        .lease_id = lease_id,
        .flags = 0,
        .reserved = 0,
    };
    return @intFromEnum(zabi.Error.SUCCESS);
}

pub export fn zstack_recv_zerocopy(conn: u64, out_buf: ?*types.zlstack_buf_t) callconv(.c) types.zlstack_error_t {
    var ops = SocketRxOps{};
    return recvZeroCopyWith(conn, out_buf, &ops);
}

pub export fn zstack_buf_release_slice(buf: ?*types.zlstack_buf_t) callconv(.c) types.zlstack_error_t {
    const b = buf orelse return @intFromEnum(zabi.Error.INVALID);
    if ((b.flags & types.ZLSTACK_BUF_FLAG_LENT_UMEM) != 0) return @intFromEnum(zabi.Error.INVALID);
    if (b.lease_id == 0) return @intFromEnum(zabi.Error.SUCCESS);
    const slot_idx = zabi.lease.LeaseId.getSlotIndex(b.lease_id);
    // 租约校验（P0 + R2）：lease 必须恰好归还一次且 generation
    // 与当前槽位代次一致；未注册/已归还/旧代迟到归还（ABA）均拒绝，
    // 避免踩重槽位或误消费复用后的新租约。
    if (zabi.lease.LeaseId.getWorkerId(b.lease_id) != 0 or !g_leases.markReturnedG(slot_idx, zabi.lease.LeaseId.getGeneration(b.lease_id))) {
        const n = g_lease_release_rejected.fetchAdd(1, .monotonic) + 1;
        if (n == 1 or n % 1024 == 0) {
            emitLog(1, "zlstack-sdk: reject invalid/double/stale lease release slot={d} (total_rejects={d})", .{ slot_idx, n });
        }
        return @intFromEnum(zabi.Error.INVALID);
    }
    sock.releaseZcBuffer(@ptrFromInt(slot_idx + 2));
    b.lease_id = 0;
    return @intFromEnum(zabi.Error.SUCCESS);
}

pub export fn zstack_buf_release_slice_batch(bufs: ?[*]types.zlstack_buf_t, count: usize) callconv(.c) types.zlstack_error_t {
    const list = bufs orelse return @intFromEnum(zabi.Error.INVALID);
    var first_err: types.zlstack_error_t = @intFromEnum(zabi.Error.SUCCESS);
    // P2-10: 批量释放优化——逐个调用但仍保持正确语义；每个 buf 独立校验
    // generation，合法项照常释放，末尾回报首个非法项错误
    for (list[0..count]) |*b| {
        const rc = zstack_buf_release_slice(b);
        if (rc != @intFromEnum(zabi.Error.SUCCESS) and first_err == @intFromEnum(zabi.Error.SUCCESS)) {
            first_err = rc;
        }
    }
    return first_err;
}

pub export fn zstack_alloc_tx_buf(conn: u64, max_len: u32, out_buf: ?*types.zlstack_buf_t) callconv(.c) types.zlstack_error_t {
    const buf = out_buf orelse return @intFromEnum(zabi.Error.INVALID);
    if (conn == 0) return @intFromEnum(zabi.Error.BAD_FD);
    const shm = sock.shm;
    const buffers = shm.default_context.buffers orelse return @intFromEnum(zabi.Error.WOULD_BLOCK);
    const buf_idx = shm.shmAllocBufferWithWatermark(false) orelse return @intFromEnum(zabi.Error.WOULD_BLOCK);
    const cap = shm.default_context.buffer_size;
    if (max_len > cap) {
        shm.shmReleaseBuffer(buf_idx);
        return @intFromEnum(zabi.Error.INVALID);
    }
    const offset = @as(usize, buf_idx) * @as(usize, cap);
    const slice = buffers[offset .. offset + cap];
    // 登记 TX 租约归属（含 conn），send_commit 时校验并原子消费
    const generation = registerLeaseBorrow(buf_idx, conn, .lent_tx) orelse {
        shm.shmReleaseBuffer(buf_idx);
        return @intFromEnum(zabi.Error.WOULD_BLOCK);
    };
    const lease_id = zabi.lease.LeaseId.encode(generation, 0, buf_idx);
    buf.* = .{
        .ptr = slice.ptr,
        .len = 0,
        .capacity = cap,
        .lease_id = lease_id,
        .flags = 0,
        .reserved = 0,
    };
    return @intFromEnum(zabi.Error.SUCCESS);
}

pub export fn zstack_lend_acquire(queue_id: u32, out_buf: ?*types.zlstack_buf_t) callconv(.c) types.zlstack_error_t {
    const buf = out_buf orelse return @intFromEnum(zabi.Error.INVALID);
    const shm = sock.shm;
    if (shm.default_context.pool_header == null) return @intFromEnum(zabi.Error.BACKEND_UNAVAILABLE);
    if (!shm.hasUmemMapped()) {
        sock.ipc_client.enableZeroCopyTxLocked() catch return @intFromEnum(zabi.Error.BACKEND_UNAVAILABLE);
    }
    const token = shm.lendAcquireTokenForQueue(&shm.default_context, queue_id) orelse return @intFromEnum(zabi.Error.WOULD_BLOCK);
    const slice = lendPayload(queue_id, token.chunk_idx) orelse {
        _ = shm.lendReturnChunkForQueueWithGen(&shm.default_context, queue_id, token.chunk_idx, token.generation);
        return @intFromEnum(zabi.Error.INVALID);
    };
    {
        acquireSpinLock(&g_lend_lock);
        defer g_lend_lock.unlock();
        g_lend_owned.put(std.heap.c_allocator, .{ .queue_id = queue_id, .token = token.pack() }, {}) catch {
            _ = shm.lendReturnChunkForQueueWithGen(&shm.default_context, queue_id, token.chunk_idx, token.generation);
            return @intFromEnum(zabi.Error.NO_MEMORY);
        };
    }
    buf.* = .{
        .ptr = slice.ptr,
        .len = 0,
        .capacity = @intCast(slice.len),
        .lease_id = token.pack(),
        .flags = types.ZLSTACK_BUF_FLAG_LENT_UMEM,
        .reserved = queue_id,
    };
    return @intFromEnum(zabi.Error.SUCCESS);
}

pub fn lendPayload(queue_id: u32, chunk: u32) ?[]u8 {
    const shm = sock.shm;
    const header = shm.default_context.pool_header orelse return null;
    const capacity = shm.lendPayloadCapacity(header.umem_chunk_size, zabi.ipc.UMEM_HEADROOM) orelse return null;
    return shm.lendGetSlice(&shm.default_context, queue_id, chunk, capacity);
}

pub export fn zstack_lend_return(buf: ?*const types.zlstack_buf_t) callconv(.c) types.zlstack_error_t {
    const b = buf orelse return @intFromEnum(zabi.Error.INVALID);
    if ((b.flags & types.ZLSTACK_BUF_FLAG_LENT_UMEM) == 0) return @intFromEnum(zabi.Error.INVALID);
    const shm = sock.shm;
    if (shm.default_context.pool_header == null) return @intFromEnum(zabi.Error.BACKEND_UNAVAILABLE);
    const key = LendKey{ .queue_id = b.reserved, .token = b.lease_id };
    const token = zabi.shm_pool.LendToken.unpack(key.token);
    acquireSpinLock(&g_lend_lock);
    defer g_lend_lock.unlock();
    if (!g_lend_owned.contains(key)) return @intFromEnum(zabi.Error.INVALID);
    if (!shm.lendReturnChunkForQueueWithGen(&shm.default_context, key.queue_id, token.chunk_idx, token.generation)) return @intFromEnum(zabi.Error.INVALID);
    _ = g_lend_owned.remove(key);
    return @intFromEnum(zabi.Error.SUCCESS);
}

const TxCommit = struct {
    desc: zabi.ipc.ShmDescriptor,
    lend_queue: ?u32 = null,
    ptr: ?*anyopaque = null,

    pub fn publish(self: TxCommit) !void {
        const c = sock.conn.getConnCached(self.desc.conn_id) orelse return error.BadFd;
        c.mutex.lock();
        defer c.mutex.unlock();
        if (@atomicLoad(u64, &c.conn_id, .acquire) != self.desc.conn_id) return error.BadFd;
        if (c.getState() == .closed or c.getState() == .closing) return error.ConnectionResetByPeer;
        const shm = sock.shm;
        if (self.lend_queue) |queue| {
            if (queue != c.queue_id) return error.InvalidArgument;
        } else {
            const slice = shm.shmGetBufferSlice(self.desc.buf_index) orelse return error.WouldBlock;
            if (self.ptr != @as(?*anyopaque, @ptrCast(slice.ptr))) return error.InvalidArgument;
        }
        if (!shm.txPushWithStatus(self.desc).ok) return error.WouldBlock;
        if (c.tx_eventfd >= 0) sock.transfer.notifyTxFd(c.tx_eventfd);
    }
};

pub fn commitLend(conn: u64, b: *const types.zlstack_buf_t) !void {
    const key = LendKey{ .queue_id = b.reserved, .token = b.lease_id };
    const token = zabi.shm_pool.LendToken.unpack(key.token);
    acquireSpinLock(&g_lend_lock);
    defer g_lend_lock.unlock();
    if (!g_lend_owned.contains(key)) return error.InvalidArgument;
    const shm = sock.shm;
    const header = shm.default_context.pool_header orelse return error.WouldBlock;
    if (!zabi.shm_pool.lendTokenMatches(header, shm.default_context.lend_stack, key.queue_id, token.chunk_idx, token.generation)) return error.InvalidArgument;
    const slice = lendPayload(key.queue_id, token.chunk_idx) orelse return error.InvalidArgument;
    if (b.ptr != @as(?*anyopaque, @ptrCast(slice.ptr))) return error.InvalidArgument;
    if (b.len > slice.len) return error.BufferTooSmall;
    try (TxCommit{
        .desc = .{
            .conn_id = conn,
            .buf_index = token.chunk_idx,
            .offset = 0,
            .len = b.len,
            .flags = zabi.ipc.ShmDescriptor.packLendFlags(token.generation),
        },
        .lend_queue = key.queue_id,
    }).publish();
    _ = g_lend_owned.remove(key);
}

pub export fn zstack_send_commit(conn: u64, buf: ?*const types.zlstack_buf_t) callconv(.c) types.zlstack_error_t {
    const b = buf orelse return @intFromEnum(zabi.Error.INVALID);
    if (conn == 0) return @intFromEnum(zabi.Error.BAD_FD);
    const ptr = b.ptr orelse return @intFromEnum(zabi.Error.INVALID);
    if (b.len == 0) return @intFromEnum(zabi.Error.INVALID);

    if ((b.flags & types.ZLSTACK_BUF_FLAG_LENT_UMEM) != 0) {
        if ((b.flags & ~(types.ZLSTACK_BUF_FLAG_LENT_UMEM | types.ZLSTACK_BUF_FLAG_PUSH_NOW)) != 0) return @intFromEnum(zabi.Error.INVALID);
        commitLend(conn, b) catch |err| return @intFromEnum(zabi.Error.fromZigError(err));
    } else if (b.lease_id != 0) {
        const auth_cap = if (sock.shm.default_context.buffer_size != 0) sock.shm.default_context.buffer_size else b.capacity;
        if (auth_cap != 0 and b.len > auth_cap) return @intFromEnum(zabi.Error.BUFFER_TOO_SMALL);
        const slot_idx = zabi.lease.LeaseId.getSlotIndex(b.lease_id);
        const desc = zabi.ipc.ShmDescriptor{
            .conn_id = conn,
            .buf_index = slot_idx,
            .offset = 0,
            .len = b.len,
            .flags = b.flags & (zabi.ipc.ShmDescriptor.FLAG_FIN | zabi.ipc.ShmDescriptor.FLAG_RST),
        };
        const accepted = zabi.lease.LeaseId.getWorkerId(b.lease_id) == 0 and
            (g_leases.commitTxFor(slot_idx, conn, zabi.lease.LeaseId.getGeneration(b.lease_id), TxCommit{
                .desc = desc,
                .ptr = ptr,
            }, TxCommit.publish) catch |err| return @intFromEnum(zabi.Error.fromZigError(err)));
        if (!accepted) {
            const n = g_lease_commit_rejected.fetchAdd(1, .monotonic) + 1;
            if (n == 1 or n % 1024 == 0) {
                emitLog(1, "zlstack-sdk: reject send_commit with invalid/foreign/consumed/stale lease slot={d} (total_rejects={d})", .{ slot_idx, n });
            }
            return @intFromEnum(zabi.Error.INVALID);
        }
    } else {
        // 仅返回状态的 ABI 无法报告部分写。一个 SHM 槽位是拷贝路径
        // 能以单次操作发布的最大载荷。
        const cap = sock.shm.default_context.buffer_size;
        if (cap == 0) return @intFromEnum(zabi.Error.WOULD_BLOCK);
        if (b.len > cap) return @intFromEnum(zabi.Error.BUFFER_TOO_SMALL);
        const n = sock.send(conn, @as([*]const u8, @ptrCast(ptr))[0..b.len]) catch |err| return @intFromEnum(zabi.Error.fromZigError(err));
        if (n != b.len) return @intFromEnum(zabi.Error.CONN_RESET);
    }
    sock.flushPendingTxNotify();
    return @intFromEnum(zabi.Error.SUCCESS);
}

/// POSIX 语义阻塞发送：内部分片循环（每次至多一个 SHM 缓冲区），返回已发送
/// 字节数（>=0）或负错误码。仅当尚未发出任何字节且会阻塞时返回 WOULD_BLOCK，
/// 否则返回已发出前缀（调用方据此续发）。修复各语言绑定此前对 >2048B 载荷
/// 直接失败、或各自重复实现分片导致行为漂移的问题。
const SendLoopResult = union(enum) {
    sent: usize,
    failed: anyerror,
    closed,
};

pub fn sendWithFlush(context: anytype, conn: u64, data: []const u8, comptime sendFn: anytype, comptime flushFn: anytype) SendLoopResult {
    var off: usize = 0;
    while (off < data.len) {
        const n = sendFn(context, conn, data[off..]) catch |err| {
            // 先前缀已入 TX ring 时，返回部分写之前必须唤醒消费端。
            if (off > 0) {
                flushFn(context);
                return .{ .sent = off };
            }
            return .{ .failed = err };
        };
        if (n == 0) {
            // 同样保证已入队前缀先被消费端看见。
            if (off > 0) {
                flushFn(context);
                return .{ .sent = off };
            }
            return .closed;
        }
        off += n;
    }
    flushFn(context);
    return .{ .sent = off };
}

pub fn sdkSend(_: void, conn: u64, data: []const u8) anyerror!usize {
    return sock.send(conn, data);
}

pub fn sdkFlush(_: void) void {
    sock.flushPendingTxNotify();
}

pub export fn zstack_send(conn: u64, data: ?[*]const u8, len: usize) callconv(.c) i32 {
    const ptr = data orelse return @intFromEnum(zabi.Error.INVALID);
    if (conn == 0) return @intFromEnum(zabi.Error.BAD_FD);
    if (len == 0) return 0;
    return switch (sendWithFlush({}, conn, ptr[0..@min(len, std.math.maxInt(i32))], sdkSend, sdkFlush)) {
        .sent => |n| @intCast(n),
        .failed => |err| @intFromEnum(zabi.Error.fromZigError(err)),
        .closed => @intFromEnum(zabi.Error.CONN_RESET),
    };
}

/// POSIX 语义接收：从连接拷贝至多 max_len 字节到 buf，返回读取字节数（>=0）
/// 或负错误码。与零拷贝借用 API（recv_zerocopy）互补，供不需要管理租约的
/// 普通拷贝接收路径使用。
pub export fn zstack_recv(conn: u64, buf: ?[*]u8, max_len: usize) callconv(.c) i32 {
    const ptr = buf orelse return @intFromEnum(zabi.Error.INVALID);
    if (conn == 0) return @intFromEnum(zabi.Error.BAD_FD);
    if (max_len == 0) return 0;
    const n = sock.recv(conn, ptr[0..max_len]) catch |err| {
        return @intFromEnum(zabi.Error.fromZigError(err));
    };
    return @intCast(n);
}

pub export fn zstack_conn_close(conn: u64) callconv(.c) i32 {
    if (conn == 0) return @intFromEnum(zabi.Error.BAD_FD);
    sock.close(conn) catch |err| {
        return @intFromEnum(zabi.Error.fromZigError(err));
    };
    return 0;
}

// ============================================================================
// 5. 配置与日志选项
// ============================================================================

// 配置类 API：SDK-local 的日志/轮询/亲和性真实生效；daemon-owned 的连接上限
// 与关闭超时返回 ZLSTACK_CONFIG_NOT_SUPPORTED，避免“记录意图”被误认为生效。
pub export fn zstack_set_cpu_affinity(cpu_id: u32) callconv(.c) types.zlstack_error_t {
    var set: std.os.linux.cpu_set_t = @splat(0);
    const bits_per_word = @bitSizeOf(usize);
    if (cpu_id >= set.len * bits_per_word) return @intFromEnum(zabi.Error.INVALID);
    const word: usize = @intCast(cpu_id / bits_per_word);
    const bit: std.math.Log2Int(usize) = @intCast(cpu_id % bits_per_word);
    set[word] |= @as(usize, 1) << bit;
    const rc = std.os.linux.syscall3(
        .sched_setaffinity,
        0,
        @sizeOf(std.os.linux.cpu_set_t),
        @intFromPtr(&set),
    );
    return switch (std.os.linux.errno(rc)) {
        .SUCCESS => @intFromEnum(zabi.Error.SUCCESS),
        .INVAL => @intFromEnum(zabi.Error.INVALID),
        else => @intFromEnum(zabi.Error.NOT_SUPPORTED),
    };
}
pub export fn zstack_set_numa_node(node_id: u32) callconv(.c) types.zlstack_error_t {
    _ = node_id;
    return @intFromEnum(zabi.Error.NOT_SUPPORTED);
}
pub export fn zstack_set_max_connections(m: u32) callconv(.c) u32 {
    _ = m;
    return zabi.contract.config.not_supported;
}
pub export fn zstack_set_close_timeout(t: u32) callconv(.c) u32 {
    _ = t;
    return zabi.contract.config.not_supported;
}
pub export fn zstack_set_poll_timeout(t: i32) callconv(.c) u32 {
    const old = g_poll_timeout_ms.swap(t, .acq_rel);
    return if (old < 0) 0 else @intCast(old);
}

// ============================================================================
// P3-11: 并发安全测试——多线程并发 poller add/del
// ============================================================================

// ============================================================================
// P3-12: UDP 路径参数校验单元测试
// ============================================================================

// ============================================================================
// P1-6: TCP connect 参数校验测试
// ============================================================================

// ============================================================================
// P0-2: Poller 泄漏防护——engine_destroy 清理泄漏的 poller
// ============================================================================

// ============================================================================
// P4-17: API 版本协商
// ============================================================================

test {
    _ = @import("client_test.zig");
    _ = @import("client_test_ext.zig");
}
