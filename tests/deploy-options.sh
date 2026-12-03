# Checks comin gets restarted after the network returns. Run: scripts/nix.sh sh tests/deploy-options.sh
c=.#nixosConfigurations.indehome.config
r=0
ok() { echo "ok   $1"; }; bad() { echo "FAIL $1"; r=1; }
n=$(nix eval --raw --apply 'l: toString (builtins.length (builtins.filter (s: s.type == "basic" && builtins.match ".*comin-kick.*" (toString s.source) != null) l))' "$c.networking.networkmanager.dispatcherScripts" 2>/dev/null)
[ "$n" = 1 ] && ok dispatcher_hook_installed || bad "dispatcher_hook_installed (found ${n:-none})"
drv=$(nix eval --raw --apply 'p: builtins.concatStringsSep " " (builtins.attrNames (builtins.getContext p))' "$c.systemd.services.connectivity-guard.environment.GUARD_ROLLBACK_CMD" 2>/dev/null)
script=$(nix derivation show $drv 2>/dev/null)
echo "$script" | grep -q 'try-restart --no-block comin.service' && ok rollback_restarts_comin || bad rollback_restarts_comin
exit $r
