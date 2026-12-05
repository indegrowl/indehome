# Radarr (movies) and Sonarr (shows), on the host, not in the `surf` namespace: their own traffic
# is metadata lookups and Recyclarr's fetch of the TRaSH Guides, never a search or a download.
# Searching (Prowlarr) and downloading (qBittorrent) stay inside surf; the apps reach them over
# the namespace bridge at 192.168.15.1 (the host is 192.168.15.5 there, in allowedIngress).
# Web pages at http://192.168.1.5:7878 and :8989, home network only, plus the namespace (Prowlarr
# pushes its indexers to them). Never from the VPS tunnel.
#
# Like Prowlarr (modules/prowlarr.nix), the apps keep their settings in a database Nix can't
# template. radarr-setup.service and sonarr-setup.service (pkgs/arr-setup.py) run after every app
# start and make each match its part of indehome.arrSetup.declaration: the login (`admin`, the
# owner's password), the qBittorrent download client, the root folder, media management and
# naming. Each renders only its own app and keeps its own state file, so the three setups never
# race on one file. Prowlarr's part gains the two "applications" (full sync), so its indexers
# appear in both apps. Each app's setup ends by asking Prowlarr for a sync (ApplicationIndexerSync
# at 192.168.15.1:9696): on the first deploy Prowlarr adds the applications while the apps are
# still migrating, its sync on add fails and it would back off for hours. Prowlarr unreachable
# fails the setup like any other item (retried every 30 s).
#
# Quality rules come from Recyclarr (TRaSH Guides presets): Radarr "HD Bluray + WEB", Sonarr
# "WEB-1080p" with Bluray-1080p allowed too, each with "Language: Not Original" at -10000, plus an
# "Any language" copy of each without it (picked per title for a dub). It runs after the apps
# start, before their setups, and daily at 05:00. A failed sync leaves the apps on the last synced rules (the setups still run);
# it never deletes formats or profiles. Recyclarr 8.8.1 can't set Radarr's profile language: it
# creates both profiles with Original (which would refuse dubs even in "Any language"), so
# radarr-setup sets them to Any (and radarr-profiles.service again after each successful sync, in
# case the profiles appeared later); the "Language: Not Original" format does the filtering.
#
# Files: both apps are in group `media` with UMask 0002, and start only once /srv/media is mounted
# and its folders exist (never on the bare root disk). Imports hardlink from downloads/.
#
# Secrets (secrets.yml): each API key reaches its app through a sops-rendered environment file
# (RADARR__AUTH__APIKEY, SONARR__AUTH__APIKEY), never the Nix store; the setups, Prowlarr and
# Recyclarr read the keys from /run/secrets. The apps' databases are in /var/lib/{radarr,sonarr},
# in the nightly restic backup of /var/lib.
{ config, lib, pkgs, ... }:
let
  prowlarrPort = config.services.prowlarr.settings.server.port;
  qbtPort = config.services.qbittorrent.webuiPort;

  # Per app: its port, its download client's category field, root folder, and the settings that
  # differ between the two.
  apps = {
    radarr = {
      title = "Radarr";
      port = 7878;
      categoryField = "movieCategory";
      category = "movies";
      rootFolder = "/srv/media/movies";
      mediaManagement.autoUnmonitorPreviouslyDownloadedMovies = true;
      naming = {
        renameMovies = true;
        movieFolderFormat = "{Movie Title} ({Release Year})";
      };
      # TRaSH: language custom formats need profile language Any (Recyclarr creates Original).
      extra.qualityProfileLanguages = { "HD Bluray + WEB" = "Any"; "Any language" = "Any"; };
    };
    sonarr = {
      title = "Sonarr";
      port = 8989;
      categoryField = "tvCategory";
      category = "tv";
      rootFolder = "/srv/media/tv";
      mediaManagement.autoUnmonitorPreviouslyDownloadedEpisodes = true;
      naming = {
        renameEpisodes = true;
        standardEpisodeFormat = "{Series Title} - S{season:00}E{episode:00} - {Episode Title} {Quality Full}";
        seasonFolderFormat = "Season {season}";
      };
      extra = { }; # Sonarr profiles have no language
    };
  };

  appOptions = name: {
    apiKeyFile = lib.mkOption {
      type = lib.types.str;
      default = config.sops.secrets."${name}_api_key".path;
      description = "File holding the ${name} API key (32 lowercase hex), read by the setup, Prowlarr and Recyclarr.";
    };
    environmentFile = lib.mkOption {
      type = lib.types.str;
      default = config.sops.templates."${name}.env".path;
      description = "Environment file giving ${name} its API key (${lib.toUpper name}__AUTH__APIKEY=...).";
    };
    passwordFile = lib.mkOption {
      type = lib.types.str;
      default = config.sops.secrets."${name}_password".path;
      description = "File holding the password of the ${name} web login `admin`.";
    };
  };

  # The JSON a setup service runs with: only its own app.
  declarationFile = name: pkgs.writeText "arr-setup-${name}.json"
    (builtins.toJSON { ${name} = config.indehome.arrSetup.declaration.${name}; });

  appConfig = name: a:
    let
      cfg = config.indehome.${name};
      declaration = declarationFile name;
    in
    {
      services.${name} = {
        enable = true;
        openFirewall = false;
        settings = {
          server.port = a.port;
          auth = { method = "Forms"; required = "Enabled"; };
          log = { level = "info"; analyticsEnabled = false; };
          update = { mechanism = "external"; automatically = false; };
        };
        environmentFiles = [ cfg.environmentFile ];
      };
      sops.templates."${name}.env".content = ''
        ${lib.toUpper name}__AUTH__APIKEY=${config.sops.placeholder."${name}_api_key"}
      '';

      users.users.${name}.extraGroups = [ "media" ];

      systemd.services.${name} = {
        wants = [ "media-layout.service" ];
        after = [ "media-layout.service" ];
        unitConfig.RequiresMountsFor = [ "/srv/media" ];
        serviceConfig = {
          MemoryMax = "1G";
          UMask = lib.mkForce "0002";
        };
      };

      indehome.arrSetup.declaration.${name} = {
        url = "http://127.0.0.1:${toString a.port}";
        apiBase = "/api/v3"; # Radarr 7 and Sonarr 5 (whose /api/v5/config/* is 404)
        apiKeyFile = cfg.apiKeyFile;
        login = { username = "admin"; passwordFile = cfg.passwordFile; };
        downloadClients = [{
          name = "qBittorrent";
          implementation = "QBittorrent";
          enable = true;
          priority = 1;
          removeCompletedDownloads = true;
          removeFailedDownloads = true;
          # The category is a label only: qBittorrent saves everything in /srv/media/downloads.
          fields = {
            host = "192.168.15.1";
            port = qbtPort;
            useSsl = false;
            username = "admin";
            ${a.categoryField} = a.category;
          };
          secretFields.password = config.indehome.arr.qbittorrentPasswordFile;
        }];
        rootFolders = [ a.rootFolder ];
        mediaManagement = {
          copyUsingHardlinks = true;
          recycleBin = ""; # it would hold the space the cleanup (step 10) frees
          importExtraFiles = false;
          setPermissionsLinux = false; # group media and UMask 0002 handle them
          minimumFreeSpaceWhenImporting = 10240; # MB
        } // a.mediaManagement;
        inherit (a) naming;
        # Last in each run: Prowlarr's ApplicationIndexerSync, so the indexers reach the app even
        # when Prowlarr's sync on add failed (first deploy: the app was still migrating) and
        # Prowlarr backed off. The host reaches Prowlarr over the bridge (192.168.15.5 is in surf's
        # allowedIngress).
        indexerSync = {
          url = "http://192.168.15.1:${toString prowlarrPort}";
          apiKeyFile = config.indehome.prowlarr.apiKeyFile;
        };
      } // a.extra;

      # As prowlarr-setup, but on the host (reaches the app at 127.0.0.1 and qBittorrent over the
      # bridge), with its own state file.
      systemd.services."${name}-setup" = {
        description = "Apply the declared ${name} setup (login, download client, root folder, files, naming, indexer sync)";
        # After Recyclarr, so the first run already finds its profiles. Wants, not Requires: a
        # failed sync doesn't stop the setup, and a hung one is cut off by its TimeoutStartSec.
        # Recyclarr (oneshot, nothing pulls the setups back in) runs again with each start of
        # this unit, retries included.
        after = [ "${name}.service" "media-layout.service" "recyclarr.service" ];
        wants = [ "media-layout.service" "recyclarr.service" ];
        partOf = [ "${name}.service" ];
        wantedBy = [ "${name}.service" ];
        environment.ARR_SETUP_STATE = "/var/lib/arr-setup-${name}/state.json";
        # A deploy that changes the declaration (or arr-setup.py) re-runs it (RemainAfterExit).
        restartTriggers = [ declaration ];
        # App slow to answer (first-start migrations), or a call failing: tried again 30 s after
        # each failure (each start runs Recyclarr first), at most 20 starts an hour; then the unit
        # stays failed and shows in `systemctl --failed`.
        # RequiresMountsFor: the app checks root folders on the mounted image.
        unitConfig = { StartLimitIntervalSec = "1h"; StartLimitBurst = 20; RequiresMountsFor = [ "/srv/media" ]; };
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
          Restart = "on-failure";
          RestartSec = 30;
          ExecStart = "${pkgs.python3}/bin/python3 ${../pkgs/arr-setup.py} ${declaration}";
          StateDirectory = "arr-setup-${name}";
          StateDirectoryMode = "0700";
          # Root only to read /run/secrets (root-owned, 0400), with no capabilities.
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
        # The key changes in the app (restart) and in Prowlarr's application (its setup re-sends it);
        # the app's own setup restarts with the app (partOf). Recyclarr reads it at its next run.
        "${name}_api_key".restartUnits = [ "${name}.service" "prowlarr-setup.service" ];
        "${name}_password".restartUnits = [ "${name}-setup.service" ];
        qbittorrent_password.restartUnits = [ "${name}-setup.service" ];
      };
    };

  waitForApps = pkgs.writeShellScript "recyclarr-wait-for-apps" ''
    for port in ${toString (lib.mapAttrsToList (_: a: a.port) apps)}; do
      SECONDS=0
      # --max-time: an app that accepts the connection but never answers must not hang this.
      until ${pkgs.curl}/bin/curl -sf --max-time 5 -o /dev/null http://127.0.0.1:$port/ping; do
        if [ "$SECONDS" -ge 300 ]; then
          echo "recyclarr: nothing answers on 127.0.0.1:$port" >&2
          exit 1
        fi
        ${pkgs.coreutils}/bin/sleep 1
      done
    done
  '';

  # Radarr's profile languages only (no login, download client or folders, so it can't race
  # radarr-setup's writes, and no secret state).
  profilesDeclaration = pkgs.writeText "arr-setup-radarr-profiles.json" (builtins.toJSON {
    radarr = {
      inherit (config.indehome.arrSetup.declaration.radarr) url apiBase apiKeyFile qualityProfileLanguages;
    };
  });

  # TRaSH Guides IDs (docs/json in github.com/TRaSH-Guides/Guides, checked 2026-12-04).
  trash = {
    radarr = {
      profile = "d1d67249d3890e49bc12e275d989a7e9"; # HD Bluray + WEB
      notOriginal = "d6e9318c875905d6cfb5bee961afcea9"; # Language: Not Original (Radarr)
    };
    sonarr = {
      profile = "72dae194fc92bf828f32cde7744e51a1"; # WEB-1080p
      notOriginal = "ae575f95ab639ba5d15f663bf019e3e8"; # Language: Not Original (Sonarr's own ID)
      languageGroup = "74aff4168620ed49dcc67e92b2c2a5b4"; # [Optional] Language Profiles
    };
  };

  # Sonarr's WEB-1080p preset with Bluray-1080p allowed too (owner, 2026-12-05: older shows
  # only reach 1080p on BluRay). The preset's list and order, Bluray-1080p moved to the top;
  # the cutoff stays WEB 1080p, so either one is good enough and a season is never downloaded
  # again only to swap WEB for BluRay. x265, remux and upscales stay out (formats and list).
  sonarrQualityOverride = {
    upgrade = { allowed = true; until_quality = "WEB 1080p"; };
    qualities = [
      { name = "Bluray-1080p"; }
      { name = "WEB 1080p"; qualities = [ "WEBRip-1080p" "WEBDL-1080p" ]; }
    ] ++ map (name: { inherit name; enabled = false; }) [
      "Bluray-2160p Remux" "Bluray-2160p"
    ] ++ [
      { name = "WEB 2160p"; qualities = [ "WEBRip-2160p" "WEBDL-2160p" ]; enabled = false; }
    ] ++ map (name: { inherit name; enabled = false; }) [
      "HDTV-2160p" "Bluray-1080p Remux" "Bluray-720p"
    ] ++ [
      { name = "WEB 720p"; qualities = [ "WEBRip-720p" "WEBDL-720p" ]; enabled = false; }
    ] ++ map (name: { inherit name; enabled = false; }) [
      "Raw-HD" "HDTV-1080p" "HDTV-720p" "Bluray-576p" "Bluray-480p" "DVD"
    ] ++ [
      { name = "WEB 480p"; qualities = [ "WEBRip-480p" "WEBDL-480p" ]; enabled = false; }
    ] ++ map (name: { inherit name; enabled = false; }) [ "SDTV" "Unknown" ];
  };
in
{
  options.indehome = {
    radarr = appOptions "radarr";
    sonarr = appOptions "sonarr";
    arr.qbittorrentPasswordFile = lib.mkOption {
      type = lib.types.str;
      default = config.sops.secrets.qbittorrent_password.path;
      description = "File holding qBittorrent's web UI password (login `admin`), used by both download clients.";
    };
  };

  config = lib.mkMerge [
    (appConfig "radarr" apps.radarr)
    (appConfig "sonarr" apps.sonarr)
    {
      # Prowlarr's applications (full sync: Prowlarr adds and updates the indexers in both apps).
      # Defined once here: the declaration's lists don't merge across definitions.
      indehome.arrSetup.declaration.prowlarr.applications = lib.mapAttrsToList (name: a: {
        name = a.title;
        implementation = a.title;
        syncLevel = "fullSync";
        fields = {
          prowlarrUrl = "http://192.168.15.1:${toString prowlarrPort}";
          baseUrl = "http://192.168.15.5:${toString a.port}";
        };
        secretFields.apiKey = config.indehome.${name}.apiKeyFile;
        tags = [ ];
      }) apps;

      # Prowlarr (in surf) pushes its indexers to the apps at the bridge address. The namespace's
      # kill switch drops every new connection out of the veth except to allowedEgress (nothing
      # else is exempted, and traffic to the host's own address is not masqueraded: the firewall
      # rule below still sees 192.168.15.1).
      vpnNamespaces.surf.allowedEgress = [ "192.168.15.5" ];

      networking.firewall.extraInputRules = ''
        ip saddr 192.168.1.0/24 tcp dport { 7878, 8989 } accept
        iifname "surf-br" ip saddr 192.168.15.1 tcp dport { 7878, 8989 } accept
      '';

      # Recyclarr 8 (guide-backed profiles): a profile `trash_id` brings the guide's qualities, its
      # custom formats and scores, and its default custom format groups (unwanted formats, x265 at
      # 1080p, ...). The same trash_id twice gives a named variant ("Any language").
      services.recyclarr = {
        enable = true;
        schedule = "*-*-* 05:00:00"; # after the 03:00 backup and the 04:00 music upload
        configuration = {
          radarr.radarr = {
            base_url = "http://127.0.0.1:7878";
            api_key._secret = config.indehome.radarr.apiKeyFile;
            delete_old_custom_formats = false;
            quality_definition.type = "movie";
            # Recyclarr 8.8.1 has no `language` key: it creates both profiles with language
            # Original and never changes it after. Radarr's profile language Any is not set here.
            quality_profiles = [
              { trash_id = trash.radarr.profile; name = "HD Bluray + WEB"; }
              { trash_id = trash.radarr.profile; name = "Any language"; }
            ];
            custom_formats = [{
              trash_ids = [ trash.radarr.notOriginal ];
              assign_scores_to = [{ name = "HD Bluray + WEB"; score = -10000; }];
            }];
          };
          sonarr.sonarr = {
            base_url = "http://127.0.0.1:8989";
            api_key._secret = config.indehome.sonarr.apiKeyFile;
            delete_old_custom_formats = false;
            quality_definition.type = "series";
            quality_profiles = [
              ({ trash_id = trash.sonarr.profile; name = "WEB-1080p"; } // sonarrQualityOverride)
              ({ trash_id = trash.sonarr.profile; name = "Any language"; } // sonarrQualityOverride)
            ];
            # For WEB-1080p this default group's only default format is "Language: Not Original",
            # and a default group goes to every variant: skipped, and the format added to WEB-1080p
            # alone below.
            custom_format_groups.skip = [ trash.sonarr.languageGroup ];
            custom_formats = [{
              trash_ids = [ trash.sonarr.notOriginal ];
              assign_scores_to = [{ name = "WEB-1080p"; score = -10000; }];
            }];
          };
        };
      };

      # Order: apps -> Recyclarr -> setups (the setups want it, see above). The apps' API keys come
      # from their environment files, so Recyclarr needs nothing from the setups. A failed sync
      # (GitHub down, a guide change) shows in `systemctl --failed` and nothing else stops.
      systemd.services.recyclarr = {
        after = [ "radarr.service" "sonarr.service" "network-online.target" ];
        wants = [ "network-online.target" ];
        # A sync that created the profiles after radarr-setup ran (its first sync failed, the
        # 05:00 one worked) still gets Radarr's profile languages fixed.
        unitConfig.OnSuccess = [ "radarr-profiles.service" ];
        serviceConfig = {
          MemoryMax = "512M";
          # The apps count as started at once (Type simple) and may still be migrating: wait for
          # them to answer, up to 5 min each, rather than fail on a refused connection.
          ExecStartPre = [ "${waitForApps}" ];
          # Oneshot has no start timeout by default; the setups wait for this unit, so a hung
          # app or a stalled GitHub fetch must end (2 x 5 min wait + the sync).
          TimeoutStartSec = "15min";
        };
      };

      # Started only by Recyclarr's OnSuccess. It wants nothing (never Recyclarr: no loop) and is
      # not RemainAfterExit, so every successful sync runs it again.
      systemd.services.radarr-profiles = {
        description = "Set Radarr's quality profile languages after a Recyclarr sync";
        after = [ "radarr.service" ];
        restartIfChanged = false;
        environment.ARR_SETUP_STATE = "/run/arr-setup-radarr-profiles/state.json"; # never written
        serviceConfig = {
          Type = "oneshot";
          ExecStart = "${pkgs.python3}/bin/python3 ${../pkgs/arr-setup.py} ${profilesDeclaration}";
          RuntimeDirectory = "arr-setup-radarr-profiles";
          RuntimeDirectoryMode = "0700";
          # Root only to read the API key in /run/secrets, with no capabilities.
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
    }
  ];
}
