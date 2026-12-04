# The one shared Postgres instance (Synapse and Matrix Authentication Service use it).
# Pinned to a major version so a nixpkgs bump never silently needs a cluster upgrade, and
# initialised with C collation (Synapse refuses other collations). Capped small: this is a laptop.
# modules/backup.nix dumps the databases listed in indehome.postgres.dumpDatabases before each backup.
{ lib, pkgs, ... }:
{
  options.indehome.postgres.dumpDatabases = lib.mkOption {
    type = lib.types.listOf lib.types.str;
    default = [ ];
    description = "Databases dumped to /var/lib/db-dumps before the nightly backup.";
  };

  config = {
    services.postgresql = {
      enable = true;
      package = pkgs.postgresql_18;
      initdbArgs = [ "--locale=C" "--encoding=UTF8" ];
    };
    systemd.services.postgresql.serviceConfig.MemoryMax = "384M";
  };
}
