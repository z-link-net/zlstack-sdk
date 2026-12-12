//! 公开 ABI 类型重导出与 SDK 扩展类型定义。
// 公开类型定义。
//
// Phase 2 重构：v1 ABI 契约定义在 zstack-abi 中。
// 本文件从 zstack-abi 重新导出，确保单一真相源。
// SDK 特有的非 ABI 类型（conn_info / send_request / stats / debug 等）
// 继续保留在 zlstack 内部（不属于 v1 ABI 范围）。

const zabi = @import("zlstack_abi");

// ============================================================================
// v1 ABI 类型：从 zstack-abi re-export
// ============================================================================

/// 错误码类型（C 兼容）
pub const zlstack_error_t = zabi.error_mod.code_t;

/// 操作成功
pub const ZLSTACK_SUCCESS: zlstack_error_t = @intFromEnum(zabi.Error.SUCCESS);
/// 操作会阻塞，需要重试
pub const ZLSTACK_ERROR_WOULD_BLOCK: zlstack_error_t = @intFromEnum(zabi.Error.WOULD_BLOCK);
/// 非法的文件描述符或句柄
pub const ZLSTACK_ERROR_BAD_FD: zlstack_error_t = @intFromEnum(zabi.Error.BAD_FD);
/// 内存不足
pub const ZLSTACK_ERROR_NO_MEMORY: zlstack_error_t = @intFromEnum(zabi.Error.NO_MEMORY);
/// 参数无效
pub const ZLSTACK_ERROR_INVALID: zlstack_error_t = @intFromEnum(zabi.Error.INVALID);
/// 操作不支持
pub const ZLSTACK_ERROR_NOT_SUPPORTED: zlstack_error_t = @intFromEnum(zabi.Error.NOT_SUPPORTED);
/// 后端不可用
pub const ZLSTACK_ERROR_BACKEND_UNAVAILABLE: zlstack_error_t = @intFromEnum(zabi.Error.BACKEND_UNAVAILABLE);
/// 对端重置连接
pub const ZLSTACK_ERROR_CONN_RESET: zlstack_error_t = @intFromEnum(zabi.Error.CONN_RESET);
/// 操作或连接超时
pub const ZLSTACK_ERROR_TIMED_OUT: zlstack_error_t = @intFromEnum(zabi.Error.TIMED_OUT);
/// 连接被拒绝
pub const ZLSTACK_ERROR_CONN_REFUSED: zlstack_error_t = @intFromEnum(zabi.Error.CONN_REFUSED);
/// 地址或端口已被占用
pub const ZLSTACK_ERROR_ADDR_IN_USE: zlstack_error_t = @intFromEnum(zabi.Error.ADDR_IN_USE);
/// 连接已关闭
pub const ZLSTACK_ERROR_CLOSED: zlstack_error_t = @intFromEnum(zabi.Error.CLOSED);
/// 缓冲区空间不足
pub const ZLSTACK_ERROR_BUFFER_TOO_SMALL: zlstack_error_t = @intFromEnum(zabi.Error.BUFFER_TOO_SMALL);
/// 未知错误
pub const ZLSTACK_ERROR_UNKNOWN: zlstack_error_t = @intFromEnum(zabi.Error.UNKNOWN);

/// 通用句柄类型
pub const zlstack_handle_t = u64;
/// 监听器句柄
pub const zlstack_listener_t = u64;
/// 连接句柄
pub const zlstack_conn_t = u64;
/// UDP 句柄
pub const zlstack_udp_t = u64;

/// 事件类型完全由共享 ABI 定义，包括 reset = 8。
pub const zlstack_event_type_t = zabi.EventType;

/// 事件结构体（C ABI 兼容 64 字节）
/// 直接使用 zstack-abi 的 v1 契约 Event
pub const zlstack_event_t = zabi.Event;

/// 运行时配置结构体（C ABI 兼容 56 字节）
/// 直接使用 zstack-abi 的 v1 契约 Config
pub const zlstack_config_t = zabi.Config;

// ============================================================================
// 阶段二：零拷贝切片描述符与租约定义
// ============================================================================

pub const zlstack_buf_t = zabi.lease.ZlstackBuf;
pub const ZLSTACK_BUF_FLAG_FIN: u32 = zabi.lease.BufFlags.FIN;
pub const ZLSTACK_BUF_FLAG_RST: u32 = zabi.lease.BufFlags.RST;
pub const ZLSTACK_BUF_FLAG_LENT_UMEM: u32 = zabi.lease.BufFlags.LENT_UMEM;
pub const ZLSTACK_BUF_FLAG_PUSH_NOW: u32 = zabi.lease.BufFlags.PUSH_NOW;

// ============================================================================
// SDK 扩展类型（非 v1 ABI 范围）
// 这些是 zlstack 内部结构，不属于 v1 ABI 契约。
// 保留供 SDK 内部使用，但**禁止**出现在 v1 ABI 头文件中。
// ============================================================================

/// 连接信息结构体（Connection info）
pub const zlstack_conn_info_t = extern struct {
    local_ip: u32,
    local_port: u16,
    remote_ip: u32,
    remote_port: u16,
    bytes_sent: u64,
    bytes_recv: u64,
};

/// 批量发送请求结构体（Send request）
pub const zlstack_send_request_t = extern struct {
    conn_id: zlstack_conn_t,
    data: [*]const u8,
    len: usize,
};

/// 全局统计信息结构体（Global stats）
pub const zlstack_stats_t = extern struct {
    total_connections: u64,
    active_connections: u64,
    bytes_sent: u64,
    bytes_recv: u64,
    packets_sent: u64,
    packets_recv: u64,
};

/// 运行时 socket/accept 观测快照（append-only；struct_size 允许后续扩展）
pub const zstack_socket_stats_t = extern struct {
    struct_size: u32 = @sizeOf(@This()),
    version: u32 = 1,
    tx_partial_writes: u64 = 0,
    accept_from_control_ring: u64 = 0,
    /// 旧 SHM accept 环已移除；在已发布布局中保留为 0。
    accept_from_shm_ring: u64 = 0,
    accept_from_uds: u64 = 0,
};

/// 监听器调试信息结构体。
pub const zlstack_listener_debug_t = extern struct {
    listener_id: zlstack_listener_t,
    worker: u16,
    port: u16,
    active: u8,
    zlink_bound: u8,
    backend_queue_bound: u8,
    xskmap_registered: u8,
    ingress_ready: u8,
    last_error: i32,
};

/// AF_XDP 调试信息结构体。
pub const zlstack_af_xdp_debug_t = extern struct {
    has_info: i32,
    has_open_xsk: i32,
    bind_attempted: i32,
    bind_ok: i32,
    map_registered: i32,
    rx_ring_ready: i32,
    tx_ring_ready: i32,
    ifindex: u32,
    queue_id: u32,
    rx_entries: u32,
    tx_entries: u32,
    wakeup_count: u64,
    umem_bytes: u64,
    poll_fd_calls: u64,
    poll_fd_last_errno: u32,
    bind_last_errno: u16,
    bind_last_flags: u16,
    bind_calls: u32,
    fill_level: u64,
    comp_level: u64,
    rx_seen_packets: u64,
    rx_dropped: u64,
    tx_invalid: u64,
};
