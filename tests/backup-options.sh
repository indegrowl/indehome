# Checks that modules/backup.nix sets up the Drive backup as the spec says. Run: scripts/nix.sh sh tests/backup-options.sh
c=.#nixosConfigurations.indehome.config
r=0
chk() { v=$(nix eval --json "$c.$1" 2>/dev/null || echo MISSING); if [ "$v" = "$2" ]; then echo "ok   $1"; else echo "FAIL $1 = $v (want $2)"; r=1; fi; }
chk services.restic.backups.drive.paths '["/home","/var/lib"]'
chk services.restic.backups.drive.repository '"rclone:gdrive:indehome-backup"'
chk services.restic.backups.drive.pruneOpts '["--keep-daily 7","--keep-weekly 4","--keep-monthly 12"]'
chk services.restic.backups.drive.timerConfig.OnCalendar '"03:00"'
chk services.restic.backups.drive.timerConfig.Persistent true
chk systemd.timers.restic-check-drive.timerConfig.OnCalendar '"monthly"'
nix eval --json $c.services.restic.backups.drive.exclude 2>/dev/null | grep -qF '/home/*/.cache' && echo "ok   caches excluded" || { echo "FAIL caches excluded"; r=1; }
nix eval --raw "$c.sops.templates.\"rclone.conf\".content" 2>/dev/null | grep -qx 'scope = drive' && echo "ok   full Drive scope" || { echo "FAIL full Drive scope"; r=1; }

nix eval --json $c.services.restic.backups.drive.exclude 2>/dev/null | grep -qF '/var/lib/postgresql' && echo "ok   postgres files excluded" || { echo "FAIL postgres files excluded"; r=1; }
# modules/matrix.nix lists both Matrix databases, so the real prepare command runs db-dump
# as the postgres user with PostgreSQL 18's pg_dump into /var/lib/db-dumps.
p=$(nix eval --json $c.services.restic.backups.drive.backupPrepareCommand 2>/dev/null || echo MISSING)
ok=1
for w in db-dump 'runuser -u postgres' 'postgresql-18' '/bin/pg_dump' ' /var/lib/db-dumps ' 'matrix-synapse' 'matrix-authentication-service'; do
  grep -qF -- "$w" <<<"$p" || { echo "FAIL backupPrepareCommand lacks '$w': $p"; ok=0; r=1; }
done
[ $ok = 1 ] && echo "ok   backupPrepareCommand dumps both Matrix databases"
# With no databases listed, there is no prepare command.
e=$(nix eval --json --impure --expr '((builtins.getFlake (toString ./.)).nixosConfigurations.indehome.extendModules { modules = [ ({ lib, ... }: { indehome.postgres.dumpDatabases = lib.mkForce [ ]; }) ]; }).config.services.restic.backups.drive.backupPrepareCommand' 2>/dev/null || echo MISSING)
if [ "$e" = null ]; then echo "ok   no databases, no backupPrepareCommand"; else echo "FAIL no databases: backupPrepareCommand = $e"; r=1; fi
exit $r
