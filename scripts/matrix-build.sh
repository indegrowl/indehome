#!/usr/bin/env bash
# The Matrix import's build VM on the desktop (nixosConfigurations.matrix-build), run as the desktop
# user inside the Podman Nix container (as scripts/nix.sh does), with KVM.
#   prepare        create the work folder (0700): appservice tokens, registration.yaml and
#                  synapse-runtime.yaml for MATRIX_SERVER_NAME (from the environment, never the
#                  repo), and the VM's SSH key pair. Rerun keeps the tokens and the key; it refuses
#                  once an import has started there (state.sqlite), and for another server name.
#   start          build the VM and start it headless in the background (QEMU's output in
#                  WORK/vm.log), wait for SSH on 127.0.0.1:2222 and for the first boot's restore
#                  of WORK/snapshot.dump (with its progress). Needs WORK/signing.key and
#                  WORK/snapshot.dump and WORK/snapshot.id (the laptop's, from matrix-move
#                  snapshot; the ID must match the dump); with
#                  MATRIX_BUILD_ALLOW_EMPTY=1 and no snapshot, Synapse starts on an empty database
#                  (testing the VM only). It resumes an import (WORK/state.sqlite) only after a
#                  clean shutdown (WORK/clean-shutdown, which the VM writes once Postgres has
#                  stopped and removes at boot): the build's Postgres never flushes, so a killed VM
#                  loses writes that state.sqlite still records, and a resume would skip them.
#   ssh [CMD...]   run CMD (or a shell) in the VM as root, e.g. `ssh matrix-import measure`.
#   dump           stop Synapse; write WORK/build.dump and copy the media store to
#                  WORK/media_store/ (progress and time remaining on stderr), and
#                  WORK/build.snapshot-id (the ID of the snapshot this disk restored). The owner
#                  copies build.dump, build.snapshot-id and media_store/ to the laptop: matrix-move
#                  apply BUILD_DIR checks build.snapshot-id against the laptop's snapshot.
#   stop           shut the VM down cleanly (killed after 2 minutes: an unclean stop).
# The work folder is shared read-write at /work and the two chat sources read-only at
# /src/telegram and /src/whatsapp; the Postgres database and Synapse's media live on the VM's disk
# (WORK/matrix-build.qcow2), never in the repo or the Nix store. Nothing here reads the sources.
# Env: MATRIX_BUILD_WORK (default ~/private/matrix-build), MATRIX_BUILD_TELEGRAM
# (~/ChatExport_2026-12-04), MATRIX_BUILD_WHATSAPP (~/private/whatsapp), MATRIX_SERVER_NAME.
set -euo pipefail
umask 077
REPO=$(cd "$(dirname "$0")/.." && pwd)
WORK=${MATRIX_BUILD_WORK:-$HOME/private/matrix-build}
TELEGRAM=${MATRIX_BUILD_TELEGRAM:-$HOME/ChatExport_2026-12-04}
WHATSAPP=${MATRIX_BUILD_WHATSAPP:-$HOME/private/whatsapp}
NAME=indehome-matrix-build
PORT=2222
IMAGE=docker.io/nixos/nix:latest

log() { echo "matrix-build: $*" >&2; }
die() { log "$*"; exit 1; }
usage() { die "usage: matrix-build.sh prepare | start | ssh [CMD...] | dump | stop"; }

running() { podman container exists "$NAME"; }

vm_ssh() {
  local tty=()
  [[ -t 0 && -t 1 ]] && tty=(-t)
  ssh "${tty[@]}" -i "$WORK/ssh_key" -p "$PORT" -o IdentitiesOnly=yes -o BatchMode=yes -o ConnectTimeout=5 \
    -o StrictHostKeyChecking=accept-new -o UserKnownHostsFile="$WORK/known_hosts" -o LogLevel=ERROR \
    root@127.0.0.1 "$@"
}

# write FILE: stdin to FILE (0600), replaced in one step.
write() { cat > "$1.new"; chmod 0600 "$1.new"; mv "$1.new" "$1"; }

prepare() {
  local name=${MATRIX_SERVER_NAME:-} t
  [ -n "$name" ] || die "set MATRIX_SERVER_NAME (matrix_domain in secrets.yml)"
  [[ $name =~ ^[A-Za-z0-9.-]+(:[0-9]+)?$ ]] || die "MATRIX_SERVER_NAME is not a host name"
  [ ! -e "$WORK/state.sqlite" ] || die "$WORK/state.sqlite exists: an import started here; use a fresh work folder"
  if [ -e "$WORK/synapse-runtime.yaml" ] && ! grep -qxF "server_name: \"$name\"" "$WORK/synapse-runtime.yaml"; then
    die "$WORK is prepared for $(sed -n 's/^server_name: "\(.*\)"$/\1/p' "$WORK/synapse-runtime.yaml"), not $name; use a fresh work folder"
  fi
  install -d -m 0700 "$WORK"
  chmod 0700 "$WORK"
  for t in as_token hs_token; do
    [ -s "$WORK/$t" ] || openssl rand -hex 32 | write "$WORK/$t"
  done
  write "$WORK/registration.yaml" <<EOF
id: matrix-import
url: null
as_token: "$(cat "$WORK/as_token")"
hs_token: "$(cat "$WORK/hs_token")"
sender_localpart: matrix-import
rate_limited: false
namespaces:
  users:
    - exclusive: false
      regex: "^@(indegrowl|lunastixx):.*$"
EOF
  write "$WORK/synapse-runtime.yaml" <<EOF
server_name: "$name"
public_baseurl: "https://$name/"
EOF
  if [ ! -s "$WORK/ssh_key" ]; then
    rm -f "$WORK/ssh_key.pub"
    ssh-keygen -q -t ed25519 -N '' -C matrix-build -f "$WORK/ssh_key"
  elif [ ! -s "$WORK/ssh_key.pub" ]; then
    ssh-keygen -y -f "$WORK/ssh_key" | write "$WORK/ssh_key.pub"
  fi
  chmod 0600 "$WORK/ssh_key" "$WORK/ssh_key.pub"
  log "work folder ready: $WORK"
}

start() {
  local f vm i kvm=()
  for f in ssh_key ssh_key.pub registration.yaml synapse-runtime.yaml as_token; do
    [ -s "$WORK/$f" ] || die "$WORK/$f is missing: run prepare first"
  done
  ! running || die "the VM is already running (stop it first)"
  # The import's progress points into the database on the disk image: without the image, a new
  # one would restore the snapshot under it (and the events it records would be gone).
  if [ -e "$WORK/state.sqlite" ] && [ ! -e "$WORK/matrix-build.qcow2" ]; then
    die "$WORK has an import's state.sqlite but no disk image (matrix-build.qcow2): start a fresh work folder"
  fi
  # After an unclean stop the disk lost the database's recent writes, which state.sqlite records.
  if [ -e "$WORK/state.sqlite" ] && [ ! -e "$WORK/clean-shutdown" ]; then
    die "the VM did not shut down cleanly since the import started ($WORK/clean-shutdown is missing), so its database may have lost events the import recorded: unclean stop: start a fresh work folder"
  fi
  [ -s "$WORK/signing.key" ] || die "$WORK/signing.key is missing (the laptop's, from matrix-move snapshot)"
  if [ -s "$WORK/snapshot.dump" ]; then
    # The snapshot's ID ties the build to it: the VM restores only a dump matching it, and its
    # dump writes it as build.snapshot-id, which matrix-move apply checks against the laptop's.
    [ -s "$WORK/snapshot.id" ] || die "$WORK/snapshot.id is missing (the laptop's, next to snapshot.dump)"
    if [ ! -e "$WORK/matrix-build.qcow2" ] \
        && [ "$(sha256sum < "$WORK/snapshot.dump" | cut -d' ' -f1)" != "$(cat "$WORK/snapshot.id")" ]; then
      die "$WORK/snapshot.id is not the ID of $WORK/snapshot.dump: copy both from the same matrix-move snapshot"
    fi
    rm -f "$WORK/allow-empty"
  elif [ "${MATRIX_BUILD_ALLOW_EMPTY:-0}" = 1 ]; then
    log "no snapshot.dump: Synapse starts on an empty database (testing the VM only)"
    : > "$WORK/allow-empty"
  else
    die "$WORK/snapshot.dump is missing (the laptop's, from matrix-move snapshot)"
  fi
  [ -d "$TELEGRAM" ] || die "the Telegram export folder is missing: $TELEGRAM"
  [ -d "$WHATSAPP" ] || die "the WhatsApp folder is missing: $WHATSAPP"
  if [ -e /dev/kvm ]; then kvm=(--device /dev/kvm); else log "no /dev/kvm: the VM will be very slow"; fi

  log "building the VM"
  vm=$(podman run --rm -i --network host --security-opt label=disable \
    -v indehome-nix:/nix -v "$REPO":/repo -w /repo \
    "$IMAGE" nix --extra-experimental-features 'nix-command flakes' --option warn-dirty false \
    build --no-link --print-out-paths .#nixosConfigurations.matrix-build.config.system.build.vm \
    | tail -n 1)
  [[ $vm == /nix/store/* ]] || die "the VM build gave no store path"

  # A new disk image gets new SSH host keys.
  [ -e "$WORK/matrix-build.qcow2" ] || rm -f "$WORK/known_hosts"
  log "starting the VM (its console goes to $WORK/vm.log)"
  # virtiofsd (the shares) needs these two in its capability set, within Podman's user namespace.
  podman run -d --rm --name "$NAME" "${kvm[@]}" --network host --security-opt label=disable \
    --cap-add DAC_READ_SEARCH --cap-add MKNOD \
    -v indehome-nix:/nix -v "$WORK":/work \
    -v "$TELEGRAM":/src/telegram:ro -v "$WHATSAPP":/src/whatsapp:ro \
    -e NIX_DISK_IMAGE=/work/matrix-build.qcow2 \
    "$IMAGE" sh -c 'umask 077; exec "$1"/bin/run-matrix-build-vm > /work/vm.log 2>&1' sh "$vm" > /dev/null

  log "waiting for SSH on 127.0.0.1:$PORT"
  for ((i = 0; ; i++)); do
    running || die "the VM stopped; see $WORK/vm.log"
    vm_ssh true 2> /dev/null && break
    [ "$i" -lt 150 ] || die "no SSH after 5 minutes; see $WORK/vm.log ('matrix-build.sh stop' to give up)"
    sleep 2
  done
  # The first boot's restore and media copy, with their progress; then Synapse's state.
  vm_ssh matrix-build-wait
}

dump() {
  running || die "the VM is not running"
  vm_ssh matrix-build-dump
}

stop() {
  local i
  running || { log "the VM is not running"; return 0; }
  log "shutting the VM down"
  vm_ssh systemctl poweroff 2> /dev/null || true
  for ((i = 0; i < 120; i++)); do
    running || { log "stopped"; return 0; }
    sleep 1
  done
  log "no clean shutdown after 2 minutes; stopping the container"
  log "unclean stop: the VM's database may have lost recent writes; an import can't resume from this work folder: start a fresh work folder"
  podman stop -t 30 "$NAME" > /dev/null
}

case ${1:-} in
  prepare | start | dump | stop) [ $# -eq 1 ] || usage; "$1" ;;
  ssh) shift; running || die "the VM is not running"; vm_ssh "$@" ;;
  *) usage ;;
esac
