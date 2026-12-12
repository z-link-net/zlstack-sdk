# 10 绑定层 API 映射速查（Rust / Go）

> 返回 [Wiki 总索引](../INDEX.md)

本页给出 C ABI（[03 API 参考](03-api-reference.md)）到 Rust / Go 本仓绑定的逐项映射与惯用法差异，供跨语言移植与自研绑定时对照。Python/Node.js 为直译式封装，方法名与 C 蛇形一一对应（camelCase 化），不再单列。

## 1. 包装风格总对比

| 维度 | C | Rust（crate `zlstack`） | Go（package `zlstack`） |
|------|---|------------------------|--------------------------|
| 错误 | 负错误码返回值 | `Result<T, i32>`（`sys::ZLSTACK_ERROR_*` 常量） | `error`（`ZlError` 携带操作名与码；`ErrWouldBlock` 哨兵 + `IsWouldBlock()`） |
| 输出参数 | `T* out` | 返回元组/`Result<T>` | 多返回值 `(T, error)` |
| 句柄 | `u64` typedef | `u64`（`ZlStream/ZlListener` 包装所有权） | `uint64` |
| 租约 | 手工 `release_slice` | `ZlBuffer/TxBuffer` 的 `Drop` 自动归还 | `RxBuffer/TxBuffer.Release()` + `runtime.SetFinalizer` 兜底 |
| 引擎生命周期 | `engine_create/destroy` | `ZlstackEngine::init`（RAII，`Drop` 销毁） | `ClientInit/ClientDestroy`（另有 `engineDestroyed` 原子标志防 Release 竞态） |

## 2. C → Rust 映射（`ZlstackEngine` 关联函数为主）

| C ABI | Rust API |
|-------|----------|
| `zstack_engine_create/destroy` | `ZlstackEngine::init(&Config)?` / `Drop` |
| `zstack_get_api/sdk_version` | `ZlstackEngine::get_api_version() / get_sdk_version()` |
| `zstack_tcp_listen / connect / conn_close` | `listen(port)?` / `connect(host, port)?` / `close(conn)` |
| `zstack_recv_zerocopy` | `recv_zerocopy(conn)? → Option<ZlBuffer>`（`None`=EOF；`Some` 离开作用域自动归还） |
| `zstack_alloc_tx_buf / send_commit` | `alloc_tx_buf(conn, len)? → TxBuffer`（`set_len` + `Drop` 或显式 `commit`） |
| `zstack_send / recv` | `send(conn, &[u8])?` / `recv(conn, &mut [u8])? → usize` |
| `zstack_udp_bind/close/sendto/recvfrom` | `udp_bind/udp_close/udp_sendto/udp_recvfrom → (usize, u32, u16)` |
| `zstack_poller_* / poll_events` | `poller_create()? / poller_add(...)` |
| `zstack_wait_for_shutdown` | `wait_for_shutdown(ms) → Ok(())/Err(1 超时)` |
| `zstack_set_*` | `set_log_level / set_max_connections / set_close_timeout / set_poll_timeout / set_cpu_affinity / set_numa_node`（P1-5 补齐，语义同 C：set 返回旧值） |
| 事件/标志常量 | `sys::ZLSTACK_EVENT_*`（1–8 含 `ZLSTACK_EVENT_RESET=8`）、`sys::ZLSTACK_BUF_FLAG_*` |

**zlstack-tokio 层**（异步生态入口，不再直面 C 语义）：`TcpListener::bind` / `accept`、`TcpStream`（`AsyncRead/AsyncWrite`，`split` 为 `ReadHalf/WriteHalf`，`into_split` 为 Owned 半部）、`ZlstackUdpSocket`（实现 `quinn::AsyncUdpSocket`，QUIC 直用）。

## 3. C → Go 映射（package 级函数）

| C ABI | Go API |
|-------|--------|
| `zstack_engine_create/destroy` | `ClientInit(*Config) error` / `ClientDestroy()` |
| `zstack_is_initialized / get_state / get_api_version / get_sdk_version` | `IsInitialized() bool` / `GetState() uint32` / `GetApiVersion() / GetSdkVersion() uint32` |
| `zstack_wait_for_shutdown / on_shutdown / signal_shutdown` | `WaitForShutdown(ms) int32` / `OnShutdown(func(interface{})) error` / `SignalShutdown()` |
| `zstack_tcp_listen / accept / connect / conn_close` | `TcpListen/TcpAccept/TcpConnect/ConnClose → (uint64, error)` |
| `zstack_recv_zerocopy` | `RecvZeroCopy(conn) (*RxBuffer, error)`（EOF → `ErrClosed`；`Bytes()/Len()/Release()`） |
| `zstack_alloc_tx_buf / send_commit` | `AllocTxBuf(conn, maxLen) (*TxBuffer, error)`（`SetLen + Commit`，或 `Release` 放弃） |
| `zstack_send` | `Send(conn, data) error`（绑定内循环续发前缀）；`SendPartial → (int, error)` 暴露 POSIX 部分写 |
| `zstack_udp_*` | `UdpBind/UdpClose/UdpSendTo/UdpRecvFrom → (n, srcIP, srcPort, err)` |
| `zstack_poller_* / poll_events` | `NewPoller(maxEvents) (*Poller, error)`（`Add/Mod/Del/PollEvents/Destroy`，Finalizer 兜底） |
| `zstack_set_*` | `SetLogLevel/SetMaxConnections/SetCloseTimeout/SetPollTimeout`（P1-5 补齐） |

**zlstacknet 层**（标准库适配，HTTP/gRPC 框架零改造入口）：`Listen(port) → net.Listener`、`Conn`（`Read/Write/Deadline` 全套 `net.Conn`）、`ListenPacket(port) → net.PacketConn`；内部单 reactor goroutine 统一 `poll_events` 并按 conn/listener 分发唤醒。

## 4. 移植纪律

- 新增 C ABI 表面后，五套绑定须同步补齐并在 `ci_gate.sh` GATE 4–7 增断言（v0.2.0 曾一次性补齐 Go/Rust/Node 缺失的生命周期与配置 API，映射表以上即为当前对齐基线）；
- 语义收口原则：**分片、租约校验、背压续发**属于 SDK 本体（`zstack_send` 等），绑定层只做惯用法转换，不得重复实现（避免行为漂移，见 [04 §5](04-zerocopy-lease.md#5-posix-拷贝路径与分片)）；
- EOF 表达差异：C=`len=0+FLAG_FIN`、Go=`ErrClosed`、Rust=`Ok(None)`、Python=`(SUCCESS, b"")`、Node=`data.length==0` —— 跨语言框架适配层须统一归一化。
