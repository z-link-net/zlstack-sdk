//! SDK ABI 漂移检查，这些声明必须保持与提供者实现无关。

const std = @import("std");
const testing = std.testing;
const zabi = @import("zlstack_abi");
const types = @import("types.zig");
const lifecycle = @import("lifecycle.zig");
const poll = @import("poll.zig");
const buffer = @import("buffer.zig");
const config_set = @import("config_set.zig");

test "abi_drift: SDK is declaration-only and imports no implementation module" {
    comptime {
        if (@hasDecl(@import("root"), "zig_api")) {
            @compileError("SDK must not expose zig_api");
        }
    }
    comptime {
        if (!@hasDecl(lifecycle, "zstack_engine_create") or
            !@hasDecl(poll, "zstack_poll_one") or
            !@hasDecl(buffer, "zstack_buf_capacity") or
            !@hasDecl(config_set, "zstack_set_logger"))
        {
            @compileError("SDK declarations are incomplete");
        }
    }
}

test "drift: SDK error codes match zstack_abi" {
    try testing.expectEqual(@intFromEnum(zabi.Error.SUCCESS), types.ZLSTACK_SUCCESS);
    try testing.expectEqual(@intFromEnum(zabi.Error.WOULD_BLOCK), types.ZLSTACK_ERROR_WOULD_BLOCK);
    try testing.expectEqual(@intFromEnum(zabi.Error.BAD_FD), types.ZLSTACK_ERROR_BAD_FD);
    try testing.expectEqual(@intFromEnum(zabi.Error.NO_MEMORY), types.ZLSTACK_ERROR_NO_MEMORY);
    try testing.expectEqual(@intFromEnum(zabi.Error.INVALID), types.ZLSTACK_ERROR_INVALID);
    try testing.expectEqual(@intFromEnum(zabi.Error.NOT_SUPPORTED), types.ZLSTACK_ERROR_NOT_SUPPORTED);
    try testing.expectEqual(@intFromEnum(zabi.Error.BACKEND_UNAVAILABLE), types.ZLSTACK_ERROR_BACKEND_UNAVAILABLE);
    try testing.expectEqual(@intFromEnum(zabi.Error.CONN_RESET), types.ZLSTACK_ERROR_CONN_RESET);
    try testing.expectEqual(@intFromEnum(zabi.Error.TIMED_OUT), types.ZLSTACK_ERROR_TIMED_OUT);
    try testing.expectEqual(@intFromEnum(zabi.Error.CONN_REFUSED), types.ZLSTACK_ERROR_CONN_REFUSED);
    try testing.expectEqual(@intFromEnum(zabi.Error.ADDR_IN_USE), types.ZLSTACK_ERROR_ADDR_IN_USE);
    try testing.expectEqual(@intFromEnum(zabi.Error.CLOSED), types.ZLSTACK_ERROR_CLOSED);
    try testing.expectEqual(@intFromEnum(zabi.Error.BUFFER_TOO_SMALL), types.ZLSTACK_ERROR_BUFFER_TOO_SMALL);
    try testing.expectEqual(@intFromEnum(zabi.Error.UNKNOWN), types.ZLSTACK_ERROR_UNKNOWN);
}

test "drift: SDK handles and structs use the ABI types" {
    try testing.expectEqual(@as(usize, 8), @sizeOf(types.zlstack_handle_t));
    try testing.expectEqual(@sizeOf(zabi.Event), @sizeOf(types.zlstack_event_t));
    try testing.expectEqual(@sizeOf(zabi.Config), @sizeOf(types.zlstack_config_t));
    try testing.expectEqual(@offsetOf(zabi.Event, "event_type"), @offsetOf(types.zlstack_event_t, "event_type"));
    try testing.expectEqual(@offsetOf(zabi.Config, "workers"), @offsetOf(types.zlstack_config_t, "workers"));
}

test "drift: socket stats struct is append-only and 40 bytes" {
    try testing.expectEqual(@as(usize, 40), zabi.contract.layouts.SocketStats);
    try testing.expectEqual(zabi.contract.layouts.SocketStats, @sizeOf(types.zstack_socket_stats_t));
    try testing.expectEqual(@as(usize, 0), @offsetOf(types.zstack_socket_stats_t, "struct_size"));
    try testing.expectEqual(@as(usize, 4), @offsetOf(types.zstack_socket_stats_t, "version"));
    try testing.expectEqual(@as(usize, 8), @offsetOf(types.zstack_socket_stats_t, "tx_partial_writes"));
    try testing.expectEqual(@as(usize, 16), @offsetOf(types.zstack_socket_stats_t, "accept_from_control_ring"));
    try testing.expectEqual(@as(usize, 24), @offsetOf(types.zstack_socket_stats_t, "accept_from_shm_ring"));
    try testing.expectEqual(@as(usize, 32), @offsetOf(types.zstack_socket_stats_t, "accept_from_uds"));
}

test "drift: SDK event type aliases ABI including reset" {
    try testing.expectEqual(zabi.EventType, types.zlstack_event_type_t);
    try testing.expectEqual(@as(c_int, 8), @intFromEnum(types.zlstack_event_type_t.reset));
}

test "drift: Phase 2 zero-copy and poller declarations exist and sizes match" {
    const zerocopy = @import("zerocopy.zig");
    const poller = @import("poller.zig");

    // 函数声明校验
    comptime {
        if (!@hasDecl(zerocopy, "zstack_recv_zerocopy") or
            !@hasDecl(zerocopy, "zstack_buf_release_slice") or
            !@hasDecl(zerocopy, "zstack_alloc_tx_buf") or
            !@hasDecl(zerocopy, "zstack_send_commit") or
            !@hasDecl(poller, "zstack_poller_create") or
            !@hasDecl(poller, "zstack_poll_events"))
        {
            @compileError("Phase 2 SDK declarations are incomplete");
        }
    }

    // 结构体大小对齐校验（ZlstackBuf 32B）
    try testing.expectEqual(@as(usize, 32), @sizeOf(zerocopy.ZlstackBuf));
    try testing.expectEqual(@as(usize, 32), @sizeOf(zabi.ZlstackBuf));
}
