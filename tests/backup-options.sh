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
# With a database listed, the prepare command runs db-dump as the postgres user; with none, there is no prepare command.
p=$(nix eval --json --impure --expr '((builtins.getFlake (toString ./.)).nixosConfigurations.indehome.extendModules { modules = [ { indehome.postgres.dumpDatabases = [ "x" ]; } ]; }).config.services.restic.backups.drive.backupPrepareCommand' 2>/dev/null || echo MISSING)
if grep -qF db-dump <<<"$p" && grep -qF 'runuser -u postgres' <<<"$p" && grep -qF '/bin/pg_dump' <<<"$p"; then echo "ok   backupPrepareCommand runs db-dump"; else echo "FAIL backupPrepareCommand = $p"; r=1; fi
chk services.restic.backups.drive.backupPrepareCommand null
exit $r
