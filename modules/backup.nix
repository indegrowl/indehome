# Nightly backup of repo checkout (/var/lib/comin), config/state (/var/lib) and data
# (/home, including /home/home/data) to Google Drive, through the owner's own Google Cloud OAuth
# client with full Drive access (owner's choice). Media (/srv/media) is not backed up.
# Postgres's live files can't be copied safely while it runs, so /var/lib/postgresql is excluded
# and the databases in indehome.postgres.dumpDatabases are dumped to /var/lib/db-dumps first
# (a failed dump fails the backup, see pkgs/db-dump.sh).
{ config, lib, pkgs, ... }:
let
  dumpDbs = config.indehome.postgres.dumpDatabases;
  pgBin = "${config.services.postgresql.package}/bin";
  dbDump = pkgs.writeShellScript "db-dump" (builtins.readFile ../pkgs/db-dump.sh);
  s = config.sops.secrets;
  repository = "rclone:gdrive:indehome-backup";
in
{
  sops.templates."rclone.conf".content = ''
    [gdrive]
    type = drive
    scope = drive
    client_id = ${config.sops.placeholder.rclone_client_id}
    client_secret = ${config.sops.placeholder.rclone_client_secret}
    token = ${config.sops.placeholder.rclone_token}
  '';

  services.restic.backups.drive = {
    inherit repository;
    initialize = true;
    passwordFile = s.restic_password.path;
    rcloneConfigFile = config.sops.templates."rclone.conf".path;
    paths = [ "/home" "/var/lib" ];
    backupPrepareCommand = lib.mkIf (dumpDbs != [ ]) ''
      PG_DUMP="${pkgs.util-linux}/bin/runuser -u postgres -- ${pgBin}/pg_dump" ${dbDump} /var/lib/db-dumps ${lib.escapeShellArgs dumpDbs}
    '';
    exclude = [
      "/var/lib/postgresql"
      "/home/*/.cache"
      "/var/lib/systemd/coredump"
      "/var/lib/docker"
      "/var/cache"
    ];
    timerConfig = {
      OnCalendar = "03:00";
      Persistent = true;
      RandomizedDelaySec = "15m";
    };
    pruneOpts = [ "--keep-daily 7" "--keep-weekly 4" "--keep-monthly 12" ];
  };

  # Full integrity check once a month. Status is checked by hand (no alerts, by choice).
  systemd.services.restic-check-drive = {
    description = "Check the restic backup on Google Drive";
    environment = {
      RESTIC_REPOSITORY = repository;
      RESTIC_PASSWORD_FILE = s.restic_password.path;
      RCLONE_CONFIG = config.sops.templates."rclone.conf".path;
      RESTIC_CACHE_DIR = "/var/cache/restic-check-drive";
    };
    path = [ pkgs.rclone ];
    serviceConfig = {
      Type = "oneshot";
      CacheDirectory = "restic-check-drive";
      ExecStart = "${pkgs.restic}/bin/restic check";
    };
  };
  systemd.timers.restic-check-drive = {
    wantedBy = [ "timers.target" ];
    timerConfig = {
      OnCalendar = "monthly";
      Persistent = true;
    };
  };
}
