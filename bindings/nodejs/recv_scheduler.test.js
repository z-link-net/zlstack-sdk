'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const { RecvScheduler } = require('./recv_scheduler.js');

test('bounds each tick and rotates connections with unread data fairly', () => {
  const scheduler = new RecvScheduler();
  scheduler.schedule('hot-1');
  scheduler.schedule('hot-2');
  scheduler.schedule('later-accept');
  const firstTurn = [];
  assert.equal(scheduler.run((conn) => {
    firstTurn.push(conn);
    return true;
  }, 2), 2);
  assert.deepEqual(firstTurn, ['hot-1', 'hot-2']);

  const secondTurn = [];
  assert.equal(scheduler.run((conn) => {
    secondTurn.push(conn);
    return false;
  }, 1), 1);
  assert.deepEqual(secondTurn, ['later-accept']);
});

test('deduplicates readable notifications and can discard a closed connection', () => {
  const scheduler = new RecvScheduler();
  scheduler.schedule(1);
  scheduler.schedule(1);
  scheduler.discard(1);
  assert.equal(scheduler.run(() => assert.fail('discarded connection was scheduled'), 8), 0);
});
