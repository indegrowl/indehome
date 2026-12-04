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


# --- WhatsApp msgstore.db (schema only, real column lists) ---

_WA_SCHEMA = """
CREATE TABLE jid (_id INTEGER PRIMARY KEY, user TEXT, server TEXT, raw_string TEXT);
CREATE TABLE chat (_id INTEGER PRIMARY KEY, jid_row_id INTEGER);
CREATE TABLE message (_id INTEGER PRIMARY KEY, chat_row_id INTEGER, from_me INTEGER,
  key_id TEXT, sender_jid_row_id INTEGER, status INTEGER, timestamp INTEGER,
  received_timestamp INTEGER, message_type INTEGER, text_data TEXT, starred INTEGER,
  sort_id INTEGER, view_mode INTEGER);
CREATE TABLE message_media (message_row_id INTEGER, chat_row_id INTEGER, file_path TEXT,
  file_size INTEGER, width INTEGER, height INTEGER, mime_type TEXT, file_length INTEGER,
  media_name TEXT, media_duration INTEGER, media_caption TEXT, is_animated_sticker INTEGER);
CREATE TABLE message_quoted (message_row_id INTEGER, chat_row_id INTEGER,
  parent_message_chat_row_id INTEGER, from_me INTEGER, key_id TEXT, timestamp INTEGER,
  message_type INTEGER, text_data TEXT);
CREATE TABLE message_add_on (_id INTEGER PRIMARY KEY, chat_row_id INTEGER, from_me INTEGER,
  key_id TEXT, parent_message_row_id INTEGER, timestamp INTEGER, message_add_on_type INTEGER);
CREATE TABLE message_add_on_reaction (message_add_on_row_id INTEGER, reaction TEXT,
  sender_timestamp INTEGER);
CREATE TABLE message_edit_info (message_row_id INTEGER, original_key_id TEXT,
  edited_timestamp INTEGER, sender_timestamp INTEGER);
CREATE TABLE message_forwarded (message_row_id INTEGER, forward_score INTEGER);
CREATE TABLE message_location (message_row_id INTEGER, chat_row_id INTEGER, latitude REAL,
  longitude REAL, place_name TEXT, place_address TEXT, url TEXT);
CREATE TABLE message_vcard (_id INTEGER PRIMARY KEY, message_row_id INTEGER, vcard TEXT);
CREATE TABLE message_poll (message_row_id INTEGER);
CREATE TABLE message_poll_option (_id INTEGER PRIMARY KEY, message_row_id INTEGER,
  option_name TEXT, vote_total INTEGER);
CREATE TABLE message_call_log (message_row_id INTEGER, call_log_row_id INTEGER);
CREATE TABLE call_log (_id INTEGER PRIMARY KEY, jid_row_id INTEGER, from_me INTEGER,
  call_id TEXT, timestamp INTEGER, video_call INTEGER, duration INTEGER, call_result INTEGER);
CREATE TABLE message_revoked (message_row_id INTEGER, revoked_key_id TEXT);
"""

WA_JIDS = ["SECRET-1@s.whatsapp.net", "SECRET-2@s.whatsapp.net"]


def make_msgstore(path: Path, media_root: Path) -> list[str]:
    import sqlite3
    path, media_root = Path(path), Path(media_root)
    for rel, data in {
        "Media/WhatsApp Images/SECRET-a.jpg": b"jpg",
        "Media/WhatsApp Voice Notes/SECRET-v.opus": b"opus",
        "Media/WhatsApp Audio/SECRET-s.mp3": b"mp3mp3",
        "Media/WhatsApp Documents/SECRET-d.pdf": b"pdfpdf",
    }.items():
        p = media_root / rel
        p.parent.mkdir(parents=True, exist_ok=True)
        p.write_bytes(data)
    outside = media_root.parent / "SECRET-outside.jpg"
    outside.write_bytes(b"outside")
    db = sqlite3.connect(path)
    db.executescript(_WA_SCHEMA)
    for i, j in enumerate(WA_JIDS, 1):
        db.execute("INSERT INTO jid VALUES (?,?,?,?)", (i, j.split("@")[0], "s.whatsapp.net", j))
        db.execute("INSERT INTO chat VALUES (?,?)", (i, i))

    def msg(i, chat, me, key, ts, typ, text=None):
        db.execute("INSERT INTO message (_id, chat_row_id, from_me, key_id, timestamp,"
                   " message_type, text_data, sort_id) VALUES (?,?,?,?,?,?,?,?)",
                   (i, chat, me, key, ts, typ, text, i * 10))

    def media(i, chat, path_, mime=None, size=None, w=None, h=None, dur=None,
              name=None, cap=None):
        db.execute("INSERT INTO message_media (message_row_id, chat_row_id, file_path,"
                   " file_size, width, height, mime_type, media_name, media_duration,"
                   " media_caption) VALUES (?,?,?,?,?,?,?,?,?,?)",
                   (i, chat, path_, size, w, h, mime, name, dur, cap))

    # chat 1
    msg(1, 1, 1, "K1", 5000, 0, "SECRET-hello *bold*")
    msg(2, 1, 0, "K2", 6000, 0, "SECRET-reply")
    db.execute("INSERT INTO message_quoted (message_row_id, chat_row_id,"
               " parent_message_chat_row_id, key_id) VALUES (2,1,1,'K1')")
    db.execute("INSERT INTO message_add_on VALUES (1,1,1,'A1',2,7000,56)")
    db.execute("INSERT INTO message_add_on_reaction VALUES (1,'👍',7000)")
    db.execute("INSERT INTO message_add_on VALUES (2,1,0,'A2',2,7100,56)")
    db.execute("INSERT INTO message_add_on_reaction VALUES (2,'',7100)")
    db.execute("INSERT INTO message_add_on VALUES (3,1,0,'A3',2,7200,74)")
    db.execute("INSERT INTO message_edit_info VALUES (2,'K2',8000,7900)")
    db.execute("INSERT INTO message_forwarded VALUES (2,1)")
    msg(5, 1, 0, "K5", 5100, 1)
    media(5, 1, "Media/WhatsApp Images/SECRET-gone.jpg", "image/jpeg", cap="SECRET-gone-cap")
    msg(6, 1, 0, "K6", 5200, 42)
    media(6, 1, None, "image/jpeg", cap="SECRET-once")
    msg(7, 1, 1, "K7", 5300, 43)
    media(7, 1, None, "video/mp4")
    msg(8, 1, 0, "K8", 5400, 2)
    media(8, 1, "Media/WhatsApp Voice Notes/SECRET-v.opus", "audio/ogg; codecs=opus",
          size=4, dur=5)
    msg(9, 1, 1, "K9", 5500, 2)
    media(9, 1, "Media/WhatsApp Audio/SECRET-s.mp3", "audio/mpeg", dur=9, name="SECRET-s.mp3")
    msg(10, 1, 0, "K10", 5600, 90)
    db.execute("INSERT INTO call_log VALUES (1,1,0,'C1',5600,1,30,5)")
    db.execute("INSERT INTO message_call_log VALUES (10,1)")
    msg(11, 1, 1, "K11", 5700, 90)
    db.execute("INSERT INTO call_log VALUES (2,1,1,'C2',5700,0,0,2)")
    db.execute("INSERT INTO message_call_log VALUES (11,2)")
    msg(12, 1, 0, "K12", 5800, 5)
    db.execute("INSERT INTO message_location (message_row_id, chat_row_id, latitude,"
               " longitude, place_name) VALUES (12,1,12.5,77.25,'SECRET-place')")
    msg(13, 1, 0, "K13", 5900, 4, "SECRET-Name")
    db.execute("INSERT INTO message_vcard VALUES (1,13,'BEGIN:VCARD\nFN:SECRET-First Last\n"
               "TEL;type=CELL:+000 SECRET\nEND:VCARD')")
    msg(14, 1, 0, "K14", 6100, 15)
    msg(15, 1, 0, "K15", 6200, 7, "SECRET-system")
    msg(16, 1, 0, "K16", 6300, 99, "SECRET-unknown-text")
    msg(17, 1, 0, "K17", 6400, 99)
    msg(18, 1, 0, "K18", 6500, 82)
    media(18, 1, None, "audio/ogg; codecs=opus")
    msg(19, 1, 1, "K19", 6600, 20)
    media(19, 1, "Media/WhatsApp Images/SECRET-a.jpg", "image/webp", w=512, h=512)
    msg(20, 1, 0, "K20", 6700, 3)
    media(20, 1, None, "video/mp4", cap="SECRET-vid-cap")
    msg(21, 1, 0, "K21", 6800, 9)
    media(21, 1, "Media/WhatsApp Documents/SECRET-d.pdf", "application/pdf", size=6,
          name="SECRET-d.pdf", cap="SECRET-doc-cap")
    msg(22, 1, 0, "K22", 6900, 13)
    media(22, 1, None, "video/mp4")
    msg(23, 1, 0, "K23", 7000, 0, None)
    msg(24, 1, 1, "K24", 7050, 66, "SECRET-Q?")
    db.execute("INSERT INTO message_poll VALUES (24)")
    db.execute("INSERT INTO message_poll_option VALUES (1,24,'SECRET-A1',1)")
    db.execute("INSERT INTO message_poll_option VALUES (2,24,'SECRET-A2',0)")
    # chat 2
    msg(3, 2, 0, "K3", 5050, 1)
    media(3, 2, "Media/WhatsApp Images/SECRET-a.jpg", "image/jpeg", w=10, h=20, cap="SECRET-cap")
    msg(4, 2, 1, "K4", 5060, 1)
    media(4, 2, None, "image/jpeg", cap="SECRET-null-cap")
    msg(25, 2, 1, "K25", 5070, 0, "SECRET-in-chat-2")
    db.execute("INSERT INTO message_quoted (message_row_id, chat_row_id,"
               " parent_message_chat_row_id, key_id) VALUES (25,2,2,'K3')")
    # captions in text_data (new schema), escaping paths
    msg(27, 2, 0, "K27", 5080, 1, "SECRET-td-cap")
    media(27, 2, "Media/WhatsApp Images/SECRET-a.jpg", "image/jpeg")
    msg(28, 2, 0, "K28", 5090, 1, "SECRET-td-gone")
    media(28, 2, None, "image/jpeg")
    msg(29, 2, 0, "K29", 5095, 1)
    media(29, 2, str(outside), "image/jpeg")
    msg(30, 2, 0, "K30", 5096, 1)
    media(30, 2, "../SECRET-outside.jpg", "image/jpeg")
    # out of order against sort_id: later _id, earlier time
    msg(26, 2, 0, "K26", 4000, 0, "SECRET-early")
    db.commit()
    db.close()
    return list(WA_JIDS)
