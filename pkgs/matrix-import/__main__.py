"""matrix-import: builds the Matrix room from the chat exports (inside the build VM).

    matrix-import measure                         counts, media size, free space
    matrix-import import [--limit N] [--stop-after N]   post (rerun resumes)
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

from client import Client, ServerError, UploadTooLarge
from importer import ImportFailed, check, check_ok, finish, run, start
from model import merge
from state import State
from telegram import UnknownSender, read_telegram, telegram_stats
from whatsapp import read_whatsapp, whatsapp_stats

DEFAULT_CONFIG = "/work/config.json"


class Fatal(Exception):
    """A one-line, content-free message for the operator."""


def _load(path: str) -> dict:
    with open(path, encoding="utf-8") as f:
        return json.load(f)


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


def cmd_measure(cfg: dict, args) -> int:
    tg = telegram_stats(Path(cfg["telegram"]["export"]))
    wa = whatsapp_stats(*_wa_args(cfg))
    work = Path(cfg["state"]).parent
    out = {"telegram": {"messages": sum(tg["kinds"].values()), **tg},
           "whatsapp": {"messages": sum(wa["kinds"].values()), **wa},
           "media_bytes": tg["media_bytes"] + wa["media_bytes"],
           "free_bytes": shutil.disk_usage(work).free}
    print(json.dumps(out, indent=2, sort_keys=True))
    return 0


def cmd_import(cfg: dict, args) -> int:
    limit = args.limit if args.limit is not None else cfg.get("limit")
    sources = _sources(cfg, limit)
    msgs = list(merge(sources["whatsapp"], sources["telegram"]))
    print(f"read {len(msgs)} messages "
          f"(whatsapp {len(sources['whatsapp'])}, telegram {len(sources['telegram'])})", flush=True)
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
