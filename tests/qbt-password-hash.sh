#!/usr/bin/env bash
# Tests for scripts/qbt-password-hash.py. Run: bash tests/qbt-password-hash.sh [path-to-script]
set -uo pipefail
SCRIPT=${1:-$(dirname "$0")/../scripts/qbt-password-hash.py}
fails=0
check() { if eval "$2"; then echo "ok   $1"; else echo "FAIL $1"; fails=$((fails+1)); fi; }

# Independent computation: PBKDF2-HMAC-SHA512, 100000 iterations, 16 zero bytes of salt, 64-byte key.
want=$(python3 -c '
import base64, hashlib
salt = bytes(16)
key = hashlib.pbkdf2_hmac("sha512", b"test", salt, 100000, 64)
print("@ByteArray(%s:%s)" % (base64.b64encode(salt).decode(), base64.b64encode(key).decode()))')

got=$(printf 'test\n' | QBT_SALT_B64=AAAAAAAAAAAAAAAAAAAAAA== python3 "$SCRIPT" 2>/dev/null)
check fixed_salt_matches_independent_value '[ -n "$got" ] && [ "$got" = "$want" ]'

# Only one trailing newline is stripped: "test" without a newline gives the same value...
got2=$(printf 'test' | QBT_SALT_B64=AAAAAAAAAAAAAAAAAAAAAA== python3 "$SCRIPT" 2>/dev/null)
check no_newline_same_value '[ "$got2" = "$want" ]'
# ...but anything else (here a trailing space) is part of the password.
got3=$(printf 'test \n' | QBT_SALT_B64=AAAAAAAAAAAAAAAAAAAAAA== python3 "$SCRIPT" 2>/dev/null)
check trailing_space_kept '[ -n "$got3" ] && [ "$got3" != "$want" ]'

re='^@ByteArray\([A-Za-z0-9+/]{22}==:[A-Za-z0-9+/]{86}==\)$'
a=$(printf 'test\n' | python3 "$SCRIPT" 2>/dev/null)
b=$(printf 'test\n' | python3 "$SCRIPT" 2>/dev/null)
check random_salt_format_a '[[ "$a" =~ $re ]]'
check random_salt_format_b '[[ "$b" =~ $re ]]'
check random_salts_differ '[ "$a" != "$b" ]'

[ "$fails" -eq 0 ]
