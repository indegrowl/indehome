# Checks that modules/matrix.nix sets up Synapse, MAS and the accounts unit as the spec says, and that
# modules/matrix-build.nix gives the build VM the same Synapse. Run: scripts/nix.sh sh tests/matrix-options.sh
c=.#nixosConfigurations.indehome.config
r=0
chk() { v=$(nix eval --json "$c.$1" 2>/dev/null || echo MISSING); if [ "$v" = "$2" ]; then echo "ok   $1"; else echo "FAIL $1 = $v (want $2)"; r=1; fi; }
hasnt() { v=$(nix eval --json "$c.$1" 2>/dev/null) || { echo "FAIL $1 MISSING"; r=1; return; }; if printf '%s' "$v" | grep -qF "$2"; then echo "FAIL $1 has $2"; r=1; else echo "ok   $1 lacks $2"; fi; }
has() { if nix eval --json "$c.$1" 2>/dev/null | grep -qF "$2"; then echo "ok   $1 has $2"; else echo "FAIL $1 lacks $2"; r=1; fi; }
# Like chk, on a function of the value: app <attr> <nix function> <want>
app() { v=$(nix eval --json "$c.$1" --apply "$2" 2>/dev/null || echo MISSING); if [ "$v" = "$3" ]; then echo "ok   $1 ($2)"; else echo "FAIL $1 ($2) = $v (want $3)"; r=1; fi; }
s=services.matrix-synapse
m=services.matrix-authentication-service
# Synapse: a stand-in server_name in the store; the real one comes from the sops-rendered file.
chk $s.settings.server_name '"unset.invalid"'
chk $s.extraConfigFiles '["/run/secrets/rendered/synapse-runtime.yaml"]'
chk $s.settings.enable_registration false
chk $s.settings.federation_domain_whitelist '[]'
# One listener on 8008, any address (the firewall limits it to the VPS on wg0), client only.
app $s.settings.listeners builtins.length 1
app $s.settings.listeners 'l: (builtins.head l).port' 8008
app $s.settings.listeners 'l: (builtins.head l).bind_addresses' '["0.0.0.0"]'
app $s.settings.listeners 'l: (builtins.head l).x_forwarded' true
has $s.settings.listeners '"client"'
hasnt $s.settings.listeners federation
chk $s.settings.database.name '"psycopg2"'
# Uploads up to 512 MB (owner, 2026-12-04), the same on the build VM.
chk $s.settings.max_upload_size '"512M"'
chk systemd.services.matrix-synapse.serviceConfig.MemoryMax '"512M"'
has services.postgresql.ensureDatabases '"matrix-synapse"'
has services.postgresql.ensureUsers '"ensureDBOwnership":true,"name":"matrix-synapse"'
# MAS: its own database, Synapse behind it, no sign-up, ports 8090 (web) and 8091 (health, local).
chk $m.createDatabase true
chk $m.settings.matrix.endpoint '"http://127.0.0.1:8008/"'
chk $m.settings.matrix.kind '"synapse"'
chk $m.settings.account.password_registration_enabled false
has $m.settings.http.listeners '{"host":"0.0.0.0","port":8090}'
has $m.settings.http.listeners '{"host":"127.0.0.1","port":8091}'
hasnt $m.settings.http.listeners '"port":8080'
has $m.settings.http.trusted_proxies '"10.77.0.1/32"'
chk systemd.services.matrix-authentication-service.serviceConfig.MemoryMax '"128M"'
has $m.settings.secrets.keys CREDENTIALS_DIRECTORY
chk $m.extraConfigFiles '["/run/secrets/rendered/mas-runtime.yaml"]'
chk $m.credentials '{"signing-key":"/run/secrets/mas_signing_key"}'
# Only the VPS end of the tunnel reaches 8008 and 8090.
has networking.firewall.extraInputRules 'iifname \"wg0\" ip saddr 10.77.0.1 tcp dport { 8008, 8090 } accept'
hasnt networking.firewall.allowedTCPPorts 8008
hasnt networking.firewall.allowedTCPPorts 8090
chk indehome.postgres.dumpDatabases '["matrix-synapse","matrix-authentication-service"]'
# Runtime config: domain and secrets only from secrets.yml.
chk 'sops.templates."synapse-runtime.yaml".owner' '"matrix-synapse"'
chk 'sops.templates."synapse-runtime.yaml".mode' '"0400"'
chk indehome.matrix.synapseRuntimeConfig '"/run/secrets/rendered/synapse-runtime.yaml"'
chk indehome.matrix.masRuntimeConfig '"/run/secrets/rendered/mas-runtime.yaml"'
chk indehome.matrix.masSigningKeyFile '"/run/secrets/mas_signing_key"'
chk indehome.matrix.accounts '{"indegrowl":"/run/secrets/matrix_password_indegrowl","lunastixx":"/run/secrets/matrix_password_lunastixx","wordle":"/run/secrets/matrix_password_wordle"}'
# The server name is the host Synapse runs on: Synapse's public URL is the name itself, MAS is
# account.<name>, and MAS's homeserver is the name.
P=$(nix eval --raw "$c.sops.placeholder.matrix_domain" 2>/dev/null)
# tpl <template> <label> <line>: the rendered template has exactly this line.
tpl() { v=$(nix eval --raw "$c.sops.templates.\"$1\".content" 2>/dev/null); if [ -n "$P" ] && printf '%s\n' "$v" | grep -qxF -- "$3"; then echo "ok   $1 $2"; else echo "FAIL $1 $2"; r=1; fi; }
tpl synapse-runtime.yaml 'server_name is the name' "server_name: \"$P\""
tpl synapse-runtime.yaml 'public_baseurl is https://<name>/' "public_baseurl: \"https://$P/\""
tpl mas-runtime.yaml 'public_base is https://account.<name>/' "  public_base: \"https://account.$P/\""
tpl mas-runtime.yaml 'homeserver is the name' "  homeserver: \"$P\""
has sops.secrets.matrix_domain.restartUnits matrix-synapse.service
has sops.secrets.matrix_domain.restartUnits matrix-authentication-service.service
has sops.secrets.matrix_mas_secret.restartUnits matrix-synapse.service
has sops.secrets.matrix_mas_secret.restartUnits matrix-authentication-service.service
has sops.secrets.mas_encryption_key.restartUnits matrix-authentication-service.service
has sops.secrets.mas_signing_key.restartUnits matrix-authentication-service.service
# The Synapse config in the (world-readable) store holds no secret and no domain.
conf=$(nix eval --raw "$c.$s.configFile" --apply 'f: builtins.readFile f' 2>/dev/null)
if [ -z "$conf" ]; then echo "FAIL synapse store config MISSING"; r=1
# (upstream's empty `turn_shared_secret: ''` is allowed: no value)
elif printf '%s\n' "$conf" | grep -i 'secret' | grep -qvE "^[a-z_]*secret[a-z_]*: ''\$"; then echo "FAIL synapse store config holds a secret"; r=1
else echo "ok   synapse store config holds no secret"; fi
if [ -n "$conf" ] && ! printf '%s\n' "$conf" | grep -q 'public_baseurl'; then echo "ok   synapse store config has no public_baseurl"; else echo "FAIL synapse store config has public_baseurl (or is missing)"; r=1; fi
# The MAS config in the store: no shared secret, no encryption key, the domain only as the stand-in.
masPre=$(nix eval --raw "$c.systemd.services.matrix-authentication-service.serviceConfig.ExecStartPre" --apply 'f: builtins.readFile f' 2>/dev/null)
masCfg=$(printf '%s\n' "$masPre" | grep -o '/nix/store/[a-z0-9]*-config.yaml' | head -n1)
masConf=$(cat "$masCfg" 2>/dev/null)  # built (realised) by the readFile above
if [ -z "$masConf" ]; then echo "FAIL MAS store config MISSING"; r=1
elif printf '%s\n' "$masConf" | grep -qE '^ *(secret|encryption|secret_file|encryption_file):'; then echo "FAIL MAS store config holds a secret"; r=1
else echo "ok   MAS store config holds no secret"; fi
for k in public_base homeserver; do
  v=$(printf '%s\n' "$masConf" | grep -E "^ *$k:"); v=${v#*: }
  case "$v" in https://unset.invalid/|unset.invalid) echo "ok   MAS store config $k is the stand-in" ;; *) echo "FAIL MAS store config $k = $v"; r=1 ;; esac
done
# The accounts unit: once MAS is up, as MAS's own (dynamic) user, passwords only as credentials.
# Only a timer starts it, so a switch never waits on MAS.
a=systemd.services.matrix-accounts
chk $a.serviceConfig.Type '"oneshot"'
hasnt $a.serviceConfig Restart
hasnt $a.serviceConfig RemainAfterExit
hasnt $a.unitConfig StartLimit
chk $a.wantedBy '[]'
hasnt systemd.targets.multi-user.wants matrix-accounts
hasnt 'sops.secrets.matrix_password_indegrowl.restartUnits' matrix-accounts
hasnt 'sops.secrets.matrix_password_lunastixx.restartUnits' matrix-accounts
chk systemd.timers.matrix-accounts.wantedBy '["timers.target"]'
chk systemd.timers.matrix-accounts.timerConfig.OnBootSec '"2min"'
chk systemd.timers.matrix-accounts.timerConfig.OnUnitInactiveSec '"15min"'
chk $a.serviceConfig.DynamicUser true
chk $a.serviceConfig.User '"matrix-authentication-service"'
has $a.after matrix-authentication-service.service
has $a.requisite matrix-authentication-service.service
hasnt $a.requires matrix-authentication-service
chk $a.restartIfChanged false
has $a.serviceConfig.LoadCredential 'password-indegrowl:/run/secrets/matrix_password_indegrowl'
has $a.serviceConfig.LoadCredential 'password-lunastixx:/run/secrets/matrix_password_lunastixx'
has $a.serviceConfig.LoadCredential 'config-0:/run/secrets/rendered/mas-runtime.yaml'
has $a.serviceConfig.LoadCredential 'signing-key:/run/secrets/mas_signing_key'
# It runs mas-cli with the same config MAS runs with (the store file it builds is MAS's own).
accStart=$(nix eval --raw "$c.$a.serviceConfig.ExecStart" --apply 'f: builtins.readFile f' 2>/dev/null)
if [ -n "$masCfg" ] && printf '%s\n' "$accStart" | grep -qF "$masCfg"; then echo "ok   matrix-accounts uses MAS's store config"; else echo "FAIL matrix-accounts does not use MAS's store config ($masCfg)"; r=1; fi
for f in 'config-0' 'password-indegrowl' 'password-lunastixx'; do
  if printf '%s\n' "$accStart" | grep -qF "\$CREDENTIALS_DIRECTORY/$f"; then echo "ok   matrix-accounts passes $f"; else echo "FAIL matrix-accounts does not pass $f"; r=1; fi
done
# Phase 2: the laptop never loads the import appservice; it gains mas-admin and matrix-move.
chk $s.settings.app_service_config_files '[]'  # (the key is always there, from nixpkgs: empty)
has environment.systemPackages mas-admin
has environment.systemPackages matrix-move
# Synapse never starts (boot, switch, restartUnits, by hand) while matrix-move restores its
# database, nor during the freeze (snapshot until apply, rollback or thaw).
chk systemd.services.matrix-synapse.unitConfig.ConditionPathExists '["!/var/lib/matrix-move/restoring","!/var/lib/matrix-move/frozen"]'
synV=$(nix eval --json "$c.$s.package.version" 2>/dev/null || echo LAPTOP-MISSING)
pgV=$(nix eval --json "$c.services.postgresql.package.version" 2>/dev/null || echo LAPTOP-MISSING)

# The build VM: the laptop's Synapse settings and versions, MAS off, no presence or federation
# sender, Postgres without flushing, no network out but the forwarded SSH port.
c=.#nixosConfigurations.matrix-build.config
chk $s.settings.presence.enabled false
chk $s.settings.federation_sender_instances '[]'
chk services.postgresql.settings.fsync false
chk services.postgresql.settings.synchronous_commit '"off"'
chk services.postgresql.settings.full_page_writes false
hasnt $s.settings matrix_authentication_service
chk $s.settings.enable_registration false
chk $s.settings.federation_domain_whitelist '[]'
chk $s.settings.server_name '"unset.invalid"'
chk $s.settings.max_upload_size '"512M"'
app $s.settings.listeners 'l: (builtins.head l).port' 8008
# Synapse's files are copied from the shared /work to its runtime directory; its media on the VM's disk.
chk $s.settings.app_service_config_files '["/run/matrix-synapse/registration.yaml"]'
chk $s.settings.media_store_path '"/var/lib/matrix-synapse/media_store"'
chk $s.settings.signing_key_path '"/run/matrix-synapse/signing.key"'
chk $s.extraConfigFiles '["/run/matrix-synapse/synapse-runtime.yaml"]'
has systemd.services.matrix-synapse.requires '"matrix-build-db.service"'
has systemd.services.matrix-synapse.after '"matrix-build-db.service"'
has systemd.services.matrix-build-db.before '"matrix-synapse.service"'
chk systemd.services.matrix-build-ssh-key.unitConfig.RequiresMountsFor '"/work"'
# The clean-shutdown marker: written after Postgres stops (ordered before it), before /work goes.
has systemd.services.matrix-build-clean-shutdown.before '"postgresql.service"'
chk systemd.services.matrix-build-clean-shutdown.unitConfig.RequiresMountsFor '"/work"'
chk systemd.services.matrix-build-clean-shutdown.serviceConfig.RemainAfterExit true
chk virtualisation.graphics false
chk systemd.services.matrix-synapse.serviceConfig.MemoryMax '"4G"'
chk $s.package.version "$synV"
chk services.postgresql.package.version "$pgV"
has services.postgresql.initdbArgs '"--locale=C"'
has virtualisation.qemu.networkingOptions 'restrict=on'
has virtualisation.qemu.networkingOptions 'hostfwd=tcp:127.0.0.1:2222-:22'
chk virtualisation.memorySize 8192
chk virtualisation.cores 8
chk virtualisation.diskSize 131072
has environment.systemPackages matrix-import
has environment.systemPackages matrix-build-wait
has environment.systemPackages matrix-build-dump
exit $r
