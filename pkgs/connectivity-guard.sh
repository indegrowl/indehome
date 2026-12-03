#!/usr/bin/env bash
# Connectivity guard: roll back a new system generation that can't reach the home network.
#
# Run every minute (and at boot). A generation that was ever healthy is "good" and is never
# rolled back, so short outages are harmless. A new generation that stays unhealthy for
# GUARD_GRACE seconds is switched back to the last good one, which also covers booting into
# an unconfirmed generation after a power cut.
#
# Env:
#   GUARD_STATE_DIR     state folder (default /var/lib/connectivity-guard)
#   GUARD_CURRENT       link to the running system (default /run/current-system)
#   GUARD_HEALTH_CMD    shell command, exit 0 = healthy (required)
#   GUARD_ROLLBACK_CMD  shell command, called with the good store path as $1 (required)
#   GUARD_GRACE         seconds a new generation may stay unhealthy (default 300)
#   GUARD_NOW           current time in epoch seconds (default: now)
set -euo pipefail

state=${GUARD_STATE_DIR:-/var/lib/connectivity-guard}
grace=${GUARD_GRACE:-300}
now=${GUARD_NOW:-$(date +%s)}
: "${GUARD_HEALTH_CMD:?}" "${GUARD_ROLLBACK_CMD:?}"

current=$(realpath "${GUARD_CURRENT:-/run/current-system}")
good=$(cat "$state/good" 2>/dev/null || true)
pending=$state/pending-since

if sh -c "$GUARD_HEALTH_CMD"; then
  mkdir -p "$state"
  echo "$current" > "$state/good"
  rm -f "$pending"
  exit 0
fi

[ -n "$good" ] || exit 0

if [ "$current" = "$good" ]; then
  rm -f "$pending"
  exit 0
fi

if [ ! -e "$pending" ]; then
  echo "$now" > "$pending"
  echo "new generation $current is unhealthy; rolling back to $good in ${grace}s unless it recovers"
  exit 0
fi

if [ $((now - $(cat "$pending"))) -ge "$grace" ]; then
  echo "rolling back to $good"
  rm -f "$pending"
  sh -c "$GUARD_ROLLBACK_CMD" connectivity-guard "$good"
fi
