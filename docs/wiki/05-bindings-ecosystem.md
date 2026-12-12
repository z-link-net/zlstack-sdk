# 05 多语言绑定生态

> 返回 [Wiki 总索引](../INDEX.md)

所有绑定统一包裹 `libzlstack_sdk.so` 导出的 v1 ABI `zstack_*` 符号（由 [src/client.zig](../../src/client.zig) 实现），事件空间 1–8（RESET=8 独立于 ERROR=5）。总入口：[bindings/README.md](../../bindings/README.md)；接入教程与性能矩阵：[INTEGRATION_GUIDE.md](../INTEGRATION_GUIDE.md)。

## 1. 绑定矩阵

| 语言 | 绑定实现 | FFI 方式 | 代表性示例 |
|------|----------|----------|-----------|
| **C** | [include/zlstack.h](../../include/zlstack.h) 直链 | 原生 C-ABI | `echo_server.c`（零拷贝+Poller）、`udp_echo_server.c`、`tcp_server.c`（含 [Makefile](../../bindings/c/examples/Makefile)） |
| **Rust** | [bindings/rust/src/lib.rs](../../bindings/rust/src/lib.rs)（crate `zlstack`）+ [crates/zlstack-tokio](../../bindings/rust/crates/zlstack-tokio/src/lib.rs) | `#[link]` FFI + 安全包装 | `rust_echo_server`、`tokio_echo_server`、`rust_https_server`（HTTP/2+TLS）、`rust_quic_server` |
| **Go** | [bindings/go/zlstack.go](../../bindings/go/zlstack.go)（package `zlstack`）+ [zlstacknet](../../bindings/go/zlstacknet/net.go) | cgo | `go_echo_server`、`go_https_server`、`go_quic_server`、`gin_demo`（含 sharedruntime 多进程共享）、`udp_server` |
| **Python** | [bindings/python/zlstack.py](../../bindings/python/zlstack.py) | `ctypes` | `echo_server.py`、`udp_echo_server.py`、`tcp_client.py` |
| **Node.js** | [bindings/nodejs/zlstack.js](../../bindings/nodejs/zlstack.js) | `koffi` FFI（预编译，无 native 构建） | `echo_server.js`、`udp_echo_server.js` |

## 2. 各语言要点

### 2.1 C —— 全语义基准

生命周期 → `zstack_tcp_listen/accept` → `zstack_poller_add` → `zstack_poll_events` 分发 → 零拷贝收发。其余绑定的行为基准（分片、租约、错误映射）均以此为准。

### 2.2 Rust —— RAII 与 Tokio 双 crate

- `zlstack` crate：`ZlBuffer`（RX 借用，`Deref<[u8]>`）、`TxBuffer`（`set_len + commit`）、`Poller`、`ZlStream/ZlListener`、`ZlstackEngine`（全局单例管理），全部 `Drop` 自动归还；
- `zlstack-tokio` crate：标准 `AsyncRead/AsyncWrite` 实现的 `TcpListener/TcpStream`（含 `OwnedReadHalf/OwnedWriteHalf` 拆分），可直接挂 Hyper/Axum/Tonic；`ZlstackUdpSocket` 实现 `quinn::AsyncUdpSocket`，QUIC 直连大页环；
- `build.rs` 负责 `libzlstack_sdk.so` 链接路径解析。

### 2.3 Go —— 一行替换接入标准库生态

- `zlstack`：cgo 封装，`ErrWouldBlock` 哨兵错误 + `IsWouldBlock()`；`RxBuffer/TxBuffer` 带 `runtime.SetFinalizer` 兜底归还（显式 `Release()` 仍推荐，保证槽位及时复用）；
- `zlstacknet`：实现 `net.Listener / net.Conn / net.PacketConn`，内置全局 reactor 线程统一 `poll_events` 分发（`Listen(port)`、`ListenPacket(port)`）；`http.Server`、Gin、Echo、gRPC-Go 零改造跑在 AF_XDP 上；
- `sharedruntime`（gin_demo 内）：演示多 Go 进程共享一个 listener runtime 的 host/client 模式。

### 2.4 Python —— ctypes 快速接入

`Zlstack` 类封装全量 API；`send()` 对 >2048B 自动分段；`poll_events` 返回结构体数组；默认库路径回退到 `zig-out/lib/libzlstack_sdk.so`。受 CPython GIL 限制吞吐约 6k QPS（见性能矩阵），适合脚本/原型/运维工具。

### 2.5 Node.js —— koffi 协作式事件循环

`setImmediate` 协作式驱动 poller 循环（单线程），错误码常量与事件常量全量映射；优雅关闭走 `signal_shutdown + waitForShutdown`。

## 3. 统一动态配置 config.json

所有示例共享仓库根 [config.json](../../config.json)，免重编译切换协议与端口：

```json
{ "udp_port": 9000, "workers": 1,
  "tls": { "enabled": false, "cert_file": "...", "key_file": "..." } }
```

默认 TLS 关闭；TCP 端口使用各语言互不冲突的内置默认值（C 8081 / Python 8082 / Node 8083 / Go 8084 / Rust 8085），可用 `PORT` 覆盖。

解析优先级（四级）：**环境变量**（`PORT=8080 TLS_ENABLED=false`）→ **命令行参数**（`./server -c cfg.json` 或 `./server 8080`）→ **配置文件回溯探测**（当前目录、`../`、`../../`）→ **内置兜底**。

## 4. 实测性能速览（HTTP/1.1 单流 · 100 并发）

摘自 [INTEGRATION_GUIDE.md §一](../INTEGRATION_GUIDE.md)，SUT 为 100G AF_XDP 链路，zlbench 发压：

| 栈 | 平均 QPS | 相对原生 Zig |
|----|---------|--------------|
| Zig 原生（基准） | ~45,000 | 100% |
| Rust 原生 Poller | 30,383（峰值 37,291） | 67.5%~82.8% |
| C 零拷贝 | 14,856 | 33.0% |
| Go zlstacknet HTTP/1.1 | 14,566 | 32.4% |
| Rust tokio+rustls | 11,264 | 37.3% |
| Go HTTP/2+TLS（10 流复用） | **41,842（峰值 58,820）** | **89.5%** |
| Node.js koffi | 6,126 | — |
| Python ctypes | 5,938 | — |
| UDP 数据报极限 | 24,128 PPS（231.63 Mbps） | — |

结论：多路复用（HTTP/2+TLS）下 CGO/FFI 跨界开销被均摊，Go 可达原生 89.5%；HTTP/3/QUIC 基座经 `zstack_udp_*` 对全部语言打通。

## 5. 能力对齐清单

- [x] 统一 C-ABI 核心（`libzlstack_sdk.so` / `zlstack.h`）
- [x] HugePage 2048B 槽位安全切片保护（5 语言全覆盖）
- [x] 自适应 Poller 多路复用（ACCEPT/RECV/UDP_RECV/CLOSED 等事件分发）
- [x] TCP/HTTP 零拷贝接收与提交
- [x] UDP 原生无锁收发（QUIC 基座）
- [x] 无特权容器运行（挂载 `/var/run/zlstack.sock` + `/dev/hugepages`）

## 6. 契约同步门禁

绑定层不靠人工记忆保持同步——[scripts/ci_gate.sh](../../scripts/ci_gate.sh) 的 GATE 4–7 对 Rust/Go/Python/Node.js 逐一做静态契约断言（如 Node.js 必须存在 `listener_id_lo32: 'uint32_t'`、`EVENT_RESET = 8`，且禁止已删除字段 `reserved_0` 回潮），并做加载级 smoke（详见 [06 构建、测试与 CI](06-build-and-testing.md)）。
