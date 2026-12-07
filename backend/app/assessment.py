"""Assessment engine (ARCHITECTURE 3.13): which item an attempt belongs to, whether it is
independent, and the verdict the device copies into its evidence store.

Items: the question itself (procedural), a transfer item issued after help (transfer), or a
held out review bank item from the pack (retrieval). A verdict is given for the first judged
attempt on an item, and later only for a completion (assisted). Unknown stays unknown: nothing
when the oracle refused to judge, for a guess, or for work that is only correct so far.
"""
from __future__ import annotations

import uuid
from dataclasses import dataclass
from typing import Literal

from .algebra import AlgebraError, parse_equation
from .curriculum import CurriculumPack
from .examples import Item
from .ledger import LedgerEntry
from .vault import SolutionVault

AssessmentType = Literal["procedural", "transfer", "retrieval"]


@dataclass(frozen=True)
class AssessmentItemRef:
    item_id: str                          # "q-<question_key[:12]>", "transfer-<a>-<b>-<c>", "rb-<bank id>"
    item_version: str
    assessment_type: AssessmentType
    question_key: str                     # the item's own question key
    origin_key: str | None = None         # for a transfer item: the question it was issued for


class AssessmentEngine:
    def __init__(self, pack: CurriculumPack, fp_key: bytes, policy_version: str) -> None:
        self.pack = pack
        self.fp_key = fp_key
        self.policy_version = policy_version
        # Keyed by question key and letter: the question key ignores the letter (so restating a
        # question keeps it), but a review item is recognised only as the pack prints it, so
        # 3x + 7 = 22 is not mistaken for the bank item 3p + 11 = 26.
        self._bank: dict[tuple[str, str], AssessmentItemRef] = {}
        for item in pack.review_bank():
            v = SolutionVault.open(item.text, fp_key)
            self._bank[(v.question_key, v.variable)] = AssessmentItemRef(item.item_id, str(item.version), "retrieval",
                                                                         v.question_key)

    def identify(self, question_key: str, pending: AssessmentItemRef | None,
                 variable: str | None = None) -> AssessmentItemRef:
        if pending is not None and pending.question_key == question_key:
            return pending
        if (question_key, variable) in self._bank:
            return self._bank[(question_key, variable)]
        return AssessmentItemRef(f"q-{question_key[:12]}", "1", "procedural", question_key)

    def transfer_ref(self, item: Item, origin_key: str) -> AssessmentItemRef:
        v = SolutionVault.open(item.as_text(), self.fp_key)
        return AssessmentItemRef(f"transfer-{item.a}-{item.b}-{item.c}", "1", "transfer", v.question_key, origin_key)

    def on_mark(self, ref: AssessmentItemRef, *, judged: bool, complete: bool, entry: LedgerEntry,
                turn_id: str, baseline: int | None = None, seen_judged: bool = False) -> dict | None:
        """entry is the item's own question row, before this turn's charges. For a retrieval
        item, independence is per sitting: baseline is the assistance count when the item was
        first marked in this session and seen_judged says whether it was judged since, so an
        item answered weeks ago can be independent evidence again."""
        if not judged:
            return None
        if ref.assessment_type == "retrieval" and baseline is not None:
            first = not seen_judged
            independent = first and entry.assistance_total == baseline
            assistance = entry.assistance_total - baseline
        else:
            first = entry.first_attempt == "none"
            independent = first and entry.assistance_total == 0
            assistance = entry.assistance_total
        if not (first or complete):
            return None
        return self.verdict(ref, "correct" if complete else "incorrect", independent, assistance, turn_id)

    def mark_typed(self, ref: AssessmentItemRef, item: Item, text: str, entry: LedgerEntry, turn_id: str) -> dict:
        """A one line typed answer: correct only as a final form v = k with the item's letter."""
        try:
            parse_equation(text)
            v = SolutionVault.open(item.as_text(), self.fp_key).check([text])
            correct = v.complete and v.first_error is None
        except AlgebraError:
            correct = False
        independent = entry.assistance_total == 0 and entry.first_attempt == "none"
        return self.verdict(ref, "correct" if correct else "incorrect", independent, entry.assistance_total, turn_id)

    def verdict(self, ref: AssessmentItemRef, result: str, independent: bool, assistance: int, turn_id: str) -> dict:
        return {"verdict_id": f"v-{uuid.uuid4().hex[:12]}", "turn_id": turn_id, "item_id": ref.item_id,
                "item_version": ref.item_version, "concept_id": self.pack.concept.concept_id,
                "assessment_type": ref.assessment_type, "independent": independent,
                "assistance_count": 0 if independent else assistance, "assistance_source": "server_ledger",
                "verdict": result, "verification": "verified", "policy_version": self.policy_version,
                "rubric_version": "1"}
