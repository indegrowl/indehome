# VPS side of Matrix: Caddy, firewall, fail2ban (owner, by hand)

The VPS runs Arch Linux, plus Tailscale and your own projects. `scripts/vps-matrix-setup.sh` puts Caddy in front of
Synapse and MAS (which live on the laptop, reached over the WireGuard tunnel), adds a firewall table of its own, and adds
fail2ban for SSH. It touches nothing else, and it stops before changing anything if something other than Caddy
already listens on port 80 or 443.
`<domain>` is the Matrix domain. It is kept in `secrets.yml` as `matrix_domain` and never written in this repo.

| Name | Serves |
|---|---|
| `matrix.<domain>` | Synapse (`10.77.0.2:8008`); the login, logout and refresh paths go to MAS |
| `account.<domain>` | MAS (`10.77.0.2:8090`) |
| `<domain>` | only `/.well-known/matrix/client`, which points clients at `matrix.<domain>` |

There is no federation, so there is no port 8448 and no `/.well-known/matrix/server`.

## 1. DNS records

At your DNS provider, add three `A` records, all pointing at the VPS's public IP:

- `<domain>`
- `matrix.<domain>`
- `account.<domain>`

Caddy gets its certificates by itself once these resolve and ports 80 and 443 are reachable.

## 2. Hosting provider's firewall

If the provider's web panel has a firewall for this server, allow **TCP 80 and 443** inbound there
(22 and UDP 51820 are already open for SSH and WireGuard).

## 3. Run the script

From the desktop, in the repo:

```sh
D=$(scripts/secrets.sh cat | sed -n 's/^matrix_domain: //p')
ssh root@srv1996183 "bash -s -- apply '$D'" < scripts/vps-matrix-setup.sh
```

It is safe to run again. It does this, in order:

1. Looks at what runs and stops, before changing anything, if: 80 or 443 belongs to anything but Caddy; nothing listens
   on TCP 22 (the firewall would lock SSH out); any other service listens on a public port the firewall would block
   (it prints the port and process); Docker is running; or `ss` fails. See "When the survey stops" below.
2. `pacman -S --needed caddy fail2ban nftables python-systemd` (`nftables` is only the `nft` tool; its service stays off,
   and `python-systemd` is what fail2ban's systemd backend needs).
3. Writes `/etc/caddy/Caddyfile` (an existing one is kept as `Caddyfile.bak`), validates it, then enables and starts or reloads Caddy.
4. Writes `/etc/nftables.d/indehome.nft`: its own `table inet indehome`, input policy drop, accepting loopback,
   established traffic, ICMP, DHCPv6 replies, everything from `tailscale0` and `wg0`, TCP 22/80/443, UDP 51820,
   41641 (Tailscale) and 443 (HTTP/3).
   Loads it, and enables `indehome-nft.service` so it comes back at boot. The distro's `nftables.service` is not
   used, because it replaces the whole ruleset, and that would remove Tailscale's rules.
5. Writes `/etc/fail2ban/jail.d/indehome.local` (sshd, 5 tries, 1 hour ban, Tailscale's `100.64.0.0/10` never banned)
   and enables fail2ban. The script ends with `fail2ban-client status sshd` and fails if the jail is not running.

### When the survey stops

It prints what it found. Decide with Claude whether each thing should stay reachable, then rerun with:

```sh
ssh root@srv1996183 "EXTRA_TCP='8443' EXTRA_UDP='' ALLOW_DOCKER=1 bash -s -- apply '$D'" < scripts/vps-matrix-setup.sh
```

- `EXTRA_TCP` / `EXTRA_UDP`: space-separated ports the survey accepts and the firewall allows.
- `ALLOW_DOCKER=1`: the survey passes with Docker running, and the firewall accepts `docker0` and `br-*`.

Use the same variables on every rerun, or the table goes back to the default.

SSH password login stays on. fail2ban is what limits guessing.

## 4. Checks

```sh
ssh root@srv1996183 'ss -ltnp | grep -E ":(80|443) "; nft list table inet indehome; fail2ban-client status sshd; tailscale status | head -3'
curl -s https://<domain>/.well-known/matrix/client       # {"m.homeserver":{"base_url":"https://matrix.<domain>"}}
curl -sI https://account.<domain>/ | head -1             # answers once MAS is running on the laptop
```

`502` from `matrix.<domain>` or `account.<domain>` just means the laptop's Synapse or MAS is not up yet.

## 5. Undo

Each part separately, as root on the VPS:

```sh
# Firewall: removes only our table; Tailscale's rules stay.
systemctl disable --now indehome-nft.service        # its stop deletes table inet indehome
rm /etc/systemd/system/indehome-nft.service /etc/nftables.d/indehome.nft && systemctl daemon-reload

# fail2ban
systemctl disable --now fail2ban
rm /etc/fail2ban/jail.d/indehome.local

# Caddy
systemctl disable --now caddy
mv /etc/caddy/Caddyfile.bak /etc/caddy/Caddyfile    # the true original (kept once, never overwritten); no .bak means there was none, so delete the file
```
