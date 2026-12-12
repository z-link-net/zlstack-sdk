# 08 部署与运维

> 返回 [Wiki 总索引](../INDEX.md)

## 1. 拓扑与前置条件

client provider 是**非特权接入模式**：业务进程链接 `libzlstack_sdk.so`，宿主机常驻 `zlstackd` 管理网卡与大页。业务侧不需要 root、不操作 eBPF/网卡。

宿主机前置（由 daemon 侧负责，部署真相源见 [zlstack/scripts](../../../zlstack/scripts/)）：

1. **大页内存**已预留并挂载（典型 `vm.nr_hugepages` + `/dev/hugepages`），供 SHM 缓冲池使用；
2. **zlstackd 以 systemd 常驻**：仓库样例单元 [zlstack/scripts/zlstack.service.example](../../../zlstack/scripts/zlstack.service.example)（经 `install_systemd.sh` 安装），非 root 用户运行 + ambient capabilities（`CAP_NET_ADMIN/CAP_BPF/CAP_IPC_LOCK` 等），`RuntimeDirectory=zlstack`；
3. **IPC 路径对齐**：生产单元设置 `ZLSTACK_IPC_PATH=/run/zlstack/zlstack.sock`，业务进程必须设置**同名环境变量**（SDK 编译默认值是历史路径 `/var/run/zlstack.sock`，二者不一致会直接连不上）；
4. 业务进程可读 UDS 文件与大页目录（同组或 ACL 授权）。

## 2. 各语言链接 `libzlstack_sdk.so` 的方式

| 语言 | 库定位机制 | 覆盖方式 |
|------|-----------|----------|
| **C** | 编译期 `-I include -L zig-out/lib -lzlstack_sdk -Wl,-rpath,...`（见 [Makefile](../../bindings/c/examples/Makefile)） | 自行调整 FLAGS |
| **Rust** | `build.rs` 依序探测：`ZLSTACK_LIB_DIR` 环境变量 → `../../zig-out/lib` → `../../../zlstack/zig-out/lib` → `../../../zig-out/lib`，命中即注入 `link-search + rpath` | `ZLSTACK_LIB_DIR=/opt/lib cargo build`；或运行期 `LD_LIBRARY_PATH` |
| **Go** | cgo 固定 `SRCDIR` 相对路径（`../../zig-out/lib`）+ rpath 内嵌进二进制 | 移动库需重编译或 `LD_LIBRARY_PATH` 兜底 |
| **Python** | 候选序：`bindings/../../zig-out/lib/...` → 当前目录 → 系统 `dlopen` | `Zlstack(lib_path="/opt/libzlstack_sdk.so")` |
| **Node.js** | 默认 `__dirname/../../zig-out/lib/libzlstack_sdk.so` | `new Zlstack(customLibPath)` |

部署包建议：把 `zig-out/lib/libzlstack_sdk.so` 装入镜像 `/usr/local/lib` 并 `ldconfig`（INTEGRATION_GUIDE §九 的 Dockerfile 样例即此做法）。

## 3. 物理机 / 虚拟机部署

```bash
# 宿主机：daemon 常驻
systemctl daemon-reload
systemctl enable --now zlstack.service
systemctl status zlstack.service

# 业务进程：普通用户 systemd 服务，与 daemon 对齐 IPC 路径
Environment=ZLSTACK_IPC_PATH=/run/zlstack/zlstack.sock
```

## 4. 容器化（非特权）

业务容器**无需 `--privileged`、无需 `CAP_NET_ADMIN`**，只挂两个卷：

```bash
docker run -d --name my-service --user 1000:1000 \
  -v /run/zlstack/zlstack.sock:/run/zlstack/zlstack.sock \
  -v /dev/hugepages:/dev/hugepages \
  -e ZLSTACK_IPC_PATH=/run/zlstack/zlstack.sock \
  my-service:latest
```

Kubernetes 用 `hostPath`  volumes 挂同两个路径 + Pod env 设置 `ZLSTACK_IPC_PATH`（完整 spec 样例见 [INTEGRATION_GUIDE.md §九](../INTEGRATION_GUIDE.md)）。注意容器与宿主机**大页尺寸/路径一致性**，以及 UDS socket 文件权限（属组需覆盖容器 uid）。

## 5. 优雅停机模式

标准三步（所有绑定示例统一采用）：

```c
signal(SIGINT, handler);            // handler 内只置标志或直接调 SDK：
zstack_signal_shutdown();           // 置位 + eventfd 唤醒所有等待者
zstack_wait_for_shutdown(5000);     // 等 in-flight 收敛（0=收到,1=超时）
// engine_destroy 已在 signal_shutdown 内部完成；重复 destroy 幂等安全
```

- 语言层对应：Go `SignalShutdown()+WaitForShutdown()`、Rust `ZlstackEngine::wait_for_shutdown`、Python `sdk.signal_shutdown()`、Node.js `zl.signalShutdown()`；
- `on_shutdown` 回调在 teardown 完成后触发一次，适合做业务侧资源回收（v1 仅支持 1 个全局回调）；
- **不要**在回调内再调用 `engine_destroy`（会重入 teardown 路径）。

## 6. 可观测性接入

| 信号 | 来源 | 用途 |
|------|------|------|
| 版本协商 | `zstack_get_api_version()==1` / `zstack_get_sdk_version()==200` | 启动自检，库与应用头文件版本撕裂时早失败 |
| 缓冲池水位 | `zstack_buf_pool_size / pool_available / capacity` | 判断 TX 池耗尽（`WOULD_BLOCK` 频发）与槽容量 |
| 租约健康 | SDK 限流日志 `reject invalid/double/stale lease ... total_rejects=N` / `borrow degraded` | 应用租约误用的第一定位信号（[09 排错](09-troubleshooting.md)） |
| 端口登记 | 宿主机 `bpftool map dump name xdp_ports` | 确认用户态监听已进 XDP 重定向表（`ss -lntp` **看不到** AF_XDP 端口） |
| 引擎状态 | `zstack_get_state()`（0/2/4） | 探活与重启编排判据 |

## 7. 升级与兼容性纪律

- **ABI**：v1 契约冻结——错误码值、结构体布局（56/64/32B）、事件空间 1–8 不得重排；新增字段只能落 `reserved` 区（Config 尾 32B / Event 尾 32B）；
- **链接互斥**：同一进程只链 `libzlstack_sdk.so`（client）**或** `libzlstack`（embedded）之一，双链会符号冲突；
- **provider 混布验证**：改动 ABI 面后必须过 `scripts/ci_gate.sh` 全 8 gate（含头文件符号 ⊆ 导出表的 fail-closed 检查，见 [06 构建与 CI](06-build-and-testing.md)）;
- 绑定层字段名回潮（如 `reserved_0`）会被 GATE 7 静态断言拦截。

## 8. Envoy Sidecar/Gateway 场景

[filters/envoy](../../filters/envoy/README.md) 扩展把 Envoy 的 `IoHandle/TransportSocket` 桥接到 SDK 零拷贝面，`envoy-zlstack.yaml` 给出完整 listener 配置（`socket_options.custom_io_handle=zlstack_io_handle` + `transport_sockets.zlstack`，typed config 支持 `hugepage_rx_pool` / `auto_drain_leases` 开关）。适合"业务不改代码、入口层 kernel-bypass"的渐进采用路径；与 [05 绑定生态](05-bindings-ecosystem.md) 的语言级接入互补。
