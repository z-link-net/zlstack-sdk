#!/usr/bin/env node
/**
 * zlstack Node.js UDP Echo Server Example
 * Demonstrates high-performance zero-copy userspace UDP networking in Node.js via Koffi FFI.
 * Supports configuration via config.json, CLI arguments, and environment variables.
 */

const fs = require('fs');
const path = require('path');
const { Zlstack, constants } = require('../zlstack.js');

function loadConfig() {
  const cfg = {
    port: 8080,
    udp_port: 9000,
    workers: 1
  };

  let customConfigPath = null;
  for (let i = 2; i < process.argv.length; i++) {
    const arg = process.argv[i];
    if (arg === '-c' || arg === '--config') {
      customConfigPath = process.argv[++i];
    } else if (arg.endsWith('.json')) {
      customConfigPath = arg;
    } else if (/^\d+$/.test(arg)) {
      cfg.udp_port = parseInt(arg, 10);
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
        if (data.udp_port) cfg.udp_port = data.udp_port;
        if (data.workers) cfg.workers = data.workers;
        loadedFrom = p;
        break;
      } catch (e) {
        console.warn(`[WARN] Failed to parse config from ${p}:`, e.message);
      }
    }
  }

  if (process.env.UDP_PORT) cfg.udp_port = parseInt(process.env.UDP_PORT, 10);
  if (process.env.PORT && !process.env.UDP_PORT) cfg.udp_port = parseInt(process.env.PORT, 10);

  if (loadedFrom) {
    console.log(`[CONFIG] Loaded settings from: ${loadedFrom}`);
  } else {
    console.log('[CONFIG] Using default configuration');
  }

  return cfg;
}

const cfg = loadConfig();
let shuttingDown = false;

console.log('=====================================================');
console.log('  zlstack-sdk Node.js UDP Echo Server Demo');
console.log(`  UDP Port: ${cfg.udp_port} | Poller + Zero-Copy SHM UDP Ring`);
console.log('=====================================================');

const zl = new Zlstack();
const initRc = zl.init({ workers: cfg.workers, port: 0 });
if (initRc !== constants.ZLSTACK_SUCCESS) {
  console.error(`[ERROR] Failed to initialize zlstack engine: rc=${initRc}`);
  process.exit(1);
}

const { rc: bindRc, handle: udpHandle } = zl.udpBind(cfg.udp_port);
if (bindRc !== constants.ZLSTACK_SUCCESS) {
  console.error(`[ERROR] Failed to bind UDP port ${cfg.udp_port}: rc=${bindRc}`);
  zl.destroy();
  process.exit(1);
}

const poller = zl.pollerCreate();
if (!poller) {
  console.error('[ERROR] Failed to create poller');
  zl.udpClose(udpHandle);
  zl.destroy();
  process.exit(1);
}

zl.pollerAdd(poller, udpHandle, constants.EVENT_UDP_RECV_READY);
console.log(`[INFO] UDP Server bound to port ${cfg.udp_port} (handle: 0x${udpHandle.toString(16)}). Ready.`);

let totalPkts = 0;
let totalBytes = 0;

function cleanup() {
  if (shuttingDown) return;
  shuttingDown = true;
  console.log(`\n[INFO] Shutting down Node.js UDP Echo Server... Total: ${totalPkts} pkts, ${totalBytes} bytes`);
  zl.pollerDel(poller, udpHandle);
  zl.pollerDestroy(poller);
  zl.udpClose(udpHandle);
  zl.signalShutdown();
  zl.destroy();
  console.log('[INFO] Clean shutdown complete.');
  process.exit(0);
}

process.on('SIGINT', cleanup);
process.on('SIGTERM', cleanup);

function tick() {
  if (shuttingDown) return;

  const { rc, events } = zl.pollEvents(poller, 64, 2000);
  if (rc === constants.ZLSTACK_SUCCESS && events && events.length > 0) {
    for (let i = 0; i < events.length; i++) {
      const ev = events[i];
      if (ev.event_type === constants.EVENT_UDP_RECV_READY) {
        while (true) {
          const res = zl.udpRecvFrom(udpHandle, 2048);
          if (!res || res.rc !== constants.ZLSTACK_SUCCESS || !res.packet) {
            break;
          }
          const { data, srcIp, srcPort } = res.packet;
          totalPkts++;
          totalBytes += data.length;

          // Echo back datagram
          zl.udpSendTo(udpHandle, srcIp, srcPort, data);

          if (totalPkts % 10000 === 0) {
            console.log(`[STATS] Processed ${totalPkts} UDP datagrams (last from ${srcIp}:${srcPort})`);
          }
        }
      }
    }
  }

  setImmediate(tick);
}

// Start cooperative event loop
tick();
