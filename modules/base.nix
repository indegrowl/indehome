# Basics carried over from the installer's configuration.nix, minus the desktop.
{ config, pkgs, ... }:
{
  boot.loader.systemd-boot.enable = true;
  boot.loader.efi.canTouchEfiVariables = true;

  networking.hostName = "indehome";

  time.timeZone = "Asia/Kolkata";
  i18n.defaultLocale = "en_IN";
  i18n.extraLocaleSettings = {
    LC_ADDRESS = "en_IN";
    LC_IDENTIFICATION = "en_IN";
    LC_MEASUREMENT = "en_IN";
    LC_MONETARY = "en_IN";
    LC_NAME = "en_IN";
    LC_NUMERIC = "en_IN";
    LC_PAPER = "en_IN";
    LC_TELEPHONE = "en_IN";
    LC_TIME = "en_IN";
  };

  users.users.home = {
    isNormalUser = true;
    description = "Home Server";
    extraGroups = [ "networkmanager" "wheel" ];
    # The desktop's key. Key login never depends on secrets.yml.
    openssh.authorizedKeys.keys = [
      "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIE9ADb8PK7JQh+8br3MuDkNiA1BJwX/qIvXin/yOZkZS indegrowl@bastion"
    ];
  };

  nixpkgs.config.allowUnfree = true;

  nix.settings.experimental-features = [ "nix-command" "flakes" ];
  nix.gc = {
    automatic = true;
    dates = "weekly";
    options = "--delete-older-than 30d";
  };

  zramSwap.enable = true;
  services.journald.settings.Journal.SystemMaxUse = "300M";

  environment.systemPackages = with pkgs; [
    git
    vim
    htop
    wireguard-tools
    restic
    rclone
    sops
  ];

  # First NixOS release installed on this machine. Never change.
  system.stateVersion = "26.11";
}
