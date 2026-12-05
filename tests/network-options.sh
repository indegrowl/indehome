# Checks the declared Wi-Fi profile pins the laptop's address and that names resolve over
# DNS-over-TLS, not the router's DNS. Run: scripts/nix.sh sh tests/network-options.sh
cfg=.#nixosConfigurations.indehome.config
c=$cfg.networking.networkmanager.ensureProfiles.profiles.indehome-wifi
r=0
chk() { v=$(nix eval --json "$cfg.$1" 2>/dev/null || echo MISSING); if [ "$v" = "$2" ]; then echo "ok   $1"; else echo "FAIL $1 = $v (want $2)"; r=1; fi; }
chk networking.networkmanager.ensureProfiles.profiles.indehome-wifi.ipv4.method '"manual"'
chk networking.networkmanager.ensureProfiles.profiles.indehome-wifi.ipv4.address1 '"192.168.1.5/24,192.168.1.1"'
# The router's DNS is not used: no DNS in the profile, automatic DNS ignored on both families.
chk networking.networkmanager.ensureProfiles.profiles.indehome-wifi.ipv4.dns MISSING
chk networking.networkmanager.ensureProfiles.profiles.indehome-wifi.ipv4.ignore-auto-dns true
chk networking.networkmanager.ensureProfiles.profiles.indehome-wifi.ipv6.ignore-auto-dns true
chk networking.networkmanager.dns '"systemd-resolved"'
chk services.resolved.enable true
# Strict DNS-over-TLS, exactly three servers, no fallback servers.
chk services.resolved.settings.Resolve.DNSOverTLS '"yes"'
chk services.resolved.settings.Resolve.DNS '["1.1.1.1#cloudflare-dns.com","1.0.0.1#cloudflare-dns.com","9.9.9.9#dns.quad9.net"]'
chk services.resolved.settings.Resolve.FallbackDNS '[]'
# What resolved actually reads: the rendered resolved.conf.
rc=$(nix build --no-link --print-out-paths "$cfg.environment.etc.\"systemd/resolved.conf\".source" 2>/dev/null)
if [ -n "$rc" ] && grep -qx 'DNSOverTLS=yes' "$rc" && grep -qx 'FallbackDNS=' "$rc" \
   && grep -qx 'DNS=1.1.1.1#cloudflare-dns.com 1.0.0.1#cloudflare-dns.com 9.9.9.9#dns.quad9.net' "$rc"; then
  echo "ok   resolved.conf has DNSOverTLS=yes, the three servers, empty FallbackDNS"
else
  echo "FAIL resolved.conf: $(cat "$rc" 2>/dev/null | tr '\n' ' ')"; r=1
fi
exit $r
