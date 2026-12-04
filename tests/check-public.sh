#!/usr/bin/env bash
# Tests for scripts/check-public.sh, using fake secrets. Run on the desktop: bash tests/check-public.sh
set -uo pipefail
REPO=$(cd "$(dirname "$0")/.." && pwd); cd "$REPO"
fails=0
check() { if eval "$2"; then echo "ok   $1"; else echo "FAIL $1"; fails=$((fails+1)); fi; }
# Fake values are assembled at runtime so this file itself never contains them once tracked.
SSID="FakeNet_"; SSID+="Test99"; IP="203.0.113."; IP+="77"; D="chat-stand-in"; D+=".test"
BASE="printf 'wifi_ssid: $SSID\nwg_endpoint: $IP:51820\nwifi_psk: \"\"\nmatrix_domain: $D\n'"
export SECRETS_CMD=$BASE

out=$(scripts/check-public.sh 2>&1); rc=$?
check clean_repo_passes '[ $rc -eq 0 ]'

scratch=leak-test-scratch.txt
echo "router is $SSID" > $scratch && git add -N $scratch
out=$(scripts/check-public.sh 2>&1); rc=$?
check leaked_value_fails '[ $rc -ne 0 ]'
check failure_names_the_secret 'grep -q wifi_ssid <<<"$out"'
check failure_never_prints_the_value '! grep -q "$SSID" <<<"$out"'
git rm -q --cached $scratch; rm -f $scratch

echo "vps at $IP" > $scratch && git add -N $scratch
out=$(scripts/check-public.sh 2>&1); rc=$?
check vps_ip_without_port_fails '[ $rc -ne 0 ] && grep -q wg_endpoint <<<"$out"'
git rm -q --cached $scratch; rm -f $scratch

# rutracker_username is the owner's public handle: never searched for.
export SECRETS_CMD="printf 'wifi_ssid: $SSID\nrutracker_username: $SSID\n'"
echo "router is $SSID" > $scratch && git add -N $scratch
out=$(scripts/check-public.sh 2>&1)
check rutracker_username_not_searched '! grep -q rutracker_username <<<"$out" && grep -q wifi_ssid <<<"$out"'
git rm -q --cached $scratch; rm -f $scratch
export SECRETS_CMD=$BASE

# A multi-line (block) value: each long body line is searched; the PEM armour lines are not.
K="MIIEvQIBADANBgkqhkiG9w0BAQEF"; K+="AASCBKcwggSjAgEAAoIBAQDfake0"
export SECRETS_CMD="printf 'mas_signing_key: |\n  -----BEGIN PRIVATE KEY-----\n  $K\n  -----END PRIVATE KEY-----\nwifi_ssid: $SSID\n'"
out=$(scripts/check-public.sh 2>&1); rc=$?
check block_value_clean_passes '[ $rc -eq 0 ]'
printf 'key %s\nrouter is %s\n' "$K" "$SSID" > $scratch && git add -N $scratch
out=$(scripts/check-public.sh 2>&1); rc=$?
check block_value_line_fails '[ $rc -ne 0 ] && grep -q mas_signing_key <<<"$out" && grep -q wifi_ssid <<<"$out" &&
  ! grep -q "$K" <<<"$out" && ! grep -q "$SSID" <<<"$out"'
printf -- '-----BEGIN PRIVATE KEY-----\n' > $scratch
out=$(scripts/check-public.sh 2>&1); rc=$?
check pem_armour_not_searched '[ $rc -eq 0 ]'
git rm -q --cached $scratch; rm -f $scratch
export SECRETS_CMD=$BASE

# A value committed once and removed later is still in the history that gets pushed.
T=$(mktemp -d); git clone -q "$REPO" "$T/clone"; cp scripts/*.sh "$T/clone/scripts/"
( cd "$T/clone" && echo "router is $SSID" > old.txt && git add old.txt && git commit -qm leak \
  && git rm -q old.txt && git commit -qm unleak )
out=$("$T/clone/scripts/check-public.sh" 2>&1); rc=$?
check value_in_history_fails '[ $rc -ne 0 ] && grep -q wifi_ssid <<<"$out"'
rm -rf "$T"

# matrix_domain: checked everywhere except the history and the one media-spec file (exception list).
echo "chat server at $D" > $scratch && git add -N $scratch
out=$(scripts/check-public.sh 2>&1); rc=$?
check domain_in_new_file_fails '[ $rc -ne 0 ] && grep -q matrix_domain <<<"$out" && ! grep -q "$D" <<<"$out"'
git rm -q --cached $scratch; rm -f $scratch

SPEC=docs/superpowers/specs/2026-12-04-media-stack-design.md
T=$(mktemp -d); git clone -q "$REPO" "$T/clone"; cp scripts/*.sh "$T/clone/scripts/"
( cd "$T/clone" && echo "domain is $D" >> $SPEC && git commit -qam "domain in media spec" )
out=$("$T/clone/scripts/check-public.sh" 2>&1); rc=$?
check domain_in_media_spec_allowed '[ $rc -eq 0 ]'
rm -rf "$T"

T=$(mktemp -d); git clone -q "$REPO" "$T/clone"; cp scripts/*.sh "$T/clone/scripts/"
( cd "$T/clone" && echo "domain is $D" > old.txt && git add old.txt && git commit -qm leak \
  && git rm -q old.txt && git commit -qm unleak )
out=$("$T/clone/scripts/check-public.sh" 2>&1); rc=$?
check domain_in_history_allowed '[ $rc -eq 0 ]'
rm -rf "$T"

echo "$fails failed"; [ $fails -eq 0 ]
