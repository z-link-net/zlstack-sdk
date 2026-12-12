//! zlcore 后端所需的 zlstack_* FFI 哑实现钩子。
//!
//! 从 client.zig 原样迁出。这些是内部链接期钩子，不是公开 SDK API。

const zlcore = @import("zlcore");

const sock = zlcore.impl.socket;

// ============================================================================
// zlcore 后端所需的内部 FFI 钩子哑实现
// ============================================================================
// 注意：本组 zlstack_* 符号是 daemon↔zlcore 直链接内部契约（规范实现见
// zlstack/src/abi/zlstack_hooks.zig，此处仅为 libzlstack_sdk 满足同一链接
// 要求）。它们**不是**公开 API 面；公开面统一为 zstack_* 前缀（与
// zlstack-abi/include/zstack_abi.h 声明一致），不得新增 zlstack_* 门面别名。
pub export fn __zlstack_runtime_ready() callconv(.c) bool {
    return false;
}
pub export fn zlstack_reap_on(_: u16) callconv(.c) sock.ffi.C_SocketEvent {
    return .{
        .typ = .closed,
        .conn_id = 0,
        .listener_id = 0,
        .data_ptr = null,
        .data_len = 0,
    };
}
pub export fn zlstack_reap_on_batch(_: u16, _: [*]sock.ffi.C_SocketEvent, _: usize) callconv(.c) usize {
    return 0;
}
pub export fn zlstack_drive_once() callconv(.c) usize {
    return 0;
}
pub export fn zlstack_ipc_close_conn(_: u64) callconv(.c) void {}
