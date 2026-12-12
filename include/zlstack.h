#ifndef ZLSTACK_H
#define ZLSTACK_H

// ============================================================================
// zlstack-sdk/include/zlstack.h
// ============================================================================
// 薄封装头文件（v1.0 起）。
//
// P2 收敛决策：本头文件已不再承载独立的旧 API 声明。
// 唯一真相源是 <zstack_abi.h>（v1 ABI 契约）。
//
// 迁移路径（破坏性升级）：
//   #include <zlstack.h>    →  #include <zstack_abi.h>
//   zlstack_init(...)       →  zstack_engine_create(...)
//   zlstack_tcp_listen(...) →  zstack_tcp_listen(...)
//   zlstack_wait_events(...)→  zstack_poll(...)
//   ZLSTACK_SUCCESS         →  ZSTACK_SUCCESS
//   zlstack_error_t         →  zstack_error_t
//
// 本文件保留仅为兼容旧 #include 路径，将在新项目中通过 build 工具发出
// #include 路径重命名建议（IDE 自动 fix-it）。
//
// ============================================================================

#include <zstack_abi.h>  // v1 ABI 契约（统一真相源）

// ============================================================================
// 事件与租约契约（与 src/client.zig 实现同步，2026-10 收口）：
//
// 1) 事件类型空间（zlstack_event_t.event_type，见 <zstack_abi.h>）：
//      1=ACCEPT_READY 2=RECV_READY 3=SEND_READY 4=CLOSED
//      5=ERROR 6=CONNECTED 7=UDP_RECV 8=RESET
//    RESET(8) 独立于 ERROR(5)：RST 断连与普通错误在绑定层须分别映射。
//
// 2) ACCEPT_READY 事件：字段 listener_id_lo32（offset 4，原对齐 padding，已正式
//    命名）在交付新连接时携带 listener_id 低 32 位，供多 listener 场景路由
//    新连接；空 accept 通知与其余事件该字段为 0。
//
// 3) 零拷贝租约：zstack_recv_zerocopy / zstack_alloc_tx_buf 借出的槽位
//    在 SDK 进程内登记归属。RX 登记失败时已取出的数据无法重试，SDK 会
//    回收槽位并返回 NO_MEMORY；调用方应将本次数据视为丢失。TX 登记失败
//    会回收槽位并返回 WOULD_BLOCK，调用方可以重试分配。
//    lease_id 内嵌槽位代次 generation（bits 48-62，
//    每次复用自增）。zstack_buf_release_slice 对已跟踪 lease 校验“恰好
//    归还一次且代次匹配”，双归还/伪造/旧代迟到归还（ABA）均返回
//    ZLSTACK_ERROR_INVALID（不再静默成功）；zstack_send_commit 以 shm 槽
//    物理容量为权威长度上限（调用方自填 capacity 不作为唯一依据），
//    并校验租约归属当前 conn（跨连接冒用/双提交同样返回 INVALID）。
//
// 4) Set 语义：日志/logger/cpu_affinity/poll_timeout 为 SDK-local 真实生效；
//    zstack_set_max_connections / zstack_set_close_timeout 由 daemon 拥有，
//    v1 恒返回 ZLSTACK_CONFIG_NOT_SUPPORTED (0xFFFFFFFF)；
//    zstack_set_numa_node 返回 NOT_SUPPORTED。
//    zstack_poller_* 为真实句柄登记表，mod/del 未注册 handle 返回 BAD_FD。
// ============================================================================

#ifdef __cplusplus
extern "C" {
#endif

// P4-17: API 版本协商——调用方可在初始化前检查 ABI 版本兼容性
#define ZLSTACK_API_VERSION 1
#define ZLSTACK_SDK_VERSION 200  // v0.2.0 = 0*10000 + 2*100 + 0

// Select one provider: libzlstack_sdk is the native UDS/SHM client;
// libzlstack is the embedded runtime provider. Do not link both by default.
// test-c-sdk checks the client provider; test-c-daemon checks the embedded one.
typedef char zlstack_sdk_reset_event_check[(ZLSTACK_EVENT_RESET == 8) ? 1 : -1];

typedef void (*zstack_shutdown_cb_t)(void* user_data);
typedef void (*zstack_log_cb_t)(uint32_t level, const char* msg, void* user_data);

// Client provider is one session per process. After destroy or
// signal_shutdown, create returns ZLSTACK_ERROR_CLOSED until process restart.
zlstack_error_t zstack_engine_create(const zlstack_config_t* config);
// Stop other IPC calls and release outstanding leases and DNS queries before
// destroy. SDK poll_events and wait_for_shutdown calls may still be waiting.
// After an initialized engine is destroyed, start a new process to reconnect.
void zstack_engine_destroy(void);
uint8_t zstack_is_initialized(void);
uint8_t zstack_is_running(void);
uint32_t zstack_get_state(void);
uint32_t zstack_get_api_version(void);
uint32_t zstack_get_sdk_version(void);
// Same shutdown requirements as zstack_engine_destroy.
void zstack_signal_shutdown(void);
int32_t zstack_wait_for_shutdown(int32_t timeout_ms);
zlstack_error_t zstack_on_shutdown(zstack_shutdown_cb_t cb, void* user_data);

size_t zstack_poll_one(int32_t timeout_ms);
zlstack_error_t zstack_poll(int32_t timeout_ms);
size_t zstack_poll_on(uint16_t worker_id);
size_t zstack_poll_batch(uint32_t max_iters);
size_t zstack_drive_once(void);
size_t zstack_drive_until_event(int32_t timeout_ms);

zlstack_error_t zstack_buf_release(void* handle);
zlstack_error_t zstack_buf_release_batch(void** handles, size_t count);
uint64_t zstack_buf_pool_size(void);
uint64_t zstack_buf_pool_available(void);
uint32_t zstack_buf_capacity(void);

// 阶段二新增：零拷贝借用接收、UMEM 预分配直写与租约归还
zlstack_error_t zstack_recv_zerocopy(zlstack_conn_t conn, zlstack_buf_t* out_buf);
zlstack_error_t zstack_buf_release_slice(zlstack_buf_t* buf);
zlstack_error_t zstack_buf_release_slice_batch(zlstack_buf_t* bufs, size_t count);
zlstack_error_t zstack_alloc_tx_buf(zlstack_conn_t conn, uint32_t max_len, zlstack_buf_t* out_buf);
zlstack_error_t zstack_lend_acquire(uint32_t queue_id, zlstack_buf_t* out_buf);
zlstack_error_t zstack_lend_return(const zlstack_buf_t* buf);
// A successful commit transfers the lease. On failure, retry or release it
// with zstack_buf_release_slice (SHM) or zstack_lend_return (UMEM).
// External buffers must fit one SHM slot. Use zstack_send for larger writes.
zlstack_error_t zstack_send_commit(zlstack_conn_t conn, const zlstack_buf_t* buf);

// 阶段二新增：POSIX 语义拷贝收发（SDK 内部按 SHM 槽容量自动分片，
// 对 >2048B 载荷不再返回 INVALID）。返回已收发字节数(>=0)或负错误码。
int32_t zstack_send(zlstack_conn_t conn, const void* data, size_t len);
int32_t zstack_recv(zlstack_conn_t conn, void* buf, size_t max_len);

// Socket 门面（client provider；单前缀 zstack_*）
int32_t zstack_tcp_listen(uint16_t port, zlstack_listener_t* out_listener);
int32_t zstack_tcp_accept(zlstack_listener_t listener, zlstack_conn_t* out_conn);
int32_t zstack_tcp_connect(const char* host, uint16_t port, zlstack_conn_t* out_conn);
int32_t zstack_conn_close(zlstack_conn_t conn);

// UDP 门面（client provider）
// Close is asynchronous. A same-port bind may return WOULD_BLOCK while the
// daemon still reports the just-closed handle; retry after driving the SDK.
// A successful rebind alone does not guarantee old datagrams have drained.
int32_t zstack_udp_bind(uint16_t port, zlstack_udp_t* out_handle);
int32_t zstack_udp_close(zlstack_udp_t handle);
int32_t zstack_udp_sendto(zlstack_udp_t handle, uint32_t dst_ip, uint16_t dst_port, const void* data, size_t len);
int32_t zstack_udp_recvfrom(zlstack_udp_t handle, void* buf, size_t max_len, size_t* out_len, uint32_t* out_src_ip, uint16_t* out_src_port);
int32_t zstack_udp_sendto6(zlstack_udp_t handle, const uint8_t dst_ip6[16], uint16_t dst_port, const void* data, size_t len);
int32_t zstack_udp_recvfrom6(zlstack_udp_t handle, void* buf, size_t max_len, size_t* out_len, uint8_t out_src_ip6[16], uint16_t* out_src_port);

// DNS 门面（client provider）
zlstack_error_t zstack_dns_resolve_start(const uint8_t* name, size_t name_len, uint32_t timeout_ms, void** out_query);
zlstack_error_t zstack_dns_resolve_poll(void* query, uint8_t (*addresses)[4], size_t capacity, size_t* out_count, uint32_t* out_status);
zlstack_error_t zstack_dns_resolve_aaaa_start(const uint8_t* name, size_t name_len, uint32_t timeout_ms, void** out_query);
zlstack_error_t zstack_dns_resolve_aaaa_poll(void* query, uint8_t (*addresses)[16], size_t capacity, size_t* out_count, uint32_t* out_status);
zlstack_error_t zstack_dns_resolve_cancel(void* query);
zlstack_error_t zstack_dns_resolve_close(void* query);

// 阶段二新增：自适应混合轮询驱动器 (Poller)
typedef void* zlstack_poller_t;
zlstack_poller_t zstack_poller_create(void);
zlstack_error_t  zstack_poller_add(zlstack_poller_t poller, uint64_t handle, uint32_t events, void* user_data);
zlstack_error_t  zstack_poller_mod(zlstack_poller_t poller, uint64_t handle, uint32_t events, void* user_data);
zlstack_error_t  zstack_poller_del(zlstack_poller_t poller, uint64_t handle);
// timeout_us is one readiness wait budget across all workers. A negative value
// uses the SDK-local default set by zstack_set_poll_timeout (default: infinite).
// TCP events are process-wide; registrations select UDP readiness. A lost daemon
// session returns CONN_RESET. Destroying an in-flight Poller wakes it with CLOSED.
int32_t          zstack_poll_events(zlstack_poller_t poller, zlstack_event_t* events, int32_t max_events, int32_t timeout_us);
void             zstack_poller_destroy(zlstack_poller_t poller);

// 【P1 终态 2026-10-23】历史 "zlstack_* Native Facade" 双前缀声明块已删除。
// 全生态公开运行时 API 唯一前缀为 zstack_*（见 <zstack_abi.h>）；
// zlstack_* 仅作为 daemon↔zlcore 内部 hooks 契约符号存在
// （zlstack_reap_on / zlstack_reap_on_batch / zlstack_drive_once /
// zlstack_ipc_close_conn / __zlstack_runtime_ready），不属于用户 API。
// 迁移：zlstack_client_init → zstack_engine_create；
//       zlstack_client_destroy → zstack_engine_destroy；
//       其余同名换前缀即可。

zlstack_error_t zstack_set_log_level(uint32_t level);
zlstack_error_t zstack_set_logger(zstack_log_cb_t cb, void* user_data);
zlstack_error_t zstack_set_cpu_affinity(uint32_t cpu_id);
zlstack_error_t zstack_set_numa_node(uint32_t node_id);
uint32_t zstack_set_max_connections(uint32_t max_conns);
uint32_t zstack_set_close_timeout(uint32_t timeout_ms);
uint32_t zstack_set_poll_timeout(int32_t timeout_ms);


#ifdef __cplusplus
}
#endif

#endif // ZLSTACK_H
