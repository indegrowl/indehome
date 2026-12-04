#!/usr/bin/env bash
# VPS side of the indehome Matrix setup: Caddy in front of Synapse and MAS, a firewall
# table of our own, and fail2ban. Run as root on the VPS (Arch Linux).
# Safe to run again. See docs/vps-matrix.md.
#
#   vps-matrix-setup.sh caddyfile DOMAIN   print the Caddyfile (no global options block)
#   vps-matrix-setup.sh apply DOMAIN       do everything
#
# The domain is never written in the repo: pass it on the command line.
# Test seams: SS (the `ss` command) and ROOT (prefix for every file written).
set -euo pipefail

SS=${SS:-ss}
ROOT=${ROOT:-/}
ROOT=${ROOT%/}
LAPTOP=10.77.0.2   # the laptop's end of the WireGuard tunnel
SYNAPSE=$LAPTOP:8008
MAS=$LAPTOP:8090

usage() { echo "usage: $0 caddyfile|apply DOMAIN" >&2; exit 2; }

valid_domain() {
  [[ $1 =~ ^[a-z0-9]([a-z0-9-]*[a-z0-9])?(\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)+$ ]]
}

caddyfile() {
  local d=$1 text
  # Quoted heredoc plus substitution, so Caddy's backticks are not run by the shell.
  # No global options block here: the VM test prepends its own.
  text=$(cat <<'CADDY'
# Synapse (client API only, no federation) and the login paths that belong to MAS.
matrix.@DOMAIN@ {
	# Element X logs in through these; they must reach MAS, so they are matched
	# before the general /_matrix/* route.
	@auth path_regexp ^/_matrix/client/[^/]+/(login|logout|refresh)
	handle @auth {
		reverse_proxy @MAS@
	}
	handle /_matrix/* {
		reverse_proxy @SYNAPSE@
	}
	handle /_synapse/client/* {
		reverse_proxy @SYNAPSE@
	}
	handle {
		respond 404
	}
}

# Matrix Authentication Service: the whole site.
account.@DOMAIN@ {
	reverse_proxy @MAS@
}

# The bare domain only tells clients where Synapse is. No federation, so there is
# deliberately no server delegation file.
@DOMAIN@ {
	handle /.well-known/matrix/client {
		header Access-Control-Allow-Origin *
		header Content-Type application/json
		respond `{"m.homeserver":{"base_url":"https://matrix.@DOMAIN@"}}` 200
	}
	handle {
		respond 404
	}
}
CADDY
  )
  text=${text//@DOMAIN@/$d}
  text=${text//@SYNAPSE@/$SYNAPSE}
  text=${text//@MAS@/$MAS}
  printf '%s\n' "$text"
}

nft_rules() {
  cat <<'NFT'
# Our own table. Never wipe the whole ruleset: Tailscale (and Docker, if present) keep theirs.
# Declare then delete so loading this file again replaces the table instead of failing.
table inet indehome {}
delete table inet indehome

table inet indehome {
	chain input {
		# Just after the default filter priority, so other tables run first.
		type filter hook input priority filter + 10; policy drop;
		iif "lo" accept
		ct state established,related accept
		meta l4proto { icmp, ipv6-icmp } accept
		iifname "tailscale0" accept
		iifname "wg0" accept
		tcp dport { 22, 80, 443 } accept
		udp dport { 51820, 41641 } accept
	}
}
NFT
}

nft_unit() {
  cat <<'UNIT'
# Loads only the indehome table. The distro's nftables.service flushes the whole ruleset.
[Unit]
Description=indehome firewall table
Before=network-pre.target
Wants=network-pre.target

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/usr/bin/nft -f /etc/nftables.d/indehome.nft
ExecStop=/usr/bin/nft delete table inet indehome

[Install]
WantedBy=multi-user.target
UNIT
}

f2b_jail() {
  cat <<'JAIL'
[DEFAULT]
# Tailscale's range, so the owner never bans themselves over it.
ignoreip = 127.0.0.1/8 ::1 100.64.0.0/10
# fail2ban's own table, like ours: no iptables needed and no ruleset flush.
banaction = nftables
banaction_allports = nftables[type=allports]

[sshd]
enabled = true
backend = systemd
maxretry = 5
bantime = 1h
JAIL
}

# write_if_changed PATH CONTENT [MODE]: only touches the file when the content differs.
# Returns 0 when it wrote, 1 when it was already right.
write_if_changed() {
  local path=$1 content=$2 mode=${3:-644}
  if [ -e "$path" ] && [ "$(cat "$path")" = "$content" ]; then return 1; fi
  mkdir -p "$(dirname "$path")"
  printf '%s\n' "$content" > "$path"
  chmod "$mode" "$path"
}

apply() {
  local d=$1 listeners busy changed=()
  local cf=$ROOT/etc/caddy/Caddyfile

  echo "==> Looking at what already runs here (changing nothing yet)"
  listeners=$($SS -ltnpH 2>/dev/null || true)
  busy=$(awk '$4 ~ /:(80|443)$/ && $0 !~ /"caddy"/' <<<"$listeners")
  if [ -n "$busy" ]; then
    echo "Port 80 or 443 is already in use by something other than caddy:" >&2
    echo "$busy" >&2
    echo "Stopping before changing anything. Move that service first." >&2
    exit 1
  fi
  echo "    nft tables: $(nft list tables 2>/dev/null | tr '\n' ';' || true)"
  echo "    docker: $(systemctl is-active docker 2>/dev/null || true)"

  [ "$(id -u)" -eq 0 ] || { echo "Run as root." >&2; exit 1; }

  echo "==> Installing caddy and fail2ban"
  pacman -S --needed --noconfirm caddy fail2ban

  echo "==> Writing $cf"
  local new was_active=no had_old=no
  new=$(caddyfile "$d")
  [ -e "$cf" ] && had_old=yes
  if [ "$had_old" = yes ] && [ "$(cat "$cf")" != "$new" ]; then
    cp -a "$cf" "$cf.bak"
    echo "    kept the old one as $cf.bak"
  fi
  if write_if_changed "$cf" "$new"; then
    changed+=("$cf")
    if ! caddy validate --config "$cf" --adapter caddyfile; then
      if [ -e "$cf.bak" ]; then mv "$cf.bak" "$cf"; else rm -f "$cf"; fi
      echo "Caddyfile did not validate; put the old one back." >&2
      exit 1
    fi
  fi
  systemctl is-active --quiet caddy && was_active=yes
  systemctl enable --now caddy
  [ "$was_active" = yes ] && systemctl reload caddy

  echo "==> Firewall: table inet indehome (policy drop; 22, 80, 443, udp 51820 and 41641, wg0, tailscale0, ICMP)"
  local rules=$ROOT/etc/nftables.d/indehome.nft unit=$ROOT/etc/systemd/system/indehome-nft.service
  write_if_changed "$rules" "$(nft_rules)" && changed+=("$rules")
  nft -c -f "$rules"
  write_if_changed "$unit" "$(nft_unit)" && changed+=("$unit")
  systemctl daemon-reload
  # Load now (also when already active), then make sure it loads at boot.
  nft -f "$rules"
  systemctl enable --now indehome-nft.service

  echo "==> fail2ban for sshd"
  local jail=$ROOT/etc/fail2ban/jail.d/indehome.local
  write_if_changed "$jail" "$(f2b_jail)" && changed+=("$jail")
  systemctl enable --now fail2ban
  systemctl reload fail2ban || true

  echo
  if [ ${#changed[@]} -eq 0 ]; then echo "Nothing changed; everything was already in place."
  else echo "Changed:"; printf '  %s\n' "${changed[@]}"; fi
  echo
  echo "If your provider's web panel has a firewall for this server, allow TCP 80 and 443 inbound there."
  echo "Set the DNS records (A for the domain, matrix and account) if you have not yet; see docs/vps-matrix.md."
}

[ $# -eq 2 ] || usage
cmd=$1 domain=$2
valid_domain "$domain" || { echo "Bad domain: '$domain'" >&2; exit 2; }
case $cmd in
  caddyfile) caddyfile "$domain" ;;
  apply) apply "$domain" ;;
  *) usage ;;
esac
