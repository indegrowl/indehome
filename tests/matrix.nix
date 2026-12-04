# VM test: Matrix end to end. `laptop` runs Postgres, Synapse, MAS and the accounts unit with the
# repo's modules; its runtime config (normally rendered by sops) is test files for the stand-in
# domain home.test. `vps` is the other end of the WireGuard tunnel and runs Caddy with the
# Caddyfile from scripts/vps-matrix-setup.sh (plus local certificates); it is the client, so
# every request goes through Caddy and the tunnel as it would from a phone. `lan` sits next to the
# laptop on the home network and must not reach Synapse or MAS.
{ pkgs, inputs }:
let
  keys = import "${inputs.nixpkgs}/nixos/tests/wireguard/snakeoil-keys.nix";
  laptopKey = keys.peer0;
  vpsKey = keys.peer1;

  domain = "home.test";
  masSecret = "test-mas-shared-secret";
  passwords = {
    indegrowl = "indegrowl-first-password";
    lunastixx = "lunastixx-first-password";
  };

  signingKey = pkgs.runCommand "mas-test-signing-key" { nativeBuildInputs = [ pkgs.openssl ]; } ''
    openssl genrsa -out $out 2048
  '';

  # The same keys as the sops templates in modules/matrix.nix.
  synapseRuntime = pkgs.writeText "synapse-runtime.yaml" ''
    server_name: "${domain}"
    public_baseurl: "https://matrix.${domain}/"
    matrix_authentication_service:
      enabled: true
      endpoint: "http://127.0.0.1:8090/"
      secret: "${masSecret}"
  '';
  masRuntime = pkgs.writeText "mas-runtime.yaml" ''
    http:
      public_base: "https://account.${domain}/"
    matrix:
      homeserver: "${domain}"
      secret: "${masSecret}"
    secrets:
      encryption: "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
  '';

  caddyfile = pkgs.runCommand "Caddyfile" { nativeBuildInputs = [ pkgs.bash pkgs.coreutils pkgs.gawk ]; } ''
    { printf '{\n\tlocal_certs\n}\n\n'; bash ${../scripts/vps-matrix-setup.sh} caddyfile ${domain}; } > $out
  '';

  # mas-cli as the admin would run it: MAS's own user (peer auth to its database) and the same
  # config MAS runs with (store file with the credentials path filled in, then the runtime file).
  masAdmin = pkgs.writeShellScriptBin "mas-admin" ''
    set -eu
    store=$(grep -o '/nix/store/[^ ]*-config.yaml' "$(systemctl show -p ExecStartPre --value matrix-authentication-service.service | grep -o '/nix/store/[^ ;]*-mas-prepare' | head -1)" | head -1)
    exec systemd-run --quiet --wait --pipe --collect \
      -p DynamicUser=yes -p User=matrix-authentication-service \
      -p LoadCredential=config-0:/etc/matrix-test/mas-runtime.yaml \
      -p LoadCredential=signing-key:/etc/matrix-test/mas-signing-key \
      -p RuntimeDirectory=mas-admin \
      ${pkgs.bash}/bin/bash -c '${pkgs.gettext}/bin/envsubst "\$CREDENTIALS_DIRECTORY" < "$0" > "$RUNTIME_DIRECTORY/config.yaml" && exec ${pkgs.matrix-authentication-service}/bin/mas-cli "$@" --config "$RUNTIME_DIRECTORY/config.yaml" --config "$CREDENTIALS_DIRECTORY/config-0"' \
      "$store" "$@"
  '';

  dbDump = pkgs.writeShellScriptBin "db-dump.sh" (builtins.readFile ../pkgs/db-dump.sh);
in
pkgs.testers.runNixOSTest {
  name = "matrix";
  node.specialArgs = { inherit inputs; };
  nodes = {
    laptop = { lib, pkgs, ... }: {
      imports = [ ../modules/secrets.nix ../modules/postgres.nix ../modules/matrix.nix ];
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
      environment.etc = {
        "matrix-test/wg-key" = { text = laptopKey.privateKey; mode = "0400"; };
        "matrix-test/synapse-runtime.yaml" = { source = synapseRuntime; mode = "0400"; user = "matrix-synapse"; };
        "matrix-test/mas-runtime.yaml" = { source = masRuntime; mode = "0400"; };
        "matrix-test/mas-signing-key" = { source = signingKey; mode = "0400"; };
      } // lib.mapAttrs' (user: pw: lib.nameValuePair "matrix-test/password-${user}" { text = pw; mode = "0400"; }) passwords;

      environment.systemPackages = [ pkgs.curl masAdmin dbDump ];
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
      networking.hosts."127.0.0.1" = [ domain "matrix.${domain}" "account.${domain}" ];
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

    domain = "${domain}"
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
        return req("POST", f"https://matrix.{domain}/_matrix/client/v3/login", {
            "type": "m.login.password",
            "identifier": {"type": "m.id.user", "user": user},
            "password": password,
        })

    def token(user, password):
        code, body = login(user, password)
        assert code == 200 and "access_token" in body, f"login {user}: {code} {body}"
        code, me = req("GET", f"https://matrix.{domain}/_matrix/client/v3/account/whoami", token=body["access_token"])
        assert code == 200 and me["user_id"] == f"@{user}:{domain}", f"whoami {user}: {code} {me}"
        return body["access_token"]

    def messages(tok, room):
        code, body = req("GET", f"https://matrix.{domain}/_matrix/client/v3/rooms/{quote(room, safe="")}/messages?dir=b&limit=50", token=tok)
        assert code == 200, f"messages: {code} {body}"
        return [e["content"].get("body") for e in body["chunk"] if e["type"] == "m.room.message"]

    def wait_matrix_up():
        laptop.wait_for_unit("matrix-synapse.service")
        laptop.wait_for_unit("matrix-authentication-service.service")
        laptop.wait_until_succeeds("curl -fsS http://127.0.0.1:8091/health")
        vps.wait_until_succeeds(f"curl -fsS --max-time 5 --cacert {ca} https://matrix.{domain}/_matrix/client/versions", timeout=timedelta(seconds=60))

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
        code, oidc = req("GET", f"https://account.{domain}/.well-known/openid-configuration")
        assert code == 200 and oidc["issuer"] == f"https://account.{domain}/", f"{code} {oidc}"
        # The logins went to MAS (its compatibility layer), not to Synapse.
        n = laptop.succeed("runuser -u postgres -- psql -tA -d matrix-authentication-service -c 'SELECT count(*) FROM compat_sessions'").strip()
        assert int(n) >= 2, f"compat sessions in MAS: {n}"

    with subtest("message_round_trip"):
        code, body = req("POST", f"https://matrix.{domain}/_matrix/client/v3/createRoom",
                         {"preset": "private_chat", "name": "test room", "invite": [f"@lunastixx:{domain}"]}, tok_i)
        assert code == 200, f"createRoom: {code} {body}"
        room = body["room_id"]  # room version 12: a hash, no server name in it
        code, state = req("GET", f"https://matrix.{domain}/_matrix/client/v3/rooms/{quote(room, safe="")}/state", token=tok_i)
        assert code == 200, f"state: {code} {state}"
        assert not [e for e in state if e["type"] == "m.room.encryption"], "the room is encrypted"
        code, body = req("POST", f"https://matrix.{domain}/_matrix/client/v3/join/{quote(room, safe="")}", {}, tok_l)
        assert code == 200, f"join: {code} {body}"
        code, body = req("PUT", f"https://matrix.{domain}/_matrix/client/v3/rooms/{quote(room, safe="")}/send/m.room.message/t1",
                         {"msgtype": "m.text", "body": "hello from indegrowl"}, tok_i)
        assert code == 200, f"send: {code} {body}"
        assert "hello from indegrowl" in messages(tok_l, room)
        code, body = req("PUT", f"https://matrix.{domain}/_matrix/client/v3/rooms/{quote(room, safe="")}/send/m.room.message/t2",
                         {"msgtype": "m.text", "body": "hello back from lunastixx"}, tok_l)
        assert code == 200, f"send: {code} {body}"
        assert "hello back from lunastixx" in messages(tok_i, room)

    with subtest("sliding_sync_advertised"):
        code, body = req("GET", f"https://matrix.{domain}/_matrix/client/versions")
        assert code == 200 and body["unstable_features"].get("org.matrix.simplified_msc3575") is True, f"{code} {body}"

    with subtest("signup_refused"):
        code, body = req("POST", f"https://matrix.{domain}/_matrix/client/v3/register",
                         {"username": "intruder", "password": "intruder-password-1", "auth": {"type": "m.login.dummy"}})
        assert code != 200, f"register: {code} {body}"
        code, body = req("GET", f"https://account.{domain}/register")
        assert code != 200, f"MAS /register: {code}"  # 303 to the login page
        code, _ = login("intruder", "intruder-password-1")
        assert code == 403, f"intruder login: {code}"

    with subtest("well_known"):
        out = vps.succeed(f"curl -sS -i --cacert {ca} https://{domain}/.well-known/matrix/client")
        print(out)
        head, _, payload = out.replace("\r", "").partition("\n\n")
        assert head.startswith("HTTP/2 200"), head
        assert "access-control-allow-origin: *" in head.lower(), head
        assert json.loads(payload) == {"m.homeserver": {"base_url": f"https://matrix.{domain}"}}, payload
        code, _ = req("GET", f"https://{domain}/.well-known/matrix/server")
        assert code == 404, code

    with subtest("not_exposed"):
        for path in ["/_synapse/admin/v1/server_version", "/_matrix/federation/v1/version"]:
            code, body = req("GET", f"https://matrix.{domain}{path}")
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
        laptop.succeed("journalctl -b -u matrix-synapse.service | grep -q 'Server hostname: ${domain}'")
        laptop.succeed("systemctl stop matrix-synapse.service; systemctl reset-failed matrix-synapse.service")
        laptop.succeed("mv /etc/matrix-test/synapse-runtime.yaml.away /etc/matrix-test/synapse-runtime.yaml")
        laptop.succeed("systemctl restart matrix-synapse.service")
        wait_matrix_up()
        token("indegrowl", pw["indegrowl"])
        # Nothing persisted carries the stand-in name: Synapse's and MAS's databases and data.
        laptop.succeed("runuser -u postgres -- psql -tA -d matrix-synapse -c 'SELECT name FROM users ORDER BY name' | grep -qx '@indegrowl:${domain}'")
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
  '';
}
