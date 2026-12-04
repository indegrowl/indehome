import json
import tempfile
import unittest
from pathlib import Path

import _path  # noqa: F401
from content import telegram_entities_to_html
from fixtures import make_telegram_export
from model import Media, Reaction, sort_key
from telegram import UnknownSender, read_telegram, telegram_stats


class TelegramTests(unittest.TestCase):
    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self._tmp.cleanup)
        self.dir = Path(self._tmp.name)
        self.people = make_telegram_export(self.dir)
        self.msgs = {m.seq: m for m in read_telegram(self.dir, self.people)}

    def test_ids_times_senders(self):
        m = self.msgs[1]
        self.assertEqual((m.source, m.source_id, m.ts, m.sender),
                         ("telegram", "telegram:1", 1000 * 1000, "owner"))
        self.assertEqual(self.msgs[2].sender, "bhavana")
        with self.assertRaises(UnknownSender) as cm:
            list(read_telegram(self.dir, {"user111": "owner"}))
        self.assertEqual(str(cm.exception), "telegram:2")

    def test_text_entities_rendered(self):
        m = self.msgs[2]
        ents = [{"type": "plain", "text": "SECRET-a "},
                {"type": "bold", "text": "SECRET-b"}]
        self.assertEqual(m.text, "SECRET-a SECRET-b")
        self.assertEqual(m.html, telegram_entities_to_html(ents))
        self.assertIsNotNone(m.html)
        self.assertEqual(self.msgs[1].text, "SECRET-plain")
        self.assertIsNone(self.msgs[1].html)

    def test_media_kinds(self):
        kinds = {i: self.msgs[i].media.kind for i in (3, 4, 5, 6, 7, 8, 9, 10, 11, 12)}
        self.assertEqual(kinds, {3: "image", 4: "video", 5: "video", 6: "video",
                                 7: "voice", 8: "audio", 9: "file", 10: "sticker",
                                 11: "sticker", 12: "sticker"})
        self.assertEqual(self.msgs[3].text, "SECRET-cap")
        self.assertEqual(self.msgs[3].kind, "media")
        v = self.msgs[4].media
        self.assertEqual((v.name, v.size, v.width, v.height, v.duration_ms, v.mimetype),
                         ("SECRET-v.mp4", 3, 5, 6, 7000, "video/mp4"))
        self.assertEqual(v.path, self.dir / "files/SECRET-v.mp4")
        self.assertEqual(self.msgs[7].media.duration_ms, 4000)
        self.assertIsNone(self.msgs[5].media.name)
        self.assertEqual(self.msgs[12].media.path, self.dir / "stickers/SECRET-s-thumb.webp")
        t = self.msgs[13]
        self.assertEqual((t.kind, t.text, t.media), ("text", "🎉", None))

    def test_view_once_and_deleted(self):
        m = self.msgs[14]
        self.assertEqual(m.media, Media("image", None, None, None, None, None, None,
                                        None, "view_once"))
        self.assertEqual(m.text, "SECRET-once")
        self.assertEqual((self.msgs[15].media.kind, self.msgs[15].media.missing),
                         ("video", "view_once"))
        self.assertEqual(self.msgs[16].media.missing, "deleted")
        self.assertIsNone(self.msgs[16].media.path)

    def test_view_once_file_uses_media_type(self):
        self.assertEqual((self.msgs[27].media.kind, self.msgs[27].media.missing),
                         ("voice", "view_once"))

    def test_reply_edit_forward_reaction(self):
        m = self.msgs[2]
        self.assertEqual(m.reply_to, "telegram:1")
        self.assertEqual(m.edited_ts, 1500 * 1000)
        self.assertEqual(m.forwarded_from, "SECRET-Fwd")
        self.assertEqual(m.reactions, (Reaction("owner", "👍", 1020 * 1000),))
        self.assertIsNone(self.msgs[1].forwarded_from)

    def write_export(self, *msgs):
        d = self.dir / "custom"
        d.mkdir()
        (d / "result.json").write_text(json.dumps({"messages": [
            {"id": i, "type": "message", "date_unixtime": str(1000 + i), "from_id": "user111",
             "text_entities": [{"type": "plain", "text": "SECRET-x"}], **kw}
            for i, kw in enumerate(msgs, 1)]}))
        return {m.seq: m for m in read_telegram(d, self.people)}

    def test_duplicate_reactions_keep_the_earliest(self):
        msgs = self.write_export({"reactions": [
            {"type": "emoji", "emoji": "👍", "recent": [
                {"from_id": "user111", "date_unixtime": "3000"},
                {"from_id": "user222", "date_unixtime": "2500"},
                {"from_id": "user111", "date_unixtime": "2000"}]}]})
        self.assertEqual(msgs[1].reactions, (Reaction("bhavana", "👍", 2500 * 1000),
                                             Reaction("owner", "👍", 2000 * 1000)))
        self.assertEqual(msgs[1].dup_reactions, 1)
        self.assertEqual(self.msgs[2].dup_reactions, 0)

    def test_forward_without_a_name_is_still_a_forward(self):
        msgs = self.write_export({"forwarded_from": None}, {})
        self.assertEqual(msgs[1].forwarded_from, "")
        self.assertIsNone(msgs[2].forwarded_from)

    def test_reaction_iso_date_uses_message_offset(self):
        # message 2: local date is +05:30 from its unixtime; reaction local 05:47:00
        self.assertEqual(self.msgs[2].reactions[0].ts, 1020 * 1000)

    def test_empty_messages_skipped(self):
        self.assertNotIn(26, self.msgs)
        self.assertEqual(telegram_stats(self.dir)["empty"], 1)

    def test_calls_and_skips(self):
        c = self.msgs[17]
        self.assertEqual((c.kind, c.sender, c.call),
                         ("call", "bhavana", {"video": False, "duration_s": 42, "missed": False}))
        self.assertTrue(self.msgs[18].call["missed"])
        for i in (19, 20, 21):
            self.assertNotIn(i, self.msgs)
        s = telegram_stats(self.dir)
        self.assertEqual(s["skipped_actions"], {"pin_message": 2, "set_chat_wallpaper": 1})
        self.assertEqual(s["reactions_without_sender"], 1)
        self.assertEqual(s["view_once"], 3)
        self.assertEqual(s["kinds"]["call"], 2)
        self.assertEqual(s["media_bytes"], 50)

    def test_special_kinds(self):
        self.assertEqual((self.msgs[22].kind, self.msgs[22].text),
                         ("location", "📍 Location: 12.5, 77.25"))
        self.assertEqual((self.msgs[23].kind, self.msgs[23].text),
                         ("contact", "👤 Contact: SECRET-First SECRET-Last +000 SECRET"))
        self.assertEqual((self.msgs[24].kind, self.msgs[24].text),
                         ("poll", "📊 Poll: SECRET-Q?\nSECRET-A1\nSECRET-A2"))

    def test_sorted_output(self):
        out = list(read_telegram(self.dir, self.people))
        self.assertEqual(out, sorted(out, key=sort_key))
        self.assertEqual(out[0].seq, 25)


if __name__ == "__main__":
    unittest.main()
