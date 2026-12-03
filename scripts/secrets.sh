#!/usr/bin/env bash
# Work on the laptop's encrypted secrets.yml without ever writing it decrypted to disk.
#   scripts/secrets.sh init   create /home/home/data and an empty secrets.yml (from secrets.example.yml)
#   scripts/secrets.sh edit   open it in sops (vim), save, and copy it back
#   scripts/secrets.sh cat    print the decrypted values to stdout (for scripts; never redirect to a file)
# Env: TARGET (default home@192.168.1.5)
set -euo pipefail
REPO=$(cd "$(dirname "$0")/.." && pwd)
TARGET=${TARGET:-home@192.168.1.5}
REMOTE=/home/home/data/secrets.yml
NIX="$REPO/scripts/nix.sh"

# Encrypted copies only, inside the git-ignored workspace so the container can see them.
TMP=$(mktemp -d "$REPO/.superpowers/secrets.XXXXXX" 2>/dev/null || { mkdir -p "$REPO/.superpowers"; mktemp -d "$REPO/.superpowers/secrets.XXXXXX"; })
trap 'rm -rf "$TMP"' EXIT
REL=${TMP#"$REPO"/}

sops_run() { "$NIX" nix shell nixpkgs#sops nixpkgs#vim -c env EDITOR=vim sops --config /repo/.sops.yaml "$@"; }

case ${1:-} in
  init)
    if ssh "$TARGET" "test -e $REMOTE"; then echo "$REMOTE already exists on $TARGET; use edit." >&2; exit 1; fi
    sops_run encrypt --filename-override secrets.yml /repo/secrets.example.yml > "$TMP/secrets.yml"
    ssh "$TARGET" 'install -d -m 0700 /home/home/data'
    scp -q "$TMP/secrets.yml" "$TARGET:$REMOTE"
    ssh "$TARGET" "chmod 0600 $REMOTE"
    echo "Created $REMOTE on $TARGET."
    ;;
  edit)
    scp -q "$TARGET:$REMOTE" "$TMP/secrets.yml"
    sops_run edit "/repo/$REL/secrets.yml"
    scp -q "$TMP/secrets.yml" "$TARGET:$REMOTE.new"
    ssh "$TARGET" "chmod 0600 $REMOTE.new && mv $REMOTE.new $REMOTE"
    echo "Saved $REMOTE on $TARGET."
    ;;
  cat)
    scp -q "$TARGET:$REMOTE" "$TMP/secrets.yml"
    sops_run decrypt "/repo/$REL/secrets.yml"
    ;;
  *)
    sed -n '2,6p' "$0" >&2; exit 2 ;;
esac
