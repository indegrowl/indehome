# Checks the declared Wi-Fi profile pins the laptop's address. Run: scripts/nix.sh sh tests/network-options.sh
c=.#nixosConfigurations.indehome.config.networking.networkmanager.ensureProfiles.profiles.indehome-wifi.ipv4
r=0
chk() { v=$(nix eval --json "$c.$1" 2>/dev/null || echo MISSING); if [ "$v" = "$2" ]; then echo "ok   ipv4.$1"; else echo "FAIL ipv4.$1 = $v (want $2)"; r=1; fi; }
chk method '"manual"'
chk address1 '"192.168.1.5/24,192.168.1.1"'
chk dns '"192.168.1.1;1.1.1.1;"'
exit $r
