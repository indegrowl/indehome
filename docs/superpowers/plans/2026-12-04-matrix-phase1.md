# Matrix phase 1 (empty server) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A Matrix server on indehome (Synapse + MAS + Postgres), reachable from anywhere through Caddy on the VPS, with `@indegrowl` and `@lunastixx` declared, backed up, and every phase 1 check passing from both accounts.

**Architecture:** Native NixOS services on the laptop. Everything that contains the server name or a secret is rendered at runtime from `secrets.yml` (sops templates) and passed to Synapse and MAS as extra config files, so the Nix store and the repo only ever hold a stand-in. The VPS gets Caddy (TLS, routing, `.well-known`), a firewall table of its own and fail2ban, from one idempotent script the owner runs as root. Postgres is dumped before each nightly restic run, and the live Postgres directory is excluded.

**Tech Stack:** NixOS 26.11 (`services.matrix-synapse` 1.165.0, `services.matrix-authentication-service` 1.30.0, `services.postgresql` with `pkgs.postgresql_18`), sops-nix, restic, Caddy and nftables on Arch (VPS), NixOS VM tests, bash + shellcheck.

**Spec:** `docs/superpowers/specs/2026-12-04-matrix-design.md` (phase 1 only; phase 2 gets its own plan).

**Execution (owner, 2026-12-04):** plan approved; subagent-driven, every reviewer on Opus.

**Build order:** after media step 3 is merged (the spec says "after media step 2"; step 3 is in progress, and both edit `flake.nix`, `secrets.nix` and `secrets.example.yml`). Rebase this branch onto `main` before Task 1.

## Global Constraints

- **(owner, 2026-12-04, Task 6 step 1): server name is the Matrix host itself, `matrix.<domain>`; the bare domain carries nothing for Matrix; IDs are @indegrowl:matrix.<domain> and @lunastixx:matrix.<domain>.**
- The server name is never written in the repo, a commit, the Nix store or `/etc`. It lives only in `secrets.yml` as `matrix_domain` (the full host, `matrix.<domain>`). Tests use the stand-in `matrix.home.test`.
- Matrix IDs: `@indegrowl:matrix.<domain>` and `@lunastixx:matrix.<domain>`. Both are permanent, and Synapse's `server_name` can never change.
- Names: Synapse is the server name `matrix.<domain>` (`public_baseurl: https://matrix.<domain>/`), MAS is `account.matrix.<domain>`, and `https://matrix.<domain>/.well-known/matrix/client` points clients at Synapse. Nothing is served or needed on the bare domain.
- Federation off: no federation listener resource, `federation_domain_whitelist: []`, no port 8448, no `/.well-known/matrix/server`.
- No open sign-up: Synapse `enable_registration: false`, MAS `account.password_registration_enabled: false`.
- Accounts are create-if-missing only: the config never resets a password.
- Ports on the laptop: Synapse `8008`, MAS web `8090` (8080 is taken by qBittorrent's mapping), MAS health `8091` on `127.0.0.1` only. 8008 and 8090 accept connections only from `10.77.0.1` arriving on `wg0`.
- Memory caps (`MemoryMax`): Synapse `512M`, Postgres `384M`, MAS `128M`.
- Postgres: one instance, `pkgs.postgresql_18` pinned explicitly, cluster initialised with C collation (`--locale=C --encoding=UTF8`).
- Rooms are unencrypted where we create them. No end-to-end encryption requirement.
- VPS: SSH password login stays. The firewall allows only 22, 80, 443, UDP 51820, ICMP and Tailscale. Never `flush ruleset` (Tailscale and any Docker rules must survive). (Built: also UDP 443 for Caddy's HTTP/3, DHCPv6 replies on UDP 546 from `fe80::/10`, everything on `wg0`, Docker's `docker0`/`br-*` only with `ALLOW_DOCKER=1`, and owner-chosen ports through `EXTRA_TCP`/`EXTRA_UDP`.)
- Synapse's push to Element's gateway goes out on the normal network (not the `surf` namespace).
- Every reviewer subagent runs on Opus.

## Review Focus

1. **Missing runtime config:** if the sops-rendered Synapse file is missing, Synapse must refuse to start, never start with the stand-in `server_name`, because a wrong `server_name` is permanent (it must be `matrix.<domain>`, the host Synapse runs on, never the bare domain). Pinned in Task 4 (`missing_runtime_config_blocks_start`).
2. **Bhavana's changed password survives a redeploy:** the accounts unit runs on every switch, and must leave an existing user's password alone. Pinned in Task 4 (`accounts_unit_never_resets_password`). (Built: the unit runs from a timer, not on every switch, so a switch never waits on MAS; the test restarts it explicitly and checks the password is unchanged.)
3. **Existing VPS services:** if anything other than Caddy already listens on 80 or 443, the setup script stops before changing anything. Pinned in Task 3 (`refuses_when_port_taken`).
4. **Dump failure:** if Postgres is down at backup time, the nightly backup fails visibly and keeps the last good dump, instead of uploading an empty or stale one silently. Pinned in Task 1 (`failed_dump_keeps_old_and_fails`).
5. **Element X login path:** Element X logs in through `/_matrix/client/*/login`, which must reach MAS, not Synapse. It also needs Synapse's native sliding sync. Pinned in Task 4 (`login_through_caddy`, `sliding_sync_advertised`).

---

### Task 1: Shared Postgres and database dumps before the backup

**Files:**
- Create: `modules/postgres.nix`
- Create: `pkgs/db-dump.sh`
- Modify: `modules/backup.nix` (prepare command, exclude)
- Modify: `hosts/indehome/default.nix` (import)
- Modify: `flake.nix` (`db-dump` check)
- Create: `tests/db-dump.sh`, `tests/postgres-options.sh`
- Modify: `tests/backup-options.sh`

**Interfaces:**
- Produces: option `indehome.postgres.dumpDatabases : listOf str` (default `[ ]`; Task 2 appends `"matrix-synapse"` and `"matrix-authentication-service"`). Dumps go to `/var/lib/db-dumps/<db>.dump` (`pg_dump -Fc`, dir `0700 root`). `pkgs/db-dump.sh DIR DB...` exits non-zero if any dump fails.
- Env seams for the shell test: `PG_DUMP` (default `runuser -u postgres -- pg_dump`).

- [ ] **Step 1: Write `tests/db-dump.sh`** (bash, fake `PG_DUMP` scripts in a temp dir, same `check` helper style as `tests/check-public.sh`):
  - `dumps_each_db`: with a fake that prints `dump-of-$DB`, running `db-dump.sh $T a b` leaves `$T/a.dump` = `dump-of-a` and `$T/b.dump` = `dump-of-b`, and no `*.new` files remain.
  - `failed_dump_keeps_old_and_fails`: `$T/a.dump` holds `old`, and the fake exits 1 for `a`. The script exits non-zero, `$T/a.dump` still holds `old`, and no `$T/a.dump.new` remains.
  - `dir_is_private`: `stat -c %a $T` is `700` after a run on a fresh dir.
- [ ] **Step 2: Run it:** `bash tests/db-dump.sh pkgs/db-dump.sh`. Expected: FAIL (script missing).
- [ ] **Step 3: Write `pkgs/db-dump.sh`.** `set -euo pipefail`, `umask 077`, `install -d -m 0700 DIR`. For each DB, dump to `DIR/DB.dump.new` and `mv` over on success. On failure, remove the `.new`, remember it, carry on with the remaining DBs, and exit 1 at the end.
- [ ] **Step 4: Run it again.** Expected: all `ok`, `0 failed`. Also run `shellcheck pkgs/db-dump.sh`: clean.
- [ ] **Step 5: Write `modules/postgres.nix`:** `services.postgresql` enabled with `package = pkgs.postgresql_18` and `initdbArgs = [ "--locale=C" "--encoding=UTF8" ]`, and `systemd.services.postgresql.serviceConfig.MemoryMax = "384M"`. Declare the `dumpDatabases` option. Import it in `hosts/indehome/default.nix`.
- [ ] **Step 6: Wire into `modules/backup.nix`:** `backupPrepareCommand` runs `db-dump.sh /var/lib/db-dumps <dumpDatabases>` (with `pg_dump` from `config.services.postgresql.package`) only when the list isn't empty, and add `"/var/lib/postgresql"` to `exclude`. Put a header comment on why: live files can't be copied safely.
- [ ] **Step 7: Options tests.** `tests/postgres-options.sh` (copy the `chk`/`has` helpers from `tests/qbittorrent-options.sh`) checks `services.postgresql.package.version` starts with `18.`, `initdbArgs` = `["--locale=C","--encoding=UTF8"]`, and MemoryMax `"384M"`. Extend `tests/backup-options.sh`: `exclude` has `/var/lib/postgresql`, and `backupPrepareCommand` contains `db-dump`.
- [ ] **Step 8: Add the flake check** `db-dump` (shellcheck plus `bash tests/db-dump.sh`), modelled on `connectivity-guard`. Run `scripts/nix.sh nix build .#checks.x86_64-linux.db-dump`, `scripts/nix.sh sh tests/postgres-options.sh` and `scripts/nix.sh sh tests/backup-options.sh`. Expected: build succeeds, every line `ok`.
- [ ] **Step 9: Commit** with the message `feat: shared Postgres, dumped before the nightly backup`.

---

### Task 2: Synapse, MAS and the declared accounts

**Files:**
- Create: `modules/matrix.nix`
- Create: `pkgs/matrix-accounts.sh`
- Modify: `modules/secrets.nix`, `secrets.example.yml`, `hosts/indehome/default.nix`
- Create: `tests/matrix-options.sh`

**Interfaces:**
- Consumes: `indehome.postgres.dumpDatabases` (Task 1).
- Produces these options, each defaulting to a sops path; the Task 4 VM test overrides them with `/etc` files:
  - `indehome.matrix.synapseRuntimeConfig : str`: YAML with `server_name` (the server name), `public_baseurl` (`https://<server name>/`), and the whole `matrix_authentication_service` block (`enabled`, `endpoint: http://127.0.0.1:8090/`, `secret`). Default: `config.sops.templates."synapse-runtime.yaml".path`, owner `matrix-synapse`, mode `0400`.
  - `indehome.matrix.masRuntimeConfig : str`: YAML with `http.public_base: https://account.<server name>/`, `matrix.homeserver: <server name>`, `matrix.secret`, and `secrets.encryption`. Default: sops template `mas-runtime.yaml`.
  - `indehome.matrix.masSigningKeyFile : str`: default `sops.secrets.mas_signing_key.path`.
  - `indehome.matrix.accounts : attrsOf str`: localpart to password file. Default `{ indegrowl = …matrix_password_indegrowl.path; lunastixx = …matrix_password_lunastixx.path; }`.
- Produces unit `matrix-accounts.service` (oneshot). Task 4 and Task 6 use it.
- New `secrets.yml` names (add to `names` in `modules/secrets.nix` and to `secrets.example.yml` with a one-line comment each): `matrix_domain`, `matrix_mas_secret`, `mas_encryption_key` (64 hex), `mas_signing_key` (RSA PEM, multi-line), `matrix_password_indegrowl`, `matrix_password_lunastixx`.

- [ ] **Step 1: Write `tests/matrix-options.sh`** (same helpers) asserting:
  - Synapse `settings.server_name` = `"unset.invalid"`; `extraConfigFiles` = `["/run/secrets/rendered/synapse-runtime.yaml"]`; `enable_registration` false; `federation_domain_whitelist` `[]`.
  - Synapse has one listener: port `8008`, `bind_addresses` `["0.0.0.0"]`, `x_forwarded` true, resources `client` only (`hasnt … federation`).
  - `settings.database.name` `"psycopg2"`; MemoryMax `"512M"`.
  - MAS `createDatabase` true; MAS `settings.matrix.endpoint` `"http://127.0.0.1:8008/"` and `matrix.kind` `"synapse"`; `account.password_registration_enabled` false; listener binds port `8090` (host `0.0.0.0`) and port `8091` (host `127.0.0.1`); `http.trusted_proxies` has `"10.77.0.1/32"`; MemoryMax `"128M"`; `secrets.keys` has `CREDENTIALS_DIRECTORY`.
  - `networking.firewall.extraInputRules` has `iifname "wg0" ip saddr 10.77.0.1 tcp dport { 8008, 8090 } accept`, and `networking.firewall.allowedTCPPorts` lacks `8008` and `8090`.
  - `indehome.postgres.dumpDatabases` = `["matrix-synapse","matrix-authentication-service"]`.
  - `sops.templates."synapse-runtime.yaml".owner` `"matrix-synapse"`.
  - The Synapse store config (read it like the qBittorrent test reads `restartTriggers`, via `services.matrix-synapse.configFile`) contains no `secret` value and no `public_baseurl`.
- [ ] **Step 2: Run it:** `scripts/nix.sh sh tests/matrix-options.sh`. Expected: FAIL lines (module missing).
- [ ] **Step 3: Write `modules/matrix.nix`** with the options above and the values the test pins. Decisions the test doesn't fix:
  - Synapse: settings `server_name = "unset.invalid"` (the runtime file overrides it; Synapse merges top-level keys and the last file wins). Also `url_preview_enabled = false`, `max_upload_size = "100M"` and `presence.enabled = true`. Don't add `after = [ "wireguard-wg0.service" ]`: binding `0.0.0.0` means a tunnel restart never breaks the listener.
  - MAS: `settings.secrets.keys = [ { kid = "indehome-1"; key_file = "\${CREDENTIALS_DIRECTORY}/signing-key"; } ]` with `credentials.signing-key = cfg.masSigningKeyFile`, and `extraConfigFiles = [ cfg.masRuntimeConfig ]`. Its `serviceDependencies` default already orders it after Synapse.
  - Postgres: append to `indehome.postgres.dumpDatabases`. Synapse's DB comes from `ensureDatabases`/`ensureUsers` (`ensureDBOwnership`), and the C collation comes from Task 1's initdb.
  - `restartUnits` on each new sops secret: the Synapse ones restart `matrix-synapse.service`, the MAS ones restart `matrix-authentication-service.service`.
  - Header comment, in the style of `modules/qbittorrent.nix`: what's public, where the domain comes from, why `server_name` is a stand-in, and the power-cut behaviour (clients queue messages; on battery the laptop runs until the 10% clean shutdown, and the router is off, so the tunnel is down).
- [ ] **Step 4: Write `pkgs/matrix-accounts.sh`** (args: pairs of `localpart=password_file`; env `MAS_CONFIGS` = the `--config …` flags). For each pair, if `psql -d matrix-authentication-service -tAc "SELECT 1 FROM users WHERE username = :'u'" -v u=…` prints `1`, log `exists: <localpart>` and skip. Otherwise run `mas-cli manage register-user --yes --ignore-password-complexity --password "$(cat file)" <localpart>`. The password on argv is accepted: the unit has `ProtectProc=invisible`, and it runs once per switch at most. (Built: accepted because the laptop has no other human users; the unit has no `ProtectProc`. It runs from the timer, and `register-user` runs only for a missing account.)
- [ ] **Step 5: Declare `matrix-accounts.service`** in `modules/matrix.nix` (built differently: a oneshot run by `matrix-accounts.timer` with `OnBootSec=2min` and `OnUnitInactiveSec=15min`; `after` and `requisite` (not `requires`) `matrix-authentication-service.service`, so a run never starts MAS; `restartIfChanged = false`; no `RemainAfterExit`, no `wantedBy`, no `Restart`; no `ProtectProc`, see Step 4): oneshot, `RemainAfterExit`, `after`/`requires` `matrix-authentication-service.service`, wanted by `multi-user.target`. `DynamicUser = true` with `User = "matrix-authentication-service"` (the same dynamic user as MAS, so peer auth reaches its DB). Load the MAS config files and password files with `LoadCredential`, and set `ProtectProc = "invisible"`. `restartTriggers` = the accounts attrset. Add `checks` shellcheck for the script in `flake.nix`.
- [ ] **Step 6: Run** `scripts/nix.sh sh tests/matrix-options.sh` and `scripts/nix.sh nix build .#nixosConfigurations.indehome.config.system.build.toplevel`. Expected: all `ok`, and the build succeeds.
- [ ] **Step 7: Commit** with the message `feat: Synapse + MAS with declared accounts, domain only at runtime`.

---

### Task 3: VPS setup script (Caddy, firewall, fail2ban)

**Files:**
- Create: `scripts/vps-matrix-setup.sh`
- Create: `docs/vps-matrix.md`
- Create: `tests/vps-matrix-setup.sh`
- Modify: `flake.nix` (check `vps-matrix-setup`)

**Interfaces:**
- Produces: `scripts/vps-matrix-setup.sh caddyfile DOMAIN` prints the Caddyfile to stdout (the Task 4 VM test uses it). `scripts/vps-matrix-setup.sh apply DOMAIN`, run as root on the VPS, does everything and is safe to run again.
- Env seams for tests: `SS` (default `ss`), `ROOT` (default `/`, prefix for files written).

- [ ] **Step 1: Write `tests/vps-matrix-setup.sh`:**
  - `caddyfile_routes`: the output for `matrix.home.test` has exactly two site blocks, `matrix.home.test` and `account.matrix.home.test`, and none for `home.test`. The `matrix.home.test` block sends `path_regexp ^/_matrix/client/[^/]+/(login|logout|refresh)` to `10.77.0.2:8090`, and `/_matrix/*` and `/_synapse/client/*` to `10.77.0.2:8008`. Nothing proxies `/_synapse/admin`. The same block answers `/.well-known/matrix/client` with `{"m.homeserver":{"base_url":"https://matrix.home.test"}}` and `Access-Control-Allow-Origin *`; there is no `/.well-known/matrix/server`. (Changed 2026-12-04 with the owner's server-name decision: before, a third, bare-domain block served the well-known.)
  - `caddyfile_parses`: `caddy adapt --config <(output) --adapter caddyfile` exits 0 (check builds with `pkgs.caddy`).
  - `refuses_when_port_taken`: with a fake `SS` listing `nginx` on `:443`, `apply matrix.home.test` exits non-zero, prints `nginx`, and writes nothing under `ROOT`.
  - `never_flushes_ruleset`: `! grep -q 'flush ruleset' scripts/vps-matrix-setup.sh`.
  - `rejects_bad_domain`: `caddyfile 'a b'` and `caddyfile ''` exit non-zero.
- [ ] **Step 2: Run** `bash tests/vps-matrix-setup.sh scripts/vps-matrix-setup.sh`. Expected: FAIL.
- [ ] **Step 3: Write the script.** `apply` does this, in order:
  1. Survey read-only (`$SS -ltnp`, `nft list tables`, `systemctl is-active docker`). Stop if 80 or 443 is held by anything other than `caddy`.
  2. `pacman -S --needed caddy fail2ban`. (Built: also `nftables`, only for the `nft` tool, and `python-systemd`, which fail2ban's systemd backend needs.)
  3. Write `/etc/caddy/Caddyfile` (keep a `.bak` of any existing one), then `caddy validate` and `systemctl enable --now caddy`, or reload. (Built: the main Caddyfile is never replaced. Our sites go to `/etc/caddy/conf.d/indehome-matrix.caddy`, which the main file must import (`import /etc/caddy/conf.d/*`, as Arch's stock file does); the survey, and a check after a fresh install, stop with the line to add if it does not. `caddy validate --config /etc/caddy/Caddyfile` runs after writing, and a failure puts our file back. The survey also stops if Caddy listens on a public port other than 80/443, unless it is in `EXTRA_TCP`/`EXTRA_UDP`. Also built: `BLOCK_TCP`/`BLOCK_UDP` acknowledge listeners the owner wants closed; the survey prints `will block: ...` and goes on, and the ports stay out of the nft accept rules. A port in both `EXTRA_*` and `BLOCK_*` is an error.)
  4. Write `/etc/nftables.d/indehome.nft` with its own `table inet indehome` and an input chain at priority `filter + 10`, policy drop. Accept `lo`, `established,related`, ICMP/ICMPv6, `iifname "tailscale0"`, `iifname "wg0"`, tcp `22,80,443`, udp `51820` and udp `41641`. Load it with `nft -f` and enable it at boot through a small `indehome-nft.service`, not the distro's `nftables.service`, which flushes the ruleset.
  5. `/etc/fail2ban/jail.d/indehome.local`: `[sshd] enabled = true`, `backend = systemd`, `maxretry = 5`, `bantime = 1h`, `ignoreip` with the Tailscale range `100.64.0.0/10`. Then `systemctl enable --now fail2ban`.
  6. Print what changed, and remind the owner about the provider's panel firewall (80/443).
- [ ] **Step 4: Write `docs/vps-matrix.md`** in the style of `docs/vps-wireguard.md`. Cover the DNS records the owner adds (`A` for `<server-name>` and `account.<server-name>` → VPS IP; nothing for the bare domain). Run it from the desktop with `scripts/secrets.sh cat | sed -n 's/^matrix_domain: //p'` piped as the argument, over `ssh root@srv1996183 'bash -s -- apply "$D"' < scripts/vps-matrix-setup.sh`. Then cover the checks after it and how to undo each part.
- [ ] **Step 5: Run the test and shellcheck** through the flake check `vps-matrix-setup`. Expected: all `ok`.
- [ ] **Step 6: Commit** with the message `feat: VPS setup for Matrix (Caddy, own nftables table, fail2ban)`.

---

### Task 4: End-to-end VM test

**Files:**
- Create: `tests/matrix.nix`
- Modify: `flake.nix` (`checks.matrix`)

**Interfaces:**
- Consumes: `modules/postgres.nix`, `modules/matrix.nix` with its `indehome.matrix.*` options (Task 2), and `scripts/vps-matrix-setup.sh caddyfile` (Task 3).

Nodes: `laptop` (imports `secrets.nix`, `postgres.nix`, `matrix.nix`; nftables firewall as on the laptop; a test-local `networking.wireguard.interfaces.wg0` at `10.77.0.2` with the snakeoil keys, as in `tests/qbittorrent-vpn.nix`; the runtime files and passwords as `/etc/matrix-test/*` for the server name `matrix.home.test`; 2048 MB). `vps` (wg0 `10.77.0.1`; Caddy with `{ local_certs }` prepended to the script's Caddyfile for `matrix.home.test`; resolves `matrix.home.test` and `account.matrix.home.test` to itself). `lan` (192.168.1.x, same VLAN as the laptop's eth1).

- [ ] **Step 1: Write the test script with these subtests.** Clients run on `vps` with `curl --cacert <caddy local root>` or `-k`.
  - `services_up`: units `postgresql`, `matrix-synapse`, `matrix-authentication-service` and `matrix-accounts` are active. (Built: the first three are active; `matrix-accounts.timer` is active and a run of `matrix-accounts.service` ends with `Result=success`, since a timer-run oneshot is not "active" afterwards.)
  - `login_through_caddy`: `POST https://matrix.home.test/_matrix/client/v3/login` with `m.login.password` for `indegrowl` returns an `access_token` and `whoami` gives `@indegrowl:matrix.home.test`, and the same works for `lunastixx`.
  - `message_round_trip`: `indegrowl` creates a room with no encryption state, invites `lunastixx`, who joins. A text message sent by one is read back by the other through `/messages`.
  - `sliding_sync_advertised`: `GET /_matrix/client/versions` has `"org.matrix.simplified_msc3575": true` in `unstable_features`.
  - `signup_refused`: `POST …/v3/register` doesn't return 200, and `GET https://account.matrix.home.test/register` doesn't return a 200 registration form.
  - `well_known`: `https://matrix.home.test/.well-known/matrix/client` returns the base URL `https://matrix.home.test` plus the CORS header, and `https://matrix.home.test/.well-known/matrix/server` returns 404.
  - `not_exposed`: through Caddy, `/_synapse/admin/v1/server_version` and `/_matrix/federation/v1/version` return 404. Directly on `laptop:8008`, the federation path returns 404.
  - `ports_tunnel_only`: from `lan`, `curl --max-time 5 http://192.168.1.5:8008/` and `:8090` fail. From `vps` over wg0 they answer.
  - `accounts_unit_never_resets_password`: change `lunastixx`'s password with `mas-cli manage set-password`, then restart `matrix-accounts`. The new password logs in, and the old one gets 403.
  - `missing_runtime_config_blocks_start`: move the Synapse runtime file away and restart Synapse. The unit fails, and `journalctl` doesn't show `unset.invalid` being used to start (it shows `Server hostname: matrix.home.test` from the earlier runs). Then move the file back, restart, and log in again.
  - `dump_and_restore`: run `db-dump.sh` for both DBs, stop Synapse and MAS, drop and recreate both DBs, `pg_restore` the dumps, and start them again. The `message_round_trip` room and message are still there, and login still works.
- [ ] **Step 2: Run** `scripts/nix.sh nix build -L .#checks.x86_64-linux.matrix`. Fix module bugs it finds in Task 2/3 files, each with its own commit, until it passes.
- [ ] **Step 3: Commit** with the message `test: Matrix end to end (Caddy, MAS login, tunnel-only ports, restore)`.

---

### Task 5: Public check covers the server name

**Files:**
- Modify: `scripts/check-public.sh`
- Modify: `tests/check-public.sh`

`matrix_domain` is checked like every other secret: in tracked files, in the whole history and in the built system. **(Changed 2026-12-04 with the owner's server-name decision.)** The value is now the server name `matrix.<domain>`, which was never on a pushed branch (the bare domain in `docs/superpowers/specs/2026-12-04-media-stack-design.md` is a different string), so the check needs no exception. The local pre-squash backup branch that held it is deleted before the secrets are set (Task 6 step 1), and `check-public`, which walks all local refs, proves no local ref contains it. The earlier `name<TAB>path` exception list (skip the history and the media spec for `matrix_domain`) was removed with it.

- [ ] **Step 1: Add tests to `tests/check-public.sh`,** with a fake `matrix_domain` value assembled at runtime:
  - `domain_in_new_file_fails`: a new tracked file containing it fails and names `matrix_domain`, without printing the value.
  - `domain_in_history_fails`: committed then removed in a scratch clone fails, names `matrix_domain` in the history check, and never prints the value.
  - Keep the existing tests passing.
- [ ] **Step 2: Run** `bash tests/check-public.sh`. Expected: `0 failed`.
- [ ] **Step 3: Commit** with the message `feat: public check covers the Matrix server name`.

---

### Task 6: Secrets, deploy, VPS and the live checks (with the owner)

No new code. **Guided live, one step at a time (owner, 2026-12-04):** Claude gives the owner a single step in chat, with exactly what to do and what they should see. Claude waits for the owner's result before giving the next step. If the result differs from what was expected, stop and sort it out before going on. Never hand over a list or point the owner at `docs/vps-matrix.md` to work through alone: the doc stays as a reference. Anything Claude can run itself (deploys, checks on the laptop, `check-public`) Claude runs and reports.

- [x] **Step 1: Secrets.** First confirm the local pre-squash backup branch (`backup/matrix-design-before-squash`, never pushed) is deleted: it holds the server name in its history. `check-public` walks all local refs, so after `matrix_domain` is set it must pass. Set each value with `scripts/secrets.sh set NAME`:
  - `matrix_domain` from the owner: the server name, `matrix.<domain>` (not the bare domain).
  - `matrix_mas_secret` from `openssl rand -hex 32`.
  - `mas_encryption_key` from `openssl rand -hex 32`.
  - `mas_signing_key` from `openssl genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:4096`.
  - `matrix_password_indegrowl` and `matrix_password_lunastixx`: the owner's choices, piped from Bitwarden.

  Nothing is echoed. Then run `bash scripts/check-public.sh`. Expected: no leaks. (Built: all six must be set BEFORE the push in Step 2, because merging to `main` is the deploy and the services need them on the first switch.)
- [x] **Step 2: Deploy.** Push to `main` (comin applies it). On the laptop, `systemctl is-active postgresql matrix-synapse matrix-authentication-service matrix-accounts` shows all `active`, and `journalctl -u matrix-accounts` shows both users created. (Built, so check instead: `systemctl is-active postgresql matrix-synapse matrix-authentication-service` shows all `active`; `systemctl list-timers matrix-accounts` shows the timer; `systemctl show -p Result matrix-accounts` is `Result=success`; and `journalctl -u matrix-accounts` shows a `created:` line for each user within about a minute of the first switch. Then run `systemctl start restic-backups-drive` once by hand, to prove the dump step (both `.dump` files in `/var/lib/db-dumps`, the unit succeeds).)
- [x] **Step 3: VPS.** Guided as above (the steps are those in `docs/vps-matrix.md`): the owner runs `pacman -Syu` first (Arch does not support partial upgrades, and the script installs packages), adds DNS, then runs the script. If it stops at the survey, bring the output back here before going on. Then `curl -s https://<server-name>/.well-known/matrix/client` from the desktop returns the base URL `https://<server-name>`.
- [x] **Step 4: Phase 1 "done when", from both accounts:**
  1. Element X on the owner's Android logs in as `@indegrowl` over mobile data and gets a push notification.
  2. `@lunastixx` logs in on a second client (Element Web on the desktop at app.element.io, or a second device). In a test room, the two accounts exchange text, a photo, a voice note, a video, a file, a reply, a reaction, an edit and a delete, each seen on the other side.
  3. iamb on the desktop logs in and reads the test room.
  4. Sign-up is closed (`/register` is refused), `checks.matrix` passes, and `check-public` passes.
  5. Restore from Drive: after the first nightly backup, `restic restore latest --include /var/lib/db-dumps` into a temp dir on the laptop, and `pg_restore --list` succeeds for both dumps.
  6. iPhone push: deferred to handover day, as the spec says.

  (Done 2026-12-04: Element X on Android over mobile data, push notifications working; Element Web as `@lunastixx`; text both ways, voice notes and other media checked in the `throwaway` room; sign-up refused (403), admin API and federation 404 from outside; restore from Drive gave readable dumps, 68 tables for MAS and 357 for Synapse. **iamb skipped by the owner for now**; its config is in `~/.config/iamb/`. The VPS survey found mDNS/LLMNR (5353/5355) and an unused Minecraft container (25565); the owner chose to block them with `BLOCK_TCP='5355 25565' BLOCK_UDP='5353 5355'`, which every rerun of `apply` must pass. The VPS kernel update needed a reboot before `apply`.)
- [x] **Step 5: Note what Element X does with encryption.** It creates DMs encrypted. The test rooms don't matter, and the phase 2 importer creates the real room unencrypted. Record what was seen in the spec's phase 2 section.
- [x] **Step 6: Commit** with the message `docs: Matrix phase 1 built`, and update the spec's status line.
