"""wordle-bot CONFIG_JSON: keeps the pinned Wordle streak board in the configured room.

The password comes from $CREDENTIALS_DIRECTORY/password (systemd LoadCredential).
"""
import json
import logging
import os
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

from bot import Bot  # noqa: E402
from matrix import Client  # noqa: E402
from tracker import Tracker  # noqa: E402


def build(config_path: str) -> Bot:
    cfg = json.loads(Path(config_path).read_text())
    password = Path(os.environ["CREDENTIALS_DIRECTORY"], "password").read_text().strip()
    client = Client(cfg["homeserver"], cfg["mas"], cfg["user"], password, cfg["device_id"])
    tracker = Tracker(cfg["players"], int(cfg["start_puzzle"]))
    return Bot(client, tracker, cfg["room"], cfg["display_name"])


def main() -> None:
    logging.basicConfig(level=logging.INFO, stream=sys.stderr, format="%(levelname)s %(message)s")
    build(sys.argv[1]).run()


if __name__ == "__main__":
    main()
