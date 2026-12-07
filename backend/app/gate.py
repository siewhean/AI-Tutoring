"""The structural answer gate.

Because the alpha sends only card references, the gate can be exact:
  1. every slot must be allowed for the envelope's purpose;
  2. no integer parameter may be a protected number for the original question, unless the
     student has already written that number;
  3. the rendered text of every card (what the student would see or hear) must not contain
     a protected number either, as a second check on the pack itself;
  4. hint and example budgets come from the disclosure ledger (enforced by the policy).
A blocked envelope is never retried with a model; the policy swaps in a fallback card.
"""
from __future__ import annotations

import re
import uuid
from dataclasses import dataclass
from fractions import Fraction

from .content import Pack

GATE_VERSION = "gate-0.1"

SLOT_PREFIXES: dict[str, tuple[str, ...]] = {
    "acknowledge": ("ack.", "assess.result_correct"),
    "mark": ("probe.", "mark.show_working"),
    "clarify": ("clarify.",),
    "diagnose": ("probe.",),
    "hint": ("hint.", "ask.no_answer", "probe."),
    "example": ("example.", "ask.no_answer"),
    "return": ("return.", "example.final"),
    "assessment": ("assess.", "ack.complete"),
    "fallback": ("fallback.", "ask.no_answer", "hint.limit", "mark.show_working", "mark.final_limit",
                 "assess.result_retry"),
}

_INT = re.compile(r"-?\d+")


class GateBlock(Exception):
    def __init__(self, code: str, detail: str) -> None:
        super().__init__(f"{code}: {detail}")
        self.code = code
        self.detail = detail


@dataclass(frozen=True)
class GateDecision:
    decision_id: str
    version: str = GATE_VERSION


@dataclass(frozen=True)
class OracleDecision:
    judge_final: bool
    reason: str                           # "ok", "bare_limit", "final_limit"
    charge_bare: bool                     # this submission is a bare check
    new_final_keys: tuple[str, ...]       # HMACs to add to the answer ledger


def oracle(verdict, answer_entry, final_keys: tuple[str, ...], *, bare_answer_checks: int,
           final_values_per_answer: int) -> OracleDecision:
    """Decide whether a final line may be judged (D02). A submission is bare when no valid line
    is working (neither the question restated nor a final form) and some judged line is a final
    form. Bare checks and distinct final values are counted per answer key, so every rewriting of
    the final line and every scaled copy of the question share the counts. A value already
    judged is judged again; a new one past the cap is not."""
    bare = not verdict.has_working and any(r.is_final_form for r in verdict.lines)
    if bare and answer_entry.bare_checks >= bare_answer_checks:
        return OracleDecision(False, "bare_limit", True, ())
    new = tuple(dict.fromkeys(k for k in final_keys if k not in answer_entry.final_keys))
    if new and len(answer_entry.final_keys) + len(new) > final_values_per_answer:
        return OracleDecision(False, "final_limit", bare, ())
    return OracleDecision(True, "ok", bare, new)


def filter_clarify(lines: list[dict], protected: frozenset[Fraction] | None, printed: frozenset[int],
                   agreed_numbers: frozenset[int]) -> list[dict]:
    """Clarify candidates are the tutor's readings of the student's own line, so they are model
    output and must pass the gate (D01). For each {"label", "candidates", "problem"}: when any
    candidate contains an integer from the protected set (either sign) that the question does
    not print and that no typed or agreed line of this request contains, the candidates are
    replaced with [] and the client asks the student to type the line. protected None (the
    question is not known yet): unchanged."""
    if protected is None:
        return lines
    banned = {abs(int(v)) for v in protected if v.denominator == 1}
    banned -= {abs(n) for n in printed} | {abs(n) for n in agreed_numbers}
    out = []
    for line in lines:
        shown = {abs(int(m)) for c in line["candidates"] for m in _INT.findall(c)}
        out.append(dict(line, candidates=[]) if shown & banned else dict(line))
    return out


def check(envelope: dict, pack: Pack, protected: frozenset[Fraction], student_numbers: set[int]) -> GateDecision:
    purpose = envelope["purpose"]
    allowed = SLOT_PREFIXES[purpose]
    banned = {int(v) for v in protected if v.denominator == 1} - student_numbers
    for action in envelope["actions"]:
        ref = action.get("card")
        if ref is None:
            continue
        if not any(ref["slot"] == p or ref["slot"].startswith(p) for p in allowed):
            raise GateBlock("slot_not_allowed", f"{ref['slot']} in a {purpose} group")
        # Only a param the pack declares as a position (a place on the page, "line 2") is
        # exempt; the exemption follows the declared type, never the param's name (D17).
        types = pack.slot_params(ref["id"], ref["slot"])
        for name, value in ref["params"].items():
            if types.get(name) == "position":
                continue
            if isinstance(value, int) and value in banned:
                raise GateBlock("protected_number", f"{ref['slot']}.{name}")
        masked = {**ref, "params": {k: ("#" if types.get(k) == "position" else v) for k, v in ref["params"].items()}}
        shown = {int(m) for m in _INT.findall(pack.render(masked))}
        if shown & banned:
            raise GateBlock("protected_number_in_text", ref["slot"])
    return GateDecision(decision_id=f"gd-{uuid.uuid4().hex[:16]}")
