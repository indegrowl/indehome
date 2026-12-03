# Wi-Fi, firewall, SSH and fail2ban.
# SSH is open only to the home network and the VPS end of the WireGuard tunnel.
{ config, lib, ... }:
let
  cfg = config.indehome.ssh;
in
{
  options.indehome.ssh.allowedSources = lib.mkOption {
    type = lib.types.listOf lib.types.str;
    default = [ "192.168.1.0/24" "10.77.0.1" ];
    description = "IPv4 addresses/ranges allowed to reach SSH (port 22).";
  };

  config = {
    networking.networkmanager = {
      enable = true;
      wifi.powersave = false;
      # Declared profile from secrets.yml. The installer's own connection in
      # /etc/NetworkManager/system-connections stays as a fallback.
      ensureProfiles = {
        environmentFiles = [ config.sops.templates."wifi.env".path ];
        profiles.indehome-wifi = {
          connection = {
            id = "indehome-wifi";
            type = "wifi";
            interface-name = "wlo1";
            autoconnect-priority = 10;
          };
          wifi = {
            mode = "infrastructure";
            ssid = "$WIFI_SSID";
          };
          wifi-security = {
            key-mgmt = "wpa-psk";
            psk = "$WIFI_PSK";
          };
          # Fixed address set here: the router can't reserve one (owner, 2026-12-03).
          ipv4 = {
            method = "manual";
            address1 = "192.168.1.5/24,192.168.1.1";
            dns = "192.168.1.1;1.1.1.1;";
          };
          ipv6.method = "auto";
        };
      };
    };

    sops.secrets.wifi_ssid.restartUnits = [ "NetworkManager-ensure-profiles.service" ];
    sops.secrets.wifi_psk.restartUnits = [ "NetworkManager-ensure-profiles.service" ];

    sops.templates."wifi.env".content = ''
      WIFI_SSID=${config.sops.placeholder.wifi_ssid}
      WIFI_PSK=${config.sops.placeholder.wifi_psk}
    '';

    networking.nftables.enable = true;
    networking.firewall = {
      enable = true;
      extraInputRules = ''
        ip saddr { ${lib.concatStringsSep ", " cfg.allowedSources} } tcp dport 22 accept
      '';
    };

    services.openssh = {
      enable = true;
      openFirewall = false;
      settings = {
        PermitRootLogin = "no";
        PasswordAuthentication = true;
        KbdInteractiveAuthentication = false;
        AllowUsers = [ "home" ];
      };
    };

    services.fail2ban = {
      enable = true;
      # Every connection from outside arrives from 10.77.0.1; banning it would cut off remote access.
      ignoreIP = [ "127.0.0.1/8" "10.77.0.1" ];
    };
  };
}
