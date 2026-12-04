import hashlib
import sqlite3
import tempfile
import unittest
from pathlib import Path

import _path  # noqa: F401
from content import whatsapp_markup_to_html
from fixtures import make_msgstore
from model import Media, Reaction, sort_key
from whatsapp import read_whatsapp, whatsapp_stats


class WhatsAppTests(unittest.TestCase):
    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self._tmp.cleanup)
        self.dir = Path(self._tmp.name)
        self.db = self.dir / "msgstore.db"
        self.root = self.dir / "WhatsApp"
        self.chats = make_msgstore(self.db, self.root)
        self.list = list(read_whatsapp(self.db, self.root, self.chats))
        self.by_id = {m.source_id: m for m in self.list}

    def m(self, n, key):
        return self.by_id[f"whatsapp:{n}:{key}"]

    def test_two_chats_ids_and_senders(self):
        m = self.m(1, "K1")
        self.assertEqual((m.source, m.seq, m.ts, m.sender), ("whatsapp", 10, 5000, "owner"))
        self.assertEqual(m.text, "SECRET-hello *bold*")
        self.assertEqual(m.html, whatsapp_markup_to_html(m.text))
        self.assertIsNotNone(m.html)
        self.assertEqual(self.m(1, "K2").sender, "bhavana")
        self.assertEqual(self.m(2, "K26").source_id, "whatsapp:2:K26")
        self.assertEqual(self.list, sorted(self.list, key=sort_key))
        self.assertEqual(self.list[0].source_id, "whatsapp:2:K26")

    def test_media_and_missing(self):
        m = self.m(2, "K3").media
        self.assertEqual((m.kind, m.path, m.width, m.height, m.missing, m.size, m.mimetype),
                         ("image", self.root / "Media/WhatsApp Images/SECRET-a.jpg",
                          10, 20, None, 3, "image/jpeg"))
        self.assertEqual(self.m(2, "K3").kind, "media")
        self.assertEqual(self.m(2, "K3").text, "SECRET-cap")
        for key, chat, cap in (("K4", 2, "SECRET-null-cap"), ("K5", 1, "SECRET-gone-cap"),
                               ("K20", 1, "SECRET-vid-cap")):
            msg = self.m(chat, key)
            self.assertEqual((msg.media.missing, msg.media.path, msg.text),
                             ("deleted", None, cap))
        self.assertEqual(self.m(1, "K20").media.kind, "video")
        for key, kind in (("K6", "image"), ("K7", "video"), ("K18", "voice")):
            md = self.m(1, key).media
            self.assertEqual((md.kind, md.missing, md.path), (kind, "view_once", None))
        self.assertEqual(self.m(1, "K6").text, "SECRET-once")
        self.assertEqual(self.m(1, "K19").media.kind, "sticker")
        self.assertEqual(self.m(1, "K22").media.kind, "video")
        d = self.m(1, "K21").media
        self.assertEqual((d.kind, d.name, d.size), ("file", "SECRET-d.pdf", 6))

    def test_caption_from_text_data_and_paths_stay_inside(self):
        m = self.m(2, "K27")
        self.assertEqual((m.text, m.media.missing), ("SECRET-td-cap", None))
        m = self.m(2, "K28")
        self.assertEqual((m.text, m.media.missing), ("SECRET-td-gone", "deleted"))
        for key in ("K29", "K30"):
            md = self.m(2, key).media
            self.assertEqual((md.path, md.missing, md.size), (None, "deleted", None))

    def test_voice_vs_audio(self):
        v = self.m(1, "K8").media
        self.assertEqual((v.kind, v.duration_ms), ("voice", 5000))
        a = self.m(1, "K9").media
        self.assertEqual((a.kind, a.duration_ms, a.name), ("audio", 9000, "SECRET-s.mp3"))

    def test_reply_reaction_edit_forward(self):
        m = self.m(1, "K2")
        self.assertEqual(m.reply_to, "whatsapp:1:K1")
        self.assertEqual(self.m(2, "K25").reply_to, "whatsapp:2:K3")
        self.assertEqual(m.reactions, (Reaction("owner", "👍", 7000),))
        self.assertEqual(m.edited_ts, 8000)
        self.assertEqual(m.forwarded_from, "")
        self.assertIsNone(self.m(1, "K1").forwarded_from)
        self.assertIsNone(self.m(1, "K1").edited_ts)
        self.assertIsNone(self.m(1, "K1").reply_to)

    def test_duplicate_reactions_keep_the_earliest(self):
        db = sqlite3.connect(self.db)
        db.execute("INSERT INTO message_add_on VALUES (90,1,1,'A90',2,6500,56)")
        db.execute("INSERT INTO message_add_on_reaction VALUES (90,'👍',6500)")
        db.execute("INSERT INTO message_add_on VALUES (91,1,1,'A91',2,9000,56)")
        db.execute("INSERT INTO message_add_on_reaction VALUES (91,'👍',9000)")
        db.commit()
        db.close()
        m = {x.source_id: x for x in read_whatsapp(self.db, self.root, self.chats)}["whatsapp:1:K2"]
        self.assertEqual(m.reactions, (Reaction("owner", "👍", 6500),))
        self.assertEqual(m.dup_reactions, 2)
        self.assertEqual(self.m(1, "K2").dup_reactions, 0)

    def test_calls_location_contact_poll(self):
        c = self.m(1, "K10")
        self.assertEqual((c.kind, c.sender, c.call),
                         ("call", "bhavana", {"video": True, "duration_s": 30, "missed": False}))
        c = self.m(1, "K11")
        self.assertEqual((c.sender, c.call),
                         ("owner", {"video": False, "duration_s": 0, "missed": True}))
        loc = self.m(1, "K12")
        self.assertEqual((loc.kind, loc.text), ("location", "📍 Location: 12.5, 77.25"))
        ct = self.m(1, "K13")
        self.assertEqual((ct.kind, ct.text),
                         ("contact", "👤 Contact: SECRET-First Last +000 SECRET"))
        p = self.m(1, "K24")
        self.assertEqual((p.kind, p.text), ("poll", "📊 Poll: SECRET-Q?\nSECRET-A1\nSECRET-A2"))

    def test_skips_revoked_and_system(self):
        for key in ("K14", "K15", "K17", "K23"):
            self.assertNotIn(f"whatsapp:1:{key}", self.by_id)
        self.assertEqual(self.m(1, "K16").text, "SECRET-unknown-text")
        st = whatsapp_stats(self.db, self.root, self.chats)
        self.assertEqual(st["skipped"], {"15": 1, "7": 1, "99": 1, "0": 1})
        self.assertEqual(st["view_once"], 3)
        self.assertEqual(st["kinds"]["call"], 2)
        self.assertEqual(st["media_bytes"], 3 + 4 + 6 + 3 + 6 + 3)
        self.assertNotIn("SECRET", repr(st))

    def test_unknown_chat_is_an_error(self):
        with self.assertRaises(ValueError) as cm:
            list(read_whatsapp(self.db, self.root, [self.chats[0], "SECRET-typo@s.whatsapp.net"]))
        self.assertEqual(str(cm.exception), "whatsapp chat 2 not found")
        with self.assertRaises(ValueError) as cm:
            list(read_whatsapp(self.db, self.root, [self.chats[0], self.chats[0]]))
        self.assertEqual(str(cm.exception), "whatsapp chat 2 listed twice")
        with self.assertRaises(ValueError):
            whatsapp_stats(self.db, self.root, ["SECRET-typo@s.whatsapp.net"])

    def test_db_is_read_only(self):
        h = hashlib.sha256(self.db.read_bytes()).hexdigest()
        list(read_whatsapp(self.db, self.root, self.chats))
        whatsapp_stats(self.db, self.root, self.chats)
        self.assertEqual(hashlib.sha256(self.db.read_bytes()).hexdigest(), h)
        self.assertEqual(sorted(p.name for p in self.dir.iterdir()),
                         ["SECRET-outside.jpg", "WhatsApp", "msgstore.db"])


if __name__ == "__main__":
    unittest.main()
