#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR=$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
SDK_ROOT=$(CDPATH= cd -- "${SCRIPT_DIR}/../../.." && pwd)

export LD_LIBRARY_PATH="${SDK_ROOT}/zig-out/lib${LD_LIBRARY_PATH:+:${LD_LIBRARY_PATH}}"
export ZLSTACK_CONFIG_FILE="${ZLSTACK_CONFIG_FILE:-${SCRIPT_DIR}/zlstack.toml}"
export ZLSTACK_RUNTIME_SOCK="${ZLSTACK_RUNTIME_SOCK:-/tmp/zlstack-runtime.sock}"
export ZLSTACK_RUNTIME_BIND_READY_FILE="${ZLSTACK_RUNTIME_BIND_READY_FILE:-/tmp/zlstack-runtime.bind-ready}"
export ZLSTACK_RUNTIME_MAP_READY_FILE="${ZLSTACK_RUNTIME_MAP_READY_FILE:-/tmp/zlstack-runtime.map-ready}"

rm -f /tmp/af_xdp_fail_reason.txt /tmp/lazy_fail.txt "${ZLSTACK_RUNTIME_BIND_READY_FILE}" "${ZLSTACK_RUNTIME_MAP_READY_FILE}"

(
  cd "${SCRIPT_DIR}/runtime_host"
  go build -o runtime_host .
)

exec "${SCRIPT_DIR}/runtime_host/runtime_host" "$@"
