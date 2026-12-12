# 11 源码导读与维护地图

> 返回 [Wiki 总索引](../INDEX.md)

本页面向**维护 SDK 本体的人**：哪个文件负责什么、`client.zig` 内部怎么分段、改了某类东西还要连带同步哪些面。行为语义看 [02 架构](02-architecture.md) / [03 API 参考](03-api-reference.md)，这里只讲"代码在哪、改哪里"。

> 行号基于当前 `src/client.zig`（1775 行）版本，仅作导航锚点，重构后需重新核对。

## 1. src/ 文件职责

| 文件 | 行数 | 角色 |
|------|------|------|
| [client.zig](../../src/client.zig) | 1775 | **唯一实现体**：全部 `zstack_*`/`zlstack_*` 导出符号 + 进程级全局状态 + 20 个内嵌单测 |
| [lib.zig](../../src/lib.zig) | 67 | Zig 模块入口：re-export 子模块，`comptime` 块强制引用以注册 `abi_drift_test.zig` 的测试 |
| [types.zig](../../src/types.zig) | 149 | ABI 类型重导出（`types.zig` 不自定义 ABI 布局）+ 5 个 SDK 扩展类型 |
| [abi_drift_test.zig](../../src/abi_drift_test.zig) | 79 | 漂移检测：错误码/结构体尺寸/事件值必须与 `zlstack_abi` 一致；断言"声明层不引入实现模块" |
| [lifecycle.zig](../../src/lifecycle.zig) | 48 | `extern fn` 声明：引擎生命周期（8 个） |
| [poll.zig](../../src/poll.zig) | 40 | `extern fn` 声明：事件循环驱动（6 个，v1 简化契约：出错返回 0） |
| [buffer.zig](../../src/buffer.zig) | 32 | `extern fn` 声明：缓冲管理（5 个） |
| [config_set.zig](../../src/config_set.zig) | 39 | `extern fn` 声明：运行时配置（7 个） |
| [zerocopy.zig](../../src/zerocopy.zig) | 24 | `extern fn` 声明：零拷贝借用/提交（5 个） |
| [poller.zig](../../src/poller.zig) | 24 | `extern fn` 声明：poller 多路复用（6 个） |

**声明模块 vs 实现模块的关键区别**：`lifecycle/poll/buffer/config_set/zerocopy/poller` 只有 `pub extern fn` 声明（类型契约 + 文档注释），任何 provider 都可满足；`client.zig` 是 `libzlstack_sdk.so` 的**实现方**。`abi_drift_test.zig` 用编译器强制这条边界——声明层永远不得 import 实现模块（见 [02 §7](02-architecture.md#7-模块入口-libzig)）。

## 2. client.zig 内部布局

| 行号段 | 内容 |
|--------|------|
| 1–16 | 模块头注释（职责声明：C-ABI 运行时 + daemon IPC 桥） |
| 17–106 | `EngineLifecycle`：进程级单例状态机（`initialized/runtime_started/listen_port/listener_id/shutdown_requested`） |
| 107–146 | Ops 注入结构：`SocketLifecycleOps(107)` / `SocketAcceptOps(121)` / `SocketPollOps(131)`——测试可换 mock |
| 147–189 | 引擎全局：`g_engine(147)`、`g_shutdown_eventfd(152)`、eventfd 懒初始化与 drain |
| 190–280 | 租约与缓存：`g_leases(190)`、`g_worker_count_cache(220)`、`LeaseBorrowTag(261)`、租约拒绝计数(265–267) |
| 282–386 | Poller 实体：`PollerEntry(287)`、`MAX_POLLERS=64(295)`、`g_pollers` 数组(296)、`PollerObj(337)`、`asPoller` 非法指针检测 |
| 387–511 | `ConfigIntent(392)` + `g_config_intent(401)`、日志/关闭回调、`g_globals_lock(409)`；尾部为事件收割辅助函数 `socketEventType(428)` / `pollQueuedEvents(445)` / `acceptReadyIntoEvents(478)` |
| 512–538 | 内部 FFI hooks（`__zlstack_runtime_ready`、`zlstack_reap_on*`、`zlstack_drive_once`、`zlstack_ipc_close_conn`）——满足 zlcore 链接，非公共 API |
| 539–633 | **§1 Lifecycle & Initialisation**：create/destroy/state/版本/关闭等待/on_shutdown |
| 634–706 | **§2 Port Binding & Connection Accept**：TCP listen/accept/connect/close、UDP bind/sendto/recvfrom/close |
| 707–913 | **§3 Zero-Copy RX/TX & Buffer Lease**：`recv_zerocopy`、`release_slice(_batch)`、`alloc_tx_buf`、`send_commit`，以及 POSIX 拷贝语义 `send/recv`（内部分片） |
| 914–1032 | **§4 Poller & Event Multiplexing**：poller CRUD + `poll_events` 全分片收割 |
| 1033–1088 | **§5 Configuration & Logging**：`set_log_level/logger/cpu_affinity/numa_node/max_connections/close_timeout/poll_timeout` |
| 1089–1138 | **§6 Legacy v1 Poll/Buffer Symbols**：`poll_one/poll/poll_on/poll_batch/drive_once/drive_until_event`、`buf_release*`、`buf_pool_*` |
| 1139–1775 | 内嵌单元测试（20 个 `test` 块，命名前缀对应问题编号 `P0-x/P1-x/P3-x/P4-x`） |

## 3. 进程级全局状态

| 全局 | 位置 | 读写纪律 |
|------|------|----------|
| `g_engine` | 147 | 全部操作持 `EngineLifecycle.lock`（自旋锁）串行化；create 单线程契约 |
| `g_shutdown_eventfd` | 152 | 懒初始化；`markShutdownRequested` 后写 1 唤醒；destroy 关闭防泄漏 |
| `g_leases` | 190 | 内部自带锁；`recv_zerocopy/alloc_tx_buf` 登记，`release_slice/send_commit` 校验 |
| `g_worker_count_cache` | 220 | 首次 `poll_events` 后缓存；**禁止**在热路径调 `getWorkersCount`（会 getenv/解析文件） |
| 租约拒绝计数 ×3 | 265–267 | 原子累加；日志按"首次 + 每 1024 次"限流，排查见 [09 §3.1](09-troubleshooting.md#31-日志出现-reject-invaliddoublestale-lease-release) |
| `g_pollers[64]` + `g_pollers_lock` | 295–297 | create 注册 / destroy 注销 / `asPoller` 查表校验；destroy 兜底 `destroyAllPollers()` |
| `g_config_intent` | 401 | set_* 写、get 类读；返回旧值语义的载体 |
| 回调全局 ×2 | 402–405 | `g_globals_lock` 锁内注册、锁外触发（防回调内 set_* 自死锁） |

## 4. 场景 → 落点

| 任务 | 改哪里 | 必须连带 |
|------|--------|----------|
| 新增一个 C ABI 函数 | 先在 `zlstack-abi` 加契约 → `client.zig` 对应章节 `pub export fn` → `include/zlstack.h` 声明 | 五套绑定 + `ci_gate.sh` GATE 3（符号 ⊆ 导出表）/ GATE 4–7 + [10 映射表](10-binding-api-map.md) |
| 调整零拷贝语义 | `client.zig §3` + `LeaseBorrowTag`/`g_leases` 调用点 | [04 租约](04-zerocopy-lease.md)、[09 §3](09-troubleshooting.md)、各绑定 `Drop/Release` |
| 改 `poll_events` 收割顺序 | `§4 poll_events`（首个 worker 用完整超时，其余 0） | [02 §3.2](02-architecture.md#32-poll_events-收割语义)、Go reactor / Rust tokio 唤醒逻辑 |
| 改错误码或事件值 | 只在 `zlstack-abi` 改（值冻结，禁重排） | `abi_drift_test.zig`、`ci_gate` GATE 6/7、全部绑定常量 |
| 加运行时配置项 | `ConfigIntent` + `§5` | `zlstack_config_t.reserved` 只 append、[07 §2](07-runtime-environment.md) |
| 加测试 | 文件尾部（与问题编号同前缀） | `zig build test` 计数会变化，[06](06-build-and-testing.md) |
| 新增语言绑定 | `bindings/<lang>/` | `ci_gate.sh` 增 GATE + [05](05-bindings-ecosystem.md)/[10](10-binding-api-map.md) 登记 |

## 5. 测试布局

| 层 | 位置 | 覆盖 |
|----|------|------|
| Zig 单测 | `client.zig` 1139–1775（20 个） | 生命周期状态机、mock ops 的 accept/poll、poller 并发 add/del、UDP/connect 参数校验、poller 泄漏兜底、版本协商 |
| ABI 漂移 | `abi_drift_test.zig`（编译期 + test） | 错误码值、Config/Event/Buf 尺寸、声明层完整性、不得暴露 `zig_api` |
| C smoke | `tests/c_abi_smoke.c`、`c_link_smoke.c`、`c_sdk_provider.c` | C 头文件可用性、链接方式、未初始化状态基线 |
| 门禁 | `scripts/ci_gate.sh`（8 gate） | 符号面、Python/Node 契约断言、多语言构建 |

改完必跑：`zig build test`（25 个用例）→ `bash scripts/ci_gate.sh`（全量 8 gate，需完整工具链）。

## 6. 文档同步纪律

- 改「行为」→ 同步 02/04；改「函数签名/错误码」→ 同步 03/09；
- 改「环境变量/配置优先级」→ 07；改「部署/链接方式」→ 08；
- 改「ABI 契约/版本号」→ 同步 [14 版本演进](14-versioning-changelog.md) + CHANGELOG.md；
- 新增/修改术语 → 同步 [13 术语表与 FAQ](13-glossary-faq.md)；
- 改 Envoy filter → 同步 [15 Envoy Filter](15-envoy-filter.md) + filters/envoy/README.md；
- 新增页面后回 [INDEX.md](../INDEX.md) 和 [Home](Home.md) 登记，并校验全站相对链接与锚点（见 [INDEX 维护约定](../INDEX.md#文档维护约定)）。
