# zlstack-sdk Wiki 首页

> 状态：CURRENT（2026-12-21 源码核查）。`src/` 21 个 `.zig`、3,615 行；顶层测试 41 项命名
> + 1 项匿名（静态声明数）；本 Wiki 16 页。测试与门禁未在本次核查中运行，仅做静态声明核对。
> 通用编写风格见跨仓基线 [docs/coding-conventions.md](../../../docs/coding-conventions.md)；本仓 `extern fn`/`export fn` 的 snake_case 符号属于基线 §6 例外。

**zlstack-sdk** 是 Z-Link-Net 高性能用户态网络栈的 **多语言 SDK 层**，
为业务进程提供统一的 C ABI 运行时接口（`zstack_*` v1 契约），
经 UDS 控制面 + HugePage SHM 数据面连接常驻 `zlstackd` 守护进程，
并附带 C / Rust / Go / Python / Node.js 五语言绑定与 Envoy C++ Network Filter 扩展。

业务进程**无需 root 特权**、不直接操作 eBPF 或网卡：
宿主机常驻 `zlstackd` 管理 AF_XDP/DPDK 网卡与大页内存，
SDK 负责把应用的调用翻译成 IPC/SHM 协议。

---

## 📖 核心能力一览

| 能力 | 说明 | Wiki 页面 |
|------|------|-----------|
| 双 Provider 模型 | client provider（UDS+SHM 连接 daemon）与 embedded provider（进程内嵌），互斥链接 | [02 架构与运行时](02-architecture.md) |
| 60 个 `zstack_*` C ABI 导出 | 生命周期(10) + Socket 门面(10) + 零拷贝/POSIX 收发(9) + Poller(6) + Legacy 驱动(6) + 配置/缓冲(10) + DNS(6) + Lend(2) + Socket 统计快照(1) | [03 C ABI 契约](03-api-reference.md) |
| 零拷贝收发与租约校验 | RX 借用 + TX 直写，LeaseTracker 防双归还/伪造/ABA/跨连接冒用 | [04 零拷贝与租约](04-zerocopy-lease.md) |
| 5 语言绑定 + Envoy Filter | C/Rust/Go/Python/Node.js 全覆盖，RAII/Finalizer/ctypes/koffi 各语言惯用法 | [05 绑定生态](05-bindings-ecosystem.md) |
| 9 道 Fail-Closed CI 门禁 | 符号面完整性 + 多语言构建/契约断言 + Envoy CMake（`scripts/ci_gate.sh`，另有 `.github/workflows/ci.yml`） | [06 构建与 CI](06-build-and-testing.md) |
| Socket 统计快照 | `zstack_get_socket_stats` 填充 `zstack_socket_stats_t`（首字段 `struct_size` 供版本协商） | [03 §4.7](03-api-reference.md) |
| HTTP 跨语言互操作测试 | `tests/http_interop/`：同一 HTTP 用例在各语言绑定间交叉验证 HTTP/1.1/2/3 行为一致（手动矩阵，非默认 CI） | [06 构建与测试](06-build-and-testing.md) |
| UDP ownership 退役清理 | 2026-12-21：移除 `UnsupportedUdpOwnershipProtocol` 错误日志分支；UDP ownership 协议已从 ABI/daemon 删除，SDK 仅保留本地租约语义 | [04 zerocopy](04-zerocopy-lease.md) |
| 背压保留前缀 | 各语言绑定 `sendWithProgress`：遇背压保留已提交前缀并返回 `bytesWritten` | [04 §6](04-zerocopy-lease.md) |
| 非特权容器化部署 | 仅挂载 UDS + 大页，无需 `--privileged` 或 `CAP_NET_ADMIN` | [08 部署与运维](08-deployment-operations.md) |
| POSIX socket/epoll 迁移 | 调用对照表 + 事件循环改写模板 + 10 条语义差异清单 | [12 POSIX 迁移](12-posix-migration.md) |
| Envoy Kernel-Bypass 旁路 | IoHandle/TransportSocket 桥接零拷贝面，Sidecar/Gateway 渐进采用 | [15 Envoy Filter](15-envoy-filter.md) |

---

## 🗺️ Wiki 页面索引

| # | 页面 | 内容 | 适合谁 |
|---|------|------|--------|
| 01 | [项目总览](01-overview.md) | 定位、生态位置、目录结构、版本、能力清单 | 新成员 / 首次评估者 |
| 02 | [架构与运行时](02-architecture.md) | 双 provider 模型、内部状态、事件模型、关闭流程、线程纪律 | 维护者 / 排障者 |
| 03 | [C ABI 契约与 API 参考](03-api-reference.md) | 类型/错误码/60 个函数逐条语义、历史迁移 | 全部使用者 |
| 04 | [零拷贝与租约机制](04-zerocopy-lease.md) | SHM 数据面、RX/TX 借用-提交、租约校验与降级 | 性能敏感路径开发者 |
| 05 | [多语言绑定生态](05-bindings-ecosystem.md) | 5 语言绑定矩阵、config.json、性能速览 | 业务接入开发者 |
| 06 | [构建、测试与 CI 门禁](06-build-and-testing.md) | zig build 全步骤、三层测试、8 道 CI gate、Envoy | 贡献者 / CI 维护者 |
| 07 | [运行时环境与配置](07-runtime-environment.md) | 环境变量全表、超时单位陷阱、日志级别 | 运维 / 接入开发者 |
| 08 | [部署与运维](08-deployment-operations.md) | 五语言链库方式、systemd/Docker/K8s、优雅停机 | SRE / 平台工程师 |
| 09 | [排错指南](09-troubleshooting.md) | 错误码驱动 症状→定位→处置、自检工具链 | 排障所有人 |
| 10 | [绑定层 API 映射速查](10-binding-api-map.md) | C→Rust/Go 逐项映射、EOF/错误惯用法差异 | 绑定开发者 |
| 11 | [源码导读与维护地图](11-source-code-map.md) | src/ 文件职责、client 及其拆分模块、场景→落点 | SDK 维护者 |
| 12 | [从 POSIX socket/epoll 迁移](12-posix-migration.md) | 调用对照表、事件循环改写、迁移清单 | 存量应用改造者 |
| 13 | [术语表与 FAQ](13-glossary-faq.md) | 术语定义、常见维护问题、高频提问 | 所有人 |
| 14 | [版本演进与变更记录](14-versioning-changelog.md) | 三套版本轴、v0.1→v0.2 变更、迁移指南 | 升级 / 兼容性评估 |
| 15 | [Envoy Network Filter 扩展](15-envoy-filter.md) | C++ IoHandle/TransportSocket 桥接、CMake/Bazel 构建、配置样例 | Envoy / Service Mesh 集成方 |

---

## 🧭 按角色的阅读路径

| 你是…… | 建议顺序 |
|---------|-----------|
| **新人 / 首次接触** | [01 总览](01-overview.md) → [05 绑定生态](05-bindings-ecosystem.md) → [INTEGRATION_GUIDE](../INTEGRATION_GUIDE.md) → [07 配置](07-runtime-environment.md) |
| **存量应用迁移**（socket/epoll → SDK） | [12 POSIX 迁移](12-posix-migration.md) → [05 绑定](05-bindings-ecosystem.md) → [09 排错 §1](09-troubleshooting.md) |
| **性能/零拷贝深度使用** | [04 零拷贝](04-zerocopy-lease.md) → [03 §4.3](03-api-reference.md) → [09 §2 背压](09-troubleshooting.md) |
| **上生产** | [07 运行时环境](07-runtime-environment.md) → [08 部署](08-deployment-operations.md) → [09 §1 连接自检](09-troubleshooting.md) |
| **维护 SDK 本体** | [11 源码导读](11-source-code-map.md) → [02 架构](02-architecture.md) → [03 API](03-api-reference.md) → [06 CI](06-build-and-testing.md) → [10 映射](10-binding-api-map.md) |
| **Envoy / Service Mesh** | [15 Envoy Filter](15-envoy-filter.md) → [05 §2.1 C 绑定](05-bindings-ecosystem.md) → [08 §8 Envoy 场景](08-deployment-operations.md) |
| **升级 / 兼容性** | [14 版本演进](14-versioning-changelog.md) → [03 §6 历史 API 迁移](03-api-reference.md) → [13 FAQ](13-glossary-faq.md) |

---

## 📐 契约速查（布局摘要）

| 类型 | 大小 | 源码 | C 符号 |
|------|------|------|--------|
| `zlstack_config_t` | 56 B | [zstack_abi.h](../../../zlstack-abi/include/zstack_abi.h) `Config` | `zlstack_config_t` |
| `zlstack_event_t` | 64 B | 同上 `Event` | `zlstack_event_t` |
| `zlstack_buf_t` | 32 B | [zstack_abi.h](../../../zlstack-abi/include/zstack_abi.h) `ZlstackBuf` | `zlstack_buf_t` |
| 句柄（conn/listener/udp） | 8 B (u64) | 同上 `Handle` | `zlstack_handle_t` |
| 错误码 | 4 B (`enum(c_int)`) | 同上 `Error` | `zlstack_error_t` + `ZLSTACK_*` 宏 |

---

## 🔗 快速入口

- **完整文档索引**：[INDEX.md](../INDEX.md)
- **仓库 README**：[README.md](../../README.md)
- **接入指南**：[INTEGRATION_GUIDE.md](../INTEGRATION_GUIDE.md)
- **变更记录**：[CHANGELOG.md](../../CHANGELOG.md)
- **C 头文件**：[zlstack.h](../../include/zlstack.h)（薄封装） / [zstack_abi.h](../../../zlstack-abi/include/zstack_abi.h)（真相源）
- **构建脚本**：[build.zig](../../build.zig)
- **CI 门禁**：[ci_gate.sh](../../scripts/ci_gate.sh)

---

## 🚀 快速上手（30 秒）

```bash
zig build                 # 产出 zig-out/lib/libzlstack_sdk.so（Zig 0.16）
zig build test            # Zig 单测 + 漂移检测 + C ABI/SDK provider smoke（无需 daemon）
bash scripts/ci_gate.sh   # 9 道全量门禁（含 Rust/Go/Python/Node.js/Envoy）
```

最小调用序列（C，client provider）：

```c
#include <zlstack.h>
zlstack_config_t cfg = ZLSTACK_CONFIG_DEFAULT;
zstack_engine_create(&cfg);          // 连接 zlstackd（UDS + SHM）
uint64_t listener; zstack_tcp_listen(8443, &listener);
// poller_create → poller_add(listener, EVENT_ACCEPT_READY) → poll_events 事件循环
zstack_signal_shutdown(); zstack_wait_for_shutdown(5000);
```

## 本 Wiki 的维护约定

- 内容以源码为唯一事实来源；与代码冲突时以代码为准并回头修订本 Wiki。
- ABI 相关描述（类型布局/错误码/事件空间/租约语义）必须与 `src/client.zig`、`include/zlstack.h` 注释同步核对。
- 新增页面放入 `docs/wiki/`，并在 [INDEX.md](../INDEX.md) 登记。
- 文档更新后校验全站相对链接与锚点，确保无断链。
