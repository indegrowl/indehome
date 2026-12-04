# VM test: the Matrix import's build-and-move path, first with plain curl posts, then end to end
# with the importer (pkgs/matrix-import) on the synthetic fixtures (tests/matrix-import/fixtures.py).
# `laptop` runs phase 1's Postgres, Synapse and MAS (the repo's modules, test runtime files for the
# stand-in server name matrix.home.test) plus matrix-move and mas-admin. `build` is the desktop's
# build VM (modules/matrix-build.nix: MAS off, the import appservice, fast Postgres) with /work a
# plain directory. Files go between them through the test driver's shared directory (/tmp/shared
# in every machine), as the owner copies them over the LAN.
# It settles: an appservice posts as both users at given times in a MAS-off Synapse; that
# database then works under MAS on the laptop; move and rollback behave; the importer builds the
# room exactly (also across a Synapse restart and a lost answer) and it reads right through MAS;
# nothing anywhere quotes the fixtures' text.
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

  # The import's fixtures (tests/matrix-import/fixtures.py: synthetic, every text SECRET-) written
  # into SRC as the owner's exports, WORK/config.json pointing at them, and on stdout what the room
  # must hold, read with the importer's own readers: IDs, senders, times, kinds and the media's
  # sha256 only, never text.
  fixtureRunner = pkgs.writeText "matrix-import-fixtures.py" ''
    import hashlib
    import json
    import sys
    from pathlib import Path

    sys.path[:0] = ["${../pkgs/matrix-import}", "${./matrix-import}"]
    from fixtures import make_msgstore, make_telegram_export
    from model import merge
    from telegram import read_telegram
    from whatsapp import read_whatsapp

    src, work = Path(sys.argv[1]), Path(sys.argv[2])
    people = make_telegram_export(src / "telegram")
    (src / "wa").mkdir(parents=True)
    chats = make_msgstore(src / "msgstore.db", src / "wa")
    cfg = {"homeserver": "http://127.0.0.1:8008", "as_token_file": str(work / "as_token"),
           "state": str(work / "state.sqlite"),
           "telegram": {"export": str(src / "telegram"), "people": people},
           "whatsapp": {"db": str(src / "msgstore.db"), "media_root": str(src / "wa"), "chats": chats}}
    (work / "config.json").write_text(json.dumps(cfg))
    msgs = list(merge(read_whatsapp(src / "msgstore.db", src / "wa", chats),
                      read_telegram(src / "telegram", people)))
    seen, out = set(), []
    for m in msgs:
        md = m.media
        out.append({
            "id": m.source_id, "source": m.source, "sender": m.sender, "ts": m.ts, "kind": m.kind,
            "reply_to": m.reply_to if m.reply_to in seen else None,  # a reply to a later message is plain
            "edited_ts": m.edited_ts,
            "reactions": [[r.sender, max(r.ts, m.ts)] for r in m.reactions],
            "missing": md.missing if md else None,
            "media_kind": md.kind if md else None,
            "sha256": hashlib.sha256(md.path.read_bytes()).hexdigest()
                      if md and md.path and not md.missing else None,
        })
        seen.add(m.source_id)
    print(json.dumps(out))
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

    build = { lib, pkgs, ... }: {
      imports = [ ../modules/matrix-build.nix ];
      environment.systemPackages = [ pkgs.sqlite ]; # reads the importer's state.sqlite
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
    import re
    import shlex
    import time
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
        """Log in on the laptop through MAS (its compatibility login), as clients do via Caddy.
        MAS allows a few logins a minute from one address: wait out its 429s."""
        for _ in range(40):
            code, body = req(laptop, "POST", "http://127.0.0.1:8090/_matrix/client/v3/login", {
                "type": "m.login.password",
                "identifier": {"type": "m.id.user", "user": user},
                "password": pw[user],
            })
            if code != 429:
                break
            time.sleep(5)
        assert code == 200, f"login {user}: {code} {body}"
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
        # The freeze holds: nothing (here an explicit start, as a reboot, a switch or a secret's
        # restartUnits would) brings Synapse back on the snapshotted database during the build.
        laptop.succeed("test -e /var/lib/matrix-move/frozen")
        laptop.succeed("systemctl start matrix-synapse.service")  # skipped: its condition fails
        laptop.fail("systemctl is-active matrix-synapse.service")
        laptop.succeed("test \"$(systemctl show -p ConditionResult --value matrix-synapse.service)\" = no")
        laptop.succeed("test -s /var/lib/matrix-move/snapshot.dump -a -s /var/lib/matrix-move/signing.key -a -e /var/lib/matrix-move/media.list")
        laptop.succeed("test \"$(stat -c %a /var/lib/matrix-move)\" = 700")
        laptop.succeed("cmp /var/lib/matrix-move/signing.key /var/lib/matrix-synapse/homeserver.signing.key")
        # To the desktop (here: the driver's shared directory).
        # Its ID ties a build to it: the sha256 of the dump.
        laptop.succeed("test \"$(cat /var/lib/matrix-move/snapshot.id)\" = \"$(sha256sum < /var/lib/matrix-move/snapshot.dump | cut -d' ' -f1)\"")
        laptop.succeed("mkdir -p /tmp/shared/snap && cp /var/lib/matrix-move/snapshot.dump /var/lib/matrix-move/snapshot.id /var/lib/matrix-move/signing.key /tmp/shared/snap/")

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
        # A snapshot.id that is not the dump's: nothing is restored.
        build.succeed("install -m 0600 /tmp/shared/snap/snapshot.dump /work/snapshot.dump && echo 0000 > /work/snapshot.id")
        build.fail("systemctl start matrix-build-db.service")
        build.succeed("journalctl -u matrix-build-db.service | grep -q 'snapshot.id is missing or not the ID of snapshot.dump'")
        build.fail("journalctl -u matrix-build-db.service | grep -q 'restoring snapshot.dump'")
        build.succeed("systemctl reset-failed matrix-build-db.service")  # (these failed starts count to the start limit)
        # A truncated snapshot (with its own ID): the restore fails, its messages stay in /work,
        # Synapse stays down.
        build.succeed("head -c $(( $(stat -c %s /tmp/shared/snap/snapshot.dump) / 2 )) /tmp/shared/snap/snapshot.dump > /work/snapshot.dump")
        build.succeed("sha256sum < /work/snapshot.dump | cut -d' ' -f1 > /work/snapshot.id")
        build.fail("systemctl start matrix-build-db.service")
        build.succeed("journalctl -u matrix-build-db.service | grep -q 'pg_restore failed; its messages are in /work/restore.err'")
        build.succeed("test -s /work/restore.err && test \"$(stat -c %a /work/restore.err)\" = 600")
        build.succeed("test ! -e /var/lib/postgresql/matrix-build-restored")
        build.fail("systemctl start matrix-synapse.service")
        build.fail("systemctl is-active matrix-synapse.service")
        # An import's progress in the work folder and a disk that never restored: never drop or
        # restore under it (here with a good snapshot), Synapse stays down.
        build.succeed("install -m 0600 /tmp/shared/snap/snapshot.dump /tmp/shared/snap/snapshot.id /work/ && echo started > /work/state.sqlite")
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
        build.succeed("systemctl reset-failed matrix-build-db.service; systemctl restart matrix-build-db.service matrix-synapse.service")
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
        # A disk that never restored a snapshot (an empty test database) is no build to move while
        # a snapshot.id is in the work folder (here: the restore's record moved away for a moment).
        build.succeed("mv /var/lib/postgresql/matrix-build-restored /tmp/restored")
        out = build.fail("matrix-build-dump 2>&1")
        assert "this disk never restored a snapshot" in out, out
        build.succeed("systemctl is-active matrix-synapse.service")  # refused before stopping it
        build.succeed("mv /tmp/restored /var/lib/postgresql/matrix-build-restored")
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
            "cp /work/build.dump /work/build.snapshot-id /tmp/shared/build/",
            "cp -r /work/media_store /tmp/shared/build/",  # (-r: the shared dir cannot take ownership)
        )
        build.succeed("cmp /tmp/shared/build/build.snapshot-id /tmp/shared/snap/snapshot.id")  # built on that snapshot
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
        laptop.succeed("test ! -e /var/lib/matrix-move/restoring -a ! -e /var/lib/matrix-move/frozen")  # the move completed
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
        laptop.succeed("test ! -e /var/lib/matrix-move/applied -a ! -e /var/lib/matrix-move/restoring -a ! -e /var/lib/matrix-move/frozen")
        # Restored once, the snapshot is used up: no second rollback to it.
        laptop.succeed("test ! -e /var/lib/matrix-move/snapshot.dump -a ! -e /var/lib/matrix-move/snapshot.id")
        laptop.succeed("ls /var/lib/matrix-move | grep -q '^snapshot.dump.retired-'")
        laptop.fail("matrix-move rollback")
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
        # A restore that did not complete: no new snapshot over it, and no thaw.
        out = laptop.fail("matrix-move snapshot 2>&1")
        assert "a restore did not complete" in out, out
        out = laptop.fail("matrix-move thaw 2>&1")
        assert "a restore did not complete" in out, out
        laptop.fail("test -e /var/lib/matrix-move/frozen")
        laptop.succeed("rm /var/lib/matrix-move/restoring && systemctl start matrix-synapse.service")
        laptop_up()
        # An abandoned build: snapshot freezes, thaw ends the freeze without a restore.
        laptop.succeed("matrix-move snapshot 2>/dev/null")
        laptop.succeed("systemctl start matrix-synapse.service")  # skipped: the freeze holds
        laptop.fail("systemctl is-active matrix-synapse.service")
        laptop.succeed("matrix-move thaw 2>/dev/null")
        laptop.succeed("test ! -e /var/lib/matrix-move/frozen")
        laptop.succeed("systemctl is-active matrix-synapse.service")
        # Synapse ran on: the snapshot is retired, and nothing applies over or rolls back to it.
        laptop.succeed("test ! -e /var/lib/matrix-move/snapshot.dump -a ! -e /var/lib/matrix-move/snapshot.id")
        laptop.succeed("ls /var/lib/matrix-move | grep -q '^snapshot.dump.retired-'")
        laptop.succeed("systemctl stop matrix-synapse.service")
        laptop.fail("matrix-move apply /tmp/shared/build")
        laptop.fail("matrix-move rollback")
        laptop.succeed("test ! -e /var/lib/matrix-move/applied -a ! -e /var/lib/matrix-move/restoring")
        laptop.succeed("systemctl start matrix-synapse.service")
        laptop_up()

    # The importer end to end (pkgs/matrix-import), against this real Synapse and then MAS.
    MXID = {"owner": ind, "bhavana": lun}
    captured = []  # every output of the importer, dump and move: checked for text at the end

    def capture(node, cmd):
        """Run `cmd` (stdout and stderr together) on `node`; keep its output; return (rc, output)."""
        rc, out = node.execute(f"{cmd} 2>&1")
        captured.append(out)
        return rc, out

    def importer(args):
        return capture(build, f"matrix-import {args}")

    def check_json():
        """matrix-import check: (exit code, its JSON); the progress on stderr is captured too."""
        rc, out = build.execute("matrix-import check 2>/tmp/check.err")
        captured.extend([out, build.succeed("cat /tmp/check.err")])
        return rc, json.loads(out)

    def sql(query):
        return build.succeed(f"sqlite3 -cmd '.timeout 5000' /work/state.sqlite {shlex.quote(query)}").strip()

    def build_up():
        build.wait_until_succeeds(f"curl -fsS {HS}/_matrix/client/versions", timeout=timedelta(seconds=120))

    def rule_url(room, me):
        return as_url(f"/_matrix/client/v3/pushrules/global/room/{q(room)}", me)

    def timeline(tok, room):
        """The room's events, oldest first, as `tok` on the laptop."""
        evs, frm = [], None
        while True:
            url = f"{HS}/_matrix/client/v3/rooms/{q(room)}/messages?dir=f&limit=1000"
            page = ok(laptop, "GET", url + (f"&from={q(frm)}" if frm else ""), token=tok)
            evs += page.get("chunk", [])
            if not page.get("chunk") or page.get("end") in (None, frm):
                return evs
            frm = page["end"]

    with subtest("build_imports_fixtures"):
        # The laptop freezes again (this move's way back), and the build starts from this new
        # snapshot (as a fresh disk would: the restore runs once per disk): matrix-move applies
        # only the build of the current snapshot.
        capture(laptop, "matrix-move snapshot")
        laptop.fail("systemctl is-active matrix-synapse.service")
        laptop.succeed("rm -rf /tmp/shared/snap2 && mkdir -p /tmp/shared/snap2 && cp /var/lib/matrix-move/snapshot.dump /var/lib/matrix-move/snapshot.id /tmp/shared/snap2/")
        build.fail("systemctl is-active matrix-synapse.service")  # (matrix-build-dump stopped it)
        build.succeed(
            "install -m 0600 /tmp/shared/snap2/snapshot.dump /tmp/shared/snap2/snapshot.id /work/",
            "rm -f /var/lib/postgresql/matrix-build-restored /var/lib/matrix-synapse/matrix-build-seeded /work/state.sqlite",
            "systemctl reset-failed matrix-build-db.service; systemctl restart matrix-build-db.service",
        )
        build.succeed("test \"$(cat /var/lib/postgresql/matrix-build-restored)\" = \"$(cat /tmp/shared/snap2/snapshot.id)\"")
        # build_from_snapshot's stand-in state.sqlite ("started") is not the importer's.
        build.succeed("rm -f /work/state.sqlite")
        build.succeed(f"(umask 077; echo {AS} > /work/as_token)")
        expected = json.loads(capture(build, "${pkgs.python3}/bin/python3 ${fixtureRunner} /src /work")[1])
        # The fixtures' totals, pinned: a reader change can't shift what the room is checked against.
        assert len(expected) == 49 and len({e["id"] for e in expected}) == len(expected), len(expected)
        cursor = build.succeed("journalctl -n 1 --show-cursor | sed -n 's/^-- cursor: //p'").strip()
        build.succeed("systemctl start matrix-synapse.service")
        build_up()
        rc, out = importer("import --stop-after 5")
        assert rc == 0, f"import: {rc}"
        assert f"read {len(expected)} messages" in out, "no 'read N messages' line"
        assert re.search(r"\bETA\b", out), "no ETA in the progress"
        assert "stopped; run import again to continue" in out
        rooms = re.findall(r"^room (!\S+)$", out, re.M)
        assert len(rooms) == 1, "no room line"
        room_i = rooms[0]
        assert sql("SELECT count(DISTINCT source_id) FROM events") == "5"
        assert sql("SELECT room_id FROM rooms WHERE finished = 0") == room_i
        # Mid-run both accounts have the room muted.
        for me in (ind, lun):
            assert ok(build, "GET", rule_url(room_i, me), token=AS)["actions"] == [], f"{me}: not muted"

    with subtest("restart_mid_import_no_duplicates"):
        # A send Synapse stored whose answer was lost, then a restart: Synapse forgets the
        # appservice's transaction IDs (it keeps them in memory only). The rerun must find the
        # event in the room rather than send it again.
        sid, part, ev = sql("SELECT source_id, part, event_id FROM events ORDER BY rowid DESC LIMIT 1").split("|")
        sql("DELETE FROM events WHERE rowid = (SELECT max(rowid) FROM events)")
        build.succeed("systemctl restart matrix-synapse.service")
        build_up()
        rc, out = importer("import --stop-after 3")
        assert rc == 0, f"import: {rc}"
        assert sql(f"SELECT event_id FROM events WHERE source_id = '{sid}' AND part = '{part}'") == ev, "the lost send was not reconciled"
        # Synapse killed while an import runs: the import waits it out, then goes on.
        base = int(sql("SELECT count(*) FROM events"))
        build.succeed("rm -f /tmp/bg.rc /tmp/bg.out")
        build.succeed("systemd-run --unit=import-bg /bin/sh -c '/run/current-system/sw/bin/matrix-import import --stop-after 25 > /tmp/bg.out 2>&1; echo $? > /tmp/bg.rc'")
        build.succeed(
            "timeout 60 sh -c 'until [ \"$(sqlite3 -cmd \".timeout 5000\" /work/state.sqlite \"SELECT count(*) FROM events\")\" -gt "
            + str(base) + " ] 2>/dev/null; do sleep 0.02; done'"
            " && systemctl kill -s KILL matrix-synapse.service"
        )
        build.succeed("test ! -e /tmp/bg.rc")  # killed mid-run, not after
        build.succeed("systemctl restart matrix-synapse.service")
        build_up()
        build.wait_until_succeeds("test -e /tmp/bg.rc", timeout=timedelta(seconds=400))
        captured.append(build.succeed("cat /tmp/bg.out"))
        assert build.succeed("cat /tmp/bg.rc").strip() == "0", "the import did not survive the restart"
        rc, res = check_json()
        assert res["duplicates"] == [], f"duplicates: {res['duplicates']}"
        assert res["room"] == room_i

    with subtest("build_resumes_without_duplicates"):
        rc, out = importer("import")
        assert rc == 0, f"import: {rc}"
        assert f"finished room {room_i}" in out and re.search(r"\bETA\b", out)
        rc, res = check_json()
        assert rc == 0, "check failed"
        for src in ("whatsapp", "telegram"):
            n = sum(1 for e in expected if e["source"] == src)
            assert res[src] == {"source": n, "state": n, "room": n}, f"{src}: {res[src]} (fixture: {n})"
        assert res["duplicates"] == []
        n_once = sum(1 for e in expected if e["missing"] == "view_once")
        n_gone = sum(1 for e in expected if e["missing"] == "deleted")
        assert res["placeholders"] == {"view_once": n_once, "deleted": n_gone}, res["placeholders"]
        # Finished: a rerun refuses, and no mute rule is left.
        rc, out = importer("import")
        assert rc == 2 and "already finished" in out, f"rerun: {rc}"
        for me in (ind, lun):
            code, _ = req(build, "GET", rule_url(room_i, me), token=AS)
            assert code == 404, f"{me}: mute rule left: {code}"

    with subtest("moved_import_on_laptop"):
        journal = build.succeed(f"journalctl --all -u matrix-synapse.service --after-cursor={shlex.quote(cursor)}")
        assert "/_matrix/media/v3/upload" in journal, "no upload in Synapse's access log"
        assert "filename=" not in journal, "an upload named its file"
        rc, _ = capture(build, "matrix-build-dump")
        assert rc == 0, "matrix-build-dump failed"
        build.succeed(
            "rm -rf /tmp/shared/build && mkdir -p /tmp/shared/build",
            "cp /work/build.dump /work/build.snapshot-id /tmp/shared/build/ && cp -r /work/media_store /tmp/shared/build/",
        )
        laptop.succeed("find /var/lib/matrix-synapse/media_store -type f | sort > /tmp/media-before")
        rc, out = capture(laptop, "matrix-move apply /tmp/shared/build")
        assert rc == 0, "apply failed"
        assert "%" in out and "to-chk=" in out, "no progress in apply"
        laptop.succeed("find /var/lib/matrix-synapse/media_store -type f | sort | comm -23 /tmp/media-before - | wc -l | grep -qx 0")
        laptop_up()
        tok = {"owner": token("indegrowl"), "bhavana": token("lunastixx")}
        for who, me in MXID.items():
            assert room_i in joined(tok[who]), f"{me} is not in the imported room"
            other = lun if me == ind else ind
            direct = ok(laptop, "GET", f"{HS}/_matrix/client/v3/user/{q(me)}/account_data/m.direct", token=tok[who])
            assert room_i in direct.get(other, []), f"{me}: not in m.direct"
            code, _ = req(laptop, "GET", f"{HS}/_matrix/client/v3/pushrules/global/room/{q(room_i)}", token=tok[who])
            assert code == 404, f"{me}: push rule left: {code}"

        # The room as the plan sets it up.
        state = ok(laptop, "GET", f"{HS}/_matrix/client/v3/rooms/{q(room_i)}/state", token=tok["owner"])
        kinds = {e["type"] for e in state}
        assert "m.room.encryption" not in kinds, "the imported room is encrypted"
        assert not kinds & {"m.room.name", "m.room.avatar"}, "the room has a name or avatar"
        create = [e for e in state if e["type"] == "m.room.create"][0]
        assert create["sender"] == ind, f"created by {create['sender']}"
        vis = [e for e in state if e["type"] == "m.room.history_visibility"][0]
        assert vis["content"]["history_visibility"] == "shared"
        members = {e["state_key"]: e["content"]["membership"] for e in state if e["type"] == "m.room.member"}
        assert members == {ind: "join", lun: "join"}, members
        pl = [e for e in state if e["type"] == "m.room.power_levels"][0]["content"]
        version = create["content"].get("room_version")
        # trusted_private_chat: both accounts at the top. In room version 12 (Synapse's default)
        # that means both are creators (the sender and additional_creators), above every power
        # level and never listed in users; before it, both at 100.
        if version == "12":
            assert create["content"].get("additional_creators") == [lun], "lunastixx is not a creator"
            assert not {ind, lun} & set(pl.get("users", {})), "a creator is listed in the power levels"
        else:
            assert pl["users"].get(ind) == 100 and pl["users"].get(lun) == 100, "not both at power 100"
        assert [e for e in state if e["type"] == "m.room.member" and e["state_key"] == lun][0]["sender"] == lun

        # Every fixture message, as each account sees it.
        evs = timeline(tok["bhavana"], room_i)
        assert [e["event_id"] for e in evs] == [e["event_id"] for e in timeline(tok["owner"], room_i)], "the accounts see different timelines"
        invites = [e for e in evs if e["type"] == "m.room.member" and e["state_key"] == lun
                   and e["content"].get("membership") == "invite"]
        assert len(invites) == 1 and invites[0]["sender"] == ind, f"{lun}: invites {len(invites)}"
        assert invites[0]["content"].get("is_direct") is True, f"{lun}: the invite is not is_direct"
        by = {}
        for e in evs:
            t = e.get("content", {}).get("org.indehome.import")
            if isinstance(t, dict):
                key = (t["id"], t["part"])
                assert key not in by, f"duplicate {key}"
                by[key] = e
        ids = {}
        for m in expected:
            ev = by.get((m["id"], "msg"))
            assert ev is not None, f"{m['id']} missing"
            assert ev["sender"] == MXID[m["sender"]], f"{m['id']}: sender {ev['sender']}"
            assert ev["origin_server_ts"] == m["ts"], f"{m['id']}: ts {ev['origin_server_ts']} != {m['ts']}"
            ids[m["id"]] = ev["event_id"]
        n_reply = n_edit = n_react = n_media = n_once = n_call = 0
        for m in expected:
            ev = by[(m["id"], "msg")]
            c = ev["content"]
            rel = c.get("m.relates_to", {}).get("m.in_reply_to", {}).get("event_id")
            if m["reply_to"]:
                assert rel == ids[m["reply_to"]], f"{m['id']}: reply does not point at {m['reply_to']}"
                target = ok(laptop, "GET", f"{HS}/_matrix/client/v3/rooms/{q(room_i)}/event/{q(rel)}", token=tok["owner"])
                assert target["content"]["org.indehome.import"]["id"] == m["reply_to"]
                n_reply += 1
            else:
                assert rel is None, f"{m['id']}: unexpected reply"
            if m["edited_ts"] is not None:
                ed = by[(m["id"], "edit")]
                assert ed["content"]["m.relates_to"] == {"rel_type": "m.replace", "event_id": ev["event_id"]}, f"{m['id']}: edit"
                assert ed["sender"] == ev["sender"] and ed["origin_server_ts"] == m["edited_ts"], f"{m['id']}: edit"
                n_edit += 1
            for i, (who, ts) in enumerate(m["reactions"]):
                rx = by[(m["id"], f"reaction:{i}")]
                assert rx["type"] == "m.reaction" and rx["sender"] == MXID[who] and rx["origin_server_ts"] == ts, f"{m['id']}: reaction {i}"
                assert rx["content"]["m.relates_to"]["rel_type"] == "m.annotation"
                assert rx["content"]["m.relates_to"]["event_id"] == ev["event_id"]
                n_react += 1
            if m["sha256"]:
                media_id = c["url"].split("/")[-1]
                assert c["url"].startswith(f"mxc://{server}/"), f"{m['id']}: url"
                code, _ = req(laptop, "GET", f"{HS}/_matrix/client/v1/media/download/{server}/{media_id}", token=tok["bhavana"])
                assert code == 200, f"{m['id']}: download {code}"
                assert laptop.succeed("sha256sum < /tmp/body").split()[0] == m["sha256"], f"{m['id']}: media bytes differ"
                n_media += 1
            if m["missing"] == "view_once":
                lines = c["body"].split("\n")[:2]
                assert c["msgtype"] == "m.notice" and any(x.startswith("🔒 View-once") for x in lines), f"{m['id']}: view-once notice"
                n_once += 1
            if m["kind"] == "call":
                assert c["msgtype"] == "m.notice" and c["body"].startswith(("📞", "📹")), f"{m['id']}: call notice"
                n_call += 1
        assert (n_reply, n_edit, n_react, n_once, n_call) == (3, 2, 2, 6, 4), (n_reply, n_edit, n_react, n_once, n_call)
        images = [m for m in expected if m["sha256"] and m["media_kind"] == "image"]
        assert len(images) == 3 and n_media == 16 == sum(1 for m in expected if m["sha256"]), (len(images), n_media)
        print(f"checked {len(expected)} messages: {n_reply} replies, {n_edit} edits, {n_react} reactions, "
              f"{n_media} media ({len(images)} images), {n_once} view-once, {n_call} calls")

        # Read up to the last event, for both accounts.
        last = expected[-1]
        last_part = (["msg"] + (["edit"] if last["edited_ts"] is not None else [])
                     + [f"reaction:{i}" for i in range(len(last["reactions"]))])[-1]
        last_ev = by[(last["id"], last_part)]["event_id"]
        assert evs[-1]["event_id"] == last_ev, "the room's last event is not the import's"
        filt = q(json.dumps({"room": {"rooms": [room_i], "timeline": {"limit": 1}}}))
        for who, me in MXID.items():
            fr = ok(laptop, "GET", f"{HS}/_matrix/client/v3/user/{q(me)}/rooms/{q(room_i)}/account_data/m.fully_read", token=tok[who])
            assert fr["event_id"] == last_ev, f"{me}: m.fully_read is not the last event"
            sync = ok(laptop, "GET", f"{HS}/_matrix/client/v3/sync?filter={filt}", token=tok[who])
            eph = sync["rooms"]["join"][room_i]["ephemeral"]["events"]
            receipts = [e["content"] for e in eph if e["type"] == "m.receipt"]
            assert any(me in r.get(last_ev, {}).get("m.read", {}) for r in receipts), f"{me}: m.read is not the last event"

    with subtest("rollback_after_import"):
        capture(laptop, "matrix-move rollback")
        laptop_up()
        rooms = joined(token("indegrowl"))
        assert room_i not in rooms, "the imported room survived the rollback"
        assert snap_room in rooms, "the snapshot room is gone"

    with subtest("nothing_private_anywhere"):
        for node in (laptop, build):
            # --all: every field in full (without it, one with unprintable bytes is "[N bytes blob data]")
            node.succeed("journalctl --all --no-pager -o verbose | grep -q .")  # the journal is there
            node.fail("journalctl --all --no-pager -o verbose | grep -aq SECRET-")
        build.succeed("ls /work/*.err")
        build.fail("grep -aq SECRET- /work/*.err /work/state.sqlite")
        laptop.succeed("ls /var/lib/matrix-move/*.err")
        laptop.fail("grep -aq SECRET- /var/lib/matrix-move/*.err")
        assert captured and not [out for out in captured if "SECRET-" in out], "an output quotes the fixtures' text"

    with subtest("clean_shutdown_marker"):
        # Every boot removes the marker; only a clean shutdown (after Postgres stopped) writes it.
        U = "matrix-build-clean-shutdown.service"
        build.succeed("test ! -e /work/clean-shutdown")
        build.succeed(f"journalctl -b -u {U} | grep -q 'no clean-shutdown marker'")  # the first boot
        build.shutdown()
        build.start()
        build.wait_for_unit(U)
        build.succeed(f"journalctl -b -u {U} | grep -q 'the last shutdown was clean'")
        build.succeed("test ! -e /work/clean-shutdown")
        build.crash()
        build.start()
        build.wait_for_unit(U)
        build.succeed(f"journalctl -b -u {U} | grep -q 'no clean-shutdown marker: the last stop was unclean'")
  '';
}
