# VM test: Matrix end to end. `laptop` runs Postgres, Synapse, MAS and the accounts unit with the
# repo's modules; its runtime config (normally rendered by sops) is test files for the stand-in
# server name matrix.home.test. `vps` is the other end of the WireGuard tunnel and runs Caddy with the
# Caddyfile from scripts/vps-matrix-setup.sh (plus local certificates); it is the client, so
# every request goes through Caddy and the tunnel as it would from a phone. `lan` sits next to the
# laptop on the home network and must not reach Synapse or MAS.
{ pkgs, inputs }:
let
  keys = import "${inputs.nixpkgs}/nixos/tests/wireguard/snakeoil-keys.nix";
  laptopKey = keys.peer0;
  vpsKey = keys.peer1;

  server = "matrix.home.test"; # the server name: the host Synapse runs on
  masSecret = "test-mas-shared-secret";
  passwords = {
    indegrowl = "indegrowl-first-password";
    lunastixx = "lunastixx-first-password";
    wordle = "wordle-bot-password";
  };

  signingKey = pkgs.runCommand "mas-test-signing-key" { nativeBuildInputs = [ pkgs.openssl ]; } ''
    openssl genrsa -out $out 2048
  '';

  # The same keys as the sops templates in modules/matrix.nix.
  synapseRuntime = pkgs.writeText "synapse-runtime.yaml" ''
    server_name: "${server}"
    public_baseurl: "https://${server}/"
    matrix_authentication_service:
      enabled: true
      endpoint: "http://127.0.0.1:8090/"
      secret: "${masSecret}"
  '';
  masRuntime = pkgs.writeText "mas-runtime.yaml" ''
    http:
      public_base: "https://account.${server}/"
    matrix:
      homeserver: "${server}"
      secret: "${masSecret}"
    secrets:
      encryption: "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
  '';

  caddyfile = pkgs.runCommand "Caddyfile" { nativeBuildInputs = [ pkgs.bash pkgs.coreutils pkgs.gawk ]; } ''
    { printf '{\n\tlocal_certs\n}\n\n'; bash ${../scripts/vps-matrix-setup.sh} caddyfile ${server}; } > $out
  '';

  dbDump = pkgs.writeShellScriptBin "db-dump.sh" (builtins.readFile ../pkgs/db-dump.sh);
in
pkgs.testers.runNixOSTest {
  name = "matrix";
  node.specialArgs = { inherit inputs; };
  nodes = {
    laptop = { lib, pkgs, ... }: {
      imports = [ ../modules/secrets.nix ../modules/postgres.nix ../modules/matrix.nix ../modules/wordle-bot.nix ];
      users.users.home.isNormalUser = true; # secrets.nix sets its password file; base.nix (not imported) declares it
      virtualisation.vlans = [ 1 2 ];
      networking.interfaces.eth1.ipv4.addresses = lib.mkForce [{ address = "192.168.1.5"; prefixLength = 24; }];
      networking.interfaces.eth2.ipv4.addresses = lib.mkForce [{ address = "192.168.2.5"; prefixLength = 24; }];
      # As on the laptop (modules/network.nix).
      networking.nftables.enable = true;
      networking.firewall.enable = true;
      virtualisation.memorySize = 2048;

      networking.wireguard.interfaces.wg0 = {
        ips = [ "10.77.0.2/24" ];
        privateKeyFile = "/etc/matrix-test/wg-key";
        peers = [{
          publicKey = vpsKey.publicKey;
          endpoint = "192.168.2.10:51820";
          allowedIPs = [ "10.77.0.1/32" ];
          persistentKeepalive = 5;
        }];
      };

      indehome.matrix = {
        synapseRuntimeConfig = "/etc/matrix-test/synapse-runtime.yaml";
        masRuntimeConfig = "/etc/matrix-test/mas-runtime.yaml";
        masSigningKeyFile = "/etc/matrix-test/mas-signing-key";
        accounts = lib.mapAttrs (user: _: "/etc/matrix-test/password-${user}") passwords;
      };
      # The test writes the bot's config at run time (start puzzle = today) and starts it itself.
      indehome.wordleBot = {
        configFile = "/etc/matrix-test/wordle-bot.json";
        passwordFile = "/etc/matrix-test/password-wordle";
      };
      systemd.services.wordle-bot.wantedBy = lib.mkForce [ ];
      environment.etc = {
        "matrix-test/wg-key" = { text = laptopKey.privateKey; mode = "0400"; };
        "matrix-test/synapse-runtime.yaml" = { source = synapseRuntime; mode = "0400"; user = "matrix-synapse"; };
        "matrix-test/mas-runtime.yaml" = { source = masRuntime; mode = "0400"; };
        "matrix-test/mas-signing-key" = { source = signingKey; mode = "0400"; };
      } // lib.mapAttrs' (user: pw: lib.nameValuePair "matrix-test/password-${user}" { text = pw; mode = "0400"; }) passwords;

      environment.systemPackages = [ pkgs.curl dbDump ]; # mas-admin comes from modules/matrix.nix
    };

    vps = { lib, pkgs, ... }: {
      virtualisation.vlans = [ 2 ];
      networking.interfaces.eth1.ipv4.addresses = lib.mkForce [{ address = "192.168.2.10"; prefixLength = 24; }];
      networking.primaryIPAddress = lib.mkForce "192.168.2.10";
      networking.wireguard.interfaces.wg0 = {
        ips = [ "10.77.0.1/24" ];
        listenPort = 51820;
        privateKeyFile = toString (pkgs.writeText "vps-key" vpsKey.privateKey);
        peers = [{ publicKey = laptopKey.publicKey; allowedIPs = [ "10.77.0.2/32" ]; }];
      };
      networking.firewall.allowedUDPPorts = [ 51820 ];
      # Clients on the VPS reach its own Caddy for every name.
      networking.hosts."127.0.0.1" = [ server "account.${server}" ];
      services.caddy = {
        enable = true;
        configFile = caddyfile;
      };
      environment.systemPackages = [ pkgs.curl ];
    };

    lan = { lib, pkgs, ... }: {
      virtualisation.vlans = [ 1 ];
      networking.interfaces.eth1.ipv4.addresses = lib.mkForce [{ address = "192.168.1.4"; prefixLength = 24; }];
      environment.systemPackages = [ pkgs.curl ];
    };
  };

  testScript = ''
    import json
    import shlex
    from datetime import timedelta
    from urllib.parse import quote

    server = "${server}"
    pw = json.loads('${builtins.toJSON passwords}')
    ca = None

    def req(method, url, body=None, token=None):
        """Request `url` from the VPS (through its Caddy); return (status, parsed or raw body)."""
        cmd = f"curl -sS --max-time 20 --cacert {ca} -o /tmp/body -w '%{{http_code}}' -X {method} {shlex.quote(url)}"
        if body is not None:
            cmd += f" -H 'Content-Type: application/json' -d {shlex.quote(json.dumps(body))}"
        if token is not None:
            cmd += f" -H 'Authorization: Bearer {token}'"
        code = int(vps.succeed(cmd).strip())
        raw = vps.succeed("cat /tmp/body")
        try:
            return code, json.loads(raw)
        except ValueError:
            return code, raw

    def login(user, password):
        return req("POST", f"https://{server}/_matrix/client/v3/login", {
            "type": "m.login.password",
            "identifier": {"type": "m.id.user", "user": user},
            "password": password,
        })

    def token(user, password):
        code, body = login(user, password)
        assert code == 200 and "access_token" in body, f"login {user}: {code} {body}"
        code, me = req("GET", f"https://{server}/_matrix/client/v3/account/whoami", token=body["access_token"])
        assert code == 200 and me["user_id"] == f"@{user}:{server}", f"whoami {user}: {code} {me}"
        return body["access_token"]

    def messages(tok, room):
        code, body = req("GET", f"https://{server}/_matrix/client/v3/rooms/{quote(room, safe="")}/messages?dir=b&limit=50", token=tok)
        assert code == 200, f"messages: {code} {body}"
        return [e["content"].get("body") for e in body["chunk"] if e["type"] == "m.room.message"]

    def wait_matrix_up():
        laptop.wait_for_unit("matrix-synapse.service")
        laptop.wait_for_unit("matrix-authentication-service.service")
        laptop.wait_until_succeeds("curl -fsS http://127.0.0.1:8091/health")
        vps.wait_until_succeeds(f"curl -fsS --max-time 5 --cacert {ca} https://{server}/_matrix/client/versions", timeout=timedelta(seconds=60))

    start_all()

    with subtest("services_up"):
        for unit in ["postgresql.service", "matrix-synapse.service", "matrix-authentication-service.service", "matrix-accounts.timer"]:
            laptop.wait_for_unit(unit, timeout=timedelta(seconds=180))
        # The accounts unit runs from its timer (2 min after boot); start it now that MAS is healthy.
        laptop.wait_until_succeeds("curl -fsS http://127.0.0.1:8091/health", timeout=timedelta(seconds=60))
        laptop.succeed("systemctl start matrix-accounts.service")
        laptop.succeed("test \"$(systemctl show -p Result --value matrix-accounts.service)\" = success")
        laptop.succeed("journalctl -b -u matrix-accounts.service | grep -qx '.*created: indegrowl'")
        laptop.succeed("journalctl -b -u matrix-accounts.service | grep -qx '.*created: lunastixx'")
        vps.wait_for_unit("caddy.service")
        vps.wait_until_succeeds("ping -c 1 -W 2 10.77.0.2", timeout=timedelta(seconds=60))
        vps.wait_until_succeeds("find /var/lib/caddy -name root.crt | grep -q .", timeout=timedelta(seconds=60))
        ca = vps.succeed("find /var/lib/caddy -path '*/authorities/local/root.crt'").strip()
        wait_matrix_up()

    with subtest("login_through_caddy"):
        tok_i = token("indegrowl", pw["indegrowl"])
        tok_l = token("lunastixx", pw["lunastixx"])
        # MAS merged its runtime file over the store config: it serves the real public base.
        code, oidc = req("GET", f"https://account.{server}/.well-known/openid-configuration")
        assert code == 200 and oidc["issuer"] == f"https://account.{server}/", f"{code} {oidc}"
        # The logins went to MAS (its compatibility layer), not to Synapse.
        n = laptop.succeed("runuser -u postgres -- psql -tA -d matrix-authentication-service -c 'SELECT count(*) FROM compat_sessions'").strip()
        assert int(n) >= 2, f"compat sessions in MAS: {n}"

    with subtest("message_round_trip"):
        code, body = req("POST", f"https://{server}/_matrix/client/v3/createRoom",
                         {"preset": "private_chat", "name": "test room", "invite": [f"@lunastixx:{server}"]}, tok_i)
        assert code == 200, f"createRoom: {code} {body}"
        room = body["room_id"]  # room version 12: a hash, no server name in it
        code, state = req("GET", f"https://{server}/_matrix/client/v3/rooms/{quote(room, safe="")}/state", token=tok_i)
        assert code == 200, f"state: {code} {state}"
        assert not [e for e in state if e["type"] == "m.room.encryption"], "the room is encrypted"
        code, body = req("POST", f"https://{server}/_matrix/client/v3/join/{quote(room, safe="")}", {}, tok_l)
        assert code == 200, f"join: {code} {body}"
        code, body = req("PUT", f"https://{server}/_matrix/client/v3/rooms/{quote(room, safe="")}/send/m.room.message/t1",
                         {"msgtype": "m.text", "body": "hello from indegrowl"}, tok_i)
        assert code == 200, f"send: {code} {body}"
        assert "hello from indegrowl" in messages(tok_l, room)
        code, body = req("PUT", f"https://{server}/_matrix/client/v3/rooms/{quote(room, safe="")}/send/m.room.message/t2",
                         {"msgtype": "m.text", "body": "hello back from lunastixx"}, tok_l)
        assert code == 200, f"send: {code} {body}"
        assert "hello back from lunastixx" in messages(tok_i, room)

    with subtest("sliding_sync_advertised"):
        code, body = req("GET", f"https://{server}/_matrix/client/versions")
        assert code == 200 and body["unstable_features"].get("org.matrix.simplified_msc3575") is True, f"{code} {body}"

    with subtest("signup_refused"):
        code, body = req("POST", f"https://{server}/_matrix/client/v3/register",
                         {"username": "intruder", "password": "intruder-password-1", "auth": {"type": "m.login.dummy"}})
        assert code != 200, f"register: {code} {body}"
        code, body = req("GET", f"https://account.{server}/register")
        assert code != 200, f"MAS /register: {code}"  # 303 to the login page
        code, _ = login("intruder", "intruder-password-1")
        assert code == 403, f"intruder login: {code}"

    with subtest("well_known"):
        out = vps.succeed(f"curl -sS -i --cacert {ca} https://{server}/.well-known/matrix/client")
        print(out)
        head, _, payload = out.replace("\r", "").partition("\n\n")
        assert head.startswith("HTTP/2 200"), head
        assert "access-control-allow-origin: *" in head.lower(), head
        assert json.loads(payload) == {"m.homeserver": {"base_url": f"https://{server}"}}, payload
        code, _ = req("GET", f"https://{server}/.well-known/matrix/server")
        assert code == 404, code

    with subtest("not_exposed"):
        for path in ["/_synapse/admin/v1/server_version", "/_matrix/federation/v1/version"]:
            code, body = req("GET", f"https://{server}{path}")
            assert code == 404, f"{path} through Caddy: {code} {body}"
        laptop.succeed("curl -s -o /dev/null -w '%{http_code}' http://127.0.0.1:8008/_matrix/federation/v1/version | grep -qx 404")
        vps.succeed("curl -s -o /dev/null -w '%{http_code}' http://10.77.0.2:8008/_matrix/federation/v1/version | grep -qx 404")
        laptop.fail("ss -ltn | grep -q ':8448 '")

    with subtest("ports_tunnel_only"):
        lan.succeed("ping -c 1 -W 2 192.168.1.5")  # the laptop is there
        lan.fail("curl -sS --max-time 5 -o /dev/null http://192.168.1.5:8008/")
        lan.fail("curl -sS --max-time 5 -o /dev/null http://192.168.1.5:8090/")
        lan.fail("curl -sS --max-time 5 -o /dev/null http://192.168.1.5:8091/health")
        vps.succeed("curl -sS --max-time 5 -o /dev/null http://10.77.0.2:8008/_matrix/client/versions")
        vps.succeed("curl -sS --max-time 5 -o /dev/null http://10.77.0.2:8090/")
        vps.fail("curl -sS --max-time 5 -o /dev/null http://10.77.0.2:8091/health")  # health is local only
        laptop.succeed("ss -ltn | grep -q '127.0.0.1:8091 '")

    with subtest("accounts_unit_never_resets_password"):
        new = "lunastixx-changed-in-the-app"
        laptop.succeed(f"mas-admin manage set-password --ignore-complexity lunastixx {new}")
        since = laptop.succeed("date +%s").strip()
        laptop.succeed("systemctl restart matrix-accounts.service")  # fails if the run fails
        run = laptop.succeed(f"journalctl -u matrix-accounts.service --since @{since}")
        assert "Finished" in run and "created:" not in run, run
        token("lunastixx", new)
        code, body = login("lunastixx", pw["lunastixx"])
        assert code == 403, f"old password: {code} {body}"
        pw["lunastixx"] = new

    with subtest("switch_never_waits_on_accounts"):
        # Only the timer starts the accounts unit; nothing a switch starts waits on MAS.
        laptop.succeed("systemctl is-active matrix-accounts.timer")
        laptop.fail("systemctl show -p WantedBy --value matrix-accounts.service | grep -q multi-user.target")
        laptop.fail("systemctl show -p Wants --value multi-user.target | grep -q matrix-accounts")
        # MAS stopped (maintenance): a run fails at once and leaves MAS stopped.
        laptop.succeed("systemctl stop matrix-authentication-service.service")
        rc, out = laptop.execute("timeout 20 systemctl start matrix-accounts.service 2>&1")
        assert rc not in (0, 124), f"start with MAS stopped: exit {rc} {out}"  # 124: it blocked
        laptop.fail("systemctl is-active matrix-authentication-service.service")
        laptop.fail("systemctl list-jobs --no-legend | grep -q matrix-")
        # MAS running but unhealthy: a run as the timer starts it (no waiting) waits on MAS, and
        # what a switch does meanwhile (reload, start or restart the timer) returns at once.
        laptop.succeed("systemctl start matrix-authentication-service.service")
        laptop.succeed("nft add table inet masdown; nft add chain inet masdown out '{ type filter hook output priority 0; }'; nft add rule inet masdown out tcp dport 8091 reject with tcp reset")
        laptop.succeed("timeout 20 systemctl start --no-block matrix-accounts.service")
        laptop.wait_until_succeeds("systemctl show -p ActiveState --value matrix-accounts.service | grep -qx activating", timeout=timedelta(seconds=30))
        laptop.succeed("timeout 20 systemctl daemon-reload")
        laptop.succeed("timeout 20 systemctl restart matrix-accounts.timer")
        nxt = laptop.succeed("systemctl show -p NextElapseUSecMonotonic --value matrix-accounts.timer").strip()
        assert nxt not in ("", "infinity"), f"the timer has no next run: {nxt!r}"
        laptop.succeed("systemctl show -p ActiveState --value matrix-accounts.service | grep -qx activating")  # still waiting on MAS
        laptop.succeed("nft delete table inet masdown")
        laptop.wait_until_succeeds("test \"$(systemctl show -p ActiveState --value matrix-accounts.service)\" = inactive", timeout=timedelta(seconds=90))
        laptop.succeed("test \"$(systemctl show -p Result --value matrix-accounts.service)\" = success")
        laptop.succeed("systemctl is-active matrix-accounts.timer")
        laptop.fail("systemctl list-jobs --no-legend | grep -q matrix-accounts.service")

    with subtest("missing_runtime_config_blocks_start"):
        laptop.succeed("mv /etc/matrix-test/synapse-runtime.yaml /etc/matrix-test/synapse-runtime.yaml.away")
        laptop.fail("systemctl restart matrix-synapse.service")
        laptop.fail("systemctl is-active matrix-synapse.service")
        laptop.fail("curl -sS --max-time 5 http://127.0.0.1:8008/_matrix/client/versions")
        print(laptop.succeed("journalctl -b -u matrix-synapse.service | tail -n 30"))
        laptop.succeed("journalctl -b -u matrix-synapse.service | grep -q \"FileNotFoundError: .*'/etc/matrix-test/synapse-runtime.yaml'\"")
        laptop.fail("journalctl -b -u matrix-synapse.service | grep -q unset.invalid")
        laptop.succeed("journalctl -b -u matrix-synapse.service | grep -q 'Server hostname: ${server}'")
        laptop.succeed("systemctl stop matrix-synapse.service; systemctl reset-failed matrix-synapse.service")
        laptop.succeed("mv /etc/matrix-test/synapse-runtime.yaml.away /etc/matrix-test/synapse-runtime.yaml")
        laptop.succeed("systemctl restart matrix-synapse.service")
        wait_matrix_up()
        token("indegrowl", pw["indegrowl"])
        # Nothing persisted carries the stand-in name: Synapse's and MAS's databases and data.
        laptop.succeed("runuser -u postgres -- psql -tA -d matrix-synapse -c 'SELECT name FROM users ORDER BY name' | grep -qx '@indegrowl:${server}'")
        for db in ["matrix-synapse", "matrix-authentication-service"]:
            laptop.fail(f"runuser -u postgres -- pg_dump {db} | grep -q unset.invalid")
        laptop.fail("grep -rq unset.invalid /var/lib/matrix-synapse")

    with subtest("dump_and_restore"):
        laptop.succeed("db-dump.sh /var/lib/db-dumps matrix-synapse matrix-authentication-service")
        laptop.succeed("test -s /var/lib/db-dumps/matrix-synapse.dump -a -s /var/lib/db-dumps/matrix-authentication-service.dump")
        # The timer too (harmless: a run would fail at once while MAS is stopped).
        laptop.succeed("systemctl stop matrix-accounts.timer matrix-accounts.service matrix-authentication-service.service matrix-synapse.service")
        for db, owner in [("matrix-synapse", "matrix-synapse"), ("matrix-authentication-service", "matrix-authentication-service")]:
            laptop.succeed(f"runuser -u postgres -- dropdb {db}")
            laptop.succeed(f"runuser -u postgres -- createdb -O {owner} {db}")
            laptop.succeed(f"runuser -u postgres -- pg_restore --exit-on-error -d {db} < /var/lib/db-dumps/{db}.dump")  # the dump dir is root's
        laptop.succeed("systemctl start matrix-synapse.service matrix-authentication-service.service")
        wait_matrix_up()
        laptop.succeed("systemctl start matrix-accounts.service")
        laptop.succeed("test \"$(systemctl show -p Result --value matrix-accounts.service)\" = success")
        laptop.succeed("systemctl start matrix-accounts.timer")
        tok_i = token("indegrowl", pw["indegrowl"])
        tok_l = token("lunastixx", pw["lunastixx"])  # the changed password, from the dump
        assert "hello from indegrowl" in messages(tok_l, room)
        assert "hello back from lunastixx" in messages(tok_i, room)

    with subtest("wordle_bot"):
        import time
        from datetime import date, datetime, timezone
        ist = timezone(timedelta(hours=5, minutes=30))
        bot = f"@wordle:{server}"

        def now_ist():
            return datetime.fromtimestamp(int(laptop.succeed("date +%s").strip()), ist)
        # Not across an IST midnight: the puzzle of the day must stay the same during the subtest.
        while now_ist().hour == 23 and now_ist().minute >= 55:
            time.sleep(30)
        today = (now_ist().date() - date(2021, 6, 19)).days

        def share(score):
            n = 6 if score == "X" else score
            rows = ["⬛🟨⬛⬛⬛"] * (n - 1) + (["⬛⬛⬛⬛⬛"] if score == "X" else ["🟩🟩🟩🟩🟩"])
            return f"Wordle {today:,} {score}/6\n\n" + "\n".join(rows)

        def url(room_id, path):
            return f"https://{server}/_matrix/client/v3/rooms/{quote(room_id, safe="")}{path}"

        txn = iter(range(1000))
        def send(tok, room_id, content):
            code, body = req("PUT", url(room_id, f"/send/m.room.message/w{next(txn)}"), content, tok)
            assert code == 200, f"send: {code} {body}"
            return body["event_id"]

        def board(tok, room_id):
            """The bot's pinned board text as Element X shows it (latest edit), or None."""
            code, pins = req("GET", url(room_id, "/state/m.room.pinned_events"), token=tok)
            if code != 200:
                return None
            for eid in pins["pinned"]:
                code, ev = req("GET", url(room_id, f"/event/{quote(eid, safe="")}"), token=tok)
                if code != 200 or ev["sender"] != bot:
                    continue
                code, rel = req("GET", url(room_id, f"/relations/{quote(eid, safe="")}/m.replace?dir=b&limit=1").replace("/client/v3/", "/client/v1/"), token=tok)
                assert code == 200, f"relations: {code} {rel}"
                return rel["chunk"][0]["content"]["m.new_content"]["body"] if rel["chunk"] else ev["content"]["body"]
            return None

        def wait_board(tok, room_id, want):
            got = None
            for _ in range(60):
                got = board(tok, room_id)
                if got == want:
                    return
                time.sleep(1)
            raise AssertionError(f"board: {got!r}, want {want!r}")

        def bot_originals(tok, room_id):
            code, body = req("GET", url(room_id, "/messages?dir=b&limit=100"), token=tok)
            assert code == 200, f"messages: {code} {body}"
            return [e for e in body["chunk"] if e["type"] == "m.room.message" and e["sender"] == bot
                    and "m.relates_to" not in e["content"]]

        # The room: public, alias #wordle, luna in it, the bot a moderator.
        code, body = req("POST", f"https://{server}/_matrix/client/v3/createRoom",
                         {"preset": "public_chat", "room_alias_name": "wordle", "name": "Wordle"}, tok_i)
        assert code == 200, f"createRoom: {code} {body}"
        wroom = body["room_id"]
        code, body = req("POST", f"https://{server}/_matrix/client/v3/join/{quote(wroom, safe="")}", {}, tok_l)
        assert code == 200, f"join: {code} {body}"
        code, pl = req("GET", url(wroom, "/state/m.room.power_levels"), token=tok_i)
        pl.setdefault("users", {})[bot] = 50
        code, body = req("PUT", url(wroom, "/state/m.room.power_levels"), pl, tok_i)
        assert code == 200, f"power levels: {code} {body}"

        send(tok_i, wroom, {"msgtype": "m.text", "body": share(4)})
        config = {"homeserver": "http://127.0.0.1:8008", "mas": "http://127.0.0.1:8090", "user": "wordle",
                  "device_id": "WORDLEBOT", "display_name": "Wordle", "room": f"#wordle:{server}",
                  "players": {f"@indegrowl:{server}": "I", f"@lunastixx:{server}": "L"}, "start_puzzle": today}
        laptop.succeed(f"install -m 0400 /dev/stdin /etc/matrix-test/wordle-bot.json <<< {shlex.quote(json.dumps(config))}")
        laptop.succeed("systemctl start wordle-bot.service")
        wait_board(tok_i, wroom, "I: 🔥1 🏆1 · L: 🔥0 🏆0")

        send(tok_l, wroom, {"msgtype": "m.text", "body": share("X")})
        wait_board(tok_i, wroom, "I: 🔥1 🏆1 · L: 🔥1 🏆0")

        # Not results: chat, and a reply quoting a result. The board stays as it is.
        send(tok_l, wroom, {"msgtype": "m.text", "body": "Wordle is fun"})
        first = bot_originals(tok_i, wroom)[0]["event_id"]
        send(tok_l, wroom, {"msgtype": "m.text", "body": share(2),
                            "m.relates_to": {"m.in_reply_to": {"event_id": first}}})
        time.sleep(5)
        assert board(tok_i, wroom) == "I: 🔥1 🏆1 · L: 🔥1 🏆0"

        # A restart rebuilds from the room: still one board, same text, one bot session.
        laptop.succeed("systemctl restart wordle-bot.service")
        time.sleep(10)
        wait_board(tok_i, wroom, "I: 🔥1 🏆1 · L: 🔥1 🏆0")
        assert len(bot_originals(tok_i, wroom)) == 1, bot_originals(tok_i, wroom)
        n = laptop.succeed("runuser -u postgres -- psql -tA -d matrix-authentication-service -c "
                           "\"SELECT count(*) FROM compat_sessions s JOIN users u USING (user_id) "
                           "WHERE u.username = 'wordle' AND s.finished_at IS NULL\"").strip()
        assert int(n) <= 1, f"open wordle sessions: {n}"

        # The journal carries no result text and no token.
        laptop.succeed("journalctl -u wordle-bot.service | grep -q 'board: '")
        laptop.fail("journalctl -u wordle-bot.service | grep -qE '🟩🟩🟩🟩🟩|mct_|syt_'")
  '';
}
