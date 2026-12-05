import unittest
from datetime import datetime, timezone

import _path  # noqa: F401
from wordle import (NotAResult, Result, Streak, board_text, ms_until_next_midnight, parse_result,
                    puzzle_for_ts, streaks)


def utc_ms(*args):
    return int(datetime(*args, tzinfo=timezone.utc).timestamp() * 1000)


WIN = "Wordle 1,995 4/6\n\n⬛🟨⬛⬛⬛\n⬛🟩🟩⬛🟨\n🟩🟩🟩⬛🟩\n🟩🟩🟩🟩🟩"
LOSS = "Wordle 1,995 X/6\n\n" + "\n".join(["⬛⬛⬛🟩⬛", "⬛🟨⬛⬛⬛", "⬛🟩🟩🟩🟩",
                                           "⬛⬛⬛⬛⬛", "⬛🟩🟩🟩🟩", "⬛🟩🟩🟩🟩"])


class PuzzleNumbers(unittest.TestCase):
    def test_puzzle_numbers(self):
        self.assertEqual(puzzle_for_ts(utc_ms(2026, 12, 3, 18, 30)), 1994)       # 00:00 IST 4 Dec
        self.assertEqual(puzzle_for_ts(utc_ms(2026, 12, 4, 18, 29, 59)), 1994)   # 23:59:59 IST
        self.assertEqual(puzzle_for_ts(utc_ms(2026, 12, 4, 18, 30)), 1995)       # 00:00 IST 5 Dec

    def test_ms_until_next_midnight(self):
        self.assertEqual(ms_until_next_midnight(utc_ms(2026, 12, 4, 18, 29)), 60000)


class Parse(unittest.TestCase):
    def test_parse_win(self):
        self.assertEqual(parse_result(WIN), Result(1995, 4, True))

    def test_parse_loss(self):
        self.assertEqual(parse_result(LOSS), Result(1995, None, False))

    def test_parse_variants_accepted(self):
        variants = [
            WIN.replace("4/6", "4/6*"),
            WIN.replace("1,995", "1995"),
            WIN.replace("\n", "\r\n"),
            WIN + "\n",
            "  " + WIN + "  \n",
            WIN.replace("⬛", "⬜"),
            WIN.replace("🟩", "🟧").replace("🟨", "🟦"),
            WIN.replace("⬛", "⬛\ufe0f"),                              # emoji variation selectors
            WIN + "\n\nWordleBot\nSkill 79/99\nLuck 53/99",           # NYT's WordleBot block
        ]
        for v in variants:
            with self.subTest(v=v):
                self.assertEqual(parse_result(v), Result(1995, 4, True))

    def test_parse_rejects(self):
        rows = WIN.split("\n")
        bad = {
            "archive": "Archive November 24, 2022\n" + WIN,
            "too few rows": "\n".join(rows[:2] + rows[3:]),
            "win not all green": "\n".join(rows[:-1] + ["🟩🟩🟩🟩🟨"]),
            "early all green": "\n".join(rows[:2] + ["🟩🟩🟩🟩🟩"] + rows[3:]),
            "X with 5 rows": "\n".join(LOSS.split("\n")[:-1]),
            "X ending green": "\n".join(LOSS.split("\n")[:-1] + ["🟩🟩🟩🟩🟩"]),
            "short row": "\n".join(rows[:2] + ["⬛🟩🟩⬛"] + rows[3:]),
            "extra text": WIN + "\nnice one",
            "chat": "Wordle is fun",
            "seven": WIN.replace("4/6", "7/6"),
            "zero": WIN.replace("4/6", "0/6"),
            "no blank line": WIN.replace("\n\n", "\n"),
            "bot block plus text": WIN + "\n\nWordleBot\nSkill 79/99\nLuck 53/99\nhi",
            "bot block malformed": WIN + "\n\nWordleBot\nSkill high",
        }
        for name, body in bad.items():
            with self.subTest(name):
                with self.assertRaises(NotAResult):
                    parse_result(body)


class Streaks(unittest.TestCase):
    def test_streaks_spec_example(self):
        r = {1995: True}
        self.assertEqual(streaks(r, 1995, 1995), Streak(1, 1))
        r[1996] = False
        self.assertEqual(streaks(r, 1996, 1995), Streak(2, 0))
        r[1997] = True
        self.assertEqual(streaks(r, 1997, 1995), Streak(3, 1))
        self.assertEqual(streaks(r, 1998, 1995), Streak(3, 1))
        self.assertEqual(streaks(r, 1999, 1995), Streak(0, 0))
        r[1999] = True
        self.assertEqual(streaks(r, 1999, 1995), Streak(1, 1))

    def test_streaks_ignore_before_start(self):
        self.assertEqual(streaks({1994: True, 1995: True}, 1995, 1995), Streak(1, 1))

    def test_board_text(self):
        self.assertEqual(board_text({"I": Streak(6, 6), "L": Streak(6, 6)}), "I: 🔥6 🏆6 · L: 🔥6 🏆6")


if __name__ == "__main__":
    unittest.main()
