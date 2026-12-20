//! SDK 客户端行为测试（配置/统计面，从 client_test.zig 拆出以守行数上限）。
const std = @import("std");
const zabi = @import("zlstack_abi");
const types = @import("types.zig");
const client = @import("client.zig");

test "config: daemon-owned setters are not silently accepted" {
    try std.testing.expectEqual(zabi.contract.config.not_supported, client.zstack_set_max_connections(1024));
    try std.testing.expectEqual(zabi.contract.config.not_supported, client.zstack_set_close_timeout(1234));
    try std.testing.expectEqual(@as(c_int, -5), client.zstack_set_numa_node(0));
}

test "config: log level, logger, and poll timeout are SDK-local" {
    const Counter = struct {
        var calls: u32 = 0;
        pub fn cb(_: u32, _: ?[*:0]const u8, user_data: ?*anyopaque) callconv(.c) void {
            const ptr: *u32 = @ptrCast(@alignCast(user_data.?));
            ptr.* += 1;
        }
    };
    var calls: u32 = 0;
    try std.testing.expectEqual(@as(c_int, 0), client.zstack_set_logger(Counter.cb, &calls));
    try std.testing.expectEqual(@as(c_int, 0), client.zstack_set_log_level(2));
    try std.testing.expect(calls >= 1);
    try std.testing.expectEqual(@as(c_int, -4), client.zstack_set_log_level(9));
    try std.testing.expectEqual(@as(c_int, 0), client.zstack_set_logger(null, null));

    const old = client.zstack_set_poll_timeout(25);
    _ = old;
    try std.testing.expectEqual(@as(u32, 25), client.zstack_set_poll_timeout(-1));
    _ = client.zstack_set_log_level(2);
}

test "stats: socket stats snapshot reports accept layers and partial writes" {
    var stats: types.zstack_socket_stats_t = undefined;
    try std.testing.expectEqual(@as(c_int, 0), client.zstack_get_socket_stats(&stats));
    try std.testing.expectEqual(@as(u32, @sizeOf(types.zstack_socket_stats_t)), stats.struct_size);
    try std.testing.expectEqual(@as(u32, 1), stats.version);
    _ = stats.tx_partial_writes;
    _ = stats.accept_from_control_ring;
    _ = stats.accept_from_shm_ring;
    _ = stats.accept_from_uds;
    try std.testing.expectEqual(@as(c_int, -4), client.zstack_get_socket_stats(null));
}
