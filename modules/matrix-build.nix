# The build VM for the Matrix import (runs on the desktop, never on the laptop): the laptop's exact
# Synapse (modules/matrix-synapse-common.nix, same nixpkgs, so the same Synapse and Postgres) with
# the import's differences only: MAS off, the import appservice registered, no presence, no
# federation sender, the laptop's signing key, more memory, and a Postgres that never flushes (a
# crash only means starting the build again). scripts/matrix-build.sh runs it.
#
# The work folder (shared read-write from the desktop at workDir) holds everything private that
# the desktop needs to see: the laptop's snapshot and signing key, the runtime config, the
# appservice registration and tokens, the media seed and the build's output. Nothing from it is in
# this repo or the Nix store:
#   synapse-runtime.yaml  server_name, public_baseurl (loaded with -c after the store config)
#   registration.yaml     the appservice (id matrix-import, url null)
#   signing.key           the laptop's signing key, so every event is signed by the real server
#   snapshot.dump         the laptop's database (matrix-move snapshot), restored on the first boot
#   snapshot.id           its ID (sha256), from matrix-move snapshot: the restore checks it
#   media_store_seed/     the laptop's media store, copied in on the first boot
#   ssh_key.pub           the desktop's key for root's SSH login
#   build.dump, build.snapshot-id, media_store/   the output of matrix-build-dump: what the owner
#                         copies to the laptop (build.snapshot-id: the ID of the snapshot it was
#                         built on, which matrix-move apply checks)
# Synapse itself never touches the share: the desktop shares it from rootless Podman, where a
# file Synapse owned would belong to a sub-UID the desktop user can't read, and chown may fail.
# So its three files are copied to /run/matrix-synapse at each start, and its media store and
# database live on the VM's disk (the qcow2 image, itself in the work folder); root writes the
# output, which the desktop user owns. Synapse refuses to start without the runtime file, the
# registration or the signing key (it would otherwise run as the stand-in name or sign with a new
# key), and before matrix-build-db has restored the snapshot.
#
# No network out: user-mode networking with restrict=on, and only SSH forwarded to the desktop's
# 127.0.0.1:2222. The phone pusher in the laptop's snapshot can't reach anything from here.
{ config, lib, pkgs, ... }:
let
  cfg = config.indehome.matrixBuild;
  w = cfg.workDir;
  run = "/run/matrix-synapse"; # Synapse's RuntimeDirectory (it owns it)
  media = config.services.matrix-synapse.settings.media_store_path;
  pg = config.services.postgresql.package;
  progress = "/run/matrix-build-db.progress";
  restored = "/var/lib/postgresql/matrix-build-restored"; # the snapshot is in the database (holds its ID)
  seeded = "/var/lib/matrix-synapse/matrix-build-seeded"; # the media seed is in the media store

  # The first boot's work, before Synapse: the snapshot into an empty database, the media seed into
  # the media store. Progress (pv, rsync) goes to ${progress} for matrix-build-wait;
  # pg_restore's and rsync's messages go to the work folder (they may quote data or file names),
  # never the journal (PGOPTIONS keeps the restore's errors, which quote rows, out of the server's
  # log too). It never replaces a database an import has written into (state.sqlite).
  dbScript = pkgs.writeShellScript "matrix-build-db" ''
    set -euo pipefail
    umask 077
    if [ ! -e ${restored} ]; then
      # An import's progress points into whatever database this disk had: never replace it.
      if [ -e ${w}/state.sqlite ]; then
        echo "${w}/state.sqlite exists but this disk never restored the snapshot: refusing to replace the database; start a fresh work folder"
        exit 1
      fi
      if [ -s ${w}/snapshot.dump ]; then
        # The build is tied to its snapshot by the ID (matrix-move apply checks it on the laptop).
        id=$(sha256sum < ${w}/snapshot.dump | cut -d' ' -f1)
        if [ ! -s ${w}/snapshot.id ] || [ "$(cat ${w}/snapshot.id)" != "$id" ]; then
          echo "${w}/snapshot.id is missing or not the ID of snapshot.dump: copy both from the same matrix-move snapshot"
          exit 1
        fi
        size=$(stat -c %s ${w}/snapshot.dump)
        echo "restoring snapshot.dump ($size bytes) into an empty database"
        runuser -u postgres -- dropdb --if-exists matrix-synapse
        runuser -u postgres -- createdb -O matrix-synapse matrix-synapse
        if ! pv -f -i 5 -s "$size" ${w}/snapshot.dump 2> ${progress} \
            | runuser -u postgres -- env PGOPTIONS='-c log_min_messages=fatal -c log_min_error_statement=panic' \
                pg_restore --exit-on-error -d matrix-synapse 2> ${w}/restore.err; then
          echo "pg_restore failed; its messages are in ${w}/restore.err (they may quote data)"
          exit 1
        fi
        echo "$id" > ${restored}
        echo "snapshot restored"
      elif [ -e ${w}/allow-empty ]; then
        echo "no snapshot.dump: Synapse starts on an empty database (testing the VM only)"
      else
        echo "no snapshot.dump in ${w}: copy the laptop's (matrix-move snapshot) there and reboot"
        exit 1
      fi
    fi
    install -d -m 0700 -o matrix-synapse -g matrix-synapse ${config.services.matrix-synapse.dataDir} ${media}
    if [ ! -e ${seeded} ] && [ -d ${w}/media_store_seed ]; then
      echo "copying media_store_seed into the media store"
      if ! rsync -a --chown=matrix-synapse:matrix-synapse --info=progress2 --no-inc-recursive \
          ${w}/media_store_seed/ ${media}/ > ${progress} 2> ${w}/rsync.err; then
        echo "copying the media seed failed; rsync's messages are in ${w}/rsync.err"
        exit 1
      fi
      touch ${seeded}
      echo "media seed copied"
    fi
  '';

  # Run by `matrix-build.sh start` once SSH is up: shows the first boot's progress until boot is
  # done, then says whether Synapse runs.
  waitScript = pkgs.writeShellScriptBin "matrix-build-wait" ''
    set -uo pipefail
    shown=
    while [ "$(systemctl is-system-running)" = starting ]; do
      if [ -s ${progress} ]; then
        printf '\r%s ' "$(tr '\r' '\n' < ${progress} | grep . | tail -n 1)" >&2
        shown=1
      fi
      sleep 2
    done
    [ -z "$shown" ] || echo >&2
    if ! systemctl is-active --quiet matrix-build-db.service; then
      echo "matrix-build: the first boot's restore failed: journalctl -u matrix-build-db" >&2
      exit 1
    fi
    if ! systemctl is-active --quiet matrix-synapse.service; then
      echo "matrix-build: Synapse is not running: journalctl -u matrix-synapse" >&2
      exit 1
    fi
    echo "matrix-build: Synapse is running" >&2
  '';

  # `matrix-build.sh dump`: Synapse stops; its database goes to ${w}/build.dump (uncompressed,
  # pv sized by the tables' data, so the ETA holds, as matrix-move does) and its media store to
  # ${w}/media_store/ (owned by the desktop user: root writes it, without Synapse's owner).
  dumpScript = pkgs.writeShellApplication {
    name = "matrix-build-dump";
    runtimeInputs = [ pg pkgs.pv pkgs.rsync pkgs.util-linux pkgs.coreutils pkgs.systemd ];
    text = ''
      umask 077
      TABLES_SIZE="SELECT coalesce(sum(pg_table_size(c.oid)), 0)::bigint FROM pg_class c
        JOIN pg_namespace n ON n.oid = c.relnamespace
        WHERE c.relkind IN ('r', 'm') AND n.nspname NOT IN ('pg_catalog', 'information_schema')"
      systemctl is-active --quiet matrix-build-db.service \
        || { echo "matrix-build-dump: the first boot's restore did not succeed (journalctl -u matrix-build-db)" >&2; exit 1; }
      # The dump is bound to the snapshot this disk restored: build.snapshot-id (written right
      # after build.dump) is that snapshot's ID, which matrix-move apply checks on the laptop.
      # An earlier build's ID never stays next to this dump.
      rm -f ${w}/build.snapshot-id
      if [ -s ${restored} ]; then
        echo "matrix-build-dump: built on snapshot $(cat ${restored})" >&2
      elif [ -e ${w}/snapshot.id ]; then
        echo "matrix-build-dump: ${w}/snapshot.id is there, but this disk never restored a snapshot (an empty test database): not a build to move" >&2
        exit 1
      else
        echo "matrix-build-dump: no snapshot was restored on this disk: matrix-move apply will refuse this build" >&2
      fi
      echo "matrix-build-dump: stopping Synapse (start it again with: systemctl start matrix-synapse)" >&2
      systemctl stop matrix-synapse.service
      size=$(runuser -u postgres -- psql -tA -d matrix-synapse -c "$TABLES_SIZE")
      echo "matrix-build-dump: dumping the database (about $size bytes) to ${w}/build.dump" >&2
      runuser -u postgres -- pg_dump -Fc -Z0 matrix-synapse | pv -f -s "$size" > ${w}/build.dump.new
      mv ${w}/build.dump.new ${w}/build.dump
      if [ -s ${restored} ]; then
        install -m 0600 ${restored} ${w}/build.snapshot-id
      fi
      echo "matrix-build-dump: copying the media store to ${w}/media_store/" >&2
      # Exactly the VM's media store: nothing left over from an earlier build reaches the laptop.
      rsync -rt --delete --info=progress2 --no-inc-recursive ${media}/ ${w}/media_store/ >&2 2> ${w}/rsync.err \
        || { echo "matrix-build-dump: copying the media store failed; rsync's messages are in ${w}/rsync.err" >&2; exit 1; }
      echo "matrix-build-dump: done" >&2
    '';
  };
  # The importer (stdlib-only Python, run as a directory).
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
      extraConfigFiles = [ "${run}/synapse-runtime.yaml" ];
      settings = {
        presence.enabled = lib.mkForce false;
        federation_sender_instances = [ ];
        app_service_config_files = [ "${run}/registration.yaml" ];
        signing_key_path = "${run}/signing.key";
      };
    };
    systemd.services.matrix-synapse = {
      requires = [ "matrix-build-db.service" ];
      after = [ "matrix-build-db.service" ];
      serviceConfig.MemoryMax = "4G";
      # The work folder's files, copied where Synapse owns them, before anything else reads them.
      serviceConfig.ExecStartPre = lib.mkBefore [
        ("+" + pkgs.writeShellScript "matrix-build-synapse-files" ''
          for f in synapse-runtime.yaml registration.yaml signing.key; do
            install -m 0400 -o matrix-synapse -g matrix-synapse ${w}/$f ${run}/$f
          done
        '')
      ];
      unitConfig.AssertPathExists = map (f: "${w}/${f}") [ "synapse-runtime.yaml" "registration.yaml" "signing.key" ];
      unitConfig.RequiresMountsFor = w;
    };

    systemd.services.matrix-build-db = {
      description = "The build's first boot: the laptop's snapshot and media seed";
      requires = [ "postgresql.target" ];
      after = [ "postgresql.target" ];
      before = [ "matrix-synapse.service" ];
      unitConfig.RequiresMountsFor = w;
      path = [ pg pkgs.pv pkgs.rsync pkgs.util-linux pkgs.coreutils ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        ExecStart = dbScript;
        TimeoutStartSec = "infinity"; # a big snapshot takes a while
      };
    };

    # Postgres here never flushes, so a VM killed mid-import loses the database's recent writes,
    # while state.sqlite (durable, in the work folder) still records them: a resume would skip
    # those parts forever. So a clean shutdown leaves ${w}/clean-shutdown, written once Postgres
    # has stopped (and the disk is synced), and every boot removes it; scripts/matrix-build.sh
    # start resumes an import only when it is there. Started before Postgres, so it stops after
    # it (shutdown runs the start order backwards), and before the work folder is unmounted.
    systemd.services.matrix-build-clean-shutdown = {
      description = "Records a clean shutdown in the work folder, once Postgres has stopped";
      wantedBy = [ "multi-user.target" ];
      before = [ "postgresql.service" "postgresql.target" ];
      unitConfig.RequiresMountsFor = w;
      path = [ pkgs.coreutils config.systemd.package ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        ExecStart = pkgs.writeShellScript "matrix-build-boot-mark" ''
          if [ -e ${w}/clean-shutdown ]; then
            echo "the last shutdown was clean"
          else
            echo "no clean-shutdown marker: the last stop was unclean (or this is the first boot)"
          fi
          rm -f ${w}/clean-shutdown
          sync  # durable before Postgres starts (a crash must not bring the marker back)
        '';
        ExecStop = pkgs.writeShellScript "matrix-build-clean-shutdown" ''
          if systemctl is-active --quiet postgresql.service; then
            echo "postgresql is still running: no clean-shutdown marker"
            exit 0
          fi
          sync
          touch ${w}/clean-shutdown
          echo "clean shutdown recorded"
        '';
      };
    };

    services.postgresql.settings = {
      fsync = false;
      synchronous_commit = "off";
      full_page_writes = false;
    };

    systemd.tmpfiles.rules = lib.optional (!cfg.share) "d ${w} 0700 root root -";

    virtualisation = {
      memorySize = 8192;
      cores = 8;
      diskSize = 131072; # the database and the media store (qcow2: only what's used takes space)
      graphics = false; # headless: the console goes to stdout (WORK/vm.log)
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
      unitConfig.RequiresMountsFor = w;
      serviceConfig.Type = "oneshot";
      script = ''
        if [ -f ${w}/ssh_key.pub ]; then
          install -d -m 0700 /root/.ssh
          install -m 0600 ${w}/ssh_key.pub /root/.ssh/authorized_keys
        fi
      '';
    };

    environment.systemPackages = [ matrixImport waitScript dumpScript pkgs.curl ];
  };
}
