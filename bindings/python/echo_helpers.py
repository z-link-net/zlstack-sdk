"""Pure TCP echo example helpers, independent of the zlstack daemon."""

ZLSTACK_ERROR_WOULD_BLOCK = -1


def parse_http_requests(data):
    """Parse complete GET/POST messages, preserving incomplete bytes."""
    methods = (b"GET ", b"POST ")
    is_prefix = any(method.startswith(data) for method in methods if len(data) < len(method))
    is_http = data.startswith(methods) or is_prefix
    if not is_http:
        return False, [], b""

    requests = []
    consumed = 0
    while True:
        header_end = data.find(b"\r\n\r\n", consumed)
        if header_end < 0:
            break
        header_end += 4
        headers = data[consumed:header_end]
        content_length = 0
        is_close = False
        for line in headers.split(b"\r\n"):
            name, sep, value = line.partition(b":")
            if not sep:
                continue
            if name.strip().lower() == b"content-length":
                try:
                    content_length = int(value.strip())
                except ValueError:
                    content_length = 0
            elif name.strip().lower() == b"connection":
                is_close = value.strip().lower() == b"close"
        end = header_end + max(0, content_length)
        if len(data) < end:
            break
        requests.append({"is_close": is_close, "data": data[consumed:end]})
        consumed = end
    return True, requests, data[consumed:]


class SendQueue:
    """Retains unwritten suffixes and closes only after local queue drain."""

    def __init__(self, on_closed, on_fatal):
        self.queues = {}
        self.on_closed = on_closed
        self.on_fatal = on_fatal

    def enqueue(self, conn, data, send_partial, close_after_drain=False):
        state = self.queues.setdefault(conn, {"items": [], "close": False})
        state["items"].append([bytes(data), 0])
        state["close"] = state["close"] or close_after_drain
        return self.flush(conn, send_partial)

    def flush(self, conn, send_partial):
        state = self.queues.get(conn)
        if state is None:
            return "drained"
        while state["items"]:
            data, offset = state["items"][0]
            rc, written = send_partial(data[offset:])
            if written > 0:
                offset += written
                state["items"][0][1] = offset
            if offset == len(data):
                state["items"].pop(0)
                continue
            if written > 0:
                continue
            if rc == ZLSTACK_ERROR_WOULD_BLOCK:
                return "blocked"
            self.queues.pop(conn, None)
            self.on_fatal(conn, rc)
            return "fatal"
        self.queues.pop(conn, None)
        if state["close"]:
            self.on_closed(conn)
        return "drained"

    def discard(self, conn):
        self.queues.pop(conn, None)


class RecvScheduler:
    """Runs a bounded FIFO of connections with unread receive work."""

    def __init__(self):
        self.pending = []
        self.queued = set()

    def schedule(self, conn):
        if conn not in self.queued:
            self.queued.add(conn)
            self.pending.append(conn)

    def run(self, handler, max_connections):
        handled = 0
        while handled < max_connections and self.pending:
            conn = self.pending.pop(0)
            self.queued.remove(conn)
            handled += 1
            if handler(conn):
                self.schedule(conn)
        return handled

    def discard(self, conn):
        if conn in self.queued:
            self.queued.remove(conn)
            self.pending.remove(conn)
