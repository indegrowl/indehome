#!/usr/bin/env python3
"""Make an *arr app (Prowlarr, Radarr, Sonarr) match a declaration, through its REST API.

Why: the apps keep their settings in a database that Nix cannot template. This runs as a
oneshot after every app start, so what the Nix config declares (login, tags, proxies,
indexers) is re-applied each time and drift in declared things is corrected. Things not
declared are left alone: nothing is ever deleted.

Usage: arr-setup.py <declaration.json>   (top level keyed by app: {"prowlarr": {...}, "radarr": {...}})
Env:   ARR_SETUP_STATE  state file (default /var/lib/arr-setup/state.json), mode 600
       ARR_SETUP_WAIT   seconds to wait for the API to answer (default 120)
Output: "changed: <what>" per change, "unchanged" when nothing changed. A proxy or indexer that
fails is reported ("arr-setup: <what>: <error>") and the others are still applied; the exit
status is then non-zero. Lines "arr-setup: ..." on stdout are informational (a profile not
there yet, the indexer sync asked of Prowlarr) and are not changes: "unchanged" still follows.

Secrets are read from files and never printed: every secret read in the run is replaced by ***
in error messages (Prowlarr's validation errors can echo a submitted value). Prowlarr masks
them on GET, so they cannot be compared with the server; their sha256 is kept in the state file
and compared there. When anything about an indexer (download client, application) changes, all its secrets are sent again
(Prowlarr needs the full payload). The login is written on every run and not reported as a change.
"""
import functools
import hashlib
import json
import os
import sys
import time
import urllib.error
import urllib.request


class Fail(Exception):
    pass


SECRETS = []  # every secret value read in this run, for redact()


def read_secret(path):
    with open(path) as f:
        v = f.read()
    v = v[:-1] if v.endswith("\n") else v
    if v:
        SECRETS.append(v)
    return v


def redact(text):
    # Longest first, so a secret containing another is replaced whole; also as escaped in JSON.
    for v in sorted(set(SECRETS), key=len, reverse=True):
        for form in (v, json.dumps(v)[1:-1]):
            text = text.replace(form, "***")
    return text


def sha256(value):
    return hashlib.sha256(value.encode()).hexdigest()


class State:
    def __init__(self, path):
        self.path = path
        try:
            with open(path) as f:
                self.data = json.load(f)
        except FileNotFoundError:
            self.data = {}
        except ValueError:
            # Corrupt (e.g. a crash mid-write elsewhere): start empty, so secrets are sent once more.
            print("arr-setup: state file %s unreadable, starting empty" % path, file=sys.stderr)
            self.data = {}
        if not isinstance(self.data, dict):
            self.data = {}

    def save(self):
        os.makedirs(os.path.dirname(self.path) or ".", exist_ok=True)
        tmp = self.path + ".new"
        fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
        with os.fdopen(fd, "w") as f:
            json.dump(self.data, f, indent=1, sort_keys=True)
        os.replace(tmp, self.path)


class Api:
    def __init__(self, url, key, base="/api/v1"):
        self.url = url.rstrip("/")
        self.key = key
        self.base = base  # Radarr and Sonarr: /api/v3, from the declaration; Prowlarr: /api/v1

    def call(self, method, path, body=None):
        data = json.dumps(body).encode() if body is not None else None
        req = urllib.request.Request(self.url + self.base + path, data=data, method=method, headers={
            "X-Api-Key": self.key, "Content-Type": "application/json", "Accept": "application/json"})
        try:
            with urllib.request.urlopen(req, timeout=30) as r:
                raw = r.read()
        except urllib.error.HTTPError as e:
            # The response's validation messages are useful; request bodies, which may hold
            # secrets, are not echoed, and neither is a message's attemptedValue (the value sent).
            raw = e.read().decode(errors="replace")
            try:
                msg = "; ".join("%s: %s" % (v.get("propertyName", ""), v.get("errorMessage", ""))
                                for v in json.loads(raw))
            except (ValueError, TypeError, AttributeError):
                msg = raw
            raise Fail("%s %s -> HTTP %d: %s" % (method, (self.base + path).split("?")[0], e.code, redact(msg)[:300]))
        return json.loads(raw) if raw else None

    def wait(self, seconds, name):
        deadline = time.monotonic() + seconds
        while True:
            try:
                self.call("GET", "/system/status")
                return
            except (Fail, OSError, ValueError):
                if time.monotonic() >= deadline:
                    raise Fail("%s did not answer within %ds" % (name, seconds))
                time.sleep(1)


def field_map(item):
    return {f["name"]: f for f in item.get("fields", [])}


def set_fields(item, values, what):
    """Set field values by name; return True if any differs. Unknown names are an error."""
    fields = field_map(item)
    changed = False
    for name, value in values.items():
        if name not in fields:
            raise Fail("%s has no field '%s'" % (what, name))
        if fields[name].get("value") != value:
            fields[name]["value"] = value
            changed = True
    return changed


# create_untested: Prowlarr runs its connection test on every create of an enabled item (an
# indexer with enable true, a proxy with any tag: a proxy is "enabled" by its tags), and
# forceSave only skips warnings there, not failures. So an unreachable site (or a FlareSolverr
# still starting) would make the create fail. Items are therefore created disabled and then
# enabled by an update with forceSave, which skips the test. The update starts from the create's
# answer, so Prowlarr's own values (the date added) are kept. If the update fails, the next run
# finds the item and corrects it like any other drift.


ERRORS = (Fail, OSError, KeyError, ValueError)


def write_login(api, login):
    """Always written, not reported (the password is masked on GET, so drift is invisible)."""
    if not login:
        return
    host = api.call("GET", "/config/host")
    password = read_secret(login["passwordFile"])
    host.update(authenticationMethod="forms", authenticationRequired="enabled",
                username=login["username"], password=password, passwordConfirmation=password)
    api.call("PUT", "/config/host/%s" % host["id"], host)


def setup_prowlarr(decl, state, report, failed):
    api = Api(decl["url"], read_secret(decl["apiKeyFile"]))
    api.wait(int(os.environ.get("ARR_SETUP_WAIT", "120")), "Prowlarr")

    write_login(api, decl.get("login"))

    tags = {t["label"]: t["id"] for t in api.call("GET", "/tag")}
    for label in decl.get("tags", []):
        if label not in tags:
            tags[label] = api.call("POST", "/tag", {"label": label})["id"]
            report("tag %s" % label)

    def tag_ids(labels):
        for label in labels:
            if label not in tags:
                raise Fail("tag '%s' is used but not declared in tags" % label)
        return sorted(tags[label] for label in labels)

    for p in decl.get("proxies", []):
        what = "proxy " + p["name"]
        try:
            setup_proxy(api, p, what, tag_ids, report)
        except ERRORS as e:
            failed(what, e)

    # What each kind of provider is enabled by (the key) and its value while it is created.
    kinds = [("indexer", "indexers", "enable", False), ("application", "applications", "syncLevel", "disabled")]
    for kind, key, enable_field, off in kinds:
        declared = decl.get(key, [])
        if not declared:
            continue
        path = "/" + ("applications" if kind == "application" else kind)
        current = {i["name"]: i for i in api.call("GET", path)}
        schemas = []  # fetched once, when the first one is created
        for d in declared:
            what = "%s %s" % (kind, d["name"])
            try:
                if kind == "indexer":
                    top = {"enable": d["enable"], "priority": d["priority"], "appProfileId": d["appProfileId"],
                           "redirect": d["redirect"], "tags": tag_ids(d.get("tags", []))}
                else:
                    top = {"syncLevel": d["syncLevel"], "tags": tag_ids(d.get("tags", []))}
                ensure_provider(api, path, d, what, current, schemas, state, report,
                                "prowlarr/" + kind, top, enable_field, off)
            except ERRORS as e:
                failed(what, e)


def setup_proxy(api, p, what, tag_ids, report):
    wanted_tags = tag_ids(p.get("tags", []))
    existing = {i["name"]: i for i in api.call("GET", "/indexerproxy")}.get(p["name"])
    if existing is None:
        schema = [s for s in api.call("GET", "/indexerproxy/schema")
                  if s["implementation"] == p["implementation"]]
        if not schema:
            raise Fail("no indexer proxy schema for %s" % p["implementation"])
        # Created untagged, then tagged by an update: see create_untested.
        item = dict(schema[0], name=p["name"], tags=[])
        set_fields(item, p.get("fields", {}), what)
        item = api.call("POST", "/indexerproxy?forceSave=true", item)
        if wanted_tags:
            set_fields(item, p.get("fields", {}), what)
            item["tags"] = wanted_tags
            api.call("PUT", "/indexerproxy/%s?forceSave=true" % item["id"], item)
        report("%s (created)" % what)
        return
    changed = set_fields(existing, p.get("fields", {}), what)
    if sorted(existing.get("tags", [])) != wanted_tags:
        existing["tags"] = wanted_tags
        changed = True
    if changed:
        api.call("PUT", "/indexerproxy/%s?forceSave=true" % existing["id"], existing)
        report("%s (updated)" % what)


def ensure_provider(api, path, d, what, current, schemas, state, report, key_prefix, top, enable_field, off):
    """Make one provider (an indexer, application or download client) match its declaration d.

    top: the declared top-level values, enable_field among them (indexers: enable, applications:
    syncLevel, download clients: enable); off is that field's value while created (see
    create_untested). Secret fields come from files and are compared by hash in the state."""
    name = d["name"]
    secrets = {f: read_secret(path) for f, path in d.get("secretFields", {}).items()}
    hashes = {f: sha256(v) for f, v in secrets.items()}
    keys = {f: "%s/%s/%s" % (key_prefix, name, f) for f in secrets}
    item = current.get(name)
    if item is None:
        if not schemas:
            schemas.extend(api.call("GET", path + "/schema"))
        match = [s for s in schemas if s["implementation"] == d["implementation"]
                 and (not d.get("definitionFile") or s.get("definitionName") == d["definitionFile"])]
        if not match:
            raise Fail("no schema for %s %s" % (d["implementation"], d.get("definitionFile") or ""))
        # Created off, then switched on by an update: see create_untested.
        item = dict(match[0], name=name, **dict(top, **{enable_field: off}))
        set_fields(item, d.get("fields", {}), what)
        set_fields(item, secrets, what)
        item = api.call("POST", path + "?forceSave=true", item)
        if top[enable_field] != off:
            item.update(top)
            set_fields(item, d.get("fields", {}), what)
            set_fields(item, secrets, what)  # the create's answer has them masked
            api.call("PUT", path + "/%s?forceSave=true" % item["id"], item)
        report("%s (created)" % what)
    else:
        changed = set_fields(item, d.get("fields", {}), what)
        for k, v in top.items():
            v_now = sorted(item.get(k, [])) if k == "tags" else item.get(k)
            if v_now != v:
                item[k] = v
                changed = True
        if any(state.data.get(keys[f]) != hashes[f] for f in secrets):
            changed = True
        if not changed:
            return
        set_fields(item, secrets, what)
        api.call("PUT", path + "/%s?forceSave=true" % item["id"], item)
        report("%s (updated)" % what)
    # Only after a successful write: a failed one is retried (secrets resent) next run.
    for f in secrets:
        state.data[keys[f]] = hashes[f]
    state.save()


def setup_servarr(app, decl, state, report, failed):
    """Radarr or Sonarr: login, download clients, root folders, media management, naming, the
    language of named quality profiles (qualityProfileLanguages, Radarr), and last, when declared
    (indexerSync: Prowlarr's url and apiKeyFile), Prowlarr's ApplicationIndexerSync command.
    Changes and failures are named "<app> <what>"; state keys are <app>/downloadclient/<name>/<field>."""
    outer_report, outer_failed = report, failed
    failures = []
    report = lambda what: outer_report("%s %s" % (app, what))

    def failed(what, e):
        failures.append(what)
        outer_failed("%s %s" % (app, what), e)

    api = Api(decl["url"], read_secret(decl["apiKeyFile"]), decl["apiBase"])
    api.wait(int(os.environ.get("ARR_SETUP_WAIT", "120")), app.capitalize())
    write_login(api, decl.get("login"))

    # Each part only when declared: a declaration may hold only some (radarr-profiles.service).
    declared = decl.get("downloadClients", [])
    current = {c["name"]: c for c in api.call("GET", "/downloadclient")} if declared else {}
    schemas = []
    for d in declared:
        what = "downloadclient " + d["name"]
        top = {"enable": d["enable"], "priority": d["priority"],
               "removeCompletedDownloads": d["removeCompletedDownloads"],
               "removeFailedDownloads": d["removeFailedDownloads"]}
        try:
            ensure_provider(api, "/downloadclient", d, what, current, schemas, state, report,
                            app + "/downloadclient", top, "enable", False)
        except ERRORS as e:
            failed(what, e)

    try:
        folders = decl.get("rootFolders", [])
        have = {r["path"] for r in api.call("GET", "/rootfolder")} if folders else set()
        for folder in folders:
            if folder not in have:
                api.call("POST", "/rootfolder", {"path": folder})
                report("rootfolder %s (created)" % folder)
    except ERRORS as e:
        failed("rootfolders", e)

    # The two config singletons: a PUT only when a declared key differs.
    for kind in ("mediamanagement", "naming"):
        wanted = decl.get({"mediamanagement": "mediaManagement", "naming": "naming"}[kind], {})
        if not wanted:
            continue
        what = "config " + kind
        try:
            cfg = api.call("GET", "/config/" + kind)
            unknown = [k for k in wanted if k not in cfg]
            if unknown:
                raise Fail("%s has no setting '%s'" % (what, unknown[0]))
            if any(cfg[k] != v for k, v in wanted.items()):
                cfg.update(wanted)
                api.call("PUT", "/config/%s/%s" % (kind, cfg["id"]), cfg)
                report("%s (updated)" % what)
        except ERRORS as e:
            failed(what, e)

    # Radarr's profile language. Recyclarr creates the profiles (with language Original) and never
    # changes it after. Applied by radarr-setup (which runs after Recyclarr) and by radarr-profiles
    # after each successful sync; a profile not there yet (the sync failed) is only said.
    wanted = decl.get("qualityProfileLanguages", {})
    if wanted:
        try:
            profiles = {q["name"]: q for q in api.call("GET", "/qualityprofile")}
            languages = None
            for name, language in wanted.items():
                q = profiles.get(name)
                if q is None:
                    print("arr-setup: %s profile '%s' not there yet" % (app, name), flush=True)
                    continue
                if (q.get("language") or {}).get("name") == language:
                    continue
                if languages is None:
                    languages = {l["name"]: l for l in api.call("GET", "/language")}
                if language not in languages:
                    raise Fail("no language '%s'" % language)
                q["language"] = {"id": languages[language]["id"], "name": language}
                api.call("PUT", "/qualityprofile/%s" % q["id"], q)
                report("profile %s language" % name)
        except ERRORS as e:
            failed("profile languages", e)

    # Last, and only after a run with no failure: ask Prowlarr to push its indexers to the apps
    # now. On the first deploy Prowlarr adds the application while the app is still migrating,
    # its sync on add fails and it backs off for hours; this sync is what brings the indexers.
    # Not a change (it is asked on every run): an informational line, and "unchanged" still
    # follows when nothing else changed. Prowlarr down or refusing: a failure like any other.
    sync = decl.get("indexerSync")
    if sync and not failures:
        try:
            prowlarr = Api(sync["url"], read_secret(sync["apiKeyFile"]))
            prowlarr.wait(int(os.environ.get("ARR_SETUP_WAIT", "120")), "Prowlarr")
            prowlarr.call("POST", "/command", {"name": "ApplicationIndexerSync"})
            print("arr-setup: %s: asked Prowlarr to sync its indexers" % app, flush=True)
        except ERRORS as e:
            failed("indexer sync", e)


APPS = {"prowlarr": setup_prowlarr, "radarr": functools.partial(setup_servarr, "radarr"),
        "sonarr": functools.partial(setup_servarr, "sonarr")}


def main(argv):
    if len(argv) != 2:
        print("usage: arr-setup.py <declaration.json>", file=sys.stderr)
        return 2
    changes = []
    failures = []

    def report(what):
        changes.append(what)
        print("changed: " + what, flush=True)

    def say(e):
        return redact(str(e) if isinstance(e, Fail) else "%s: %s" % (type(e).__name__, e))

    def failed(what, e):
        failures.append(what)
        print("arr-setup: %s: %s" % (what, say(e)), file=sys.stderr, flush=True)

    try:
        with open(argv[1]) as f:
            decl = json.load(f)
        state = State(os.environ.get("ARR_SETUP_STATE", "/var/lib/arr-setup/state.json"))
        for app, app_decl in decl.items():
            if app not in APPS:
                raise Fail("unknown app '%s'" % app)
            APPS[app](app_decl, state, report, failed)
    except ERRORS as e:
        print("arr-setup: %s" % say(e), file=sys.stderr)
        return 1
    if failures:
        print("arr-setup: failed: %s" % ", ".join(failures), file=sys.stderr)
        return 1
    if not changes:
        print("unchanged")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
