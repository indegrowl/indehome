# Radarr (movies) and Sonarr (shows), on the host, not in the `surf` namespace: their own traffic
# is metadata lookups and Recyclarr's fetch of the TRaSH Guides, never a search or a download.
# Prowlarr (searching) is on the host too (modules/prowlarr.nix), so the three talk over
# 127.0.0.1. Only downloading (qBittorrent) stays inside surf; the apps reach it over the
# namespace bridge at 192.168.15.1 (the host is 192.168.15.5 there, in allowedIngress).
# Web pages at http://192.168.1.5:7878 and :8989, home network only. Never from the VPS tunnel.
#
# Like Prowlarr (modules/prowlarr.nix), the apps keep their settings in a database Nix can't
# template. radarr-setup.service and sonarr-setup.service (pkgs/arr-setup.py) run after every app
# start and make each match its part of indehome.arrSetup.declaration: the login (`admin`, the
# owner's password), the qBittorrent download client, the root folder, media management and
# naming. Each renders only its own app and keeps its own state file, so the three setups never
# race on one file. Prowlarr's part gains the two "applications" (full sync), so its indexers
# appear in both apps. Each app's setup ends by asking Prowlarr for a sync (ApplicationIndexerSync
# at 127.0.0.1:9696): on the first deploy Prowlarr adds the applications while the apps are
# still migrating, its sync on add fails and it would back off for hours. Prowlarr unreachable
# fails the setup like any other item (retried every 30 s).
#
# Quality rules come from Recyclarr: TRaSH's presets (Radarr "HD Bluray + WEB", Sonarr
# "WEB-1080p") loosened, plus our own language and resolution formats; three profiles per app,
# picked per title: "Original" (default), "Hindi" and "English" (see `profiles` below). It runs
# after the apps start, before their setups, daily at 05:00, and at once when a deploy changes
# its configuration. A failed sync leaves the apps on the last synced rules (the setups still
# run); it never deletes formats or profiles. Recyclarr 8.8.1 can't set Radarr's profile
# language: it creates the profiles with Original (which would refuse dubs), so radarr-setup
# sets them to Any (and radarr-profiles.service again after each successful sync, in case the
# profiles appeared later); the formats do the language choice.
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
      extra.qualityProfileLanguages = lib.genAttrs profileNames (_: "Any");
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
          # Otherwise a PROPER/REPACK ranks above the format score: an original's repack would
          # replace a dub, and a dub could never replace a repack. The presets score repacks.
          downloadPropersAndRepacks = "doNotPrefer";
        } // a.mediaManagement;
        inherit (a) naming;
        # Last in each run: Prowlarr's ApplicationIndexerSync, so the indexers reach the app even
        # when Prowlarr's sync on add failed (first deploy: the app was still migrating) and
        # Prowlarr backed off. Prowlarr is on the host.
        indexerSync = {
          url = "http://127.0.0.1:${toString prowlarrPort}";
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
      brDisk = "ed38b889b31be83fda192888e2286d83"; # BR-DISK (Radarr)
      extras = "0a3f082873eb454bde444150b70253cc"; # Extras (Radarr)
      threeD = "b8cd450cbfa689c0259a01d9e29ba3d6"; # 3D (Radarr; Sonarr has none)
    };
    sonarr = {
      profile = "72dae194fc92bf828f32cde7744e51a1"; # WEB-1080p
      notOriginal = "ae575f95ab639ba5d15f663bf019e3e8"; # Language: Not Original (Sonarr's own ID)
      languageGroup = "74aff4168620ed49dcc67e92b2c2a5b4"; # [Optional] Language Profiles
      brDisk = "85c61753df5da1fb2aab6f2a47426b09"; # BR-DISK (Sonarr's own ID)
      extras = "fbcb31d8dabd2a319072b84fc0b7249c"; # Extras (Sonarr's own ID)
    };
  };

  # Quality rules (owner, 2026-12-05): "we don't ban anything, we download anyways (even bad
  # quality) and keep looking for better ones", max 1080p; then the language options. Profiles:
  #   Original (default): original language only (a dub never; the title waits), any quality up
  #     to 1080p, best first: quality ranks first in Radarr and Sonarr, then format score.
  #   Hindi / English: that dub first at any quality, else the original; other languages never.
  #     The qualities up to 1080p are one group, so the format score decides, in layers that
  #     each outweigh everything below: the language (`langScore`), then resolution (40000 a
  #     step, more than three of the presets' -10000s together: a Hindi x265 1080p beats a Hindi
  #     x264 720p), then the presets' own scores (tiers, x265, repacks, ...).
  # Formats rank but don't refuse (minimum score `floor`, below any sum of the presets' -10000s)
  # except the ones scored `ban`: BR-DISK (a disc image Jellyfin can't play), Extras and 3D (not
  # the film itself), and in each profile the languages it excludes. 2160p is never allowed.
  # Remuxes and Raw-HD (30-60 GB a title) rank below everything but the pre-release qualities.
  # The presets' minimum sizes are 0.
  floor = -5000000;
  ban = -10000000; # below `floor` even with every positive score added
  langScore = 500000;
  resolutionScore = { "1080" = 120000; "720" = 80000; "576" = 40000; "480" = 40000; };
  profileNames = [ "Original" "Hindi" "English" ];
  off = name: { inherit name; enabled = false; };
  web = r: { name = "WEB ${r}"; qualities = [ "WEBRip-${r}" "WEBDL-${r}" ]; };
  on = name: { inherit name; };
  minSizeZero = map (name: { inherit name; min = 0; });

  # Our own formats (Recyclarr loads them from a local provider; see recyclarrSettings).
  # Language IDs differ: Hindi is 26 in Radarr and 27 in Sonarr; English 1, Original -2.
  language = { negate ? false }: name: value: {
    inherit name;
    implementation = "LanguageSpecification";
    inherit negate;
    required = true;
    fields.value = value;
  };
  ownFormats = hindi: [
    { trash_id = "indehome-audio-hindi"; name = "Audio: Hindi"; specifications = [ (language { } "Hindi" hindi) ]; }
    { trash_id = "indehome-audio-english"; name = "Audio: English"; specifications = [ (language { } "English" 1) ]; }
    {
      trash_id = "indehome-not-hindi-or-original";
      name = "Language: Not Hindi or Original";
      specifications = [ (language { negate = true; } "Not Hindi" hindi) (language { negate = true; } "Not Original" (-2)) ];
    }
    {
      trash_id = "indehome-not-english-or-original";
      name = "Language: Not English or Original";
      specifications = [ (language { negate = true; } "Not English" 1) (language { negate = true; } "Not Original" (-2)) ];
    }
  ] ++ map (r: {
    trash_id = "indehome-resolution-${toString r}p";
    name = "Resolution: ${toString r}p";
    specifications = [{ name = "${toString r}p"; implementation = "ResolutionSpecification"; negate = false; required = true; fields.value = r; }];
  }) [ 1080 720 576 480 ];
  formatDir = app: hindi: pkgs.linkFarm "recyclarr-formats-${app}" (map (f: {
    name = "${f.trash_id}.json";
    path = pkgs.writeText "${f.trash_id}.json" (builtins.toJSON (f // { includeCustomFormatWhenRenaming = false; }));
  }) (ownFormats hindi));
  recyclarrSettings = pkgs.writeText "recyclarr-settings.yml" (builtins.toJSON {
    resource_providers = config.indehome.recyclarr.extraResourceProviders ++ [
      { name = "indehome-radarr"; type = "custom-formats"; path = "${formatDir "radarr" 26}"; service = "radarr"; }
      { name = "indehome-sonarr"; type = "custom-formats"; path = "${formatDir "sonarr" 27}"; service = "sonarr"; }
    ];
  });

  # Quality lists, highest first (Recyclarr's order). On top: the single qualities for
  # Original, one group for the dub profiles.
  radarrQualities = { grouped }: (if grouped then [{
    name = "Up to 1080p";
    qualities = [
      "Bluray-1080p" "WEBRip-1080p" "WEBDL-1080p" "HDTV-1080p" "Bluray-720p" "WEBRip-720p"
      "WEBDL-720p" "HDTV-720p" "Bluray-576p" "Bluray-480p" "WEBRip-480p" "WEBDL-480p" "DVD-R"
      "DVD" "SDTV"
    ];
  }] else [
    (on "Bluray-1080p") (web "1080p") (on "HDTV-1080p") (on "Bluray-720p") (web "720p")
    (on "HDTV-720p") (on "Bluray-576p") (on "Bluray-480p") (web "480p") (on "DVD-R") (on "DVD")
    (on "SDTV")
  ]) ++ map on [
    "Remux-1080p" "Raw-HD" "DVDSCR" "REGIONAL" "TELECINE" "TELESYNC" "CAM" "WORKPRINT" "Unknown"
  ] ++ [
    (off "BR-DISK") (off "Remux-2160p") (off "Bluray-2160p") (web "2160p" // { enabled = false; })
    (off "HDTV-2160p")
  ];
  sonarrQualities = { grouped }: (if grouped then [{
    name = "Up to 1080p";
    qualities = [
      "Bluray-1080p" "WEBRip-1080p" "WEBDL-1080p" "HDTV-1080p" "Bluray-720p" "WEBRip-720p"
      "WEBDL-720p" "HDTV-720p" "Bluray-576p" "Bluray-480p" "WEBRip-480p" "WEBDL-480p" "DVD"
      "SDTV"
    ];
  }] else [
    (on "Bluray-1080p") (web "1080p") (on "HDTV-1080p") (on "Bluray-720p") (web "720p")
    (on "HDTV-720p") (on "Bluray-576p") (on "Bluray-480p") (web "480p") (on "DVD") (on "SDTV")
  ]) ++ map on [ "Bluray-1080p Remux" "Raw-HD" "Unknown" ] ++ [
    (off "Bluray-2160p Remux") (off "Bluray-2160p") (web "2160p" // { enabled = false; })
    (off "HDTV-2160p")
  ];

  # Original keeps the presets' cutoffs (Radarr Bluray-1080p; Sonarr WEB 1080p, so a season is
  # not fetched again for a BluRay unless that also scores higher) and their 10000 score cap.
  # The dub profiles' cutoff is the group; they upgrade by score until a 1080p dub with no
  # penalty format (langScore + 120000).
  profile = app: name: let grouped = name != "Original"; in {
    trash_id = trash.${app}.profile;
    inherit name;
    min_format_score = floor;
    upgrade = if grouped
      then { allowed = true; until_quality = "Up to 1080p"; until_score = langScore + resolutionScore."1080"; }
      else { allowed = true; until_quality = if app == "radarr" then "Bluray-1080p" else "WEB 1080p"; };
    qualities = (if app == "radarr" then radarrQualities else sonarrQualities) { inherit grouped; };
  } // lib.optionalAttrs (app == "sonarr") {
    # Sonarr 5 keeps sizes per profile, so the minimum sizes go here, not on the instance.
    quality_definition = {
      type = "series";
      # Only the guide's qualities can be named here; Sonarr's own 2 MB/min for the SD ones
      # stays (about 90 MB an episode, below any real release).
      qualities = minSizeZero [
        "HDTV-720p" "WEBRip-720p" "WEBDL-720p" "Bluray-720p" "HDTV-1080p" "WEBRip-1080p"
        "WEBDL-1080p" "Bluray-1080p" "Bluray-1080p Remux"
      ];
    };
  };

  # Recyclarr custom_formats from { ids = [ trash_id ... ]; scores = { profile = score; }; }.
  scoreList = map ({ ids, scores }: {
    trash_ids = ids;
    assign_scores_to = lib.mapAttrsToList (name: score: { inherit name score; }) scores;
  });
  everywhere = score: lib.genAttrs profileNames (_: score);
  customFormats = app: scoreList ([
    { ids = [ trash.${app}.notOriginal ]; scores = { Original = ban; }; }
    { ids = [ trash.${app}.brDisk trash.${app}.extras ] ++ lib.optional (app == "radarr") trash.radarr.threeD;
      scores = everywhere ban; }
    { ids = [ "indehome-audio-hindi" ]; scores = { Hindi = langScore; }; }
    { ids = [ "indehome-audio-english" ]; scores = { English = langScore; }; }
    { ids = [ "indehome-not-hindi-or-original" ]; scores = { Hindi = ban; }; }
    { ids = [ "indehome-not-english-or-original" ]; scores = { English = ban; }; }
  ] ++ map (r: {
    ids = [ "indehome-resolution-${r}p" ];
    scores = { Hindi = resolutionScore.${r}; English = resolutionScore.${r}; };
  }) [ "1080" "720" "576" "480" ]);
in
{
  options.indehome = {
    recyclarr.extraResourceProviders = lib.mkOption {
      type = lib.types.listOf (lib.types.attrsOf lib.types.anything);
      default = [ ];
      description = "Recyclarr resource providers before our own formats (the VM test's pinned guides).";
    };
    # Read-only, for the option checks.
    recyclarr.settingsFile = lib.mkOption { internal = true; readOnly = true; default = recyclarrSettings; };
    recyclarr.ownFormats = lib.mkOption {
      internal = true;
      readOnly = true;
      default = { radarr = ownFormats 26; sonarr = ownFormats 27; };
    };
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
          prowlarrUrl = "http://127.0.0.1:${toString prowlarrPort}";
          baseUrl = "http://127.0.0.1:${toString a.port}";
        };
        secretFields.apiKey = config.indehome.${name}.apiKeyFile;
        tags = [ ];
      }) apps;

      # Prowlarr is on the host and pushes its indexers to the apps over 127.0.0.1, so the surf
      # namespace needs no way back to the host.

      # Prowlarr no longer waits for surf, so on a fresh start it is up before the apps have
      # finished migrating. Adding the applications then fails, and Prowlarr backs off from
      # them for hours. Ordering its setup after the apps' own setups (which wait for the apps)
      # makes the apps ready first; the apps' final sync still covers the other order.
      systemd.services.prowlarr-setup.after = [ "radarr-setup.service" "sonarr-setup.service" ];
      networking.firewall.extraInputRules = ''
        ip saddr 192.168.1.0/24 tcp dport { 7878, 8989 } accept
      '';

      # Recyclarr 8 (guide-backed profiles): a profile `trash_id` brings the guide's qualities, its
      # custom formats and scores, and its default custom format groups (unwanted formats, x265 at
      # 1080p, ...). The same trash_id three times gives the three named profiles.
      services.recyclarr = {
        enable = true;
        schedule = "*-*-* 05:00:00"; # after the 03:00 backup and the 04:00 music upload
        configuration = {
          radarr.radarr = {
            base_url = "http://127.0.0.1:7878";
            api_key._secret = config.indehome.radarr.apiKeyFile;
            delete_old_custom_formats = false;
            quality_definition = {
              type = "movie";
              qualities = minSizeZero [
                "HDTV-720p" "WEBDL-720p" "WEBRip-720p" "Bluray-720p" "HDTV-1080p" "WEBDL-1080p"
                "WEBRip-1080p" "Bluray-1080p" "Remux-1080p"
              ];
            };
            # Recyclarr 8.8.1 has no `language` key: it creates the profiles with language
            # Original and never changes it after. Radarr's profile language Any is not set here.
            quality_profiles = map (profile "radarr") profileNames;
            custom_formats = customFormats "radarr";
          };
          sonarr.sonarr = {
            base_url = "http://127.0.0.1:8989";
            api_key._secret = config.indehome.sonarr.apiKeyFile;
            delete_old_custom_formats = false;
            quality_definition.type = "series";
            quality_profiles = map (profile "sonarr") profileNames;
            # This default group's only default format is "Language: Not Original", and a default
            # group goes to every profile: skipped, and the format scored for Original alone.
            custom_format_groups.skip = [ trash.sonarr.languageGroup ];
            custom_formats = customFormats "sonarr";
          };
        };
      };

      # Recyclarr reads settings.yml (its resource providers) from its config dir,
      # RECYCLARR_CONFIG_DIR=/var/lib/recyclarr.
      systemd.tmpfiles.rules = [ "L+ /var/lib/recyclarr/settings.yml - - - - ${recyclarrSettings}" ];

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

      # A deploy that changes the quality rules applies them at once, not at the next 05:00 run.
      # Recyclarr itself can't be RemainAfterExit (its timer could no longer start it), so this
      # stays active and switch-to-configuration restarts it when the configuration changes.
      systemd.services.recyclarr-on-change = {
        description = "Run Recyclarr when its configuration changes";
        wantedBy = [ "multi-user.target" ];
        after = [ "systemd-tmpfiles-resetup.service" ]; # settings.yml relinked first
        restartTriggers = [ (builtins.toJSON config.services.recyclarr.configuration) recyclarrSettings ];
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
          ExecStart = "${config.systemd.package}/bin/systemctl start --no-block recyclarr.service";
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
