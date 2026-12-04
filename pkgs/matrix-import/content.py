"""Matrix event contents for imported messages. Never logs message text."""
import html as _html
import json
import re

from model import Message, Reaction

HTML = "org.matrix.custom.html"
# Synapse refuses an event over 65,536 bytes (MAX_PDU_SIZE: the whole signed event). The content
# stays under this, leaving room for the rest (IDs, hashes, signatures, auth events).
CONTENT_LIMIT = 60_000


def content_size(c: dict) -> int:
    """Bytes of the content as Synapse encodes it (compact UTF-8 JSON)."""
    return len(json.dumps(c, ensure_ascii=False, separators=(",", ":")).encode())

_TG_TAGS = {
    "bold": "strong", "italic": "em", "underline": "u",
    "strikethrough": "del", "code": "code", "blockquote": "blockquote",
}


def _esc(s: str, br: bool = True) -> str:
    out = _html.escape(s)
    return out.replace("\n", "<br>") if br else out


def telegram_entities_to_html(entities: list[dict]) -> str | None:
    parts, marked = [], False
    for e in entities:
        t, text = e.get("type", "plain"), e.get("text", "")
        if t in _TG_TAGS:
            tg = _TG_TAGS[t]
            parts.append(f"<{tg}>{_esc(text)}</{tg}>")
        elif t == "pre":
            parts.append(f"<pre><code>{_esc(text, br=False)}</code></pre>")
        elif t == "spoiler":
            parts.append(f"<span data-mx-spoiler>{_esc(text)}</span>")
        elif t in ("text_link", "link"):
            href = e.get("href") or text
            if t == "link" and "://" not in href:
                href = "https://" + href
            parts.append(f'<a href="{_html.escape(href)}">{_esc(text)}</a>')
        else:
            parts.append(_esc(text))
            continue
        marked = True
    return "".join(parts) if marked else None


_WA_CODE = re.compile(r"```(.+?)```", re.S)
_WA_MARKERS = "*_~"


def _span_alt(c: str) -> str:
    e = re.escape(c)
    return (rf"(?<![^\W_]|{e}){e}(?![\s{e}])(.+?)(?<![\s{e}]){e}(?![^\W_]|{e})")


_WA_SPAN = re.compile("|".join(_span_alt(c) for c in _WA_MARKERS))
_WA_URL = re.compile(r"(?:\S+://|www\.)\S+")
_WA_TAG = {"*": "strong", "_": "em", "~": "del"}


def _wa_spans(s: str) -> tuple[str, bool]:
    """Escaped output for one non-code run, and whether any markup matched."""
    out, pos, found = [], 0, False
    for mt in _WA_SPAN.finditer(s):
        inner, _ = _wa_spans(mt.group(mt.lastindex))
        tg = _WA_TAG[_WA_MARKERS[mt.lastindex - 1]]
        out.append(_esc(s[pos:mt.start()]))
        out.append(f"<{tg}>{inner}</{tg}>")
        pos, found = mt.end(), True
    out.append(_esc(s[pos:]))
    return "".join(out), found


def _wa_masked(s: str) -> tuple[str, bool]:
    """Like _wa_spans, but leaves URL runs untouched."""
    urls: list[str] = []

    def hide(mt):
        urls.append(mt.group(0))
        return chr(0xE000 + len(urls) - 1)
    out, found = _wa_spans(_WA_URL.sub(hide, s))
    for i, u in enumerate(urls):
        out = out.replace(chr(0xE000 + i), _esc(u))
    return out, found


def whatsapp_markup_to_html(text: str) -> str | None:
    out, pos, found = [], 0, False
    for mt in _WA_CODE.finditer(text):
        seg, f = _wa_masked(text[pos:mt.start()])
        out += [seg, f"<code>{_esc(mt.group(1))}</code>"]
        pos, found = mt.end(), True
    seg, f = _wa_masked(text[pos:])
    out.append(seg)
    return "".join(out) if (found or f) else None


def tag(m: Message, part: str) -> dict:
    return {"org.indehome.import":
            {"source": m.source, "id": m.source_id, "part": part}}


def _minutes(secs: int) -> str:
    return "<1 min" if secs < 60 else f"{-(-secs // 60)} min"


def _placeholder(m: Message) -> str:
    md = m.media
    if md.missing == "view_once":
        if md.kind == "video":
            return "🔒 View-once video"
        if md.kind == "image":
            return "🔒 View-once photo"
        if md.kind in ("voice", "audio"):
            return "🔒 View-once voice message"
        return "📎 File not available"
    return {"image": "📷 Photo not available",
            "video": "🎥 Video not available",
            "voice": "🎤 Voice message not available"
            }.get(md.kind, "📎 File not available")


def _visible(m: Message) -> tuple[str, str | None]:
    """(plain, html) of the text the message shows, with forward line."""
    if m.kind == "call":
        c = m.call or {}
        if c.get("missed"):
            plain = "📞 Missed call"
        else:
            icon, label = ("📹", "Video call") if c.get("video") else ("📞", "Call")
            plain = f"{icon} {label}, {_minutes(c.get('duration_s', 0))}"
        html = m.html
    elif m.media is not None and m.media.missing:
        plain = _placeholder(m)
        if m.text:
            plain += "\n" + m.text
        html = None if not m.html else _esc(plain.split("\n")[0]) + "<br>" + m.html
    else:
        plain, html = m.text, m.html
    if m.forwarded_from is not None:
        line = f"Forwarded from {m.forwarded_from}" if m.forwarded_from else "Forwarded"
        head = f"<em>{_esc(line)}</em><br>"
        if plain:
            html = head + (html if html is not None else _esc(plain))
            plain = line + "\n" + plain
        else:
            html, plain = head[:-4], line
    return plain, html


def _content(m: Message, mxc: str | None) -> tuple[str, dict]:
    md = m.media
    plain, html = _visible(m)
    c: dict = {}
    etype = "m.room.message"
    if m.kind == "call" or (md is not None and md.missing):
        c["msgtype"] = "m.notice"
    elif md is None:
        c["msgtype"] = "m.text"
    else:
        info = {k: v for k, v in (("mimetype", md.mimetype), ("size", md.size),
                                  ("w", md.width), ("h", md.height),
                                  ("duration", md.duration_ms)) if v is not None}
        if md.kind == "sticker":
            etype = "m.sticker"
            plain, html = m.text or "Sticker", None
        else:
            c["msgtype"] = {"image": "m.image", "video": "m.video",
                            "audio": "m.audio", "voice": "m.audio"}.get(md.kind, "m.file")
            if not plain:
                plain = md.name or md.kind
            elif md.name:
                c["filename"] = md.name
            if md.kind == "voice":
                c["org.matrix.msc3245.voice"] = {}
                c["org.matrix.msc1767.audio"] = {"duration": md.duration_ms or 0}
        if mxc:
            c["url"] = mxc
        if info:
            c["info"] = info
    c["body"] = plain
    if html is not None:
        c["format"] = HTML
        c["formatted_body"] = html
    return etype, c


def message_event(m: Message, mxc: str | None,
                  reply_event: str | None) -> tuple[str, dict]:
    etype, c = _content(m, mxc)
    if reply_event:
        c["m.relates_to"] = {"m.in_reply_to": {"event_id": reply_event}}
    c.update(tag(m, "msg"))
    return etype, c


def edit_content(m: Message, original_event: str,
                 mxc: str | None = None) -> dict:
    _, new = _content(m, mxc)
    c = {"msgtype": "m.text", "body": "* " + new["body"],
         "m.new_content": new,
         "m.relates_to": {"rel_type": "m.replace", "event_id": original_event}}
    if "formatted_body" in new:
        c["format"] = HTML
        c["formatted_body"] = "* " + new["formatted_body"]
    c.update(tag(m, "edit"))
    # An edit carries the text up to four times. Too big: the fallback (what old clients show)
    # goes plain first, then the new content too. Still too big: the pre-flight refuses it.
    if content_size(c) > CONTENT_LIMIT:
        c.pop("format", None)
        c.pop("formatted_body", None)
    if content_size(c) > CONTENT_LIMIT:
        new.pop("format", None)
        new.pop("formatted_body", None)
    return c


def reaction_content(target_event: str, r: Reaction, index: int,
                     m: Message) -> dict:
    c = {"m.relates_to": {"rel_type": "m.annotation",
                          "event_id": target_event, "key": r.key}}
    c.update(tag(m, f"reaction:{index}"))
    return c
