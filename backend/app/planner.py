"""Teaching planner and command compiler (ARCHITECTURE 3.12).

Turns an Act and safe facts into an ordered, timed group of card references. It is the only
module that names card slots for envelopes. It never sees the solution, the protected set or
reply text: SafeFacts has no field that could hold them.
"""
from __future__ import annotations

import uuid
from dataclasses import dataclass

from .curriculum import CurriculumPack
from .examples import Item
from .policy import POLICY_VERSION, Act


@dataclass(frozen=True)
class SafeFacts:
    """All the planner may know. No solution, no protected set, no reply text."""
    variable: str | None = None
    question_object: str | None = None
    error_target: str | None = None       # live line object ID from this request's crop
    error_line_no: int | None = None      # position param for "line {line}"
    last_target: str | None = None        # last work line, for acknowledgements
    region: str | None = None             # offered example region, or the open example's region
    item: Item | None = None              # example or transfer item, already distinct
    probe_slot: str | None = None
    hint_slot: str | None = None          # the error class hint, rung 1 of the ladder
    hint_rung: int = 1                    # from Decision.hint_rung
    reask: dict | None = None             # the card of the open ASK, repeated by REFUSE_ANSWER


@dataclass(frozen=True)
class EnvelopeHead:
    session_id: str
    turn_id: str
    page_id: str
    page_revision: int
    cancel_epoch: int
    pack_sha256: str
    model_version: str = "none"
    confidence: str = "not_applicable"
    verification_status: str = "verified"


@dataclass(frozen=True)
class EnvelopeDraft:
    purpose: str
    actions: tuple[dict, ...]             # card references and targets, no seq or timing yet
    wait_inputs: tuple[str, ...]          # () ends the group without WAIT


# Fallback groups: one fixed card, no targets, no WAIT.
FALLBACK_SLOTS = {
    Act.UNSUPPORTED: "fallback.unsupported",
    Act.SHOW_WORKING: "mark.show_working",
    Act.FINAL_LIMIT: "mark.final_limit",
    Act.HINT_LIMIT: "hint.limit",
    Act.TRY_AGAIN: "fallback.try_again",
    Act.ASSESS_RETRY: "assess.result_retry",
}


class PlanError(ValueError):
    pass


class Planner:
    def __init__(self, pack: CurriculumPack) -> None:
        self.pack = pack

    @staticmethod
    def hint_ladder_slot(error_hint: str | None, rung: int) -> str:
        """The card for each rung of the hint ladder (ARCHITECTURE 3.8). Every rung is a
        different card: when the error class hint is already the balance hint, rung 2 uses the
        inverse operation hint instead. No rung card takes a quantity."""
        first = error_hint or "hint.inverse_operation"
        if rung <= 1:
            return first
        if rung == 2:
            return "hint.balance" if first != "hint.balance" else "hint.inverse_operation"
        return "hint.concept_note"

    def _ref(self, slot: str, **params) -> dict:
        return self.pack.ref(slot, **params)

    def _probe(self, slot: str, f: SafeFacts) -> dict:
        types = self.pack.param_types(slot)
        params = {}
        for name, kind in types.items():
            if kind == "position":
                params[name] = f.error_line_no
            elif kind == "var":
                params[name] = f.variable
            else:
                raise PlanError(f"{slot} needs a quantity the planner does not have")
        return self._ref(slot, **params)

    def compile(self, act: Act, f: SafeFacts) -> EnvelopeDraft:
        if act in FALLBACK_SLOTS:
            return EnvelopeDraft("fallback", ({"type": "SPEAK", "card": self._ref(FALLBACK_SLOTS[act])},), ())
        if act is Act.ACK_STEP:
            return EnvelopeDraft("acknowledge", ({"type": "HIGHLIGHT", "target_id": f.last_target},
                                                 {"type": "SPEAK", "card": self._ref("ack.correct_step")}), ())
        if act is Act.ACK_COMPLETE:
            acts = [{"type": "HIGHLIGHT", "target_id": f.last_target}] if f.last_target else []
            acts.append({"type": "SPEAK", "card": self._ref("ack.complete", v=f.variable)})
            return EnvelopeDraft("acknowledge", tuple(acts), ())
        if act is Act.OFFER_TRANSFER:
            it = f.item
            return EnvelopeDraft("assessment", (
                {"type": "SPEAK", "card": self._ref("ack.complete", v=f.variable)},
                {"type": "EQUATION", "region_id": f.region, "placement": "reserved_example",
                 "card": self._ref("assess.transfer", a=it.a, b=it.b, c=it.c, v=it.var)}), ("ink", "text"))
        if act is Act.NO_HELP_NOW:
            return EnvelopeDraft("assessment", ({"type": "SPEAK", "card": self._ref("assess.no_help")},),
                                 ("ink", "text"))
        if act is Act.ASSESS_RESULT:
            return EnvelopeDraft("acknowledge", ({"type": "SPEAK", "card": self._ref("assess.result_correct")},), ())
        if act is Act.DIAGNOSE:
            return EnvelopeDraft("diagnose", (
                {"type": "POINT", "target_id": f.error_target, "duration_ms": 600},
                {"type": "CIRCLE", "target_id": f.error_target, "duration_ms": 900},
                {"type": "ASK", "card": self._probe(f.probe_slot, f), "duration_ms": 2500}), ("voice", "text"))
        if act is Act.SIMPLER_PROBE:
            acts = [{"type": "POINT", "target_id": f.error_target}] if f.error_target else []
            acts.append({"type": "ASK", "card": self._probe(f.probe_slot, f)})
            return EnvelopeDraft("diagnose", tuple(acts), ("voice", "text"))
        if act is Act.RECHECK:
            acts = [{"type": "POINT", "target_id": f.error_target}] if f.error_target else []
            acts.append({"type": "SPEAK", "card": self._ref("hint.recheck_arithmetic", line=f.error_line_no)})
            return EnvelopeDraft("hint", tuple(acts), ("ink",))
        if act is Act.CONCEPT_HINT:
            acts = [{"type": "POINT", "target_id": f.error_target}] if f.error_target else []
            slot = self.hint_ladder_slot(f.hint_slot, f.hint_rung)
            card = self._ref(slot)
            if f.hint_rung >= 3 and f.region:
                # Rung 3: a concept note written in the reserved example region.
                acts.append({"type": "WRITE", "region_id": f.region, "placement": "concept_note", "card": card})
            else:
                acts.append({"type": "SPEAK", "card": card})
            return EnvelopeDraft("hint", tuple(acts), ("ink",))
        if act is Act.REFUSE_ANSWER:
            no = {"type": "SPEAK", "card": self._ref("ask.no_answer")}
            if f.reask is not None:
                purpose = "hint" if f.reask["slot"].startswith("probe.") else "example"
                return EnvelopeDraft(purpose, (no, {"type": "ASK", "card": f.reask}), ("voice", "text"))
            return EnvelopeDraft("hint", (no,), ("ink",))
        if act is Act.EXAMPLE_START:
            ex = f.item
            p = dict(a=ex.a, b=ex.b, c=ex.c, v=ex.var)
            return EnvelopeDraft("example", (
                {"type": "EQUATION", "region_id": f.region, "placement": "reserved_example", "duration_ms": 1200,
                 "card": self._ref("example.equation", **p)},
                {"type": "DRAW", "region_id": f.region, "placement": "reserved_example", "template": "balance_scale",
                 "duration_ms": 1400, "card": self._ref("example.balance", **p)},
                {"type": "SPEAK", "duration_ms": 2200, "card": self._ref("example.balance_intro", **p)},
                {"type": "ASK", "duration_ms": 1500, "card": self._ref("example.step_subtract", b=ex.b)}),
                ("voice", "text"))
        if act is Act.EXAMPLE_STEP:
            ex = f.item
            acts = []
            if f.region:
                acts.append({"type": "DRAW", "region_id": f.region, "placement": "reserved_example",
                             "template": "balance_scale", "duration_ms": 1400,
                             "card": self._ref("example.balance_step", a=ex.a, b=ex.b, d=ex.d, v=ex.var)})
            acts.append({"type": "SPEAK", "duration_ms": 1800,
                         "card": self._ref("example.step_result", a=ex.a, b=ex.b, d=ex.d, v=ex.var)})
            acts.append({"type": "ASK", "duration_ms": 1500,
                         "card": self._ref("example.solve_divide", v=ex.var)})
            return EnvelopeDraft("example", tuple(acts), ("voice", "text"))
        if act is Act.EXAMPLE_RETURN:
            ex = f.item
            acts = []
            if f.region:
                acts.append({"type": "DRAW", "region_id": f.region, "placement": "reserved_example",
                             "template": "balance_scale", "duration_ms": 1400,
                             "card": self._ref("example.final_balance", a=ex.a, s=ex.solution, v=ex.var)})
            acts.append({"type": "SPEAK", "duration_ms": 2200,
                         "card": self._ref("example.final", v=ex.var, s=ex.solution)})
            acts.append({"type": "RETURN_TO_ORIGINAL", "target_id": f.question_object, "duration_ms": 800})
            if f.error_target:
                acts.append({"type": "POINT", "target_id": f.error_target, "duration_ms": 800})
            acts.append({"type": "SPEAK", "duration_ms": 2000,
                         "card": self._ref("return.try_original")})
            return EnvelopeDraft("return", tuple(acts), ("ink",))
        raise PlanError(f"no group for act {act}")

    def finish(self, draft: EnvelopeDraft, head: EnvelopeHead, checkpoint_id: str | None,
               gate_decision_id: str, gate_version: str) -> dict:
        """seq, start_ms, ASK checkpoint and WAIT; the result is a lesson-event-2.1 document."""
        actions = [dict(a) for a in draft.actions]
        if draft.wait_inputs:
            actions.append({"type": "WAIT", "checkpoint_id": checkpoint_id, "accepted_inputs": list(draft.wait_inputs)})
        t, out = 0, []
        for i, a in enumerate(actions):
            a = dict(a, seq=i + 1, start_ms=t)
            if a["type"] == "ASK":
                a["checkpoint_id"] = checkpoint_id
            if a["type"] != "WAIT":
                a.setdefault("duration_ms", 1500)
                t += a["duration_ms"] + 100
            out.append(a)
        fallback = draft.purpose == "fallback"
        return {
            "protocol_version": "2.1", "event_id": f"evt-{uuid.uuid4().hex[:16]}", "session_id": head.session_id,
            "turn_id": head.turn_id, "page_id": head.page_id, "page_revision": head.page_revision,
            "cancel_epoch": head.cancel_epoch, "purpose": draft.purpose, "policy_version": POLICY_VERSION,
            "model_version": "none" if fallback else head.model_version, "gate_version": gate_version,
            "gate_decision_id": gate_decision_id, "pack_sha256": head.pack_sha256,
            "verification_status": "not_applicable" if fallback else head.verification_status,
            "confidence": "not_applicable" if fallback else head.confidence,
            "interrupt_policy": "cancel_on_edit_or_stop", "actions": out,
        }
