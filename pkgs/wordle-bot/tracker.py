"""Which posted results count, built from the room's events (in any order, repeats allowed)."""
import logging

from wordle import NotAResult, Streak, board_text, parse_result, puzzle_for_ts, streaks


class Tracker:
    def __init__(self, players: dict[str, str], start: int, log=logging.getLogger("wordle-bot")):
        self.players = players  # mxid -> label
        self.start = start
        self.log = log
        self.seen: set[str] = set()
        self.redacted: set[str] = set()
        # event_id -> (label, puzzle, won, sort key); every valid result, counted or not
        self.results: dict[str, tuple[str, int, bool, tuple[int, str]]] = {}

    def _counted(self) -> dict[tuple[str, int], str]:
        """(label, puzzle) -> the counted event: the earliest one not redacted."""
        best: dict[tuple[str, int], tuple[tuple[int, str], str]] = {}
        for eid, (label, puzzle, _won, key) in self.results.items():
            if eid in self.redacted:
                continue
            k = (label, puzzle)
            if k not in best or key < best[k][0]:
                best[k] = (key, eid)
        return {k: eid for k, (_key, eid) in best.items()}

    def add(self, event: dict) -> bool:
        """Takes a raw client-API event; True if the counted results changed."""
        eid = event.get("event_id")
        if not eid or eid in self.seen:
            return False
        self.seen.add(eid)
        before = self._counted()
        if event.get("type") == "m.room.redaction":
            target = event.get("redacts") or event.get("content", {}).get("redacts")
            if target:
                self.redacted.add(target)
        else:
            self._add_message(event)
        return self._counted() != before

    def _add_message(self, event: dict) -> None:
        if event.get("type") != "m.room.message":
            return
        label = self.players.get(event.get("sender"))
        content = event.get("content") or {}
        if label is None or content.get("msgtype") != "m.text":
            return
        if "m.relates_to" in content or "m.new_content" in content:
            return
        body = content.get("body")
        if not isinstance(body, str):
            return
        try:
            result = parse_result(body)
        except NotAResult as e:
            if body.lstrip().startswith("Wordle"):
                self.log.info("not a result from %s (%s): %s", label, event["event_id"], e)
            else:
                self.log.debug("not a result from %s (%s): %s", label, event["event_id"], e)
            return
        ts = event.get("origin_server_ts", 0)
        if result.puzzle != puzzle_for_ts(ts) or result.puzzle < self.start:
            self.log.info("result from %s for puzzle %d ignored: not the puzzle of the day",
                          label, result.puzzle)
            return
        self.results[event["event_id"]] = (label, result.puzzle, result.won, (ts, event["event_id"]))
        if self._counted().get((label, result.puzzle)) == event["event_id"]:
            score = "X" if result.score is None else result.score
            self.log.info("counted: %s %d %s/6", label, result.puzzle, score)

    def board(self, now_ms: int) -> str:
        today = puzzle_for_ts(now_ms)
        won: dict[str, dict[int, bool]] = {label: {} for label in self.players.values()}
        for (label, puzzle), eid in self._counted().items():
            won[label][puzzle] = self.results[eid][2]
        by_label: dict[str, Streak] = {label: streaks(w, today, self.start) for label, w in won.items()}
        return board_text(by_label)
