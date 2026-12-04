#!/usr/bin/env python3
"""Make an *arr app (Prowlarr now, Radarr etc. later) match a declaration, through its v1 REST API.

Why: the apps keep their settings in a database that Nix cannot template. This runs as a
oneshot after every app start, so what the Nix config declares (login, tags, proxies,
indexers) is re-applied each time and drift in declared things is corrected. Things not
declared are left alone: nothing is ever deleted.

Usage: arr-setup.py <declaration.json>   (top level keyed by app: {"prowlarr": {...}})
Env:   ARR_SETUP_STATE  state file (default /var/lib/arr-setup/state.json), mode 600
       ARR_SETUP_WAIT   seconds to wait for the API to answer (default 120)
Output: "changed: <what>" per change, "unchanged" when nothing changed. Exit non-zero on failure.

Secrets are read from files and never printed. Prowlarr masks them on GET, so they cannot be
compared with the server; their sha256 is kept in the state file and compared there. When
anything about an indexer changes, all its secrets are sent again (Prowlarr needs the full
payload). The login is written on every run and not reported as a change.
"""
import hashlib
import json
import os
import sys
import time
import urllib.error
import urllib.request


class Fail(Exception):
    pass


def read_secret(path):
    with open(path) as f:
        v = f.read()
    return v[:-1] if v.endswith("\n") else v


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

    def save(self):
        os.makedirs(os.path.dirname(self.path) or ".", exist_ok=True)
        tmp = self.path + ".new"
        fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
        with os.fdopen(fd, "w") as f:
            json.dump(self.data, f, indent=1, sort_keys=True)
        os.replace(tmp, self.path)


class Api:
    def __init__(self, url, key):
        self.url = url.rstrip("/")
        self.key = key

    def call(self, method, path, body=None):
        data = json.dumps(body).encode() if body is not None else None
        req = urllib.request.Request(self.url + path, data=data, method=method, headers={
            "X-Api-Key": self.key, "Content-Type": "application/json", "Accept": "application/json"})
        try:
            with urllib.request.urlopen(req, timeout=30) as r:
                raw = r.read()
        except urllib.error.HTTPError as e:
            # The response body (validation messages) is useful; request bodies, which may hold secrets, are not echoed.
            raise Fail("%s %s -> HTTP %d: %s" % (method, path.split("?")[0], e.code,
                                                  e.read()[:300].decode(errors="replace")))
        return json.loads(raw) if raw else None

    def wait(self, seconds, name):
        deadline = time.monotonic() + seconds
        while True:
            try:
                self.call("GET", "/api/v1/system/status")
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


def setup_prowlarr(decl, state, report):
    api = Api(decl["url"], read_secret(decl["apiKeyFile"]))
    api.wait(int(os.environ.get("ARR_SETUP_WAIT", "120")), "Prowlarr")

    # Login: always written, not reported (the password is masked on GET, so drift is invisible).
    login = decl.get("login")
    if login:
        host = api.call("GET", "/api/v1/config/host")
        password = read_secret(login["passwordFile"])
        host.update(authenticationMethod="forms", authenticationRequired="enabled",
                    username=login["username"], password=password, passwordConfirmation=password)
        api.call("PUT", "/api/v1/config/host/%s" % host["id"], host)

    tags = {t["label"]: t["id"] for t in api.call("GET", "/api/v1/tag")}
    for label in decl.get("tags", []):
        if label not in tags:
            tags[label] = api.call("POST", "/api/v1/tag", {"label": label})["id"]
            report("tag %s" % label)

    def tag_ids(labels):
        for label in labels:
            if label not in tags:
                raise Fail("tag '%s' is used but not declared in tags" % label)
        return sorted(tags[label] for label in labels)

    for p in decl.get("proxies", []):
        what = "proxy " + p["name"]
        wanted_tags = tag_ids(p.get("tags", []))
        existing = {i["name"]: i for i in api.call("GET", "/api/v1/indexerproxy")}.get(p["name"])
        if existing is None:
            schema = [s for s in api.call("GET", "/api/v1/indexerproxy/schema")
                      if s["implementation"] == p["implementation"]]
            if not schema:
                raise Fail("no indexer proxy schema for %s" % p["implementation"])
            # Created untagged, then tagged by an update: see create_untested.
            item = dict(schema[0], name=p["name"], tags=[])
            set_fields(item, p.get("fields", {}), what)
            item = api.call("POST", "/api/v1/indexerproxy?forceSave=true", item)
            if wanted_tags:
                set_fields(item, p.get("fields", {}), what)
                item["tags"] = wanted_tags
                api.call("PUT", "/api/v1/indexerproxy/%s?forceSave=true" % item["id"], item)
            report("%s (created)" % what)
        else:
            changed = set_fields(existing, p.get("fields", {}), what)
            if sorted(existing.get("tags", [])) != wanted_tags:
                existing["tags"] = wanted_tags
                changed = True
            if changed:
                api.call("PUT", "/api/v1/indexerproxy/%s?forceSave=true" % existing["id"], existing)
                report("%s (updated)" % what)

    indexers = decl.get("indexers", [])
    if not indexers:
        return
    current = {i["name"]: i for i in api.call("GET", "/api/v1/indexer")}
    schemas = None
    for d in indexers:
        name = d["name"]
        what = "indexer " + name
        secrets = {f: read_secret(path) for f, path in d.get("secretFields", {}).items()}
        hashes = {f: sha256(v) for f, v in secrets.items()}
        keys = {f: "prowlarr/indexer/%s/%s" % (name, f) for f in secrets}
        top = {"enable": d["enable"], "priority": d["priority"], "appProfileId": d["appProfileId"],
               "redirect": d["redirect"], "tags": tag_ids(d.get("tags", []))}
        item = current.get(name)
        if item is None:
            if schemas is None:
                schemas = api.call("GET", "/api/v1/indexer/schema")
            match = [s for s in schemas if s["implementation"] == d["implementation"]
                     and (not d.get("definitionFile") or s.get("definitionName") == d["definitionFile"])]
            if not match:
                raise Fail("no indexer schema for %s %s" % (d["implementation"], d.get("definitionFile") or ""))
            # Created disabled, then enabled by an update: see create_untested.
            item = dict(match[0], name=name, **dict(top, enable=False))
            set_fields(item, d.get("fields", {}), what)
            set_fields(item, secrets, what)
            item = api.call("POST", "/api/v1/indexer?forceSave=true", item)
            if d["enable"]:
                item.update(top)
                set_fields(item, d.get("fields", {}), what)
                set_fields(item, secrets, what)  # the create's answer has them masked
                api.call("PUT", "/api/v1/indexer/%s?forceSave=true" % item["id"], item)
            report("%s (created)" % what)
        else:
            changed = set_fields(item, d.get("fields", {}), what)
            for k, v in top.items():
                if k == "tags":
                    v_now = sorted(item.get("tags", []))
                else:
                    v_now = item.get(k)
                if v_now != v:
                    item[k] = v
                    changed = True
            if any(state.data.get(keys[f]) != hashes[f] for f in secrets):
                changed = True
            if not changed:
                continue
            set_fields(item, secrets, what)
            api.call("PUT", "/api/v1/indexer/%s?forceSave=true" % item["id"], item)
            report("%s (updated)" % what)
        for f in secrets:
            state.data[keys[f]] = hashes[f]
        state.save()


APPS = {"prowlarr": setup_prowlarr}


def main(argv):
    if len(argv) != 2:
        print("usage: arr-setup.py <declaration.json>", file=sys.stderr)
        return 2
    with open(argv[1]) as f:
        decl = json.load(f)
    state = State(os.environ.get("ARR_SETUP_STATE", "/var/lib/arr-setup/state.json"))
    changes = []

    def report(what):
        changes.append(what)
        print("changed: " + what, flush=True)

    try:
        for app, app_decl in decl.items():
            if app not in APPS:
                raise Fail("unknown app '%s'" % app)
            APPS[app](app_decl, state, report)
    except (Fail, OSError, KeyError, ValueError) as e:
        print("arr-setup: %s" % e if isinstance(e, Fail) else "arr-setup: %s: %s" % (type(e).__name__, e),
              file=sys.stderr)
        return 1
    if not changes:
        print("unchanged")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
