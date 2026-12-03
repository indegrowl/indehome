#!/usr/bin/env bash
# Leak check, run before every push: fails if any value from secrets.yml appears in a tracked
# file or in the built system's generated config (/etc files, systemd units). Prints secret
# NAMES only, never values. Values travel through a pipe, never to disk.
# Env: SECRETS_CMD (default: scripts/secrets.sh cat) prints the decrypted YAML.
set -euo pipefail
REPO=$(cd "$(dirname "$0")/.." && pwd); cd "$REPO"
SECRETS_CMD=${SECRETS_CMD:-"$REPO/scripts/secrets.sh cat"}

secrets=$(sh -c "$SECRETS_CMD") || { echo "check-public: could not read secrets" >&2; exit 1; }

# name<TAB>value lines; values shorter than 6 characters are too generic to search for.
pairs=$(printf '%s\n' "$secrets" | sed -nE 's/^([a-z_]+):[[:space:]]*(.*)$/\1\t\2/p' |
  while IFS=$'\t' read -r name value; do
    value=${value#\"}; value=${value%\"}; value=${value#\'}; value=${value%\'}
    [ ${#value} -ge 6 ] && printf '%s\t%s\n' "$name" "$value"
    # The VPS address on its own, without the port.
    [ "$name" = wg_endpoint ] && [ ${#value} -ge 6 ] && printf '%s\t%s\n' "$name" "${value%:*}"
    true
  done)

printf '%s\n' "$pairs" | scripts/nix.sh sh -c '
  set -eu
  git config --global --add safe.directory /repo
  top=$(nix build .#nixosConfigurations.indehome.config.system.build.toplevel --no-link --print-out-paths 2>/dev/null)
  bad=0
  while IFS="	" read -r name value; do
    [ -n "$name" ] || continue
    if git ls-files -z | xargs -0 grep -lF -- "$value" >/dev/null 2>&1; then
      echo "LEAK: $name appears in a tracked file"; bad=1
    fi
    if grep -RqF -- "$value" "$top/etc" 2>/dev/null; then
      echo "LEAK: $name appears in the built system config"; bad=1
    fi
  done
  [ $bad -eq 0 ] && echo "check-public: no secret values found in the repo or the built system"
  exit $bad
'
