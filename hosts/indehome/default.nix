{ ... }:
{
  imports = [
    ./hardware-configuration.nix
    ../../modules/base.nix
    ../../modules/secrets.nix
    ../../modules/network.nix
  ];
}
