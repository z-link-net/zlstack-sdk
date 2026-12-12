//! 自适应混合轮询器（Poller）API 声明。
// 阶段二新增：自适应混合轮询驱动器 (Poller) API 声明

const types = @import("types.zig");
const zabi = @import("zlstack_abi");

pub const zlstack_poller_t = ?*anyopaque;

/// 创建自适应混合轮询实例
pub extern fn zstack_poller_create() zlstack_poller_t;

/// 注册关注的句柄及事件
pub extern fn zstack_poller_add(poller: zlstack_poller_t, handle: u64, events: u32, user_data: ?*anyopaque) types.zlstack_error_t;

/// 注销关注的句柄
pub extern fn zstack_poller_del(poller: zlstack_poller_t, handle: u64) types.zlstack_error_t;

/// 批量收割就绪事件（微秒级超时）。语义：全分片无状态收割——逐个
/// worker 等待并收割，收割范围不受 poller 登记表影响；poller 仅作
/// 为实例令牌参与非法句柄检测（null 返回 INVALID）。
pub extern fn zstack_poll_events(poller: zlstack_poller_t, events: [*]types.zlstack_event_t, max_events: i32, timeout_us: i32) i32;

/// 销毁轮询实例
pub extern fn zstack_poller_destroy(poller: zlstack_poller_t) void;
