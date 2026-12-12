//! 零拷贝借用接收、直写提交与租约管理 API 声明。
// 阶段二新增：零拷贝借用接收、直写提交与租约管理 API 声明

const types = @import("types.zig");
const zabi = @import("zlstack_abi");

pub const ZlstackBuf = zabi.ZlstackBuf;
pub const BufFlags = zabi.lease.BufFlags;

/// 零拷贝接收：直接借用协议栈 PacketBuf / UMEM 槽位切片
/// 成功时返回 0，out_buf.ptr 指向有效载荷，out_buf.len 为载荷字节数
pub extern fn zstack_recv_zerocopy(conn: types.zlstack_conn_t, out_buf: *ZlstackBuf) types.zlstack_error_t;

/// 归还单个零拷贝切片租约
pub extern fn zstack_buf_release_slice(buf: *ZlstackBuf) types.zlstack_error_t;

/// 批量归还零拷贝切片租约
pub extern fn zstack_buf_release_slice_batch(bufs: [*]ZlstackBuf, count: usize) types.zlstack_error_t;

/// 向当前连接绑定的硬件队列预分配 UMEM 发送切片
pub extern fn zstack_alloc_tx_buf(conn: types.zlstack_conn_t, max_len: u32, out_buf: *ZlstackBuf) types.zlstack_error_t;

/// 提交就地写入的发送切片，直接推入硬件 TX 环
pub extern fn zstack_send_commit(conn: types.zlstack_conn_t, buf: *const ZlstackBuf) types.zlstack_error_t;
