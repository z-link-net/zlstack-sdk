# 12 从 POSIX socket / epoll 迁移

> 返回 [Wiki 总索引](../INDEX.md)

把现有 `socket(2)` + `epoll(7)` 代码迁到 zstack SDK 只需替换少数调用，但有三处**不是换名能解决**的语义差异：句柄不是 fd、`poll_events` 不做事件过滤、`listen` 只有端口。本页给出对照表与改写模板。

## 1. 心智模型：没有 fd

`zlstack_conn_t / listener_t / udp_t` 都是 `uint64` 句柄，**不是文件描述符**，编码见 [zstack_abi.h](../../../zlstack-abi/include/zstack_abi.h)：

| 位段 | 含义 |
|------|------|
| bit 0–46 | 分片内句柄表下标 |
| bit 47 | 类型标签：0=conn，1=listener |
| bit 48–63 | 所属 shard |
| 全 0 | `ZLSTACK_HANDLE_INVALID`（所有有效句柄非 0） |

推论：

- 不能把句柄传 `select/poll/epoll_ctl/getsockopt/fcntl/ioctl/close`，也不能强转成 `int`（高位 shard 会被截断）；
- 没有 `fd` 可继承、`dup`、`SCM_RIGHTS` 传递；daemon 升级期间的端口接管是 IPC 内部 `HANDOFF_TAKEOVER` 机制，与业务无关；
- 句柄 0 一律返回 `BAD_FD (-2)`。

## 2. 调用对照表

| POSIX | zstack SDK | 语义要点 |
|-------|-----------|----------|
| `socket()+初始化` | `zstack_engine_create(&cfg)` | 进程内单例；重复创建返回 `BACKEND_UNAVAILABLE`，先查 `zstack_is_initialized()` |
| `bind()+listen(port, backlog)` | `zstack_tcp_listen(port, &listener)` | **一步完成且只有端口**：无 bind 地址、无 backlog；`listenOnAllShards` 逐分片登记 |
| `accept4(listen_fd, ...)` | `zstack_tcp_accept(listener, &conn)` | 显式单次 accept（一次 daemon IPC 往返）。注意：`ACCEPT_READY` 事件已替你 accept 完成——`listener_id_lo32 != 0` 时 `conn_id` 就是新连接，切勿再调 accept；仅空通知（`listener_id_lo32 == 0`）需显式 accept 循环 |
| `connect(fd, addr)` | `zstack_tcp_connect(host, port, &conn)` | 同步建链；host 支持主机名（≤253 字符），空串/超长/端口 0 返回 `INVALID` |
| `read(fd, buf, n)` | `zstack_recv(conn, buf, n)` | 返回字节数；**0 = 对端 FIN**（与 POSIX 一致）；无数据返回 `WOULD_BLOCK (-1)` |
| `write(fd, buf, n)` | `zstack_send(conn, data, n)` | 内部分片续发，返回已写前缀字节数；仅在 0 字节有进展时报 `WOULD_BLOCK`，0 进展报 `CONN_RESET` |
| `sendfile/read+write` 零拷贝 | `recv_zerocopy` / `alloc_tx_buf`+`send_commit` | `mmap`+`write` 的性能替代，需守租约纪律（[04](04-zerocopy-lease.md)） |
| `close(fd)` | `zstack_conn_close(conn)` | fire-and-forget（不等 daemon 响应）；**二次 close 返回 `BAD_FD`**，应用侧自行去重 |
| `shutdown(fd, SHUT_WR)` | 无 | v1 无半关闭；FIN 只由 `conn_close` 触发 |
| `socket(AF_INET, SOCK_DGRAM)`+`bind` | `zstack_udp_bind(port, &udp)` | 端口 0 返回 `INVALID` |
| `sendto(fd, ..., sockaddr)` | `zstack_udp_sendto(udp, ip_u32, port, data, len)` | `ip_u32` 为**网络序** IPv4（各绑定提供 ip↔int 工具函数） |
| `recvfrom(fd, ..., &src)` | `zstack_udp_recvfrom(udp, buf, max, &len, &src_ip, &src_port)` | 源地址输出参数可传 NULL |
| `setsockopt(SO_*)` | `zstack_set_*` | 只剩引擎级 7 项（日志/亲和/连接上限/超时）；`TCP_NODELAY`、`SO_REUSEADDR`、`SO_RCVBUF` 等无对应，由 daemon 统管 |
| `epoll_create1()` | `zstack_poller_create()` | 返回实例令牌，全局上限 **64**，表满 NULL |
| `epoll_ctl(ADD/MOD/DEL)` | `zstack_poller_add/mod/del` | 真实登记表；`mod/del` 未注册句柄返回 `BAD_FD` |
| `epoll_wait(fd, evs, n, ms)` | `zstack_poll_events(poller, evs, n, us)` | **全分片无状态收割，不过滤**；超时单位微秒，非 0 值有 1ms 下限，负数=无限等 |

## 3. 事件循环改写

改造前（epoll）：

```c
int ep = epoll_create1(0);
epoll_ctl(ep, EPOLL_CTL_ADD, listen_fd, &(struct epoll_event){.events = EPOLLIN, .data.fd = listen_fd});
struct epoll_event evs[64];
int n = epoll_wait(ep, evs, 64, -1);
for (int i = 0; i < n; i++) { /* 按 evs[i].data.fd 分发 */ }
```

改造后（SDK）：

```c
zstack_poller_t p = zstack_poller_create();
zstack_poller_add(p, listener, ZLSTACK_EVENT_ACCEPT_READY, NULL);   // 登记用于 UDP 兴趣/句柄校验
zstack_event_t evs[64];
int n = zstack_poll_events(p, evs, 64, -1);          // 全分片收割，可能是别的 handle 的事件
for (int i = 0; i < n; i++) {
    switch (evs[i].event_type) {
    case ZLSTACK_EVENT_ACCEPT_READY:
        if (evs[i].listener_id_lo32 != 0) {
            // 交付连接：SDK 已完成 accept，conn_id 就是新连接
            register((zstack_conn_t)evs[i].conn_id, evs[i].listener_id_lo32);
        } else {
            // 空通知：listener（conn_id）有 pending，显式取到空为止
            while (zstack_tcp_accept((zstack_listener_t)evs[i].conn_id, &conn) == 0) register(conn, 0);
        }
        break;
    case ZLSTACK_EVENT_RECV_READY: dispatch_recv((zstack_conn_t)evs[i].conn_id); break;
    case ZLSTACK_EVENT_CLOSED:
    case ZLSTACK_EVENT_RESET:      unregister((zstack_conn_t)evs[i].conn_id); break;
    default: break;
    }
}
```

**关键差异**：epoll 由内核按兴趣集过滤，`poll_events` 不做——登记表只用于 UDP 兴趣判断和非法指针检测（见 [02 §3.2](02-architecture.md#32-poll_events-收割语义)）。因此必须自建 `conn_id → 处理器` 映射并逐事件分发；`ACCEPT_READY` 的两种形态（交付连接 vs 空通知）也必须分开处理，否则会重复 accept 或空转。

## 4. 迁移必查的语义差异

| # | 差异 | 影响 |
|---|------|------|
| 1 | 事件不过滤、跨分片 | 不能假设"返回的事件都属于我关注的 handle" |
| 2 | `ACCEPT_READY` 有两种形态 | `listener_id_lo32!=0` 是已交付的新连接；为 0 才是需要显式 accept 的空通知 |
| 3 | `WOULD_BLOCK` 是返回值不是异常 | 所有调用点在 0 进展时才重试，避免把部分写当失败 |
| 4 | 无 `SO_REUSEADDR` | 同端口重复 `listen` 返回 `ADDR_IN_USE (-10)`；失败的 bind 不破坏 runtime，可换端口重试 |
| 5 | 无 backlog、无 bind 地址 | 端口层面的"所有分片监听"由 SDK 完成；多地址/多网卡绑定在 daemon 配置 |
| 6 | `poll_events` 超时微秒、1ms 下限 | `timeout_us=500` 实际按 1ms 等待（[07 §4](07-runtime-environment.md#4-超时与单位约定易错点)） |
| 7 | `RESET(8)` 与 `ERROR(5)` 独立 | 绑定/应用层须分别映射为"断连"与"错误" |
| 8 | `close` 非幂等 | 维护已关闭集合，或在 `CLOSED/RESET` 事件后清表 |
| 9 | 单生产者 TX 环 | 多线程/多协程共写同一连接必须加锁（[02 §5](02-architecture.md#5-线程模型与并发纪律)） |
| 10 | 无进程内 socket 迁移 | 连接跟随 daemon；业务重启只能重连（`engine_create` 前 `is_initialized()` 兜底） |

## 5. 框架适配路径

不想改调用点时可走本仓适配层，把 SDK 伪装成标准接口：

| 框架/接口 | 适配层 | 入口 |
|-----------|--------|------|
| Go `net.Listener / net.Conn / net.PacketConn` | `zlstacknet` | [05](05-bindings-ecosystem.md) |
| Rust `AsyncRead/AsyncWrite`、`quinn::AsyncUdpSocket` | `zlstack-tokio` | [05](05-bindings-ecosystem.md) / [10 §2](10-binding-api-map.md) |
| Python `socket` 风格 | `zlstack.py`（ctypes 直译） | [10](10-binding-api-map.md) |
| Node.js 流/事件 | `zlstack.js`（koffi） | [10](10-binding-api-map.md) |
| Envoy `IoHandle/TransportSocket` | C++ filter | [08 §8](08-deployment-operations.md#8-envoy-sidecargateway-场景) |

## 6. 迁移检查清单

- [ ] `engine_create` 前调 `zstack_is_initialized()`，避免单例冲突（`-6`）；
- [ ] `ZLSTACK_IPC_PATH` 与 daemon 一致（生产 systemd 单元是 `/run/zlstack/zlstack.sock`）；
- [ ] 监听端只靠 `ACCEPT_READY` 驱动 accept，不在循环里空转 accept；
- [ ] 事件按 `conn_id` 分发，`conn_id=0` 等非法值直接丢弃；
- [ ] 大包路径确认走 `zstack_send` 或本仓绑定分片，不自行拼 `send_commit`；
- [ ] 停机走 `signal_shutdown` + `wait_for_shutdown(timeout)`，不在信号处理器里 `engine_destroy`；
- [ ] 上线前 `bpftool map dump name xdp_ports` 确认端口已进 XDP 表（`ss -lntp` 看不到）；
- [ ] 启动自检 `get_api_version()==1`、`get_sdk_version()==200`；
- [ ] 迁移后跑 `zig build test` 与端到端压测（[09 §5](09-troubleshooting.md#5-最小复现与自检工具链)）。
