# VPS side of Matrix: Caddy, firewall, fail2ban (owner, by hand)

The VPS runs Arch Linux, plus Tailscale and your own projects. `scripts/vps-matrix-setup.sh` puts Caddy in front of
Synapse and MAS (which live on the laptop, reached over the WireGuard tunnel), adds a firewall table of its own, and adds
fail2ban for SSH. It touches nothing else, and it stops before changing anything if something other than Caddy
already listens on port 80 or 443. Your own `/etc/caddy/Caddyfile` is never replaced: our two sites go in a file of
their own, `/etc/caddy/conf.d/indehome-matrix.caddy`, which the main Caddyfile imports (Arch's stock one ends with
`import /etc/caddy/conf.d/*`).
`<server-name>` is the Matrix server name: the host Synapse runs on, `matrix.<domain>`, and the part after the colon
in every Matrix ID (`@indegrowl:<server-name>`), so it is permanent. It is kept in `secrets.yml` as `matrix_domain` and
never written in this repo. The bare `<domain>` carries nothing for Matrix.

| Name | Serves |
|---|---|
| `<server-name>` | Synapse (`10.77.0.2:8008`); the login, logout and refresh paths go to MAS; `/.well-known/matrix/client`, which points clients at `https://<server-name>` |
| `account.<server-name>` | MAS (`10.77.0.2:8090`) |

There is no federation, so there is no port 8448 and no `/.well-known/matrix/server`.

## 1. DNS records

At your DNS provider, add two `A` records, both pointing at the VPS's public IP:

- `<server-name>`
- `account.<server-name>`

Nothing for the bare `<domain>`: Matrix does not use it.

Caddy gets its certificates by itself once these resolve and ports 80 and 443 are reachable.

## 2. Hosting provider's firewall

If the provider's web panel has a firewall for this server, allow **TCP 80 and 443** inbound there
(22 and UDP 51820 are already open for SSH and WireGuard).

## 3. Run the script

From the desktop, in the repo:

```sh
N=$(scripts/secrets.sh cat | sed -n 's/^matrix_domain: *//p' | sed "s/^[\"']//; s/[\"'] *$//")
ssh root@srv1996183 "bash -s -- apply '$N'" < scripts/vps-matrix-setup.sh
```

It is safe to run again. It does this, in order:

1. Looks at what runs and stops, before changing anything, if: 80 or 443 belongs to anything but Caddy; nothing listens
   on TCP 22 (the firewall would lock SSH out); any other service (Caddy included) listens on a public port the
   firewall would block (it prints the port and process); Docker is running; `ss` fails; or `/etc/caddy/Caddyfile`
   exists and does not import `/etc/caddy/conf.d/*` (it prints the line to add). See "When the survey stops" below.
2. `pacman -S --needed caddy fail2ban nftables python-systemd` (`nftables` is only the `nft` tool; its service stays off,
   and `python-systemd` is what fail2ban's systemd backend needs).
3. Checks again that `/etc/caddy/Caddyfile` imports `/etc/caddy/conf.d/*` (a fresh install brings the stock file) and
   stops if not. Writes `/etc/caddy/conf.d/indehome-matrix.caddy`, validates the whole config with
   `caddy validate --config /etc/caddy/Caddyfile` (on failure our file goes back to what it was, and the script stops),
   then enables and starts or reloads Caddy. The main Caddyfile is only read, never written.
4. Writes `/etc/nftables.d/indehome.nft`: its own `table inet indehome`, input policy drop, accepting loopback,
   established traffic, ICMP, DHCPv6 replies, everything from `tailscale0` and `wg0`, TCP 22/80/443, UDP 51820,
   41641 (Tailscale) and 443 (HTTP/3).
   Loads it, and enables `indehome-nft.service` so it comes back at boot. The distro's `nftables.service` is not
   used, because it replaces the whole ruleset, and that would remove Tailscale's rules.
5. Writes `/etc/fail2ban/jail.d/indehome.local` (sshd, 5 tries, 1 hour ban, Tailscale's `100.64.0.0/10` never banned)
   and enables fail2ban. The script ends with `fail2ban-client status sshd` and fails if the jail is not running.

### When the survey stops

It prints what it found. If it is the Caddyfile, add the line it prints (`import /etc/caddy/conf.d/*`) at the end of
`/etc/caddy/Caddyfile` yourself and rerun. For listeners, decide with Claude whether each thing should stay reachable,
then rerun with:

```sh
ssh root@srv1996183 "EXTRA_TCP='8443' EXTRA_UDP='' ALLOW_DOCKER=1 bash -s -- apply '$N'" < scripts/vps-matrix-setup.sh
```

- `EXTRA_TCP` / `EXTRA_UDP`: space-separated ports the survey accepts and the firewall allows.
- `BLOCK_TCP` / `BLOCK_UDP`: space-separated ports you have seen listening (for example mDNS/LLMNR from systemd-resolved, or an unused container) and want closed. The survey prints `will block: ...` and carries on; the firewall does not accept them, so the default-drop policy keeps them closed. The service keeps running; only network access is dropped. `BLOCK_*` covers host sockets only (rootless Podman's passt/pasta is one); a port published by Docker (`docker-proxy`) or rootful Podman (`conmon`) goes through the forward hook, so the survey stops and you unpublish it instead. Always-open ports (TCP 22, 80, 443; UDP 51820, 41641, 443) cannot be blocked, and a port in both `EXTRA_*` and `BLOCK_*` for the same protocol is an error.
- `ALLOW_DOCKER=1`: the survey passes with Docker running, and the firewall accepts `docker0` and `br-*`.

Pass the same variables on every rerun: without `EXTRA_*`/`ALLOW_DOCKER` the table goes back to the default, without `BLOCK_*` the survey stops again.

SSH password login stays on. fail2ban is what limits guessing.

## 4. Checks

```sh
ssh root@srv1996183 'ss -ltnp | grep -E ":(80|443) "; nft list table inet indehome; fail2ban-client status sshd; tailscale status | head -3'
curl -s https://<server-name>/.well-known/matrix/client   # {"m.homeserver":{"base_url":"https://<server-name>"}}
curl -sI https://account.<server-name>/ | head -1         # answers once MAS is running on the laptop
```

`502` from `<server-name>` or `account.<server-name>` just means the laptop's Synapse or MAS is not up yet.

## 5. Undo

Each part separately, as root on the VPS:

```sh
# Firewall: removes only our table; Tailscale's rules stay.
systemctl disable --now indehome-nft.service        # its stop deletes table inet indehome
rm /etc/systemd/system/indehome-nft.service /etc/nftables.d/indehome.nft && systemctl daemon-reload

# fail2ban
systemctl disable --now fail2ban
rm /etc/fail2ban/jail.d/indehome.local

# Caddy: removes only our sites; your own Caddyfile was never changed.
rm /etc/caddy/conf.d/indehome-matrix.caddy && systemctl reload caddy
# (If Caddy was installed only for this, `systemctl disable --now caddy` instead of the reload.)
```
