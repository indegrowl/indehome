# Matrix chat server: Synapse (the homeserver) and Matrix Authentication Service (MAS, logins).
# Public only through the VPS: its Caddy proxies the server name (the host Synapse runs on,
# matrix.<domain>) to Synapse on 8008 and account.<server name> to MAS on 8090 through the
# WireGuard tunnel. Both listen on 0.0.0.0, but the firewall lets in only 10.77.0.1 arriving
# on wg0, so a tunnel restart never breaks a listener. MAS's health check (8091) is on 127.0.0.1
# only. No federation, no open sign-up: the declared accounts below (the two people and the
# Wordle bot) are the only ones, created once (matrix-accounts.service, never reset). That unit runs from a timer, never from a
# switch, so a deploy never waits on MAS being healthy.
#
# The server name is never in this repo or the Nix store: it is `matrix_domain` in secrets.yml
# (the full host, e.g. matrix.<domain>; the bare domain carries nothing for Matrix), and
# sops renders it with the shared secrets into runtime files (indehome.matrix.*RuntimeConfig)
# that are loaded after the store config and override it. So the store's `server_name` is a
# stand-in (unset.invalid). A wrong server_name is permanent (it is in every Matrix ID), so
# Synapse must never run without the runtime file: it gets it with -c, and a missing file stops
# it from starting.
#
# Synapse's settings are in modules/matrix-synapse-common.nix, shared with the import's build VM
# (modules/matrix-build.nix). For the import, root also gets `mas-admin <mas-cli args>` and
# `matrix-move snapshot | apply BUILD_DIR | rollback | thaw` (pkgs/matrix-move.sh). The laptop never
# loads the import's appservice.
#
# Power cut: the router goes off, so the tunnel is down and nobody reaches the server; phones
# queue their messages and send them once it is back. The laptop itself runs on battery until
# the clean shutdown at 10% (modules/laptop-server.nix); Postgres and Synapse stop cleanly then.
{ config, lib, pkgs, ... }:
let
  cfg = config.indehome.matrix;
  mas = config.services.matrix-authentication-service;
  ph = config.sops.placeholder;
  s = config.sops.secrets;

  # MAS's store config, generated exactly as nixpkgs' module does (it doesn't expose the path):
  # the same name and content give the same store path. If a nixpkgs bump changes how the module
  # builds it, tests/matrix-options.sh fails ("matrix-accounts uses MAS's store config").
  pruneNulls = o:
    if lib.isAttrs o then lib.mapAttrs (_: pruneNulls) (lib.filterAttrs (_: v: v != null) o)
    else if lib.isList o then map pruneNulls (lib.filter (v: v != null) o)
    else o;
  masPruned = pruneNulls mas.settings;
  masStoreConfig = (pkgs.formats.yaml { }).generate "config.yaml"
    (if masPruned ? upstream_oauth2 && masPruned.upstream_oauth2 == { }
     then removeAttrs masPruned [ "upstream_oauth2" ] else masPruned);

  accountsScript = pkgs.writeShellScript "matrix-accounts" (builtins.readFile ../pkgs/matrix-accounts.sh);
  # The same config MAS runs with: the store file with ${CREDENTIALS_DIRECTORY} filled in (the
  # signing key path), then the runtime file. MAS migrates its database as it starts, so wait for
  # its health check before looking at the users table.
  accountsStart = pkgs.writeShellScript "matrix-accounts-start" ''
    set -eu
    ${lib.getExe' pkgs.gettext "envsubst"} '$CREDENTIALS_DIRECTORY' < ${masStoreConfig} > "$RUNTIME_DIRECTORY/config.yaml"
    deadline=$((SECONDS + 60))
    until ${lib.getExe pkgs.curl} -fsS --max-time 5 -o /dev/null http://127.0.0.1:8091/health; do
      [ "$SECONDS" -lt "$deadline" ] || { echo "matrix-accounts: MAS not healthy after 60 s" >&2; exit 1; }
      sleep 1
    done
    MAS_CONFIGS="--config $RUNTIME_DIRECTORY/config.yaml --config $CREDENTIALS_DIRECTORY/config-0" \
      exec ${accountsScript} ${lib.concatStringsSep " " (lib.mapAttrsToList
        (user: _: "${lib.escapeShellArg user}=\"$CREDENTIALS_DIRECTORY/password-${user}\"") cfg.accounts)}
  '';

  # mas-cli for the admin (root): MAS's own dynamic user (peer auth to its database) and the same
  # config MAS runs with, exactly as matrix-accounts gets it. Usage: mas-admin <mas-cli args...>
  masAdmin = pkgs.writeShellScriptBin "mas-admin" ''
    set -eu
    [ "$(${lib.getExe' pkgs.coreutils "id"} -u)" = 0 ] || { echo "mas-admin: run as root" >&2; exit 1; }
    exec ${lib.getExe' config.systemd.package "systemd-run"} --quiet --wait --pipe --collect \
      -p DynamicUser=yes -p User=matrix-authentication-service \
      -p LoadCredential=config-0:${cfg.masRuntimeConfig} \
      -p LoadCredential=signing-key:${cfg.masSigningKeyFile} \
      -p RuntimeDirectory=mas-admin -p UMask=0077 \
      ${lib.getExe pkgs.bash} -c '${lib.getExe' pkgs.gettext "envsubst"} "\$CREDENTIALS_DIRECTORY" < ${masStoreConfig} > "$RUNTIME_DIRECTORY/config.yaml" && exec ${mas.package}/bin/mas-cli "$@" --config "$RUNTIME_DIRECTORY/config.yaml" --config "$CREDENTIALS_DIRECTORY/config-0"' \
      mas-admin "$@"
  '';

  # Moves the Synapse database built on the desktop onto the laptop, and back (pkgs/matrix-move.sh).
  matrixMove = pkgs.writeShellScriptBin "matrix-move" ''
    export PATH=${lib.makeBinPath [ config.services.postgresql.package config.systemd.package
      pkgs.util-linux pkgs.coreutils pkgs.findutils pkgs.pv pkgs.rsync ]}:$PATH
    export MATRIX_MOVE_MEDIA=${config.services.matrix-synapse.settings.media_store_path}
    export MATRIX_MOVE_KEY=${config.services.matrix-synapse.settings.signing_key_path}
    exec ${lib.getExe pkgs.bash} ${../pkgs/matrix-move.sh} "$@"
  '';
in
{
  imports = [ ./matrix-synapse-common.nix ];

  options.indehome.matrix = {
    synapseRuntimeConfig = lib.mkOption {
      type = lib.types.str;
      default = config.sops.templates."synapse-runtime.yaml".path;
      description = "Synapse YAML loaded after the store config: server_name, public_baseurl, the MAS block.";
    };
    masRuntimeConfig = lib.mkOption {
      type = lib.types.str;
      default = config.sops.templates."mas-runtime.yaml".path;
      description = "MAS YAML loaded after the store config: public_base, homeserver, shared secret, encryption key.";
    };
    masSigningKeyFile = lib.mkOption {
      type = lib.types.str;
      default = s.mas_signing_key.path;
      description = "MAS's RSA signing key (PEM).";
    };
    accounts = lib.mkOption {
      type = lib.types.attrsOf lib.types.str;
      default = {
        indegrowl = s.matrix_password_indegrowl.path;
        lunastixx = s.matrix_password_lunastixx.path;
        wordle = s.matrix_password_wordle.path; # the Wordle bot (modules/wordle-bot.nix)
      };
      description = "Accounts created if missing: localpart to initial-password file. Never reset.";
    };
  };

  config = {
    # Synapse's settings and database: modules/matrix-synapse-common.nix (shared with the build VM).
    services.matrix-synapse.extraConfigFiles = [ cfg.synapseRuntimeConfig ];
    systemd.services.matrix-synapse.serviceConfig.MemoryMax = "512M";
    # Never start Synapse while matrix-move restores its database (or after a restore failed), nor
    # during the freeze (from 'matrix-move snapshot' until apply, rollback or thaw, so nothing is
    # sent on the snapshotted database that apply would overwrite): not at boot, not from a switch
    # or a secret's restartUnits, not by hand. Both conditions must hold. matrix-move removes the
    # markers; pkgs/matrix-move.sh says when.
    systemd.services.matrix-synapse.unitConfig.ConditionPathExists = [
      "!/var/lib/matrix-move/restoring"
      "!/var/lib/matrix-move/frozen"
    ];
    environment.systemPackages = [ masAdmin matrixMove ];

    services.matrix-authentication-service = {
      enable = true;
      createDatabase = true;
      extraConfigFiles = [ cfg.masRuntimeConfig ];
      credentials.signing-key = cfg.masSigningKeyFile;
      settings = {
        http = {
          public_base = "https://unset.invalid/"; # stand-in, from the runtime file
          trusted_proxies = [ "10.77.0.1/32" ];
          listeners = [
            {
              name = "web";
              resources = map (name: { inherit name; })
                [ "discovery" "human" "oauth" "compat" "graphql" "assets" ];
              binds = [{ host = "0.0.0.0"; port = 8090; }];
            }
            {
              name = "internal";
              resources = [{ name = "health"; }];
              binds = [{ host = "127.0.0.1"; port = 8091; }];
            }
          ];
        };
        matrix = {
          kind = "synapse";
          homeserver = "unset.invalid"; # stand-in, from the runtime file
          endpoint = "http://127.0.0.1:8008/";
        };
        account.password_registration_enabled = false;
        secrets.keys = [{ kid = "indehome-1"; key_file = "\${CREDENTIALS_DIRECTORY}/signing-key"; }];
      };
    };
    systemd.services.matrix-authentication-service.serviceConfig.MemoryMax = "128M";

    # Synapse's database is in modules/matrix-synapse-common.nix; MAS's comes from createDatabase.
    indehome.postgres.dumpDatabases = [ "matrix-synapse" "matrix-authentication-service" ];

    networking.firewall.extraInputRules = ''
      iifname "wg0" ip saddr 10.77.0.1 tcp dport { 8008, 8090 } accept
    '';

    sops.templates."synapse-runtime.yaml" = {
      owner = "matrix-synapse";
      mode = "0400";
      content = ''
        server_name: "${ph.matrix_domain}"
        public_baseurl: "https://${ph.matrix_domain}/"
        matrix_authentication_service:
          enabled: true
          endpoint: "http://127.0.0.1:8090/"
          secret: "${ph.matrix_mas_secret}"
      '';
    };
    # Root-owned: MAS (and matrix-accounts) read it through LoadCredential.
    sops.templates."mas-runtime.yaml".content = ''
      http:
        public_base: "https://account.${ph.matrix_domain}/"
      matrix:
        homeserver: "${ph.matrix_domain}"
        secret: "${ph.matrix_mas_secret}"
      secrets:
        encryption: "${ph.mas_encryption_key}"
    '';

    sops.secrets = {
      matrix_domain.restartUnits = [ "matrix-synapse.service" "matrix-authentication-service.service" ];
      matrix_mas_secret.restartUnits = [ "matrix-synapse.service" "matrix-authentication-service.service" ];
      mas_encryption_key.restartUnits = [ "matrix-authentication-service.service" ];
      mas_signing_key.restartUnits = [ "matrix-authentication-service.service" ];
      # No restartUnits for the account passwords: they only seed new accounts, and the timer below
      # picks up a new one. Restarting matrix-accounts from a switch would make it wait on MAS.
    };

    systemd.services.matrix-accounts = {
      description = "Create the declared Matrix accounts if missing (never resets one)";
      after = [ "matrix-authentication-service.service" ];
      # Requisite, not Requires: a run never starts MAS (stopped for maintenance or a restore);
      # it fails at once and the next timer tick tries again.
      requisite = [ "matrix-authentication-service.service" ];
      # Started only by the timer below (not by multi-user.target, not by a switch), and a switch
      # that changes this unit doesn't restart it (that would wait on MAS too).
      restartIfChanged = false;
      path = [ config.services.postgresql.package mas.package ];
      serviceConfig = {
        # No RemainAfterExit: the unit goes back to inactive after each run, so the timer's
        # OnUnitInactiveSec keeps firing.
        Type = "oneshot";
        ExecStart = accountsStart;
        # MAS's own dynamic user (same name, so the same UID while MAS runs): peer auth to its DB.
        DynamicUser = true;
        User = "matrix-authentication-service";
        LoadCredential = [
          "config-0:${cfg.masRuntimeConfig}"
          "signing-key:${cfg.masSigningKeyFile}"
        ] ++ lib.mapAttrsToList (user: file: "password-${user}:${file}") cfg.accounts;
        RuntimeDirectory = "matrix-accounts";
        UMask = "0077";
        ProtectSystem = "strict";
        ProtectHome = true;
        PrivateTmp = true;
      };
    };
    # A switch only starts this timer, which returns at once. It never waits for MAS: an oneshot
    # started from a switch blocks the switch until it ends, and comin deploys and the connectivity
    # guard need switches to finish. The timer retries a failed try (MAS not healthy yet on first
    # boot, Synapse briefly down) and picks up a newly declared account. Repeats are harmless: each
    # run only creates missing accounts.
    systemd.timers.matrix-accounts = {
      wantedBy = [ "timers.target" ];
      timerConfig = {
        OnBootSec = "2min";
        OnUnitInactiveSec = "15min";
      };
    };
  };
}
