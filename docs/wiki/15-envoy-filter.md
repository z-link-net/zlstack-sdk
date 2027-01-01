# 15 Envoy Network Filter 扩展

> 返回 [Wiki 总索引](../INDEX.md) · [Home](Home.md)
>
> **文档标识**：`CURRENT`

## 1. 概述

[filters/envoy](../../filters/envoy/) 是 CNCF Envoy 代理的 C++ Network Filter 扩展，将 Envoy 的 `Network::IoHandle` 与 `Network::TransportSocket` 桥接到 zlstack-sdk 零拷贝 API。通过 HugePage 共享内存与 AF_XDP/DPDK 单内核直连机制，消除 Sidecar/Gateway 模式下的内核协议栈遍历与多次内存拷贝开销。

适合"**业务不改代码、入口层 Kernel-Bypass**"的渐进采用路径。与 [05 绑定生态](05-bindings-ecosystem.md) 的语言级接入互补。

## 2. 核心特性

| 特性 | 说明 |
|------|------|
| **零内存拷贝 (Kernel-Bypass Zero-Copy)** | 通过 `zstack_recv_zerocopy` 与 `zstack_send_commit` 将 Envoy 切片与 UMEM 槽位绑定 |
| **RAII 租约管理** | 基于 C++ 智能指针与 `ZlstackLeaseHolder`，消费完毕或析构时自动归还槽位；泄漏防护由 `test/` 单元测试覆盖 |
| **低延迟数据面路径** | 通过用户态共享内存与 AF_XDP/DPDK 绕过内核协议栈；实际代理延迟收益依部署与基准环境而异，本仓未提供权威跨栈对比数据 |
| **接口层兼容** | 提供 Envoy L7 HTTP Connection Manager、Router、Wasm 过滤器链接口适配；完整兼容性与迁移影响需按 Envoy 版本与集成测试评估（非官方完整兼容认证） |

## 3. 目录结构

```
filters/envoy/
├── include/
│   ├── zlstack_envoy_common.h      # 公共类型定义
│   ├── zlstack_lease_holder.h       # RAII 租约持有者（智能指针自动归还）
│   ├── zlstack_io_handle.h          # Network::IoHandle 桥接实现
│   ├── zlstack_transport_socket.h   # Network::TransportSocket 桥接实现
│   └── zlstack_filter.h             # Network Filter 主类
├── src/
│   └── zlstack_filter.cc            # 核心实现与工厂函数
├── test/
│   └── zlstack_filter_test.cc        # 独立单元测试套件
├── CMakeLists.txt                    # CMake 构建配置
├── BUILD                             # Bazel 构建（适配 Envoy in-tree/external）
└── envoy-zlstack.yaml                # 部署与静态配置示例
```

## 4. 架构分层

```
Envoy HTTP Connection Manager
    ↓ (标准 Network::ReadFilter 链)
ZlstackFilter (zlstack_filter.h)
    ↓ onData / onWrite / onNewConnection
ZlstackTransportSocket (zlstack_transport_socket.h)
    ↓ doRead / doWrite → IoResult
ZlstackIoHandle (zlstack_io_handle.h)
    ↓ zstack_recv_zerocopy / zstack_send_commit
ZlstackLeaseHolder (zlstack_lease_holder.h)
    ↓ RAII 管理租约生命周期
libzlstack_sdk.so (zstack_* C ABI)
    ↓ UDS 控制面 + SHM 数据面
zlstackd (AF_XDP/DPDK 网卡)
```

### 4.1 关键类职责

| 类 | 职责 |
|----|------|
| `ZlstackFilter` | Network::ReadFilter 实现，拦截 onData/onWrite/onNewConnection 事件，经 TransportSocket 收发 |
| `ZlstackTransportSocket` | Network::TransportSocket 实现，doRead/doWrite 调用 IoHandle |
| `ZlstackIoHandle` | Network::IoHandle 实现，桥接到 `zstack_recv_zerocopy` / `zstack_alloc_tx_buf` / `zstack_send_commit` |
| `ZlstackLeaseHolder` | RAII 封装租约归还：构造时借出，析构时 `zstack_buf_release_slice` 自动归还 |
| `ZlstackFilterStats` | 原子计数器：rx_bytes / tx_bytes / rx_packets / tx_packets / errors |

## 5. 构建与测试

### 5.1 CMake 构建

```bash
mkdir -p build && cd build
cmake ..
make -j$(nproc)
ctest --output-on-failure
# 或直接运行测试二进制
./zlstack_filter_test
```

### 5.2 Bazel 构建（Envoy in-tree/external）

filters/envoy 目录下的 `BUILD` 文件适配 Envoy in-tree 和 external 两种构建模式。在 Envoy 仓库中作为 external extension 引入即可。

### 5.3 CI 门禁

`scripts/ci_gate.sh` GATE 8 执行 CMake 构建 + 单元测试，fail-closed。

## 6. 部署配置

### 6.1 envoy-zlstack.yaml 示例

完整配置样例见 [envoy-zlstack.yaml](../../filters/envoy/envoy-zlstack.yaml)，关键配置项：

```yaml
static_resources:
  listeners:
  - name: ingress_zlstack_8080
    address:
      socket_address: { address: 0.0.0.0, port_value: 8080 }
    socket_options:
    - name: custom_io_handle
      value: "zlstack_io_handle"        # 启用 zlstack IoHandle
    filter_chains:
    - transport_socket:
        name: envoy.transport_sockets.zlstack
        typed_config:
          "@type": type.googleapis.com/envoy.extensions.transport_sockets.zlstack.v3.ZlstackSocket
          hugepage_rx_pool: true         # 启用大页 RX 池
          auto_drain_leases: true         # 自动归还租约
      filters:
      - name: envoy.filters.network.http_connection_manager
        # ... 标准 HCM 配置 ...
```

### 6.2 配置项说明

| 配置项 | 类型 | 默认 | 说明 |
|--------|------|------|------|
| `hugepage_rx_pool` | bool | `true` | 使用大页内存 RX 池（零拷贝接收） |
| `auto_drain_leases` | bool | `true` | 自动归还零拷贝租约（RAII 模式，防泄漏） |
| `custom_io_handle` | string | — | `socket_options` 中设置 `value: "zlstack_io_handle"` 启用自定义 IoHandle |

## 7. 与语言级绑定的对比

| 维度 | Envoy Filter | 语言绑定（Go/Rust/...） |
|------|-------------|----------------------|
| 接入方式 | Envoy 配置文件，**不改业务代码** | 替换 `net.Listen` 等语言级入口 |
| 适用场景 | Service Mesh Sidecar / API Gateway | 直接业务进程 |
| 数据面 | C++ IoHandle → zstack_* ABI | 语言 FFI → zstack_* ABI |
| 租约管理 | C++ RAII（`ZlstackLeaseHolder` 智能指针） | 语言惯用法（Rust Drop / Go Finalizer） |
| TLS | Envoy TransportSocket 层处理 | 各语言 TLS 库（rustls / Go crypto/tls） |
| 性能开销 | C++ 直接 ABI 调用，无 FFI 税 | cgo/ctypes/koffi 各有 FFI 开销 |

## 8. 排错

| 症状 | 可能原因 | 处置 |
|------|----------|------|
| Envoy 启动报 `zlstack_io_handle` unknown | filter 扩展未正确编译/加载 | 确认 CMake 构建成功，`.so` 已装入 Envoy 扩展路径 |
| `ZlstackFilterStats.errors` 持续增长 | `doRead`/`doWrite` 返回非 WOULD_BLOCK 错误 | 检查 `zlstackd` 是否运行、SHM 池是否充足 |
| `auto_drain_leases: true` 下仍出现租约拒绝日志 | Envoy Buffer 生命周期与 `ZlstackLeaseHolder` 不匹配 | 检查 `ZlstackLeaseHolder` 析构时序，确保在 Buffer 消费完毕后释放 |
| 代理延迟无改善 | 数据面仍走内核栈（`ss -lntp` 能看到端口） | 确认 `socket_options.custom_io_handle` 已生效；`bpftool map dump name xdp_ports` 确认端口在 XDP 表 |

## 9. 延伸阅读

- [filters/envoy/README.md](../../filters/envoy/README.md) — 扩展仓库说明
- [04 零拷贝与租约](04-zerocopy-lease.md) — 租约机制的底层原理
- [08 §8 Envoy 场景](08-deployment-operations.md#8-envoy-sidecargateway-场景) — 部署运维视角的 Envoy 配置
- [05 §2.1 C 绑定](05-bindings-ecosystem.md#21-c--全语义基准) — C 层面零拷贝收发基准
