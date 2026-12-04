"""matrix-import: builds the Matrix room from the chat exports (inside the build VM).

    matrix-import measure                         counts, pre-flight, media size, space
    matrix-import import [--limit N] [--stop-after N]   pre-flight, then post (rerun resumes)
    matrix-import check [--limit N]               counts and duplicates; exits 1 on a mismatch

Reads /work/config.json (or --config). Output and errors carry counts, months, source IDs and
Matrix IDs only: never message text, captions, file names, phone numbers or JIDs.
"""
import argparse
import itertools
import json
import shutil
import sys
from pathlib import Path

from client import MAX_UPLOAD, Client, ServerError, UploadTooLarge
from importer import ImportFailed, check, check_ok, finish, preflight, run, start
from model import merge
from state import State
from telegram import UnknownSender, read_telegram, telegram_stats
from whatsapp import read_whatsapp, whatsapp_stats

DEFAULT_CONFIG = "/work/config.json"
# config.json's keys each command needs (dotted: nested).
_SOURCE_KEYS = ("state", "telegram.export", "telegram.people",
                "whatsapp.db", "whatsapp.media_root", "whatsapp.chats")
_SERVER_KEYS = ("homeserver", "as_token_file")
# The space estimate's database: about 1 KB per event part (without media), twice (the database
# and its dump).
DB_BYTES_PER_PART = 1024


class Fatal(Exception):
    """A one-line, content-free message for the operator."""


def _load(path: str) -> dict:
    with open(path, encoding="utf-8") as f:
        return json.load(f)


def _require(cfg, keys) -> None:
    """Names a missing key (never a value)."""
    if not isinstance(cfg, dict):
        raise Fatal("config: not a JSON object")
    for key in keys:
        node = cfg
        for k in key.split("."):
            if not isinstance(node, dict) or k not in node:
                raise Fatal(f"config: missing key {key}")
            node = node[k]


def _wa_args(cfg: dict):
    wa = cfg["whatsapp"]
    return Path(wa["db"]), Path(wa["media_root"]), list(wa["chats"])


def _sources(cfg: dict, limit: int | None) -> dict[str, list]:
    tg = cfg["telegram"]
    out = {"whatsapp": read_whatsapp(*_wa_args(cfg)),
           "telegram": read_telegram(Path(tg["export"]), dict(tg["people"]))}
    return {k: list(itertools.islice(v, limit)) for k, v in out.items()}


def _client(cfg: dict) -> Client:
    token = Path(cfg["as_token_file"]).read_text().strip()
    return Client(cfg["homeserver"], token)


def _last_room(state: State) -> str | None:
    row = state.db.execute("SELECT room_id FROM rooms ORDER BY rowid DESC LIMIT 1").fetchone()
    return row[0] if row else None


def _tree_bytes(d: Path) -> int:
    return sum(p.stat().st_size for p in d.rglob("*") if p.is_file()) if d.is_dir() else 0


def cmd_measure(cfg: dict, args) -> int:
    _require(cfg, _SOURCE_KEYS)
    tg = telegram_stats(Path(cfg["telegram"]["export"]))
    wa = whatsapp_stats(*_wa_args(cfg))
    sources = _sources(cfg, None)
    pf = preflight(list(merge(sources["whatsapp"], sources["telegram"])), MAX_UPLOAD)
    work = Path(cfg["state"]).parent
    media = tg["media_bytes"] + wa["media_bytes"]
    seed = _tree_bytes(work / "media_store_seed")
    out = {"telegram": {"messages": sum(tg["kinds"].values()), **tg},
           "whatsapp": {"messages": sum(wa["kinds"].values()), **wa},
           "preflight": {k: len(v) if isinstance(v, list) else v for k, v in pf.items()},
           "media_bytes": media,
           "space_needed_estimate": {
               "bytes": 2 * media + seed + 2 * DB_BYTES_PER_PART * pf["event_parts"],
               "seed_media_bytes": seed,
               "how": "an estimate: 2 x media (the VM's store and the dump's copy) + the seed "
                      "media + 2 x the database (about 1 KB per event part, and its dump)"},
           "free_bytes": shutil.disk_usage(work).free}
    print(json.dumps(out, indent=2, sort_keys=True))
    return 0


def _preflight_or_stop(msgs: list) -> None:
    """The build's hard stops, found before anything is posted: counts and source IDs only."""
    pf = preflight(msgs, MAX_UPLOAD)
    print(f"pre-flight: {pf['event_parts']} event parts, "
          f"{pf['duplicate_reactions_removed']} repeated reactions dropped", flush=True)
    over, big, dup = pf["parts_over_limit"], pf["files_over_limit"], pf["duplicate_source_ids"]
    for label, ids in (("part over the size limit", over), ("file over the upload limit", big),
                       ("duplicate source ID", dup)):
        for i in ids:
            print(f"{label}: {i}", flush=True)
    if over or big or dup:
        raise Fatal(f"pre-flight failed: {len(over)} parts over the size limit, "
                    f"{len(big)} files over the upload limit, {len(dup)} duplicate source IDs")


def cmd_import(cfg: dict, args) -> int:
    _require(cfg, _SOURCE_KEYS + _SERVER_KEYS)
    limit = args.limit if args.limit is not None else cfg.get("limit")
    sources = _sources(cfg, limit)
    msgs = list(merge(sources["whatsapp"], sources["telegram"]))
    print(f"read {len(msgs)} messages "
          f"(whatsapp {len(sources['whatsapp'])}, telegram {len(sources['telegram'])})", flush=True)
    _preflight_or_stop(msgs)
    state = State(Path(cfg["state"]))
    if state.room() is None and _last_room(state) is not None:
        raise Fatal(f"room {_last_room(state)} is already finished; start from a fresh work folder")
    client = _client(cfg)
    room = start(client, state)
    print(f"room {room}", flush=True)
    last = run(client, state, room, msgs, total=len(msgs), stop_after=args.stop_after,
               progress=lambda s: print(s, flush=True))
    if last is None and msgs:
        print("stopped; run import again to continue")
        return 0
    finish(client, state, room, last)
    print(f"finished room {room}")
    return 0


def cmd_check(cfg: dict, args) -> int:
    _require(cfg, _SOURCE_KEYS + _SERVER_KEYS)
    limit = args.limit if args.limit is not None else cfg.get("limit")
    sources = _sources(cfg, limit)
    state = State(Path(cfg["state"]))
    room = _last_room(state)
    if room is None:
        raise Fatal("no room in the state yet")
    print(f"read {sum(map(len, sources.values()))} messages", file=sys.stderr, flush=True)
    res = check(_client(cfg), state, room, {k: len(v) for k, v in sources.items()},
                progress=lambda s: print(s, file=sys.stderr, flush=True))
    print(json.dumps({"room": room, **res}, indent=2, sort_keys=True))
    ok = check_ok(res)
    if not ok:
        print("check: MISMATCH", file=sys.stderr)
    return 0 if ok else 1


def main(argv=None) -> int:
    p = argparse.ArgumentParser(prog="matrix-import")
    p.add_argument("--config", default=DEFAULT_CONFIG)
    sub = p.add_subparsers(dest="cmd", required=True)
    m = sub.add_parser("measure")
    m.add_argument("--config", default=argparse.SUPPRESS)
    i = sub.add_parser("import")
    i.add_argument("--config", default=argparse.SUPPRESS)
    i.add_argument("--limit", type=int)
    i.add_argument("--stop-after", type=int)
    c = sub.add_parser("check")
    c.add_argument("--config", default=argparse.SUPPRESS)
    c.add_argument("--limit", type=int)
    args = p.parse_args(argv)
    try:
        cfg = _load(args.config)
        return {"measure": cmd_measure, "import": cmd_import, "check": cmd_check}[args.cmd](cfg, args)
    except (Fatal, ServerError, ImportFailed) as e:
        msg = str(e)
    except UploadTooLarge as e:
        msg = f"file over the upload limit in {e}"
    except UnknownSender as e:
        msg = f"unknown Telegram sender in {e}; add it to telegram.people"
    except ValueError as e:
        # The readers' own errors carry IDs only; any other ValueError may quote data.
        s = str(e)
        msg = s if s.startswith(("whatsapp ", "telegram ")) else f"bad input ({type(e).__name__})"
    except Exception as e:  # noqa: BLE001 - never print a traceback that could quote data
        msg = f"failed ({type(e).__name__})"
    print(f"matrix-import: {msg}", file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main())
