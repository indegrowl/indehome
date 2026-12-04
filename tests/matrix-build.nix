# VM test: the Matrix import's build-and-move path, with plain curl posts in place of the importer.
# `laptop` runs phase 1's Postgres, Synapse and MAS (the repo's modules, test runtime files for the
# stand-in server name matrix.home.test) plus matrix-move and mas-admin. `build` is the desktop's
# build VM (modules/matrix-build.nix: MAS off, the import appservice, fast Postgres) with /work a
# plain directory. Files go between them through the test driver's shared directory (/tmp/shared
# in every machine), as the owner copies them over the LAN.
# It settles: an appservice posts as both users at given times in a MAS-off Synapse; that
# database then works under MAS on the laptop; move and rollback behave.
{ pkgs, inputs }:
let
  server = "matrix.home.test";
  masSecret = "test-mas-shared-secret";
  passwords = {
    indegrowl = "indegrowl-first-password";
    lunastixx = "lunastixx-first-password";
  };
  asToken = "test-as-token-0123456789abcdef";
  hsToken = "test-hs-token-0123456789abcdef";

  signingKey = pkgs.runCommand "mas-test-signing-key" { nativeBuildInputs = [ pkgs.openssl ]; } ''
    openssl genrsa -out $out 2048
  '';

  # The laptop's runtime files: the same keys as the sops templates in modules/matrix.nix.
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

  # The build's work-folder files, as scripts/matrix-build.sh prepare writes them.
  buildRuntime = pkgs.writeText "build-synapse-runtime.yaml" ''
    server_name: "${server}"
    public_baseurl: "https://${server}/"
  '';
  registration = pkgs.writeText "registration.yaml" ''
    id: matrix-import
    url: null
    as_token: "${asToken}"
    hs_token: "${hsToken}"
    sender_localpart: matrix-import
    rate_limited: false
    namespaces:
      users:
        - exclusive: false
          regex: "^@(indegrowl|lunastixx):.*$"
  '';
in
pkgs.testers.runNixOSTest {
  name = "matrix-build";
  node.specialArgs = { inherit inputs; };
  nodes = {
    laptop = { lib, pkgs, ... }: {
      imports = [ ../modules/secrets.nix ../modules/postgres.nix ../modules/matrix.nix ];
      users.users.home.isNormalUser = true; # secrets.nix sets its password file; base.nix (not imported) declares it
      virtualisation.vlans = [ 1 ];
      networking.nftables.enable = true;
      networking.firewall.enable = true;
      virtualisation.memorySize = 2048;

      indehome.matrix = {
        synapseRuntimeConfig = "/etc/matrix-test/synapse-runtime.yaml";
        masRuntimeConfig = "/etc/matrix-test/mas-runtime.yaml";
        masSigningKeyFile = "/etc/matrix-test/mas-signing-key";
        accounts = lib.mapAttrs (user: _: "/etc/matrix-test/password-${user}") passwords;
      };
      environment.etc = {
        "matrix-test/synapse-runtime.yaml" = { source = synapseRuntime; mode = "0400"; user = "matrix-synapse"; };
        "matrix-test/mas-runtime.yaml" = { source = masRuntime; mode = "0400"; };
        "matrix-test/mas-signing-key" = { source = signingKey; mode = "0400"; };
      } // lib.mapAttrs' (user: pw: lib.nameValuePair "matrix-test/password-${user}" { text = pw; mode = "0400"; }) passwords;
      environment.systemPackages = [ pkgs.curl ]; # mas-admin and matrix-move come from modules/matrix.nix
    };

    build = { lib, ... }: {
      imports = [ ../modules/matrix-build.nix ];
      indehome.matrixBuild.share = false;
      virtualisation.vlans = [ 1 ];
      # Smaller than the real VM: the test posts a handful of events.
      virtualisation.memorySize = lib.mkForce 2048;
      virtualisation.cores = lib.mkForce 2;
      virtualisation.diskSize = lib.mkForce 4096;
    };
  };

  testScript = ''
    import json
    import shlex
    from datetime import timedelta
    from urllib.parse import quote

    server = "${server}"
    pw = json.loads('${builtins.toJSON passwords}')
    AS = "${asToken}"
    ind = f"@indegrowl:{server}"
    lun = f"@lunastixx:{server}"
    TS = 1660494986000
    HS = "http://127.0.0.1:8008"
    PNG = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg=="

    def req(node, method, url, body=None, token=None, upload=None):
        """Request `url` on `node`; return (status, parsed or raw body). The raw body stays in /tmp/body."""
        cmd = f"curl -sS --max-time 30 -o /tmp/body -w '%{{http_code}}' -X {method} {shlex.quote(url)}"
        if body is not None:
            cmd += f" -H 'Content-Type: application/json' -d {shlex.quote(json.dumps(body))}"
        if upload is not None:
            cmd += f" -H 'Content-Type: image/png' --data-binary @{upload}"
        if token is not None:
            cmd += f" -H 'Authorization: Bearer {token}'"
        code = int(node.succeed(cmd).strip())
        raw = node.succeed("cat /tmp/body")
        try:
            return code, json.loads(raw)
        except ValueError:
            return code, raw

    def ok(node, method, url, body=None, token=None, upload=None):
        code, out = req(node, method, url, body, token, upload)
        assert code == 200, f"{method} {url}: {code} {out}"
        return out

    def q(s):
        return quote(s, safe="")

    def as_url(path, user, ts=None):
        """A client-API URL on build as the appservice, posting as `user` (at `ts`)."""
        sep = "&" if "?" in path else "?"
        url = f"{HS}{path}{sep}user_id={q(user)}"
        return url + (f"&ts={ts}" if ts is not None else "")

    def token(user):
        """Log in on the laptop through MAS (its compatibility login), as clients do via Caddy."""
        body = ok(laptop, "POST", "http://127.0.0.1:8090/_matrix/client/v3/login", {
            "type": "m.login.password",
            "identifier": {"type": "m.id.user", "user": user},
            "password": pw[user],
        })
        tok = body["access_token"]
        me = ok(laptop, "GET", f"{HS}/_matrix/client/v3/account/whoami", token=tok)
        assert me["user_id"] == f"@{user}:{server}", me
        return tok

    def events(tok, room):
        out = ok(laptop, "GET", f"{HS}/_matrix/client/v3/rooms/{q(room)}/messages?dir=b&limit=100", token=tok)
        return out["chunk"]

    def joined(tok):
        return ok(laptop, "GET", f"{HS}/_matrix/client/v3/joined_rooms", token=tok)["joined_rooms"]

    def laptop_up():
        laptop.wait_for_unit("matrix-synapse.service")
        laptop.wait_until_succeeds(f"curl -fsS {HS}/_matrix/client/versions", timeout=timedelta(seconds=90))
        laptop.wait_until_succeeds("curl -fsS http://127.0.0.1:8091/health", timeout=timedelta(seconds=60))

    def last_percent(node, log="/tmp/move.log"):
        """Where pv's bar ended in `log` (holding one pv run)."""
        return int(node.succeed(f"tr '\\r' '\\n' < {log} | grep -o '[0-9]*%' | tail -n 1 | tr -d %").strip() or "0")

    def synapse_store_path(node):
        return node.succeed("systemctl show -p ExecStart --value matrix-synapse.service | grep -o '/nix/store/[a-z0-9]*-matrix-synapse-[0-9.]*' | head -1").strip()

    start_all()

    with subtest("laptop_up"):
        for unit in ["postgresql.service", "matrix-synapse.service", "matrix-authentication-service.service"]:
            laptop.wait_for_unit(unit, timeout=timedelta(seconds=180))
        laptop_up()
        laptop.succeed("systemctl start matrix-accounts.service")
        laptop.succeed("test \"$(systemctl show -p Result --value matrix-accounts.service)\" = success")

    with subtest("snapshot_from_laptop"):
        tok_i = token("indegrowl")
        snap_room = ok(laptop, "POST", f"{HS}/_matrix/client/v3/createRoom", {"preset": "private_chat"}, tok_i)["room_id"]
        ok(laptop, "PUT", f"{HS}/_matrix/client/v3/rooms/{q(snap_room)}/send/m.room.message/s1",
           {"msgtype": "m.text", "body": "before the snapshot"}, tok_i)
        laptop.succeed("matrix-move snapshot 2>/tmp/move.log")
        print(laptop.succeed("cat /tmp/move.log"))
        print(f"snapshot dump progress ended at {last_percent(laptop)}%")
        laptop.fail("systemctl is-active matrix-synapse.service")
        laptop.succeed("systemctl is-active matrix-authentication-service.service")  # MAS untouched
        laptop.succeed("test -s /var/lib/matrix-move/snapshot.dump -a -s /var/lib/matrix-move/signing.key -a -e /var/lib/matrix-move/media.list")
        laptop.succeed("test \"$(stat -c %a /var/lib/matrix-move)\" = 700")
        laptop.succeed("cmp /var/lib/matrix-move/signing.key /var/lib/matrix-synapse/homeserver.signing.key")
        # To the desktop (here: the driver's shared directory).
        laptop.succeed("mkdir -p /tmp/shared/snap && cp /var/lib/matrix-move/snapshot.dump /var/lib/matrix-move/signing.key /tmp/shared/snap/")

    with subtest("failed_restore_keeps_synapse_down"):
        build.wait_for_unit("multi-user.target")
        # Without a snapshot the first boot's restore failed, and Synapse never started.
        build.fail("systemctl is-active matrix-build-db.service")
        build.fail("systemctl is-active matrix-synapse.service")
        build.succeed("journalctl -u matrix-build-db.service | grep -q 'no snapshot.dump in /work'")
        # The work folder as scripts/matrix-build.sh prepare and the owner fill it: root's files
        # (the desktop user's, on the share), which Synapse never owns.
        build.succeed(
            "install -m 0600 /tmp/shared/snap/signing.key /work/",
            "install -m 0600 ${buildRuntime} /work/synapse-runtime.yaml",
            "install -m 0600 ${registration} /work/registration.yaml",
            "mkdir -p /work/media_store_seed/local_content/se/ed && echo seed > /work/media_store_seed/local_content/se/ed/file",
        )
        # A truncated snapshot: the restore fails, its messages stay in /work, Synapse stays down.
        build.succeed("head -c $(( $(stat -c %s /tmp/shared/snap/snapshot.dump) / 2 )) /tmp/shared/snap/snapshot.dump > /work/snapshot.dump")
        build.fail("systemctl start matrix-build-db.service")
        build.succeed("journalctl -u matrix-build-db.service | grep -q 'pg_restore failed; its messages are in /work/restore.err'")
        build.succeed("test -s /work/restore.err && test \"$(stat -c %a /work/restore.err)\" = 600")
        build.succeed("test ! -e /var/lib/postgresql/matrix-build-restored")
        build.fail("systemctl start matrix-synapse.service")
        build.fail("systemctl is-active matrix-synapse.service")
        # An import's progress in the work folder and a disk that never restored: never drop or
        # restore under it (here with a good snapshot), Synapse stays down.
        build.succeed("install -m 0600 /tmp/shared/snap/snapshot.dump /work/snapshot.dump && echo started > /work/state.sqlite")
        build.succeed("journalctl -u matrix-build-db.service | grep -c 'restoring snapshot.dump' > /tmp/restores")
        build.fail("systemctl start matrix-build-db.service")
        build.succeed("journalctl -u matrix-build-db.service | grep -q 'refusing to replace the database'")
        build.succeed("journalctl -u matrix-build-db.service | grep -c 'restoring snapshot.dump' | cmp - /tmp/restores")
        build.fail("systemctl is-active matrix-synapse.service")
        build.succeed("rm /work/state.sqlite")

    with subtest("build_from_snapshot"):
        build.succeed("systemctl start matrix-build-db.service")
        build.succeed("journalctl -u matrix-build-db.service | grep -q 'snapshot restored'")
        build.succeed("test -e /var/lib/postgresql/matrix-build-restored")
        build.succeed("test \"$(stat -c %U /var/lib/matrix-synapse/media_store/local_content/se/ed/file)\" = matrix-synapse")
        build.succeed("systemctl reset-failed matrix-synapse.service; systemctl start matrix-synapse.service")
        build.wait_until_succeeds(f"curl -fsS {HS}/_matrix/client/versions", timeout=timedelta(seconds=90))
        # The restore runs once: a restart (here with Synapse, which requires it, and an import's
        # state.sqlite in the work folder) keeps the database.
        build.succeed("echo started > /work/state.sqlite")
        before = build.succeed("journalctl -u matrix-build-db.service | grep -c 'restoring snapshot.dump'").strip()
        build.succeed("systemctl restart matrix-build-db.service matrix-synapse.service")
        build.wait_until_succeeds(f"curl -fsS {HS}/_matrix/client/versions", timeout=timedelta(seconds=90))
        n = build.succeed("journalctl -u matrix-build-db.service | grep -c 'restoring snapshot.dump'").strip()
        assert n == before, f"restored again: {before} -> {n}"
        build.succeed("systemctl is-active matrix-build-db.service")
        build.succeed("test -z \"$(find /work ! -user root)\"")  # Synapse never owns a file in /work
        # The laptop's Synapse, signing with the laptop's key, with no MAS.
        assert synapse_store_path(build) == synapse_store_path(laptop) != "", "different Synapse builds"
        build.succeed("cmp /run/matrix-synapse/signing.key /tmp/shared/snap/signing.key")
        build.succeed("journalctl -u matrix-synapse.service | grep -q 'Server hostname: ${server}'")
        build.fail("ss -ltn | grep -q ':8090 '")

        room = ok(build, "POST", as_url("/_matrix/client/v3/createRoom", ind), {
            "preset": "trusted_private_chat",
            "is_direct": True,
            "invite": [lun],
            "initial_state": [{"type": "m.room.history_visibility", "state_key": "", "content": {"history_visibility": "shared"}}],
        }, AS)["room_id"]
        ok(build, "POST", as_url(f"/_matrix/client/v3/join/{q(room)}", lun), {}, AS)
        send = as_url(f"/_matrix/client/v3/rooms/{q(room)}/send/m.room.message/txn-1", lun, TS)
        ev1 = ok(build, "PUT", send, {"msgtype": "m.text", "body": "built message"}, AS)["event_id"]
        again = ok(build, "PUT", send, {"msgtype": "m.text", "body": "built message"}, AS)["event_id"]
        assert again == ev1, f"txn retried: {again} != {ev1}"

        build.succeed(f"echo {PNG} | base64 -d > /tmp/pic.png")
        pic_sha = build.succeed("sha256sum < /tmp/pic.png").split()[0]
        mxc = ok(build, "POST", as_url("/_matrix/media/v3/upload?filename=pic.png", lun), token=AS, upload="/tmp/pic.png")["content_uri"]
        assert mxc.startswith(f"mxc://{server}/"), mxc
        ok(build, "PUT", as_url(f"/_matrix/client/v3/rooms/{q(room)}/send/m.room.message/txn-2", lun, TS + 1000),
           {"msgtype": "m.image", "body": "pic.png", "url": mxc, "info": {"mimetype": "image/png", "size": 70}}, AS)

        for me, other in [(ind, lun), (lun, ind)]:
            ok(build, "PUT", as_url(f"/_matrix/client/v3/user/{q(me)}/account_data/m.direct", me), {other: [room]}, AS)
            rule = as_url(f"/_matrix/client/v3/pushrules/global/room/{q(room)}", me)
            ok(build, "PUT", rule, {"actions": []}, AS)
            assert ok(build, "GET", rule, token=AS)["actions"] == [], "the room is not muted"
            ok(build, "DELETE", rule, token=AS)
            code, _ = req(build, "GET", rule, token=AS)
            assert code == 404, f"the mute rule is still there: {code}"

        # The build's dump and media store (scripts/matrix-build.sh dump), back to the laptop.
        # An earlier build's leftover: the dump's media copy is exactly the VM's media store.
        build.succeed("mkdir -p /work/media_store/old && echo orphan > /work/media_store/old/file")
        build.succeed("matrix-build-dump 2>/tmp/dump.log")
        build.succeed("test ! -e /work/media_store/old")
        build.succeed("diff -r /var/lib/matrix-synapse/media_store /work/media_store")
        print(build.succeed("cat /tmp/dump.log"))
        build.fail("systemctl is-active matrix-synapse.service")
        build.succeed("grep -q '%' /tmp/dump.log && grep -q 'to-chk=' /tmp/dump.log")  # pv and rsync progress
        build.succeed("test -z \"$(find /work ! -user root)\"")
        build.succeed(
            "mkdir -p /tmp/shared/build",
            "cp /work/build.dump /tmp/shared/build/",
            "cp -r /work/media_store /tmp/shared/build/",  # (-r: the shared dir cannot take ownership)
        )
        build.succeed("test -s /tmp/shared/build/media_store/local_content/se/ed/file")  # the seed
        build.succeed("test \"$(find /tmp/shared/build/media_store -type f | wc -l)\" -ge 2")  # and the upload

    with subtest("moved_db_works_with_mas"):
        laptop.succeed("find /var/lib/matrix-synapse/media_store -type f 2>/dev/null | sort > /tmp/media-before")
        laptop.succeed("matrix-move apply /tmp/shared/build 2>/tmp/move.log")
        print(laptop.succeed("cat /tmp/move.log"))
        laptop.succeed("grep -q '%' /tmp/move.log && grep -q 'to-chk=' /tmp/move.log")  # pv and rsync progress, on stderr
        # The snapshot is the way back: no new one over an applied build.
        out = laptop.fail("matrix-move snapshot 2>&1")
        assert "a build is applied; run 'matrix-move rollback' first" in out, out
        laptop.succeed("test -e /var/lib/matrix-move/applied")
        laptop.succeed("test ! -e /var/lib/matrix-move/restoring")  # the move completed
        laptop.succeed("test -z \"$(find /var/lib/matrix-synapse/media_store ! -user matrix-synapse)\"")
        laptop.succeed("find /var/lib/matrix-synapse/media_store -type f | sort | comm -23 /tmp/media-before - | wc -l | grep -qx 0")  # nothing deleted
        laptop_up()
        tok_i = token("indegrowl")
        tok_l = token("lunastixx")
        n = laptop.succeed("runuser -u postgres -- psql -tA -d matrix-authentication-service -c 'SELECT count(*) FROM compat_sessions'").strip()
        assert int(n) >= 3, f"compat sessions in MAS: {n}"
        for tok, me, other in [(tok_i, ind, lun), (tok_l, lun, ind)]:
            assert room in joined(tok), f"{me} is not in the built room"
            direct = ok(laptop, "GET", f"{HS}/_matrix/client/v3/user/{q(me)}/account_data/m.direct", token=tok)
            assert room in direct.get(other, []), f"{me}'s m.direct: {direct}"
        chunk = events(tok_i, room)
        msgs = [e for e in chunk if e["type"] == "m.room.message"]
        text = [e for e in msgs if e["content"].get("body") == "built message"]
        assert len(text) == 1, f"built message: {text}"
        assert text[0]["sender"] == lun and text[0]["origin_server_ts"] == TS, text[0]
        img = [e for e in msgs if e["content"].get("msgtype") == "m.image"]
        assert len(img) == 1 and img[0]["sender"] == lun and img[0]["origin_server_ts"] == TS + 1000, img
        media_id = img[0]["content"]["url"].split("/")[-1]
        code, _ = req(laptop, "GET", f"{HS}/_matrix/client/v1/media/download/{server}/{media_id}", token=tok_l)
        assert code == 200, f"download: {code}"
        assert laptop.succeed("sha256sum < /tmp/body").split()[0] == pic_sha, "the image changed"
        state = ok(laptop, "GET", f"{HS}/_matrix/client/v3/rooms/{q(room)}/state", token=tok_i)
        assert not [e for e in state if e["type"] == "m.room.encryption"], "the built room is encrypted"
        ok(laptop, "PUT", f"{HS}/_matrix/client/v3/rooms/{q(room)}/send/m.room.message/after-move",
           {"msgtype": "m.text", "body": "after the move"}, tok_i)
        assert "after the move" in [e["content"].get("body") for e in events(tok_l, room)]
        assert snap_room in joined(tok_i)
        assert "before the snapshot" in [e["content"].get("body") for e in events(tok_i, snap_room)]
        media_after_move = laptop.succeed("find /var/lib/matrix-synapse/media_store -type f | sort")

    with subtest("rollback_restores_snapshot"):
        laptop.succeed("matrix-move rollback 2>/tmp/move.log")
        print(laptop.succeed("cat /tmp/move.log"))
        laptop.succeed("test ! -e /var/lib/matrix-move/applied -a ! -e /var/lib/matrix-move/restoring")
        laptop_up()
        tok_i = token("indegrowl")
        rooms = joined(tok_i)
        assert room not in rooms, "the built room survived the rollback"
        assert snap_room in rooms, "the snapshot room is gone"
        assert "before the snapshot" in [e["content"].get("body") for e in events(tok_i, snap_room)]
        # The build's media stays on disk (unreferenced), never deleted.
        assert laptop.succeed("find /var/lib/matrix-synapse/media_store -type f | sort") == media_after_move, "media changed"

    with subtest("half_restored_db_never_starts_synapse"):
        # As a failed restore leaves it: the marker is there, so nothing starts Synapse (here an
        # explicit start, as a reboot, a switch or a secret's restartUnits would).
        laptop.succeed("systemctl stop matrix-synapse.service && touch /var/lib/matrix-move/restoring")
        laptop.succeed("systemctl start matrix-synapse.service")  # skipped: its condition fails
        laptop.fail("systemctl is-active matrix-synapse.service")
        laptop.succeed("test \"$(systemctl show -p ConditionResult --value matrix-synapse.service)\" = no")
        laptop.succeed("rm /var/lib/matrix-move/restoring && systemctl start matrix-synapse.service")
        laptop_up()
  '';
}
