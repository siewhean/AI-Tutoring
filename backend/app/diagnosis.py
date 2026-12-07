"""Diagnostic engine (ARCHITECTURE 3.7): one reversible hypothesis per error, the next probe,
and reply labels read as evidence (chapter 6).

The hypothesis lives in the session and is dropped when the question changes. It holds labels
only: never reply text, never a reading.
"""
from __future__ import annotations

from dataclasses import dataclass, field
from typing import Literal

from .curriculum import CurriculumPack

StepKind = Literal["probe", "simpler_probe", "recheck", "teach_example", "concept_hint", "refuse_answer"]


@dataclass
class Hypothesis:
    observation: str                      # error class seen
    line_label: str                       # "L3" in the crop of the turn that saw it
    target_id: str                        # live line object ID at that turn
    misconception: str | None             # from the pack
    status: Literal["unconfirmed", "confirmed", "rejected"] = "unconfirmed"
    probes_asked: int = 0
    reply_labels: list[str] = field(default_factory=list)   # labels only, never reply text
    code: str | None = None               # the verifier's refinement, e.g. constant_operation


@dataclass(frozen=True)
class DiagnosisStep:
    kind: StepKind
    probe_slot: str | None = None


class DiagnosticEngine:
    def __init__(self, pack: CurriculumPack) -> None:
        self.pack = pack

    def observe(self, error_class: str | None, line_label: str, target_id: str,
                code: str | None = None) -> Hypothesis | None:
        if error_class is None:
            return None
        spec = self.pack.error_class(error_class)
        return Hypothesis(error_class, line_label, target_id, spec.misconception, code=code)

    def first_step(self, h: Hypothesis) -> DiagnosisStep:
        h.probes_asked += 1
        return DiagnosisStep("probe", self.pack.error_class(h.observation).probe_for(h.code))

    def interpret(self, h: Hypothesis, reply_label: str) -> DiagnosisStep:
        """Chapter 6 rules. A label naming the same misconception confirms the hypothesis and a
        different one rejects it; either way a worked example follows. A self reported slip is
        checked by a fresh attempt (recheck) and leaves the status as it was. "I don't know"
        gets a simpler probe once, then an example. A request for the answer is refused."""
        h.reply_labels.append(reply_label)
        if reply_label == "asks_for_answer":
            return DiagnosisStep("refuse_answer")
        if reply_label == "slip":
            return DiagnosisStep("recheck")
        if reply_label == "unclear":
            if h.reply_labels.count("unclear") == 1:
                slot = self.pack.error_class(h.observation).simpler_probe
                if slot is not None:
                    h.probes_asked += 1
                    return DiagnosisStep("simpler_probe", slot)
            return DiagnosisStep("teach_example")
        said = self.pack.misconception_of_reply(reply_label)
        if said is not None and h.misconception is not None:
            h.status = "confirmed" if said == h.misconception else "rejected"
        return DiagnosisStep("teach_example")
