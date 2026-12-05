"""Synthetic client-API events for the tests."""
from datetime import datetime, timedelta, timezone
import itertools

IST = timezone(timedelta(hours=5, minutes=30))
I = "@indegrowl:home.test"
L = "@lunastixx:home.test"
PLAYERS = {I: "I", L: "L"}
_ids = itertools.count(1)


def ist_ms(y, mo, d, h=12, mi=0):
    return int(datetime(y, mo, d, h, mi, tzinfo=IST).timestamp() * 1000)


def result_body(puzzle, score):
    """A valid share: score 1-6 or 'X'."""
    n = 6 if score == "X" else score
    rows = ["⬛🟨⬛⬛⬛"] * (n - 1) + (["⬛⬛⬛⬛⬛"] if score == "X" else ["🟩🟩🟩🟩🟩"])
    return f"Wordle {puzzle:,} {score}/6\n\n" + "\n".join(rows)


def msg(sender, body, ts, **extra):
    content = {"msgtype": "m.text", "body": body, **extra}
    return {"type": "m.room.message", "event_id": f"$e{next(_ids)}", "sender": sender,
            "origin_server_ts": ts, "content": content}


def redaction(sender, target, ts):
    return {"type": "m.room.redaction", "event_id": f"$e{next(_ids)}", "sender": sender,
            "origin_server_ts": ts, "redacts": target, "content": {"redacts": target}}


def redacted(event):
    """How history shows an event after its redaction: content stripped."""
    return {**event, "content": {}, "unsigned": {"redacted_because": {}}}
