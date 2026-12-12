# 09 排错指南

> 返回 [Wiki 总索引](../INDEX.md)

按"症状 → 定位 → 处置"组织，覆盖 INTEGRATION_GUIDE §十之外在源码中埋着的实际失败模式。错误码全表见 [03 API 参考 §3](03-api-reference.md#3-错误码表值冻结不得重排)。

## 1. 连接与初始化类

### 1.1 `engine_create` / 首次 `listen` 返回 `BACKEND_UNAVAILABLE (-6)`

两种成因，先分流：

- **重复 create**：v1 引擎是进程内单例，第二次 `zstack_engine_create` 必然返回 -6。处置：create 前先 `zstack_is_initialized()`；或先 `engine_destroy` 再重建（支持 destroy 后重新 create）。
- **daemon 不可达**：UDS 连不上/注册失败经 `fromZigError` 映射同样落到负错误码族。定位顺序：
  1. `systemctl status zlstack.service`（daemon 是否常驻）；
  2. `ls -l $ZLSTACK_IPC_PATH`（路径是否存在、业务用户可读）——**最常见问题是应用未设置与 daemon 一致的 `ZLSTACK_IPC_PATH`**（SDK 默认 `/var/run/zlstack.sock`，生产 systemd 单元是 `/run/zlstack/zlstack.sock`，见 [08 部署 §1](08-deployment-operations.md)）；
  3. 大页未挂载/池不足（`/dev/hugepages`、`MemFree HugePages`）。

### 1.2 `listen` 返回 `ADDR_IN_USE (-10)`

端口已被其它应用进程/上次会话占用。注意失败的 bind **不会**破坏已初始化的 runtime（SDK 特意保留，允许换端口重试），无需 destroy 重建。

### 1.3 `ss -lntp` 看不到监听端口

**预期行为**，不是故障：AF_XDP 用户态栈完全绕过内核 TCP 监听表。验证端口登记请用：

```bash
bpftool map dump name xdp_ports     # 期望输出 {"key": 8443, "value": ...}
```

## 2. 收发与背压类

### 2.1 `WOULD_BLOCK (-1)` 频发

| 路径 | 含义 | 处置 |
|------|------|------|
| `zstack_send` 返回 -1 | 仅在整个发送都阻塞时出现（已发出部分则返回前缀字节数，POSIX 语义续发） | 注册 `SEND_READY` 事件后重试 |
| `zstack_alloc_tx_buf` 返回 -1 | SHM TX 缓冲池耗尽 | 检查是否持有未归还 TX 租约；降并发或扩池 |
| `zstack_send_commit` 返回 -1 | TX 环满（推环失败，槽位已自动释放） | 等 `SEND_READY` 重试 |
| `recv_zerocopy` 拿不到数据但流量在 | RX 槽位被借出未还，free-stack 枯竭 | 见 §3.1 租约泄漏定位 |

### 2.2 载荷 >2048B 发送失败 / TLS 握手 MAC 错误

- 走 `zstack_send`（SDK 内部按槽容量自动分片）或本仓绑定（zlstacknet / zlstack-tokio / zlstack.py / zlstack.js 均内置 `MAX_CHUNK=2048` 分段）；
- **自行封装 FFI 直调 C-ABI 时**：`zstack_send_commit` 单片不得超过 `zstack_buf_capacity()`，超长返回 `BUFFER_TOO_SMALL (-12)`（以 shm 物理容量为权威上限，自填 capacity 无效）。

### 2.3 跨线程并发发送挂死 / TLS 校验错误

SHM TX 环是 **SPSC**（单生产者单消费者）。多协程/多线程并发发同一连接时必须互斥：本仓适配层（zlstacknet reactor、zlstack-tokio writer）已内置全局 TX 保护；自研封装需自行加锁（[02 架构 §5](02-architecture.md#5-线程模型与并发纪律)）。

### 2.4 `CONN_RESET (-7)` vs `CLOSED (-11)` vs 事件 8

- 发送时 0 字节无进展 → `-7`（对端 RST/连接失效）；
- 事件流里 `RESET(8)` 与 `ERROR(5)` 是**两个独立事件**，绑定层须分别映射（RST  abrupt 断连 vs 普通错误），混映射会丢半关闭语义；
- FIN 正常关闭：`recv_zerocopy` 返回 `len=0, flags=FIN` 的空 buf（`lease_id=0`，无需归还），Go 绑定表现为 `ErrClosed`。

## 3. 租约与内存安全类

### 3.1 日志出现 `reject invalid/double/stale lease release`

应用侧**租约误用**的确定信号（SDK 已拦截，不会损坏槽位，但被拒的那次释放对应的 buf 归属仍在表内）：

- 双归还：同一 `zlstack_buf_t` 二次 `release_slice`（或 copy buf 后两份都还）；
- 伪造/越权：手工构造 `lease_id`，或把 conn A 的 TX lease 向 conn B `send_commit`（拒为 `INVALID`）；
- 旧代迟到（ABA）：异步队列里滞留的过期 buf 在槽位复用后才归还。

处置：定位日志中的 `slot=` 与 `total_rejects=` 增长节奏（日志按"首次+每 1024 次"限流，计数持续增长说明是代码缺陷而非偶发）。正确姿势参考 [04 租约 §6](04-zerocopy-lease.md#6-绑定层的租约友好封装)：Rust Drop / Go Release+Finalizer，避免手工搬运 buf 结构体。

### 3.2 日志出现 `borrow degraded to untracked`

槽位号超出 SDK 租约表容量，该 lease 降级为不校验（zlcore 引用计数仍然守护）。**不是错误**，只意味着丢失双归还拦截能力；高频出现（每 1024 次一条）说明并发借出规模超出设计容量，应收敛借出并发或扩容。

### 3.3 poller 泄漏告警 / 句柄表满

- `zstack_poller_create` 全局上限 **64 个实例**，表满返回 NULL。engine_destroy 会 `destroyAllPollers()` 兜底回收，但运行期"只 create 不 destroy"仍会撞上限 —— 复用 poller 实例，而不是每连接新建；
- `poller_mod/del` 返回 `BAD_FD` = 该 handle 从未 `add` 过（v0.2 起不再静默成功），检查注册时序。

## 4. 语义陷阱类

| 陷阱 | 实际行为 | 参考 |
|------|----------|------|
| `zstack_poll_events` 传 `timeout_us=500` | 被抬升为 1ms 下限，非 0.5ms | [07 §4](07-runtime-environment.md#4-超时与单位约定易错点) |
| `wait_for_shutdown` 返回 1 | **超时不是错误**（0=收到信号）；eventfd 未就绪时回退 1ms 轮询 | [02 §4](02-architecture.md#4-阻塞关闭流程) |
| `zstack_poll_one` 等 legacy 驱动类出错返回 0 | v1 契约：不通过该类 API 报告错误 | [03 §4.5](03-api-reference.md#45-事件循环驱动-legacy6) |
| `set_cpu_affinity` 等未生效 | client 模式只记录意图，生效权在 daemon；`set_max_connections/close_timeout/poll_timeout` 返回的是**旧值** | [03 §4.6](03-api-reference.md#46-运行时配置7-缓冲查询3) |
| 改了 `ZLSTACK_WORKERS` 不生效 | worker 数在 runtime 就绪时缓存，`engine_destroy` 后才会按新环境重算 | [07 §1](07-runtime-environment.md#1-环境变量一览应用侧) |
| 双链 `libzlstack_sdk.so` + `libzlstack` | 符号冲突，二选一 | [08 §7](08-deployment-operations.md#7-升级与兼容性纪律) |
| `poll_events` 返回未 `add` 的 handle 事件 | **预期行为**：poller 登记表不过滤事件，全分片收割；按 `conn_id` 自行分发 | [02 §3.2](02-architecture.md#32-poll_events-收割语义) / [12 §4](12-posix-migration.md#4-迁移必查的语义差异) |
| 收到 `ACCEPT_READY` 后再调 `accept` 取连接 | 交付连接时 `conn_id` 已是新连接（`listener_id_lo32!=0`）；重复 accept 会多取或空转，仅空通知才需显式 accept | [02 §3.2](02-architecture.md#32-poll_events-收割语义) / [12 §3](12-posix-migration.md#3-事件循环改写) |
| 把 handle 当 fd 传给 `epoll_ctl/getsockopt/fcntl` | handle 是编码后的 u64（含 type/shard 位），无 fd 语义；0 非法 | [12 §1](12-posix-migration.md#1-心智模型没有-fd) |
| 重复调用 `zstack_conn_close` | 二次 close 返回 `BAD_FD`（close 非幂等） | [12 §2](12-posix-migration.md#2-调用对照表) |

## 5. 最小复现与自检工具链

```bash
# 1) 无 daemon 的纯契约自检（全部应通过）
zig build test                       # 25 个 Zig/C 测试：布局、错误码、租约、null 契约
# 2) 探针二进制（uninitialized 状态行为基线，期望输出 SDK_C_PROVIDER_PASS）
zig build test-c-sdk
# 3) 库导出面完整性（头文件承诺符号 ⊆ .so 导出表，fail-closed）
bash scripts/ci_gate.sh              # 含 GATE 3（需完整工具链环境）
# 4) 端到端：示例服务 + 压测
cd bindings/c/examples && make && ./echo_server 8080
zlbench -h 127.0.0.1 -p 8080 ...     # 见 zlbench ci/ 脚本样例
```
