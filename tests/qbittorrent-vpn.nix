# VM test: the `surf` namespace leaves only through the WireGuard tunnel. A `vpn` node plays
# Surfshark (WireGuard server, DNS and a "what's my IP" page inside the tunnel); nothing here
# contacts the real Surfshark. Checks: traffic exits from the tunnel address, no LAN and no DNS
# outside the tunnel, the generated wg config is private with an IP endpoint, the mapped web port
# answers the LAN only, the kill switch holds when the server is unreachable, and an endpoint that
# doesn't resolve at start is retried until it does.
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
      imports = [ ../modules/secrets.nix ../modules/surfshark.nix ];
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
        addressFile = "/etc/surf-test/address";
      };
      environment.etc."surf-test/private_key" = { text = laptopKey.privateKey; mode = "0400"; };
      environment.etc."surf-test/address".text = "10.14.0.2/16";

      # Test-only stand-in for qBittorrent's web UI (task 2 replaces it).
      vpnNamespaces.surf.portMappings = [ 8080 ];
      systemd.services.echo8080 = {
        wantedBy = [ "multi-user.target" ];
        vpnConfinement = { enable = true; vpnNamespace = "surf"; };
        serviceConfig = {
          ExecStart = "${pkgs.python3}/bin/python3 -m http.server 8080";
          WorkingDirectory = "/var/empty";
        };
      };

      environment.systemPackages = [ pkgs.curl pkgs.dnsutils inSurf ];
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
        laptop.wait_for_unit("echo8080.service")
        lan.wait_until_succeeds("curl -sf --max-time 5 http://192.168.1.5:8080/", timeout=60)
        laptop.succeed("systemctl reload nftables.service")  # a firewall reload keeps the port mapping
        lan.succeed("curl -sf --max-time 5 http://192.168.1.5:8080/")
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
        laptop.wait_until_succeeds("in-surf curl -sf --max-time 5 http://whatsmyip.test", timeout=60)

    with subtest("endpoint not resolvable at start: retries, then comes up"):
        laptop.succeed("systemctl stop surf.service; mv /etc/hosts /etc/hosts.bak; grep -v ' vpn$' /etc/hosts.bak > /etc/hosts")
        laptop.fail("getent ahostsv4 vpn")
        laptop.succeed("systemctl start --no-block surf.service")
        laptop.sleep(5)
        laptop.fail("systemctl is-active surf.service")
        laptop.succeed("rm /etc/hosts; mv /etc/hosts.bak /etc/hosts")
        laptop.wait_for_unit("surf.service", timeout=90)
        laptop.wait_until_succeeds("in-surf curl -sf --max-time 5 http://whatsmyip.test", timeout=60)
  '';
}
