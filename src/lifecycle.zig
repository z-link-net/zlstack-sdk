//! v1 ABI 生命周期（Lifecycle）类 API 声明。
// v1 ABI Phase 5 — Lifecycle 类 API。
//
// 仅声明。libzlstack 提供这些 C ABI 符号。
//
// 线程模型（与 zstack_abi.h 一致）：
//   - 全部为单线程调用（init/teardown）
//   - 重复创建会返回 ZLSTACK_ERROR_BACKEND_UNAVAILABLE（映射自 AlreadyExists）

const types = @import("types.zig");

/// 创建并初始化 zlstack 引擎（v1：进程内只能创建 1 个）
///
/// 内部会分配运行时数据结构，但不会启动事件循环。
/// config 为 null 时使用 zlstack 默认配置。
///
/// 返回 SUCCESS 或 BACKEND_UNAVAILABLE（已存在）。
pub extern fn zstack_engine_create(config: ?*const types.zlstack_config_t) types.zlstack_error_t;

/// 销毁 zlstack 引擎并释放所有资源
///
/// 必须在所有连接/监听器已关闭后调用。
pub extern fn zstack_engine_destroy() void;

/// 查询引擎是否已初始化
/// 返回 1 表示已初始化，0 表示未初始化
pub extern fn zstack_is_initialized() u8;

/// 查询引擎事件循环是否在运行
/// 返回 1 表示正在运行，0 表示已停止
pub extern fn zstack_is_running() u8;

/// 查询引擎当前生命周期状态
/// 返回 0=uninitialized, 1=initializing, 2=ready, 3=failed, 4=shutting_down
pub extern fn zstack_get_state() u32;

/// 异步发送关闭信号，事件循环在下一次 poll 后会优雅退出
pub extern fn zstack_signal_shutdown() void;

/// 阻塞等待关闭信号（最多 timeout_ms 毫秒）
/// 返回 0=已收到信号, 1=超时未收到, 负数=错误码
pub extern fn zstack_wait_for_shutdown(timeout_ms: c_int) i32;

/// 关闭回调类型（C ABI：void(*)(void*)）
pub const zstack_shutdown_cb_t = *const fn (user_data: *anyopaque) callconv(.c) void;

/// 注册关闭回调（v1: 只支持 1 个全局回调）
pub extern fn zstack_on_shutdown(cb: ?zstack_shutdown_cb_t, user_data: ?*anyopaque) types.zlstack_error_t;
