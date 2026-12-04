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

log() { echo "matrix-move: $*" >&2; }
die() { log "$*"; exit 1; }
usage() { die "usage: matrix-move snapshot | apply BUILD_DIR | rollback"; }
as_postgres() { runuser -u postgres -- "$@"; }

# restore FILE: replace Synapse's database with the dump FILE. Returns non-zero on any error
# (callers use it in `||`, where set -e is off, so every step checks for itself).
restore() {
  local f=$1 size
  size=$(stat -c %s "$f") || return 1
  log "replacing database $DB"
  as_postgres dropdb --if-exists "$DB" || return 1
  as_postgres createdb -O "$DB" "$DB" || return 1
  log "restoring $(basename "$f") ($size bytes)"
  pv -f -s "$size" "$f" | as_postgres pg_restore --exit-on-error -d "$DB" || return 1
}

snapshot() {
  install -d -m 0700 "$DIR"
  log "stopping Synapse (it stays stopped until apply or rollback)"
  systemctl stop matrix-synapse
  local size
  size=$(as_postgres psql -tA -c "SELECT pg_database_size('$DB')")
  log "dumping database $DB (about $size bytes before compression)"
  as_postgres pg_dump -Fc "$DB" | pv -f -s "$size" > "$DIR/snapshot.dump.new"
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
  restore "$build/build.dump" || die "restore failed; run 'matrix-move rollback'"
  log "adding the build's media files (existing files are never replaced or deleted)"
  install -d "$MEDIA"
  rsync -a --ignore-existing --info=progress2 "$build/media_store/" "$MEDIA/" >&2 \
    || die "media copy failed; Synapse stays stopped. Re-run apply, or run 'matrix-move rollback'"
  chown -R matrix-synapse:matrix-synapse "$MEDIA"
  log "starting Synapse"
  systemctl start matrix-synapse
  log "moved"
}

rollback() {
  [ -s "$DIR/snapshot.dump" ] || die "no snapshot in $DIR"
  log "stopping Synapse"
  systemctl stop matrix-synapse
  restore "$DIR/snapshot.dump" || die "rollback restore failed; Synapse stays stopped"
  log "starting Synapse"
  systemctl start matrix-synapse
  log "rolled back to the snapshot (media added by apply stays, unreferenced)"
}

case ${1:-} in
  snapshot | rollback) [ $# -eq 1 ] || usage ;;
  apply) [ $# -eq 2 ] || usage ;;
  *) usage ;;
esac
[ "$(id -u)" = 0 ] || die "run as root"
"$@"
