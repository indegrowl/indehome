# WireGuard tunnel to the VPS. The laptop dials out (works behind CGNAT) and opens no port.
# The VPS address is private, so the endpoint is set at runtime from secrets.yml,
# never written into this repo or the Nix store.
{ config, lib, pkgs, ... }:
let
  cfg = config.indehome.wireguard;
in
{
  options.indehome.wireguard.vpsPublicKey = lib.mkOption {
    type = lib.types.str;
    description = "The VPS's WireGuard public key (public, not secret).";
  };

  config = {
    networking.wireguard.interfaces.wg0 = {
      ips = [ "10.77.0.2/24" ];
      privateKeyFile = config.sops.secrets.wg_private_key.path;
      peers = [{
        name = "vps"; # unit: wireguard-wg0-peer-vps.service
        publicKey = cfg.vpsPublicKey;
        allowedIPs = [ "10.77.0.1/32" ];
        persistentKeepalive = 25;
      }];
    };

    # An edited endpoint in secrets.yml takes effect at the next switch.
    sops.secrets.wg_endpoint.restartUnits = [ "wg-endpoint.service" ];

    systemd.services.wg-endpoint = {
      description = "Point wg0 at the VPS (address from secrets.yml)";
      after = [ "wireguard-wg0.service" "wireguard-wg0-peer-vps.service" "network-online.target" ];
      wants = [ "network-online.target" ];
      requires = [ "wireguard-wg0.service" ];
      # Re-run whenever wg0 or the peer is (re)created: both forget the endpoint.
      partOf = [ "wireguard-wg0.service" "wireguard-wg0-peer-vps.service" ];
      wantedBy = [ "multi-user.target" "wireguard-wg0.service" "wireguard-wg0-peer-vps.service" ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        Restart = "on-failure";
        RestartSec = 30;
      };
      script = ''
        ${pkgs.wireguard-tools}/bin/wg set wg0 peer ${cfg.vpsPublicKey} \
          endpoint "$(cat ${config.sops.secrets.wg_endpoint.path})" \
          persistent-keepalive 25
      '';
    };
  };
}
