//! 零拷贝缓冲区管理（Buffer）类 API 声明。
// v1 ABI Phase 5 — Buffer 类 API。
//
// 零拷贝缓冲区管理（per-handle 1 次释放）：
//   - buf_release: 释放单个缓冲区
//   - buf_release_batch: 批量释放
//   - buf_pool_size: 池总大小（字节）
//   - buf_pool_available: 池可用条目数
//   - buf_capacity: 单个缓冲区容量（固定 2048）
//
// 线程模型：
//   - 任何线程可调用 buf_release
//   - per-handle 仍需精确调用 1 次

const types = @import("types.zig");

/// 释放一个由 zstack_buf_alloc 分配的缓冲区
/// 任何线程可调用；每个 handle 必须精确调用 1 次
pub extern fn zstack_buf_release(handle: *anyopaque) types.zlstack_error_t;

/// 批量释放多个 ZC 缓冲区（per-handle 仍需精确 1 次）
/// count=0 时立即返回 SUCCESS
pub extern fn zstack_buf_release_batch(handles: [*]*anyopaque, count: usize) types.zlstack_error_t;

/// 查询缓冲区池总大小（字节）
pub extern fn zstack_buf_pool_size() u64;

/// 查询缓冲区池当前可用条目数
pub extern fn zstack_buf_pool_available() u64;

/// 查询单个缓冲区容量（字节，固定值）
pub extern fn zstack_buf_capacity() u32;
