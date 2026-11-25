"""SQLite storage. One file, no server needed.

Times are stored as UNIX timestamps (seconds, UTC). Swap this module for
Supabase/Postgres later without touching the engine.
"""
from __future__ import annotations

import json
import sqlite3
import time
from pathlib import Path

SCHEMA = """
CREATE TABLE IF NOT EXISTS users (
    key        TEXT PRIMARY KEY,          -- "<channel>:<chat_id>"
    channel    TEXT NOT NULL,
    chat_id    TEXT NOT NULL,
    name       TEXT,
    phone      TEXT,
    student    TEXT,                      -- student's name (parent may differ)
    role       TEXT NOT NULL DEFAULT 'parent',   -- parent | tutor | admin
    tutor_id   TEXT,                      -- set when role = tutor
    state      TEXT,
    state_data TEXT NOT NULL DEFAULT '{}',
    created_at INTEGER NOT NULL
);
CREATE TABLE IF NOT EXISTS slots (
    id         INTEGER PRIMARY KEY AUTOINCREMENT,
    tutor_id   TEXT NOT NULL,
    subject    TEXT NOT NULL,
    start_ts   INTEGER NOT NULL,
    duration   INTEGER NOT NULL,
    status     TEXT NOT NULL DEFAULT 'open',      -- open | booked | removed
    created_at INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_slots_start ON slots(start_ts);
CREATE TABLE IF NOT EXISTS bookings (
    id         INTEGER PRIMARY KEY AUTOINCREMENT,
    slot_id    INTEGER NOT NULL REFERENCES slots(id),
    user_key   TEXT NOT NULL REFERENCES users(key),
    student    TEXT NOT NULL,
    level      TEXT NOT NULL,
    mode       TEXT NOT NULL,             -- centre | online
    status     TEXT NOT NULL DEFAULT 'confirmed',  -- confirmed | cancelled
    reminded   TEXT NOT NULL DEFAULT '[]',        -- reminder hours already sent
    created_at INTEGER NOT NULL
);
CREATE TABLE IF NOT EXISTS trials (
    id         INTEGER PRIMARY KEY AUTOINCREMENT,
    user_key   TEXT NOT NULL,
    parent     TEXT NOT NULL,
    student    TEXT NOT NULL,
    level      TEXT NOT NULL,
    subject    TEXT NOT NULL,
    pref_time  TEXT NOT NULL,
    phone      TEXT NOT NULL,
    status     TEXT NOT NULL DEFAULT 'new',  -- new | contacted | enrolled
    created_at INTEGER NOT NULL
);
CREATE TABLE IF NOT EXISTS kv (k TEXT PRIMARY KEY, v TEXT);
"""


class DB:
    def __init__(self, path: str | Path = "data/kopibot.db"):
        if str(path) != ":memory:":
            Path(path).parent.mkdir(parents=True, exist_ok=True)
        self.conn = sqlite3.connect(str(path), check_same_thread=False)
        self.conn.row_factory = sqlite3.Row
        self.conn.executescript(SCHEMA)
        self.conn.commit()

    # ── users ────────────────────────────────────────────────
    def get_user(self, channel: str, chat_id: str, name: str = "", now: int | None = None) -> sqlite3.Row:
        key = f"{channel}:{chat_id}"
        row = self.conn.execute("SELECT * FROM users WHERE key=?", (key,)).fetchone()
        if row is None:
            self.conn.execute(
                "INSERT INTO users(key, channel, chat_id, name, created_at) VALUES(?,?,?,?,?)",
                (key, channel, str(chat_id), name or None, now or int(time.time())))
            self.conn.commit()
            row = self.conn.execute("SELECT * FROM users WHERE key=?", (key,)).fetchone()
        return row

    def user_by_key(self, key: str) -> sqlite3.Row | None:
        return self.conn.execute("SELECT * FROM users WHERE key=?", (key,)).fetchone()

    def update_user(self, key: str, **fields) -> None:
        if not fields:
            return
        cols = ", ".join(f"{k}=?" for k in fields)
        self.conn.execute(f"UPDATE users SET {cols} WHERE key=?", (*fields.values(), key))
        self.conn.commit()

    def set_state(self, key: str, state: str | None, data: dict | None = None) -> None:
        self.update_user(key, state=state, state_data=json.dumps(data or {}))

    def users_with_role(self, role: str) -> list[sqlite3.Row]:
        return self.conn.execute("SELECT * FROM users WHERE role=?", (role,)).fetchall()

    def tutor_users(self, tutor_id: str) -> list[sqlite3.Row]:
        return self.conn.execute("SELECT * FROM users WHERE role='tutor' AND tutor_id=?", (tutor_id,)).fetchall()

    # ── slots ────────────────────────────────────────────────
    def add_slot(self, tutor_id: str, subject: str, start_ts: int, duration: int, now: int) -> int | None:
        """Adds a slot unless it overlaps one of the tutor's existing slots. Returns id or None."""
        end = start_ts + duration * 60
        clash = self.conn.execute(
            "SELECT 1 FROM slots WHERE tutor_id=? AND status!='removed' "
            "AND start_ts < ? AND start_ts + duration*60 > ?", (tutor_id, end, start_ts)).fetchone()
        if clash:
            return None
        cur = self.conn.execute(
            "INSERT INTO slots(tutor_id, subject, start_ts, duration, created_at) VALUES(?,?,?,?,?)",
            (tutor_id, subject, start_ts, duration, now))
        self.conn.commit()
        return cur.lastrowid

    def slot(self, slot_id: int) -> sqlite3.Row | None:
        return self.conn.execute("SELECT * FROM slots WHERE id=?", (slot_id,)).fetchone()

    def open_slots(self, subject: str, tutor_ids: list[str], start: int, end: int) -> list[sqlite3.Row]:
        if not tutor_ids:
            return []
        q = ",".join("?" * len(tutor_ids))
        return self.conn.execute(
            f"SELECT * FROM slots WHERE status='open' AND subject=? AND tutor_id IN ({q}) "
            f"AND start_ts BETWEEN ? AND ? ORDER BY start_ts", (subject, *tutor_ids, start, end)).fetchall()

    def tutor_slots(self, tutor_id: str, start: int, end: int) -> list[sqlite3.Row]:
        return self.conn.execute(
            "SELECT * FROM slots WHERE tutor_id=? AND status!='removed' AND start_ts BETWEEN ? AND ? "
            "ORDER BY start_ts", (tutor_id, start, end)).fetchall()

    def set_slot_status(self, slot_id: int, status: str) -> None:
        self.conn.execute("UPDATE slots SET status=? WHERE id=?", (status, slot_id))
        self.conn.commit()

    def book_slot(self, slot_id: int, user_key: str, student: str, level: str, mode: str, now: int) -> int | None:
        """Atomically books an open slot. Returns booking id, or None if someone got it first."""
        cur = self.conn.execute("UPDATE slots SET status='booked' WHERE id=? AND status='open'", (slot_id,))
        if cur.rowcount == 0:
            self.conn.commit()
            return None
        cur = self.conn.execute(
            "INSERT INTO bookings(slot_id, user_key, student, level, mode, created_at) VALUES(?,?,?,?,?,?)",
            (slot_id, user_key, student, level, mode, now))
        self.conn.commit()
        return cur.lastrowid

    # ── bookings ─────────────────────────────────────────────
    _BOOKING_SELECT = ("SELECT b.*, s.tutor_id, s.subject, s.start_ts, s.duration FROM bookings b "
                       "JOIN slots s ON s.id = b.slot_id ")

    def booking(self, booking_id: int) -> sqlite3.Row | None:
        return self.conn.execute(self._BOOKING_SELECT + "WHERE b.id=?", (booking_id,)).fetchone()

    def booking_for_slot(self, slot_id: int) -> sqlite3.Row | None:
        return self.conn.execute(self._BOOKING_SELECT + "WHERE b.slot_id=? AND b.status='confirmed'",
                                 (slot_id,)).fetchone()

    def user_bookings(self, user_key: str, after: int) -> list[sqlite3.Row]:
        return self.conn.execute(self._BOOKING_SELECT + "WHERE b.user_key=? AND b.status='confirmed' "
                                 "AND s.start_ts >= ? ORDER BY s.start_ts", (user_key, after)).fetchall()

    def bookings_between(self, start: int, end: int, tutor_id: str | None = None) -> list[sqlite3.Row]:
        sql = self._BOOKING_SELECT + "WHERE b.status='confirmed' AND s.start_ts BETWEEN ? AND ? "
        args: list = [start, end]
        if tutor_id:
            sql += "AND s.tutor_id=? "
            args.append(tutor_id)
        return self.conn.execute(sql + "ORDER BY s.start_ts", args).fetchall()

    def cancel_booking(self, booking_id: int, reopen_slot: bool = True) -> None:
        b = self.booking(booking_id)
        if not b:
            return
        self.conn.execute("UPDATE bookings SET status='cancelled' WHERE id=?", (booking_id,))
        self.conn.execute("UPDATE slots SET status=? WHERE id=?", ("open" if reopen_slot else "removed", b["slot_id"]))
        self.conn.commit()

    def mark_reminded(self, booking_id: int, hours: int) -> None:
        b = self.conn.execute("SELECT reminded FROM bookings WHERE id=?", (booking_id,)).fetchone()
        sent = set(json.loads(b["reminded"])) | {hours}
        self.conn.execute("UPDATE bookings SET reminded=? WHERE id=?", (json.dumps(sorted(sent)), booking_id))
        self.conn.commit()

    # ── trials ───────────────────────────────────────────────
    def add_trial(self, user_key: str, parent: str, student: str, level: str, subject: str,
                  pref_time: str, phone: str, now: int) -> int:
        cur = self.conn.execute(
            "INSERT INTO trials(user_key, parent, student, level, subject, pref_time, phone, created_at) "
            "VALUES(?,?,?,?,?,?,?,?)", (user_key, parent, student, level, subject, pref_time, phone, now))
        self.conn.commit()
        return cur.lastrowid

    def trials(self, status: str | None = None) -> list[sqlite3.Row]:
        if status:
            return self.conn.execute("SELECT * FROM trials WHERE status=? ORDER BY created_at DESC", (status,)).fetchall()
        return self.conn.execute("SELECT * FROM trials ORDER BY created_at DESC").fetchall()

    def set_trial_status(self, trial_id: int, status: str) -> None:
        self.conn.execute("UPDATE trials SET status=? WHERE id=?", (status, trial_id))
        self.conn.commit()

    # ── key/value (e.g. last daily summary date) ─────────────
    def kv_get(self, k: str) -> str | None:
        row = self.conn.execute("SELECT v FROM kv WHERE k=?", (k,)).fetchone()
        return row["v"] if row else None

    def kv_set(self, k: str, v: str) -> None:
        self.conn.execute("INSERT INTO kv(k, v) VALUES(?, ?) ON CONFLICT(k) DO UPDATE SET v=excluded.v", (k, v))
        self.conn.commit()
