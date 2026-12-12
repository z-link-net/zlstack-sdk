//! zlstack SDK 客户端的遗留 v1 ABI 轮询与缓冲区符号。
//!
//! 从 client.zig 原样迁出。

const zabi = @import("zlstack_abi");
const types = @import("types.zig");
const zlcore = @import("zlcore");
const client = @import("client.zig");

const sock = zlcore.impl.socket;

// ============================================================================
// 6. 遗留 v1 ABI 轮询与缓冲区符号
// ============================================================================

pub export fn zstack_poll_one(timeout_ms: i32) callconv(.c) usize {
    if (!client.g_engine.isInitialized()) return 0;
    return sock.waitOn(0, timeout_ms) catch 0;
}
pub export fn zstack_poll(timeout_ms: i32) callconv(.c) types.zlstack_error_t {
    _ = zstack_poll_one(timeout_ms);
    return @intFromEnum(zabi.Error.SUCCESS);
}
pub export fn zstack_poll_on(worker_id: u16) callconv(.c) usize {
    if (!client.g_engine.isInitialized()) return 0;
    return sock.waitOn(worker_id, 0) catch 0;
}
pub export fn zstack_poll_batch(max_iters: u32) callconv(.c) usize {
    _ = max_iters;
    return zstack_poll_one(0);
}
pub export fn zstack_drive_once() callconv(.c) usize {
    return zstack_poll_one(0);
}
pub export fn zstack_drive_until_event(timeout_ms: i32) callconv(.c) usize {
    return zstack_poll_one(timeout_ms);
}
/// 遗留 handle 归还路径（daemon RX 事件 ev.data 产出的伪指针 handle）。
/// 这些槽位由 daemon 直接借出、未经 SDK slice 登记表，安全性由 zlcore
/// 引用计数（归零才回 free-stack，重复释放对 0 计数为 no-op）守护。
pub export fn zstack_buf_release(handle: *anyopaque) callconv(.c) types.zlstack_error_t {
    sock.releaseZcBuffer(handle);
    return @intFromEnum(zabi.Error.SUCCESS);
}
pub export fn zstack_buf_release_batch(handles: ?[*]*anyopaque, count: usize) callconv(.c) types.zlstack_error_t {
    const h = handles orelse return @intFromEnum(zabi.Error.INVALID);
    for (h[0..count]) |handle| {
        sock.releaseZcBuffer(handle);
    }
    return @intFromEnum(zabi.Error.SUCCESS);
}
pub export fn zstack_buf_pool_size() callconv(.c) u64 {
    return if (sock.shm.default_context.pool_header) |hdr| hdr.buffer_count * sock.shm.default_context.buffer_size else 0;
}
pub export fn zstack_buf_pool_available() callconv(.c) u64 {
    return if (sock.shm.default_context.pool_header) |hdr| hdr.buffer_count else 0;
}
pub export fn zstack_buf_capacity() callconv(.c) u32 {
    return sock.shm.default_context.buffer_size;
}
