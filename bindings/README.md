# zlstack-sdk Multi-Language Bindings & Ecosystem

This directory contains the official language SDK bindings, high-level runtime bridges, and idiomatic production examples for `zlstack-sdk` across 5 major ecosystems: **C**, **Rust**, **Go**, **Python**, and **Node.js**.

All bindings directly interface with the unified userspace networking engine `libzlstack_sdk.so` over HugePage SHM zero-copy rings and UDS control-plane IPC.

---

## Directory Structure & Examples Matrix

| Language | Binding Path | Primary Examples | Features Demonstrated |
| :--- | :--- | :--- | :--- |
| **C** | `bindings/c/` | `echo_server.c`<br>`udp_echo_server.c`<br>`tcp_server.c` | 原生 C-ABI、Poller 事件分发、HugePage 零拷贝收发、UDP 原生环 |
| **Rust** | `bindings/rust/` | `rust_echo_server`<br>`tokio_echo_server`<br>`udp_echo_server` | Safe RAII Buffer/Lease、Tokio `AsyncRead`/`AsyncWrite` 桥接、Actix/Axum/Hyper/QUIC 扩展 |
| **Go** | `bindings/go/` | `go_echo_server`<br>`udp_echo_server`<br>`gin_demo` | Cgo 零拷贝借用、`net.Listener`/`net.Conn` 标准库适配、Gin/Echo Web 框架直通 |
| **Python** | `bindings/python/` | `echo_server.py`<br>`udp_echo_server.py` | `ctypes` 原生绑定、2048 字节自动分段切片保护、Poller 事件循环 |
| **Node.js** | `bindings/nodejs/` | `echo_server.js`<br>`udp_echo_server.js` | `koffi` 高性能零依赖 FFI、单线程协作式 `setImmediate` 事件循环、优雅关闭 |

---

---

## Dynamic Configuration & Protocol Switching (`config.json`)

所有语言示范应用均支持通过统一的 `config.json` 动态切换 UDP 端口、工作线程数、TLS 状态及证书路径，**避免每次测试都修改代码与重新编译**：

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

默认关闭 TLS。共享配置不再固定 TCP 端口，各示例使用互不冲突的内置默认值：**C 8081 / Python 8082 / Node 8083 / Go 8084 / Rust 8085**；用 `PORT` 或命令行参数覆盖。

一致性冒烟（动态端口 + TLS off，逐个启动并校验 daemon 监听注册）：

```bash
python3 scripts/run_binding_smoke.py --mode control
```

### 优先级规则
1. **环境变量**（最高）：`PORT=8080 TLS_ENABLED=false ./server`
2. **命令行参数**：`./server -c custom_config.json` 或 `./server 8080`
3. **配置文件探测**：自动在当前目录、`../`、`../../` 回溯加载 `config.json`
4. **内置安全兜底**

---

## Building & Running Examples

### 1. C Examples
```bash
cd bindings/c/examples
make

# 自动读取 config.json（或传参覆盖：./echo_server 8080）
./echo_server

# 运行 UDP Echo Server
./udp_echo_server 9000
```

### 2. Rust Examples
```bash
cd bindings/rust

# 原生 Poller TCP Echo Server (自动加载 config.json)
cargo run --release --example rust_echo_server

# Tokio 异步原生 HTTPS / HTTP/2 Server (支持 TLS/ALPN 动态开关)
cd crates/zlstack-tokio
cargo run --release --example rust_https_server

# 原生 UDP Echo Server
cd ../..
cargo run --release --example udp_echo_server
```

### 3. Go Examples
```bash
cd bindings/go

# 原生 HTTPS / HTTP/2 Server (根据 config.json 自动切换 TLS 与 HTTP/2)
go run ./examples/go_https_server

# 原生 TCP Echo Server
go run ./examples/go_echo_server

# 原生 UDP Echo Server
go run ./examples/udp_echo_server
```

### 4. Python Examples
```bash
cd bindings/python

# 运行 Python TCP / HTTP Server (自动加载 config.json)
python3 examples/echo_server.py

# 运行 Python UDP Echo Server
python3 examples/udp_echo_server.py
```

### 5. Node.js Examples
```bash
cd bindings/nodejs
npm install

# 运行 Node.js TCP / HTTP Server (自动加载 config.json)
node examples/echo_server.js

# 运行 Node.js UDP Echo Server
node examples/udp_echo_server.js
```

---

## Multi-Language Feature & Capability Checklist

- [x] **统一 C-ABI 核心** (`libzlstack_sdk.so` / `zlstack.h`)
- [x] **HugePage 2048B 槽位安全切片保护** (C / Rust / Go / Python / Node.js 全覆盖)
- [x] **自适应 Poller 多路复用** (支持 `EVENT_ACCEPT_READY`, `EVENT_RECV_READY`, `EVENT_UDP_RECV_READY`, `EVENT_CLOSED`)
- [x] **TCP / HTTP 零拷贝接收与提交**
- [x] **UDP 原生无锁收发** (`zstack_udp_bind`, `zstack_udp_recvfrom`, `zstack_udp_sendto`)
- [x] **无特权云原生容器运行** (`docker run -v /var/run/zlstack.sock -v /dev/hugepages`)
