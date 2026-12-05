"""An in-memory room with the same methods as matrix.Client."""
import itertools

from matrix import MatrixError

ME = "@wordle:home.test"
ROOM = "!wordle:home.test"


class FakeClient:
    def __init__(self, events=None, pinned=None):
        self.events = list(events or [])   # the room timeline, oldest first
        self.pinned_ids = list(pinned or [])
        self.join_failures = 0             # joins that fail with 403 first
        self.pin_forbidden = False
        self.after_initial_sync = None     # callback, for the startup race
        self.sent = []                     # event IDs the bot sent
        self.user_id = None
        self.displayname = None
        self.joined = False
        self._ids = itertools.count(1)
        self.now = 0

    def deliver(self, event):
        self.events.append(event)

    def login(self):
        self.user_id = ME
        return ME

    def set_displayname(self, name):
        self.displayname = name

    def resolve_alias(self, alias):
        if alias != "#wordle:home.test":
            raise MatrixError(404, "M_NOT_FOUND")
        return ROOM

    def join(self, room):
        if self.join_failures:
            self.join_failures -= 1
            raise MatrixError(403, "M_FORBIDDEN")
        self.joined = True

    def sync(self, since, timeout_ms, filter):
        assert filter["room"]["rooms"] == [ROOM]
        if since is None:
            start = max(0, len(self.events) - filter["room"]["timeline"]["limit"])
            timeline = {"events": self.events[start:], "prev_batch": str(start), "limited": start > 0}
            result = {"next_batch": str(len(self.events)),
                      "rooms": {"join": {ROOM: {"timeline": timeline}}}}
            if self.after_initial_sync:
                self.after_initial_sync()
            return result
        new = self.events[int(since):]
        return {"next_batch": str(len(self.events)),
                "rooms": {"join": {ROOM: {"timeline": {"events": new}}}} if new else {}}

    def messages(self, room_id, from_, limit=100):
        end = int(from_) if from_ is not None else len(self.events)
        start = max(0, end - limit)
        page = {"chunk": list(reversed(self.events[start:end])), "start": str(end)}
        if start > 0:
            page["end"] = str(start)
        return page

    def _send(self, content):
        eid = f"$bot{next(self._ids)}"
        self.events.append({"type": "m.room.message", "event_id": eid, "sender": ME,
                            "origin_server_ts": self.now, "content": content})
        self.sent.append(eid)
        return eid

    def send_text(self, room_id, body):
        return self._send({"msgtype": "m.text", "body": body})

    def edit_text(self, room_id, event_id, body):
        return self._send({"msgtype": "m.text", "body": "* " + body,
                           "m.new_content": {"msgtype": "m.text", "body": body},
                           "m.relates_to": {"rel_type": "m.replace", "event_id": event_id}})

    def pinned(self, room_id):
        return list(self.pinned_ids)

    def set_pinned(self, room_id, ids):
        if self.pin_forbidden:
            raise MatrixError(403, "M_FORBIDDEN")
        self.pinned_ids = list(ids)

    # what Element X would show for an event: its latest edit
    def text_of(self, event_id):
        text = None
        for e in self.events:
            c = e.get("content", {})
            if e["event_id"] == event_id:
                text = c.get("body")
            elif c.get("m.relates_to", {}).get("event_id") == event_id and "m.new_content" in c:
                text = c["m.new_content"]["body"]
        return text
