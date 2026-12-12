//! SDK 日志级别、日志回调与日志发射。
//!
//! 从 client.zig 原样迁出；所有日志全局量在此处作为进程级唯一实例集中维护。

const std = @import("std");
const zabi = @import("zlstack_abi");
const types = @import("types.zig");

const LogCallback = *const fn (u32, ?[*:0]const u8, ?*anyopaque) callconv(.c) void;

var g_log_level = std.atomic.Value(u32).init(2);
var g_log_cb_addr = std.atomic.Value(usize).init(0);
var g_log_cb_ud_addr = std.atomic.Value(usize).init(0);

pub fn emitLog(level: u32, comptime fmt: []const u8, args: anytype) void {
    if (level > g_log_level.load(.monotonic)) return;
    const cb_addr = g_log_cb_addr.load(.acquire);
    if (cb_addr != 0) {
        var buf: [1024]u8 = undefined;
        const msg = std.fmt.bufPrintZ(&buf, fmt, args) catch return;
        const cb: LogCallback = @ptrFromInt(cb_addr);
        const ud_addr = g_log_cb_ud_addr.load(.acquire);
        const ud: ?*anyopaque = if (ud_addr == 0) null else @ptrFromInt(ud_addr);
        cb(level, msg.ptr, ud);
        return;
    }
    switch (level) {
        0 => std.log.err(fmt, args),
        1 => std.log.warn(fmt, args),
        2 => std.log.info(fmt, args),
        else => std.log.debug(fmt, args),
    }
}

pub export fn zstack_set_log_level(level: u32) callconv(.c) types.zlstack_error_t {
    if (level > 3) return @intFromEnum(zabi.Error.INVALID);
    const old = g_log_level.swap(level, .acq_rel);
    emitLog(2, "zlstack-sdk: log level {d} -> {d}", .{ old, level });
    return @intFromEnum(zabi.Error.SUCCESS);
}
pub export fn zstack_set_logger(cb: ?*const fn (u32, ?[*:0]const u8, ?*anyopaque) callconv(.c) void, user_data: ?*anyopaque) callconv(.c) types.zlstack_error_t {
    g_log_cb_addr.store(if (cb) |f| @intFromPtr(f) else 0, .release);
    g_log_cb_ud_addr.store(if (user_data) |p| @intFromPtr(p) else 0, .release);
    return @intFromEnum(zabi.Error.SUCCESS);
}
