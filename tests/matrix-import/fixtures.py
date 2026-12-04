"""Synthetic export fixtures. Every text, caption, name and file name starts with SECRET-."""
import json
from pathlib import Path

TG_PEOPLE = {"user111": "owner", "user222": "bhavana"}


def _ent(text, type_="plain", **kw):
    return {"type": type_, "text": text, **kw}


def make_telegram_export(d: Path) -> dict:
    d = Path(d)
    (d / "photos").mkdir(parents=True, exist_ok=True)
    (d / "files").mkdir(exist_ok=True)
    (d / "stickers").mkdir(exist_ok=True)
    (d / "voice").mkdir(exist_ok=True)
    for rel, data in {
        "photos/SECRET-p.jpg": b"jpegdata",
        "files/SECRET-doc.pdf": b"pdfdata12",
        "files/SECRET-v.mp4": b"mp4",
        "files/SECRET-anim.mp4": b"gif",
        "files/SECRET-round.mp4": b"round",
        "files/SECRET-song.mp3": b"mp3mp3",
        "voice/SECRET-v.ogg": b"ogg",
        "stickers/SECRET-s.webp": b"webp",
        "stickers/SECRET-s.webm": b"webm",
        "stickers/SECRET-s.tgs": b"tgs",
        "stickers/SECRET-s-thumb.webp": b"thumb",
    }.items():
        (d / rel).write_bytes(data)

    def m(i, unix, sender="user111", **kw):
        return {"id": i, "type": "message", "date_unixtime": str(unix),
                "from_id": sender, **kw}

    msgs = [
        m(1, 1000, text="SECRET-plain",
          text_entities=[_ent("SECRET-plain")]),
        m(2, 1010, "user222", text=["SECRET-a ", {"type": "bold", "text": "SECRET-b"}],
          text_entities=[_ent("SECRET-a "), _ent("SECRET-b", "bold")],
          date="1970-01-01T05:46:50",  # local time, +05:30 from date_unixtime
          reply_to_message_id=1, edited_unixtime="1500",
          forwarded_from="SECRET-Fwd",
          reactions=[{"type": "emoji", "count": 2, "emoji": "👍",
                      "recent": [{"from_id": "user111", "date": "1970-01-01T05:47:00"}]},
                     {"type": "emoji", "count": 1, "emoji": "🔥"}]),
        m(3, 1020, photo="photos/SECRET-p.jpg", width=10, height=20,
          text="SECRET-cap", text_entities=[_ent("SECRET-cap")]),
        m(4, 1030, file="files/SECRET-v.mp4", media_type="video_file",
          mime_type="video/mp4", file_name="SECRET-v.mp4", width=5, height=6,
          duration_seconds=7, text="", text_entities=[]),
        m(5, 1040, file="files/SECRET-anim.mp4", media_type="animation",
          mime_type="video/mp4", text_entities=[]),
        m(6, 1050, file="files/SECRET-round.mp4", media_type="video_message",
          mime_type="video/mp4", duration_seconds=3, text_entities=[]),
        m(7, 1060, file="voice/SECRET-v.ogg", media_type="voice_message",
          mime_type="audio/ogg", duration_seconds=4, text_entities=[]),
        m(8, 1070, file="files/SECRET-song.mp3", media_type="audio_file",
          mime_type="audio/mpeg", file_name="SECRET-song.mp3", duration_seconds=9,
          text_entities=[]),
        m(9, 1080, file="files/SECRET-doc.pdf", mime_type="application/pdf",
          file_name="SECRET-doc.pdf", text_entities=[]),
        m(10, 1090, file="stickers/SECRET-s.webp", media_type="sticker",
          mime_type="image/webp", sticker_emoji="😀", width=512, height=512,
          text_entities=[]),
        m(11, 1100, file="stickers/SECRET-s.webm", media_type="sticker",
          mime_type="video/webm", sticker_emoji="😀", text_entities=[]),
        m(12, 1110, file="stickers/SECRET-s.tgs", media_type="sticker",
          mime_type="application/x-tgsticker", sticker_emoji="😀",
          thumbnail="stickers/SECRET-s-thumb.webp", text_entities=[]),
        m(13, 1120, file="stickers/SECRET-s.tgs", media_type="sticker",
          mime_type="application/x-tgsticker", sticker_emoji="🎉", text_entities=[]),
        m(14, 1130, photo="(File not included. Change data exporting settings to download.)",
          self_destruct_period_seconds=10, text="SECRET-once",
          text_entities=[_ent("SECRET-once")]),
        m(15, 1140, file="(File not included. Change data exporting settings to download.)",
          self_destruct_period_seconds=10, text_entities=[]),
        m(16, 1150, photo="photos/SECRET-gone.jpg", text_entities=[]),
        {"id": 17, "type": "service", "date_unixtime": "1160", "actor_id": "user222",
         "action": "phone_call", "duration_seconds": 42, "discard_reason": "hangup"},
        {"id": 18, "type": "service", "date_unixtime": "1170", "actor_id": "user111",
         "action": "phone_call", "discard_reason": "missed"},
        {"id": 19, "type": "service", "date_unixtime": "1180", "actor_id": "user111",
         "action": "pin_message", "message_id": 1},
        {"id": 20, "type": "service", "date_unixtime": "1190", "actor_id": "user111",
         "action": "pin_message", "message_id": 2},
        {"id": 21, "type": "service", "date_unixtime": "1200", "actor_id": "user111",
         "action": "set_chat_wallpaper"},
        m(22, 1210, location_information={"latitude": 12.5, "longitude": 77.25},
          text_entities=[]),
        m(23, 1220, contact_information={"first_name": "SECRET-First",
                                         "last_name": "SECRET-Last",
                                         "phone_number": "+000 SECRET"},
          text_entities=[]),
        m(24, 1230, poll={"question": "SECRET-Q?", "closed": False, "total_voters": 1,
                          "answers": [{"text": "SECRET-A1", "voters": 1, "chosen": False},
                                      {"text": "SECRET-A2", "voters": 0, "chosen": False}]},
          text_entities=[]),
        m(27, 1235, file="(File not included. Change data exporting settings to download.)",
          media_type="voice_message", self_destruct_period_seconds=10, text_entities=[]),
        m(26, 1240, text="", text_entities=[]),
        # out of order: lower date, higher id
        m(25, 990, text="SECRET-early", text_entities=[_ent("SECRET-early")]),
    ]
    (d / "result.json").write_text(json.dumps(
        {"name": "SECRET-Chat", "type": "personal_chat", "id": 1, "messages": msgs}))
    return dict(TG_PEOPLE)
