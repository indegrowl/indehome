# Secrets come from /home/home/data/secrets.yml on the laptop, never from this repo.
# The laptop decrypts it with its own SSH host key.
{ config, lib, inputs, ... }:
let
  names = [
    "wifi_ssid"
    "wifi_psk"
    "wg_private_key"
    "wg_endpoint"
    "restic_password"
    "rclone_client_id"
    "rclone_client_secret"
    "rclone_token"
    "surfshark_private_key"
    "qbittorrent_password"
    "qbittorrent_password_pbkdf2"
    "prowlarr_password"
    "prowlarr_api_key"
    "rutracker_username"
    "rutracker_password"
    "radarr_password"
    "radarr_api_key"
    "sonarr_password"
    "sonarr_api_key"
    "matrix_domain"
    "matrix_mas_secret"
    "mas_encryption_key"
    "mas_signing_key"
    "matrix_password_indegrowl"
    "matrix_password_lunastixx"
    "matrix_password_wordle"
  ];
in
{
  imports = [ inputs.sops-nix.nixosModules.sops ];

  sops.defaultSopsFile = "/home/home/data/secrets.yml";
  sops.validateSopsFiles = false;
  sops.age.sshKeyPaths = [ "/etc/ssh/ssh_host_ed25519_key" ];

  sops.secrets = lib.genAttrs names (_: { })
    // { home_password_hash.neededForUsers = true; };

  users.mutableUsers = false;
  users.users.home.hashedPasswordFile = config.sops.secrets.home_password_hash.path;
}
