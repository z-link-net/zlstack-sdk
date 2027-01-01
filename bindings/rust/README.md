# zlstack Rust SDK

`zlstack` 用户态网络栈的官方 Rust 语言 SDK，提供底层安全 RAII 绑定与基于 Tokio 的异步运行时驱动。

---

## 核心特性

- **RAII 租约安全抽象 (`zlstack`)**：零拷贝切片 `RxBuffer` / `TxBuffer` 在超出作用域时自动归还底层 HugePage SHM，降低槽位泄漏风险（泄漏防护由测试覆盖）。
- **Tokio 异步驱动 (`zlstack-tokio`)**：提供标准 `TcpListener` 与 `TcpStream`（实现 `tokio::io::AsyncRead` 与 `AsyncWrite`），用于接入 Rust Tokio 异步生态。
- **对接 Hyper / Axum / Tonic**：支持挂载 Hyper `auto` 引擎；本机/历史基准测得 HTTP/1.1 TLS 14,479 QPS、HTTP/2 + TLS 12,201 QPS（数据随环境变化，口径见 SDK 基准文档）。
- **UDP 原生支持**：`ZlstackEngine::udp_bind`、`udp_sendto`、`udp_recvfrom`。

---

## 快速使用

### 1. Cargo.toml 配置
```toml
[dependencies]
zlstack = { path = "/path/to/zlstack-sdk/bindings/rust" }
zlstack-tokio = { path = "/path/to/zlstack-sdk/bindings/rust/crates/zlstack-tokio" }
tokio = { version = "1", features = ["full"] }
```

### 2. 原生 Tokio 异步服务器
```rust
use zlstack_tokio::TcpListener;
use tokio::io::{AsyncReadExt, AsyncWriteExt};

#[tokio::main]
async fn main() -> Result<(), Box<dyn std::error::Error>> {
    let listener = TcpListener::bind("0.0.0.0:8080").await?;
    println!("Listening on 8080 via zlstack...");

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

### 3. Axum 框架接入
```rust
use axum::{routing::get, Router};
use hyper_util::rt::{TokioExecutor, TokioIo};
use hyper_util::server::conn::auto;
use zlstack_tokio::TcpListener;

#[tokio::main]
async fn main() -> Result<(), Box<dyn std::error::Error>> {
    let app = Router::new().route("/", get(|| async { "Hello from Axum + zlstack!" }));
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

---

## 编译运行

确保已生成 `libzlstack_sdk.so`：
```bash
# 保证动态链接库搜索路径
export LD_LIBRARY_PATH="/path/to/zlstack-sdk/zig-out/lib:$LD_LIBRARY_PATH"

cargo build --release
```
