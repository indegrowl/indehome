# Prowlarr (indexer manager) and FlareSolverr (gets past Cloudflare checks for it), both inside the
# `surf` namespace (modules/surfshark.nix): every search leaves through Surfshark only.
# Web page at http://192.168.1.5:9696 (host port 9696 -> namespace 9696), home network and the
# namespace bridge (192.168.15.5: Radarr/Sonarr on the host reach it at 192.168.15.1:9696) only.
# FlareSolverr listens on 8191 inside the namespace and is not mapped: only Prowlarr reaches it,
# at http://127.0.0.1:8191/.
#
# Prowlarr keeps indexers, tags, proxies and its login in its own database, which Nix can't
# template. So prowlarr-setup.service (pkgs/arr-setup.py) runs after every Prowlarr start and
# makes it match indehome.arrSetup.declaration: the login (`admin`, the owner's password), the
# FlareSolverr proxy with tag `flaresolverr`, six indexers, and the Radarr and Sonarr applications
# (declared in modules/arr.nix). It only creates or corrects what is declared; indexers added by
# hand in the web page are left alone, and nothing is ever deleted.
#
# Secrets (secrets.yml): the API key reaches Prowlarr through an environment file rendered by sops
# (PROWLARR__AUTH__APIKEY), never the Nix store; the setup service reads the API key, the login
# password and the RuTracker login from /run/secrets (the declaration holds only their paths).
# Prowlarr's database (with the RuTracker password) is in /var/lib/private/prowlarr, in the nightly
# restic backup of /var/lib (encrypted).
{ config, lib, pkgs, ... }:
let
  cfg = config.indehome.prowlarr;
  port = config.services.prowlarr.settings.server.port;

  declaration = pkgs.writeText "arr-setup.json"
    (builtins.toJSON { inherit (config.indehome.arrSetup.declaration) prowlarr; });

  # Common to every declared indexer (Global Constraints of the step 3 plan).
  indexer = { name, implementation, definitionFile ? null, fields ? { }, secretFields ? { }, tags ? [ ] }: {
    inherit name implementation definitionFile secretFields tags;
    enable = true;
    redirect = false;
    priority = 25;
    appProfileId = 1;
    fields = {
      "baseSettings.limitsUnit" = 0;
      "torrentBaseSettings.preferMagnetUrl" = false;
    } // fields;
  };
in
{
  options.indehome.prowlarr = {
    apiKeyFile = lib.mkOption {
      type = lib.types.str;
      default = config.sops.secrets.prowlarr_api_key.path;
      description = "File holding Prowlarr's API key (32 lowercase hex), read by the setup service.";
    };
    environmentFile = lib.mkOption {
      type = lib.types.str;
      default = config.sops.templates."prowlarr.env".path;
      description = "Environment file giving Prowlarr its API key (PROWLARR__AUTH__APIKEY=...).";
    };
    passwordFile = lib.mkOption {
      type = lib.types.str;
      default = config.sops.secrets.prowlarr_password.path;
      description = "File holding the password of the web login `admin`.";
    };
    rutrackerUsernameFile = lib.mkOption {
      type = lib.types.str;
      default = config.sops.secrets.rutracker_username.path;
      description = "File holding the RuTracker username.";
    };
    rutrackerPasswordFile = lib.mkOption {
      type = lib.types.str;
      default = config.sops.secrets.rutracker_password.path;
      description = "File holding the RuTracker password.";
    };
  };

  options.indehome.arrSetup.declaration = lib.mkOption {
    type = lib.types.attrsOf lib.types.anything;
    default = { };
    description = ''
      What pkgs/arr-setup.py applies, keyed by app (`prowlarr`, `radarr`, `sonarr`); modules add
      to it (modules/arr.nix adds Prowlarr's `applications`). Each setup service renders only its
      own app. Secrets appear only as file paths. Rendered to JSON in the Nix store.
    '';
  };

  config = {
    services.prowlarr = {
      enable = true;
      settings = {
        server.port = 9696;
        auth = { method = "Forms"; required = "Enabled"; };
        log = { level = "info"; analyticsEnabled = false; };
        update = { mechanism = "external"; automatically = false; };
      };
      environmentFiles = [ cfg.environmentFile ];
    };
    sops.templates."prowlarr.env".content = ''
      PROWLARR__AUTH__APIKEY=${config.sops.placeholder.prowlarr_api_key}
    '';

    services.flaresolverr = {
      enable = true;
      port = 8191;
    };

    # As qBittorrent (modules/qbittorrent.nix): VPN-Confinement binds both to surf.service, so they
    # stop with it, and surf starts them again once it is up (keeps surf's 30 s retry delay).
    systemd.services.surf.serviceConfig.ExecStartPost = [
      "-${config.systemd.package}/bin/systemctl start --no-block prowlarr.service flaresolverr.service"
    ];

    systemd.services.prowlarr = {
      vpnConfinement = { enable = true; vpnNamespace = "surf"; };
      serviceConfig.MemoryMax = "768M";
    };
    systemd.services.flaresolverr = {
      vpnConfinement = { enable = true; vpnNamespace = "surf"; };
      serviceConfig.MemoryMax = "1G";
    };

    vpnNamespaces.surf.portMappings = [{ from = port; to = port; }];
    # The bridge address: Radarr and Sonarr on the host (steps 4/5).
    indehome.surfshark.allowedIngress = [ "192.168.15.5" ];

    indehome.arrSetup.declaration.prowlarr = {
      url = "http://127.0.0.1:${toString port}";
      apiKeyFile = cfg.apiKeyFile;
      login = { username = "admin"; passwordFile = cfg.passwordFile; };
      tags = [ "flaresolverr" ];
      proxies = [{
        name = "FlareSolverr";
        implementation = "FlareSolverr";
        fields = { host = "http://127.0.0.1:${toString config.services.flaresolverr.port}/"; requestTimeout = 60; };
        tags = [ "flaresolverr" ];
      }];
      indexers = [
        (indexer {
          name = "1337x";
          implementation = "Cardigann";
          definitionFile = "1337x";
          fields = { uploader = ""; sort = 2; type = 1; primarydownloadlink = 1; fallbackdownloadlink = 0; disablesort = false; };
          tags = [ "flaresolverr" ];
        })
        (indexer {
          name = "The Pirate Bay";
          implementation = "Cardigann";
          definitionFile = "thepiratebay";
          # top100 1 (Movies/TV): its list backs the keyword-less test searches; "All" (6) held no
          # TV, so Sonarr refused the indexer.
          fields = { apiurl = "apibay.org"; top100 = 1; uploader = ""; };
        })
        (indexer {
          name = "YTS";
          implementation = "Cardigann";
          definitionFile = "yts";
          fields = { apiurl = "movies-api.accel.li"; };
        })
        (indexer {
          name = "Nyaa";
          implementation = "Cardigann";
          definitionFile = "nyaasi";
          fields = {
            prefer_magnet_links = true;
            sonarr_compatibility = false;
            strip_s01 = false;
            radarr_compatibility = false;
            filter-id = 0;
            cat-id = 0;
            sort = 0;
            type = 1;
          };
        })
        (indexer {
          name = "EZTV";
          implementation = "Cardigann";
          definitionFile = "eztv";
          tags = [ "flaresolverr" ];
        })
        (indexer {
          name = "RuTracker";
          implementation = "RuTracker";
          fields = {
            baseUrl = "https://rutracker.org/";
            russianLetters = false;
            useMagnetLinks = false;
            addRussianToTitle = false;
            moveFirstTagsToEndOfReleaseTitle = false;
            moveAllTagsToEndOfReleaseTitle = false;
          };
          secretFields = { username = cfg.rutrackerUsernameFile; password = cfg.rutrackerPasswordFile; };
          tags = [ "flaresolverr" ];
        })
      ];
    };

    # Runs after every Prowlarr start (and restarts with it), inside the namespace to reach
    # 127.0.0.1:9696. Root, to read /run/secrets; the system is read-only to it but its state dir.
    systemd.services.prowlarr-setup = {
      description = "Apply the declared Prowlarr setup (login, proxy, indexers, applications)";
      after = [ "prowlarr.service" ];
      partOf = [ "prowlarr.service" ];
      wantedBy = [ "prowlarr.service" ];
      vpnConfinement = { enable = true; vpnNamespace = "surf"; };
      # A deploy that changes the declaration (or arr-setup.py) re-runs it: switch-to-configuration
      # restarts only active units, hence RemainAfterExit.
      restartTriggers = [ declaration ];
      # Prowlarr slow to answer, or a call failing: tried again every 30 s, for about 10 min
      # (20 starts an hour); then the unit stays failed and shows in `systemctl --failed`.
      unitConfig = { StartLimitIntervalSec = "1h"; StartLimitBurst = 20; };
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        Restart = "on-failure";
        RestartSec = 30;
        ExecStart = "${pkgs.python3}/bin/python3 ${../pkgs/arr-setup.py} ${declaration}";
        StateDirectory = "arr-setup";
        StateDirectoryMode = "0700";
        # Root only to read /run/secrets (root-owned, 0400), with no capabilities: inside surf,
        # CAP_NET_ADMIN could otherwise change the namespace's kill switch.
        CapabilityBoundingSet = "";
        ProtectSystem = "strict";
        ProtectHome = true;
        PrivateTmp = true;
        PrivateDevices = true;
        NoNewPrivileges = true;
        ProtectKernelTunables = true;
        ProtectKernelModules = true;
        ProtectKernelLogs = true;
        RestrictAddressFamilies = [ "AF_INET" "AF_INET6" "AF_UNIX" ];
        SystemCallFilter = "@system-service";
        LockPersonality = true;
        MemoryDenyWriteExecute = true;
      };
    };

    sops.secrets = {
      prowlarr_api_key.restartUnits = [ "prowlarr.service" ];
      prowlarr_password.restartUnits = [ "prowlarr-setup.service" ];
      rutracker_username.restartUnits = [ "prowlarr-setup.service" ];
      rutracker_password.restartUnits = [ "prowlarr-setup.service" ];
    };
  };
}
