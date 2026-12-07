"""Durable server state in one SQLite file: invites, tokens, quotas and the disclosure ledger.

Nothing here holds an equation, an image, a transcription or an answer. The ledger is keyed
by a token hash and a question fingerprint (a keyed hash), so it survives new sessions
without storing the question itself.
"""
from __future__ import annotations

import hashlib
import secrets
import sqlite3
import threading
import time
from datetime import datetime, timedelta, timezone
from pathlib import Path
from typing import Callable

SCHEMA = """
CREATE TABLE IF NOT EXISTS invites (code_hash TEXT PRIMARY KEY, created REAL NOT NULL, redeemed REAL);
CREATE TABLE IF NOT EXISTS tokens (token_hash TEXT PRIMARY KEY, device_key_id TEXT NOT NULL,
  created REAL NOT NULL, revoked INTEGER NOT NULL DEFAULT 0, expires REAL);
CREATE TABLE IF NOT EXISTS usage_day (day TEXT NOT NULL, token_hash TEXT NOT NULL, turns INTEGER NOT NULL,
  PRIMARY KEY (day, token_hash));
CREATE TABLE IF NOT EXISTS spend_month (month TEXT PRIMARY KEY, cents REAL NOT NULL);
CREATE TABLE IF NOT EXISTS ledger (token_hash TEXT NOT NULL, fingerprint TEXT NOT NULL, doc TEXT NOT NULL,
  updated REAL NOT NULL, PRIMARY KEY (token_hash, fingerprint));
"""


TOKEN_DAYS = 60
DAY = 86400.0


def _h(secret: str) -> str:
    return hashlib.sha256(secret.encode()).hexdigest()


class Store:
    def __init__(self, path: Path | str) -> None:
        self._db = sqlite3.connect(str(path), check_same_thread=False, isolation_level=None)
        self._db.execute("PRAGMA journal_mode=WAL")
        self._db.executescript(SCHEMA)
        self._lock = threading.Lock()
        self._migrate()

    def _migrate(self) -> None:
        """Ledger keys gained a prefix: "q:" for a question key, "a:" for an answer key (D09).
        Rows written before that are question rows. Running this twice changes nothing."""
        with self._lock:
            self._db.execute("UPDATE ledger SET fingerprint = 'q:' || fingerprint "
                             "WHERE fingerprint NOT LIKE 'q:%' AND fingerprint NOT LIKE 'a:%'")
            # Tokens expire (D19, chapter 31): rows written before the column existed get
            # created + 60 days.
            cols = {r[1] for r in self._db.execute("PRAGMA table_info(tokens)")}
            if "expires" not in cols:
                self._db.execute("ALTER TABLE tokens ADD COLUMN expires REAL")
            self._db.execute("UPDATE tokens SET expires = created + ? WHERE expires IS NULL", (TOKEN_DAYS * DAY,))

    # invites and tokens -------------------------------------------------------
    def create_invites(self, n: int) -> list[str]:
        codes = [secrets.token_urlsafe(12) for _ in range(n)]
        with self._lock:
            for c in codes:
                self._db.execute("INSERT INTO invites VALUES (?, ?, NULL)", (_h(c), time.time()))
        return codes

    def redeem(self, code: str, device_key_id: str) -> str | None:
        """Single use: returns a new token, or None if the code is unknown or used."""
        with self._lock:
            cur = self._db.execute("UPDATE invites SET redeemed = ? WHERE code_hash = ? AND redeemed IS NULL",
                                   (time.time(), _h(code)))
            if cur.rowcount != 1:
                return None
            token = secrets.token_urlsafe(32)
            now = time.time()
            self._db.execute("INSERT INTO tokens (token_hash, device_key_id, created, revoked, expires) "
                             "VALUES (?, ?, ?, 0, ?)", (_h(token), device_key_id, now, now + TOKEN_DAYS * DAY))
            return token

    def token_hash_if_valid(self, token: str) -> str | None:
        th = _h(token)
        with self._lock:
            row = self._db.execute("SELECT revoked, expires FROM tokens WHERE token_hash = ?", (th,)).fetchone()
        if row is None or row[0] != 0 or (row[1] is not None and row[1] <= time.time()):
            return None
        return th

    def revoke(self, token_hash: str) -> int:
        with self._lock:
            return self._db.execute("UPDATE tokens SET revoked = 1 WHERE token_hash = ? AND revoked = 0",
                                    (token_hash,)).rowcount

    def revoke_device(self, device_key_id: str) -> int:
        with self._lock:
            return self._db.execute("UPDATE tokens SET revoked = 1 WHERE device_key_id = ? AND revoked = 0",
                                    (device_key_id,)).rowcount

    # quotas --------------------------------------------------------------------
    def count_turn(self, token_hash: str, day: str, per_token: int, global_limit: int) -> bool:
        """Adds one turn unless a cap would be passed. Returns False when refused."""
        with self._lock:
            mine = self._db.execute("SELECT turns FROM usage_day WHERE day = ? AND token_hash = ?",
                                    (day, token_hash)).fetchone()
            total = self._db.execute("SELECT COALESCE(SUM(turns), 0) FROM usage_day WHERE day = ?", (day,)).fetchone()[0]
            if (mine[0] if mine else 0) >= per_token or total >= global_limit:
                return False
            self._db.execute("INSERT INTO usage_day VALUES (?, ?, 1) ON CONFLICT(day, token_hash) "
                             "DO UPDATE SET turns = turns + 1", (day, token_hash))
            return True

    def reserve_spend(self, month: str, cents: float, cap_cents: float) -> bool:
        with self._lock:
            row = self._db.execute("SELECT cents FROM spend_month WHERE month = ?", (month,)).fetchone()
            spent = row[0] if row else 0.0
            if spent + cents > cap_cents:
                return False
            self._db.execute("INSERT INTO spend_month VALUES (?, ?) ON CONFLICT(month) "
                             "DO UPDATE SET cents = cents + excluded.cents", (month, cents))
            return True

    def release_spend(self, month: str, cents: float) -> None:
        """Give back a reservation for a call that failed (D19)."""
        with self._lock:
            self._db.execute("UPDATE spend_month SET cents = MAX(0, cents - ?) WHERE month = ?", (cents, month))

    def spent(self, month: str) -> float:
        with self._lock:
            row = self._db.execute("SELECT cents FROM spend_month WHERE month = ?", (month,)).fetchone()
        return row[0] if row else 0.0

    # disclosure ledger --------------------------------------------------------
    # Documents are opaque JSON here; backend/app/ledger.py owns their shape.
    def ledger_doc(self, token_hash: str, fingerprint: str) -> str | None:
        with self._lock:
            row = self._db.execute("SELECT doc FROM ledger WHERE token_hash = ? AND fingerprint = ?",
                                   (token_hash, fingerprint)).fetchone()
        return row[0] if row else None

    def update_ledger(self, token_hash: str, fingerprint: str, fn: Callable[[str | None], str]) -> None:
        """Read, modify and write one ledger row in a single BEGIN IMMEDIATE transaction (D14).
        The store lock serialises threads sharing this connection; BEGIN IMMEDIATE serialises
        processes sharing the file."""
        with self._lock:
            self._db.execute("BEGIN IMMEDIATE")
            try:
                row = self._db.execute("SELECT doc FROM ledger WHERE token_hash = ? AND fingerprint = ?",
                                       (token_hash, fingerprint)).fetchone()
                doc = fn(row[0] if row else None)
                self._db.execute("INSERT INTO ledger VALUES (?, ?, ?, ?) ON CONFLICT(token_hash, fingerprint) "
                                 "DO UPDATE SET doc = excluded.doc, updated = excluded.updated",
                                 (token_hash, fingerprint, doc, time.time()))
            except BaseException:
                self._db.execute("ROLLBACK")
                raise
            self._db.execute("COMMIT")

    def sweep(self, now: float, *, ledger_days: int = 90, usage_days: int = 35, spend_months: int = 12,
              token_grace_days: int = 90) -> dict[str, int]:
        """Delete rows past their windows (chapter 31 retention): ledger rows not updated for
        ledger_days, daily turn counts older than usage_days, monthly spend older than
        spend_months whole months, and tokens that expired more than token_grace_days ago."""
        day = datetime.fromtimestamp(now, timezone.utc)
        first_day = (day - timedelta(days=usage_days)).strftime("%Y-%m-%d")
        y, m = day.year, day.month - spend_months
        while m < 1:
            y, m = y - 1, m + 12
        first_month = f"{y:04d}-{m:02d}"
        with self._lock:
            out = {
                "ledger": self._db.execute("DELETE FROM ledger WHERE updated < ?", (now - ledger_days * DAY,)).rowcount,
                "usage_day": self._db.execute("DELETE FROM usage_day WHERE day < ?", (first_day,)).rowcount,
                "spend_month": self._db.execute("DELETE FROM spend_month WHERE month < ?", (first_month,)).rowcount,
                "tokens": self._db.execute("DELETE FROM tokens WHERE expires IS NOT NULL AND expires < ?",
                                           (now - token_grace_days * DAY,)).rowcount,
            }
        return out

    def delete_ledger_older_than(self, seconds: float) -> int:
        with self._lock:
            return self._db.execute("DELETE FROM ledger WHERE updated < ?", (time.time() - seconds,)).rowcount
