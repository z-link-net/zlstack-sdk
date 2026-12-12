# 02 架构与运行时

> 返回 [Wiki 总索引](../INDEX.md)

## 1. 双 provider 模型

SDK 生态存在两个**互斥**的 provider，同一进程只链接其一：

| | client provider（主路径） | embedded provider |
|---|---|---|
| 库 | `libzlstack_sdk.so`（本仓库产出） | `libzlstack`（zlstack 仓库产出） |
| 网络栈位置 | 常驻 daemon `zlstackd` 进程内 | 业务进程内嵌 |
| 控制面 | UDS `/var/run/zlstack.sock` | 进程内直接调用 |
| 数据面 | HugePage SHM 环形缓冲 | 进程内 UMEM |
| 特权要求 | 业务进程非特权 | 业务进程自行管理网卡 |

[build.zig](../../build.zig) 中 `test-c-sdk` 检查 client provider，`test-c-daemon`（别名 `test-c`）检查 embedded provider，两条链路分开验证。

## 2. client provider 内部结构

全部 C ABI 实现集中在 [src/client.zig](../../src/client.zig)，其核心全局状态：

### 2.1 EngineLifecycle（进程级单例 `g_engine`）

串行化引擎创建，锁内状态机字段：

- `initialized / runtime_started / listen_port / listener_id / shutdown_requested`
- `create()`：已初始化时返回 `BACKEND_UNAVAILABLE`；失败 bind 保留已幂等初始化的 core runtime，允许调用方重试；支持 destroy 后重新 create（清除 shutdown 标志）
- `listen()`：惰性 `initRuntime()` + `listenOnAllShards(port)`，登记 listener
- `destroy()`：关闭 runtime、清 worker 缓存、置 `shutdown_requested`、写 eventfd 唤醒等待者

### 2.2 Ops 注入层（可测试性设计）

生命周期/accept/poll 均通过 `anytype ops` 参数调用，生产路径注入：

- `SocketLifecycleOps` → `sock.initRuntime / listenOnAllShards / closeIpcConnection`
- `SocketAcceptOps` → `sock.acceptBatch / accept`
- `SocketPollOps{worker_id}` → `sock.reapOn(w)` + accept 批操作

测试可注入 mock ops 验证 re-notify、多 listener 公平性等，不依赖活 daemon（见 `src/client.zig` 末尾 20+ 个单测）。

### 2.3 关键全局资源

| 全局 | 作用 | 设计要点 |
|------|------|----------|
| `g_shutdown_eventfd` | `wait_for_shutdown` 阻塞等待 | eventfd + poll(2)，消除 1ms 忙轮询（P0-1）；懒初始化，destroy 时关闭防 fd 泄漏 |
| `g_leases` (`zabi.lease.LeaseTracker`) | 零拷贝槽位租约登记 | 拒绝双归还/伪造/跨连接冒用，详见 [04 零拷贝与租约](04-zerocopy-lease.md) |
| `g_pollers[64]` | Poller 实例注册表 | `poller_create` 注册、`destroy` 注销；`engine_destroy` 自动 `destroyAllPollers()` 兜底（P0-2）；`asPoller()` 检测非法指针 |
| `g_config_intent` | 配置意图记录 | client 模式实际生效权在 daemon，SDK 保存调用意图、set_* 返回旧值，不再静默 no-op |
| `g_worker_count_cache` | worker 数缓存 | `zlcore.getWorkersCount` 会 getenv/解析配置文件，绝不能进 `poll_events` 热路径；destroy 后清 0 允许按新配置重算 |
| `g_globals_lock` 等 | 进程内自旋锁 | `acquireSpinLock`：先自旋 1024 次后 `Thread.yield()`，避免高争用 CPU 空烧与优先级反转 |

### 2.4 zlcore 句柄约定

zlcore 返回的 ZC handle 是伪指针：`handle = buf_index + 2`。SDK 在 `recv_zerocopy` 中反解 `slot_idx = handle - 2` 后登记租约归属；槽位号由 daemon 维护，SDK 进程只登记归属。

### 2.5 控制面/数据面连接建立链路（zlcore 视角）

`zstack_engine_create` / 首次 `zstack_tcp_listen` 触发 `sock.initRuntime()` 后，zlcore zlstack backend 完成三段握手：

```
应用进程 (libzlstack_sdk.so)
   │ ① UDS 连接 ZLSTACK_IPC_PATH（默认 /var/run/zlstack.sock，空串回退默认）
   │ ② RegisterAppReq/Resp 注册应用会话 → 获得 SHM 映射句柄
   │ ③ BindPortReq/Resp 绑定端口（listenOnAllShards 逐分片登记）
   ▼
zlstackd（内核 XDP 重定向表登记端口，流量上送 AF_XDP 队列）
   数据面：HugePage SHM 缓冲池（RX/TX 环 + ev.data 伪指针 handle）
   唤醒面：TX 方向经 per-conn tx_eventfd / flushPendingTxNotify 批合并通知 daemon
```

IPC 错误在 zlcore 层映射回 `zabi.Error`（`fromZigError`），因此控制面故障（daemon 未运行/路径不匹配/端口登记失败）都以 §4 的负错误码直接返回给应用，而非抛异常。

## 3. 事件模型

### 3.1 事件类型空间（1–8）

`zlstack_event_t.event_type` 与 `<zstack_abi.h>` 契约对齐（[client.zig](../../src/client.zig) `socketEventType`）：

| 值 | 事件 | 备注 |
|----|------|------|
| 1 | ACCEPT_READY | 交付新连接时 `conn_id` 即已 accept 的新连接，`listener_id_lo32` 为来源 listener 低 32 位；空通知时 `conn_id`=listener、`listener_id_lo32`=0（需显式 accept） |
| 2 | RECV_READY | |
| 3 | SEND_READY | |
| 4 | CLOSED | |
| 5 | ERROR | |
| 6 | CONNECTED | client 主动 connect 完成 |
| 7 | UDP_RECV_READY | |
| 8 | RESET | **独立于 ERROR=5**，绑定层须分别映射（RST 断连 vs 普通错误） |

### 3.2 poll_events 收割语义

`zstack_poll_events` 为**全分片无状态收割**：

1. `asPoller` 校验 poller 令牌（null/未注册 → `INVALID`）；
2. UDP 子环有 pending 时把有效超时压为 0（立即返回）；
3. 逐 worker：首个 worker 用完整超时 `waitOn`，后续 worker 超时 0（非阻塞），收割 `pollQueuedEvents`；
4. `accept_ready` 事件先尝试 `acceptBatch`（最多 32 个/次，产出容量内），批不支持时回退单 accept；**交付连接的 `conn_id` 即已 accept 的新连接**，`listener_id_lo32` 携带来源 listener 低 32 位；批/单 accept 均无结果时退化为空通知（`conn_id`=listener、`listener_id_lo32`=0），表示该 listener 有 pending 连接、需调用方显式 accept；
5. 队列收割未满且 UDP pending 时，按 poller 登记表中关注 UDP 事件的 handle 补发 `udp_recv_ready` 通知。

**注意**：poller 登记表只用于实例/句柄校验与 UDP 兴趣补发，**不构成事件过滤**（与 epoll 不同）——`poll_events` 可能返回未登记 handle 的事件，调用方须按 `conn_id` 自行分发，迁移对照见 [12 POSIX 迁移](12-posix-migration.md)。

## 4. 阻塞关闭流程

```
zstack_signal_shutdown()             zstack_engine_destroy()
      │                                    │
      ├─ markShutdownRequested() ──────────┤（锁内互斥，wait 不漏读）
      ├─ notifyShutdownEventfd() ──────────┤（写入 1 唤醒等待者）
      └─ zstack_engine_destroy() ──────────┘
              ├─ closeRuntime + 状态复位
              ├─ destroyAllPollers()（泄漏兜底）
              ├─ closeShutdownEventfd()
              └─ 触发 on_shutdown 回调（锁外执行，防回调内 set_* 自死锁）

zstack_wait_for_shutdown(timeout_ms)
      ├─ 快速路径：shutdownRequested → 0
      ├─ eventfd 未就绪 → 回退 1ms 轮询
      └─ pollEventfd 阻塞 → 读到事件 drain 后返回 0；超时返回 1
```

## 5. 线程模型与并发纪律

- 生命周期 API（create/destroy）按契约**单线程调用**；内部仍以自旋锁保护，多线程误用不破坏状态。
- `zstack_is_running()`：client 模式语义 = 数据面会话就绪且未收到关闭信号。
- `zstack_get_state()`：0=uninitialized / 2=ready / 4=shutting_down。
- 配置回调全局（log cb、shutdown cb）在 `g_globals_lock` 锁内注册、锁外触发。
- 租约/回调/poller 表均可被多线程调用，v0.2.0 起全部收口到自旋锁（R3）。

## 6. 内部 hooks 与公共 API 的边界

`zlstack_*` 前缀符号（`__zlstack_runtime_ready`、`zlstack_reap_on`、`zlstack_reap_on_batch`、`zlstack_drive_once`、`zlstack_ipc_close_conn`）是 **daemon↔zlcore 直链接的内部契约**（规范实现见 zlstack 仓库 `src/abi/zlstack_hooks.zig`），仅为满足 `libzlstack_sdk` 同一链接要求而存在的 stub。**不是公共 API**，公开面统一 `zstack_*` 前缀，禁止新增 `zlstack_*` 门面别名（P1 终态 2026-10-23 已删除历史双前缀声明块）。

## 7. 模块入口 lib.zig

[src/lib.zig](../../src/lib.zig) 组合全部子模块并在 `comptime` 块中强制引用（含 `abi_drift_test.zig` 的测试注册）。历史 API（`runtime/tcp/udp/observability/c_api` 旧模块）自 v1.0 起**物理删除**，无兼容层；迁移路径见 lib.zig 头部注释与 [03 C ABI 契约](03-api-reference.md)。
