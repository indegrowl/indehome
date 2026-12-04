"""Reader for the Telegram Desktop JSON export (result.json)."""
import calendar
import json
from datetime import datetime
from pathlib import Path
from typing import Iterator

from content import telegram_entities_to_html
from model import Media, Message, Reaction, dedupe_reactions, sort_key

_EXT_MIME = {".jpg": "image/jpeg", ".jpeg": "image/jpeg", ".png": "image/png",
             ".webp": "image/webp", ".webm": "video/webm"}
_MEDIA_KINDS = {"video_file": "video", "animation": "video", "video_message": "video",
                "voice_message": "voice", "audio_file": "audio", "sticker": "sticker"}


class UnknownSender(Exception):
    """Carries the source ID only."""


def _load(export: Path) -> list[dict]:
    with open(Path(export) / "result.json", encoding="utf-8") as f:
        return json.load(f)["messages"]


def _ms(v) -> int:
    return int(v) * 1000


EMPTY = object()  # skip marker for messages with no content at all


def _naive_s(v) -> int:
    """Seconds for an ISO local-time string (read as if UTC) or a plain number."""
    if isinstance(v, str) and not v.lstrip("-").isdigit():
        return calendar.timegm(datetime.fromisoformat(v).timetuple())
    return int(v)


def _react_ms(r: dict, raw: dict) -> int:
    if "date_unixtime" in r:
        return _ms(r["date_unixtime"])
    d = r["date"]
    if isinstance(d, str) and not d.lstrip("-").isdigit():
        offset = _naive_s(raw["date"]) - int(raw["date_unixtime"]) if "date" in raw else 0
        return (_naive_s(d) - offset) * 1000
    return _ms(d)


def _entities(raw: dict) -> list[dict]:
    ents = raw.get("text_entities")
    if ents is None:
        t = raw.get("text", "")
        ents = [{"type": "plain", "text": t}] if isinstance(t, str) else [
            {"type": "plain", "text": p} if isinstance(p, str) else p for p in t]
    return ents


def _media(raw: dict, export: Path) -> tuple[Media | None, str | None]:
    """Returns (media, sticker_text_fallback)."""
    mt = raw.get("media_type")
    rel = raw.get("photo") or raw.get("file")
    if not rel:
        return None, None
    mime = raw.get("mime_type")
    if "photo" in raw:
        kind = "image"
    elif mt in _MEDIA_KINDS:
        kind = _MEDIA_KINDS[mt]
    else:
        kind = "file"
    if raw.get("self_destruct_period_seconds") and rel.startswith("(File"):
        vkind = "image" if "photo" in raw else _MEDIA_KINDS.get(mt, "video")
        return Media(kind=vkind, path=None, mimetype=None, name=None, size=None,
                     width=None, height=None, duration_ms=None,
                     missing="view_once"), None
    if kind == "sticker" and mime == "application/x-tgsticker":
        rel = raw.get("thumbnail")
        if not rel or rel.startswith("(File"):
            return None, raw.get("sticker_emoji", "")
        mime = _EXT_MIME.get(Path(rel).suffix.lower(), "image/webp")
    if kind == "image" and not mime:
        mime = _EXT_MIME.get(Path(rel).suffix.lower(), "image/jpeg")
    path = None if rel.startswith("(File") else Path(export) / rel
    missing, size = None, None
    if path is None or not path.is_file():
        path, missing = None, "deleted"
    else:
        size = path.stat().st_size
    dur = raw.get("duration_seconds")
    return Media(kind=kind, path=path, mimetype=mime, name=raw.get("file_name"),
                 size=size, width=raw.get("width"), height=raw.get("height"),
                 duration_ms=None if dur is None else _ms(dur), missing=missing), None


def _special(raw: dict) -> tuple[str, str] | None:
    if "location_information" in raw:
        loc = raw["location_information"]
        return "location", f"📍 Location: {loc['latitude']}, {loc['longitude']}"
    if "contact_information" in raw:
        c = raw["contact_information"]
        name = " ".join(x for x in (c.get("first_name"), c.get("last_name")) if x)
        return "contact", " ".join(x for x in ("👤 Contact:", name, c.get("phone_number")) if x)
    if "poll" in raw:
        p = raw["poll"]
        return "poll", "\n".join([f"📊 Poll: {p.get('question', '')}"]
                                 + [a.get("text", "") for a in p.get("answers", [])])
    return None


def _convert(raw: dict, export: Path, people: dict | None):
    """Returns (Message | None, skipped_action | None)."""
    sid = f"telegram:{raw['id']}"

    def who(key):
        if people is None:  # (stats: no mapping; the raw ID keeps senders apart)
            return str(key)
        if key not in people:
            raise UnknownSender(sid)
        return people[key]

    base = dict(source="telegram", source_id=sid, seq=int(raw["id"]),
                ts=_ms(raw["date_unixtime"]))
    if raw.get("type") == "service":
        if raw.get("action") != "phone_call":
            return None, raw.get("action", "unknown")
        dur = raw.get("duration_seconds") or 0
        return Message(**base, sender=who(raw.get("actor_id")), kind="call",
                       call={"video": False, "duration_s": int(dur),
                             "missed": raw.get("discard_reason") == "missed"}), None
    sender = who(raw.get("from_id"))
    ents = _entities(raw)
    text = "".join(e.get("text", "") for e in ents)
    html = telegram_entities_to_html(ents)
    kind, media = "text", None
    special = _special(raw)
    if special:
        kind, text = special
        html = None
    else:
        media, fallback = _media(raw, export)
        if media:
            kind = "media"
        elif fallback is not None:
            text, html = fallback, None
    reactions, dups = dedupe_reactions(
        Reaction(who(r["from_id"]), rx.get("emoji", ""), _react_ms(r, raw))
        for rx in raw.get("reactions") or [] if rx.get("type", "emoji") == "emoji"
        for r in rx.get("recent") or [])
    if kind == "text" and not text and not reactions:
        return None, EMPTY
    edited = raw.get("edited_unixtime")
    reply = raw.get("reply_to_message_id")
    return Message(**base, sender=sender, kind=kind, text=text, html=html, media=media,
                   reply_to=None if reply is None else f"telegram:{reply}",
                   reactions=reactions, edited_ts=None if edited is None else _ms(edited),
                   # a forward from a hidden account has "forwarded_from": null: still a forward
                   forwarded_from=(raw["forwarded_from"] or "") if "forwarded_from" in raw else None,
                   dup_reactions=dups), None


def read_telegram(export: Path, people: dict[str, str]) -> Iterator[Message]:
    out = []
    for raw in _load(export):
        m, _ = _convert(raw, export, people)
        if m is not None:
            out.append(m)
    out.sort(key=sort_key)
    return iter(out)


def telegram_stats(export: Path) -> dict:
    kinds: dict[str, int] = {}
    skipped: dict[str, int] = {}
    view_once = media_bytes = no_sender = empty = 0
    for raw in _load(export):
        for rx in raw.get("reactions") or []:
            if not rx.get("recent"):
                no_sender += 1
        m, skip = _convert(raw, export, None)
        if skip is EMPTY:
            empty += 1
        elif skip:
            skipped[skip] = skipped.get(skip, 0) + 1
        if m is None:
            continue
        label = m.media.kind if m.media else m.kind
        kinds[label] = kinds.get(label, 0) + 1
        if m.media:
            view_once += m.media.missing == "view_once"
            media_bytes += m.media.size or 0
    return {"kinds": kinds, "view_once": view_once, "skipped_actions": skipped,
            "media_bytes": media_bytes, "reactions_without_sender": no_sender, "empty": empty}
