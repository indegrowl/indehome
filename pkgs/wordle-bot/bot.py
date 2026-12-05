"""The bot: join #wordle, rebuild the results from the room's history, keep one pinned board line.

It keeps nothing on disk. Its board is the newest message it sent itself (not an edit, not
redacted); everything else it sends is an edit of that message.
"""
import logging
import time
from datetime import datetime, timedelta

from matrix import MatrixError
from tracker import Tracker
from wordle import EPOCH, IST, ms_until_next_midnight

JOIN_RETRY_S = 60
JOIN_LOG_EVERY_S = 30 * 60


class Bot:
    def __init__(self, client, tracker: Tracker, room_alias: str, display_name: str,
                 now_ms=lambda: int(time.time() * 1000), sleep=time.sleep,
                 log=logging.getLogger("wordle-bot")):
        self.client = client
        self.tracker = tracker
        self.room_alias = room_alias
        self.display_name = display_name
        self.now_ms = now_ms
        self.sleep = sleep
        self.log = log
        self.room_id: str | None = None
        self.me: str | None = None
        self.next_batch: str | None = None
        self.board_id: str | None = None
        self.last_text: str | None = None
        self.pin_pending = False  # the last pin failed (no moderator rights yet): retry each step
        self.own: dict[str, int] = {}     # my original messages: event_id -> ts
        self.redacted: set[str] = set()

    # -- events ------------------------------------------------------------------------------

    def _see(self, events) -> None:
        for e in events:
            self.tracker.add(e)
            if e.get("type") == "m.room.redaction":
                target = e.get("redacts") or e.get("content", {}).get("redacts")
                if target:
                    self.redacted.add(target)
                    if target == self.board_id:
                        self.log.info("board message was deleted; posting a new one")
                        self.board_id = None
            elif (e.get("type") == "m.room.message" and e.get("sender") == self.me
                  and "m.relates_to" not in (e.get("content") or {})):
                self.own[e["event_id"]] = e.get("origin_server_ts", 0)

    def _filter(self) -> dict:
        return {"room": {"rooms": [self.room_id], "timeline": {"limit": 50},
                         "state": {"lazy_load_members": True}},
                "presence": {"types": []}, "account_data": {"types": []}}

    def _timeline(self, sync: dict) -> dict:
        return sync.get("rooms", {}).get("join", {}).get(self.room_id, {}).get("timeline", {})

    # -- startup -----------------------------------------------------------------------------

    def _join(self) -> None:
        last_log = None
        while True:
            try:
                self.room_id = self.client.resolve_alias(self.room_alias)
                self.client.join(self.room_id)
                self.log.info("joined %s", self.room_alias)
                return
            except MatrixError as e:
                if e.status not in (403, 404):
                    raise
                now = time.monotonic()
                if last_log is None or now - last_log >= JOIN_LOG_EVERY_S:
                    self.log.info("can't join %s yet (%s); waiting for an invite", self.room_alias, e)
                    last_log = now
                self.sleep(JOIN_RETRY_S)

    def _start_cutoff_ms(self) -> int:
        day = EPOCH + timedelta(days=self.tracker.start)
        return int(datetime.combine(day, datetime.min.time(), IST).timestamp() * 1000)

    def start(self) -> None:
        self.me = self.client.login()
        self.client.set_displayname(self.display_name)
        self._join()
        first = self.client.sync(None, 0, self._filter())
        self.next_batch = first["next_batch"]
        timeline = self._timeline(first)
        self._see(timeline.get("events", []))
        cutoff = self._start_cutoff_ms()
        token = timeline.get("prev_batch")
        while token:
            page = self.client.messages(self.room_id, token)
            chunk = page.get("chunk", [])
            self._see(chunk)
            if not chunk or any(e.get("origin_server_ts", 0) < cutoff for e in chunk):
                break
            token = page.get("end")
        mine = [eid for eid in self.own if eid not in self.redacted]
        self.board_id = max(mine, key=lambda eid: (self.own[eid], eid)) if mine else None
        self.update(force=True)

    # -- running -----------------------------------------------------------------------------

    def _ensure_pinned(self) -> None:
        try:
            pins = self.client.pinned(self.room_id)
            if self.board_id not in pins:
                self.client.set_pinned(self.room_id, pins + [self.board_id])
                self.log.info("pinned the board")
            self.pin_pending = False
        except MatrixError as e:
            if not self.pin_pending:
                self.log.warning("can't pin the board (%s); is @wordle a moderator?", e)
            self.pin_pending = True

    def update(self, force: bool = False) -> None:
        text = self.tracker.board(self.now_ms())
        if self.board_id is None:
            self.board_id = self.client.send_text(self.room_id, text)
            self.own[self.board_id] = self.now_ms()
        elif force or text != self.last_text:
            self.client.edit_text(self.room_id, self.board_id, text)
        else:
            return
        if text != self.last_text:
            self.log.info("board: %s", text)
        self.last_text = text
        self._ensure_pinned()

    def step(self) -> None:
        timeout = min(30000, ms_until_next_midnight(self.now_ms()) + 30000)
        r = self.client.sync(self.next_batch, timeout, self._filter())
        self.next_batch = r["next_batch"]
        self._see(self._timeline(r).get("events", []))
        self.update()
        if self.pin_pending and self.board_id is not None:
            self._ensure_pinned()

    def run(self) -> None:
        while True:
            try:
                self.start()
                break
            except MatrixError as e:
                self.log.warning("start failed (%s); trying again in 30 s", e)
                self.sleep(30)
        while True:
            try:
                self.step()
            except MatrixError as e:
                self.log.warning("sync or update failed (%s); trying again in 30 s", e)
                self.sleep(30)
