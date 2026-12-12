#!/usr/bin/env python3
"""
zlstack-sdk Python UDP Echo Server Example
Demonstrates high-performance zero-copy userspace UDP networking in Python.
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
    EVENT_UDP_RECV_READY
)

def load_config():
    cfg = {
        "port": 8080,
        "udp_port": 9000,
        "workers": 1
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
            cfg["udp_port"] = int(arg)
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
                    if "udp_port" in data: cfg["udp_port"] = int(data["udp_port"])
                    if "port" in data and "udp_port" not in data: cfg["udp_port"] = int(data["port"])
                    if "workers" in data: cfg["workers"] = int(data["workers"])
                    loaded_from = p
                    break
            except Exception as e:
                print(f"[WARN] Failed to read {p}: {e}", file=sys.stderr)

    if "UDP_PORT" in os.environ: cfg["udp_port"] = int(os.environ["UDP_PORT"])
    elif "PORT" in os.environ: cfg["udp_port"] = int(os.environ["PORT"])

    if loaded_from:
        print(f"[CONFIG] Loaded settings from: {loaded_from}")
    else:
        print("[CONFIG] Using default configuration")

    return cfg

g_running = True

def sigint_handler(signum, frame):
    global g_running
    g_running = False

def int_to_ip(ip_int):
    return f"{(ip_int >> 24) & 0xff}.{(ip_int >> 16) & 0xff}.{(ip_int >> 8) & 0xff}.{ip_int & 0xff}"

def main():
    cfg = load_config()

    signal.signal(signal.SIGINT, sigint_handler)
    signal.signal(signal.SIGTERM, sigint_handler)

    print("=====================================================")
    print("  zlstack-sdk Python UDP Echo Server Demo")
    print(f"  UDP Port: {cfg['udp_port']} | Poller + Zero-Copy SHM UDP Ring")
    print("=====================================================")

    sdk = Zlstack()
    err = sdk.init(workers=cfg['workers'], port=0)
    if err != ZLSTACK_SUCCESS:
        print(f"[ERROR] Failed to initialize zlstack runtime: rc={err}", file=sys.stderr)
        return 1

    err, udp_handle = sdk.udp_bind(cfg['udp_port'])
    if err != ZLSTACK_SUCCESS:
        print(f"[ERROR] Failed to bind UDP port {cfg['udp_port']}: rc={err}", file=sys.stderr)
        sdk.destroy()
        return 1

    poller = sdk.poller_create()
    if not poller:
        print("[ERROR] Failed to create poller", file=sys.stderr)
        sdk.udp_close(udp_handle)
        sdk.destroy()
        return 1

    sdk.poller_add(poller, udp_handle, EVENT_UDP_RECV_READY)
    print(f"[INFO] UDP server bound to port {cfg['udp_port']} (handle: 0x{udp_handle:x}). Ready.")

    total_pkts = 0
    total_bytes = 0

    while g_running:
        err, events = sdk.poll_events(poller, max_events=64, timeout_us=10000)
        if err != 0:
            break

        for ev in events:
            if ev.event_type == EVENT_UDP_RECV_READY:
                while True:
                    rc_err, data, src_ip, src_port = sdk.udp_recvfrom(udp_handle, max_len=2048)
                    if rc_err != ZLSTACK_SUCCESS or not data:
                        break
                    total_pkts += 1
                    total_bytes += len(data)

                    # Echo packet back to sender
                    sdk.udp_sendto(udp_handle, src_ip, src_port, data)

                    if total_pkts % 10000 == 0:
                        print(f"[STATS] Processed {total_pkts} UDP packets (last from {int_to_ip(src_ip)}:{src_port})")

    print(f"\n[INFO] Shutting down Python UDP Echo Server... Total pkts: {total_pkts}, bytes: {total_bytes}")
    sdk.poller_del(poller, udp_handle)
    sdk.poller_destroy(poller)
    sdk.udp_close(udp_handle)
    sdk.signal_shutdown()
    sdk.destroy()
    print("[INFO] Clean shutdown complete.")
    return 0

if __name__ == "__main__":
    sys.exit(main())
