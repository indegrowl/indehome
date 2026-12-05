import unittest

import _path  # noqa: F401
from bot import Bot
from events import I, L, PLAYERS, ist_ms, msg, redaction, result_body
from fake_client import ME, FakeClient
from matrix import MatrixError
from tracker import Tracker

D5 = ist_ms(2026, 12, 5)
D6 = ist_ms(2026, 12, 6)


class Clock:
    def __init__(self, t):
        self.t = t

    def __call__(self):
        return self.t


def make(client, clock):
    client.now = clock.t
    return Bot(client, Tracker(PLAYERS, 1995), "#wordle:home.test", "Wordle",
               now_ms=clock, sleep=lambda s: None)


def originals(client):
    return [e for e in client.events if e["sender"] == ME and "m.relates_to" not in e["content"]]


class BotTests(unittest.TestCase):
    def test_first_start_posts_and_pins(self):
        c = FakeClient(pinned=["$other"])
        b = make(c, Clock(D5))
        b.start()
        self.assertEqual(c.displayname, "Wordle")
        board = originals(c)
        self.assertEqual(len(board), 1)
        self.assertEqual(c.pinned_ids, ["$other", board[0]["event_id"]])
        self.assertEqual(c.text_of(board[0]["event_id"]), "I: 🔥0 🏆0 · L: 🔥0 🏆0")

    def test_restart_reuses_board(self):
        c = FakeClient()
        clock = Clock(D5)
        make(c, clock).start()
        c.deliver(msg(I, result_body(1995, 4), D5))
        before = len(c.sent)
        make(c, clock).start()
        self.assertEqual(len(originals(c)), 1)
        self.assertEqual(len(c.sent), before + 1)  # one edit
        self.assertEqual(c.text_of(originals(c)[0]["event_id"]), "I: 🔥1 🏆1 · L: 🔥0 🏆0")

    def test_rebuilds_from_history(self):
        events = [msg(I, result_body(1995, 4), D5), msg(L, result_body(1995, 2), D5)]
        events += [msg(I, f"chat {n}", D5 + n) for n in range(300)]
        events += [msg(I, result_body(1996, 3), D6), msg(L, result_body(1996, "X"), D6)]
        events += [msg(L, f"chat {n}", D6 + n) for n in range(300)]
        c = FakeClient(events)
        make(c, Clock(D6)).start()
        self.assertEqual(c.text_of(originals(c)[0]["event_id"]), "I: 🔥2 🏆2 · L: 🔥2 🏆0")

    def test_history_paging_stops_before_start_day(self):
        old = [msg(I, f"old {n}", ist_ms(2026, 11, 1) + n) for n in range(500)]
        c = FakeClient(old + [msg(I, result_body(1995, 4), D5)])
        pages = []
        orig = c.messages
        c.messages = lambda *a, **k: pages.append(1) or orig(*a, **k)
        make(c, Clock(D5)).start()
        self.assertLessEqual(len(pages), 1)

    def test_event_during_startup_counted(self):
        c = FakeClient()
        c.after_initial_sync = lambda: c.deliver(msg(L, result_body(1995, 5), D5))
        b = make(c, Clock(D5))
        b.start()
        b.step()
        self.assertEqual(c.text_of(originals(c)[0]["event_id"]), "I: 🔥0 🏆0 · L: 🔥1 🏆1")

    def test_edits_only_on_change(self):
        c = FakeClient()
        b = make(c, Clock(D5))
        b.start()
        n = len(c.sent)
        c.deliver(msg(I, "hello", D5))
        b.step()
        self.assertEqual(len(c.sent), n)
        c.deliver(msg(I, result_body(1995, 4), D5))
        b.step()
        self.assertEqual(len(c.sent), n + 1)

    def test_midnight_reset(self):
        c = FakeClient([msg(I, result_body(1995, 4), D5), msg(L, result_body(1995, 4), D5)])
        clock = Clock(D5)
        b = make(c, clock)
        b.start()
        board = originals(c)[0]["event_id"]
        clock.t = D6
        c.deliver(msg(L, result_body(1996, 4), D6))
        b.step()
        self.assertEqual(c.text_of(board), "I: 🔥1 🏆1 · L: 🔥2 🏆2")  # 1996 not over yet for I
        clock.t = ist_ms(2026, 12, 7, 0, 0) + 30000
        b.step()
        self.assertEqual(c.text_of(board), "I: 🔥0 🏆0 · L: 🔥2 🏆2")

    def test_sync_timeout_wakes_after_midnight(self):
        c = FakeClient()
        calls = []
        orig = c.sync
        c.sync = lambda since, timeout_ms, f: calls.append(timeout_ms) or orig(since, timeout_ms, f)
        b = make(c, Clock(ist_ms(2026, 12, 5, 23, 59) + 50000))
        b.start()
        b.step()
        self.assertLessEqual(calls[-1], 30000)  # so the board updates within 30 s of midnight

    def test_unpinned_board_repinned_on_change(self):
        c = FakeClient()
        b = make(c, Clock(D5))
        b.start()
        c.pinned_ids = []
        c.deliver(msg(I, result_body(1995, 4), D5))
        b.step()
        self.assertEqual(c.pinned_ids, [originals(c)[0]["event_id"]])

    def test_pin_forbidden_keeps_editing(self):
        c = FakeClient()
        c.pin_forbidden = True
        b = make(c, Clock(D5))
        b.start()
        self.assertEqual(len(originals(c)), 1)
        c.deliver(msg(I, result_body(1995, 4), D5))
        b.step()
        self.assertEqual(c.text_of(originals(c)[0]["event_id"]), "I: 🔥1 🏆1 · L: 🔥0 🏆0")
        c.pin_forbidden = False
        c.deliver(msg(L, result_body(1995, 4), D5))
        b.step()
        self.assertEqual(c.pinned_ids, [originals(c)[0]["event_id"]])

    def test_board_redacted_posts_new(self):
        c = FakeClient()
        b = make(c, Clock(D5))
        b.start()
        old = originals(c)[0]["event_id"]
        c.deliver(redaction(I, old, D5))
        c.pinned_ids = []
        b.step()
        new = [e["event_id"] for e in originals(c) if e["event_id"] != old]
        self.assertEqual(len(new), 1)
        self.assertEqual(c.pinned_ids, new)

    def test_join_retries_until_invited(self):
        c = FakeClient()
        c.join_failures = 3
        make(c, Clock(D5)).start()
        self.assertTrue(c.joined)
        self.assertEqual(len(originals(c)), 1)

    def test_only_board_messages_sent(self):
        c = FakeClient()
        clock = Clock(D5)
        b = make(c, clock)
        b.start()
        for e in (msg(I, result_body(1995, 4), D5), msg(L, result_body(1995, "X"), D5), msg(I, "hi", D5)):
            c.deliver(e)
            b.step()
        clock.t = ist_ms(2026, 12, 7)
        b.step()
        board = originals(c)[0]["event_id"]
        for eid in c.sent:
            e = next(x for x in c.events if x["event_id"] == eid)
            rel = e["content"].get("m.relates_to")
            self.assertTrue(eid == board or rel == {"rel_type": "m.replace", "event_id": board})


if __name__ == "__main__":
    unittest.main()


class Stop(Exception):
    pass


class ReviewFixes(unittest.TestCase):
    def test_pin_retried_after_moderator_grant(self):
        c = FakeClient()
        c.pin_forbidden = True
        b = make(c, Clock(D5))
        b.start()
        self.assertEqual(c.pinned_ids, [])
        c.pin_forbidden = False   # the owner makes @wordle a moderator; nobody posts
        b.step()
        self.assertEqual(c.pinned_ids, [originals(c)[0]["event_id"]])

    def test_run_survives_startup_failure(self):
        c = FakeClient()
        sends = []
        orig = c.send_text

        def flaky_send(room, body):
            sends.append(1)
            if len(sends) == 1:
                raise MatrixError(403, "M_FORBIDDEN")
            return orig(room, body)
        c.send_text = flaky_send
        sleeps = []
        b = Bot(c, Tracker(PLAYERS, 1995), "#wordle:home.test", "Wordle",
                now_ms=Clock(D5), sleep=sleeps.append)

        def stop():
            raise Stop
        b.step = stop
        with self.assertRaises(Stop):
            b.run()
        self.assertEqual(sleeps, [30])
        self.assertEqual(len(originals(c)), 1)
