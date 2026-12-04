"""Posting the merged history into the room: start, run (resumable), finish, check.

Output is counts, months, source IDs and Matrix IDs only.
"""
import hashlib
import math
import time
from pathlib import Path
from typing import Callable, Iterable

from client import Client, ServerError, UploadTooLarge
from content import edit_content, message_event, reaction_content
from model import Message
from state import State

TAG = "org.indehome.import"
PROGRESS_EVERY = 1000
_PLACEHOLDER_DELETED = {"📷 Photo not available", "🎥 Video not available",
                        "🎤 Voice message not available", "📎 File not available"}


def txn_id(room: str, source_id: str, part: str) -> str:
    return hashlib.sha256(f"{room}\0{source_id}\0{part}".encode()).hexdigest()


def start(client: Client, state: State) -> str:
    """The unfinished room from the state, or a new one. Either way it is a direct chat for
    both accounts and muted for both (all idempotent, so a rerun repairs a half-done start)."""
    room = state.room()
    if room is None:
        room = client.create_room()
        state.add_room(room)
    client.set_direct(room)
    client.mute(room)
    return room


def _sha256(path: Path) -> str:
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for block in iter(lambda: f.read(1 << 20), b""):
            h.update(block)
    return h.hexdigest()


def _mxc(client: Client, state: State, m: Message) -> str | None:
    md = m.media
    if md is None or md.missing or md.path is None:
        return None
    size = Path(md.path).stat().st_size
    if size > client.max_upload:
        raise UploadTooLarge(m.source_id)
    digest = _sha256(md.path)
    mxc = state.upload(digest)
    if mxc is None:
        try:
            mxc = client.upload(m.sender, Path(md.path), md.mimetype, md.name)
        except UploadTooLarge:
            raise UploadTooLarge(m.source_id) from None
        state.record_upload(digest, mxc, size)
    return mxc


def _eta(seconds: float) -> str:
    minutes = math.ceil(seconds / 60)
    return f"{minutes // 60}h{minutes % 60:02d}m"


def _month(ts_ms: int) -> str:
    return time.strftime("%Y-%m", time.gmtime(ts_ms / 1000))


def run(client: Client, state: State, room: str, messages: Iterable[Message], *, total: int,
        stop_after: int | None = None, progress: Callable[[str], None] = print,
        clock: Callable[[], float] = time.monotonic) -> str | None:
    """Posts every part not yet in the state, one at a time, in order.

    Returns the room's last imported event, or None when stop_after messages were posted
    (or there was nothing at all). stop_after counts messages that needed a send this run.
    """
    last_event = None
    last_recorded = "none"
    posted = n = 0
    mark_n, mark_t = 0, clock()
    m = None

    def report():
        nonlocal mark_n, mark_t
        now = clock()
        dt, done = now - mark_t, n - mark_n
        rate = done / dt if dt > 0 else 0.0
        eta = _eta((total - n) / rate) if rate > 0 else _eta(0)
        progress(f"{n}/{total} {_month(m.ts)} {rate:.1f}/s ETA {eta}")
        mark_n, mark_t = n, now

    for m in messages:
        if stop_after is not None and posted >= stop_after:
            return None
        sid = m.source_id
        parts = ["msg"] + (["edit"] if m.edited_ts is not None else []) \
            + [f"reaction:{i}" for i in range(len(m.reactions))]
        have = {p: state.event(room, sid, p) for p in parts}
        if not all(have.values()):
            posted += 1
            try:
                mxc = _mxc(client, state, m) if not (have["msg"] and have.get("edit", True)) \
                    else None
                if not have["msg"]:
                    reply = state.event(room, m.reply_to, "msg") if m.reply_to else None
                    etype, content = message_event(m, mxc, reply)
                    have["msg"] = client.send(room, m.sender, etype, content, m.ts,
                                              txn_id(room, sid, "msg"))
                    state.record(room, sid, "msg", have["msg"])
                    last_recorded = sid
                if m.edited_ts is not None and not have["edit"]:
                    content = edit_content(m, have["msg"], mxc)
                    have["edit"] = client.send(room, m.sender, "m.room.message", content,
                                               m.edited_ts, txn_id(room, sid, "edit"))
                    state.record(room, sid, "edit", have["edit"])
                for i, r in enumerate(m.reactions):
                    part = f"reaction:{i}"
                    if not have[part]:
                        content = reaction_content(have["msg"], r, i, m)
                        have[part] = client.send(room, r.sender, "m.reaction", content,
                                                 max(r.ts, m.ts), txn_id(room, sid, part))
                        state.record(room, sid, part, have[part])
            except ServerError as e:
                raise ServerError(f"{e} while posting {sid}; last recorded {last_recorded}") from None
        last_recorded = sid
        last_event = have[parts[-1]]
        n += 1
        if n % PROGRESS_EVERY == 0:
            report()
    if m is not None and n % PROGRESS_EVERY:
        report()
    return last_event


def finish(client: Client, state: State, room: str, last_event: str) -> None:
    client.unmute(room)
    client.mark_read(room, last_event)
    state.mark_finished(room)


def _placeholder(content: dict) -> str | None:
    if content.get("msgtype") != "m.notice":
        return None
    lines = str(content.get("body", "")).split("\n")
    if lines[0].startswith("Forwarded") and len(lines) > 1:
        lines = lines[1:]
    if lines[0].startswith("🔒 View-once"):
        return "view_once"
    if lines[0] in _PLACEHOLDER_DELETED:
        return "deleted"
    return None


def check(client: Client, state: State, room: str, expected: dict[str, int]) -> dict:
    """Per source: messages the readers yield (expected), recorded in the state, and tagged
    "msg" events found by paging the room as the owner. Plus duplicate tags and placeholders."""
    seen: dict[tuple[str, str], int] = {}
    in_room: dict[str, int] = {}
    placeholders = {"view_once": 0, "deleted": 0}
    token = None
    while True:
        page = client.messages(room, "owner", token)
        for ev in page.get("chunk", []):
            content = ev.get("content") or {}
            t = content.get(TAG)
            if not isinstance(t, dict):
                continue
            key = (str(t.get("id")), str(t.get("part")))
            seen[key] = seen.get(key, 0) + 1
            if key[1] == "msg":
                src = str(t.get("source"))
                in_room[src] = in_room.get(src, 0) + 1
                kind = _placeholder(content)
                if kind:
                    placeholders[kind] += 1
        nxt = page.get("end")
        if not page.get("chunk") or nxt is None or nxt == token:
            break
        token = nxt
    out: dict = {}
    for src in sorted(set(expected) | set(in_room)):
        out[src] = {"source": expected.get(src, 0), "state": state.count(room, src),
                    "room": in_room.get(src, 0)}
    out["duplicates"] = sorted(f"{i} {p}" for (i, p), c in seen.items() if c > 1)
    out["placeholders"] = placeholders
    return out


def check_ok(result: dict) -> bool:
    if result["duplicates"]:
        return False
    return all(len({v["source"], v["state"], v["room"]}) == 1
               for k, v in result.items() if k not in ("duplicates", "placeholders"))
