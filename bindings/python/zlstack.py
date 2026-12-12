from ctypes import *
import os

# ============================================================================
# zlstack-sdk Python Binding
# ============================================================================

# ABI constants are generated from zlstack-abi/contract/zlstack-contract.json.
try:
    from zlstack_contract import *  # noqa: F401,F403
except ImportError:
    from .zlstack_contract import *  # noqa: F401,F403


class Config(Structure):
    _fields_ = [
        ("workers", c_uint16),
        ("port", c_uint16),
        ("max_connections", c_uint32),
        ("buffer_size", c_uint32),
        ("rx_batch_size", c_uint32),
        ("tx_batch_size", c_uint32),
        ("close_timeout_ms", c_uint32),
        ("reserved", c_uint64 * 4),
    ]


class Event(Structure):
    _fields_ = [
        ("event_type", c_int32),
        # listener 路由（ABI 正式命名字段）：交付新连接的 ACCEPT_READY 事件
        # 携带 listener_id 低 32 位；空 accept 通知与其余事件为 0。
        ("listener_id_lo32", c_uint32),
        ("conn_id", c_uint64),
        ("data_len", c_size_t),
        ("data", c_void_p),
        ("reserved", c_uint64 * 4),
    ]


class ZlstackBuf(Structure):
    _fields_ = [
        ("ptr", c_void_p),
        ("len", c_uint32),
        ("capacity", c_uint32),
        ("lease_id", c_uint64),
        ("flags", c_uint32),
        ("reserved", c_uint32),
    ]


class SocketStats(Structure):
    _fields_ = [
        ("struct_size", c_uint32),
        ("version", c_uint32),
        ("tx_partial_writes", c_uint64),
        ("accept_from_control_ring", c_uint64),
        ("accept_from_shm_ring", c_uint64),
        ("accept_from_uds", c_uint64),
    ]


class Zlstack:
    SUCCESS = ZLSTACK_SUCCESS
    EVENT_ACCEPT_READY = EVENT_ACCEPT_READY
    EVENT_RECV_READY = EVENT_RECV_READY
    EVENT_SEND_READY = EVENT_SEND_READY
    EVENT_CLOSED = EVENT_CLOSED
    EVENT_ERROR = EVENT_ERROR
    EVENT_CONNECTED = EVENT_CONNECTED
    EVENT_UDP_RECV_READY = EVENT_UDP_RECV_READY
    EVENT_RESET = EVENT_RESET

    def __init__(self, lib_path=None):
        if lib_path is None:
            candidate_paths = [
                os.path.join(os.path.dirname(__file__),
                             "../../zig-out/lib/libzlstack_sdk.so"),
                os.path.join(os.path.dirname(__file__), "libzlstack_sdk.so"),
                "libzlstack_sdk.so",
            ]
            for p in candidate_paths:
                if os.path.exists(p):
                    lib_path = p
                    break
            if lib_path is None:
                lib_path = candidate_paths[0]

        self.lib = CDLL(lib_path)
        self._setup_functions()

    def _setup_functions(self):
        # Engine lifecycle
        self.lib.zstack_engine_create.argtypes = [POINTER(Config)]
        self.lib.zstack_engine_create.restype = c_int32

        self.lib.zstack_engine_destroy.argtypes = []
        self.lib.zstack_engine_destroy.restype = None

        self.lib.zstack_is_initialized.argtypes = []
        self.lib.zstack_is_initialized.restype = c_uint8

        self.lib.zstack_is_running.argtypes = []
        self.lib.zstack_is_running.restype = c_uint8

        self.lib.zstack_signal_shutdown.argtypes = []
        self.lib.zstack_signal_shutdown.restype = None

        self.lib.zstack_get_state.argtypes = []
        self.lib.zstack_get_state.restype = c_uint32

        self.lib.zstack_get_socket_stats.argtypes = [POINTER(SocketStats)]
        self.lib.zstack_get_socket_stats.restype = c_int32

        self.lib.zstack_get_api_version.argtypes = []
        self.lib.zstack_get_api_version.restype = c_uint32

        self.lib.zstack_get_sdk_version.argtypes = []
        self.lib.zstack_get_sdk_version.restype = c_uint32

        self.lib.zstack_wait_for_shutdown.argtypes = [c_int32]
        self.lib.zstack_wait_for_shutdown.restype = c_int32

        self.lib.zstack_on_shutdown.argtypes = [c_void_p, c_void_p]
        self.lib.zstack_on_shutdown.restype = c_int32

        self.lib.zstack_set_log_level.argtypes = [c_uint32]
        self.lib.zstack_set_log_level.restype = c_int32

        self.lib.zstack_set_max_connections.argtypes = [c_uint32]
        self.lib.zstack_set_max_connections.restype = c_uint32

        self.lib.zstack_set_close_timeout.argtypes = [c_uint32]
        self.lib.zstack_set_close_timeout.restype = c_uint32

        self.lib.zstack_set_poll_timeout.argtypes = [c_int32]
        self.lib.zstack_set_poll_timeout.restype = c_uint32

        # Socket & Connection
        self.lib.zstack_tcp_listen.argtypes = [c_uint16, POINTER(c_uint64)]
        self.lib.zstack_tcp_listen.restype = c_int32

        self.lib.zstack_tcp_accept.argtypes = [c_uint64, POINTER(c_uint64)]
        self.lib.zstack_tcp_accept.restype = c_int32

        self.lib.zstack_tcp_connect.argtypes = [
            c_char_p, c_uint16, POINTER(c_uint64)]
        self.lib.zstack_tcp_connect.restype = c_int32

        self.lib.zstack_conn_close.argtypes = [c_uint64]
        self.lib.zstack_conn_close.restype = c_int32

        # Zero-Copy RX & TX
        self.lib.zstack_recv_zerocopy.argtypes = [
            c_uint64, POINTER(ZlstackBuf)]
        self.lib.zstack_recv_zerocopy.restype = c_int32

        self.lib.zstack_buf_release_slice.argtypes = [POINTER(ZlstackBuf)]
        self.lib.zstack_buf_release_slice.restype = c_int32

        self.lib.zstack_alloc_tx_buf.argtypes = [
            c_uint64, c_uint32, POINTER(ZlstackBuf)]
        self.lib.zstack_alloc_tx_buf.restype = c_int32

        self.lib.zstack_send_commit.argtypes = [c_uint64, POINTER(ZlstackBuf)]
        self.lib.zstack_send_commit.restype = c_int32

        self.lib.zstack_send.argtypes = [c_uint64, c_void_p, c_size_t]
        self.lib.zstack_send.restype = c_int32

        self.lib.zstack_recv.argtypes = [c_uint64, c_void_p, c_size_t]
        self.lib.zstack_recv.restype = c_int32

        # UDP Facade
        self.lib.zstack_udp_bind.argtypes = [c_uint16, POINTER(c_uint64)]
        self.lib.zstack_udp_bind.restype = c_int32

        self.lib.zstack_udp_close.argtypes = [c_uint64]
        self.lib.zstack_udp_close.restype = c_int32

        self.lib.zstack_udp_sendto.argtypes = [
            c_uint64, c_uint32, c_uint16, c_void_p, c_size_t]
        self.lib.zstack_udp_sendto.restype = c_int32

        self.lib.zstack_udp_recvfrom.argtypes = [
            c_uint64, c_void_p, c_size_t, POINTER(c_size_t),
            POINTER(c_uint32), POINTER(c_uint16)]
        self.lib.zstack_udp_recvfrom.restype = c_int32

        # Poller
        self.lib.zstack_poller_create.argtypes = []
        self.lib.zstack_poller_create.restype = c_void_p

        self.lib.zstack_poller_add.argtypes = [
            c_void_p, c_uint64, c_uint32, c_void_p]
        self.lib.zstack_poller_add.restype = c_int32

        self.lib.zstack_poller_mod.argtypes = [
            c_void_p, c_uint64, c_uint32, c_void_p]
        self.lib.zstack_poller_mod.restype = c_int32

        self.lib.zstack_poller_del.argtypes = [c_void_p, c_uint64]
        self.lib.zstack_poller_del.restype = c_int32

        self.lib.zstack_poll_events.argtypes = [
            c_void_p, POINTER(Event), c_int32, c_int32]
        self.lib.zstack_poll_events.restype = c_int32

        self.lib.zstack_poller_destroy.argtypes = [c_void_p]
        self.lib.zstack_poller_destroy.restype = None

    def init(self, workers=1, port=0, max_connections=65536, buffer_size=2048,
             rx_batch_size=64, tx_batch_size=64, close_timeout_ms=10000):
        config = Config(
            workers=workers,
            port=port,
            max_connections=max_connections,
            buffer_size=buffer_size,
            rx_batch_size=rx_batch_size,
            tx_batch_size=tx_batch_size,
            close_timeout_ms=close_timeout_ms,
        )
        return self.lib.zstack_engine_create(byref(config))

    def destroy(self):
        self.lib.zstack_engine_destroy()

    def is_initialized(self):
        return bool(self.lib.zstack_is_initialized())

    def is_running(self):
        return bool(self.lib.zstack_is_running())

    def get_state(self):
        return self.lib.zstack_get_state()

    def get_socket_stats(self):
        stats = SocketStats()
        rc = self.lib.zstack_get_socket_stats(byref(stats))
        if rc != ZLSTACK_SUCCESS:
            raise RuntimeError(f"zstack_get_socket_stats failed: {rc}")
        return stats

    def get_api_version(self):
        return self.lib.zstack_get_api_version()

    def get_sdk_version(self):
        return self.lib.zstack_get_sdk_version()

    def wait_for_shutdown(self, timeout_ms=-1):
        return self.lib.zstack_wait_for_shutdown(timeout_ms)

    def on_shutdown(self, callback):
        # 正确的回调 marshalling：用 CFUNCTYPE 包装 Python 可调用对象，并持有引用防 GC
        # （旧版直接把 Python 对象当 c_void_p 裸传，C 侧无法回调且可能被 GC）。
        if callback is None:
            self._shutdown_cb = None
            return self.lib.zstack_on_shutdown(None, None)

        def _trampoline(user_data):
            callback(None)

        cb = CFUNCTYPE(None, c_void_p)(_trampoline)
        self._shutdown_cb = cb  # 持有引用，防止闭包被 GC 后回调野指针
        return self.lib.zstack_on_shutdown(cb, None)

    def set_log_level(self, level):
        return self.lib.zstack_set_log_level(level)

    def set_max_connections(self, max_conns):
        return self.lib.zstack_set_max_connections(max_conns)

    def set_close_timeout(self, timeout_ms):
        return self.lib.zstack_set_close_timeout(timeout_ms)

    def set_poll_timeout(self, timeout_ms):
        return self.lib.zstack_set_poll_timeout(timeout_ms)

    def signal_shutdown(self):
        self.lib.zstack_signal_shutdown()

    def tcp_listen(self, port):
        handle = c_uint64()
        err = self.lib.zstack_tcp_listen(port, byref(handle))
        return err, handle.value

    def tcp_accept(self, listener):
        conn = c_uint64()
        err = self.lib.zstack_tcp_accept(listener, byref(conn))
        return err, conn.value

    def tcp_connect(self, host, port):
        conn = c_uint64()
        c_host = host.encode('utf-8') if isinstance(host, str) else host
        err = self.lib.zstack_tcp_connect(c_host, port, byref(conn))
        return err, conn.value

    def conn_close(self, conn):
        return self.lib.zstack_conn_close(conn)

    def recv_zerocopy(self, conn):
        buf = ZlstackBuf()
        err = self.lib.zstack_recv_zerocopy(conn, byref(buf))
        if err != ZLSTACK_SUCCESS or not buf.ptr or buf.len == 0:
            if buf.ptr:
                self.lib.zstack_buf_release_slice(byref(buf))
            return err, b""
        data = string_at(buf.ptr, buf.len)
        self.lib.zstack_buf_release_slice(byref(buf))
        return ZLSTACK_SUCCESS, data

    def alloc_tx_buf(self, conn, max_len=2048):
        buf = ZlstackBuf()
        err = self.lib.zstack_alloc_tx_buf(conn, max_len, byref(buf))
        if err != ZLSTACK_SUCCESS:
            return err, None
        return ZLSTACK_SUCCESS, buf

    def send_commit(self, conn, buf):
        return self.lib.zstack_send_commit(conn, byref(buf))

    def send_partial(self, conn, data):
        if isinstance(data, str):
            data = data.encode('utf-8')
        if len(data) == 0:
            return ZLSTACK_SUCCESS, 0
        rc = self.lib.zstack_send(conn, data, len(data))
        if rc < 0:
            return rc, 0
        return ZLSTACK_SUCCESS, rc

    def send(self, conn, data):
        """Return the status. Use send_with_progress to resume an interrupted write."""
        rc, _ = self.send_with_progress(conn, data)
        return rc

    def send_with_progress(self, conn, data):
        """Return (status, bytes_written), including the prefix accepted before failure."""
        if isinstance(data, str):
            data = data.encode('utf-8')
        offset = 0
        while offset < len(data):
            rc, written = self.send_partial(conn, data[offset:])
            if rc != ZLSTACK_SUCCESS:
                return rc, offset
            if written == 0:
                return ZLSTACK_ERROR_CONN_RESET, offset
            offset += written
        return ZLSTACK_SUCCESS, offset

    def recv(self, conn, max_len):
        buf = create_string_buffer(max_len)
        rc = self.lib.zstack_recv(conn, buf, max_len)
        if rc < 0:
            return rc, b""
        return ZLSTACK_SUCCESS, buf.raw[:rc]

    def udp_bind(self, port):
        handle = c_uint64()
        err = self.lib.zstack_udp_bind(port, byref(handle))
        return err, handle.value

    def udp_close(self, handle):
        return self.lib.zstack_udp_close(handle)

    def udp_sendto(self, handle, dst_ip, dst_port, data):
        if isinstance(data, str):
            data = data.encode('utf-8')
        if isinstance(dst_ip, str):
            import socket
            dst_ip = int.from_bytes(socket.inet_aton(dst_ip), 'big')
        c_data = (c_uint8 * len(data)).from_buffer_copy(data)
        return self.lib.zstack_udp_sendto(
            handle, dst_ip, dst_port, c_data, len(data))

    def udp_recvfrom(self, handle, max_len=2048):
        buf = (c_uint8 * max_len)()
        out_len = c_size_t()
        src_ip = c_uint32()
        src_port = c_uint16()
        err = self.lib.zstack_udp_recvfrom(
            handle, buf, max_len, byref(out_len), byref(src_ip), byref(src_port))
        if err != ZLSTACK_SUCCESS:
            return err, b"", 0, 0
        data = bytes(buf[:out_len.value])
        return ZLSTACK_SUCCESS, data, src_ip.value, src_port.value

    def poller_create(self):
        return self.lib.zstack_poller_create()

    def poller_add(self, poller, handle, events):
        return self.lib.zstack_poller_add(poller, handle, events, None)

    def poller_mod(self, poller, handle, events):
        return self.lib.zstack_poller_mod(poller, handle, events, None)

    def poller_del(self, poller, handle):
        return self.lib.zstack_poller_del(poller, handle)

    def poll_events(self, poller, max_events=64, timeout_us=10000):
        events_array = (Event * max_events)()
        n = self.lib.zstack_poll_events(
            poller, events_array, max_events, timeout_us)
        if n < 0:
            return n, []
        return 0, [events_array[i] for i in range(n)]

    def poller_destroy(self, poller):
        if poller:
            self.lib.zstack_poller_destroy(poller)
