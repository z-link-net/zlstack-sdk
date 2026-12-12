# 03 C ABI 契约与 API 参考

> 返回 [Wiki 总索引](../INDEX.md)
>
> 状态：CURRENT（2026-12-11 源码核查）。`src/` 20 个 `.zig`、3,595 行；顶层测试 40 项命名
> + 1 项匿名（静态声明数）；导出函数 60 个（`pub export fn zstack_*`，源码实测）。

## 1. 真相源与薄封装

v1 ABI 的唯一真相源是 [zstack_abi.h](../../../zlstack-abi/include/zstack_abi.h)（zlstack-abi 仓库）；[include/zlstack.h](../../include/zlstack.h) 自 v1.0 起仅为兼容旧 `#include` 路径的**薄封装**（`#include <zstack_abi.h>` + 契约注释 + 补充声明）。构建时两个头文件一并安装到 `zig-out/include/`。

`zlstack.h` 头部注释固化了四条同步契约（与 `src/client.zig` 实现 2026-10 收口）：

1. 事件类型空间 1–8，RESET=8 独立于 ERROR=5；
2. ACCEPT_READY 事件 `listener_id_lo32`（offset 4，原对齐 padding 正式命名）携带 listener 低 32 位用于多 listener 路由，空通知与其余事件为 0；
3. 零拷贝租约校验语义（双归还/伪造/旧代归还返回 `ZLSTACK_ERROR_INVALID`；`send_commit` 以 SHM 槽物理容量为权威长度上限）；
4. set_* 返回旧值、poller 为真实句柄登记表（未注册 handle 的 mod/del 返回 `BAD_FD`）。

## 2. 核心类型（全部 re-export 自 zlstack-abi）

[src/types.zig](../../src/types.zig) 不再自定义 ABI 类型，全部重导出：

| 类型 | 底层 | 说明 |
|------|------|------|
| `zlstack_error_t` | `zabi.error_mod.code_t` | 错误码（负值，见 §3） |
| `zlstack_handle_t / listener_t / conn_t / udp_t` | `u64` | 8 字节通用句柄 |
| `zlstack_event_type_t` | `zabi.EventType` | 事件枚举（含 reset=8） |
| `zlstack_event_t` | `zabi.Event` | **64 字节**事件结构体 |
| `zlstack_config_t` | `zabi.Config` | **56 字节**配置结构体 |
| `zlstack_buf_t` | `zabi.lease.ZlstackBuf` | **32 字节**零拷贝切片描述符 |

### 2.1 zlstack_config_t（56B）

```
workers: u16 = 1            port: u16 = 0
max_connections: u32 = 65536   buffer_size: u32 = 2048
rx_batch_size: u32 = 64        tx_batch_size: u32 = 64
close_timeout_ms: u32 = 10000  reserved: [4]u64 = {0}
```

C 端提供 `ZLSTACK_CONFIG_DEFAULT` 初始化宏。`buffer_size=2048` 即 SHM 单槽容量，是所有"超长载荷"语义的基准。

### 2.2 zlstack_event_t（64B）

```
event_type(u32)  listener_id_lo32(u32)  conn_id(u64)  data_len(u64)  data(*const u8)  reserved([8]u32)
```

### 2.3 zlstack_buf_t（32B）

```
ptr(*u8)  len(u32)  capacity(u32)  lease_id(u64)  flags(u32)  reserved(u32)
```

`flags` 位定义（与 `ZlstackBuf`/`BufFlags` 一致，Rust `sys` 模块同源）：

| 位 | 宏 | 语义 |
|----|----|------|
| `1<<0` | `ZLSTACK_BUF_FLAG_FIN` | 对端 FIN（recv_zerocopy 空读时置位，`len=0`） |
| `1<<1` | `ZLSTACK_BUF_FLAG_RST` | 连接 RST |
| `1<<2` | `ZLSTACK_BUF_FLAG_LENT_UMEM` | 切片来自 UMEM 借出 |
| `1<<3` | `ZLSTACK_BUF_FLAG_PUSH_NOW` | 提交时立即推 TX 环（否则可批量） |

## 3. 错误码表（值冻结，不得重排）

| 名称 | 值 | 含义 |
|------|-----|------|
| `ZLSTACK_SUCCESS` | 0 | 成功 |
| `ZLSTACK_ERROR_WOULD_BLOCK` | -1 | 会阻塞，需重试 |
| `ZLSTACK_ERROR_BAD_FD` | -2 | 非法句柄/未注册 |
| `ZLSTACK_ERROR_NO_MEMORY` | -3 | 内存不足 |
| `ZLSTACK_ERROR_INVALID` | -4 | 参数无效/租约校验失败 |
| `ZLSTACK_ERROR_NOT_SUPPORTED` | -5 | 操作不支持 |
| `ZLSTACK_ERROR_BACKEND_UNAVAILABLE` | -6 | 后端不可用（含引擎重复创建） |
| `ZLSTACK_ERROR_CONN_RESET` | -7 | 对端重置 |
| `ZLSTACK_ERROR_TIMED_OUT` | -8 | 超时 |
| `ZLSTACK_ERROR_CONN_REFUSED` | -9 | 连接被拒 |
| `ZLSTACK_ERROR_ADDR_IN_USE` | -10 | 端口占用 |
| `ZLSTACK_ERROR_CLOSED` | -11 | 已关闭 |
| `ZLSTACK_ERROR_BUFFER_TOO_SMALL` | -12 | 缓冲不足/超长 |
| `ZLSTACK_ERROR_UNKNOWN` | -99 | 未知 |

## 4. 公开 API 面（60 个 `zstack_*` 导出，按类别）

实现体已从单一 `client.zig` 拆分为多模块。导出分布（源码实测）：

| 模块 | 导出数 | 内容 |
|------|--------|------|
| [client.zig](../../src/client.zig) | 29 | 引擎生命周期、TCP 门面、零拷贝收发、send/recv、部分配置 setter |
| [legacy_abi.zig](../../src/legacy_abi.zig) | 11 | Legacy 驱动 6 项 + 缓冲归还/查询 5 项 |
| [dns_ops.zig](../../src/dns_ops.zig) | 6 | DNS 解析 start/poll/cancel/close（含 AAAA） |
| [udp_ops.zig](../../src/udp_ops.zig) | 6 | UDP 绑定/关闭/收发（含 v6） |
| [poll_runtime.zig](../../src/poll_runtime.zig) | 6 | Poller create/destroy/add/mod/del + poll_events |
| [logging.zig](../../src/logging.zig) | 2 | `set_log_level` / `set_logger` |

[engine_lifecycle.zig](../../src/engine_lifecycle.zig)、[ffi_hooks.zig](../../src/ffi_hooks.zig)、
[clock.zig](../../src/clock.zig)、[spinlock.zig](../../src/spinlock.zig) 为内部辅助模块（不导出符号）。
Zig 侧 `extern fn` 声明仍可见于 [lifecycle](../../src/lifecycle.zig) / [poll](../../src/poll.zig) /
[buffer](../../src/buffer.zig) / [config_set](../../src/config_set.zig) / [zerocopy](../../src/zerocopy.zig) / [poller](../../src/poller.zig)。
从 `socket(2)/epoll(7)` 迁移的调用对照见 [12 POSIX 迁移](12-posix-migration.md)，代码定位见 [11 源码导读](11-source-code-map.md)。

> 计数口径：下文章节按类别合计 60，与 `grep -rhoE "pub export fn zstack_" src` 去重后的 60 项一致；
> `include/zlstack.h` 目前声明 59 项（`zstack_get_socket_stats` 只在 `zstack_abi.h` 声明），
> 该差集由 CI 门禁 GATE 3 以头文件 → 导出表的方向校验，不反向约束。

### 4.1 生命周期（10）

| 函数 | 语义 |
|------|------|
| `zstack_engine_create(config)` | 进程内单例；重复创建返回 `BACKEND_UNAVAILABLE`；config.port>0 时同步 listen |
| `zstack_engine_destroy()` | 唤醒并等待正在执行的 `zstack_poll_events` 退出，再清理会话和 Poller。回调每次会话关闭触发一次 |
| `zstack_is_initialized()` | 1/0 |
| `zstack_is_running()` | 会话就绪且未收到关闭信号 |
| `zstack_get_state()` | 0 未初始化，2 会话就绪，4 正在关闭、已关闭或断连 |
| `zstack_get_api_version()` | ABI 版本（=1，build option 注入） |
| `zstack_get_sdk_version()` | SDK 版本编码（0.2.0 → 200） |
| `zstack_signal_shutdown()` | 置位 + eventfd 唤醒 + 触发 destroy |
| `zstack_wait_for_shutdown(timeout_ms)` | 阻塞等待；返回 0=已收到 / 1=超时；<0 无限等 |
| `zstack_on_shutdown(cb, ud)` | v1 仅 1 个全局回调，teardown 完成后触发 |

关闭前先停止其他 IPC 调用，归还未提交的租约并关闭 DNS 查询。等待
`zstack_wait_for_shutdown` 的线程和正在执行 `zstack_poll_events` 的线程可以由关闭唤醒。
已经初始化的 SDK 会话关闭或断连后，需启动新进程才能连接。
关闭时会释放本地 socket、epoll 和 eventfd。仍有调用方持有租约或 DNS 查询时，
SDK 会记录未结数量，并保留本地映射至进程退出。

### 4.2 Socket 门面（10）

| 函数 | 语义 |
|------|------|
| `zstack_tcp_listen(port, out_listener)` | 全分片监听，产出 listener 句柄 |
| `zstack_tcp_accept(listener, out_conn)` | 单连接 accept |
| `zstack_tcp_connect(host, port, out_conn)` | client 出站；空串/超长（>253）host 返回 `INVALID` |
| `zstack_conn_close(conn)` | conn=0 返回 `BAD_FD` |
| `zstack_udp_bind(port, out_handle)` / `zstack_udp_close(handle)` | UDP 环开关 |
| `zstack_udp_sendto(handle, dst_ip, dst_port, data, len)` | dst_ip 为 u32（网络序 IPv4，各绑定提供 ip↔int 工具函数） |
| `zstack_udp_recvfrom(handle, buf, max_len, out_len, out_src_ip, out_src_port)` | 源地址参数可传 NULL 省略 |
| `zstack_udp_sendto6` / `zstack_udp_recvfrom6` | IPv6 版本，地址以 16 字节数组传入/返回 |

### 4.3 零拷贝与 POSIX 收发（9）

| 函数 | 语义 |
|------|------|
| `zstack_recv_zerocopy(conn, out_buf)` | 借用 RX 槽切片；对端 FIN 空读时返回 `len=0, flags=FIN`；租约登记见 [04 零拷贝与租约](04-zerocopy-lease.md) |
| `zstack_buf_release_slice(buf)` / `_batch(bufs, count)` | 归还借用切片（批模式回报首个非法项错误，合法项照常释放） |
| `zstack_alloc_tx_buf(conn, max_len, out_buf)` | 预留 TX 槽直写空间；`max_len > 槽容量` 返回 `INVALID`；池满 `WOULD_BLOCK` |
| `zstack_send_commit(conn, buf)` | 提交 TX 切片入 SHM TX 环；`lease_id==0` 时降级为外部内存拷贝路径 |
| `zstack_send(conn, data, len)` | **POSIX 阻塞语义**：内部按槽容量自动分片循环，返回已发送字节数或负错误码；仅在 0 字节会阻塞时报 `WOULD_BLOCK` |
| `zstack_recv(conn, buf, max_len)` | POSIX 拷贝接收，与零拷贝借用互补 |
| `zstack_buf_release(handle)` / `_batch(handles, count)` | 遗留 handle 归还路径（daemon RX 事件 `ev.data` 伪指针），由 zlcore 引用计数守护 |

### 4.4 Poller 多路复用（6）

| 函数 | 语义 |
|------|------|
| `zstack_poller_create()` | 产出实例令牌，注册进全局表（上限 64，表满返回 NULL） |
| `zstack_poller_add / mod / del(poller, handle, events, ud)` | 真实登记表；mod/del 未注册 handle 返回 `BAD_FD` |
| `zstack_poll_events(poller, events, max_events, timeout_us)` | 所有分片共享一次等待预算。TCP 使用进程级事件流，UDP 使用 Poller 的注册表。返回事件数，断连返回 `CONN_RESET` |
| `zstack_poller_destroy(poller)` | 原子注销并唤醒该实例的阻塞轮询，轮询返回 `CLOSED`。重复销毁无副作用 |

多个 Poller 竞争消费同一进程的 TCP 事件。同一事件由一次收割取得。旧 daemon 缺少
SHM accept 环时仍可使用同步 UDS accept，该兼容路径沿用控制面超时。
Poller 在 worker 和 UDP 之间轮转。首遍限制每个来源的收割数量，遍历各来源后再用剩余
容量收割仍有积压的 worker。UDP 注册也按上次交付位置轮转。

### 4.5 事件循环驱动 Legacy（6）

`zstack_poll_one / poll / poll_on(worker_id) / poll_batch(max_iters) / drive_once / drive_until_event` — v1 简化契约：出错返回 0，不通过本类 API 报告错误。

### 4.6 运行时配置（7）+ 缓冲查询（3）

| 函数 | 返回 |
|------|------|
| `zstack_set_log_level(level)` | SUCCESS（记录意图，运行时过滤权在 daemon） |
| `zstack_set_logger(cb, ud)` | SUCCESS；cb 签名 `void(*)(uint32_t, const char*, void*)` |
| `zstack_set_cpu_affinity / set_numa_node` | SUCCESS（意图记录） |
| `zstack_set_max_connections(m)` | **旧值** |
| `zstack_set_close_timeout(t)` | **旧值** |
| `zstack_set_poll_timeout(t)` | **旧值** |
| `zstack_buf_pool_size / pool_available / capacity` | 池总字节 / 可用条目数 / 单槽容量（SHM 协商值，典型 2048） |

### 4.7 DNS 异步解析（6）

`zstack_dns_resolve_start / poll / cancel / close` 与 AAAA 版本
`zstack_dns_resolve_aaaa_start / aaaa_poll`（[dns_ops.zig](../../src/dns_ops.zig)）：
`start` 返回查询句柄，`poll` 非阻塞取结果，`cancel` 释放未完成查询，`close` 释放查询上下文。

### 4.8 Lend 直写（2）

`zstack_lend_acquire / zstack_lend_return`（[client.zig](../../src/client.zig)）：直接借用
daemon UMEM chunk 写入 TX 数据，借出池耗尽时上层应回退 `zstack_send`。

### 4.9 Socket 统计快照（1）

`zstack_get_socket_stats(out)`（[client.zig](../../src/client.zig)）：填充
`zstack_socket_stats_t`（40 字节，`struct_size` + `version` + `tx_partial_writes` +
`accept_from_control_ring` / `accept_from_shm_ring` / `accept_from_uds`）。
`struct_size` 由被调方写入、`version` 从 1 起，用于以后只追加字段的扩展；`out = NULL`
返回 `INVALID`。

## 5. SDK 扩展类型（非 v1 ABI）

types.zig 另定义 5 个 SDK 内部类型，**禁止出现在 v1 ABI 头文件**中：

| 类型 | 用途 |
|------|------|
| `zlstack_conn_info_t` | 连接五元组 + 收发字节数 |
| `zlstack_send_request_t` | 批量发送请求项 |
| `zlstack_stats_t` | 全局统计（连接/字节/包） |
| `zlstack_listener_debug_t` | listener 状态位（zlink bound / xskmap registered / ingress ready…） |
| `zlstack_af_xdp_debug_t` | AF_XDP 深度调试（ring 水位、wakeup 计数、bind errno 等） |

## 6. 历史 API 迁移（破坏性，v1.0 起无兼容层）

| 旧 | 新 |
|----|-----|
| `#include <zlstack.h>` 独立声明 | `#include <zstack_abi.h>`（zlstack.h 变薄封装） |
| `zlstack_init(...)` | `zstack_engine_create(...)` |
| `zlstack_tcp_listen(...)` | `zstack_tcp_listen(...)` |
| `zlstack_wait_events(...)` | `zstack_poll(...)` |
| `ZLSTACK_SUCCESS`（旧枚举） | 同名值冻结（见 §3） |
| `zlstack_client_init / destroy` | `zstack_engine_create / destroy` |
| 其余 `zlstack_*` 门面 | 同名换前缀 `zstack_*` |

## 7. 版本协商

调用方可在初始化前检查 `zstack_get_api_version()`（ABI 主版本）与 `zstack_get_sdk_version()`（min 补丁级），头文件宏 `ZLSTACK_API_VERSION=1`、`ZLSTACK_SDK_VERSION=200` 与之对应；三者均源自 build option 单一真相源。
