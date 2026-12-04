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
- Phase 2: the **full WhatsApp and Telegram history** of the owner's chat with Bhavana in their Matrix room, every message under its real sender (`@indegrowl` or `@lunastixx`) at its original time, with photos, voice notes, replies and reactions.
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
| **2. The chat** | The importer, dry runs, the real import; later a rebuild to fill recovered files | the room holds the full history and the counts match each source |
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

Designed 2026-12-04, after phase 1 was built and both exports were made. Items marked **(owner)** were decided by the owner; **(Claude's call)** and **(proposal)** are open to correction.

### What changed since the first sketch
- **The exports are final. (owner, 2026-12-04)** Since 2026-12-04 the owner and Bhavana only call until they move to Element X, so neither chat gets new messages. The Telegram Desktop export and the WhatsApp backup made that day are the final sources: **no fresh export on handover day**, and the real import runs whenever the importer and the dry runs are ready, not under time pressure.
- **Backfill by rebuilding, not by editing. (owner, 2026-12-04)** 2,006 media files in the Telegram export are missing: Telegram reported each as "File unavailable, please try again later" (1,938 photos, 67 files, 1 video), spread over Dec 2023 – Nov 2026, most in Jul 2024 – Apr 2025. A re-export of photos and files hit Telegram's rate limit the same day. The owner will export again later (in two date ranges: the oldest message → 30 Apr 2025, then the rest). Until then a missing file is a placeholder. **When files come back, the importer builds a fresh room from everything, both accounts move into it, and the old room is deleted** (below). No message is edited to fill a gap.
- **Mixed strictly by time, no visible source marker. (owner, 2026-12-04)** The three chats overlap (both WhatsApp chats in 2023, the second WhatsApp chat and Telegram through 2024–2026), so their messages interleave; the owner chose that over a visible marker or one block per source. Each event carries a hidden tag (below) that the rebuilds and checks use.

### The sources (measured 2026-12-04, counts only)
| Source | Where | Size |
|---|---|---|
| Telegram Desktop export, JSON with media | the desktop, copied to `/home/home/data/matrix-import/telegram/` | 187,103 messages (Dec 2023 – Dec 2026), 5.2 GB: ~6,500 photos, ~1,470 stickers, 302 videos, 272 files, 266 voice notes, 163 GIFs, 23 audio files, 12 round videos, 735 service messages; ~29,800 replies, 2,042 edited, 67 with reactions, 27 forwarded. 2,006 media missing. |
| WhatsApp, decrypted `msgstore.db` + the phone's media folder | the desktop (from the end-to-end encrypted backup, decrypted with wa-crypt-tools), copied to `/home/home/data/matrix-import/whatsapp/` | two chats: 26,056 messages (Aug 2022 – Oct 2023) and 18,803 (Feb 2023 – Nov 2026); database 473 MB, media 7 GB. |
| Later recovered Telegram files | `/home/home/data/matrix-import/telegram-retry-*/` | each a Telegram Desktop export (photos + files, a date range) |

Bhavana used two WhatsApp numbers, so there are two chats, and they overlap each other and the Telegram chat in time. On the phone (measured read-only 2026-12-04), photos, stickers and voice notes are all or nearly all still there; most videos and every GIF of the first chat, about half the videos of the second, and all view-once media are gone. Those become placeholders; they can't come back.

About 232,000 messages in all. Everything under `/home/home/data` is private, never in the repo, and is in the nightly backup. Copying the sources from the desktop to the laptop is done over the LAN. **(Claude's call)**

### References (cloned into `references/`, git-ignored; index in `references/README.md`)
Copy code only where the licence allows (MIT, BSD, Apache); GPL, AGPL and unlicensed code is read for ideas only. **(Claude's call)**
- **Matrix side:** `slack-matrix-migration` (Apache-2.0, the main model: appservice, `?user_id=` + `?ts=`, media, replies, edits); `rc2matrix` (BSD-3) and `RC2Matrix` (GPL-3); the Matrix spec's application-service API ("Timestamp massaging": `ts` is honoured on `PUT /send` and `PUT /state` only) and client-server API (`m.room.message` types, `m.in_reply_to`, `m.annotation`, `m.replace`, `m.room.tombstone`); Synapse's docs (`admin_api/rooms.md` Delete Room API, `admin_api/media_admin_api.md`, appservice config).
- **Telegram side:** `telegram2mm` (GPL-3: reading `text` / `text_entities`, media, replies of the export) and `mautrix-telegram` (AGPL: how stickers, voice, round videos, polls and locations look in Matrix). The export itself is the schema; Telegram publishes none for it.
- **WhatsApp side:** `WhatsApp-Chat-Exporter` (MIT, the main model: Android `msgstore.db` tables `message`, `message_media`, `message_quoted`, `message_add_on` / `message_add_on_reaction`, `jid`, `chat`, message types, media paths); `wa-crypt-tools` (GPL-3, decryption, done once); `mautrix-whatsapp` (AGPL, ideas); `import-whatsapp-to-matrix` (no licence, read only; the text-export fallback).

### Approaches
**How messages get in**
1. **An appservice posting through the normal client API, as the real accounts, with `ts` (chosen; Claude's call, already in the first sketch).** The importer registers with Synapse as an appservice whose non-exclusive namespace covers exactly `@indegrowl` and `@lunastixx`, and calls `PUT /rooms/{room}/send/...?user_id=@…&ts=<original ms>`. Supported by the spec, used by slack-matrix-migration and rc2matrix. Ordering: the room shows messages in the order they were posted, so the importer posts in time order.
2. **History-batch sending (MSC2716).** Would insert history behind live messages, but Synapse removed it. Ruled out.
3. **Writing events straight into Synapse's database.** Fast, but fragile and unsupported; against "careful over fast". Ruled out.

**How missing files are filled in later**
1. **Rebuild a fresh room and delete the old one (chosen, owner).** Every message stays in its proper place, nothing shows "(edited)". Costs a run of hours each time, and links to single messages don't survive.
2. **Edit the placeholder into the file (`m.replace`).** Keeps the room, but Element X may not show an edit that turns text into an image. Not chosen.
3. **Reply to the placeholder with the file.** Works everywhere, but the files land at the bottom of the chat today. Not chosen.

### The importer
- **Python, in this repo, packaged with Nix, run by hand on the laptop as the `home` user. (Claude's call)** It talks to Synapse at `http://127.0.0.1:8008` (localhost; the firewall rule for wg0 doesn't apply, and nothing new is exposed).
- **Appservice registration (Claude's call):** a registration file rendered by sops (tokens `matrix_import_as_token` and `matrix_import_hs_token` in `secrets.yml`), listed in Synapse's `app_service_config_files` through the runtime config. `url: null` (Synapse never calls the importer), `rate_limited: false`, user namespace non-exclusive and limited to the two accounts (regex built from the server name at runtime), no alias or room namespaces. It stays registered after the import: rebuilds and page's import use it later. The token can post as both accounts, so it is a secret like the passwords.
- **Three readers, one stream.** A Telegram reader (the export's `result.json` plus any `telegram-retry-*` exports), a WhatsApp reader (the two chats in `msgstore.db`, media from the phone's folder) and, for rebuilds, a Matrix reader (the old room, below). Each yields messages with a source, a stable source ID (`telegram:<id>`, `whatsapp:<chat>:<key>`, `matrix:<event id>`), sender, time in milliseconds, and content. The importer merges them by time (ties: source order, then source ID) and posts one at a time. **(Claude's call)**
- **Senders:** in each source, the owner's side maps to `@indegrowl` and Bhavana's to `@lunastixx`; anything else (a third party in a forward, WhatsApp system lines) is posted by the owner's account as a notice. A message whose sender can't be mapped stops the run. **(Claude's call)**
- **The hidden tag:** every event's content carries `"org.indehome.import": {"source": "telegram", "id": "telegram:12345"}`. Clients ignore it; the checks and rebuilds read it. **(Claude's call)**

### What each message becomes (Claude's call; the builder checks Element X and Element Web in the first dry run)
| Source content | In Matrix |
|---|---|
| Text with formatting (Telegram entities: bold, italic, underline, strike, code, pre, links, spoilers, quotes; WhatsApp `*bold*`, `_italic_`, `~strike~`, ```` ``` ````) | `m.text` with plain `body` and HTML `formatted_body` |
| Photo | `m.image` (size, dimensions, mimetype) |
| Video, GIF / animation | `m.video` (GIFs as video, like Telegram stores them) |
| Round video message | `m.video` |
| Voice note (Telegram `.ogg`, WhatsApp `.opus`) | `m.audio` with the voice-message markers Element uses (`org.matrix.msc3245.voice`, duration) |
| Audio file, other file | `m.audio` / `m.file` with the original name |
| Sticker (`.webp`) | `m.sticker` with the image; animated `.tgs` / video stickers: their emoji as text, or a still if the export has one |
| Reply | `m.relates_to.m.in_reply_to` to the mapped event (Telegram `reply_to_message_id`, WhatsApp `message_quoted`); a reply to a message not in the room is posted as a plain message |
| Reaction | `m.reaction` (`m.annotation`) by the reacting account, posted right after its message, with the reaction's own time if the source has it |
| Edited message (only the final text exists) | the final text, then an `m.replace` with the same text at the edit time, so clients show "(edited)" |
| Forwarded | the message with a first line "Forwarded from <name>" |
| Location, contact, poll | readable text (a map link; the name and number; the question and options) |
| Calls (Telegram service messages, WhatsApp call log) | an `m.notice` like "📞 Call, 12 min" or "📞 Missed call" from the caller |
| Other service lines (pins, number changes, encryption notices) | skipped |
| WhatsApp deleted ("revoked") messages | skipped |
| Missing media (Telegram "File unavailable", WhatsApp files gone from the phone, view-once media) | an `m.notice` from the sender like "📷 Photo not available" (with the caption, if any); the tag records what is missing |

Each upload goes to `POST /_matrix/media/v3/upload` as the sender. Synapse's 100 MB upload limit stays; a larger file stops the dry run so it can be dealt with. **(Claude's call)**

### Careful by design (owner: "careful over fast")
- **One message at a time, in order:** each send waits for Synapse's answer before the next. The importer's speed is measured in the first full dry run. At 2–10 messages a second a full run takes about 6–30 hours; it shows progress (counts and the current date in the chat, never message text).
- **A state database** (SQLite, `/home/home/data/matrix-import/state.sqlite`) records, per room, each source ID → Matrix event ID as soon as Synapse answers. A stopped run resumes after the last recorded message and never posts a message twice. Transaction IDs are derived from the room and source ID, so a request retried after a timeout is deduplicated by Synapse itself.
- **Uploads are remembered by content** (SHA-256 → `mxc://` URI) in the same database. A dry run's uploads are reused by the next run and by the real import, so 12 GB is uploaded once; a rebuild uploads only newly recovered files. Deleting a room doesn't delete its media (the Delete Room API purges events, not local media), so the reused URIs stay valid. **(the builder confirms this in the VM test)**
- **Muted while it runs:** before the first message, the importer sets a per-room push rule with no actions (`dont_notify`) for both accounts; at the end it removes it and sends read receipts and `m.fully_read` up to the last event for both, so neither phone buzzes and neither opens the app to 232k unread messages.
- **Logs and output never contain message text or file names**, only source IDs, counts and dates. The repo is public, and the terminal output may be pasted into a chat.
- **Memory:** Synapse runs with a 512 MB cap. The dry run watches it; if the import pushes Synapse into the cap, the builder raises it for the run or slows the pace.

### The room
- Created by the importer as `@indegrowl`: private, `is_direct`, **no encryption state**, history visibility `shared`, `@lunastixx` invited and joined through the appservice. Both accounts' `m.direct` account data lists the room, so Element X shows it as a direct chat with the other person. No name or avatar. **(Claude's call)**
- The room's creation events carry today's date (`ts` doesn't apply to room creation); its first message is the oldest WhatsApp message.

### Rebuild (backfill)
Run when recovered Telegram files arrive (or whenever a rebuild is wanted):
1. A new room is built exactly like the first: all sources, with recovered files filling the gaps (matched by Telegram message ID).
2. **Messages written in Matrix are carried over.** The Matrix reader pages through the old room (as the appservice) and yields every event that isn't an import (no `org.indehome.import` tag): text, media (the same `mxc://` URI, no re-upload), replies and reactions mapped to the new event IDs, edits as their final text (marked edited like Telegram's), redacted events skipped. They sort after the imported history by their times.
3. **Switch-over:** after the history is in, the importer catches up on anything newly written in the old room, then sends an `m.room.tombstone` in the old room pointing to the new one (Element shows "This room has been replaced" with a link), and catches up once more for anything that raced the tombstone.
4. Both accounts are in the new room already; read markers set to the end.

The rebuild will likely run after the handover. **No special handling for Bhavana (owner, 2026-12-04):** she'll be with the owner, so both simply see the new room fill up and the old one replaced; nothing is hidden from either account.
5. **The old room is deleted** after the owner checks the new one, with Synapse's Delete Room API (`purge: true`), called on localhost with an admin token issued for the run through MAS (`mas-cli manage issue-compatibility-token … --yes-i-want-to-grant-synapse-admin-privileges`) and revoked after. The admin API is never proxied by Caddy. **(Claude's call)**

### Tests (repo pattern)
- **Unit tests** for the readers and the mapping, on **small synthetic fixtures** written for the tests (a hand-made `result.json`; a tiny `msgstore.db` with only the tables used). Never real data.
- **A NixOS VM test** (extending `tests/matrix.nix` or beside it): Synapse + MAS + the appservice registration; the importer imports the fixtures into a room; checks that every event has its sender and original `origin_server_ts`, a reply points to the right event, a reaction and an edit are in place, media downloads, the room has no encryption, both accounts are joined and muted during the run. Then: kill a run halfway and resume (no duplicates); rebuild with a "recovered" file and a message written in the old room (carried over, file filled in, tombstone sent, old room deleted, media still downloadable).
- `scripts/check-public.sh` covers the new tokens.

### Dry runs, then the real import
1. **Small dry run:** a few hundred messages from each source into a throwaway room. The owner looks at it on Android Element X and Element Web (as `@lunastixx`): formatting, photo, video, voice note, sticker, reply, reaction, "(edited)", a call notice, a missing-media notice. Fix and repeat until right. Delete the room.
2. **Full dry run:** everything into a throwaway room. Measures the speed, Synapse's memory and the disk growth; the checks below must pass. Delete the room (uploads stay and are reused).
3. **The real import:** the real room, the same way. The phase 1 test rooms (including the encrypted `throwaway`) are deleted.
4. **Handover** (unchanged): Bhavana installs Element X, logs in as `@lunastixx` and **changes her password at once**; every session the owner had on her account is logged out. Her iPhone's push is checked with her.
5. **Later, when Telegram allows:** the owner re-exports photos and files in two date ranges; a rebuild fills the gaps; the old room is deleted.

### Checks after every full run
- Per source, the number of messages the readers yielded equals the number recorded in the state database equals the number of tagged events found by paging the room; placeholders counted separately and listed by source ID.
- No source ID appears twice in the room.
- Spot-checks from both accounts: the oldest WhatsApp message (2022), the first Telegram message (Dec 2023), a photo, a voice note, a reply, an edit, the newest message.

### Space
About 12 GB of media lands in Synapse's media store (and the nightly backup), plus some GB of Postgres for ~232k events. The SSD keeps about 177 GB free; Drive has 5 TB. Fine.

### Done when
The real room holds the full WhatsApp and Telegram history (counts match each source, spot-checks pass from both accounts, nothing duplicated), both accounts see it as their direct chat, nothing buzzed during the import, and the importer can rebuild the room from the sources plus recovered files.

## Left to the builder
- Exact NixOS options, ports, Postgres layout, memory numbers (within the budget above).
- Caddyfile details and the order of the VPS steps for the owner.
- The importer's structure, pace and the appservice registration details.

## Calls made to finalise the plan (owner: "let's just finalise the whole plan")
- **The owner's Android has Google Play services,** so Element X push works through Element's gateway. If not, UnifiedPush with a self-hosted ntfy becomes an extra step.
- **pa's reporter bot and every other Telegram chat stay on Telegram;** only the chat with Bhavana moves now, page later.
- **Order:** Matrix phase 1 is built after media step 2 is finished.
