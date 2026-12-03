# NetworkManager dispatcher hook: when an uplink comes back, restart comin.
# Why: after a network outage comin keeps reusing a dead HTTPS connection to GitHub and every
# fetch times out until it restarts. Skipped while a switch is running, because a deploy that
# restarts NetworkManager would otherwise kill the deploy; the guard restarts comin after its
# own rollback switch for the same reason.
# Args (from NetworkManager): $1 = interface, $2 = action.
SYSTEMCTL=${SYSTEMCTL:-/run/current-system/sw/bin/systemctl}
PGREP=${PGREP:-/run/current-system/sw/bin/pgrep}
iface=${1:-}
action=${2:-}

[ "$action" = up ] || exit 0
case "$iface" in lo | wg*) exit 0 ;; esac
if "$PGREP" -f /bin/switch-to-configuration >/dev/null 2>&1; then exit 0; fi
"$SYSTEMCTL" try-restart --no-block comin.service
exit 0
