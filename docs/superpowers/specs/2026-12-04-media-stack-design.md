# indehome media stack: roadmap

Date: 2026-12-04 · Status: roadmap agreed; step 1 (1a media image, 1b own Google OAuth client, 1c music image) built 2026-12-04; step 2 (Surfshark + qBittorrent) built 2026-12-04; step 3 (Prowlarr + FlareSolverr) built 2026-12-04; step 4 (Radarr + Sonarr, merged with step 5) designed 2026-12-04

Part of phase 3 ("Services") of [the indehome design](2026-12-03-indehome-design.md), started before phase 2 (external storage): media starts on the internal SSD inside a capped image (step 1) and moves to the enclosure later.

Items marked **(owner)** were decided by the owner. Items marked **(proposal)** or **(Claude's call)** are Claude's suggestions, open to correction.

## Intent

A fresh media stack on indehome that finds, downloads and serves movies, shows and music, built **one step at a time: each step planned, built and checked before the next starts. (owner)**

- **Nothing is copied from the old desktop stack (`../arr`, rootless Podman on bastion): no library, no config, no code. (owner)** Its credentials (Surfshark WireGuard key, RuTracker login) are reused, moved into `secrets.yml`. The desktop stack was retired on 2026-12-04 at the owner's request (`../arr/uninstall.sh`: services, units, Podman secret and network removed; its `config/`, `.env` and media kept).
- **Everything is declared. (owner)** Replacing the laptop must not mean setting the stack up again by hand.
- **Proper passwords. (owner)** No shared login across apps.

## Decided

- **Native NixOS services, not Podman. (owner)** NixOS 26.11 ships Sonarr, Radarr, Lidarr, Prowlarr, Jellyfin, Seerr, FlareSolverr, slskd, qBittorrent (5.3) and Recyclarr. Soularr is not in nixpkgs: packaged in this repo. **(checked 2026-12-04)**
- **Apps:** qBittorrent, Prowlarr, FlareSolverr, Sonarr, Radarr, Jellyfin, Seerr, Lidarr, slskd (Soulseek), Soularr. **(owner)**
- **VPN:** qBittorrent and slskd run in a network namespace whose only exit is Surfshark's WireGuard (VPN-Confinement flake input), so a dropped VPN means no traffic, not leaked traffic. **(proposal)** Prowlarr and FlareSolverr started inside it too and left it on 2026-12-05 (owner; see "Change: searching leaves the VPN"). Known limit: Surfshark has no port forwarding, so seeding and Soulseek transfers with other unconnectable peers are limited.
- **Secrets:** every app gets its own long random password and API key, in `secrets.yml`, set by the config, never typed into web pages. The owner keeps only their own Jellyfin login in Bitwarden. **(proposal)**
- **Memory:** each service gets a memory cap (8 GB laptop). **(proposal)**

### Access (owner)

| What | Where | Reachable by |
|---|---|---|
| Jellyfin | `https://jellyfin.indegrowl.com` | the internet (Jellyfin login) |
| Seerr | `https://seer.indegrowl.com` | the internet (signs in with Jellyfin accounts) |
| Sonarr, Radarr, Lidarr, Prowlarr, qBittorrent, slskd | `http://192.168.1.5:<port>` | home network only. **No Tailscale, no VPS. (owner)** |

- Caddy on the VPS serves the two public names with ordinary Let's Encrypt certificates and passes traffic through the WireGuard tunnel to `10.77.0.2`. The laptop accepts Jellyfin's and Seerr's ports only from `10.77.0.1`, admin ports only from `192.168.1.0/24`. **(proposal)**
- **The domain is `indegrowl.com` for now, to be replaced by a cheaper domain later. (owner)** It is one value in the config, kept in `secrets.yml`. Nothing is served on it today. Accepted consequence: the public names reveal the VPS's IP.
- The VPS is hardened in step 7, when it starts facing the internet: SSH keys only, firewall allowing only 80, 443, UDP 51820 and Tailscale. **(proposal, owner said "fine")** **Superseded 2026-12-04:** Caddy and the hardening move to Matrix stage 1 ([2026-12-04-matrix-design.md](2026-12-04-matrix-design.md)), and the VPS keeps SSH password login (owner).
- Away from home the admin pages are unreachable; SSH through the VPS still works for repairs.

### Declared vs restored (owner: declared; split: proposal)

**Declared in the repo**, rebuilt from scratch on any device: services, ports, folders, memory caps, VPN confinement, the VPS's Caddy config, all passwords and API keys, the wiring between apps (download client in Sonarr/Radarr/Lidarr, Prowlarr synced to them, FlareSolverr in Prowlarr, indexers including RuTracker, root folders, Lidarr to Soularr to slskd, Jellyfin libraries and admin account, Seerr linked to Jellyfin/Sonarr/Radarr with only the owner auto-approved), and quality rules.

**Restored from the Drive backup** (data, not setup): followed shows, movies and artists, requests, watch history, friends' Jellyfin accounts. `/var/lib` is already backed up nightly.

**How (Claude's call):** a setup step runs after every deploy and makes each app match the repo through its API; it only adds or corrects, never deletes data. A NixOS VM test boots the stack and checks the wiring, so a `nix flake update` that breaks an app's API fails before it reaches the laptop.

### Quality rules

- **Movies and TV (owner, 2026-12-04; replaces the old stack's rules; changed 2026-12-05):** TRaSH Guides presets through Recyclarr, **loosened (owner): "we don't ban anything, we download anyways (even bad quality) and keep looking for better ones"; max 1080p.** Three profiles per app, picked per title: **Original** (default: the original language only, any quality up to 1080p), **Hindi** and **English** (that dub first at any quality, else the original). Never grabbed: 2160p, BR-DISK, Extras, 3D. Details in step 4.
- **Music: lossy only. (owner)** Prefer MP3 320 / V0, accept AAC/Opus of similar quality; refuse lossless and 128 kbps or below. Soularr uses the same filter. If an album exists only in FLAC, it waits (no conversion). **(proposal)** About 100 MB per album.

### Storage and backups

- **Media lives under `/srv/media`, capped at 256 GB. (owner)** See step 1.
- **Music has its own 100 GB image at `/srv/music`. (owner, 2026-12-04)** See step 1c.
- **No media is in the backup. (owner, 2026-12-04)** The restic backup stays `/home` and `/var/lib` only.
- **Music is uploaded to Drive as plain files, not backed up. (owner, 2026-12-04)** A browsable `Music` folder the owner can open in Drive and copy to a Digital Audio Player. **One-way mirror (owner)**; details in step 9. The Drive copy is the only second copy of the music.
- Backups move off rclone's shared Google app to the owner's own OAuth client **in step 1 (owner, 2026-12-04; was step 9)**: the 2026-12-04 nightly backup already hit "Quota exceeded … requests per minute" on the shared app (it succeeded after retries).

## Approaches considered

- **Running the apps:** native NixOS services **(chosen, owner)** vs rootless Podman containers as on the desktop. Native fits the repo's rule and NixOS covers almost every app.
- **Wiring the apps together:**
  1. click it together once in each web page, rely on the `/var/lib` backup: quickest, but not described by the repo;
  2. **declare all of it with a setup step that drives each app's API (chosen, owner: "I don't want to re-setup next time I change the device")**: fully reproducible, the most work, and app updates can break it (mitigated by the VM test);
  3. a mix: declare secrets, VPN and quality rules, click the rest (Claude's original pick, not chosen).
- **Music:** Jellyfin's music library for Symfonium **(chosen, owner)** vs Navidrome (better music features, one more service and public port).
- **Admin access from outside:** through the VPS's Tailscale address or Tailscale on the laptop were discussed; **owner chose home network only.**

## Roadmap

### Up to Jellyfin

| Step | What | Done when |
|---|---|---|
| **1. Media storage + own Google OAuth client** | Capped image, folder layout, shared group; backups switched to the owner's own Google Cloud OAuth client with full Drive access (below) | folders exist with the right owners; the cap holds; hardlinks work; a backup through the new client adds a snapshot to the existing store |
| **2. Surfshark + qBittorrent** | VPN-Confinement namespace with Surfshark's key from `secrets.yml`; qBittorrent inside it with its own password; web page on the LAN | qBittorrent's public IP is Surfshark's; with Surfshark down, nothing leaks |
| **3. Prowlarr + FlareSolverr** | Both inside the VPN namespace (until 2026-12-05: now on the host, see "Change: searching leaves the VPN"); indexers declared, RuTracker included | an indexer search returns results through the VPN |
| **4. Radarr + Sonarr** (step 5 merged in, owner 2026-12-04) | Both apps, declared wiring (qBittorrent, Prowlarr, root folders) through the setup script, quality rules through Recyclarr, the VM test. Design below. | VM test passes; a freely licensed Blender film is hardlinked into `movies/` and a freely licensed episode into `tv/` |
| **6. Jellyfin on the LAN** | Movies, Shows and Music libraries; owner's admin account; Quick Sync transcoding (UHD 620) | plays on a phone at home, transcoding on the GPU |
| **7. Jellyfin on the internet** | Add `jellyfin.indegrowl.com` to the VPS's Caddy (set up in Matrix stage 1) | plays on mobile data over HTTPS |

### After Jellyfin

| Step | What |
|---|---|
| **8. Seerr** | `seer.indegrowl.com`, Jellyfin sign-in, only the owner auto-approved |
| **9. Music** | Lidarr + slskd + Soularr (packaged here), lossy only, library in `/srv/music/library`, Symfonium through Jellyfin, and the Drive upload (below) |
| **10. Cleanup** (owner, 2026-12-04) | Delete movies and shows nobody has played for 14 days; favourites are kept. Needs Jellyfin's watch history, so it comes after step 6; it may move earlier if space runs short. Rules in step 4's design below. |

## Step 1a: media storage (built 2026-12-04)

- **The cap:** a 256 GB ext4 disk image, `/srv/media.img`, on the internal SSD, mounted at `/srv/media`. Hard cap: when full, downloads fail and the root filesystem (433 GB free on 2026-12-04) keeps at least ~177 GB. One filesystem, so hardlinks between `downloads/` and the library folders work. The file is sparse and grows as media arrives; the loop mount passes discards, so the weekly `fstrim` gives deleted space back.
- **Second guard:** each *arr app's "minimum free space" setting (from step 4 on), so grabs stop before the image is full.
- **Layout:** `/srv/media/{downloads,movies,tv}` (music moved to its own image, step 1c), group `media` (every app joins it), setgid directories so new files stay in the group, group-writable.
- **Later:** the enclosure is mounted at the same `/srv/media`; nothing else changes.
- **Backup:** `/srv` is already outside the backup paths, so the image is never uploaded.
- **Ruled out:** ext4 quotas on the root filesystem (enabling them needs the root partition unmounted, meaning a session at the laptop); shrinking the partition (same, and riskier); only the apps' own limits (soft; qBittorrent has none).
- **Done when:** the mount comes back after a reboot, the cap holds (a write past 256 GB fails, tested on a small image in the VM test), and a hardlink from `downloads/` into `movies/` works with the right group.

## Step 1b: own Google OAuth client for backups (built 2026-12-04)

**Why:** rclone's shared Google app is rate-limited for everyone who uses it; the 2026-12-04 backup already hit its per-minute quota. Moving now, while the backup is small, is cheap. **(owner: do it in step 1)**

**Decided:**
- **Full Drive access (`scope = drive`), not `drive.file`. (owner)** With `drive.file` a client only sees files it created itself, so a new client could not open the existing `indehome-backup` folder. Full access keeps the existing store and its snapshots. Accepted consequence: the token in `secrets.yml` (readable by the laptop) can read and delete everything in the owner's Drive, not just the backup.
- **Who does what. (owner)** The owner clicks through console.cloud.google.com following the steps below and pastes the **client ID and client secret into the chat**. Claude runs every command.
- **The token never goes through the chat. (Claude's call)** Claude runs `rclone authorize`; its output goes straight into `secrets.yml` through `scripts/secrets.sh set rclone_token` and is never printed. Reason: unlike the client secret (Google treats it as not confidential for desktop apps), the token grants full Drive access.
- **Bitwarden keeps the client ID and secret only. (proposal)** The token isn't needed there: with the ID and secret, one new `rclone authorize` makes a new token. This replaces the shared-app token kept in Bitwarden since phase 1, which the owner can delete once step 1b works.

**Owner's console steps** (console.cloud.google.com, signed in with the AI Pro Google account; Google moves menu labels around from time to time; the target state is what matters):
1. Top bar project picker → **New project**. Name: `indehome-backup`. No organization. **Create**, then select it.
2. **APIs & Services → Library** → search "Google Drive API" → **Enable**.
3. **Google Auth Platform** (formerly "OAuth consent screen") → **Get started**:
   - App name `indehome backup`, support email: your own address.
   - Audience: **External** (a personal Gmail account can't pick Internal).
   - Contact email: your own address → agree → **Create**.
4. **Audience** → **Publish app** → confirm. Status must read **In production**. (In "Testing", tokens expire after 7 days and backups silently stop.) No verification is needed: the app is only for you, and Google only shows an "unverified app" warning when you sign in.
5. **Data Access** → nothing to add (rclone asks for the Drive scope when you sign in).
6. **Clients** → **Create client** → Application type **Desktop app**, name `rclone indehome` → **Create**.
7. Copy the **Client ID** and **Client secret** from the dialog (or download the JSON) and paste both into the chat. Save both in Bitwarden too.

**Claude's steps:**
1. Put `rclone_client_id` and `rclone_client_secret` into the laptop's `secrets.yml` (`scripts/secrets.sh set`). Nothing changes on the laptop yet: sops-nix renders `rclone.conf` only on a deploy.
2. Run `rclone authorize "drive" <client_id> <client_secret> --auth-no-open-browser` through `scripts/nix.sh` (host network) and send the owner the sign-in link. The owner signs in with the AI Pro account, clicks **Advanced → Go to indehome backup (unsafe)** on the unverified-app screen, and allows Drive access. The token goes straight into `secrets.yml` as `rclone_token`, without being printed.
3. Change `scope = drive.file` to `scope = drive` in `modules/backup.nix`; update the phase 1 design and plan notes that say "rclone's own Google app for now".
4. Push only after the owner's go-ahead (a push is a deploy): `scripts/check-public.sh`, then push; comin applies it.
5. Start a backup run (`sudo systemctl start restic-backups-drive.service`; the owner types the sudo password if asked).

**Done when:** the backup run finishes with no "Quota exceeded" lines in its log; `restic snapshots` lists the earlier snapshots plus the new one in the same `indehome-backup` store; restoring one file gives an identical copy; `rclone.conf` on the laptop shows the owner's client ID.

**If it fails:** the old shared-app token is gone from `secrets.yml` once step 2 runs, so a rollback means running `rclone authorize "drive"` again without an ID and secret. The backup data on Drive isn't touched either way.

## Step 1c: music image (built 2026-12-04)

- **`/srv/music.img`, 100 GB, mounted at `/srv/music`. (owner: separate image, 100 GB; path: Claude's call)** Same construction as step 1a: sparse ext4 file, created once and never reformatted, a mount that cannot block the boot. Its own top-level path, not nested in `/srv/media`, so either image can fail without taking the other down.
- **Layout (Claude's call):** `/srv/music/library` (what Jellyfin plays and what is uploaded to Drive) and `/srv/music/downloads` (music downloads land here so Lidarr can hardlink inside the same filesystem). Group `media`, setgid, `2775`, as in 1a.
- The empty `/srv/media/music` folder from 1a is removed.
- **Disk:** caps total 356 GB on a disk with 433 GB free (2026-12-04): the system keeps at least ~77 GB; it uses 11 GB today. Accepted with the design.
- Ships with the review fix to 1a (`sync` around the image rename on first creation).
- **Done when:** `/srv/music` is mounted with its folders, a hardlink from `downloads/` into `library/` works, the 100 GB cap holds (small image in the VM test), and `/srv/media` is unaffected.

## Step 2: Surfshark + qBittorrent (built 2026-12-04)

**Intent:** the first download piece. Torrents leave the laptop only through Surfshark; if Surfshark is down, they don't leave at all. qBittorrent is fully declared (settings and password), and its web page is reachable from the home network only.

### Decided (owner)
- **Surfshark key:** the same key the desktop used, copied from `../arr/.env` (`SURFSHARK_WIREGUARD_PRIVATE_KEY`) into the laptop's `secrets.yml` through `scripts/secrets.sh set`, never printed. Safe to use now: the desktop stack is retired, so the key is never connected from two machines at once.
- **Pinned server:** Singapore, `sg-sng.prod.surfshark.com:51820`. Its public key is public and committed: `MGfgkhJsMVMTO33h1wr76+z6gQr/93VcGdClfbaPsnU=` (Surfshark's server list, 2026-12-04; it is the only Singapore entry). If Surfshark changes it, the VPN stops connecting and qBittorrent goes quiet (no leak); the fix is updating that one line. Approach B (picking a server from Surfshark's list at each start) was rejected: unofficial API, more code, and the repo would no longer say which server is in use.
- **Seeding:** every torrent seeds for **7 days**, no ratio limit, then **stops** (not removed). From steps 4 and 5, Radarr and Sonarr remove stopped torrents after import, which keeps `downloads/` small. Until then, stopped torrents stay listed.
- **Soulseek** shares the whole music library forever. That's step 9 (slskd), not part of this step.

### How (Claude's calls)
- **Namespace:** VPN-Confinement (new flake input `vpn-confinement`, pinned in `flake.lock`, `inputs.nixpkgs.follows` if it allows), namespace `surf`. Later steps add Prowlarr, FlareSolverr and slskd to it.
- **WireGuard config:** built at every start of the namespace (`surf.service`, a start step before VPN-Confinement's own) into `/run/surf/wg.conf` (root, 0600): `[Interface]` PrivateKey from `secrets.yml` and Address from the option `indehome.surfshark.address` (default `10.14.0.2/16`: Surfshark gives every WireGuard client this address, so it is not a secret; the desktop stack never set it and used that default), DNS = Surfshark's resolvers (`162.252.172.57`, `149.154.159.92`); `[Peer]` the pinned public key, AllowedIPs `0.0.0.0/0, ::/0` (`::/0` only if the address option includes an IPv6 one), PersistentKeepalive 25, and Endpoint = **the IPv4 address `sg-sng.prod.surfshark.com` resolves to on the host at that moment**, port 51820. Reason (found while planning): VPN-Confinement's start script needs an IP endpoint, because the namespace has no working DNS until the tunnel is up. The server and key stay pinned; only the address is looked up. `surf.service` retries every 30 s until it works (boot before Wi-Fi, a DNS hiccup). The private key never reaches the Nix store or the repo. **(Claude's call, 2026-12-04)**
- **Watchdog:** `surf.service` stays active once set up and resolves the endpoint only at start, so if that server stops answering, nothing would restart it. `surf-watchdog.timer` (every 5 min) restarts `surf.service` when the tunnel's newest handshake is older than 180 s (or there has been none for 180 s since surf started); the restart looks the hostname up again and brings qBittorrent back. **(Claude's call, final review, 2026-12-04)**
- **New secrets** (names added to `secrets.example.yml` and `modules/secrets.nix`): `surfshark_private_key`, `qbittorrent_password`, `qbittorrent_password_pbkdf2` (the hash qBittorrent stores, computed once from the password by `scripts/qbt-password-hash.py`). **The password is the owner's own, given in the chat on 2026-12-04 (owner)**. Claude puts it into `secrets.yml` with `secrets.sh set` at build time; it is never written into the repo, the plan or the Nix store.
- **Password stays out of the Nix store and the public repo:** the module's `serverConfig` would put the hash in the store (world-readable). Instead, the non-secret settings are a `qBittorrent.conf` generated by Nix, and a start step of `qbittorrent.service` (run as root) copies it into the profile and adds the `WebUI\Password_PBKDF2` line from `qbittorrent_password_pbkdf2`, then hands the file to the `qbittorrent` user. This happens at every start, so the declared settings win over anything clicked in the web page. The plain `qbittorrent_password` is kept because Radarr, Sonarr and Prowlarr need it later. Web UI username `admin` (owner). **(Claude's call, 2026-12-04)**
- **The owner's login: `admin` with the owner's own password (owner).** The owner already knows it; `scripts/secrets.sh cat` shows it if needed.
- **Ports and access:**
  - Web UI on **8080**, mapped from the host (`portMappings`) so it's reached at `http://192.168.1.5:8080`. `allowedIngress`: `192.168.1.0/24` and the bridge address (for Radarr/Sonarr on the host later). The host firewall must not open 8080 to anything else: no access from the VPS tunnel (`10.77.0.0/24`), none from the internet.
  - The listening port for peers is fixed at **51413** (TCP+UDP), allowed in on the VPN interface. Surfshark doesn't forward ports, so it mostly goes unused; fixing it just keeps the config predictable.
  - qBittorrent binds to the VPN interface inside the namespace (`Session\Interface`), as a second kill switch on top of the namespace.
- **Folders:** default save path `/srv/media/downloads` and incomplete files in the same folder (no separate temp dir: one filesystem, no moves). Music categories pointing at `/srv/music/downloads` come in step 9. The `qbittorrent` user joins the `media` group with `UMask=0002`, so new files are group-writable for the *arr apps.
- **Never writes to the bare root filesystem:** the service has `RequiresMountsFor=/srv/media /srv/music`. If an image isn't mounted, qBittorrent doesn't start, so nothing fills the system disk.
- **Settings in the declared config:** legal notice accepted; seeding limit 10080 minutes, ratio off, action Stop; no speed limits; DHT, PeX and LSD on (public torrents need them; RuTracker allows DHT); encryption "prefer"; UPnP off (useless in the namespace); torrents are added started.
- **Memory cap:** `MemoryMax=1.5G` on qBittorrent (8 GB laptop, roadmap rule).
- **Backup:** qBittorrent's state lives in `/var/lib/qBittorrent`, which the nightly backup already includes. The downloads themselves aren't in it.

### Tests
- **VM test (`tests/qbittorrent-vpn.nix`, a flake check):** a second VM plays "Surfshark" (a WireGuard peer that also answers an HTTP "what's my IP" request). It checks that:
  - qBittorrent's web UI answers on 8080 from a LAN-subnet client and refuses others;
  - the declared password works and a wrong one is refused;
  - traffic from inside the namespace arrives at the fake internet from the tunnel address;
  - with the tunnel peer stopped, the namespace reaches nothing: no fallback to the host's uplink, and no DNS leak.
  The test stands in for Surfshark; it doesn't contact it.
- **Option checks** in the style of the existing `tests/*-options.sh`: the pinned server and key, 7-day seeding, `RequiresMountsFor`, memory cap, and no store path containing the password or the hash.

### Done when (on the laptop)
1. From inside the namespace, `curl https://api.ipify.org` shows a Singapore Surfshark address, not the home IP.
2. `ip netns exec surf ip link set <wg interface> down` (or stopping the peer) means the same curl fails, and qBittorrent shows no traffic. Bring the link back up afterwards.
3. `http://192.168.1.5:8080` opens from the desktop and accepts the declared password; it's unreachable through the VPS tunnel.
4. A freely licensed torrent (a Debian netinst ISO) downloads into `/srv/media/downloads`, group `media`, group-writable. Afterwards it is removed by hand (the 7-day seeding is only checked in the declared config).

### Built and checked on the laptop (2026-12-04)
- qBittorrent's public IPv4 is Surfshark Singapore (`146.70.192.x`, M247), not the home IP.
- Kill switch: with UDP 51820 blocked on the laptop, the namespace reached nothing; unblocked, back within a minute.
- `admin` login works (HTTP 204), a wrong password is refused (401); declared settings confirmed through the API; through the VPS tunnel the page is unreachable.
- A Debian 13.8 netinst torrent downloaded into `/srv/media/downloads` (`qbittorrent:media`, 664, checksum OK), then deleted.
- After a reboot everything came back on its own. On the deploy itself, surf's first start hit a DNS gap while NetworkManager restarted and succeeded 30 s later, as designed.
- Added during review: forwarded connections into the namespace are dropped unless from the home network (`inet surf-ingress`); a watchdog restarts a dead tunnel (no handshake for 180 s, checked every 5 min); the Surfshark address is a plain option (`10.14.0.2/16`, the same for every Surfshark client), not a secret.
- Known follow-ups: the watchdog treats an unparseable start time as "long ago" (one early restart at worst); the watchdog unit is not sandboxed.

### Left to the builder
The exact qBittorrent config keys (5.3 names); whether VPN-Confinement needs any adjustments to the module's hardening (`RestrictNamespaces`, `PrivateNetwork`); the VM test's topology.

## Step 3: Prowlarr + FlareSolverr (built 2026-12-04)

**Intent:** searching for releases goes through Surfshark only, like downloading does. Prowlarr's whole setup (login, FlareSolverr, indexers) lives in the repo, so a new laptop gets it from a deploy. This step also starts the **setup step** the roadmap planned for step 4: it covers Prowlarr now, and Radarr and Sonarr join it later.

### Decided (owner)
- **The same indexers as the old stack, with the same settings. (owner: "copy everything from the current setup")** The values come from the old `../arr/config/prowlarr/prowlarr.db` (read 2026-12-04). They are written into the repo as declarations; no file or database is copied.

  | Indexer | Prowlarr implementation / definition | Settings (all others at their defaults) | FlareSolverr tag |
  |---|---|---|---|
  | 1337x | Cardigann `1337x` | uploader empty, sort 2, type 1, primary download link 1, fallback 0, disablesort false | yes |
  | The Pirate Bay | Cardigann `thepiratebay` | apiurl `apibay.org`, top100 1 (Movies/TV; 6 "All" held no TV, so Sonarr refused it, 2026-12-05), uploader empty | no |
  | YTS | Cardigann `yts` | apiurl `movies-api.accel.li` | no |
  | Nyaa | Cardigann `nyaasi` | prefer_magnet_links true, sonarr/radarr compatibility false, strip_s01 false, filter-id 0, cat-id 0, sort 0, type 1 | no |
  | EZTV | Cardigann `eztv` | defaults | yes |
  | RuTracker | RuTracker (native) | baseUrl `https://rutracker.org/`, Russian letters / magnet links / tag moves all off, login from `secrets.yml` | yes |

  All of them are enabled, priority 25, app sync profile "Standard" (Prowlarr's built-in one), no download-link redirect, magnet not preferred.
- **FlareSolverr** is added to Prowlarr as an indexer proxy tagged `flaresolverr`, request timeout 60 s. Only indexers with that tag use it.
- **Pokémon Horizons is dropped for good (owner).** Its "Maybe" row leaves the roadmap. **Nyaa stays anyway (owner).**
- **Prowlarr login: `admin` with the owner's own password, different from qBittorrent's (owner, given in chat on 2026-12-04).** Claude puts it into `secrets.yml` with `secrets.sh set prowlarr_password` at build time. It is never written into the repo, the plan, the Nix store or memory.
- **The RuTracker login** moves from `../arr/.env` (`RUTRACKER_USERNAME`, `RUTRACKER_PASSWORD`) into `secrets.yml` as `rutracker_username` and `rutracker_password` through `secrets.sh set`, without being printed (as the Surfshark key was).
- **How it's declared (owner: "your pick"):** our own setup script that drives Prowlarr's API. See Approaches below.

### Approaches considered (step 3)
1. **Own setup script in this repo (chosen; Claude's pick, owner agreed).** After every start of Prowlarr it makes Prowlarr match the repo through the API and changes only what it manages. A VM test runs it against a real Prowlarr. Step 4 extends it to Radarr. Cost: about 200–300 lines that we maintain.
2. **Buildarr** (an existing tool that configures *arr apps from a file): less of our own code, but it has barely been updated since 2024 and its Prowlarr support was experimental. Rejected.
3. **Writing Prowlarr's SQLite database before it starts:** no API code, but the layout changes between versions and a wrong write can corrupt it. Rejected.

### How (Claude's calls)
- **Both services join the `surf` namespace** (`vpnConfinement = { enable = true; vpnNamespace = "surf"; }`) and start only once surf is up, using the same pattern as qBittorrent (surf's `ExecStartPost` starts them with `--no-block`). If Surfshark is down, neither reaches the internet.
- **Prowlarr's web page:** port 9696, mapped from the host (`portMappings`), at `http://192.168.1.5:9696`, home network only. That is already covered by `allowedIngress`, which holds the home LAN plus the bridge address `192.168.15.5` for Radarr/Sonarr on the host later. It is not reachable through the VPS tunnel.
- **FlareSolverr is not mapped to the host.** Prowlarr reaches it at `http://127.0.0.1:8191/` inside the namespace. It has no web page, and leaving it unexposed means no other device on the LAN can use it. This deviates from the roadmap's access table, which listed it as a LAN page.
- **Prowlarr's own config** goes through the NixOS module's `settings` (environment variables): port 9696, `auth.method = Forms`, `auth.required = Enabled`, log level `info` (the old stack had `debug`, which only fills the disk), updates off (Nix owns the version), analytics off. The API key goes in through an environment file rendered by sops-nix, so it is never in the store.
- **New secrets** (names added to `secrets.example.yml` and `modules/secrets.nix`):
  - `prowlarr_password` (the owner's);
  - `prowlarr_api_key`, generated at build time (32 lowercase hex characters, the format Prowlarr uses); later steps hand it to Radarr and Sonarr;
  - `rutracker_username`, `rutracker_password`.
- **The setup script (`prowlarr-setup.service`):**
  - A oneshot Python script, standard library only, kept under `pkgs/` or `scripts/` and shaped so step 4 can add Radarr.
  - It runs after every Prowlarr start (`PartOf`/`After` prowlarr, so a Prowlarr restart runs it again), inside the namespace, against `127.0.0.1:9696`.
  - It runs as root because it reads the secrets, but with systemd sandboxing and no write access anywhere except its own state directory if it needs one.
  - It waits until Prowlarr's API answers (bounded, about 2 minutes), then:
    1. sets the login (`admin` and the password) through the host config API, every run, since the password can't be read back to compare;
    2. makes sure the `flaresolverr` tag exists;
    3. makes sure the FlareSolverr proxy exists with the declared host, timeout and tag, and corrects it if it differs;
    4. for each declared indexer, matched by **name**: creates it if missing, otherwise updates it when any declared field differs. Saves pass `forceSave=true`, so a site that is down at deploy time doesn't block the rest.
  - Anything it doesn't declare is left untouched: indexers added by hand stay, and nothing is ever deleted.
  - It logs one line per change, and logs nothing that holds a secret.
  - If any step fails, the unit fails and shows up in `systemctl --failed`. Prowlarr keeps running.
- **Memory caps (roadmap rule):** Prowlarr `MemoryMax=768M`. FlareSolverr `MemoryMax=1G`, because it runs a headless Chromium.
- **Backup:** Prowlarr's state lives in `/var/lib/private/prowlarr` (`DynamicUser`), which the nightly `/var/lib` backup already covers. FlareSolverr keeps no state.
- **The roadmap's access table** loses FlareSolverr (see above), and the "Maybe" row is removed.

### Tests
- **VM test `tests/prowlarr.nix`** (a flake check, building on the `qbittorrent-vpn` test's fake Surfshark peer):
  - Prowlarr and FlareSolverr run inside the namespace, and the setup script finishes successfully.
  - The API shows all six indexers with the declared fields, the FlareSolverr proxy and tag, and the tag on exactly 1337x, EZTV and RuTracker.
  - Running the script a second time changes nothing (idempotent).
  - The `admin` login works and a wrong password is refused.
  - The web page answers on 9696 from the LAN subnet and not from elsewhere. FlareSolverr is not reachable from the host or the LAN.
  - An indexer added by hand survives a re-run.
  - With the tunnel peer stopped, Prowlarr reaches nothing outside.
  - The VM has no internet, so the five Cardigann definitions are seeded from a pinned copy of the Prowlarr/Indexers repo, and the test checks configuration, not real searches.
- **Option checks** (`tests/prowlarr-options.sh`, in the style of the others): both services are confined to `surf`, the memory caps, port 9696 mapped and FlareSolverr not mapped, and no store path containing the password, the API key or the RuTracker login.

### Done when (on the laptop)
1. `http://192.168.1.5:9696` opens from the desktop and accepts `admin` with the owner's password. Through the VPS tunnel it is unreachable.
2. Prowlarr lists the six indexers and the FlareSolverr proxy exactly as declared. The setup service's log shows no changes on a second run.
3. A search through Prowlarr's API (for example, "Sintel", a freely licensed Blender film) returns results through the VPN. Every indexer's own **Test** is run, and its result is written down.
4. Prowlarr's public IP, checked from inside the namespace, is Surfshark's.

**Known risk:** Cloudflare is often stricter with VPN addresses, so 1337x or EZTV may fail through FlareSolverr from Surfshark Singapore. RuTracker may also ask for a captcha at login or block the address. **If any of them fail, the step still counts as done when the other indexers search fine; the failure is written down here, and fixing it becomes its own task. (owner, 2026-12-04)** Nothing is ever routed around the VPN to make an indexer work. Changing the Surfshark server would be a separate decision.

### Notes from the design review
- **Password hand-off (Claude's call):** the first build task puts the owner's Prowlarr password into `secrets.yml`. If the building session can't see the 2026-12-04 chat, it asks the owner again. It never generates one.
- **For step 4:** the old Prowlarr also had Sonarr and Radarr as "Applications" (full sync). Steps 4 and 5 declare them through the same setup script.

### Built and checked on the laptop (2026-12-04)
- The first run created the `flaresolverr` tag, the FlareSolverr proxy and all six indexers. The API shows them as declared: all enabled, priority 25, the tag on exactly 1337x, EZTV and RuTracker, and the proxy at `http://127.0.0.1:8191/` with a 60 s timeout.
- A second run (`systemctl restart prowlarr-setup.service`) printed `unchanged`.
- `http://192.168.1.5:9696`: `admin` with the owner's password logs in, a wrong password is refused, and through the VPS tunnel the page is unreachable.
- A "Sintel" search returned 39 results: The Pirate Bay 37, YTS 1, Nyaa 1.
- **Indexer tests:** The Pirate Bay, YTS and Nyaa pass. **1337x, EZTV and RuTracker fail.** Cloudflare shows its "Just a moment…" check to Surfshark Singapore, and FlareSolverr times out after 60 s every time. Accepted and written down as the owner decided; fixing it is its own task (for example, trying RuTracker without FlareSolverr, or another Surfshark server). Nothing is routed around the VPN.
- The owner checked the namespace's public IP with sudo: it is Surfshark's.
- **Reboot check (2026-12-04):** after a reboot every unit came back and the setup printed `unchanged`.
- Changes made during the build and review:
  - Prowlarr 3.0 tests an indexer's connection when it is created, so the script creates each indexer switched off, then switches it on.
  - The setup service stays "active" after a run, so a deploy that changes the declaration re-runs it.
  - It retries every 30 s for up to 20 tries, then shows up as failed.
  - One indexer's error doesn't stop the others.
  - Error output never includes secrets.
  - The service runs with no capabilities.
  - The leak check skips `rutracker_username`: it is the owner's public handle (`indegrowl`), already all over the repo. It stays in `secrets.yml`, so the repo never says which trackers the owner uses.
- **Known follow-ups:**
  - the VM test's acceptance of the activation's exit status 2 is loose;
  - re-running the setup after Prowlarr crashes and restarts on its own is untested;
  - after the setup gives up, `systemctl reset-failed prowlarr-setup` is needed before a deploy re-runs it;
  - select-type indexer options are stored as positions in the indexer definitions Prowlarr downloads, so an upstream change could shift them.

### Left to the builder
- The exact Prowlarr API payload field names for this nixpkgs version (read from a fresh instance's `/api/v1/indexer/schema`).
- How the script compares declared fields with Prowlarr's returned ones.
- Where the pinned Cardigann definitions for the VM test come from (a fixed commit of Prowlarr/Indexers through `fetchFromGitHub`, or another pin).
- Whether Prowlarr's or FlareSolverr's NixOS hardening needs adjusting inside the namespace.

## Step 4: Radarr + Sonarr (designed 2026-12-04, step 5 merged in; built 2026-12-05)

**Intent:** the owner adds a movie or a show and it arrives in `movies/` or `tv/`, in the original language, at good 1080p quality, without anything set up by hand. Like step 3, all of it is declared in the repo, so a new laptop gets it from a deploy. The two apps are built as one step because their setup is nearly the same (owner: "not much difference between them").

### Decided (owner, 2026-12-04)
- **One step for both apps.** Roadmap step 5 is folded into step 4.
- **Quality rules come from Recyclarr, using the community TRaSH Guides presets as they are: "don't reinvent the wheel".** This replaces the old stack's own rules (English original > Hindi original > English dub, x265 preferred, HDTV allowed). In practice:
  - The profiles are built from TRaSH's **"HD Bluray + WEB"** (Radarr) and **"WEB-1080p"** (Sonarr) presets. The live profiles of those names were renamed to Original (and "Any language", which held no titles, to English) by hand before the 2026-12-05 deploy, so the titles on them stayed put and Recyclarr only created Hindi.
  - **Superseded on 2026-12-05 (owner):** the presets as they were refused too much. Breaking Bad has no 1080p WEB release that passes them (its good 1080p releases are BluRay), and the presets' minimum sizes refused a WEB-DL pack. The first fix allowed Bluray-1080p in Sonarr; the owner then loosened everything: **"We don't ban anything, we download anyways (even bad quality) and keep looking for better ones." Max 1080p.**
  - **Accepted:** every quality up to 1080p. In **Original**, best first (Bluray-1080p, WEB 1080p, HDTV-1080p, then 720p, 576p/480p, DVD, SDTV), then the big or poor ones last: the 1080p remux and Raw-HD (30-60 GB a title), Radarr's pre-release qualities (CAM, TELESYNC, ...) and Unknown. Radarr and Sonarr rank by quality first and format score second, so in Original the best quality available wins. Cutoffs stay the presets' (Radarr Bluray-1080p; Sonarr WEB 1080p, so a season is fetched again for a BluRay only when that also scores higher).
  - **Formats rank, never refuse:** every profile's minimum format score is -5000000, far below any sum of the presets' -10000 scores. x265, AV1, LQ and upscales still score low, so within a quality the apps pick something better and upgrade to it later (up to the presets' 10000). **Propers and repacks are "Do Not Prefer"** in both apps (TRaSH's setting): the presets' Repack/Proper formats rank them by score, and otherwise a repack of the original would outrank a dub.
  - **Never grabbed:** 2160p (qualities disabled; 3-4 times the size on a 256 GB disk), and these formats, scored -10000000 (below the minimum even with every positive score added) in every profile: **BR-DISK** (a disc image Jellyfin can't play), **Extras** and **3D** (Radarr; Sonarr has no 3D format): not the film itself, and with quality ranked first they could otherwise be imported as the film.
  - **No minimum sizes:** the presets' minimum sizes (720p, 1080p and the 1080p remux) are set to 0 (Radarr instance-wide; Sonarr 5 keeps sizes per profile, so on each profile). The SD qualities aren't in the guide's size files, so Recyclarr can't set them: they keep the apps' defaults (Radarr 0; Sonarr 2 MB a minute, about 90 MB an episode, below any real release). Maximums stay the guide's.
  - **Languages: three profiles (owner, 2026-12-05: "Original (mode 1, default); <Language> Dubb > Original ... two options ... Hindi Dubb, and English Dubb").**
    - **Original** (default): TRaSH's "Language: Not Original" scored -10000000, so a dub is never grabbed; a title with only dubs waits (the owner switches it to a dub profile when wanted). Original language from TMDb (movies) or TheTVDB (shows).
    - **Hindi** and **English**: our own formats (TRaSH has none for Hindi), loaded by Recyclarr from a local provider. Their qualities up to 1080p are one group, so the format score decides, in layers that each outweigh everything below: "Audio: Hindi" / "Audio: English" **+500000**; then "Resolution: 1080p/720p/576p/480p" **+120000/80000/40000/40000** (a step of 40000 is more than three of the presets' -10000s, so a Hindi x265 1080p beats a Hindi x264 720p); then the presets' own scores (tiers, x265, repacks). "Language: Not Hindi or Original" / "Not English or Original" -10000000 (other dubs never). So the dub at any resolution beats the original, and if no dub exists the original is grabbed; a dub that appears later replaces it. Upgrades stop at a 1080p dub with no penalty format (620000). Remux, Raw-HD, the pre-release qualities (CAM, TELESYNC, ...) and Unknown stay below the group: an original WEB beats a Hindi CAM.
    - **Limit:** the apps know a release's languages only from its name ("Hindi", "Dual Audio", "Multi", ...). An unlabelled dub, or one whose language can't be parsed, looks like the original. A dual-audio "Hindi + English" release counts as Hindi in the Hindi profile and as English in the English one.
    - For an English-language title, English behaves as Original (minus the dub ban).
- **Anime:** nothing special. The household doesn't watch anime series; anime films such as Spirited Away or Your Name are ordinary Radarr movies (in Japanese, under the original-language rule). Sonarr gets no anime profile or folder. **Nyaa stays in Prowlarr "for now".**
- **Shows are downloaded only when asked. (owner: "downloads of series are manual")** Adding a show downloads nothing. The owner picks a season or single episodes and searches for them, and new episodes arrive automatically only for seasons the owner has picked. Movies are downloaded as soon as they are added.
- **Cleanup after 14 days (roadmap step 10, not built here):**
  - A movie or show is deleted when nobody has played any of it for 14 days. The count starts when it is downloaded and starts again at every play.
  - Anything marked **favourite** in Jellyfin is never deleted.
  - Claude's proposals the owner didn't correct: a show counts as one item (playing any episode resets the whole show); plays by any Jellyfin user count; deletions go through Radarr/Sonarr so nothing is downloaded again.
  - Step 4 only makes sure a deletion is final (below).
- **How it's declared: NixOS's own Recyclarr service for the quality rules, plus our setup script for everything else. (owner chose approach 1)**

### Approaches considered (step 4)
1. **NixOS's Recyclarr service + `pkgs/arr-setup.py` extended to Radarr and Sonarr (chosen, owner).**
   - The script covers logins, the download client, root folders, file handling, naming and the Prowlarr link.
   - Recyclarr covers profiles, custom formats and quality sizes. It runs before the setup (after the apps start) and then daily, so preset updates arrive on their own.
   - The least new code, and the quality rules come straight from the source. The NixOS module (pinned nixpkgs, `nixos/modules/services/misc/recyclarr.nix`) takes API keys as `_secret` files, so they stay out of the store.
2. **The same split, but Recyclarr is run only by our setup script.** Rules out ordering surprises, but it's extra code where a ready-made service exists, and there are no daily updates. Rejected.
3. **One all-in-one tool (Configarr, Buildarr).** Less proven; Buildarr is barely maintained. It would also replace a script that already works for Prowlarr. Rejected.

### How (Claude's calls)
- **Versions in the pinned nixpkgs (checked 2026-12-04):** Radarr 7.0.3, Sonarr 5.0.0, Recyclarr 8.8.1. Both apps are new major versions: the builder reads their API (base path and version: `v3`, or `v5` for Sonarr 5) from a fresh instance before writing payloads.
- **Where they run: on the host, not in `surf`.**
  - Their own traffic is metadata lookups (TMDb, TheTVDB through the Servarr metadata service) and Recyclarr fetching the TRaSH Guides from GitHub. None of that is a search or a download.
  - The searching (Prowlarr) and the downloading (qBittorrent) already go only through Surfshark.
  - The apps reach qBittorrent at `http://192.168.15.1:8080` and Prowlarr at `http://192.168.15.1:9696` over the namespace bridge. The host's bridge address `192.168.15.5` is already in `allowedIngress` for this.
  - allowedEgress 192.168.15.5: the namespace may open connections to the host's bridge address; the host firewall accepts only 7878/8989 from it (modules/arr.nix).
- **Web pages:** Radarr on **7878**, Sonarr on **8989**, at `http://192.168.1.5:<port>`, home network only. The host firewall accepts those ports only from `192.168.1.0/24`, and from the namespace (`192.168.15.1`, so Prowlarr can push indexers). Not from the VPS tunnel.
- **Logins (owner, 2026-12-04):** user `admin` in both, forms login required, set by the setup script on every run (as for Prowlarr). **The owner's own passwords, one per app, different from each other and from qBittorrent's and Prowlarr's (given in chat on 2026-12-04).** Claude puts them into `secrets.yml` as `radarr_password` and `sonarr_password` with `secrets.sh set` at build time. They are never written into the repo, the plan, the Nix store or memory. If the building session can't see that chat, it asks the owner again and never generates them.
- **API keys:** `radarr_api_key` and `sonarr_api_key`, generated at build time (32 lowercase hex characters). They reach each app through a sops-rendered environment file (`RADARR__AUTH__APIKEY`, `SONARR__AUTH__APIKEY`), as Prowlarr's does. The setup script, Recyclarr and Prowlarr read them from `/run/secrets`.
- **App config through the NixOS modules' `settings`:** log level `info`, updates off (Nix owns the version), analytics off.
- **Files and folders:**
  - The `radarr` and `sonarr` users join the `media` group with `UMask=0002`.
  - Root folders are `/srv/media/movies` and `/srv/media/tv`. Both apps start only once `/srv/media` is mounted (`RequiresMountsFor`).
- **The setup script (`radarr-setup.service`, `sonarr-setup.service`):** the same script and the same unit pattern as `prowlarr-setup`, but run on the host, not in `surf`. It runs after every app start, keeps state for secret hashes, adds or corrects only what's declared, and never deletes. It declares, per app:
  - **the login** (above);
  - **the qBittorrent download client:**
    - host `192.168.15.1`, port 8080, user `admin` with `qbittorrent_password`;
    - category `movies` for Radarr and `tv` for Sonarr, as labels only: everything is saved in `/srv/media/downloads`, qBittorrent's default path, so qBittorrent's config doesn't change (the same path inside and outside the namespace, so no path mapping is needed);
    - **Remove Completed on.** A torrent is removed once qBittorrent has stopped it after its 7 days of seeding (step 2). The hardlinked library file stays.
  - **the root folder;**
  - **media management:**
    - hardlinks instead of copies on;
    - **no recycle bin** (it would hold the space the cleanup frees);
    - importing extra files off;
    - setting permissions off (the group and umask handle them);
    - **minimum free space 10 GB** (`minimumFreeSpaceWhenImporting`), the roadmap's second guard below the 256 GB cap. It stops imports, not grabs: the image size stays the hard limit;
    - **unmonitor files deleted from disk** on (`autoUnmonitorPreviouslyDownloadedMovies`/`…Episodes`), so the step-10 cleanup, or a hand deletion, is never downloaded again;
  - **naming**, carried over from the old stack (plain names Jellyfin reads well):
    - movie folders `{Movie Title} ({Release Year})`;
    - episodes `{Series Title} - S{season:00}E{episode:00} - {Episode Title} {Quality Full}`;
    - season folders `Season {season}`;
    - renaming on.
- **Prowlarr → Radarr/Sonarr ("Applications", full sync):** added to the Prowlarr part of the declaration. Prowlarr at `http://192.168.15.1:9696`, the apps at `http://192.168.15.5:7878` and `:8989`, with their API keys. Prowlarr then creates and updates the indexers in both apps by itself; the script doesn't declare indexers there.
- **Sonarr "manual" behaviour:**
  - Sonarr's add-series dialog remembers its last choices in the browser, so the default can't be declared on the server. The owner chooses **Monitor: None** and leaves "search on add" unticked once; the browser keeps it.
  - Monitoring a season and pressing search downloads it. New episodes of monitored seasons come in through RSS.
  - Seerr (step 8) asks for specific seasons anyway.
  - **Known limit:** written down in the "Done when" check, not enforced by code.
- **Recyclarr (`services.recyclarr`):**
  - Three profiles per app from the preset's trash_id: **Original**, **Hindi**, **English** (renamed from "HD Bluray + WEB" / "WEB-1080p" and "Any language" on 2026-12-05), with the quality lists, minimum score, bans and language formats in "Decided"; TRaSH's quality sizes with every minimum 0 (Radarr instance-wide; Sonarr 5 per profile). Radarr's profile language is Any on all three (set by radarr-setup / radarr-profiles).
  - Our own formats live in the repo (`modules/arr.nix`, `ownFormats`); `/var/lib/recyclarr/settings.yml` (a link to the store) adds them as two local `custom-formats` providers, one per app.
  - A deploy that changes Recyclarr's configuration runs it at once: `recyclarr-on-change.service` (RemainAfterExit, restarted by its configuration) starts `recyclarr.service`. Before it, a rule change waited for the 05:00 run.
  - The add dialogs remember the last profile picked in the browser, so the server can't set a default. The owner picks "Original" once in each app. Radarr's and Sonarr's own built-in profiles stay (nothing is deleted).
  - Order: the apps start, then Recyclarr, then `radarr-setup` and `sonarr-setup` (they want it but don't require it, so a failed sync never stops them). The setup then fixes Radarr's profile language: Recyclarr 8.8.1 creates both profiles with language Original and can't change it, and `radarr-setup` sets them to Any (and `radarr-profiles`, run after each successful sync, in case the first sync failed and a later one created them). Recyclarr waits for network-online and for the apps to answer, and gives up after 15 min, so the setups never wait on it forever. Recyclarr also runs daily at 05:00, after the 03:00 backup and the 04:00 music upload. A failed run shows in `systemctl --failed`. The apps keep working with the last synced rules.
  - Recyclarr never deletes custom formats or profiles it doesn't manage. Its `delete_old_custom_formats` stays off.
  - Once Recyclarr has a clone of the guides, a failed fetch (GitHub down) syncs on the stale copy and succeeds: the rules keep working, and guide updates wait for the next successful fetch.
- **Memory caps:** Radarr and Sonarr `MemoryMax=1G` each, Recyclarr `512M`.
- **Backup:** `/var/lib/radarr` and `/var/lib/sonarr` (followed movies and shows, history) are covered by the nightly `/var/lib` backup. Recyclarr's state is a cache only.
- **New secrets** (in `secrets.example.yml` and `modules/secrets.nix`): `radarr_api_key`, `sonarr_api_key`, `radarr_password`, `sonarr_password`.

### Tests
- **VM test** (extending `tests/prowlarr.nix` or a new `tests/arr.nix`):
  - The setup services finish, and a second run changes nothing.
  - Both apps show the qBittorrent client (its own **Test** passes against the qBittorrent in `surf`), their root folder, and the declared media management and naming.
  - Prowlarr lists both apps and reaches them; each app's setup makes Prowlarr start an indexer sync. (The indexers appearing in the apps is checked on the laptop: see the notes below.)
  - Recyclarr, run against a pinned copy of the TRaSH Guides (the VM has no internet) plus our own formats, creates the three profiles per app, read back through the apps' APIs: minimum score -5000000; BR-DISK, Extras (and 3D in Radarr) -10000000 everywhere; "Language: Not Original" -10000000 in Original only; propers and repacks Do Not Prefer; the dub profiles' language formats and the group on top as their cutoff; nothing 2160p allowed; our formats with the right language IDs; minimum sizes 0 (Radarr's definitions, Sonarr's profiles). A switch that changes Recyclarr's settings runs it by itself (recyclarr-on-change).
  - The web pages answer from the LAN subnet only. The logins work and a wrong password is refused.
  - A file placed as a finished download is imported as a hardlink (link count 2).
- **Option checks** (`tests/arr-options.sh`):
  - the memory caps;
  - the ports, and that they're closed to the tunnel;
  - `RequiresMountsFor=/srv/media`;
  - the apps not in `surf`, but qBittorrent and Prowlarr still in it;
  - no store path holding a password or API key.

### Done when (on the laptop, after the owner says the transfer has finished)
1. Radarr (`:7878`) and Sonarr (`:8989`) open from the desktop with the `admin` login. Through the VPS tunnel they don't.
2. The setup services print `unchanged` on a second run, and Recyclarr's sync succeeds.
3. **Radarr:** adding *Sintel* (Blender, freely licensed) downloads it through qBittorrent. It's imported into `movies/Sintel (2010)/` as a hardlink (same inode as the copy in `/srv/media/downloads`: flat, the categories are labels only), and the torrent keeps seeding.
4. **Sonarr:** adding *Pioneer One* (a Creative Commons series) downloads nothing. Monitoring one episode and searching imports it into `tv/` as a hardlink.
5. Deleting a test file by hand unmonitors it, and nothing is downloaded again.

### Built and checked on the laptop (2026-12-05)
1. **Logins:** Radarr and Sonarr open from the desktop with the `admin` login; through the VPS tunnel they don't answer.
2. **Setups and Recyclarr:** both setups printed `unchanged` on a second run. Recyclarr's sync succeeded; after the profiles change, `recyclarr-on-change` ran it on its own at the deploy. Read back from the apps: three profiles per app (Original, Hindi, English) with the scores, cutoffs, language formats (Hindi 26 in Radarr, 27 in Sonarr) and sizes in "Decided"; nothing 2160p allowed; Radarr's profile language Any; propers and repacks Do Not Prefer.
3. **Radarr:** Sintel and The Odyssey (2026) downloaded through qBittorrent and were imported as hardlinks (same inode as the copy in `downloads/`, link count 2); the torrents keep seeding.
4. **Sonarr:** Breaking Bad replaced Pioneer One as the test show (owner). Adding it grabbed nothing until the show itself was monitored (see below). Season 5 was grabbed, then removed with its files at the owner's word; season 4 is downloading. **Open:** its hardlink import into `tv/Breaking Bad/Season 4/`, checked when the download ends.
5. **Deletion:** Sintel's imported file deleted by hand (2026-12-05); after a refresh Radarr recorded `movieFileDeleted`, unmonitored the film and queued nothing. The download copy stayed.
- Indexers in the apps: Radarr has Nyaa, The Pirate Bay and YTS; Sonarr has Nyaa and The Pirate Bay. 1337x, EZTV and RuTracker still fail Cloudflare (step 3), a separate task.
- Changes made during the build, review and first use:
  - **A title's own monitor must be on.** Adding a show with "monitor: none" leaves the series unmonitored, and Sonarr then refuses every release of it ("Series is not monitored"), even for monitored episodes. Found from Sonarr's debug log. Switch the show's monitor on before searching (an interactive search skips the check).
  - The Pirate Bay's test feed is its Movies/TV top-100 (`top100 = 1`): "All" held no TV, so Sonarr refused the indexer.
  - Sonarr also accepts Bluray-1080p (owner), then the loosened rules and the language profiles (owner, 2026-12-05; "Decided").
  - Recyclarr is a timer oneshot, which a deploy doesn't restart: `recyclarr-on-change` (restarted when its configuration or settings change) starts it.
  - A season pack named "[S04 Four Complete]" parsed as an unknown series; grabbed by hand with an override.
  - The live profiles were renamed by hand before the profiles deploy (Recyclarr can rename only one profile per shared preset in a sync), so the titles stayed put.
- **Known follow-ups:** the hardlink check for Breaking Bad S04; Recyclarr only re-runs on a configuration change, not on a Recyclarr package update (the daily 05:00 run covers it); Sonarr's SD minimum sizes stay its defaults.

### Notes from the design review
- **"Language: Not Original" exists for both apps (checked 2026-12-04):** TRaSH trash_id Radarr `d6e9318c875905d6cfb5bee961afcea9`, Sonarr `ae575f95ab639ba5d15f663bf019e3e8` (each app has its own ID; Sonarr's corrected at build time), default score -10000, a negated "Original" language condition. It is on the Radarr and Sonarr language tips pages. Per the guide, Radarr's profile language must be **Any** when language custom formats are used. The builder confirms the ID against the guide copy Recyclarr pulls.
- **First-deploy indexer-sync race (final review):** on the first deploy, `prowlarr-setup` (its declaration changed) adds the Radarr and Sonarr applications while the apps are still running their first-start migrations. Prowlarr's sync on add fails and it backs off; its scheduled sync is hours away. Handled: `radarr-setup` and `sonarr-setup` end every run with no failure by asking Prowlarr for an `ApplicationIndexerSync` (`POST /api/v1/command` at `http://192.168.15.1:9696`, Prowlarr's key from `/run/secrets`). It is informational, not a change (a second run still prints `unchanged`). If Prowlarr doesn't answer, the setup fails and retries like any other failed item.
- **"Indexers listed in the apps" is checked on the laptop, not in the VM:** the VM has no internet in `surf`, so every indexer fails its test and the apps refuse to save it. The VM test checks both directions of the wiring (Prowlarr reaches the apps, the apps call Prowlarr back) and that the setups make Prowlarr start a sync.
- **No push before the transfer ends (Claude's call):** a push to `main` is a deploy (comin), so the whole step waits for the owner's word, not only the checks on the laptop. Doc commits stay local until then.

### Left to the builder
- The API paths and payloads for Radarr 7 and Sonarr 5 (read from a fresh instance's schema endpoints), and how the script grows from Prowlarr's v1 to them.
- How Recyclarr 8 expresses a second, renamed profile from the same TRaSH template ("Any language").
- Where the pinned TRaSH Guides copy for the VM test comes from.
- Whether the NixOS modules' hardening for Radarr and Sonarr needs adjusting for `/srv/media`.

## Change: searching leaves the VPN (owner, 2026-12-05)

**Intent:** 1337x, EZTV and RuTracker never worked from Surfshark: Cloudflare showed its check to every Surfshark address and FlareSolverr timed out. The owner asked to take everything but qBittorrent out of the VPN so the searches work. Radarr and Sonarr were already outside it, so this moves Prowlarr and FlareSolverr.

**Evidence (2026-12-05, from the laptop's own connection, throwaway FlareSolverr on 127.0.0.1):**
- Excitel's DNS answers `1337x.to` and `eztvx.to` with its block page (`domain.block.excitel.in`). Cloudflare's and Quad9's resolvers answer them normally over plain DNS, and DNS-over-TLS (port 853) to both is reachable.
- With the real addresses, FlareSolverr loaded EZTV (16 s) and RuTracker (2 s) without Cloudflare even challenging. 1337x was cut every time (`ERR_CONNECTION_RESET`, 3 of 3) while plain curl reached its Cloudflare page: Excitel interferes with it, nothing we can fix. 1337x stays declared and keeps failing, as before.

**Decided (owner):** Prowlarr and FlareSolverr run on the host. qBittorrent (and slskd later) stay in `surf`: downloads never use the home connection. Accepted cost: tracker sites see the home IP when searching, and Excitel still sees which sites Prowlarr connects to (SNI) even with encrypted DNS.

**How (Claude's calls):**
- **Encrypted DNS for the whole laptop:** systemd-resolved with DNS-over-TLS strict (`DNSOverTLS = yes`) to Cloudflare (`1.1.1.1`, `1.0.0.1`, `cloudflare-dns.com`) and Quad9 (`9.9.9.9`, `dns.quad9.net`), no fallback servers. NetworkManager hands DNS to resolved and the Wi-Fi profile drops the router's DNS (`ipv4.dns` empty, `ignore-auto-dns` on IPv4 and IPv6), so Excitel's resolver is never asked. The `surf` namespace keeps Surfshark's DNS (VPN-Confinement's own resolv.conf). Per-service DNS was rejected: it would need its own resolver just for Prowlarr, and the router's DNS gains the laptop nothing.
- **Prowlarr** on the host, web page at `http://192.168.1.5:9696`, home network only (nftables rule like Radarr/Sonarr's). Its port mapping into `surf` goes away.
- **FlareSolverr** on the host, listening on `127.0.0.1:8191` only (`HOST=127.0.0.1`); Prowlarr's proxy stays `http://127.0.0.1:8191/`.
- **prowlarr-setup** runs on the host (same hardening; the comment about the namespace's kill switch goes).
- **Wiring:** Radarr and Sonarr reach Prowlarr at `http://127.0.0.1:9696`; Prowlarr's applications use `prowlarrUrl` `http://127.0.0.1:9696` and `baseUrl` `http://127.0.0.1:7878` / `:8989`. The namespace no longer needs to reach the host: `allowedEgress 192.168.15.5` and the `surf-br` firewall rule for 7878/8989 go. The host still reaches qBittorrent at `192.168.15.1:8080` (`allowedIngress 192.168.15.5`, declared in modules/qbittorrent.nix).
- **surf.service** no longer starts Prowlarr and FlareSolverr after it comes up; they start at boot like any service.

**Tests:** the option checks (prowlarr, arr, network) follow the new layout; the Prowlarr VM test checks the services are not confined, the page answers the LAN and not the outside, FlareSolverr answers only on 127.0.0.1; the Radarr/Sonarr VM test runs with the new addresses; the qBittorrent VPN test still shows the kill switch.

**Done when (on the laptop):** `resolvectl` shows DNS-over-TLS to the declared servers and `1337x.to` resolves to Cloudflare, not Excitel; Prowlarr's indexer tests pass for EZTV and RuTracker (login included); a search returns results from them; Radarr and Sonarr still see the indexers; qBittorrent's public IP is still Surfshark's.

**Built and checked on the laptop (2026-12-05):**
- `resolvectl`: DNS-over-TLS on, global servers Cloudflare (+ Quad9), no DNS on the Wi-Fi link; `1337x.to` resolves to Cloudflare (104.21.40.193), not Excitel's block page.
- Prowlarr's "test all": **all six indexers pass, 1337x included** (the throwaway test's connection resets did not recur through Prowlarr's own requests). A "Breaking Bad" search: 1337x 80, The Pirate Bay 100, EZTV 55, RuTracker 50, YTS 6 results.
- Radarr: 1337x, Nyaa, RuTracker, The Pirate Bay, YTS. Sonarr: 1337x, EZTV, Nyaa, RuTracker, The Pirate Bay. All point at `http://127.0.0.1:9696`, no duplicates. Sonarr's 1337x arrived on a second sync: the first ones overlapped during the switch (`UNIQUE constraint failed: Indexers.Name`), as the review predicted; it heals on the next sync.
- Prowlarr and FlareSolverr run without a network namespace; FlareSolverr listens on 127.0.0.1:8191 only; qBittorrent is still in `surf`.
- Before the deploy, DNS-over-TLS handshakes to 1.1.1.1, 1.0.0.1 and 9.9.9.9 verified from the laptop (review finding: strict DoT with no fallback means no DNS at all if port 853 were blocked, and the connectivity guard doesn't check DNS; LAN SSH by IP stays the way back).

## Step 9 addition: music upload to Drive (approved design, built in step 9)

- **One-way mirror (owner)** of `/srv/music/library` to `Drive:/Music` with rclone (`rclone sync`), using the same Google client and token as the backup.
- **Removed or replaced files** go to `Drive:/Music-removed/<date>/` (`--backup-dir`); dated folders older than 30 days are deleted. **(30 days: Claude's call)**
- **Never runs unless `/srv/music` is mounted** (`RequiresMountsFor` plus a check that `library/` exists): a missing image must never mirror as "delete everything".
- **When:** nightly at 04:00, an hour after the backup **(Claude's call)**; an upload after each Lidarr import is decided in step 9.
- The laptop is the only source: nothing added to Drive's Music folder comes back.

