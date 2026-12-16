"""T22 (D19 rest): tokens expire and can be revoked; old rows are swept."""
import os
import sqlite3
import subprocess
import sys
import time
from datetime import datetime, timezone
from pathlib import Path

from backend.app.store import Store, _h

from .harness import T

ROOT = Path(__file__).resolve().parents[2]
DAY = 86400.0


def test_expired_token_is_403(tmp_path):
    t = T(tmp_path)
    store = t.app.state.store
    store._db.execute("UPDATE tokens SET expires = ?", (time.time() - 1,))
    r = t.c.post("/v1/sessions", json={"page_id": "p1", "pack_sha256": t.app.state.pack.sha256}, headers=t.h)
    assert r.status_code == 403


def test_new_tokens_expire_after_60_days(tmp_path):
    store = Store(tmp_path / "t.sqlite3")
    code = store.create_invites(1)[0]
    token = store.redeem(code, "device-0001")
    created, expires = store._db.execute("SELECT created, expires FROM tokens").fetchone()
    assert abs((expires - created) - 60 * DAY) < 1
    assert store.token_hash_if_valid(token) == _h(token)


def test_old_token_rows_get_an_expiry(tmp_path):
    path = tmp_path / "old.sqlite3"
    db = sqlite3.connect(path)
    db.execute("CREATE TABLE tokens (token_hash TEXT PRIMARY KEY, device_key_id TEXT NOT NULL, "
               "created REAL NOT NULL, revoked INTEGER NOT NULL DEFAULT 0)")
    db.execute("INSERT INTO tokens VALUES ('h1', 'dev', ?, 0)", (1000.0,))
    db.commit()
    db.close()
    store = Store(path)
    assert store._db.execute("SELECT expires FROM tokens").fetchone()[0] == 1000.0 + 60 * DAY
    Store(path)   # the migration runs again without harm


def test_revoke_tool_makes_the_next_request_403(tmp_path):
    t = T(tmp_path)
    t.app.state.store._db.execute("PRAGMA wal_checkpoint")
    env = dict(os.environ, TUTOR_DATA_DIR=str(tmp_path))
    out = subprocess.run([sys.executable, "-I", str(ROOT / "backend" / "tools" / "revoke_token.py"), f"--token={t.token}"],
                         env=env, capture_output=True, text=True, check=True)
    assert "revoked 1" in out.stdout
    r = t.c.post("/v1/sessions", json={"page_id": "p1", "pack_sha256": t.app.state.pack.sha256}, headers=t.h)
    assert r.status_code == 403


def test_sweep_deletes_only_rows_past_their_windows(tmp_path):
    store = Store(tmp_path / "t.sqlite3")
    now = datetime(2027, 6, 15, tzinfo=timezone.utc).timestamp()
    db = store._db
    db.execute("INSERT INTO ledger VALUES ('tok', 'q:old', '{}', ?)", (now - 100 * DAY,))
    db.execute("INSERT INTO ledger VALUES ('tok', 'q:new', '{}', ?)", (now - 10 * DAY,))
    db.execute("INSERT INTO usage_day VALUES ('2027-04-01', 'tok', 3)")
    db.execute("INSERT INTO usage_day VALUES ('2027-06-01', 'tok', 3)")
    db.execute("INSERT INTO spend_month VALUES ('2026-01', 5.0)")
    db.execute("INSERT INTO spend_month VALUES ('2027-05', 5.0)")
    db.execute("INSERT INTO tokens (token_hash, device_key_id, created, revoked, expires) VALUES ('t-old', 'd', ?, 0, ?)",
               (now - 300 * DAY, now - 200 * DAY))
    db.execute("INSERT INTO tokens (token_hash, device_key_id, created, revoked, expires) VALUES ('t-live', 'd', ?, 0, ?)",
               (now - 10 * DAY, now + 50 * DAY))
    counts = store.sweep(now, ledger_days=90, usage_days=35, spend_months=12, token_grace_days=90)
    assert [r[0] for r in db.execute("SELECT fingerprint FROM ledger")] == ["q:new"]
    assert [r[0] for r in db.execute("SELECT day FROM usage_day")] == ["2027-06-01"]
    assert [r[0] for r in db.execute("SELECT month FROM spend_month")] == ["2027-05"]
    assert [r[0] for r in db.execute("SELECT token_hash FROM tokens")] == ["t-live"]
    assert counts == {"ledger": 1, "usage_day": 1, "spend_month": 1, "tokens": 1}
