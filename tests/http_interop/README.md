# HTTP/1.1 / HTTP/2 / HTTP/3 cross-language interop

Clients live here; the server-side harness remains in zlwebserver because it
builds and starts the SUT:

```bash
cd zlwebserver
./scripts/http_interop_matrix.sh
```

Collect 50-request latency data (p50/p95/p99/max, bytes, negotiated version) and
write JSON under `benchmarks/http-interop/`:

```bash
python3 scripts/http_interop_metrics.py --requests 50
```

The script builds zlwebserver with the posix backend (`-Denable-zlstack=false`) and
HTTP/3 enabled, starts it on loopback (18080/18443/19443), builds the clients, and
checks every available language/protocol cell.

> **运行状态**：手动专项矩阵，不在 SDK CI 默认路径；依赖 `go` / `cargo` / `node` 与
> Python `h2`、`aioquic`。指标 JSON 由脚本写入 `benchmarks/http-interop/interop-<timestamp>.json`，
> 属本地产物，不随仓库提交。

## Matrix

| Language | HTTP/1.1 | HTTP/2 | HTTP/3 |
|---|---|---|---|
| C | raw socket | libcurl (`curl --http2`) | skip: no HTTP/3 client stack |
| Rust | `reqwest` + rustls | `reqwest` + rustls (X25519) | skip: reqwest H3 needs its built-in rustls provider |
| Go | `net/http` | `net/http` | `quic-go/http3` |
| Node.js | `http` | `http2` | skip: no built-in HTTP/3 client |
| Python | `http.client` | `h2` | `aioquic` |

Observed on 2026-12-07: **12 PASS / 0 FAIL / 3 SKIP**.

## TLS interoperability note

The server's X25519MLKEM768 hybrid path is not accepted by Go and rustls clients
(`bad record MAC` / `WrongGroupForKeyShare`). The server now prefers the client's
standalone X25519 key share when the negotiated cipher suite is AES-GCM; the hybrid
group is only used when the explicit MLKEM cipher suite is configured
(`cipher_suite = "mlkem768_x25519"`). This keeps default HTTPS interoperable with
mainstream clients. The hybrid implementation remains experimental and needs a
separate fix before it can be the default.

Rust H3 is skipped because `reqwest` builds its QUIC connector only with its
built-in rustls backend; pinning X25519 through `use_preconfigured_tls` disables
that connector. A direct `quinn` + `h3` client would cover it.

## Dependencies

- `zig`, `gcc`, `curl`, `go`, `cargo`/`rustc`, `node`
- Python: `pip install h2 aioquic`
- Go client downloads `github.com/quic-go/quic-go` on first build.

## AF_XDP / DPDK 实测（2026-12-07）

拓扑：SUT `192.168.2.148`（ens16f1，X540-AT2），GEN `192.168.2.31`；单 App 监听
8080/8443/9443；每格 50 次请求，延迟为客户端请求边界（H2/H3 含新建 TLS/QUIC 握手）。

### AF_XDP（`zlstack/scripts/start_af_xdp_multi.sh restart 1`）

| 语言 | H1 p50/p99 | H2 p50/p99 | H3 p50/p99 |
|---|---|---|---|
| C | 14.959 / 22.360 ms | 20.255 / 31.633 ms | — |
| Rust | 12.691 / 15.611 ms | 12.792 / 32.577 ms | — |
| Go | 12.683 / 22.924 ms | 12.971 / 29.801 ms | 13.015 / 15.933 ms |
| Node.js | 39.474 / 47.317 ms | 39.375 / 51.622 ms | — |
| Python | 13.872 / 26.306 ms | 1.300 / 3.042 ms | 3.183 / 5.070 ms |

本次观测（2026-12-07）：12/12 格 50/50 成功。原始指标 JSON 为本地生成产物
（默认 `benchmarks/http-interop/interop-<timestamp>.json`），不随仓库提交。

### DPDK 原生 PMD（`start_dpdk.sh restart 1 --pmd`）

| 语言 | H1 p50/p99 | H2 p50/p99 | H3 p50/p99 |
|---|---|---|---|
| C | 16.109 / 20.572 ms | 12.470 / 15.125 ms | — |
| Rust | 17.459 / 20.831 ms | 17.090 / 19.122 ms | — |
| Go | 17.534 / 19.353 ms | 17.236 / 19.574 ms | 5.066 / 7.083 ms |
| Node.js | 18.503 / 33.811 ms | 24.972 / 32.227 ms | — |
| Python | 18.667 / 22.605 ms | 1.003 / 1.524 ms | 1.360 / 3.001 ms |

本次观测（2026-12-07）：12/12 格 50/50 成功。原始指标 JSON 为本地生成产物
（默认 `benchmarks/http-interop/interop-<timestamp>.json`），不随仓库提交。

DPDK 复测需把 `[network].backend` 改为 `dpdk`、`[dpdk].port` 改为 PCI 地址、`use_vdev=false`，
并用 `zig build -Dbackend=dpdk` 重建 `zlstackd`；测试后恢复。

### AF_XDP 大 ClientHello 限制

AF_XDP 用户态 TCP 目前无法正确重组跨多个 TCP segment 的 ClientHello。Go 1.27 / Node 26
（OpenSSL 3.5）默认在 ClientHello 中携带 X25519MLKEM768 key share，报文超过 MTU 后表现为
H2 握手 EOF / `bad record MAC`；curl、Rust（rustls 固定 X25519）、Python 不受影响。
客户端固定 X25519 后全部通过：
- Go：`tls.Config.CurvePreferences = []tls.CurveID{tls.X25519}`
- Node：`http2.connect(..., { ecdhCurve: 'X25519' })`
- Rust：rustls `kx_groups = [X25519]`

DPDK PMD 路径不受该分段问题影响（但测试客户端仍统一固定 X25519 以保持可比性）。
