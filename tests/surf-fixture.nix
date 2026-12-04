# Shared VM-test fixture for services in the `surf` namespace (modules/surfshark.nix).
#   laptop:  module for the laptop node: LAN 192.168.1.5 (vlan 1) and 192.168.2.5 (vlan 2), the
#            nftables firewall as on the laptop, `indehome.surfshark` pointed at the fake server
#            with a test key, and the `in-surf` helper.
#   vpn:     fake Surfshark (WireGuard server, DNS and a "what's my IP" page inside the tunnel);
#            nothing here contacts the real Surfshark.
#   lan:     a home-network client (192.168.1.4).
#   outside: a client on another subnet (192.168.2.50, vlan 2).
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
{
  laptop = { lib, pkgs, ... }: {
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

    environment.systemPackages = [ pkgs.curl pkgs.dnsutils pkgs.wireguard-tools inSurf ];
  };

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
}
