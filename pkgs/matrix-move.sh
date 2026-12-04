#!/usr/bin/env bash
# The one move of the Matrix import (laptop, as root): the Synapse database built on the desktop
# replaces the laptop's, with a snapshot to go back to. MAS and its database are never touched,
# and media on the laptop is only ever added to, never deleted.
#   matrix-move snapshot         stop Synapse; dump its database, copy the signing key and list the
#                                media files into $DIR. Synapse stays stopped (the freeze).
#   matrix-move apply BUILD_DIR  BUILD_DIR/build.dump replaces the database, BUILD_DIR/media_store/
#                                is added to the media store, Synapse starts. Needs the freeze, and
#                                the build of this very snapshot (BUILD_DIR/build.snapshot-id equal
#                                to $DIR/snapshot.id); a failed restore leaves Synapse stopped.
#   matrix-move rollback         stop Synapse, restore the snapshot, start Synapse. Needs an apply
#                                (applied) or the freeze (frozen), and a snapshot.dump matching
#                                snapshot.id (checked before anything is dropped). A successful
#                                rollback retires the snapshot (Synapse runs on from it).
#   matrix-move done             the owner has checked the moved chat: the move is over. Retires
#                                the snapshot and removes applied (only when applied is there and
#                                neither frozen nor restoring); no rollback after it.
#   matrix-move thaw             end the freeze without a restore (the build was abandoned): start
#                                Synapse on the database the snapshot was taken from, and retire the
#                                snapshot (snapshot.dump and snapshot.id renamed *.retired-<UTC
#                                time>): Synapse runs on, so it is stale and can never be applied
#                                over or rolled back to.
# snapshot.id is the sha256 of snapshot.dump. The owner copies snapshot.dump and snapshot.id to
# the desktop's work folder; the build VM restores only a dump that matches its ID, and its dump
# writes build.snapshot-id (the ID of the snapshot it restored) next to build.dump. The owner
# copies build.dump, build.snapshot-id and media_store/ to the laptop. So a build applies only over
# the snapshot it was built from, and only while the freeze has held since then: nothing sent on
# the laptop is overwritten. A snapshot is used once: thaw, a successful rollback and done retire
# it; a new move starts with a new snapshot.
# Markers in $DIR, each one keeping something from happening:
#   frozen     snapshot creates it before stopping Synapse; Synapse can't start while it is there
#              (the unit's ConditionPathExists in modules/matrix.nix): no reboot, switch, secret's
#              restartUnits or manual start brings Synapse back on the snapshotted database during
#              the build, so nothing sent in that window is overwritten by apply. Only a successful
#              apply, a successful rollback or thaw removes it.
#   restoring  a restore is under way or failed: Synapse can't start (same unit condition).
#   applied    the database may be the build's: only a successful rollback removes it; snapshot and
#              thaw refuse while it is there, so the way back is never replaced by a built database.
# Every long step shows progress and the time remaining on stderr (pv, rsync). Nothing here
# prints database contents.
# Env (set by the Nix wrapper; overridden in tests): MATRIX_MOVE_DIR (default /var/lib/matrix-move),
# MATRIX_MOVE_MEDIA (Synapse's media store), MATRIX_MOVE_KEY (Synapse's signing key).
set -euo pipefail
umask 077
DIR=${MATRIX_MOVE_DIR:-/var/lib/matrix-move}
MEDIA=${MATRIX_MOVE_MEDIA:-/var/lib/matrix-synapse/media_store}
KEY=${MATRIX_MOVE_KEY:-/var/lib/matrix-synapse/homeserver.signing.key}
DB=matrix-synapse
# Bytes of every table (with its TOAST data, without indexes): about what pg_dump -Z0 writes.
TABLES_SIZE="SELECT coalesce(sum(pg_table_size(c.oid)), 0)::bigint FROM pg_class c
  JOIN pg_namespace n ON n.oid = c.relnamespace
  WHERE c.relkind IN ('r', 'm') AND n.nspname NOT IN ('pg_catalog', 'information_schema')"

log() { echo "matrix-move: $*" >&2; }
die() { log "$*"; exit 1; }
usage() { die "usage: matrix-move snapshot | apply BUILD_DIR | rollback | thaw | done"; }
as_postgres() { runuser -u postgres -- "$@"; }

# restore FILE: replace Synapse's database with the dump FILE. Returns non-zero on any error
# (callers use it in `||`, where set -e is off, so every step checks for itself).
# It first creates $DIR/restoring, which keeps Synapse from starting at all (the unit's
# ConditionPathExists in modules/matrix.nix: no boot, switch or restart starts it on a half-restored
# database). The caller removes the marker once the move is complete; a failure leaves it.
# pg_restore's messages go to $DIR/restore.err (0600), never to the terminal: a data error quotes
# the row (`CONTEXT: COPY ..., line N: <row>`), which can be message text. The server would log the
# same error (with the row) to the journal: PGOPTIONS keeps this session's errors out of its log.
# Synapse is stopped by every caller, so dropdb --force only ends stray sessions (a nightly
# pg_dump), which would otherwise fail the move.
restore() {
  local f=$1 size rc=0
  size=$(stat -c %s "$f") || return 1
  : > "$DIR/restoring" || return 1
  log "replacing database $DB (Synapse can't start until this move completes)"
  as_postgres dropdb --force --if-exists "$DB" || return 1
  as_postgres createdb -O "$DB" "$DB" || return 1
  log "restoring $(basename "$f") ($size bytes)"
  pv -f -s "$size" "$f" \
    | as_postgres env PGOPTIONS='-c log_min_messages=fatal -c log_min_error_statement=panic' \
      pg_restore --exit-on-error -d "$DB" 2> "$DIR/restore.err" || rc=$?
  if [ "$rc" -ne 0 ]; then
    log "pg_restore failed (exit $rc); its messages are in $DIR/restore.err (they may quote data)"
    return 1
  fi
}

snapshot() {
  # A half-restored database is no snapshot; after an apply the database is the build's: a
  # snapshot now would replace the way back.
  [ ! -e "$DIR/restoring" ] || die "a restore did not complete ($DIR/restoring); run 'matrix-move rollback' first"
  [ ! -e "$DIR/applied" ] || die "a build is applied; run 'matrix-move rollback' first"
  install -d -m 0700 "$DIR"
  # The freeze: from here nothing starts Synapse until apply, rollback or thaw.
  : > "$DIR/frozen"
  trap 'rm -f "$DIR/snapshot.dump.new"; log "snapshot failed; Synapse stays stopped (the freeze holds): run '"'"'matrix-move thaw'"'"' to bring it back, or snapshot again"' EXIT
  # The old ID goes first: until the new dump and its ID are complete, nothing matches (and
  # rollback refuses a dump without its ID). A partial dump from an earlier failure goes too.
  rm -f "$DIR/snapshot.id" "$DIR/snapshot.dump.new"
  log "stopping Synapse (it stays stopped until apply, rollback or thaw)"
  systemctl stop matrix-synapse
  local size
  # Uncompressed (-Z0), so the dump's size is close to the tables' data and the ETA holds.
  size=$(as_postgres psql -tA -d "$DB" -c "$TABLES_SIZE")
  log "dumping database $DB (about $size bytes)"
  as_postgres pg_dump -Fc -Z0 "$DB" | pv -f -s "$size" > "$DIR/snapshot.dump.new"
  mv "$DIR/snapshot.dump.new" "$DIR/snapshot.dump"
  sha256sum < "$DIR/snapshot.dump" | cut -d' ' -f1 > "$DIR/snapshot.id.new"
  mv "$DIR/snapshot.id.new" "$DIR/snapshot.id"
  install -m 0600 "$KEY" "$DIR/signing.key"
  if [ -d "$MEDIA" ]; then
    (cd "$MEDIA" && find . -type f -printf '%P\n' | LC_ALL=C sort) > "$DIR/media.list"
  else
    : > "$DIR/media.list"
  fi
  trap - EXIT
  log "snapshot written to $DIR ($(wc -l < "$DIR/media.list") media files listed), id $(cat "$DIR/snapshot.id")"
}

apply() {
  local build=$1
  [ -s "$DIR/snapshot.dump" ] && [ -s "$DIR/snapshot.id" ] || die "no snapshot in $DIR: run 'matrix-move snapshot' first"
  # Since the snapshot, Synapse may have run (thaw): what was sent then, apply would overwrite.
  [ -e "$DIR/frozen" ] || die "the freeze is not held ($DIR/frozen is missing): nothing to apply over; snapshot again and build from that"
  [ -s "$build/build.snapshot-id" ] \
    || die "$build/build.snapshot-id is missing: the build must carry the ID of the snapshot it was built from (matrix-build-dump writes it)"
  [ "$(cat "$build/build.snapshot-id")" = "$(cat "$DIR/snapshot.id")" ] \
    || die "$build/build.snapshot-id is not this snapshot's ($DIR/snapshot.id): that build is of another snapshot"
  if systemctl is-active --quiet matrix-synapse; then die "Synapse is running: run 'matrix-move snapshot' first"; fi
  [ -d "$build/media_store" ] || die "$build/media_store is missing"
  pg_restore --list "$build/build.dump" > /dev/null || die "$build/build.dump is not a readable dump"
  # From here the database may be the build's (even half of it), until a rollback succeeds.
  : > "$DIR/applied"
  restore "$build/build.dump" || die "restore failed; run 'matrix-move rollback'"
  log "adding the build's media files (existing files are never replaced or deleted)"
  install -d "$MEDIA"
  rsync -a --ignore-existing --info=progress2 --no-inc-recursive "$build/media_store/" "$MEDIA/" >&2 \
    || die "media copy failed; Synapse stays stopped. Re-run apply, or run 'matrix-move rollback'"
  chown -R matrix-synapse:matrix-synapse "$MEDIA"
  rm -f "$DIR/restoring" "$DIR/frozen"
  log "starting Synapse"
  systemctl start matrix-synapse
  log "moved"
}

rollback() {
  [ -s "$DIR/snapshot.dump" ] || die "no snapshot in $DIR"
  # Without an apply or the freeze, Synapse ran on after the snapshot: it is stale.
  [ -e "$DIR/applied" ] || [ -e "$DIR/frozen" ] || die "nothing to roll back: no build is applied and the freeze is not held"
  # Only the snapshot whose ID is there: a dump without one is older than a failed re-snapshot.
  [ -s "$DIR/snapshot.id" ] || die "$DIR/snapshot.id is missing: snapshot.dump is not the current snapshot; not restoring it"
  local size
  size=$(stat -c %s "$DIR/snapshot.dump")
  log "checking snapshot.dump against snapshot.id ($size bytes)"
  [ "$(pv -f -s "$size" "$DIR/snapshot.dump" | sha256sum | cut -d' ' -f1)" = "$(cat "$DIR/snapshot.id")" ] \
    || die "snapshot.dump does not match $DIR/snapshot.id: not restoring it"
  log "stopping Synapse"
  systemctl stop matrix-synapse
  restore "$DIR/snapshot.dump" || die "rollback restore failed; Synapse stays stopped"
  # Synapse runs on from the restored snapshot: it is used up.
  retire
  rm -f "$DIR/applied" "$DIR/restoring" "$DIR/frozen"
  log "starting Synapse"
  systemctl start matrix-synapse
  log "rolled back to the snapshot, now retired (media added by apply stays, unreferenced)"
}

# retire: the snapshot is stale or used up; renamed so no apply or rollback can use it.
retire() {
  local ts f
  ts=$(date -u +%Y%m%dT%H%M%SZ)
  for f in snapshot.dump snapshot.id; do
    [ ! -e "$DIR/$f" ] || mv "$DIR/$f" "$DIR/$f.retired-$ts"
  done
  log "the snapshot is retired (*.retired-$ts); delete it once you no longer want it"
}

thaw() {
  [ ! -e "$DIR/restoring" ] || die "a restore did not complete; run 'matrix-move rollback'"
  [ ! -e "$DIR/applied" ] || die "a build is applied; run 'matrix-move rollback'"
  # Synapse runs on from here: the snapshot goes stale, so no apply or rollback may use it.
  retire
  rm -f "$DIR/frozen"
  log "starting Synapse (the freeze is over)"
  systemctl start matrix-synapse
}

done_() {
  [ -e "$DIR/applied" ] || die "no build is applied: nothing to finish"
  [ ! -e "$DIR/restoring" ] || die "a restore did not complete; run 'matrix-move rollback'"
  [ ! -e "$DIR/frozen" ] || die "the freeze is held: apply or thaw first"
  retire
  rm -f "$DIR/applied"
  log "the move is done: no rollback from here; a new move starts with 'matrix-move snapshot'"
}

case ${1:-} in
  snapshot | rollback | thaw | "done") [ $# -eq 1 ] || usage ;;
  apply) [ $# -eq 2 ] || usage ;;
  *) usage ;;
esac
[ "$(id -u)" = 0 ] || die "run as root"
cmd=$1; shift
[ "$cmd" != "done" ] || cmd=done_  # (done is a shell keyword)
"$cmd" "$@"
