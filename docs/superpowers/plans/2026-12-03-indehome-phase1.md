# indehome Phase 1 (Core System) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Turn the owner's ZenBook (`home@192.168.1.5`, NixOS 26.11) into the headless, self-updating, backed-up server `indehome`, declared by one public flake.

**Architecture:** One flake, `nixosConfigurations.indehome`, split into small modules by concern. Secrets come from an encrypted `secrets.yml` that lives only on the laptop (`/home/home/data`), read by sops-nix. The first deploy is pushed once from the desktop while the owner sits at the laptop. After that, comin pulls `main` from GitHub, and a small "connectivity guard" rolls back any generation that loses the home network.

**Tech Stack:** NixOS 26.11 flake, sops-nix (age), comin, WireGuard (kernel module and `wg`), nftables firewall, fail2ban, restic with rclone (Google Drive), UPower, thermald. Nix on the desktop runs in a Podman container (`docker.io/nixos/nix`).

**Spec:** `docs/superpowers/specs/2026-12-03-indehome-design.md`. Read it before any task.

## Global Constraints

- **The repo is public.** Nothing secret or private is ever committed or written into a `.nix` file. That includes the VPS address, the Wi-Fi name and password, keys and password hashes. Private values only enter the system at runtime from `secrets.yml`, through sops-nix secrets and templates.
- `secrets.yml` lives at `/home/home/data/secrets.yml` on the laptop and never in the repo. `secrets.yml`, `private/` and `.env` are in `.gitignore`.
- `secrets.yml` opens with two age recipients: the owner's key (private half in Bitwarden) and the laptop's SSH host key `ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIDNagynr32libgvFbHiJlUPdX0WNR9rxkJk+RTpq6xJw`, converted with `ssh-to-age`.
- Hostname `indehome`. User `home`. `system.stateVersion = "26.11"` (never change it).
- Home network `192.168.1.0/24`: router `192.168.1.1`, desktop `192.168.1.4`, laptop `192.168.1.5` (kept by a router DHCP reservation, not static config). Wi-Fi interface `wlo1`.
- Tunnel: laptop `10.77.0.2/24`, VPS `10.77.0.1`, VPS port UDP `51820`. The laptop dials out and opens no listening port.
- SSH accepts connections only from `192.168.1.0/24` and `10.77.0.1`. Key or password login. No root login. `AllowUsers home`. fail2ban never bans `10.77.0.1`.
- **SSH key login must never depend on `secrets.yml`.** The desktop's public key is declared in the repo. The installer's NetworkManager connection in `/etc/NetworkManager/system-connections` is left in place.
- Nothing is applied to the laptop before Task 9. Until then all work is on the desktop. The VPS is only touched by the owner.
- Backups: restic to Google Drive through rclone. Paths `/home` and `/var/lib`. Nightly. Retention `--keep-daily 7 --keep-weekly 4 --keep-monthly 12`. Monthly `restic check`. No alerts.
- Charge cap 80%. Power off at 10% battery. Lid ignored. No sleep, suspend or hibernate. Both backlights (`intel_backlight`, `asus_screenpad`) off. Console blank after 60 s. NVIDIA MX250 removed from the PCI bus at boot.
- Bazzite on the desktop stays untouched. All Nix commands run through `scripts/nix.sh`.

## Review Focus

1. **Power cut right after a deploy:** the laptop boots the newest generation by itself. If that generation can't reach the network, the guard still rolls back after boot. Covered by the guard test `boot_into_unconfirmed_generation_rolls_back` (Task 6).
2. **A private value leaking into the public repo or the Nix store,** for example the VPS IP or Wi-Fi SSID typed into a module. `scripts/check-public.sh` decrypts `secrets.yml` and fails if any value appears in tracked files or in the built system closure. It runs before every push (Task 8).
3. **The desktop or the VPS hop locked out by the firewall or fail2ban.** The VM test `ssh-firewall` checks that a LAN client and `10.77.0.1` connect while another address is refused, and that the fail2ban ignore list contains `10.77.0.1` (Task 3).
4. **A short Wi-Fi or router outage on an already confirmed generation must not roll anything back.** Guard test `confirmed_generation_never_rolls_back` (Task 6).
5. **`secrets.yml` missing or undecryptable must not lock out SSH.** The VM test boots with no secrets file and logs in with the key (Task 3).

---

## File Structure

| Path | Responsibility |
|---|---|
| `flake.nix`, `flake.lock` | Inputs (nixpkgs `nixos-26.11`, sops-nix, comin), `nixosConfigurations.indehome`, `checks` |
| `hosts/indehome/default.nix` | Imports the modules below and sets per-host values |
| `hosts/indehome/hardware-configuration.nix` | Copied verbatim from the laptop's `/etc/nixos` |
| `modules/base.nix` | Hostname, locale and time zone, user `home`, nix settings, zram, journald, removes desktop packages |
| `modules/secrets.nix` | sops-nix: file location, age key source, list of secrets |
| `modules/network.nix` | NetworkManager, Wi-Fi profile from secrets, powersave off, nftables firewall, OpenSSH, fail2ban |
| `modules/wireguard.nix` | `wg0` interface, runtime endpoint unit |
| `modules/laptop-server.nix` | Lid, sleep, backlights, console blank, NVIDIA removal, charge cap, UPower, thermald |
| `modules/deploy.nix` | comin and the connectivity guard service and timer |
| `modules/backup.nix` | restic with rclone to Drive, monthly check |
| `pkgs/connectivity-guard.sh` | Guard logic (pure shell, every dependency injectable) |
| `tests/connectivity-guard.sh` | Shell unit tests for the guard |
| `tests/ssh-firewall.nix` | NixOS VM test: firewall, fail2ban, SSH without secrets |
| `.sops.yaml` | Public age recipients and the creation rule for `secrets.yml` |
| `secrets.example.yml` | Secret names with empty values (committed) |
| `scripts/nix.sh` | Runs a command in the Podman Nix container |
| `scripts/secrets.sh` | `init` / `edit`: works on the laptop's `secrets.yml` through a temporary copy |
| `scripts/check-public.sh` | Leak check, run before every push |
| `scripts/push-ssh-key.sh` | Exists already; unchanged |
| `docs/vps-wireguard.md` | Owner's steps for the Arch VPS side (no addresses in it) |

**Secret names**, used everywhere and listed in `secrets.example.yml`:

`wifi_ssid`, `wifi_psk`, `home_password_hash`, `wg_private_key`, `wg_endpoint` (`<vps-ip>:51820`), `restic_password`, `rclone_client_id`, `rclone_client_secret`, `rclone_token`.

---

### Task 1: Repo, Nix container, minimal flake

**Files:**
- Create: `.gitignore` (exists: add `result*`, `secrets.yml`), `scripts/nix.sh`, `flake.nix`, `hosts/indehome/default.nix`, `hosts/indehome/hardware-configuration.nix`, `modules/base.nix`

**Interfaces:**
- Produces: `scripts/nix.sh <cmd...>` runs `<cmd>` in the container with the repo at `/repo` as the working directory. It provides host networking, `/dev/kvm`, `~/.ssh` read-only at `/root/.ssh`, `~/.config/sops/age` at `/root/.config/sops/age`, flakes enabled, and the named volume `indehome-nix` mounted on `/nix`. Every later task runs Nix only through it.
- Produces: the flake output `nixosConfigurations.indehome`. Each later module is added to `hosts/indehome/default.nix` `imports`.

- [x] **Step 1:** `git init -b main` in the repo. Then run `scripts/nix.sh nix --version`. Expected: it prints `nix (Nix) 2.x`. The first run copies the image's `/nix` into the volume.
- [x] **Step 2:** Copy `/etc/nixos/hardware-configuration.nix` from the laptop over `ssh home@192.168.1.5` (read-only) into `hosts/indehome/`, unchanged.
- [x] **Step 3:** Write `flake.nix`:
  - inputs: `nixpkgs` = `github:NixOS/nixpkgs/nixos-26.11`; `sops-nix` and `comin`, both following nixpkgs;
  - output: `nixosConfigurations.indehome` (x86_64-linux), importing `hosts/indehome`.

  Write `modules/base.nix` from the laptop's current `configuration.nix`, keeping:
  - systemd-boot, `Asia/Kolkata`, `en_IN` locales;
  - `allowUnfree`;
  - user `home` with `wheel` and `networkmanager`, and `openssh.authorizedKeys.keys` = the desktop's `~/.ssh/id_ed25519.pub`.

  Dropping: GDM, GNOME, CUPS, PipeWire, rtkit, Firefox and the xkb block.

  Adding:
  - `networking.hostName = "indehome"`;
  - `zramSwap.enable`;
  - journald `SystemMaxUse=300M`;
  - nix `experimental-features = nix-command flakes`, weekly GC of generations older than 30 days;
  - `environment.systemPackages`: git, vim, htop, wireguard-tools, restic, rclone, sops.

  Leave the password out (Task 2).
- [x] **Step 4:** Run `scripts/nix.sh nix build .#nixosConfigurations.indehome.config.system.build.toplevel`. Expected: the build succeeds. Then run `nix eval .#nixosConfigurations.indehome.config.services.xserver.desktopManager.gnome.enable`. Expected: `false`.
- [x] **Step 5:** Commit: `feat: minimal indehome flake from the installed config`.

### Task 2: Secrets plumbing

**Files:**
- Create: `.sops.yaml`, `secrets.example.yml`, `modules/secrets.nix`, `scripts/secrets.sh`

**Interfaces:**
- Consumes: `scripts/nix.sh`.
- Produces: `config.sops.secrets.<name>.path` for every name in the secret list. `sops.secrets.home_password_hash.neededForUsers = true`. Other modules use these paths, or `sops.templates`, and never the values.
- Produces: `scripts/secrets.sh init` and `scripts/secrets.sh edit`.

- [x] **Step 1: Owner key.**
  - Run `scripts/nix.sh nix shell nixpkgs#age -c age-keygen -o /root/.config/sops/age/keys.txt` (persisted on the desktop at `~/.config/sops/age/keys.txt`).
  - **Owner:** stores the file's contents in Bitwarden as "indehome age key".
- [x] **Step 2:** Write `.sops.yaml`. It has one creation rule, `path_regex: secrets\.yml$`, with two age recipients: the owner's public key from step 1 and `ssh-to-age` of the laptop host key in Global Constraints.
- [x] **Step 3:** Write `modules/secrets.nix`:
  - `sops.defaultSopsFile = "/home/home/data/secrets.yml"` (a string, not a path);
  - `sops.validateSopsFiles = false`;
  - `sops.age.sshKeyPaths = [ "/etc/ssh/ssh_host_ed25519_key" ]`;
  - one `sops.secrets.<name>` per secret name;
  - `users.mutableUsers = false`;
  - `users.users.home.hashedPasswordFile = config.sops.secrets.home_password_hash.path`.
- [x] **Step 4:** Write `scripts/secrets.sh`:
  - `init` creates `/home/home/data` on the laptop (mode 0700, owner `home`) and uploads a new encrypted file built from `secrets.example.yml`.
  - `edit` copies the laptop's file into a `mktemp -d` folder as `secrets.yml`, runs `sops --config "$REPO/.sops.yaml" edit` on it in the container, copies it back with mode 0600, and deletes the temporary folder on exit (`trap`).
  - Neither command writes a decrypted file to disk.
- [x] **Step 5:** Verify:
  - `scripts/nix.sh nix build .#nixosConfigurations.indehome.config.system.build.toplevel` succeeds.
  - `scripts/nix.sh nix eval --raw .#nixosConfigurations.indehome.config.sops.defaultSopsFile` prints `/home/home/data/secrets.yml`.
  - `git status` shows no `secrets.yml`.
- [x] **Step 6:** Commit: `feat: sops-nix reading secrets.yml from /home/home/data`.

### Task 3: Network, SSH, firewall, fail2ban

**Files:**
- Create: `modules/network.nix`, `tests/ssh-firewall.nix`
- Modify: `flake.nix` (`checks.x86_64-linux.ssh-firewall`)

**Interfaces:**
- Consumes: `sops.secrets.wifi_ssid`, `sops.secrets.wifi_psk`.
- Produces: the nftables firewall with SSH limited to `192.168.1.0/24` and `10.77.0.1`. Task 4 relies on the WireGuard interface being covered by the same rule.

- [x] **Step 1: Write the failing VM test** `tests/ssh-firewall.nix`. Use `pkgs.testers.runNixOSTest` with three nodes:
  - `server`: imports the sops-nix module, `modules/base.nix`, `modules/secrets.nix` and `modules/network.nix`, with its address forced to `192.168.1.5/24` on the test VLAN and no `secrets.yml` present;
  - `lan`: `192.168.1.4/24`;
  - `outside`: `192.168.1.50/24`, with the allowed range overridden for the test to `192.168.1.0/28` so `.50` counts as outside.

  Assertions in the test script:
  ```python
  server.wait_for_unit("sshd.service")
  lan.succeed("ssh -o BatchMode=yes -o StrictHostKeyChecking=no -i /root/key home@192.168.1.5 true")   # key login, no secrets file
  outside.fail("timeout 5 bash -c '</dev/tcp/192.168.1.5/22'")
  server.succeed("grep -q '10.77.0.1' /etc/fail2ban/jail.local")
  server.succeed("sshd -T | grep -q '^permitrootlogin no'")
  server.succeed("sshd -T | grep -qi '^allowusers home'")
  ```
  The allowed source ranges come from one option, `indehome.ssh.allowedSources` (default `[ "192.168.1.0/24" "10.77.0.1" ]`), declared in `modules/network.nix`. That option is what lets the test override the range. The test key pair is generated in the test, and its public half is added to `home`'s authorized keys in the test only.
- [x] **Step 2:** Run `scripts/nix.sh nix build .#checks.x86_64-linux.ssh-firewall -L`. Expected: FAIL, because `modules/network.nix` doesn't exist yet.
- [x] **Step 3:** Write `modules/network.nix`:
  - `networking.networkmanager.enable`, `wifi.powersave = false`;
  - `ensureProfiles` profile `indehome-wifi` with `ssid = "$WIFI_SSID"` and `psk = "$WIFI_PSK"`, filled from a `sops.templates."wifi.env"` used as `ensureProfiles.environmentFiles`, `autoconnect-priority = 10`;
  - `networking.nftables.enable`, firewall on, `services.openssh.openFirewall = false`;
  - an `extraInputRules` line accepting TCP 22 from each of `indehome.ssh.allowedSources`;
  - OpenSSH: `PermitRootLogin = "no"`, `PasswordAuthentication = true`, `KbdInteractiveAuthentication = false`, `AllowUsers = [ "home" ]`;
  - `services.fail2ban.enable` with `ignoreIP = [ "127.0.0.1/8" "10.77.0.1" ]`.
- [x] **Step 4:** Run the check again. Expected: PASS.
- [x] **Step 5:** Commit: `feat: firewalled SSH, fail2ban, declarative Wi-Fi from secrets`.

### Task 4: WireGuard tunnel to the VPS

**Files:**
- Create: `modules/wireguard.nix`, `docs/vps-wireguard.md`

**Interfaces:**
- Consumes: `sops.secrets.wg_private_key`, `sops.secrets.wg_endpoint`.
- Produces: interface `wg0` at `10.77.0.2/24`, and the systemd unit `wg-endpoint.service`.

- [x] **Step 1:** Write `modules/wireguard.nix`:
  - `networking.wireguard.interfaces.wg0`: `ips = [ "10.77.0.2/24" ]`, `privateKeyFile` = the secret path, and no `listenPort`;
  - one peer: `publicKey` = the VPS's WireGuard public key (public; declared as option `indehome.wireguard.vpsPublicKey`, set in `hosts/indehome/default.nix`; until Task 9 step 2 it holds the valid-format dummy `AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=`, so builds pass and the missing handshake in Task 10 is what catches a forgotten swap), `allowedIPs = [ "10.77.0.1/32" ]`, `persistentKeepalive = 25`, and no `endpoint`.

  Add `wg-endpoint.service`, a oneshot that:
  - runs after `wireguard-wg0.service` and `network-online.target`;
  - runs `wg set wg0 peer <vps-pubkey> endpoint "$(cat <wg_endpoint path>)" persistent-keepalive 25`;
  - is `wantedBy multi-user.target`, with `Restart=on-failure` and `RestartSec=30`.
- [x] **Step 2:** Write `docs/vps-wireguard.md`, the owner's steps on Arch:
  - `pacman -S wireguard-tools`;
  - `wg genkey`, then write `/etc/wireguard/wg0.conf` with `Address = 10.77.0.1/24`, `ListenPort = 51820`, and a peer with the laptop's public key and `AllowedIPs = 10.77.0.2/32`;
  - `systemctl enable --now wg-quick@wg0`;
  - allow UDP 51820 in the hosting provider's panel firewall if it has one;
  - an `~/.ssh/config` host entry `indehome-remote` using `ProxyJump root@<vps>` and `HostName 10.77.0.2`.

  The file has no addresses. The VPS address is written as `<vps>`.
- [x] **Step 3:** Verify: the toplevel builds, and `scripts/nix.sh nix eval .#nixosConfigurations.indehome.config.networking.wireguard.interfaces.wg0.ips` prints `[ "10.77.0.2/24" ]`.
- [x] **Step 4:** Commit: `feat: WireGuard wg0 with runtime endpoint; VPS steps doc`.

### Task 5: Laptop behaves as a server

**Files:**
- Create: `modules/laptop-server.nix`

- [x] **Step 1:** Write `modules/laptop-server.nix`:
  - **Lid:** logind ignores the lid on battery, on AC and when docked (`HandleLidSwitch`, `HandleLidSwitchExternalPower`, `HandleLidSwitchDocked` = `ignore`).
  - **No sleep:** `systemd.targets` `sleep`, `suspend`, `hibernate` and `hybrid-sleep` have `enable = false`.
  - **Console:** `boot.kernelParams = [ "consoleblank=60" ]`.
  - **Backlights:** a oneshot `backlights-off` (after `systemd-backlight@*` / `multi-user.target`) writes `0` to `brightness` and `4` to `bl_power` for each of `/sys/class/backlight/intel_backlight` and `/sys/class/backlight/asus_screenpad`, skipping any that are missing.
  - **NVIDIA:** `boot.blacklistedKernelModules = [ "nouveau" "nvidia" ]`, plus a udev rule that removes PCI vendor `0x10de` devices on add.
  - **Charge cap:** a oneshot `battery-charge-cap` writes `80` to `/sys/class/power_supply/BAT0/charge_control_end_threshold` at boot.
  - **UPower:** `services.upower` with `usePercentageForPolicy = true`, `percentageCritical = 12`, `percentageAction = 10`, `criticalPowerAction = "PowerOff"`.
  - **Heat:** `services.thermald.enable`.
- [x] **Step 2:** Verify:
  - the toplevel builds;
  - `nix eval …services.logind.settings.Login.HandleLidSwitch` prints `"ignore"`.
  - `…systemd.targets.suspend.enable` prints `false`.
  - `…services.upower.criticalPowerAction` prints `"PowerOff"`.
- [x] **Step 3:** Commit: `feat: headless laptop server behaviour`.

### Task 6: Connectivity guard and comin

**Files:**
- Create: `pkgs/connectivity-guard.sh`, `tests/connectivity-guard.sh`, `modules/deploy.nix`
- Modify: `flake.nix` (`checks.x86_64-linux.connectivity-guard`, which runs the shell tests with bash, coreutils and shellcheck)

**Interfaces:**
- Produces: `connectivity-guard`, a script that reads only these environment variables:
  - `GUARD_STATE_DIR` (default `/var/lib/connectivity-guard`)
  - `GUARD_CURRENT` (default `/run/current-system`)
  - `GUARD_HEALTH_CMD`: exits 0 if healthy
  - `GUARD_ROLLBACK_CMD`: called with the good store path as `$1`
  - `GUARD_GRACE` (seconds, default `300`)
  - `GUARD_NOW` (epoch, default `date +%s`)

**Algorithm** (one run, triggered by a timer every 60 s and once at boot):
```
current = realpath(GUARD_CURRENT)
good    = contents of STATE/good, or empty
if healthy:        write current to STATE/good; remove STATE/pending-since; exit 0
if good is empty:  exit 0                                     # nothing known-good to go back to
if current == good: remove STATE/pending-since; exit 0          # confirmed generation: outages never roll back
if no STATE/pending-since: write NOW to it; exit 0
if NOW - pending-since >= GRACE:
    log "rolling back to $good"; GUARD_ROLLBACK_CMD "$good"; remove STATE/pending-since; exit 0
```

- [x] **Step 1: Write the failing tests** in `tests/connectivity-guard.sh`. Each case uses a fresh temporary state directory, fake store paths made as directories, `GUARD_HEALTH_CMD` set to `true` or `false`, and a `GUARD_ROLLBACK_CMD` that records its argument to a file:
  - `healthy_records_good`: healthy run → `STATE/good` = current.
  - `confirmed_generation_never_rolls_back`: good = current, unhealthy, then NOW + 10 000 → no rollback recorded, `pending-since` absent.
  - `new_generation_unhealthy_waits_grace`: good = A, current = B, unhealthy at t = 0 and again at t = 299 → no rollback.
  - `new_generation_unhealthy_rolls_back`: same, but the second run is at t = 300 → rollback recorded with argument A.
  - `new_generation_recovers`: unhealthy at t = 0, healthy at t = 60 → good = B, no rollback, `pending-since` absent.
  - `no_good_known_does_nothing`: no good file, unhealthy → no rollback, no state written.
  - `boot_into_unconfirmed_generation_rolls_back`: good = A, current = B, `pending-since` older than GRACE (left from before the reboot), unhealthy → rollback to A.
- [x] **Step 2:** Run `scripts/nix.sh nix build .#checks.x86_64-linux.connectivity-guard -L`. Expected: FAIL, because the script doesn't exist yet.
- [x] **Step 3:** Implement `pkgs/connectivity-guard.sh` exactly as the algorithm above.
- [x] **Step 4:** Run the check. Expected: all seven cases pass, and shellcheck is clean.
- [x] **Step 5:** Write `modules/deploy.nix`.
  - **comin:** `services.comin.enable` with remote `origin` = `https://github.com/indegrowl/indehome.git`, branch `main`.
  - **Guard service:** `connectivity-guard.service` (oneshot, root), plus a timer with `OnBootSec=2min` and `OnUnitActiveSec=60s`, and `StateDirectory=connectivity-guard`.
  - **`GUARD_HEALTH_CMD`:** `ping -c1 -W3 192.168.1.1 && ssh-keyscan -T 5 127.0.0.1 >/dev/null`.
  - **`GUARD_ROLLBACK_CMD`:** a small wrapper that runs `nix-env -p /nix/var/nix/profiles/system --set "$1"`, then `"$1"/bin/switch-to-configuration switch`.
- [x] **Step 6:** Verify: `nix eval …services.comin.enable` prints `true`, and `…systemd.timers.connectivity-guard.timerConfig.OnUnitActiveSec` prints `"60s"`.
- [x] **Step 7:** Commit: `feat: comin pull deploy with connectivity-guard rollback`.

### Task 7: Backups to Google Drive

**Files:**
- Create: `modules/backup.nix`

**Interfaces:**
- Consumes: `restic_password`, `rclone_client_id`, `rclone_client_secret`, `rclone_token`.
- Produces: `restic-backups-drive.service` / `.timer` and `restic-check-drive.service` / `.timer`.

- [x] **Step 1:** Write `modules/backup.nix`.
  - **rclone config:** `sops.templates."rclone.conf"` defines a remote `gdrive` (`type = drive`, `scope = drive.file`, `client_id`, `client_secret`, `token` from the secrets).
  - **Backup job:** `services.restic.backups.drive` with:
    - `repository = "rclone:gdrive:indehome-backup"`, `initialize = true`;
    - `passwordFile` = the secret path, `rcloneConfigFile` = the template path;
    - `paths = [ "/home" "/var/lib" ]`;
    - `exclude = [ "/home/*/.cache" "/var/lib/systemd/coredump" "/var/lib/docker" "/var/cache" ]`;
    - `timerConfig = { OnCalendar = "03:00"; Persistent = true; RandomizedDelaySec = "15m"; }`;
    - `pruneOpts` = the retention from Global Constraints.
  - **Monthly check:** `restic-check-drive` service and timer, `OnCalendar = "monthly"`, `Persistent = true`, running `restic check` with the same repository, password and rclone config.
- [x] **Step 2:** Verify: `nix eval …services.restic.backups.drive.paths` prints `[ "/home" "/var/lib" ]`, and `…pruneOpts` matches the retention.
- [x] **Step 3:** Commit: `feat: nightly restic backup to Google Drive, monthly check`.

### Task 8: Leak check and first push to GitHub

**Files:**
- Create: `scripts/check-public.sh`

- [x] **Step 1:** Write `scripts/check-public.sh`. It:
  1. decrypts the laptop's `secrets.yml` into memory, using the same temporary-copy approach as `secrets.sh`;
  2. takes every value at least 6 characters long, plus the VPS IP (the host part of `wg_endpoint`);
  3. fails if any of them appears in `git ls-files -z | xargs -0 grep -F`, or in the built system's generated configuration (`grep -RF` over `<toplevel>/etc`, following symlinks, which covers `/etc` files and systemd units);
  4. on failure, prints only the secret's **name**, never its value.
- [x] **Step 2:** Test it. Temporarily add the Wi-Fi SSID to a scratch tracked file and run the script. Expected: it exits non-zero and names `wifi_ssid`. Remove the line, run again. Expected: it exits 0.
- [x] **Step 3:** `git remote add origin git@github.com:indegrowl/indehome.git`. Run `scripts/check-public.sh`, then `git push -u origin main`.
- [x] **Step 4:** Commit and push: `chore: leak check before push`.

### Task 9: Owner preparation (before the session)

Not code. Claude prepares and the owner does each item. Tick each one when the owner confirms.

- [x] **Step 1: Bitwarden.** Generate a 24+ character random password for `home` and store it there. Also store:
  - the `mkpasswd -m yescrypt` hash of that password (it goes into `secrets.yml`);
  - the laptop's `/etc/ssh/ssh_host_ed25519_key` (private half, read once over SSH with sudo, done by the owner).

  The age key is already in Bitwarden from Task 2.
- [x] **Step 2: WireGuard.**
  - Generate the laptop's key pair in the container. The private key goes into `secrets.yml`, the public key goes to the owner.
  - The owner follows `docs/vps-wireguard.md` on the VPS and reports the VPS public key.
  - Set `indehome.wireguard.vpsPublicKey` in `hosts/indehome/default.nix` to that key, then build. Expected: the toplevel builds.
- [x] **Step 3: Google Drive.**
  - **For now rclone's own Google app is used (owner, 2026-12-03):** the owner runs `rclone authorize "drive" <base64 of {"scope":"drive.file"}>` on the desktop and signs in in the browser. `rclone_client_id` and `rclone_client_secret` stay empty.
  - The token goes into `secrets.yml`, and into Bitwarden too.
  - Later, when switching to the owner's own client: create a Google Cloud OAuth client (desktop app, Drive API on), set its consent screen to **In production** (tokens from a "Testing" client expire after 7 days), authorize again with `<client_id> <client_secret>`, and put all three values in `secrets.yml`.
- [x] **Step 4: Router and BIOS.**
  - ~~DHCP reservation~~: the router can't do it, so `modules/network.nix` sets `192.168.1.5` statically (owner, 2026-12-03).
  - The owner checks the BIOS for "restore on AC power loss". The BIOS step is done during the session.
- [x] **Step 5: Write `secrets.yml`.**
  - Run `scripts/secrets.sh init`, then `scripts/secrets.sh edit` to fill all nine values.
  - Generate `restic_password` (32+ random characters) and store it in Bitwarden as well.
  - Run `scripts/check-public.sh`. Expected: it passes.
  - Run `scripts/preflight.sh` and type the login password from Bitwarden. Expected: it reports that `secrets.yml` is complete, the hash matches, and the laptop can decrypt it. **Do not start Task 10 until it passes:** the first `nixos-rebuild test` rewrites the login password on every generation, and booting an older entry does not bring the old password back.
- [x] **Step 6:** Commit and push the VPS public key: `feat: VPS WireGuard peer`.

### Task 10: The session at the laptop (owner present, one sitting)

The owner is at the laptop with its screen on. GNOME is still running at the start, so the screen still works until the switch. Claude drives from the desktop.

- [x] **Step 1: Try it.** Run `scripts/nix.sh nix run nixpkgs#nixos-rebuild -- test --flake .#indehome --target-host home@192.168.1.5 --build-host home@192.168.1.5 --sudo --ask-sudo-password`. The owner types the sudo password.

  Expected:
  - SSH from the desktop still works;
  - `systemctl --failed` on the laptop is empty;
  - `wg show` shows a handshake with the VPS within 2 minutes;
  - `ssh indehome-remote true` succeeds over the hop;
  - both screens are dark;
  - `cat /sys/class/power_supply/BAT0/charge_control_end_threshold` prints `80`.

  If SSH is lost, the owner holds the power button and boots the previous entry. Fix, then try again. If key SSH works but `sudo` doesn't (password not set because `secrets.yml` couldn't be read), fix `secrets.yml` and push any commit: comin's next switch runs sops again, with no sudo needed.
- [x] **Step 2: Make it the default.** Run the same command with `switch`.

  Expected:
  - `hostname` prints `indehome`;
  - the owner logs in on SSH with the new password;
  - the laptop reboots by itself (`sudo reboot`) and is reachable again within 3 minutes on both the LAN and `indehome-remote`.
- [x] **Step 3: Rollback test.** Push a commit to `main` that sets `networking.networkmanager.enable = false`.

  Expected:
  - comin applies it within its poll interval, and the laptop drops off the network;
  - within about 7 minutes (5 min grace + timer) the guard switches back, and the laptop is reachable again;
  - `journalctl -u connectivity-guard` shows "rolling back";
  - `bootctl list` shows the rolled-back generation as the default entry.

  Then push the revert. Expected: comin applies the revert, and `/var/lib/connectivity-guard/good` points to the new generation. Also check that comin did not re-apply the broken commit in between. If it did, record that in the spec and add a "skip commit" marker to the guard before going on.
- [x] **Step 4: BIOS.** *(Skipped 2026-12-03: the BIOS has no such option; the owner powers it on by hand.)* The owner sets "power on when AC returns" if the BIOS has it, then closes the lid. Expected: the laptop stays reachable 2 minutes later.
- [x] **Step 5: Tidy up.**
  - Move `/etc/nixos` to `/etc/nixos.pre-indehome`.
  - Copy `private/notes.md` to `/home/home/data/notes.md` (mode 0600), and remove `private/` from the desktop once the owner confirms.

### Task 11: First backup and restore proof

- [x] **Step 1:** Run `sudo systemctl start restic-backups-drive.service` on the laptop. Expected: it exits successfully, and `restic snapshots` (through the same unit's environment) lists one snapshot containing `/home/home/data/secrets.yml` and `/var/lib/comin`.
- [x] **Step 2:** Restore `/home/home/data/notes.md` to `/tmp/restore-test`. Expected: `cmp` with the original succeeds. Then delete `/tmp/restore-test`.
- [x] **Step 3:** Check the timers: `systemctl list-timers` shows `restic-backups-drive` (next 03:xx), `restic-check-drive` (monthly) and `connectivity-guard`.
- [x] **Step 4:** Update the spec: status changes to "phase 1 built", and add any facts learned (for example comin's behaviour after a rollback). Run `check-public.sh`, then commit and push: `docs: phase 1 built`.
