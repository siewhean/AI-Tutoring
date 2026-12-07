"""D03, D05 (part), D20 (part): every teaching act counts as assistance by kind, and the first
judged attempt on an item is the evidence that can be independent."""
import uuid

from backend.app.algebra import fingerprint, parse_equation
from backend.app.ledger import DisclosureLedger
from backend.app.store import _h
from contracts.validate import validate_evidence

from .harness import T, slots

KEY = b"k" * 32


def check_evidence(verdict):
    validate_evidence({**verdict, "schema_version": "2.1", "event_id": f"e-{uuid.uuid4().hex[:8]}",
                       "observed_at": "2026-12-07T04:00:00Z", "correction_of": None}, set())


def entry(t, q):
    return DisclosureLedger(t.app.state.store).read(_h(t.token), ("q", fingerprint(parse_equation(q), KEY)))


def test_feedback_counts_as_assistance(tmp_path):
    t = T(tmp_path)
    status, body = t.send("mark", ["3x + 7 = 22", "3x = 22 + 7"])
    assert body["envelope"]["purpose"] == "diagnose"
    status, body = t.send("mark", ["3x + 7 = 22", "3x = 22 - 7", "3x = 15", "x = 5"])
    v = body["verdict"]
    assert v["independent"] is False and v["assistance_count"] >= 1
    assert body["envelope"]["purpose"] == "assessment"
    check_evidence(v)
    assert entry(t, "3x + 7 = 22").assistance["feedback"] == 1


def test_first_wrong_attempt_is_evidence(tmp_path):
    t = T(tmp_path)
    status, body = t.send("mark", ["4x + 1 = 33", "4x = 34"])
    v = body["verdict"]
    assert v["verdict"] == "incorrect" and v["independent"] is True and v["assessment_type"] == "procedural"
    assert v["assistance_count"] == 0
    check_evidence(v)
    assert entry(t, "4x + 1 = 33").first_attempt == "incorrect"


def test_only_the_first_attempt_is_independent(tmp_path):
    t = T(tmp_path)
    t.send("mark", ["4x + 1 = 33", "4x = 34"])
    status, body = t.send("mark", ["4x + 1 = 33", "4x = 32", "x = 8"])
    v = body["verdict"]
    assert v["verdict"] == "correct" and v["independent"] is False
    check_evidence(v)


def test_first_wrong_attempt_without_help_is_still_not_independent_later(tmp_path):
    t = T(tmp_path)
    t.send("mark", ["3x + 7 = 22", "3x = 16"])     # a slip: recheck
    assert entry(t, "3x + 7 = 22").assistance == {"recheck": 1}
    status, body = t.send("mark", ["3x + 7 = 22", "3x = 15", "x = 5"])
    assert body["verdict"]["independent"] is False


def test_correct_so_far_is_not_judged(tmp_path):
    t = T(tmp_path)
    status, body = t.send("mark", ["3x + 7 = 22", "3x = 15"])
    assert body["envelope"]["purpose"] == "acknowledge" and "verdict" not in body
    assert entry(t, "3x + 7 = 22").first_attempt == "none"


def test_assisted_completion_without_region_has_verdict(tmp_path):
    t = T(tmp_path)
    t.send("mark", ["3x + 7 = 22", "3x = 22 + 7"])
    t.send("hint")
    status, body = t.send("mark", ["3x + 7 = 22", "3x = 15", "x = 5"], regions=False)
    assert body["envelope"]["purpose"] == "acknowledge" and "ack.complete" in slots(body["envelope"])
    v = body["verdict"]
    assert v["verdict"] == "correct" and v["independent"] is False and v["assistance_count"] >= 2
    check_evidence(v)


def test_example_and_transfer_budgets_are_separate(tmp_path):
    t = T(tmp_path)
    t.send("mark", ["3x + 7 = 22", "3x = 22 + 7"])
    assert t.send("reply", reply="I moved the 7")[1]["envelope"]["purpose"] == "example"
    t.send("reply", reply="take it away")
    assert t.send("reply", reply="divide")[1]["envelope"]["purpose"] == "return"
    status, body = t.send("mark", ["3x + 7 = 22", "3x = 15", "x = 5"])
    assert body["envelope"]["purpose"] == "assessment"
    t.send("mark", ["3x + 7 = 22", "3x = 22 + 7"])
    status, body = t.send("reply", reply="I moved the 7 again")
    assert body["envelope"]["purpose"] == "example"
    e = entry(t, "3x + 7 = 22")
    assert len(e.examples) == 2 and len(e.transfers) == 1 and e.transfer_state == "issued"


def test_transfer_answered_sets_state(tmp_path):
    t = T(tmp_path)
    t.send("mark", ["3x + 7 = 22", "3x = 22 + 7"])
    t.send("hint")
    status, body = t.send("mark", ["3x + 7 = 22", "3x = 15", "x = 5"])
    p = [a for a in body["envelope"]["actions"] if a["type"] == "EQUATION"][0]["card"]["params"]
    status, body = t.send("reply", reply=f"{p['v']} = {(p['c'] - p['b']) // p['a']}")
    check_evidence(body["verdict"])
    assert entry(t, "3x + 7 = 22").transfer_state == "answered"
