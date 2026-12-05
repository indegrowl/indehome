# Wordle bot: streaks pinned in the #wordle room

Date: 2026-12-05 · Status: built and live (2026-12-05, main eb5ef16)

Part of the Matrix work ([Matrix design](2026-12-04-matrix-design.md)). Items marked **(owner)** were decided by the owner; **(Claude's call)** are Claude's proposals, open to correction.

## Intent

The owner (inde, `@indegrowl`) and Bhavana (luna, `@lunastixx`) play the daily Wordle and paste their result into a Matrix room, `#wordle:matrix.<domain>`. They want each person's **Streak** and **WinStreak** always in view, kept by a bot, not posted by either of them. **(owner)**

### Goals
- One pinned message in #wordle, shown by Element X as the banner at the top of the room, always holding the current numbers. **(owner)**
- Updated automatically by a bot with its own account. **(owner)**
- Only real Wordle results count. **(owner: "properly parse only wordle messages")**

### Non-goals
- **No carry-over.** Telegram/imported history is ignored; counting starts with the 2026-12-05 results (puzzle #1995) already posted in #wordle. **(owner)**
- **No reactions** to results. **(owner)** No announcement messages (milestones, broken streaks) either. **(Claude's call, from "no need to react": the bot is silent, it only edits the pin)**
- Other stats (averages, guess distribution, head-to-head), other rooms, other players.

### Anti-goals
- The bot is noisy: new messages or notifications every day.
- A wrong number on the board (a non-result counted, a real result missed, a streak not reset).
- The bot puts Synapse at risk (it must not touch Synapse's config or be able to stop it from starting).
- The server name (`matrix.<domain>`) appears in the public repo.

## What the board shows (owner)

The pinned message is exactly one line, no title, so the Element X banner is readable:

```
𝗜 🔥6 🏆6 ┃ 𝗟 🔥6 🏆6
```

`𝗜` = inde (`@indegrowl`), `𝗟` = luna (`@lunastixx`), in Unicode sans-serif bold so they stand out in the plain-text banner; ` ┃ ` between them. **(owner, 2026-12-05, option D)** 🔥 = Streak, 🏆 = WinStreak.

**Tested 2026-12-05 in a throwaway room (#test):** a message sent through the client API, pinned via `m.room.pinned_events`, then edited with `m.replace`: Element X's pinned banner shows the edited text. So the bot edits one message in place; no re-posting.

## The rules (owner, as proposed and accepted)

- **Puzzle of the day:** puzzle number = days since 2021-06-19 in Asia/Kolkata (2026-12-04 = #1994, checked against the export). Days are told apart by puzzle number, not by message time.
- **🔥 Streak:** consecutive puzzles played; a loss (X/6) counts as played. A missed puzzle resets it to 0.
- **🏆 WinStreak:** consecutive puzzles won. An X/6 or a missed puzzle resets it to 0.
- **Today not yet played** doesn't break anything: until midnight the board shows the streak through yesterday.
- **At midnight IST**, anyone who didn't post the puzzle that just ended drops to 🔥0 🏆0, and the board is updated then (no stale streak in the morning). **(Claude's call, accepted)**
- Example: #1995 4/6 → 🔥1 🏆1; #1996 X/6 → 🔥2 🏆0; #1997 3/6 → 🔥3 🏆1; #1998 skipped → 🔥0 🏆0 at midnight; #1999 5/6 → 🔥1 🏆1.

### What counts as a result (owner accepted)

A message counts only if all of these hold:

- Sender is `@indegrowl` or `@lunastixx` (anyone else ignored).
- An original `m.room.message`, `msgtype` `m.text`: not an edit (`m.replace`), not a reply/quote (`m.relates_to` with `m.in_reply_to`), not a thread message.
- The whole body is the Wordle share text, exactly the shape seen in all 170 non-archive results in the Telegram export:
  ```
  Wordle 1,995 4/6

  ⬛🟨⬛⬛⬛
  ⬛🟩🟩⬛🟨
  🟩🟩🟩⬛🟩
  🟩🟩🟩🟩🟩
  ```
  Header `Wordle <number with optional thousands comma> <1-6|X>/6` with an optional `*` (hard mode), a blank line, then rows of five squares from {🟩 🟨 ⬛ ⬜} (⬜ = light theme; 🟦/🟧 = high-contrast: accept as green/yellow). Rows = the score (6 for X); the last row is all green iff it's a win, and no earlier row is all green. Surrounding whitespace trimmed. Anything else (the "Archive …" shares, chat mentioning Wordle, forwarded text with extra lines) is ignored.
- Its puzzle number is **today's** (IST) at the message's server timestamp. Old or future puzzles are ignored.
- **First valid result per person per puzzle counts**; later ones are ignored; editing a result changes nothing. **(Claude's call, accepted)**
- Puzzles before #1995 never count (start puzzle in config).

## Approaches considered

- **A. A small standalone bot with its own login. Chosen (owner).** Stdlib Python like `pkgs/matrix-import`, a systemd service on the laptop, account `@wordle` created by the existing `matrix-accounts` mechanism, logs in like a normal client. Isolated from Synapse.
- **B. Synapse appservice.** No login, Synapse pushes events; but it changes Synapse's config, and a bad registration can stop Synapse from starting. More risk than a scoreboard is worth.
- **C. Inside pa.** pa doesn't speak Matrix yet (built around Telegram); Wordle would wait on that project. Can move there later.

## Facts checked (2026-12-05)

- **#wordle is unencrypted** (no `m.room.encryption` state; checked through the client API, same for #test). A plain-HTTP bot can read and post. If the room were ever made encrypted, the bot would stop working; that's out of scope.
- **The alias `#wordle:matrix.<domain>` exists** (owner confirmed; resolved through `/directory/room`).
- **Phase 2 (import and move) is done** (`matrix-move done`, 2026-12-05), so no freeze, snapshot or rollback can collide with the bot. The phase 2 plan's checkboxes were just never ticked.

## Design

- **Account (Claude's call):** localpart `wordle`, display name `Wordle`, added to `services.matrix…accounts` with its password in `secrets.yml` (sops), so it's created once like the two human accounts. The owner invites it to #wordle and gives it the power level needed to change `m.room.pinned_events` (Moderator). The bot joins by alias (works if the room is public; if it's invite-only, it accepts the owner's invite to that room and no other). **(Claude's call)**
- **History visibility (owner step, Claude's call):** before the bot joins, the owner checks the room's "who can read history" setting is "members, since the option was selected" (`shared`), so the bot can read the #1995 results posted before it joined. If it isn't, change it first.
- **Login (Claude's call):** `m.login.password` through MAS's compatibility layer with a fixed `device_id` (`WORDLEBOT`), so restarts reuse one device instead of piling up sessions. Token kept in memory; on 401, log in again.
- **Config, not repo:** the room is configured by alias (`#wordle:` + server name from secrets, same way `modules/matrix.nix` gets the domain); the server name never appears in the repo.
- **State: none on disk (Claude's call).** On start the bot pages the room history back (`/messages`) to the start puzzle's day, rebuilds the results, finds its board as its own message among `m.room.pinned_events`, then follows `/sync`. If it was down it catches up the same way; a restart is always safe. History is small (two results a day).
- **Board:** created once (bot sends the line and adds its event ID to `m.room.pinned_events`, keeping any other pins). Afterwards only `m.replace` edits, and only when the text changes. If someone unpins it, the bot re-pins the same event on its next update. If the board event is gone (redacted), it posts a new one and pins it.
- **Redacted results:** if a counted result is deleted, it no longer counts (recompute). **(Claude's call)**
- **Midnight:** a timer inside the service (or a systemd timer) recomputes at 00:00:30 IST and edits the board if numbers changed.
- **Service:** `systemd.services.wordle-bot`, `DynamicUser`, sandboxed, password via `LoadCredential`, `After`/`Wants` Synapse and MAS, `Restart=always`. Talks only to `127.0.0.1` (Synapse client API; MAS for login as Synapse routes it). Not part of the backups: it has no state.
- **Logs:** one line per counted result and per board edit. A message whose first line starts with `Wordle` but fails the parser is logged at info level with the reason, so a change in the share format shows up; other rejections at debug level.

## Left to the builder

- Module/package layout (follow `pkgs/matrix-import` + `modules/matrix.nix` patterns), exact login route under MAS, sync filter details.
- **Check the parser against the real #1995 posts in #wordle** (as Element X on Android and iPhone sent them) before trusting fixtures from the Telegram export; a trailing link or different whitespace must not make every real result fail. If they differ, widen the parser to the real shape, still strict.
- Tests: unit tests for the parser (the export's 170 real results as fixtures, plus archive/edited/quoted/garbage cases) and the streak rules (example above, midnight reset, duplicates, X/6); a NixOS VM test where the bot builds its board from a seeded room if the existing Matrix tests make that cheap.
- Owner's hands-on steps (secret, invite, moderator power level, deleting #test), guided live one at a time.
