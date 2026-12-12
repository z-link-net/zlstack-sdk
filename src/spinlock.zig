//! SDK 注册表使用的小型原子自旋锁。
const std = @import("std");

var yield_failures = std.atomic.Value(u64).init(0);

pub fn acquireSpinLock(m: *std.atomic.Mutex) void {
    var spins: usize = 0;
    while (!m.tryLock()) {
        if (spins < 1024) {
            spins += 1;
            std.atomic.spinLoopHint();
        } else {
            std.Thread.yield() catch {
                _ = yield_failures.fetchAdd(1, .monotonic);
            };
            spins = 0;
        }
    }
}
