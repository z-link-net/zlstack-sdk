# 04 零拷贝与租约机制

> 返回 [Wiki 总索引](../INDEX.md)
>
> 状态：CURRENT（2026-12-21 源码核查）。本文所述回收路径位于 `src/client.zig`、
> `src/zerocopy.zig` 与各语言绑定；测试未在本次核查中运行。

## 1. 数据面底座：HugePage SHM

client 模式下，业务进程与 `zlstackd` 共享一块大页内存缓冲池：

- 池被切成固定容量槽位（`zstack_buf_capacity()` 查询，典型 **2048 字节**）；
- RX：daemon 收包填充槽位，经事件通知 SDK，SDK 把槽位切片"借"给应用；
- TX：应用申请空槽直写 payload，"提交"推入 SHM TX 环，daemon 收割后发出；
- 分配/释放由 zlcore SHM 层管理（`shmAllocBufferWithWatermark` / `shmReleaseBuffer`），SDK 进程内再加一层**租约登记表**做归属校验。

## 2. 零拷贝 RX 路径

```c
zlstack_buf_t b;
zstack_recv_zerocopy(conn, &b);   // 借用：ptr 指向有效载荷，len 为字节数
process(b.ptr, b.len);
zstack_buf_release_slice(&b);     // 归还：恰好一次
```

实现要点（[client.zig](../../src/client.zig) `zstack_recv_zerocopy`）：

1. `sock.recvZcTcp(conn)` 取回切片与伪指针 handle（`handle = buf_index + 2`，反解 `slot_idx = handle - 2`）；
2. 空读（对端 FIN）返回 `len=0, flags=FIN` 的 buf，`lease_id=0`，无需归还；
3. 合法借出调用 `registerLeaseBorrow(slot_idx, conn, .lent_rx)` 登记归属（含进程 pid、代次、时间戳），把 `(generation, worker, slot_idx)` 编码进 `lease_id`；
4. `capacity` 填充 SHM 权威槽容量，供上层切片保护（各绑定据此自动分段，见 §6）。

## 3. 零拷贝 TX 路径

```c
zlstack_buf_t tb;
zstack_alloc_tx_buf(conn, len, &tb);          // 预留空槽（len 超槽容量 → INVALID）
memcpy(tb.ptr, payload, len); tb.len = len;   // 就地写入
int rc = zstack_send_commit(conn, &tb);
if (rc != ZLSTACK_SUCCESS) zstack_buf_release_slice(&tb);
```

- `alloc` 登记 `.lent_tx` 租约（绑定 conn）；池满返回 `WOULD_BLOCK`；
- 入环成功后租约归 daemon，SDK 发出 TX 通知。环满时返回 `WOULD_BLOCK`，调用方可原样重试，或主动归还租约。
- `zstack_lend_acquire` 返回指定队列的 UMEM 载荷切片。提交时校验队列、指针和代次，成功后由 daemon 回收。取消提交时用 `zstack_lend_return` 归还。
- 外部内存（`lease_id == 0`）只接受单槽大小。大块发送用 `zstack_send`，按实际返回的字节数继续发送。Go、Rust、Python 与 Node.js 提供 `SendWithProgress`、`send_with_progress` 或 `sendWithProgress`，返回错误时也保留已入环的字节数。

## 4. 租约校验（LeaseTracker）

`lease_id` 位布局：`generation(bits 48-62) | worker | slot_index`，每次槽位复用 generation 自增。进程内登记表 `g_leases`（zlstack-abi 提供的 `LeaseTracker`）守护三类滥用：

| 攻击/误用 | 拦截点 | 结果 |
|-----------|--------|------|
| **双归还**（同一 lease 释放两次） | `release_slice` → `markReturnedG` | `ZLSTACK_ERROR_INVALID`，槽位不被二次释放 |
| **伪造 lease_id** | 表内无该槽位登记 | 同上 |
| **旧代迟到归还（ABA）** | generation 与当前槽位代次不匹配 | 同上，避免踩重已复用槽位 |
| **跨连接提交** | `commitTxFor` 校验连接归属和 TX 类型 | `ZLSTACK_ERROR_INVALID` |
| **双提交** | 同上（租约已被原子消费） | 同上 |
| **超长伪造 capacity** | `send_commit` 以 `shm.g_buffer_size` 物理容量为**权威上限**（调用方自填 `b.capacity` 不作为唯一依据） | `ZLSTACK_ERROR_BUFFER_TOO_SMALL`，避免诱导 daemon 越界读相邻槽 |

### 4.1 降级与可观测性

- **表满/残留降级**：槽位号超出跟踪表容量时，借出标记 `worker = 0xFFFF`（`UNTRACKED_WORKER` 哨兵），释放路径跳过表校验退回旧行为（由 zlcore 引用计数守护），**绝不因表满误拒合法借出**；
- **限流日志**（E2）：拒绝/降级计数 `g_lease_release_rejected / commit_rejected / borrow_degraded` 为原子累加，日志按"首次 + 每 1024 次"限流，避免应用 bug 高频触发刷屏热路径；
- **遗留路径例外**：daemon RX 事件 `ev.data` 直接借出的 handle 走 `zstack_buf_release`（不经过 slice 登记表），其安全性由 zlcore 引用计数保证（归零才回 free-stack，重复释放对 0 计数是 no-op）。

## 5. POSIX 拷贝路径与分片

`zstack_send / zstack_recv` 把分片逻辑收口进 SDK 本体（v0.2.x 修复点）：

- 每次循环至多发送一个 SHM buffer 的量，对 **>2048B 载荷不再返回 INVALID**；
- 返回已发出字节数（POSIX 部分写语义），仅在 0 字节且会阻塞时报 `WOULD_BLOCK`、0 字节无进展报 `CONN_RESET`；
- 此前各语言绑定各自重复实现分段，行为漂移（Python 2048 切片保护、Go 内部循环等），现在统一依赖该对语义。

## 6. 绑定层的租约友好封装

| 语言 | RX 借用 | TX 直写 | 归还策略 |
|------|---------|---------|----------|
| **C** | `zlstack_buf_t` 手工管理 | `alloc→write→commit` | 手工 `release_slice`（见 [echo_server.c](../../bindings/c/examples/echo_server.c)） |
| **Rust** | `ZlBuffer`（Deref\<[u8]\>） | `TxBuffer`（SetLen+Commit） | **RAII**：`Drop` 自动归还/提交，泄漏零容忍 |
| **Go** | `RecvZeroCopy → *RxBuffer`（`Release()`） | `AllocTxBuf → *TxBuffer`（`Commit()/Release()`） | 显式 Release + `runtime.Finalizer` 兜底 |
| **Python** | `recv_zerocopy`（借用后立即拷贝为 bytes 并自动归还） | `alloc_tx_buf/send_commit` | 归还收口在绑定内部；`send()` 内置 2048 自动分段保护 |
| **Node.js** | `recvZerocopy` | `allocTxBuf/sendCommit` | koffi buffer 封装，协作式循环内及时归还 |

### 6.1 背压下的前缀保留（`sendWithProgress`）

绑定层在 `send` 之上提供 `sendWithProgress`：循环调用部分发送接口，遇 `WOULD_BLOCK`
即停止并返回 `{rc, bytesWritten}`，其中 `bytesWritten` 为**已提交成功的前缀长度**。
调用方据此续发剩余切片，不需要重新发送整段数据（避免重复发送已入环的字节）。
Node.js 绑定在 `bytesWritten === 0` 时返回 `CONN_RESET`，其余语言绑定语义一致。

## 7. 性能注意事项

- **借久必还**：租约登记表按槽位容量有限，长期持有 slice 会耗尽 free-stack，导致 RX 停摆（表现：`WOULD_BLOCK` 或收包停滞）；
- **批归还**：热路径优先 `zstack_buf_release_slice_batch`，每项独立校验、末尾回报首个错误，摊薄锁与日志开销；
- **拷贝 vs 零拷贝**：小载荷/低框架侵入场景用 `zstack_send/recv`（一次 memcpy）；大载荷高频路径用 alloc/commit 直写省一次拷贝，但必须管好租约；
- **TX 通知合并**：`udp_sendto`/`send` 内部已 `flushPendingTxNotify` 批量唤醒，应用层无需额外处理。
