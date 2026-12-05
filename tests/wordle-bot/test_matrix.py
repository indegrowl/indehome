import json
import socket
import threading
import unittest
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

import _path  # noqa: F401
from matrix import Client, MatrixError


class Scripted:
    """A local HTTP server answering from a script: a list of (status, json body, headers)."""

    def __init__(self):
        self.script = []
        self.requests = []  # (method, path, headers, json body)
        outer = self

        class H(BaseHTTPRequestHandler):
            def log_message(self, *a):
                pass

            def _any(self):
                n = int(self.headers.get("Content-Length") or 0)
                raw = self.rfile.read(n) if n else b""
                outer.requests.append((self.command, self.path, dict(self.headers),
                                       json.loads(raw) if raw else None))
                if self.path.endswith("/login"):
                    status, body, headers = 200, {"access_token": f"tok{len(outer.requests)}",
                                                  "user_id": "@wordle:home.test",
                                                  "device_id": "WORDLEBOT"}, {}
                else:
                    status, body, headers = outer.script.pop(0) if outer.script else (200, {}, {})
                data = json.dumps(body).encode()
                self.send_response(status)
                for k, v in headers.items():
                    self.send_header(k, v)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(data)))
                self.end_headers()
                self.wfile.write(data)

            do_GET = do_POST = do_PUT = _any

        self.httpd = ThreadingHTTPServer(("127.0.0.1", 0), H)
        self.url = f"http://127.0.0.1:{self.httpd.server_address[1]}"
        threading.Thread(target=self.httpd.serve_forever, args=(0.02,), daemon=True).start()

    def close(self):
        self.httpd.shutdown()
        self.httpd.server_close()


class ClientTests(unittest.TestCase):
    def setUp(self):
        self.hs = Scripted()
        self.mas = Scripted()
        self.sleeps = []
        self.c = Client(self.hs.url, self.mas.url, "wordle", "secret-pw", "WORDLEBOT",
                        sleep=self.sleeps.append)

    def tearDown(self):
        self.hs.close()
        self.mas.close()

    def test_login_sends_device_and_stores_token(self):
        self.assertEqual(self.c.login(), "@wordle:home.test")
        method, path, _h, body = self.mas.requests[0]
        self.assertEqual((method, path), ("POST", "/_matrix/client/v3/login"))
        self.assertEqual(body["type"], "m.login.password")
        self.assertEqual(body["identifier"], {"type": "m.id.user", "user": "wordle"})
        self.assertEqual(body["password"], "secret-pw")
        self.assertEqual(body["device_id"], "WORDLEBOT")
        self.c.pinned("!r:home.test")
        self.assertEqual(self.hs.requests[0][2]["Authorization"], "Bearer tok1")

    def test_401_relogs_once(self):
        self.c.login()
        self.hs.script = [(401, {"errcode": "M_UNKNOWN_TOKEN"}, {}), (200, {"pinned": ["$a"]}, {})]
        self.assertEqual(self.c.pinned("!r:home.test"), ["$a"])
        self.assertEqual(len(self.mas.requests), 2)
        self.assertEqual(self.hs.requests[1][2]["Authorization"], "Bearer tok2")
        self.hs.script = [(401, {"errcode": "M_UNKNOWN_TOKEN"}, {})] * 2
        with self.assertRaises(MatrixError) as cm:
            self.c.pinned("!r:home.test")
        self.assertEqual(cm.exception.status, 401)

    def test_retries_5xx(self):
        self.c.login()
        self.hs.script = [(502, {}, {}), (502, {}, {}), (200, {"pinned": []}, {})]
        self.assertEqual(self.c.pinned("!r:home.test"), [])
        self.assertEqual(self.sleeps, [1, 2])

    def test_backoff_capped(self):
        self.c.login()
        self.hs.script = [(503, {}, {})] * 9 + [(200, {"pinned": []}, {})]
        self.c.pinned("!r:home.test")
        self.assertEqual(self.sleeps, [1, 2, 4, 8, 16, 32, 60, 60, 60])

    def test_retries_connection_refused(self):
        s = socket.socket()
        s.bind(("127.0.0.1", 0))
        dead = f"http://127.0.0.1:{s.getsockname()[1]}"
        s.close()
        calls = []

        def sleep(d):
            calls.append(d)
            if len(calls) == 2:
                c.homeserver = self.hs.url  # the server comes back
        c = Client(dead, self.mas.url, "wordle", "pw", "WORDLEBOT", sleep=sleep)
        c.login()
        self.hs.script = [(200, {"pinned": ["$b"]}, {})]
        self.assertEqual(c.pinned("!r:home.test"), ["$b"])
        self.assertEqual(calls, [1, 2])

    def test_429_waits_retry_after_ms(self):
        self.c.login()
        self.hs.script = [(429, {"errcode": "M_LIMIT_EXCEEDED", "retry_after_ms": 2500}, {}),
                          (200, {"pinned": []}, {})]
        self.c.pinned("!r:home.test")
        self.assertEqual(self.sleeps, [2.5])

    def test_errors_carry_no_body(self):
        self.c.login()
        self.hs.script = [(403, {"errcode": "M_FORBIDDEN", "error": "secret words here"}, {})]
        with self.assertRaises(MatrixError) as cm:
            self.c.set_pinned("!r:home.test", ["$a"])
        self.assertEqual((cm.exception.status, cm.exception.errcode), (403, "M_FORBIDDEN"))
        self.assertNotIn("secret", str(cm.exception))

    def test_edit_content_shape(self):
        self.c.login()
        self.hs.script = [(200, {"event_id": "$edit"}, {})]
        self.assertEqual(self.c.edit_text("!r:home.test", "$board", "I: 🔥1 🏆1"), "$edit")
        method, path, _h, body = self.hs.requests[0]
        self.assertEqual(method, "PUT")
        self.assertTrue(path.startswith("/_matrix/client/v3/rooms/%21r%3Ahome.test/send/m.room.message/"))
        self.assertEqual(body, {"msgtype": "m.text", "body": "* I: 🔥1 🏆1",
                                "m.new_content": {"msgtype": "m.text", "body": "I: 🔥1 🏆1"},
                                "m.relates_to": {"rel_type": "m.replace", "event_id": "$board"}})

    def test_send_text_unique_txn(self):
        self.c.login()
        self.hs.script = [(200, {"event_id": "$1"}, {}), (200, {"event_id": "$2"}, {})]
        self.c.send_text("!r:home.test", "a")
        self.c.send_text("!r:home.test", "b")
        self.assertNotEqual(self.hs.requests[0][1], self.hs.requests[1][1])

    def test_pinned_404_is_empty(self):
        self.c.login()
        self.hs.script = [(404, {"errcode": "M_NOT_FOUND"}, {})]
        self.assertEqual(self.c.pinned("!r:home.test"), [])

    def test_resolve_alias_and_sync_params(self):
        self.c.login()
        self.hs.script = [(200, {"room_id": "!r:home.test"}, {}), (200, {"next_batch": "s1"}, {})]
        self.assertEqual(self.c.resolve_alias("#wordle:home.test"), "!r:home.test")
        self.assertEqual(self.hs.requests[0][1], "/_matrix/client/v3/directory/room/%23wordle%3Ahome.test")
        self.assertEqual(self.c.sync("s0", 30000, {"room": {}})["next_batch"], "s1")
        self.assertIn("since=s0", self.hs.requests[1][1])
        self.assertIn("timeout=30000", self.hs.requests[1][1])


if __name__ == "__main__":
    unittest.main()
