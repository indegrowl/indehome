# The `surf` network namespace (VPN-Confinement): its only way out is Surfshark's WireGuard.
# If the tunnel is down, nothing in the namespace reaches anything (kill switch); services join
# it with `systemd.services.<name>.vpnConfinement = { enable = true; vpnNamespace = "surf"; }`.
#
# The server is pinned (Singapore, its public key below): the repo says which server is in use,
# and if Surfshark changes the key the tunnel stops working instead of going somewhere else.
#
# The WireGuard file is written at every start of surf.service into /run/surf/wg.conf (root, 0600)
# with the private key from secrets.yml, so the key never reaches this repo or the Nix store. The
# interface address is a plain option: Surfshark gives every client the same one (not secret). The endpoint is
# the IPv4 address the pinned hostname resolves to on the host at that moment: VPN-Confinement's
# start script needs an IP, since the namespace has no DNS until the tunnel is up. If the name
# doesn't resolve yet (boot before Wi-Fi, a DNS hiccup), surf.service fails and retries every 30 s.
#
# Host firewall: VPN-Confinement adds iptables rules (iptables-nft, its own `ip nat` table) for
# the port mappings. They live next to the NixOS nftables firewall: with
# networking.nftables.flushRuleset off (the default here), a firewall reload only replaces the
# NixOS tables, so the mappings survive it.
#
# Forwarding: VPN-Confinement turns on IP forwarding host-wide, and its DNAT matches any source and
# interface (Wi-Fi, the VPS tunnel wg0, ...). So this module (1) turns on the NixOS forward filter
# (default drop: the laptop routes nothing between Wi-Fi and wg0), and (2) adds table
# `inet surf-ingress`: a new connection into the namespace's bridge is dropped unless its source
# is in allowedIngress. That can't go in extraForwardRules: the NixOS forward chain accepts every
# DNATed connection ("allow port forward") before reaching them. A drop in any forward chain is
# final, so this table's verdict holds whatever the NixOS chain says.
#
# allowedIngress 192.168.15.5: the host reaches qBittorrent's web UI over the bridge
# (modules/qbittorrent.nix). Nothing in the namespace needs to reach the host (Prowlarr and
# FlareSolverr run on the host since 2026-12-05).
{ config, lib, pkgs, inputs, ... }:
let
  cfg = config.indehome.surfshark;
  inherit (lib) mkOption types;
  getent = "${pkgs.getent}/bin/getent";
  awk = "${pkgs.gawk}/bin/awk";
  # Unique: several modules add the bridge address.
  ingress = lib.unique cfg.allowedIngress;
  ingress4 = lib.filter (a: !lib.hasInfix ":" a) ingress;
  ingress6 = lib.filter (a: lib.hasInfix ":" a) ingress;
  set = l: "{ ${lib.concatStringsSep ", " l} }";
in
{
  imports = [ inputs.vpn-confinement.nixosModules.default ];

  options.indehome.surfshark = {
    endpointHost = mkOption {
      type = types.str;
      default = "sg-sng.prod.surfshark.com";
      description = "Pinned Surfshark server, resolved to an IPv4 address at each start of surf.service.";
    };
    endpointPort = mkOption {
      type = types.port;
      default = 51820;
      description = "The server's WireGuard port.";
    };
    publicKey = mkOption {
      type = types.str;
      # Surfshark's server list, 2026-12-04 (public, not secret).
      default = "MGfgkhJsMVMTO33h1wr76+z6gQr/93VcGdClfbaPsnU=";
      description = "The pinned server's WireGuard public key.";
    };
    dns = mkOption {
      type = types.listOf types.str;
      default = [ "162.252.172.57" "149.154.159.92" ];
      description = "DNS servers inside the tunnel (Surfshark's); the namespace may use no other.";
    };
    privateKeyFile = mkOption {
      type = types.str;
      default = config.sops.secrets.surfshark_private_key.path;
      description = "File holding the WireGuard private key.";
    };
    address = mkOption {
      type = types.str;
      default = "10.14.0.2/16";
      description = "Interface address(es). Surfshark gives every WireGuard client this address; not secret.";
    };
    watchdog.maxHandshakeAge = mkOption {
      type = types.ints.positive;
      default = 180;
      description = "Seconds without a WireGuard handshake after which surf-watchdog restarts surf.service.";
    };
    allowedIngress = mkOption {
      type = types.listOf types.str;
      default = [ ];
      description = ''
        Sources allowed to reach the namespace's mapped ports. The home LAN is always in it (set
        below as a normal definition, so other modules' entries are added to it, not replacing it).
      '';
    };
  };

  config = {
    indehome.surfshark.allowedIngress = [ "192.168.1.0/24" ];

    assertions = [{
      assertion = config.networking.nftables.enable && config.networking.firewall.enable;
      message = "modules/surfshark.nix: its forward rules need the nftables firewall.";
    }];

    # NetworkManager must leave the namespace's bridge and veth links alone.
    networking.networkmanager.unmanaged = lib.mkIf config.networking.networkmanager.enable [
      "interface-name:surf-br"
      "interface-name:veth-surf*"
    ];

    networking.firewall.filterForward = true;
    networking.nftables.tables.surf-ingress = {
      family = "inet";
      content = ''
        chain forward {
          type filter hook forward priority filter; policy accept;
          ${lib.optionalString (ingress4 != [ ]) "oifname \"surf-br\" ct state new ip saddr ${set ingress4} accept"}
          ${lib.optionalString (ingress6 != [ ]) "oifname \"surf-br\" ct state new ip6 saddr ${set ingress6} accept"}
          oifname "surf-br" ct state new counter drop comment "source not in allowedIngress"
        }
      '';
    };

    vpnNamespaces.surf = {
      enable = true;
      wireguardConfigFile = "/run/surf/wg.conf";
      allowedIngress = ingress;
    };

    # The namespace restarts when the Surfshark key changes.
    sops.secrets.surfshark_private_key.restartUnits = [ "surf.service" ];

    systemd.services.surf = {
      preStart = ''
        set -eu
        umask 077
        ip=$(${getent} ahostsv4 ${lib.escapeShellArg cfg.endpointHost} | ${awk} 'NR == 1 { print $1 }') || true
        if [ -z "$ip" ]; then
          echo "surf: "${lib.escapeShellArg cfg.endpointHost}" does not resolve (yet); retrying in 30 s" >&2
          exit 1
        fi
        key=$(cat ${lib.escapeShellArg cfg.privateKeyFile})
        if [ -z "$key" ]; then
          echo "surf: the private key file "${lib.escapeShellArg cfg.privateKeyFile}" is empty" >&2
          exit 1
        fi
        {
          echo "[Interface]"
          echo "PrivateKey = $key"
          echo "Address = ${cfg.address}"
          echo "DNS = ${lib.concatStringsSep ", " cfg.dns}"
          echo
          echo "[Peer]"
          echo "PublicKey = ${cfg.publicKey}"
          echo "AllowedIPs = ${if lib.hasInfix ":" cfg.address then "0.0.0.0/0, ::/0" else "0.0.0.0/0"}"
          echo "Endpoint = $ip:${toString cfg.endpointPort}"
          echo "PersistentKeepalive = 25"
        } > /run/surf/wg.conf.new
        mv /run/surf/wg.conf.new /run/surf/wg.conf
      '';
      serviceConfig = {
        RuntimeDirectory = "surf";
        RuntimeDirectoryMode = "0700";
        Restart = "on-failure";
        RestartSec = 30;
      };
      unitConfig.StartLimitIntervalSec = 0;
    };

    # Watchdog. surf.service is a oneshot that stays "active" once the tunnel is set up, and the
    # endpoint IP is looked up only at its start: if that server stops answering (Surfshark
    # retires the IP, an outage), surf stays active, nothing gets through, and qBittorrent goes
    # quiet until the next reboot or deploy. Every 5 min this checks the newest WireGuard
    # handshake on surf0 (with traffic, WireGuard renews it about every 2 min): none for
    # maxHandshakeAge seconds, or none at all since surf started that long ago, means the tunnel
    # is dead, so surf.service is restarted. That looks the hostname up again, and surf's
    # ExecStartPost brings qBittorrent back. If surf isn't active, its own Restart= handles it.
    systemd.services.surf-watchdog = {
      description = "Restart surf.service if its WireGuard tunnel is dead";
      serviceConfig.Type = "oneshot";
      path = [ pkgs.iproute2 pkgs.wireguard-tools pkgs.gawk pkgs.coreutils config.systemd.package ];
      script = ''
        set -u
        max=${toString cfg.watchdog.maxHandshakeAge}
        systemctl is-active --quiet surf.service || exit 0
        now=$(date +%s)
        since=$(date -d "$(systemctl show -p ActiveEnterTimestamp --value surf.service)" +%s) || since=0
        newest=$(ip netns exec surf wg show surf0 latest-handshakes | awk '$2 > n { n = $2 } END { print n + 0 }') || newest=0
        if [ "$newest" -gt 0 ]; then
          [ $((now - newest)) -gt "$max" ] || exit 0
          why="last handshake $((now - newest)) s ago"
        else
          [ $((now - since)) -gt "$max" ] || exit 0
          why="no handshake since surf started $((now - since)) s ago"
        fi
        echo "surf-watchdog: $why (limit $max s); restarting surf.service"
        systemctl restart --no-block surf.service
      '';
    };
    systemd.timers.surf-watchdog = {
      wantedBy = [ "timers.target" ];
      timerConfig = { OnBootSec = "5min"; OnUnitActiveSec = "5min"; };
    };
  };
}
