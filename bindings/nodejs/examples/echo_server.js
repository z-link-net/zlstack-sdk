#!/usr/bin/env node
/**
 * zlstack Node.js TCP/HTTP Echo Server Example
 * Demonstrates high-performance zero-copy userspace networking in Node.js via Koffi FFI.
 * Supports configuration via config.json, CLI arguments, and environment variables.
 */

const fs = require('fs');
const path = require('path');
const { Zlstack, constants } = require('../zlstack.js');
const { parseGetRequests } = require('../http_parser.js');
const { SendQueue } = require('../send_queue.js');
const { RecvScheduler } = require('../recv_scheduler.js');

function loadConfig() {
  const cfg = {
    port: 8083,
    udp_port: 9000,
    workers: 1,
    tls: {
      enabled: false,
      cert_file: 'certs/server.crt',
      key_file: 'certs/server.key'
    }
  };

  let customConfigPath = null;
  for (let i = 2; i < process.argv.length; i++) {
    const arg = process.argv[i];
    if (arg === '-c' || arg === '--config') {
      customConfigPath = process.argv[++i];
    } else if (arg.endsWith('.json')) {
      customConfigPath = arg;
    } else if (/^\d+$/.test(arg)) {
      cfg.port = parseInt(arg, 10);
    }
  }

  const candidatePaths = [
    customConfigPath,
    process.env.CONFIG_FILE,
    path.join(process.cwd(), 'config.json'),
    path.join(__dirname, 'config.json'),
    path.join(__dirname, '../config.json'),
    path.join(__dirname, '../../config.json'),
    path.join(__dirname, '../../../config.json')
  ].filter(Boolean);

  let loadedFrom = null;
  for (const p of candidatePaths) {
    if (fs.existsSync(p)) {
      try {
        const data = JSON.parse(fs.readFileSync(p, 'utf8'));
        if (data.port) cfg.port = data.port;
        if (data.udp_port) cfg.udp_port = data.udp_port;
        if (data.workers) cfg.workers = data.workers;
        if (data.tls) Object.assign(cfg.tls, data.tls);
        loadedFrom = p;
        break;
      } catch (e) {
        console.warn(`[WARN] Failed to parse config from ${p}:`, e.message);
      }
    }
  }

  if (process.env.PORT) cfg.port = parseInt(process.env.PORT, 10);
  if (process.env.TLS_ENABLED) cfg.tls.enabled = (process.env.TLS_ENABLED === 'true' || process.env.TLS_ENABLED === '1');
  if (process.env.CERT_FILE) cfg.tls.cert_file = process.env.CERT_FILE;
  if (process.env.KEY_FILE) cfg.tls.key_file = process.env.KEY_FILE;

  if (loadedFrom) {
    console.log(`[CONFIG] Loaded settings from: ${loadedFrom}`);
  } else {
    console.log('[CONFIG] Using default configuration');
  }

  return cfg;
}

const cfg = loadConfig();
const nodeDiag = process.env.ZLSTACK_NODE_DIAG === '1';
let shuttingDown = false;

console.log('=====================================================');
console.log('  zlstack-sdk Node.js TCP/HTTP Server Demo');
console.log(`  Port: ${cfg.port} | Poller + Zero-Copy SHM Ring`);
console.log(`  TLS Enabled: ${cfg.tls.enabled}`);
console.log('=====================================================');

const zl = new Zlstack();
const initRc = zl.init({ workers: cfg.workers, port: 0 });
if (initRc !== constants.ZLSTACK_SUCCESS) {
  console.error(`[ERROR] Failed to initialize zlstack engine: rc=${initRc}`);
  process.exit(1);
}

const { rc: listenRc, listener } = zl.tcpListen(cfg.port);
if (listenRc !== constants.ZLSTACK_SUCCESS) {
  console.error(`[ERROR] Failed to listen on port ${cfg.port}: rc=${listenRc}`);
  zl.destroy();
  process.exit(1);
}

const poller = zl.pollerCreate();
if (!poller) {
  console.error('[ERROR] Failed to create poller');
  zl.destroy();
  process.exit(1);
}

zl.pollerAdd(poller, listener, constants.EVENT_ACCEPT_READY);
console.log(`[INFO] Server listening on port ${cfg.port}. Ready for requests.`);

const activeConns = new Set();
const pendingRequests = new Map();
const recvScheduler = new RecvScheduler();
const RECV_READ_BUDGET = 4;
const RECV_CONNECTION_BUDGET = 32;
function diag(message) {
  if (nodeDiag) console.error(`[NODE_DIAG] at_ms=${Date.now()} ${message}`);
}

const sendQueue = new SendQueue(
  (conn) => {
    recvScheduler.discard(conn);
    diag(`local-close conn=${conn} reason=send-drained-close`);
    activeConns.delete(conn);
    pendingRequests.delete(conn);
    zl.pollerDel(poller, conn);
    zl.connClose(conn);
  },
  (conn, rc) => {
    recvScheduler.discard(conn);
    console.error(`[WARN] Send failed for conn=${conn}: rc=${rc}`);
    diag(`local-close conn=${conn} reason=send-fatal rc=${rc}`);
    activeConns.delete(conn);
    pendingRequests.delete(conn);
    zl.pollerDel(poller, conn);
    zl.connClose(conn);
  }
);
let totalRequests = 0;
let totalBytes = 0;

const httpResponse = Buffer.from(
  'HTTP/1.1 200 OK\r\n' +
  'Content-Type: text/plain\r\n' +
  'Content-Length: 24\r\n' +
  'Connection: keep-alive\r\n' +
  '\r\n' +
  'Hello from zlstack-sdk!\n'
);

const httpResponseClose = Buffer.from(
  'HTTP/1.1 200 OK\r\n' +
  'Content-Type: text/plain\r\n' +
  'Content-Length: 24\r\n' +
  'Connection: close\r\n' +
  '\r\n' +
  'Hello from zlstack-sdk!\n'
);

function cleanup() {
  if (shuttingDown) return;
  shuttingDown = true;
  console.log(`\n[INFO] Shutting down Node.js TCP/HTTP Server... Total reqs: ${totalRequests}`);
  for (const conn of activeConns) {
    zl.pollerDel(poller, conn);
    zl.connClose(conn);
  }
  zl.pollerDestroy(poller);
  zl.signalShutdown();
  zl.destroy();
  console.log('[INFO] Clean shutdown complete.');
  process.exit(0);
}

function sendPartial(conn, data) {
  return zl.sendPartial(conn, data);
}

function queueSend(conn, data, closeAfterDrain = false) {
  sendQueue.enqueue(conn, data, (remaining) => sendPartial(conn, remaining), closeAfterDrain);
}

process.on('SIGINT', cleanup);
process.on('SIGTERM', cleanup);

function handleRecv(conn) {
  let reads = 0;
  for (; reads < RECV_READ_BUDGET; reads++) {
    const { rc: recvRc, data } = zl.recvZeroCopy(conn);
    if (recvRc !== constants.ZLSTACK_SUCCESS || !data || data.length === 0) {
      if (recvRc !== constants.ZLSTACK_SUCCESS && recvRc !== constants.ZLSTACK_ERROR_WOULD_BLOCK) {
        console.error(`[WARN] Receive failed for conn=${conn}: rc=${recvRc}`);
        activeConns.delete(conn);
        recvScheduler.discard(conn);
        sendQueue.delete(conn);
        pendingRequests.delete(conn);
        zl.pollerDel(poller, conn);
        zl.connClose(conn);
      }
      break;
    }
    totalBytes += data.length;
    const buffered = pendingRequests.get(conn);
    const requestBytes = buffered ? Buffer.concat([buffered, data]) : Buffer.from(data);
    const parsed = parseGetRequests(requestBytes);
    if (!parsed.isHttp) {
      pendingRequests.delete(conn);
      totalRequests++;
      queueSend(conn, requestBytes);
    } else {
      for (const request of parsed.requests) {
        totalRequests++;
        queueSend(conn, request.isClose ? httpResponseClose : httpResponse, request.isClose);
        if (request.isClose) {
          diag(`request-close conn=${conn}`);
          pendingRequests.delete(conn);
          break;
        }
      }
      if (parsed.remainder.length > 0 && activeConns.has(conn)) {
        pendingRequests.set(conn, parsed.remainder);
      } else {
        pendingRequests.delete(conn);
      }
    }

    if (totalRequests % 10000 === 0) {
      console.log(`[STATS] Processed ${totalRequests} requests, active conns: ${activeConns.size}`);
    }
  }
  return reads === RECV_READ_BUDGET && activeConns.has(conn) && !shuttingDown;
}

function tick() {
  if (shuttingDown) return;

  // WouldBlock has no send-ready event in this example's poller registration;
  // retry queued suffixes each tick so a peer waiting for a response can progress.
  for (const conn of sendQueue.pendingConnections()) {
    sendQueue.flush(conn, (remaining) => sendPartial(conn, remaining));
  }

  const { rc, events } = zl.pollEvents(poller, 64, 1000);
  if (rc === constants.ZLSTACK_SUCCESS && events && events.length > 0) {
    for (let i = 0; i < events.length; i++) {
      const ev = events[i];

      // 1. New TCP connection ready to accept
      if (ev.event_type === constants.EVENT_ACCEPT_READY) {
        // A non-zero listener_id_lo32 marks a connection already accepted by
        // pollEvents. Empty notifications carry a listener handle; ignore them.
        if (ev.listener_id_lo32 !== 0) {
          const conn = ev.conn_id;
          activeConns.add(conn);
          const addRc = zl.pollerAdd(
            poller,
            conn,
            constants.EVENT_RECV_READY | constants.EVENT_CLOSED | constants.EVENT_ERROR
          );
          diag(`accept conn=${conn} listener_lo32=${ev.listener_id_lo32} poller_add_rc=${addRc} active=${activeConns.size}`);
          recvScheduler.schedule(conn);
        } else {
          diag(`accept-empty listener_handle=${ev.conn_id} listener_lo32=0`);
        }
      }

      // 2. Data ready to receive on existing connection
      else if (ev.event_type === constants.EVENT_RECV_READY) {
        sendQueue.flush(ev.conn_id, (remaining) => sendPartial(ev.conn_id, remaining));
        recvScheduler.schedule(ev.conn_id);
      }

      // 3. Connection closed or error
      else if (
        ev.event_type === constants.EVENT_CLOSED ||
        ev.event_type === constants.EVENT_ERROR ||
        ev.event_type === constants.EVENT_RESET
      ) {
        const conn = ev.conn_id;
        const eventName = ev.event_type === constants.EVENT_CLOSED ? 'closed' :
          ev.event_type === constants.EVENT_RESET ? 'reset' : 'error';
        diag(`${eventName} conn=${conn} active_before=${activeConns.has(conn)}`);
        activeConns.delete(conn);
        recvScheduler.discard(conn);
        sendQueue.delete(conn);
        pendingRequests.delete(conn);
        zl.pollerDel(poller, conn);
        zl.connClose(conn);
      }
    }
  }

  recvScheduler.run((conn) => handleRecv(conn), RECV_CONNECTION_BUDGET);

  setImmediate(tick);
}

// Start cooperative event loop
tick();
