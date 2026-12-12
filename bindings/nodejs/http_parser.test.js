'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const { parseGetRequests } = require('./http_parser.js');

test('buffers a split GET request until the header terminator arrives', () => {
  const first = parseGetRequests(Buffer.from('GE'));
  assert.equal(first.isHttp, true);
  assert.equal(first.requests.length, 0);
  assert.equal(first.remainder.toString(), 'GE');

  const second = parseGetRequests(Buffer.from('GET / HTTP/1.1\r\nHost: x\r\n\r\n'));
  assert.equal(second.requests.length, 1);
  assert.equal(second.remainder.length, 0);
});

test('extracts merged requests and preserves an incomplete suffix', () => {
  const input = Buffer.from(
    'GET /a HTTP/1.1\r\nHost: x\r\n\r\n' +
    'GET /b HTTP/1.1\r\nConnection: close\r\n\r\n' +
    'GET /partial'
  );
  const parsed = parseGetRequests(input);
  assert.deepEqual(parsed.requests, [{ isClose: false }, { isClose: true }]);
  assert.equal(parsed.remainder.toString(), 'GET /partial');
});
