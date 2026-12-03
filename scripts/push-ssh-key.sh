#!/usr/bin/env bash
# Copy this PC's SSH public key to a machine, then check that key login works.
# Usage: scripts/push-ssh-key.sh [host] [user] [public-key]
#   defaults: 192.168.1.5, home, ~/.ssh/id_ed25519.pub
# The target must accept a password once (on the NixOS installer: run `passwd` on its console first).
set -euo pipefail

HOST=${1:-192.168.1.5}
LOGIN=${2:-home}
KEY=${3:-$HOME/.ssh/id_ed25519.pub}

[[ -f $KEY ]] || { echo "No public key at $KEY" >&2; exit 1; }

echo "Copying $KEY to $LOGIN@$HOST (you'll be asked for $LOGIN's password once)..."
ssh-copy-id -i "$KEY" -o StrictHostKeyChecking=accept-new "$LOGIN@$HOST"

echo "Checking key login..."
ssh -o BatchMode=yes "$LOGIN@$HOST" 'echo "Key login works on $(hostname)"'
