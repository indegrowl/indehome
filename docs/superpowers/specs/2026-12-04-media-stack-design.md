# indehome media stack: roadmap

Date: 2026-12-04 · Status: roadmap agreed; step 1 proposed, not yet approved

Part of phase 3 ("Services") of [the indehome design](2026-12-03-indehome-design.md), started before phase 2 (external storage): media starts on the internal SSD inside a capped image (step 1) and moves to the enclosure later.

Items marked **(owner)** were decided by the owner. Items marked **(proposal)** or **(Claude's call)** are Claude's suggestions, open to correction.

## Intent

A fresh media stack on indehome that finds, downloads and serves movies, shows and music, built **one step at a time: each step planned, built and checked before the next starts. (owner)**

- **Nothing is copied from the old desktop stack (`../arr`, rootless Podman on bastion): no library, no config, no code. (owner)** Its credentials (Surfshark WireGuard key, RuTracker login) are reused, moved into `secrets.yml`. The desktop stack keeps running untouched until the owner switches it off.
- **Everything is declared. (owner)** Replacing the laptop must not mean setting the stack up again by hand.
- **Proper passwords. (owner)** No shared login across apps.

## Decided

- **Native NixOS services, not Podman. (owner)** NixOS 26.11 ships Sonarr, Radarr, Lidarr, Prowlarr, Jellyfin, Seerr, FlareSolverr, slskd, qBittorrent (5.3) and Recyclarr. Soularr is not in nixpkgs: packaged in this repo. **(checked 2026-12-04)**
- **Apps:** qBittorrent, Prowlarr, FlareSolverr, Sonarr, Radarr, Jellyfin, Seerr, Lidarr, slskd (Soulseek), Soularr. **(owner)**
- **VPN:** qBittorrent, Prowlarr, FlareSolverr and slskd run in a network namespace whose only exit is Surfshark's WireGuard (VPN-Confinement flake input), so a dropped VPN means no traffic, not leaked traffic. **(proposal)** Known limit: Surfshark has no port forwarding, so seeding and Soulseek transfers with other unconnectable peers are limited.
- **Secrets:** every app gets its own long random password and API key, in `secrets.yml`, set by the config, never typed into web pages. The owner keeps only their own Jellyfin login in Bitwarden. **(proposal)**
- **Memory:** each service gets a memory cap (8 GB laptop). **(proposal)**

### Access (owner)

| What | Where | Reachable by |
|---|---|---|
| Jellyfin | `https://jellyfin.indegrowl.com` | the internet (Jellyfin login) |
| Seerr | `https://seer.indegrowl.com` | the internet (signs in with Jellyfin accounts) |
| Sonarr, Radarr, Lidarr, Prowlarr, qBittorrent, slskd, FlareSolverr | `http://192.168.1.5:<port>` | home network only. **No Tailscale, no VPS. (owner)** |

- Caddy on the VPS serves the two public names with ordinary Let's Encrypt certificates and passes traffic through the WireGuard tunnel to `10.77.0.2`. The laptop accepts Jellyfin's and Seerr's ports only from `10.77.0.1`, admin ports only from `192.168.1.0/24`. **(proposal)**
- **The domain is `indegrowl.com` for now, to be replaced by a cheaper domain later. (owner)** It is one value in the config, kept in `secrets.yml`. Nothing is served on it today. Accepted consequence: the public names reveal the VPS's IP.
- The VPS is hardened in step 7, when it starts facing the internet: SSH keys only, firewall allowing only 80, 443, UDP 51820 and Tailscale. **(proposal, owner said "fine")**
- Away from home the admin pages are unreachable; SSH through the VPS still works for repairs.

### Declared vs restored (owner: declared; split: proposal)

**Declared in the repo**, rebuilt from scratch on any device: services, ports, folders, memory caps, VPN confinement, the VPS's Caddy config, all passwords and API keys, the wiring between apps (download client in Sonarr/Radarr/Lidarr, Prowlarr synced to them, FlareSolverr in Prowlarr, indexers including RuTracker, root folders, Lidarr to Soularr to slskd, Jellyfin libraries and admin account, Seerr linked to Jellyfin/Sonarr/Radarr with only the owner auto-approved), and quality rules.

**Restored from the Drive backup** (data, not setup): followed shows, movies and artists, requests, watch history, friends' Jellyfin accounts. `/var/lib` is already backed up nightly.

**How (Claude's call):** a setup step runs after every deploy and makes each app match the repo through its API; it only adds or corrects, never deletes data. A NixOS VM test boots the stack and checks the wiring, so a `nix flake update` that breaks an app's API fails before it reaches the laptop.

### Quality rules

- **Movies and TV (owner, carried over from the old stack):** 1080p only (Bluray, WEB-DL, WEBRip, HDTV), no 2160p. Prefer original-language English, then original-language Hindi, then English. x265 slightly preferred, AV1 avoided. If nothing meets the profile the request waits; profiles are never loosened. Declared through Recyclarr.
- **Music: lossy only. (owner)** Prefer MP3 320 / V0, accept AAC/Opus of similar quality; refuse lossless and 128 kbps or below. Soularr uses the same filter. If an album exists only in FLAC, it waits (no conversion). **(proposal)** About 100 MB per album.

### Storage and backups

- **Media lives under `/srv/media`, capped at 256 GB. (owner)** See step 1.
- **Music is backed up to Drive. (owner)** `/srv/media/music` joins the backup in step 10. Movies, TV and downloads are not backed up.
- Before music goes in, backups move off rclone's shared Google app to the owner's own OAuth client (step 9): the 2026-12-04 nightly backup already hit "Quota exceeded … requests per minute" on the shared app (it succeeded after retries).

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
| **1. Media storage** | Capped image, folder layout, shared group (below) | folders exist with the right owners; the cap holds; hardlinks work |
| **2. Surfshark + qBittorrent** | VPN-Confinement namespace with Surfshark's key from `secrets.yml`; qBittorrent inside it with its own password; web page on the LAN | qBittorrent's public IP is Surfshark's; with Surfshark down, nothing leaks |
| **3. Prowlarr + FlareSolverr** | Both inside the VPN namespace; indexers declared, RuTracker included | an indexer search returns results through the VPN |
| **4. Radarr + the setup step** | First declared wiring (qBittorrent, Prowlarr, root folder), Recyclarr quality rules, the VM test | VM test passes; a freely licensed Blender film downloads and is hardlinked into `movies/` |
| **5. Sonarr** | Same pattern as Radarr | a freely licensed episode is imported into `tv/` |
| **6. Jellyfin on the LAN** | Movies, Shows and Music libraries; owner's admin account; Quick Sync transcoding (UHD 620) | plays on a phone at home, transcoding on the GPU |
| **7. Jellyfin on the internet** | Caddy on the VPS for `jellyfin.indegrowl.com` through the tunnel; VPS hardening | plays on mobile data over HTTPS |

### After Jellyfin

| Step | What |
|---|---|
| **8. Seerr** | `seer.indegrowl.com`, Jellyfin sign-in, only the owner auto-approved |
| **9. Own Google OAuth client for backups** | Replaces rclone's shared app (consent screen "In production") before backups grow |
| **10. Music** | Lidarr + slskd + Soularr (packaged here), lossy only, `/srv/media/music` backed up, Symfonium through Jellyfin |
| **Maybe** | Pokémon Horizons sync, ported from the old stack (owner to decide) |

## Step 1: media storage (proposal, awaiting approval)

- **The cap:** a 256 GB ext4 disk image, `/srv/media.img`, on the internal SSD, mounted at `/srv/media`. Hard cap: when full, downloads fail and the root filesystem (433 GB free on 2026-12-04) keeps at least ~177 GB. One filesystem, so hardlinks between `downloads/` and the library folders work. The file is sparse and grows as media arrives; the loop mount passes discards, so the weekly `fstrim` gives deleted space back.
- **Second guard:** each *arr app's "minimum free space" setting (from step 4 on), so grabs stop before the image is full.
- **Layout:** `/srv/media/{downloads,movies,tv,music}`, group `media` (every app joins it), setgid directories so new files stay in the group, group-writable.
- **Later:** the enclosure is mounted at the same `/srv/media`; nothing else changes.
- **Backup:** `/srv` is already outside the backup paths, so the image is never uploaded.
- **Ruled out:** ext4 quotas on the root filesystem (enabling them needs the root partition unmounted, meaning a session at the laptop); shrinking the partition (same, and riskier); only the apps' own limits (soft; qBittorrent has none).
- **Done when:** the mount comes back after a reboot, the cap holds (a write past 256 GB fails, tested on a small image in the VM test), and a hardlink from `downloads/` into `movies/` works with the right group.
