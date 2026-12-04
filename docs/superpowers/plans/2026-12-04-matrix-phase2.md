# Matrix phase 2 (the chat) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Bring the full WhatsApp (two chats) and Telegram history of the owner's chat with Bhavana into one unencrypted Matrix room, as the real accounts at the original times, and be able to rebuild that room later when missing Telegram files are recovered.

**Architecture:** A stdlib-only Python program, `matrix-import`, run by hand on the laptop as `home`. It is a Synapse appservice (registration rendered by sops, non-exclusive namespace for the two accounts) and posts through the normal client API on `127.0.0.1:8008` with `?user_id=` and `?ts=`. Three readers (Telegram export, WhatsApp `msgstore.db`, an old Matrix room) yield one `Message` type. The importer merges them by time and posts one at a time, recording every event in a SQLite state database, so a run can resume and uploads are reused.

**Tech Stack:** Python 3 (nixpkgs, stdlib only: `urllib`, `sqlite3`, `hashlib`, `json`, `html`, `unittest`), NixOS 26.11 (Synapse 1.165.0, MAS 1.30.0), sops-nix, NixOS VM tests.

**Spec:** `docs/superpowers/specs/2026-12-04-matrix-design.md`, section "Phase 2: the chat" (the rest is context; phase 1 is built: `modules/matrix.nix`, `tests/matrix.nix`).

**References:** `references/README.md` (git-ignored clones). Main models: `references/Awesome-Technologies_slack-matrix-migration` (Apache-2.0) for the Matrix side, `references/KnugiHK_WhatsApp-Chat-Exporter` (MIT) for `msgstore.db`. Code may be copied only from MIT/BSD/Apache sources (keep their notice in a comment); GPL/AGPL/unlicensed sources are for reading only.

## Global Constraints

- **Private data never enters the repo, a commit, the Nix store or a log.** Real exports live only in `/home/home/data/matrix-import/` on the laptop (and `~/ChatExport_2026-12-04`, `~/private/whatsapp` on the desktop). Tests use synthetic fixtures written for them. Subagents never read the real exports; only the owner-guided Task 9 touches them.
- **Output and logs never contain message text, captions, file names, phone numbers or JIDs**: only source IDs (`telegram:<id>`, `whatsapp:<n>:<key_id>`, `matrix:<event id>`), counts, dates (`YYYY-MM`) and Matrix room/event IDs.
- The server name is never in the repo (it's `matrix_domain` in `secrets.yml`). The registration's user regex is `^@(indegrowl|lunastixx):.*$`. Without federation, Synapse only lets an appservice act as local users, so the domain isn't needed.
- Appservice registration: `id: matrix-import`, `url: null`, `sender_localpart: matrix-import`, `rate_limited: false`, `namespaces.users: [{exclusive: false, regex: "^@(indegrowl|lunastixx):.*$"}]`, no alias/room namespaces. Tokens are `matrix_import_as_token` / `matrix_import_hs_token` in `secrets.yml` (`openssl rand -hex 32` each).
- Synapse is reached at `http://127.0.0.1:8008` only. Nothing new is exposed and the firewall is unchanged. The admin API is used only on localhost, with a token issued by `mas-admin` for one run and revoked after.
- Sources merge **strictly by time**, with no visible source marker. Every event's content carries `"org.indehome.import": {"source": "<telegram|whatsapp|matrix>", "id": "<source id>", "part": "<msg|edit|reaction:<n>>"}`.
- Sort key: `(ts_ms, SOURCE_RANK[source], seq)` with `SOURCE_RANK = {"whatsapp": 0, "telegram": 1, "matrix": 2}`. `seq` is the source's own order: Telegram `id`, WhatsApp `sort_id`, Matrix stream order. This order must be the same on every run, because resume depends on it.
- Rooms: created by `@indegrowl` with preset `trusted_private_chat`, `is_direct: true`, `@lunastixx` invited and joined, `m.room.history_visibility: shared`, **no `m.room.encryption`**, no name or avatar. Both accounts' `m.direct` lists the room.
- Senders: the owner → `@indegrowl`, Bhavana → `@lunastixx`. Anything unmappable stops the run with its source ID.
- One send at a time, in order. Each send waits for Synapse's answer and records the event before the next one. Transaction IDs are `sha256(room_id + "\0" + source_id + "\0" + part)` in hex.
- Uploads are deduplicated by SHA-256 of the file and reused across rooms. Synapse's `max_upload_size` stays `100M`; a bigger file stops the run (`UploadTooLarge`, with the source ID).
- Both accounts are muted in the room while a run posts (push rule `PUT /pushrules/global/room/{roomId}` with `{"actions": []}`, removed at the end). After the last event, `m.fully_read` and `m.read` are set to the last event for both accounts.
- Every reviewer subagent runs on Opus.

## Review Focus

1. **A send that Synapse stored but the importer didn't record** (crash or timeout between Synapse's answer and the state write). Resume must not post it twice. Pinned in Task 6 (`resume_after_unrecorded_send`: same txn ID, Synapse returns the same event ID) and in Task 8 (`resume_no_duplicates`).
2. **Text with HTML-special characters or markup** (`<`, `&`, `*not bold` with no closing star, a URL with `_`). It must show exactly as typed. Pinned in Task 3 (`html_is_escaped`, `whatsapp_unbalanced_markup_is_literal`).
3. **A reply whose target was skipped, is missing or comes later** (revoked, a service line, another chat). It becomes a plain message, not an error. Pinned in Task 6 (`reply_to_unknown_target_is_plain`).
4. **Equal timestamps across sources.** Same order on every run. Pinned in Task 2 (`merge_order_is_stable`).
5. **Synapse restarting mid-run** (connection refused, 502, 429). The run waits and retries, then stops cleanly with the last recorded source ID. It never skips a message. Pinned in Task 6 (`retries_then_stops_on_server_errors`, `honours_429_retry_after`).
6. **Private text leaking into output.** Pinned in Task 6 (`output_never_contains_text`).

---

## File structure

```
modules/matrix-import.nix          appservice registration (sops template), Synapse app_service_config_files,
                                   tokens, the matrix-import command, /home/home/data/matrix-import dir
modules/matrix.nix                 + mas-admin command (issue an admin token through MAS)
pkgs/matrix-import/                run as a directory: python3 pkgs/matrix-import <subcommand>
  __main__.py                      CLI: measure, import, rebuild, check, delete-room
  model.py                         Message, Media, Reaction; merge()
  state.py                         State (SQLite): rooms, events, uploads
  telegram.py                      read_telegram()
  whatsapp.py                      read_whatsapp()
  matrix_reader.py                 read_room()
  content.py                       event contents (formatting, media, notices, placeholders)
  client.py                        Client: Matrix HTTP (appservice), retries
  importer.py                      create_room(), run(), finish(), check()
  rebuild.py                       rebuild(), delete_room()
tests/matrix-import/
  fixtures.py                      synthetic Telegram export, msgstore.db, media files
  fake_synapse.py                  in-process fake of the endpoints the importer uses
  test_*.py                        unit tests (unittest)
tests/matrix-import.nix            VM test: real Synapse + MAS + appservice
tests/matrix-options.sh            + appservice checks
flake.nix                          + checks matrix-import-unit, matrix-import-vm
modules/secrets.nix, secrets.example.yml   + the two tokens
hosts/indehome/default.nix         + ../../modules/matrix-import.nix
docs/matrix-import.md              runbook (reference; the owner is guided live)
```

---

### Task 1: Appservice registration, admin token, and the two unknowns

The spec names two things only a real Synapse can confirm: whether an appservice may post as MAS-managed users, and whether deleting a room keeps its media. This task answers both before any importer code exists. If either fails, stop and bring it back to the owner.

**Files:**
- Create: `modules/matrix-import.nix`, `tests/matrix-import.nix`, `pkgs/matrix-import/__main__.py` (stub)
- Modify: `modules/matrix.nix` (add `mas-admin`), `modules/secrets.nix`, `secrets.example.yml`, `hosts/indehome/default.nix`, `tests/matrix-options.sh`, `flake.nix`

**Interfaces:**
- Produces: `/run/secrets/rendered/matrix-import-registration.yaml` (owner `matrix-synapse`, 0400), listed in `services.matrix-synapse.settings.app_service_config_files`; `/run/secrets/matrix_import_as_token` (owner `home`, 0400); option `indehome.matrixImport.registrationFile` (default the rendered path, overridden by the VM test); command `mas-admin <mas-cli args…>` (root, same config MAS runs with; reuse `masStoreConfig` and the `accountsStart` pattern in `modules/matrix.nix`); command `matrix-import` (wrapper: `exec ${python3}/bin/python3 ${../pkgs/matrix-import} "$@"`, with `MATRIX_IMPORT_AS_TOKEN_FILE=/run/secrets/matrix_import_as_token` and `MATRIX_IMPORT_DIR=/home/home/data/matrix-import` set); tmpfiles rule `d /home/home/data/matrix-import 0700 home users`. Create `pkgs/matrix-import/__main__.py` as a stub (prints `matrix-import: not built yet`, exits 2) so the wrapper's path exists; Task 6 replaces it.
- The VM test node `laptop` (copy the Synapse/MAS/Postgres setup from `tests/matrix.nix`, with no `vps`/`lan` nodes and no WireGuard) imports `modules/matrix-import.nix` with a test registration file and token. Later tasks add subtests to this file.

- [ ] **Step 1: Write the options checks** in `tests/matrix-options.sh`:
  ```
  has services.matrix-synapse.settings.app_service_config_files '"/run/secrets/rendered/matrix-import-registration.yaml"'
  chk sops.secrets.matrix_import_as_token.owner '"home"'
  has sops.templates.\"matrix-import-registration.yaml\".content 'rate_limited: false'
  has sops.templates.\"matrix-import-registration.yaml\".content 'url: null'
  has sops.templates.\"matrix-import-registration.yaml\".content '^@(indegrowl|lunastixx):.*$'
  hasnt sops.templates.\"matrix-import-registration.yaml\".content 'exclusive: true'
  ```
  Also: `networking.firewall.extraInputRules` is unchanged, and Synapse's listener still has only the `client` resource.
- [ ] **Step 2: Run** `scripts/nix.sh sh tests/matrix-options.sh`. Expected: the new lines FAIL, the old ones pass.
- [ ] **Step 3: Implement** `modules/matrix-import.nix`, add the tokens to `modules/secrets.nix` and `secrets.example.yml` (with the `openssl rand -hex 32` comment), add `mas-admin` to `modules/matrix.nix`, and import the module in `hosts/indehome/default.nix`. Then run the options test again. Expected: all pass.
- [ ] **Step 4: Write `tests/matrix-import.nix`** with these subtests, using curl from `laptop` against `127.0.0.1:8008`:
  - `appservice_posts_as_users`: with the as_token, `POST /createRoom?user_id=@indegrowl:matrix.home.test` (preset `trusted_private_chat`, invite lunastixx), `POST /join?user_id=@lunastixx:…`, then `PUT /send/m.room.message/<txn>?user_id=@lunastixx:…&ts=1660494986000`. `@indegrowl` logs in with its password (MAS) and reads `/messages`: the event's `sender` is `@lunastixx:matrix.home.test` and `origin_server_ts` is `1660494986000`.
  - `same_txn_same_event`: the same `PUT` with the same txn ID returns the same `event_id`, and the room has one such event.
  - `media_survives_room_delete`: upload a file as `@indegrowl` (`POST /_matrix/media/v3/upload?user_id=…`), send it as `m.image` in the room, issue an admin token with `mas-admin manage issue-compatibility-token indegrowl --yes-i-want-to-grant-synapse-admin-privileges`, `DELETE /_synapse/admin/v2/rooms/<room>` with `{"purge": true}`, poll `GET /_synapse/admin/v2/rooms/delete_status/<delete_id>` until `complete`. Then `GET /_matrix/client/v1/media/download/<server>/<media id>` with a normal user token still returns the file bytes. `POST /logout` with the admin token makes it unusable (403/401).
- [ ] **Step 5: Add** `matrix-import-vm = import ./tests/matrix-import.nix { inherit pkgs inputs; };` to `flake.nix` checks, then **run** `scripts/nix.sh nix build -L .#checks.x86_64-linux.matrix-import-vm`. Expected: pass. **If `appservice_posts_as_users` or `media_survives_room_delete` fails because of Synapse/MAS behaviour (not a test bug), stop and report it.**
- [ ] **Step 6: Run** `scripts/nix.sh nix build -L .#checks.x86_64-linux.matrix`. Expected: still passes.
- [ ] **Step 7: Commit:** `feat: matrix-import appservice registration and mas-admin`

---

### Task 2: Message model, merge and state database

**Files:**
- Create: `pkgs/matrix-import/model.py`, `pkgs/matrix-import/state.py`, `tests/matrix-import/test_model.py`, `tests/matrix-import/test_state.py`
- Modify: `flake.nix` (add `matrix-import-unit`: `runCommand` with `python3`, `cd` to a copy holding `pkgs/matrix-import` and `tests/matrix-import`, then `python3 -m unittest discover -s tests/matrix-import -v`)

**Interfaces:**
- Produces (`model.py`):
  ```python
  @dataclass(frozen=True)
  class Media:
      kind: str            # "image" | "video" | "audio" | "voice" | "file" | "sticker"
      path: Path | None    # None = missing
      mimetype: str | None
      name: str | None     # original file name (files/audio), never logged
      size: int | None
      width: int | None
      height: int | None
      duration_ms: int | None
      missing: str | None  # None, "unavailable", "deleted", "view_once"

  @dataclass(frozen=True)
  class Reaction:
      sender: str          # "owner" | "bhavana"
      key: str             # emoji
      ts: int              # ms

  @dataclass(frozen=True)
  class Message:
      source: str          # "whatsapp" | "telegram" | "matrix"
      source_id: str
      seq: int
      sender: str          # "owner" | "bhavana"
      ts: int              # ms since epoch, UTC
      kind: str            # "text" | "media" | "call" | "location" | "contact" | "poll"
      text: str = ""       # plain text (caption for media)
      html: str | None = None
      media: Media | None = None
      reply_to: str | None = None       # source_id of the replied-to message
      reactions: tuple[Reaction, ...] = ()
      edited_ts: int | None = None
      forwarded_from: str | None = None # display name, or "" if unknown
      call: dict | None = None          # {"video": bool, "duration_s": int, "missed": bool}
      carried_event: dict | None = None # matrix source only: the old event's content, ready to repost

  SOURCE_RANK = {"whatsapp": 0, "telegram": 1, "matrix": 2}
  def sort_key(m: Message) -> tuple[int, int, int]
  def merge(*streams: Iterable[Message]) -> Iterator[Message]   # heapq.merge on sort_key; each input must already be sorted
  ```
- Produces (`state.py`):
  ```python
  class State:
      def __init__(self, path: Path)                                  # creates the tables if missing
      def add_room(self, room_id: str, purpose: str) -> None          # purpose: "dry-run" | "real"
      def rooms(self) -> list[tuple[str, str, int]]                   # (room_id, purpose, finished)
      def mark_finished(self, room_id: str) -> None
      def event(self, room_id: str, source_id: str, part: str) -> str | None
      def record(self, room_id: str, source_id: str, part: str, event_id: str) -> None  # commits at once
      def count(self, room_id: str, source: str, part: str = "msg") -> int
      def upload(self, sha256: str) -> str | None                      # mxc URI
      def record_upload(self, sha256: str, mxc: str, size: int) -> None
  ```

- [ ] **Step 1: Write the failing tests:**
  - `merge_order_is_stable`: a WhatsApp, a Telegram and a Matrix message all with `ts=1000`, plus a Telegram one at `ts=999`, merge to `[tg@999, wa@1000, tg@1000, mx@1000]`. Merging the same input again gives the same order.
  - `merge_interleaves_by_time`: two sorted streams interleave strictly by `ts`.
  - `state_survives_reopen`: `record()` then a new `State(path)` returns the same `event()`; `count(room, "telegram")` counts only `part="msg"` rows whose source ID starts with `telegram:`.
  - `upload_dedup`: `record_upload("abc", "mxc://s/x", 3)`, then `upload("abc") == "mxc://s/x"`, and `upload("zzz") is None`.
- [ ] **Step 2: Run** `scripts/nix.sh nix build -L .#checks.x86_64-linux.matrix-import-unit`. Expected: FAIL (modules missing).
- [ ] **Step 3: Implement** `model.py` and `state.py`. State runs SQLite in WAL mode with `synchronous=FULL`, and each `record()` commits.
- [ ] **Step 4: Run** the check. Expected: PASS.
- [ ] **Step 5: Commit:** `feat: matrix-import message model, merge and state`

---

### Task 3: Event contents

**Files:**
- Create: `pkgs/matrix-import/content.py`, `tests/matrix-import/test_content.py`

**Interfaces:**
- Consumes: Task 2 types.
- Produces:
  ```python
  def telegram_entities_to_html(entities: list[dict]) -> str | None   # None when every entity is plain
  def whatsapp_markup_to_html(text: str) -> str | None                # None when there's no markup
  def message_content(m: Message, mxc: str | None, reply_event: str | None) -> dict
  def edit_content(m: Message, original_event: str) -> dict          # m.replace with the same text
  def reaction_content(target_event: str, r: Reaction, index: int, m: Message) -> dict
  def tag(m: Message, part: str) -> dict   # {"org.indehome.import": {"source", "id", "part"}}
  ```

Mapping, from the spec's table: `text` → `m.text` (`format: org.matrix.custom.html` only when `html`); `image` → `m.image`; `video` → `m.video`; `voice` → `m.audio` with `"org.matrix.msc3245.voice": {}` and `"org.matrix.msc1767.audio": {"duration": ms}`; `audio` → `m.audio`; `file` → `m.file` (body = the original name); `sticker` → event type `m.sticker` (the importer sends it as that type, with `body` = emoji or "Sticker"); `info` carries `mimetype`, `size`, `w`/`h`, `duration`. Captions go in `body` with `filename` set (the spec's media caption form). A missing file becomes `m.notice` with body `"📷 Photo not available"` / `"🎥 Video not available"` / `"🎤 Voice message not available"` / `"📎 File not available"` / `"🔒 View-once photo"` / `"🔒 View-once video"`, then a newline and the caption when there is one. Call → `m.notice` `"📞 Call, 12 min"` / `"📹 Video call, 3 min"` / `"📞 Missed call"`, with duration rounded up to whole minutes and `"<1 min"` under 60 s. Forward → first line `"Forwarded from <name>"`, or `"Forwarded"` when the name is empty (in `formatted_body` as `<em>…</em>`). Reply → `"m.relates_to": {"m.in_reply_to": {"event_id": …}}`, no fallback quote. Every content gets `tag(m, part)`. `carried_event` (Matrix source) → the old content with its `m.relates_to` remapped by the importer, plus `tag`.

- [ ] **Step 1: Write the failing tests:**
  - `html_is_escaped`: text `a < b & "c"` with a bold entity → `formatted_body` has `&lt;`, `&amp;`, and no raw `<` from the text.
  - `telegram_entities`: bold, italic, underline, strikethrough, code, pre, text_link, link, spoiler (`<span data-mx-spoiler>`), blockquote each give the expected tag; plain-only entities give `None`.
  - `whatsapp_markup`: `*bold*` → `<strong>`, `_it_` → `<em>`, `~s~` → `<del>`, ```` ```m``` ```` → `<code>`. **`whatsapp_unbalanced_markup_is_literal`:** `5 * 3 = 15`, `snake_case_name` and `*not closed` stay literal (`None`, or the text escaped unchanged).
  - `voice_content`: has `msgtype: m.audio`, the voice marker and the duration.
  - `placeholder_texts`: each `missing` kind gives the exact body above, with the caption on the next line.
  - `call_texts`: 0 s missed, 59 s → `<1 min`, 61 s → `2 min`, video.
  - `forward_and_reply`: the forward line comes first; the reply relation has the given event ID.
  - `tag_present`: every builder's output has the tag with the right `part`.
- [ ] **Step 2: Run** the unit check. Expected: FAIL.
- [ ] **Step 3: Implement** `content.py`. Escape with `html.escape` before wrapping tags. WhatsApp markup only counts when the markers sit at word boundaries.
- [ ] **Step 4: Run** the unit check. Expected: PASS.
- [ ] **Step 5: Commit:** `feat: matrix-import builds event contents`

---

### Task 4: Telegram reader

**Files:**
- Create: `pkgs/matrix-import/telegram.py`, `tests/matrix-import/fixtures.py` (Telegram part), `tests/matrix-import/test_telegram.py`

**Interfaces:**
- Consumes: `Message`, `Media`, `Reaction` (Task 2); `telegram_entities_to_html` (Task 3).
- Produces:
  ```python
  def read_telegram(export: Path, retries: list[Path], people: dict[str, str]) -> Iterator[Message]
  # export: dir with result.json; retries: later exports (photos/files), each a dir with result.json;
  # people: Telegram from_id -> "owner" | "bhavana" (e.g. {"user111": "owner", "user222": "bhavana"})
  def telegram_stats(export: Path, retries: list[Path]) -> dict   # counts per media kind, missing, service actions
  ```
  `fixtures.py` produces `make_telegram_export(dir: Path, *, missing_ids: set[int] = set()) -> None` and `make_telegram_retry(dir: Path, ids: set[int]) -> None`, which write synthetic `result.json` files and small media files.

Export format, as seen in the real export (keys only): messages have `id`, `type` (`message`|`service`), `date_unixtime` (string, seconds), `from_id`, `text` (str, or a list of str/entity dicts), `text_entities` (list of `{type, text, href?}`), `reply_to_message_id`, `edited_unixtime`, `forwarded_from`, `reactions` (`[{type, count, emoji, recent: [{from_id, date}]}]`), `photo` / `file` (a relative path, or a string starting with `(File` when missing), `media_type` (`sticker`, `video_file`, `voice_message`, `animation`, `audio_file`, `video_message`), `mime_type`, `file_name`, `width`, `height`, `duration_seconds`, `sticker_emoji`, `thumbnail`, `location_information` (`latitude`, `longitude`), `contact_information`, `poll`. Service `action` values present: `phone_call` (with `duration_seconds`, `discard_reason`), `pin_message`, `edit_chat_theme`, `set_chat_wallpaper`, `set_same_chat_wallpaper`, `joined_telegram`, `take_screenshot`. Sticker mimetypes present: `image/webp`, `application/x-tgsticker`, `video/webm`.

- [ ] **Step 1: Write the failing tests** (on the fixture):
  - `ids_times_senders`: `source_id == "telegram:<id>"`, `seq == id`, `ts == int(date_unixtime) * 1000`, sender is mapped through `people`. An unknown `from_id` raises `UnknownSender("telegram:<id>")`.
  - `text_entities_rendered`: a message with a `bold` and a `text_link` entity yields `text` as the plain concatenation and `html == telegram_entities_to_html(entities)`; a plain message has `html is None`.
  - `media_kinds`: photo → `image`; `video_file`/`animation`/`video_message` → `video`; `voice_message` → `voice`; `audio_file` → `audio`; `file` with no media type → `file`; webp sticker → `sticker`; a `.tgs` sticker with a `thumbnail` → `sticker` using the thumbnail path; a `.tgs` with no thumbnail → `kind="text"`, `text = sticker_emoji`.
  - `missing_media`: a `photo` starting with `(File` → `Media(path=None, missing="unavailable")`, with the caption kept.
  - `retry_fills_missing`: with `make_telegram_retry` holding id 5, the message with id 5 gets the retry file's path. Others stay missing.
  - `reply_edit_forward_reaction`: `reply_to == "telegram:<n>"`, `edited_ts == edited_unixtime * 1000`, `forwarded_from` is the name, and reactions map each `recent` entry to `Reaction(sender, emoji, date*1000)`.
  - `calls_and_skips`: `phone_call` → `kind="call"`, `call={"video": False, "duration_s": n, "missed": discard_reason == "missed"}`, sender = the `actor_id` mapping. Every other service action is skipped. `telegram_stats` reports the skipped actions by name with counts.
  - `sorted_output`: the output is sorted by `sort_key`.
- [ ] **Step 2: Run** the unit check. Expected: FAIL.
- [ ] **Step 3: Implement** `telegram.py`. A file path that is set but missing on disk is treated like `(File …`, with `missing="unavailable"`.
- [ ] **Step 4: Run** the unit check. Expected: PASS.
- [ ] **Step 5: Commit:** `feat: matrix-import reads the Telegram Desktop export`

---

### Task 5: WhatsApp reader

**Files:**
- Create: `pkgs/matrix-import/whatsapp.py`, `tests/matrix-import/fixtures.py` (WhatsApp part), `tests/matrix-import/test_whatsapp.py`

**Interfaces:**
- Consumes: Task 2 types; `whatsapp_markup_to_html` (Task 3).
- Produces:
  ```python
  def read_whatsapp(db: Path, media_root: Path, chats: list[str]) -> Iterator[Message]
  # chats: jid.raw_string of each chat to read, in config order; chat n (1-based) gives source ids "whatsapp:<n>:<key_id>"
  # sender: message.from_me = 1 -> "owner", else "bhavana"; the db is opened read-only (mode=ro URI)
  def whatsapp_stats(db: Path, media_root: Path, chats: list[str]) -> dict  # per chat: counts by message_type, missing media, skipped types
  ```
  `fixtures.py`: `make_msgstore(path: Path, media_root: Path) -> list[str]` creates a database holding **only** these tables, with the column lists copied from the real schema (schema only; the real `CREATE TABLE` statements are in WhatsApp's Android schema and in `references/KnugiHK_WhatsApp-Chat-Exporter`): `message`, `message_media`, `message_quoted`, `message_add_on`, `message_add_on_reaction`, `message_edit_info`, `message_forwarded`, `message_location`, `message_vcard`, `message_poll`, `message_poll_option`, `message_call_log`, `call_log`, `message_revoked`, `jid`, `chat`. It returns the fixture's two chat JIDs.

Key facts (from the real schema): `message(_id, chat_row_id, from_me, key_id, timestamp ms, message_type, text_data, sort_id)`; `chat(_id, jid_row_id)` → `jid(_id, raw_string)`; media: `message_media(message_row_id, file_path relative to the WhatsApp folder (e.g. "Media/WhatsApp Images/…"), mime_type, file_size, width, height, media_duration (s), media_name, media_caption)`; replies: `message_quoted.message_row_id` = the replying message, `message_quoted.key_id` = the target's `key_id`; reactions: `message_add_on(parent_message_row_id, from_me, timestamp)` joined with `message_add_on_reaction(message_add_on_row_id, reaction)` (an empty reaction = removed, skip); edits: `message_edit_info(message_row_id, edited_timestamp)`; forwarded: a row in `message_forwarded`; calls: `message_call_log(message_row_id, call_log_row_id)` → `call_log(from_me, video_call, duration, call_result)`.

Message types to map (check them against `WhatsApp-Chat-Exporter`): 0 text; 1 image; 2 audio (voice if the path is under `WhatsApp Voice Notes` or the mimetype is `audio/ogg; codecs=opus`); 3 video; 13 GIF (video); 20 sticker; 9 document (file); 5 location; 4 contact (vcard); 42/43 view-once image/video (`missing="view_once"`); 90 call; 15 revoked (skip); 7 system (skip). Any other type: text if `text_data` is set, otherwise skipped and counted by type in `whatsapp_stats`.

- [ ] **Step 1: Write the failing tests** on the fixture:
  - `two_chats_ids_and_senders`: both chats are read; `source_id == f"whatsapp:{n}:{key_id}"`, `seq == sort_id`, `ts == timestamp`, `from_me` → owner. The output is sorted by `sort_key` across both chats.
  - `media_and_missing`: an image whose file exists → `Media(kind="image", path=media_root/file_path, width, height)`; a `NULL` `file_path` or a missing file → `missing="deleted"` with the caption kept; type 42 → `missing="view_once"`.
  - `voice_vs_audio`: an opus file in Voice Notes → `voice` with `duration_ms = media_duration*1000`; an mp3 → `audio`.
  - `reply_reaction_edit_forward`: `reply_to` resolves through `message_quoted.key_id` to `whatsapp:<n>:<key_id>` of a message in either chat (the same `key_id` lookup, chat taken from `parent_message_chat_row_id`); a reaction has its own sender/timestamp; an empty reaction is skipped; `edited_ts` is set; forwarded → `forwarded_from == ""`.
  - `calls_location_contact`: a call → `kind="call"` with `missed = (duration == 0)` (the reference shows how `call_result` maps; use it if clearer); a location → `kind="location"`, text holding `geo:` / map link data; a contact → `kind="contact"`.
  - `skips_revoked_and_system`: types 15 and 7 are not yielded and are counted in `whatsapp_stats`.
  - `db_is_read_only`: the reader never writes (the fixture file's mtime and hash are unchanged).
- [ ] **Step 2: Run** the unit check. Expected: FAIL.
- [ ] **Step 3: Implement** `whatsapp.py`. WhatsApp's own markup in `text_data` is rendered by `content.whatsapp_markup_to_html` (Task 3) into `html`.
- [ ] **Step 4: Run** the unit check. Expected: PASS.
- [ ] **Step 5: Commit:** `feat: matrix-import reads the WhatsApp database`

---

### Task 6: Client, importer and CLI (import, check, measure)

**Files:**
- Create: `pkgs/matrix-import/client.py`, `pkgs/matrix-import/importer.py`, `pkgs/matrix-import/__main__.py`, `tests/matrix-import/fake_synapse.py`, `tests/matrix-import/test_importer.py`

**Interfaces:**
- Consumes: Tasks 2–5.
- Produces:
  ```python
  class Client:                                   # client.py
      def __init__(self, base_url: str, as_token: str, *, retries: int = 8, sleep=time.sleep)
      server_name: str                             # from GET /_matrix/client/v3/account/whoami (as_token alone -> @matrix-import:<server>)
      def user(self, who: str) -> str              # "owner" -> "@indegrowl:<server>", "bhavana" -> "@lunastixx:<server>"
      def create_room(self) -> str                 # the room rules in Global Constraints, as owner; bhavana joins
      def send(self, room: str, who: str, etype: str, content: dict, ts: int, txn: str) -> str
      def state(self, room: str, who: str, etype: str, key: str, content: dict) -> str
      def upload(self, who: str, path: Path, mimetype: str | None) -> str   # mxc
      def set_direct(self, room: str) -> None      # adds the room to both accounts' m.direct
      def mute(self, room: str) -> None; def unmute(self, room: str) -> None
      def mark_read(self, room: str, event: str) -> None   # both accounts: m.fully_read + m.read
      def messages(self, room: str, who: str, from_token: str | None, direction: str = "f") -> dict
      def admin(self, method: str, path: str, token: str, body: dict | None = None) -> dict
  class ServerError(Exception), UploadTooLarge(Exception), UnknownSender(Exception)

  def create_room(client: Client, state: State, purpose: str) -> str      # importer.py: create, set m.direct, mute, record
  def run(client: Client, state: State, room: str, messages: Iterable[Message], *, delay: float = 0.0,
          stop_after: int | None = None, progress=print) -> str | None     # posts; returns the last event id
  def finish(client: Client, state: State, room: str, last_event: str) -> None   # unmute, mark read, mark finished
  def check(client: Client, state: State, room: str, expected: dict[str, int]) -> dict  # see Step 1
  ```
  CLI (`python3 pkgs/matrix-import <cmd>`). It reads `$MATRIX_IMPORT_DIR/config.json` (`{"telegram": {"export": "telegram", "retries": ["telegram-retry-1", …], "people": {…}}, "whatsapp": {"db": "whatsapp/msgstore.db", "media_root": "whatsapp/WhatsApp", "chats": ["…", "…"]}}`, paths relative to the dir), the token from `$MATRIX_IMPORT_AS_TOKEN_FILE`, and the state from `$MATRIX_IMPORT_DIR/state.sqlite`:
  - `measure`: `telegram_stats` + `whatsapp_stats` + total media bytes + free space on `/var/lib`.
  - `import --purpose dry-run|real [--limit N] [--room ROOM] [--delay S] [--stop-after N]`: without `--room`, creates a room. `--room` resumes it. `--limit N` takes the first N messages of each source (for the small dry run).
  - `check --room ROOM`.

`run()` per message: skip any part already in `state`; upload media through `state.upload()` (the SHA-256 is computed while reading, and the upload is recorded before the send); send the message as the sender with `ts=m.ts`; then the edit (`ts=m.edited_ts`); then each reaction (`ts=r.ts`, or `m.ts` if earlier than the message); record each part as soon as its send returns. A `reply_to` not in `state` for this room → no relation. Progress every 500 messages: `"<n>/<total> <YYYY-MM> <source>"`, only that.

- [ ] **Step 1: Write the failing tests** against `fake_synapse.FakeSynapse` (a `ThreadingHTTPServer` in a thread, like `tests/arr-setup-test.py`). It implements whoami, createRoom, join, send (with txn dedup per user), state, upload, account data, push rules, read_markers, messages; records every request; and can be told to fail the next N requests with 502, refuse connections, or answer 429 with `retry_after_ms`.
  - `import_end_to_end`: fixture Telegram + WhatsApp → `run` → every fixture message is one `m.room.message`/`m.sticker` event in merged order; each event's `ts` query equals the source time; `user_id` is the mapped account; reply/edit/reaction events point to the right event IDs; uploads equal the number of distinct files (a duplicated file is uploaded once).
  - `room_rules`: the createRoom body has `preset: trusted_private_chat`, `is_direct: true`, and no `m.room.encryption` in `initial_state`; bhavana joins; both `m.direct`s list the room.
  - `muted_then_unmuted`: the push rule PUT happens for both users before the first send, and its DELETE after the last send; `read_markers` for both point to the last event.
  - `resume_after_unrecorded_send`: the fake accepts send #10 but the test drops the connection before the answer reaches the importer (fake option `drop_response_on=10`); on rerun, the importer re-sends #10 with the same txn ID, the fake returns the same event ID, and the room has exactly one copy.
  - `stop_after_then_resume`: `stop_after=7`, then a second `run` → no duplicate source IDs, and the total equals the input.
  - `reply_to_unknown_target_is_plain`: a reply to a source ID never posted → no `m.relates_to`.
  - `retries_then_stops_on_server_errors`: 3 × 502 then OK → posted (`sleep` patched, waits of 1, 2, 4 s). With a permanent 502 → `ServerError` naming the last recorded source ID; nothing is skipped.
  - `honours_429_retry_after`: a 429 with `retry_after_ms: 1500` → sleeps 1.5 s, then succeeds.
  - `upload_too_large`: a fixture file over the limit (the test sets it to 10 bytes through `Client(max_upload=…)`) → `UploadTooLarge("telegram:<id>")`, and nothing after it is sent.
  - `unknown_sender_stops`: raised before anything is posted for that message.
  - `check_counts`: `check` pages the room as the owner and returns `{"telegram": {"source": n, "state": n, "room": n}, "whatsapp": {…}, "duplicates": [], "placeholders": {"telegram": [ids…], …}}`; a planted duplicate tag appears in `duplicates`.
  - `output_never_contains_text`: run the CLI (`subprocess`) on the fixture against the fake with `measure`, `import`, `check`; neither stdout nor stderr contains any fixture text, caption, file name, `from_id` or JID (the fixture marks each with a `SECRET-` prefix, and the test greps for `SECRET-`).
- [ ] **Step 2: Run** the unit check. Expected: FAIL.
- [ ] **Step 3: Implement** `client.py`, `importer.py`, `__main__.py`. Retries: connection errors, 502/503/504 and timeouts back off 1, 2, 4 … 60 s for up to `retries` tries; 429 waits `retry_after_ms`; any other 4xx stops at once. Stopping prints the source ID, never content.
- [ ] **Step 4: Run** the unit check. Expected: PASS.
- [ ] **Step 5: Commit:** `feat: matrix-import posts, resumes and checks`

---

### Task 7: Rebuild and room deletion

**Files:**
- Create: `pkgs/matrix-import/matrix_reader.py`, `pkgs/matrix-import/rebuild.py`, `tests/matrix-import/test_rebuild.py`
- Modify: `pkgs/matrix-import/__main__.py` (add `rebuild`, `delete-room`), `tests/matrix-import/fake_synapse.py` (tombstone state, the admin delete endpoints, logout)

**Interfaces:**
- Consumes: Tasks 2, 5, 6.
- Produces:
  ```python
  def read_room(client: Client, room: str, after: str | None = None) -> Iterator[Message]
  # pages /messages forward (as owner). Yields every m.room.message / m.sticker whose tag source is not
  # "telegram"/"whatsapp" (no tag, or source "matrix" from an earlier rebuild, which keeps its original id);
  # source_id "matrix:<original event id>"; sender from the user ID; ts = origin_server_ts; reactions and
  # edits found in the room are attached to their target (edits: final text, edited_ts); redacted events skipped;
  # carried_event = the content to repost (media keeps its mxc URI, no re-upload).
  def rebuild(client: Client, state: State, old_room: str, sources: Iterable[Message], *, progress=print) -> str
  # create_room(purpose "real") -> run(merge(sources, read_room(old))) -> catch-up run(read_room(old, after=last seen))
  # -> state(old, owner, "m.room.tombstone", "", {"body": "This room has moved.", "replacement_room": new})
  # -> catch-up again -> finish(). Returns the new room id.
  def delete_room(client: Client, room: str, admin_token: str) -> None
  # DELETE /_synapse/admin/v2/rooms/{room} {"purge": true} -> delete_id; poll GET /_synapse/admin/v2/rooms/delete_status/{delete_id} until "complete" (raise on "failed");
  # then POST /logout with the admin token.
  ```
  CLI: `rebuild --old-room ROOM`; `delete-room --room ROOM` reads the admin token from stdin (never argv), prints the room ID and its purpose from `state` (or `unknown`, e.g. a phase 1 test room), and refuses the newest finished `real` room.

- [ ] **Step 1: Write the failing tests** (fake Synapse):
  - `carries_matrix_messages`: an old room with imported events plus three untagged messages (text by bhavana, an image by owner, a reply to an imported Telegram message) → the new room has them after the history, at their `origin_server_ts`, the image with the same mxc (no upload request), and the reply pointing to the new room's event for that Telegram message.
  - `carried_twice_keeps_id`: rebuild a rebuilt room → the carried messages keep `matrix:<first original id>` and appear once.
  - `retry_fills_gap`: a fixture Telegram message missing in the export but present in a retry dir is a placeholder in the old room and an image in the new room.
  - `catch_up_and_tombstone`: the fake injects a new message into the old room after the main run → it's carried. The tombstone is in the old room with `replacement_room` = new.
  - `delete_room_flow`: the delete call has `purge: true`; status is polled; logout is called; a `failed` status raises.
  - `delete_refuses_current`: `delete-room` on the newest finished real room exits non-zero without calling the admin API.
- [ ] **Step 2: Run** the unit check. Expected: FAIL.
- [ ] **Step 3: Implement** `matrix_reader.py`, `rebuild.py` and the CLI subcommands.
- [ ] **Step 4: Run** the unit check. Expected: PASS.
- [ ] **Step 5: Commit:** `feat: matrix-import rebuilds a room and deletes the old one`

---

### Task 8: VM test, end to end

**Files:**
- Modify: `tests/matrix-import.nix`

**Interfaces:**
- Consumes: the `matrix-import` command (Task 1), the fixtures (`tests/matrix-import/fixtures.py`: write a small runner the test calls to create `/home/home/data/matrix-import/{telegram,telegram-retry-1,whatsapp}` and `config.json`), `mas-admin`.

- [ ] **Step 1: Add the subtests** (as `home`, using the real `matrix-import` command):
  - `import_fixtures`: `matrix-import import --purpose real --stop-after 5`, then, mid-run, both accounts have the room push rule with `actions: []`. Then `matrix-import import --room <room>` finishes. Logged in as each account through MAS: `/messages` shows every fixture message with the right sender and `origin_server_ts`; a reply's `m.in_reply_to` resolves; a reaction and an `m.replace` exist; an `mxc` downloads with the fixture bytes; the room state has no `m.room.encryption`; both accounts are joined and list the room in `m.direct`; the push rule is gone; `m.fully_read` is the last event.
  - `resume_no_duplicates`: `matrix-import check --room <room>` exits 0 with no duplicates, and the counts match the fixture.
  - `rebuild_and_delete`: `@lunastixx` logs in with its password and sends a normal message. A retry dir fills one placeholder. `matrix-import rebuild --old-room <room>` → the new room has the filled image and the carried message; the old room has the tombstone. `mas-admin manage issue-compatibility-token indegrowl --yes-i-want-to-grant-synapse-admin-privileges | matrix-import delete-room --room <old>` → the old room is gone (`GET /_synapse/admin/v1/rooms/<old>` 404 with a fresh admin token), and an mxc first uploaded for the old room still downloads.
  - `nothing_private_in_journal`: no fixture `SECRET-` string in `journalctl` or in the command output captured above.
- [ ] **Step 2: Run** `scripts/nix.sh nix build -L .#checks.x86_64-linux.matrix-import-vm`. Expected: pass. Fix bugs in Tasks 2–7 files with their own commits.
- [ ] **Step 3: Run all checks:** `scripts/nix.sh nix flake check -L`, `scripts/nix.sh sh tests/matrix-options.sh`, `bash scripts/check-public.sh`. Expected: all pass, no leaks.
- [ ] **Step 4: Commit:** `test: matrix-import end to end (import, resume, rebuild, delete)`

---

### Task 9: Runbook, deploy, dry runs and the real import (with the owner)

**Guided live, one step at a time (owner):** Claude gives one step in chat with exactly what to do and what the owner should see, waits for the result, and only then gives the next. Anything Claude can run itself (deploys, copying over the LAN, `measure`, `check`, the imports), Claude runs and reports. `docs/matrix-import.md` is the reference, not the instructions.

**Files:**
- Create: `docs/matrix-import.md` (what each subcommand does, where the data lives, how to rebuild and delete, how to recover from a stopped run)

- [ ] **Step 1: Write `docs/matrix-import.md` and commit** it: `docs: matrix-import runbook`.
- [ ] **Step 2: Secrets.** `scripts/secrets.sh set matrix_import_as_token` and `… matrix_import_hs_token` (each from `openssl rand -hex 32`, never echoed), then `bash scripts/check-public.sh`. **Both before the push**, because merging to `main` is the deploy.
- [ ] **Step 3: Deploy.** Push to `main`. On the laptop: `systemctl is-active matrix-synapse`, Synapse's log shows the appservice registration loaded, and `matrix-import measure` runs (with no data yet it reports the missing config).
- [ ] **Step 4: Copy the sources over the LAN** (Claude runs `rsync` from the desktop, checksums verified): `~/ChatExport_2026-12-04/` → `/home/home/data/matrix-import/telegram/`; `~/private/whatsapp/decrypted/msgstore.db` → `…/whatsapp/msgstore.db`; `~/private/whatsapp/2026-12-04/WhatsApp/` → `…/whatsapp/WhatsApp/`. The owner gives the Telegram `from_id`s and the two WhatsApp chat JIDs, and Claude writes `config.json` (0600). Then `matrix-import measure`. Expected: about 187,103 Telegram and 44,859 WhatsApp messages (26,056 + 18,803), 2,006 Telegram media unavailable, and enough free space.
- [ ] **Step 5: Small dry run.** `matrix-import import --purpose dry-run --limit 300`. The owner checks, on Android Element X as `@indegrowl` and in Element Web as `@lunastixx`: formatting, a photo, a video, a voice note (plays), a sticker, a reply, a reaction, "(edited)", a call notice, a placeholder, a WhatsApp and a Telegram stretch in the right order, and that the phone didn't buzz. Fix and repeat until right. Delete each dry-run room with `delete-room`.
- [ ] **Step 6: Full dry run.** `matrix-import import --purpose dry-run`. Watch Synapse's memory (`systemctl status matrix-synapse`, against the 512M cap) and the speed. If Synapse hits the cap, raise it for the run or add `--delay`, and say so. Then `matrix-import check`: counts match, no duplicates. The owner spot-checks the oldest WhatsApp message (2022), the first Telegram message (Dec 2023), a photo, a voice note, a reply, an edit and the newest message, from both accounts. Delete the room.
- [ ] **Step 7: The real import.** `matrix-import import --purpose real` (reuses every upload), then `check` and the same spot-checks. Delete the phase 1 test rooms, including the encrypted `throwaway`, with `delete-room` (their IDs from the owner's Element X).
- [ ] **Step 8: Record** in the spec's phase 2 section what was built and measured (speed, run time, Synapse memory, disk), and in the spec's status line. Commit: `docs: Matrix phase 2 built`.
- [ ] **Later (not in this plan's done):** the handover (spec, unchanged), and the rebuild once Telegram allows the two retry exports, guided the same way.
