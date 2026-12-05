# qBittorrent inside the `surf` namespace (modules/surfshark.nix): its only way out is Surfshark.
# Web UI at http://192.168.1.5:8080 (host port 8080 -> namespace 8080), home network and the
# namespace bridge (192.168.15.5: Radarr and Sonarr on the host reach it at 192.168.15.1:8080)
# only. Peers on 51413 TCP+UDP over the tunnel. It is the only service left in the namespace:
# Prowlarr and FlareSolverr run on the host.
#
# Settings are declared here, and every start rewrites qBittorrent.conf from them: anything
# changed in the web page is undone at the next start. The login is `admin` with the owner's
# password; its PBKDF2 hash comes from secrets.yml (qbittorrent_password_pbkdf2), never the Nix
# store: a root start step copies the generated file into the profile, appends the hash line, and
# hands the file to the qbittorrent user (0600). So the module's own serverConfig (which would put
# the hash in the world-readable store) stays unset.
#
# Seeding: 7 days, no ratio limit, then the torrent stops (stays listed, not removed).
# qBittorrent only starts with both media images mounted, so it never writes to the bare root disk.
# The profile (config with the hash included) is 0700: qBittorrent rewrites its own config with
# UMask 0002. The hash is also in the nightly restic backup of /var/lib (encrypted).
{ config, lib, pkgs, ... }:
let
  cfg = config.indehome.qbittorrent;
  qbt = config.services.qbittorrent;
  confPath = "${qbt.profileDir}/qBittorrent/config/qBittorrent.conf";

  # qBittorrent 5.3 key names (src/base/bittorrent/sessionimpl.cpp, src/base/preferences.cpp).
  # [WebUI] stays the last section: the start step appends the password line to it.
  settings = pkgs.writeText "qBittorrent.conf" ''
    [BitTorrent]
    Session\AddTorrentStopped=false
    Session\DefaultSavePath=/srv/media/downloads
    Session\TempPathEnabled=false
    Session\DHTEnabled=true
    Session\PeXEnabled=true
    Session\LSDEnabled=true
    Session\Encryption=0
    Session\GlobalDLSpeedLimit=0
    Session\GlobalUPSpeedLimit=0
    Session\GlobalMaxRatio=-1
    Session\GlobalMaxSeedingMinutes=10080
    Session\ShareLimitAction=Stop
    Session\Interface=surf0
    Session\InterfaceName=surf0
    Session\Port=${toString qbt.torrentingPort}
    Session\QueueingSystemEnabled=false

    [LegalNotice]
    Accepted=true

    [Meta]
    MigrationVersion=12

    [Network]
    PortForwardingEnabled=false

    [WebUI]
    Port=${toString qbt.webuiPort}
    Username=admin
    ServerDomains=*
  '';
  # Notes on the values above:
  # - Encryption 0 = "prefer" (1 = require, 2 = disable).
  # - QueueingSystemEnabled: a profile that already exists gets the old default (on) unless set.
  # - MigrationVersion: the current settings version (src/app/upgrade.cpp), so qBittorrent
  #   doesn't run its old-settings migrations over the declared keys.
  # - PortForwardingEnabled is UPnP/NAT-PMP: useless in the namespace.

  # Root reads the secret; the file itself is written by the qbittorrent user (setpriv), so root
  # never writes into a directory that user controls.
  writeConf = pkgs.writeShellScript "qbittorrent-conf" ''
    set -eu
    hash=$(cat ${lib.escapeShellArg cfg.passwordHashFile})
    case "$hash" in
      @ByteArray\(*:*\)) ;;
      *) echo "qbittorrent: the password hash file does not hold a @ByteArray(salt:key) value" >&2; exit 1 ;;
    esac
    { cat ${settings}; printf 'Password_PBKDF2="%s"\n' "$hash"; } |
      ${pkgs.util-linux}/bin/setpriv --reuid=${qbt.user} --regid=${qbt.group} --clear-groups \
        ${pkgs.bash}/bin/sh -c 'set -e; umask 077; mkdir -p "''${1%/*}"; chmod 700 "''${1%/*}"; cat > "$1.new"; mv "$1.new" "$1"' sh ${lib.escapeShellArg confPath}
  '';
in
{
  options.indehome.qbittorrent.passwordHashFile = lib.mkOption {
    type = lib.types.str;
    default = config.sops.secrets.qbittorrent_password_pbkdf2.path;
    description = "File holding the web UI password's hash (from scripts/qbt-password-hash.py).";
  };

  config = {
    assertions = [{
      assertion = lib.hasPrefix "5.3" qbt.package.version;
      message = "modules/qbittorrent.nix: qBittorrent is ${qbt.package.version}; re-check MigrationVersion (src/app/upgrade.cpp) and the config keys before bumping.";
    }];

    services.qbittorrent = {
      enable = true;
      webuiPort = 8080;
      torrentingPort = 51413;
      extraArgs = [ "--confirm-legal-notice" ];
    };

    users.users.qbittorrent.extraGroups = [ "media" ];

    # Not world-readable: the config holds the password hash, and qBittorrent's own saves are 0664.
    systemd.tmpfiles.settings.qbittorrent = {
      "${qbt.profileDir}/qBittorrent/".d.mode = lib.mkForce "700";
      "${qbt.profileDir}/qBittorrent/config/".d.mode = lib.mkForce "700";
    };

    # VPN-Confinement binds qBittorrent to surf.service, so it stops with it. Started again only
    # once surf is up: a Wants= from surf would queue a qBittorrent job whose BindsTo starts surf at
    # once, skipping surf's 30 s retry delay. Upholds= is not used either: with a media image that
    # won't mount it would retry the mount (and its e2fsck) over and over.
    systemd.services.surf.serviceConfig.ExecStartPost = [
      "-${config.systemd.package}/bin/systemctl start --no-block qbittorrent.service"
    ];

    systemd.services.qbittorrent = {
      vpnConfinement = { enable = true; vpnNamespace = "surf"; };
      restartTriggers = [ settings ];
      unitConfig.RequiresMountsFor = [ "/srv/media" "/srv/music" ];
      serviceConfig = {
        # `+`: runs as root, outside the sandbox, to read the secret (writes as qbittorrent).
        ExecStartPre = [ "+${writeConf}" ];
        MemoryMax = "1.5G";
        UMask = "0002";
      };
    };

    vpnNamespaces.surf = {
      portMappings = [{ from = qbt.webuiPort; to = qbt.webuiPort; }];
      vpn.allowedTCPPorts = [ qbt.torrentingPort ];
      vpn.allowedUDPPorts = [ qbt.torrentingPort ];
    };
    # The bridge address: Radarr and Sonarr on the host reach the web UI through it.
    indehome.surfshark.allowedIngress = [ "192.168.15.5" ];

    sops.secrets.qbittorrent_password_pbkdf2.restartUnits = [ "qbittorrent.service" ];
  };
}
