"""Resumable import state: rooms, sent events and uploaded media (SQLite)."""
import sqlite3
from pathlib import Path


class State:
    def __init__(self, path: Path):
        self.db = sqlite3.connect(str(path))
        self.db.execute("PRAGMA journal_mode=WAL")
        self.db.execute("PRAGMA synchronous=FULL")
        self.db.executescript("""
            CREATE TABLE IF NOT EXISTS rooms (
                room_id TEXT PRIMARY KEY,
                finished INTEGER NOT NULL DEFAULT 0);
            CREATE TABLE IF NOT EXISTS events (
                room_id TEXT NOT NULL,
                source_id TEXT NOT NULL,
                part TEXT NOT NULL,
                event_id TEXT NOT NULL,
                PRIMARY KEY (room_id, source_id, part));
            CREATE TABLE IF NOT EXISTS uploads (
                sha256 TEXT PRIMARY KEY,
                mxc TEXT NOT NULL,
                size INTEGER NOT NULL);
        """)
        self.db.commit()

    def add_room(self, room_id: str) -> None:
        self.db.execute("INSERT OR IGNORE INTO rooms (room_id) VALUES (?)", (room_id,))
        self.db.commit()

    def room(self) -> str | None:
        """The room being built (added, not finished), if any."""
        row = self.db.execute(
            "SELECT room_id FROM rooms WHERE finished = 0 ORDER BY rowid LIMIT 1").fetchone()
        return row[0] if row else None

    def mark_finished(self, room_id: str) -> None:
        self.db.execute("UPDATE rooms SET finished = 1 WHERE room_id = ?", (room_id,))
        self.db.commit()

    def finished(self, room_id: str) -> bool:
        row = self.db.execute(
            "SELECT finished FROM rooms WHERE room_id = ?", (room_id,)).fetchone()
        return bool(row and row[0])

    def event(self, room_id: str, source_id: str, part: str) -> str | None:
        row = self.db.execute(
            "SELECT event_id FROM events WHERE room_id = ? AND source_id = ? AND part = ?",
            (room_id, source_id, part)).fetchone()
        return row[0] if row else None

    def record(self, room_id: str, source_id: str, part: str, event_id: str) -> None:
        self.db.execute(
            "INSERT OR REPLACE INTO events (room_id, source_id, part, event_id) "
            "VALUES (?, ?, ?, ?)", (room_id, source_id, part, event_id))
        self.db.commit()

    def count(self, room_id: str, source: str, part: str = "msg") -> int:
        return self.db.execute(
            "SELECT COUNT(*) FROM events WHERE room_id = ? AND part = ? "
            "AND substr(source_id, 1, ?) = ?",
            (room_id, part, len(source) + 1, source + ":")).fetchone()[0]

    def upload(self, sha256: str) -> str | None:
        row = self.db.execute("SELECT mxc FROM uploads WHERE sha256 = ?", (sha256,)).fetchone()
        return row[0] if row else None

    def record_upload(self, sha256: str, mxc: str, size: int) -> None:
        self.db.execute(
            "INSERT OR REPLACE INTO uploads (sha256, mxc, size) VALUES (?, ?, ?)",
            (sha256, mxc, size))
        self.db.commit()
