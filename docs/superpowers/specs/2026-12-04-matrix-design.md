# indehome Matrix: roadmap, phase 1 and phase 2

Date: 2026-12-04 · Status: phase 1 built and live (2026-12-04); phase 2 not started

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
- **The older WhatsApp chat comes in too, before the Telegram one. (owner, 2026-12-04)** The owner and Bhavana chatted on WhatsApp before Telegram; Bhavana has lost that chat, and the owner wants to surprise her with it. The room's history reads WhatsApp era → Telegram era → Matrix. The owner's Android still holds it (confirmed by the owner, 2026-12-04). Keep it a surprise: nothing in phases 1–2 tells her.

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
| **2. The chat** | The importer, dry runs, the final import | the room holds the full history and the counts match Telegram's |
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

Phase 2 gets its own plan after phase 1 is built and the owner's first export is done (owner, 2026-12-04: the first export was started that day; it serves the dry runs and the measuring, not the final import). These are its decisions so far.

### The importer
- A small program in this repo **(Claude's call: Python, like pa and the repo's existing scripts)**, run by hand on the laptop. It registers with Synapse as an appservice allowed to post as `@indegrowl` and `@lunastixx` (non-exclusive namespace), and posts each message with its original timestamp.
- **Input:** a Telegram Desktop export of the one chat, JSON format, with media. **The export is private: it lives in `/home/home/data`, never in the repo**, and is copied from the desktop by the owner. **(Claude's call)**
- **What it carries:** text with formatting, photos, videos, voice notes, round video messages, files, stickers (animated `.tgs` stickers become a still image or a label: Element can't play them), replies (Telegram message IDs mapped to Matrix event IDs), reactions where the export has them, forwarded messages marked as forwarded, locations and polls as readable text. Edits: only the final text exists in the export; it's shown as edited.
- **Careful (owner):** posts strictly in order, one message at a time, at a modest pace; records each Telegram message ID → Matrix event ID as it goes, so a stopped run resumes where it left off and never posts twice.
- **Checks after a run:** message and media counts match the export; the oldest messages, a photo, a voice note and a reply are spot-checked from both accounts.
- **Before the run:** measure the export (messages, media size) and check the space; the SSD keeps about 177 GB free and Drive has 5 TB, expected fine at a few GB.

### WhatsApp
- **Bhavana used two WhatsApp numbers (owner, 2026-12-04)**, and the chats overlap in time: one runs Aug 2022 – Oct 2023 (26,056 messages), the other Feb 2023 – Nov 2026 (18,803, still in use). The Telegram chat overlaps both too.
- **Order matters:** Matrix shows a room in the order messages were added, so the importer **merges all sources (both WhatsApp chats and Telegram) into one stream sorted by original time** and posts it in one run on handover day. **(Claude's call)** Each message can carry a small marker of where it came from (WhatsApp / Telegram). **(proposal)**
- **Measured 2026-12-04** (first backup, read-only): photos, stickers and voice notes are all, or nearly all, still on the phone; most videos and every GIF of the first chat, about half the videos of the second, and all view-once media are gone. Missing media is shown as a marked placeholder.
- **Two ways to get it off the owner's phone:**
  1. **WhatsApp's "Export chat"** (a `.txt` plus media files). Easy, but Android caps it at roughly the most recent 10,000 messages with media (more without); times only to the minute; no replies or reactions. Too lossy for years of chat.
  2. **WhatsApp's own encrypted backup, with a 64-digit key the owner chooses** (end-to-end encrypted backup setting), saved on the phone, then opened on the desktop with an open-source tool such as wa-crypt-tools. That gives WhatsApp's full message database: every message, exact times, replies, reactions; media comes from the phone's WhatsApp media folder. **(proposal: this one, export as fallback)** No root needed; the key and the decrypted database are private and stay in `/home/home/data`.
- The importer gets a second reader (WhatsApp) beside the Telegram one; senders are mapped to `@indegrowl` / `@lunastixx`. What the phone no longer has (media deleted over the years) can't come back; the importer marks missing media instead of failing.
- Phase 2's checks cover both: counts per source, and spot-checks of the oldest WhatsApp messages.

### Dry runs, then the real import
1. Import an export into a throwaway room; check it from both accounts; delete it. Repeat until right.
2. **Handover day:** the owner makes a fresh export from Telegram Desktop; from then on they stop writing on Telegram. The owner also makes a fresh WhatsApp backup (the second chat is still in use). The importer creates the real room with both accounts and imports everything, merged by time. Test rooms are deleted.
3. Bhavana installs Element X, logs in as `@lunastixx` and **changes her password at once**; every session the owner had on her account is logged out. Her iPhone's push is checked with her.

### Done when
The real room holds the full WhatsApp and Telegram history: counts match each source, spot-checks pass from both accounts, nothing is duplicated, and both are chatting there.

## Left to the builder
- Exact NixOS options, ports, Postgres layout, memory numbers (within the budget above).
- Caddyfile details and the order of the VPS steps for the owner.
- The importer's structure, pace and the appservice registration details.

## Calls made to finalise the plan (owner: "let's just finalise the whole plan")
- **The owner's Android has Google Play services,** so Element X push works through Element's gateway. If not, UnifiedPush with a self-hosted ntfy becomes an extra step.
- **pa's reporter bot and every other Telegram chat stay on Telegram;** only the chat with Bhavana moves now, page later.
- **Order:** Matrix phase 1 is built after media step 2 is finished.
