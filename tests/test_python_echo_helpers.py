import unittest
from types import SimpleNamespace

from bindings.python.echo_helpers import (
    RecvScheduler,
    SendQueue,
    ZLSTACK_ERROR_WOULD_BLOCK,
    parse_http_requests,
)
from bindings.python.zlstack import Zlstack


class SendProgressTests(unittest.TestCase):
    def test_send_reports_prefix_when_backpressured(self):
        sdk = Zlstack.__new__(Zlstack)
        calls = []

        def send(_conn, data, _length):
            calls.append(data)
            return ZLSTACK_ERROR_WOULD_BLOCK if len(calls) == 2 else 3

        sdk.lib = SimpleNamespace(zstack_send=send)
        payload = b"abcdef"
        rc, written = sdk.send_with_progress(1, payload)
        self.assertEqual((rc, written), (ZLSTACK_ERROR_WOULD_BLOCK, 3))
        self.assertEqual(sdk.send_with_progress(1, payload[written:]), (0, 3))
        self.assertEqual(calls, [b"abcdef", b"def", b"def"])


class HttpParserTests(unittest.TestCase):
    def test_split_get_and_post_body(self):
        first = b"GET / HTTP/1.1\r\nHost: x\r\n"
        is_http, requests, remainder = parse_http_requests(first)
        self.assertTrue(is_http)
        self.assertEqual(requests, [])
        self.assertEqual(remainder, first)

        get_tail = b"\r\n\r\n"
        is_http, requests, remainder = parse_http_requests(remainder + get_tail)
        self.assertTrue(is_http)
        self.assertEqual(len(requests), 1)

        post = b"POST /p HTTP/1.1\r\nContent-Length: 4\r\n\r\ndata"
        is_http, requests, remainder = parse_http_requests(post)
        self.assertTrue(is_http)
        self.assertEqual(len(requests), 1)
        self.assertEqual(requests[0]["data"], post)
        self.assertEqual(remainder, b"")

    def test_merged_requests_and_incomplete_tail(self):
        data = (
            b"GET /a HTTP/1.1\r\nHost: x\r\n\r\n"
            b"GET /b HTTP/1.1\r\nConnection: close\r\n\r\n"
            b"GET /unfinished"
        )
        is_http, requests, remainder = parse_http_requests(data)
        self.assertTrue(is_http)
        self.assertEqual([request["is_close"] for request in requests], [False, True])
        self.assertEqual(remainder, b"GET /unfinished")


class SendQueueTests(unittest.TestCase):
    def test_partial_would_block_and_later_tick(self):
        closed, fatal, sent = [], [], []
        queue = SendQueue(closed.append, lambda conn, rc: fatal.append((conn, rc)))
        results = [(0, 2), (ZLSTACK_ERROR_WOULD_BLOCK, 0), (0, 3)]

        def send(data):
            sent.append(data)
            return results.pop(0)

        self.assertEqual(queue.enqueue(1, b"hello", send), "blocked")
        self.assertEqual(queue.flush(1, send), "drained")
        self.assertEqual(sent, [b"hello", b"llo", b"llo"])
        self.assertEqual(closed, [])
        self.assertEqual(fatal, [])

    def test_close_waits_for_drain(self):
        closed = []
        queue = SendQueue(closed.append, lambda conn, rc: self.fail("unexpected fatal"))
        responses = [(ZLSTACK_ERROR_WOULD_BLOCK, 0), (0, 4)]
        send = lambda data: responses.pop(0)

        self.assertEqual(queue.enqueue(2, b"HTTP", send, close_after_drain=True), "blocked")
        self.assertEqual(closed, [])
        self.assertEqual(queue.flush(2, send), "drained")
        self.assertEqual(closed, [2])

    def test_fatal_and_zero_progress_do_not_spin(self):
        fatal = []
        queue = SendQueue(lambda conn: self.fail("unexpected close"), lambda conn, rc: fatal.append((conn, rc)))
        calls = []
        self.assertEqual(queue.enqueue(3, b"x", lambda data: (calls.append(data) or (-7, 0))), "fatal")
        self.assertEqual(queue.enqueue(4, b"x", lambda data: (calls.append(data) or (0, 0))), "fatal")
        self.assertEqual(calls, [b"x", b"x"])
        self.assertEqual(fatal, [(3, -7), (4, 0)])


class RecvSchedulerTests(unittest.TestCase):
    def test_bounded_fifo_turns_keep_later_accept_fair(self):
        scheduler = RecvScheduler()
        for conn in ("hot-1", "hot-2", "later-accept"):
            scheduler.schedule(conn)
        first = []
        self.assertEqual(scheduler.run(lambda conn: (first.append(conn) or True), 2), 2)
        self.assertEqual(first, ["hot-1", "hot-2"])
        second = []
        self.assertEqual(scheduler.run(lambda conn: (second.append(conn) or False), 1), 1)
        self.assertEqual(second, ["later-accept"])

    def test_schedule_deduplicates_and_discard_removes_work(self):
        scheduler = RecvScheduler()
        scheduler.schedule(1)
        scheduler.schedule(1)
        scheduler.discard(1)
        self.assertEqual(scheduler.run(lambda _: self.fail("discarded"), 8), 0)


if __name__ == "__main__":
    unittest.main()
