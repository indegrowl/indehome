"""A fake Synapse for the importer tests: just the appservice endpoints matrix-import uses.

Records every request, and can fail the next N requests (502 or another code, optionally only
those whose path contains a string), drop the connection without an answer, answer 429 with
retry_after_ms, or store the Nth send and drop its response. Like real Synapse for appservice
requests (no device), transaction IDs are only remembered until a restart: forget_txns()
simulates one, and forget_on_drop forgets them right after the dropped send; on_drop() runs
then too (e.g. to land a live event). Like Synapse, createRoom and every join (even a repeated
one) add membership events to the timeline.
"""
import json
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, unquote, urlsplit

SERVER = "fake.test"
TOKEN = "as-token-fake"
AS_USER = f"@importer:{SERVER}"


class FakeSynapse:
    def __init__(self):
        self.lock = threading.RLock()
        self.requests = []        # {"method", "path", "query", "body", "user"}
        self.rooms = {}           # room_id -> {"create": body, "members": set, "events": [ev]}
        self.txns = {}            # (user, room, txn) -> event_id
        self.media = {}           # mxc -> bytes
        self.account_data = {}    # (user, type) -> content
        self.push_rules = {}      # (user, room) -> body
        self.read_markers = {}    # (user, room) -> body
        self.fail = 0             # answer fail_code to this many more requests
        self.fail_code = 502
        self.fail_path = ""       # only requests whose path contains this fail
        self.refuse = 0           # close this many more connections without an answer
        self.limit = 0            # answer 429 to this many more requests
        self.limit_ms = 0
        self.drop_send = None     # store the send with this number (1-based) and drop its response
        self.forget_on_drop = False
        self.on_drop = None
        self.sends = 0
        self.next_id = 0
        self.server = ThreadingHTTPServer(("127.0.0.1", 0), self._handler())
        self.url = f"http://127.0.0.1:{self.server.server_address[1]}"
        threading.Thread(target=self.server.serve_forever, daemon=True).start()

    def close(self):
        self.server.shutdown()
        self.server.server_close()

    def _id(self, prefix):
        self.next_id += 1
        return f"{prefix}{self.next_id}"

    # helpers for tests
    def fail_next(self, n, code=502, path=""):
        with self.lock:
            self.fail, self.fail_code, self.fail_path = n, code, path

    def forget_txns(self):
        """A Synapse restart: the in-memory transaction cache is gone."""
        with self.lock:
            self.txns.clear()

    def events(self, room):
        return [e for e in self.rooms[room]["events"]]

    def lose(self, room, event_id):
        """An event the database lost (a crash of a Postgres that never flushes)."""
        with self.lock:
            self.rooms[room]["events"] = [e for e in self.rooms[room]["events"]
                                          if e["event_id"] != event_id]

    def tagged(self, room, part="msg"):
        return [e for e in self.events(room)
                if e["content"].get("org.indehome.import", {}).get("part") == part]

    def ours(self, room):
        """Every event carrying an import tag."""
        return [e for e in self.events(room) if "org.indehome.import" in e["content"]]

    def members(self, room):
        return [e for e in self.events(room) if e["type"] == "m.room.member"]

    def inject(self, room, sender, etype, content, state_key=None):
        """A foreign event, e.g. a live message or a membership change."""
        with self.lock:
            ev = {"event_id": self._id("$e"), "type": etype, "sender": sender,
                  "content": content, "origin_server_ts": 0, "room_id": room}
            if state_key is not None:
                ev["state_key"] = state_key
            self.rooms[room]["events"].append(ev)
            return ev["event_id"]

    def join(self, room, user):
        self.rooms[room]["members"].add(user)
        return self.inject(room, user, "m.room.member",
                           {"membership": "join", "displayname": user[1:].split(":")[0]},
                           state_key=user)

    def of(self, method, needle=""):
        return [r for r in self.requests if r["method"] == method and needle in r["path"]]

    def _handler(self):
        fake = self

        class H(BaseHTTPRequestHandler):
            protocol_version = "HTTP/1.0"

            def log_message(self, *a):
                pass

            def reply(self, code, obj=None):
                data = json.dumps(obj if obj is not None else {}).encode()
                self.send_response(code)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(data)))
                self.end_headers()
                self.wfile.write(data)

            def err(self, code, errcode, msg="nope"):
                return self.reply(code, {"errcode": errcode, "error": msg})

            def handle_any(self, method):
                n = int(self.headers.get("Content-Length") or 0)
                raw = self.rfile.read(n) if n else b""
                u = urlsplit(self.path)
                path = unquote(u.path)
                query = {k: v[0] for k, v in parse_qs(u.query).items()}
                ctype = self.headers.get("Content-Type", "")
                body = json.loads(raw) if raw and ctype == "application/json" else raw
                with fake.lock:
                    fake.requests.append({"method": method, "path": path, "query": query,
                                          "raw_path": self.path, "body": body,
                                          "user": query.get("user_id"), "ctype": ctype})
                    if fake.refuse > 0:
                        fake.refuse -= 1
                        return  # no answer: the client sees the connection close
                    if fake.fail > 0 and fake.fail_path in path:
                        fake.fail -= 1
                        return self.err(fake.fail_code, "M_UNKNOWN")
                    if fake.limit > 0:
                        fake.limit -= 1
                        return self.reply(429, {"errcode": "M_LIMIT_EXCEEDED",
                                                "retry_after_ms": fake.limit_ms})
                    if self.headers.get("Authorization") != f"Bearer {TOKEN}":
                        return self.err(401, "M_UNKNOWN_TOKEN")
                    return self.route(method, path, query, body)

            def route(self, method, path, query, body):
                user = query.get("user_id")
                p = path.split("/")
                if path == "/_matrix/client/v3/account/whoami" and method == "GET":
                    return self.reply(200, {"user_id": user or AS_USER})
                if path == "/_matrix/client/v3/createRoom" and method == "POST":
                    room = f"!{fake._id('r')}:{SERVER}"
                    fake.rooms[room] = {"create": body, "creator": user,
                                        "members": set(), "events": []}
                    fake.inject(room, user, "m.room.create", {"creator": user}, state_key="")
                    fake.join(room, user)
                    for invitee in body.get("invite", []):
                        fake.inject(room, user, "m.room.member", {"membership": "invite"},
                                    state_key=invitee)
                    return self.reply(200, {"room_id": room})
                if p[1:5] == ["_matrix", "client", "v3", "join"] and method == "POST":
                    room = p[5]
                    if room not in fake.rooms:
                        return self.err(404, "M_NOT_FOUND")
                    if user not in fake.rooms[room]["create"].get("invite", []) \
                            and user not in fake.rooms[room]["members"]:
                        return self.err(403, "M_FORBIDDEN")
                    fake.join(room, user)  # Synapse adds a new join event even when repeated
                    return self.reply(200, {"room_id": room})
                if p[1:5] == ["_matrix", "client", "v3", "rooms"]:
                    room = p[5]
                    if room not in fake.rooms:
                        return self.err(404, "M_NOT_FOUND")
                    r = fake.rooms[room]
                    if len(p) == 9 and p[6] == "send" and method == "PUT":
                        if user not in r["members"]:
                            return self.err(403, "M_FORBIDDEN")
                        fake.sends += 1
                        key = (user, room, p[8])
                        if key not in fake.txns:
                            ev = {"event_id": fake._id("$e"), "type": p[7], "sender": user,
                                  "content": body, "room_id": room,
                                  "origin_server_ts": int(query["ts"]) if "ts" in query else 0}
                            r["events"].append(ev)
                            fake.txns[key] = ev["event_id"]
                        if fake.sends == fake.drop_send:
                            if fake.forget_on_drop:
                                fake.txns.clear()
                            if fake.on_drop:
                                fake.on_drop()
                            return
                        return self.reply(200, {"event_id": fake.txns[key]})
                    if len(p) == 7 and p[6] == "joined_members" and method == "GET":
                        if user not in r["members"]:
                            return self.err(403, "M_FORBIDDEN")
                        return self.reply(200, {"joined": {u: {} for u in r["members"]}})
                    if len(p) == 7 and p[6] == "read_markers" and method == "POST":
                        fake.read_markers[(user, room)] = body
                        return self.reply(200, {})
                    if len(p) == 7 and p[6] == "messages" and method == "GET":
                        if user not in r["members"]:
                            return self.err(403, "M_FORBIDDEN")
                        limit = int(query.get("limit") or 10)
                        evs = r["events"]
                        if query.get("dir") == "b":
                            end = int(query["from"]) if "from" in query else len(evs)
                            begin = max(0, end - limit)
                            out = {"chunk": evs[begin:end][::-1], "start": str(end)}
                            if begin > 0:
                                out["end"] = str(begin)
                            return self.reply(200, out)
                        start = int(query.get("from") or 0)
                        out = {"chunk": evs[start:start + limit], "start": str(start)}
                        if start + limit < len(evs):
                            out["end"] = str(start + limit)
                        return self.reply(200, out)
                if path == "/_matrix/media/v3/upload" and method == "POST":
                    mxc = f"mxc://{SERVER}/{fake._id('m')}"
                    fake.media[mxc] = body
                    return self.reply(200, {"content_uri": mxc})
                if p[1:5] == ["_matrix", "client", "v3", "user"] and len(p) == 8 \
                        and p[6] == "account_data":
                    if p[5] != user:
                        return self.err(403, "M_FORBIDDEN")
                    key = (user, p[7])
                    if method == "GET":
                        if key not in fake.account_data:
                            return self.err(404, "M_NOT_FOUND")
                        return self.reply(200, fake.account_data[key])
                    if method == "PUT":
                        fake.account_data[key] = body
                        return self.reply(200, {})
                if p[1:7] == ["_matrix", "client", "v3", "pushrules", "global", "room"]:
                    key = (user, p[7])
                    if method == "PUT":
                        fake.push_rules[key] = body
                        return self.reply(200, {})
                    if method == "DELETE":
                        if key not in fake.push_rules:
                            return self.err(404, "M_NOT_FOUND")
                        del fake.push_rules[key]
                        return self.reply(200, {})
                return self.err(404, "M_UNRECOGNIZED", f"no route {method} {path}")

            def do_GET(self):
                self.handle_any("GET")

            def do_POST(self):
                self.handle_any("POST")

            def do_PUT(self):
                self.handle_any("PUT")

            def do_DELETE(self):
                self.handle_any("DELETE")

        return H
