#!/usr/bin/env bash
# Create the declared Matrix accounts in MAS, only the missing ones: an existing account is never
# touched, so a password changed in the app survives every redeploy.
# Usage: matrix-accounts.sh LOCALPART=PASSWORD_FILE...   MAS_CONFIGS: mas-cli's --config flags.
# Runs as MAS's own user (peer auth to its database), with psql and mas-cli on PATH.
set -euo pipefail
for pair in "$@"; do
  user=${pair%%=*}
  file=${pair#*=}
  # On stdin, not -c: psql only substitutes :'u' (quoted, so no injection) in input it reads.
  found=$(printf '%s\n' "SELECT 1 FROM users WHERE username = :'u'" |
    psql -X -v ON_ERROR_STOP=1 -d matrix-authentication-service -tA -v u="$user")
  # Silent for an existing account: the timer runs this every 15 minutes.
  [ "$found" = 1 ] && continue
  # A plain assignment, so an unreadable file stops the script (set -e) instead of an empty password.
  password=$(cat "$file")
  [ -n "$password" ] || { echo "matrix-accounts: empty password file for $user" >&2; exit 1; }
  # The password is on mas-cli's command line: any local process can read it in /proc/<pid>/cmdline
  # for the moment mas-cli runs, once per account creation. Accepted: the laptop has no other
  # human users, and the password is only the first one (changed in the app afterwards).
  # shellcheck disable=SC2086 # MAS_CONFIGS is a list of flags (store and /run paths, no spaces)
  mas-cli manage register-user $MAS_CONFIGS --yes --ignore-password-complexity \
    --password "$password" "$user"
  echo "created: $user"
done
