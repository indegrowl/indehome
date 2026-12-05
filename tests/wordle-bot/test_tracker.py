import logging
import unittest

import _path  # noqa: F401
from events import I, L, PLAYERS, ist_ms, msg, redaction, result_body
from tracker import Tracker

D5 = ist_ms(2026, 12, 5)   # puzzle 1995
D6 = ist_ms(2026, 12, 6)   # puzzle 1996


def tracker():
    return Tracker(PLAYERS, 1995)


class TrackerTests(unittest.TestCase):
    def test_counts_todays_result(self):
        t = tracker()
        self.assertTrue(t.add(msg(I, result_body(1995, 4), D5)))
        self.assertEqual(t.board(D5), "I: 🔥1 🏆1 · L: 🔥0 🏆0")

    def test_ignores_other_sender(self):
        t = tracker()
        self.assertFalse(t.add(msg("@someone:home.test", result_body(1995, 4), D5)))
        self.assertEqual(t.board(D5), "I: 🔥0 🏆0 · L: 🔥0 🏆0")

    def test_ignores_edit_reply_thread(self):
        body = result_body(1995, 4)
        for rel in ({"rel_type": "m.replace", "event_id": "$x"},
                    {"m.in_reply_to": {"event_id": "$x"}},
                    {"rel_type": "m.thread", "event_id": "$x"}):
            with self.subTest(rel=rel):
                t = tracker()
                self.assertFalse(t.add(msg(I, body, D5, **{"m.relates_to": rel})))
        t = tracker()
        self.assertFalse(t.add(msg(I, "* x", D5, **{"m.new_content": {"msgtype": "m.text", "body": body}})))
        self.assertEqual(t.board(D5), "I: 🔥0 🏆0 · L: 🔥0 🏆0")

    def test_ignores_non_text(self):
        t = tracker()
        e = msg(I, result_body(1995, 4), D5)
        e["content"]["msgtype"] = "m.notice"
        self.assertFalse(t.add(e))

    def test_first_result_wins(self):
        t = tracker()
        t.add(msg(L, result_body(1995, 3), D5))
        self.assertFalse(t.add(msg(L, result_body(1995, "X"), D5 + 1000)))
        self.assertEqual(t.board(D5), "I: 🔥0 🏆0 · L: 🔥1 🏆1")

    def test_yesterdays_puzzle_after_midnight_ignored(self):
        t = tracker()
        t.add(msg(I, result_body(1995, 4), D5))
        just_after = ist_ms(2026, 12, 6, 0, 5)
        before = t.board(just_after)
        self.assertFalse(t.add(msg(L, result_body(1995, 4), just_after)))
        self.assertEqual(t.board(just_after), before)

    def test_future_puzzle_ignored(self):
        self.assertFalse(tracker().add(msg(I, result_body(1996, 4), D5)))

    def test_before_start_ignored(self):
        self.assertFalse(tracker().add(msg(I, result_body(1994, 4), ist_ms(2026, 12, 4))))

    def test_redaction_uncounts(self):
        t = tracker()
        first = msg(I, result_body(1995, 2), D5)
        t.add(first)
        self.assertTrue(t.add(redaction(I, first["event_id"], D5 + 5)))
        self.assertEqual(t.board(D5), "I: 🔥0 🏆0 · L: 🔥0 🏆0")
        t = tracker()
        first = msg(I, result_body(1995, 2), D5)
        second = msg(I, result_body(1995, "X"), D5 + 10)
        t.add(first)
        t.add(second)
        t.add(redaction(I, first["event_id"], D5 + 20))
        self.assertEqual(t.board(D5), "I: 🔥1 🏆0 · L: 🔥0 🏆0")

    def test_out_of_order_and_duplicates(self):
        a = msg(I, result_body(1995, 2), D5)
        b = msg(I, result_body(1995, "X"), D5 + 10)
        c = msg(L, result_body(1996, 5), D6)
        r = redaction(I, a["event_id"], D5 + 20)
        t1, t2 = tracker(), tracker()
        for e in (a, b, c, r):
            t1.add(e)
        for e in (r, c, b, a, r, a, c):
            t2.add(e)
        self.assertEqual(t1.board(D6), t2.board(D6))
        self.assertEqual(t1.board(D6), "I: 🔥1 🏆0 · L: 🔥1 🏆1")

    def test_board_two_players(self):
        t = tracker()
        t.add(msg(I, result_body(1995, 4), D5))
        t.add(msg(L, result_body(1995, 3), D5))
        t.add(msg(I, result_body(1996, "X"), D6))
        t.add(msg(L, result_body(1996, 6), D6))
        self.assertEqual(t.board(D6), "I: 🔥2 🏆0 · L: 🔥2 🏆2")

    def test_logs_near_miss_without_body(self):
        t = tracker()
        with self.assertLogs("wordle-bot", logging.INFO) as cm:
            t.add(msg(I, "Wordle 1,995 4/6\n\nnope", D5))
        text = "\n".join(cm.output)
        self.assertNotIn("nope", text)
        self.assertIn("rows", text)

    def test_logs_counted_result(self):
        t = tracker()
        with self.assertLogs("wordle-bot", logging.INFO) as cm:
            t.add(msg(I, result_body(1995, 4), D5))
        self.assertIn("I 1995 4/6", "\n".join(cm.output))


if __name__ == "__main__":
    unittest.main()
