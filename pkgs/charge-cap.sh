#!/usr/bin/env bash
# Cap battery charge at 80%. The ASUS driver creates the attribute a little after boot and can
# reset it to 100 on reboot, so wait for it, then set it. Never fails the unit.
# Env: SYS_BAT (default /sys/class/power_supply/BAT0), WAIT_SECONDS (default 60)
set -u
f=${SYS_BAT:-/sys/class/power_supply/BAT0}/charge_control_end_threshold
for _ in $(seq "${WAIT_SECONDS:-60}"); do
  if [ -e "$f" ]; then
    echo 80 > "$f" && echo "charge limit set to 80%" && exit 0
  fi
  sleep 1
done
echo "no charge limit attribute at $f; limit not set"
exit 0
