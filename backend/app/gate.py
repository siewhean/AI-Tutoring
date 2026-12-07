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
    "example": ("example.",),
    "return": ("return.", "example.final"),
    "assessment": ("assess.", "ack.complete"),
    "fallback": ("fallback.", "ask.no_answer", "hint.limit", "mark.show_working", "assess.result_retry"),
}

_INT = re.compile(r"-?\d+")

# Params that name a place on the page (line 2), not a quantity in the mathematics.
POSITION_PARAMS = {"line"}


class GateBlock(Exception):
    def __init__(self, code: str, detail: str) -> None:
        super().__init__(f"{code}: {detail}")
        self.code = code
        self.detail = detail


@dataclass(frozen=True)
class GateDecision:
    decision_id: str
    version: str = GATE_VERSION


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
        for name, value in ref["params"].items():
            if name in POSITION_PARAMS:
                continue
            if isinstance(value, int) and value in banned:
                raise GateBlock("protected_number", f"{ref['slot']}.{name}")
        masked = {**ref, "params": {k: ("#" if k in POSITION_PARAMS else v) for k, v in ref["params"].items()}}
        shown = {int(m) for m in _INT.findall(pack.render(masked))}
        if shown & banned:
            raise GateBlock("protected_number_in_text", ref["slot"])
    return GateDecision(decision_id=f"gd-{uuid.uuid4().hex[:16]}")
