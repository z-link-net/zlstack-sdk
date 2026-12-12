'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const { SendQueue } = require('./send_queue.js');

test('retains partial suffix on WouldBlock and completes on a later tick', () => {
  const closed = [];
  const fatal = [];
  const queue = new SendQueue((conn) => closed.push(conn), (conn, rc) => fatal.push([conn, rc]));
  const attempts = [
    { rc: 0, bytesWritten: 2 },
    { rc: SendQueue.WOULD_BLOCK, bytesWritten: 0 },
    { rc: 0, bytesWritten: 3 },
  ];
  const chunks = [];
  const send = (data) => {
    chunks.push(data.toString());
    return attempts.shift();
  };

  assert.equal(queue.enqueue(7, Buffer.from('hello'), send), 'blocked');
  assert.equal(queue.flush(7, send), 'drained');
  assert.deepEqual(chunks, ['hello', 'llo', 'llo']);
  assert.deepEqual(closed, []);
  assert.deepEqual(fatal, []);
});

test('defers Connection: close until queued response bytes are accepted', () => {
  const closed = [];
  const queue = new SendQueue((conn) => closed.push(conn), () => assert.fail('unexpected fatal'));
  const replies = [
    { rc: SendQueue.WOULD_BLOCK, bytesWritten: 0 },
    { rc: 0, bytesWritten: 4 },
  ];
  const send = () => replies.shift();

  assert.equal(queue.enqueue(9, Buffer.from('HTTP'), send), 'blocked');
  assert.equal(queue.closeAfterDrain(9, send), 'drained');
  assert.deepEqual(closed, [9]);
});

test('fatal send clears queued data and closes once', () => {
  const closed = [];
  const fatal = [];
  const queue = new SendQueue((conn) => closed.push(conn), (conn, rc) => fatal.push([conn, rc]));
  assert.equal(queue.enqueue(11, Buffer.from('x'), () => ({ rc: -7, bytesWritten: 0 })), 'fatal');
  assert.equal(queue.flush(11, () => assert.fail('fatal queue must be removed')), 'drained');
  assert.deepEqual(fatal, [[11, -7]]);
  assert.deepEqual(closed, []);
});

test('zero progress with success rc fails closed instead of spinning', () => {
  const fatal = [];
  const queue = new SendQueue(() => assert.fail('unexpected graceful close'), (conn, rc) => fatal.push([conn, rc]));
  let calls = 0;
  assert.equal(queue.enqueue(13, Buffer.from('x'), () => {
    calls++;
    return { rc: 0, bytesWritten: 0 };
  }), 'fatal');
  assert.equal(calls, 1);
  assert.deepEqual(fatal, [[13, 0]]);
});

test('sendWithProgress preserves the committed prefix on backpressure', () => {
  const zlstack = require('./zlstack');
  const sdk = Object.create(zlstack.Zlstack.prototype);
  const calls = [];
  sdk.fn = { send: (_, data) => {
    calls.push(data.toString());
    return calls.length === 2 ? -1 : 3;
  } };
  const payload = Buffer.from('abcdef');
  const result = sdk.sendWithProgress(1, payload);
  assert.deepEqual(result, { rc: -1, bytesWritten: 3 });
  assert.deepEqual(sdk.sendWithProgress(1, payload.subarray(result.bytesWritten)), { rc: 0, bytesWritten: 3 });
  assert.deepEqual(calls, ['abcdef', 'def', 'def']);
});
