# VM test: the `surf` namespace leaves only through the WireGuard tunnel. A `vpn` node plays
# Surfshark (WireGuard server, DNS and a "what's my IP" page inside the tunnel); nothing here
# contacts the real Surfshark. Checks: traffic exits from the tunnel address, no LAN and no DNS
# outside the tunnel, the generated wg config is private with an IP endpoint, the mapped web port
# answers the LAN only, the kill switch holds when the server is unreachable, and an endpoint that
# doesn't resolve at start is retried until it does, and the watchdog restarts a tunnel whose
# handshake went stale. qBittorrent runs inside the namespace with
# its declared settings and login; its web UI is the mapped port.
{ pkgs, inputs }:
let
  keys = import "${inputs.nixpkgs}/nixos/tests/wireguard/snakeoil-keys.nix";
  laptopKey = keys.peer0;
  vpnKey = keys.peer1;
  vpnPublicKey = pkgs.lib.removeSuffix "\n" vpnKey.publicKey;

  # Run a command inside the namespace the way a confined service sees it: the host's nscd
  # socket hidden (VPN-Confinement makes /run/nscd inaccessible to its services), so name
  # lookups use the namespace's resolv.conf. Plain `ip netns exec` would ask the host's nscd.
  inSurf = pkgs.writeShellScriptBin "in-surf" ''
    exec ip netns exec surf unshare --mount sh -c 'mount -t tmpfs none /run/nscd && exec "$@"' in-surf "$@"
  '';

  # Hash of the test password `test-pass`, made with the repo's script (fixed salt: reproducible).
  qbtHash = pkgs.runCommand "qbt-test-hash" { nativeBuildInputs = [ pkgs.python3 ]; } ''
    printf 'test-pass\n' | QBT_SALT_B64=AAAAAAAAAAAAAAAAAAAAAA== python3 ${../scripts/qbt-password-hash.py} > $out
  '';

  client = vlan: ip: { lib, ... }: {
    virtualisation.vlans = [ vlan ];
    networking.interfaces.eth1.ipv4.addresses = lib.mkForce [{ address = ip; prefixLength = 24; }];
    environment.systemPackages = [ pkgs.curl pkgs.dnsutils pkgs.iputils ];
  };
in
pkgs.testers.runNixOSTest {
  name = "qbittorrent-vpn";
  node.specialArgs = { inherit inputs; };
  nodes = {
    laptop = { lib, pkgs, ... }: {
      imports = [ ../modules/secrets.nix ../modules/surfshark.nix ../modules/media-storage.nix ../modules/qbittorrent.nix ];
      users.users.home.isNormalUser = true; # secrets.nix sets its password file; base.nix (not imported) declares it
      virtualisation.vlans = [ 1 2 ];
      networking.interfaces.eth1.ipv4.addresses = lib.mkForce [{ address = "192.168.1.5"; prefixLength = 24; }];
      networking.interfaces.eth2.ipv4.addresses = lib.mkForce [{ address = "192.168.2.5"; prefixLength = 24; }];
      # As on the laptop (modules/network.nix).
      networking.nftables.enable = true;
      networking.firewall.enable = true;

      indehome.surfshark = {
        endpointHost = "vpn";
        publicKey = vpnPublicKey;
        dns = [ "10.14.0.1" ];
        privateKeyFile = "/etc/surf-test/private_key";
        watchdog.maxHandshakeAge = 30; # short, so the test needn't wait 3 min for a stale handshake
      };
      # The watchdog runs only when the test starts it: with the short threshold above, the timer
      # would restart surf in the middle of other subtests (tests/surfshark-options.sh checks the
      # timer is on for the laptop).
      systemd.timers.surf-watchdog.wantedBy = lib.mkForce [ ];
      environment.etc."surf-test/private_key" = { text = laptopKey.privateKey; mode = "0400"; };

      # The test system's dhcpcd must leave the namespace's links alone (the laptop runs NetworkManager).
      networking.dhcpcd.denyInterfaces = [ "surf-br" "veth-surf*" ];

      # Small images, as in tests/media-storage.nix.
      indehome.media.imageSize = "1G";
      indehome.music.imageSize = "512M";
      virtualisation.diskSize = 4096;
      virtualisation.memorySize = 2048;

      indehome.qbittorrent.passwordHashFile = "/etc/qbt-test/hash";
      environment.etc."qbt-test/hash" = { source = qbtHash; mode = "0400"; };

      environment.systemPackages = [ pkgs.curl pkgs.dnsutils pkgs.wireguard-tools inSurf ];
    };

    # Fake Surfshark: WireGuard server, DNS and "what's my IP" inside the tunnel.
    vpn = { lib, ... }: {
      networking.interfaces.eth1.ipv4.addresses = lib.mkForce [{ address = "192.168.1.20"; prefixLength = 24; }];
      # The test's /etc/hosts maps each node name to its primary address; without this, `vpn`
      # would also map to the address the test framework picked for it (192.168.1.4).
      networking.primaryIPAddress = lib.mkForce "192.168.1.20";
      networking.wireguard.interfaces.wg0 = {
        ips = [ "10.14.0.1/16" ];
        listenPort = 51820;
        privateKeyFile = toString (pkgs.writeText "vpn-key" vpnKey.privateKey);
        peers = [{ publicKey = laptopKey.publicKey; allowedIPs = [ "10.14.0.2/32" ]; }];
      };
      networking.firewall.allowedUDPPorts = [ 51820 53 ];
      networking.firewall.allowedTCPPorts = [ 80 ];
      networking.firewall.trustedInterfaces = [ "wg0" ];
      services.dnsmasq = {
        enable = true;
        resolveLocalQueries = false;
        settings = {
          # Also on the LAN side, so "no DNS outside the tunnel" is refused by the namespace,
          # not by a missing server (the `lan` node checks it answers).
          listen-address = [ "10.14.0.1" "192.168.1.20" ];
          bind-dynamic = true;
          no-resolv = true;
          address = "/whatsmyip.test/10.14.0.1";
        };
      };
      services.nginx = {
        enable = true;
        virtualHosts.tunnel = {
          listen = [{ addr = "10.14.0.1"; port = 80; }];
          locations."/".return = "200 $remote_addr";
        };
        virtualHosts.lan = {
          listen = [{ addr = "192.168.1.20"; port = 80; }];
          locations."/".return = "200 lan";
        };
      };
      systemd.services.nginx = {
        after = [ "wireguard-wg0.service" ];
        requires = [ "wireguard-wg0.service" ];
      };
    };

    lan = client 1 "192.168.1.4";
    outside = client 2 "192.168.2.50";
  };
  testScript = ''
    import json
    from datetime import timedelta

    conf = "/var/lib/qBittorrent/qBittorrent/config/qBittorrent.conf"

    start_all()
    vpn.wait_for_unit("nginx.service")
    vpn.wait_for_unit("dnsmasq.service")

    with subtest("tunnel is up and is the only way out"):
        laptop.wait_for_unit("surf.service")
        laptop.succeed("in-surf curl -sf --max-time 5 http://whatsmyip.test | grep -qx 10.14.0.2")
        lan.succeed("curl -sf --max-time 5 http://192.168.1.20 | grep -qx lan")  # the LAN page is there
        laptop.fail("ip netns exec surf curl -sf --max-time 5 http://192.168.1.20")  # new connections to the LAN refused

    with subtest("no DNS outside the tunnel"):
        laptop.succeed("ip netns exec surf dig +time=2 +tries=1 @10.14.0.1 whatsmyip.test | grep -q 10.14.0.1")
        lan.succeed("dig +time=2 +tries=1 @192.168.1.20 whatsmyip.test | grep -q 10.14.0.1")  # the LAN-side server answers
        laptop.fail("ip netns exec surf dig +time=2 +tries=1 @192.168.1.20 whatsmyip.test")

    with subtest("wg config is private and holds an IP endpoint"):
        laptop.succeed("test \"$(stat -c %a /run/surf/wg.conf)\" = 600")
        laptop.succeed("grep -qE '^Endpoint *= *192\\.168\\.1\\.20:51820$' /run/surf/wg.conf")

    with subtest("web port: LAN yes, other subnets no"):
        laptop.wait_for_unit("qbittorrent.service")
        lan.wait_until_succeeds("curl -sf --max-time 5 http://192.168.1.5:8080/ -o /dev/null", timeout=timedelta(seconds=60))
        laptop.succeed("systemctl reload nftables.service")  # a firewall reload keeps the port mapping
        lan.succeed("curl -sf --max-time 5 http://192.168.1.5:8080/ -o /dev/null")
        laptop.succeed("nft list chain inet surf-ingress forward | grep -qE 'ip saddr .*192\\.168\\.1\\.0/24.* accept'")
        laptop.succeed("nft list chain inet surf-ingress forward | grep -qE 'counter packets 0 '")  # LAN traffic never hit the drop
        outside.succeed("ping -c 1 -W 2 192.168.2.5")  # the laptop is reachable from there
        outside.fail("curl -sf --max-time 5 http://192.168.2.5:8080/")
        # Also to the laptop's LAN address (like a connection arriving over the VPS tunnel).
        outside.succeed("ip route add 192.168.1.5/32 via 192.168.2.5")
        outside.fail("curl -sf --max-time 5 http://192.168.1.5:8080/")
        # Refused by the forward rule itself, not only by the reply path.
        laptop.succeed("nft list chain inet surf-ingress forward | grep -qE 'counter packets [1-9]'")

    with subtest("kill switch: Surfshark unreachable means nothing gets out"):
        laptop.succeed("nft add table inet killtest; nft add chain inet killtest out '{ type filter hook output priority 0; }'; nft add rule inet killtest out udp dport 51820 drop")
        laptop.fail("in-surf curl -sf --max-time 5 http://whatsmyip.test")
        laptop.fail("ip netns exec surf curl -sf --max-time 5 http://10.14.0.1")
        laptop.fail("ip netns exec surf curl -sf --max-time 5 http://192.168.1.20")
        laptop.succeed("nft delete table inet killtest")
        laptop.wait_until_succeeds("in-surf curl -sf --max-time 5 http://whatsmyip.test", timeout=timedelta(seconds=60))

    with subtest("endpoint not resolvable at start: retries, then comes up"):
        laptop.succeed("systemctl stop surf.service; mv /etc/hosts /etc/hosts.bak; grep -v ' vpn$' /etc/hosts.bak > /etc/hosts")
        laptop.fail("getent ahostsv4 vpn")
        laptop.succeed("systemctl start --no-block surf.service")
        laptop.sleep(duration=timedelta(seconds=5))
        laptop.fail("systemctl is-active surf.service")
        # The 30 s retry delay holds: nothing (e.g. a qBittorrent job) restarts surf at once.
        laptop.sleep(duration=timedelta(seconds=10))
        laptop.fail("systemctl is-active surf.service")
        laptop.succeed("test \"$(systemctl show -p NRestarts --value surf.service)\" -le 1")
        laptop.fail("journalctl -b -u surf.service | grep -q 'immediately on client request'")
        laptop.succeed("rm /etc/hosts; mv /etc/hosts.bak /etc/hosts")
        laptop.wait_for_unit("surf.service", timeout=timedelta(seconds=90))
        laptop.wait_until_succeeds("in-surf curl -sf --max-time 5 http://whatsmyip.test", timeout=timedelta(seconds=60))
        # qBittorrent was stopped with surf (BindsTo); it must come back on its own.
        laptop.wait_for_unit("qbittorrent.service", timeout=timedelta(seconds=90))
        lan.wait_until_succeeds("curl -sf --max-time 5 http://192.168.1.5:8080/ -o /dev/null", timeout=timedelta(seconds=60))

    with subtest("qBittorrent runs in the namespace and its web UI is LAN-only"):
        laptop.wait_for_unit("qbittorrent.service")
        laptop.succeed("ip netns pids surf | grep -qx $(systemctl show -p MainPID --value qbittorrent.service)")
        lan.wait_until_succeeds("curl -sf --max-time 5 http://192.168.1.5:8080/ -o /dev/null", timeout=timedelta(seconds=60))
        outside.fail("curl -sf --max-time 5 http://192.168.2.5:8080/")

    # qBittorrent 5.3 answers a good login with 204 and a session cookie (QBT_SID_<port>), no "Ok." body;
    # a wrong one with 401.
    def login():
        lan.succeed("rm -f /tmp/jar; curl -sf -c /tmp/jar -o /dev/null -w '%{http_code}' -d 'username=admin&password=test-pass' http://192.168.1.5:8080/api/v2/auth/login | grep -qx 204")
        lan.succeed("grep -qP '\\tQBT_SID_8080\\t.+' /tmp/jar")

    with subtest("declared login works, wrong password refused"):
        login()
        lan.succeed("curl -s -o /dev/null -w '%{http_code}' -d 'username=admin&password=wrong' http://192.168.1.5:8080/api/v2/auth/login | grep -qx 401")
        lan.fail("curl -sf -c /tmp/jar2 -d 'username=admin&password=wrong' http://192.168.1.5:8080/api/v2/auth/login")
        lan.fail("grep -q QBT_SID /tmp/jar2")

    def prefs():
        return json.loads(lan.succeed("curl -sf -b /tmp/jar http://192.168.1.5:8080/api/v2/app/preferences"))

    with subtest("declared settings are in force"):
        login()
        p = prefs()
        want = {
            "save_path": "/srv/media/downloads",
            "temp_path_enabled": False,
            "max_seeding_time_enabled": True,
            "max_seeding_time": 10080,
            "max_ratio_enabled": False,
            "max_ratio_act": 0,  # ShareLimitAction::Stop in qBittorrent 5.x
            "listen_port": 51413,
            "current_network_interface": "surf0",
            "dht": True,
            "pex": True,
            "lsd": True,
            "upnp": False,
            "encryption": 0,  # prefer
            "add_stopped_enabled": False,
            "queueing_enabled": False,
            "dl_limit": 0,
            "up_limit": 0,
        }
        for k, v in want.items():
            assert p.get(k) == v, f"{k} = {p.get(k)!r}, want {v!r}"

    with subtest("a setting changed in the web page is undone by a restart"):
        lan.succeed("curl -sf -b /tmp/jar --data-urlencode 'json={\"max_seeding_time\":5}' http://192.168.1.5:8080/api/v2/app/setPreferences")
        assert prefs()["max_seeding_time"] == 5
        # qBittorrent saves it itself (5 s timer, its UMask 0002): still unreadable for other users.
        laptop.wait_until_succeeds(f"grep -qxF 'Session\\GlobalMaxSeedingMinutes=5' {conf}", timeout=timedelta(seconds=30))
        print(laptop.succeed(f"stat -c '%a %U:%G %n' /var/lib/qBittorrent/qBittorrent /var/lib/qBittorrent/qBittorrent/config {conf}"))
        laptop.succeed("test \"$(stat -c %a /var/lib/qBittorrent/qBittorrent/config)\" = 700")
        laptop.fail(f"su -s /bin/sh nobody -c 'cat {conf}'")
        laptop.succeed("systemctl restart qbittorrent.service")
        lan.wait_until_succeeds("curl -sf --max-time 5 http://192.168.1.5:8080/ -o /dev/null", timeout=timedelta(seconds=60))
        login()
        assert prefs()["max_seeding_time"] == 10080

    with subtest("password hash never in the store or the unit"):
        laptop.succeed(f"test \"$(stat -c '%U %a' {conf})\" = 'qbittorrent 600'")
        laptop.succeed(f"grep -qF \"$(cat /etc/qbt-test/hash)\" {conf}")
        laptop.fail("grep -rqF \"$(cat /etc/qbt-test/hash)\" /etc/systemd/system/qbittorrent.service* $(systemctl show -p FragmentPath --value qbittorrent.service) $(systemctl cat qbittorrent.service | grep -o '/nix/store/[^ \"]*' | sort -u)")

    with subtest("files land in downloads, group media, group-writable"):
        laptop.succeed("systemd-run --wait -p User=qbittorrent -p UMask=0002 touch /srv/media/downloads/x")
        laptop.succeed("stat -c '%G %a' /srv/media/downloads/x | grep -qE '^media (664|2664)$'")
        # The service itself runs with that umask and the media group.
        laptop.succeed("test \"$(systemctl show -p UMask --value qbittorrent.service)\" = 0002")
        laptop.succeed("grep ^Groups: /proc/$(systemctl show -p MainPID --value qbittorrent.service)/status | grep -qw 2000")  # gid of media

    with subtest("restarting surf brings qBittorrent back"):
        pid = laptop.succeed("systemctl show -p MainPID --value qbittorrent.service").strip()
        laptop.succeed("systemctl restart surf.service")
        laptop.wait_for_unit("qbittorrent.service")
        assert laptop.succeed("systemctl show -p MainPID --value qbittorrent.service").strip() not in ("0", pid)
        lan.wait_until_succeeds("curl -sf --max-time 5 http://192.168.1.5:8080/ -o /dev/null", timeout=timedelta(seconds=90))

    def surf_id():
        return laptop.succeed("systemctl show -p InvocationID --value surf.service").strip()

    with subtest("watchdog: leaves a live tunnel alone, restarts a dead one"):
        laptop.succeed("systemctl cat surf-watchdog.timer")
        # Live: a fresh handshake right after a restart of surf.
        laptop.succeed("systemctl restart surf.service")
        laptop.wait_until_succeeds("ip netns exec surf wg show surf0 latest-handshakes | awk '$2 > 0 { f = 1 } END { exit !f }'", timeout=timedelta(seconds=30))
        before = surf_id()
        laptop.succeed("systemctl start surf-watchdog.service")
        laptop.sleep(duration=timedelta(seconds=3))
        assert surf_id() == before, "the watchdog restarted a live tunnel"
        laptop.succeed("systemctl is-active surf.service")
        # Dead: Surfshark unreachable (as in the kill-switch subtest) until the handshake is stale.
        laptop.succeed("nft add table inet killtest; nft add chain inet killtest out '{ type filter hook output priority 0; }'; nft add rule inet killtest out udp dport 51820 drop")
        laptop.wait_until_succeeds("test $(( $(date +%s) - $(ip netns exec surf wg show surf0 latest-handshakes | awk '{ print $2 }' | sort -n | tail -1) )) -gt 35", timeout=timedelta(seconds=90))
        laptop.succeed("systemctl start surf-watchdog.service")
        laptop.wait_until_succeeds(f"test \"$(systemctl show -p InvocationID --value surf.service)\" != {before}", timeout=timedelta(seconds=30))
        laptop.succeed("journalctl -b -u surf-watchdog.service | grep -q 'restarting surf.service'")
        laptop.succeed("nft delete table inet killtest")
        laptop.wait_for_unit("surf.service", timeout=timedelta(seconds=60))
        laptop.wait_until_succeeds("in-surf curl -sf --max-time 5 http://whatsmyip.test", timeout=timedelta(seconds=60))
        # qBittorrent comes back with surf.
        laptop.wait_for_unit("qbittorrent.service", timeout=timedelta(seconds=90))
        lan.wait_until_succeeds("curl -sf --max-time 5 http://192.168.1.5:8080/ -o /dev/null", timeout=timedelta(seconds=60))

    with subtest("no media image, no qBittorrent"):
        laptop.succeed("systemctl stop srv-media.mount")
        laptop.fail("systemctl is-active qbittorrent.service")
        laptop.succeed("systemctl start srv-media.mount qbittorrent.service")
        laptop.wait_for_unit("qbittorrent.service")
  '';
}
