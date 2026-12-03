# VM test: SSH is reachable only from the allowed sources, key login works with no
# secrets.yml present, root login is off, and fail2ban never bans the VPS tunnel address.
{ pkgs, inputs }:
let
  keys = import "${inputs.nixpkgs}/nixos/tests/ssh-keys.nix" pkgs;
  serverModule = { lib, ... }: {
    imports = [
      ../modules/base.nix
      ../modules/secrets.nix
      ../modules/network.nix
      ../modules/deploy.nix
    ];
    services.comin.enable = lib.mkForce false; # no GitHub in the test
    indehome.guard.router = "192.168.1.4";     # the `lan` node stands in for the router
    # The test VLAN is 192.168.1.0/24. Shrink the "home" range so `outside` (.50) is outside it.
    indehome.ssh.allowedSources = lib.mkForce [ "192.168.1.0/28" "10.77.0.1" ];
    networking.interfaces.eth1.ipv4.addresses = lib.mkForce [{ address = "192.168.1.5"; prefixLength = 24; }];
    networking.networkmanager.unmanaged = [ "eth0" "eth1" ];
    users.users.home.openssh.authorizedKeys.keys = [ keys.snakeOilPublicKey ];
  };
  client = ip: { lib, ... }: {
    networking.interfaces.eth1.ipv4.addresses = lib.mkForce [{ address = ip; prefixLength = 24; }];
    environment.etc."key" = { source = keys.snakeOilPrivateKey; mode = "0600"; };
  };
in
pkgs.testers.runNixOSTest {
  name = "ssh-firewall";
  node.specialArgs = { inherit inputs; };
  node.pkgsReadOnly = false; # base.nix sets nixpkgs.config.allowUnfree
  nodes = {
    server = serverModule;
    lan = client "192.168.1.4";
    outside = client "192.168.1.50";
  };
  testScript = ''
    start_all()
    server.wait_for_unit("sshd.service")
    server.wait_for_open_port(22)

    with subtest("LAN client logs in with its key, with no secrets.yml on the server"):
        server.succeed("test ! -e /home/home/data/secrets.yml")
        lan.wait_until_succeeds("ssh -o BatchMode=yes -o StrictHostKeyChecking=no -o ConnectTimeout=5 -i /etc/key home@192.168.1.5 true", timeout=60)

    with subtest("address outside the allowed sources is refused"):
        outside.fail("timeout 5 bash -c '</dev/tcp/192.168.1.5/22'")

    with subtest("root login off, only home allowed"):
        server.succeed("grep -qx 'PermitRootLogin no' /etc/ssh/sshd_config")
        server.succeed("grep -qx 'AllowUsers home' /etc/ssh/sshd_config")
        server.succeed("grep -qx 'PasswordAuthentication yes' /etc/ssh/sshd_config")

    with subtest("fail2ban never bans the VPS tunnel address"):
        server.wait_for_unit("fail2ban.service")
        server.succeed("grep -E '^ignoreip' /etc/fail2ban/jail.local | grep -q '10.77.0.1'")

    with subtest("health check passes, and fails once the SSH firewall rule is gone"):
        server.succeed("connectivity-health")
        server.succeed("nft flush chain inet nixos-fw input-allow")
        server.fail("connectivity-health")
  '';
}
