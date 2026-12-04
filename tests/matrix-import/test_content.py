import unittest

import _path  # noqa: F401
from content import (CONTENT_LIMIT, content_size, edit_content, message_event,
                     reaction_content, tag, telegram_entities_to_html, whatsapp_markup_to_html)
from model import Media, Message, Reaction

MXC = "mxc://example.org/abc"


def msg(**kw):
    base = dict(source="telegram", source_id="7", seq=1, sender="owner",
                ts=1000, kind="text", text="hello")
    base.update(kw)
    return Message(**base)


def media(kind="image", **kw):
    base = dict(kind=kind, path=None, mimetype="image/jpeg", name="a.jpg",
                size=10, width=4, height=3, duration_ms=None, missing=None)
    base.update(kw)
    return Media(**base)


class HtmlTests(unittest.TestCase):
    def test_html_is_escaped(self):
        out = telegram_entities_to_html(
            [{"type": "bold", "text": 'a < b & "c"'}])
        self.assertIn("&lt;", out)
        self.assertIn("&amp;", out)
        self.assertEqual(out.count("<"), 2)  # only <strong> and </strong>

    def test_telegram_entities(self):
        cases = {
            "bold": "<strong>x</strong>", "italic": "<em>x</em>",
            "underline": "<u>x</u>", "strikethrough": "<del>x</del>",
            "code": "<code>x</code>", "pre": "<pre><code>x</code></pre>",
            "spoiler": "<span data-mx-spoiler>x</span>",
            "blockquote": "<blockquote>x</blockquote>",
        }
        for typ, want in cases.items():
            self.assertEqual(
                telegram_entities_to_html([{"type": typ, "text": "x"}]), want)
        self.assertEqual(
            telegram_entities_to_html(
                [{"type": "text_link", "text": "t", "href": "https://e.org/?a=1&b=2"}]),
            '<a href="https://e.org/?a=1&amp;b=2">t</a>')
        self.assertEqual(
            telegram_entities_to_html([{"type": "link", "text": "https://e.org"}]),
            '<a href="https://e.org">https://e.org</a>')
        self.assertIsNone(telegram_entities_to_html(
            [{"type": "plain", "text": "a"}, {"type": "mention", "text": "@b"}]))
        self.assertEqual(
            telegram_entities_to_html([{"type": "plain", "text": "a\nb "},
                                       {"type": "bold", "text": "c"}]),
            "a<br>b <strong>c</strong>")

    def test_whatsapp_markup(self):
        self.assertEqual(whatsapp_markup_to_html("a *bold* b"), "a <strong>bold</strong> b")
        self.assertEqual(whatsapp_markup_to_html("_it_"), "<em>it</em>")
        self.assertEqual(whatsapp_markup_to_html("~s~"), "<del>s</del>")
        self.assertEqual(whatsapp_markup_to_html("```m*x*```"), "<code>m*x*</code>")
        self.assertEqual(whatsapp_markup_to_html("*a < b*"), "<strong>a &lt; b</strong>")

    def test_whatsapp_unbalanced_markup_is_literal(self):
        for s in ("5 * 3 = 15", "snake_case_name", "*not closed",
                  "*a\nb*", "plain"):
            self.assertIsNone(whatsapp_markup_to_html(s), s)


class MarkupEdgeTests(unittest.TestCase):
    def test_whatsapp_urls_untouched(self):
        self.assertIsNone(whatsapp_markup_to_html("https://x.com/_foo_/bar"))
        self.assertEqual(
            whatsapp_markup_to_html("*b* www.x.com/_a_/~b~ end"),
            "<strong>b</strong> www.x.com/_a_/~b~ end")

    def test_whatsapp_doubled_and_unicode_literal(self):
        for s in ("**x**", "__init__", "café*b*", "é_i_"):
            self.assertIsNone(whatsapp_markup_to_html(s), s)
        self.assertEqual(whatsapp_markup_to_html("(*b*)"), "(<strong>b</strong>)")


class ContentTests(unittest.TestCase):
    def test_text_plain_and_html(self):
        _, c = message_event(msg(), None, None)
        self.assertEqual((c["msgtype"], c["body"]), ("m.text", "hello"))
        self.assertNotIn("format", c)
        _, c = message_event(msg(html="<em>hello</em>"), None, None)
        self.assertEqual(c["format"], "org.matrix.custom.html")
        self.assertEqual(c["formatted_body"], "<em>hello</em>")

    def test_other_kinds_are_plain_text(self):
        for k in ("location", "contact", "poll"):
            t, c = message_event(msg(kind=k, text="readable"), None, None)
            self.assertEqual((t, c["msgtype"], c["body"]), ("m.room.message", "m.text", "readable"))

    def test_media_types(self):
        want = {"image": "m.image", "video": "m.video", "audio": "m.audio", "file": "m.file"}
        for k, mt in want.items():
            t, c = message_event(msg(kind="media", text="", media=media(k, name="n.x")), MXC, None)
            self.assertEqual((t, c["msgtype"], c["body"], c["url"]), ("m.room.message", mt, "n.x", MXC))
            self.assertEqual(c["info"]["mimetype"], "image/jpeg")
            self.assertEqual((c["info"]["size"], c["info"]["w"], c["info"]["h"]), (10, 4, 3))
        _, c = message_event(msg(kind="media", text="cap", media=media()), MXC, None)
        self.assertEqual((c["body"], c["filename"]), ("cap", "a.jpg"))

    def test_voice_content(self):
        _, c = message_event(msg(kind="media", text="",
                                 media=media("voice", duration_ms=4200)), MXC, None)
        self.assertEqual(c["msgtype"], "m.audio")
        self.assertEqual(c["org.matrix.msc3245.voice"], {})
        self.assertEqual(c["org.matrix.msc1767.audio"], {"duration": 4200})

    def test_sticker(self):
        t, c = message_event(msg(kind="media", text="😀",
                                 media=media("sticker")), MXC, None)
        self.assertEqual((t, c["body"], c["url"]), ("m.sticker", "😀", MXC))
        t, c = message_event(msg(kind="media", text="", media=media("sticker")), MXC, None)
        self.assertEqual(c["body"], "Sticker")

    def test_placeholder_texts(self):
        cases = [
            ("view_once", "image", "🔒 View-once photo"),
            ("view_once", "video", "🔒 View-once video"),
            ("deleted", "image", "📷 Photo not available"),
            ("deleted", "video", "🎥 Video not available"),
            ("deleted", "voice", "🎤 Voice message not available"),
            ("deleted", "file", "📎 File not available"),
        ]
        for missing, kind, text in cases:
            md = media(kind, missing=missing)
            t, c = message_event(msg(kind="media", text="", media=md), None, None)
            self.assertEqual((t, c["msgtype"], c["body"]), ("m.room.message", "m.notice", text))
            _, c = message_event(msg(kind="media", text="cap", media=md), None, None)
            self.assertEqual(c["body"], text + "\ncap")

    def test_view_once_other_kinds(self):
        for kind, text in (("voice", "🔒 View-once voice message"),
                           ("audio", "🔒 View-once voice message"),
                           ("file", "📎 File not available"),
                           ("sticker", "📎 File not available")):
            _, c = message_event(msg(kind="media", text="",
                                     media=media(kind, missing="view_once")), None, None)
            self.assertEqual(c["body"], text)

    def test_call_texts(self):
        def call(**kw):
            d = {"video": False, "duration_s": 0, "missed": False}
            d.update(kw)
            _, c = message_event(msg(kind="call", text="", call=d), None, None)
            self.assertEqual(c["msgtype"], "m.notice")
            return c["body"]
        self.assertEqual(call(missed=True), "📞 Missed call")
        self.assertEqual(call(duration_s=59), "📞 Call, <1 min")
        self.assertEqual(call(duration_s=0), "📞 Call, <1 min")
        self.assertEqual(call(duration_s=60), "📞 Call, 1 min")
        self.assertEqual(call(duration_s=61), "📞 Call, 2 min")
        self.assertEqual(call(video=True, duration_s=180), "📹 Video call, 3 min")

    def test_forward_and_reply(self):
        _, c = message_event(msg(forwarded_from="Asha", text="a<b"), None, "$r")
        self.assertEqual(c["body"], "Forwarded from Asha\na<b")
        self.assertEqual(c["formatted_body"], "<em>Forwarded from Asha</em><br>a&lt;b")
        self.assertEqual(c["format"], "org.matrix.custom.html")
        self.assertEqual(c["m.relates_to"], {"m.in_reply_to": {"event_id": "$r"}})
        _, c = message_event(msg(forwarded_from="", html="<u>x</u>"), None, None)
        self.assertEqual(c["body"], "Forwarded\nhello")
        self.assertEqual(c["formatted_body"], "<em>Forwarded</em><br><u>x</u>")
        self.assertNotIn("m.relates_to", c)
        _, c = message_event(msg(kind="media", text="cap", forwarded_from="Asha",
                                 media=media()), MXC, None)
        self.assertEqual((c["body"], c["filename"]), ("Forwarded from Asha\ncap", "a.jpg"))

    def test_edit_is_native(self):
        m = msg(html="<em>hello</em>", edited_ts=2000, reply_to="x")
        _, base = message_event(m, None, "$r")
        c = edit_content(m, "$orig")
        self.assertEqual(c["m.relates_to"], {"rel_type": "m.replace", "event_id": "$orig"})
        self.assertEqual(c["msgtype"], "m.text")
        self.assertEqual(c["body"], "* hello")
        want = {k: v for k, v in base.items()
                if k not in ("m.relates_to", "org.indehome.import")}
        self.assertEqual(c["m.new_content"], want)
        self.assertEqual(c["org.indehome.import"]["part"], "edit")

    def test_edit_of_media_keeps_url(self):
        m = msg(kind="media", text="new cap", media=media(), edited_ts=2000)
        _, base = message_event(m, MXC, None)
        c = edit_content(m, "$orig", MXC)
        want = {k: v for k, v in base.items() if k != "org.indehome.import"}
        self.assertEqual(c["m.new_content"], want)
        self.assertEqual(c["m.new_content"]["url"], MXC)
        self.assertEqual(c["m.new_content"]["filename"], "a.jpg")
        self.assertEqual(c["body"], "* new cap")

    def test_media_edit_fallback_is_text(self):
        m = msg(kind="media", text="cap", media=media())
        c = edit_content(m, "$o", MXC)
        self.assertEqual((c["msgtype"], c["body"]), ("m.text", "* cap"))
        self.assertNotIn("url", c)
        self.assertEqual(c["m.new_content"]["msgtype"], "m.image")

    def test_content_size_is_utf8_json(self):
        self.assertEqual(content_size({"body": "é"}), len('{"body":"é"}'.encode()))
        self.assertEqual(CONTENT_LIMIT, 60_000)

    def test_big_edit_drops_the_outer_formatting_first(self):
        # An edit carries the text up to four times; Synapse refuses an event over 65,536 bytes.
        m = msg(text="a" * 12_000, html="<em>" + "b" * 20_000 + "</em>", edited_ts=2000)
        c = edit_content(m, "$o")
        self.assertLessEqual(content_size(c), CONTENT_LIMIT)
        self.assertNotIn("formatted_body", c)
        self.assertNotIn("format", c)
        self.assertEqual(c["body"], "* " + "a" * 12_000)
        self.assertEqual(c["m.new_content"]["formatted_body"], m.html)

    def test_bigger_edit_drops_the_new_formatting_too(self):
        m = msg(text="a" * 25_000, html="<em>" + "b" * 25_000 + "</em>", edited_ts=2000)
        c = edit_content(m, "$o")
        self.assertLessEqual(content_size(c), CONTENT_LIMIT)
        self.assertNotIn("formatted_body", c)
        self.assertNotIn("formatted_body", c["m.new_content"])
        self.assertNotIn("format", c["m.new_content"])
        self.assertEqual(c["m.new_content"]["body"], "a" * 25_000)

    def test_small_edit_keeps_its_formatting(self):
        m = msg(html="<em>hello</em>", edited_ts=2000)
        c = edit_content(m, "$o")
        self.assertEqual(c["formatted_body"], "* <em>hello</em>")

    def test_tag_present(self):
        m = msg()
        want = {"source": "telegram", "id": "7", "part": "msg"}
        self.assertEqual(tag(m, "msg"), {"org.indehome.import": want})
        _, c = message_event(m, None, None)
        self.assertEqual(c["org.indehome.import"], want)
        self.assertEqual(edit_content(m, "$o")["org.indehome.import"]["part"], "edit")
        r = reaction_content("$t", Reaction("bhavana", "👍", 5), 2, m)
        self.assertEqual(r["org.indehome.import"]["part"], "reaction:2")
        self.assertEqual(r["m.relates_to"],
                         {"rel_type": "m.annotation", "event_id": "$t", "key": "👍"})
        for k in ("call", "media"):
            mm = (msg(kind="call", call={"video": False, "duration_s": 5, "missed": False})
                  if k == "call" else msg(kind="media", media=media("image", missing="deleted")))
            self.assertEqual(message_event(mm, None, None)[1]["org.indehome.import"]["part"], "msg")


if __name__ == "__main__":
    unittest.main()
