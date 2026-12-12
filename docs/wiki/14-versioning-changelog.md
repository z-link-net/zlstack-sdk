# 14 版本演进与变更记录

> 返回 [Wiki 总索引](../INDEX.md) · [Home](Home.md)
>
> **文档标识**：`CURRENT`

## 1. 三套版本轴

zlstack-sdk 存在三套独立的版本标识，各有不同的含义与消费场景：

| 版本轴 | 编码规则 | 当前值 | 来源 | 消费方 |
|--------|----------|--------|------|--------|
| **SDK 版本** | `major*10000 + minor*100 + patch` | `200`（v0.2.0） | [build.zig](../../build.zig) `-Dsdk-version` → `build_options` | `zstack_get_sdk_version()` / `ZLSTACK_SDK_VERSION` 宏 |
| **ABI 版本** | 整数递增 | `1` | 同上 `-Dapi-version=1` | `zstack_get_api_version()` / `ZLSTACK_API_VERSION` 宏 |
| **build.zig.zon 版本** | SemVer 字符串 | `0.2.0` | [build.zig.zon](../../build.zig.zon) `.version` | Zig 包管理器 |

三套版本均由 `build.zig` 的 build option 单一真相源注入，消除了此前多处硬编码字面量。调用方可在初始化前检查 `zstack_get_api_version()` 与 `zstack_get_sdk_version()` 做版本协商（详见 [03 §7](03-api-reference.md#7-版本协商)）。

## 2. 版本协商机制

```c
// 启动自检（初始化前可调用）
uint32_t api = zstack_get_api_version();    // → 1
uint32_t sdk = zstack_get_sdk_version();     // → 200
assert(api == ZLSTACK_API_VERSION);          // 头文件与库一致
assert(sdk == ZLSTACK_SDK_VERSION);
```

- `zstack_get_api_version()` 在**引擎创建前**即可调用（不依赖初始化状态）；
- 头文件宏 `ZLSTACK_API_VERSION=1`、`ZLSTACK_SDK_VERSION=200` 由 [include/zlstack.h](../../include/zlstack.h) 定义；
- 库与应用头文件版本撕裂时早失败，避免 ABI 不兼容导致的内存损坏。

## 3. ABI 兼容性纪律

- **v1 ABI 契约冻结**：错误码值、结构体布局（Config=56B / Event=64B / Buf=32B）、事件空间 1–8 不得重排；
- 新增字段只能落 `reserved` 区（Config 尾 32B / Event 尾 32B）；
- ABI 漂移检测由 [src/abi_drift_test.zig](../../src/abi_drift_test.zig) 5 个编译期 test 块守护（详见 [06 §3.2](06-build-and-testing.md)）；
- C 侧由 [tests/c_abi_smoke.c](../../tests/c_abi_smoke.c) 的 `static_assert` 镜像守护；
- 符号面完整性由 `ci_gate.sh` GATE 3 检查（头文件声明符号 ⊆ 导出表，空集才过）。

## 4. 历史版本迁移（破坏性，v1.0 起无兼容层）

| 旧 API（v0.1 / `zlstack_*` 前缀） | 新 API（v1.0 / `zstack_*` 前缀） |
|----|-----|
| `#include <zlstack.h>` 独立声明 | `#include <zstack_abi.h>`（`zlstack.h` 变薄封装） |
| `zlstack_init(...)` | `zstack_engine_create(...)` |
| `zlstack_tcp_listen(...)` | `zstack_tcp_listen(...)` |
| `zlstack_wait_events(...)` | `zstack_poll(...)` |
| `ZLSTACK_SUCCESS`（旧枚举） | 同名值冻结（见 [03 §3](03-api-reference.md)） |
| `zlstack_client_init / destroy` | `zstack_engine_create / destroy` |
| 其余 `zlstack_*` 门面 | 同名换前缀 `zstack_*` |

历史 API 自 v1.0 起**物理删除**，无兼容层。迁移路径见 [03 §6](03-api-reference.md) 与 [12 POSIX 迁移](12-posix-migration.md)。

## 5. CHANGELOG 摘要

> 完整 CHANGELOG 见 [CHANGELOG.md](../../CHANGELOG.md)。

### v0.2.0 (2026-10-26)

**P0 — 安全与正确性**

1. `zstack_wait_for_shutdown` 从 1ms 忙轮询改为 `eventfd(2)` + `poll(2)` 阻塞等待。eventfd 懒初始化，destroy 时关闭防泄漏。
2. PollerObj 内存泄漏防护：全局 poller 注册表（`g_pollers[64]`），`engine_destroy` 自动 `destroyAllPollers()` 兜底。
3. 物理删除废弃 `error.zig`（`fromZig` 无消费者）。

**P1 — API 一致性与绑定修复**

4. Python 绑定 `is_initialized()` bug 修复（原误调 `zstack_is_running()`）。
5. Go / Rust / Node.js 绑定补齐缺失 API（生命周期/配置/版本查询共 17 个函数）。
6. `zstack_tcp_connect` 参数校验：空字符串/超长主机名（>253）返回 `INVALID`。
7. 回调类型签名统一：`msg` 参数从 `?*const u8` 改为 `?[*:0]const u8`（NUL 终止）。

**P2 — 性能优化**

8. `poll_events` worker 遍历：首个 worker 完整超时，后续 0（非阻塞）。
9. PollerObj entries 线性搜索（<64 条目比 HashMap 更快）。
10. `zstack_buf_release_slice_batch` 批量释放语义注释与策略。

**P3 — 测试覆盖**

11. 并发安全测试（多线程 poller add/del + create/destroy）。
12. UDP 路径单元测试（bind/close/sendto/recvfrom 参数校验）。
13. Rust FFI 补齐缺失声明（11 个函数）。
14. `c_sdk_provider.c` 完整性验证。

**P4 — 生态与工程**

15. 新增 `CHANGELOG.md`，版本升至 `0.2.0`。
16. API 版本协商机制：新增 `zstack_get_api_version()` 导出。

### v0.1.0 (2026-10-20)

初始发布。

---

## 6. 升级指南

### 从 v0.1.0 升级到 v0.2.0

1. **重新构建**：`rm -rf .zig-cache && zig build`（版本注入方式变更）；
2. **检查版本协商**：启动自检 `get_api_version()==1`、`get_sdk_version()==200`；
3. **Go/Rust/Node.js 绑定**：v0.2.0 一次性补齐了缺失 API，确认绑定的 `ci_gate.sh` GATE 4–7 全绿；
4. **Python 绑定**：`is_initialized()` 已修复，不再误调 `is_running()`；
5. **回调签名**：`zstack_set_logger` 的 msg 参数类型变更，若有自定义日志回调需同步调整 C 签名；
6. **eventfd**：`wait_for_shutdown` 不再 1ms 忙轮询，CPU 空闲时占用显著降低（正面变更）。

### ABI 兼容性保证

- v1 ABI 契约冻结，v0.1→v0.2 无 ABI 破坏（类型布局/错误码/事件值不变）；
- v0.2 的新增 API（`get_api_version` 等）不影响旧调用方；
- `ci_gate.sh` GATE 3 保证头文件声明符号 ⊆ 库导出表，不会"头文件承诺、库里没有"。

## 7. 跨仓版本对齐

zlstack-sdk 版本与上游仓库版本的对应关系：

| zlstack-sdk | zlstack-abi | zlcore | zlstack（daemon） | 说明 |
|-------------|-------------|--------|-------------------|------|
| v0.2.0 | v1 ABI | `.backend = .zlstack` | zlstackd v1.0+ | 当前稳定版 |
| v0.1.0 | v1 ABI | 同上 | 同上 | 初始发布 |

> **注意**：ABI 版本（=1）由 zlstack-abi 定义，SDK 版本（=200）由本仓库 build.zig.zon 定义。二者独立演进——ABI 版本不变意味着 C 调用面向后兼容，SDK 版本变更可能包含实现层修复与绑定补齐。
