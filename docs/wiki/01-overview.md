# 01 项目总览

> 返回 [Wiki 总索引](../INDEX.md)

## 1. zlstack-sdk 是什么

`zlstack-sdk` 是 zlstack 用户态网络栈的**多语言 SDK 层**，在整个 z-link-net 生态中承担"业务进程 ↔ zlstackd 守护进程"之间的桥接角色。它提供两个身份：

| 角色 | 载体 | 说明 |
|------|------|------|
| **client provider（现状主路径）** | [src/client.zig](../../src/client.zig) | 实现并导出全部 `zstack_*` v1 ABI 符号，经 zlcore 走 UDS 控制面 + HugePage SHM 数据面连接 zlstackd，编译产物为 `libzlstack_sdk.so` |
| **声明层（历史形态保留）** | `lifecycle/poll/buffer/config_set/zerocopy/poller` 等模块 | 纯 `extern fn` 声明，供内嵌 provider（直接链接 `libzlstack`）场景复用 |

业务进程**无需 root 特权**、不直接操作 eBPF 或网卡：宿主机常驻 `zlstackd` 管理 AF_XDP 网卡与大页内存，SDK 负责把 C/Go/Rust/Python/Node.js 应用的调用翻译成 IPC/SHM 协议。

## 2. 在生态中的位置

```
zlstack-abi  ──── 类型/错误码/事件契约真相源（编译期依赖）
      ▲
zlcore       ──── UDS/SHM IPC 运行时基座（运行时依赖）
      ▲
zlstack-sdk  ──── 本仓库：client provider 实现 + 5 语言绑定 + Envoy filter
      ▲
应用层       ──── zlwebserver / 业务进程（Go/Rust/C/Python/Node.js）
```

- 上游契约：[zlstack-abi](../../../zlstack-abi/)（`zstack_abi.h` 与 Zig 类型定义）
- 运行时基座：[zlcore](../../../zlcore/)（`zlcore.impl.socket` 提供 listen/accept/send/recv/SHM 环操作）
- 实现提供者（内嵌模式）：[zlstack](../../../zlstack/)（`libzlstack`，与 `libzlstack_sdk.so` 二选一链接）

## 3. 仓库目录结构

```
zlstack-sdk/
├── src/                    # Zig 实现 + 声明模块
│   ├── lib.zig             # 模块入口（re-export 全部子模块）
│   ├── client.zig          # client provider：导出 zstack_* 全量符号（约 1775 行）
│   ├── types.zig           # ABI 类型重导出 + SDK 扩展类型
│   ├── lifecycle.zig       # extern 声明：引擎生命周期（8 个函数）
│   ├── poll.zig            # extern 声明：事件循环驱动（6 个函数）
│   ├── buffer.zig          # extern 声明：缓冲管理（5 个函数）
│   ├── config_set.zig      # extern 声明：运行时配置（7 个函数）
│   ├── zerocopy.zig        # extern 声明：零拷贝借用/提交（5 个函数）
│   ├── poller.zig          # extern 声明：混合轮询驱动器（6 个函数）
│   └── abi_drift_test.zig  # 编译期 ABI 漂移检测
├── include/zlstack.h       # C 头文件（薄封装，真相源为 <zstack_abi.h>）
├── bindings/               # C / Rust / Go / Python / Node.js 绑定与示例
│   ├── c/examples/         # echo_server.c、udp_echo_server.c、tcp_server.c（含 Makefile）
│   ├── rust/               # crate: zlstack（RAII）+ crates/zlstack-tokio（AsyncRead/Write）
│   ├── go/                 # package: zlstack（cgo）+ zlstacknet（net.Listener/net.Conn）
│   ├── python/             # ctypes 绑定 zlstack.py
│   └── nodejs/             # koffi FFI 绑定 zlstack.js
├── filters/envoy/          # Envoy C++ Network Filter 扩展（Kernel-Bypass 旁路）
├── tests/                  # C 侧 smoke：c_abi_smoke.c / c_link_smoke.c / c_sdk_provider.c
├── docs/                   # 本 Wiki（wiki/ 子目录）+ INTEGRATION_GUIDE.md
├── scripts/ci_gate.sh      # 8 道本地 Fail-Closed 门禁
├── build.zig / build.zig.zon
└── config.json             # 示例应用统一动态配置（端口/worker/TLS）
```

## 4. 技术栈与版本

| 项 | 值 |
|----|----|
| 实现语言 | Zig **0.16.0**（本机工具链已验证） |
| SDK 版本 | `0.2.0`（`build.zig.zon`；运行时经 `zstack_get_sdk_version()` 返回 `200`） |
| ABI 版本 | `1`（`zstack_get_api_version()`，由 build option 注入，单一真相源） |
| 公开符号前缀 | 唯一 `zstack_*`；`zlstack_*` 仅为 daemon↔zlcore 内部 hooks |
| 产物 | `zig-out/lib/libzlstack_sdk.so` + `zig-out/include/{zlstack.h, zstack_abi.h}` |

版本编码规则：`major*10000 + minor*100 + patch`（如 0.2.0 → 200），由 [build.zig](../../build.zig) 的 `-Dsdk-version` 选项注入 `build_options`，消除了此前多处硬编码字面量。

## 5. 能力清单

- **TCP 服务端/客户端**：`zstack_tcp_listen / accept / connect / conn_close`
- **UDP 原生环**：`zstack_udp_bind / sendto / recvfrom / close`（QUIC 基座，各语言可挂 quic-go / quinn / picoquic）
- **零拷贝收发**：`zstack_recv_zerocopy`（RX 借用）+ `zstack_alloc_tx_buf / zstack_send_commit`（TX 直写），带进程内租约校验
- **POSIX 拷贝语义**：`zstack_send / zstack_recv`（SDK 内部按 SHM 槽容量自动分片，>2048B 载荷不再失败）
- **Poller 多路复用**：`zstack_poller_* + zstack_poll_events`（全分片收割，微秒级超时）
- **引擎生命周期**：create/destroy/state/shutdown + eventfd 阻塞等待（无忙轮询）
- **运行时配置**：log_level/logger/cpu_affinity/numa_node/max_connections/close_timeout/poll_timeout（记录调用意图并返回旧值）
- **5 语言绑定 + Envoy filter**：见 [05 多语言绑定生态](05-bindings-ecosystem.md)

## 6. 延伸阅读

- [INTEGRATION_GUIDE.md](../INTEGRATION_GUIDE.md) — 外部应用接入指南（Go/Rust/C/Python/Node.js、容器化、性能矩阵）
- [bindings/README.md](../../bindings/README.md) — 绑定矩阵与示例运行指引
- [CHANGELOG.md](../../CHANGELOG.md) — v0.1.0 → v0.2.0 变更记录
- 本 Wiki：[Home](Home.md) · [02 架构与运行时](02-architecture.md) · [03 C ABI 契约](03-api-reference.md) · [04 零拷贝与租约](04-zerocopy-lease.md) · [05 绑定生态](05-bindings-ecosystem.md) · [06 构建测试与 Envoy](06-build-and-testing.md) · [07 运行时环境](07-runtime-environment.md) · [08 部署运维](08-deployment-operations.md) · [09 排错指南](09-troubleshooting.md) · [10 绑定 API 映射](10-binding-api-map.md) · [11 源码导读](11-source-code-map.md) · [12 POSIX 迁移](12-posix-migration.md) · [13 术语表与 FAQ](13-glossary-faq.md) · [14 版本演进](14-versioning-changelog.md) · [15 Envoy Filter](15-envoy-filter.md)
