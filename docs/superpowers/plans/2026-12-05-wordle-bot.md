# Wordle bot Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A bot account `@wordle` that keeps one pinned line `I: 🔥6 🏆6 · L: 🔥6 🏆6` in #wordle, computed from the Wordle results inde and luna post there.

**Architecture:**
- `pkgs/wordle-bot/` (stdlib Python, like `pkgs/matrix-import`):
  - `wordle.py`: pure rules (parse, puzzle numbers, streaks, board text).
  - `tracker.py`: which results count, built from room events.
  - `matrix.py`: a small client-server client with a password login through MAS.
  - `bot.py`: startup (join, rebuild from history, find/pin the board) and the sync loop with the midnight update.
  - `__main__.py`: reads the config and runs `Bot`.
- `modules/wordle-bot.nix` runs it as `wordle-bot.service`, config rendered by sops (the server name never enters the repo or the store). The `wordle` account is added to the existing `indehome.matrix.accounts`.
- Tests:
  - Unit tests against a fake client.
  - A subtest in the existing `tests/matrix.nix` VM test against the real Synapse + MAS.

**Tech Stack:** Python 3 stdlib only (`urllib`, `json`, `datetime`, `unittest`); NixOS 26.11 flake, sops-nix templates, `pkgs.testers.runNixOSTest`; Nix through `scripts/nix.sh`.

**Spec:** `docs/superpowers/specs/2026-12-05-wordle-bot-design.md`

## Global Constraints

- **Board text, exactly:**
  - Shape: `I: 🔥{s} 🏆{w} · L: 🔥{s} 🏆{w}`.
  - `I` = `@indegrowl:<server>`, `L` = `@lunastixx:<server>`, in that order.
  - Separator ` · ` (U+00B7).
  - No title, one line.
- **Puzzle number:** `(date in IST of the timestamp − 2021-06-19).days`.
  - IST is a fixed UTC+05:30; use `timezone(timedelta(hours=5, minutes=30))`, no zoneinfo.
  - Check: 2026-12-04 IST → 1994; 2026-12-05 → 1995.
- **Start puzzle:** 1995. Earlier puzzles never count.
- **Silent:** the bot only ever sends its board message and `m.replace` edits of it, and changes `m.room.pinned_events`. No reactions, no other messages.
- **Rules (spec, "The rules"):**
  - 🔥 = consecutive puzzles played (X counts); 🏆 = consecutive wins.
  - A missed puzzle resets both, shown from the next IST midnight on.
  - Only today's puzzle (at the message's `origin_server_ts`) counts.
  - The first valid result per player per puzzle counts.
  - A redacted counted result stops counting, and the next valid one for that puzzle (if any) counts instead.
- **Public repo:** no server name, password, room ID or chat content in the repo. Test fixtures are synthetic. `scripts/check-public.sh` must pass.
- **New secret:** `matrix_password_wordle`, generated with `openssl rand -hex 24` piped into `scripts/secrets.sh set`, never printed. Add it to `modules/secrets.nix` and to `secrets.example.yml` with the comment `# password of the @wordle bot (generated; the bot logs in with it)`.
- **Account:** localpart `wordle`; display name `Wordle`; device ID `WORDLEBOT`.
- **Logs:** never a message body or a token.
  - One line per counted result: label, puzzle, score.
  - One line per board change: the new board text.
  - A body whose first line starts with `Wordle` but fails to parse: info level, with the reason.

## Review Focus

1. **Results as the phones really send them.** Element X on Android and iPhone may add a trailing newline, use `\r\n`, or use ⬜ or 🟦/🟧. All of these must parse; the tests in Task 1 cover each.
2. **Sync gaps on startup.** An event that arrives between the history read and the first live sync must still be counted. Task 4's test `test_event_during_startup_counted` covers this.
3. **A post right after midnight with yesterday's puzzle.** It must not count and must not break today's count. Task 2's `test_yesterdays_puzzle_after_midnight_ignored` covers this.
4. **Server down or token revoked.** On a 5xx or connection error the bot retries with backoff. On a 401 it logs in again once, and it never crashes on a single failed edit. Task 3's `test_401_relogs_once` and `test_retries_5xx` cover this.
5. **No moderator rights yet.** If pinning gets a 403, the board is still posted and edited, and pinning is retried on each update. Task 4's `test_pin_forbidden_keeps_editing` covers this.

---

### Task 1: Wordle rules (`wordle.py`)

**Files:**
- Create: `pkgs/wordle-bot/wordle.py`
- Test: `tests/wordle-bot/test_wordle.py`, `tests/wordle-bot/_path.py` (same as `tests/matrix-import/_path.py`, pointing at `pkgs/wordle-bot`)
- Modify: `flake.nix`: add the check `wordle-bot-unit`, a copy of `matrix-import-unit` with the paths changed.

**Interfaces (produces):**
- `EPOCH = date(2021, 6, 19)`, `IST = timezone(timedelta(hours=5, minutes=30))`
- `puzzle_for_ts(ts_ms: int) -> int`
- `ms_until_next_midnight(now_ms: int) -> int`: milliseconds until the next 00:00 IST.
- `@dataclass(frozen=True) class Result: puzzle: int; score: int | None; won: bool` (`score` is `None` for X)
- `class NotAResult(ValueError)`: its message is the reason, with no body text.
- `parse_result(body: str) -> Result`: raises `NotAResult`.
- `@dataclass(frozen=True) class Streak: streak: int; win_streak: int`
- `streaks(won_by_puzzle: dict[int, bool], today: int, start: int) -> Streak`
- `board_text(by_label: dict[str, Streak]) -> str`: labels in the order `I`, `L`.

- [ ] **Step 1: Write the failing tests** in `test_wordle.py`:
  - `test_puzzle_numbers`:
    - IST 2026-12-04 00:00 → 1994; IST 2026-12-04 23:59:59 → 1994; IST 2026-12-05 00:00 → 1995.
    - Compute the timestamps as UTC: 2026-12-04 00:00 IST is 2026-12-03 18:30 UTC.
  - `test_ms_until_next_midnight`: from 23:59:00 IST → 60000.
  - `test_parse_win`: `"Wordle 1,995 4/6\n\n⬛🟨⬛⬛⬛\n⬛🟩🟩⬛🟨\n🟩🟩🟩⬛🟩\n🟩🟩🟩🟩🟩"` → `Result(1995, 4, True)`.
  - `test_parse_loss`: X/6 with 6 rows, none all green → `Result(1995, None, False)`.
  - `test_parse_variants_accepted`. Each of these gives the same Result as the win case:
    - hard mode `4/6*`;
    - no thousands comma (`Wordle 1995 4/6`);
    - `\r\n` line endings;
    - a trailing newline, or surrounding spaces;
    - ⬜ in place of ⬛;
    - 🟦/🟧 high-contrast: 🟧 counts as green, 🟦 as yellow.
  - `test_parse_rejects`. Each raises `NotAResult`:
    - a `"Archive November 24, 2022\n"` prefix;
    - the score says 4/6 but there are 3 rows;
    - the last row isn't all green on a win;
    - an earlier row is all green;
    - X/6 with 5 rows;
    - X/6 whose last row is all green;
    - a row of 4 squares;
    - an extra line of text after the grid;
    - `"Wordle is fun"`;
    - score `7/6` or `0/6`;
    - the blank line after the header missing.
  - `test_streaks_spec_example`, with start 1995 for every check:
    - `{1995: True}` today=1995 → `Streak(1, 1)`.
    - Add `1996: False`, today=1996 → `(2, 0)`.
    - Add `1997: True`, today=1997 → `(3, 1)`.
    - Today=1998 with 1998 missing → `(3, 1)`: today isn't over yet.
    - Today=1999 with 1998 missing → `(0, 0)`.
    - Add `1999: True`, today=1999 → `(1, 1)`.
  - `test_streaks_ignore_before_start`: `{1994: True, 1995: True}`, today=1995, start=1995 → `(1, 1)`.
  - `test_board_text`: `{"I": Streak(6, 6), "L": Streak(6, 6)}` → `"I: 🔥6 🏆6 · L: 🔥6 🏆6"`.

- [ ] **Step 2:** Run `scripts/nix.sh sh -c 'python3 -m unittest discover -s tests/wordle-bot -v'`. If the container has no python3, use `nix shell nixpkgs#python3 -c …`. Expected: errors about `wordle` not being found.

- [ ] **Step 3:** Implement `wordle.py`:
  - Header regex: `^Wordle (\d{1,3}(?:,\d{3})*|\d+) ([1-6X])/6\*?$`.
  - Normalise first: `\r\n` → `\n`, then `strip()` the whole body.
  - Squares: green {🟩, 🟧}, yellow {🟨, 🟦}, grey {⬛, ⬜}.
  - Streaks: start at `today` if it's in `won_by_puzzle`, else at `today − 1`. Walk back while the puzzle is ≥ `start` and present. 🏆 counts the same run but stops at the first loss.

- [ ] **Step 4:** Run the tests again. Expected: all pass.

- [ ] **Step 5: Check the parser against the real export, locally and without committing anything.**
  - Run a throwaway script with `python3 -I` that feeds every text message containing `Wordle` from `~/ChatExport_2026-12-04/result.json` to `parse_result`.
  - Expected: 170 parse; 1 rejected (the `Archive` one).
  - If any other result is rejected, fix the parser and add a synthetic test of that shape.

- [ ] **Step 6: Commit.** `git commit -m "feat(wordle-bot): Wordle result parser, puzzle numbers, streaks"`

### Task 2: Which results count (`tracker.py`)

**Files:**
- Create: `pkgs/wordle-bot/tracker.py`
- Test: `tests/wordle-bot/test_tracker.py`

**Interfaces:**
- Consumes: Task 1.
- Produces: `class Tracker(players: dict[str, str], start: int, log=logging.getLogger("wordle-bot"))`
  - `players` maps an mxid to a label.
  - `add(event: dict) -> bool`: takes a raw client-API event; returns True if the counted set changed. Events can arrive in any order and any number of times; duplicates by `event_id` are ignored.
  - `board(now_ms: int) -> str`

A message counts only if all of these hold:
- `type == "m.room.message"`;
- the sender is in `players`;
- `content.msgtype == "m.text"`;
- `content` has no `m.relates_to` and no `m.new_content`;
- the body parses;
- `result.puzzle == puzzle_for_ts(origin_server_ts)`;
- the puzzle is ≥ `start`.

Redactions:
- An `m.room.redaction` (target in `redacts` or in `content.redacts`) removes the target.
- The counted result per (label, puzzle) is the earliest by `(origin_server_ts, event_id)` that isn't redacted.

- [ ] **Step 1: Write the failing tests:**
  - `test_counts_todays_result`
  - `test_ignores_other_sender`
  - `test_ignores_edit_reply_thread`: content with `m.relates_to` (`m.replace`, `m.in_reply_to`, `m.thread`) → not counted.
  - `test_first_result_wins`: two valid posts for the same puzzle; the later one, a loss, doesn't change 🏆.
  - `test_yesterdays_puzzle_after_midnight_ignored`: puzzle 1995 posted at 00:05 IST on 2026-12-06 → `add` returns False and the board is unchanged.
  - `test_redaction_uncounts`: the redaction arrives after the target → not counted. When a second valid post exists, it counts.
  - `test_out_of_order_and_duplicates`: the same events fed twice and in reverse order give the same board.
  - `test_board_two_players`: results for both players on 1995 and 1996 → the exact board string.
  - `test_logs_near_miss_without_body`: a body `"Wordle 1,995 4/6\n\nnope"` logs at INFO with the reason. The log record contains neither `nope` nor the body.

- [ ] **Step 2:** Run. Expected: fail (no `tracker`).
- [ ] **Step 3:** Implement `Tracker`.
- [ ] **Step 4:** Run. Expected: all pass.
- [ ] **Step 5: Commit.** `git commit -m "feat(wordle-bot): tracker of counted results"`

### Task 3: Matrix client (`matrix.py`)

**Files:**
- Create: `pkgs/wordle-bot/matrix.py`
- Test: `tests/wordle-bot/test_matrix.py`, using a local `http.server` on a random port in a thread (the same idea as `tests/matrix-import/fake_synapse.py`).

**Interfaces:**
- Produces: `class Client(homeserver: str, mas: str, localpart: str, password: str, device_id: str, *, sleep=time.sleep)`
- Methods:
  - `login() -> str`: POSTs `{mas}/_matrix/client/v3/login` with `{"type":"m.login.password","identifier":{"type":"m.id.user","user":localpart},"password":…,"device_id":device_id,"initial_device_display_name":"wordle-bot"}`. Returns `user_id`.
  - `set_displayname(name: str) -> None`
  - `resolve_alias(alias: str) -> str` (the room ID)
  - `join(room: str) -> None` (alias or ID)
  - `sync(since: str | None, timeout_ms: int, filter: dict) -> dict`
  - `messages(room_id: str, from_: str | None, limit: int = 100) -> dict` (`dir=b`)
  - `send_text(room_id: str, body: str) -> str` (the event ID; a uuid4 txn ID)
  - `edit_text(room_id: str, event_id: str, body: str) -> str`: content `{"msgtype":"m.text","body":"* "+body,"m.new_content":{"msgtype":"m.text","body":body},"m.relates_to":{"rel_type":"m.replace","event_id":event_id}}`.
  - `pinned(room_id: str) -> list[str]` (404 → `[]`)
  - `set_pinned(room_id: str, ids: list[str]) -> None`
- Errors: `class MatrixError(Exception)` with `status: int` and `errcode: str | None`.
- All other requests go to `homeserver`.

- [ ] **Step 1: Write the failing tests:**
  - `test_login_sends_device_and_stores_token`
  - `test_401_relogs_once`: the first call gets a 401 `M_UNKNOWN_TOKEN` → log in again, then the retry succeeds. A second 401 in a row raises `MatrixError`.
  - `test_retries_5xx`: two 502s, then 200 → success. `sleep` is called with increasing delays, capped at 60 s.
  - `test_retries_connection_refused`
  - `test_429_waits_retry_after_ms`
  - `test_errors_carry_no_body`: `str(MatrixError)` holds only the status and the errcode.
  - `test_edit_content_shape`
  - `test_pinned_404_is_empty`

- [ ] **Step 2:** Run. Expected: fail.
- [ ] **Step 3:** Implement `matrix.py`. 4xx errors other than 401/429 raise right away; 5xx and connection errors are retried forever with backoff 1, 2, 4 … 60 s.
- [ ] **Step 4:** Run. Expected: all pass.
- [ ] **Step 5: Commit.** `git commit -m "feat(wordle-bot): small Matrix client with MAS password login"`

### Task 4: The bot loop (`bot.py`, `__main__.py`)

**Files:**
- Create: `pkgs/wordle-bot/bot.py`, `pkgs/wordle-bot/__main__.py`
- Test: `tests/wordle-bot/test_bot.py` with a `FakeClient`: an in-memory room with the same methods as `Client`, plus `deliver(event)` to make an event show up in the next `sync`.

**Interfaces:**
- Consumes: Tasks 2 and 3.
- Produces: `class Bot(client, tracker: Tracker, room_alias: str, display_name: str, now_ms=lambda: int(time.time()*1000))` with:
  - `start() -> None`
  - `step() -> None`: one sync, add its events, update the board.
  - `run() -> None`: `start()`, then `step()` forever.

`__main__.py`:
- Reads the JSON config path from `sys.argv[1]` with the keys `homeserver, mas, user, device_id, display_name, room, players, start_puzzle`.
- Reads the password from `$CREDENTIALS_DIRECTORY/password`.
- Logs to stderr at INFO, then calls `Bot(...).run()`.

`start()` order. It's defined so that no event can be lost between steps:
1. `login`, `set_displayname`.
2. Resolve the alias. Then `join`; on `MatrixError` 403/404, log once, retry every 60 s, and keep logging only every 30 min.
3. `sync(since=None, timeout_ms=0)` with a filter for this room only: `{"room":{"rooms":[id],"timeline":{"limit":50}},"presence":{"types":[]},"account_data":{"types":[]}}`. Keep its `next_batch`, add its timeline events, and keep its `prev_batch`.
4. Page `messages(dir=b)` from `prev_batch` and add every event. Stop at an event with `origin_server_ts` before 00:00 IST of the start puzzle's day, or at the end of the history.
5. **Board:** the newest original (no `m.relates_to`), not-redacted `m.room.message` sent by the bot's own user_id, among all the events seen. If there is none, send the board text and use that event.
6. Edit the board to the current text (always once at start, since the current text can't be read cheaply), then make sure it's pinned. If it isn't in `pinned()`, `set_pinned(existing + [board])`, keeping the other pins. On a 403, log and carry on.

`step()`:
- `sync(since=next_batch, timeout_ms=min(30000, ms_until_next_midnight(now)+30000))` with the same filter, then add the events.
- If a board event is redacted, clear it, so the next update posts a new one and pins it.
- Then recompute the board. Only if the text changed: edit, then make sure it's pinned.

- [ ] **Step 1: Write the failing tests:**
  - `test_first_start_posts_and_pins`: an empty room with other pins already present → one board message, pinned, and the other pins kept.
  - `test_restart_reuses_board`: the room already holds a board message from the bot → no new message; one edit.
  - `test_rebuilds_from_history`: results across more than one page of history are all counted.
  - `test_event_during_startup_counted`: an event delivered between the initial sync and the end of paging shows up on the board after the first `step()`.
  - `test_edits_only_on_change`: a non-result message → no edit.
  - `test_midnight_reset`: the clock moves past midnight with a missed day → the next `step()` edits the board to `🔥0 🏆0` for that player.
  - `test_unpinned_board_repinned_on_change`
  - `test_pin_forbidden_keeps_editing`: `set_pinned` raises a 403 → the board is still posted and edited.
  - `test_board_redacted_posts_new`
  - `test_only_board_messages_sent`: after a full scenario, every event the bot sent is either its board or an `m.replace` of it.

- [ ] **Step 2:** Run. Expected: fail.
- [ ] **Step 3:** Implement `bot.py` and `__main__.py`.
- [ ] **Step 4:** Run. Expected: all pass. Then `scripts/nix.sh nix build .#checks.x86_64-linux.wordle-bot-unit`.
- [ ] **Step 5: Commit.** `git commit -m "feat(wordle-bot): bot loop: join, rebuild, pinned board, midnight"`

### Task 5: NixOS module, account and secret

**Files:**
- Create: `modules/wordle-bot.nix`, `tests/wordle-bot-options.sh` (in the style of `tests/matrix-options.sh`)
- Modify:
  - `modules/matrix.nix`: add `wordle = s.matrix_password_wordle.path;` to the `accounts` default.
  - `modules/secrets.nix`, `secrets.example.yml`: the new secret.
  - `hosts/indehome/default.nix`: import the module.
  - `tests/matrix-options.sh:54`: expect the third account.

**Interfaces:**
- Produces the options `indehome.wordleBot.configFile`, default `config.sops.templates."wordle-bot.json".path`, and `indehome.wordleBot.passwordFile`, default `s.matrix_password_wordle.path`. Both are `lib.types.str`, overridden by the VM test.

Module contents:
- **sops template `wordle-bot.json`:**
  - Root-owned, mode 0400; `restartUnits = [ "wordle-bot.service" ]`.
  - Content: `{"homeserver":"http://127.0.0.1:8008","mas":"http://127.0.0.1:8090","user":"wordle","device_id":"WORDLEBOT","display_name":"Wordle","room":"#wordle:${ph.matrix_domain}","players":{"@indegrowl:${ph.matrix_domain}":"I","@lunastixx:${ph.matrix_domain}":"L"},"start_puzzle":1995}`.
- **`systemd.services.wordle-bot`:**
  - `wantedBy = [ "multi-user.target" ]`, `after` and `wants` `matrix-synapse.service` and `matrix-authentication-service.service`.
  - `ExecStart = "${lib.getExe pkgs.python3} ${../pkgs/wordle-bot} %d/config"`.
  - `LoadCredential = [ "config:${cfg.configFile}" "password:${cfg.passwordFile}" ]`.
  - `DynamicUser`, `Restart = "always"`, `RestartSec = 30`, `MemoryMax = "64M"`.
  - Sandboxing: `ProtectSystem = "strict"`, `ProtectHome`, `PrivateTmp`, `PrivateDevices`, `NoNewPrivileges`, `RestrictAddressFamilies = [ "AF_INET" "AF_INET6" ]`, `IPAddressAllow = [ "localhost" ]`, `IPAddressDeny = "any"`.
- **`sops.secrets.matrix_password_wordle.restartUnits`:** `wordle-bot.service`.

- [ ] **Step 1: Write the failing options test.** It checks:
  - The unit exists with the `LoadCredential` above.
  - `IPAddressDeny` is `any`.
  - The template content has the placeholder, not a real domain.
  - `indehome.matrix.accounts` has `wordle`.
  - `matrix_password_wordle` is in `sops.secrets`.
- [ ] **Step 2:** `scripts/nix.sh sh tests/wordle-bot-options.sh`. Expected: FAIL lines.
- [ ] **Step 3:** Write the module and the changes listed above.
- [ ] **Step 4:** `scripts/nix.sh sh tests/wordle-bot-options.sh`, then `scripts/nix.sh sh tests/matrix-options.sh`, then `scripts/check-public.sh`. Expected: all ok.
- [ ] **Step 5: Commit.** `git commit -m "feat(wordle-bot): NixOS service, @wordle account, secret"`

### Task 6: End-to-end in the Matrix VM test

**Files:**
- Modify: `tests/matrix.nix`
  - Import `../modules/wordle-bot.nix` on `laptop`.
  - Add `wordle` to `passwords`.
  - Set `indehome.wordleBot.configFile = "/etc/matrix-test/wordle-bot.json"` and `passwordFile = "/etc/matrix-test/password-wordle"`.
  - The test script writes the config file at run time, so `start_puzzle` can be today's puzzle (same formula as `puzzle_for_ts`). Use the server `matrix.home.test` and the same keys as the sops template. Until the file exists, the unit's restarts fail harmlessly.

- [ ] **Step 1: Write the subtest `wordle_bot`**, run after `message_round_trip`:
  1. inde creates the room with the alias `wordle` and the preset `public_chat`, invites lunastixx (who joins), and sets the power level for `@wordle:matrix.home.test` to 50.
  2. inde posts today's result: the puzzle comes from the same formula, the body as in Task 1's win case.
  3. Start or restart `wordle-bot.service`. Within 60 s, `m.room.pinned_events` holds an event whose latest edit body is `I: 🔥1 🏆1 · L: 🔥0 🏆0`. Read the edit from `/rooms/{id}/relations/{event}/m.replace`.
  4. luna posts an X/6 result for today → the board becomes `I: 🔥1 🏆1 · L: 🔥1 🏆0`.
  5. luna posts `"Wordle is fun"` and a reply quoting a result → the board is unchanged.
  6. `systemctl restart wordle-bot` → still exactly one message from `@wordle` that isn't an edit, and the board is unchanged.
  7. MAS's `compat_sessions` for `wordle` that aren't finished: at most 1 after the restart. If MAS refuses or duplicates the fixed `device_id`, choose the fix (for example logging out the old session at startup) and record it here.
  8. The bot's journal has no result body and no access token: grep for `🟩🟩🟩🟩🟩` and `mct_`/`syt_`.
- [ ] **Step 2:** `scripts/nix.sh nix build .#checks.x86_64-linux.matrix -L`. Expected: before the fixes, the subtest fails where the behaviour isn't right yet. Afterwards, everything passes.
- [ ] **Step 3: Commit.** `git commit -m "test(matrix): Wordle bot end to end"`

### Task 7: Deploy and the owner's steps (live, one step at a time)

These are the owner's hands-on steps, guided live one at a time.

- [ ] **Step 1:** Generate `matrix_password_wordle` into `secrets.yml` on the laptop (Global Constraints). Then run `scripts/check-public.sh`, push to `main` (the owner says when), and wait for comin to deploy.
- [ ] **Step 2: Laptop checks.**
  - Wait for `matrix-accounts` to log `created: wordle`, or start it once by hand.
  - `systemctl status wordle-bot`: it's waiting to join #wordle (its "can't join yet" log line).
- [ ] **Step 3 (owner, Element X):**
  1. In #wordle, open room info → "Who can read history" and make sure it's set to members since the option was selected.
  2. Invite `@wordle`.
  3. Make it a Moderator.
- [ ] **Step 4: Verify.** Within a minute, the board is pinned and shows today's counts from the posts already there.
  - If a real post wasn't counted, look for its INFO line with the parse reason, then fix the parser (back to Task 1 with a new synthetic test).
  - The owner confirms the banner on both phones.
- [ ] **Step 5:** The owner deletes #test: leave it, or the admin room delete as in `docs/matrix-import.md` step 3.
- [ ] **Step 6:**
  - Mark the spec's status "built and live".
  - Commit: `git commit -m "docs: Wordle bot live"`.
