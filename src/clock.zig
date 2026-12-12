//! SDK 轮询路径共享的单调时钟辅助函数。
const std = @import("std");
const linux = std.os.linux;

pub fn monoNowNs() i64 {
    var ts: std.os.linux.timespec = undefined;
    _ = std.os.linux.clock_gettime(std.os.linux.CLOCK.MONOTONIC, &ts);
    const sec = if (@hasField(std.os.linux.timespec, "sec")) ts.sec else ts.tv_sec;
    const nsec = if (@hasField(std.os.linux.timespec, "nsec")) ts.nsec else ts.tv_nsec;
    return @as(i64, @intCast(sec)) * 1_000_000_000 + @as(i64, @intCast(nsec));
}

pub fn remainingPollTime(deadline: i64) linux.timespec {
    const ns = @max(deadline - monoNowNs(), 0);
    return .{
        .sec = @intCast(@divTrunc(ns, std.time.ns_per_s)),
        .nsec = @intCast(@mod(ns, std.time.ns_per_s)),
    };
}
