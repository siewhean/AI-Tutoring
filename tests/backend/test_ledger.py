"""D09, D14: the disclosure ledger is atomic, keyed by question and answer, and charged after the gate."""
import json
import threading

from backend.app import gate
from backend.app.algebra import answer_key, fingerprint, parse_equation
from backend.app.ledger import DisclosureLedger, LedgerEntry
from backend.app.store import Store, _h

from .harness import T

KEY = b"k" * 32


def test_update_is_atomic_under_threads(tmp_path):
    led = DisclosureLedger(Store(tmp_path / "t.sqlite3"))

    def work():
        for _ in range(100):
            led.update("tok", ("q", "abc"), lambda e: setattr(e, "hints", e.hints + 1))

    threads = [threading.Thread(target=work) for _ in range(2)]
    for th in threads:
        th.start()
    for th in threads:
        th.join()
    assert led.read("tok", ("q", "abc")).hints == 200


def test_old_document_loads_with_defaults(tmp_path):
    store = Store(tmp_path / "t.sqlite3")
    old = {"assessed": True, "assistance": 2, "bare_checks": 1, "examples": [{"a": 2, "b": 4, "c": 12}],
           "hints": 1, "verdicts": 3}
    store.update_ledger("tok", "q:abc", lambda _: json.dumps(old))
    e = DisclosureLedger(store).read("tok", ("q", "abc"))
    assert e.hints == 1 and e.bare_checks == 1 and e.examples == [{"a": 2, "b": 4, "c": 12}]
    assert e.assistance_total == 2 and e.transfer_state == "issued"
    assert e.first_attempt == "none" and e.transfers == [] and e.final_keys == []


def test_prefix_migration_is_idempotent(tmp_path):
    path = tmp_path / "t.sqlite3"
    store = Store(path)
    store._db.execute("INSERT INTO ledger VALUES ('tok', 'abc', '{}', 0)")
    store._db.execute("INSERT INTO ledger VALUES ('tok', 'a:def', '{}', 0)")
    Store(path)
    first = sorted(r[0] for r in store._db.execute("SELECT fingerprint FROM ledger"))
    Store(path)
    second = sorted(r[0] for r in store._db.execute("SELECT fingerprint FROM ledger"))
    assert first == second == ["a:def", "q:abc"]


def test_answer_key_shared():
    keys = {answer_key(parse_equation(t), KEY) for t in ["3x + 7 = 22", "6x + 14 = 44", "3x = 15", "x = 5"]}
    assert len(keys) == 1
    assert fingerprint(parse_equation("3x + 7 = 22"), KEY) != fingerprint(parse_equation("6x + 14 = 44"), KEY)
    assert answer_key(parse_equation("3x + 7 = 25"), KEY) not in keys


def test_gate_block_costs_nothing(tmp_path, monkeypatch):
    t = T(tmp_path)
    status, body = t.send("mark", ["3x + 7 = 22", "3x + 7 = 15"])
    assert body["envelope"]["purpose"] == "diagnose"
    led = DisclosureLedger(t.app.state.store)
    qk = ("q", fingerprint(parse_equation("3x + 7 = 22"), KEY))
    before = led.read(_h(t.token), qk)

    real = gate.check

    def block_hints(env, *a, **kw):
        if env["purpose"] == "hint":
            raise gate.GateBlock("test", "blocked")
        return real(env, *a, **kw)

    monkeypatch.setattr(gate, "check", block_hints)
    status, body = t.send("hint")
    assert status == 200 and body["envelope"]["purpose"] == "fallback"
    assert [a["card"]["slot"] for a in body["envelope"]["actions"]] == ["fallback.try_again"]
    after = led.read(_h(t.token), qk)
    assert after.hints == before.hints and after.assistance == before.assistance


def test_entry_round_trip():
    e = LedgerEntry(hints=2)
    e.charge("feedback")
    e.charge("feedback")
    assert LedgerEntry.from_json(e.to_json()) == e and e.assistance_total == 2
