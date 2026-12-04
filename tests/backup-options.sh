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
exit $r
