# Deploy = git push. comin pulls `main` from GitHub and switches to it; the connectivity
# guard switches back if a new generation loses the home network.
{ config, pkgs, inputs, ... }:
let
  guard = pkgs.writeShellApplication {
    name = "connectivity-guard";
    runtimeInputs = [ pkgs.bash pkgs.coreutils pkgs.iputils pkgs.openssh pkgs.nix ];
    text = builtins.readFile ../pkgs/connectivity-guard.sh;
  };
  rollback = pkgs.writeShellScript "connectivity-guard-rollback" ''
    set -eu
    ${pkgs.nix}/bin/nix-env -p /nix/var/nix/profiles/system --set "$1"
    "$1"/bin/switch-to-configuration switch
  '';
in
{
  imports = [ inputs.comin.nixosModules.comin ];

  services.comin = {
    enable = true;
    remotes = [{
      name = "origin";
      url = "https://github.com/indegrowl/indehome.git";
      branches.main.name = "main";
    }];
  };

  systemd.services.connectivity-guard = {
    description = "Roll back a new generation that can't reach the home network";
    environment = {
      GUARD_HEALTH_CMD = "ping -c1 -W3 192.168.1.1 >/dev/null && ssh-keyscan -T 5 127.0.0.1 >/dev/null 2>&1";
      GUARD_ROLLBACK_CMD = "${rollback} \"$1\"";
      GUARD_GRACE = "300";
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
}
