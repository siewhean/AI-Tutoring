"""Retention engine: the Python reference and executable specification (ARCHITECTURE 4.7).

The Dart port in the app's learning_progress module must give the same results on
contracts/fixtures/retention/*.json (written by tools/make_retention_fixtures.py), the same
pattern as tools/reference_ink.py. Pure and deterministic: dates are passed in, there is no
clock, and only integer arithmetic on day counts is used.

Rules (chapter 13, deterministic first; chapter 12 intervals as heuristics):
* An unverified event, or a verdict of "unknown", changes nothing.
* An assisted attempt sets the next review to tomorrow and does not move up the ladder
  ("seek independent evidence before extending").
* An independent incorrect (or partial) attempt drops to the first rung, adds a lapse, sets the
  level to "emerging" and the next review to tomorrow.
* An independent correct attempt moves up one rung (two for a transfer item), capped at the top
  of the ladder (90 days); the level becomes "independent", or "delayed" when it is a retrieval
  item answered at least one day after the previous evidence for the concept.
* due_queue returns at most daily_cap states that are due, oldest due first, ties by concept ID.
* postpone moves only the due date; pick_item avoids the last recent_window items while others remain.
"""
from __future__ import annotations

from dataclasses import dataclass, replace
from datetime import date, timedelta
from typing import Literal

Level = Literal["unknown", "emerging", "independent", "delayed"]


@dataclass(frozen=True)
class EvidenceIn:
    concept_id: str
    item_id: str
    assessment_type: str                  # procedural, transfer, retrieval, ...
    independent: bool
    verdict: str                          # correct, incorrect, partial, unknown
    verification: str                     # verified, unverified, reviewed
    observed_on: date


@dataclass(frozen=True)
class ReviewState:
    concept_id: str
    rung: int                             # index into Rules.ladder; -1 before any independent success
    due: date
    level: Level
    recent_items: tuple[str, ...]
    lapses: int
    last_evidence: date | None = None     # the day of the latest evidence that changed this state


@dataclass(frozen=True)
class Rules:
    ladder: tuple[int, ...] = (1, 3, 7, 14, 30, 60, 90)   # chapter 12 illustrative intervals, days
    daily_cap: int = 5
    recent_window: int = 3


def _recent(items: tuple[str, ...], item_id: str, rules: Rules) -> tuple[str, ...]:
    kept = tuple(i for i in items if i != item_id) + (item_id,)
    return kept[-rules.recent_window:] if rules.recent_window > 0 else ()


def schedule(state: ReviewState | None, ev: EvidenceIn, rules: Rules = Rules()) -> ReviewState | None:
    if ev.verification not in ("verified", "reviewed") or ev.verdict == "unknown":
        return state
    if state is not None and ev.concept_id != state.concept_id:
        raise ValueError("evidence for another concept")
    tomorrow = ev.observed_on + timedelta(days=1)
    if state is None:
        state = ReviewState(ev.concept_id, -1, tomorrow, "unknown", (), 0, None)
    recent = _recent(state.recent_items, ev.item_id, rules)
    if not ev.independent:
        level = "emerging" if state.level == "unknown" else state.level
        return replace(state, due=tomorrow, level=level, recent_items=recent, last_evidence=ev.observed_on)
    if ev.verdict != "correct":
        return replace(state, rung=0, due=tomorrow, level="emerging", recent_items=recent, lapses=state.lapses + 1,
                       last_evidence=ev.observed_on)
    step = 2 if ev.assessment_type == "transfer" else 1
    rung = min(len(rules.ladder) - 1, max(state.rung, -1) + step)
    later = state.last_evidence is not None and (ev.observed_on - state.last_evidence).days >= 1
    level: Level = "delayed" if ev.assessment_type == "retrieval" and later else "independent"
    return replace(state, rung=rung, due=ev.observed_on + timedelta(days=rules.ladder[rung]), level=level,
                   recent_items=recent, last_evidence=ev.observed_on)


def due_queue(states: list[ReviewState], today: date, rules: Rules = Rules()) -> list[ReviewState]:
    due = sorted((s for s in states if s.due <= today), key=lambda s: (s.due, s.concept_id))
    return due[: rules.daily_cap]


def postpone(state: ReviewState, today: date, days: int = 1) -> ReviewState:
    """Postponing without penalty (chapter 12): only the due date moves."""
    return replace(state, due=max(state.due, today) + timedelta(days=days))


def pick_item(state: ReviewState, bank_ids: list[str]) -> str | None:
    """The first bank item, in bank order, that is not recent; when every item is recent, the
    least recently used one."""
    for item_id in bank_ids:
        if item_id not in state.recent_items:
            return item_id
    for item_id in state.recent_items:
        if item_id in bank_ids:
            return item_id
    return None


# ------------------------------------------------------------------ JSON helpers for fixtures
def state_to_json(s: ReviewState | None) -> dict | None:
    if s is None:
        return None
    return {"concept_id": s.concept_id, "rung": s.rung, "due": s.due.isoformat(), "level": s.level,
            "recent_items": list(s.recent_items), "lapses": s.lapses,
            "last_evidence": s.last_evidence.isoformat() if s.last_evidence else None}


def evidence_from_json(e: dict) -> EvidenceIn:
    return EvidenceIn(e["concept_id"], e["item_id"], e["assessment_type"], e["independent"], e["verdict"],
                      e["verification"], date.fromisoformat(e["observed_on"]))


def rules_from_json(r: dict) -> Rules:
    return Rules(tuple(r["ladder"]), r["daily_cap"], r["recent_window"])


def replay(rules: Rules, events: list[dict]) -> tuple[list[dict | None], dict[str, ReviewState]]:
    """Apply events in order; returns the state of the event's concept after each event."""
    states: dict[str, ReviewState] = {}
    out = []
    for e in events:
        ev = evidence_from_json(e)
        new = schedule(states.get(ev.concept_id), ev, rules)
        if new is not None:
            states[ev.concept_id] = new
        out.append(state_to_json(new))
    return out, states
