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

# A fake ss reporting nginx on 443.
cat > "$W/ss" <<'FAKE'
#!/usr/bin/env bash
echo 'LISTEN 0 511 0.0.0.0:443 0.0.0.0:* users:(("nginx",pid=812,fd=6))'
echo 'LISTEN 0 128 0.0.0.0:22 0.0.0.0:* users:(("sshd",pid=1,fd=3))'
FAKE
chmod +x "$W/ss"
mkdir "$W/root"
out=$(SS="$W/ss" ROOT="$W/root" bash "$SCRIPT" apply home.test 2>&1); rc=$?
check refuses_when_port_taken '[ $rc -ne 0 ] && grep -q nginx <<<"$out" && [ -z "$(find $W/root -mindepth 1)" ]'

check never_flushes_ruleset '! grep -q "flush ruleset" "$SCRIPT"'
check rejects_bad_domain '! bash "$SCRIPT" caddyfile "a b" >/dev/null 2>&1 && ! bash "$SCRIPT" caddyfile "" >/dev/null 2>&1'

echo "$fails failed"; [ $fails -eq 0 ]
