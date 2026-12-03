#!/usr/bin/env bash
# Tests for scripts/preflight.sh with fake secrets. Run on the desktop: bash tests/preflight.sh
set -uo pipefail
REPO=$(cd "$(dirname "$0")/.." && pwd); cd "$REPO"
fails=0
check() { if eval "$2"; then echo "ok   $1"; else echo "FAIL $1"; fails=$((fails+1)); fi; }

PW="correct horse"; PW+=" battery"
HASH=$(printf '%s' "$PW" | scripts/nix.sh nix shell nixpkgs#mkpasswd -c mkpasswd -m yescrypt -s 2>/dev/null | tail -1)
LAPTOP_AGE=$(sed -nE 's/.*&indehome (age1[0-9a-z]+).*/\1/p' .sops.yaml)

full() { # every key filled, hash = $1
  for k in wifi_ssid wifi_psk wg_private_key wg_endpoint restic_password rclone_client_id rclone_client_secret rclone_token; do
    printf '%s: x%s\n' "$k" "$k"; done
  printf 'home_password_hash: %s\n' "$1"
}
export -f full
run() { # hash, password typed, encrypted-file text
  SECRETS_CMD="full '$1'" SECRETS_FILE_CMD="printf '%s' '$3'" PREFLIGHT_PASSWORD="$2" scripts/preflight.sh 2>&1; }

out=$(run "$HASH" "$PW" "recipient: $LAPTOP_AGE"); rc=$?
check good_secrets_pass '[ $rc -eq 0 ]'

out=$(run "$HASH" "wrong password" "recipient: $LAPTOP_AGE"); rc=$?
check wrong_password_fails '[ $rc -ne 0 ] && grep -q home_password_hash <<<"$out"'

out=$(run "" "$PW" "recipient: $LAPTOP_AGE"); rc=$?
check empty_value_fails '[ $rc -ne 0 ] && grep -q home_password_hash <<<"$out"'

out=$(run 'plaintext-not-a-hash' "$PW" "recipient: $LAPTOP_AGE"); rc=$?
check non_yescrypt_hash_fails '[ $rc -ne 0 ]'

out=$(run "$HASH" "$PW" "recipient: age1someoneelse"); rc=$?
check laptop_cannot_decrypt_fails '[ $rc -ne 0 ] && grep -qi laptop <<<"$out"'

check never_prints_the_password '! grep -qF "$PW" <<<"$out"'

echo "$fails failed"; [ $fails -eq 0 ]
