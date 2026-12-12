#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR=$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
export ZLSTACK_RUNTIME_SOCK="${ZLSTACK_RUNTIME_SOCK:-/tmp/zlstack-runtime.sock}"

cleanup() {
  local rc=$?
  if [[ -n "${HOST_PID:-}" ]] && kill -0 "${HOST_PID}" >/dev/null 2>&1; then
    kill "${HOST_PID}" >/dev/null 2>&1 || true
    wait "${HOST_PID}" >/dev/null 2>&1 || true
  fi
  exit "$rc"
}
trap cleanup EXIT INT TERM

"${SCRIPT_DIR}/runtime_host_wrapper.sh" >/tmp/gin_shared_host.log 2>&1 &
HOST_PID=$!

for _ in $(seq 1 50); do
  [[ -S "${ZLSTACK_RUNTIME_SOCK}" ]] && break
  sleep 0.1
done

exec "${SCRIPT_DIR}/gin_wrapper.sh" "$@"
