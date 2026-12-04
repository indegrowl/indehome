#!/usr/bin/env python3
"""Print qBittorrent's WebUI\\Password_PBKDF2 value for the password read from stdin.

Format: @ByteArray(<base64 salt>:<base64 key>), PBKDF2-HMAC-SHA512, 100000 iterations,
16-byte random salt, 64-byte key. One trailing newline is stripped from the input, nothing else.
Env QBT_SALT_B64 fixes the salt (tests only).

Usage: printf '%s' "$password" | scripts/qbt-password-hash.py
"""
import base64
import hashlib
import os
import sys

password = sys.stdin.buffer.read()
if password.endswith(b"\n"):
    password = password[:-1]

salt_b64 = os.environ.get("QBT_SALT_B64")
salt = base64.b64decode(salt_b64, validate=True) if salt_b64 else os.urandom(16)
if len(salt) != 16:
    sys.exit("qbt-password-hash: the salt must be 16 bytes")

key = hashlib.pbkdf2_hmac("sha512", password, salt, 100000, 64)
print("@ByteArray(%s:%s)" % (base64.b64encode(salt).decode(), base64.b64encode(key).decode()))
