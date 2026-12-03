#!/usr/bin/env bash
# Pre-flight before the first switch (plan Task 10): the first `nixos-rebuild test` rewrites the
# login password for good, so prove secrets.yml is complete and right first.
#   - every name in secrets.example.yml has a value (rclone_client_id/secret may be empty:
#     then rclone uses its own Google app)
#   - home_password_hash is a yescrypt hash of the password you type (the one in Bitwarden)
#   - secrets.yml is encrypted for the laptop's own key, so it can decrypt it at boot
# Prints names only, never values.
# Env: SECRETS_CMD (default scripts/secrets.sh cat), SECRETS_FILE_CMD (default: the encrypted file
#      from the laptop), PREFLIGHT_PASSWORD (default: asked for), TARGET (default home@192.168.1.5)
set -euo pipefail
REPO=$(cd "$(dirname "$0")/.." && pwd); cd "$REPO"
TARGET=${TARGET:-home@192.168.1.5}
SECRETS_CMD=${SECRETS_CMD:-"$REPO/scripts/secrets.sh cat"}
SECRETS_FILE_CMD=${SECRETS_FILE_CMD:-"ssh $TARGET cat /home/home/data/secrets.yml"}
bad=0
fail() { echo "FAIL: $*"; bad=1; }

secrets=$(sh -c "$SECRETS_CMD") || { echo "FAIL: could not decrypt secrets.yml"; exit 1; }
value() { printf '%s\n' "$secrets" | sed -nE "s/^$1:[[:space:]]*(.*)\$/\1/p" | sed -E "s/^[\"']//; s/[\"']\$//"; }

optional=" rclone_client_id rclone_client_secret "
for name in $(sed -nE 's/^([a-z_]+):.*/\1/p' secrets.example.yml); do
  [[ $optional == *" $name "* ]] && continue
  [ -n "$(value "$name")" ] || fail "$name is empty"
done

hash=$(value home_password_hash)
if [[ $hash != '$y$'* ]]; then
  fail "home_password_hash is not a yescrypt hash (make it with: mkpasswd -m yescrypt)"
else
  if [ -z "${PREFLIGHT_PASSWORD+x}" ]; then
    read -rsp "Login password for 'home' (from Bitwarden): " PREFLIGHT_PASSWORD; echo
  fi
  verdict=$(printf '%s\n%s\n' "$PREFLIGHT_PASSWORD" "$hash" | "$REPO/scripts/nix.sh" nix shell nixpkgs#perl -c \
    perl -e 'chomp(my $p = <STDIN>); chomp(my $h = <STDIN>); my $c = crypt($p, $h); print((defined $c && $c eq $h) ? "match" : "nomatch")' 2>/dev/null | tail -1)
  [ "$verdict" = match ] || fail "home_password_hash does not match the password you typed"
fi

laptop_age=$(sed -nE 's/.*&indehome (age1[0-9a-z]+).*/\1/p' .sops.yaml)
sh -c "$SECRETS_FILE_CMD" | grep -qF "$laptop_age" || fail "secrets.yml is not encrypted for the laptop's key, so the laptop can't decrypt it"

[ $bad -eq 0 ] && echo "preflight: secrets.yml is complete, the password hash matches, and the laptop can decrypt it"
exit $bad
