#!/usr/bin/env bash
# Run a command inside the Podman Nix container, with this repo at /repo.
# Usage: scripts/nix.sh <command...>     e.g. scripts/nix.sh nix flake check
set -euo pipefail
REPO=$(cd "$(dirname "$0")/.." && pwd)
mkdir -p "$HOME/.config/sops/age"
TTY=(-i); [[ -t 0 && -t 1 ]] && TTY=(-it)
KVM=(); [[ -e /dev/kvm ]] && KVM=(--device /dev/kvm)
exec podman run --rm "${TTY[@]}" "${KVM[@]}" \
  --network host \
  --security-opt label=disable \
  -v indehome-nix:/nix \
  -v "$REPO":/repo -w /repo \
  -v "$HOME/.ssh":/root/.ssh:ro \
  -v "$HOME/.config/sops/age":/root/.config/sops/age \
  -e NIX_CONFIG=$'experimental-features = nix-command flakes\nsystem-features = nixos-test benchmark big-parallel kvm\nwarn-dirty = false' \
  docker.io/nixos/nix:latest "$@"
