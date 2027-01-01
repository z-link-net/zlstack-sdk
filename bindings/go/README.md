# zlstack Go SDK

`zlstack` 用户态网络栈的 Go 语言 SDK，提供原生 CGO 绑定与标准库网络适配层。

---

## 核心特性

- **标准库接口适配 (`zlstacknet`)**：提供实现 `net.Listener` 与 `net.Conn` 的接口，可通过替换 `net.Listen` 让 Go Web 框架（`net/http`、Gin、Echo）与 gRPC 运行在 AF_XDP 用户态协议栈上；实际兼容性需按框架与版本验证。
- **HTTP/2 + TLS 1.3 路径**：Go 绑定复用 SDK 的零拷贝发送与连接池；性能数字随机器、协议与并发变化，请以 [zlstack/docs/wiki/12-performance.md](../../../zlstack/docs/wiki/12-performance.md) 的摘要为准（历史 `dual-host-benchmark.md` 当前工作树缺失），不在本 README 复述单次结果。
- **SPSC 环安全互斥**：内置全局并发 TX 保护与 2048 字节自动分段切片，降低底层 HugePage SHM 环指针竞争与超长帧损坏风险。
- **UDP 原生支持**：导出 `UdpBind`、`UdpClose`、`UdpSendTo`、`UdpRecvFrom`，直通底层 SHM UDP 环。

---

## 快速使用

### 1. 标准库 HTTP / HTTPS (HTTP/2 + TLS)
```go
package main

import (
    "log"
    "net/http"
    "zlstack/zlstacknet"
)

func main() {
    // 监听端口，自动与宿主机 zlstackd 建立 UDS 注册与 HugePage SHM 映射
    ln, err := zlstacknet.Listen("tcp", ":8443")
    if err != nil {
        log.Fatalf("listen failed: %v", err)
    }
    defer ln.Close()

    mux := http.NewServeMux()
    mux.HandleFunc("/", func(w http.ResponseWriter, r *http.Request) {
        w.Write([]byte("Hello from Go via zlstack!\n"))
    })

    server := &http.Server{Handler: mux}
    // 自动协商 ALPN [h2, http/1.1]
    log.Fatal(server.ServeTLS(ln, "certs/server.crt", "certs/server.key"))
}
```

### 2. Gin 框架快速接入
```go
package main

import (
    "net/http"
    "github.com/gin-gonic/gin"
    "zlstack/zlstacknet"
)

func main() {
    r := gin.Default()
    r.GET("/ping", func(c *gin.Context) {
        c.JSON(200, gin.H{"engine": "zlstack-af-xdp"})
    })

    ln, err := zlstacknet.Listen("tcp", ":8080")
    if err != nil { panic(err) }

    http.Serve(ln, r)
}
```

---

## 编译运行

确保宿主机已安装或编译了 `libzlstack_sdk.so`：
```bash
# 构建 libzlstack_sdk.so
cd ../.. && zig build

# 运行 Go 示例
cd bindings/go/examples/go_https_server
go run main.go
```

Gin 示例是独立 Go 模块，在 `bindings/go/examples/gin_demo` 下运行
`go build -o gin_demo_bin .` 可从源码生成示例程序；该二进制不随源码分发。
