#!/usr/bin/env bash
# Turn off both built-in screens: the main panel and the ScreenPad in the touchpad.
# The ScreenPad driver can load late, so wait for each. Never fails the unit.
# Env: SYS_BACKLIGHT (default /sys/class/backlight), WAIT_SECONDS (default 60)
set -u
base=${SYS_BACKLIGHT:-/sys/class/backlight}
for b in intel_backlight asus_screenpad; do
  d=$base/$b
  for _ in $(seq "${WAIT_SECONDS:-60}"); do [ -d "$d" ] && break; sleep 1; done
  if [ ! -d "$d" ]; then echo "$b not found; skipped"; continue; fi
  echo 0 > "$d/brightness" || true
  if [ -e "$d/bl_power" ]; then echo 4 > "$d/bl_power" || true; fi
  echo "$b off"
done
exit 0
