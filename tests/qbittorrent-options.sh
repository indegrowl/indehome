# Checks that modules/qbittorrent.nix is set up on the laptop as the spec says. Run: scripts/nix.sh sh tests/qbittorrent-options.sh
c=.#nixosConfigurations.indehome.config
r=0
chk() { v=$(nix eval --json "$c.$1" 2>/dev/null || echo MISSING); if [ "$v" = "$2" ]; then echo "ok   $1"; else echo "FAIL $1 = $v (want $2)"; r=1; fi; }
hasnt() { v=$(nix eval --json "$c.$1" 2>/dev/null) || { echo "FAIL $1 MISSING"; r=1; return; }; if printf '%s' "$v" | grep -qF "$2"; then echo "FAIL $1 has $2"; r=1; else echo "ok   $1 lacks $2"; fi; }
has() { if nix eval --json "$c.$1" 2>/dev/null | grep -qF "$2"; then echo "ok   $1 has $2"; else echo "FAIL $1 lacks $2"; r=1; fi; }
chk systemd.services.qbittorrent.serviceConfig.MemoryMax '"1.5G"'
chk systemd.services.qbittorrent.serviceConfig.UMask '"0002"'
chk systemd.services.qbittorrent.vpnConfinement.enable true
chk systemd.services.qbittorrent.vpnConfinement.vpnNamespace '"surf"'
has systemd.services.qbittorrent.unitConfig.RequiresMountsFor '"/srv/media"'
has systemd.services.qbittorrent.unitConfig.RequiresMountsFor '"/srv/music"'
hasnt systemd.services.qbittorrent.wantedBy surf.service  # would skip surf's 30 s retry delay
has systemd.services.surf.serviceConfig.ExecStartPost 'start --no-block qbittorrent.service'
chk 'systemd.tmpfiles.settings.qbittorrent."/var/lib/qBittorrent/qBittorrent/config/".d.mode' '"700"'
chk 'systemd.tmpfiles.settings.qbittorrent."/var/lib/qBittorrent/qBittorrent/".d.mode' '"700"'
has users.users.qbittorrent.extraGroups '"media"'
chk services.qbittorrent.webuiPort 8080
chk services.qbittorrent.torrentingPort 51413
# The module's serverConfig would put the password hash in the Nix store.
chk services.qbittorrent.serverConfig '{}'
chk services.qbittorrent.configFile null
has vpnNamespaces.surf.portMappings '{"from":8080,"protocol":"tcp","to":8080}'
chk vpnNamespaces.surf.vpn.allowedTCPPorts '[51413]'
chk vpnNamespaces.surf.vpn.allowedUDPPorts '[51413]'
has vpnNamespaces.surf.allowedIngress '"192.168.15.5"'
has vpnNamespaces.surf.allowedIngress '"192.168.1.0/24"'
chk indehome.qbittorrent.passwordHashFile '"/run/secrets/qbittorrent_password_pbkdf2"'
has sops.secrets.qbittorrent_password_pbkdf2.restartUnits qbittorrent.service
# Port 8080 is not opened in the host firewall: only the mapping reaches it, from allowedIngress.
hasnt networking.firewall.allowedTCPPorts 8080
chk services.qbittorrent.openFirewall false
# 7-day seeding, no ratio limit, then stop; bound to the tunnel; declared login user.
conf=$(nix eval --raw "$c.systemd.services.qbittorrent.restartTriggers" --apply 'l: builtins.readFile (builtins.head l)' 2>/dev/null)
for line in 'Session\GlobalMaxSeedingMinutes=10080' 'Session\GlobalMaxRatio=-1' 'Session\ShareLimitAction=Stop' \
            'Session\Interface=surf0' 'Session\DefaultSavePath=/srv/media/downloads' 'Username=admin'; do
  if printf '%s\n' "$conf" | grep -qxF "$line"; then echo "ok   qBittorrent.conf has $line"; else echo "FAIL qBittorrent.conf lacks $line"; r=1; fi
done
if printf '%s\n' "$conf" | grep -q Password; then echo "FAIL qBittorrent.conf (store) holds a password"; r=1; else echo "ok   qBittorrent.conf (store) holds no password"; fi
chk services.restic.backups.drive.paths '["/home","/var/lib"]'
exit $r
