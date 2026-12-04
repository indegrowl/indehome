#!/usr/bin/env bash
# Dump each named Postgres database to DIR/<db>.dump (custom format) before the nightly backup.
# A failed dump keeps the previous good file, and the script exits non-zero so the backup fails visibly.
# Usage: db-dump.sh DIR DB...   PG_DUMP overrides the pg_dump command (default: as the postgres user).
set -euo pipefail
umask 077
dir=${1:?usage: db-dump.sh DIR DB...}; shift
read -ra pg_dump <<<"${PG_DUMP:-runuser -u postgres -- pg_dump}"
install -d -m 0700 "$dir"
failed=0
for db in "$@"; do
  if "${pg_dump[@]}" -Fc "$db" > "$dir/$db.dump.new"; then
    mv "$dir/$db.dump.new" "$dir/$db.dump"
  else
    echo "db-dump: dump of $db failed, keeping the previous dump" >&2
    rm -f "$dir/$db.dump.new"
    failed=1
  fi
done
exit "$failed"
