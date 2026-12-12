//! SDK 引擎生命周期状态机（初始化/监听/轮询/关闭）。
const std = @import("std");
const zabi = @import("zlstack_abi");
const types = @import("types.zig");
const zlcore = @import("zlcore");
const linux = std.os.linux;
const sock = zlcore.impl.socket;
const client = @import("client.zig");

pub const EngineLifecycle = struct {
    lock: std.atomic.Mutex = .unlocked,
    initialized: bool = false,
    runtime_started: bool = false,
    listen_port: u16 = 0,
    listener_id: ?u64 = null,
    /// 关闭请求标志：signal_shutdown / destroy 后置位，wait_for_shutdown 消费
    shutdown_requested: bool = false,
    tearing_down: bool = false,
    terminal: bool = false,
    shutdown_fd: i32 = -1,
    active_polls: std.atomic.Value(u32) = .init(0),
    worker_count: usize = 1,

    // 计数中的关闭标记让最后一个活跃 poll 能唤醒 teardown，
    // 而正常轮询路径无需 futex 系统调用。
    const poll_shutdown_bit: u32 = 1 << 31;

    pub fn lockState(self: *EngineLifecycle) void {
        client.acquireSpinLock(&self.lock);
    }

    pub fn ensureShutdownFd(self: *EngineLifecycle) !void {
        if (self.shutdown_fd < 0) self.shutdown_fd = try client.createWakeFd();
    }

    pub const PollSession = struct { shutdown_fd: i32, worker_count: usize };

    pub fn beginPoll(self: *EngineLifecycle) !?PollSession {
        self.lockState();
        defer self.lock.unlock();
        if (self.tearing_down) return error.BrokenPipe;
        if (!self.initialized) return null;
        client.checkPollSession() catch |err| {
            if (sock.runtime.isSessionLost()) client.signalWakeFd(self.shutdown_fd);
            return err;
        };
        _ = self.active_polls.fetchAdd(1, .monotonic);
        return .{
            .shutdown_fd = self.shutdown_fd,
            .worker_count = @max(self.worker_count, sock.runtime.default_runtime.registered_worker_count.load(.acquire)),
        };
    }

    pub fn endPoll(self: *EngineLifecycle) void {
        if (self.active_polls.fetchSub(1, .acq_rel) == (poll_shutdown_bit | 1)) {
            _ = linux.futex_3arg(&self.active_polls.raw, .{ .cmd = .WAKE, .private = true }, 1);
        }
    }

    pub fn create(self: *EngineLifecycle, port: ?u16, ops: anytype) types.zlstack_error_t {
        self.lockState();
        defer self.lock.unlock();
        if (self.tearing_down or self.terminal) return @intFromEnum(zabi.Error.CLOSED);
        if (self.initialized) return @intFromEnum(zabi.Error.BACKEND_UNAVAILABLE);
        self.ensureShutdownFd() catch |err| return @intFromEnum(zabi.Error.fromZigError(err));

        if (!self.runtime_started) {
            ops.initRuntime() catch |err| return @intFromEnum(zabi.Error.fromZigError(err));
            self.runtime_started = true;
            self.worker_count = @max(1, sock.runtime.default_runtime.worker_count);
        }

        var listener_id: ?u64 = null;
        if (port) |p| {
            if (p != 0) {
                listener_id = ops.listen(p) catch |err| return @intFromEnum(zabi.Error.fromZigError(err));
            }
        }

        self.listen_port = if (port) |p| p else 0;
        self.listener_id = listener_id;
        self.initialized = true;
        self.shutdown_requested = false; // 当前会话已创建，清除上次关闭通知
        return @intFromEnum(zabi.Error.SUCCESS);
    }

    pub fn listen(self: *EngineLifecycle, port: u16, ops: anytype) !u64 {
        self.lockState();
        defer self.lock.unlock();

        if (self.tearing_down or self.terminal) return error.BrokenPipe;
        try self.ensureShutdownFd();
        if (!self.runtime_started) {
            try ops.initRuntime();
            self.runtime_started = true;
            self.worker_count = @max(1, sock.runtime.default_runtime.worker_count);
        }
        const listener_id = try ops.listen(port);
        self.listen_port = port;
        self.listener_id = listener_id;
        self.initialized = true;
        self.shutdown_requested = false; // 与 create 路径一致：新会话清除关闭标志
        return listener_id;
    }

    pub fn beginShutdown(self: *EngineLifecycle) bool {
        self.lockState();
        defer self.lock.unlock();
        if (self.shutdown_requested) return false;
        self.tearing_down = true;
        self.shutdown_requested = true;
        _ = self.active_polls.fetchOr(poll_shutdown_bit, .acq_rel);
        client.signalWakeFd(self.shutdown_fd);
        return true;
    }

    pub fn destroyRuntime(self: *EngineLifecycle, ops: anytype) void {
        while (true) {
            const polls = self.active_polls.load(.acquire);
            if (polls == poll_shutdown_bit) break;
            _ = linux.futex_4arg(&self.active_polls.raw, .{ .cmd = .WAIT, .private = true }, polls, null);
        }

        self.lockState();
        defer self.lock.unlock();
        if (self.runtime_started) {
            ops.closeRuntime();
            self.terminal = true;
        }
        self.initialized = false;
        self.runtime_started = false;
        self.listen_port = 0;
        self.listener_id = null;
        if (self.shutdown_fd >= 0) _ = linux.close(self.shutdown_fd);
        self.shutdown_fd = -1;
    }

    pub fn finishShutdown(self: *EngineLifecycle) void {
        self.lockState();
        defer self.lock.unlock();
        self.active_polls.store(0, .release);
        self.tearing_down = false;
    }

    pub fn isInitialized(self: *EngineLifecycle) bool {
        self.lockState();
        defer self.lock.unlock();
        return self.initialized and !self.shutdown_requested;
    }
};
