#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR=$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
SDK_ROOT=$(CDPATH= cd -- "${SCRIPT_DIR}/../../.." && pwd)

export LD_LIBRARY_PATH="${SDK_ROOT}/zig-out/lib${LD_LIBRARY_PATH:+:${LD_LIBRARY_PATH}}"
export ZLSTACK_CONFIG_FILE="${ZLSTACK_CONFIG_FILE:-${SCRIPT_DIR}/zlstack.toml}"

(
  cd "${SCRIPT_DIR}"
  go build -o gin_server .
)

exec "${SCRIPT_DIR}/gin_server" "$@"
