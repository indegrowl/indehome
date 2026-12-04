import hashlib
import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

import _path  # noqa: F401
import fake_synapse
from client import Client, ServerError, UploadTooLarge
from fake_synapse import FakeSynapse
from fixtures import make_msgstore, make_telegram_export
from importer import ImportFailed, check, check_ok, finish, preflight, run, start, txn_id
from model import Media, Message, Reaction, merge
from state import State
from telegram import read_telegram
from whatsapp import read_whatsapp

OWNER = f"@indegrowl:{fake_synapse.SERVER}"
BHAVANA = f"@lunastixx:{fake_synapse.SERVER}"
MXID = {"owner": OWNER, "bhavana": BHAVANA}
MAIN = Path(__file__).resolve().parents[2] / "pkgs" / "matrix-import"


class Base(unittest.TestCase):
    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self._tmp.cleanup)
        self.dir = Path(self._tmp.name)
        self.fake = FakeSynapse()
        self.addCleanup(self.fake.close)
        self.people = make_telegram_export(self.dir / "telegram")
        (self.dir / "wa").mkdir()
        self.chats = make_msgstore(self.dir / "msgstore.db", self.dir / "wa")
        self.state = State(self.dir / "state.sqlite")
        self.addCleanup(self.state.db.close)
        self.sleeps = []

    def client(self, **kw):
        kw.setdefault("sleep", self.sleeps.append)
        return Client(self.fake.url, fake_synapse.TOKEN, **kw)

    def messages(self):
        return list(merge(read_whatsapp(self.dir / "msgstore.db", self.dir / "wa", self.chats),
                          read_telegram(self.dir / "telegram", self.people)))

    def import_all(self, c=None, **kw):
        c = c or self.client()
        msgs = self.messages()
        room = start(c, self.state)
        last = run(c, self.state, room, msgs, total=len(msgs), progress=lambda s: None, **kw)
        return c, room, msgs, last

    def assert_complete(self, room, msgs):
        tags = [e["content"]["org.indehome.import"]["id"] for e in self.fake.tagged(room)]
        self.assertEqual(tags, [m.source_id for m in msgs])
        seen = [(e["content"]["org.indehome.import"]["id"], e["content"]["org.indehome.import"]["part"])
                for e in self.fake.ours(room)]
        self.assertEqual(len(seen), len(set(seen)))


class ImportTests(Base):
    def test_import_end_to_end(self):
        c, room, msgs, last = self.import_all()
        finish(c, self.state, room, last)
        self.assertEqual(c.server_name, fake_synapse.SERVER)
        self.assert_complete(room, msgs)
        by_id = {}
        for e in self.fake.ours(room):
            t = e["content"]["org.indehome.import"]
            by_id[(t["id"], t["part"])] = e
        for m in msgs:
            ev = by_id[(m.source_id, "msg")]
            self.assertEqual(ev["origin_server_ts"], m.ts)
            self.assertEqual(ev["sender"], MXID[m.sender])
            self.assertEqual(self.state.event(room, m.source_id, "msg"), ev["event_id"])
            if m.reply_to:
                target = by_id[(m.reply_to, "msg")]["event_id"]
                self.assertEqual(ev["content"]["m.relates_to"]["m.in_reply_to"]["event_id"], target)
            if m.edited_ts:
                ed = by_id[(m.source_id, "edit")]
                self.assertEqual(ed["origin_server_ts"], m.edited_ts)
                self.assertEqual(ed["sender"], MXID[m.sender])
                self.assertEqual(ed["content"]["m.relates_to"],
                                 {"rel_type": "m.replace", "event_id": ev["event_id"]})
            for i, r in enumerate(m.reactions):
                rx = by_id[(m.source_id, f"reaction:{i}")]
                self.assertEqual(rx["type"], "m.reaction")
                self.assertEqual(rx["sender"], MXID[r.sender])
                self.assertEqual(rx["origin_server_ts"], max(r.ts, m.ts))
                self.assertEqual(rx["content"]["m.relates_to"]["event_id"], ev["event_id"])
            if m.media and m.media.path and not m.media.missing:
                self.assertIn(ev["content"]["url"], self.fake.media)
                self.assertEqual(self.fake.media[ev["content"]["url"]], m.media.path.read_bytes())
        self.assertTrue(any(m.reply_to for m in msgs) and any(m.edited_ts for m in msgs)
                        and any(m.reactions for m in msgs))
        files = {hashlib.sha256(m.media.path.read_bytes()).hexdigest()
                 for m in msgs if m.media and m.media.path and not m.media.missing}
        uploads = self.fake.of("POST", "/_matrix/media/v3/upload")
        self.assertEqual(len(uploads), len(files))
        self.assertLess(len(files), sum(1 for m in msgs if m.media and m.media.path))
        for u in uploads:
            self.assertNotIn("filename", u["query"])
            self.assertNotIn("SECRET", u["raw_path"])
            self.assertIn(u["user"], (OWNER, BHAVANA))
        # every request as a user names it; ts only on sends; transaction IDs as specified
        for r in self.fake.requests:
            if r["path"] != "/_matrix/client/v3/account/whoami":
                self.assertIn(r["user"], (OWNER, BHAVANA), r["path"])
            self.assertEqual("ts" in r["query"], "/send/" in r["path"], r["path"])
        sends = self.fake.of("PUT", "/send/")
        first = sends[0]
        self.assertEqual(first["path"].rsplit("/", 1)[1],
                         txn_id(room, msgs[0].source_id, "msg"))
        self.assertEqual(txn_id(room, "x", "msg"),
                         hashlib.sha256(f"{room}\0x\0msg".encode()).hexdigest())
        self.assertTrue(self.state.finished(room))

    def test_room_rules(self):
        c = self.client()
        room = start(c, self.state)
        create = self.fake.of("POST", "/createRoom")
        self.assertEqual(len(create), 1)
        body = create[0]["body"]
        self.assertEqual(create[0]["user"], OWNER)
        self.assertEqual(body["preset"], "trusted_private_chat")
        self.assertIs(body["is_direct"], True)
        self.assertEqual(body["invite"], [BHAVANA])
        self.assertNotIn("name", body)
        self.assertNotIn("topic", body)
        types = {s["type"]: s["content"] for s in body.get("initial_state", [])}
        self.assertNotIn("m.room.encryption", types)
        self.assertNotIn("m.room.avatar", types)
        self.assertEqual(types["m.room.history_visibility"], {"history_visibility": "shared"})
        self.assertIn(BHAVANA, self.fake.rooms[room]["members"])
        self.assertEqual(self.fake.account_data[(OWNER, "m.direct")], {BHAVANA: [room]})
        self.assertEqual(self.fake.account_data[(BHAVANA, "m.direct")], {OWNER: [room]})
        self.assertEqual(self.state.room(), room)
        # a second start reuses the unfinished room and keeps m.direct unique
        self.assertEqual(start(self.client(), self.state), room)
        self.assertEqual(len(self.fake.of("POST", "/createRoom")), 1)
        self.assertEqual(self.fake.account_data[(OWNER, "m.direct")], {BHAVANA: [room]})

    def test_direct_keeps_existing_entries(self):
        self.fake.account_data[(OWNER, "m.direct")] = {BHAVANA: ["!old:x"], "@z:x": ["!z:x"]}
        room = start(self.client(), self.state)
        self.assertEqual(self.fake.account_data[(OWNER, "m.direct")],
                         {BHAVANA: ["!old:x", room], "@z:x": ["!z:x"]})

    def test_muted_then_unmuted(self):
        c, room, msgs, last = self.import_all()
        finish(c, self.state, room, last)
        reqs = self.fake.requests
        idx = [i for i, r in enumerate(reqs) if "/send/" in r["path"]]
        mutes = [i for i, r in enumerate(reqs)
                 if r["method"] == "PUT" and r["path"].endswith(f"/pushrules/global/room/{room}")]
        unmutes = [i for i, r in enumerate(reqs)
                   if r["method"] == "DELETE" and "/pushrules/global/room/" in r["path"]]
        self.assertEqual({reqs[i]["user"] for i in mutes}, {OWNER, BHAVANA})
        self.assertEqual({reqs[i]["user"] for i in unmutes}, {OWNER, BHAVANA})
        self.assertTrue(all(reqs[i]["body"] == {"actions": []} for i in mutes))
        self.assertLess(max(mutes), min(idx))
        self.assertGreater(min(unmutes), max(idx))
        self.assertEqual(self.fake.push_rules, {})
        last_ev = self.fake.events(room)[-1]["event_id"]
        self.assertEqual(last, last_ev)
        for u in (OWNER, BHAVANA):
            self.assertEqual(self.fake.read_markers[(u, room)],
                             {"m.fully_read": last_ev, "m.read": last_ev})

    def parts(self, msgs):
        return sum(1 + bool(m.edited_ts) + len(m.reactions) for m in msgs)

    def test_resume_after_unrecorded_send(self):
        self.fake.drop_send = 10
        with self.assertRaises(ServerError):
            self.import_all(self.client(retries=0))
        self.assertEqual(len(self.fake.of("PUT", "/send/")), 10)
        tenth = self.fake.of("PUT", "/send/")[9]
        stored = self.fake.events(self.state.room())[-1]
        room = self.state.room()
        c, room2, msgs, last = self.import_all()
        self.assertEqual(room2, room)
        # the stored-but-unrecorded event is found in the room, not sent again
        self.assertNotIn(tenth["path"], [r["path"] for r in self.fake.of("PUT", "/send/")[10:]])
        tag = stored["content"]["org.indehome.import"]
        self.assertEqual(self.state.event(room, tag["id"], tag["part"]), stored["event_id"])
        self.assert_complete(room, msgs)
        self.assertEqual(len(self.fake.ours(room)), self.parts(msgs))

    def test_restart_after_unrecorded_send_no_duplicate(self):
        self.fake.drop_send = 10
        with self.assertRaises(ServerError):
            self.import_all(self.client(retries=0))
        self.fake.forget_txns()  # Synapse restarted: the transaction cache is gone
        c, room, msgs, last = self.import_all()
        self.assert_complete(room, msgs)
        self.assertEqual(len(self.fake.ours(room)), self.parts(msgs))
        back = [r for r in self.fake.of("GET", "/messages") if r["query"].get("dir") == "b"]
        self.assertTrue(back and all(r["user"] == OWNER for r in back))

    def test_restart_with_untagged_events_after_the_lost_send_no_duplicate(self):
        self.fake.drop_send = 10
        with self.assertRaises(ServerError):
            self.import_all(self.client(retries=0))
        room = self.state.room()
        self.fake.forget_txns()
        # a membership change and a live message land after the lost send
        self.fake.join(room, BHAVANA)
        self.fake.inject(room, BHAVANA, "m.room.message", {"msgtype": "m.text", "body": "SECRET-live"})
        members = len(self.fake.members(room))
        c, room, msgs, last = self.import_all()
        self.assert_complete(room, msgs)
        self.assertEqual(len(self.fake.ours(room)), self.parts(msgs))
        self.assertEqual(len(self.fake.members(room)), members)  # the rerun joined nobody

    def test_rerun_adds_no_membership_event(self):
        c, room, msgs, last = self.import_all(stop_after=3)
        members = len(self.fake.members(room))
        self.assertEqual(members, 3)  # owner join, bhavana invite, bhavana join
        self.import_all()
        self.import_all()
        self.assertEqual(len(self.fake.members(room)), members)
        self.assertEqual(len(self.fake.of("POST", "/join/")), 1)

    def test_reconcile_never_picks_an_older_tagged_event(self):
        # the newest tagged event is recorded; an older tagged one is not: nothing is recorded
        c, room, msgs, last = self.import_all(stop_after=3)
        older = self.fake.tagged(room)[0]
        self.state.db.execute("DELETE FROM events WHERE event_id = ?", (older["event_id"],))
        self.state.db.commit()
        self.fake.inject(room, OWNER, "m.room.message", {"msgtype": "m.text", "body": "SECRET-x"})
        self.fake.forget_txns()  # so a re-send shows as a new event
        n = len(self.fake.of("GET", "/messages"))
        self.import_all(stop_after=1)
        tag = older["content"]["org.indehome.import"]
        self.assertNotEqual(self.state.event(room, tag["id"], "msg"), older["event_id"])
        # paged back only as far as the newest tagged event
        back = self.fake.of("GET", "/messages")[n:]
        self.assertEqual(len(back), 1)
        self.assertEqual(back[0]["query"].get("dir"), "b")

    def test_reconcile_scan_is_bounded(self):
        c, room, msgs, last = self.import_all(stop_after=2)
        for i in range(600):
            self.fake.inject(room, BHAVANA, "m.room.message", {"msgtype": "m.text", "body": "x"})
        n = len(self.fake.requests)
        self.import_all(stop_after=1)
        back = [r for r in self.fake.requests[n:] if r["path"].endswith("/messages")]
        self.assertLessEqual(sum(int(r["query"]["limit"]) for r in back), 500)
        self.assertEqual(len(self.fake.tagged(room)), 3)

    def test_dropped_response_reconcile_makes_one_attempt_per_round(self):
        # the lost answer, a lost cache, a live event and a failing first look-back:
        # one backoff ladder (1, 2), no inner retries, still exactly one copy
        def dropped():
            self.fake.fail, self.fake.fail_code, self.fake.fail_path = 1, 502, "/messages"
            # (on the fake's server thread: the room from the fake, never from the state's SQLite)
            room, = self.fake.rooms
            self.fake.inject(room, BHAVANA, "m.room.message",
                             {"msgtype": "m.text", "body": "SECRET-live"})
        self.fake.drop_send, self.fake.forget_on_drop, self.fake.on_drop = 3, True, dropped
        c, room, msgs, last = self.import_all()
        self.assert_complete(room, msgs)
        self.assertEqual(len(self.fake.ours(room)), self.parts(msgs))
        self.assertEqual(self.sleeps, [1, 2])
        live = [e for e in self.fake.events(room) if e["content"].get("body") == "SECRET-live"]
        self.assertEqual(len(live), 1)  # the live event really came in after the lost answer

    def test_dropped_response_retried_in_the_same_run(self):
        self.fake.drop_send = 3
        c, room, msgs, last = self.import_all()
        self.assert_complete(room, msgs)
        self.assertEqual(self.sleeps, [1])

    def test_dropped_response_after_restart_in_the_same_run_no_duplicate(self):
        self.fake.drop_send, self.fake.forget_on_drop = 3, True
        c, room, msgs, last = self.import_all()
        self.assert_complete(room, msgs)
        self.assertEqual(len(self.fake.ours(room)), self.parts(msgs))
        self.assertEqual(len(self.fake.of("PUT", "/send/")), self.parts(msgs))
        self.assertEqual(self.sleeps, [1])

    def test_empty_input(self):
        c = self.client()
        room = start(c, self.state)
        self.assertIsNone(run(c, self.state, room, [], total=0, progress=lambda s: None))
        finish(c, self.state, room, None)
        self.assertTrue(self.state.finished(room))
        self.assertEqual(self.fake.push_rules, {})

    def test_stop_after_then_resume(self):
        c, room, msgs, last = self.import_all(stop_after=7)
        self.assertIsNone(last)
        self.assertEqual(len(self.fake.tagged(room)), 7)
        self.assertEqual(self.state.count(room, "whatsapp") + self.state.count(room, "telegram"), 7)
        c, room, msgs, last = self.import_all()
        self.assertIsNotNone(last)
        self.assert_complete(room, msgs)
        # a third run after everything is posted sends nothing and still knows the last event
        n = len(self.fake.requests)
        c, room, msgs, last2 = self.import_all()
        self.assertEqual(last2, last)
        self.assertEqual(len(self.fake.of("PUT", "/send/")),
                         len([r for r in self.fake.requests[:n] if "/send/" in r["path"]]))

    def test_reply_to_unknown_target_is_plain(self):
        m = Message(source="telegram", source_id="telegram:900", seq=900, sender="owner",
                    ts=5, kind="text", text="SECRET-x", reply_to="telegram:899")
        c = self.client()
        room = start(c, self.state)
        run(c, self.state, room, [m], total=1, progress=lambda s: None)
        ev = self.fake.tagged(room)[0]
        self.assertNotIn("m.relates_to", ev["content"])

    def test_retries_then_stops_on_server_errors(self):
        c = self.client()
        room = start(c, self.state)
        msgs = self.messages()
        self.fake.fail_next(3, 502, path="/send/")
        run(c, self.state, room, msgs[:3], total=3, progress=lambda s: None)
        self.assertEqual(self.sleeps, [1, 2, 4])
        self.assertEqual(len(self.fake.tagged(room)), 3)
        self.sleeps.clear()
        self.fake.fail_next(10**6, 502, path="/send/")
        with self.assertRaises(ServerError) as cm:
            run(c, self.state, room, msgs, total=len(msgs), progress=lambda s: None)
        self.assertIn(msgs[2].source_id, str(cm.exception))
        self.assertEqual(self.sleeps, [1, 2, 4, 8, 16, 32, 60, 60])
        self.assertEqual(self.state.count(room, "whatsapp") + self.state.count(room, "telegram"), 3)
        self.fake.fail_next(0)
        run(c, self.state, room, msgs, total=len(msgs), progress=lambda s: None)
        self.assert_complete(room, msgs)

    def test_http_500_retried(self):
        c = self.client()
        room = start(c, self.state)
        self.fake.fail_next(2, 500, path="/send/")
        run(c, self.state, room, self.messages()[:1], total=1, progress=lambda s: None)
        self.assertEqual(self.sleeps, [1, 2])
        self.assertEqual(len(self.fake.tagged(room)), 1)

    def test_unexpected_error_names_ids_only(self):
        c = self.client()
        room = start(c, self.state)
        msgs = self.messages()[:2]
        gone = Media(kind="file", path=self.dir / "SECRET-gone.bin", mimetype=None, name="SECRET-g",
                     size=1, width=None, height=None, duration_ms=None, missing=None)
        bad = Message(source="telegram", source_id="telegram:77", seq=77, sender="owner",
                      ts=msgs[-1].ts + 1, kind="media", media=gone)
        with self.assertRaises(ImportFailed) as cm:
            run(c, self.state, room, msgs + [bad], total=3, progress=lambda s: None)
        self.assertEqual(str(cm.exception), "failed (FileNotFoundError) while posting telegram:77; "
                                            f"last recorded {msgs[-1].source_id}")

    def test_client_errors_stop_at_once(self):
        c = self.client()
        room = start(c, self.state)
        self.fake.fail_next(1, 403, path="/send/")
        with self.assertRaises(ServerError) as cm:
            run(c, self.state, room, self.messages(), total=1, progress=lambda s: None)
        self.assertEqual(self.sleeps, [])
        self.assertIn("403", str(cm.exception))

    def test_connection_refused_retried(self):
        c = self.client()
        room = start(c, self.state)
        self.fake.refuse = 2
        run(c, self.state, room, self.messages()[:1], total=1, progress=lambda s: None)
        self.assertEqual(self.sleeps, [1, 2])
        with self.assertRaises(ServerError):
            Client("http://127.0.0.1:9", fake_synapse.TOKEN, retries=2, sleep=self.sleeps.append)

    def test_create_room_not_retried(self):
        c = self.client()
        self.fake.fail_next(1, 502, path="/createRoom")
        with self.assertRaises(ServerError) as cm:
            start(c, self.state)
        self.assertIn("room", str(cm.exception))
        self.assertEqual(self.sleeps, [])
        self.assertEqual(len(self.fake.of("POST", "/createRoom")), 1)
        self.assertIsNone(self.state.room())

    def test_room_recorded_before_join(self):
        c = self.client()
        self.fake.fail_next(1, 403, path="/join/")
        with self.assertRaises(ServerError):
            start(c, self.state)
        room = self.state.room()
        self.assertIsNotNone(room)
        self.assertEqual(start(c, self.state), room)
        self.assertEqual(len(self.fake.of("POST", "/createRoom")), 1)
        self.assertIn(BHAVANA, self.fake.rooms[room]["members"])
        self.assertEqual(self.fake.account_data[(BHAVANA, "m.direct")], {OWNER: [room]})
        self.assertEqual(set(self.fake.push_rules), {(OWNER, room), (BHAVANA, room)})

    def test_honours_429_retry_after(self):
        c = self.client()
        room = start(c, self.state)
        self.fake.limit, self.fake.limit_ms = 1, 1500
        run(c, self.state, room, self.messages()[:1], total=1, progress=lambda s: None)
        self.assertEqual(self.sleeps, [1.5])
        self.assertEqual(len(self.fake.tagged(room)), 1)

    def test_upload_limit_is_512_mb(self):
        # owner, 2026-12-04: Synapse's max_upload_size is 512M on the laptop and the build
        self.assertEqual(self.client().max_upload, 512 * 2**20)

    def test_upload_too_large(self):
        small, big = self.dir / "small.bin", self.dir / "big.bin"
        small.write_bytes(b"1234")
        big.write_bytes(b"12345678901")

        def media(p):
            return Media(kind="file", path=p, mimetype=None, name="SECRET-n", size=p.stat().st_size,
                         width=None, height=None, duration_ms=None, missing=None)
        msgs = [Message(source="telegram", source_id=f"telegram:{i}", seq=i, sender="owner",
                        ts=i, kind="media", media=media(p))
                for i, p in enumerate([small, big, small], 1)]
        c = self.client(max_upload=10)
        room = start(c, self.state)
        with self.assertRaises(UploadTooLarge) as cm:
            run(c, self.state, room, msgs, total=3, progress=lambda s: None)
        self.assertEqual(str(cm.exception), "telegram:2")
        self.assertEqual([e["content"]["org.indehome.import"]["id"] for e in self.fake.tagged(room)],
                         ["telegram:1"])
        self.assertEqual(len(self.fake.of("POST", "/upload")), 1)

    def progress_run(self, recorded, times, stop_after=None):
        room = "!p:x"
        self.state.add_room(room)
        msgs = [Message(source="telegram", source_id=f"telegram:{i}", seq=i, sender="owner",
                        ts=86400 * 1000 * 400 + i, kind="text", text="SECRET-t")
                for i in range(2500)]
        for m in msgs[:recorded]:
            self.state.record(room, m.source_id, "msg", f"$e{m.seq}")
        clock = iter(times)
        lines = []
        last = run(StubClient(), self.state, room, msgs, total=1_000_000, progress=lines.append,
                   clock=lambda: next(clock), stop_after=stop_after)
        self.assertEqual(last, None if stop_after else "$e2499")
        return lines

    def test_progress_eta_with_fake_clock(self):
        self.assertEqual(self.progress_run(0, [0.0, 100.0, 150.0, 200.0]), [
            "1000/1000000 1971-02 10.0/s ETA 27h45m",
            "2000/1000000 1971-02 20.0/s ETA 13h52m",
            "2500/1000000 1971-02 10.0/s ETA 27h43m",
        ])

    def test_progress_after_resume_counts_only_sends(self):
        # 1,500 already posted: the skipped ones neither make a rate nor an ETA of 0h00m
        self.assertEqual(self.progress_run(1500, [0.0, 0.0, 50.0, 100.0]), [
            "1000/1000000 1971-02 --/s ETA --",
            "2000/1000000 1971-02 10.0/s ETA 27h44m",
            "2500/1000000 1971-02 10.0/s ETA 27h43m",
        ])


    def test_progress_when_stopped(self):
        # a run that stops (--stop-after) still ends with a line and an ETA
        self.assertEqual(self.progress_run(0, [0.0, 100.0, 160.0], stop_after=1200), [
            "1000/1000000 1971-02 10.0/s ETA 27h45m",
            "1200/1000000 1971-02 3.3/s ETA 83h14m",
        ])


class PreflightTests(Base):
    def test_fixtures_pass(self):
        msgs = self.messages()
        res = preflight(msgs, 512 * 2**20)
        parts = sum(1 + (m.edited_ts is not None) + len(m.reactions) for m in msgs)
        self.assertEqual(res, {"event_parts": parts, "duplicate_reactions_removed": 0,
                               "parts_over_limit": [], "files_over_limit": [],
                               "duplicate_source_ids": []})

    def test_finds_every_hard_stop(self):
        big = self.dir / "big.bin"
        big.write_bytes(b"x" * 11)

        def m(i, **kw):
            return Message(**{"source": "telegram", "source_id": f"telegram:{i}", "seq": i,
                              "sender": "owner", "ts": i, "kind": "text", "text": "SECRET-t", **kw})
        msgs = [
            m(1, text="SECRET-" + "a" * 70_000),                        # a message over the limit
            m(2, text="SECRET-" + "a" * 31_000, edited_ts=5),           # its edit is (twice the text)
            m(3, kind="media", media=Media(kind="file", path=big, mimetype=None, name="SECRET-n",
                                           size=11, width=None, height=None, duration_ms=None,
                                           missing=None)),
            m(4, reactions=(Reaction("owner", "👍", 4),), dup_reactions=2),
            m(4), m(5),
        ]
        res = preflight(msgs, 10)
        self.assertEqual(res, {"event_parts": 8, "duplicate_reactions_removed": 2,
                               "parts_over_limit": ["telegram:1 msg", "telegram:2 edit"],
                               "files_over_limit": ["telegram:3"],
                               "duplicate_source_ids": ["telegram:4"]})


class StubClient:
    """Answers sends with $e<seq> (the progress tests need no HTTP)."""
    max_upload = 100

    def back(self, room, from_token, limit, retry=True):
        return {"chunk": []}

    def send(self, room, who, etype, content, ts, txn, before_retry=None):
        return "$e" + content["org.indehome.import"]["id"].split(":")[1]


class CheckTests(Base):
    def expected(self, msgs):
        return {s: sum(1 for m in msgs if m.source == s) for s in ("telegram", "whatsapp")}

    def test_check_counts(self):
        c, room, msgs, last = self.import_all()
        finish(c, self.state, room, last)
        exp = self.expected(msgs)
        res = check(c, self.state, room, exp, progress=lambda s: None)
        self.assertEqual(res["telegram"], {"source": exp["telegram"], "state": exp["telegram"],
                                           "room": exp["telegram"]})
        self.assertEqual(res["whatsapp"], {"source": exp["whatsapp"], "state": exp["whatsapp"],
                                           "room": exp["whatsapp"]})
        self.assertEqual(res["duplicates"], [])
        vo = sum(1 for m in msgs if m.media and m.media.missing == "view_once")
        de = sum(1 for m in msgs if m.media and m.media.missing == "deleted")
        self.assertEqual(res["placeholders"], {"view_once": vo, "deleted": de})
        self.assertTrue(vo and de)
        c.page_size = 1  # check pages through /messages, with progress every 50 pages
        lines = []
        clock = iter(range(0, 1000, 10))
        self.assertEqual(check(c, self.state, room, exp, progress=lines.append,
                               clock=lambda: float(next(clock))), res)
        total = len(self.fake.ours(room))
        self.assertEqual(lines, [f"checked 50/{total} events 5.0/s ETA 0h01m"])
        dup = dict(self.fake.tagged(room)[3]["content"])
        self.fake.inject(room, OWNER, "m.room.message", dup)
        res = check(c, self.state, room, exp, progress=lambda s: None)
        self.assertEqual(res["duplicates"], [f"{dup['org.indehome.import']['id']} msg"])


    def test_check_counts_every_part(self):
        # The database lost the newest parts (an edit, a reaction) that the state still records,
        # as after a crash of the build's Postgres: msg counts still agree, check must not.
        c, room, msgs, last = self.import_all()
        finish(c, self.state, room, last)
        exp = self.expected(msgs)
        res = check(c, self.state, room, exp, progress=lambda s: None)
        n = len(self.fake.ours(room))
        self.assertEqual(res["events"], {"state": n, "room": n})
        self.assertTrue(check_ok(res))
        lost = [e for e in self.fake.ours(room) if e["content"]["org.indehome.import"]["part"] != "msg"][-1]
        self.fake.lose(room, lost["event_id"])
        res = check(c, self.state, room, exp, progress=lambda s: None)
        self.assertEqual(res["telegram"]["room"], exp["telegram"])
        self.assertEqual(res["whatsapp"]["room"], exp["whatsapp"])
        self.assertEqual(res["events"], {"state": n, "room": n - 1})
        self.assertFalse(check_ok(res))


class CliTests(Base):
    def config(self, limit=None):
        token = self.dir / "as_token"
        token.write_text(fake_synapse.TOKEN + "\n")
        cfg = {"homeserver": self.fake.url, "as_token_file": str(token),
               "state": str(self.dir / "cli-state.sqlite"),
               "telegram": {"export": str(self.dir / "telegram"), "people": self.people},
               "whatsapp": {"db": str(self.dir / "msgstore.db"), "media_root": str(self.dir / "wa"),
                            "chats": self.chats},
               "limit": limit}
        path = self.dir / "config.json"
        path.write_text(json.dumps(cfg))
        return path

    def cli_state(self):
        s = State(self.dir / "cli-state.sqlite")
        self.addCleanup(s.db.close)
        return s

    def cli(self, cfg, *args):
        p = subprocess.run([sys.executable, str(MAIN), *args, "--config", str(cfg)],
                           capture_output=True, text=True, timeout=120)
        for out in (p.stdout, p.stderr):
            self.assertNotIn("SECRET", out)
            self.assertNotIn("Traceback", out)
        return p

    def test_output_never_contains_text(self):
        cfg = self.config()
        p = self.cli(cfg, "measure")
        self.assertEqual(p.returncode, 0, p.stderr)
        out = json.loads(p.stdout)
        self.assertIn("free_bytes", out)
        self.assertGreater(out["media_bytes"], 0)
        p = self.cli(cfg, "import", "--stop-after", "5")
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertIn(f"read {len(self.messages())} messages", p.stdout)
        room = self.cli_state().room()
        self.assertEqual(len(self.fake.tagged(room)), 5)
        p = self.cli(cfg, "import")
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertEqual(len(self.fake.tagged(room)), len(self.messages()))
        p = self.cli(cfg, "check")
        self.assertEqual(p.returncode, 0, p.stdout + p.stderr)
        res = json.loads(p.stdout)
        self.assertEqual(res["duplicates"], [])
        # a planted duplicate makes check fail
        dup = dict(self.fake.tagged(room)[0]["content"])
        self.fake.inject(room, OWNER, "m.room.message", dup)
        p = self.cli(cfg, "check")
        self.assertEqual(p.returncode, 1)

    def test_measure_reports_preflight_and_space(self):
        cfg = self.config()
        seed = self.dir / "media_store_seed" / "local_content"
        seed.mkdir(parents=True)
        (seed / "f").write_bytes(b"s" * 1000)
        p = self.cli(cfg, "measure")
        self.assertEqual(p.returncode, 0, p.stderr)
        out = json.loads(p.stdout)
        msgs = self.messages()
        parts = sum(1 + (m.edited_ts is not None) + len(m.reactions) for m in msgs)
        self.assertEqual(out["preflight"], {"event_parts": parts, "duplicate_reactions_removed": 0,
                                            "parts_over_limit": 0, "files_over_limit": 0,
                                            "duplicate_source_ids": 0})
        self.assertEqual(out["space_needed_estimate"]["seed_media_bytes"], 1000)
        self.assertEqual(out["space_needed_estimate"]["bytes"],
                         2 * out["media_bytes"] + 1000 + 2 * 1024 * parts)
        self.assertIn("free_bytes", out)

    def test_import_refuses_on_preflight(self):
        cfg = self.config()
        export = self.dir / "telegram" / "result.json"
        data = json.loads(export.read_text())
        data["messages"].append({"id": 900, "type": "message", "date_unixtime": "5000",
                                 "from_id": "user111", "text": "SECRET-" + "a" * 70_000})
        export.write_text(json.dumps(data))
        p = self.cli(cfg, "import")
        self.assertEqual(p.returncode, 2)
        self.assertIn("telegram:900 msg", p.stdout)
        self.assertEqual(p.stderr.strip().splitlines(),
                         ["matrix-import: pre-flight failed: 1 parts over the size limit, "
                          "0 files over the upload limit, 0 duplicate source IDs"])
        self.assertEqual(self.fake.of("POST", "/createRoom"), [])
        self.assertFalse((self.dir / "cli-state.sqlite").exists())
        p = self.cli(cfg, "measure")
        self.assertEqual(json.loads(p.stdout)["preflight"]["parts_over_limit"], 1)

    def test_missing_config_key_is_named(self):
        cfg = self.config()
        data = json.loads(cfg.read_text())
        del data["whatsapp"]["chats"]
        cfg.write_text(json.dumps(data))
        for cmd in ("measure", "import", "check"):
            p = self.cli(cfg, cmd)
            self.assertEqual(p.returncode, 2)
            self.assertEqual(p.stderr.strip(), "matrix-import: config: missing key whatsapp.chats")

    def test_limit(self):
        cfg = self.config(limit=3)
        p = self.cli(cfg, "import")
        self.assertEqual(p.returncode, 0, p.stderr)
        room = self.cli_state().db.execute(
            "SELECT room_id FROM rooms").fetchone()[0]
        ids = [e["content"]["org.indehome.import"]["id"] for e in self.fake.tagged(room)]
        self.assertEqual(sorted(ids), sorted(
            [m.source_id for m in self.messages() if m.source == "whatsapp"][:3]
            + [m.source_id for m in self.messages() if m.source == "telegram"][:3]))
        self.assertEqual(self.cli(cfg, "check").returncode, 0)
        p = self.cli(cfg, "import", "--limit", "4")
        self.assertNotEqual(p.returncode, 0)  # the room is finished: nothing to resume

    def test_empty_import_finishes(self):
        cfg = self.config(limit=0)
        p = self.cli(cfg, "import")
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertIn("finished", p.stdout)
        self.assertEqual(self.cli(cfg, "check").returncode, 0)

    def test_errors_are_one_line_and_content_free(self):
        cfg = self.config()
        self.fake.fail_next(10**6, 403)
        p = self.cli(cfg, "import")
        self.assertNotEqual(p.returncode, 0)
        self.assertEqual(len(p.stderr.strip().splitlines()), 1, p.stderr)
        self.fake.fail_next(0)
        people = json.loads(cfg.read_text())
        people["telegram"]["people"] = {"user111": "owner"}
        cfg.write_text(json.dumps(people))
        p = self.cli(cfg, "import")
        self.assertNotEqual(p.returncode, 0)
        self.assertEqual(len(p.stderr.strip().splitlines()), 1, p.stderr)


if __name__ == "__main__":
    unittest.main()
