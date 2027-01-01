# Envoy zlstack C++ Network Filter Extension

## 概述
`envoy_zlstack_filter` 为 CNCF Envoy 代理提供原生用户态 Kernel-Bypass 数据面旁路插件。通过将底层 `Network::IoHandle` 与 `Network::TransportSocket` 桥接至 `zlstack-sdk` (基于 HugePage 共享内存与 AF_XDP/DPDK 单内核直连机制)，消除 Sidecar/Gateway 模式下的内核协议栈遍历与多次内存拷贝开销。

## 核心特性
- **零内存拷贝 (Kernel-Bypass Zero-Copy)**：通过 `zstack_recv_zerocopy` 与 `zstack_send_commit` 将 Envoy 切片与 UMEM 槽位绑定；
- **RAII 租约管理 (Deterministic Lease Return)**：基于 C++ 智能指针与 `ZlstackLeaseHolder`，消费完毕或析构时自动归还槽位；泄漏防护由 `test/` 单元测试覆盖；
- **低延迟数据面路径**：通过用户态共享内存与 AF_XDP/DPDK 绕过内核协议栈；实际代理延迟收益依部署与基准环境而异，本仓未提供权威跨栈对比数据；
- **接口层兼容**：提供 Envoy L7 HTTP Connection Manager、Router、Wasm 过滤器链接口适配；完整兼容性与迁移影响需按 Envoy 版本与集成测试评估（非官方完整兼容认证）。

## 目录结构
- `include/`: C++ 头文件抽象 (`zlstack_envoy_common.h`, `zlstack_lease_holder.h`, `zlstack_io_handle.h`, `zlstack_transport_socket.h`, `zlstack_filter.h`)
- `src/`: 核心实现与工厂函数 (`zlstack_filter.cc`)
- `test/`: 独立单元测试套件 (`zlstack_filter_test.cc`)
- `CMakeLists.txt`: CMake 构建配置
- `BUILD`: Bazel 构建配置 (适配 Envoy in-tree/external 构建)
- `envoy-zlstack.yaml`: 部署与静态配置示例

## 编译与测试

```bash
mkdir -p build && cd build
cmake ..
make -j$(nproc)
ctest --output-on-failure
# 或直接运行测试二进制
./zlstack_filter_test
```
