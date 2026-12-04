#!/usr/bin/env bash
# VPS side of the indehome Matrix setup: Caddy in front of Synapse and MAS, a firewall
# table of our own, and fail2ban. Run as root on the VPS (Arch Linux).
# Safe to run again. See docs/vps-matrix.md.
#
#   vps-matrix-setup.sh caddyfile NAME     print our Caddy site blocks (no global options block)
#   vps-matrix-setup.sh apply NAME         do everything
#   vps-matrix-setup.sh survey NAME        only the read-only checks that apply starts with
#   vps-matrix-setup.sh nftrules NAME      print the firewall table
#
# Escape hatches, once you have decided what to do about what the survey found:
#   EXTRA_TCP / EXTRA_UDP   space-separated ports to allow (survey and firewall)
#   BLOCK_TCP / BLOCK_UDP   space-separated ports you have seen listening and want closed: the
#                           survey acknowledges them, the firewall keeps dropping them
#   ALLOW_DOCKER=1          allow Docker being active; the firewall accepts docker0 and br-*
#
# Caddy: the owner's main /etc/caddy/Caddyfile is never replaced. Our site blocks go to
# /etc/caddy/conf.d/indehome-matrix.caddy, which the main file must import (Arch's stock
# Caddyfile ends with `import /etc/caddy/conf.d/*`); the script stops if it does not.
#
# NAME is the Matrix server name (the host Synapse runs on, e.g. matrix.<domain>). It is never
# written in the repo: pass it on the command line.
# Test seams: SS (the `ss` command), DOCKER_CHECK (prints "active" when Docker runs),
# CADDY (the `caddy` command) and ROOT (prefix for every file read or written).
# Sourcing the script defines the functions without running anything.
set -euo pipefail

SS=${SS:-ss}
ROOT=${ROOT:-/}
ROOT=${ROOT%/}
DOCKER_CHECK=${DOCKER_CHECK:-systemctl is-active docker}
CADDY=${CADDY:-caddy}
EXTRA_TCP=${EXTRA_TCP:-}
EXTRA_UDP=${EXTRA_UDP:-}
BLOCK_TCP=${BLOCK_TCP:-}
BLOCK_UDP=${BLOCK_UDP:-}
ALLOW_DOCKER=${ALLOW_DOCKER:-0}
LAPTOP=10.77.0.2   # the laptop's end of the WireGuard tunnel
SYNAPSE=$LAPTOP:8008
MAS=$LAPTOP:8090

usage() {
  cat >&2 <<EOF
usage: $0 COMMAND NAME
  caddyfile NAME   print our Caddy site blocks
  apply NAME       survey, then install and configure Caddy, the firewall table and fail2ban
  survey NAME      only the read-only checks that apply starts with
  nftrules NAME    print the firewall table
EOF
  exit 2
}

CADDY_MAIN=/etc/caddy/Caddyfile
CADDY_SNIPPET=/etc/caddy/conf.d/indehome-matrix.caddy

# caddy_imports_confd FILE: true when FILE has an `import` of /etc/caddy/conf.d/* (or the
# relative conf.d/*), the hook our snippet relies on.
caddy_imports_confd() {
  grep -Eq '^[[:space:]]*import[[:space:]]+"?(/etc/caddy/)?conf\.d/\*(\.caddy)?"?([[:space:]]|$)' "$1"
}

# caddy_hook_check: stops (exit 1) when the main Caddyfile exists but does not import conf.d.
# A missing file passes here (caddy not installed yet) unless MUST_EXIST=1.
caddy_hook_check() {
  local main=$ROOT$CADDY_MAIN
  if [ ! -e "$main" ]; then
    [ "${MUST_EXIST:-0}" = 1 ] || return 0
    echo "$CADDY_MAIN does not exist even after installing caddy. Stopping before writing anything." >&2
    echo "Create it with this one line, then rerun:" >&2
    echo "    import /etc/caddy/conf.d/*" >&2
    exit 1
  fi
  if ! caddy_imports_confd "$main"; then
    echo "$CADDY_MAIN does not import /etc/caddy/conf.d, where this script puts its sites." >&2
    echo "It is never replaced. Stopping before changing anything. Add this line at the end of it, then rerun:" >&2
    echo "    import /etc/caddy/conf.d/*" >&2
    exit 1
  fi
}

# install_caddy_snippet NAME: writes our site blocks to their own file and validates the
# whole config. On failure our file goes back to what it was (or away) and the script stops.
# Returns 0 when it wrote, 1 when the file was already right.
install_caddy_snippet() {
  local d=$1 snip=$ROOT$CADDY_SNIPPET main=$ROOT$CADDY_MAIN old="" had_old=no
  MUST_EXIST=1 caddy_hook_check
  if [ -e "$snip" ]; then had_old=yes; old=$(cat "$snip"); fi
  write_if_changed "$snip" "$(caddyfile "$d")" || return 1
  if ! "$CADDY" validate --config "$main" --adapter caddyfile; then
    if [ "$had_old" = yes ]; then printf '%s\n' "$old" > "$snip"; else rm -f "$snip"; fi
    echo "The Caddy config did not validate with our sites added; $CADDY_SNIPPET is back as it was. Stopping." >&2
    exit 1
  fi
  return 0
}

valid_name() {
  [[ $1 =~ ^[a-z0-9]([a-z0-9-]*[a-z0-9])?(\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)+$ ]]
}

caddyfile() {
  local d=$1 text
  # Quoted heredoc plus substitution, so Caddy's backticks are not run by the shell.
  # No global options block here: the VM test prepends its own.
  text=$(cat <<'CADDY'
# The server name itself: Synapse (client API only, no federation), the login paths that
# belong to MAS, and the file that tells clients where Synapse is.
@NAME@ {
	# No federation, so there is deliberately no server delegation file.
	handle /.well-known/matrix/client {
		header Access-Control-Allow-Origin *
		header Content-Type application/json
		respond `{"m.homeserver":{"base_url":"https://@NAME@"}}` 200
	}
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
account.@NAME@ {
	reverse_proxy @MAS@
}
CADDY
  )
  text=${text//@NAME@/$d}
  text=${text//@SYNAPSE@/$SYNAPSE}
  text=${text//@MAS@/$MAS}
  printf '%s\n' "$text"
}

# join_ports PORT...: "a, b, c" for an nft set.
join_ports() { local IFS=,; local j="$*"; echo "${j//,/, }"; }

nft_rules() {
  local tcp udp docker=""
  # shellcheck disable=SC2086
  tcp=$(join_ports 22 80 443 $EXTRA_TCP)
  # shellcheck disable=SC2086
  udp=$(join_ports 51820 41641 443 $EXTRA_UDP)
  [ "$ALLOW_DOCKER" = 1 ] && docker='iifname { "docker0", "br-*" } accept'
  cat <<NFT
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
		# DHCPv6 replies come from a link-local address.
		ip6 saddr fe80::/10 udp dport 546 accept
		$docker
		tcp dport { $tcp } accept
		# 443 over UDP is Caddy's HTTP/3.
		udp dport { $udp } accept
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

# survey: read-only. Stops (exit 1) before anything changes when the new default-drop
# firewall could cut something that works today.
survey() {
  local listeners busy stray blocked ssh_ok tcp_ok udp_ok
  caddy_hook_check
  tcp_ok=" 22 80 443 $EXTRA_TCP "
  udp_ok=" 51820 41641 443 $EXTRA_UDP "
  echo "==> Looking at what already runs here (changing nothing yet)"
  # Fail closed: no listener list, no go.
  listeners=$($SS -lntupH) || { echo "Could not list listening ports with '$SS'." >&2; exit 1; }

  # Normalise to: proto port process, for non-loopback listeners (and not the tunnel
  # address, which is only reachable through wg0, accepted anyway).
  # Works with or without the leading Netid column.
  local rows
  rows=$(awk '{
      o = ($1 == "tcp" || $1 == "udp") ? 1 : 0
      proto = o ? $1 : "tcp"
      local_addr = $(4 + o)
      n = split(local_addr, a, ":"); port = a[n]
      addr = substr(local_addr, 1, length(local_addr) - length(port) - 1)
      if (addr ~ /^127\./ || addr ~ /^\[?::1\]?$/ || addr ~ /^10\.77\.0\.1$/) next
      proc = "-"; if (match($0, /\(\("[^"]+"/)) proc = substr($0, RSTART + 3, RLENGTH - 4)
      print proto, port, proc
    }' <<<"$listeners")

  busy=$(awk '($2 == 80 || $2 == 443) && $3 != "caddy"' <<<"$rows")
  if [ -n "$busy" ]; then
    echo "Port 80 or 443 is already in use by something other than caddy:" >&2
    echo "$busy" >&2
    echo "Stopping before changing anything. Move that service first." >&2
    exit 1
  fi

  ssh_ok=$(awk '$1 == "tcp" && $2 == 22' <<<"$rows")
  if [ -z "$ssh_ok" ]; then
    echo "Nothing listens on TCP 22, so the firewall could lock public SSH out. Stopping." >&2
    exit 1
  fi

  # Classify each row once: exempt rows are skipped, rows on an allowed port are skipped,
  # then B (the owner chose to block it), C (blocked but published by a container runtime,
  # which the input table does not see) or S (stray).
  local cls
  cls=$(awk -v tcp="$tcp_ok" -v udp="$udp_ok" -v btcp=" $BLOCK_TCP " -v budp=" $BLOCK_UDP " '
      $3 == "caddy" && ($2 == 80 || $2 == 443) { next }
      $3 == "tailscaled" { next }
      $1 == "udp" && ($2 == 68 || $2 == 546) { next }
      { ok = ($1 == "tcp") ? tcp : udp
        bl = ($1 == "tcp") ? btcp : budp
        if (index(ok, " " $2 " ") != 0) next
        if (index(bl, " " $2 " ") == 0) { print "S", $0; next }
        if ($3 == "docker-proxy" || $3 == "conmon") print "C", $0
        else if (!seen[$0]++) print "B", $0 }' <<<"$rows")
  stray=$(sed -n 's/^S //p' <<<"$cls")
  blocked=$(sed -n 's/^C //p' <<<"$cls")
  if [ -n "$blocked" ]; then
    echo "These ports are published by a container runtime; BLOCK_* cannot close them (proto port process):" >&2
    echo "$blocked" >&2
    echo "Stopping before changing anything. Unpublish the port instead." >&2
    exit 1
  fi
  if [ -n "$stray" ]; then
    echo "These listeners are open to the network on ports the new firewall would block (proto port process):" >&2
    echo "$stray" >&2
    echo "Stopping before changing anything. Decide with Claude, then rerun with EXTRA_TCP / EXTRA_UDP (allow) or BLOCK_TCP / BLOCK_UDP (keep closed)." >&2
    exit 1
  fi
  sed -n 's/^B /will block: /p' <<<"$cls"

  if [ "$ALLOW_DOCKER" != 1 ] && [ "$($DOCKER_CHECK 2>/dev/null || true)" = active ]; then
    echo "Docker is running; its containers may reach host services over docker0 or br-*," >&2
    echo "which the new firewall would drop. Stopping. Rerun with ALLOW_DOCKER=1 to accept those interfaces." >&2
    exit 1
  fi
  echo "    nft tables: $(nft list tables 2>/dev/null | tr '\n' ';' || true)"
}

apply() {
  local d=$1 changed=()

  survey

  [ "$(id -u)" -eq 0 ] || { echo "Run as root." >&2; exit 1; }

  echo "==> Installing caddy, fail2ban, nftables (the tool only; its service stays off) and python-systemd"
  pacman -S --needed --noconfirm caddy fail2ban nftables python-systemd

  echo "==> Writing $CADDY_SNIPPET (the main Caddyfile is left alone)"
  local was_active=no
  install_caddy_snippet "$d" && changed+=("$ROOT$CADDY_SNIPPET")
  systemctl is-active --quiet caddy && was_active=yes
  systemctl enable --now caddy
  [ "$was_active" = yes ] && systemctl reload caddy

  echo "==> Firewall: table inet indehome (policy drop; see $ROOT/etc/nftables.d/indehome.nft)"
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
  local jail_changed=no
  write_if_changed "$jail" "$(f2b_jail)" && { changed+=("$jail"); jail_changed=yes; }
  systemctl enable --now fail2ban
  [ "$jail_changed" = yes ] && systemctl restart fail2ban
  # Fail loudly if the jail is not running (it takes a moment to come up).
  local i
  for i in 1 2 3 4 5 6 7 8 9 10; do
    fail2ban-client status sshd >/dev/null 2>&1 && break
    [ "$i" -eq 10 ] && { fail2ban-client status sshd >&2; echo "fail2ban's sshd jail is not running." >&2; exit 1; }
    sleep 1
  done
  fail2ban-client status sshd

  echo
  if [ ${#changed[@]} -eq 0 ]; then echo "Nothing changed; everything was already in place."
  else echo "Changed:"; printf '  %s\n' "${changed[@]}"; fi
  echo
  echo "If your provider's web panel has a firewall for this server, allow TCP 80 and 443 inbound there."
  echo "Set the DNS records (A for $d and account.$d) if you have not yet; see docs/vps-matrix.md."
}

main() {
  [ $# -eq 2 ] || usage
  [[ $EXTRA_TCP$EXTRA_UDP$BLOCK_TCP$BLOCK_UDP =~ ^[0-9\ ]*$ ]] || { echo "EXTRA_* and BLOCK_* take port numbers only." >&2; exit 2; }
  local pr x b p open
  for pr in TCP UDP; do
    eval "x=\$EXTRA_$pr b=\$BLOCK_$pr"
    open=" 22 80 443 "; [ $pr = UDP ] && open=" 51820 41641 443 "
    for p in $b; do
      case "$open" in *" $p "*) echo "$pr $p is always open; it cannot be blocked." >&2; exit 2 ;; esac
      case " $x " in *" $p "*) echo "Port $p is in both EXTRA_$pr and BLOCK_$pr." >&2; exit 2 ;; esac
    done
  done
  local cmd=$1 name=$2
  valid_name "$name" || { echo "Bad server name: '$name'" >&2; exit 2; }
  case $cmd in
    caddyfile) caddyfile "$name" ;;
    apply) apply "$name" ;;
    survey) survey ;;
    nftrules) nft_rules ;;
    *) usage ;;
  esac
}

# Run only when executed (also as `bash -s`), not when sourced by the tests.
if [ "${BASH_SOURCE[0]:-$0}" = "$0" ]; then main "$@"; fi
