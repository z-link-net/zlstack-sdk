# 07 运行时环境与配置

> 返回 [Wiki 总索引](../INDEX.md)

SDK（client provider）运行行为由**进程环境变量 + daemon 配置**共同决定。本页列出应用侧需要对齐的全部开关，均来自 zlcore zlstack backend 源码实测（`zlcore/src/backends/zlstack/`）。

## 1. 环境变量一览（应用侧）

| 变量 | 默认 | 消费者 | 说明 |
|------|------|--------|------|
| `ZLSTACK_IPC_PATH` | `/var/run/zlstack.sock` | zlcore `ipc_client.ipcSocketPath()` | 控制面 UDS 路径，**必须与 zlstackd 侧同名变量一致**；空串视为未设置并回退默认路径（防拼出空路径直接连接失败） |
| `ZLWEBSERVER_WORKERS` | — | zlcore `runtime.getWorkersCount` | worker 数覆盖，**优先级最高**（历史命名，SDK 应用同样生效） |
| `ZLSTACK_WORKERS` | — | 同上 | worker 数次优先级 |
| `ZLSTACK_CONFIG_FILE` | — | 同上 + `getQueueCount` 等 | 指向 zlstack 风格 TOML 配置（`[global] workers`、`[af_xdp] queue_count`），环境变量都未设置时解析该文件 |
| `ZLSTACK_AF_XDP_QUEUE_COUNT` | — | zlcore `runtime.getQueueCountFromFile` | many-to-many 模式下的队列数（影响 `getActualWorkerId` 的分片映射） |

worker 数解析优先级：`ZLWEBSERVER_WORKERS` → `ZLSTACK_WORKERS` → 配置文件 `[global].workers` → `1`。解析发生在 runtime 就绪后第一次 `poll_events`（结果缓存进 `g_worker_count_cache`，见 [02 架构 §2.3](02-architecture.md#23-关键全局资源)）；`engine_destroy` 后缓存清零，下次 create 按新环境重算——**运行中改环境变量不会即时生效，需重建引擎**。

## 2. config.json（示例应用层，非 SDK 本体）

`bindings/` 下所有语言示例共享一套应用级动态配置（仓库根 [config.json](../../config.json)），与上面的 SDK 运行时变量**互不相干**：

```json
{ "udp_port": 9000, "workers": 1,
  "tls": { "enabled": false, "cert_file": "...", "key_file": "..." } }
```

默认 TLS 关闭；TCP 端口使用各语言互不冲突的内置默认值（C 8081 / Python 8082 / Node 8083 / Go 8084 / Rust 8085），可用 `PORT` 覆盖。

四级解析优先级：**环境变量**（`PORT` / `UDP_PORT` / `TLS_ENABLED` / `CERT_FILE` / `KEY_FILE`）→ **命令行**（`-c custom.json` 或直接端口参数）→ **目录回溯探测**（`./` → `../` → `../../`）→ **内置兜底**。字段语义与免重编译切换协议（HTTP/1.1 ↔ HTTPS/H2）的实操见 [INTEGRATION_GUIDE.md §八](../INTEGRATION_GUIDE.md)。

注意：`workers` 是传给 `zlstack_config_t.workers` 的期望值，client 模式下**实际分片数由 daemon 侧 worker/队列配置决定**，SDK 仅记录意图。

## 3. 引擎配置结构体的实际生效面

`zlstack_config_t` 各字段在 client provider 下的真实行为（对照 [03 API 参考 §2.1](03-api-reference.md#21-zlstack_config_t56b)）：

| 字段 | client 模式行为 |
|------|-----------------|
| `port` | `engine_create` 时同步 `listenOnAllShards(port)`，>0 才绑定 |
| `workers` | 意图记录；分片数以 zlcore runtime 解析结果为准 |
| `max_connections` / `buffer_size` / `close_timeout_ms` | SHM 协商与 daemon 侧生效，SDK 记录意图 |
| `rx_batch_size` / `tx_batch_size` | daemon 侧批处理参数 |

`buffer_size=2048` 是协议默认值，运行时权威值以 `zstack_buf_capacity()` 返回的 SHM 协商容量为准。

## 4. 超时与单位约定（易错点）

| API | 参数单位 | 特殊语义 |
|-----|----------|----------|
| `zstack_poll_events(..., timeout_us)` | **微秒** | 内部换算毫秒：`-1`=无限等待；`0`=立即返回；`1..999` 被抬升为 **1ms 下限**（亚毫秒超时不精确） |
| `zstack_poll_one / poll / drive_until_event(timeout_ms)` | 毫秒 | `<0` 无限等待 |
| `zstack_wait_for_shutdown(timeout_ms)` | 毫秒 | 返回 0=收到信号 / 1=超时（不是错误码） |
| `zstack_set_poll_timeout(t)` | 毫秒 | 返回旧值；`<0` 表示未设置 |

## 5. 日志级别语义

`zstack_set_log_level(level)`：`0=error, 1=warn, 2=info, 3=debug`（SDK 意图默认 2）。client 模式下运行时过滤权在 daemon，SDK 侧的 `std.log` 输出（含租约拒绝/降级限流日志）走宿主语言日志通道；`zstack_set_logger` 注册自定义 C 回调后，级别过滤仍由 daemon 事件流决定送达内容。

## 6. 与 daemon 侧配置的关系

daemon（zlstackd）的环境变量与 TOML 配置（网卡选择 `ZLSTACK_AF_XDP_IFACE`、后端 `ZLSTACK_BACKEND`、队列与零拷贝策略等）真相源在 [zlstack 项目](../../../zlstack/)，本 wiki 不重复展开。应用侧只需要保证三点对齐：

1. `ZLSTACK_IPC_PATH` 与 daemon 一致（systemd 生产单元默认 `/run/zlstack/zlstack.sock`，见 [08 部署与运维](08-deployment-operations.md)）；
2. worker/队列数理解一致（多进程共享时按 daemon 分片数收割事件）；
3. 大页容量足够：每接入应用需要 SHM 缓冲池配额，池耗尽表现为 `WOULD_BLOCK` 频发（见 [09 排错指南](09-troubleshooting.md)）。
