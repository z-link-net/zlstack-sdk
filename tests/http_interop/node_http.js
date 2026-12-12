const http = require('http');
const https = require('https');
const http2 = require('http2');

const [proto, target] = process.argv.slice(2);
const u = new URL(target);

function report(status, version, started, bytes) {
  const us = Math.round(Number((process.hrtime.bigint() - started) / 1000n));
  console.log(status, version, us, bytes);
  process.exit(0);
}

if (proto === 'h1') {
  const mod = u.protocol === 'https:' ? https : http;
  const started = process.hrtime.bigint();
  let bytes = 0;
  mod.get(target, { rejectUnauthorized: false, ecdhCurve: 'X25519' }, (res) => {
    res.on('data', (chunk) => { bytes += chunk.length; });
    res.on('end', () => report(res.statusCode, res.httpVersion, started, bytes));
  }).on('error', (e) => { console.error(e.message); process.exit(1); });
} else if (proto === 'h2') {
  const client = http2.connect(target, { rejectUnauthorized: false, ecdhCurve: 'X25519' });
  const started = process.hrtime.bigint();
  let bytes = 0;
  const req = client.request({ ':path': u.pathname || '/' });
  req.on('data', (chunk) => { bytes += chunk.length; });
  req.on('response', (h) => { req.status = h[':status']; });
  req.on('end', () => { report(req.status, '2.0', started, bytes); client.close(); });
  req.on('error', (e) => { console.error(e.message); process.exit(1); });
  req.end();
} else {
  console.error('unsupported: node has no built-in HTTP/3 client');
  process.exit(3);
}
