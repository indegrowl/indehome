#!/usr/bin/env bash
# Tests for pkgs/db-dump.sh with a fake pg_dump. Run: bash tests/db-dump.sh pkgs/db-dump.sh
set -uo pipefail
SCRIPT=$(realpath "${1:?usage: db-dump.sh <path to pkgs/db-dump.sh>}")
fails=0
check() { if eval "$2"; then echo "ok   $1"; else echo "FAIL $1"; fails=$((fails+1)); fi; }
W=$(mktemp -d); trap 'rm -rf "$W"' EXIT
# Fake pg_dump: prints dump-of-<last arg>; exits 1 for the db named in $FAIL_DB.
cat > "$W/fake" <<'FAKE'
#!/usr/bin/env bash
for db; do :; done
[ "$db" = "${FAIL_DB:-}" ] && exit 1
echo "dump-of-$db"
FAKE
chmod +x "$W/fake"
export PG_DUMP="$W/fake"

T=$W/ok
bash "$SCRIPT" "$T" a b; rc=$?
check dumps_each_db '[ $rc -eq 0 ] && [ "$(cat $T/a.dump)" = dump-of-a ] && [ "$(cat $T/b.dump)" = dump-of-b ] && [ -z "$(ls $T/*.new 2>/dev/null)" ]'
check dir_is_private '[ "$(stat -c %a $T)" = 700 ]'

T=$W/fail; mkdir "$T"; echo old > "$T/a.dump"
FAIL_DB=a bash "$SCRIPT" "$T" a b; rc=$?
check failed_dump_keeps_old_and_fails '[ $rc -ne 0 ] && [ "$(cat $T/a.dump)" = old ] && [ ! -e $T/a.dump.new ]'
check failure_does_not_stop_other_dbs '[ "$(cat $T/b.dump)" = dump-of-b ]'

echo "$fails failed"; [ $fails -eq 0 ]
