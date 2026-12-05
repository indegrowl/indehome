# VM test: Radarr and Sonarr on the host (modules/arr.nix), with Prowlarr and qBittorrent inside
# the `surf` namespace (fake Surfshark and clients from tests/surf-fixture.nix). Checks: the three
# setups apply their declarations through the real APIs and a second run changes nothing; each
# app's qBittorrent client passes the app's own test against the real qBittorrent; Prowlarr's two
# applications reach the apps from inside surf and the apps call Prowlarr back (the indexers
# themselves can't be saved offline: checked on the laptop), also when prowlarr-setup ran while
# the apps were down, after which each app's setup makes Prowlarr start an indexer sync; Recyclarr builds the declared profiles from a pinned TRaSH Guides checkout, a failed sync
# leaves the apps and setups alone, and Radarr's profile language ends up Any even when the
# profiles appear after radarr-setup ran; an import hardlinks from downloads/ (group media under
# the apps' PrivateUsers hardening); the web pages answer the LAN only; no test secret reaches
# the journal.
#
# Offline: Recyclarr reads a pinned TRaSH-Guides/Guides checkout (and recyclarr/config-templates,
# which it initialises too) through Recyclarr 8's local resource providers (settings.yml), and
# Prowlarr its five Cardigann definitions from a pinned Prowlarr/Indexers checkout (as in
# tests/prowlarr.nix). Radarr can't add a movie without its metadata service, so the test writes
# a minimal movie into Radarr's database (Radarr stopped) and imports with ManualImport.
{ pkgs, inputs }:
let
  fixture = import ./surf-fixture.nix { inherit pkgs inputs; };

  indexerDefs = pkgs.fetchFromGitHub {
    owner = "Prowlarr";
    repo = "Indexers";
    rev = "b835880378e90ea99c20fc4cc9e5fb1e8575e973";
    hash = "sha256-ZVH9/RkmUBLgTskpx1j9Lkz4mbkMYiyb9jFBvTKCwpc=";
  };
  copyDefs = pkgs.writeShellScript "prowlarr-test-definitions" ''
    set -eu
    mkdir -p /var/lib/prowlarr/Definitions/Custom
    for f in 1337x thepiratebay yts nyaasi eztv; do
      install -m 644 ${indexerDefs}/definitions/v11/$f.yml /var/lib/prowlarr/Definitions/Custom/
    done
  '';

  # TRaSH Guides as of 2026-12-04 (the IDs in modules/arr.nix were checked against it); only
  # docs/json and the root files (metadata.json) are needed.
  trashGuides = pkgs.fetchFromGitHub {
    owner = "TRaSH-Guides";
    repo = "Guides";
    rev = "1a8f42d7ebc5e6e11a6fd0fb60470bb7bcf78906";
    sparseCheckout = [ "docs/json" ];
    hash = "sha256-9SXS07/dpFtFV7BZpuXH7KWm50bDBLwWUZDQ8Gcsb9Q=";
  };
  configTemplates = pkgs.fetchFromGitHub {
    owner = "recyclarr";
    repo = "config-templates";
    rev = "89eebadd429952069182a22930af4d768cacda36";
    hash = "sha256-ZZfWrmoFsJVjgl4GG+YaKg7dqQrnGn1eW9Dmx129lUg=";
  };
  # Recyclarr 8 resource providers: the pinned checkouts replace the GitHub clones (the module
  # adds our own formats after them). `guides` is either a local path or (the failure case) a
  # clone URL nothing answers.
  testProviders = guides: [
    ({ name = "trash-guides-test"; type = "trash-guides"; replace_default = true; } // guides)
    { name = "config-templates-test"; type = "config-templates"; path = "${configTemplates}"; replace_default = true; }
  ];

  # qBittorrent's hash of `qbt-pass` (fixed salt: reproducible), as in tests/qbittorrent-vpn.nix.
  qbtHash = pkgs.runCommand "qbt-test-hash" { nativeBuildInputs = [ pkgs.python3 ]; } ''
    printf 'qbt-pass\n' | QBT_SALT_B64=AAAAAAAAAAAAAAAAAAAAAA== python3 ${../scripts/qbt-password-hash.py} > $out
  '';

  prowlarrKey = "0123456789abcdef0123456789abcdef";
  radarrKey = "1111111111111111aaaaaaaaaaaaaaaa";
  sonarrKey = "2222222222222222bbbbbbbbbbbbbbbb";
in
pkgs.testers.runNixOSTest {
  name = "arr";
  node.specialArgs = { inherit inputs; };
  nodes = {
    laptop = { config, lib, pkgs, ... }: {
      imports = [
        ../modules/secrets.nix
        ../modules/surfshark.nix
        ../modules/media-storage.nix
        ../modules/qbittorrent.nix
        ../modules/prowlarr.nix
        ../modules/arr.nix
        fixture.laptop
      ];
      virtualisation.memorySize = 6144;
      virtualisation.diskSize = 8192;
      virtualisation.cores = 4;
      # No way out through QEMU's user network (it reaches the internet where the build has no
      # sandbox): the test must pass offline.
      virtualisation.restrictNetwork = true;
      # Sparse: 12G leaves more free than the declared minimumFreeSpaceWhenImporting (10240 MB).
      indehome.media.imageSize = "12G";
      indehome.music.imageSize = "256M";

      # Test secrets (sops has no secrets file in the VM).
      environment.etc = {
        "arr-test/prowlarr.env" = { text = "PROWLARR__AUTH__APIKEY=${prowlarrKey}\n"; mode = "0400"; };
        "arr-test/prowlarr_api_key" = { text = "${prowlarrKey}\n"; mode = "0400"; };
        "arr-test/prowlarr_password" = { text = "prowlarr-pass\n"; mode = "0400"; };
        "arr-test/ru_user" = { text = "ru-user\n"; mode = "0400"; };
        "arr-test/ru_pass" = { text = "ru-pass\n"; mode = "0400"; };
        "arr-test/radarr.env" = { text = "RADARR__AUTH__APIKEY=${radarrKey}\n"; mode = "0400"; };
        "arr-test/radarr_api_key" = { text = "${radarrKey}\n"; mode = "0400"; };
        "arr-test/radarr_password" = { text = "radarr-pass\n"; mode = "0400"; };
        "arr-test/sonarr.env" = { text = "SONARR__AUTH__APIKEY=${sonarrKey}\n"; mode = "0400"; };
        "arr-test/sonarr_api_key" = { text = "${sonarrKey}\n"; mode = "0400"; };
        "arr-test/sonarr_password" = { text = "sonarr-pass\n"; mode = "0400"; };
        "arr-test/qbt_password" = { text = "qbt-pass\n"; mode = "0400"; };
        "arr-test/qbt_hash" = { source = qbtHash; mode = "0400"; };
      };
      indehome.prowlarr = {
        environmentFile = "/etc/arr-test/prowlarr.env";
        apiKeyFile = "/etc/arr-test/prowlarr_api_key";
        passwordFile = "/etc/arr-test/prowlarr_password";
        rutrackerUsernameFile = "/etc/arr-test/ru_user";
        rutrackerPasswordFile = "/etc/arr-test/ru_pass";
      };
      indehome.radarr = {
        environmentFile = "/etc/arr-test/radarr.env";
        apiKeyFile = "/etc/arr-test/radarr_api_key";
        passwordFile = "/etc/arr-test/radarr_password";
      };
      indehome.sonarr = {
        environmentFile = "/etc/arr-test/sonarr.env";
        apiKeyFile = "/etc/arr-test/sonarr_api_key";
        passwordFile = "/etc/arr-test/sonarr_password";
      };
      indehome.arr.qbittorrentPasswordFile = "/etc/arr-test/qbt_password";
      indehome.qbittorrent.passwordHashFile = "/etc/arr-test/qbt_hash";

      systemd.services.prowlarr.serviceConfig.ExecStartPre = [ copyDefs ];

      indehome.recyclarr.extraResourceProviders = testProviders { path = "${trashGuides}"; };

      environment.systemPackages = [ pkgs.jq pkgs.sqlite ];

      # A guides provider nothing answers (a closed port: refused at once, no wait).
      specialisation.recyclarr-down.configuration.indehome.recyclarr.extraResourceProviders =
        lib.mkForce (testProviders { clone_url = "http://127.0.0.1:9/Guides.git"; });
    };

    inherit (fixture) vpn lan outside;
  };
  testScript = ''
    import calendar
    import json
    import re
    import time
    import shlex
    from datetime import timedelta

    KEYS = {"prowlarr": "${prowlarrKey}", "radarr": "${radarrKey}", "sonarr": "${sonarrKey}"}
    URLS = {"prowlarr": "http://192.168.15.1:9696/api/v1", "radarr": "http://127.0.0.1:7878/api/v3", "sonarr": "http://127.0.0.1:8989/api/v3"}
    PORTS = {"radarr": 7878, "sonarr": 8989}

    def api(app, path, method="GET", body=None):
        cmd = f"curl -sf --max-time 60 -H 'X-Api-Key: {KEYS[app]}' -X {method} '{URLS[app]}{path}'"
        if body is not None:
            cmd += " -H 'Content-Type: application/json' --data-binary " + shlex.quote(json.dumps(body))
        out = laptop.succeed(cmd)
        return json.loads(out) if out.strip() else None

    def fields(item):
        return {f["name"]: f.get("value") for f in item["fields"]}

    def prop(unit, p):
        return laptop.succeed(f"systemctl show -p {p} --value {unit}").strip()

    def finished(unit, timeout=600):
        # Finished = the main process exited and the unit is active (RemainAfterExit) or failed;
        # a unit that never ran also shows Result=success, hence the exit timestamp.
        laptop.wait_until_succeeds(f"test \"$(systemctl show -p ExecMainExitTimestampMonotonic --value {unit})\" != 0 && systemctl show -p ActiveState --value {unit} | grep -qxE 'active|failed|inactive'", timeout=timedelta(seconds=timeout))

    def setup_finished(app):
        unit = f"{app}-setup.service"
        laptop.wait_until_succeeds(f"test \"$(systemctl show -p ExecMainExitTimestampMonotonic --value {unit})\" != 0 && systemctl show -p ActiveState --value {unit} | grep -qxE 'active|failed'", timeout=timedelta(seconds=900))
        assert prop(unit, "Result") == "success", (unit, laptop.succeed(f"journalctl -b -u {unit} --no-pager | tail -40"))

    def last_run(unit):
        inv = prop(unit, "InvocationID")
        return laptop.succeed(f"journalctl -o cat _SYSTEMD_INVOCATION_ID={inv}")

    def rerun_unchanged(app):
        laptop.succeed(f"systemctl restart {app}-setup.service")
        setup_finished(app)
        out = last_run(f"{app}-setup.service")
        assert "unchanged" in out and "changed:" not in out, out

    def recyclarr_runs():
        return int(laptop.succeed("journalctl -b -o cat -u recyclarr.service | grep -c '^Starting ' || true").strip() or 0)

    def switch(system):
        # Status 2 only because sops' activation snippets fail: the VM has no secrets.yml.
        rc, out = laptop.execute(f"{system}/bin/switch-to-configuration test 2>&1")
        failed = re.findall(r"Activation script snippet '([^']+)' failed", out)
        assert rc == 0 or (rc == 2 and set(failed) <= {"setupSecrets", "setupSecretsForUsers"}), (rc, out)

    def profiles(app):
        return {p["name"]: p for p in api(app, "/qualityprofile")}

    def scores(profile):
        return {f["name"]: f["score"] for f in profile["formatItems"]}

    start_all()
    vpn.wait_for_unit("nginx.service")
    vpn.wait_for_unit("dnsmasq.service")
    laptop.wait_for_unit("surf.service")

    with subtest("offline"):
        laptop.wait_for_unit("network.target")
        laptop.fail("curl -s --max-time 5 -o /dev/null https://api.github.com")
        laptop.fail("curl -s --max-time 5 -o /dev/null http://1.1.1.1")

    with subtest("setups finished"):
        for app in ["radarr", "sonarr", "prowlarr"]:
            setup_finished(app)
            print(laptop.succeed(f"journalctl -b -u {app}-setup.service --no-pager"))
        print(laptop.succeed("journalctl -b -u recyclarr.service --no-pager | tail -60"))
        for app in ["radarr", "sonarr", "prowlarr"]:
            rerun_unchanged(app)

    with subtest("wiring"):
        for app, (cat_field, cat, root) in {"radarr": ("movieCategory", "movies", "/srv/media/movies"),
                                            "sonarr": ("tvCategory", "tv", "/srv/media/tv")}.items():
            clients = [c for c in api(app, "/downloadclient") if c["name"] == "qBittorrent"]
            assert len(clients) == 1, clients
            c = clients[0]
            f = fields(c)
            want = {"host": "192.168.15.1", "port": 8080, "useSsl": False, "username": "admin", cat_field: cat}
            for k, v in want.items():
                assert f.get(k) == v, f"{app}: {k} = {f.get(k)!r}, want {v!r}"
            for k, v in {"implementation": "QBittorrent", "enable": True, "priority": 1,
                         "removeCompletedDownloads": True, "removeFailedDownloads": True}.items():
                assert c[k] == v, f"{app}: {k} = {c[k]!r}, want {v!r}"
            # The app's own test: logs in to the real qBittorrent in surf (password from its database).
            api(app, "/downloadclient/test", "POST", c)
            assert [r["path"].rstrip("/") for r in api(app, "/rootfolder")] == [root], api(app, "/rootfolder")
            mm = api(app, "/config/mediamanagement")
            want_mm = {"copyUsingHardlinks": True, "recycleBin": "", "importExtraFiles": False,
                       "setPermissionsLinux": False, "minimumFreeSpaceWhenImporting": 10240,
                       "downloadPropersAndRepacks": "doNotPrefer"}
            if app == "radarr":
                want_mm["autoUnmonitorPreviouslyDownloadedMovies"] = True
            else:
                want_mm["autoUnmonitorPreviouslyDownloadedEpisodes"] = True
            for k, v in want_mm.items():
                assert mm.get(k) == v, f"{app}: {k} = {mm.get(k)!r}, want {v!r}"
            naming = api(app, "/config/naming")
            if app == "radarr":
                want_n = {"renameMovies": True, "movieFolderFormat": "{Movie Title} ({Release Year})"}
            else:
                want_n = {"renameEpisodes": True, "seasonFolderFormat": "Season {season}",
                          "standardEpisodeFormat": "{Series Title} - S{season:00}E{episode:00} - {Episode Title} {Quality Full}"}
            for k, v in want_n.items():
                assert naming.get(k) == v, f"{app}: {k} = {naming.get(k)!r}, want {v!r}"

    def check_applications():
        apps = {a["name"]: a for a in api("prowlarr", "/applications")}
        assert sorted(apps) == ["Radarr", "Sonarr"], list(apps)
        for name, a in apps.items():
            assert a["syncLevel"] == "fullSync", (name, a["syncLevel"])
            f = fields(a)
            port = 7878 if name == "Radarr" else 8989
            assert (f["prowlarrUrl"], f["baseUrl"]) == ("http://192.168.15.1:9696", f"http://192.168.15.5:{port}"), f
        return apps

    with subtest("prowlarr applications"):
        apps = check_applications()
        # Prowlarr's own test: from inside surf, it reaches each app at its baseUrl with its key
        # (the masked key is taken from Prowlarr's database).
        for a in apps.values():
            api("prowlarr", "/applications/test", "POST", a)
        # Enabling fullSync (prowlarr-setup, at boot) made Prowlarr add its indexers to each app,
        # and each app then tested them through Prowlarr's Torznab endpoint at prowlarrUrl: both
        # directions work. The VM has no internet in surf, so every indexer fails in Prowlarr and
        # the app refuses to save it (its own connection test, which forceSave doesn't skip).
        # Prowlarr then backs off from the failing applications, so a new ApplicationIndexerSync
        # does nothing for a while. The indexers appearing in the apps is checked on the laptop
        # (Task 4).
        for app in ["Radarr", "Sonarr"]:
            laptop.succeed(f"journalctl -b -o cat -t {app} | grep -qE 'GET\\] http://192\\.168\\.15\\.1:9696/[0-9]+/api'")
        laptop.fail("journalctl -b -o cat -t Prowlarr | grep -F 192.168.15.5 | grep -qE '401|Unauthorized|timed out|refused'")

    with subtest("prowlarr-setup before the apps"):
        # A fresh install: Sonarr's application doesn't exist yet and both apps are down.
        sid = next(a["id"] for a in api("prowlarr", "/applications") if a["name"] == "Sonarr")
        api("prowlarr", f"/applications/{sid}", "DELETE")
        laptop.succeed("systemctl stop radarr.service sonarr.service")
        laptop.succeed("systemctl restart prowlarr-setup.service")
        setup_finished("prowlarr")
        out = last_run("prowlarr-setup.service")
        print(out)
        assert "changed: application Sonarr" in out, out
        # Prowlarr's sync on add failed (the apps were down) and it backs off: each app's setup
        # ends by asking Prowlarr for an ApplicationIndexerSync, which it starts at once.
        t0 = int(laptop.succeed("date -u +%s").strip())
        laptop.succeed("systemctl start radarr.service sonarr.service")
        setup_finished("radarr")
        setup_finished("sonarr")
        for app in ["radarr", "sonarr"]:
            out = last_run(f"{app}-setup.service")
            assert f"arr-setup: {app}: asked Prowlarr to sync its indexers" in out, out
        def sync_started():
            # started: Prowlarr's UTC time, ISO with fractional seconds; compared to the second.
            return [c for c in api("prowlarr", "/command")
                    if c.get("name") == "ApplicationIndexerSync" and c.get("started")
                    and calendar.timegm(time.strptime(c["started"][:19], "%Y-%m-%dT%H:%M:%S")) >= t0]
        for _ in range(60):
            if sync_started():
                break
            laptop.sleep(1)
        assert sync_started(), api("prowlarr", "/command")
        print("indexer syncs:", [(c["started"], c.get("trigger"), c.get("status")) for c in sync_started()])
        laptop.succeed("systemctl restart prowlarr-setup.service")
        setup_finished("prowlarr")
        print(last_run("prowlarr-setup.service"))
        check_applications()

    with subtest("recyclarr profiles"):
        finished("recyclarr.service")
        assert prop("recyclarr.service", "Result") == "success", laptop.succeed("journalctl -b -u recyclarr.service --no-pager | tail -60")
        assert prop("recyclarr.service", "TimeoutStartUSec") == "15min"
        finished("radarr-profiles.service")
        assert prop("radarr-profiles.service", "Result") == "success", laptop.succeed("journalctl -b -u radarr-profiles.service --no-pager")
        ban, floor = -10000000, -5000000
        for app in ["radarr", "sonarr"]:
            ps = profiles(app)
            assert {"Original", "Hindi", "English"} <= set(ps), list(ps)
            o, h, e = (scores(ps[n]) for n in ["Original", "Hindi", "English"])
            for n in ["Original", "Hindi", "English"]:
                p = ps[n]
                sc = scores(p)
                # Formats rank but don't refuse; the bans sit below the minimum.
                assert p["minFormatScore"] == floor, (app, n, p["minFormatScore"])
                for cf in ["BR-DISK", "Extras"] + (["3D"] if app == "radarr" else []):
                    assert sc.get(cf) == ban, f"{app} {n}: {cf} = {sc.get(cf)!r}"
                for cf in ["x265 (HD)", "AV1"]:
                    assert sc.get(cf) == -10000, f"{app} {n}: {cf} = {sc.get(cf)!r}"
                # The API lists qualities lowest first; nothing 2160p or BR-DISK is allowed.
                names = lambda i: [i["name"]] if i.get("name") else [i["quality"]["name"]]
                allowed = [q for i in p["items"] if i["allowed"] for q in (names(i) + [x["quality"]["name"] for x in i.get("items", [])])]
                assert not [q for q in allowed if "2160p" in q or q == "BR-DISK"], (app, n, allowed)
                for q in ["SDTV", "HDTV-720p", "WEBDL-480p", "Bluray-1080p", "WEBDL-1080p"]:
                    assert q in allowed, (app, n, q, allowed)
                top = p["items"][-1]
                if n == "Original":
                    assert top["quality"]["name"] == "Bluray-1080p", (app, top)
                else:
                    assert top.get("name") == "Up to 1080p" and top["allowed"] and top["id"] == p["cutoff"], (app, n, top, p["cutoff"])
                if app == "sonarr":
                    # Sonarr 5 keeps sizes per profile: the presets' minimums are 0.
                    sizes = {x["quality"]["name"]: x.get("minSize") for i in p["items"] for x in ([i] if "quality" in i else i.get("items", []))}
                    assert all(sizes.get(q) == 0 for q in ["Bluray-1080p", "WEBDL-1080p", "HDTV-720p", "Bluray-1080p Remux"]), (n, sizes)
            assert o.get("Language: Not Original") == ban, o.get("Language: Not Original")
            assert h.get("Audio: Hindi") == 500000 and h.get("Language: Not Hindi or Original") == ban, h
            assert e.get("Audio: English") == 500000 and e.get("Language: Not English or Original") == ban, e
            assert h.get("Resolution: 1080p") == 120000 and h.get("Resolution: 480p") == 40000, h
            assert ps["Hindi"]["cutoffFormatScore"] == 620000, ps["Hindi"]["cutoffFormatScore"]
            assert h.get("Language: Not Original", 0) == 0 and o.get("Audio: Hindi", 0) == 0, (h, o)
            # Our own formats arrived with their specifications (Hindi: 26 in Radarr, 27 in Sonarr).
            cfs = {c["name"]: c for c in api(app, "/customformat")}
            spec = cfs["Audio: Hindi"]["specifications"][0]
            value = {f["name"]: f["value"] for f in spec["fields"]}["value"]
            assert spec["implementation"] == "LanguageSpecification" and value == (26 if app == "radarr" else 27), spec
        rd = {d["quality"]["name"]: d["minSize"] for d in api("radarr", "/qualitydefinition")}
        assert all(rd[q] == 0 for q in ["Bluray-1080p", "WEBDL-1080p", "Remux-1080p", "HDTV-720p"]), rd
        rp = profiles("radarr")
        for name in ["Original", "Hindi", "English"]:
            assert rp[name]["language"]["name"] == "Any", (name, rp[name]["language"])

    with subtest("recyclarr failure is contained"):
        before = recyclarr_runs()
        switch("/run/current-system/specialisation/recyclarr-down")
        # Its settings changed, so recyclarr-on-change ran Recyclarr (and the run failed).
        laptop.wait_until_succeeds(f"test $(journalctl -b -o cat -u recyclarr.service | grep -c '^Starting ') -gt {before}", timeout=timedelta(seconds=60))
        finished("recyclarr.service")
        assert prop("recyclarr.service", "Result") != "success", last_run("recyclarr.service")
        # As on a fresh install whose first sync failed: Radarr's profiles aren't there yet.
        for name in ["Original", "Hindi", "English"]:
            api("radarr", f"/qualityprofile/{profiles('radarr')[name]['id']}", "DELETE")
        runs = recyclarr_runs()
        laptop.succeed("systemctl restart radarr-setup.service")
        setup_finished("radarr")
        out = last_run("radarr-setup.service")
        assert re.search(r"profile '(Original|Hindi|English)' not there yet", out), out
        # The setup's start ran Recyclarr (wants), which failed.
        assert recyclarr_runs() == runs + 1, (runs, recyclarr_runs())
        assert prop("recyclarr.service", "Result") != "success", laptop.succeed("journalctl -b -u recyclarr.service --no-pager | tail -30")
        print(last_run("recyclarr.service"))
        for u in ["radarr", "sonarr", "radarr-setup", "sonarr-setup"]:
            laptop.succeed(f"systemctl is-active {u}.service")
        for port in [7878, 8989]:
            laptop.succeed(f"curl -sf --max-time 5 http://127.0.0.1:{port}/ping")

    with subtest("profiles created after the setup get language Any"):
        setup_id = prop("radarr-setup.service", "InvocationID")
        profiles_runs = prop("radarr-profiles.service", "InvocationID")
        before = recyclarr_runs()
        switch("/run/booted-system")
        # The switch back changed the settings again: Recyclarr runs by itself.
        laptop.wait_until_succeeds(f"test $(journalctl -b -o cat -u recyclarr.service | grep -c '^Starting ') -gt {before}", timeout=timedelta(seconds=60))
        finished("recyclarr.service")
        assert prop("recyclarr.service", "Result") == "success", last_run("recyclarr.service")
        laptop.wait_until_succeeds(f"test \"$(systemctl show -p InvocationID --value radarr-profiles.service)\" != {profiles_runs}", timeout=timedelta(seconds=60))
        finished("radarr-profiles.service")
        assert prop("radarr-profiles.service", "Result") == "success", last_run("radarr-profiles.service")
        print(last_run("radarr-profiles.service"))
        rp = profiles("radarr")
        for name in ["Original", "Hindi", "English"]:
            assert rp[name]["language"]["name"] == "Any", (name, rp[name]["language"])
        assert prop("radarr-setup.service", "InvocationID") == setup_id, "radarr-setup was restarted"

    with subtest("a setup retry runs recyclarr again"):
        # A wrong key makes radarr-setup fail; Restart=on-failure tries again 30 s later.
        laptop.succeed("cp /etc/arr-test/radarr_api_key /tmp/key && echo ffffffffffffffffffffffffffffffff > /etc/arr-test/radarr_api_key")
        runs = recyclarr_runs()
        laptop.succeed("systemctl restart radarr-setup.service || true")
        laptop.wait_until_succeeds("test \"$(systemctl show -p SubState --value radarr-setup.service)\" = auto-restart", timeout=timedelta(seconds=300))
        after_fail = recyclarr_runs()
        laptop.succeed("cp /tmp/key /etc/arr-test/radarr_api_key")
        laptop.wait_until_succeeds("systemctl is-active radarr-setup.service", timeout=timedelta(seconds=300))
        after_retry = recyclarr_runs()
        print(f"recyclarr starts: before {runs}, after the failed start {after_fail}, after the retry {after_retry}; NRestarts {prop('radarr-setup.service', 'NRestarts')}")
        # Observed: the failed start ran Recyclarr once, and the automatic retry ran it again.
        assert after_fail == runs + 1, (runs, after_fail)
        assert after_retry == after_fail + 1, (after_fail, after_retry)
        setup_finished("radarr")

    with subtest("hardlink import"):
        # Written as qBittorrent writes (its user, UMask 0002): Radarr may hardlink it only
        # through group media (fs.protected_hardlinks).
        laptop.succeed("systemd-run --wait -p User=qbittorrent -p UMask=0002 -p Environment=PATH=/run/current-system/sw/bin sh -c 'head -c 1000000 /dev/urandom > /srv/media/downloads/Sintel.2010.1080p.WEB-DL.x264.mkv'")
        laptop.succeed("stat -c '%U %G %a' /srv/media/downloads/Sintel.2010.1080p.WEB-DL.x264.mkv | grep -qx 'qbittorrent media 664'")
        # Radarr runs with group media despite PrivateUsers.
        laptop.succeed("grep ^Groups: /proc/$(systemctl show -p MainPID --value radarr.service)/status | grep -qw 2000")
        pid = profiles("radarr")["Original"]["id"]
        db = laptop.succeed("find /var/lib/radarr -name radarr.db").strip()
        laptop.succeed("systemctl stop radarr.service")
        laptop.succeed(
            f"runuser -u radarr -- sqlite3 {db} \""
            "insert into MovieMetadata (TmdbId, ImdbId, Images, Genres, Title, SortTitle, CleanTitle, OriginalTitle, CleanOriginalTitle,"
            " OriginalLanguage, Status, Runtime, Year, Ratings, Recommendations, Keywords)"
            " values (45745, 'tt1727587', '[]', '[]', 'Sintel', 'sintel', 'sintel', 'Sintel', 'sintel', 1, 3, 15, 2010, '{}', '[]', '[]');"
            "insert into Movies (Path, Monitored, QualityProfileId, Added, Tags, AddOptions, MovieFileId, MinimumAvailability, MovieMetadataId)"
            f" select '/srv/media/movies/Sintel (2010)', 1, {pid}, '2026-12-01 00:00:00Z', '[]', '{{}}', 0, 3, Id from MovieMetadata where TmdbId = 45745;\""
        )
        laptop.succeed("systemctl start radarr.service")
        laptop.wait_until_succeeds(f"curl -sf --max-time 5 -H 'X-Api-Key: {KEYS['radarr']}' {URLS['radarr']}/system/status", timeout=timedelta(seconds=120))
        movie = next(m for m in api("radarr", "/movie") if m["tmdbId"] == 45745)
        api("radarr", "/command", "POST", {
            "name": "ManualImport", "importMode": "copy",
            "files": [{"path": "/srv/media/downloads/Sintel.2010.1080p.WEB-DL.x264.mkv", "movieId": movie["id"],
                       "quality": {"quality": {"id": 3, "name": "WEBDL-1080p"}, "revision": {"version": 1, "real": 0, "isRepack": False}},
                       "languages": [{"id": 1, "name": "English"}], "releaseGroup": "", "indexerFlags": 0}],
        })
        laptop.wait_until_succeeds(f"curl -sf -H 'X-Api-Key: {KEYS['radarr']}' '{URLS['radarr']}/moviefile?movieId={movie['id']}' | jq -e 'length == 1'", timeout=timedelta(seconds=120))
        path = api("radarr", f"/moviefile?movieId={movie['id']}")[0]["path"]
        print("imported:", path)
        assert path.startswith("/srv/media/movies/Sintel (2010)/"), path
        assert laptop.succeed(f"stat -c %h {shlex.quote(path)}").strip() == "2"
        laptop.succeed("test \"$(stat -c %i /srv/media/downloads/Sintel.2010.1080p.WEB-DL.x264.mkv)\" = \"$(stat -c %i " + shlex.quote(path) + ")\"")
        print(laptop.succeed("stat -c '%U %G %a %n' '/srv/media/movies/Sintel (2010)' " + shlex.quote(path)))
        laptop.succeed("stat -c %G '/srv/media/movies/Sintel (2010)' | grep -qx media")
        setup_finished("radarr")

    with subtest("access"):
        for app, port in PORTS.items():
            lan.wait_until_succeeds(f"curl -sf --max-time 5 http://192.168.1.5:{port}/ping", timeout=timedelta(seconds=120))
            outside.fail(f"curl -sf --max-time 5 http://192.168.2.5:{port}/ping")
            cookie = app.capitalize() + "Auth"
            out = lan.succeed(f"rm -f /tmp/jar; curl -s -c /tmp/jar -o /dev/null -w '%{{http_code}} %{{redirect_url}}' -d 'username=admin&password={app}-pass' http://192.168.1.5:{port}/login")
            assert out == f"302 http://192.168.1.5:{port}/", out
            lan.succeed(f"grep -qP '\\t{cookie}\\t.+' /tmp/jar")
            lan.succeed(f"curl -s -o /dev/null -w '%{{http_code}}' -b /tmp/jar http://192.168.1.5:{port}/ | grep -qx 200")
            out = lan.succeed(f"rm -f /tmp/jar2; curl -s -c /tmp/jar2 -o /dev/null -w '%{{http_code}} %{{redirect_url}}' -d 'username=admin&password=wrong' http://192.168.1.5:{port}/login")
            assert out.startswith("302 ") and "loginFailed=true" in out, out
            lan.fail(f"grep -q {cookie} /tmp/jar2")
            lan.fail(f"curl -sf http://192.168.1.5:{port}/api/v3/system/status")

    with subtest("kill switch holds with the apps' exemption"):
        laptop.succeed("in-surf curl -sf --max-time 5 http://whatsmyip.test | grep -qx 10.14.0.2")
        laptop.succeed("nft add table inet killtest; nft add chain inet killtest out '{ type filter hook output priority 0; }'; nft add rule inet killtest out udp dport 51820 drop")
        laptop.fail("in-surf curl -sf --max-time 5 http://whatsmyip.test")
        laptop.fail("ip netns exec surf curl -sf --max-time 5 http://192.168.1.20")
        # The exemption (allowedEgress) is the host's bridge address, and only its opened ports.
        laptop.fail("ip netns exec surf curl -s --max-time 5 -o /dev/null http://192.168.15.5:22")
        laptop.fail("ip netns exec surf curl -s --max-time 5 -o /dev/null http://192.168.15.5:9999")
        laptop.fail("ip netns exec surf curl -s --max-time 5 -o /dev/null http://192.168.1.5:7878/ping")
        for port in PORTS.values():
            laptop.succeed(f"ip netns exec surf curl -sf --max-time 5 http://192.168.15.5:{port}/ping")
        laptop.succeed("nft delete table inet killtest")
        laptop.wait_until_succeeds("in-surf curl -sf --max-time 5 http://whatsmyip.test", timeout=timedelta(seconds=60))

    with subtest("no secret in the journal"):
        laptop.fail("journalctl -b | grep -qE 'prowlarr-pass|radarr-pass|sonarr-pass|qbt-pass|ru-pass|${prowlarrKey}|${radarrKey}|${sonarrKey}'")
  '';
}
