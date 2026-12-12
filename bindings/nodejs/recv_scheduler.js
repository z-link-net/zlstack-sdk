'use strict';

class RecvScheduler {
  constructor() {
    this.pending = new Set();
  }

  schedule(conn) {
    this.pending.add(conn);
  }

  run(handler, maxConnections) {
    let handled = 0;
    while (handled < maxConnections && this.pending.size > 0) {
      const conn = this.pending.values().next().value;
      this.pending.delete(conn);
      handled++;
      if (handler(conn)) this.pending.add(conn);
    }
    return handled;
  }

  discard(conn) {
    this.pending.delete(conn);
  }
}

module.exports = { RecvScheduler };
