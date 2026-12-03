#!/usr/bin/env bash
# Tests for the boot-time sysfs scripts, against a fake /sys. Run: bash tests/laptop-scripts.sh
set -uo pipefail
D=$(cd "$(dirname "$0")/.." && pwd)
fails=0
check() { if eval "$2"; then echo "ok   $1"; else echo "FAIL $1"; fails=$((fails+1)); fi; }

T=$(mktemp -d); mkdir -p "$T/BAT0"
( sleep 2; echo 100 > "$T/BAT0/charge_control_end_threshold" ) &
SYS_BAT=$T/BAT0 WAIT_SECONDS=10 bash "$D/pkgs/charge-cap.sh" >/dev/null 2>&1; rc=$?
check charge_cap_waits_for_late_attribute '[ $rc -eq 0 ] && [ "$(cat $T/BAT0/charge_control_end_threshold)" = 80 ]'

T=$(mktemp -d); mkdir -p "$T/BAT0"
SYS_BAT=$T/BAT0 WAIT_SECONDS=1 bash "$D/pkgs/charge-cap.sh" >/dev/null 2>&1; rc=$?
check charge_cap_missing_attribute_does_not_fail_the_unit '[ $rc -eq 0 ]'

T=$(mktemp -d); mkdir -p "$T/intel_backlight"; echo 500 > "$T/intel_backlight/brightness"; echo 0 > "$T/intel_backlight/bl_power"
( sleep 2; mkdir -p "$T/asus_screenpad"; echo 200 > "$T/asus_screenpad/brightness" ) &
SYS_BACKLIGHT=$T WAIT_SECONDS=10 bash "$D/pkgs/backlights-off.sh" >/dev/null 2>&1; rc=$?
check backlights_off_both_screens_even_if_late '[ $rc -eq 0 ] && [ "$(cat $T/intel_backlight/brightness)" = 0 ] && [ "$(cat $T/intel_backlight/bl_power)" = 4 ] && [ "$(cat $T/asus_screenpad/brightness)" = 0 ]'

wait
echo "$fails failed"; [ $fails -eq 0 ]
