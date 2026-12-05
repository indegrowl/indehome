"""A small Matrix client-server client (stdlib only) with a password login through MAS.

Errors carry status codes and errcodes only: never a request body, a token or a server's error
text. 5xx answers and connection errors are retried for ever with backoff (1, 2, 4 … 60 s);
a 429 waits as long as the server asks; a 401 logs in again once.
"""
import http.client
import json
import socket
import time
import urllib.error
import urllib.request
import uuid
from urllib.parse import quote, urlencode

MAX_BACKOFF = 60


class MatrixError(Exception):
    def __init__(self, status: int, errcode: str | None):
        super().__init__(f"HTTP {status} {errcode or ''}".strip())
        self.status = status
        self.errcode = errcode


def _q(s: str) -> str:
    return quote(s, safe="")


class Client:
    def __init__(self, homeserver: str, mas: str, localpart: str, password: str, device_id: str,
                 *, sleep=time.sleep):
        self.homeserver = homeserver.rstrip("/")
        self.mas = mas.rstrip("/")
        self.localpart = localpart
        self.password = password
        self.device_id = device_id
        self.sleep = sleep
        self.token: str | None = None
        self.user_id: str | None = None

    # -- transport ---------------------------------------------------------------------------

    def _once(self, method, url, body, timeout, auth):
        data = None if body is None else json.dumps(body).encode()
        req = urllib.request.Request(url, data=data, method=method)
        req.add_header("Content-Type", "application/json")
        if auth and self.token:
            req.add_header("Authorization", f"Bearer {self.token}")
        try:
            with urllib.request.urlopen(req, timeout=timeout) as resp:
                raw = resp.read()
                return resp.status, (json.loads(raw) if raw else {})
        except urllib.error.HTTPError as e:
            with e:
                try:
                    parsed = json.loads(e.read() or b"{}")
                except ValueError:
                    parsed = {}
            return e.code, parsed if isinstance(parsed, dict) else {}

    def _request(self, method, base, path, body=None, *, query=None, timeout=60, auth=True):
        backoff = 1
        relogged = False
        while True:
            url = (self.homeserver if base == "hs" else self.mas) + path
            if query:
                url += "?" + urlencode(query)
            try:
                status, parsed = self._once(method, url, body, timeout, auth)
            except (urllib.error.URLError, ConnectionError, socket.timeout, TimeoutError,
                    http.client.HTTPException):
                self.sleep(backoff)
                backoff = min(backoff * 2, MAX_BACKOFF)
                continue
            if status < 300:
                return parsed
            if status >= 500:
                self.sleep(backoff)
                backoff = min(backoff * 2, MAX_BACKOFF)
                continue
            if status == 429:
                self.sleep(parsed.get("retry_after_ms", 1000) / 1000)
                continue
            if status == 401 and auth and not relogged:
                relogged = True
                self.login()
                continue
            raise MatrixError(status, parsed.get("errcode"))

    def _hs(self, method, path, body=None, **kw):
        return self._request(method, "hs", "/_matrix/client/v3" + path, body, **kw)

    # -- API ---------------------------------------------------------------------------------

    def login(self) -> str:
        r = self._request("POST", "mas", "/_matrix/client/v3/login", {
            "type": "m.login.password",
            "identifier": {"type": "m.id.user", "user": self.localpart},
            "password": self.password,
            "device_id": self.device_id,
            "initial_device_display_name": "wordle-bot",
        }, auth=False)
        self.token = r["access_token"]
        self.user_id = r["user_id"]
        return self.user_id

    def set_displayname(self, name: str) -> None:
        self._hs("PUT", f"/profile/{_q(self.user_id)}/displayname", {"displayname": name})

    def resolve_alias(self, alias: str) -> str:
        return self._hs("GET", f"/directory/room/{_q(alias)}")["room_id"]

    def join(self, room: str) -> None:
        self._hs("POST", f"/join/{_q(room)}", {})

    def sync(self, since: str | None, timeout_ms: int, filter: dict) -> dict:
        query = {"timeout": str(timeout_ms), "filter": json.dumps(filter, separators=(",", ":"))}
        if since:
            query["since"] = since
        return self._hs("GET", "/sync", query=query, timeout=timeout_ms / 1000 + 30)

    def messages(self, room_id: str, from_: str | None, limit: int = 100) -> dict:
        query = {"dir": "b", "limit": str(limit)}
        if from_:
            query["from"] = from_
        return self._hs("GET", f"/rooms/{_q(room_id)}/messages", query=query)

    def _send(self, room_id: str, content: dict) -> str:
        txn = uuid.uuid4().hex
        return self._hs("PUT", f"/rooms/{_q(room_id)}/send/m.room.message/{txn}", content)["event_id"]

    def send_text(self, room_id: str, body: str) -> str:
        return self._send(room_id, {"msgtype": "m.text", "body": body})

    def edit_text(self, room_id: str, event_id: str, body: str) -> str:
        return self._send(room_id, {
            "msgtype": "m.text", "body": "* " + body,
            "m.new_content": {"msgtype": "m.text", "body": body},
            "m.relates_to": {"rel_type": "m.replace", "event_id": event_id},
        })

    def pinned(self, room_id: str) -> list[str]:
        try:
            return list(self._hs("GET", f"/rooms/{_q(room_id)}/state/m.room.pinned_events").get("pinned", []))
        except MatrixError as e:
            if e.status == 404:
                return []
            raise

    def set_pinned(self, room_id: str, ids: list[str]) -> None:
        self._hs("PUT", f"/rooms/{_q(room_id)}/state/m.room.pinned_events", {"pinned": ids})
