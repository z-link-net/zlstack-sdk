//! 运行时配置、日志、亲和性与限制设置（Set_*）类 API 声明。
// v1 ABI Phase 5 — Set_* 类 API。
//
// 运行时配置/日志/亲和性/限制设置（单线程调用）：
//   - set_log_level: 0=err, 1=warn, 2=info, 3=debug
//   - set_logger: 自定义日志回调
//   - set_cpu_affinity: 真实绑定当前线程到 CPU（sched_setaffinity）
//   - set_numa_node: v1 返回 NOT_SUPPORTED
//   - set_max_connections: daemon-owned；v1 返回 ZLSTACK_CONFIG_NOT_SUPPORTED
//   - set_close_timeout: daemon-owned；v1 返回 ZLSTACK_CONFIG_NOT_SUPPORTED
//   - set_poll_timeout: SDK-local 默认轮询超时（毫秒）

const types = @import("types.zig");

/// 设置日志级别：0=err, 1=warn, 2=info, 3=debug
pub extern fn zstack_set_log_level(level: u32) types.zlstack_error_t;

/// 自定义日志回调类型（C ABI：void(*)(uint32_t, const char*, void*)）
/// msg 参数使用 ?[*:0]const u8（可空 NUL 终止字符串），与 client.zig 实现一致（P1-7）
pub const zstack_log_cb_t = *const fn (level: u32, msg: ?[*:0]const u8, user_data: ?*anyopaque) callconv(.c) void;

/// 设置自定义日志回调
pub extern fn zstack_set_logger(cb: ?zstack_log_cb_t, user_data: ?*anyopaque) types.zlstack_error_t;

/// 把当前工作线程绑定到指定 CPU 核心
pub extern fn zstack_set_cpu_affinity(cpu_id: u32) types.zlstack_error_t;

/// v1 不支持；返回 NOT_SUPPORTED
pub extern fn zstack_set_numa_node(node_id: u32) types.zlstack_error_t;

/// 最大连接数由 daemon 拥有；v1 返回 ZLSTACK_CONFIG_NOT_SUPPORTED
pub extern fn zstack_set_max_connections(max_conns: u32) u32;

/// 关闭超时由 daemon 拥有；v1 返回 ZLSTACK_CONFIG_NOT_SUPPORTED
pub extern fn zstack_set_close_timeout(timeout_ms: u32) u32;

/// SDK-local 默认轮询超时；返回旧值（旧值为负时返回 0）
pub extern fn zstack_set_poll_timeout(timeout_ms: c_int) u32;
