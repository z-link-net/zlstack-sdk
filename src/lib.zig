//! SDK 入口模块，组合所有子模块。
// ============================================================================
// 模块入口说明
// ============================================================================
// SDK 入口模块，组合所有子模块。
//
// ============================================================================
// v1 ABI 4 类标准 API（推荐入口）
// ============================================================================
//
//   - types:        ABI 类型重导出（Handle / Error / Event / Config）
//   - lifecycle:    引擎创建/销毁/状态查询
//   - poll:         事件循环驱动（事件获取/派发）
//   - buffer:       缓冲区管理（alloc/free/acquire/release）
//   - config_set:   运行时配置/日志/亲和性
//
// 使用示例：
//   const sdk = @import("zlstack_sdk");
//   sdk.lifecycle.engine_create(...);
//   sdk.poll.drive(...);
//   sdk.buffer.acquire(...);
//
// ============================================================================
// 历史 API（v1.0 起已物理删除）
// ============================================================================
//
// P2 收敛决策：v1.0 不保留兼容代码。已被删除的旧模块（不再存在）：
//   - runtime         旧 zlstack_init/start/stop/deinit        → lifecycle
//   - tcp             旧 zlstack_tcp_listen/accept/send/recv    → zlstack-abi C API
//   - udp             旧 zlstack_udp_*                          → zlstack-abi C API
//   - observability   旧 zlstack_wait_events/reap/peek          → poll
//   - c_api           旧统一 facade                              → 各子模块直接 import
//
// 迁移路径（破坏性升级）：
//   @import("zlstack_sdk").tcp        → @import("zlstack_sdk").lifecycle
//   @import("zlstack_sdk").runtime    → @import("zlstack_sdk").lifecycle
//   @import("zlstack_sdk").udp        → zlstack-abi C API
//   @import("zlstack_sdk").observability → @import("zlstack_sdk").poll
//   @import("zlstack_sdk").c_api      → 各子模块直接 import
// ============================================================================

// ============================================================================
// v1 ABI 4 类标准 API（推荐入口）
// ============================================================================
pub const types = @import("types.zig");
pub const lifecycle = @import("lifecycle.zig");
pub const poll = @import("poll.zig");
pub const buffer = @import("buffer.zig");
pub const config_set = @import("config_set.zig");

// ============================================================================
// 阶段二新增：零拷贝与混合 Poller 接口
// ============================================================================
pub const zerocopy = @import("zerocopy.zig");
pub const poller = @import("poller.zig");

// ============================================================================
// 原生 IPC 客户端运行时导出
// ============================================================================
pub const client = @import("client.zig");

// 包含 abi drift 测试（编译时由 zig test runner 收集）
comptime {
    _ = lifecycle;
    _ = poll;
    _ = buffer;
    _ = config_set;
    _ = zerocopy;
    _ = poller;
    _ = client;
    // 引用以触发 abi_drift_test.zig 中的 test 块被注册
    _ = @import("abi_drift_test.zig");
}

