# Checks that the tunnel endpoint survives unit restarts and secret edits. Run: scripts/nix.sh sh tests/wireguard-options.sh
c=.#nixosConfigurations.indehome.config
r=0
has() { if nix eval --json "$c.$1" 2>/dev/null | grep -qF "$2"; then echo "ok   $1 has $2"; else echo "FAIL $1 lacks $2"; r=1; fi; }
has systemd.services.wg-endpoint.partOf wireguard-wg0-peer-vps.service
has systemd.services.wg-endpoint.wantedBy wireguard-wg0-peer-vps.service
has systemd.services.wg-endpoint.after wireguard-wg0-peer-vps.service
has sops.secrets.wg_endpoint.restartUnits wg-endpoint.service
has sops.secrets.wifi_ssid.restartUnits NetworkManager-ensure-profiles.service
has sops.secrets.wifi_psk.restartUnits NetworkManager-ensure-profiles.service
exit $r
