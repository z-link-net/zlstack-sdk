# zlstack-sdk 第三方语言与外部项目接入指南

> **文档标识**：`CURRENT`  
> **适用版本**：zlstack v1.0+ / zlstack-sdk v0.1.0+  
> **接入方式**：通过各语言绑定接入 zlstack SDK；Go 侧提供 `zlstacknet` 适配标准库接口；具体兼容性与迁移成本需按语言/框架版本评估。  
> **支持语言**：**Go**、**Rust**、**C**、**Python**、**Node.js**。

---

## 目录

- [一、多语言全协议栈性能实测矩阵（HTTP/1.1、HTTP/2、HTTP/3 + TLS 1.3）](#一多语言全协议栈性能实测矩阵http11http2http3--tls-13)
- [二、接入架构与运行原理](#二接入架构与运行原理)
- [三、Go 语言项目接入](#三go-语言项目接入)
  - [1. 依赖配置](#1-依赖配置)
  - [2. 标准库 http.Server (含 HTTP/2 + TLS)](#2-标准库-httpserver-含-http2--tls)
  - [3. Gin / Echo 等主流 Web 框架](#3-gin--echo-等主流-web-框架)
  - [4. gRPC-Go 微服务接入](#4-grpc-go-微服务接入)
  - [5. UDP 套接字接入](#5-udp-套接字接入)
  - [6. 编译与打包](#6-编译与打包)
- [四、Rust 语言项目接入](#四rust-语言项目接入)
  - [1. 依赖配置](#1-依赖配置-1)
  - [2. 原生 Tokio 异步网络服务](#2-原生-tokio-异步网络服务)
  - [3. Axum / Hyper 框架接入](#3-axum--hyper-框架接入)
  - [4. Tonic (Rust gRPC) 接入](#4-tonic-rust-grpc-接入)
  - [5. 原生 Poller 零拷贝模式](#5-原生-poller-零拷贝模式)
  - [6. 编译与运行](#6-编译与运行)
- [五、C 语言项目接入](#五c-语言项目接入)
  - [1. 引入头文件与链接](#1-引入头文件与链接)
  - [2. TCP / HTTP 零拷贝服务端](#2-tcp--http-零拷贝服务端)
  - [3. UDP 原生环收发](#3-udp-原生环收发)
  - [4. Makefile 构建示范](#4-makefile-构建示范)
- [六、Python 语言项目接入](#六python-语言项目接入)
  - [1. 引入与引擎初始化](#1-引入与引擎初始化)
  - [2. TCP / HTTP 服务端示范](#2-tcp--http-服务端示范)
  - [3. UDP 服务端示范](#3-udp-服务端示范)
  - [4. 运行与验证](#4-运行与验证)
- [七、Node.js 语言项目接入](#七nodejs-语言项目接入)
  - [1. 依赖配置 (koffi)](#1-依赖配置-koffi)
  - [2. TCP / HTTP 服务端示范](#2-tcp--http-服务端示范-1)
  - [3. UDP 服务端示范](#3-udp-服务端示范-1)
  - [4. 协作式事件驱动机制](#4-协作式事件驱动机制)
- [八、统一动态配置管理（零代码硬编码与协议切换）](#八统一动态配置管理零代码硬编码与协议切换)
  - [1. 统一 config.json 规范](#1-统一-configjson-规范)
  - [2. 四级优先级动态解析机制](#2-四级优先级动态解析机制)
  - [3. 多协议与端口切换实战（免改代码）](#3-多协议与端口切换实战免改代码)
  - [4. 各语言生态集成规范与示例](#4-各语言生态集成规范与示例)
- [九、生产环境部署与云原生容器化](#九生产环境部署与云原生容器化)
  - [1. 物理机 / 虚拟机 Systemd 部署](#1-物理机--虚拟机-systemd-部署)
  - [2. Docker / K8s 容器化接入（非特权模式）](#2-docker--k8s-容器化接入非特权模式)
- [十、性能调优与常见排错](#十性能调优与常见排错)

---

## 一、多语言全协议栈性能实测矩阵（HTTP/1.1、HTTP/2、HTTP/3 + TLS 1.3）

> **实测环境**：SUT `192.168.2.148` (AF_XDP `ens16f1` 双向 100G 链路) | 发压机 GEN1 `192.168.2.31` | 压测引擎 `/usr/local/bin/zlbench`。

### 1. 性能实测总览表

| 语言生态 | 运行架构 / 适配层 | 协议与安全 | 并发连接 / 流数 | 实测平均 QPS | 峰值 QPS | 完成请求数 | 失败率 | P50 延迟 | P99 延迟 | 性能相对基准 |
| :--- | :--- | :--- | :--- | :--- | :--- | :--- | :--- | :--- | :--- | :--- |
| **Zig (原生)** | `zlwebserver` 原生数据面 | HTTP/1.1 明文 | 100 conns / 1 stream | **~45,000** | 48,000 | 450,000 | 0.00% | 2.1 ms | 5.2 ms | 原生基准 (100%) |
| **Zig (原生)** | `zlwebserver` + TLS 1.3 | HTTP/1.1 + TLS | 100 conns / 1 stream | **~38,000** | 41,000 | 380,000 | 0.00% | 2.8 ms | 7.4 ms | 原生基准 (100%) |
| **Zig (原生)** | `zlwebserver` + TLS 1.3 | HTTP/2 + TLS | 100 conns / 10 streams | **~65,000** | 70,000 | 650,000 | 0.00% | 11.2 ms | 31.0 ms | 原生基准 (100%) |
| **Zig (原生)** | `zlwebserver` + QUIC | HTTP/3 + TLS 1.3 | 100 conns / 10 streams | **~75,000** | 82,000 | 750,000 | 0.00% | 9.8 ms | 28.5 ms | 原生基准 (100%) |
| **Rust** | `zlstack` 原生 Poller RAII | HTTP/1.1 明文 | 100 conns / 1 stream | **30,383** | **37,291** | 151,915 | 0.00% | 2.9 ms | 9.3 ms | **原生的 67.5%~82.8%** |
| **Rust** | `zlstack-tokio` + `rustls` | HTTP/1.1 + TLS | 100 conns / 1 stream | **11,264** | **14,192** | 56,324 | 0.00% | 8.4 ms | 14.0 ms | 原生的 37.3% |
| **Rust** | `zlstack-tokio` + `h2` | HTTP/2 + TLS | 30 conns / 5 streams | **12,201** | 13,500 | 122,016 | 0.00% | 3.3 ms | 11.0 ms | 单核 Tokio 驱动 |
| **Go** | `zlstacknet` + Go 标准库 | HTTP/1.1 明文 | 100 conns / 1 stream | **14,566** | 15,200 | 145,662 | 0.00% | 6.8 ms | 10.0 ms | 原生的 32.4% |
| **Go** | `zlstacknet` + `ServeTLS` | HTTP/1.1 + TLS | 100 conns / 1 stream | **10,019** | **11,355** | 50,097 | 0.00% | 3.5 ms | 9.7 ms | 原生的 29.8% |
| **Go** | `zlstacknet` + `ServeTLS` | HTTP/2 + TLS | 100 conns / 10 streams | **41,842** | **58,820** | 209,212 | 0.00% | 20.0 ms | 65.0 ms | **原生的 89.5%** |
| **C** | `zlstack.h` 原生 Zero-Copy | HTTP/1.1 明文 | 100 conns / 1 stream | **14,856** | **15,733** | 74,281 | 0.00% | 6.5 ms | 11.0 ms | 原生的 33.0% |
| **Node.js** | `zlstack.js` (`koffi` FFI) | HTTP/1.1 明文 | 100 conns / 1 stream | **6,126** | **10,926** | 30,631 | 0.00% | 7.0 ms | 24.0 ms | V8 单线程事件循环 |
| **Python** | `zlstack.py` (`ctypes`) | HTTP/1.1 明文 | 100 conns / 1 stream | **5,938** | **6,773** | 29,691 | 0.00% | 16.0 ms | 22.0 ms | CPython GIL 解释执行 |
| **所有语言** | `zstack_udp_*` 原生 SHM 环 | UDP 数据报 | 4 发送线程打流 | **24,128 PPS** | 32,000 PPS | 120,832 pkts | 0.00% | <1.0 ms | 1.8 ms | **231.63 Mbps**（实测） |

### 2. 关键性能与架构结论
1. **多路复用（HTTP/2+TLS）下 Go 接入实测**：Go 语言基于 `zlstacknet` 在 1000 并发流下测得 5.88 万 QPS，约为原生 Zig 的 89.5%（口径见上表；样本与机器配置有限，不代表所有负载）。
2. **Rust 原生 Poller 实测**：基于 Rust RAII 租约与直接 Poller 驱动，测得 3.73 万 QPS（P50 2.9ms）；与内核 epoll 栈的对比需按同口径基准复测（上表未包含同机 epoll 对照）。
3. **HTTP/3 / QUIC 接入能力**：通过导出的 `zstack_udp_bind / sendto / recvfrom`，各语言可接入 `quic-go`、`quinn`、`picoquic` 等上层协议库；实际互通与性能需按各库版本验证。

---

## 二、接入架构与运行原理

外部应用采用**非特权客户端模式（Unprivileged Client Mode）**接入 `zlstack` 生态。业务进程不需要 root 特权，也不直接操作 eBPF 或网卡硬件，所有流量通过物理大页共享内存（HugePage SHM）与本地 UDS 控制面与常驻守护进程 `zlstackd` 协作。

```
                +------------------------------------+
                |       宿主机环境 (Host OS)          |
                |                                    |
                |  systemd: zlstack.service          |
                |  [常驻守护进程: zlstackd]            |
                |  - 管理物理网卡 AF_XDP (如 ens16f1) |
                |  - 独占大页内存 HugePages (/dev/huge)|
                |  - 监听控制面 UDS (/var/run/zlstack.sock)
                +-----------------+------------------+
                                  |
                +-----------------+------------------+
                | 业务接入层 (无需 Root 特权) |
                +-----------------+------------------+
                                  |
    +-------------------+---------+---------+-------------------+
    |                   |                   |                   |
+---v----+          +---v----+          +---v----+          +---v----+
|   Go   |          |  Rust  |          |   C    |          | Python | Node.js
| 业务进程|          | 业务进程|          | 业务进程|          | 业务进程| 业务进程
+--------+          +--------+          +--------+          +--------+
```

---

## 三、Go 语言项目接入

SDK 提供了实现 Go 标准网络库接口的适配包：[zlstack-sdk/bindings/go/zlstacknet](file:///root/work1/z-link-net/zlstack-sdk/bindings/go/zlstacknet/net.go)。

### 1. 依赖配置
在项目 `go.mod` 中引入：
```go
module my-go-app

go 1.22

require (
    zlstack v0.1.0
)

replace zlstack => /path/to/zlstack-sdk/bindings/go
```

### 2. 标准库 http.Server (含 HTTP/2 + TLS)
仅需将 `net.Listen` 替换为 `zlstacknet.Listen`，即可完整使用 Go 原生 HTTP/1.1、HTTP/2 及 TLS 1.3：

```go
package main

import (
    "fmt"
    "net/http"
    "zlstack/zlstacknet"
)

func main() {
    // 1. 监听端口（直通 AF_XDP 用户态网络栈）
    ln, err := zlstacknet.Listen(8443)
    if err != nil { panic(err) }
    defer ln.Close()

    mux := http.NewServeMux()
    mux.HandleFunc("/", func(w http.ResponseWriter, r *http.Request) {
        w.Write([]byte(fmt.Sprintf("Hello from zlstack Go! Proto: %s\n", r.Proto)))
    })

    server := &http.Server{Handler: mux}
    // 2. 启用 ServeTLS，Go 官方标准库自动协商 HTTP/2 和 TLS 1.3
    server.ServeTLS(ln, "certs/server.crt", "certs/server.key")
}
```

### 3. Gin / Echo 等主流 Web 框架
直接将 `zlstacknet.Listener` 传递给框架底层 Server：
```go
package main

import (
    "github.com/gin-gonic/gin"
    "zlstack/zlstacknet"
)

func main() {
    r := gin.Default()
    r.GET("/ping", func(c *gin.Context) {
        c.JSON(200, gin.H{"message": "pong from zlstack"})
    })

    ln, _ := zlstacknet.Listen(8080)
    defer ln.Close()

    // Gin 直通用户态网络栈
    r.RunListener(ln)
}
```

### 4. gRPC-Go 微服务接入
```go
import (
    "google.golang.org/grpc"
    "zlstack/zlstacknet"
)

ln, _ := zlstacknet.Listen(50051)
s := grpc.NewServer()
pb.RegisterGreeterServer(s, &myServer{})
s.Serve(ln)
```

### 5. UDP 套接字接入
```go
import "zlstack"

// 绑定 UDP 端口
udpHandle, err := zlstack.UdpBind(9000)
defer zlstack.UdpClose(udpHandle)

// 发送与接收
_ = zlstack.UdpSendTo(udpHandle, targetIP, 9000, []byte("ping"))
buf := make([]byte, 2048)
n, srcIP, srcPort, _ := zlstack.UdpRecvFrom(udpHandle, buf)
```

### 6. 编译与打包
```bash
CGO_CFLAGS="-I/path/to/zlstack-sdk/include" \
CGO_LDFLAGS="-L/path/to/zlstack-sdk/zig-out/lib -lzlstack_sdk -Wl,-rpath,/path/to/zlstack-sdk/zig-out/lib" \
go build -o my_service main.go
```

---

## 四、Rust 语言项目接入

Rust 通过 [zlstack-tokio](file:///root/work1/z-link-net/zlstack-sdk/bindings/rust/crates/zlstack-tokio/src/lib.rs) 提供了标准 Tokio 异步驱动（实现了 `tokio::io::AsyncRead` 与 `AsyncWrite`）。

### 1. 依赖配置
```toml
[dependencies]
zlstack = { path = "/path/to/zlstack-sdk/bindings/rust" }
zlstack-tokio = { path = "/path/to/zlstack-sdk/bindings/rust/crates/zlstack-tokio" }
tokio = { version = "1", features = ["full"] }
tokio-rustls = { version = "0.26", features = ["ring"] }
```

### 2. 原生 Tokio 异步网络服务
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

### 3. Axum / Hyper 框架接入
```rust
use axum::{routing::get, Router};
use hyper_util::rt::{TokioExecutor, TokioIo};
use hyper_util::server::conn::auto;
use zlstack_tokio::TcpListener;

#[tokio::main]
async fn main() -> Result<(), Box<dyn std::error::Error>> {
    let app = Router::new().route("/ping", get(|| async { "pong" }));
    let listener = TcpListener::bind("0.0.0.0:8080").await?;

    loop {
        let (stream, _) = listener.accept().await?;
        let tower_service = app.clone();
        tokio::spawn(async move {
            let io = TokioIo::new(stream);
            let _ = auto::Builder::new(TokioExecutor::new())
                .serve_connection(io, tower_service)
                .await;
        });
    }
}
```

### 4. Tonic (Rust gRPC) 接入
```rust
use tonic::transport::Server;
use tokio_stream::wrappers::TcpListenerStream;

let listener = zlstack_tokio::TcpListener::bind("0.0.0.0:50051").await?;
Server::builder()
    .add_service(GreeterServer::new(my_service))
    .serve_with_incoming(TcpListenerStream::new(listener))
    .await?;
```

### 5. 原生 Poller 零拷贝模式
如需达到 **37k+ QPS** 极限吞吐，直接使用原生安全 RAII 封装：
```rust
use zlstack::{ZlstackEngine, ZLSTACK_EVENT_RECV_READY};

let poller = ZlstackEngine::poller_create().unwrap();
let listener = ZlstackEngine::listen(8080)?;
ZlstackEngine::poller_add(poller, listener, ZLSTACK_EVENT_ACCEPT_READY)?;

// 事件循环中直接零拷贝借还租约
while let Ok(Some(rx_buf)) = ZlstackEngine::recv_zerocopy(conn) {
    let _ = ZlstackEngine::send(conn, b"HTTP/1.1 200 OK\r\nContent-Length: 13\r\n\r\nHello, World!");
    drop(rx_buf); // 离开作用域自动归还租约，零开销
}
```

### 6. 编译与运行
```bash
export LD_LIBRARY_PATH="/path/to/zlstack-sdk/zig-out/lib:$LD_LIBRARY_PATH"
cargo build --release
```

---

## 五、C 语言项目接入

### 1. 引入头文件与链接
包含 `<zlstack.h>`，编译时指定 include 目录并链接 `-lzlstack_sdk`。

### 2. TCP / HTTP 零拷贝服务端
```c
#include <stdio.h>
#include <zlstack.h>

int main(void) {
    zlstack_config_t config = ZLSTACK_CONFIG_DEFAULT;
    config.workers = 1;
    zstack_engine_create(&config);

    zlstack_listener_t listener = 0;
    zstack_tcp_listen(8080, &listener);

    zlstack_poller_t poller = zstack_poller_create();
    zstack_poller_add(poller, listener, ZLSTACK_EVENT_ACCEPT_READY, NULL);

    zlstack_event_t events[64];
    while (1) {
        int n = zstack_poll_events(poller, events, 64, 5000);
        for (int i = 0; i < n; i++) {
            if (events[i].event_type == ZLSTACK_EVENT_ACCEPT_READY) {
                uint64_t conn = 0;
                while (zstack_tcp_accept(listener, &conn) == ZLSTACK_SUCCESS && conn != 0) {
                    zstack_poller_add(poller, conn, ZLSTACK_EVENT_RECV_READY | ZLSTACK_EVENT_CLOSED, NULL);
                }
            } else if (events[i].event_type == ZLSTACK_EVENT_RECV_READY) {
                uint64_t conn = events[i].conn_id;
                zlstack_buf_t rx_buf;
                while (zstack_recv_zerocopy(conn, &rx_buf) == ZLSTACK_SUCCESS) {
                    // 回显或返回 HTTP 报文
                    zlstack_buf_t tx_buf;
                    if (zstack_alloc_tx_buf(conn, rx_buf.len, &tx_buf) == ZLSTACK_SUCCESS) {
                        memcpy(tx_buf.ptr, rx_buf.ptr, rx_buf.len);
                        tx_buf.len = rx_buf.len;
                        zstack_send_commit(conn, &tx_buf);
                    }
                    zstack_buf_release_slice(&rx_buf);
                }
            }
        }
    }
}
```

### 3. UDP 原生环收发
```c
zlstack_udp_t udp_handle = 0;
zstack_udp_bind(9000, &udp_handle);

// 发送与接收
uint8_t rx_buf[2048];
size_t out_len = 0;
uint32_t src_ip = 0;
uint16_t src_port = 0;
if (zstack_udp_recvfrom(udp_handle, rx_buf, sizeof(rx_buf), &out_len, &src_ip, &src_port) == ZLSTACK_SUCCESS) {
    zstack_udp_sendto(udp_handle, src_ip, src_port, rx_buf, out_len);
}
```

### 4. Makefile 构建示范
```makefile
CC ?= gcc
CFLAGS ?= -Wall -Wextra -O2 -I/path/to/zlstack-sdk/include
LDFLAGS ?= -L/path/to/zlstack-sdk/zig-out/lib -lzlstack_sdk -Wl,-rpath,/path/to/zlstack-sdk/zig-out/lib -lpthread

my_app: main.c
	$(CC) $(CFLAGS) -o $@ $< $(LDFLAGS)
```

---

## 六、Python 语言项目接入

### 1. 引入与引擎初始化
```python
from zlstack import Zlstack, ZLSTACK_SUCCESS, EVENT_ACCEPT_READY, EVENT_RECV_READY

sdk = Zlstack()
sdk.init(workers=1, port=0)
```

### 2. TCP / HTTP 服务端示范
```python
err, listener = sdk.tcp_listen(8080)
poller = sdk.poller_create()
sdk.poller_add(poller, listener, EVENT_ACCEPT_READY)

http_response = b"HTTP/1.1 200 OK\r\nContent-Length: 13\r\n\r\nHello, World!"

while True:
    err, events = sdk.poll_events(poller, max_events=64, timeout_us=5000)
    for ev in events:
        if ev.event_type == EVENT_ACCEPT_READY:
            while True:
                rc, conn = sdk.tcp_accept(listener)
                if rc != ZLSTACK_SUCCESS or conn == 0: break
                sdk.poller_add(poller, conn, EVENT_RECV_READY)
        elif ev.event_type == EVENT_RECV_READY:
            rc, data = sdk.recv_zerocopy(ev.conn_id)
            if rc == ZLSTACK_SUCCESS and data:
                # 内置 MAX_CHUNK = 2048 分段安全切片保护
                sdk.send(ev.conn_id, http_response)
```

### 3. UDP 服务端示范
```python
err, udp_handle = sdk.udp_bind(9000)
sdk.poller_add(poller, udp_handle, EVENT_UDP_RECV_READY)

rc, data, src_ip, src_port = sdk.udp_recvfrom(udp_handle, max_len=2048)
if rc == ZLSTACK_SUCCESS:
    sdk.udp_sendto(udp_handle, src_ip, src_port, data)
```

### 4. 运行与验证
```bash
python3 bindings/python/examples/echo_server.py 8080
```

---

## 七、Node.js 语言项目接入

### 1. 依赖配置 (koffi)
在 `package.json` 中使用高性能现代 FFI 库 `koffi`：
```json
{
  "dependencies": {
    "koffi": "^2.9.0"
  }
}
```

### 2. TCP / HTTP 服务端示范
```javascript
const { Zlstack, constants } = require('./zlstack.js');

const zl = new Zlstack();
zl.init({ workers: 1, port: 0 });

const { listener } = zl.tcpListen(8080);
const poller = zl.pollerCreate();
zl.pollerAdd(poller, listener, constants.EVENT_ACCEPT_READY);

const response = Buffer.from('HTTP/1.1 200 OK\r\nContent-Length: 13\r\n\r\nHello, World!');

function tick() {
  const { events } = zl.pollEvents(poller, 64, 2000);
  if (events) {
    for (const ev of events) {
      if (ev.event_type === constants.EVENT_ACCEPT_READY) {
        while (true) {
          const { conn } = zl.tcpAccept(listener);
          if (!conn) break;
          zl.pollerAdd(poller, conn, constants.EVENT_RECV_READY);
        }
      } else if (ev.event_type === constants.EVENT_RECV_READY) {
        const { data } = zl.recvZeroCopy(ev.conn_id);
        if (data && data.length > 0) {
          zl.send(ev.conn_id, response);
        }
      }
    }
  }
  // 核心：使用 setImmediate 协作调度，避免阻塞 V8 事件循环与信号处理器
  setImmediate(tick);
}

tick();
```

### 3. UDP 服务端示范
```javascript
const { handle: udpHandle } = zl.udpBind(9000);
zl.pollerAdd(poller, udpHandle, constants.EVENT_UDP_RECV_READY);

const res = zl.udpRecvFrom(udpHandle, 2048);
if (res && res.packet) {
  zl.udpSendTo(udpHandle, res.packet.srcIp, res.packet.srcPort, res.packet.data);
}
```

### 4. 协作式事件驱动机制
在 Node.js 中，不要使用同步的死循环 `while(true)`。通过 `setImmediate(tick)` 驱动，既能保证每秒处理上万次请求，又能让 Node.js 正常调度定时器、GC 并响应 `SIGINT` / `SIGTERM` 优雅关机。

---

## 八、统一动态配置管理（零代码硬编码与协议切换）

在性能基准测试与多协议联调时，**严禁在业务源码中硬编码端口号、TLS 开关与证书路径**。`zlstack-sdk` 为全语言生态（Go、Rust、Node.js、Python、C）提供了一致的标准动态配置体系，测试不同协议（HTTP/1.1 明文、HTTPS TLS 1.3、HTTP/2、UDP）只需修改配置文件或注入环境变量，**无需改动任何一行业务代码，也无需重新编译**。

### 1. 统一 `config.json` 规范

在项目根目录或业务目录下放置 `config.json`：
```json
{
  "udp_port": 9000,
  "workers": 1,
  "tls": {
    "enabled": false,
    "cert_file": "../zlwebserver/certs/server.crt",
    "key_file": "../zlwebserver/certs/server.key"
  }
}
```

- `port`：可选；省略时使用各语言互不冲突的内置默认值（C 8081 / Python 8082 / Node 8083 / Go 8084 / Rust 8085），也可用 `PORT` 或命令行覆盖。
- `udp_port`：UDP / QUIC 监听端口（如 `9000`）。
- `workers`：SDK 绑定的工作队列数（默认为 `1`）。
- `tls.enabled`：是否启用 TLS 1.3 / HTTP/2 握手（默认 `false`，需要时显式设为 `true`）。
- `tls.cert_file` 与 `tls.key_file`：PEM 格式证书与私钥绝对路径。

### 2. 四级优先级动态解析机制

所有语言的示例与 SDK 驱动均遵循统一的 4 级覆盖优先级：

```
[环境变量覆盖]  (PORT=8443 TLS_ENABLED=true ...)
       ↓ (最高优先级，适合 CI / 压测矩阵脚本)
[命令行显式指定] (-c my_config.json 或直接传端口 8443)
       ↓ (适合本地单次定向调试)
[自动向上目录探测] (当前目录 -> ../ -> ../../ -> ../../../config.json)
       ↓ (默认兜底：无需传参数，按上述顺序探测)
[语言层安全默认兜底]
```

### 3. 多协议与端口切换实战（免改代码）

#### 场景 1：切换为 HTTP/1.1 明文压测（端口 8080）
只需编辑 `config.json`：
```json
{
  "port": 8080,
  "tls": {
    "enabled": false
  }
}
```
直接运行服务：
- Go: `./bin/go_https_server`
- Rust: `cargo run --release --example rust_https_server`
- Node.js: `node examples/echo_server.js`
- Python: `python3 examples/echo_server.py`
- C: `./echo_server`

所有服务以纯明文 HTTP/1.1 模式运行在 8080 端口。

#### 场景 2：切换为 HTTPS / HTTP/2 TLS 1.3 压测（端口 8443）
只需编辑 `config.json`：
```json
{
  "port": 8443,
  "tls": {
    "enabled": true,
    "cert_file": "../zlwebserver/certs/server.crt",
    "key_file": "../zlwebserver/certs/server.key"
  }
}
```
再次运行同一二进制，Go/Rust/Node.js/Python 会自动加载证书并开启 ALPN `[h2, http/1.1]`，无需改动源码。

#### 场景 3：压测脚本通过环境变量切换配置（无需改代码）
在自动化阶梯压测或 CI 脚本中，直接通过环境变量指定：
```bash
# 临时跑 8090 端口明文压测
PORT=8090 TLS_ENABLED=false ./bin/go_https_server &

# 临时跑 9443 端口 TLS 压测并换证书
PORT=9443 TLS_ENABLED=true CERT_FILE=/path/to/custom.crt KEY_FILE=/path/to/custom.key ./bin/go_https_server &
```

### 4. 各语言生态集成规范与示例

| 语言 | 配置文件读取实现 | TLS / HTTP/2 自动分发 | 零代码修改支持 |
| :--- | :--- | :--- | :--- |
| **Go** | 标准库 `encoding/json` + `os.ReadFile` | 根据 `cfg.TLS.Enabled` 自动调用 `ServeTLS` 还是 `Serve` | ✅ 已验证 |
| **Rust** | 标准库零外部依赖 JSON 解析器 | 根据 `cfg.tls.enabled` 自动加载 `rustls` 还是直通 stream | ✅ 已验证 |
| **Node.js** | 原生 `fs.readFileSync` + `JSON.parse` | 根据 `cfg.tls.enabled` 自动分流 | ✅ 已验证 |
| **Python** | 标准库 `json.load` + `os.environ` | 根据 `cfg['tls']['enabled']` 动态响应 | ✅ 已验证 |
| **C** | 轻量 `load_config` (解析 `port` / `workers`) | 原生 Poller 与零拷贝分发 | ✅ 已验证 |

---

## 九、生产环境部署与云原生容器化

### 1. 物理机 / 虚拟机 Systemd 部署
在宿主机常驻 `zlstackd` 服务：
```bash
# 启动 systemd 守护进程
systemctl daemon-reload
systemctl enable --now zlstack.service

# 检查服务状态
systemctl status zlstack.service
```

业务应用同样作为普通 systemd 服务启动，无需 root 特权。

### 2. Docker / K8s 容器化接入（非特权模式）
业务容器无需 `--privileged`，也无需 `CAP_NET_ADMIN`，只需挂载 UDS 与大页共享内存卷：

#### Dockerfile 示例：
```dockerfile
FROM ubuntu:24.04
WORKDIR /app
COPY my_service /app/
COPY /path/to/zlstack-sdk/zig-out/lib/libzlstack_sdk.so /usr/local/lib/
RUN ldconfig
EXPOSE 8080
CMD ["/app/my_service"]
```

#### 启动容器命令：
```bash
docker run -d \
  --name my-service \
  --user 1000:1000 \
  -v /var/run/zlstack.sock:/var/run/zlstack.sock \
  -v /dev/hugepages:/dev/hugepages \
  my-service:latest
```

#### Kubernetes Pod Spec 挂载示例：
```yaml
apiVersion: v1
kind: Pod
metadata:
  name: zlstack-web-service
spec:
  containers:
  - name: web
    image: my-service:latest
    volumeMounts:
    - name: zlstack-sock
      mountPath: /var/run/zlstack.sock
    - name: hugepages
      mountPath: /dev/hugepages
  volumes:
  - name: zlstack-sock
    hostPath:
      path: /var/run/zlstack.sock
  - name: hugepages
    hostPath:
      path: /dev/hugepages
```

---

## 十、性能调优与常见排错

### 1. 并发 TX 锁（SPSC 安全边界）
- **现象**：高并发压测下，若自行封装 CGO / FFI 并跨协程并发调用 `zstack_send_commit`，会导致网络挂死或 TLS 握手报 MAC 校验错误。
- **原因**：底层 HugePage SHM TX 环是无锁单生产者单消费者（SPSC）。
- **解决方案**：使用官方提供的 `zlstacknet` 或在语言层使用互斥锁保护发送调用（SDK 内置已处理）。

### 2. SHM 单槽位 2048 字节超长写入
- **现象**：TLS 证书握手包（>2KB）发送失败，返回 `INVALID (-4)`。
- **原因**：HugePage SHM 槽位物理容量固定为 2048 字节。
- **解决方案**：官方 `zlstacknet`、`zlstack-tokio`、`zlstack.py`、`zlstack.js` 已全量内置 `MAX_CHUNK = 2048` 自动分段切片逻辑；若自行调用 C-ABI，单次发送请勿超过 2048 字节。

### 3. 查看用户态端口重定向状态
当业务程序调用 `Listen` 成功后，可通过宿主机 bpftool 工具确认端口是否已成功登记到内核 XDP 重定向表：
```bash
bpftool map dump name xdp_ports
# 输出示例：
# [{
#     "key": 8443,
#     "value": 1
# }]
```
注意：**不要使用 `ss -lntp` 查看端口**，因为 AF_XDP 用户态网络栈完全绕过了内核 TCP 监听表。
