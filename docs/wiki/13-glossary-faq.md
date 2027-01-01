# 13 术语表与 FAQ

> 返回 [Wiki 总索引](../INDEX.md) · [Home](Home.md)

## 1. 术语表

| 术语 | 定义 | 参考 |
|------|------|------|
| **ABI** | Application Binary Interface。v1 ABI 是 zlstack-abi 仓库定义的 C 头文件契约（类型布局、错误码、事件值、函数签名），值冻结不得重排。 | [03 §1](03-api-reference.md) |
| **client provider** | SDK 的主路径形态：编译为 `libzlstack_sdk.so`，经 UDS 控制面 + HugePage SHM 数据面连接 `zlstackd` 守护进程。 | [02 §1](02-architecture.md) |
| **embedded provider** | SDK 的历史形态：业务进程内嵌链接 `libzlstack`（zlstack 仓库产出），进程内直接操作网卡。与 client provider **互斥**。 | [02 §1](02-architecture.md) |
| **zlstackd** | zlstack 用户态网络栈守护进程，管理 AF_XDP/DPDK 网卡与大页内存。业务进程通过 SDK 连接它。 | [08 §1](08-deployment-operations.md) |
| **UDS** | Unix Domain Socket。控制面 IPC 路径，默认 `/var/run/zlstack.sock`，生产 systemd 单元为 `/run/zlstack/zlstack.sock`。 | [07 §1](07-runtime-environment.md) |
| **SHM** | Shared Memory（大页共享内存）。数据面缓冲池，槽位固定容量（典型 2048B），RX/TX 无锁环形队列。 | [04 §1](04-zerocopy-lease.md) |
| **UMEM** | AF_XDP 使用的用户态内存区域，在 SDK 语境下与 SHM 缓冲池同义。 | [04 §1](04-zerocopy-lease.md) |
| **lease_id** | 零拷贝租约标识符。位布局 `generation(15b) \| worker(1b) \| slot_index`，每次槽位复用 generation 自增。 | [04 §4](04-zerocopy-lease.md) |
| **LeaseTracker** | SDK 进程内租约登记表（`g_leases`），守护双归还/伪造/旧代归还/跨连接冒用。 | [04 §4](04-zerocopy-lease.md) |
| **poller** | 多路复用实例（`zstack_poller_create` 产出），全局上限 64，登记表用于 UDP 兴趣补发和句柄校验。 | [02 §3.2](02-architecture.md) |
| **handle（句柄）** | 8 字节 `u64`，编码 `shard(16b) \| type(1b) \| index(47b)`。**不是文件描述符**，不能传给 `epoll_ctl/fcntl/close`。 | [12 §1](12-posix-migration.md) |
| **listener_id_lo32** | `zlstack_event_t` offset 4 的字段，`ACCEPT_READY` 交付新连接时携带 listener 低 32 位；空通知与其余事件为 0。 | [03 §2.2](03-api-reference.md) |
| **WOULD_BLOCK** | 错误码 -1。表示操作会阻塞，调用方需注册事件后重试。**是返回值不是异常**。 | [03 §3](03-api-reference.md) |
| **BACKEND_UNAVAILABLE** | 错误码 -6。重复 `engine_create` 或 daemon 不可达时返回。 | [09 §1.1](09-troubleshooting.md) |
| **Ops 注入** | client.zig 的可测试性设计：生命周期/accept/poll 通过 `anytype ops` 参数调用，生产路径注入真实 ops，测试注入 mock。 | [02 §2.2](02-architecture.md) |
| **ABI 漂移检测** | `abi_drift_test.zig` 的 5 个编译期 test 块，守护 SDK 声明层不偏离 zlstack-abi 契约。 | [06 §3.2](06-build-and-testing.md) |
| **FAIL-CLOSED 门禁** | `scripts/ci_gate.sh` 的 8 道检查，任一失败即退出非零。Gate 3 检查头文件符号 ⊆ 导出表。 | [06 §5](06-build-and-testing.md) |
| **RAII** | Resource Acquisition Is Initialization。Rust 绑定用 Drop trait 自动归还租约/销毁引擎。 | [04 §6](04-zerocopy-lease.md) |
| **SPSC** | Single Producer Single Consumer。SHM TX 环是 SPSC，多线程并发写同一连接必须互斥。 | [02 §5](02-architecture.md) |
| **eventfd 唤醒** | `zstack_wait_for_shutdown` 使用 `eventfd(2)` + `poll(2)` 阻塞等待关闭信号，替代 v0.1 的 1ms 忙轮询。 | [02 §4](02-architecture.md) |

---

## 2. 常见维护问题

### Q1: client provider 和 embedded provider 能同时链吗？

**不能。** 同一进程只链接其一。双链会符号冲突（`zstack_*` 符号重复定义）。构建时 `test-c-sdk` 检查 client provider，`test-c-daemon`（别名 `test-c`）检查 embedded provider，两条链路分开验证。

### Q2: 为什么 `ss -lntp` 看不到监听端口？

**这是预期行为。** AF_XDP 用户态栈完全绕过内核 TCP 监听表。验证端口登记用 `bpftool map dump name xdp_ports`，期望输出 `{"key": 8443, "value": ...}`。详见 [09 §1.3](09-troubleshooting.md)。

### Q3: `ZLSTACK_IPC_PATH` 默认值和生产值不一致怎么办？

SDK 编译默认值是历史路径 `/var/run/zlstack.sock`，生产 systemd 单元设置 `ZLSTACK_IPC_PATH=/run/zlstack/zlstack.sock`。业务进程必须设置**同名环境变量**与 daemon 对齐，否则连不上。这是最常见接入问题。详见 [07 §1](07-runtime-environment.md) 和 [08 §1](08-deployment-operations.md)。

### Q4: 改了 `ZLSTACK_WORKERS` 环境变量为什么不立即生效？

worker 数在 runtime 就绪时缓存进 `g_worker_count_cache`（首次 `poll_events`），`engine_destroy` 后才清零重算。运行中改环境变量不会即时生效，需重建引擎（destroy → create）。详见 [07 §1](07-runtime-environment.md)。

### Q5: `zstack_poll_events` 返回了未 `add` 的 handle 事件正常吗？

**正常。** poller 登记表只用于 UDP 兴趣判断和非法指针检测，**不构成事件过滤**（与 epoll 不同）。`poll_events` 是全分片无状态收割，调用方须按 `conn_id` 自行分发。详见 [02 §3.2](02-architecture.md) 和 [12 §4](12-posix-migration.md)。

### Q6: `ACCEPT_READY` 事件收到后还需要调 `accept` 吗？

看 `listener_id_lo32` 字段：
- `!= 0`：SDK 已完成 accept，`conn_id` 就是新连接，**不要再调 accept**；
- `== 0`：空通知，listener 有 pending 连接，需显式 `zstack_tcp_accept` 循环取到空为止。

详见 [12 §3](12-posix-migration.md)。

### Q7: 载荷 >2048 字节怎么发送？

走 `zstack_send`（SDK 内部按槽容量自动分片循环续发），或使用本仓绑定（zlstacknet / zlstack-tokio / zlstack.py / zlstack.js 均内置 2048 分段保护）。**不要**自行拼接 `send_commit` 超长片，`send_commit` 单片不得超过 `zstack_buf_capacity()`，超长返回 `BUFFER_TOO_SMALL (-12)`。详见 [09 §2.2](09-troubleshooting.md)。

### Q8: 多线程/多协程同时发同一连接安全吗？

**不安全。** SHM TX 环是 SPSC（单生产者单消费者）。多线程/多协程并发写同一连接必须互斥。本仓适配层（zlstacknet reactor、zlstack-tokio writer）已内置全局 TX 保护；自研封装需自行加锁。详见 [09 §2.3](09-troubleshooting.md)。

### Q9: `zstack_set_cpu_affinity` / `set_numa_node` 为什么不生效？

client 模式下这些 `set_*` 调用只记录调用意图，实际生效权在 daemon。`set_max_connections / set_close_timeout / set_poll_timeout` 返回的是**旧值**（记录意图并返回前一次的值）。详见 [03 §4.6](03-api-reference.md) 和 [07 §3](07-runtime-environment.md)。

### Q10: 日志出现 `reject invalid/double/stale lease release` 是什么意思？

应用侧租约误用的确定信号（SDK 已拦截，不会损坏槽位）：
- **双归还**：同一 `zlstack_buf_t` 二次 `release_slice`；
- **伪造/越权**：手工构造 `lease_id`，或 conn A 的 TX lease 向 conn B `send_commit`；
- **旧代迟到（ABA）**：异步队列里滞留的过期 buf 在槽位复用后才归还。

计数按"首次 + 每 1024 次"限流输出。正确姿势：Rust Drop / Go Release+Finalizer 自动归还。详见 [09 §3.1](09-troubleshooting.md)。

### Q11: poller 实例上限是多少？超了怎么办？

全局上限 **64 个**（`g_pollers[64]`），表满返回 NULL。`engine_destroy` 会 `destroyAllPollers()` 兜底回收，但运行期"只 create 不 destroy"仍会撞上限。**复用 poller 实例**，而不是每连接新建。详见 [09 §3.3](09-troubleshooting.md)。

### Q12: `zstack_poll_events` 的 `timeout_us=500` 实际等多久？

被抬升为 **1ms 下限**，不是 0.5ms。内部换算毫秒：`-1`=无限等待；`0`=立即返回；`1..999` 被抬升为 1ms。亚毫秒超时不精确。详见 [07 §4](07-runtime-environment.md)。

### Q13: `zstack_wait_for_shutdown` 返回 1 是错误码吗？

**不是。** 返回 0=收到关闭信号；返回 1=**超时**（正常情况，不是错误码）。返回值 `<0` 表示无限等待。eventfd 未就绪时回退 1ms 轮询路径。详见 [02 §4](02-architecture.md) 和 [09 §4](09-troubleshooting.md)。

### Q14: 如何新增一个 C ABI 函数？

改动链：
1. 在 `zlstack-abi` 仓库加契约（`zstack_abi.h` 声明 + Zig 类型）；
2. 在 `src/client.zig` 对应章节 `pub export fn` 实现；
3. 在 `include/zlstack.h` 声明；
4. 五套绑定（Rust/Go/Python/Node.js）同步补齐；
5. `ci_gate.sh` GATE 3（符号 ⊆ 导出表）+ GATE 4–7（绑定契约断言）；
6. 更新 [10 映射表](10-binding-api-map.md) 和 [03 API 参考](03-api-reference.md)。

详见 [11 §4](11-source-code-map.md)。

### Q15: `zlstack_*` 前缀符号是公共 API 吗？

**不是。** `zlstack_*` 前缀符号（`__zlstack_runtime_ready`、`zlstack_reap_on`、`zlstack_drive_once` 等）是 daemon↔zlcore 直链接的**内部契约**，仅为满足 `libzlstack_sdk` 同一链接要求而存在的 stub。公开 API 统一 `zstack_*` 前缀。详见 [02 §6](02-architecture.md)。

---

## 3. 版本相关 FAQ

### Q16: 怎么检查 ABI 和 SDK 版本？

```c
uint32_t api = zstack_get_api_version();   // ABI 主版本，当前 = 1
uint32_t sdk = zstack_get_sdk_version();    // SDK 版本编码，v0.2.0 = 200
```

头文件宏 `ZLSTACK_API_VERSION=1`、`ZLSTACK_SDK_VERSION=200` 与之对应。三者均源自 `build.zig` 的 `-Dsdk-version` 选项单一真相源。详见 [03 §7](03-api-reference.md) 和 [14 版本演进](14-versioning-changelog.md)。

### Q17: 版本编码规则是什么？

`major * 10000 + minor * 100 + patch`。如 v0.2.0 → `0*10000 + 2*100 + 0 = 200`。由 `build.zig` 的 `-Dsdk-version` 选项注入 `build_options`，消除多处硬编码字面量。
