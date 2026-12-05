import json
import os
import tempfile
import unittest
from pathlib import Path

import _path  # noqa: F401


class MainTests(unittest.TestCase):
    def test_build_from_config(self):
        import runpy
        mod = runpy.run_path(str(Path(_path.__file__).resolve().parents[2] / "pkgs/wordle-bot/__main__.py"),
                             run_name="wordle_main")
        with tempfile.TemporaryDirectory() as d:
            cfg = {"homeserver": "http://127.0.0.1:8008", "mas": "http://127.0.0.1:8090",
                   "user": "wordle", "device_id": "WORDLEBOT", "display_name": "Wordle",
                   "room": "#wordle:home.test",
                   "players": {"@indegrowl:home.test": "I", "@lunastixx:home.test": "L"},
                   "start_puzzle": 1995}
            Path(d, "config").write_text(json.dumps(cfg))
            Path(d, "password").write_text("pw\n")
            os.environ["CREDENTIALS_DIRECTORY"] = d
            bot = mod["build"](str(Path(d, "config")))
        self.assertEqual(bot.client.password, "pw")
        self.assertEqual(bot.client.device_id, "WORDLEBOT")
        self.assertEqual(bot.client.mas, "http://127.0.0.1:8090")
        self.assertEqual(bot.room_alias, "#wordle:home.test")
        self.assertEqual(bot.tracker.start, 1995)
        self.assertEqual(bot.tracker.players["@lunastixx:home.test"], "L")


if __name__ == "__main__":
    unittest.main()
