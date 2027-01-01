# zlstack-sdk Repo Wiki 总索引

> 架构图：[archify/zlstack-sdk-architecture.html](archify/zlstack-sdk-architecture.html)

> **zlstack-sdk** — zlstack 用户态网络栈的多语言 SDK：client provider（`libzlstack_sdk.so`，经 UDS 控制面 + HugePage SHM 数据面连接 zlstackd）+ 5 语言绑定 + Envoy filter 扩展。
>
> 代码真相源：[src/client.zig](../src/client.zig)（全部 `zstack_*` 导出实现）；ABI 契约真相源：[zstack_abi.h](../../zlstack-abi/include/zstack_abi.h)。
>
> Wiki 首页：[Home](wiki/Home.md) · 完整页面索引见下表。

## Wiki 页面

| 页面 | 内容 | 适合谁 |
|------|------|--------|
| [Home 首页](wiki/Home.md) | 核心能力一览、页面索引、按角色阅读路径、契约速查、快速上手 | 所有人，入门第一站 |
| [01 项目总览](wiki/01-overview.md) | 定位、生态位置、目录结构、版本、能力清单 | 新成员 / 首次评估者 |
| [02 架构与运行时](wiki/02-architecture.md) | 双 provider 模型、client provider 内部状态、事件模型、关闭流程、线程纪律 | 维护者 / 排障者 |
| [03 C ABI 契约与 API 参考](wiki/03-api-reference.md) | 类型/错误码/60 个 `zstack_*` 函数逐条语义、历史 API 迁移 | 全部使用者 |
| [04 零拷贝与租约机制](wiki/04-zerocopy-lease.md) | SHM 数据面、RX/TX 借用-提交流程、租约校验与降级、分片语义 | 性能敏感路径开发者 |
| [05 多语言绑定生态](wiki/05-bindings-ecosystem.md) | C/Rust/Go/Python/Node.js 绑定矩阵、config.json 规范、性能速览 | 业务接入开发者 |
| [06 构建、测试与 CI 门禁](wiki/06-build-and-testing.md) | zig build 全步骤、三层测试体系、9 道 CI gate、Envoy filter | 贡献者 / CI 维护者 |
| [07 运行时环境与配置](wiki/07-runtime-environment.md) | 环境变量全表（IPC 路径/worker 数优先级）、超时单位陷阱、日志级别 | 运维 / 接入开发者 |
| [08 部署与运维](wiki/08-deployment-operations.md) | 五语言链库方式、systemd/Docker/K8s 非特权部署、优雅停机、可观测性 | SRE / 平台工程师 |
| [09 排错指南](wiki/09-troubleshooting.md) | 错误码驱动的症状→定位→处置（连接/背压/租约/语义陷阱）、自检工具链 | 排障所有人 |
| [10 绑定层 API 映射速查](wiki/10-binding-api-map.md) | C→Rust/Go 逐项映射、EOF/错误惯用法差异、跨语言移植纪律 | 绑定开发者 |
| [11 源码导读与维护地图](wiki/11-source-code-map.md) | src/ 文件职责、client.zig 内部分段、全局状态、场景→落点、测试布局 | SDK 维护者 |
| [12 从 POSIX socket / epoll 迁移](wiki/12-posix-migration.md) | 调用对照表、事件循环改写模板、语义差异与迁移清单 | 存量应用改造者 |
| [13 术语表与 FAQ](wiki/13-glossary-faq.md) | 术语定义（20 个）、常见维护问题（17 条 FAQ） | 所有人 |
| [14 版本演进与变更记录](wiki/14-versioning-changelog.md) | 三套版本轴、版本协商、ABI 兼容性纪律、v0.1→v0.2 变更摘要、升级指南 | 升级 / 兼容性评估 |
| [15 Envoy Network Filter 扩展](wiki/15-envoy-filter.md) | C++ IoHandle/TransportSocket 桥接、CMake/Bazel 构建、配置样例、排错 | Envoy / Service Mesh 集成方 |

## 既有文档

- [INTEGRATION_GUIDE.md](INTEGRATION_GUIDE.md) — 第三方语言与外部项目接入指南（全协议栈实测矩阵、容器化部署、调优排错）
- [../bindings/README.md](../bindings/README.md) — 绑定总入口与示例运行指引
- [../bindings/go/README.md](../bindings/go/README.md) / [../bindings/rust/README.md](../bindings/rust/README.md) — 语言级 SDK 说明
- [../filters/envoy/README.md](../filters/envoy/README.md) — Envoy C++ Network Filter 扩展
- [../README.md](../README.md) — 项目入口 · [../CHANGELOG.md](../CHANGELOG.md) — 变更记录

## 按角色阅读路径

- **首次接入**：[Home](wiki/Home.md) → 01 → 05 → [INTEGRATION_GUIDE](INTEGRATION_GUIDE.md) 对应语言章节 → 07 §2（配置）
- **存量应用迁移**（socket/epoll → SDK）：12 → 05（选绑定）→ 09 §1（连接类自检）
- **性能/零拷贝深度使用**：04 → 03 §4.3 → 09 §2（背压类）
- **上生产**：07 → 08 → 09 §1（连接类自检）
- **维护 SDK 本体**：11 → 02 → 03 → 06 → 10
- **Envoy / Service Mesh**：[15](wiki/15-envoy-filter.md) → 05 §2.1 → 08 §8
- **升级 / 兼容性**：[14](wiki/14-versioning-changelog.md) → 03 §6 → [13 FAQ](wiki/13-glossary-faq.md)
- **查术语 / FAQ**：[13](wiki/13-glossary-faq.md) → 按需跳转详细页

## 快速上手（30 秒）

```bash
zig build                 # 产出 ../zig-out/lib/libzlstack_sdk.so（Zig 0.16）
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

## 文档维护约定

- 新增页面放入 `docs/wiki/`，并在本索引登记；
- ABI 相关描述（类型布局/错误码/事件空间/租约语义）必须与 `src/client.zig`、`include/zlstack.h` 注释同步核对；
- 文档更新后校验全站相对链接与锚点，确保无断链。
