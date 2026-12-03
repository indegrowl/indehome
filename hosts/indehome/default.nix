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
  ];

  # Placeholder until the owner sets up the VPS side (plan Task 9, step 2).
  # A wrong key builds fine but never completes a handshake.
  indehome.wireguard.vpsPublicKey = "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=";
}
