#!/usr/bin/env bash
# Tests for scripts/vps-matrix-setup.sh. Run: bash tests/vps-matrix-setup.sh scripts/vps-matrix-setup.sh
set -uo pipefail
SCRIPT=$(realpath "${1:?usage: vps-matrix-setup.sh <path to scripts/vps-matrix-setup.sh>}")
fails=0
check() { if eval "$2"; then echo "ok   $1"; else echo "FAIL $1"; fails=$((fails+1)); fi; }
W=$(mktemp -d); trap 'rm -rf "$W"' EXIT

CF=$(bash "$SCRIPT" caddyfile home.test)
check caddyfile_routes '
  grep -q "^matrix.home.test {" <<<"$CF" &&
  grep -q "^account.home.test {" <<<"$CF" &&
  grep -q "^home.test {" <<<"$CF" &&
  grep -qF "path_regexp ^/_matrix/client/[^/]+/(login|logout|refresh)" <<<"$CF" &&
  grep -q "10.77.0.2:8090" <<<"$CF" &&
  grep -q "handle /_matrix/\*" <<<"$CF" &&
  grep -q "handle /_synapse/client/\*" <<<"$CF" &&
  grep -q "10.77.0.2:8008" <<<"$CF" &&
  ! grep -q "_synapse/admin" <<<"$CF" &&
  grep -qF "{\"m.homeserver\":{\"base_url\":\"https://matrix.home.test\"}}" <<<"$CF" &&
  grep -q "Access-Control-Allow-Origin \*" <<<"$CF" &&
  grep -q "/.well-known/matrix/client" <<<"$CF" &&
  ! grep -q "matrix/server" <<<"$CF" &&
  ! grep -q "local_certs" <<<"$CF"'
# The login route must come before the general /_matrix/* route.
check login_route_comes_first '
  a=$(grep -n "handle @auth" <<<"$CF" | head -1 | cut -d: -f1)
  b=$(grep -n "handle /_matrix/\*" <<<"$CF" | head -1 | cut -d: -f1)
  [ -n "$a" ] && [ -n "$b" ] && [ "$a" -lt "$b" ]'

if command -v caddy >/dev/null; then
  check caddyfile_parses 'caddy adapt --config <(printf "{\n local_certs\n}\n%s\n" "$CF") --adapter caddyfile >/dev/null 2>&1'
else
  echo "skip caddyfile_parses (caddy not installed; runs in the flake check)"
fi

# Fake ss: prints $LISTENERS (one line per entry) in `ss -lntupH` format.
cat > "$W/ss" <<'FAKE'
#!/usr/bin/env bash
[ -n "${SS_FAIL:-}" ] && exit 1
printf '%s\n' "tcp LISTEN 0 128 0.0.0.0:22 0.0.0.0:* users:((\"sshd\",pid=1,fd=3))"
printf '%s\n' "tcp LISTEN 0 4096 127.0.0.1:8123 0.0.0.0:*"
printf '%s\n' "udp UNCONN 0 0 0.0.0.0:51820 0.0.0.0:*"
printf '%s\n' "tcp LISTEN 0 4096 *:80 *:* users:((\"caddy\",pid=9,fd=3))"
printf '%s\n' "udp UNCONN 0 0 *:443 *:* users:((\"caddy\",pid=9,fd=4))"
printf '%s\n' "tcp LISTEN 0 4096 100.64.0.1:41642 0.0.0.0:* users:((\"tailscaled\",pid=5,fd=3))"
[ -n "${SS_EXTRA:-}" ] && printf '%s\n' "$SS_EXTRA"
exit 0
FAKE
chmod +x "$W/ss"
cat > "$W/docker" <<'FAKE'
#!/usr/bin/env bash
echo "${DOCKER_STATE:-inactive}"
FAKE
chmod +x "$W/docker"
export SS="$W/ss" DOCKER_CHECK="$W/docker"
mkdir "$W/root"; export ROOT="$W/root"
NGINX='tcp LISTEN 0 511 0.0.0.0:443 0.0.0.0:* users:(("nginx",pid=812,fd=6))'
BOT='tcp LISTEN 0 128 0.0.0.0:8443 0.0.0.0:* users:(("bot",pid=77,fd=6))'

check survey_passes_clean_host 'bash "$SCRIPT" survey home.test >/dev/null 2>&1'
out=$(SS_EXTRA=$NGINX bash "$SCRIPT" apply home.test 2>&1); rc=$?
check refuses_when_port_taken '[ $rc -ne 0 ] && grep -q nginx <<<"$out" && [ -z "$(find $W/root -mindepth 1)" ]'
out=$(SS_EXTRA=$BOT bash "$SCRIPT" apply home.test 2>&1); rc=$?
check refuses_stray_listener '[ $rc -ne 0 ] && grep -q 8443 <<<"$out" && [ -z "$(find $W/root -mindepth 1)" ]'
check extra_tcp_passes_survey 'SS_EXTRA=$BOT EXTRA_TCP=8443 bash "$SCRIPT" survey home.test >/dev/null 2>&1'
out=$(DOCKER_STATE=active bash "$SCRIPT" apply home.test 2>&1); rc=$?
check refuses_docker '[ $rc -ne 0 ] && grep -qi docker <<<"$out" && [ -z "$(find $W/root -mindepth 1)" ]'
check allow_docker_passes_survey 'DOCKER_STATE=active ALLOW_DOCKER=1 bash "$SCRIPT" survey home.test >/dev/null 2>&1'
# No sshd on 22: stop.
cat > "$W/ss-nossh" <<'FAKE'
#!/usr/bin/env bash
echo 'tcp LISTEN 0 4096 *:80 *:* users:(("caddy",pid=9,fd=3))'
FAKE
chmod +x "$W/ss-nossh"
out=$(SS="$W/ss-nossh" bash "$SCRIPT" survey home.test 2>&1); rc=$?
check refuses_without_ssh_on_22 '[ $rc -ne 0 ] && grep -q "TCP 22" <<<"$out"'
check survey_fails_closed_when_ss_fails '! SS_FAIL=1 bash "$SCRIPT" survey home.test >/dev/null 2>&1'

R=$(bash "$SCRIPT" nftrules home.test)
check nft_rules_shape '
  grep -q "tcp dport { 22, 80, 443 }" <<<"$R" &&
  grep -q "udp dport { 51820, 41641, 443 }" <<<"$R" &&
  grep -q "fe80::/10 udp dport 546" <<<"$R" &&
  [ "$(grep -c "hook " <<<"$R")" = 1 ] && grep -q "hook input" <<<"$R" &&
  [ "$(grep -c "^table " <<<"$R")" = 2 ] && ! grep -q "^table \(ip\|ip6\|bridge\|arp\) " <<<"$R" &&
  ! grep -q "^table inet \(filter\|tailscale\)" <<<"$R" &&
  ! grep -q "flush ruleset" <<<"$R" &&
  ! grep -q "docker0" <<<"$R"'
R2=$(ALLOW_DOCKER=1 EXTRA_TCP="8443 9000" EXTRA_UDP=5000 bash "$SCRIPT" nftrules home.test)
check nft_rules_extras '
  grep -qF "iifname { \"docker0\", \"br-*\" } accept" <<<"$R2" &&
  grep -q "tcp dport { 22, 80, 443, 8443, 9000 }" <<<"$R2" &&
  grep -q "udp dport { 51820, 41641, 443, 5000 }" <<<"$R2"'

check never_flushes_ruleset '! grep -q "flush ruleset" "$SCRIPT"'
check rejects_bad_domain '! bash "$SCRIPT" caddyfile "a b" >/dev/null 2>&1 && ! bash "$SCRIPT" caddyfile "" >/dev/null 2>&1'

echo "$fails failed"; [ $fails -eq 0 ]
