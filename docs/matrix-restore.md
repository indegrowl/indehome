# Restore the Matrix databases from the backup (owner, by hand)

Every night, before the Drive backup, `db-dump` writes `/var/lib/db-dumps/matrix-synapse.dump` and
`/var/lib/db-dumps/matrix-authentication-service.dump` (`pg_dump -Fc`), and restic saves them with the rest of `/var/lib`.
These steps put both databases back from a snapshot. Everything sent after that snapshot is lost, so use the newest one
that is good. Both databases always come from the same snapshot: Synapse and MAS must agree on users and sessions.

All commands run as root on the laptop (`sudo -i`). `restic-drive` is restic with the backup's repository, password
and rclone config already set (from `modules/backup.nix`).

## 1. Get the dumps out of the backup

```sh
restic-drive snapshots                               # pick one; "latest" is the newest
R=$(mktemp -d)
restic-drive restore latest --target "$R" --include /var/lib/db-dumps
ls -l "$R/var/lib/db-dumps"                          # both .dump files, not empty
for db in matrix-synapse matrix-authentication-service; do
  pg_restore --list "$R/var/lib/db-dumps/$db.dump" >/dev/null && echo "$db ok"
done
```

## 2. Stop everything that uses them

```sh
systemctl stop matrix-accounts.timer matrix-accounts.service matrix-authentication-service.service matrix-synapse.service
```

## 3. Replace both databases

Each database is owned by the user of the same name.

```sh
for db in matrix-synapse matrix-authentication-service; do
  runuser -u postgres -- dropdb "$db"
  runuser -u postgres -- createdb -O "$db" "$db"
  # Read through stdin: the restored files are root's and postgres cannot open them.
  runuser -u postgres -- pg_restore --exit-on-error -d "$db" < "$R/var/lib/db-dumps/$db.dump"
done
```

If a `pg_restore` fails, stop there and ask Claude. Do not start the services on a half-restored database.

## 4. Start again

```sh
systemctl start matrix-synapse.service matrix-authentication-service.service
systemctl start matrix-accounts.timer
systemctl start matrix-accounts.service              # one run now instead of waiting for the timer
systemctl show -p Result --value matrix-accounts.service   # success
rm -rf "$R"
```

## 5. Check

- In Element X (or at `https://account.<server-name>/`), log in as each user. A password changed after the snapshot is back
  to the old one; `matrix-accounts` only creates missing users, it never resets passwords.
- Open a room and check the older messages are there.
- `journalctl -u matrix-synapse -u matrix-authentication-service --since -10min` shows no database errors.
