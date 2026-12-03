#!/usr/bin/env bash
# VPS side of the indehome WireGuard tunnel. Run as root on the VPS (Arch Linux).
# Safe to run again: keeps an existing key pair and config.
# See docs/vps-wireguard.md.
set -euo pipefail
LAPTOP_PUBKEY=${1:-Ew3BUoTxkzuuwFrd7C3qezc8Zg7cVn/lGSMyOkqkH2c=}

[ "$(id -u)" -eq 0 ] || { echo "Run as root." >&2; exit 1; }

echo "==> Installing wireguard-tools"
pacman -S --needed --noconfirm wireguard-tools

mkdir -p /etc/wireguard
chmod 700 /etc/wireguard
if [ ! -e /etc/wireguard/vps.key ]; then
  echo "==> Making the VPS key pair"
  (umask 077; wg genkey > /etc/wireguard/vps.key)
fi
wg pubkey < /etc/wireguard/vps.key > /etc/wireguard/vps.pub

if [ -e /etc/wireguard/wg0.conf ]; then
  echo "==> /etc/wireguard/wg0.conf already exists; leaving it as it is"
else
  echo "==> Writing /etc/wireguard/wg0.conf"
  (umask 077; cat > /etc/wireguard/wg0.conf <<CONF
[Interface]
Address = 10.77.0.1/24
ListenPort = 51820
PostUp = wg set %i private-key /etc/wireguard/vps.key

[Peer]
# indehome (laptop)
PublicKey = $LAPTOP_PUBKEY
AllowedIPs = 10.77.0.2/32
CONF
  )
fi

echo "==> Starting the tunnel (and at every boot)"
systemctl enable --now wg-quick@wg0
wg show wg0

echo
echo "VPS public key (send this to Claude):"
cat /etc/wireguard/vps.pub
echo
echo "If your provider's web panel has a firewall for this server, allow UDP 51820 inbound there."
