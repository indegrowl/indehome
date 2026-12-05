# Checks that modules/prowlarr.nix is set up on the laptop as the spec says. Run: scripts/nix.sh sh tests/prowlarr-options.sh
c=.#nixosConfigurations.indehome.config
r=0
chk() { v=$(nix eval --json "$c.$1" 2>/dev/null || echo MISSING); if [ "$v" = "$2" ]; then echo "ok   $1"; else echo "FAIL $1 = $v (want $2)"; r=1; fi; }
hasnt() { v=$(nix eval --json "$c.$1" 2>/dev/null) || { echo "FAIL $1 MISSING"; r=1; return; }; if printf '%s' "$v" | grep -qF "$2"; then echo "FAIL $1 has $2"; r=1; else echo "ok   $1 lacks $2"; fi; }
has() { if nix eval --json "$c.$1" 2>/dev/null | grep -qF "$2"; then echo "ok   $1 has $2"; else echo "FAIL $1 lacks $2"; r=1; fi; }
# On the host, not in surf (the spec's "searching leaves the VPN").
for s in prowlarr flaresolverr prowlarr-setup; do
  chk systemd.services.$s.vpnConfinement.enable false
done
chk systemd.services.prowlarr.serviceConfig.MemoryMax '"768M"'
chk systemd.services.flaresolverr.serviceConfig.MemoryMax '"1G"'
hasnt systemd.services.prowlarr.wantedBy surf.service  # would skip surf's 30 s retry delay
hasnt systemd.services.flaresolverr.wantedBy surf.service
hasnt systemd.services.surf.serviceConfig.ExecStartPost prowlarr.service
hasnt systemd.services.surf.serviceConfig.ExecStartPost flaresolverr.service
has systemd.services.surf.serviceConfig.ExecStartPost 'start --no-block qbittorrent.service'
# Only qBittorrent's web UI is mapped into the namespace.
hasnt vpnNamespaces.surf.portMappings 9696
hasnt vpnNamespaces.surf.portMappings 8191
# The web page: home network only, never the VPS tunnel. FlareSolverr: loopback only.
has networking.firewall.extraInputRules 'ip saddr 192.168.1.0/24 tcp dport 9696 accept'
rules=$(nix eval --raw "$c.networking.firewall.extraInputRules" 2>/dev/null)
if printf '%s\n' "$rules" | grep '10\.77' | grep -qE '9696|8191'; then echo "FAIL a rule opens 9696/8191 to 10.77"; r=1; else echo "ok   no 10.77 rule for 9696/8191"; fi
if printf '%s\n' "$rules" | grep -q 8191; then echo "FAIL a rule opens 8191"; r=1; else echo "ok   no rule opens 8191"; fi
chk systemd.services.flaresolverr.environment.HOST '"127.0.0.1"'
has vpnNamespaces.surf.allowedIngress '"192.168.15.5"'
hasnt vpnNamespaces.surf.allowedIngress '10.77'
hasnt networking.firewall.allowedTCPPorts 9696
hasnt networking.firewall.allowedTCPPorts 8191
chk services.prowlarr.openFirewall false
chk services.flaresolverr.openFirewall false
chk services.flaresolverr.port 8191
chk systemd.services.prowlarr.environment.PROWLARR__SERVER__PORT '"9696"'
chk systemd.services.prowlarr.environment.PROWLARR__LOG__LEVEL '"info"'
chk systemd.services.prowlarr.environment.PROWLARR__LOG__ANALYTICSENABLED '"false"'
chk systemd.services.prowlarr.environment.PROWLARR__AUTH__METHOD '"Forms"'
chk systemd.services.prowlarr.environment.PROWLARR__AUTH__REQUIRED '"Enabled"'
chk systemd.services.prowlarr.environment.PROWLARR__UPDATE__MECHANISM '"external"'
# The API key comes from the sops-rendered environment file, never the store.
chk services.prowlarr.environmentFiles '["/run/secrets/rendered/prowlarr.env"]'
hasnt systemd.services.prowlarr.environment APIKEY
has sops.secrets.prowlarr_api_key.restartUnits prowlarr.service
for s in prowlarr_password rutracker_username rutracker_password; do
  has sops.secrets.$s.restartUnits prowlarr-setup.service
done
# Setup service: oneshot after Prowlarr, root with a read-only system and a private state dir.
chk systemd.services.prowlarr-setup.serviceConfig.Type '"oneshot"'
has systemd.services.prowlarr-setup.after prowlarr.service
has systemd.services.prowlarr-setup.partOf prowlarr.service
has systemd.services.prowlarr-setup.wantedBy prowlarr.service
# Retried every 30 s when Prowlarr is slow or a call fails, but bounded: a lasting failure ends
# up in `systemctl --failed`.
chk systemd.services.prowlarr-setup.serviceConfig.Restart '"on-failure"'
chk systemd.services.prowlarr-setup.serviceConfig.RestartSec 30
chk systemd.services.prowlarr-setup.unitConfig.StartLimitIntervalSec '"1h"'
chk systemd.services.prowlarr-setup.unitConfig.StartLimitBurst 20
# Active after a run, so a deploy that changes the declaration restarts it (restartTriggers).
chk systemd.services.prowlarr-setup.serviceConfig.RemainAfterExit true
has systemd.services.prowlarr-setup.restartTriggers arr-setup.json
chk systemd.services.prowlarr-setup.serviceConfig.CapabilityBoundingSet '""'
chk systemd.services.prowlarr-setup.serviceConfig.RestrictAddressFamilies '["AF_INET","AF_INET6","AF_UNIX"]'
chk systemd.services.prowlarr-setup.serviceConfig.SystemCallFilter '"@system-service"'
chk systemd.services.prowlarr-setup.serviceConfig.StateDirectory '"arr-setup"'
chk systemd.services.prowlarr-setup.serviceConfig.StateDirectoryMode '"0700"'
chk systemd.services.prowlarr-setup.serviceConfig.ProtectSystem '"strict"'
chk systemd.services.prowlarr-setup.serviceConfig.NoNewPrivileges true
# The rendered declaration (the JSON file the setup service runs with): six indexers, secrets only
# as /run/secrets paths (secretFields, apiKeyFile, passwordFile), no other login field.
d='l: let d = (builtins.fromJSON (builtins.readFile (builtins.head l))).prowlarr; in'
dchk() { v=$(nix eval --json "$c.systemd.services.prowlarr-setup.restartTriggers" --apply "$d $1" 2>/dev/null || echo MISSING); if [ "$v" = "$2" ]; then echo "ok   declaration: $1"; else echo "FAIL declaration: $1 = $v (want $2)"; r=1; fi; }
dchk 'map (i: i.name) d.indexers' '["1337x","The Pirate Bay","YTS","Nyaa","EZTV","RuTracker"]'
dchk '[ d.apiKeyFile d.login.passwordFile ]' '["/run/secrets/prowlarr_api_key","/run/secrets/prowlarr_password"]'
dchk 'map (i: i.secretFields) d.indexers' '[{},{},{},{},{},{"password":"/run/secrets/rutracker_password","username":"/run/secrets/rutracker_username"}]'
dchk 'builtins.filter (n: builtins.match "(.*[Pp]assword.*|.*[Uu]sername.*|.*[Aa]pi[Kk]ey.*)" n != null) (builtins.concatMap (i: builtins.attrNames i.fields) d.indexers)' '[]'
dchk 'map (i: i.redirect) d.indexers' '[false,false,false,false,false,false]'
dchk 'builtins.attrNames d.login' '["passwordFile","username"]'
chk services.restic.backups.drive.paths '["/home","/var/lib"]'
exit $r
