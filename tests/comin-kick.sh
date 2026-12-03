#!/usr/bin/env bash
# Tests for the NetworkManager hook that restarts comin when an uplink comes back.
# Run: bash tests/comin-kick.sh
set -uo pipefail
D=$(cd "$(dirname "$0")/.." && pwd)
fails=0
check() { if eval "$2"; then echo "ok   $1"; else echo "FAIL $1"; fails=$((fails+1)); fi; }

T=$(mktemp -d)
printf '#!/bin/sh\necho "$@" >> %s/calls\n' "$T" > "$T/systemctl"; chmod +x "$T/systemctl"
printf '#!/bin/sh\nexit 1\n' > "$T/pgrep-none"; chmod +x "$T/pgrep-none"
printf '#!/bin/sh\nexit 0\n' > "$T/pgrep-busy"; chmod +x "$T/pgrep-busy"
run() { rm -f "$T/calls"; SYSTEMCTL=$T/systemctl PGREP=$T/$1 bash "$D/pkgs/comin-kick.sh" "$2" "$3"; echo $? > "$T/rc"; }
calls() { cat "$T/calls" 2>/dev/null; }

run pgrep-none wlo1 up
check restarts_comin_when_wifi_comes_up '[ "$(calls)" = "try-restart --no-block comin.service" ] && [ "$(cat $T/rc)" = 0 ]'
run pgrep-none wlo1 down
check ignores_other_actions '[ -z "$(calls)" ] && [ "$(cat $T/rc)" = 0 ]'
run pgrep-none wg0 up
check ignores_the_tunnel '[ -z "$(calls)" ]'
run pgrep-none lo up
check ignores_loopback '[ -z "$(calls)" ]'
run pgrep-busy wlo1 up
check leaves_comin_alone_during_a_switch '[ -z "$(calls)" ] && [ "$(cat $T/rc)" = 0 ]'

echo "$fails failed"; [ $fails -eq 0 ]
