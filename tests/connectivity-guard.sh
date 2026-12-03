#!/usr/bin/env bash
# Unit tests for pkgs/connectivity-guard.sh. Run: bash tests/connectivity-guard.sh [path-to-guard]
set -uo pipefail
GUARD=${1:-$(dirname "$0")/../pkgs/connectivity-guard.sh}
fails=0

setup() {
  T=$(mktemp -d)
  mkdir -p "$T/state" "$T/store/A" "$T/store/B"
  export GUARD_STATE_DIR=$T/state GUARD_GRACE=300
  export GUARD_ROLLBACK_CMD="echo \"\$1\" >> $T/rolled-back"
  current B
}
current() { ln -sfn "$T/store/$1" "$T/current"; export GUARD_CURRENT=$T/current; }
good() { echo "$T/store/$1" > "$T/state/good"; }
run() { GUARD_NOW=$1 GUARD_HEALTH_CMD=$2 bash "$GUARD" >/dev/null 2>&1; }
check() { if eval "$2"; then echo "ok   $1"; else echo "FAIL $1"; fails=$((fails+1)); fi; }
rolled() { [ -e "$T/rolled-back" ]; }

setup; run 0 true
check healthy_records_good '[ "$(cat $T/state/good)" = "$T/store/B" ]'

setup; current A; good A; run 0 false; run 10000 false
check confirmed_generation_never_rolls_back '! rolled && [ ! -e $T/state/pending-since ]'

setup; good A; run 0 false; run 299 false
check new_generation_unhealthy_waits_grace '! rolled'

setup; good A; run 0 false; run 300 false
check new_generation_unhealthy_rolls_back 'rolled && [ "$(cat $T/rolled-back)" = "$T/store/A" ]'

setup; good A; run 0 false; run 60 true
check new_generation_recovers '! rolled && [ "$(cat $T/state/good)" = "$T/store/B" ] && [ ! -e $T/state/pending-since ]'

setup; run 0 false
check no_good_known_does_nothing '! rolled && [ -z "$(ls -A $T/state)" ]'

setup; good A; echo 1000 > "$T/state/pending-since"; run 5000 false
check boot_into_unconfirmed_generation_rolls_back 'rolled && [ "$(cat $T/rolled-back)" = "$T/store/A" ]'

echo "$fails failed"
[ "$fails" -eq 0 ]
