"""Wordle rules: puzzle numbers, parsing a shared result, streaks, and the board line."""
import re
from dataclasses import dataclass
from datetime import date, datetime, timedelta, timezone

EPOCH = date(2021, 6, 19)  # puzzle 0
IST = timezone(timedelta(hours=5, minutes=30))

HEADER = re.compile(r"^Wordle (\d{1,3}(?:,\d{3})+|\d+) ([1-6X])/6\*?$")
GREEN = {"🟩", "🟧"}   # 🟧 = high-contrast green
YELLOW = {"🟨", "🟦"}  # 🟦 = high-contrast yellow
GREY = {"⬛", "⬜"}    # ⬜ = light theme
SQUARES = GREEN | YELLOW | GREY
# NYT's optional WordleBot block, after a blank line: "WordleBot\nSkill 79/99\nLuck 53/99".
BOT_BLOCK = re.compile(r"^\n\nWordleBot\nSkill \d{1,2}/99\nLuck \d{1,2}/99$")


def _ist(ts_ms: int) -> datetime:
    return datetime.fromtimestamp(ts_ms / 1000, IST)


def puzzle_for_ts(ts_ms: int) -> int:
    """The puzzle of the day in India at this time."""
    return (_ist(ts_ms).date() - EPOCH).days


def ms_until_next_midnight(now_ms: int) -> int:
    now = _ist(now_ms)
    midnight = datetime.combine(now.date() + timedelta(days=1), datetime.min.time(), IST)
    return int(midnight.timestamp() * 1000) - now_ms


@dataclass(frozen=True)
class Result:
    puzzle: int
    score: int | None  # None for X
    won: bool


class NotAResult(ValueError):
    """The message is the reason; it never carries the body."""


def parse_result(body: str) -> Result:
    # Some phones add emoji variation selectors (U+FE0F) after the squares.
    text = body.replace("\r\n", "\n").replace("\ufe0f", "").strip()
    bot = re.search(r"\n\nWordleBot\n.*\Z", text, re.S)
    if bot:
        if not BOT_BLOCK.match(bot[0]):
            raise NotAResult("malformed WordleBot block")
        text = text[:bot.start()]
    lines = text.split("\n")
    m = HEADER.match(lines[0].strip())
    if not m:
        raise NotAResult("first line is not a Wordle header")
    puzzle = int(m[1].replace(",", ""))
    score = None if m[2] == "X" else int(m[2])
    if len(lines) < 2 or lines[1].strip() != "":
        raise NotAResult("no blank line after the header")
    rows = [line.strip() for line in lines[2:]]
    want = 6 if score is None else score
    if len(rows) != want:
        raise NotAResult(f"{len(rows)} rows for a score of {m[2]}/6")
    for row in rows:
        if len(row) != 5 or any(c not in SQUARES for c in row):
            raise NotAResult("a row is not five squares")
    green = [all(c in GREEN for c in row) for row in rows]
    if any(green[:-1]):
        raise NotAResult("an all-green row before the last")
    if green[-1] != (score is not None):
        raise NotAResult("last row does not match the score")
    return Result(puzzle, score, score is not None)


@dataclass(frozen=True)
class Streak:
    streak: int
    win_streak: int


def streaks(won_by_puzzle: dict[int, bool], today: int, start: int) -> Streak:
    """Today not played yet doesn't break anything: count back from yesterday then."""
    p = today if today in won_by_puzzle else today - 1
    played = wins = 0
    winning = True
    while p >= start and p in won_by_puzzle:
        played += 1
        if winning and won_by_puzzle[p]:
            wins += 1
        else:
            winning = False
        p -= 1
    return Streak(played, wins)


def _bold(label: str) -> str:
    """Mathematical sans-serif bold capitals (𝗜, 𝗟): bold in plain text, so in the pinned banner too."""
    return "".join(chr(0x1D5D4 + ord(c) - ord("A")) if "A" <= c <= "Z" else c for c in label)


def board_text(by_label: dict[str, Streak]) -> str:
    return " ┃ ".join(f"{_bold(label)} 🔥{by_label[label].streak} 🏆{by_label[label].win_streak}"
                      for label in ("I", "L"))
