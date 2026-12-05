{ ... }:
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
    ../../modules/postgres.nix
    ../../modules/matrix.nix
    ../../modules/wordle-bot.nix
    ../../modules/media-storage.nix
    ../../modules/surfshark.nix
    ../../modules/qbittorrent.nix
    ../../modules/prowlarr.nix
    ../../modules/arr.nix
  ];

  # The VPS's WireGuard public key (public; from /etc/wireguard/vps.pub on the VPS).
  indehome.wireguard.vpsPublicKey = "5ze1wN7NeREq//HxlIc1FeoiNtxoNcUJQZZFEPYWHFE=";
}
