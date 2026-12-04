"""A small Matrix client-server client for an appservice (stdlib only).

Every request carries the as_token; requests made as a user add user_id=<mxid>, and sends add
ts=<ms>. Error messages carry status codes, errcodes and IDs only: never a request body, a
response's error text or a file name. Uploads send no file name, because Synapse's access log
records request URIs.
"""
import http.client
import json
import socket
import time
import urllib.error
import urllib.request
from pathlib import Path
from urllib.parse import quote, urlencode

USERS = {"owner": "indegrowl", "bhavana": "lunastixx"}
RETRY_STATUS = {500, 502, 503, 504}
MAX_BACKOFF = 60
MAX_RATE_LIMITED = 1000   # 429 answers in a row before giving up


class ServerError(Exception):
    """Carries status codes and IDs only."""


class UploadTooLarge(Exception):
    """Carries the source ID only."""


def _q(s: str) -> str:
    return quote(s, safe="")


# Synapse's max_upload_size (modules/matrix-synapse-common.nix: 512M on the laptop and the build).
MAX_UPLOAD = 512 * 2**20


class Client:
    def __init__(self, base_url: str, as_token: str, *, retries: int = 8, sleep=time.sleep,
                 max_upload: int = MAX_UPLOAD, timeout: float = 300):
        self.base = base_url.rstrip("/")
        self.token = as_token
        self.retries = retries
        self.sleep = sleep
        self.max_upload = max_upload
        self.timeout = timeout
        self.page_size = 1000
        # Never through an http_proxy from the environment: everything stays on the homeserver.
        self._open = urllib.request.build_opener(urllib.request.ProxyHandler({})).open
        me = self._req("GET", "/_matrix/client/v3/account/whoami")["user_id"]
        self.server_name = me.split(":", 1)[1]

    def user(self, who: str) -> str:
        return f"@{USERS[who]}:{self.server_name}"

    # transport

    def _req(self, method: str, path: str, *, who: str | None = None, query: dict | None = None,
             body: dict | None = None, file: Path | None = None,
             ctype: str | None = None, ok404: bool = False, retry: bool = True,
             before_retry=None) -> dict:
        """retry=False: a 5xx or lost answer fails at once (429 still waits: it was refused).
        before_retry() runs before each re-send; a non-None answer is returned instead. If it
        raises ServerError, that counts as one more failure: back off and look again (never
        re-send without having looked)."""
        q = dict(query or {})
        if who is not None:
            q = {"user_id": self.user(who), **q}
        url = self.base + path + ("?" + urlencode(q) if q else "")
        headers = {"Authorization": f"Bearer {self.token}"}
        if body is not None:
            data = json.dumps(body).encode()
            headers["Content-Type"] = "application/json"
        elif file is not None:
            headers["Content-Type"] = ctype or "application/octet-stream"
            headers["Content-Length"] = str(file.stat().st_size)
        failures = limited = 0
        while True:
            if failures and before_retry is not None:
                try:
                    found = before_retry()
                except ServerError:
                    if failures >= self.retries:
                        raise
                    self.sleep(min(2 ** failures, MAX_BACKOFF))
                    failures += 1
                    continue
                if found is not None:
                    return found
            f = open(file, "rb") if file is not None else None
            try:
                req = urllib.request.Request(url, data=f if f else (data if body is not None else None),
                                             method=method, headers=headers)
                with self._open(req, timeout=self.timeout) as r:
                    raw = r.read()
                return json.loads(raw) if raw else {}
            except urllib.error.HTTPError as e:
                status, payload = e.code, self._payload(e)
                if status == 429 and limited < MAX_RATE_LIMITED:
                    limited += 1
                    wait = payload.get("retry_after_ms")
                    if wait is None:
                        wait = 1000 * float(e.headers.get("Retry-After") or 1)
                    self.sleep(wait / 1000)
                    continue
                if status == 404 and ok404:
                    return {}
                if status not in RETRY_STATUS or failures >= self.retries or not retry:
                    code = payload.get("errcode")
                    raise ServerError(f"HTTP {status}" + (f" {code}" if isinstance(code, str) else "")) from None
            except (urllib.error.URLError, http.client.HTTPException, ConnectionError,
                    socket.timeout, TimeoutError) as e:
                if failures >= self.retries or not retry:
                    raise ServerError(f"no answer from the homeserver ({type(e).__name__})") from None
            finally:
                if f is not None:
                    f.close()
            self.sleep(min(2 ** failures, MAX_BACKOFF))
            failures += 1

    @staticmethod
    def _payload(e: urllib.error.HTTPError) -> dict:
        try:
            p = json.loads(e.read() or b"{}")
            return p if isinstance(p, dict) else {}
        except (ValueError, OSError):
            return {}
        finally:
            e.close()

    # API

    def create_room(self) -> str:
        """Creates the room (bhavana is invited; start() makes her join). Not retried: a lost
        answer could leave a room nobody recorded, so the operator checks first."""
        try:
            return self._req("POST", "/_matrix/client/v3/createRoom", who="owner", retry=False, body={
                "preset": "trusted_private_chat",
                "is_direct": True,
                "invite": [self.user("bhavana")],
                "initial_state": [{"type": "m.room.history_visibility", "state_key": "",
                                   "content": {"history_visibility": "shared"}}],
            })["room_id"]
        except ServerError as e:
            raise ServerError(f"creating the room failed ({e}); not retried: check the "
                              "homeserver for a room it may have created before rerunning") from None

    def join(self, room: str, who: str) -> None:
        self._req("POST", f"/_matrix/client/v3/join/{_q(room)}", who=who, body={})

    def send(self, room: str, who: str, etype: str, content: dict, ts: int, txn: str,
             before_retry=None) -> str:
        """before_retry() -> event ID or None: lets the caller find a send that was stored
        but whose answer was lost, instead of sending it again."""
        def found():
            ev = before_retry()
            return {"event_id": ev} if ev is not None else None
        return self._req("PUT", f"/_matrix/client/v3/rooms/{_q(room)}/send/{_q(etype)}/{_q(txn)}",
                         who=who, query={"ts": str(ts)}, body=content,
                         before_retry=found if before_retry else None)["event_id"]

    def upload(self, who: str, path: Path, mimetype: str | None, filename: str | None) -> str:
        """Streams the file. filename is deliberately not sent (it would reach Synapse's log)."""
        path = Path(path)
        if path.stat().st_size > self.max_upload:
            raise UploadTooLarge("")
        return self._req("POST", "/_matrix/media/v3/upload", who=who, file=path,
                         ctype=mimetype)["content_uri"]

    def _direct(self, who: str, other: str, room: str) -> None:
        me = self.user(who)
        path = f"/_matrix/client/v3/user/{_q(me)}/account_data/m.direct"
        current = self._req("GET", path, who=who, ok404=True)
        rooms = list(current.get(other, []))
        if room in rooms:
            return
        current[other] = rooms + [room]
        self._req("PUT", path, who=who, body=current)

    def set_direct(self, room: str) -> None:
        self._direct("owner", self.user("bhavana"), room)
        self._direct("bhavana", self.user("owner"), room)

    def _rule(self, room: str) -> str:
        return f"/_matrix/client/v3/pushrules/global/room/{_q(room)}"

    def mute(self, room: str) -> None:
        for who in ("owner", "bhavana"):
            self._req("PUT", self._rule(room), who=who, body={"actions": []})

    def unmute(self, room: str) -> None:
        for who in ("owner", "bhavana"):
            self._req("DELETE", self._rule(room), who=who, ok404=True)

    def mark_read(self, room: str, event: str) -> None:
        for who in ("owner", "bhavana"):
            self._req("POST", f"/_matrix/client/v3/rooms/{_q(room)}/read_markers", who=who,
                      body={"m.fully_read": event, "m.read": event})

    def joined(self, room: str) -> set[str]:
        """The room's joined members, as the owner sees them."""
        return set(self._req("GET", f"/_matrix/client/v3/rooms/{_q(room)}/joined_members",
                             who="owner").get("joined", {}))

    def back(self, room: str, from_token: str | None, limit: int, retry: bool = True) -> dict:
        """One page of the room's timeline, newest first, as the owner sees it."""
        q = {"dir": "b", "limit": str(limit)}
        if from_token is not None:
            q["from"] = from_token
        return self._req("GET", f"/_matrix/client/v3/rooms/{_q(room)}/messages", who="owner",
                         query=q, retry=retry)

    def messages(self, room: str, who: str, from_token: str | None) -> dict:
        q = {"dir": "f", "limit": str(self.page_size)}
        if from_token is not None:
            q["from"] = from_token
        return self._req("GET", f"/_matrix/client/v3/rooms/{_q(room)}/messages", who=who, query=q)
