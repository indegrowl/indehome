"""Message model shared by the WhatsApp and Telegram readers, and the merge."""
import heapq
from dataclasses import dataclass
from pathlib import Path
from typing import Iterable, Iterator


@dataclass(frozen=True)
class Media:
    kind: str            # "image" | "video" | "audio" | "voice" | "file" | "sticker"
    path: Path | None    # None = not available
    mimetype: str | None
    name: str | None     # original file name, never logged
    size: int | None
    width: int | None
    height: int | None
    duration_ms: int | None
    missing: str | None  # None | "deleted" | "view_once"


@dataclass(frozen=True)
class Reaction:
    sender: str          # "owner" | "bhavana"
    key: str
    ts: int              # ms


@dataclass(frozen=True)
class Message:
    source: str          # "whatsapp" | "telegram"
    source_id: str
    seq: int
    sender: str          # "owner" | "bhavana"
    ts: int              # ms since epoch, UTC
    kind: str            # "text" | "media" | "call" | "location" | "contact" | "poll"
    text: str = ""       # plain text, or the caption for media
    html: str | None = None
    media: Media | None = None
    reply_to: str | None = None
    reactions: tuple[Reaction, ...] = ()
    edited_ts: int | None = None
    forwarded_from: str | None = None   # a name, "" if unknown, None if not forwarded
    call: dict | None = None            # {"video": bool, "duration_s": int, "missed": bool}


SOURCE_RANK = {"whatsapp": 0, "telegram": 1}


def sort_key(m: Message) -> tuple[int, int, int]:
    return (m.ts, SOURCE_RANK[m.source], m.seq)


def merge(*streams: Iterable[Message]) -> Iterator[Message]:
    """Merge streams that are each already sorted by sort_key."""
    return heapq.merge(*streams, key=sort_key)
