import asyncio
import socket
import ssl
import sys
import time
from urllib.parse import urlparse


def h1(url):
    import http.client
    u = urlparse(url)
    conn = http.client.HTTPConnection(u.hostname, u.port or 80, timeout=10)
    t0 = time.perf_counter_ns()
    conn.request("GET", u.path or "/")
    r = conn.getresponse()
    body = r.read()
    us = (time.perf_counter_ns() - t0) // 1000
    print(r.status, "1.1", us, len(body))


def h2(url):
    from h2.config import H2Configuration
    from h2.connection import H2Connection
    from h2.events import DataReceived, ResponseReceived, StreamEnded

    u = urlparse(url)
    host, port = u.hostname, u.port or 443
    ctx = ssl.create_default_context()
    ctx.check_hostname = False
    ctx.verify_mode = ssl.CERT_NONE
    ctx.set_alpn_protocols(["h2"])
    raw = socket.create_connection((host, port), timeout=10)
    s = ctx.wrap_socket(raw, server_hostname=host)
    c = H2Connection(config=H2Configuration(client_side=True, header_encoding="utf-8"))
    c.initiate_connection()
    s.sendall(c.data_to_send())
    t0 = time.perf_counter_ns()
    c.send_headers(1, [(":method", "GET"), (":scheme", "https"), (":authority", f"{host}:{port}"), (":path", u.path or "/")], end_stream=True)
    s.sendall(c.data_to_send())
    status, body_len, done = 0, 0, False
    while not done:
        data = s.recv(65535)
        if not data:
            break
        ack = False
        for ev in c.receive_data(data):
            if isinstance(ev, ResponseReceived):
                status = int(dict(ev.headers).get(":status", b"0"))
            elif isinstance(ev, DataReceived):
                body_len += len(ev.data)
                c.acknowledge_received_data(ev.flow_controlled_length, ev.stream_id)
                ack = True
            elif isinstance(ev, StreamEnded):
                done = True
        if ack:
            s.sendall(c.data_to_send())
    us = (time.perf_counter_ns() - t0) // 1000
    print(status, "2.0", us, body_len)


def h3(url):
    from aioquic.asyncio.client import connect
    from aioquic.asyncio.protocol import QuicConnectionProtocol
    from aioquic.h3.connection import H3_ALPN, H3Connection
    from aioquic.h3.events import DataReceived, HeadersReceived
    from aioquic.quic.configuration import QuicConfiguration

    class Client(QuicConnectionProtocol):
        def __init__(self, *args, **kwargs):
            super().__init__(*args, **kwargs)
            self.http = H3Connection(self._quic)
            self.status = 0
            self.body_len = 0
            self.started = 0
            self.us = 0
            self.done = asyncio.Event()

        async def get(self, host, port, path):
            sid = self._quic.get_next_available_stream_id()
            self.http.send_headers(sid, [
                (b":method", b"GET"),
                (b":scheme", b"https"),
                (b":authority", f"{host}:{port}".encode()),
                (b":path", path.encode()),
            ], end_stream=True)
            self.started = time.perf_counter_ns()
            self.transmit()
            await asyncio.wait_for(self.done.wait(), 10)
            return self.status, self.us, self.body_len

        def quic_event_received(self, event):
            for ev in self.http.handle_event(event):
                if isinstance(ev, HeadersReceived):
                    for key, value in ev.headers:
                        if key == b":status":
                            self.status = int(value)
                elif isinstance(ev, DataReceived):
                    self.body_len += len(ev.data)
            if self.status and not self.done.is_set():
                self.us = (time.perf_counter_ns() - self.started) // 1000
                self.done.set()

    async def run():
        u = urlparse(url)
        cfg = QuicConfiguration(is_client=True, alpn_protocols=H3_ALPN, verify_mode=ssl.CERT_NONE, server_name=u.hostname)
        async with connect(u.hostname, u.port or 443, configuration=cfg, create_protocol=Client) as client:
            return await client.get(u.hostname, u.port or 443, u.path or "/")

    status, us, body_len = asyncio.run(run())
    print(status, "3.0", us, body_len)


proto, url = sys.argv[1], sys.argv[2]
{"h1": h1, "h2": h2, "h3": h3}[proto](url)
