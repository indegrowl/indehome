#!/usr/bin/env bash
# Connectivity guard: roll back a system generation that can't reach the home network.
#
# Runs every minute (and after boot). Two kinds of "known good":
#   good         the last generation that was healthy for GUARD_CONFIRM runs in a row
#   good-booted  the last generation that was healthy that way *after booting into it*
# Both are kept as GC roots so they can't be garbage-collected.
#
# Unhealthy for GUARD_GRACE seconds:
#   - running a generation never confirmed (e.g. a fresh comin switch) -> switch back to good
#   - just booted into a generation never confirmed after a boot (kernel, initrd, udev changes
#     only show at boot)                                                -> boot back to good-booted
#   - otherwise (a confirmed generation, i.e. just an outage)           -> do nothing
#
# Env:
#   GUARD_HEALTH_CMD         shell command, exit 0 = healthy (required)
#   GUARD_ROLLBACK_CMD       shell command, gets the good store path as $1 (required)
#   GUARD_BOOT_ROLLBACK_CMD  shell command, gets the good-booted store path as $1 (required)
#   GUARD_STATE_DIR          default /var/lib/connectivity-guard
#   GUARD_GCROOT_DIR         default /nix/var/nix/gcroots/connectivity-guard
#   GUARD_CURRENT            default /run/current-system
#   GUARD_BOOTED             default /run/booted-system
#   GUARD_CONFIRM            healthy runs in a row to confirm (default 3)
#   GUARD_GRACE              seconds (default 300)
#   GUARD_NOW                epoch seconds (default now)
set -euo pipefail

state=${GUARD_STATE_DIR:-/var/lib/connectivity-guard}
gcroots=${GUARD_GCROOT_DIR:-/nix/var/nix/gcroots/connectivity-guard}
confirm=${GUARD_CONFIRM:-3}
grace=${GUARD_GRACE:-300}
now=${GUARD_NOW:-$(date +%s)}
: "${GUARD_HEALTH_CMD:?}" "${GUARD_ROLLBACK_CMD:?}" "${GUARD_BOOT_ROLLBACK_CMD:?}"

current=$(realpath "${GUARD_CURRENT:-/run/current-system}")
booted=$(realpath "${GUARD_BOOTED:-/run/booted-system}")
good=$(cat "$state/good" 2>/dev/null || true)
good_booted=$(cat "$state/good-booted" 2>/dev/null || true)
pending=$state/pending-since

remember() { # name path
  mkdir -p "$state" "$gcroots"
  echo "$2" > "$state/$1"
  ln -sfn "$2" "$gcroots/$1"
}

if sh -c "$GUARD_HEALTH_CMD"; then
  streak=$(( $(cat "$state/streak" 2>/dev/null || echo 0) + 1 ))
  mkdir -p "$state"
  if [ "$streak" -lt "$confirm" ]; then
    echo "$streak" > "$state/streak"
    exit 0
  fi
  rm -f "$state/streak" "$pending"
  remember good "$current"
  [ "$current" = "$booted" ] && remember good-booted "$current"
  exit 0
fi

rm -f "$state/streak"

action=""
if [ -n "$good" ] && [ "$current" != "$good" ]; then
  action=switch
elif [ -n "$good_booted" ] && [ "$current" = "$booted" ] && [ "$booted" != "$good_booted" ]; then
  action=boot
fi

if [ -z "$action" ]; then
  rm -f "$pending"
  exit 0
fi

if [ ! -e "$pending" ]; then
  echo "$now" > "$pending"
  echo "unconfirmed generation $current is unhealthy; rolling back in ${grace}s unless it recovers"
  exit 0
fi

[ $((now - $(cat "$pending"))) -ge "$grace" ] || exit 0
rm -f "$pending"
if [ "$action" = switch ]; then
  echo "rolling back to $good"
  sh -c "$GUARD_ROLLBACK_CMD" connectivity-guard "$good"
else
  echo "booted generation never came up healthy; rebooting into $good_booted"
  sh -c "$GUARD_BOOT_ROLLBACK_CMD" connectivity-guard "$good_booted"
fi
