#!/usr/bin/env bash
# Unit tests for pkgs/connectivity-guard.sh. Run: bash tests/connectivity-guard.sh [path-to-guard]
set -uo pipefail
GUARD=${1:-$(dirname "$0")/../pkgs/connectivity-guard.sh}
fails=0

setup() {
  T=$(mktemp -d)
  mkdir -p "$T/state" "$T/gcroots" "$T/store/A" "$T/store/B"
  export GUARD_STATE_DIR=$T/state GUARD_GCROOT_DIR=$T/gcroots GUARD_GRACE=300 GUARD_CONFIRM=3
  export GUARD_ROLLBACK_CMD="echo \"\$1\" >> $T/rolled-back"
  export GUARD_BOOT_ROLLBACK_CMD="echo \"\$1\" >> $T/boot-rolled-back"
  current B; booted A
}
current() { ln -sfn "$T/store/$1" "$T/current"; export GUARD_CURRENT=$T/current; }
booted() { ln -sfn "$T/store/$1" "$T/booted"; export GUARD_BOOTED=$T/booted; }
good() { echo "$T/store/$1" > "$T/state/good"; }
good_booted() { echo "$T/store/$1" > "$T/state/good-booted"; }
run() { GUARD_NOW=$1 GUARD_HEALTH_CMD=$2 bash "$GUARD" >/dev/null 2>&1; }
healthy3() { run "$1" true; run $(($1+60)) true; run $(($1+120)) true; }
check() { if eval "$2"; then echo "ok   $1"; else echo "FAIL $1"; fails=$((fails+1)); fi; }
rolled() { [ -e "$T/rolled-back" ]; }
boot_rolled() { [ -e "$T/boot-rolled-back" ]; }

setup; healthy3 0
check healthy_records_good '[ "$(cat $T/state/good)" = "$T/store/B" ]'

setup; good A; run 0 true
check one_healthy_probe_does_not_confirm '[ "$(cat $T/state/good)" = "$T/store/A" ]'

setup; good A; run 0 true; run 60 false; run 120 true; run 180 true
check unhealthy_probe_resets_the_count '[ "$(cat $T/state/good)" = "$T/store/A" ]'

setup; healthy3 0
check confirmed_generation_is_a_gc_root '[ "$(readlink $T/gcroots/good)" = "$T/store/B" ]'

setup; current A; good A; run 0 false; run 10000 false
check confirmed_generation_never_rolls_back '! rolled && ! boot_rolled && [ ! -e $T/state/pending-since ]'

setup; good A; run 0 false; run 299 false
check new_generation_unhealthy_waits_grace '! rolled'

setup; good A; run 0 false; run 300 false
check new_generation_unhealthy_rolls_back 'rolled && [ "$(cat $T/rolled-back)" = "$T/store/A" ]'

setup; good A; run 0 false; healthy3 60
check new_generation_recovers '! rolled && [ "$(cat $T/state/good)" = "$T/store/B" ] && [ ! -e $T/state/pending-since ]'

setup; run 0 false
check no_good_known_does_nothing '! rolled && ! boot_rolled && [ -z "$(ls -A $T/state)" ]'

setup; good A; echo 1000 > "$T/state/pending-since"; run 5000 false
check boot_into_unconfirmed_generation_rolls_back 'rolled && [ "$(cat $T/rolled-back)" = "$T/store/A" ]'

setup; booted B; healthy3 0
check booted_and_healthy_confirms_good_booted '[ "$(cat $T/state/good-booted)" = "$T/store/B" ] && [ "$(readlink $T/gcroots/good-booted)" = "$T/store/B" ]'

setup; booted A; healthy3 0
check switched_generation_is_not_good_booted '[ ! -e $T/state/good-booted ]'

# A change that only shows at boot (kernel, initrd, udev): confirmed while running, broken after reboot.
setup; good B; good_booted A; booted B; run 0 false; run 300 false
check boot_only_breakage_rolls_back_to_last_good_boot 'boot_rolled && [ "$(cat $T/boot-rolled-back)" = "$T/store/A" ] && ! rolled'

setup; good B; good_booted A; booted B; run 0 false; run 299 false
check boot_only_breakage_waits_grace '! boot_rolled'

setup; good B; good_booted B; booted B; run 0 false; run 10000 false
check confirmed_boot_never_rolls_back '! rolled && ! boot_rolled'

echo "$fails failed"
[ "$fails" -eq 0 ]
