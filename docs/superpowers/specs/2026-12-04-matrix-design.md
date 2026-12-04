# indehome Matrix: roadmap, phase 1 and phase 2

Date: 2026-12-04 · Status: phase 1 built and live (2026-12-04); phase 2 designed (2026-12-04)

Part of phase 3 ("Services") of [the indehome design](2026-12-03-indehome-design.md). Built after media step 2 ([media stack roadmap](2026-12-04-media-stack-design.md)); it takes over the VPS work planned for media step 7.

Items marked **(owner)** were decided by the owner. Items marked **(proposal)** or **(Claude's call)** are Claude's suggestions, open to correction.

## Intent

The owner and Bhavana leave Telegram for a self-hosted Matrix server on indehome: their own server, their own history, a chat that feels good to use. **(owner)**

The goal, in the owner's words: **host Matrix, create two accounts, create a chat room, bring in the Telegram chat from a Telegram export, test everything from both accounts.** Split in two **(owner)**:

- **Phase 1:** everything before the chat comes in, tested with empty rooms.
- **Phase 2:** bringing the Telegram chat in (the bigger project).

**The owner tests from both accounts first, then hands Bhavana's account to her. (owner)** Bhavana is not involved until the handover: nothing before it may reach her or change what she sees on Telegram. Until then both keep using Telegram as today.

**Why Matrix (owner, after discussion):** good iPhone notifications for Bhavana (Element X), a real bot API for pa later, bridges to WhatsApp/Discord/Zulip later, terminal clients, simple HTTP for future ESP32 devices.

### Goals
- Phase 1: a working Matrix server reachable from anywhere, two accounts, a shared room, every feature checked from both accounts.
- Phase 2: the **full WhatsApp and Telegram history** of the owner's chat with Bhavana in their Matrix room, every message under its real sender (`@indegrowl` or `@lunastixx`) at its original time, with photos, voice notes, replies, reactions and calls.
- Everything declared in the repo, backed up, rebuildable on another laptop.

### Non-goals
- A Telegram bridge. **Dropped (owner, 2026-12-04):** the owner keeps using Telegram until the handover; the export captures everything up to then.
- page and bee on Matrix (later stages, in `../pa`), calls, other bridges, federation, the home inbox.
- End-to-end encryption. **Rooms are unencrypted; plaintext on the server is fine (owner).** Backups are restic-encrypted before they leave the laptop.

### Anti-goals (a failure even if it works)
- Bhavana notices anything before the handover.
- A message from the Telegram chat is lost, duplicated, out of order or attributed to the wrong person.
- Anyone can sign up, or any admin page is reachable from the internet.
- The Matrix server name (`matrix.<domain>`) appears in the public repo.

## Decided

- **Domain: the owner's existing domain (written here as `<domain>`), permanently. (owner)** Matrix IDs contain the server name under it (`matrix.<domain>`, below) and can't be renamed. Registration runs to September 2027; at renewal the owner decides between about Rs 1499/year and a cheaper registrar. The domain stays either way.
- **Server name is the Matrix host itself, `matrix.<domain>`; the bare domain carries nothing for Matrix. (owner, 2026-12-04, Task 6 step 1)** IDs are `@indegrowl:matrix.<domain>` and `@lunastixx:matrix.<domain>`. The bare domain stays free for other things.
- **The server name stays in `secrets.yml` (as `matrix_domain`), never written in the public repo, this document included. (owner)** It is templated into Synapse, MAS, the `.well-known` file and the Caddyfile at runtime; the VM test uses the stand-in `matrix.home.test`. `scripts/check-public.sh` checks it like every other secret, in tracked files and the whole history, with no exception: the server name was never on a pushed branch (the bare domain in the media stack spec is a different string). The local pre-squash backup branch that held it is deleted before the secrets are set (Task 6 step 1), and `check-public`, which walks all local refs, proves no local ref contains it.
- **Accounts (owner):** `@indegrowl:matrix.<domain>` (the owner) and `@lunastixx:matrix.<domain>` (Bhavana). Both permanent.
- **Server: Synapse with Postgres, native NixOS services. (owner)** Postgres will be shared with Immich and Outline later.
- **Logins: Matrix Authentication Service (MAS). (Claude's call)** Element X expects it; password login works through it. NixOS 26.11 has `services.matrix-authentication-service`. **(checked 2026-12-04: nixpkgs pin `ddb397f`, Synapse 1.165.0, MAS 1.30.0)**
- **Names:** Synapse at the server name `matrix.<domain>` **(owner)**, MAS at `account.matrix.<domain>`, and `https://matrix.<domain>/.well-known/matrix/client` points clients at Synapse **(Claude's call)**. Nothing on the bare domain.
- **Federation off. (proposal)** No port 8448, no `/.well-known/matrix/server`.
- **No open sign-up. (Claude's call)** Accounts are created by the config.
- **Clients:** Element X on the owner's Android and Bhavana's iPhone **(owner)**; iamb on the desktop as the terminal client **(Claude's call)**.
- **Calls: not now. (owner)**
- **Minecraft is dropped from the indehome plan. (owner, 2026-12-04)**
- **The chat comes from a Telegram Desktop export, through an importer written here. (owner)** No ready-made Telegram-export-to-Matrix importer exists (searched 2026-12-04). References to clone and read, not copy: **rc2matrix** (Rocket.Chat → Synapse through an appservice with original timestamps: the Matrix side), **telegram2mm** (Telegram export → Mattermost: reading the export), Telegram's export schema (core.telegram.org/import-export), and **mautrix-telegram** for how Telegram content maps to Matrix (AGPL: ideas only, no copied code in this repo). **(Claude's call on the references)**
- **Few years of chat: careful over fast; taking time is fine. (owner)**
- **The older WhatsApp chat comes in too, before the Telegram one. (owner, 2026-12-04)** The owner and Bhavana chatted on WhatsApp before Telegram; Bhavana has lost that chat, and the owner wants to surprise her with it. The room's history reads in time order, WhatsApp and Telegram mixed where they overlap, then Matrix (owner, 2026-12-04). The owner's Android still holds it (confirmed by the owner, 2026-12-04). Keep it a surprise: nothing in phases 1–2 tells her.

## Approaches

**Server**
1. **Synapse + Postgres (chosen, owner).** About 300–600 MB with Postgres; the reference server, so Element X, MAS and appservice timestamps work as documented.
2. **continuwuity or Tuwunel.** About 100 MB, no Postgres; younger, and MAS and appservice timestamps are less proven. Not chosen: the RAM saved doesn't matter once Minecraft is gone.
3. **Matrix on the VPS.** Ruled out: the VPS stays untouched apart from the tunnel and Caddy; indehome is where data and backups live.

**Moving the chat**
1. **Import from a Telegram Desktop export into a room where both are real accounts (chosen, owner).** One Bhavana throughout; Telegram's servers are never touched by the import, so the owner's account carries no risk.
2. **mautrix-telegram bridge, then Bhavana joins the bridged room.** Lets the owner leave Telegram before her, but her old messages stay under a stand-in user, the bridge logs into the owner's Telegram account, and NixOS only ships its old Python version. Chosen at first, then **dropped (owner)**.
3. **Bridge now, copy the bridged room into a clean room at handover.** Both costs at once. Not chosen.

## Roadmap

Each phase is designed, planned, built and checked before the next. **(owner's pattern)**

| Phase | What | Done when |
|---|---|---|
| **1. Matrix, empty** | Synapse, MAS, Postgres, Caddy and hardening on the VPS, backups, the two accounts, test rooms | every check below passes from both accounts |
| **2. The chat** | The importer, a build Synapse on the desktop, a small dry run, the real build and one move to the laptop | the room holds the full history and the counts match each source |
| **Handover** | Bhavana gets her account on her iPhone | she uses it daily; push works on her iPhone |
| **page** (`../pa`) | pa gets a Matrix channel (it hardcodes `"telegram"` in about 40 places in `handlers.py`, `kit.py`, `main.py`); page's Telegram history imported with the phase 2 importer **(owner: import it)** | page answers in Matrix |
| **bee** (`../pa`) | With Bhavana's agreement (bee's roadmap planned a Telegram-only "invisible migration"; this replaces it) | |
| **Later** | Calls (LiveKit + Element Call); home inbox (matrix-hookshot); WhatsApp, Discord, Zulip **(owner)**; ESP32 devices | |

pa runs on the VPS and stays there **(owner)**; its stages change only `../pa`.

## Phase 1: Matrix, empty

### On the laptop
- `services.matrix-synapse`, `services.matrix-authentication-service`, `services.postgresql` (one instance, one database per service).
- **Memory caps (proposal):** Synapse 512 MB, Postgres 384 MB, MAS 128 MB.
- **Ports:** Synapse's client port and MAS's port accept connections only from the VPS tunnel address `10.77.0.1`. Admin APIs are not proxied. **(proposal)** At home the owner also goes through the VPS (same names everywhere); split DNS stays deferred.
- **Push:** Element X's notifications go through Element's push gateway, so Synapse needs outbound HTTPS on the normal network (not the Surfshark namespace).

### The VPS (Arch, applied by the owner by hand)
- **Before anything:** check read-only, with the owner, what listens on 80 and 443 today. If something does, stop and bring it back: Caddy must fit around the owner's existing projects, never replace them. **(Claude's call)**
- **Caddy** with Let's Encrypt for `matrix.<domain>` and `account.matrix.<domain>`, proxying through the tunnel to `10.77.0.2`, and serving `/.well-known/matrix/client` on `matrix.<domain>` itself (with the CORS header clients need). No site for the bare domain.
- **Hardening, moved here from media step 7:** firewall allowing only 22, 80, 443, UDP 51820 and Tailscale. **SSH password login stays. (owner)** Safer with a long random password (Bitwarden) and fail2ban on SSH **(proposal)**. Accepted risk: constant guessing attempts on a public address.
- The Caddyfile is kept in the repo as a template (server name filled from `secrets.yml`); the owner applies it following a doc like `docs/vps-wireguard.md`. **(Claude's call, the repo's existing pattern)** Media step 7 later only adds Jellyfin's name.
- **DNS (owner):** `A` records for `matrix.<domain>` and `account.matrix.<domain>` point at the VPS; no record for the bare domain. Accepted: the names reveal the VPS's IP.

### Accounts and rooms
- Both accounts are created through MAS from the config, passwords in `secrets.yml`. **Create-if-missing only: the config never resets a password**, because Bhavana changes hers at the handover. **(Claude's call)**
- **Phase 1 uses test rooms only.** Imported history must come before any new message in a room (Matrix orders a room by when events were added, not by their timestamps), so the real room is created empty by the importer in phase 2. Test rooms are deleted before the handover so Bhavana's account starts clean. **(Claude's call)**
- Rooms are unencrypted; the default for new direct chats is set so they're unencrypted too. **(proposal; the builder checks how Element X behaves)**
  (Seen 2026-12-04: Element X turned encryption on for a new room, with no choice offered. It doesn't matter for the throwaway test rooms. The real room is created unencrypted by the phase 2 importer, so Bhavana and the owner are invited into it rather than starting a chat in Element X.)

### Backups
- The nightly restic backup covers `/var/lib`. Live Postgres files aren't safely copyable, so the backup first dumps each database (Synapse, MAS) and excludes the live Postgres directory. **(proposal, matches the phase 1 note "databases are dumped before the backup runs")**
- Synapse's media and signing key under `/var/lib/matrix-synapse` are covered.
- **A restore is tested once:** dumps into a fresh VM, Synapse starts, the rooms are there.

### Tests (repo pattern)
- An options test like `tests/*-options.sh`.
- A NixOS VM test: Synapse, MAS and Postgres start; a declared user logs in through MAS; a message is sent and read back; sign-up is refused; the ports refuse connections from addresses other than the tunnel's.

### Done when (from both accounts)
1. Element X on the owner's Android logs in as `@indegrowl` over mobile data and gets push notifications.
2. `@lunastixx` logs in on a second client (desktop or a second device), and the two accounts exchange text, photos, a voice note, a video, a file, replies, reactions, edits and deletes in a test room.
3. iamb works from the desktop.
4. Sign-up is closed, the VM test passes, the restore test passes, the public check passes.
5. iPhone push is not testable without her phone; it is checked on handover day.

## Phase 2: the chat

Designed 2026-12-04, after phase 1 was built and both exports were made; revised the same day (desktop build, no rebuild). Items marked **(owner)** were decided by the owner; **(Claude's call)** and **(proposal)** are open to correction.

### Decided for phase 2
- **The exports are final and complete. (owner, 2026-12-04)** Since 2026-12-04 the owner and Bhavana only call until they move to Element X, so neither chat gets new messages. The Telegram Desktop export and the WhatsApp backup made that day are the sources; no fresh export on handover day.
- **Telegram's 2,006 "missing" files are view-once media. (found 2026-12-04)** Every one carries a self-destruct timer in the export (1,674 × 30 s, 239 view-once, 84 × 10 s, 9 × 3 s); Telegram never exports them, and a second export returned exactly the same gaps. They can't be recovered and are not searched for elsewhere (they were sent to disappear). **They appear as "🔒 View-once photo" / "🔒 View-once video", at their time, from their sender, with their caption. (owner)**
- **Done once, for good. (owner, 2026-12-04)** No backfill or rebuild later.
- **Built on the desktop, then moved to the laptop. (owner, 2026-12-04)** The room is built in a Synapse running on the desktop (much faster than the laptop, and with Postgres's flushing off, which is safe there because a crash only means starting the build again), then the Synapse database and media are moved to the laptop once.
- **Mixed strictly by time, no visible source marker. (owner, 2026-12-04)** The three chats overlap (both WhatsApp chats in 2023, the second WhatsApp chat and Telegram through 2024–2026), so their messages interleave.
- **Matrix-native everywhere. (owner, 2026-12-04)** Formatting becomes Matrix HTML (WhatsApp's `*bold*` / `_italic_` / `~strike~` markers and Telegram's entities never show as raw text); replies, reactions, edits, voice messages, stickers and media are Matrix's own. Edits: only the final text exists in either app, so the message is posted with its final text and a real Matrix edit (`m.replace`, same text) at the edit time, so clients show "(edited)". **(owner: "as planned")** Forwarded messages keep a first line "Forwarded from <name>". **(owner)**
- **Calls become text notices. (owner's test, 2026-12-04)** Matrix's classic call events (`m.call.invite` / `answer` / `hangup`) were tried in a test room: Element X shows each as "Unsupported call. Ask if the caller can use the new Element X app.", with no duration or outcome. So each call is an `m.notice` from the caller at its time: "📞 Call, 12 min", "📹 Video call, 3 min", "📞 Missed call". (Element Call's newer call items carry no duration and offer a "Join" button meant for live calls, so they are not used.) The `call test` room is a test room, deleted with the others.

### The sources (measured 2026-12-04, counts only)
| Source | Where (desktop) | Size |
|---|---|---|
| Telegram Desktop export, JSON with media | `~/ChatExport_2026-12-04/` | 187,103 messages (Dec 2023 – Dec 2026), 5.2 GB: 6,527 photos, 1,466 stickers, 302 videos, 272 files, 266 voice notes, 163 GIFs, 23 audio files, 12 round videos, 735 service messages (711 calls); ~29,800 replies, 2,042 edited, 67 with reactions, 27 forwarded. 2,006 view-once media (above). |
| WhatsApp, decrypted `msgstore.db` + the phone's WhatsApp folder | `~/private/whatsapp/` | two chats: 26,056 messages (Aug 2022 – Oct 2023) and 18,803 (Feb 2023 – Nov 2026); database 473 MB, media folder 7 GB (all chats). |

Bhavana used two WhatsApp numbers, so there are two chats. On the phone (measured read-only 2026-12-04), photos, stickers and voice notes are all or nearly all still there; most videos and every GIF of the first chat, about half the videos of the second, and all view-once media are gone. Media no longer on the phone becomes a notice ("📷 Photo not available", "🎥 Video not available", …); view-once media becomes the view-once notice.

About 232,000 messages and ~265,000 events in all (with reactions and edits). The sources stay on the desktop, private, never in the repo; the build reads them in place, read-only.

### References (cloned into `references/`, git-ignored; index in `references/README.md`)
Copy code only where the licence allows (MIT, BSD, Apache); GPL, AGPL and unlicensed code is read for ideas only. **(Claude's call)**
- **Matrix side:** `slack-matrix-migration` (Apache-2.0, the main model: appservice, `?user_id=` + `?ts=`, media, replies, edits); `rc2matrix` (BSD-3) and `RC2Matrix` (GPL-3); the Matrix spec's application-service API ("Timestamp massaging": `ts` is honoured on `PUT /send` and `PUT /state` only) and client-server API (`m.room.message` types, `m.in_reply_to`, `m.annotation`, `m.replace`, VoIP `m.call.*`); Synapse's docs (`admin_api/rooms.md`, appservice config).
- **Telegram side:** `telegram2mm` (GPL-3: reading the export) and `mautrix-telegram` (AGPL: how Telegram content looks in Matrix; on Synapse it, too, posts history one message at a time: bulk history insertion is "only available on Beeper").
- **WhatsApp side:** `WhatsApp-Chat-Exporter` (MIT, the main model for `msgstore.db`), `wa-crypt-tools` (GPL-3, decryption, done once), `mautrix-whatsapp` (AGPL, ideas), `import-whatsapp-to-matrix` (no licence, read only).

### Approaches
**How messages get in**
1. **An appservice posting through the normal client API, as the real accounts, with `ts` (chosen).** Supported by the spec; what slack-matrix-migration, rc2matrix and the mautrix bridges do on Synapse. The room shows messages in the order they were posted, so the importer posts in time order, one at a time.
2. **History-batch sending (MSC2716).** Removed from Synapse; only Beeper's own server has it. Ruled out.
3. **Writing events straight into Synapse's database.** Each event spans a dozen internal tables, signed and hashed; fragile and unsupported. Ruled out (owner agreed).

**Where the room is built**
1. **A build Synapse on the desktop, then one move (chosen, owner).** The desktop is ~3× faster (Python) than the laptop's i5-8265U, and the build Postgres runs without flushing. Cost: the laptop's Matrix is frozen from the snapshot until the move (fine: before the handover only the owner uses it), and a move procedure that must be right.
2. **Import straight into the laptop's live Synapse.** No move, but slower (laptop: CPU ~3.2× slower, disk flush ~2.5× slower than the desktop; a desktop VM benchmark measured 13–15 messages/s with slow virtual-disk flushes) and it loads the live server for the whole run. Not chosen.

### The build machine (desktop)
- **A NixOS VM on the desktop** (run through the repo's Podman Nix container with KVM, like the VM tests), built from the repo's pinned nixpkgs, so **Synapse and Postgres are exactly the laptop's versions** (checked before the build: the laptop's running Synapse store path equals the build's). **(Claude's call)**
- **Synapse as on the laptop** (the same settings from `modules/matrix.nix`: `server_name` = the real server name from `secrets.yml`, rendered at runtime, never in the store; no federation; no registration), except: **MAS integration off** (nobody logs in during the build; the appservice doesn't go through MAS), the importer's **appservice registration** loaded, **federation sender and presence off**, a larger memory cap, and **Postgres with `fsync`, `synchronous_commit` and `full_page_writes` off**.
- **No network out of the VM**: only the forwarded SSH port. The laptop's snapshot carries the owner's Element X pusher; without network Synapse can't push anything to a phone during the build (the room is also muted, below).
- **Shared folders:** the two source folders read-only; a private work folder (`~/private/matrix-build/`, never in the repo) read-write for the state database, the laptop snapshot, the signing key, the runtime config, the media store and the final dump.
- **The appservice exists only in the build machine.** Its registration and tokens are generated for the build and live in the work folder; the laptop never loads it and `secrets.yml` gets no new entries. **(Claude's call)**

### The importer
- **Python (stdlib only), in this repo, run inside the build VM** against its Synapse on `127.0.0.1:8008`. **(Claude's call)**
- **Appservice registration:** `url: null`, `rate_limited: false`, user namespace non-exclusive and limited to `^@(indegrowl|lunastixx):` , no alias or room namespaces.
- **Two readers, one stream.** A Telegram reader (`result.json` + media) and a WhatsApp reader (the two chats in `msgstore.db`, media from the phone's folder) yield messages with a source, a stable source ID (`telegram:<id>`, `whatsapp:<n>:<key_id>`), sender, time in milliseconds and content. The importer merges them by time (ties: WhatsApp before Telegram, then the source's own order) and posts one at a time.
- **Senders:** the owner's side maps to `@indegrowl`, Bhavana's to `@lunastixx`; anything unmappable stops the run.
- **A hidden tag** on every event: `"org.indehome.import": {"source", "id", "part"}`, used by the checks.

### What each message becomes
| Source content | In Matrix |
|---|---|
| Text with formatting | `m.text` with plain `body` and HTML `formatted_body` |
| Photo | `m.image` (size, dimensions, mimetype) |
| Video, GIF, round video | `m.video` |
| Voice note | `m.audio` with Element's voice-message markers and the duration |
| Audio file, other file | `m.audio` / `m.file` with the original name |
| Sticker (`.webp`) | `m.sticker`; animated `.tgs`: its still thumbnail if the export has one, else its emoji as text |
| Reply | `m.in_reply_to` to the mapped event; a reply to a message not in the room is posted plainly |
| Reaction | `m.reaction` by the reacting account, at its own time where known |
| Edited message | final text, then `m.replace` with the same text at the edit time |
| Forwarded | first line "Forwarded from <name>" (WhatsApp: "Forwarded") |
| Location, contact, poll | readable text (a map link; name and number; question and options) |
| Call | `m.notice` from the caller: "📞 Call, 12 min", "📹 Video call, 3 min", "📞 Missed call" |
| View-once / self-destructing media | "🔒 View-once photo" / "🔒 View-once video" + caption |
| Media no longer on the phone | "📷 Photo not available" etc. + caption |
| Other service lines (pins, themes, number changes), WhatsApp deleted messages | skipped |

Uploads keep Synapse's 100 MB limit; a larger file stops the build so it can be dealt with.

### Careful by design
- **One message at a time, in order**, each send waiting for Synapse's answer. Progress shows counts and the current month, never message text.
- **A state database** (`state.sqlite` in the work folder) records each source ID → event ID as soon as Synapse answers; a stopped build resumes after the last recorded message and never posts twice (transaction IDs derived from the source ID). Uploads are recorded by content hash, so a file is uploaded once.
- **Muted while it runs:** a per-room push rule with no actions for both accounts, removed at the end; then both accounts' read markers are set to the last event, so neither phone buzzes and neither opens the app to 232k unread messages.
- **No message text, caption, file name, phone number or JID in any output or log.**

### The room
Created by `@indegrowl` (private, direct, `trusted_private_chat`), `@lunastixx` joined, **no encryption**, history visibility `shared`, listed in both accounts' `m.direct`, no name or avatar. Its first message is the oldest WhatsApp message (2022).

### The move
1. **Delete the phase 1 test rooms on the laptop** (including the encrypted `throwaway` and `call test`) through Synapse's Delete Room API on localhost, with an admin token issued by MAS for that run and revoked after. Then nothing from testing is in the snapshot.
2. **Freeze and snapshot:** stop Synapse on the laptop; dump its database (`pg_dump -Fc`) and copy it, the signing key and the media store to the desktop work folder over the LAN. From here until step 5 the laptop's Matrix is down; nobody logs in.
3. **Build** in the VM: restore the snapshot into the build Postgres, start the build Synapse (with the laptop's signing key, so every event is signed by the real server), run the importer, run the checks. Then dump the build database.
4. **Safety copy** on the laptop: the snapshot dump stays as the way back.
5. **Move:** replace the laptop's Synapse database with the build's dump (`dropdb`, `createdb`, `pg_restore --exit-on-error`, as in `docs/matrix-restore.md`), copy the new media files into Synapse's media store (adding, never deleting), start Synapse. MAS and its database are untouched.
6. **Check on the laptop:** both accounts log in through MAS, the room is there, the spot-checks pass, a new message and a push notification work.
7. **If anything is wrong:** restore the snapshot dump and start Synapse; the laptop is exactly as before step 2.

### Tests (repo pattern)
- **Unit tests** for the readers, the contents and the importer, on small synthetic fixtures written for the tests (a hand-made `result.json`; a tiny `msgstore.db` with only the tables used, schemas copied from WhatsApp's). Never real data.
- **A NixOS VM test of the whole path:** a `laptop` node (phase 1's Synapse + MAS + Postgres) and a `build` node (MAS off, appservice, fast Postgres); snapshot from `laptop`, import the fixtures in `build`, move back, then on `laptop`: both accounts log in through MAS, the room and its events (senders, original times, a reply, a reaction, an edit, media, a call notice) are there, a new message round-trips, nothing is encrypted. Also: a build stopped halfway resumes with no duplicates; a rollback restores the snapshot exactly.

### Dry run, then the real build
1. **Call test:** done 2026-12-04 (above): notices.
2. **Small dry run:** the whole move with a small build (a few hundred messages from each source). The owner checks it on Android Element X and Element Web (as `@lunastixx`): formatting, a photo, a video, a voice note, a sticker, a reply, a reaction, "(edited)", a call, a view-once notice, the WhatsApp/Telegram mix. Then roll back (step 7). Repeat until right.
3. **The real build and move.** The build's time is measured and recorded.
4. **Handover** (unchanged): Bhavana installs Element X, logs in as `@lunastixx` and changes her password at once; every session the owner had on her account is logged out. Her iPhone's push is checked with her.

### Checks after the build (in the VM, before the move)
- Per source: messages yielded by the readers = messages recorded in the state database = tagged events found by paging the room; placeholders counted by kind.
- No source ID appears twice.
- After the move, spot-checks from both accounts: the oldest WhatsApp message (2022), the first Telegram message (Dec 2023), a photo, a voice note, a reply, an edit, a call, the newest message.

### Space
About 12 GB of media into Synapse's media store on the laptop (and the nightly backup), plus some GB of Postgres. The laptop has about 429 GB free; Drive has 5 TB.

### Done when
The laptop's room holds the full WhatsApp and Telegram history (counts match each source, nothing duplicated, spot-checks pass from both accounts), both accounts see it as their direct chat, nothing buzzed, the phase 1 test rooms are gone, and the snapshot dump is kept until the handover.

## Left to the builder
- Exact NixOS options, ports, Postgres layout, memory numbers (within the budget above).
- Caddyfile details and the order of the VPS steps for the owner.
- The importer's structure, pace and the appservice registration details.

## Calls made to finalise the plan (owner: "let's just finalise the whole plan")
- **The owner's Android has Google Play services,** so Element X push works through Element's gateway. If not, UnifiedPush with a self-hosted ntfy becomes an extra step.
- **pa's reporter bot and every other Telegram chat stay on Telegram;** only the chat with Bhavana moves now, page later.
- **Order:** Matrix phase 1 is built after media step 2 is finished.
