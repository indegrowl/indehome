#!/usr/bin/env bash
# Tests for pkgs/matrix-move.sh with stubbed system commands that log their argv.
# Run: bash tests/matrix-move.sh pkgs/matrix-move.sh
set -uo pipefail
SCRIPT=$(realpath "${1:?usage: matrix-move.sh <path to pkgs/matrix-move.sh>}")
fails=0
check() { if eval "$2"; then echo "ok   $1"; else echo "FAIL $1"; fails=$((fails+1)); fi; }
W=$(mktemp -d); trap 'rm -rf "$W"' EXIT

# Stubs: each logs "<name> <argv>" to $LOG. pg_dump writes a fake database; pv passes its file
# (or stdin) through; pg_restore logs what it read on stdin (FAIL_RESTORE=1: fails a restore);
# systemctl is-active says inactive unless SYNAPSE_ACTIVE=1; psql gives 4242 for the sum of the
# tables' sizes (pg_table_size) and 9999 for anything else (e.g. pg_database_size).
mkdir "$W/bin"
stub() { printf '#!/usr/bin/env bash\necho "%s $*" >> "$LOG"\n%s\n' "$1" "${2:-}" > "$W/bin/$1"; chmod +x "$W/bin/$1"; }
# systemctl also notes whether the freeze's hold marker is there when Synapse is stopped or started.
stub systemctl '[ "$1" = is-active ] && { [ "${SYNAPSE_ACTIVE:-0}" = 1 ]; exit; }
[ -e "$MATRIX_MOVE_DIR/frozen" ] && echo "frozen-seen-by systemctl-$1" >> "$LOG"; exit 0'
stub runuser 'while [ "$1" != -- ]; do shift; done; shift; exec "$@"'
stub pg_dump 'echo DATABASE-CONTENT-SECRET; [ "${FAIL_DUMP:-0}" != 1 ]'
stub psql 'case "$*" in *pg_table_size*) echo 4242 ;; *) echo 9999 ;; esac'
stub pv 'f=""; for a; do f=$a; done; if [ -f "$f" ]; then cat "$f"; else cat; fi'
stub pg_restore 'case " $* " in *" --list "*) exit 0 ;; esac; echo "pg_restore-stdin $(cat)" >> "$LOG"
echo "pg_restore-env PGOPTIONS=${PGOPTIONS:-}" >> "$LOG"
[ "${FAIL_RESTORE:-0}" = 1 ] && { echo "CONTEXT:  COPY event_json, line 7: CANARY-MESSAGE-TEXT" >&2; exit 1; }; exit 0'
# These note whether the restoring marker (Synapse's start guard) is there when they run.
seen='[ -e "$MATRIX_MOVE_DIR/restoring" ] && echo "restoring-seen-by $(basename "$0")" >> "$LOG"; true'
stub dropdb "$seen"
stub createdb
stub rsync "$seen; echo RSYNC-PROGRESS"
stub chown "$seen"
stub id 'echo 0'
export PATH="$W/bin:$PATH"

# A fresh laptop: Synapse's data dir with a signing key and two media files; an empty move dir.
setup() {
  T=$W/$1; mkdir -p "$T/synapse/media_store/local_content/ab" "$T/build/media_store"
  echo key > "$T/synapse/homeserver.signing.key"
  echo m1 > "$T/synapse/media_store/local_content/ab/one"
  echo m2 > "$T/synapse/media_store/local_content/ab/two"
  echo BUILD-DUMP > "$T/build/build.dump"
  export LOG=$T/log MATRIX_MOVE_DIR=$T/move \
    MATRIX_MOVE_MEDIA=$T/synapse/media_store MATRIX_MOVE_KEY=$T/synapse/homeserver.signing.key
  : > "$LOG"
}
# snapshot, and a build of it: build.snapshot-id is the ID of the snapshot the build VM restored
# (matrix-build-dump writes it next to build.dump)
snap() { bash "$SCRIPT" snapshot >/dev/null 2>&1 && cp "$T/move/snapshot.id" "$T/build/build.snapshot-id"; }
# line N of the first log line matching a fixed string (0 if absent)
at() { grep -nF -- "$1" "$LOG" | head -n1 | cut -d: -f1 | grep . || echo 0; }

setup snap
out=$(bash "$SCRIPT" snapshot 2>&1); rc=$?
stop=$(at 'systemctl stop matrix-synapse'); dump=$(at 'pg_dump -Fc -Z0 matrix-synapse')
check snapshot_stops_and_dumps '[ $rc -eq 0 ] && [ "$stop" -gt 0 ] && [ "$dump" -gt "$stop" ] \
  && [ "$(cat $T/move/snapshot.dump)" = DATABASE-CONTENT-SECRET ] && [ "$(cat $T/move/signing.key)" = key ] \
  && [ "$(cat $T/move/media.list)" = "$(printf "local_content/ab/one\nlocal_content/ab/two")" ] \
  && ! grep -q "systemctl start" $LOG'
check snapshot_is_private '[ "$(stat -c %a $T/move)" = 700 ] && [ "$(stat -c %a $T/move/snapshot.dump)" = 600 ] && [ "$(stat -c %a $T/move/signing.key)" = 600 ]'
check never_prints_database '! grep -q DATABASE-CONTENT <<<"$out"'
# The snapshot's ID (sha256 of the dump) ties a build to it.
check snapshot_writes_its_id '[ "$(cat $T/move/snapshot.id)" = "$(sha256sum < $T/move/snapshot.dump | cut -d" " -f1)" ] \
  && [ "$(stat -c %a $T/move/snapshot.id)" = 600 ]'
# The freeze holds: the marker (the unit's second ConditionPathExists) is there before Synapse
# stops and stays, so nothing (a reboot, a secret's restartUnits, a manual start) brings it back.
check snapshot_holds_the_freeze '[ -e "$T/move/frozen" ] && grep -qx "frozen-seen-by systemctl-stop" $LOG'
check frozen_is_private '[ "$(stat -c %a $T/move)" = 700 ]'

# A failed snapshot keeps the freeze, says how to end it, and leaves no ID for a half dump.
setup snapfail
out=$(FAIL_DUMP=1 bash "$SCRIPT" snapshot 2>&1); rc=$?
check failed_snapshot_says_thaw '[ $rc -ne 0 ] && [ -e "$T/move/frozen" ] && [ ! -e "$T/move/snapshot.id" ] \
  && grep -qF "Synapse stays stopped" <<<"$out" && grep -qF "matrix-move thaw" <<<"$out"'
snap  # a good snapshot first: a failed one after it must not leave its ID
echo LEFTOVER > "$T/move/snapshot.dump.new"
FAIL_DUMP=1 bash "$SCRIPT" snapshot >/dev/null 2>&1
check failed_snapshot_drops_the_old_id '[ ! -e "$T/move/snapshot.id" ]'
check failed_snapshot_leaves_no_partial_dump '[ ! -e "$T/move/snapshot.dump.new" ]'
# The scenario: a failed re-snapshot left the freeze and an older snapshot.dump without its ID.
# rollback must not restore that dump (it predates whatever happened since).
: > "$LOG"
out=$(bash "$SCRIPT" rollback 2>&1); rc=$?
check rollback_refuses_after_failed_resnapshot '[ $rc -ne 0 ] && grep -q "snapshot.id" <<<"$out" \
  && ! grep -qE "^(dropdb|pg_restore|systemctl stop)" $LOG'
# A leftover partial dump never ends up in a snapshot.
setup leftover
mkdir -p "$T/move"; echo LEFTOVER > "$T/move/snapshot.dump.new"
snap
check snapshot_ignores_a_leftover_partial_dump '[ "$(cat "$T/move/snapshot.dump")" = DATABASE-CONTENT-SECRET ] \
  && [ ! -e "$T/move/snapshot.dump.new" ] && ! grep -q "^pv .*snapshot.dump.new" $LOG'

# apply only the build of the current, frozen snapshot.
setup nofreeze
snap; rm "$T/move/frozen"; : > "$LOG"
out=$(bash "$SCRIPT" apply "$T/build" 2>&1); rc=$?
check apply_requires_the_freeze '[ $rc -ne 0 ] && grep -q frozen <<<"$out" && ! grep -q dropdb $LOG && [ ! -e "$T/move/applied" ]'
setup otherid
snap; echo 0000 > "$T/build/build.snapshot-id"; : > "$LOG"
out=$(bash "$SCRIPT" apply "$T/build" 2>&1); rc=$?
check apply_refuses_another_snapshots_build '[ $rc -ne 0 ] && grep -q "build.snapshot-id" <<<"$out" && ! grep -q dropdb $LOG \
  && [ ! -e "$T/move/applied" ] && [ -e "$T/move/frozen" ]'
rm "$T/build/build.snapshot-id"
# (the work folder's input snapshot.id is not the build's binding)
cp "$T/move/snapshot.id" "$T/build/snapshot.id"
out=$(bash "$SCRIPT" apply "$T/build" 2>&1); rc=$?
check apply_refuses_a_build_without_id '[ $rc -ne 0 ] && ! grep -q dropdb $LOG && [ ! -e "$T/move/applied" ]'

setup nosnap
out=$(bash "$SCRIPT" apply "$T/build" 2>&1); rc=$?
check apply_requires_snapshot '[ $rc -ne 0 ] && ! grep -q dropdb $LOG && ! grep -q "systemctl start" $LOG'

setup running
snap; : > "$LOG"
out=$(SYNAPSE_ACTIVE=1 bash "$SCRIPT" apply "$T/build" 2>&1); rc=$?
check apply_requires_synapse_stopped '[ $rc -ne 0 ] && ! grep -q dropdb $LOG'

setup fail
snap; : > "$LOG"
out=$(FAIL_RESTORE=1 bash "$SCRIPT" apply "$T/build" 2>&1); rc=$?
check failed_apply_keeps_the_freeze '[ -e "$T/move/frozen" ]'
check move_stops_on_restore_error '[ $rc -ne 0 ] && grep -qF "run '"'"'matrix-move rollback'"'"'" <<<"$out" \
  && ! grep -q "systemctl start" $LOG && ! grep -q "^rsync" $LOG'
check failed_restore_keeps_synapse_guard '[ -e "$T/move/restoring" ] && grep -qx "restoring-seen-by dropdb" $LOG'
check restore_errors_stay_private '! grep -q CANARY <<<"$out" && grep -qF "$T/move/restore.err" <<<"$out" \
  && grep -q CANARY "$T/move/restore.err" && [ "$(stat -c %a "$T/move/restore.err")" = 600 ]'
FAIL_RESTORE=1 bash "$SCRIPT" rollback >/dev/null 2>&1
check failed_rollback_keeps_synapse_guard '[ -e "$T/move/restoring" ] && [ "$(grep -c "systemctl start" $LOG)" = 0 ] \
  && [ -e "$T/move/frozen" ]'
# thaw never starts Synapse over a half-restored database or a build.
: > "$LOG"
out=$(bash "$SCRIPT" thaw 2>&1); rc=$?
check thaw_refuses_while_restoring '[ $rc -ne 0 ] && [ -e "$T/move/frozen" ] && ! grep -q "systemctl start" $LOG'
out=$(bash "$SCRIPT" snapshot 2>&1); rc=$?
check snapshot_refuses_while_restoring '[ $rc -ne 0 ] && grep -q restoring <<<"$out" \
  && ! grep -q "systemctl stop" $LOG && ! grep -q "^pg_dump" $LOG'

setup apply
snap; : > "$LOG"
out=$(bash "$SCRIPT" apply "$T/build" 2>&1); rc=$?
check apply_restores_build '[ $rc -eq 0 ] && grep -qx "pg_restore-stdin BUILD-DUMP" $LOG \
  && [ $(at "dropdb") -lt $(at "createdb -O matrix-synapse matrix-synapse") ] \
  && [ $(at "rsync") -gt $(at "pg_restore-stdin") ] && [ $(at "chown -R matrix-synapse:matrix-synapse") -gt $(at "rsync") ] \
  && [ $(at "systemctl start matrix-synapse") -gt $(at "chown -R") ]'
check apply_ends_the_freeze '[ ! -e "$T/move/frozen" ] && grep -q "^systemctl start matrix-synapse" $LOG \
  && ! grep -qx "frozen-seen-by systemctl-start" $LOG'
check restore_is_quiet_in_the_server_log 'grep -qx "pg_restore-env PGOPTIONS=-c log_min_messages=fatal -c log_min_error_statement=panic" $LOG'
check dropdb_forces 'grep -qx "dropdb --force --if-exists matrix-synapse" $LOG'
check apply_guards_synapse_until_media_done 'grep -qx "restoring-seen-by dropdb" $LOG && grep -qx "restoring-seen-by rsync" $LOG \
  && grep -qx "restoring-seen-by chown" $LOG && [ ! -e "$T/move/restoring" ]'
check progress_goes_to_stderr '! grep -q RSYNC-PROGRESS <<<"$(bash "$SCRIPT" apply "$T/build" 2>/dev/null)"'
rs=$(grep '^rsync' $LOG)
check apply_never_deletes_media 'grep -q -- "--ignore-existing" <<<"$rs" && ! grep -q -- "--delete" <<<"$rs" \
  && grep -qF -- "$T/build/media_store/ $T/synapse/media_store/" <<<"$rs"'

# A build is applied: snapshot must refuse (it would replace the way back with the built database),
# before stopping Synapse or touching snapshot.dump. A successful rollback clears the marker.
setup applied
snap; bash "$SCRIPT" apply "$T/build" >/dev/null 2>&1; : > "$LOG"
before=$(cat "$T/move/snapshot.dump")
out=$(bash "$SCRIPT" snapshot 2>&1); rc=$?
check snapshot_refuses_while_applied '[ $rc -ne 0 ] && [ -e "$T/move/applied" ] \
  && grep -qF "matrix-move: a build is applied; run '"'"'matrix-move rollback'"'"' first" <<<"$out" \
  && ! grep -q "systemctl stop" $LOG && ! grep -q "^pg_dump" $LOG && [ "$(cat "$T/move/snapshot.dump")" = "$before" ]'
bash "$SCRIPT" rollback >/dev/null 2>&1; rc=$?; : > "$LOG"
snap; rc2=$?
check rollback_clears_applied '[ $rc -eq 0 ] && [ ! -e "$T/move/applied" ] && [ $rc2 -eq 0 ] && grep -q "^pg_dump" $LOG'
# A failed restore still counts as applied (the database may be half the build's).
setup appliedfail
snap; FAIL_RESTORE=1 bash "$SCRIPT" apply "$T/build" >/dev/null 2>&1
check failed_apply_marks_applied '[ -e "$T/move/applied" ] && ! snap'

setup rollback
snap; : > "$LOG"
out=$(bash "$SCRIPT" rollback 2>&1); rc=$?
check rollback_restores_snapshot '[ $rc -eq 0 ] && [ $(at "systemctl stop matrix-synapse") -gt 0 ] \
  && grep -qx "pg_restore-stdin DATABASE-CONTENT-SECRET" $LOG \
  && [ $(at "systemctl start matrix-synapse") -gt $(at "pg_restore-stdin") ] && ! grep -q "^rsync" $LOG'
check rollback_never_prints_database '! grep -q DATABASE-CONTENT <<<"$out"'
check rollback_clears_synapse_guard 'grep -qx "restoring-seen-by dropdb" $LOG && [ ! -e "$T/move/restoring" ]'
check rollback_ends_the_freeze '[ ! -e "$T/move/frozen" ] && ! grep -qx "frozen-seen-by systemctl-start" $LOG'
# Synapse runs on the restored snapshot from here: it is used up, never to be restored again.
check rollback_retires_the_snapshot '[ ! -e "$T/move/snapshot.dump" ] && [ ! -e "$T/move/snapshot.id" ] \
  && ls "$T/move" | grep -qxE "snapshot\.dump\.retired-[0-9]{8}T[0-9]{6}Z"'
: > "$LOG"
out=$(bash "$SCRIPT" rollback 2>&1); rc=$?
check no_second_rollback '[ $rc -ne 0 ] && ! grep -qE "^(dropdb|pg_restore|systemctl stop)" $LOG'
# rollback checks the dump against its ID (with progress) before dropping anything.
setup rollbackcheck
snap; echo CHANGED > "$T/move/snapshot.dump"; : > "$LOG"
out=$(bash "$SCRIPT" rollback 2>&1); rc=$?
check rollback_refuses_a_dump_not_matching_its_id '[ $rc -ne 0 ] && grep -q "snapshot.id" <<<"$out" \
  && ! grep -qE "^(dropdb|pg_restore|systemctl stop)" $LOG && [ -e "$T/move/frozen" ]'
setup rollbackhash
snap; : > "$LOG"; size=$(stat -c %s "$T/move/snapshot.dump")
bash "$SCRIPT" rollback >/dev/null 2>&1
check rollback_hashes_with_progress '[ "$(grep -cE "^pv .*-s $size .*/move/snapshot.dump\$" $LOG)" -eq 2 ] \
  && [ $(at "pv") -lt $(at "dropdb") ]'

# done: the owner checked the moved chat; the snapshot is retired and the move is over.
setup done
snap; bash "$SCRIPT" apply "$T/build" >/dev/null 2>&1; : > "$LOG"
out=$(bash "$SCRIPT" done 2>&1); rc=$?
check done_ends_the_move '[ $rc -eq 0 ] && [ ! -e "$T/move/applied" ] && [ ! -e "$T/move/snapshot.dump" ] \
  && [ ! -e "$T/move/snapshot.id" ] && ls "$T/move" | grep -qxE "snapshot\.dump\.retired-[0-9]{8}T[0-9]{6}Z" \
  && ! grep -qE "^(dropdb|pg_restore|systemctl)" $LOG'
out=$(bash "$SCRIPT" rollback 2>&1); rc1=$?
bash "$SCRIPT" snapshot >/dev/null 2>&1; rc2=$?
check after_done_no_rollback_but_snapshot '[ $rc1 -ne 0 ] && [ $rc2 -eq 0 ] && [ -s "$T/move/snapshot.id" ]'
setup donerefuses
out=$(bash "$SCRIPT" done 2>&1); rc1=$?   # nothing applied
snap; out=$(bash "$SCRIPT" done 2>&1); rc2=$?   # frozen, nothing applied
bash "$SCRIPT" apply "$T/build" >/dev/null 2>&1; : > "$T/move/restoring"
out=$(bash "$SCRIPT" done 2>&1); rc3=$?   # a restore did not complete
rm "$T/move/restoring"; : > "$T/move/frozen"
out=$(bash "$SCRIPT" done 2>&1); rc4=$?   # frozen
check done_refuses_unless_only_applied '[ $rc1 -ne 0 ] && [ $rc2 -ne 0 ] && [ $rc3 -ne 0 ] && [ $rc4 -ne 0 ] \
  && [ -e "$T/move/applied" ] && [ -s "$T/move/snapshot.dump" ]'

# thaw: the way out of a freeze without a restore (the build was abandoned).
setup thaw
snap; : > "$LOG"
out=$(bash "$SCRIPT" thaw 2>&1); rc=$?
check thaw_ends_the_freeze '[ $rc -eq 0 ] && [ ! -e "$T/move/frozen" ] && grep -q "^systemctl start matrix-synapse" $LOG \
  && ! grep -qx "frozen-seen-by systemctl-start" $LOG && ! grep -qE "^(dropdb|pg_restore)" $LOG'
# Synapse runs on from here: the snapshot is stale, never to be applied over or rolled back to.
check thaw_retires_the_snapshot '[ ! -e "$T/move/snapshot.dump" ] && [ ! -e "$T/move/snapshot.id" ] \
  && ls "$T/move" | grep -qxE "snapshot\.dump\.retired-[0-9]{8}T[0-9]{6}Z" \
  && ls "$T/move" | grep -qxE "snapshot\.id\.retired-[0-9]{8}T[0-9]{6}Z"'
: > "$LOG"
out=$(bash "$SCRIPT" apply "$T/build" 2>&1); rc1=$?
out=$(bash "$SCRIPT" rollback 2>&1); rc2=$?
check nothing_applies_after_thaw '[ $rc1 -ne 0 ] && [ $rc2 -ne 0 ] && ! grep -qE "^(dropdb|pg_restore|systemctl stop)" $LOG'
# A snapshot with neither the freeze nor an apply (e.g. its files put back by hand): no rollback.
setup stale
snap; rm "$T/move/frozen"; : > "$LOG"
out=$(bash "$SCRIPT" rollback 2>&1); rc=$?
check rollback_requires_applied_or_frozen '[ $rc -ne 0 ] && ! grep -qE "^(dropdb|pg_restore|systemctl stop)" $LOG'
setup thawapplied
snap; bash "$SCRIPT" apply "$T/build" >/dev/null 2>&1; : > "$T/move/frozen"; : > "$LOG"
out=$(bash "$SCRIPT" thaw 2>&1); rc=$?
check thaw_refuses_while_applied '[ $rc -ne 0 ] && [ -e "$T/move/frozen" ] && grep -q rollback <<<"$out" \
  && ! grep -q "systemctl start" $LOG'

# Progress with an ETA on every long step: pv -s <bytes> after an uncompressed pg_dump (-Z0, sized
# by the sum of the tables' sizes, so the bar ends near 100%) and in
# front of every pg_restore (the dump's size), and rsync with --info=progress2 over the whole
# file list (--no-inc-recursive, so its percentage and ETA cover everything from the start).
setup eta
snap
bash "$SCRIPT" apply "$T/build" >/dev/null 2>&1
snapsize=$(stat -c %s $T/move/snapshot.dump)
bash "$SCRIPT" rollback >/dev/null 2>&1
restores=$(grep -c '^pg_restore-stdin' $LOG)
# (the snapshot's pv runs twice: its hash check, then the restore)
pvs=$(grep -cE "^pv .*-s ($(stat -c %s $T/build/build.dump) $T/build/build.dump|$snapsize $T/move/snapshot.dump)\$" $LOG)
check shows_eta '[ "$restores" -eq 2 ] && [ "$pvs" -eq 3 ] && grep -qE "^pv .*-s 4242( |\$)" $LOG \
  && grep -q "^psql .*pg_table_size" $LOG && grep -q "^pg_dump -Fc -Z0 matrix-synapse\$" $LOG \
  && grep "^rsync" $LOG | grep -- "--info=progress2" | grep -q -- "--no-inc-recursive"'

setup usage
bash "$SCRIPT" >/dev/null 2>&1; rc1=$?
bash "$SCRIPT" bogus >/dev/null 2>&1; rc2=$?
bash "$SCRIPT" thaw extra >/dev/null 2>&1; rc3=$?
bash "$SCRIPT" done extra >/dev/null 2>&1; rc4=$?
check bad_usage_fails '[ $rc1 -ne 0 ] && [ $rc2 -ne 0 ] && [ $rc3 -ne 0 ] && [ $rc4 -ne 0 ] && [ ! -s $LOG ]'

echo "$fails failed"; [ $fails -eq 0 ]
