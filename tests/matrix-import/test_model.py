import unittest

import _path  # noqa: F401
from model import Message, Reaction, dedupe_reactions, merge


def msg(source, ts, seq, sid=None):
    return Message(source=source, source_id=sid or f"{source}{seq}", seq=seq,
                   sender="owner", ts=ts, kind="text", text="x")


class MergeTests(unittest.TestCase):
    def test_merge_order_is_stable(self):
        wa = msg("whatsapp", 1000, 5, "wa")
        tg_early = msg("telegram", 999, 9, "tg999")
        tg_low = msg("telegram", 1000, 1, "tglow")
        tg_high = msg("telegram", 1000, 2, "tghigh")
        want = ["tg999", "wa", "tglow", "tghigh"]
        for _ in range(2):
            got = merge([wa], [tg_early, tg_low, tg_high])
            self.assertEqual([m.source_id for m in got], want)

    def test_merge_interleaves_by_time(self):
        a = [msg("whatsapp", t, i) for i, t in enumerate([1, 4, 7])]
        b = [msg("telegram", t, i) for i, t in enumerate([2, 3, 9])]
        self.assertEqual([m.ts for m in merge(a, b)], [1, 2, 3, 4, 7, 9])


class ReactionTests(unittest.TestCase):
    def test_dedupe_keeps_the_earliest_in_place(self):
        # Synapse refuses a second annotation with the same sender and key (M_DUPLICATE_ANNOTATION)
        rs = [Reaction("owner", "👍", 50), Reaction("bhavana", "👍", 40),
              Reaction("owner", "❤", 30), Reaction("owner", "👍", 10), Reaction("owner", "👍", 10)]
        kept, removed = dedupe_reactions(rs)
        self.assertEqual(kept, (Reaction("bhavana", "👍", 40), Reaction("owner", "❤", 30),
                                Reaction("owner", "👍", 10)))
        self.assertEqual(removed, 2)
        self.assertEqual(dedupe_reactions([]), ((), 0))


if __name__ == "__main__":
    unittest.main()
