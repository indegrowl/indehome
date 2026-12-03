{ lib, ... }:
{
  imports = [
    ./hardware-configuration.nix
    ../../modules/base.nix
    ../../modules/secrets.nix
    ../../modules/network.nix
    ../../modules/wireguard.nix
    ../../modules/laptop-server.nix
    ../../modules/deploy.nix
    ../../modules/backup.nix
  ];

  # The VPS's WireGuard public key (public; from /etc/wireguard/vps.pub on the VPS).
  indehome.wireguard.vpsPublicKey = "5ze1wN7NeREq//HxlIc1FeoiNtxoNcUJQZZFEPYWHFE=";

  # ROLLBACK TEST (Task 10 step 3): deliberately breaks networking; reverted right after.
  networking.networkmanager.enable = lib.mkForce false;
}
