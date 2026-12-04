# Checks that modules/postgres.nix sets up the shared Postgres as the spec says. Run: scripts/nix.sh sh tests/postgres-options.sh
c=.#nixosConfigurations.indehome.config
r=0
chk() { v=$(nix eval --json "$c.$1" 2>/dev/null || echo MISSING); if [ "$v" = "$2" ]; then echo "ok   $1"; else echo "FAIL $1 = $v (want $2)"; r=1; fi; }
has() { if nix eval --json "$c.$1" 2>/dev/null | grep -qF "$2"; then echo "ok   $1 has $2"; else echo "FAIL $1 lacks $2"; r=1; fi; }
has services.postgresql.package.version '"18.'
chk services.postgresql.enable true
chk services.postgresql.initdbArgs '["--locale=C","--encoding=UTF8"]'
chk systemd.services.postgresql.serviceConfig.MemoryMax '"384M"'
chk indehome.postgres.dumpDatabases '["matrix-synapse","matrix-authentication-service"]'  # from modules/matrix.nix
exit $r
