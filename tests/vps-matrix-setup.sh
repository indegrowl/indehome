#!/usr/bin/env bash
# Tests for scripts/vps-matrix-setup.sh. Run: bash tests/vps-matrix-setup.sh scripts/vps-matrix-setup.sh
set -uo pipefail
SCRIPT=$(realpath "${1:?usage: vps-matrix-setup.sh <path to scripts/vps-matrix-setup.sh>}")
fails=0
check() { if eval "$2"; then echo "ok   $1"; else echo "FAIL $1"; fails=$((fails+1)); fi; }
W=$(mktemp -d); trap 'rm -rf "$W"' EXIT

CF=$(bash "$SCRIPT" caddyfile matrix.home.test)
# Two site blocks: the server name itself (Synapse, the MAS login paths and the client
# well-known) and account.<name> (MAS). Nothing for the bare domain.
check caddyfile_routes '
  [ "$(grep -c "^[^#[:space:]].* {\$" <<<"$CF")" -eq 2 ] &&
  grep -q "^matrix.home.test {" <<<"$CF" &&
  grep -q "^account.matrix.home.test {" <<<"$CF" &&
  ! grep -q "^home.test {" <<<"$CF" &&
  grep -qF "path_regexp ^/_matrix/client/[^/]+/(login|logout|refresh)" <<<"$CF" &&
  grep -q "10.77.0.2:8090" <<<"$CF" &&
  grep -q "handle /_matrix/\*" <<<"$CF" &&
  grep -q "handle /_synapse/client/\*" <<<"$CF" &&
  grep -q "10.77.0.2:8008" <<<"$CF" &&
  ! grep -q "_synapse/admin" <<<"$CF" &&
  grep -qF "{\"m.homeserver\":{\"base_url\":\"https://matrix.home.test\"}}" <<<"$CF" &&
  grep -q "Access-Control-Allow-Origin \*" <<<"$CF" &&
  ! grep -q "matrix/server" <<<"$CF" &&
  ! grep -q "local_certs" <<<"$CF"'
# The client well-known is served in the server name's own block, not in account's.
check well_known_on_server_name '
  sed -n "/^matrix.home.test {/,/^}/p" <<<"$CF" | grep -q "handle /.well-known/matrix/client"'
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

check survey_passes_clean_host 'bash "$SCRIPT" survey matrix.home.test >/dev/null 2>&1'
out=$(SS_EXTRA=$NGINX bash "$SCRIPT" apply matrix.home.test 2>&1); rc=$?
check refuses_when_port_taken '[ $rc -ne 0 ] && grep -q nginx <<<"$out" && [ -z "$(find $W/root -mindepth 1)" ]'
out=$(SS_EXTRA=$BOT bash "$SCRIPT" apply matrix.home.test 2>&1); rc=$?
check refuses_stray_listener '[ $rc -ne 0 ] && grep -q 8443 <<<"$out" && [ -z "$(find $W/root -mindepth 1)" ]'
check extra_tcp_passes_survey 'SS_EXTRA=$BOT EXTRA_TCP=8443 bash "$SCRIPT" survey matrix.home.test >/dev/null 2>&1'
out=$(DOCKER_STATE=active bash "$SCRIPT" apply matrix.home.test 2>&1); rc=$?
check refuses_docker '[ $rc -ne 0 ] && grep -qi docker <<<"$out" && [ -z "$(find $W/root -mindepth 1)" ]'
check allow_docker_passes_survey 'DOCKER_STATE=active ALLOW_DOCKER=1 bash "$SCRIPT" survey matrix.home.test >/dev/null 2>&1'
# No sshd on 22: stop.
cat > "$W/ss-nossh" <<'FAKE'
#!/usr/bin/env bash
echo 'tcp LISTEN 0 4096 *:80 *:* users:(("caddy",pid=9,fd=3))'
FAKE
chmod +x "$W/ss-nossh"
out=$(SS="$W/ss-nossh" bash "$SCRIPT" survey matrix.home.test 2>&1); rc=$?
check refuses_without_ssh_on_22 '[ $rc -ne 0 ] && grep -q "TCP 22" <<<"$out"'
check survey_fails_closed_when_ss_fails '! SS_FAIL=1 bash "$SCRIPT" survey matrix.home.test >/dev/null 2>&1'

# BLOCK_*: listeners the owner wants closed are acknowledged, not opened.
PASST='tcp LISTEN 0 4096 0.0.0.0:25565 0.0.0.0:* users:(("passt.avx2",pid=5,fd=8))'
MDNS='udp UNCONN 0 0 0.0.0.0:5353 0.0.0.0:* users:(("systemd-resolve",pid=6,fd=12))
udp UNCONN 0 0 0.0.0.0:5355 0.0.0.0:* users:(("systemd-resolve",pid=6,fd=11))'
out=$(SS_EXTRA=$PASST BLOCK_TCP=25565 bash "$SCRIPT" survey matrix.home.test 2>&1); rc=$?
check block_tcp_passes_survey '! SS_EXTRA=$PASST bash "$SCRIPT" survey matrix.home.test >/dev/null 2>&1 &&
  [ $rc -eq 0 ] && grep -q "will block: tcp 25565 passt.avx2" <<<"$out"'
out=$(SS_EXTRA=$MDNS BLOCK_UDP="5353 5355" bash "$SCRIPT" survey matrix.home.test 2>&1); rc=$?
check block_udp_passes_survey '! SS_EXTRA=$MDNS bash "$SCRIPT" survey matrix.home.test >/dev/null 2>&1 &&
  [ $rc -eq 0 ] && grep -q "will block: udp 5353" <<<"$out" && grep -q "will block: udp 5355" <<<"$out"'
check blocked_port_not_accepted '
  base=$(bash "$SCRIPT" nftrules matrix.home.test) && [ -n "$base" ] &&
  [ "$(BLOCK_TCP=25565 bash "$SCRIPT" nftrules matrix.home.test)" = "$base" ] && ! grep -q 25565 <<<"$base"'
check block_and_extra_conflict '
  ! EXTRA_TCP=25565 BLOCK_TCP=25565 bash "$SCRIPT" nftrules matrix.home.test >/dev/null 2>&1 &&
  EXTRA_TCP=5353 BLOCK_UDP=5353 bash "$SCRIPT" nftrules matrix.home.test >/dev/null 2>&1'
check block_always_open_is_error '
  ! BLOCK_TCP=22 bash "$SCRIPT" nftrules matrix.home.test >/dev/null 2>&1 &&
  ! BLOCK_UDP=51820 bash "$SCRIPT" nftrules matrix.home.test >/dev/null 2>&1 &&
  ! BLOCK_UDP=443 bash "$SCRIPT" nftrules matrix.home.test >/dev/null 2>&1 &&
  BLOCK_UDP=22 BLOCK_TCP=51820 bash "$SCRIPT" nftrules matrix.home.test >/dev/null 2>&1'
TS='tcp LISTEN 0 4096 0.0.0.0:41642 0.0.0.0:* users:(("tailscaled",pid=3,fd=9))
udp UNCONN 0 0 [::]:546 [::]:* users:(("systemd-network",pid=4,fd=8))'
out=$(SS_EXTRA=$TS BLOCK_TCP=41642 BLOCK_UDP=546 bash "$SCRIPT" survey matrix.home.test 2>&1); rc=$?
check block_exempt_rows_not_reported '[ $rc -eq 0 ] && ! grep -q "will block" <<<"$out"'
DP='tcp LISTEN 0 4096 0.0.0.0:25565 0.0.0.0:* users:(("docker-proxy",pid=5,fd=4))'
out=$(SS_EXTRA=$DP BLOCK_TCP=25565 ALLOW_DOCKER=1 bash "$SCRIPT" survey matrix.home.test 2>&1); rc=$?
check block_container_published_stops '[ $rc -ne 0 ] && grep -q "container runtime" <<<"$out"'
out=$(SS_EXTRA=$NGINX BLOCK_TCP=8443 bash "$SCRIPT" survey matrix.home.test 2>&1); rc=$?
check block_keeps_port_in_use_stop '[ $rc -ne 0 ] && grep -q nginx <<<"$out"'
C8='tcp LISTEN 0 4096 0.0.0.0:8443 0.0.0.0:* users:(("caddy",pid=9,fd=7))'
out=$(SS_EXTRA=$C8 BLOCK_TCP=8443 bash "$SCRIPT" survey matrix.home.test 2>&1); rc=$?
check block_caddy_other_port_passes '[ $rc -eq 0 ] && grep -q "will block: tcp 8443 caddy" <<<"$out"'
P6='tcp LISTEN 0 4096 [::]:25565 [::]:* users:(("passt.avx2",pid=5,fd=8))'
out=$(SS_EXTRA="$PASST
$P6" BLOCK_TCP=25565 bash "$SCRIPT" survey matrix.home.test 2>&1)
check block_lines_deduped '[ "$(grep -c "will block" <<<"$out")" -eq 1 ]'
check block_rejects_non_numeric '! BLOCK_UDP="53;ls" bash "$SCRIPT" nftrules matrix.home.test >/dev/null 2>&1 && ! BLOCK_TCP=abc bash "$SCRIPT" nftrules matrix.home.test >/dev/null 2>&1'

# Caddy listening anywhere but 80/443 on a public address: stop, unless allowed.
CADDY_ALT='tcp LISTEN 0 4096 0.0.0.0:8443 0.0.0.0:* users:(("caddy",pid=9,fd=7))'
CADDY_ADMIN='tcp LISTEN 0 4096 127.0.0.1:2019 0.0.0.0:* users:(("caddy",pid=9,fd=5))'
check caddy_admin_on_loopback_ignored 'SS_EXTRA=$CADDY_ADMIN bash "$SCRIPT" survey matrix.home.test >/dev/null 2>&1'
out=$(SS_EXTRA=$CADDY_ALT bash "$SCRIPT" survey matrix.home.test 2>&1); rc=$?
check refuses_caddy_on_other_port '[ $rc -ne 0 ] && grep -q 8443 <<<"$out"'
check extra_tcp_allows_caddy_port 'SS_EXTRA=$CADDY_ALT EXTRA_TCP=8443 bash "$SCRIPT" survey matrix.home.test >/dev/null 2>&1'

# The owner's main Caddyfile is never replaced; it must import conf.d.
OWNER_CF='other.example {
	respond "mine"
}'
mkdir -p "$W/noimp/etc/caddy"; printf '%s\n' "$OWNER_CF" > "$W/noimp/etc/caddy/Caddyfile"
out=$(ROOT="$W/noimp" bash "$SCRIPT" survey matrix.home.test 2>&1); rc=$?
check survey_refuses_caddyfile_without_import '[ $rc -ne 0 ] && grep -qF "import /etc/caddy/conf.d/*" <<<"$out"'
out=$(ROOT="$W/noimp" bash "$SCRIPT" apply matrix.home.test 2>&1); rc=$?
check apply_refuses_caddyfile_without_import '[ $rc -ne 0 ] &&
  [ "$(cat "$W/noimp/etc/caddy/Caddyfile")" = "$OWNER_CF" ] &&
  [ "$(find "$W/noimp" -mindepth 1 | sort | tr "\n" " ")" = "$W/noimp/etc $W/noimp/etc/caddy $W/noimp/etc/caddy/Caddyfile " ]'
# The same check after a fresh install: a stock file without the import stops before writing.
out=$(ROOT="$W/noimp" CADDY=true bash -c 'source "$1"; install_caddy_snippet matrix.home.test' _ "$SCRIPT" 2>&1); rc=$?
check snippet_refused_without_import '[ $rc -ne 0 ] && [ ! -e "$W/noimp/etc/caddy/conf.d" ]'
mkdir -p "$W/nofile"
out=$(ROOT="$W/nofile" CADDY=true bash -c 'source "$1"; install_caddy_snippet matrix.home.test' _ "$SCRIPT" 2>&1); rc=$?
check snippet_refused_without_main_file '[ $rc -ne 0 ] && [ -z "$(find "$W/nofile" -mindepth 1)" ]'

# With the import: the snippet goes to conf.d and the main file stays as it was.
MAIN_CF="$OWNER_CF
import /etc/caddy/conf.d/*"
mkdir -p "$W/imp/etc/caddy"; printf '%s\n' "$MAIN_CF" > "$W/imp/etc/caddy/Caddyfile"
check survey_passes_with_import 'ROOT="$W/imp" bash "$SCRIPT" survey matrix.home.test >/dev/null 2>&1'
SNIP="$W/imp/etc/caddy/conf.d/indehome-matrix.caddy"
cat > "$W/caddy" <<'FAKE'
#!/usr/bin/env bash
echo "$*" >> "$CADDY_LOG"
[ -z "${CADDY_FAIL:-}" ]
FAKE
chmod +x "$W/caddy"; export CADDY_LOG="$W/caddy.log"
ROOT="$W/imp" CADDY="$W/caddy" bash -c 'source "$1"; install_caddy_snippet matrix.home.test' _ "$SCRIPT" >/dev/null 2>&1; rc=$?
check snippet_written_main_untouched '[ $rc -eq 0 ] && [ "$(cat "$SNIP")" = "$CF" ] &&
  [ "$(cat "$W/imp/etc/caddy/Caddyfile")" = "$MAIN_CF" ] &&
  grep -qF "validate --config $W/imp/etc/caddy/Caddyfile" "$CADDY_LOG"'
ROOT="$W/imp" CADDY="$W/caddy" bash -c 'source "$1"; install_caddy_snippet matrix.home.test' _ "$SCRIPT" >/dev/null 2>&1; rc=$?
check snippet_rerun_unchanged '[ $rc -eq 1 ] && [ "$(cat "$SNIP")" = "$CF" ]'
# A failed validation puts our snippet back as it was (old content, or no file).
printf 'old snippet\n' > "$SNIP"
out=$(ROOT="$W/imp" CADDY="$W/caddy" CADDY_FAIL=1 bash -c 'source "$1"; install_caddy_snippet matrix.home.test' _ "$SCRIPT" 2>&1); rc=$?
check failed_validate_restores_snippet '[ $rc -ne 0 ] && [ "$(cat "$SNIP")" = "old snippet" ] &&
  [ "$(cat "$W/imp/etc/caddy/Caddyfile")" = "$MAIN_CF" ]'
rm "$SNIP"
out=$(ROOT="$W/imp" CADDY="$W/caddy" CADDY_FAIL=1 bash -c 'source "$1"; install_caddy_snippet matrix.home.test' _ "$SCRIPT" 2>&1); rc=$?
check failed_validate_removes_new_snippet '[ $rc -ne 0 ] && [ ! -e "$SNIP" ]'
check import_forms_recognised '( source "$SCRIPT"
  for l in "import /etc/caddy/conf.d/*" "  import conf.d/*" "import /etc/caddy/conf.d/*.caddy" "import \"/etc/caddy/conf.d/*\""; do
    printf "%s\n" "$l" > "$W/f"; caddy_imports_confd "$W/f" || exit 1; done
  for l in "# import /etc/caddy/conf.d/*" "import /etc/caddy/other/*"; do
    printf "%s\n" "$l" > "$W/f"; ! caddy_imports_confd "$W/f" || exit 1; done )'

R=$(bash "$SCRIPT" nftrules matrix.home.test)
check nft_rules_shape '
  grep -q "tcp dport { 22, 80, 443 }" <<<"$R" &&
  grep -q "udp dport { 51820, 41641, 443 }" <<<"$R" &&
  grep -q "fe80::/10 udp dport 546" <<<"$R" &&
  [ "$(grep -c "hook " <<<"$R")" = 1 ] && grep -q "hook input" <<<"$R" &&
  [ "$(grep -c "^table " <<<"$R")" = 2 ] && ! grep -q "^table \(ip\|ip6\|bridge\|arp\) " <<<"$R" &&
  ! grep -q "^table inet \(filter\|tailscale\)" <<<"$R" &&
  ! grep -q "flush ruleset" <<<"$R" &&
  ! grep -q "docker0" <<<"$R"'
R2=$(ALLOW_DOCKER=1 EXTRA_TCP="8443 9000" EXTRA_UDP=5000 bash "$SCRIPT" nftrules matrix.home.test)
check nft_rules_extras '
  grep -qF "iifname { \"docker0\", \"br-*\" } accept" <<<"$R2" &&
  grep -q "tcp dport { 22, 80, 443, 8443, 9000 }" <<<"$R2" &&
  grep -q "udp dport { 51820, 41641, 443, 5000 }" <<<"$R2"'

check never_flushes_ruleset '! grep -q "flush ruleset" "$SCRIPT"'
check rejects_bad_domain '! bash "$SCRIPT" caddyfile "a b" >/dev/null 2>&1 && ! bash "$SCRIPT" caddyfile "" >/dev/null 2>&1'

echo "$fails failed"; [ $fails -eq 0 ]
