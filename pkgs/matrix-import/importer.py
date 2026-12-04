"""Posting the merged history into the room: start, run (resumable), finish, check.

Output is counts, months, source IDs and Matrix IDs only.
"""
import hashlib
import math
import time
from pathlib import Path
from typing import Callable, Iterable

from client import Client, ServerError, UploadTooLarge
from content import CONTENT_LIMIT, content_size, edit_content, message_event, reaction_content
from model import Message
from state import State

TAG = "org.indehome.import"
PROGRESS_EVERY = 1000
CHECK_PROGRESS_PAGES = 50
_PLACEHOLDER_DELETED = {"📷 Photo not available", "🎥 Video not available",
                        "🎤 Voice message not available", "📎 File not available"}


def txn_id(room: str, source_id: str, part: str) -> str:
    return hashlib.sha256(f"{room}\0{source_id}\0{part}".encode()).hexdigest()


class ImportFailed(Exception):
    """An unexpected error during posting, named by type and source IDs only."""


def start(client: Client, state: State) -> str:
    """The unfinished room from the state, or a new one. The room is recorded as soon as
    createRoom returns; joining, m.direct and muting run on every start (all idempotent), so a
    rerun repairs a half-done start. createRoom itself is never retried (see Client)."""
    room = state.room()
    if room is None:
        room = client.create_room()
        state.add_room(room)
    if client.user("bhavana") not in client.joined(room):
        client.join(room, "bhavana")  # a repeated join would add a new membership event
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


class _Rate:
    """Rate and ETA over the interval since the last line, counting only the work done (not
    what a resume skipped). Until a rate exists the line says "--" rather than a made-up ETA."""

    def __init__(self, clock: Callable[[], float]):
        self.clock = clock
        self.t = clock()
        self.done = 0
        self.rate: float | None = None

    def line(self, done: int, remaining: int) -> str:
        now = self.clock()
        dt, d = now - self.t, done - self.done
        if dt > 0 and d > 0:
            self.rate = d / dt
        self.t, self.done = now, done
        if self.rate is None:
            return "--/s ETA --"
        return f"{self.rate:.1f}/s ETA {_eta(remaining / self.rate)}"


def _month(ts_ms: int) -> str:
    return time.strftime("%Y-%m", time.gmtime(ts_ms / 1000))


RECONCILE_SCAN = 500   # events to look back through for our newest event
RECONCILE_PAGE = 50


def _reconcile(client: Client, state: State, room: str,
               retry: bool = True) -> tuple[str, str, str] | None:
    """Records our newest event in the room if it is not recorded yet.

    Sends go one at a time, so only our newest event can have been stored by Synapse without
    its answer reaching us; an as_token request has no device, so Synapse remembers its
    transaction IDs only in memory (lost on restart, cleared after ~30 minutes). Pages back
    as the owner past untagged events (joins, live messages) to the first tagged one and stops
    there: an older tagged event is never picked. Nothing tagged within RECONCILE_SCAN events
    means nothing to reconcile."""
    token, scanned = None, 0
    while scanned < RECONCILE_SCAN:
        page = client.back(room, token, min(RECONCILE_PAGE, RECONCILE_SCAN - scanned), retry=retry)
        chunk = page.get("chunk") or []
        for ev in chunk:
            t = (ev.get("content") or {}).get(TAG)
            if isinstance(t, dict) and t.get("id") and t.get("part"):
                sid, part = str(t["id"]), str(t["part"])
                if state.event(room, sid, part) is None:
                    state.record(room, sid, part, ev["event_id"])
                return sid, part, ev["event_id"]
        scanned += len(chunk)
        nxt = page.get("end")
        if not chunk or nxt is None or nxt == token:
            return None
        token = nxt
    return None


def run(client: Client, state: State, room: str, messages: Iterable[Message], *, total: int,
        stop_after: int | None = None, progress: Callable[[str], None] = print,
        clock: Callable[[], float] = time.monotonic) -> str | None:
    """Posts every part not yet in the state, one at a time, in order.

    Returns the room's last imported event, or None when stop_after messages were posted
    or there were no messages. stop_after counts messages that needed a send this run.
    Progress: a line every PROGRESS_EVERY messages and one at the end, also when it stops.
    """
    last_event = None
    last_recorded = "none"
    posted = n = 0
    rate = _Rate(clock)
    reconciled = False
    m = done = None

    def report():
        progress(f"{n}/{total} {_month(done.ts)} {rate.line(posted, total - n)}")

    def send(who, etype, content, ts, sid, part):
        def before_retry():
            found = _reconcile(client, state, room, retry=False)  # the send's backoff governs
            return found[2] if found and found[:2] == (sid, part) else None
        ev = client.send(room, who, etype, content, ts, txn_id(room, sid, part),
                         before_retry=before_retry)
        state.record(room, sid, part, ev)
        return ev

    for m in messages:
        if stop_after is not None and posted >= stop_after:
            if n % PROGRESS_EVERY:
                report()
            return None
        sid = m.source_id
        parts = ["msg"] + (["edit"] if m.edited_ts is not None else []) \
            + [f"reaction:{i}" for i in range(len(m.reactions))]
        have = {p: state.event(room, sid, p) for p in parts}
        if not all(have.values()):
            try:
                if not reconciled:
                    reconciled = True
                    _reconcile(client, state, room)
                    have = {p: state.event(room, sid, p) for p in parts}
                if not all(have.values()):
                    posted += 1
                    mxc = _mxc(client, state, m) \
                        if not (have["msg"] and have.get("edit", True)) else None
                    if not have["msg"]:
                        reply = state.event(room, m.reply_to, "msg") if m.reply_to else None
                        etype, content = message_event(m, mxc, reply)
                        have["msg"] = send(m.sender, etype, content, m.ts, sid, "msg")
                        last_recorded = sid
                    if m.edited_ts is not None and not have["edit"]:
                        content = edit_content(m, have["msg"], mxc)
                        have["edit"] = send(m.sender, "m.room.message", content, m.edited_ts,
                                            sid, "edit")
                    for i, r in enumerate(m.reactions):
                        part = f"reaction:{i}"
                        if not have[part]:
                            content = reaction_content(have["msg"], r, i, m)
                            have[part] = send(r.sender, "m.reaction", content, max(r.ts, m.ts),
                                              sid, part)
            except UploadTooLarge:
                raise
            except ServerError as e:
                raise ServerError(f"{e} while posting {sid}; last recorded {last_recorded}") from None
            except Exception as e:  # noqa: BLE001 - the message could quote data
                raise ImportFailed(f"failed ({type(e).__name__}) while posting {sid}; "
                                   f"last recorded {last_recorded}") from None
        last_recorded = sid
        last_event = have[parts[-1]]
        done = m
        n += 1
        if n % PROGRESS_EVERY == 0:
            report()
    if m is not None and n % PROGRESS_EVERY:
        report()
    return last_event


# Stand-ins as long as the real ones (or longer) for sizing contents without a server.
_SIZE_EVENT = "$" + "x" * 43
_SIZE_MXC = "mxc://" + "x" * 64 + "/" + "x" * 32


def preflight(messages: list[Message], max_upload: int) -> dict:
    """What would stop the build, found before anything is posted (no network): every part's
    content built as run() builds it, parts over CONTENT_LIMIT (after an edit's fallback went
    plain), files over max_upload, source IDs seen twice; plus the parts in all and the repeated
    reactions the readers dropped. Lists carry source IDs (and part names) only."""
    ids: dict[str, int] = {}
    over, big = [], []
    parts = dups = 0
    for m in messages:
        sid = m.source_id
        ids[sid] = ids.get(sid, 0) + 1
        dups += m.dup_reactions
        md = m.media
        mxc = None
        if md is not None and not md.missing and md.path is not None:
            mxc = _SIZE_MXC
            size = md.size if md.size is not None else Path(md.path).stat().st_size
            if size > max_upload:
                big.append(sid)
        contents = [("msg", message_event(m, mxc, _SIZE_EVENT if m.reply_to else None)[1])]
        if m.edited_ts is not None:
            contents.append(("edit", edit_content(m, _SIZE_EVENT, mxc)))
        contents += [(f"reaction:{i}", reaction_content(_SIZE_EVENT, r, i, m))
                     for i, r in enumerate(m.reactions)]
        parts += len(contents)
        over += [f"{sid} {part}" for part, c in contents if content_size(c) > CONTENT_LIMIT]
    return {"event_parts": parts, "duplicate_reactions_removed": dups,
            "parts_over_limit": over, "files_over_limit": big,
            "duplicate_source_ids": sorted(i for i, n in ids.items() if n > 1)}


def finish(client: Client, state: State, room: str, last_event: str | None) -> None:
    client.unmute(room)
    if last_event is not None:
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


def check(client: Client, state: State, room: str, expected: dict[str, int], *,
          progress: Callable[[str], None] = print,
          clock: Callable[[], float] = time.monotonic) -> dict:
    """Per source: messages the readers yield (expected), recorded in the state, and tagged
    "msg" events found by paging the room as the owner. Plus duplicate tags, placeholders, and
    every part (msg, edit, reactions): the state's event rows for the room against the tagged
    events in it, so an edit or reaction the database lost (a crash of a Postgres that never
    flushes) shows. Progress every CHECK_PROGRESS_PAGES pages, against the state's events."""
    total = state.db.execute("SELECT COUNT(*) FROM events WHERE room_id = ?", (room,)).fetchone()[0]
    rate = _Rate(clock)
    pages = events = 0
    seen: dict[tuple[str, str], int] = {}
    in_room: dict[str, int] = {}
    placeholders = {"view_once": 0, "deleted": 0}
    token = None
    while True:
        page = client.messages(room, "owner", token)
        pages += 1
        events += len(page.get("chunk", []))
        if pages % CHECK_PROGRESS_PAGES == 0:
            progress(f"checked {events}/{total} events {rate.line(events, max(0, total - events))}")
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
    out["events"] = {"state": total, "room": sum(seen.values())}
    return out


def check_ok(result: dict) -> bool:
    if result["duplicates"]:
        return False
    if result["events"]["state"] != result["events"]["room"]:
        return False
    return all(len({v["source"], v["state"], v["room"]}) == 1
               for k, v in result.items() if k not in ("duplicates", "placeholders", "events"))
