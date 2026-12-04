# Matrix phase 2 (the chat) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Build the owner's full WhatsApp (two chats) and Telegram history with Bhavana into one unencrypted Matrix room, as the real accounts at the original times. The build runs in a Synapse on the desktop, and the result moves to the laptop once.

**Architecture:** A build VM on the desktop runs the laptop's exact Synapse and Postgres versions. Its Synapse has MAS off, an appservice registered, and Postgres without flushing. It starts from a snapshot of the laptop's Synapse database and signing key. `matrix-import` is a stdlib-only Python program run inside the VM. It reads the Telegram export and the WhatsApp database (shared read-only), merges them by time, and posts one event at a time through the appservice with `?user_id=` and `?ts=`. Every event is recorded in a SQLite state database, so a stopped build resumes. The build's database dump and media then replace the laptop's Synapse database, and a rollback to the snapshot is always available.

**Tech Stack:** Python 3 (nixpkgs, stdlib only), NixOS 26.11 (Synapse 1.165.0, MAS 1.30.0, `postgresql_18`), NixOS VMs (QEMU/KVM in the repo's Podman Nix container), bash + shellcheck.

**Spec:** `docs/superpowers/specs/2026-12-04-matrix-design.md`, section "Phase 2: the chat". The rest is context; phase 1 is built: `modules/matrix.nix`, `modules/postgres.nix`, `tests/matrix.nix`, `docs/matrix-restore.md`.

**References:** `references/README.md` (git-ignored clones). Main models: `references/Awesome-Technologies_slack-matrix-migration` (Apache-2.0) for the Matrix side and `references/KnugiHK_WhatsApp-Chat-Exporter` (MIT) for `msgstore.db`. Copy code only from MIT/BSD/Apache sources, keeping their notice in a comment. GPL/AGPL/unlicensed sources are for reading only.

## Global Constraints

- **Private data never enters the repo, a commit, the Nix store or a log.** The real sources are `~/ChatExport_2026-12-04/` and `~/private/whatsapp/` on the desktop. The build's work folder is `~/private/matrix-build/` (snapshot, signing key, runtime config, appservice tokens, state, media, dumps). Tests use synthetic fixtures. Subagents never read the real sources or the work folder; only the owner-guided Task 9 touches them.
- **Output and logs never contain message text, captions, file names, phone numbers or JIDs**: only source IDs (`telegram:<id>`, `whatsapp:<n>:<key_id>`), counts, months (`YYYY-MM`) and Matrix IDs.
- The server name is never in the repo (it's `matrix_domain` in `secrets.yml`). The build VM gets it at runtime from the work folder.
- **The build Synapse uses exactly the laptop's Synapse settings** from `modules/matrix.nix`, through a shared module, except for: MAS integration off; `app_service_config_files` = the work folder's registration; federation sender off (`federation_sender_instances = [ ]`); `presence.enabled = false`; `media_store_path` = the work folder's `media_store`; `signing_key_path` = the work folder's copy of the laptop key; `MemoryMax = "4G"`. Build Postgres: `fsync = off`, `synchronous_commit = off`, `full_page_writes = off`, same package and C collation as `modules/postgres.nix`.
- **The build VM has no network out**: user-mode networking with `restrict=on`, with only SSH forwarded to the host's `127.0.0.1:2222`.
- Appservice registration (build only): `id: matrix-import`, `url: null`, `sender_localpart: matrix-import`, `rate_limited: false`, `namespaces.users: [{exclusive: false, regex: "^@(indegrowl|lunastixx):.*$"}]`, no alias or room namespaces, tokens from `openssl rand -hex 32` written to the work folder.
- **The laptop never loads the appservice.** Its only new piece is `mas-admin` plus the move script. `secrets.yml` gets no new entries.
- Sources merge **strictly by time**, with no visible source marker. Sort key `(ts_ms, SOURCE_RANK[source], seq)`, with `SOURCE_RANK = {"whatsapp": 0, "telegram": 1}` and `seq` = Telegram `id` / WhatsApp `sort_id`. The order must be the same on every run.
- Every event's content carries `"org.indehome.import": {"source": "<telegram|whatsapp>", "id": "<source id>", "part": "<msg|edit|reaction:<n>>"}`.
- Room: created by `@indegrowl` with preset `trusted_private_chat`, `is_direct: true`, `@lunastixx` invited and joined, `m.room.history_visibility: shared`, **no `m.room.encryption`**, no name or avatar, and listed in both accounts' `m.direct`.
- One send at a time, in order. Transaction ID = hex `sha256(room_id + "\0" + source_id + "\0" + part)`. Uploads are deduplicated by SHA-256. A file over 512 MB stops the build (owner, 2026-12-04: max_upload_size 512M on both).
- Both accounts are muted in the room while posting (`PUT /pushrules/global/room/{roomId}` `{"actions": []}`, deleted at the end). At the end, both accounts' `m.fully_read` and `m.read` are set to the last event.
- Exact copy: `"🔒 View-once photo"`, `"🔒 View-once video"`, `"📷 Photo not available"`, `"🎥 Video not available"`, `"🎤 Voice message not available"`, `"📎 File not available"`, `"📞 Call, <n> min"`, `"📹 Video call, <n> min"`, `"📞 Missed call"` (`<1 min` under 60 s, otherwise rounded up), `"Forwarded from <name>"` / `"Forwarded"`. A caption goes on the next line.
- The move never deletes media on the laptop (it only adds files) and never touches MAS or its database.
- **Every long step always shows an estimate of the time remaining** (owner, 2026-12-04): `matrix-move`'s dump, restore and media copy show bytes done, rate and ETA on stderr (`pv -s <expected bytes>`: the database size from `pg_database_size` for a dump, the dump file's size for a restore; `rsync --info=progress2` for media), and the importer's progress line includes the ETA from the recent send rate.
- Every reviewer subagent runs on Opus.

## Review Focus

1. **A send that Synapse stored but the importer didn't record** (a crash or timeout in between). Resume must not post it twice. Pinned in Task 6 (`resume_after_unrecorded_send`) and Task 8 (`build_resumes_without_duplicates`).
2. **A database built with MAS off, then run with MAS on.** Logins, the room, the m.direct, sending and push must all work normally on the laptop. Pinned in Task 1 (`moved_db_works_with_mas`) and Task 8.
3. **A move that fails halfway** (a `pg_restore` error, disk full). The laptop must never start Synapse on a half-restored database, and rollback must give back the exact snapshot. Pinned in Task 1 (`move_stops_on_restore_error`, `rollback_restores_snapshot`).
4. **Text with HTML-special characters or stray markup** (`<`, `&`, `5 * 3`, `snake_case`). It must show exactly as typed. Pinned in Task 3 (`html_is_escaped`, `whatsapp_unbalanced_markup_is_literal`).
5. **Equal timestamps across sources, and replies to messages that aren't in the room.** The order must be stable, and such a reply becomes a plain message, not an error. Pinned in Task 2 (`merge_order_is_stable`) and Task 6 (`reply_to_unknown_target_is_plain`).
6. **Private text leaking into output.** Pinned in Task 6 (`output_never_contains_text`) and Task 8.

---

## File structure

```
modules/matrix-synapse-common.nix  Synapse settings shared by the laptop and the build VM (moved out of matrix.nix)
modules/matrix.nix                 imports the common settings (no behaviour change); + mas-admin; + matrix-move on PATH
modules/matrix-build.nix           the build VM: Synapse variant, fast Postgres, shared folders, no network out, ssh
hosts/matrix-build/default.nix     the build VM's NixOS config (flake output nixosConfigurations.matrix-build)
pkgs/matrix-move.sh                laptop, as root: snapshot | apply DUMP_DIR | rollback
scripts/matrix-build.sh            desktop: prepare | start | ssh | stop (runs the VM through the Podman Nix container)
pkgs/matrix-import/                python3 pkgs/matrix-import <subcommand>
  __main__.py  model.py  state.py  content.py  telegram.py  whatsapp.py  client.py  importer.py
tests/matrix-import/               fixtures.py, fake_synapse.py, test_*.py (unittest)
tests/matrix-build.nix             VM test: laptop + build nodes, snapshot, build, move, rollback
tests/matrix-move.sh               unit tests for matrix-move.sh (stubbed commands)
tests/matrix-options.sh            + laptop unchanged, mas-admin, matrix-move
flake.nix                          + checks matrix-import-unit, matrix-move, matrix-build-vm; + nixosConfigurations.matrix-build
docs/matrix-import.md              runbook (reference; the owner is guided live)
```

---

### Task 1: The build-and-move path, proven in a VM before any importer code

The spec leaves three things that only real services can settle. Can an appservice post as these users in a MAS-off Synapse? Does that database then work under MAS on the laptop? Do move and rollback behave? This task settles them with plain `curl` posts, before the importer exists. If `moved_db_works_with_mas` fails because of Synapse or MAS behaviour (not a test bug), stop and report it.

**Files:**
- Create: `modules/matrix-synapse-common.nix`, `modules/matrix-build.nix`, `hosts/matrix-build/default.nix`, `pkgs/matrix-move.sh`, `tests/matrix-move.sh`, `tests/matrix-build.nix`
- Modify: `modules/matrix.nix`, `tests/matrix-options.sh`, `flake.nix`

**Interfaces:**
- Produces:
  - `modules/matrix-synapse-common.nix`: sets `services.matrix-synapse.settings` (everything now in `modules/matrix.nix`'s `settings` block, unchanged) and `services.postgresql` Synapse database and user. `modules/matrix.nix` imports it and keeps MAS, sops, the firewall and the accounts unit.
  - `modules/matrix-build.nix`, options `indehome.matrixBuild.workDir` (default `/work`), `indehome.matrixBuild.sourceDirs` (attrset of mount point → host path, read-only) and `indehome.matrixBuild.share` (default `true`; the VM test sets `false` and uses plain directories). It imports `matrix-synapse-common.nix` and `postgres.nix`, applies the Global Constraints overrides, and loads `${workDir}/synapse-runtime.yaml` with `-c` (the same refuse-to-start-without-it rule as the laptop). That file is `server_name`, `public_baseurl`, `signing_key_path`, `app_service_config_files`, `media_store_path`. It also runs `services.openssh` with key login for root, `virtualisation.sharedDirectories` for the work folder (rw) and the sources (ro), `virtualisation.qemu.networkingOptions` with `restrict=on` and `hostfwd=tcp:127.0.0.1:2222-:22`, `virtualisation.memorySize = 8192`, `cores = 8`, `diskSize = 40960`, and `matrix-import` on PATH (Task 6 fills it; until then a stub `pkgs/matrix-import/__main__.py` prints `matrix-import: not built yet` and exits 2).
  - `mas-admin <mas-cli args…>` on the laptop (root; MAS's own user and config, the `accountsStart` pattern from `modules/matrix.nix`).
  - `pkgs/matrix-move.sh` (installed as `matrix-move`, root only), with `DIR` = `/var/lib/matrix-move`:
    - `snapshot`: refuses while `$DIR/restoring` or `$DIR/applied` exists. It creates `$DIR/frozen` (the freeze), removes the old `snapshot.id` and any partial `snapshot.dump.new`, stops `matrix-synapse`; `pg_dump -Fc matrix-synapse > $DIR/snapshot.dump`; writes `$DIR/snapshot.id` (the dump's sha256); copies the signing key to `$DIR/signing.key`; writes `$DIR/media.list` (relative paths of every file in the media store). It leaves Synapse **stopped**. A failed snapshot keeps the freeze, removes its partial dump and says to run `matrix-move thaw`.
    - The unit has `ConditionPathExists=!/var/lib/matrix-move/restoring` and `ConditionPathExists=!/var/lib/matrix-move/frozen`: no reboot, switch, `restartUnits` or manual start brings Synapse back during a restore or the freeze.
    - The owner copies `snapshot.dump` and `snapshot.id` to the desktop's work folder. The build VM restores only a dump matching its ID and records it; `matrix-build-dump` writes it as `build.snapshot-id` right after `build.dump` (and refuses when `snapshot.id` is in the work folder but the disk never restored a snapshot). The owner copies `build.dump`, `build.snapshot-id` and `media_store/` to the laptop.
    - `apply BUILD_DIR`: requires `$DIR/snapshot.dump`, `$DIR/frozen`, `BUILD_DIR/build.snapshot-id` equal to `$DIR/snapshot.id`, and Synapse stopped. It checks `BUILD_DIR/build.dump` with `pg_restore --list`, writes `$DIR/applied`, then `dropdb --force`, `createdb -O matrix-synapse`, and `pg_restore --exit-on-error` from stdin (with `PGOPTIONS` keeping its errors out of the server log). On any error it stops without starting Synapse and prints `matrix-move: restore failed; run 'matrix-move rollback'`. It then copies `BUILD_DIR/media_store/` into the media store with `rsync -a --ignore-existing` (no deletes), `chown -R matrix-synapse:matrix-synapse`, removes `restoring` and `frozen`, and starts Synapse.
    - `rollback`: requires `applied` or `frozen`, `$DIR/snapshot.id`, and a `snapshot.dump` whose sha256 equals it (hashed with `pv` progress, before anything is dropped): a dump left without its ID by a failed re-snapshot is never restored. It stops Synapse, restores `$DIR/snapshot.dump` the same way, retires the snapshot (Synapse runs on from it), removes `applied`, `restoring` and `frozen`, and starts Synapse. Media added by `apply` stays; it's unreferenced and harmless.
    - `done`: the owner has checked the moved chat. Only when `applied` exists and neither `frozen` nor `restoring` does, it retires the snapshot and removes `applied`; afterwards `rollback` refuses and a new move starts with `snapshot`.
    - A snapshot is used once: `thaw`, a successful `rollback` and `done` retire it (`*.retired-<UTC time>`, kept until the owner deletes them).
    - `thaw`: ends a freeze without a restore (an abandoned build). It refuses while `restoring` or `applied` exists, retires the snapshot (`snapshot.dump` and `snapshot.id` renamed `*.retired-<UTC time>`, so no later apply or rollback uses a stale snapshot), removes `frozen`, and starts Synapse.
    - Every command is `set -euo pipefail`, logs to stderr, and never prints database contents.
    - Dump, restore and media copy always show progress with an ETA on stderr: `pg_dump … | pv -s <pg_database_size> > file`, `pv -s <file size> file | pg_restore …`, `rsync --info=progress2`. `pv` is a runtime dependency.

- [ ] **Step 1: Write the options checks** in `tests/matrix-options.sh`. Every existing Synapse check still passes (the settings moved, not changed). Add:
  ```
  hasnt services.matrix-synapse.settings app_service_config_files
  has environment.systemPackages mas-admin
  has environment.systemPackages matrix-move
  ```
  And for `.#nixosConfigurations.matrix-build.config`, with a second `c=` block:
  ```
  chk services.matrix-synapse.settings.presence.enabled false
  chk services.matrix-synapse.settings.federation_sender_instances '[]'
  chk services.postgresql.settings.fsync false
  chk services.postgresql.settings.synchronous_commit '"off"'
  hasnt services.matrix-synapse.settings matrix_authentication_service
  chk services.matrix-synapse.settings.enable_registration false
  chk services.matrix-synapse.package.version <same as the laptop config's>
  chk services.postgresql.package.version <same as the laptop config's>
  has virtualisation.qemu.networkingOptions 'restrict=on'
  has virtualisation.qemu.networkingOptions 'hostfwd=tcp:127.0.0.1:2222-:22'
  ```
- [ ] **Step 2: Write `tests/matrix-move.sh`** (stubbed `systemctl`, `runuser`, `pg_dump`, `pg_restore`, `dropdb`, `createdb`, `rsync` on PATH that log their argv):
  - `snapshot_stops_and_dumps`: `systemctl stop matrix-synapse` comes before `pg_dump -Fc matrix-synapse`; `snapshot.dump`, `signing.key` and `media.list` exist; no `systemctl start`.
  - `apply_requires_snapshot`: without `snapshot.dump` it exits non-zero before `dropdb`.
  - `move_stops_on_restore_error`: a `pg_restore` stub failing with exit 1 → non-zero exit, the message names `matrix-move rollback`, and no `systemctl start matrix-synapse`.
  - `apply_never_deletes_media`: the `rsync` argv has `--ignore-existing` and no `--delete*`.
  - `rollback_restores_snapshot`: `pg_restore` reads `snapshot.dump`, then Synapse starts.
  - `shows_eta`: `pv` runs with `-s <size>` in front of every `pg_restore` and after `pg_dump`, and `rsync` has `--info=progress2`.
- [ ] **Step 3: Run** `scripts/nix.sh sh tests/matrix-options.sh` and `bash tests/matrix-move.sh pkgs/matrix-move.sh`. Expected: the new checks FAIL.
- [ ] **Step 4: Implement** the files above and add `nixosConfigurations.matrix-build` (`hosts/matrix-build`), `checks.matrix-move` (shellcheck + `tests/matrix-move.sh`, like `db-dump`) and `checks.matrix-build-vm` to `flake.nix`. Run both again. Expected: PASS, and `scripts/nix.sh nix build -L .#checks.x86_64-linux.matrix` still passes.
- [ ] **Step 5: Write `tests/matrix-build.nix`** with two nodes: `laptop` (as in `tests/matrix.nix`, without `vps`, `lan` or WireGuard, plus `matrix-move` and `mas-admin`) and `build` (`modules/matrix-build.nix`, with `/work` a plain directory and the stand-in server `matrix.home.test`, and a test registration and runtime file written by the test). The nodes share a VLAN, and the test script copies files between them with `copy_from_machine`/`copy_to_machine`-style helpers through the driver. Subtests:
  - `snapshot_from_laptop`: `@indegrowl` sends one message in a room on `laptop` (login through MAS). `matrix-move snapshot` → Synapse is inactive and the files exist.
  - `build_from_snapshot`: on `build`, restore `snapshot.dump`, place `signing.key`, start Synapse. With the as_token: `POST /createRoom?user_id=@indegrowl:…`, join as `@lunastixx`, `PUT /send/m.room.message/<txn>?user_id=@lunastixx:…&ts=1660494986000`, upload one file, send it as `m.image`, set `m.direct` and a muted push rule, then delete the push rule. The same txn sent twice gives the same `event_id`. `pg_dump -Fc` → `build.dump` with the media store copied out.
  - `moved_db_works_with_mas`: `matrix-move apply` on `laptop` with the build's files. `@indegrowl` and `@lunastixx` log in **through MAS** with their passwords. The built room is in both accounts' joined rooms and `m.direct`; its message has sender `@lunastixx:matrix.home.test` and `origin_server_ts` `1660494986000`; the image downloads. A new message from `@indegrowl` is read by `@lunastixx`. The message from `snapshot_from_laptop` is still there, and the room has no `m.room.encryption`.
  - `rollback_restores_snapshot`: `matrix-move rollback` → the built room is gone from `@indegrowl`'s joined rooms, and the snapshot room and message are back.
- [ ] **Step 6: Run** `scripts/nix.sh nix build -L .#checks.x86_64-linux.matrix-build-vm`. Expected: pass.
- [ ] **Step 7: Commit:** `feat: build VM for the Matrix import, and matrix-move (snapshot, apply, rollback)`

---

### Task 2: Message model, merge and state database

**Files:**
- Create: `pkgs/matrix-import/model.py`, `pkgs/matrix-import/state.py`, `tests/matrix-import/test_model.py`, `tests/matrix-import/test_state.py`
- Modify: `flake.nix` (add `checks.matrix-import-unit`: `runCommand` with `python3`, copy `pkgs/matrix-import` and `tests/matrix-import`, then `python3 -m unittest discover -s tests/matrix-import -v`)

**Interfaces:**
- Produces (`model.py`):
  ```python
  @dataclass(frozen=True)
  class Media:
      kind: str            # "image" | "video" | "audio" | "voice" | "file" | "sticker"
      path: Path | None    # None = not available
      mimetype: str | None
      name: str | None     # original file name, never logged
      size: int | None
      width: int | None
      height: int | None
      duration_ms: int | None
      missing: str | None  # None | "deleted" | "view_once"

  @dataclass(frozen=True)
  class Reaction:
      sender: str          # "owner" | "bhavana"
      key: str
      ts: int              # ms

  @dataclass(frozen=True)
  class Message:
      source: str          # "whatsapp" | "telegram"
      source_id: str
      seq: int
      sender: str          # "owner" | "bhavana"
      ts: int              # ms since epoch, UTC
      kind: str            # "text" | "media" | "call" | "location" | "contact" | "poll"
      text: str = ""       # plain text, or the caption for media
      html: str | None = None
      media: Media | None = None
      reply_to: str | None = None
      reactions: tuple[Reaction, ...] = ()
      edited_ts: int | None = None
      forwarded_from: str | None = None   # a name, "" if unknown, None if not forwarded
      call: dict | None = None            # {"video": bool, "duration_s": int, "missed": bool}

  SOURCE_RANK = {"whatsapp": 0, "telegram": 1}
  def sort_key(m: Message) -> tuple[int, int, int]
  def merge(*streams: Iterable[Message]) -> Iterator[Message]   # heapq.merge(key=sort_key); inputs already sorted
  ```
- Produces (`state.py`):
  ```python
  class State:
      def __init__(self, path: Path)
      def add_room(self, room_id: str) -> None
      def room(self) -> str | None                     # the room being built, if any
      def mark_finished(self, room_id: str) -> None
      def finished(self, room_id: str) -> bool
      def event(self, room_id: str, source_id: str, part: str) -> str | None
      def record(self, room_id: str, source_id: str, part: str, event_id: str) -> None   # commits at once
      def count(self, room_id: str, source: str, part: str = "msg") -> int
      def upload(self, sha256: str) -> str | None
      def record_upload(self, sha256: str, mxc: str, size: int) -> None
  ```

- [ ] **Step 1: Write the failing tests:**
  - `merge_order_is_stable`: WhatsApp and Telegram messages, both at `ts=1000`, plus a Telegram message at `ts=999` and one at `1000` with a lower `seq` → `[tg@999, wa@1000, tg(seq low)@1000, tg(seq high)@1000]`, and the same order on a second merge.
  - `merge_interleaves_by_time`: two sorted streams interleave strictly by `ts`.
  - `state_survives_reopen`: `record()` then a new `State(path)` returns the same `event()`. `count(room, "telegram")` counts only `part="msg"` rows whose ID starts with `telegram:`.
  - `upload_dedup`: `record_upload("abc", "mxc://s/x", 3)`, then `upload("abc") == "mxc://s/x"`, and `upload("zzz") is None`.
- [ ] **Step 2: Run** `scripts/nix.sh nix build -L .#checks.x86_64-linux.matrix-import-unit`. Expected: FAIL.
- [ ] **Step 3: Implement** `model.py` and `state.py` (SQLite, WAL, `synchronous=FULL`, commit per `record`).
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
  def message_event(m: Message, mxc: str | None, reply_event: str | None) -> tuple[str, dict]   # (event type, content)
  def edit_content(m: Message, original_event: str) -> dict
  def reaction_content(target_event: str, r: Reaction, index: int, m: Message) -> dict
  def tag(m: Message, part: str) -> dict
  ```

Mapping (the spec's table):
- `text` → `m.text`, with `format: org.matrix.custom.html` + `formatted_body` only when `html` is set.
- `image` → `m.image`; `video` → `m.video`; `audio` → `m.audio`; `file` → `m.file`, body = the original name.
- `voice` → `m.audio` with `"org.matrix.msc3245.voice": {}` and `"org.matrix.msc1767.audio": {"duration": ms}`.
- `sticker` → event type `m.sticker` (`body` = the emoji, or `"Sticker"`).
- `info` carries `mimetype`, `size`, `w`/`h`, `duration`. With a caption: `body` = the caption, and `filename` = the file name.
- Missing media (`missing` set) → `m.notice` with the exact text from Global Constraints, chosen by `missing` and `kind` (`view_once` + image/video; `deleted` + image/video/voice/file), with the caption on the next line.
- Call → `m.notice` with the call text.
- Forward → the first line of `body` and `<em>…</em>` in `formatted_body`.
- Reply → `"m.relates_to": {"m.in_reply_to": {"event_id": …}}` with no fallback quote.
- Edit → `{"msgtype": …, "body": "* " + body, "m.new_content": {…the message content without relations…}, "m.relates_to": {"rel_type": "m.replace", "event_id": original}}`.
- Every content gets `tag(m, part)`.

- [ ] **Step 1: Write the failing tests:**
  - `html_is_escaped`: `a < b & "c"` with a bold entity → `&lt;`, `&amp;`, no raw `<` from the text.
  - `telegram_entities`: bold → `<strong>`, italic → `<em>`, underline → `<u>`, strikethrough → `<del>`, code → `<code>`, pre → `<pre><code>`, text_link/link → `<a href>`, spoiler → `<span data-mx-spoiler>`, blockquote → `<blockquote>`; plain-only entities → `None`.
  - `whatsapp_markup`: `*bold*` → `<strong>`, `_it_` → `<em>`, `~s~` → `<del>`, ```` ```m``` ```` → `<code>`. **`whatsapp_unbalanced_markup_is_literal`:** `5 * 3 = 15`, `snake_case_name` and `*not closed` give `None`.
  - `voice_content`: `msgtype` `m.audio`, the voice marker, and the duration.
  - `placeholder_texts`: each `(missing, kind)` gives its exact text; with a caption, the caption is on the next line.
  - `call_texts`: missed → `"📞 Missed call"`; 59 s → `"📞 Call, <1 min"`; 61 s → `"📞 Call, 2 min"`; video 180 s → `"📹 Video call, 3 min"`.
  - `forward_and_reply`: the `"Forwarded from Asha"` line comes first (`"Forwarded"` when the name is empty), and the reply relation carries the given event ID.
  - `edit_is_native`: `m.new_content` equals the message content without the tag and relations; `rel_type` is `m.replace`.
  - `tag_present`: every builder's output carries the tag with the right `part`.
- [ ] **Step 2: Run** the unit check. Expected: FAIL.
- [ ] **Step 3: Implement** `content.py`. Run `html.escape` before wrapping tags. WhatsApp markers count only at word boundaries with a matching close on the same line.
- [ ] **Step 4: Run** the unit check. Expected: PASS.
- [ ] **Step 5: Commit:** `feat: matrix-import builds event contents`

---

### Task 4: Telegram reader

**Files:**
- Create: `pkgs/matrix-import/telegram.py`, `tests/matrix-import/fixtures.py` (Telegram part), `tests/matrix-import/test_telegram.py`

**Interfaces:**
- Consumes: Task 2 types, `telegram_entities_to_html` (Task 3).
- Produces:
  ```python
  def read_telegram(export: Path, people: dict[str, str]) -> Iterator[Message]   # people: from_id -> "owner"|"bhavana"
  def telegram_stats(export: Path) -> dict        # counts per kind, view-once, skipped service actions, media bytes
  class UnknownSender(Exception)                  # carries the source ID only
  ```
  `fixtures.py`: `make_telegram_export(dir: Path) -> dict` writes a synthetic `result.json` plus tiny media files and returns `people`. Every text, caption, name and file name in fixtures starts with `SECRET-`.

Export facts (keys seen in the real export): `id`, `type` (`message`|`service`), `date_unixtime` (string, s), `from_id`, `text` (str or a list), `text_entities` (`[{type, text, href?}]`), `reply_to_message_id`, `edited_unixtime`, `forwarded_from`, `reactions` (`[{type, count, emoji, recent: [{from_id, date}]}]`), `photo` / `file` (a relative path, or `"(File …"` when not exported), `self_destruct_period_seconds`, `media_type` (`sticker`, `video_file`, `voice_message`, `animation`, `audio_file`, `video_message`), `mime_type`, `file_name`, `width`, `height`, `duration_seconds`, `sticker_emoji`, `thumbnail`, `location_information`, `contact_information`, `poll`. Service `action`s: `phone_call` (`actor_id`, `duration_seconds`, `discard_reason`), and `pin_message`, `edit_chat_theme`, `set_chat_wallpaper`, `set_same_chat_wallpaper`, `joined_telegram`, `take_screenshot` (all skipped). Sticker mimetypes: `image/webp`, `application/x-tgsticker`, `video/webm`.

- [ ] **Step 1: Write the failing tests** (on the fixture):
  - `ids_times_senders`: `source_id == f"telegram:{id}"`, `seq == id`, `ts == int(date_unixtime) * 1000`, sender mapped; an unknown `from_id` → `UnknownSender("telegram:<id>")`.
  - `text_entities_rendered`: `text` = the plain concatenation and `html == telegram_entities_to_html(entities)`; a plain message has `html is None`.
  - `media_kinds`: photo → `image`; `video_file`/`animation`/`video_message` → `video`; `voice_message` → `voice` (`duration_ms`); `audio_file` → `audio`; `file` → `file`; webp and webm stickers → `sticker`; `.tgs` with a `thumbnail` → `sticker` from the thumbnail; `.tgs` without one → `kind="text"`, `text = sticker_emoji`.
  - `view_once`: a `photo` with `self_destruct_period_seconds` and `"(File …"` → `Media(kind="image", path=None, missing="view_once")` with the caption kept; the same for a `file` with that key → `kind="video"`.
  - `reply_edit_forward_reaction`: `reply_to == "telegram:<n>"`, `edited_ts == edited_unixtime*1000`, `forwarded_from` = the name, and each `recent` entry → `Reaction(sender, emoji, date*1000)`.
  - `calls_and_skips`: `phone_call` → `kind="call"`, sender = `actor_id` mapped, `call={"video": False, "duration_s": n, "missed": discard_reason == "missed"}`; other service actions are skipped, and `telegram_stats` counts them by name.
  - `sorted_output`: the output is sorted by `sort_key`.
- [ ] **Step 2: Run** the unit check. Expected: FAIL.
- [ ] **Step 3: Implement** `telegram.py`. A path that is set but missing on disk → `missing="deleted"`.
- [ ] **Step 4: Run** the unit check. Expected: PASS.
- [ ] **Step 5: Commit:** `feat: matrix-import reads the Telegram Desktop export`

---

### Task 5: WhatsApp reader

**Files:**
- Create: `pkgs/matrix-import/whatsapp.py`, `tests/matrix-import/fixtures.py` (WhatsApp part), `tests/matrix-import/test_whatsapp.py`

**Interfaces:**
- Consumes: Task 2 types, `whatsapp_markup_to_html` (Task 3).
- Produces:
  ```python
  def read_whatsapp(db: Path, media_root: Path, chats: list[str]) -> Iterator[Message]
  # chats: jid.raw_string of each chat; chat n (1-based, config order) -> source ids "whatsapp:<n>:<key_id>";
  # from_me = 1 -> "owner", else "bhavana"; db opened read-only (file:…?mode=ro URI)
  def whatsapp_stats(db: Path, media_root: Path, chats: list[str]) -> dict
  ```
  `fixtures.py`: `make_msgstore(path: Path, media_root: Path) -> list[str]` creates a database holding only these tables, with the real column lists (schema only, from WhatsApp's Android schema as read by `references/KnugiHK_WhatsApp-Chat-Exporter`): `message`, `message_media`, `message_quoted`, `message_add_on`, `message_add_on_reaction`, `message_edit_info`, `message_forwarded`, `message_location`, `message_vcard`, `message_poll`, `message_poll_option`, `message_call_log`, `call_log`, `message_revoked`, `jid`, `chat`. It returns the two chat JIDs.

Schema facts:
- `message(_id, chat_row_id, from_me, key_id, timestamp ms, message_type, text_data, sort_id)`
- `chat(_id, jid_row_id)` → `jid(_id, raw_string)`
- `message_media(message_row_id, file_path relative to the WhatsApp folder, e.g. "Media/WhatsApp Images/…", mime_type, file_size, width, height, media_duration s, media_name, media_caption)`
- `message_quoted(message_row_id = the reply, parent_message_chat_row_id, key_id = the target's key_id)`
- `message_add_on(parent_message_row_id, from_me, timestamp)` + `message_add_on_reaction(message_add_on_row_id, reaction)`
- `message_edit_info(message_row_id, edited_timestamp)`
- `message_forwarded(message_row_id)`
- `message_call_log(message_row_id, call_log_row_id)` → `call_log(from_me, video_call, duration, call_result)`

Types: 0 text; 1 image; 2 audio (voice when under `WhatsApp Voice Notes` or opus); 3 video; 13 GIF (video); 20 sticker; 9 document; 5 location; 4 contact; 42/43 view-once image/video (`missing="view_once"`); 90 call; 15 revoked (skip); 7 system (skip). Any other type: text if `text_data` is set, otherwise skipped and counted by type.

- [ ] **Step 1: Write the failing tests** on the fixture:
  - `two_chats_ids_and_senders`: both chats are read; `source_id`, `seq == sort_id`, `ts == timestamp`, the `from_me` mapping; the output is sorted across both chats.
  - `media_and_missing`: an existing image → `Media(kind="image", path=media_root/file_path, width, height)`; a `NULL` path or a missing file → `missing="deleted"` with the caption kept; types 42/43 → `missing="view_once"`.
  - `voice_vs_audio`: an opus file in Voice Notes → `voice` with `duration_ms = media_duration*1000`; an mp3 → `audio`.
  - `reply_reaction_edit_forward`: `reply_to` resolves through `message_quoted.key_id` and `parent_message_chat_row_id` to `whatsapp:<n>:<key_id>`; a reaction has its own sender and time; an empty reaction is skipped; `edited_ts` is set; forwarded → `forwarded_from == ""`.
  - `calls_location_contact`: a call → `kind="call"` with `video`, `duration_s`, and `missed` (from `call_result` as `WhatsApp-Chat-Exporter` reads it; `duration == 0` if that's unclear); a location → `kind="location"`; a contact → `kind="contact"`.
  - `skips_revoked_and_system`: types 15 and 7 are not yielded, and they're counted in `whatsapp_stats`.
  - `db_is_read_only`: the fixture file's hash is unchanged after reading.
- [ ] **Step 2: Run** the unit check. Expected: FAIL.
- [ ] **Step 3: Implement** `whatsapp.py`.
- [ ] **Step 4: Run** the unit check. Expected: PASS.
- [ ] **Step 5: Commit:** `feat: matrix-import reads the WhatsApp database`

---

### Task 6: Client, importer and CLI (measure, import, check)

**Files:**
- Create: `pkgs/matrix-import/client.py`, `pkgs/matrix-import/importer.py`, `tests/matrix-import/fake_synapse.py`, `tests/matrix-import/test_importer.py`
- Modify: `pkgs/matrix-import/__main__.py` (replace the stub)

**Interfaces:**
- Consumes: Tasks 2–5.
- Produces:
  ```python
  class Client:
      def __init__(self, base_url: str, as_token: str, *, retries: int = 8, sleep=time.sleep, max_upload: int = 512 * 2**20)
      server_name: str                               # from GET /_matrix/client/v3/account/whoami with the as_token alone
      def user(self, who: str) -> str               # "owner" -> "@indegrowl:<server>", "bhavana" -> "@lunastixx:<server>"
      def create_room(self) -> str                  # the room rules in Global Constraints; bhavana joins
      def send(self, room: str, who: str, etype: str, content: dict, ts: int, txn: str) -> str
      def upload(self, who: str, path: Path, mimetype: str | None, filename: str | None) -> str
      def set_direct(self, room: str) -> None
      def mute(self, room: str) -> None
      def unmute(self, room: str) -> None
      def mark_read(self, room: str, event: str) -> None
      def messages(self, room: str, who: str, from_token: str | None) -> dict
  class ServerError(Exception), UploadTooLarge(Exception)   # carry a source ID, never content

  def start(client: Client, state: State) -> str          # existing unfinished room from state, or create + set_direct + mute + record
  def run(client: Client, state: State, room: str, messages: Iterable[Message], *, total: int,
          stop_after: int | None = None, progress=print) -> str | None
  def finish(client: Client, state: State, room: str, last_event: str) -> None   # unmute, mark_read, mark_finished
  def check(client: Client, state: State, room: str, expected: dict[str, int]) -> dict
  ```
  CLI: `python3 -m`-style directory run (`matrix-import <cmd>` in the VM). It reads `/work/config.json`: `{"homeserver": "http://127.0.0.1:8008", "as_token_file": "/work/as_token", "state": "/work/state.sqlite", "telegram": {"export": "/src/telegram", "people": {…}}, "whatsapp": {"db": "/src/whatsapp/decrypted/msgstore.db", "media_root": "/src/whatsapp/2026-12-04/WhatsApp", "chats": ["…", "…"]}, "limit": null}`.
  - `measure`: both stats, total media bytes, free space on `/work`.
  - `import [--limit N] [--stop-after N]`: `start`, then `run` over `merge(read_whatsapp(…), read_telegram(…))` (with `--limit`, the first N of each source), then `finish`. Rerunning resumes.
  - `check`: prints the `check` result; exits 1 on any mismatch or duplicate.

`run()`, per message:
- skip any part already in `state`;
- upload media through `state.upload()` (the hash is recorded with its mxc before the send);
- send the message (`ts=m.ts`), then the edit (`ts=m.edited_ts`), then each reaction (`ts=max(r.ts, m.ts)`), recording each part as soon as it returns;
- a `reply_to` not recorded for this room → no relation;
- progress every 1,000 messages: `"<n>/<total> <YYYY-MM> <rate>/s ETA <h>h<mm>m"`, the rate over the last 1,000 messages (a test with a fake clock pins the ETA).

- [ ] **Step 1: Write the failing tests** against `fake_synapse.FakeSynapse`, a `ThreadingHTTPServer` in a thread like `tests/arr-setup-test.py`. It handles whoami, createRoom, join, send (txn dedup per user), upload, account data, push rules, read_markers and messages, and records every request. It can fail the next N requests with 502, refuse connections, answer 429 with `retry_after_ms`, or drop the response of the Nth send after storing it.
  - `import_end_to_end`: the fixtures → `start`/`run`/`finish` → one event per message, in merged order; each `ts` and `user_id` is right; reply, edit and reaction point to the right events; each distinct file is uploaded once.
  - `room_rules`: createRoom has `preset: trusted_private_chat`, `is_direct: true`, and no `m.room.encryption`; bhavana joins; both `m.direct`s list the room.
  - `muted_then_unmuted`: the push rule PUT for both users comes before the first send, the DELETE after the last; `read_markers` for both point to the last event.
  - `resume_after_unrecorded_send`: the fake stores send #10 and drops its response; a rerun re-sends #10 with the same txn and gets the same event ID; the room has exactly one copy.
  - `stop_after_then_resume`: `stop_after=7`, then a second run → no duplicate source IDs, total = the input.
  - `reply_to_unknown_target_is_plain`.
  - `retries_then_stops_on_server_errors`: 3 × 502 then OK → posted, waiting 1, 2, 4 s (`sleep` patched); a permanent 502 → `ServerError` naming the last recorded source ID, with nothing skipped.
  - `honours_429_retry_after`: `retry_after_ms: 1500` → sleeps 1.5 s, then succeeds.
  - `upload_too_large`: `max_upload=10` → `UploadTooLarge("<source id>")`, and nothing after it is sent.
  - `check_counts`: returns `{"telegram": {"source": n, "state": n, "room": n}, "whatsapp": {…}, "duplicates": [], "placeholders": {"view_once": n, "deleted": n}}`; a planted duplicate tag appears in `duplicates`, and the CLI exits 1.
  - `output_never_contains_text`: run the CLI (`subprocess`) with `measure`, `import` and `check` on the fixtures against the fake; stdout and stderr have no `SECRET-` anywhere.
- [ ] **Step 2: Run** the unit check. Expected: FAIL.
- [ ] **Step 3: Implement.** Retries: connection errors, 502/503/504 and timeouts back off 1, 2, 4 … 60 s, up to `retries` times; 429 waits `retry_after_ms`; any other 4xx stops at once.
- [ ] **Step 4: Run** the unit check. Expected: PASS.
- [ ] **Step 5: Commit:** `feat: matrix-import posts, resumes and checks`

---

### Task 7: Desktop runner for the build VM

**Files:**
- Create: `scripts/matrix-build.sh`

**Interfaces:**
- Consumes: `nixosConfigurations.matrix-build` (Task 1), `matrix-import` (Task 6).
- Produces: `scripts/matrix-build.sh <cmd>`. It runs as the desktop user and wraps `podman run` like `scripts/nix.sh`, adding the mounts `~/private/matrix-build` → `/work`, `~/ChatExport_2026-12-04` → `/src/telegram:ro` and `~/private/whatsapp` → `/src/whatsapp:ro`, which the VM then shares in:
  - `prepare`: creates `~/private/matrix-build` (0700); generates the as/hs tokens (`openssl rand -hex 32`), `registration.yaml` and `synapse-runtime.yaml` from `MATRIX_SERVER_NAME` (read from the environment, never written to the repo); writes the SSH key pair for the VM; refuses to overwrite an existing `state.sqlite`.
  - `start`: builds `.#nixosConfigurations.matrix-build.config.system.build.vm` and starts it headless in the background (QEMU stdout to `/work/vm.log`); waits for SSH on `127.0.0.1:2222`.
  - `ssh [cmd…]`: runs a command in the VM as root.
  - `stop`: shuts the VM down cleanly.
  - In the VM, a oneshot `matrix-build-db.service` restores `/work/snapshot.dump` into an empty `matrix-synapse` database before Synapse starts (the first boot only; a marker file in Postgres's directory) and copies `/work/media_store_seed/` into `/work/media_store` once. `scripts/matrix-build.sh dump` runs `pg_dump -Fc matrix-synapse > /work/build.dump` in the VM after stopping Synapse.

- [ ] **Step 1: Write `tests/matrix-build-script.sh`** (stubbed `podman`): `prepare` without `MATRIX_SERVER_NAME` fails; `prepare` twice keeps the first tokens and refuses to touch an existing `state.sqlite`; the generated files are mode 0600; the `podman run` argv has the three mounts with `:ro` on both sources.
- [ ] **Step 2: Run** it. Expected: FAIL.
- [ ] **Step 3: Implement** `scripts/matrix-build.sh` and `matrix-build-db.service` in `modules/matrix-build.nix`; add shellcheck and the test to the `matrix-move` check (or one of its own).
- [ ] **Step 4: Run** the tests and `bash scripts/check-public.sh`. Expected: PASS, no leaks.
- [ ] **Step 5: Commit:** `feat: desktop runner for the Matrix build VM`

---

### Task 8: VM test, end to end with the importer

**Files:**
- Modify: `tests/matrix-build.nix`

- [ ] **Step 1: Add the subtests** (the fixtures from `tests/matrix-import/fixtures.py`, written into `build`'s `/src` by a small runner the test calls; `/work/config.json` pointing at them):
  - `build_imports_fixtures`: snapshot from `laptop` → on `build`, `matrix-import import --stop-after 5`; both accounts have the muted push rule mid-run.
  - `build_resumes_without_duplicates`: `matrix-import import` finishes; `matrix-import check` exits 0, and the counts equal the fixture's.
  - `moved_import_on_laptop`: `pg_dump` + media → `matrix-move apply` on `laptop`. Logged in through MAS as each account: every fixture message has the right sender and `origin_server_ts`; a reply's `m.in_reply_to` resolves; a reaction and an `m.replace` exist; an image downloads with the fixture bytes; there's a view-once notice and a call notice; the room has no `m.room.encryption`; both accounts list it in `m.direct`; no push rule is left; `m.fully_read` is the last event.
  - `nothing_private_anywhere`: no `SECRET-` in `journalctl` on either node or in any command output captured above.
- [ ] **Step 2: Run** `scripts/nix.sh nix build -L .#checks.x86_64-linux.matrix-build-vm`. Expected: pass. Fix bugs in their own files, each with its own commit.
- [ ] **Step 3: Run everything:** `scripts/nix.sh nix flake check -L`, `scripts/nix.sh sh tests/matrix-options.sh`, `bash scripts/check-public.sh`. Expected: all pass, no leaks.
- [ ] **Step 4: Commit:** `test: Matrix import end to end (build, resume, move, rollback)`

---

### Task 9: Runbook, deploy, dry run, the real build and the move (with the owner)

**Guided live, one step at a time (owner):** Claude gives one step in chat, with exactly what to do and what the owner should see, waits for the result, and only then gives the next. Anything Claude can run (deploys, copies over the LAN, the VM, `measure`, `import`, `check`, `matrix-move` through `ssh indehome-remote` with sudo where the owner allows), Claude runs and reports. `docs/matrix-import.md` is the reference, not the instructions.

**Files:**
- Create: `docs/matrix-import.md` (the build machine, the work folder, each command, the move, the rollback, recovering from a stopped build)

- [ ] **Step 1: Write `docs/matrix-import.md`** and commit it: `docs: Matrix import runbook`.
- [ ] **Step 2: Deploy** (push to `main`; comin applies it). On the laptop, `mas-admin --help` and `matrix-move --help` work, and Synapse is unchanged (`checks.matrix` passed in Task 1; the live login still works).
- [ ] **Step 3: Check the versions match:** the laptop's running Synapse store path equals `nix eval .#nixosConfigurations.matrix-build.config.services.matrix-synapse.package.outPath`, and the same for Postgres. If not, stop: the laptop is behind `main`.
- [ ] **Step 4: Delete the phase 1 test rooms on the laptop** (`throwaway`, `call test`, and any others; the owner reads their IDs from Element X): `mas-admin manage issue-compatibility-token indegrowl --yes-i-want-to-grant-synapse-admin-privileges`, then `DELETE /_synapse/admin/v2/rooms/<id>` `{"purge": true}` on `127.0.0.1:8008` for each, polling `delete_status/<delete_id>`, then `POST /logout` with that token. The owner confirms they're gone on Element X.
- [ ] **Step 5: Prepare the desktop:** `MATRIX_SERVER_NAME=… scripts/matrix-build.sh prepare`. The owner gives the Telegram `from_id`s and the two WhatsApp chat JIDs, and Claude writes `/work/config.json` (0600). Start the VM and run `matrix-import measure`. Expected: about 187,103 Telegram messages with 2,006 view-once, and 26,056 + 18,803 WhatsApp messages.
- [ ] **Step 6: Small dry run.** Snapshot (`matrix-move snapshot` on the laptop; copy `snapshot.dump`, `snapshot.id`, `signing.key` and the media store to `~/private/matrix-build/` as `snapshot.dump`, `snapshot.id`, `signing.key`, `media_store_seed/`) → start the VM → `matrix-import import` with `"limit": 300` in config.json → `check` → `dump` → copy `build.dump`, `build.snapshot-id` and `media_store/` to the laptop's `/var/tmp/matrix-build/` (outside the backed-up paths) → `matrix-move apply /var/tmp/matrix-build`. The owner checks on Android Element X as `@indegrowl` and in Element Web as `@lunastixx`: formatting, a photo, a video, a voice note (plays), a sticker, a reply, a reaction, "(edited)", a call notice, a view-once notice, a "Forwarded from" line, the WhatsApp/Telegram mix in time order, and that the phone didn't buzz. Then `matrix-move rollback` (it retires that snapshot), and clear Element Web's cache. Fix and repeat (`prepare` with a fresh work folder each time) until it's right.
- [ ] **Step 7: The real build.** Fresh work folder, snapshot, `matrix-import import` (time it), `check` (counts match, no duplicates), `dump`, copy (as in Step 6), `matrix-move apply /var/tmp/matrix-build`.
- [ ] **Step 8: Check on the laptop with the owner** from both accounts: the oldest WhatsApp message (2022), the first Telegram message (Dec 2023), a photo, a voice note, a reply, an edit, a call, the newest message; a new message and a push notification on the owner's phone. If anything is wrong: `matrix-move rollback`. When it's all right: `matrix-move done` (retires the snapshot; no rollback after it) and delete `/var/tmp/matrix-build`. After the first nightly backup, check that the Drive backup holds the new Synapse dump.
- [ ] **Step 9: Record** in the spec's phase 2 section what was built and measured (build time, events/s, media size, the move's downtime), and update the status line. Delete `~/private/matrix-build/` once the owner agrees (it holds a copy of the signing key and the chat). Commit: `docs: Matrix phase 2 built`.
