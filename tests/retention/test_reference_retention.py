"""T20: the retention engine reference (ARCHITECTURE 4.7) and its golden fixtures."""
import json
from datetime import date, timedelta
from pathlib import Path

from contracts.validate import validate_evidence
from tools.reference_retention import (EvidenceIn, ReviewState, Rules, due_queue, pick_item, postpone, replay,
                                       rules_from_json, schedule)

FIX = Path(__file__).resolve().parents[2] / "contracts" / "fixtures" / "retention"
D = date(2027, 1, 10)
C = "math.algebra.linear.inverse_ops"


def ev(day=D, kind="procedural", independent=True, verdict="correct", verification="verified", item="q-1"):
    return EvidenceIn(C, item, kind, independent, verdict, verification, day)


def test_unverified_or_unknown_changes_nothing():
    s = schedule(None, ev())
    assert schedule(s, ev(D + timedelta(days=1), verification="unverified")) == s
    assert schedule(s, ev(D + timedelta(days=1), verdict="unknown")) == s
    assert schedule(None, ev(verdict="unknown")) is None


def test_assisted_correct_is_tomorrow_and_keeps_the_rung():
    s = schedule(schedule(None, ev()), ev(D + timedelta(days=3), kind="retrieval"))
    t = schedule(s, ev(D + timedelta(days=5), independent=False))
    assert t.rung == s.rung and t.due == D + timedelta(days=6) and t.lapses == s.lapses


def test_independent_incorrect_is_a_lapse():
    s = schedule(schedule(None, ev()), ev(D + timedelta(days=2)))
    t = schedule(s, ev(D + timedelta(days=4), verdict="incorrect"))
    assert (t.rung, t.lapses, t.level, t.due) == (0, s.lapses + 1, "emerging", D + timedelta(days=5))


def test_independent_correct_climbs_transfer_twice_and_caps_at_90():
    s = schedule(None, ev())
    assert (s.rung, s.level, s.due) == (0, "independent", D + timedelta(days=1))
    t = schedule(s, ev(D, kind="transfer"))
    assert t.rung == 2
    for k in range(10):
        t = schedule(t, ev(D + timedelta(days=k)))
    assert t.rung == len(Rules().ladder) - 1 and (t.due - (D + timedelta(days=9))).days == 90


def test_retrieval_a_day_later_is_delayed():
    s = schedule(None, ev())
    assert schedule(s, ev(D, kind="retrieval")).level == "independent"
    assert schedule(s, ev(D + timedelta(days=1), kind="retrieval")).level == "delayed"


def _state(cid, due):
    return ReviewState(cid, 0, due, "independent", (), 0, None)


def test_due_queue_cap_and_order():
    states = [_state(f"c{k}", D + timedelta(days=k % 3)) for k in range(9)] + [_state("late", D + timedelta(days=9))]
    q = due_queue(states, D + timedelta(days=2), Rules(daily_cap=5))
    assert [s.concept_id for s in q] == ["c0", "c3", "c6", "c1", "c4"]
    assert all(s.concept_id != "late" for s in due_queue(states, D + timedelta(days=5)))


def test_postpone_moves_only_the_due_date():
    s = ReviewState(C, 3, D, "delayed", ("rb-1",), 2, D - timedelta(days=7))
    t = postpone(s, D, days=2)
    assert t.due == D + timedelta(days=2) and (t.rung, t.level, t.recent_items, t.lapses, t.last_evidence) == \
        (s.rung, s.level, s.recent_items, s.lapses, s.last_evidence)


def test_pick_item_avoids_recent_items():
    s = ReviewState(C, 0, D, "independent", ("rb-001", "rb-002", "rb-003"), 0, None)
    bank = ["rb-001", "rb-002", "rb-003", "rb-004"]
    assert pick_item(s, bank) == "rb-004"
    assert pick_item(s, bank[:3]) == "rb-001"   # all recent: the least recent one
    assert pick_item(s, []) is None
    s2 = schedule(schedule(schedule(schedule(None, ev(item="rb-1")), ev(item="rb-2")), ev(item="rb-3")), ev(item="rb-4"))
    assert s2.recent_items == ("rb-2", "rb-3", "rb-4")


def test_fixtures_replay_and_their_events_are_valid_evidence():
    files = sorted(FIX.glob("*.json"))
    assert len(files) >= 7
    for f in files:
        d = json.loads(f.read_text())
        rules = rules_from_json(d["rules"])
        got, states = replay(rules, d["events"])
        assert got == d["expect_states"], d["name"]
        q = [s.concept_id for s in due_queue(list(states.values()), date.fromisoformat(d["queue"]["today"]), rules)]
        assert q == d["queue"]["expect"], d["name"]
        for i, e in enumerate(d["events"]):
            body = {k: v for k, v in e.items() if k != "observed_on"}
            body.update(schema_version="2.1", event_id=f"e-{i}", observed_at=f"{e['observed_on']}T04:00:00Z",
                        correction_of=None)
            validate_evidence(body, set())
