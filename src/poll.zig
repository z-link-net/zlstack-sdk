//! v1 ABI 事件循环驱动（Poll）类 API 声明。
// v1 ABI Phase 5 — Poll 类 API。
//
// 事件循环驱动入口（单线程调用）：
//   - poll_one: 单次驱动（带 timeout）
//   - poll:     阻塞驱动直到 signal_shutdown
//   - poll_on:  在指定 worker 上单次驱动
//   - poll_batch: 批量驱动 N 次 poll_one
//   - drive_once: 非阻塞刷新
//   - drive_until_event: 驱动直到产出事件或超时
//
// 返回 size_t（事件数），符合 C ABI 习惯。
// 出错时返回 0（v1 简化：不通过本类 API 报告错误）。

const types = @import("types.zig");

/// 驱动一次事件循环迭代（单线程版，遍历所有 shard）
/// 返回本轮产出并发布到 completion 的事件数
pub extern fn zstack_poll_one(timeout_ms: c_int) usize;

/// 阻塞驱动事件循环直到 signal_shutdown 被调用
/// timeout_ms < 0 表示无限等待
/// 返回 SUCCESS 或错误码
pub extern fn zstack_poll(timeout_ms: c_int) types.zlstack_error_t;

/// 在指定 worker 上单次驱动（用于精细调度）
/// worker_id 超出范围时立即返回 0
pub extern fn zstack_poll_on(worker_id: u16) usize;

/// 批量驱动：连续 N 次 zstack_poll_one，发布到 completion
/// 返回累计事件数；max_iters 限定最大迭代次数（防饥饿）
pub extern fn zstack_poll_batch(max_iters: u32) usize;

/// 触发一次非阻塞的"驱动+发布"周期（不等事件）
/// 用于把后台 batch 的事件主动刷新到 completion
pub extern fn zstack_drive_once() usize;

/// 驱动事件循环直到至少产出一个事件或超时
/// 返回产出事件数，0 表示超时未产出
pub extern fn zstack_drive_until_event(timeout_ms: c_int) usize;
