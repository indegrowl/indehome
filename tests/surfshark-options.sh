# Checks that modules/surfshark.nix is set up on the laptop as the spec says. Run: scripts/nix.sh sh tests/surfshark-options.sh
c=.#nixosConfigurations.indehome.config
r=0
chk() { v=$(nix eval --json "$c.$1" 2>/dev/null || echo MISSING); if [ "$v" = "$2" ]; then echo "ok   $1"; else echo "FAIL $1 = $v (want $2)"; r=1; fi; }
has() { if nix eval --json "$c.$1" 2>/dev/null | grep -qF "$2"; then echo "ok   $1 has $2"; else echo "FAIL $1 lacks $2"; r=1; fi; }
hasnt() { v=$(nix eval --json "$c.$1" 2>/dev/null) || { echo "FAIL $1 MISSING"; r=1; return; }; if printf '%s' "$v" | grep -qF "$2"; then echo "FAIL $1 has $2"; r=1; else echo "ok   $1 lacks $2"; fi; }
chk indehome.surfshark.endpointHost '"sg-sng.prod.surfshark.com"'
chk indehome.surfshark.endpointPort 51820
chk indehome.surfshark.publicKey '"MGfgkhJsMVMTO33h1wr76+z6gQr/93VcGdClfbaPsnU="'
chk indehome.surfshark.dns '["162.252.172.57","149.154.159.92"]'
chk systemd.services.surf.serviceConfig.Restart '"on-failure"'
chk systemd.services.surf.serviceConfig.RestartSec 30
chk systemd.services.surf.unitConfig.StartLimitIntervalSec 0
chk vpnNamespaces.surf.wireguardConfigFile '"/run/surf/wg.conf"'
has vpnNamespaces.surf.allowedIngress '"192.168.1.0/24"'
hasnt vpnNamespaces.surf.allowedIngress '10.77'
has sops.secrets.surfshark_private_key.restartUnits surf.service
chk indehome.surfshark.address '"10.14.0.2/16"'
hasnt sops.secrets surfshark_address  # not a secret (every Surfshark client gets it)
# VPN-Confinement turns on forwarding: the forward filter is on, and only allowedIngress may enter surf-br.
chk networking.firewall.filterForward true
# The home LAN and the bridge (host apps reaching qBittorrent), nothing else.
has networking.nftables.tables.surf-ingress.content 'ip saddr { 192.168.15.5, 192.168.1.0/24 } accept'
# A firewall reload must not flush VPN-Confinement's iptables-nft port mappings.
chk networking.nftables.flushRuleset false
# NetworkManager leaves the namespace's links alone.
has networking.networkmanager.unmanaged '"interface-name:surf-br"'
has networking.networkmanager.unmanaged '"interface-name:veth-surf*"'
# The watchdog restarts a dead tunnel: timer on, every 5 min, 180 s without a handshake.
has systemd.timers.surf-watchdog.wantedBy '"timers.target"'
chk systemd.timers.surf-watchdog.timerConfig.OnUnitActiveSec '"5min"'
chk systemd.timers.surf-watchdog.timerConfig.OnBootSec '"5min"'
chk indehome.surfshark.watchdog.maxHandshakeAge 180
has systemd.services.surf-watchdog.script 'max=180'
exit $r
