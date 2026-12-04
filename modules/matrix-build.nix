# The build VM for the Matrix import (runs on the desktop, never on the laptop): the laptop's exact
# Synapse (modules/matrix-synapse-common.nix, same nixpkgs, so the same Synapse and Postgres) with
# the import's differences only: MAS off, the import appservice registered, no presence, no
# federation sender, the work folder's media store and signing key (the laptop's), more memory,
# and a Postgres that never flushes (a crash only means starting the build again).
#
# The work folder (shared read-write from the desktop at workDir) holds everything private: the
# laptop's snapshot and signing key, the runtime config, the appservice registration and tokens,
# the media store and the final dump. Nothing from it is in this repo or the Nix store:
#   synapse-runtime.yaml  server_name, public_baseurl, signing_key_path, app_service_config_files,
#                         media_store_path (loaded with -c after the store config)
#   registration.yaml     the appservice (id matrix-import, url null)
#   signing.key           the laptop's signing key, so every event is signed by the real server
#   media_store/          Synapse's media store
#   ssh_key.pub           the desktop's key for root's SSH login
# Synapse refuses to start without the runtime file, the registration or the signing key (it
# would otherwise run as the stand-in name or sign with a new key).
#
# No network out: user-mode networking with restrict=on, and only SSH forwarded to the desktop's
# 127.0.0.1:2222. The phone pusher in the laptop's snapshot can't reach anything from here.
{ config, lib, pkgs, ... }:
let
  cfg = config.indehome.matrixBuild;
  w = cfg.workDir;
  # Task 6 replaces the stub with the importer (stdlib-only Python, run as a directory).
  matrixImport = pkgs.writeShellScriptBin "matrix-import" ''
    exec ${lib.getExe pkgs.python3} ${../pkgs/matrix-import} "$@"
  '';
in
{
  imports = [ ./matrix-synapse-common.nix ./postgres.nix ];

  options.indehome.matrixBuild = {
    workDir = lib.mkOption {
      type = lib.types.str;
      default = "/work";
      description = "The private work folder (shared read-write from the desktop at the same path).";
    };
    sourceDirs = lib.mkOption {
      type = lib.types.attrsOf lib.types.str;
      default = { };
      example = { "/src/telegram" = "/src/telegram"; };
      description = "Source folders shared read-only: mount point in the VM to path on the host.";
    };
    share = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Share the work and source folders from the host (false: plain directories, for the VM test).";
    };
  };

  config = {
    services.matrix-synapse = {
      extraConfigFiles = [ "${w}/synapse-runtime.yaml" ];
      settings = {
        presence.enabled = lib.mkForce false;
        federation_sender_instances = [ ];
        app_service_config_files = [ "${w}/registration.yaml" ];
        # Also in the runtime file; here because the unit's sandbox (ReadWritePaths) and its
        # key-permission step use them.
        media_store_path = "${w}/media_store";
        signing_key_path = "${w}/signing.key";
      };
    };
    systemd.services.matrix-synapse = {
      serviceConfig.MemoryMax = "4G";
      unitConfig.AssertPathExists = map (f: "${w}/${f}") [ "synapse-runtime.yaml" "registration.yaml" "signing.key" ];
    };

    services.postgresql.settings = {
      fsync = false;
      synchronous_commit = "off";
      full_page_writes = false;
    };

    systemd.tmpfiles.rules = lib.optional (!cfg.share) "d ${w} 0711 root root -"
      ++ [ "d ${w}/media_store 0700 matrix-synapse matrix-synapse -" ];

    virtualisation = {
      memorySize = 8192;
      cores = 8;
      diskSize = 40960;
      restrictNetwork = true;
      forwardPorts = [{ from = "host"; host.address = "127.0.0.1"; host.port = 2222; guest.port = 22; }];
      sharedDirectories = lib.mkIf cfg.share ({
        work = { source = w; target = w; writable = true; };
      } // lib.mapAttrs' (target: source: lib.nameValuePair
        ("src" + lib.replaceStrings [ "/" ] [ "-" ] target) { inherit source target; }) cfg.sourceDirs);
    };

    # Root logs in with the desktop's key from the work folder, copied where sshd accepts it.
    services.openssh = {
      enable = true;
      settings = {
        PermitRootLogin = "prohibit-password";
        PasswordAuthentication = false;
        KbdInteractiveAuthentication = false;
      };
    };
    systemd.services.matrix-build-ssh-key = {
      description = "Root's SSH key from the work folder";
      wantedBy = [ "multi-user.target" ];
      before = [ "sshd.service" ];
      serviceConfig.Type = "oneshot";
      script = ''
        if [ -f ${w}/ssh_key.pub ]; then
          install -d -m 0700 /root/.ssh
          install -m 0600 ${w}/ssh_key.pub /root/.ssh/authorized_keys
        fi
      '';
    };

    environment.systemPackages = [ matrixImport pkgs.curl pkgs.pv ]; # pv: the dump's progress
  };
}
