'use strict';

class SendQueue {
  constructor(onClosed, onFatal) {
    this.queues = new Map();
    this.onClosed = onClosed;
    this.onFatal = onFatal;
  }

  enqueue(conn, data, sendPartial, closeAfterDrain = false) {
    let state = this.queues.get(conn);
    if (!state) {
      state = { items: [], closeAfterDrain: false };
      this.queues.set(conn, state);
    }
    state.items.push({ data: Buffer.from(data), offset: 0 });
    if (closeAfterDrain) state.closeAfterDrain = true;
    return this.flush(conn, sendPartial);
  }

  closeAfterDrain(conn, sendPartial) {
    let state = this.queues.get(conn);
    if (!state) {
      state = { items: [], closeAfterDrain: true };
      this.queues.set(conn, state);
    }
    state.closeAfterDrain = true;
    return this.flush(conn, sendPartial);
  }

  flush(conn, sendPartial) {
    const state = this.queues.get(conn);
    if (!state) return 'drained';

    while (state.items.length > 0) {
      const item = state.items[0];
      const { rc, bytesWritten } = sendPartial(item.data.subarray(item.offset));
      if (bytesWritten > 0) item.offset += bytesWritten;
      if (item.offset === item.data.length) {
        state.items.shift();
        continue;
      }
      // Any progress, including a partial positive write, is retried immediately.
      if (bytesWritten > 0) continue;
      if (rc === SendQueue.WOULD_BLOCK) return 'blocked';

      this.queues.delete(conn);
      this.onFatal(conn, rc);
      return 'fatal';
    }

    this.queues.delete(conn);
    if (state.closeAfterDrain) this.onClosed(conn);
    return 'drained';
  }

  delete(conn) {
    this.queues.delete(conn);
  }

  *pendingConnections() {
    yield* this.queues.keys();
  }
}

SendQueue.WOULD_BLOCK = -1;
module.exports = { SendQueue };
