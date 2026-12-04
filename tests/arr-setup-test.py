#!/usr/bin/env python3
"""Tests for pkgs/arr-setup.py against a fake Prowlarr (http.server in a thread).

Run: python3 tests/arr-setup-test.py [path-to-script]

The fake keeps tags, indexer proxies and indexers in memory, masks fields named
username/password with ******** on GET (as Prowlarr does), requires the API key,
requires forceSave on indexer and indexer proxy writes, and records every request.
As real Prowlarr 3.0, a create runs the connection test whenever the item is enabled
(an indexer with enable true, a proxy with any tag), forceSave or not, and the fake
fails that test (as an offline VM, or a FlareSolverr still starting, does); an update
with forceSave is not tested. A create sets `added`, and an update keeps what is sent.
"""
import copy
import json
import os
import subprocess
import sys
import tempfile
import threading
import unittest
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

SCRIPT = os.path.abspath(sys.argv[1] if len(sys.argv) > 1 else
                         os.path.join(os.path.dirname(__file__), "..", "pkgs", "arr-setup.py"))
KEY = "test-api-key"
MASK = "********"
SECRETS = ["s3cret-user", "s3cret-pass", "s3cret-login", "n3w-pass"]


def field(name, value):
    return {"name": name, "value": value}


SCHEMA_INDEXERS = [
    {"name": "", "implementation": "RuTracker", "configContract": "RuTrackerSettings",
     "enable": False, "priority": 25, "appProfileId": 0, "tags": [], "redirect": False,
     "fields": [field("baseUrl", ""), field("russianLetters", True),
                field("username", ""), field("password", "")]},
    {"name": "", "implementation": "Cardigann", "definitionName": "1337x",
     "configContract": "CardigannSettings",
     "enable": False, "priority": 25, "appProfileId": 0, "tags": [], "redirect": False,
     "fields": [field("definitionFile", "1337x"), field("apiurl", "")]},
    {"name": "", "implementation": "Cardigann", "definitionName": "other",
     "configContract": "CardigannSettings",
     "enable": False, "priority": 25, "appProfileId": 0, "tags": [], "redirect": False,
     "fields": [field("definitionFile", "other")]},
]
SCHEMA_PROXIES = [
    {"name": "", "implementation": "FlareSolverr", "configContract": "FlareSolverrSettings",
     "tags": [], "fields": [field("host", ""), field("requestTimeout", 60)]},
]


class Fake:
    def __init__(self):
        self.lock = threading.Lock()
        self.requests = []   # (method, path, body)
        self.tags = []
        self.proxies = []
        self.indexers = []
        self.host = {"id": 1, "authenticationMethod": "none", "authenticationRequired": "enabled",
                     "username": "", "password": "", "passwordConfirmation": "", "port": 9696}
        self.fail = 0        # answer 503 this many more times
        self.garbage = 0     # answer 200 with a non-JSON body this many more times
        self.reject = set()  # kinds ("host", "indexer", ...) whose writes get a 400 echoing the values sent
        self.next_id = 1

    def new_id(self):
        self.next_id += 1
        return self.next_id

    @staticmethod
    def masked(item):
        item = copy.deepcopy(item)
        for f in item.get("fields", []):
            if f["name"] in ("username", "password"):
                f["value"] = MASK
        return item

    def handler(self):
        fake = self

        class H(BaseHTTPRequestHandler):
            def log_message(self, *a):
                pass

            def reply(self, code, obj=None):
                data = json.dumps(obj if obj is not None else {}).encode()
                self.send_response(code)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(data)))
                self.end_headers()
                self.wfile.write(data)

            def handle_any(self, method):
                n = int(self.headers.get("Content-Length") or 0)
                raw = self.rfile.read(n) if n else b""
                body = json.loads(raw) if raw else None
                path, _, query = self.path.partition("?")
                with fake.lock:
                    fake.requests.append((method, self.path, body))
                    if fake.fail > 0:
                        fake.fail -= 1
                        return self.reply(503, {"message": "starting"})
                    if fake.garbage > 0:
                        fake.garbage -= 1
                        data = b"<html>Starting</html>"
                        self.send_response(200)
                        self.send_header("Content-Length", str(len(data)))
                        self.end_headers()
                        self.wfile.write(data)
                        return
                    if self.headers.get("X-Api-Key") != KEY:
                        return self.reply(401, {"message": "bad key"})
                    self.route(method, path, query, body)

            def route(self, method, path, query, body):
                p = path.split("/")  # '', api, v1, kind, [id|schema]
                kind = p[3] if len(p) > 3 else ""
                rest = p[4] if len(p) > 4 else None
                if method in ("POST", "PUT") and (rest if kind == "config" else kind) in fake.reject:
                    # As Prowlarr's validation errors: they carry the submitted value.
                    sent = body.get("fields") or [{"name": k, "value": v} for k, v in body.items()]
                    return self.reply(400, [{"propertyName": f["name"], "attemptedValue": f["value"],
                                             "errorMessage": "rejected %s" % f["value"]} for f in sent])
                if path == "/api/v1/system/status" and method == "GET":
                    return self.reply(200, {"version": "fake"})
                if kind == "config" and rest == "host":
                    if method == "GET":
                        return self.reply(200, {**fake.host, "password": MASK})
                    if method == "PUT" and len(p) > 5:
                        fake.host = body
                        return self.reply(202, body)
                if kind == "tag":
                    if method == "GET":
                        return self.reply(200, fake.tags)
                    if method == "POST":
                        t = {"id": fake.new_id(), "label": body["label"]}
                        fake.tags.append(t)
                        return self.reply(201, t)
                if kind in ("indexer", "indexerproxy"):
                    store = fake.indexers if kind == "indexer" else fake.proxies
                    schema = SCHEMA_INDEXERS if kind == "indexer" else SCHEMA_PROXIES
                    if method in ("POST", "PUT") and "forceSave=true" not in query:
                        return self.reply(400, {"message": "forceSave missing"})
                    if method == "GET" and rest == "schema":
                        return self.reply(200, schema)
                    if method == "GET" and rest is None:
                        return self.reply(200, [fake.masked(i) for i in store])
                    if method == "POST" and rest is None:
                        if body.get("enable") if kind == "indexer" else body.get("tags"):
                            return self.reply(400, [{"propertyName": "", "errorMessage": "Unable to connect"}])
                        item = dict(body, id=fake.new_id(), added="2026-12-04T00:00:00Z")
                        store.append(item)
                        return self.reply(201, fake.masked(item))
                    if method == "PUT" and rest is not None:
                        for i, it in enumerate(store):
                            if it["id"] == int(rest):
                                store[i] = dict(body, id=it["id"])
                                return self.reply(202, fake.masked(store[i]))
                        return self.reply(404)
                return self.reply(404, {"message": "no route %s %s" % (method, path)})

            def do_GET(self):
                self.handle_any("GET")

            def do_POST(self):
                self.handle_any("POST")

            def do_PUT(self):
                self.handle_any("PUT")

            def do_DELETE(self):
                self.handle_any("DELETE")

        return H


class ArrSetupTest(unittest.TestCase):
    def setUp(self):
        self.fake = Fake()
        self.server = ThreadingHTTPServer(("127.0.0.1", 0), self.fake.handler())
        threading.Thread(target=self.server.serve_forever, daemon=True).start()
        self.tmp = tempfile.TemporaryDirectory()
        self.dir = self.tmp.name
        self.output = ""
        self.write("apikey", KEY)
        self.write("ru_user", SECRETS[0] + "\n")
        self.write("ru_pass", SECRETS[1] + "\n")
        self.write("login_pass", SECRETS[2] + "\n")
        self.decl_path = os.path.join(self.dir, "decl.json")
        self.decl = {"prowlarr": {
            "url": "http://127.0.0.1:%d" % self.server.server_address[1],
            "apiKeyFile": self.p("apikey"),
            "login": {"username": "admin", "passwordFile": self.p("login_pass")},
            "tags": ["flaresolverr"],
            "proxies": [{"name": "FlareSolverr", "implementation": "FlareSolverr",
                         "fields": {"host": "http://127.0.0.1:8191/", "requestTimeout": 60},
                         "tags": ["flaresolverr"]}],
            "indexers": [
                {"name": "RuTracker", "implementation": "RuTracker", "definitionFile": None,
                 "enable": True, "priority": 25, "appProfileId": 1, "redirect": False,
                 "fields": {"baseUrl": "https://rutracker.org/", "russianLetters": False},
                 "secretFields": {"username": self.p("ru_user"), "password": self.p("ru_pass")},
                 "tags": ["flaresolverr"]},
                {"name": "1337x", "implementation": "Cardigann", "definitionFile": "1337x",
                 "enable": True, "priority": 30, "appProfileId": 1, "redirect": False,
                 "fields": {"apiurl": "apibay.org"}, "secretFields": {}, "tags": []},
            ]}}

    def tearDown(self):
        self.server.shutdown()
        self.server.server_close()
        self.tmp.cleanup()

    def p(self, name):
        return os.path.join(self.dir, name)

    def write(self, name, text):
        with open(self.p(name), "w") as f:
            f.write(text)

    def run_script(self, wait="10"):
        with open(self.decl_path, "w") as f:
            json.dump(self.decl, f)
        env = dict(os.environ, ARR_SETUP_STATE=self.p("state.json"), ARR_SETUP_WAIT=wait)
        r = subprocess.run([sys.executable, SCRIPT, self.decl_path], env=env,
                           capture_output=True, text=True, timeout=60)
        self.output += r.stdout + r.stderr
        return r

    def run_ok(self):
        r = self.run_script()
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        return r

    def writes(self, start=0):
        return [(m, p) for m, p, _ in self.fake.requests[start:] if m in ("POST", "PUT", "DELETE")]

    def indexer(self, name):
        return next(i for i in self.fake.indexers if i["name"] == name)

    @staticmethod
    def fields(item):
        return {f["name"]: f["value"] for f in item["fields"]}

    def test_creates_everything_from_empty(self):
        r = self.run_ok()
        self.assertIn("changed:", r.stdout)
        tags = {t["label"]: t["id"] for t in self.fake.tags}
        self.assertIn("flaresolverr", tags)
        ru = self.indexer("RuTracker")
        self.assertEqual(ru["implementation"], "RuTracker")
        self.assertEqual(ru["configContract"], "RuTrackerSettings")
        self.assertTrue(ru["enable"])
        self.assertEqual(ru["appProfileId"], 1)
        self.assertEqual(ru["tags"], [tags["flaresolverr"]])
        self.assertEqual(self.fields(ru), {"baseUrl": "https://rutracker.org/", "russianLetters": False,
                                           "username": SECRETS[0], "password": SECRETS[1]})
        x = self.indexer("1337x")
        self.assertEqual(self.fields(x), {"definitionFile": "1337x", "apiurl": "apibay.org"})
        self.assertEqual(x["priority"], 30)
        self.assertTrue(x["enable"])
        self.assertEqual(x["added"], "2026-12-04T00:00:00Z")  # the update kept the create's date
        self.assertEqual(len(self.fake.proxies), 1)
        px = self.fake.proxies[0]
        self.assertEqual(px["name"], "FlareSolverr")
        self.assertEqual(px["tags"], [tags["flaresolverr"]])
        self.assertEqual(self.fields(px), {"host": "http://127.0.0.1:8191/", "requestTimeout": 60})

    def test_second_run_unchanged(self):
        self.run_ok()
        start = len(self.fake.requests)
        r = self.run_ok()
        self.assertIn("unchanged", r.stdout)
        self.assertNotIn("changed:", r.stdout)
        self.assertEqual(self.writes(start), [("PUT", "/api/v1/config/host/1")])

    def test_secret_change_resent(self):
        self.run_ok()
        start = len(self.fake.requests)
        self.write("ru_pass", SECRETS[3])
        r = self.run_ok()
        self.assertIn("changed:", r.stdout)
        ru = self.indexer("RuTracker")
        self.assertEqual(self.writes(start), [
            ("PUT", "/api/v1/config/host/1"),
            ("PUT", "/api/v1/indexer/%d?forceSave=true" % ru["id"])])
        self.assertEqual(self.fields(ru)["password"], SECRETS[3])
        self.assertEqual(self.fields(ru)["username"], SECRETS[0])

    def test_field_drift_corrected(self):
        self.run_ok()
        x = self.indexer("1337x")
        for f in x["fields"]:
            if f["name"] == "apiurl":
                f["value"] = "other.org"
        start = len(self.fake.requests)
        self.run_ok()
        self.assertEqual(self.writes(start), [
            ("PUT", "/api/v1/config/host/1"),
            ("PUT", "/api/v1/indexer/%d?forceSave=true" % x["id"])])
        self.assertEqual(self.fields(self.indexer("1337x"))["apiurl"], "apibay.org")

    def test_redirect_drift_corrected(self):
        self.run_ok()
        x = self.indexer("1337x")
        x["redirect"] = True
        start = len(self.fake.requests)
        r = self.run_ok()
        self.assertIn("changed: indexer 1337x (updated)", r.stdout)
        self.assertEqual(self.writes(start), [
            ("PUT", "/api/v1/config/host/1"),
            ("PUT", "/api/v1/indexer/%d?forceSave=true" % x["id"])])
        self.assertFalse(self.indexer("1337x")["redirect"])

    def test_undeclared_left_alone(self):
        manual = {"id": 99, "name": "Manual", "implementation": "Cardigann", "enable": True,
                  "priority": 1, "appProfileId": 1, "tags": [],
                  "fields": [field("definitionFile", "other")]}
        self.fake.indexers.append(copy.deepcopy(manual))
        self.run_ok()
        self.run_ok()
        self.assertEqual(self.indexer("Manual"), manual)
        self.assertFalse([r for r in self.fake.requests if r[0] == "DELETE"])
        self.assertFalse([r for r in self.fake.requests if r[1].startswith("/api/v1/indexer/99")])

    def test_login_set(self):
        self.run_ok()
        puts = [b for m, p, b in self.fake.requests if m == "PUT" and p == "/api/v1/config/host/1"]
        self.assertEqual(len(puts), 1)
        h = puts[0]
        self.assertEqual(h["username"], "admin")
        self.assertEqual(h["password"], SECRETS[2])
        self.assertEqual(h["passwordConfirmation"], SECRETS[2])
        self.assertEqual(h["authenticationMethod"], "forms")
        self.assertEqual(h["authenticationRequired"], "enabled")
        self.assertEqual(h["port"], 9696)

    def test_waits_for_api(self):
        self.fake.fail = 2
        self.run_ok()
        self.fake.fail = 10 ** 9
        r = self.run_script(wait="2")
        self.assertNotEqual(r.returncode, 0)
        self.assertIn("Prowlarr did not answer", r.stderr)

    def test_waits_through_non_json_startup_page(self):
        self.fake.garbage = 2
        self.run_ok()
        self.assertEqual(len(self.fake.indexers), 2)

    def test_unknown_field_fails(self):
        self.decl["prowlarr"]["indexers"][0]["fields"]["nonsuchfield"] = "x"
        r = self.run_script()
        self.assertNotEqual(r.returncode, 0)
        self.assertIn("nonsuchfield", r.stdout + r.stderr)

    def test_failed_indexer_does_not_stop_the_others(self):
        self.decl["prowlarr"]["indexers"][0]["fields"]["nonsuchfield"] = "x"  # RuTracker, the first
        r = self.run_script()
        self.assertNotEqual(r.returncode, 0)
        self.assertIn("arr-setup: indexer RuTracker: ", r.stderr)
        self.assertIn("nonsuchfield", r.stderr)
        self.assertIn("changed: indexer 1337x (created)", r.stdout)
        self.assertEqual([i["name"] for i in self.fake.indexers], ["1337x"])
        # No hash kept for the failed one: its secrets go out when it is fixed.
        with open(self.p("state.json")) as f:
            self.assertNotIn("RuTracker", f.read())

    def test_failed_proxy_does_not_stop_indexers(self):
        self.decl["prowlarr"]["proxies"][0]["fields"]["nonsuchfield"] = "x"
        r = self.run_script()
        self.assertNotEqual(r.returncode, 0)
        self.assertIn("arr-setup: proxy FlareSolverr: ", r.stderr)
        self.assertEqual(len(self.fake.indexers), 2)

    def test_echoed_secrets_redacted(self):
        for kind in ("host", "indexer"):  # the login, and RuTracker's username/password
            self.fake.reject = {kind}
            r = self.run_script()
            self.assertNotEqual(r.returncode, 0)
            self.assertIn("password: rejected ***", r.stderr)  # the messages are shown ...
            for s in SECRETS + [KEY]:                        # ... without the values read from files
                self.assertNotIn(s, r.stdout + r.stderr)
        self.assertIn("arr-setup: indexer RuTracker: ", r.stderr)
        self.assertIn("username: rejected ***", r.stderr)

    def test_corrupt_state_file(self):
        self.run_ok()
        self.write("state.json", "{not json")
        start = len(self.fake.requests)
        r = self.run_ok()
        self.assertNotIn("Traceback", r.stderr)
        ru = self.indexer("RuTracker")
        self.assertEqual(self.writes(start), [  # secrets resent once, state rewritten
            ("PUT", "/api/v1/config/host/1"),
            ("PUT", "/api/v1/indexer/%d?forceSave=true" % ru["id"])])
        self.assertIn("unchanged", self.run_ok().stdout)

    def test_no_secret_in_output(self):
        self.run_ok()
        self.write("ru_pass", SECRETS[3])
        self.run_ok()
        self.decl["prowlarr"]["indexers"][0]["fields"]["nonsuchfield"] = "x"
        self.run_script()
        for s in SECRETS:
            self.assertNotIn(s, self.output)

    def test_state_file_private_and_hashed(self):
        self.run_ok()
        path = self.p("state.json")
        self.assertEqual(os.stat(path).st_mode & 0o777, 0o600)
        with open(path) as f:
            text = f.read()
        for s in SECRETS:
            self.assertNotIn(s, text)
        self.assertIn("prowlarr/indexer/RuTracker/password", text)


if __name__ == "__main__":
    unittest.main(argv=[sys.argv[0]], verbosity=2)
