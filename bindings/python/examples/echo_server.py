#!/usr/bin/env python3
"""
zlstack-sdk Python TCP/HTTP Server Example
Demonstrates high-performance zero-copy userspace networking in Python.
Supports configuration via config.json, CLI arguments, and environment variables.
"""

import sys
import os
import json
import signal

sys.path.insert(0, os.path.join(os.path.dirname(__file__), ".."))
from zlstack import (
    Zlstack,
    ZLSTACK_SUCCESS,
    ZLSTACK_ERROR_WOULD_BLOCK,
    EVENT_ACCEPT_READY,
    EVENT_RECV_READY,
    EVENT_CLOSED,
    EVENT_ERROR,
    EVENT_RESET
)
from echo_helpers import RecvScheduler, SendQueue, parse_http_requests

def load_config():
    cfg = {
        "port": 8082,
        "udp_port": 9000,
        "workers": 1,
        "tls": {
            "enabled": False,
            "cert_file": "certs/server.crt",
            "key_file": "certs/server.key"
        }
    }

    custom_config_path = None
    i = 1
    while i < len(sys.argv):
        arg = sys.argv[i]
        if arg in ("-c", "--config") and i + 1 < len(sys.argv):
            custom_config_path = sys.argv[i + 1]
            i += 1
        elif arg.endswith(".json"):
            custom_config_path = arg
        elif arg.isdigit():
            cfg["port"] = int(arg)
        i += 1

    candidate_paths = [
        custom_config_path,
        os.environ.get("CONFIG_FILE"),
        os.path.join(os.path.dirname(__file__), "config.json"),
        os.path.join(os.path.dirname(__file__), "../config.json"),
        os.path.join(os.path.dirname(__file__), "../../config.json"),
        os.path.join(os.path.dirname(__file__), "../../../config.json")
    ]

    loaded_from = None
    for p in candidate_paths:
        if p and os.path.isfile(p):
            try:
                with open(p, "r", encoding="utf-8") as f:
                    data = json.load(f)
                    if "port" in data: cfg["port"] = int(data["port"])
                    if "udp_port" in data: cfg["udp_port"] = int(data["udp_port"])
                    if "workers" in data: cfg["workers"] = int(data["workers"])
                    if "tls" in data and isinstance(data["tls"], dict):
                        cfg["tls"].update(data["tls"])
                    loaded_from = p
                    break
            except Exception as e:
                print(f"[WARN] Failed to read {p}: {e}", file=sys.stderr)

    if "PORT" in os.environ: cfg["port"] = int(os.environ["PORT"])
    if "TLS_ENABLED" in os.environ: cfg["tls"]["enabled"] = os.environ["TLS_ENABLED"].lower() in ("true", "1")
    if "CERT_FILE" in os.environ: cfg["tls"]["cert_file"] = os.environ["CERT_FILE"]
    if "KEY_FILE" in os.environ: cfg["tls"]["key_file"] = os.environ["KEY_FILE"]

    if loaded_from:
        print(f"[CONFIG] Loaded settings from: {loaded_from}")
    else:
        print("[CONFIG] Using default configuration")

    return cfg

g_running = True

def sigint_handler(signum, frame):
    global g_running
    g_running = False

def main():
    cfg = load_config()

    signal.signal(signal.SIGINT, sigint_handler)
    signal.signal(signal.SIGTERM, sigint_handler)

    print("=====================================================")
    print("  zlstack-sdk Python TCP/HTTP Server Demo")
    print(f"  Port: {cfg['port']} | Poller + Zero-Copy SHM")
    print(f"  TLS Enabled: {cfg['tls']['enabled']}")
    if cfg['tls']['enabled']:
        print(f"  Cert: {cfg['tls']['cert_file']}")
        print(f"  Key:  {cfg['tls']['key_file']}")
    print("=====================================================")

    sdk = Zlstack()
    err = sdk.init(workers=cfg['workers'], port=0)
    if err != ZLSTACK_SUCCESS:
        print(f"[ERROR] Failed to initialize zlstack runtime: rc={err}", file=sys.stderr)
        return 1

    err, listener = sdk.tcp_listen(cfg['port'])
    if err != ZLSTACK_SUCCESS:
        print(f"[ERROR] Failed to listen on port {cfg['port']}: rc={err}", file=sys.stderr)
        sdk.destroy()
        return 1

    poller = sdk.poller_create()
    if not poller:
        print("[ERROR] Failed to create poller", file=sys.stderr)
        sdk.conn_close(listener)
        sdk.destroy()
        return 1

    sdk.poller_add(poller, listener, EVENT_ACCEPT_READY)
    print(f"[INFO] Server listening on port {cfg['port']}. Ready for requests.")

    active_conns = set()
    pending_requests = {}
    closing_conns = set()
    recv_scheduler = RecvScheduler()
    recv_read_budget = 4
    recv_connection_budget = 32
    total_requests = 0
    total_bytes = 0

    http_response = (
        b"HTTP/1.1 200 OK\r\n"
        b"Content-Type: text/plain\r\n"
        b"Content-Length: 24\r\n"
        b"Connection: keep-alive\r\n"
        b"\r\n"
        b"Hello from zlstack-sdk!\n"
    )
    http_response_close = (
        b"HTTP/1.1 200 OK\r\n"
        b"Content-Type: text/plain\r\n"
        b"Content-Length: 24\r\n"
        b"Connection: close\r\n"
        b"\r\n"
        b"Hello from zlstack-sdk!\n"
    )

    def close_conn(conn):
        recv_scheduler.discard(conn)
        active_conns.discard(conn)
        closing_conns.discard(conn)
        pending_requests.pop(conn, None)
        sdk.poller_del(poller, conn)
        sdk.conn_close(conn)

    send_queue = SendQueue(
        close_conn,
        lambda conn, rc: (
            print(f"[WARN] Send failed for conn={conn}: rc={rc}", file=sys.stderr),
            close_conn(conn),
        ),
    )

    def queue_send(conn, data, close_after_drain=False):
        return send_queue.enqueue(
            conn, data, lambda remaining: sdk.send_partial(conn, remaining), close_after_drain
        )

    def handle_recv(conn):
        nonlocal total_requests, total_bytes
        if conn in closing_conns:
            return False
        for reads in range(recv_read_budget):
            rc_err, data = sdk.recv_zerocopy(conn)
            if rc_err != ZLSTACK_SUCCESS or not data:
                if rc_err != ZLSTACK_SUCCESS and rc_err != ZLSTACK_ERROR_WOULD_BLOCK:
                    print(f"[WARN] Receive failed for conn={conn}: rc={rc_err}", file=sys.stderr)
                    close_conn(conn)
                break
            total_bytes += len(data)
            prior = pending_requests.get(conn, b"")
            request_bytes = prior + data
            is_http, requests, remainder = parse_http_requests(request_bytes)
            if not is_http:
                pending_requests.pop(conn, None)
                total_requests += 1
                queue_send(conn, request_bytes)
                if conn not in active_conns:
                    break
            else:
                should_close = False
                for request in requests:
                    total_requests += 1
                    is_close = request["is_close"]
                    if is_close:
                        closing_conns.add(conn)
                        should_close = True
                    queue_send(conn, http_response_close if is_close else http_response, is_close)
                    if is_close:
                        pending_requests.pop(conn, None)
                        break
                    if conn not in active_conns:
                        break
                else:
                    if remainder:
                        pending_requests[conn] = remainder
                    else:
                        pending_requests.pop(conn, None)
                if should_close or conn not in active_conns:
                    break

            if total_requests % 10000 == 0:
                print(f"[STATS] Processed {total_requests} requests, active connections: {len(active_conns)}")
            if conn in closing_conns or conn not in active_conns:
                break
        else:
            return conn in active_conns and conn not in closing_conns
        return False

    while g_running:
        # Retry backpressured suffixes even when the peer is waiting for a response.
        for conn in list(send_queue.queues):
            send_queue.flush(conn, lambda remaining, conn=conn: sdk.send_partial(conn, remaining))
        err, events = sdk.poll_events(poller, max_events=64, timeout_us=1000)
        if err != 0:
            break

        for ev in events:
            # 1. New connection accepted
            if ev.event_type == EVENT_ACCEPT_READY:
                # Empty accept notifications carry a listener handle in
                # conn_id and a zero listener tag; they are not connections.
                if ev.listener_id_lo32 != 0 and ev.conn_id != 0:
                    conn = ev.conn_id
                    active_conns.add(conn)
                    sdk.poller_add(poller, conn, EVENT_RECV_READY | EVENT_CLOSED | EVENT_ERROR)
                    recv_scheduler.schedule(conn)

            # 2. Data ready to receive
            elif ev.event_type == EVENT_RECV_READY:
                recv_scheduler.schedule(ev.conn_id)

            # 3. Connection closed or error
            elif ev.event_type in (EVENT_CLOSED, EVENT_ERROR, EVENT_RESET):
                conn = ev.conn_id
                if conn in active_conns:
                    active_conns.remove(conn)
                pending_requests.pop(conn, None)
                send_queue.discard(conn)
                closing_conns.discard(conn)
                recv_scheduler.discard(conn)
                sdk.poller_del(poller, conn)
                sdk.conn_close(conn)

        recv_scheduler.run(handle_recv, recv_connection_budget)

    print(f"\n[INFO] Shutting down Python TCP/HTTP Server... Total reqs: {total_requests}")
    for conn in list(active_conns):
        sdk.poller_del(poller, conn)
        sdk.conn_close(conn)
    sdk.poller_del(poller, listener)
    sdk.poller_destroy(poller)
    sdk.conn_close(listener)
    sdk.signal_shutdown()
    sdk.destroy()
    print("[INFO] Clean shutdown complete.")
    return 0

if __name__ == "__main__":
    sys.exit(main())
