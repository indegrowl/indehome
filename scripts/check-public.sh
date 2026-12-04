#!/usr/bin/env bash
# Leak check, run before every push (installed as the pre-push hook, see .githooks/): fails if any
# value from secrets.yml appears in a tracked file, anywhere in the commit history, or in the built
# system's generated /etc (config files and unit files; unit scripts are covered by the tracked-file
# check, since everything in them comes from this repo). Prints secret NAMES only, never values.
# Values travel through a pipe, never to disk.
# Env: SECRETS_CMD (default: scripts/secrets.sh cat) prints the decrypted YAML.
set -euo pipefail
REPO=$(cd "$(dirname "$0")/.." && pwd); cd "$REPO"
SECRETS_CMD=${SECRETS_CMD:-"$REPO/scripts/secrets.sh cat"}

secrets=$(sh -c "$SECRETS_CMD") || { echo "check-public: could not read secrets" >&2; exit 1; }

# name<TAB>value lines; values shorter than 6 characters are too generic to search for.
# A block value (`name: |` or `|-`, e.g. a PEM key) gives one line per body line of 20 or more
# characters, each searched on its own; PEM's -----BEGIN/END----- lines are generic, so skipped.
pairs=$(printf '%s\n' "$secrets" | awk '
    blk != "" && /^[[:space:]]+[^[:space:]]/ {
      l = $0; sub(/^[[:space:]]+/, "", l); sub(/[[:space:]]+$/, "", l)
      if (length(l) >= 20 && l !~ /^-----/) print blk "\t" l
      next
    }
    blk != "" && /^[[:space:]]*$/ { next }
    { blk = "" }
    match($0, /^[a-z_]+:/) {
      name = substr($0, 1, RLENGTH - 1); v = substr($0, RLENGTH + 1); sub(/^[[:space:]]*/, "", v)
      if (v ~ /^[|>][-+0-9]*[[:space:]]*$/) { blk = name; next }
      print name "\t" v
    }' |
  while IFS=$'\t' read -r name value; do
    # Kept secret but not searched for: the value is the owner's public handle, which the repo
    # already shows (domain, git author). Still in secrets.yml so the repo never says which
    # trackers the owner uses.
    case $name in rutracker_username) continue ;; esac
    value=${value#\"}; value=${value%\"}; value=${value#\'}; value=${value%\'}
    [ ${#value} -ge 6 ] && printf '%s\t%s\n' "$name" "$value"
    # The VPS address on its own, without the port.
    [ "$name" = wg_endpoint ] && [ ${#value} -ge 6 ] && printf '%s\t%s\n' "$name" "${value%:*}"
    true
  done)

printf '%s\n' "$pairs" | scripts/nix.sh sh -c '
  set -eu
  git config --global --add safe.directory /repo
  top=$(nix build .#nixosConfigurations.indehome.config.system.build.toplevel --no-link --print-out-paths 2>/tmp/build.log) \
    || { tail -20 /tmp/build.log; echo "check-public: the system does not build"; exit 1; }
  bad=0
  # Exceptions the owner approved: name<TAB>path. For a listed secret the history check is skipped
  # and that one file is ignored in the tracked-file check; everything else is still checked.
  # matrix_domain: the domain is already in the media spec and the history, and is left there.
  exceptions="matrix_domain	docs/superpowers/specs/2026-12-04-media-stack-design.md"
  excepted_path() { printf "%s\n" "$exceptions" | while IFS="	" read -r n p; do [ "$n" = "$1" ] && echo "$p"; done || true; }
  while IFS="	" read -r name value; do
    [ -n "$name" ] || continue
    skip=$(excepted_path "$name")
    if git grep -qF -- "$value" -- . ${skip:+":!$skip"}; then
      echo "LEAK: $name appears in a tracked file"; bad=1
    fi
    if [ -z "$skip" ] && git rev-list --all | xargs -r git grep -qF -- "$value" 2>/dev/null; then
      echo "LEAK: $name appears in the commit history"; bad=1
    fi
    if grep -RqF -- "$value" "$top/etc" 2>/dev/null; then
      echo "LEAK: $name appears in the built system config"; bad=1
    fi
  done
  [ $bad -eq 0 ] && echo "check-public: no secret values found in the repo or the built system"
  exit $bad
'
