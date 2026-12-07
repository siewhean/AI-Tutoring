"""Write contracts/fixtures/retention/*.json from tools/reference_retention.py.

Each file: {"name", "rules", "events", "expect_states", "queue": {"today", "expect"}} where
events are learning-evidence-2.1 bodies without the envelope fields (schema_version, event_id,
observed_at, correction_of) plus "observed_on" (a date), expect_states[i] is the state of that
event's concept after events[0..i], and queue.expect lists the concept IDs of due_queue(today).
The Dart retention port must reproduce them exactly (client task C07).
Run from the repo root:  python3 -I tools/make_retention_fixtures.py
"""
from __future__ import annotations

import json
import sys
from datetime import date
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))

from tools.reference_retention import Rules, due_queue, replay  # noqa: E402

OUT = ROOT / "contracts" / "fixtures" / "retention"
CONCEPT = "math.algebra.linear.inverse_ops"
_n = [0]


def ev(day: str, item: str = "q-1", kind: str = "procedural", independent: bool = True, verdict: str = "correct",
       verification: str = "verified", concept: str = CONCEPT) -> dict:
    _n[0] += 1
    return {"turn_id": f"turn-{_n[0]}", "verdict_id": f"v-{_n[0]}", "concept_id": concept, "item_id": item,
            "item_version": "1", "assessment_type": kind, "independent": independent,
            "assistance_count": 0 if independent else 2, "assistance_source": "server_ledger", "verdict": verdict,
            "verification": verification, "policy_version": "policy-0.2", "rubric_version": "1", "observed_on": day}


def scenarios() -> dict:
    out = {}
    out["unverified_and_unknown_change_nothing"] = (
        [ev("2027-01-10", verification="unverified"), ev("2027-01-10", verdict="unknown"),
         ev("2027-01-10"), ev("2027-01-11", verdict="unknown")], "2027-01-12")
    out["assisted_correct_is_due_tomorrow"] = (
        [ev("2027-01-10"), ev("2027-01-11", independent=False)], "2027-01-12")
    out["independent_incorrect_is_a_lapse"] = (
        [ev("2027-01-10"), ev("2027-01-11", kind="retrieval", item="rb-001"),
         ev("2027-01-15", kind="retrieval", item="rb-002", verdict="incorrect")], "2027-01-16")
    out["independent_correct_climbs_to_the_cap"] = (
        [ev(f"2027-0{1 + k // 4}-{10 + k % 4:02d}", item=f"rb-00{k % 9 + 1}", kind="retrieval") for k in range(9)],
        "2027-06-01")
    out["transfer_climbs_two_rungs"] = (
        [ev("2027-01-10", independent=False), ev("2027-01-10", kind="transfer", item="transfer-2-4-12")],
        "2027-01-13")
    out["retrieval_a_day_later_is_delayed"] = (
        [ev("2027-01-10"), ev("2027-01-10", kind="retrieval", item="rb-003"),
         ev("2027-01-12", kind="retrieval", item="rb-004")], "2027-01-20")
    concepts = [f"math.c{k}" for k in (7, 3, 5, 1, 6, 2, 4)]
    out["queue_is_capped_oldest_first"] = (
        [ev(f"2027-01-{10 + i % 3:02d}", concept=c, independent=False) for i, c in enumerate(concepts)],
        "2027-01-20")
    return out


def main() -> None:
    rules = Rules()
    OUT.mkdir(parents=True, exist_ok=True)
    for old in OUT.glob("*.json"):
        old.unlink()
    for name, (events, today) in scenarios().items():
        expect, states = replay(rules, events)
        queue = [s.concept_id for s in due_queue(list(states.values()), date.fromisoformat(today), rules)]
        body = {"name": name, "rules": {"ladder": list(rules.ladder), "daily_cap": rules.daily_cap,
                                        "recent_window": rules.recent_window},
                "events": events, "expect_states": expect, "queue": {"today": today, "expect": queue}}
        (OUT / f"{name}.json").write_text(json.dumps(body, indent=2, sort_keys=True) + "\n", encoding="utf-8")
    print(f"wrote {len(scenarios())} retention fixtures")


if __name__ == "__main__":
    main()
