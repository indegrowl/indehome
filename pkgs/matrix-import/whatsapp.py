"""Reader for the WhatsApp Android msgstore.db (opened read-only).

Schema and call-result semantics follow KnugiHK/WhatsApp-Chat-Exporter
(MIT, android_handler.py). Nothing here logs texts, names or JIDs.
"""
import sqlite3
from pathlib import Path
from typing import Iterator
from urllib.parse import quote

from content import whatsapp_markup_to_html
from model import Media, Message, Reaction, dedupe_reactions, sort_key

_MEDIA_TYPES = {1: "image", 2: "audio", 3: "video", 9: "file", 13: "video", 20: "sticker"}
_VIEW_ONCE = {42: "image", 43: "video", 82: "voice"}
_SKIP = {15, 7}  # revoked, system


def _connect(db: Path) -> sqlite3.Connection:
    uri = "file:" + quote(str(Path(db).resolve())) + "?mode=ro"
    return sqlite3.connect(uri, uri=True)


def _vcard(v: str | None) -> str:
    name = tel = None
    for line in (v or "").splitlines():
        key, _, val = line.partition(":")
        key = key.split(";")[0].upper()
        if key == "FN" and name is None:
            name = val.strip()
        elif key == "TEL" and tel is None:
            tel = val.strip()
    return " ".join(x for x in ("👤 Contact:", name, tel) if x)


class _Data:
    """Side tables, loaded in bulk for the chats of interest."""

    def __init__(self, c: sqlite3.Connection, chats: list[str]):
        q = ",".join("?" * len(chats))
        self.chat_n = {}
        for n, j in enumerate(chats, 1):
            row = c.execute("SELECT chat._id FROM chat JOIN jid ON jid._id = chat.jid_row_id"
                            " WHERE jid.raw_string = ?", (j,)).fetchone()
            if row is None:
                raise ValueError(f"whatsapp chat {n} not found")
            if row[0] in self.chat_n:
                raise ValueError(f"whatsapp chat {n} listed twice")
            self.chat_n[row[0]] = n
        ids = ",".join(map(str, self.chat_n)) or "NULL"
        sel = f"message_row_id IN (SELECT _id FROM message WHERE chat_row_id IN ({ids}))"
        self.media = {r[0]: r[1:] for r in c.execute(
            "SELECT message_row_id, file_path, mime_type, width, height, media_duration,"
            f" media_name, media_caption FROM message_media WHERE {sel}")}
        self.quoted = {r[0]: r[1:] for r in c.execute(
            "SELECT message_row_id, parent_message_chat_row_id, key_id FROM message_quoted"
            f" WHERE {sel}")}
        self.edits = {r[0]: r[1] for r in c.execute(
            f"SELECT message_row_id, edited_timestamp FROM message_edit_info WHERE {sel}")}
        self.forwarded = {r[0] for r in c.execute(
            f"SELECT message_row_id FROM message_forwarded WHERE {sel}")}
        self.location = {r[0]: r[1:] for r in c.execute(
            f"SELECT message_row_id, latitude, longitude FROM message_location WHERE {sel}")}
        self.vcard = {r[0]: r[1] for r in c.execute(
            f"SELECT message_row_id, vcard FROM message_vcard WHERE {sel}")}
        self.poll: dict[int, list[str]] = {}
        for mid, name in c.execute(
                f"SELECT message_row_id, option_name FROM message_poll_option WHERE {sel}"
                " ORDER BY _id"):
            self.poll.setdefault(mid, []).append(name or "")
        self.call = {r[0]: r[1:] for r in c.execute(
            "SELECT m.message_row_id, l.from_me, l.video_call, l.duration, l.call_result"
            " FROM message_call_log m JOIN call_log l ON l._id = m.call_log_row_id"
            f" WHERE m.{sel}")}
        self.reactions: dict[int, list[Reaction]] = {}
        for pid, me, ts, rx in c.execute(
                "SELECT a.parent_message_row_id, a.from_me, a.timestamp, r.reaction"
                " FROM message_add_on a JOIN message_add_on_reaction r"
                " ON r.message_add_on_row_id = a._id ORDER BY a._id"):
            if rx:
                self.reactions.setdefault(pid, []).append(
                    Reaction("owner" if me else "bhavana", rx, ts))


def _media(typ: int, row, media_root: Path) -> Media:
    path_rel, mime, w, h, dur, name = row[:6]
    if typ in _VIEW_ONCE:
        return Media(kind=_VIEW_ONCE[typ], path=None, mimetype=mime, name=None, size=None,
                     width=w, height=h, duration_ms=None, missing="view_once")
    kind = _MEDIA_TYPES[typ]
    if kind == "audio" and ("Voice Notes" in (path_rel or "") or "opus" in (mime or "")):
        kind = "voice"
    path, size, missing = None, None, "deleted"
    if path_rel:
        root = Path(media_root).resolve()
        p = (root / path_rel).resolve()
        if p.is_relative_to(root) and p.is_file():
            path, size, missing = p, p.stat().st_size, None
    return Media(kind=kind, path=path, mimetype=mime, name=name or None, size=size,
                 width=w, height=h, duration_ms=None if dur is None else int(dur) * 1000,
                 missing=missing)


def _convert(r, d: _Data, media_root: Path):
    """Returns (Message | None, skipped_type | None)."""
    mid, chat, me, key, ts, typ, text, sort_id = r
    n = d.chat_n[chat]
    typ = typ or 0
    if typ in _SKIP:
        return None, typ
    base = dict(source="whatsapp", source_id=f"whatsapp:{n}:{key}", seq=sort_id or 0, ts=ts,
                sender="owner" if me else "bhavana")
    kind, media, html, call = "text", None, None, None
    text = text or ""
    if typ in _MEDIA_TYPES or typ in _VIEW_ONCE:
        row = d.media.get(mid, (None,) * 7)
        media, kind = _media(typ, row, media_root), "media"
        text = text or row[6] or ""
    elif typ == 90:
        c = d.call.get(mid)
        if c is None:
            return None, typ
        cme, video, dur, result = c
        base["sender"] = "owner" if cme else "bhavana"
        kind, text = "call", ""
        call = {"video": bool(video), "duration_s": int(dur or 0), "missed": result != 5}
    elif typ == 5 and mid in d.location:
        kind, text = "location", "📍 Location: {}, {}".format(*d.location[mid])
    elif typ == 4 and mid in d.vcard:
        kind, text = "contact", _vcard(d.vcard[mid])
    elif typ == 66 and mid in d.poll:
        kind, text = "poll", "\n".join([f"📊 Poll: {text}"] + d.poll[mid])
    elif not text:
        return None, typ
    if kind in ("text", "media") and text:
        html = whatsapp_markup_to_html(text)
    q = d.quoted.get(mid)
    reply = None
    if q and q[0] in d.chat_n and q[1]:
        reply = f"whatsapp:{d.chat_n[q[0]]}:{q[1]}"
    reactions, dups = dedupe_reactions(d.reactions.get(mid, ()))
    return Message(**base, kind=kind, text=text, html=html, media=media, reply_to=reply,
                   reactions=reactions, edited_ts=d.edits.get(mid),
                   forwarded_from="" if mid in d.forwarded else None, call=call,
                   dup_reactions=dups), None


def _rows(db: Path, media_root: Path, chats: list[str]):
    c = _connect(db)
    try:
        d = _Data(c, chats)
        ids = ",".join(map(str, d.chat_n)) or "NULL"
        rows = c.execute(
            "SELECT _id, chat_row_id, from_me, key_id, timestamp, message_type, text_data,"
            f" sort_id FROM message WHERE chat_row_id IN ({ids})").fetchall()
        return [_convert(r, d, media_root) for r in rows]
    finally:
        c.close()


def read_whatsapp(db: Path, media_root: Path, chats: list[str]) -> Iterator[Message]:
    out = [m for m, _ in _rows(db, media_root, chats) if m is not None]
    out.sort(key=sort_key)
    return iter(out)


def whatsapp_stats(db: Path, media_root: Path, chats: list[str]) -> dict:
    kinds: dict[str, int] = {}
    skipped: dict[str, int] = {}
    view_once = media_bytes = deleted = 0
    for m, skip in _rows(db, media_root, chats):
        if m is None:
            skipped[str(skip)] = skipped.get(str(skip), 0) + 1
            continue
        label = m.media.kind if m.media else m.kind
        kinds[label] = kinds.get(label, 0) + 1
        if m.media:
            view_once += m.media.missing == "view_once"
            deleted += m.media.missing == "deleted"
            media_bytes += m.media.size or 0
    return {"kinds": kinds, "view_once": view_once, "deleted": deleted,
            "skipped": skipped, "media_bytes": media_bytes}
