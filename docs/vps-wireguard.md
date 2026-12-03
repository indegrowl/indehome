# VPS side of the WireGuard tunnel (owner, by hand)

The VPS runs Arch Linux. These steps add the VPS end of the tunnel and change nothing else on it.
`<vps>` means the VPS's public address. It is kept in `secrets.yml` and never written in this repo.

| End | Address |
|---|---|
| VPS | `10.77.0.1/24`, listens on UDP `51820` |
| laptop (indehome) | `10.77.0.2/24`, dials out, no listening port |

## 1. Install the tools and make a key pair

```sh
pacman -S --needed wireguard-tools
umask 077
wg genkey | tee /etc/wireguard/vps.key | wg pubkey > /etc/wireguard/vps.pub
cat /etc/wireguard/vps.pub        # give this public key to Claude: it goes into hosts/indehome/default.nix
```

## 2. Write `/etc/wireguard/wg0.conf`

Use the laptop's public key that Claude gives you. It's public, so pasting it in chat is fine.

```ini
[Interface]
Address = 10.77.0.1/24
ListenPort = 51820
PostUp = wg set %i private-key /etc/wireguard/vps.key

[Peer]
# indehome (laptop)
PublicKey = <laptop public key>
AllowedIPs = 10.77.0.2/32
```

## 3. Start it, and start it at every boot

```sh
systemctl enable --now wg-quick@wg0
wg show                           # shows the peer; a "latest handshake" appears once the laptop connects
```

## 4. Hosting provider's firewall

If the provider's web panel has a firewall for this server, allow **UDP 51820** inbound there.
The VPS itself has no firewall of its own today, so nothing else is needed.

## 5. The desktop's SSH shortcut

Add to `~/.ssh/config` on the desktop:

```
Host indehome-remote
    HostName 10.77.0.2
    User home
    ProxyJump root@<vps>
```

Then `ssh indehome-remote` reaches the laptop from anywhere, through the VPS.
