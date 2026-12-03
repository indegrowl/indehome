# Deploy = git push. comin pulls `main` from GitHub and switches to it; the connectivity
# guard rolls back a generation that loses the home network (see pkgs/connectivity-guard.sh).
{ config, lib, pkgs, inputs, ... }:
let
  cfg = config.indehome.guard;
  sshSource = builtins.head config.indehome.ssh.allowedSources;

  # Healthy = the router answers, sshd answers, and the firewall still lets the home network in.
  # (sshd is probed on loopback, which the firewall always allows, hence the explicit rule check.)
  health = pkgs.writeShellApplication {
    name = "connectivity-health";
    runtimeInputs = [ pkgs.iputils pkgs.openssh pkgs.nftables pkgs.gnugrep ];
    text = ''
      ping -c1 -W3 ${cfg.router} >/dev/null
      ssh-keyscan -T 5 127.0.0.1 >/dev/null 2>&1
      nft list chain inet nixos-fw input-allow | grep -F "tcp dport 22 accept" | grep -qF "${sshSource}"
    '';
  };

  guard = pkgs.writeShellApplication {
    name = "connectivity-guard";
    runtimeInputs = [ pkgs.bash pkgs.coreutils ];
    text = builtins.readFile ../pkgs/connectivity-guard.sh;
  };

  setProfile = ''${pkgs.nix}/bin/nix-env -p /nix/var/nix/profiles/system --set "$1"'';
  rollback = pkgs.writeShellScript "connectivity-guard-rollback" ''
    set -eu
    ${setProfile}
    "$1"/bin/switch-to-configuration switch
    # comin may be holding a connection that died with the network (see pkgs/comin-kick.sh).
    ${pkgs.systemd}/bin/systemctl try-restart --no-block comin.service
  '';
  bootRollback = pkgs.writeShellScript "connectivity-guard-boot-rollback" ''
    set -eu
    ${setProfile}
    "$1"/bin/switch-to-configuration boot
    ${pkgs.systemd}/bin/systemctl reboot
  '';
in
{
  imports = [ inputs.comin.nixosModules.comin ];

  options.indehome.guard.router = lib.mkOption {
    type = lib.types.str;
    default = "192.168.1.1";
    description = "Address that must answer ping for the system to count as connected.";
  };

  config = {
    services.comin = {
      enable = true;
      remotes = [{
        name = "origin";
        url = "https://github.com/indegrowl/indehome.git";
        branches.main.name = "main";
      }];
    };

    environment.systemPackages = [ health ];

    networking.networkmanager.dispatcherScripts = [{
      type = "basic";
      source = pkgs.writeShellScript "comin-kick" (builtins.readFile ../pkgs/comin-kick.sh);
    }];

    systemd.services.connectivity-guard = {
      description = "Roll back a generation that can't reach the home network";
      environment = {
        GUARD_HEALTH_CMD = "${health}/bin/connectivity-health";
        GUARD_ROLLBACK_CMD = "${rollback} \"$1\"";
        GUARD_BOOT_ROLLBACK_CMD = "${bootRollback} \"$1\"";
        GUARD_GRACE = "300";
        GUARD_CONFIRM = "3";
      };
      serviceConfig = {
        Type = "oneshot";
        StateDirectory = "connectivity-guard";
        ExecStart = "${guard}/bin/connectivity-guard";
      };
      # Never let a switch restart it mid-rollback.
      restartIfChanged = false;
    };

    systemd.timers.connectivity-guard = {
      wantedBy = [ "timers.target" ];
      timerConfig = {
        OnBootSec = "2min";
        OnUnitActiveSec = "60s";
      };
    };
  };
}
