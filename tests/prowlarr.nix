# VM test: Prowlarr and FlareSolverr run inside the `surf` namespace (fake Surfshark and clients
# from tests/surf-fixture.nix), prowlarr-setup.service applies the declared login, FlareSolverr
# proxy and indexers through Prowlarr's real API, a second run changes nothing, and an indexer
# added by hand survives. The web page answers the LAN only, FlareSolverr only the namespace, the
# kill switch holds, and no test secret reaches the journal.
#
# The VM has no internet, so Prowlarr can't download its indexer definitions: the five Cardigann
# ones come from a pinned Prowlarr/Indexers checkout and are copied into Definitions/Custom by a
# test-only start step. Prowlarr 3.0 asks the server for definitions version 12; the server falls
# back to older versions per file, and these five are in v11 (v12 holds only two files).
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
in
pkgs.testers.runNixOSTest {
  name = "prowlarr";
  node.specialArgs = { inherit inputs; };
  nodes = {
    laptop = { config, lib, pkgs, ... }: {
      imports = [ ../modules/secrets.nix ../modules/surfshark.nix ../modules/prowlarr.nix fixture.laptop ];
      virtualisation.memorySize = 3072;
      virtualisation.diskSize = 4096;

      # Test secrets (sops has no secrets file in the VM).
      environment.etc = {
        "prowlarr-test/env" = { text = "PROWLARR__AUTH__APIKEY=0123456789abcdef0123456789abcdef\n"; mode = "0400"; };
        "prowlarr-test/api_key" = { text = "0123456789abcdef0123456789abcdef\n"; mode = "0400"; };
        "prowlarr-test/password" = { text = "test-pass\n"; mode = "0400"; };
        "prowlarr-test/ru_user" = { text = "ru-user\n"; mode = "0400"; };
        "prowlarr-test/ru_pass" = { text = "ru-pass\n"; mode = "0400"; };
      };
      indehome.prowlarr = {
        environmentFile = "/etc/prowlarr-test/env";
        apiKeyFile = "/etc/prowlarr-test/api_key";
        passwordFile = "/etc/prowlarr-test/password";
        rutrackerUsernameFile = "/etc/prowlarr-test/ru_user";
        rutrackerPasswordFile = "/etc/prowlarr-test/ru_pass";
      };

      systemd.services.prowlarr.serviceConfig.ExecStartPre = [ copyDefs ];

      environment.systemPackages = [ pkgs.jq pkgs.sqlite ];

      # A deploy that changes one declared field: YTS's apiurl.
      specialisation.changed.configuration.indehome.arrSetup.declaration.prowlarr = lib.mkForce
        (config.indehome.arrSetup.declaration.prowlarr // {
          indexers = map (i: if i.name == "YTS" then lib.recursiveUpdate i { fields.apiurl = "yts.example"; } else i)
            config.indehome.arrSetup.declaration.prowlarr.indexers;
        });
    };

    inherit (fixture) vpn lan outside;
  };
  testScript = ''
    import json
    import re
    from datetime import timedelta

    KEY = "0123456789abcdef0123456789abcdef"
    API = "http://192.168.15.1:9696/api/v1"
    DB = "/var/lib/private/prowlarr/prowlarr.db"

    def get(path):
        return json.loads(laptop.succeed(f"curl -sf --max-time 30 -H 'X-Api-Key: {KEY}' {API}{path}"))

    def fields(item):
        return {f["name"]: f.get("value") for f in item["fields"]}

    def setup_finished():
        # Finished = the main process exited and the unit is active (RemainAfterExit) or failed;
        # a unit that never ran also shows Result=success, hence the exit timestamp.
        laptop.wait_until_succeeds("test \"$(systemctl show -p ExecMainExitTimestampMonotonic --value prowlarr-setup.service)\" != 0 && systemctl show -p ActiveState --value prowlarr-setup.service | grep -qxE 'active|failed'", timeout=timedelta(seconds=300))
        laptop.succeed("systemctl show -p Result --value prowlarr-setup.service | grep -qx success")

    def last_run():
        # The output of the setup's latest run only.
        inv = laptop.succeed("systemctl show -p InvocationID --value prowlarr-setup.service").strip()
        return laptop.succeed(f"journalctl -o cat _SYSTEMD_INVOCATION_ID={inv}")

    def rerun_unchanged():
        laptop.succeed("systemctl restart prowlarr-setup.service")
        setup_finished()
        out = last_run()
        assert "unchanged" in out and "changed:" not in out, out

    start_all()
    vpn.wait_for_unit("nginx.service")
    vpn.wait_for_unit("dnsmasq.service")
    laptop.wait_for_unit("surf.service")

    with subtest("both services run inside surf"):
        for s in ["prowlarr", "flaresolverr"]:
            laptop.wait_for_unit(f"{s}.service")
            laptop.succeed(f"ip netns pids surf | grep -qx $(systemctl show -p MainPID --value {s}.service)")

    with subtest("setup ran and applied the declaration"):
        setup_finished()
        print(laptop.succeed("journalctl -b -u prowlarr-setup.service --no-pager"))
        tags = {t["label"]: t["id"] for t in get("/tag")}
        fl = tags["flaresolverr"]
        common = {"baseSettings.limitsUnit": 0, "torrentBaseSettings.preferMagnetUrl": False}
        # name: (definition file or None, fields, tagged flaresolverr)
        want = {
            "1337x": ("1337x", {"uploader": "", "sort": 2, "type": 1, "primarydownloadlink": 1,
                                "fallbackdownloadlink": 0, "disablesort": False}, True),
            "The Pirate Bay": ("thepiratebay", {"apiurl": "apibay.org", "top100": 1, "uploader": ""}, False),
            "YTS": ("yts", {"apiurl": "movies-api.accel.li"}, False),
            "Nyaa": ("nyaasi", {"prefer_magnet_links": True, "sonarr_compatibility": False, "strip_s01": False,
                                "radarr_compatibility": False, "filter-id": 0, "cat-id": 0, "sort": 0, "type": 1}, False),
            "EZTV": ("eztv", {}, True),
            "RuTracker": (None, {"baseUrl": "https://rutracker.org/", "russianLetters": False, "useMagnetLinks": False,
                                 "addRussianToTitle": False, "moveFirstTagsToEndOfReleaseTitle": False,
                                 "moveAllTagsToEndOfReleaseTitle": False, "username": "ru-user"}, True),
        }
        indexers = get("/indexer")
        assert sorted(i["name"] for i in indexers) == sorted(want), [i["name"] for i in indexers]
        for i in indexers:
            definition, fs, tagged = want[i["name"]]
            if definition:
                assert (i["implementation"], i["definitionName"]) == ("Cardigann", definition), (i["name"], i["implementation"], i["definitionName"])
            else:
                assert i["implementation"] == "RuTracker", i["implementation"]
            f = fields(i)
            for k, v in {**common, **fs}.items():
                assert f.get(k) == v, f"{i['name']}: {k} = {f.get(k)!r}, want {v!r}"
            for k, v in {"enable": True, "priority": 25, "appProfileId": 1, "redirect": False}.items():
                assert i[k] == v, f"{i['name']}: {k} = {i[k]!r}, want {v!r}"
            assert i["tags"] == ([fl] if tagged else []), f"{i['name']}: tags {i['tags']}"
        # The RuTracker password is masked by the API; it is in the database.
        laptop.succeed(f"sqlite3 {DB} \"select Settings from Indexers where Name = 'RuTracker'\" | grep -qF '\"password\": \"ru-pass\"'")
        proxies = get("/indexerproxy")
        assert len(proxies) == 1, proxies
        p = proxies[0]
        assert (p["name"], p["implementation"], p["tags"]) == ("FlareSolverr", "FlareSolverr", [fl]), p
        f = fields(p)
        assert (f["host"], f["requestTimeout"]) == ("http://127.0.0.1:8191/", 60), f

    with subtest("second run changes nothing"):
        rerun_unchanged()

    with subtest("a hand-added indexer survives"):
        # Disabled: Prowlarr tests an enabled indexer on create, and the VM has no internet.
        laptop.succeed(
            f"curl -sf --max-time 30 -H 'X-Api-Key: {KEY}' {API}/indexer/schema"
            " | jq '[.[] | select(.definitionName == \"yts\")][0] | .name = \"Manual\" | .appProfileId = 1 | .enable = false'"
            f" | curl -sf --max-time 30 -H 'X-Api-Key: {KEY}' -H 'Content-Type: application/json' -X POST --data-binary @- '{API}/indexer?forceSave=true'"
        )
        assert "Manual" in [i["name"] for i in get("/indexer")]
        rerun_unchanged()
        assert "Manual" in [i["name"] for i in get("/indexer")]
        assert len(get("/indexer")) == 7

    def yts_apiurl():
        return fields(next(i for i in get("/indexer") if i["name"] == "YTS"))["apiurl"]

    def switch(system):
        # Status 2 only because sops' activation snippets fail: the VM has no secrets.yml.
        rc, out = laptop.execute(f"{system}/bin/switch-to-configuration test 2>&1")
        failed = re.findall(r"Activation script snippet '([^']+)' failed", out)
        assert rc == 0 or (rc == 2 and set(failed) <= {"setupSecrets", "setupSecretsForUsers"}), (rc, out)

    with subtest("a deploy that changes the declaration re-runs the setup"):
        switch("/run/current-system/specialisation/changed")
        setup_finished()
        out = last_run()
        assert "changed: indexer YTS (updated)" in out and out.count("changed:") == 1, out
        assert yts_apiurl() == "yts.example"
        # And back to the declared value.
        switch("/run/booted-system")
        setup_finished()
        out = last_run()
        assert "changed: indexer YTS (updated)" in out and out.count("changed:") == 1, out
        assert yts_apiurl() == "movies-api.accel.li"

    with subtest("login: admin works, wrong password refused"):
        lan.wait_until_succeeds("curl -sf --max-time 5 http://192.168.1.5:9696/ping", timeout=timedelta(seconds=60))
        out = lan.succeed("rm -f /tmp/jar; curl -s -c /tmp/jar -o /dev/null -w '%{http_code} %{redirect_url}' -d 'username=admin&password=test-pass' http://192.168.1.5:9696/login")
        assert out == "302 http://192.168.1.5:9696/", out
        lan.succeed("grep -qP '\\tProwlarrAuth\\t.+' /tmp/jar")
        # The cookie opens the web page; without it, the page sends to the login.
        lan.succeed("curl -s -o /dev/null -w '%{http_code}' -b /tmp/jar http://192.168.1.5:9696/ | grep -qx 200")
        lan.succeed("curl -s -o /dev/null -w '%{http_code} %{redirect_url}' http://192.168.1.5:9696/ | grep -q '^302 .*/login'")
        out = lan.succeed("rm -f /tmp/jar2; curl -s -c /tmp/jar2 -o /dev/null -w '%{http_code} %{redirect_url}' -d 'username=admin&password=wrong' http://192.168.1.5:9696/login")
        assert out.startswith("302 ") and "/login?" in out and "loginFailed=true" in out, out
        lan.fail("grep -q ProwlarrAuth /tmp/jar2")
        lan.fail("curl -sf http://192.168.1.5:9696/api/v1/system/status")

    with subtest("web page LAN-only, FlareSolverr not exposed"):
        lan.wait_until_succeeds("curl -sf --max-time 5 http://192.168.1.5:9696/ping", timeout=timedelta(seconds=60))
        outside.fail("curl -sf --max-time 5 http://192.168.2.5:9696/ping")
        lan.fail("curl -sf --max-time 5 http://192.168.1.5:8191/")
        laptop.fail("curl -sf --max-time 5 http://127.0.0.1:8191/")
        laptop.succeed("ip netns exec surf curl -sf --max-time 5 http://127.0.0.1:8191/ | grep -q FlareSolverr")

    with subtest("kill switch: no way out with the tunnel blocked"):
        laptop.succeed("in-surf curl -sf --max-time 5 http://whatsmyip.test | grep -qx 10.14.0.2")
        laptop.succeed("nft add table inet killtest; nft add chain inet killtest out '{ type filter hook output priority 0; }'; nft add rule inet killtest out udp dport 51820 drop")
        laptop.fail("in-surf curl -sf --max-time 5 http://whatsmyip.test")
        laptop.fail("ip netns exec surf curl -sf --max-time 5 http://192.168.1.20")
        laptop.succeed("nft delete table inet killtest")
        laptop.wait_until_succeeds("in-surf curl -sf --max-time 5 http://whatsmyip.test", timeout=timedelta(seconds=60))

    with subtest("restarting surf brings both back and setup runs again"):
        since = laptop.succeed("date +%s").strip()
        laptop.succeed("systemctl restart surf.service")
        lan.wait_until_succeeds("curl -sf --max-time 5 http://192.168.1.5:9696/ping", timeout=timedelta(seconds=120))
        laptop.wait_for_unit("flaresolverr.service")
        laptop.wait_until_succeeds(f"journalctl -u prowlarr-setup.service --since @{since} | grep -q unchanged", timeout=timedelta(seconds=180))
        setup_finished()
        out = last_run()
        assert "unchanged" in out and "changed:" not in out, out
        laptop.wait_until_succeeds("ip netns exec surf curl -sf --max-time 5 http://127.0.0.1:8191/ | grep -q FlareSolverr", timeout=timedelta(seconds=60))

    with subtest("no secret in the journal"):
        laptop.fail("journalctl -b | grep -qE 'test-pass|ru-pass|0123456789abcdef0123456789abcdef'")
  '';
}
