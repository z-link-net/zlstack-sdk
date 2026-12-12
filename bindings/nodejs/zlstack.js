/**
 * zlstack Node.js Binding (Powered by Koffi FFI)
 * Zero-copy userspace TCP & UDP networking library for Node.js
 */

const koffi = require('koffi');
const path = require('path');

// ============================================================================
// 1. ABI Constants (generated from zlstack-abi/contract/zlstack-contract.json)
// ============================================================================
const {
  ZLSTACK_SUCCESS,
  ZLSTACK_CONFIG_NOT_SUPPORTED,
  ZLSTACK_ERROR_WOULD_BLOCK,
  ZLSTACK_ERROR_BAD_FD,
  ZLSTACK_ERROR_NO_MEMORY,
  ZLSTACK_ERROR_INVALID,
  ZLSTACK_ERROR_NOT_SUPPORTED,
  ZLSTACK_ERROR_BACKEND_UNAVAILABLE,
  ZLSTACK_ERROR_CONN_RESET,
  ZLSTACK_ERROR_TIMED_OUT,
  ZLSTACK_ERROR_CONN_REFUSED,
  ZLSTACK_ERROR_ADDR_IN_USE,
  ZLSTACK_ERROR_CLOSED,
  ZLSTACK_ERROR_BUFFER_TOO_SMALL,
  ZLSTACK_ERROR_DNS_NOT_CONFIGURED,
  ZLSTACK_ERROR_UNKNOWN,
  EVENT_ACCEPT_READY,
  EVENT_RECV_READY,
  EVENT_SEND_READY,
  EVENT_CLOSED,
  EVENT_ERROR,
  EVENT_CONNECTED,
  EVENT_UDP_RECV_READY,
  EVENT_RESET,
} = require('./zlstack_contract.js');

// ============================================================================
// 2. Struct Definitions
// ============================================================================
const Config = koffi.struct('zlstack_config_t', {
  workers: 'uint16_t',
  port: 'uint16_t',
  max_connections: 'uint32_t',
  buffer_size: 'uint32_t',
  rx_batch_size: 'uint32_t',
  tx_batch_size: 'uint32_t',
  close_timeout_ms: 'uint32_t',
  reserved0: 'uint64_t',
  reserved1: 'uint64_t',
  reserved2: 'uint64_t',
  reserved3: 'uint64_t'
});

const Event = koffi.struct('zlstack_event_t', {
  event_type: 'int32_t',
  listener_id_lo32: 'uint32_t',
  conn_id: 'uint64_t',
  data_len: 'size_t',
  data: 'void*',
  reserved0: 'uint64_t',
  reserved1: 'uint64_t',
  reserved2: 'uint64_t',
  reserved3: 'uint64_t'
});

const SocketStats = koffi.struct('zstack_socket_stats_t', {
  struct_size: 'uint32_t',
  version: 'uint32_t',
  tx_partial_writes: 'uint64_t',
  accept_from_control_ring: 'uint64_t',
  accept_from_shm_ring: 'uint64_t',
  accept_from_uds: 'uint64_t'
});

const ZlstackBuf = koffi.struct('zlstack_buf_t', {
  ptr: 'void*',
  len: 'uint32_t',
  capacity: 'uint32_t',
  lease_id: 'uint64_t',
  flags: 'uint32_t',
  reserved: 'uint32_t'
});

// ============================================================================
// 3. Helper Functions
// ============================================================================
function ipToInt(ipStr) {
  if (typeof ipStr === 'number') return ipStr >>> 0;
  const parts = ipStr.split('.').map(Number);
  return (((parts[0] << 24) | (parts[1] << 16) | (parts[2] << 8) | parts[3]) >>> 0);
}

function intToIp(ipInt) {
  return [
    (ipInt >>> 24) & 0xff,
    (ipInt >>> 16) & 0xff,
    (ipInt >>> 8) & 0xff,
    ipInt & 0xff
  ].join('.');
}

// ============================================================================
// 4. Zlstack Engine Facade
// ============================================================================
const defaultLibPath = path.join(__dirname, '../../zig-out/lib/libzlstack_sdk.so');

class Zlstack {
  constructor(customLibPath) {
    const libPath = customLibPath || defaultLibPath;
    this.lib = koffi.load(libPath);
    this._bindFunctions();
  }

  _bindFunctions() {
    this.fn = {
      engine_create: this.lib.func('int32_t zstack_engine_create(zlstack_config_t *config)'),
      engine_destroy: this.lib.func('void zstack_engine_destroy()'),
      is_initialized: this.lib.func('uint8_t zstack_is_initialized()'),
      is_running: this.lib.func('uint8_t zstack_is_running()'),
      get_state: this.lib.func('uint32_t zstack_get_state()'),
      get_socket_stats: this.lib.func('int32_t zstack_get_socket_stats(_Out_ zstack_socket_stats_t *out)'),
      get_api_version: this.lib.func('uint32_t zstack_get_api_version()'),
      get_sdk_version: this.lib.func('uint32_t zstack_get_sdk_version()'),
      signal_shutdown: this.lib.func('void zstack_signal_shutdown()'),
      wait_for_shutdown: this.lib.func('int32_t zstack_wait_for_shutdown(int32_t timeout_ms)'),
      set_log_level: this.lib.func('int32_t zstack_set_log_level(uint32_t level)'),
      set_max_connections: this.lib.func('uint32_t zstack_set_max_connections(uint32_t max_conns)'),
      set_close_timeout: this.lib.func('uint32_t zstack_set_close_timeout(uint32_t timeout_ms)'),
      set_poll_timeout: this.lib.func('uint32_t zstack_set_poll_timeout(int32_t timeout_ms)'),

      tcp_listen: this.lib.func('int32_t zstack_tcp_listen(uint16_t port, _Out_ uint64_t *out_listener)'),
      tcp_accept: this.lib.func('int32_t zstack_tcp_accept(uint64_t listener, _Out_ uint64_t *out_conn)'),
      tcp_connect: this.lib.func('int32_t zstack_tcp_connect(const char *host, uint16_t port, _Out_ uint64_t *out_conn)'),
      conn_close: this.lib.func('int32_t zstack_conn_close(uint64_t conn)'),

      recv_zerocopy: this.lib.func('int32_t zstack_recv_zerocopy(uint64_t conn, _Out_ zlstack_buf_t *out_buf)'),
      buf_release_slice: this.lib.func('int32_t zstack_buf_release_slice(zlstack_buf_t *buf)'),
      alloc_tx_buf: this.lib.func('int32_t zstack_alloc_tx_buf(uint64_t conn, uint32_t max_len, _Out_ zlstack_buf_t *out_buf)'),
      send_commit: this.lib.func('int32_t zstack_send_commit(uint64_t conn, const zlstack_buf_t *buf)'),
      send: this.lib.func('int32_t zstack_send(uint64_t conn, const void *data, size_t len)'),
      recv: this.lib.func('int32_t zstack_recv(uint64_t conn, void *buf, size_t max_len)'),

      udp_bind: this.lib.func('int32_t zstack_udp_bind(uint16_t port, _Out_ uint64_t *out_handle)'),
      udp_close: this.lib.func('int32_t zstack_udp_close(uint64_t handle)'),
      udp_sendto: this.lib.func('int32_t zstack_udp_sendto(uint64_t handle, uint32_t dst_ip, uint16_t dst_port, const void *data, size_t len)'),
      udp_recvfrom: this.lib.func('int32_t zstack_udp_recvfrom(uint64_t handle, void *buf, size_t max_len, _Out_ size_t *out_len, _Out_ uint32_t *out_src_ip, _Out_ uint16_t *out_src_port)'),

      poller_create: this.lib.func('void* zstack_poller_create()'),
      poller_add: this.lib.func('int32_t zstack_poller_add(void *poller, uint64_t handle, uint32_t events, void *user_data)'),
      poller_mod: this.lib.func('int32_t zstack_poller_mod(void *poller, uint64_t handle, uint32_t events, void *user_data)'),
      poller_del: this.lib.func('int32_t zstack_poller_del(void *poller, uint64_t handle)'),
      poll_events: this.lib.func('int32_t zstack_poll_events(void *poller, _Out_ zlstack_event_t *events, int32_t max_events, int32_t timeout_us)'),
      poller_destroy: this.lib.func('void zstack_poller_destroy(void *poller)')
    };
  }

  init(options = {}) {
    const config = {
      workers: options.workers || 1,
      port: options.port || 0,
      max_connections: options.max_connections || 65536,
      buffer_size: options.buffer_size || 2048,
      rx_batch_size: options.rx_batch_size || 64,
      tx_batch_size: options.tx_batch_size || 64,
      close_timeout_ms: options.close_timeout_ms || 10000,
      reserved0: 0n,
      reserved1: 0n,
      reserved2: 0n,
      reserved3: 0n
    };
    return this.fn.engine_create(config);
  }

  destroy() {
    this.fn.engine_destroy();
  }

  isRunning() {
    return Boolean(this.fn.is_running());
  }

  isInitialized() {
    return Boolean(this.fn.is_initialized());
  }

  getState() {
    return this.fn.get_state();
  }

  getSocketStats() {
    const stats = {};
    const rc = this.fn.get_socket_stats(stats);
    if (rc !== ZLSTACK_SUCCESS) {
      throw new Error(`zstack_get_socket_stats failed: ${rc}`);
    }
    return stats;
  }

  getApiVersion() {
    return this.fn.get_api_version();
  }

  getSdkVersion() {
    return this.fn.get_sdk_version();
  }

  waitForShutdown(timeoutMs = -1) {
    return this.fn.wait_for_shutdown(timeoutMs);
  }

  setLogLevel(level) {
    return this.fn.set_log_level(level);
  }

  // Daemon-owned: returns ZLSTACK_CONFIG_NOT_SUPPORTED (0xFFFFFFFF).
  setMaxConnections(maxConns) {
    return this.fn.set_max_connections(maxConns);
  }

  // Daemon-owned: returns ZLSTACK_CONFIG_NOT_SUPPORTED (0xFFFFFFFF).
  setCloseTimeout(timeoutMs) {
    return this.fn.set_close_timeout(timeoutMs);
  }

  // SDK-local default for poll_events(timeout_us < 0); returns old value.
  setPollTimeout(timeoutMs) {
    return this.fn.set_poll_timeout(timeoutMs);
  }

  signalShutdown() {
    this.fn.signal_shutdown();
  }

  tcpListen(port) {
    const outListener = [0n];
    const rc = this.fn.tcp_listen(port, outListener);
    return { rc, listener: outListener[0] };
  }

  tcpAccept(listener) {
    const outConn = [0n];
    const rc = this.fn.tcp_accept(listener, outConn);
    return { rc, conn: outConn[0] };
  }

  tcpConnect(host, port) {
    const outConn = [0n];
    const rc = this.fn.tcp_connect(host, port, outConn);
    return { rc, conn: outConn[0] };
  }

  connClose(conn) {
    return this.fn.conn_close(conn);
  }

  recvZeroCopy(conn) {
    const buf = {};
    const rc = this.fn.recv_zerocopy(conn, buf);
    if (rc !== ZLSTACK_SUCCESS || !buf.ptr || buf.len === 0) {
      if (buf.ptr) {
        this.fn.buf_release_slice(buf);
      }
      return { rc, data: null };
    }
    const data = Buffer.from(koffi.decode(buf.ptr, 'uint8_t', buf.len));
    this.fn.buf_release_slice(buf);
    return { rc: ZLSTACK_SUCCESS, data };
  }

  allocTxBuf(conn, maxLen = 2048) {
    const buf = {};
    const rc = this.fn.alloc_tx_buf(conn, maxLen, buf);
    if (rc !== ZLSTACK_SUCCESS) {
      return { rc, buf: null };
    }
    return { rc: ZLSTACK_SUCCESS, buf };
  }

  sendCommit(conn, buf) {
    return this.fn.send_commit(conn, buf);
  }

  sendPartial(conn, data) {
    if (typeof data === 'string') {
      data = Buffer.from(data, 'utf8');
    } else if (!Buffer.isBuffer(data)) {
      data = Buffer.from(data);
    }
    const totalLen = data.length;
    if (totalLen === 0) return { rc: ZLSTACK_SUCCESS, bytesWritten: 0 };
    const rc = this.fn.send(conn, data, totalLen);
    if (rc < 0) return { rc, bytesWritten: 0 };
    return { rc: ZLSTACK_SUCCESS, bytesWritten: rc };
  }

  send(conn, data) {
    return this.sendWithProgress(conn, data).rc;
  }

  // Report the committed prefix even when a later send fails.
  sendWithProgress(conn, data) {
    if (!Buffer.isBuffer(data)) data = Buffer.from(data);
    let offset = 0;
    while (offset < data.length) {
      const { rc, bytesWritten } = this.sendPartial(conn, data.subarray(offset));
      if (rc !== ZLSTACK_SUCCESS) return { rc, bytesWritten: offset };
      if (bytesWritten === 0) return { rc: ZLSTACK_ERROR_CONN_RESET, bytesWritten: offset };
      offset += bytesWritten;
    }
    return { rc: ZLSTACK_SUCCESS, bytesWritten: offset };
  }

  udpBind(port) {
    const outHandle = [0n];
    const rc = this.fn.udp_bind(port, outHandle);
    return { rc, handle: outHandle[0] };
  }

  udpClose(handle) {
    return this.fn.udp_close(handle);
  }

  udpSendTo(handle, dstIp, dstPort, data) {
    if (typeof data === 'string') {
      data = Buffer.from(data, 'utf8');
    } else if (!Buffer.isBuffer(data)) {
      data = Buffer.from(data);
    }
    const ipInt = ipToInt(dstIp);
    return this.fn.udp_sendto(handle, ipInt, dstPort, data, data.length);
  }

  udpRecvFrom(handle, maxLen = 2048) {
    const buf = Buffer.alloc(maxLen);
    const outLen = [0];
    const srcIp = [0];
    const srcPort = [0];
    const rc = this.fn.udp_recvfrom(handle, buf, maxLen, outLen, srcIp, srcPort);
    if (rc !== ZLSTACK_SUCCESS) {
      return { rc, packet: null };
    }
    const len = outLen[0];
    const ipInt = srcIp[0];
    return {
      rc: ZLSTACK_SUCCESS,
      packet: {
        data: buf.subarray(0, len),
        srcIp: intToIp(ipInt),
        srcIpInt: ipInt,
        srcPort: srcPort[0]
      }
    };
  }

  pollerCreate() {
    return this.fn.poller_create();
  }

  pollerAdd(poller, handle, events, userData = null) {
    return this.fn.poller_add(poller, handle, events, userData);
  }

  pollerMod(poller, handle, events, userData = null) {
    return this.fn.poller_mod(poller, handle, events, userData);
  }

  pollerDel(poller, handle) {
    return this.fn.poller_del(poller, handle);
  }

  pollEvents(poller, maxEvents = 64, timeoutUs = 10000) {
    const events = new Array(maxEvents).fill(null).map(() => ({}));
    const n = this.fn.poll_events(poller, events, maxEvents, timeoutUs);
    if (n < 0) {
      return { rc: n, events: [] };
    }
    return { rc: ZLSTACK_SUCCESS, events: events.slice(0, n) };
  }

  pollerDestroy(poller) {
    if (poller) {
      this.fn.poller_destroy(poller);
    }
  }
}

module.exports = {
  Zlstack,
  ipToInt,
  intToIp,
  constants: {
    ZLSTACK_SUCCESS,
    ZLSTACK_ERROR_WOULD_BLOCK,
    ZLSTACK_ERROR_BAD_FD,
    ZLSTACK_ERROR_NO_MEMORY,
    ZLSTACK_ERROR_INVALID,
    ZLSTACK_ERROR_NOT_SUPPORTED,
    ZLSTACK_ERROR_BACKEND_UNAVAILABLE,
    ZLSTACK_ERROR_CONN_RESET,
    ZLSTACK_ERROR_TIMED_OUT,
    ZLSTACK_ERROR_CONN_REFUSED,
    ZLSTACK_ERROR_ADDR_IN_USE,
    ZLSTACK_ERROR_CLOSED,
    ZLSTACK_ERROR_BUFFER_TOO_SMALL,
    ZLSTACK_ERROR_UNKNOWN,

    EVENT_ACCEPT_READY,
    EVENT_RECV_READY,
    EVENT_SEND_READY,
    EVENT_CLOSED,
    EVENT_ERROR,
    EVENT_CONNECTED,
    EVENT_UDP_RECV_READY,
    EVENT_RESET
  }
};
