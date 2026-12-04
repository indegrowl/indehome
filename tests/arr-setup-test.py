#!/usr/bin/env python3
"""Tests for pkgs/arr-setup.py against a fake Prowlarr and a fake Radarr/Sonarr (http.server in threads).

Run: python3 tests/arr-setup-test.py [path-to-script]

The fake keeps tags, indexer proxies and indexers in memory, masks fields named
username/password with ******** on GET (as Prowlarr does), requires the API key,
requires forceSave on indexer and indexer proxy writes, and records every request.
As real Prowlarr 3.0, a create runs the connection test whenever the item is enabled
(an indexer with enable true, a proxy with any tag), forceSave or not, and the fake
fails that test (as an offline VM, or a FlareSolverr still starting, does); an update
with forceSave is not tested. A create sets `added`, and an update keeps what is sent.
Prowlarr applications behave the same (tested at create unless syncLevel is "disabled").

The fake Radarr/Sonarr (ServarrFake) is built from the answers recorded from the real
binaries in tests/arr-api/*.json: config/host, mediamanagement and naming singletons, the
QBittorrent download client schema, root folders. As the real ones it masks password and
apiKey fields (not username), and requires forceSave on download client writes.
"""
import copy
import json
import os
import socket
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


API_DIR = os.path.join(os.path.dirname(os.path.abspath(__file__)), "arr-api")


def recorded(name):
    with open(os.path.join(API_DIR, name + ".json")) as f:
        return json.load(f)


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
SCHEMA_APPLICATIONS = [recorded("radarr-7")["prowlarrApplicationSchema"],
                       recorded("sonarr-5")["prowlarrApplicationSchema"]]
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
        self.applications = []
        self.commands = []   # POST /command bodies, in order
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
            if f["name"] in ("username", "password", "apiKey"):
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
                if kind == "command" and rest is None:
                    if method == "GET":
                        return self.reply(200, fake.commands)
                    if method == "POST":
                        c = dict(body, id=fake.new_id(), status="queued")
                        fake.commands.append(c)
                        return self.reply(201, c)
                if kind == "tag":
                    if method == "GET":
                        return self.reply(200, fake.tags)
                    if method == "POST":
                        t = {"id": fake.new_id(), "label": body["label"]}
                        fake.tags.append(t)
                        return self.reply(201, t)
                if kind in ("indexer", "indexerproxy", "applications"):
                    store, schema = {"indexer": (fake.indexers, SCHEMA_INDEXERS),
                                     "indexerproxy": (fake.proxies, SCHEMA_PROXIES),
                                     "applications": (fake.applications, SCHEMA_APPLICATIONS)}[kind]
                    if method in ("POST", "PUT") and "forceSave=true" not in query:
                        return self.reply(400, {"message": "forceSave missing"})
                    if method == "GET" and rest == "schema":
                        return self.reply(200, schema)
                    if method == "GET" and rest is None:
                        return self.reply(200, [fake.masked(i) for i in store])
                    if method == "POST" and rest is None:
                        tested = {"indexer": body.get("enable"), "indexerproxy": body.get("tags"),
                                  "applications": body.get("syncLevel") != "disabled"}[kind]
                        if tested:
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
        return {f["name"]: f.get("value") for f in item["fields"]}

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

    def application_decl(self, name="Radarr", port=7878):
        self.write("radarr_key", "radarr-app-key\n")
        return {"name": name, "implementation": name, "syncLevel": "fullSync",
                "fields": {"prowlarrUrl": "http://192.168.15.1:9696",
                           "baseUrl": "http://192.168.15.5:%d" % port},
                "secretFields": {"apiKey": self.p("radarr_key")}, "tags": []}

    def test_application_created(self):
        self.decl["prowlarr"]["applications"] = [self.application_decl()]
        r = self.run_ok()
        [a] = self.fake.applications
        self.assertEqual((a["name"], a["implementation"], a["syncLevel"]), ("Radarr", "Radarr", "fullSync"))
        f = self.fields(a)
        self.assertEqual(f["prowlarrUrl"], "http://192.168.15.1:9696")
        self.assertEqual(f["baseUrl"], "http://192.168.15.5:7878")
        self.assertEqual(f["apiKey"], "radarr-app-key")
        self.assertIn("changed: application Radarr (created)", r.stdout)
        start = len(self.fake.requests)
        self.assertIn("unchanged", self.run_ok().stdout)
        self.assertEqual(self.writes(start), [("PUT", "/api/v1/config/host/1")])

    def test_application_created_when_app_down(self):
        # The fake fails the create-time connection test of anything enabled, as Prowlarr does when
        # Radarr is not up yet: the create must go in disabled, then be enabled by a forceSave update.
        self.decl["prowlarr"]["applications"] = [self.application_decl()]
        r = self.run_ok()
        creates = [b for m, p, b in self.fake.requests if m == "POST" and "/applications" in p]
        self.assertEqual([c["syncLevel"] for c in creates], ["disabled"])
        [a] = self.fake.applications
        self.assertEqual(a["syncLevel"], "fullSync")
        self.assertEqual(self.fields(a)["apiKey"], "radarr-app-key")  # re-sent by the update
        self.assertNotIn("radarr-app-key", r.stdout + r.stderr)

    def test_application_key_change_resent(self):
        self.decl["prowlarr"]["applications"] = [self.application_decl()]
        self.run_ok()
        self.write("radarr_key", "radarr-app-key-2\n")
        self.run_ok()
        self.assertEqual(self.fields(self.fake.applications[0])["apiKey"], "radarr-app-key-2")

    def test_state_file_private_and_hashed(self):
        self.run_ok()
        path = self.p("state.json")
        self.assertEqual(os.stat(path).st_mode & 0o777, 0o600)
        with open(path) as f:
            text = f.read()
        for s in SECRETS:
            self.assertNotIn(s, text)
        self.assertIn("prowlarr/indexer/RuTracker/password", text)


APP_KEY = "radarr-key-0123456789abcdef"  # the *arr app's own API key (the apiKeyFile of its declaration)
QBT_PASS = "qbt-s3cret-pass"
LOGIN_PASS = "arr-login-s3cret"
NEW_QBT_PASS = "qbt-n3w-pass"


class ServarrFake:
    """A fake Radarr/Sonarr serving `base`, built from a recording (see the module docstring)."""

    def __init__(self, rec, base=None, key=APP_KEY):
        self.rec = rec
        self.base = base or rec["apiBase"]
        self.key = key
        self.lock = threading.Lock()
        self.requests = []
        self.host = dict(copy.deepcopy(rec["host"]), id=1)
        self.settings = {"mediamanagement": dict(copy.deepcopy(rec["mediamanagement"]), id=1),
                         "naming": dict(copy.deepcopy(rec["naming"]), id=1)}
        self.clients = []
        self.roots = []
        # Quality profiles (as Recyclarr leaves them) and Radarr's languages.
        self.profiles = []
        self.languages = [{"id": -1, "name": "Any"}, {"id": -2, "name": "Original"},
                          {"id": 1, "name": "English"}]
        self.next_id = 10

    @staticmethod
    def masked(item):
        item = copy.deepcopy(item)
        for f in item.get("fields", []):
            if f["name"] in ("password", "apiKey") and f.get("value"):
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
                    if self.headers.get("X-Api-Key") != fake.key:
                        return self.reply(401, {"message": "bad key"})
                    if not path.startswith(fake.base + "/"):
                        return self.reply(404, {"message": "wrong base %s" % path})
                    self.route(method, path[len(fake.base) + 1:], query, body)

            def route(self, method, path, query, body):
                p = path.split("/")
                if path == "system/status" and method == "GET":
                    return self.reply(200, {"version": fake.rec["version"]})
                if p[0] == "config" and len(p) >= 2:
                    obj = fake.host if p[1] == "host" else fake.settings.get(p[1])
                    if obj is not None and method == "GET" and len(p) == 2:
                        return self.reply(200, dict(obj, password=MASK) if p[1] == "host" else obj)
                    if obj is not None and method == "PUT" and len(p) == 3:
                        obj.clear()
                        obj.update(body)
                        return self.reply(202, obj)
                if path == "downloadclient/schema" and method == "GET":
                    return self.reply(200, [fake.rec["downloadClientSchema"]])
                if p[0] == "downloadclient":
                    if method in ("POST", "PUT") and "forceSave=true" not in query:
                        return self.reply(400, {"message": "forceSave missing"})
                    if method == "GET" and len(p) == 1:
                        return self.reply(200, [fake.masked(c) for c in fake.clients])
                    if method == "POST" and len(p) == 1:
                        if body.get("enable"):  # the connection test, as the real one: qBittorrent is not there
                            return self.reply(400, [{"propertyName": "", "errorMessage": "Unable to connect"}])
                        item = dict(body, id=fake.new_id())
                        fake.clients.append(item)
                        return self.reply(201, fake.masked(item))
                    if method == "PUT" and len(p) == 2:
                        for i, c in enumerate(fake.clients):
                            if c["id"] == int(p[1]):
                                fake.clients[i] = dict(body, id=c["id"])
                                return self.reply(202, fake.masked(fake.clients[i]))
                        return self.reply(404)
                if path == "language" and method == "GET":
                    return self.reply(200, fake.languages)
                if p[0] == "qualityprofile":
                    if method == "GET" and len(p) == 1:
                        return self.reply(200, fake.profiles)
                    if method == "PUT" and len(p) == 2:
                        for i, q in enumerate(fake.profiles):
                            if q["id"] == int(p[1]):
                                fake.profiles[i] = dict(body, id=q["id"])
                                return self.reply(202, fake.profiles[i])
                        return self.reply(404)
                if p[0] == "rootfolder":
                    if method == "GET":
                        return self.reply(200, fake.roots)
                    if method == "POST":
                        item = {"id": fake.new_id(), "path": body["path"]}
                        fake.roots.append(item)
                        return self.reply(201, item)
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

    def new_id(self):
        self.next_id += 1
        return self.next_id


class ServarrTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.dir = self.tmp.name
        self.servers = []
        self.output = ""
        self.write("apikey", APP_KEY + "\n")
        self.write("login_pass", LOGIN_PASS + "\n")
        self.write("qbt_pass", QBT_PASS + "\n")
        self.fake = self.start(recorded("radarr-7"))
        self.decl = {"radarr": self.radarr_decl(self.fake)}

    def start(self, rec, base=None):
        fake = ServarrFake(rec, base)
        server = ThreadingHTTPServer(("127.0.0.1", 0), fake.handler())
        threading.Thread(target=server.serve_forever, daemon=True).start()
        self.servers.append(server)
        fake.url = "http://127.0.0.1:%d" % server.server_address[1]
        return fake

    def tearDown(self):
        for s in self.servers:
            s.shutdown()
            s.server_close()
        self.tmp.cleanup()

    def p(self, name):
        return os.path.join(self.dir, name)

    def write(self, name, text):
        with open(self.p(name), "w") as f:
            f.write(text)

    def radarr_decl(self, fake):
        return {
            "url": fake.url, "apiBase": fake.base, "apiKeyFile": self.p("apikey"),
            "login": {"username": "admin", "passwordFile": self.p("login_pass")},
            "downloadClients": [{
                "name": "qBittorrent", "implementation": "QBittorrent", "enable": True, "priority": 1,
                "removeCompletedDownloads": True, "removeFailedDownloads": True,
                "fields": {"host": "192.168.15.1", "port": 8080, "useSsl": False,
                           "username": "admin", "movieCategory": "movies"},
                "secretFields": {"password": self.p("qbt_pass")}}],
            "rootFolders": ["/srv/media/movies"],
            "mediaManagement": {"copyUsingHardlinks": True, "recycleBin": "", "importExtraFiles": False,
                                "setPermissionsLinux": False, "minimumFreeSpaceWhenImporting": 10240,
                                "autoUnmonitorPreviouslyDownloadedMovies": True},
            "naming": {"renameMovies": True, "movieFolderFormat": "{Movie Title} ({Release Year})"}}

    def run_script(self, wait="10"):
        path = self.p("decl.json")
        with open(path, "w") as f:
            json.dump(self.decl, f)
        env = dict(os.environ, ARR_SETUP_STATE=self.p("state.json"), ARR_SETUP_WAIT=wait)
        r = subprocess.run([sys.executable, SCRIPT, path], env=env,
                           capture_output=True, text=True, timeout=60)
        self.output += r.stdout + r.stderr
        return r

    def run_ok(self):
        r = self.run_script()
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        return r

    def writes(self, fake, start=0):
        return [(m, p) for m, p, _ in fake.requests[start:] if m in ("POST", "PUT", "DELETE")]

    @staticmethod
    def fields(item):
        return {f["name"]: f.get("value") for f in item["fields"]}

    def test_servarr_creates_from_empty(self):
        r = self.run_ok()
        self.assertIn("changed:", r.stdout)
        [c] = self.fake.clients
        self.assertEqual(c["name"], "qBittorrent")
        self.assertEqual(c["implementation"], "QBittorrent")
        self.assertEqual((c["enable"], c["priority"]), (True, 1))
        self.assertTrue(c["removeCompletedDownloads"] and c["removeFailedDownloads"])
        f = self.fields(c)
        self.assertEqual({k: f[k] for k in ("host", "port", "useSsl", "username", "movieCategory")},
                         {"host": "192.168.15.1", "port": 8080, "useSsl": False,
                          "username": "admin", "movieCategory": "movies"})
        self.assertEqual(f["password"], QBT_PASS)
        self.assertEqual([x["path"] for x in self.fake.roots], ["/srv/media/movies"])
        mm = self.fake.settings["mediamanagement"]
        for k, v in self.decl["radarr"]["mediaManagement"].items():
            self.assertEqual(mm[k], v, k)
        for k, v in self.decl["radarr"]["naming"].items():
            self.assertEqual(self.fake.settings["naming"][k], v, k)
        host = self.fake.host
        self.assertEqual(host["username"], "admin")
        self.assertEqual(host["authenticationMethod"], "forms")
        self.assertEqual(host["password"], LOGIN_PASS)

    def profile(self, name, language):
        lang = [l for l in self.fake.languages if l["name"] == language][0]
        q = {"id": self.fake.new_id(), "name": name, "upgradeAllowed": True, "cutoff": 7,
             "items": [], "formatItems": [{"format": 3, "name": "Language: Not Original", "score": -10000}],
             "language": dict(lang)}
        self.fake.profiles.append(q)
        return q

    def test_profile_language_set_when_different(self):
        self.decl["radarr"]["qualityProfileLanguages"] = {"HD Bluray + WEB": "Any", "Any language": "Any"}
        self.profile("HD Bluray + WEB", "Original")
        self.profile("Any language", "Original")
        other = copy.deepcopy(self.profile("HD-1080p", "Original"))
        r = self.run_ok()
        self.assertIn("changed: radarr profile HD Bluray + WEB language", r.stdout)
        self.assertIn("changed: radarr profile Any language language", r.stdout)
        langs = {q["name"]: q["language"] for q in self.fake.profiles}
        self.assertEqual(langs["HD Bluray + WEB"], {"id": -1, "name": "Any"})
        self.assertEqual(langs["Any language"], {"id": -1, "name": "Any"})
        # Everything else in the profile is kept, and undeclared profiles are left alone.
        q = [q for q in self.fake.profiles if q["name"] == "Any language"][0]
        self.assertEqual(q["formatItems"], [{"format": 3, "name": "Language: Not Original", "score": -10000}])
        self.assertEqual([q for q in self.fake.profiles if q["name"] == "HD-1080p"], [other])
        start = len(self.fake.requests)
        self.assertEqual(self.run_ok().stdout.strip(), "unchanged")
        self.assertEqual(self.writes(self.fake, start), [("PUT", "/api/v3/config/host/1")])

    def test_profile_language_unchanged_when_equal(self):
        self.decl["radarr"]["qualityProfileLanguages"] = {"Any language": "Any"}
        self.profile("Any language", "Any")
        r = self.run_ok()
        self.assertNotIn("profile", r.stdout)
        self.assertFalse([w for w in self.writes(self.fake) if "qualityprofile" in w[1]])

    def test_profile_missing_not_a_failure(self):
        # Recyclarr has not created it yet (first boot with GitHub down): said, not failed.
        self.decl["radarr"]["qualityProfileLanguages"] = {"Any language": "Any"}
        r = self.run_ok()
        self.assertIn("arr-setup: radarr profile 'Any language' not there yet", r.stdout)
        self.assertNotIn("Any language", r.stderr)
        self.assertFalse([w for w in self.writes(self.fake) if "qualityprofile" in w[1]])

    def test_profiles_only_declaration(self):
        # radarr-profiles.service (after each successful Recyclarr sync): only the profile
        # languages; login, download clients, root folders and settings are not touched or read.
        self.decl = {"radarr": {"url": self.fake.url, "apiBase": self.fake.base, "apiKeyFile": self.p("apikey"),
                                "qualityProfileLanguages": {"Any language": "Any"}}}
        self.profile("Any language", "Original")
        r = self.run_ok()
        self.assertIn("changed: radarr profile Any language language", r.stdout)
        paths = sorted({p.split("?")[0] for m, p, _ in self.fake.requests})
        self.assertEqual(paths, ["/api/v3/language", "/api/v3/qualityprofile",
                                 "/api/v3/qualityprofile/%d" % self.fake.profiles[0]["id"],
                                 "/api/v3/system/status"])
        self.assertEqual(self.fake.clients, [])
        self.assertEqual(self.fake.roots, [])
        self.assertFalse(os.path.exists(self.p("state.json")))

    def test_profile_unknown_language_fails(self):
        self.decl["radarr"]["qualityProfileLanguages"] = {"Any language": "Klingon"}
        self.profile("Any language", "Original")
        r = self.run_script()
        self.assertNotEqual(r.returncode, 0)
        self.assertIn("Klingon", r.stderr)

    def test_servarr_second_run_unchanged(self):
        self.run_ok()
        start = len(self.fake.requests)
        r = self.run_ok()
        self.assertEqual(r.stdout.strip(), "unchanged")
        self.assertEqual(self.writes(self.fake, start), [("PUT", "/api/v3/config/host/1")])

    def test_download_client_password_change_resent(self):
        self.run_ok()
        self.write("qbt_pass", NEW_QBT_PASS + "\n")
        start = len(self.fake.requests)
        r = self.run_ok()
        [c] = self.fake.clients
        self.assertEqual(self.writes(self.fake, start), [
            ("PUT", "/api/v3/config/host/1"), ("PUT", "/api/v3/downloadclient/%d?forceSave=true" % c["id"])])
        self.assertEqual(self.fields(c)["password"], NEW_QBT_PASS)
        self.assertIn("changed: radarr downloadclient qBittorrent (updated)", r.stdout)

    def test_media_management_drift_corrected(self):
        self.run_ok()
        mm = self.fake.settings["mediamanagement"]
        mm["recycleBin"] = "/x"
        before = dict(mm)
        start = len(self.fake.requests)
        r = self.run_ok()
        puts = [(p, b) for m, p, b in self.fake.requests[start:]
                if m == "PUT" and "mediamanagement" in p]
        self.assertEqual([p for p, _ in puts], ["/api/v3/config/mediamanagement/1"])
        self.assertEqual(puts[0][1], dict(before, recycleBin=""))
        self.assertEqual(mm["recycleBin"], "")
        self.assertIn("changed: radarr config mediamanagement", r.stdout)

    def test_servarr_undeclared_left_alone(self):
        other = dict(self.fake.rec["downloadClientSchema"], name="Other", id=3, enable=True)
        self.fake.clients.append(other)
        self.fake.roots.append({"id": 2, "path": "/old"})
        self.run_ok()
        self.run_ok()
        self.assertNotIn("DELETE", [m for m, _, _ in self.fake.requests])
        self.assertFalse([r for r in self.fake.requests
                          if r[0] == "PUT" and (r[1].startswith("/api/v3/downloadclient/3")
                                                or r[1].startswith("/api/v3/rootfolder"))])
        self.assertEqual(sorted(c["name"] for c in self.fake.clients), ["Other", "qBittorrent"])
        self.assertEqual(self.fake.clients[0], other)
        self.assertEqual(sorted(x["path"] for x in self.fake.roots), ["/old", "/srv/media/movies"])

    def test_sonarr_uses_its_base(self):
        rec = recorded("sonarr-5")
        fake = self.start(rec, base="/api/v9")  # not the recorded one: the declaration's apiBase wins
        d = self.radarr_decl(fake)
        d["downloadClients"][0]["fields"].pop("movieCategory")
        d["downloadClients"][0]["fields"]["tvCategory"] = "tv"
        d["rootFolders"] = ["/srv/media/tv"]
        d["mediaManagement"] = {"copyUsingHardlinks": True, "autoUnmonitorPreviouslyDownloadedEpisodes": True}
        d["naming"] = {"renameEpisodes": True, "seasonFolderFormat": "Season {season}"}
        self.decl = {"sonarr": d}
        self.run_ok()
        self.assertTrue(fake.requests)
        for m, path, _ in fake.requests:
            self.assertTrue(path.startswith("/api/v9/"), path)
        self.assertEqual(self.fields(fake.clients[0])["tvCategory"], "tv")
        self.assertTrue(fake.settings["naming"]["renameEpisodes"])
        self.assertEqual([x["path"] for x in fake.roots], ["/srv/media/tv"])
        self.assertIn("unchanged", self.run_ok().stdout)

    def test_no_secret_in_output(self):
        self.run_ok()
        self.write("qbt_pass", NEW_QBT_PASS + "\n")
        self.run_ok()
        self.decl["radarr"]["downloadClients"][0]["fields"]["nonsuchfield"] = "x"
        r = self.run_script()
        self.assertNotEqual(r.returncode, 0)
        self.assertIn("nonsuchfield", r.stderr)
        for s in (QBT_PASS, NEW_QBT_PASS, APP_KEY, LOGIN_PASS):
            self.assertNotIn(s, self.output)

    def test_state_keys(self):
        self.run_ok()
        with open(self.p("state.json")) as f:
            self.assertIn("radarr/downloadclient/qBittorrent/password", json.load(f))

    # indexerSync: after the app's setup, Prowlarr is asked to push its indexers (ApplicationIndexerSync).
    SYNC_LINE = "arr-setup: radarr: asked Prowlarr to sync its indexers"

    def with_prowlarr(self):
        prowlarr = Fake()
        server = ThreadingHTTPServer(("127.0.0.1", 0), prowlarr.handler())
        threading.Thread(target=server.serve_forever, daemon=True).start()
        self.servers.append(server)
        self.write("prowlarr_key", KEY + "\n")
        self.decl["radarr"]["indexerSync"] = {"url": "http://127.0.0.1:%d" % server.server_address[1],
                                              "apiKeyFile": self.p("prowlarr_key")}
        return prowlarr

    def test_indexer_sync_asked_last(self):
        prowlarr = self.with_prowlarr()
        r = self.run_ok()
        self.assertEqual([c["name"] for c in prowlarr.commands], ["ApplicationIndexerSync"])
        # With Prowlarr's key, at /api/v1, and after everything else (the last line out).
        self.assertEqual([(m, p) for m, p, _ in prowlarr.requests if m != "GET"], [("POST", "/api/v1/command")])
        lines = r.stdout.strip().splitlines()
        self.assertEqual(lines[-1], self.SYNC_LINE)
        self.assertTrue(lines[0].startswith("changed: radarr "), lines)
        self.assertNotIn(KEY, self.output)

    def test_indexer_sync_not_a_change(self):
        prowlarr = self.with_prowlarr()
        self.run_ok()
        r = self.run_ok()
        # Asked again on every run, informational: "unchanged" still follows.
        self.assertEqual(r.stdout.strip().splitlines(), [self.SYNC_LINE, "unchanged"])
        self.assertEqual(len(prowlarr.commands), 2)

    def test_indexer_sync_waits_for_prowlarr(self):
        prowlarr = self.with_prowlarr()
        prowlarr.fail = 3
        self.run_ok()
        self.assertEqual([c["name"] for c in prowlarr.commands], ["ApplicationIndexerSync"])

    def test_indexer_sync_prowlarr_down_fails(self):
        self.with_prowlarr()
        # Nothing listens there: everything else is applied, then the run fails (retried by systemd).
        s = socket.socket()
        s.bind(("127.0.0.1", 0))
        port = s.getsockname()[1]
        s.close()
        self.decl["radarr"]["indexerSync"]["url"] = "http://127.0.0.1:%d" % port
        r = self.run_script(wait="2")
        self.assertNotEqual(r.returncode, 0)
        self.assertIn("arr-setup: radarr indexer sync: Prowlarr did not answer within 2s", r.stderr)
        self.assertIn("failed: radarr indexer sync", r.stderr)
        self.assertEqual(len(self.fake.clients), 1)
        self.assertEqual([x["path"] for x in self.fake.roots], ["/srv/media/movies"])

    def test_indexer_sync_bad_key_fails(self):
        prowlarr = self.with_prowlarr()
        self.write("prowlarr_key", "wrong\n")
        r = self.run_script(wait="2")
        self.assertNotEqual(r.returncode, 0)
        self.assertIn("radarr indexer sync", r.stderr)
        self.assertEqual(prowlarr.commands, [])

    def test_indexer_sync_skipped_after_a_failure(self):
        prowlarr = self.with_prowlarr()
        self.decl["radarr"]["downloadClients"][0]["fields"]["nonsuchfield"] = "x"
        r = self.run_script()
        self.assertNotEqual(r.returncode, 0)
        self.assertEqual(prowlarr.commands, [])
        self.assertNotIn("indexer sync", r.stdout + r.stderr)


if __name__ == "__main__":
    unittest.main(argv=[sys.argv[0]], verbosity=2)
