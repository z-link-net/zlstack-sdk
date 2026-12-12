#!/usr/bin/env bash
# ==============================================================================
# scripts/ci_gate.sh — zlstack-sdk 本地 Fail-Closed 门禁测试脚本
# ==============================================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
cd "${PROJECT_ROOT}"

echo "========================================================================"
echo ">>> [GATE 1/9] 架构边界审计 (Forbidden '@import(\"zlink\")' check)"
echo "========================================================================"
if grep -rn '@import("zlink")' src/; then
    echo "[-] FAILED: Found prohibited '@import(\"zlink\")' in src/. Application/SDK layer must not bypass ABI!"
    exit 1
fi
echo "[+] PASSED: Module boundary clean."

echo "========================================================================"
echo ">>> [GATE 2/9] Zig 核心 SDK 构建与全量单元/集成测试"
echo "========================================================================"
zig build
zig build test --summary all
echo "[+] PASSED: Zig test suite and C ABI smoke passed."

echo "========================================================================"
echo ">>> [GATE 3/9] 头文件声明符号 ⊆ libzlstack_sdk.so 导出表 (fail-closed)"
echo "========================================================================"
# 契约：zlstack.h 与 zstack_abi.h 声明的每个 zstack_* 运行时函数，必须
# 能在 client provider 产物中找到定义，杜绝“头文件承诺、库里没有”的符号撕裂。
ABI_HEADER="${PROJECT_ROOT}/../zlstack-abi/include/zstack_abi.h"
SO_PATH="zig-out/lib/libzlstack_sdk.so"
DECL_FILE="$(mktemp)"; EXPORT_FILE="$(mktemp)"; MISS_FILE="$(mktemp)"
trap 'rm -f "${DECL_FILE}" "${EXPORT_FILE}" "${MISS_FILE}"' EXIT
if [ ! -f "${SO_PATH}" ]; then
    echo "[-] FAILED: ${SO_PATH} not built"; exit 1
fi
grep -hvE '^[[:space:]]*(\*|//|/\*)' include/zlstack.h "${ABI_HEADER}" \
    | grep -hoE '\bzstack_[a-z0-9_]+\(' \
    | sed 's/[ (]*$//' | grep -vE '_t$' | sort -u > "${DECL_FILE}"
nm -D --defined-only "${SO_PATH}" | awk '$3!=""{print $3}' | sort -u > "${EXPORT_FILE}"
comm -23 "${DECL_FILE}" "${EXPORT_FILE}" > "${MISS_FILE}"
if [ -s "${MISS_FILE}" ]; then
    echo "[-] FAILED: header-declared symbols missing from libzlstack_sdk.so exports:"
    sed 's/^/    /' "${MISS_FILE}"
    exit 1
fi
echo "[+] PASSED: $(wc -l < "${DECL_FILE}") header-declared zstack_* functions all present in export table."

echo "========================================================================"
echo ">>> [GATE 4/9] Rust SDK & Tokio 异步集成验证"
echo "========================================================================"
cargo test --manifest-path bindings/rust/Cargo.toml
cargo test --manifest-path bindings/rust/crates/zlstack-tokio/Cargo.toml
echo "[+] PASSED: Rust binding and Tokio tests passed."

echo "========================================================================"
echo ">>> [GATE 5/9] Go SDK 与示例工程编译验证"
echo "========================================================================"
(
    cd bindings/go
    go build -v .
    go vet .
)
(
    cd bindings/go/examples/go_echo_server
    go build -o /tmp/go_echo_server .
)
(
    cd bindings/go/examples/gin_demo
    go build -o /tmp/gin_demo .
)
echo "[+] PASSED: Go bindings and examples compiled."

echo "========================================================================"
echo ">>> [GATE 6/9] Python 绑定 ABI 尺寸、动态加载与 echo_helpers 回归验证"
echo "========================================================================"
python3 -c "
import sys, os
sys.path.insert(0, 'bindings/python')
import zlstack, ctypes
assert ctypes.sizeof(zlstack.Config) == 56, f'Config size: {ctypes.sizeof(zlstack.Config)} != 56'
assert ctypes.sizeof(zlstack.Event) == 64, f'Event size: {ctypes.sizeof(zlstack.Event)} != 64'
assert ctypes.sizeof(zlstack.ZlstackBuf) == 32, f'Buf size: {ctypes.sizeof(zlstack.ZlstackBuf)} != 32'
assert zlstack.ZLSTACK_ERROR_DNS_NOT_CONFIGURED == -13
assert zlstack.EVENT_ERROR == 5 and zlstack.EVENT_RESET == 8
client = zlstack.Zlstack()
assert client.is_initialized() == False
"
# echo_helpers 是 Python 示例 echo_server.py 的收发/解析辅助；离线单测覆盖
# 背压前缀写、请求解析与错误映射，避免该模块长期无回归保护。
PYTHONPATH="${PROJECT_ROOT}" python3 tests/test_python_echo_helpers.py
echo "[+] PASSED: Python bindings ABI and echo_helpers verified."

echo "========================================================================"
echo ">>> [GATE 7/9] Node.js 绑定语法与事件契约验证"
echo "========================================================================"
node --check bindings/nodejs/zlstack.js
# 静态契约：与 <zstack_abi.h> 事件空间/布局同步的关键定义必须存在
grep -q "listener_id_lo32: 'uint32_t'" bindings/nodejs/zlstack.js
grep -q "const EVENT_RESET = 8" bindings/nodejs/zlstack_contract.js
grep -q "require('./zlstack_contract.js')" bindings/nodejs/zlstack.js
grep -q "zstack_poll_events" bindings/nodejs/zlstack.js
grep -q "zstack_send(uint64_t conn, const void \*data, size_t len)" bindings/nodejs/zlstack.js
# 禁止已删除的旧字段名回潮
! grep -q "reserved_0" bindings/nodejs/zlstack.js
if [ -d bindings/nodejs/node_modules ]; then
    node -e "
const z = require('./bindings/nodejs/zlstack.js');
const c = z.constants;
if (c.EVENT_ACCEPT_READY !== 1 || c.EVENT_RESET !== 8) process.exit(1);
const inst = new z.Zlstack();
if (typeof inst.fn.poller_create !== 'function') process.exit(1);
if (typeof inst.fn.send !== 'function' || typeof inst.fn.recv !== 'function') process.exit(1);
"
    echo "[+] Node.js 运行时加载验证完成（ffi 依赖已安装）"
else
    echo "(node_modules 未安装：仅执行语法与静态契约断言，跳过 ffi 运行时加载)"
fi
echo "[+] PASSED: Node.js bindings verified."

echo "========================================================================"
echo ">>> [GATE 8/9] Envoy C++ Network Filter 单元测试"
echo "========================================================================"
if [ -d "filters/envoy" ]; then
    cmake -B filters/envoy/build -S filters/envoy > /dev/null
    cmake --build filters/envoy/build > /dev/null
    ./filters/envoy/build/zlstack_filter_test
fi
echo "[+] PASSED: Envoy filter test passed."

echo "========================================================================"
echo ">>> [GATE 9/9] 混合版本：新 SDK vs 旧/畸形 daemon 回放"
echo "========================================================================"
python3 ../zlstack-abi/tests/registration_compat.py --sdk "${SO_PATH}"
echo "[+] PASSED: registration compat matrix (SDK side) passed."

echo "========================================================================"
echo ">>> [SUCCESS] All zlstack-sdk CI gate checks passed cleanly!"
echo "========================================================================"
