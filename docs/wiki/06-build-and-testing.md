# 06 构建、测试与 CI 门禁

> 返回 [Wiki 总索引](../INDEX.md)

## 1. 构建系统与依赖

[build.zig.zon](../../build.zig.zon)（v0.2.0，本地路径依赖）：

| 依赖 | 路径 | 用途 |
|------|------|------|
| `zlstack_abi` | `../zlstack-abi` | 编译期类型/错误码/事件/租约契约 |
| `zlcore` | `../zlcore` | UDS/SHM 运行时基座，以 `.backend = .zlstack` 构建 |

[build.zig](../../build.zig) 关键设计：

- 版本单一真相源：`-Dsdk-version`（默认 `0.2.0`）编码为 `major*10000+minor*100+patch` 注入 `build_options`，`api_version=1` 一并注入；
- 头文件安装：`include/zlstack.h` 与 `../zlstack-abi/include/zstack_abi.h` 同时装到 `zig-out/include/`；
- 动态库 `bundle_compiler_rt = true`，保证 C 调用者链接完整。

## 2. 构建步骤一览

| 命令 | 内容 | 需要 daemon/libzlstack |
|------|------|------------------------|
| `zig build` | 产出 `libzlstack_sdk.so` + 双头文件 + `echo_server`（原生 C 示例，直链 SDK） | 否 |
| `zig build test` | Zig 单测（client.zig 20 个 + abi_drift 5 个）+ `test-c-sdk` + `test-c-abi` | 否 |
| `zig build test-c-sdk` | 编译链接 [tests/c_sdk_provider.c](../../tests/c_sdk_provider.c) 探针并运行 | 否（无 daemon 下验证未初始化/null 契约） |
| `zig build test-c-abi` | 运行 [tests/c_abi_smoke.c](../../tests/c_abi_smoke.c)（`static_assert` 布局/错误码/事件值） | 否 |
| `zig build test-c` / `test-c-daemon` | 内嵌 provider 链接 smoke（[tests/c_link_smoke.c](../../tests/c_link_smoke.c)）；`test-c` 为兼容别名 | 需 `-Dzlstack-lib-dir=<dir>`，未提供时 fail-closed 报错 |
| `zig build example-c` | 编译 `tcp_server.c` 示例（链 libzlstack） | 同上 |
| `zig build example-echo` | 编译零拷贝 echo 示例（链 libzlstack_sdk） | 否 |
| `cd ../zlwebserver && ./scripts/http_interop_matrix.sh` | 跨语言 HTTP/1.1/2/3 互操作矩阵（**手动专项**，非默认门禁；在 zlwebserver 仓执行） | 否（需 `go`/`cargo`/`node` 与 Python `h2`、`aioquic`） |

## 3. Zig 侧测试

### 3.1 单测（src/client.zig 末尾，共 20 个）

通过注入 mock ops 在无 daemon 环境验证核心语义，重点覆盖：

- **生命周期**：失败 bind 后保留 listener 句柄可重试、初始化失败不发布 runtime、listen 拒绝 null、destroy 幂等；
- **事件收割**：accept batch 不超产出容量、batch 回退单 accept、多 listener 公平性与 re-notify、多 worker 跨分片排空、空 accept 通知；
- **租约**：`release_slice` 拒绝伪造/双归还/旧代 lease；`send_commit` 权威容量校验与原子消费；
- **Poller**：真实实例语义（非法指针拒绝）、`engine_destroy` 清理泄漏 poller；
- **并发（P3-11）**：多线程 poller add/del 与 create/destroy 线程安全；
- **UDP（P3-12）与参数校验（P1-6）**：bind/sendto/recvfrom 错误码、空/超长 host 拒绝；
- **版本协商（P4-17）**：`get_api_version()==1`、`get_sdk_version()==200`。

### 3.2 编译期漂移检测（src/abi_drift_test.zig）

5 个 test 块守护 SDK 声明层不偏离契约：

1. SDK 保持"纯声明"——不得暴露 `zig_api`、lifecycle/poll/buffer/config_set 声明必须齐全；
2. 14 个错误码值与 `zabi.Error` 逐一相等；
3. 句柄宽度 8 字节、Event/Config 的 `@sizeOf/@offsetOf` 对齐；
4. 事件类型别名即 `zabi.EventType` 且 reset=8；
5. Phase 2 zerocopy/poller 声明存在且 `ZlstackBuf` 32 字节。

## 4. C 侧 smoke 三件套

| 文件 | 面向 provider | 断言内容 |
|------|--------------|----------|
| `c_abi_smoke.c` | 无关（纯头文件） | 错误码值、句柄宽度、Event=64B / Config=56B / Buf=32B、事件枚举 1–8 |
| `c_sdk_provider.c` | client | 未初始化状态全部 API 的 null/invalid 参数契约（`tcp_listen(…,NULL)→INVALID`、`conn_close(0)→BAD_FD` 等）、双重 destroy、版本号探针 |
| `c_link_smoke.c` | embedded | `libzlstack` 符号可链接 |

## 5. CI 门禁 scripts/ci_gate.sh（9 道，Fail-Closed）

本地/CI 统一入口 `bash scripts/ci_gate.sh`，任一 gate 失败即退出非零：

| Gate | 内容 |
|------|------|
| 1 | 架构边界：`src/` 禁止 `@import("zlink")`（应用/SDK 层不得绕过 ABI） |
| 2 | `zig build` + `zig build test --summary all` |
| 3 | **头文件声明符号 ⊆ 导出表**：从 `zlstack.h`+`zstack_abi.h` 提取全部 `zstack_*` 声明，与 `nm -D --defined-only libzlstack_sdk.so` 求差集，空集才过（杜绝"头文件承诺、库里没有"） |
| 4 | Rust 两 crate `cargo test`（zlstack + zlstack-tokio） |
| 5 | Go `go build + go vet`（binding、go_echo_server、gin_demo） |
| 6 | Python ctypes 结构体尺寸断言（56/64/32）+ 加载实例化 + `is_initialized()==False` + `echo_helpers` 离线回归（`tests/test_python_echo_helpers.py`） |
| 7 | Node.js `node --check` + 静态契约断言（`listener_id_lo32`、`EVENT_RESET=8`、禁 `reserved_0` 回潮）+（有 node_modules 时）加载级 smoke |
| 8 | Envoy filter CMake 构建 + 单元测试 |
| 9 | 混合版本兼容矩阵：新 SDK ↔ 旧/畸形 daemon 的注册回放（`../zlstack-abi/tests/registration_compat.py`） |

## 6. Envoy Network Filter（filters/envoy）

CNCF Envoy 的 Kernel-Bypass 数据面旁路扩展：把 `Network::IoHandle` / `TransportSocket` 桥接到 zlstack-sdk 零拷贝 API。

- 头文件分层：`zlstack_envoy_common.h / lease_holder / io_handle / transport_socket / filter`；
- `ZlstackLeaseHolder` 以 C++ 智能指针实现 RAII 确定性租约归还；
- 构建：CMake（`cmake -B build -S filters/envoy && cmake --build`）与 Bazel（`BUILD`，适配 Envoy in-tree/external）双通道；配置样例 `envoy-zlstack.yaml`；
- 详见 [filters/envoy/README.md](../../filters/envoy/README.md)。

## 7. 发布产物与安装

```
zig-out/
├── lib/libzlstack_sdk.so      # client provider（与内嵌 libzlstack 二选一链接）
└── include/
    ├── zlstack.h              # 薄封装
    └── zstack_abi.h           # v1 ABI 真相源副本
```

外部消费方式见 [05 多语言绑定生态](05-bindings-ecosystem.md)（各语言通过路径/`LD_LIBRARY_PATH` 引用本产物）。
