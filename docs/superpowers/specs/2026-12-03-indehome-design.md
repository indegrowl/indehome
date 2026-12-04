# indehome design

Date: 2026-12-03 · Status: phase 1 built (2026-12-03); see "Built: what was learned" at the end of phase 1

Items marked **(owner)** were decided by the owner. Items marked **(proposal)** or **(Claude's call)** are Claude's suggestions; the owner approved them with the rest of phase 1 on 2026-12-03.

## Intent

Turn a spare laptop into an always-on home server. Later it will host media, photos, home automation, a wiki, and a game server. The whole machine is described by one Git repo, so that:

- replacing the laptop means installing NixOS from the repo, restoring `secrets.yml` and opening it with the key from Bitwarden, and restoring data from backup;
- updating the server means pushing a commit.

Work happens in phases. **Phase 1, the core system, is the only one being planned in detail now.**

## Phases

| Phase | What | Status |
|---|---|---|
| 1. Core system | NixOS on the internal SSD, LAN and tunnel access, security, headless laptop, backups of what exists | Approved, planning |
| 2. External storage | 2-bay USB enclosure, layout, backups of the data on it | Later |
| 3. Services | *arr stack, Jellyfin, Immich (a6700 photo dumps), Outline, Home Assistant (container, for HACS) | Later; earlier discussion recorded under "Later phases" |

The media stack (*arr, Jellyfin, Seerr, music) started on 2026-12-04, ahead of phase 2, on a capped image on the SSD: roadmap in [2026-12-04-media-stack-design.md](2026-12-04-media-stack-design.md).

## Decided

- **The repo is named `indehome`. It is public on GitHub and holds only the system and server configuration. (owner)** Everything private lives in `/home/home/data` on the laptop: secrets in the encrypted `secrets.yml` (including private details such as the VPS address), private notes as plain files next to it. **(owner)** The laptop's hostname becomes `indehome` too. **(owner)**
- **Deploy = push to GitHub; the laptop updates itself. (owner, changed 2026-12-03)** Remote: `git@github.com:indegrowl/indehome.git`. The owner types the sudo password once, for the first deploy from the desktop (`nixos-rebuild switch --target-host home@192.168.1.5 --sudo --ask-sudo-password`); that deploy installs a pull agent (comin **(proposal)**) which watches `main` and applies each new commit. From then on, a `git push` is the whole deploy.
- **GNOME is removed.** **(owner)**
- **NixOS**, with the system declared in one flake in this repo. **(owner)**
- **Backups go to Google Drive** on the owner's existing Google AI Pro plan (5 TB). No RAID. **(owner)**
- **Bitwarden (cloud, paid) is the password manager. (owner)** The owner trusts Google Drive and Bitwarden and pays for both. Recovery secrets (restic password, Drive authorization, SSH key, login password) live in Bitwarden, never only on the server; a printed copy at home is recommended. **(proposal)**
- **Recurring costs today (owner):** Google Drive (AI Pro), Bitwarden, Surfshark, the VPS. Phase 1 adds no new recurring cost.
- **No Tailscale.** **(owner)**
- **Remote access is only through a tunnel to the owner's existing VPS** (Arch Linux). **(owner)** Its address is a secret, kept in `secrets.yml`. The desktop already reaches the VPS over Tailscale; that stays (the "no Tailscale" rule is about the laptop).
- **LAN access from devices on the home network, by the laptop's local IP address.** **(owner)**
- **Phase 1 uses only the laptop's internal SSD.** **(owner)**
- **No installer is needed in phase 1** (the existing install is kept). The owner's Ventoy pendrive stays the recovery fallback: copy a NixOS ISO onto it, never reflash.

## Phase 1: core system

### Goals
- NixOS installed on the laptop from this repo, reproducibly.
- Reachable on the home network, and from anywhere through the VPS tunnel.
- Secure enough that being reachable from the internet is not a risk.
- Behaves like a server: no sleep, lid ignored, display off.
- Whatever needs keeping is backed up.

### Non-goals (phase 1)
- External drives, services, public websites.

### Anti-goals
- Any login on the laptop reachable directly from the internet. (Password login through the VPS hop is allowed: reaching it requires logging into the VPS first. Owner decision.)
- Secrets (keys, passwords) on GitHub in any form, encrypted or not, or unencrypted on disk.
- A server that does not come back by itself after a power cut or reboot.

### Installation
- **Keep the owner's existing NixOS install; no reinstall, stay on ext4 for now. (owner)** Everything is done over SSH. **The owner can sit at the laptop when asked, but wants that to happen once and briefly. (owner)** So the first deploy, which carries all the risky changes (GNOME removed, NVIDIA and screens off, firewall and SSH restrictions, declared users and password, pull agent and rollback), is done in **one planned session with the owner at the laptop**, ready to pick the previous generation in the boot menu if it goes wrong. After that session the laptop runs unattended and later changes rely on the automatic rollback. **(proposal for the order)** Before that session everything is prepared and checked from the desktop (the config builds, `secrets.yml` is in place), so the owner's time at the laptop is short.
- This repo's config replaces `/etc/nixos`, applied with `nixos-rebuild switch --target-host home@192.168.1.5` (run from the desktop; Nix runs there in a Podman container). The existing `hardware-configuration.nix` (ext4 root, vfat `/boot`, by UUID) is carried into the repo.
- Outside that one session nobody is at the console, so every switch must keep networking and SSH working: NetworkManager and the current Wi-Fi connection stay until a wired adapter is in place, and in the first session each change is tried with `nixos-rebuild test` (reverts on reboot) before `switch`. **(proposal)**
- The GNOME desktop is removed (frees RAM on an 8 GB machine). **(owner)**
- A btrfs reinstall can come later; until then backups read live files, and databases are dumped before the backup runs (phase 3).

### Hardware (owner, changed 2026-12-03)
The owner switched to a different laptop. Facts read from it over SSH (`home@192.168.1.5`):
- **ASUS ZenBook 14 UX434FL**, BIOS UX434FL.305 (2021), UEFI, Secure Boot off, TPM2 present.
- **Intel Core i5-8265U** (4 cores / 8 threads, 15 W), Intel UHD 620 graphics (Quick Sync: H.264/HEVC decode and encode, no AV1): this is what Jellyfin uses for hardware transcoding. The NVIDIA MX250 is **switched off completely (owner)** (no driver, PCI device removed at boot): it has no hardware video encoder, newer NVIDIA drivers have dropped its generation, and it costs power and heat in a thin laptop.
- **8 GB RAM** (soldered on this model). Tight for every planned service at once: phase 3 needs memory limits and choices (Immich machine learning and Postgres are the big ones; Minecraft was dropped on 2026-12-04, owner). zram swap on.
- **One NVMe SSD, 512 GB** (WD SN520).
- **Wi-Fi only** (Intel, `wlo1`); this model has no Ethernet port. **Wi-Fi until a USB Ethernet adapter arrives, then wired. (owner)** The Wi-Fi password goes into `secrets.yml`; the existing NetworkManager connection is kept until then so remote access never drops.
- **Battery: 67% of design capacity left, 546 cycles.** Linux supports a charge limit on it (`charge_control_end_threshold`, ASUS driver), currently 100.
- Currently runs a fresh NixOS 26.11 installed by the owner today (GNOME desktop, ext4, NetworkManager, OpenSSH, user `home`, hostname `nixos`). The home folder holds only defaults (128 MB).
- Checked over SSH (2026-12-03 evening): `/etc/nixos` is the stock generated config (GNOME, CUPS printing, PipeWire, Firefox, unfree allowed, firewall on by default, no swap). The desktop's key is in `home`'s `authorized_keys`; `sudo` needs the password. Wi-Fi on `wlo1`. Root is 468 GB with 9 GB used. The laptop dropped off the network for a while (most likely GNOME's idle suspend); this is what the "no sleep" items fix.

### Disk
- Internal SSD: stays as installed, **ext4** root plus EFI partition. **(owner)**
- **No disk encryption. (owner)** Accepted consequence: anyone holding the laptop or its SSD can read everything on it. Adding encryption later means reinstalling.

### Access
- **The VPS is the access point from outside; at home the laptop is reached by its local IP address, not a hostname. (owner)** The laptop needs a fixed local IP. **The router can't reserve one, so NixOS sets `192.168.1.5` on the declared Wi-Fi connection itself (gateway and DNS `192.168.1.1`, fallback DNS `1.1.1.1`). (owner, 2026-12-03)** Accepted risk: the router doesn't know the address is taken and could hand it to another device; the owner accesses the laptop through the VPS for now, which the tunnel keeps working either way.
- Deferred **(owner)**: automatic local-vs-tunnel switching (SSH `Match exec`, split DNS), a domain name, and home port forwarding instead of the VPS. Notes from the discussion: port forwarding needs a public (non-CGNAT) IP, ideally static, open ports 80/443, and NAT loopback on the router for the same name to work at home; otherwise split DNS.
- **Tunnel:** **WireGuard** between the laptop and the VPS. The laptop dials out and keeps it open, so it works behind the ISP's CGNAT; the VPS reaches the laptop on a private address (e.g. `10.77.0.2`). **(proposal)** Because the VPS address is a secret, the WireGuard endpoint is set at runtime from `secrets.yml` (e.g. a small unit running `wg set ... endpoint`), not written into the Nix config, which would put it in the public repo and the Nix store.
- VPS facts, checked 2026-12-03 **(read-only)**: WireGuard tools are not installed yet; `10.77.0.0/24` and UDP port 51820 are free; its only firewall rules are Tailscale's. Whether the hosting provider has its own firewall in front of it is not known: the owner checks the provider's panel and allows UDP 51820 if needed. The hop logs in as `root`, as the desktop does today.
- The home network is `192.168.1.0/24` (router `192.168.1.1`, desktop `192.168.1.4`, laptop `192.168.1.5`); SSH is allowed from that range and from `10.77.0.1`. **(Claude's call)**
- **From outside: hop through the VPS. (owner)** `ssh -J <user>@<vps> <user>@10.77.0.2`, saved as a host entry in the SSH config. The laptop's SSH accepts connections only from the home network and from the VPS's tunnel address; nothing on the internet reaches it directly.

### Security
- **SSH accepts either the key or a strong password. (owner)** The same password is used for `sudo` and the console. No root login; one allowed user; fail2ban bans repeated failures. The password must be long and random (stored in Bitwarden). Password login works on both paths, LAN and VPS hop. **(owner)** fail2ban never bans the VPS's tunnel address (10.77.0.1), because all outside connections arrive from it and one ban would lock out remote access entirely. **(Claude's call)**
- Firewall on, only SSH open; fail2ban. **(proposal)**
- **The VPS stays as it is for now. (owner)** Only the WireGuard endpoint is added there (run by the owner). Its current security settings are noted privately; hardening it is deferred, not dropped.

### Laptop as a server
- Lid close ignored; sleep, suspend and hibernate disabled. **(proposal)**
- **Both screens off for good. (owner)** This laptop has two: the main panel (`intel_backlight`) and the **ScreenPad** in the touchpad (`asus_screenpad`). At boot both backlights are set to 0 and powered down, and the console blanks after a minute. HDMI outputs still work if a monitor is plugged in for repairs.
- BIOS (owner, by hand): power on when AC returns; battery charge limit if available; Secure Boot off for now. **(proposal)**
- **Charge limit: supported on this laptop.** Cap at 80% **(proposal; 60% is kinder still)**, set by a small boot-time service in NixOS, because ASUS laptops can reset the limit to 100% on reboot. The battery is already worn (67%), so the cap matters more, not less.
- Battery as a UPS: shut down cleanly at about 10% (UPower, `PowerOff`, since sleep is disabled). **(proposal)**
- Heat: `thermald` on; keep the lid open or the laptop upright when possible. **(proposal)**
- If the BIOS has no "power on when AC returns", the laptop stays off after a cut long enough to drain it, until someone presses the button (or Wake-on-LAN from the router, if it supports it).

### Running it remotely (proposal)
- Wi-Fi power saving off (Intel Wi-Fi drops connections when dozing).
- The laptop keeps `192.168.1.5`, set in NixOS (the router can't reserve it).
- Every pushed commit is applied with `switch`, which also makes it the boot default. If a change cuts off SSH, nobody can reach the laptop to reboot it, so **each deploy must roll itself back if it breaks the connection.** **(owner wants deploy-rs-style automatic rollback)** With pull-based deploy there is no desktop session to confirm, so the laptop checks itself: after applying a commit, if it cannot reach the router and accept SSH on the home network within a few minutes, it switches back to the previous generation and stops applying that commit. **(proposal; exact mechanism left to the builder: comin's hooks, or a small watchdog unit)** Details **(Claude's call, after review)**: "healthy" means the router answers ping, sshd answers, and the firewall's SSH rule for the home network is in place. A generation counts as good only after 3 healthy checks in a row (3 minutes), so a probe during the switch itself can't approve it. Changes that only take effect at boot (kernel, initrd, udev) are judged after the next reboot: a generation that comes up unhealthy after booting into it is booted back to the last generation that was healthy after a boot. The cost: an outage of more than 5 minutes right after a reboot also triggers that. That direction is safe, because the older generation still works. Both known-good generations are kept from garbage collection. The check deliberately does not require the VPS: a VPS outage must not revert good deploys, and a broken tunnel still leaves the laptop reachable at home. **(Claude's call)** A power-button reboot plus picking the previous generation in the boot menu is the last resort.
- No unattended package updates: the owner runs `nix flake update` and pushes, weekly; the laptop picks it up like any other commit.
- journald capped at a few hundred MB.
- Nix runs on the desktop in a Podman container; Bazzite stays untouched.

### Storage layers and backups
Everything on the server belongs to one of five layers. **(owner: repo, secrets, config and data are all backed up to Drive; media is not. Paths: proposal)**

| Layer | What | Where it lives | Backup | After a failure |
|---|---|---|---|---|
| 1. Repo | NixOS config, scripts, this spec | GitHub (`indegrowl/indehome`), desktop clone, laptop checkout | GitHub, **and Google Drive (owner)** | clone it |
| 2. Secrets | `secrets.yml`, encrypted | `/home/home/data/secrets.yml` (never on GitHub) | Google Drive (already encrypted) | restore it; open it with the key from Bitwarden |
| 3. Config / state | what services remember: databases, library and watch history, Home Assistant setup, *arr lists | `/var/lib` | **Google Drive (owner)**, nightly | restore it, services carry on |
| 4. Data | irreplaceable: photos, documents | `/home/home/data` | **Google Drive (owner)** | restore it |
| 5. Media | movies, shows | `/srv/media` (capped image on the SSD, external drives from phase 2) | **none (owner)**: replaceable; **music (`/srv/media/music`) is the exception and is backed up (owner, 2026-12-04)** | re-download; layer 3 holds the list of what was there |

- **One backup store on Google Drive. (owner)** Only the owner can open the Drive account and will only touch the backup when something breaks, so the sensitive folder needs no separate store or second password.
- **`/home/home/data` is the one place for all sensitive data. (owner)** It does not exist yet; the build creates it.
- How **(proposal)**: restic, to Google Drive through restic's rclone backend; a nightly systemd timer declared in NixOS; no snapshot (ext4); databases are dumped first once there are any. Backed up: the repo checkout, `/home` (which includes `/home/home/data`) and `/var/lib`; `/srv/media` and caches are excluded. Retention 7 daily, 4 weekly, 12 monthly; monthly `restic check`.
- The restic password and the Drive authorization are in `secrets.yml` for the laptop's use, **and in Bitwarden**: a copy that only exists inside the backup cannot unlock the backup.
- Connecting restic to Google Drive needs one browser sign-in on the desktop (`rclone authorize "drive" <client_id> <client_secret>`). **Since 2026-12-04 this uses the owner's own Google Cloud OAuth client with full Drive access (owner)**, replacing rclone's shared, rate-limited app (media stack step 1b). Its consent screen must be "In production", or tokens expire after 7 days. The client ID and secret are in `secrets.yml` and Bitwarden; the token only in `secrets.yml` (a new sign-in makes a new one).
- After the first backup, one file is restored to prove it works.
- **No failure alerts for now. (owner)** Backup status is checked by hand (`systemctl status`/`journalctl` of the backup unit).

### Secrets
- **Secrets live in one encrypted file, `secrets.yml`, never on GitHub. (owner)** It sits at `/home/home/data/secrets.yml` on the laptop and is backed up to Drive with the rest of the data. This replaces both the earlier sops-in-the-repo plan and the `.env` idea.
- **It opens with either of two keys (owner):** the owner's key, stored in Bitwarden (to edit from the desktop and to recover), and the laptop's own SSH host key (so the laptop decrypts it at boot with nobody present). Accepted consequence: whoever holds the laptop itself can reach the secrets, which is already true without disk encryption.
- Tool **(Claude's call)**: sops with age keys, through sops-nix pointed at the file outside the repo (`validateSopsFiles = false`), so nothing secret enters GitHub or the Nix store. The laptop's age recipient comes from its existing SSH host key (`ssh-to-age`); the public recipients sit in `.sops.yaml` in the repo, which is not secret.
- Editing **(proposal)**: the owner edits with `sops` on the desktop and copies the file to the laptop over SSH (a small script in `scripts/`); the laptop picks it up on the next switch or reboot.
- The laptop's SSH host key stays as it is; its private half is copied into Bitwarden once so a rebuilt laptop can reuse it.
- Phase 1 values: the WireGuard private key, the login password hash, the restic password, the Drive (rclone) authorization, and the Wi-Fi network name and password. No GitHub key is needed: the repo is public, so the laptop pulls over HTTPS.
- Considered and not chosen: encrypted secrets in the GitHub repo (owner: no secrets on GitHub in any form); a plain `.env` (unencrypted on disk and in backups); the laptop fetching from Bitwarden Secrets Manager (needs a token on disk anyway, breaks boot if Bitwarden is unreachable).

### Built: what was learned (2026-12-03)

- First deploy: `nixos-rebuild test`, then `switch`, from the desktop with the owner's sudo password. comin then applied the same commit itself; it keeps its own boot profile (`/nix/var/nix/profiles/system-profiles/comin`) next to the normal one. Both are fine; the guard rolls back through the normal one.
- Rollback test: a pushed commit that disabled NetworkManager took the laptop offline about 30 seconds after the push; the guard rolled back about 6 minutes later and made the good build the boot default again. comin did not re-apply the broken commit; the next commit (the revert) deployed normally.
- After any network outage comin kept reusing a dead connection to GitHub and stopped fetching until restarted. Fixed **(Claude's call)**: a NetworkManager hook restarts comin whenever the uplink comes back (not while a switch is running), and the guard restarts it after its own rollback.
- After the Wi-Fi returns, the VPS tunnel recovers on its own within about 40 seconds.
- The BIOS has no "power on when AC returns" option. **(owner)** If the battery ever runs flat, the owner turns the laptop on by hand.
- The router does not answer IPv6 address (AAAA) DNS lookups; lookups wait for it to time out before using 1.1.1.1. Harmless for now.
- First backup: 1.4 MiB, about 3 minutes; restoring a file from Drive gave an identical copy.

## Open questions

None for phase 1.

## Later phases (recorded, not planned)

- **Services run as native NixOS modules where good**; Home Assistant in a container because the owner wants HACS. **(owner)**
- **Immich kept current** by overriding the nixpkgs package's version in this repo, bumped by a GitHub Action (`nix-update`) that opens PRs. **(owner, refined by proposal)**
- A tested restore from the Google Drive backup.
- **The owner's own projects already running on the VPS stay there, untouched, and are out of scope. (owner)** This server does not change, host or back them up.
- **Surfshark (owner already pays)** is the natural VPN for the torrent client: its WireGuard config, confined to qBittorrent with VPN-Confinement, as a `secrets.yml` value. **(proposal)**
- **Plex maybe later (owner)**, alongside or instead of Jellyfin; it would run natively too.
- Still open from earlier: who uses it at home and on which devices; Home Assistant USB radios; where existing photos live; amount of irreplaceable data; two independent disks vs mirror.
