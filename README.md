# ZLStack SDK

> 状态：CURRENT（2026-12-21 源码核查）。`src/` 21 个 `.zig`、3,615 行；顶层测试 41 项命名 + 1 项匿名
>（静态声明数）；C ABI 导出 60 个 `zstack_*`（`include/zlstack.h` 59 项 `zstack_*`/`zl_*` 原型 + 元数据入口）；Wiki 16 页。

📚 完整文档索引见 **[docs/index.md](docs/index.md)**（Repo Wiki：Home 首页 / 架构 / API 参考 / 零拷贝租约 / 绑定生态 / 构建与 CI / 运行时环境 / 部署运维 / 排错指南 / 源码导读 / POSIX 迁移 / 术语表与 FAQ / 版本演进 / Envoy Filter）

🖼 **架构图**：[docs/archify/zlstack-sdk-architecture.html](docs/archify/zlstack-sdk-architecture.html)

**zlstack 用户态网络栈的多语言 SDK** — 包含原生 client 实现（UDS/SHM 连接 zlstackd）与跨语言绑定。

zlstack-sdk 提供两个角色：

- **client provider（现状主路径）**：`src/` 下的实现模块共同导出 60 个 `zstack_*` v1 ABI 符号，经 zlcore 通过 UDS 控制面 + HugePage SHM 数据面与 zlstackd daemon 协作，编译为 `libzlstack_sdk.so`；
- **声明层（历史形态保留）**：`lifecycle/poll/buffer/config_set/zerocopy/poller` 等模块为 `extern fn` 声明，供内嵌 provider（链接 `libzlstack`）场景复用。

SDK 依赖 `zlstack-abi`（类型/错误码/事件契约真相源）与 `zlcore`（IPC/SHM 运行时基座）。

## 架构

```
zlstack-sdk/
├── src/                    # Zig 实现 + 声明模块
│   ├── lib.zig             # 模块入口
│   ├── client.zig          # 主路径实现：引擎生命周期、TCP 门面、零拷贝收发、send/recv（29 个导出）
│   ├── legacy_abi.zig      # Legacy 驱动 + 缓冲归还/查询（11 个导出）
│   ├── dns_ops.zig         # DNS 异步解析（6 个导出）
│   ├── udp_ops.zig         # UDP 绑定/收发，含 v6（6 个导出）
│   ├── poll_runtime.zig    # Poller 与事件轮询（6 个导出）
│   ├── logging.zig         # 日志级别与日志回调（2 个导出）
│   ├── engine_lifecycle.zig / ffi_hooks.zig / clock.zig / spinlock.zig  # 内部辅助（不导出符号）
│   ├── types.zig           # ABI 类型重导出 + SDK 扩展类型（conn_info, stats, debug）
│   ├── lifecycle.zig       # extern fn 声明：引擎生命周期（create/destroy/state/shutdown）
│   ├── poll.zig            # extern fn 声明：事件循环驱动
│   ├── buffer.zig          # extern fn 声明：缓冲管理
│   ├── config_set.zig      # extern fn 声明：运行时配置
│   ├── zerocopy.zig        # extern fn 声明：零拷贝借用/提交接口
│   ├── poller.zig          # extern fn 声明：混合轮询驱动器
│   └── abi_drift_test.zig  # 编译期漂移检测
├── include/
│   └── zlstack.h           # C 头文件（59 个函数声明 + 回调类型；真相源为 zstack_abi.h）
├── docs/
│   └── INTEGRATION_GUIDE.md # 外部应用接入指南（Go / Rust / 容器化 / 调优）
├── bindings/               # 统一多语言绑定与示例 (Single Source of Truth)
│   ├── c/examples/         # C 语言原生零拷贝与 TCP 示例
│   ├── rust/               # Rust safe RAII SDK (crate: zlstack)
│   │   ├── crates/         # 运行时扩展 (zlstack-tokio)
│   │   └── examples/       # rust_echo_server, rust_https_server, tcp_client
│   ├── go/                 # Go 语言 SDK (package: zlstack)
│   │   ├── zlstacknet/     # 标准库网络适配层 (net.Listener / net.Conn)
│   │   └── examples/       # go_echo_server, go_https_server, gin_demo, udp_server
│   ├── python/             # Python ctypes 绑定与 examples
│   └── nodejs/             # Node.js 绑定与 examples
└── tests/
    ├── c_link_smoke.c      # C 链接验证
    └── c_abi_smoke.c       # C ABI 编译期验证
```

## 依赖关系

```
zlstack-sdk
  ├── src/ 实现模块（client / legacy_abi / dns_ops / udp_ops / poll_runtime / logging）
  │     └── zlcore（UDS/SHM 运行时基座）
  └── zlstack-abi（编译时类型/错误码/事件契约依赖）

---- 产物 ----
libzlstack_sdk.so（client provider，运行时连接 zlstackd）
  与内嵌 provider libzlstack 二选一链接，不要同时链两者
```

## 构建

```bash
zig build                      # 构建 libzlstack_sdk.so
zig build test                 # 运行 Zig 测试+漂移检测
zig build -Dzlstack-lib-dir=/path/to/libzlstack test-c  # C 链接测试
zig build -Dzlstack-lib-dir=/path/to/libzlstack example-c  # C 示例
bash scripts/ci_gate.sh        # 9 道门禁（符号面/多语言绑定/Envoy）
```

CI 已配置 [.github/workflows/ci.yml](.github/workflows/ci.yml)；HTTP/1.1、HTTP/2、HTTP/3 的
跨语言互操作为**手动专项矩阵**（不在默认 CI 路径），用例位于 [tests/http_interop/](tests/http_interop/)，
运行方式与依赖（`go` / `cargo` / `node` / Python `h2`、`aioquic`）见
[tests/http_interop/README.md](tests/http_interop/README.md)。

产物：

- `zig-out/lib/libzlstack_sdk.so`
- `zig-out/include/zlstack.h`
- `zig-out/include/zstack_abi.h`

## C API 速览

```c
#include <zlstack.h>   // 薄封装，真相源为 <zstack_abi.h>

// 生命周期
zlstack_config_t cfg = ZLSTACK_CONFIG_DEFAULT;
cfg.workers = 4;
zstack_engine_create(&cfg);
zstack_is_initialized();  // → 1

// 轮询
zstack_poll_one(100);     // 单次轮询，100ms 超时
zstack_poll(1000);        // 阻塞直到关闭信号

// 零拷贝借用/提交（租约校验：双归还/跨连接冒用返回 INVALID）
zstack_recv_zerocopy(conn, &rx_buf);
zstack_buf_release_slice(&rx_buf);

// 缓冲
zstack_buf_capacity();    // → SHM 槽位容量
zstack_buf_pool_available();

// Socket 统计快照（struct_size 由被调方写入）
zstack_socket_stats_t st;
zstack_get_socket_stats(&st);

// 配置（set_* 返回旧值；client 模式实际生效权在 daemon）
zstack_set_log_level(3);  // debug

// 关闭
zstack_signal_shutdown();
zstack_wait_for_shutdown(5000);
zstack_engine_destroy();
```

## 多语言绑定与示范生态

| 语言        | 绑定实现                     | 示范应用 (Examples)                                            | 说明                                                                                           |
| ----------- | ---------------------------- | -------------------------------------------------------------- | ---------------------------------------------------------------------------------------------- |
| **C**       | `include/zlstack.h`          | `echo_server.c`<br>`udp_echo_server.c`<br>`tcp_server.c`       | 原生 C-ABI、Poller 事件分发、HugePage 零拷贝收发、UDP 原生环（提供 Makefile）                  |
| **Rust**    | `bindings/rust/src/lib.rs`   | `rust_echo_server`<br>`tokio_echo_server`<br>`udp_echo_server` | Safe RAII Buffer/Lease + `crates/zlstack-tokio`（Tokio 驱动，示例覆盖 HTTP/2 + TLS 1.3）       |
| **Go**      | `bindings/go/zlstack.go`     | `go_echo_server`<br>`udp_echo_server`<br>`gin_demo`            | Cgo 封装 + `zlstacknet` 标准网络包（实现 `net.Listener`/`net.Conn`，示例覆盖 HTTP/2 与 HTTPS） |
| **Python**  | `bindings/python/zlstack.py` | `echo_server.py`<br>`udp_echo_server.py`                       | `ctypes` 原生绑定、2048 字节自动分段切片保护、Poller 异步事件循环                              |
| **Node.js** | `bindings/nodejs/zlstack.js` | `echo_server.js`<br>`udp_echo_server.js`                       | 现代 `koffi` FFI 封装、单线程协作式 `setImmediate` 事件循环、优雅关闭                          |

所有绑定统一包裹 v1 ABI 的 `zstack_*` 导出（由 `src/` 下多个实现模块共同提供），事件类型空间 1-8（RESET=8 独立于 ERROR=5）。各绑定提供 `sendWithProgress`：遇背压时保留已提交前缀并返回 `bytesWritten`，由调用方续发剩余部分。完整运行指引请参阅各目录下的 README 及 [bindings/README.md](bindings/README.md)。

## 外部应用接入指南（Go / Rust / C / Python / Node.js）

完整系统拓扑、跨语言 HTTP 互操作矩阵、容器化部署与微服务示例详见独立接入指南：  
👉 **[第三方语言与外部项目接入指南（docs/INTEGRATION_GUIDE.md）](docs/INTEGRATION_GUIDE.md)**

### 接入设计原则

调用方通过适配层替换监听/连接入口，原有语言生态的标准库服务可直接复用；
适配层只做接口映射与分片保护，不改变业务代码的调用语义。

### 1. Go 语言快速接入

通过 `zlstacknet` 替换标准库 `net.Listen`，可让标准库 `http.Server`、Gin、Echo 或 gRPC 运行在 AF_XDP 用户态网络栈上（兼容性需按框架与版本验证）：

```go
package main

import (
    "net/http"
    "zlstack/zlstacknet" // 引入标准网络适配层
)

func main() {
    // 将 net.Listen 替换为 zlstacknet.Listen
    ln, err := zlstacknet.Listen("tcp", ":8443")
    if err != nil { panic(err) }
    defer ln.Close()

    server := &http.Server{Handler: myMux}
    // 原样调用 ServeTLS，Go 标准库自动启用 HTTP/2 和 TLS 1.3
    server.ServeTLS(ln, "certs/server.crt", "certs/server.key")
}
```

### 2. Rust 语言快速接入

通过 `zlstack-tokio` 暴露标准的 `AsyncRead` 与 `AsyncWrite`，可直接对接 Axum、Hyper、Tonic (gRPC) 或纯 Tokio 服务：

```rust
use zlstack_tokio::TcpListener;
use tokio::io::{AsyncReadExt, AsyncWriteExt};

#[tokio::main]
async fn main() -> Result<(), Box<dyn std::error::Error>> {
    let listener = TcpListener::bind("0.0.0.0:8080").await?;
    loop {
        let (mut stream, _) = listener.accept().await?;
        tokio::spawn(async move {
            let mut buf = [0u8; 2048];
            while let Ok(n) = stream.read(&mut buf).await {
                if n == 0 { break; }
                let _ = stream.write_all(&buf[..n]).await;
            }
        });
    }
}
```

### 3. 生产环境接入模式

业务进程以**非特权普通用户（Unprivileged）**身份运行，无需 root 权限或操作 eBPF。只需在宿主机常驻 `zlstackd` 服务，业务容器挂载 UDS 与大页共享内存：

```bash
docker run -d \
  -v /var/run/zlstack.sock:/var/run/zlstack.sock \
  -v /dev/hugepages:/dev/hugepages \
  my-app:latest
```

## 声明模块（内嵌 provider 场景）

除 `client.zig`（实现体）外，下列模块为 `extern fn` 声明，内嵌模式下链接时由 `libzlstack` 提供实现：

| 模块       | 函数数 | 说明                                                                                     |
| ---------- | ------ | ---------------------------------------------------------------------------------------- |
| lifecycle  | 8      | create, destroy, state, shutdown                                                         |
| poll       | 6      | poll_one, poll, poll_on, poll_batch, drive_once, drive_until_event                       |
| buffer     | 5      | release, release_batch, pool_size, pool_available, capacity                              |
| config_set | 7      | log_level, logger, cpu_affinity, numa_node, max_connections, close_timeout, poll_timeout |
| zerocopy   | 5      | recv_zerocopy, alloc_tx_buf, send_commit, release_slice(\_batch)                         |
| poller     | 5      | poller_create/add/mod/del/destroy                                                        |
| types      | —      | 类型重导出（来自 zlstack-abi）+ SDK 扩展类型                                             |

## 扩展类型

SDK 额外定义了以下类型（不在 zlstack-abi 中）：

| 类型                       | 说明                                  |
| -------------------------- | ------------------------------------- |
| `zlstack_conn_info_t`      | 连接信息（本地/远程 IP:端口、字节数） |
| `zlstack_send_request_t`   | 批量发送请求                          |
| `zlstack_stats_t`          | 全局统计（连接数、字节数、包数）      |
| `zlstack_listener_debug_t` | 监听器调试状态                        |
| `zlstack_af_xdp_debug_t`   | AF_XDP 调试状态                       |

## 漂移检测

编译期自动验证 Zig 和 C 类型布局一致：

- `@sizeOf` / `@offsetOf` 断言（Zig 端）
- `static_assert` + `__builtin_offsetof`（C 端）
- 错误码值、事件类型值一致性检查

## 相关项目

- [zlstack-abi](../zlstack-abi/) — v1 ABI 契约层（类型定义源）
- [zlstack](../zlstack/) — 用户态网络栈运行时（实现提供者）
- [zlcore](../zlcore/) — 通用运行时基座
- [zlwebserver](../zlwebserver/) — HTTP 服务器

## 许可证

Apache License 2.0
