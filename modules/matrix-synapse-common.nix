# Synapse's settings and database, shared by the laptop (modules/matrix.nix) and the desktop's
# build VM (modules/matrix-build.nix), so the room the import builds runs on exactly the Synapse
# the laptop runs. Each importer adds its own runtime file (server_name and friends), memory cap
# and differences; nothing host-specific belongs here.
{ ... }:
{
  services.matrix-synapse = {
    enable = true;
    settings = {
      server_name = "unset.invalid"; # stand-in: the real name comes from the runtime file
      enable_registration = false;
      federation_domain_whitelist = [ ];
      url_preview_enabled = false;
      max_upload_size = "512M";
      presence.enabled = true;
      database.name = "psycopg2";
      listeners = [{
        port = 8008;
        bind_addresses = [ "0.0.0.0" ];
        type = "http";
        tls = false;
        x_forwarded = true;
        resources = [{ names = [ "client" ]; compress = true; }];
      }];
    };
  };

  # Synapse's database. C collation from modules/postgres.nix.
  services.postgresql = {
    ensureDatabases = [ "matrix-synapse" ];
    ensureUsers = [{ name = "matrix-synapse"; ensureDBOwnership = true; }];
  };
}
