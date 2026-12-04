#!/usr/bin/env bash
# The one move of the Matrix import (laptop, as root): the Synapse database built on the desktop
# replaces the laptop's, with a snapshot to go back to. MAS and its database are never touched,
# and media on the laptop is only ever added to, never deleted.
#   matrix-move snapshot         stop Synapse; dump its database, copy the signing key and list the
#                                media files into $DIR. Synapse stays stopped (the freeze).
#   matrix-move apply BUILD_DIR  BUILD_DIR/build.dump replaces the database, BUILD_DIR/media_store/
#                                is added to the media store, Synapse starts. Needs a snapshot and
#                                Synapse stopped; a failed restore leaves Synapse stopped.
#   matrix-move rollback         stop Synapse, restore the snapshot, start Synapse.
#   matrix-move thaw             end the freeze without a restore (the build was abandoned): start
#                                Synapse on the database the snapshot was taken from.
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
usage() { die "usage: matrix-move snapshot | apply BUILD_DIR | rollback | thaw"; }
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
  log "stopping Synapse (it stays stopped until apply, rollback or thaw)"
  systemctl stop matrix-synapse
  local size
  # Uncompressed (-Z0), so the dump's size is close to the tables' data and the ETA holds.
  size=$(as_postgres psql -tA -d "$DB" -c "$TABLES_SIZE")
  log "dumping database $DB (about $size bytes)"
  as_postgres pg_dump -Fc -Z0 "$DB" | pv -f -s "$size" > "$DIR/snapshot.dump.new"
  mv "$DIR/snapshot.dump.new" "$DIR/snapshot.dump"
  install -m 0600 "$KEY" "$DIR/signing.key"
  if [ -d "$MEDIA" ]; then
    (cd "$MEDIA" && find . -type f -printf '%P\n' | LC_ALL=C sort) > "$DIR/media.list"
  else
    : > "$DIR/media.list"
  fi
  log "snapshot written to $DIR ($(wc -l < "$DIR/media.list") media files listed)"
}

apply() {
  local build=$1
  [ -s "$DIR/snapshot.dump" ] || die "no snapshot in $DIR: run 'matrix-move snapshot' first"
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
  log "stopping Synapse"
  systemctl stop matrix-synapse
  restore "$DIR/snapshot.dump" || die "rollback restore failed; Synapse stays stopped"
  rm -f "$DIR/applied" "$DIR/restoring" "$DIR/frozen"
  log "starting Synapse"
  systemctl start matrix-synapse
  log "rolled back to the snapshot (media added by apply stays, unreferenced)"
}

thaw() {
  [ ! -e "$DIR/restoring" ] || die "a restore did not complete; run 'matrix-move rollback'"
  [ ! -e "$DIR/applied" ] || die "a build is applied; run 'matrix-move rollback'"
  rm -f "$DIR/frozen"
  log "starting Synapse (the freeze is over; the snapshot stays in $DIR)"
  systemctl start matrix-synapse
}

case ${1:-} in
  snapshot | rollback | thaw) [ $# -eq 1 ] || usage ;;
  apply) [ $# -eq 2 ] || usage ;;
  *) usage ;;
esac
[ "$(id -u)" = 0 ] || die "run as root"
"$@"
