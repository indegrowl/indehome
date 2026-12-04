import tempfile
import unittest
from pathlib import Path

import _path  # noqa: F401
from state import State


class StateTests(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.TemporaryDirectory()
        self.addCleanup(self.dir.cleanup)
        self.path = Path(self.dir.name) / "state.db"

    def test_state_survives_reopen(self):
        s = State(self.path)
        s.add_room("!r:x")
        s.record("!r:x", "telegram:1", "msg", "$a")
        s.record("!r:x", "telegram:2", "msg", "$b")
        s.record("!r:x", "telegram:2", "reaction", "$c")
        s.record("!r:x", "whatsapp:1", "msg", "$d")
        s2 = State(self.path)
        self.assertEqual(s2.event("!r:x", "telegram:1", "msg"), "$a")
        self.assertIsNone(s2.event("!r:x", "telegram:9", "msg"))
        self.assertEqual(s2.count("!r:x", "telegram"), 2)
        self.assertEqual(s2.count("!r:x", "whatsapp"), 1)
        self.assertEqual(s2.room(), "!r:x")

    def test_room_finished(self):
        s = State(self.path)
        s.add_room("!r:x")
        self.assertFalse(s.finished("!r:x"))
        s.mark_finished("!r:x")
        self.assertTrue(State(self.path).finished("!r:x"))
        self.assertIsNone(State(self.path).room())

    def test_upload_dedup(self):
        s = State(self.path)
        s.record_upload("abc", "mxc://s/x", 3)
        self.assertEqual(State(self.path).upload("abc"), "mxc://s/x")
        self.assertIsNone(s.upload("zzz"))


if __name__ == "__main__":
    unittest.main()
