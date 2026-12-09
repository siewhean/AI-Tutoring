"""Teaching policy (ARCHITECTURE 3.8): a pure function from the current phase and the engines'
findings to one action and the next phase. No I/O, no randomness, no access to the vault.

The turn orchestrator (tutor.py) gathers the inputs, calls decide, and is the only writer of
session state and ledger charges.
"""
from __future__ import annotations

from dataclasses import dataclass, field
from enum import Enum
from typing import Literal

POLICY_VERSION = "policy-0.3"


class Phase(str, Enum):
    OBSERVE = "observe"
    WAIT_DIAGNOSE = "wait_diagnose"
    WAIT_EXAMPLE_1 = "wait_example_1"
    WAIT_EXAMPLE_2 = "wait_example_2"
    WAIT_MARK = "wait_mark"               # an ink only WAIT: the next mark resolves it
    WAIT_ASSESS = "wait_assess"


REPLY_PHASES = (Phase.WAIT_DIAGNOSE, Phase.WAIT_EXAMPLE_1, Phase.WAIT_EXAMPLE_2)


class Act(str, Enum):
    UNSUPPORTED = "unsupported"
    SHOW_WORKING = "show_working"
    FINAL_LIMIT = "final_limit"
    TRY_AGAIN = "try_again"
    ACK_STEP = "ack_step"
    ACK_COMPLETE = "ack_complete"
    OFFER_TRANSFER = "offer_transfer"
    DIAGNOSE = "diagnose"
    SIMPLER_PROBE = "simpler_probe"
    RECHECK = "recheck"
    CONCEPT_HINT = "concept_hint"
    HINT_LIMIT = "hint_limit"
    REFUSE_ANSWER = "refuse_answer"
    EXAMPLE_START = "example_start"
    EXAMPLE_STEP = "example_step"
    EXAMPLE_RETURN = "example_return"
    NO_HELP_NOW = "no_help_now"
    ASSESS_RESULT = "assess_result"
    ASSESS_RETRY = "assess_retry"


@dataclass(frozen=True)
class BudgetView:
    hints_left: int
    examples_left: int
    assistance_so_far: int
    hints_given: int = 0                  # concept hints already delivered for this question


HINT_RUNGS = 3


def hint_rung(hints_given: int) -> int:
    """The rung of the hint ladder (chapter 6) the next concept hint uses: 1 the error class
    hint, 2 the general balance hint, 3 a concept note in the example region. The count comes
    from the disclosure ledger, so the ladder carries on across sessions and restated questions
    and never steps back down. Past the top rung it stays there; the hint budget ends it."""
    return min(max(hints_given, 0) + 1, HINT_RUNGS)


@dataclass(frozen=True)
class MarkFacts:
    """What the verifier and the gate's oracle found, without any value of the answer."""
    has_steps: bool                       # some work line that is not a check line
    first_error: bool
    complete: bool
    error_class: str | None
    oracle: Literal["ok", "bare_limit", "final_limit"] = "ok"


@dataclass(frozen=True)
class PolicyInput:
    intent: Literal["mark", "reply", "hint", "ask"]
    phase: Phase
    budgets: BudgetView
    has_question: bool = True
    mark: MarkFacts | None = None
    diagnosis: str | None = None          # a DiagnosisStep kind for replies in WAIT_DIAGNOSE
    ask_label: str | None = None          # the reply label of an ask
    region_available: bool = False
    example_available: bool = False       # the generator found a distinct example
    transfer_available: bool = False      # the generator found a distinct transfer item
    transfer_state: Literal["none", "issued", "answered"] = "none"
    transfers_left: int = 1               # transfer items still allowed for this question
    assessment_open: bool = False
    assessment_result: Literal["correct", "incorrect"] | None = None
    reask_available: bool = False         # an ASK is open that a refusal can repeat
    already_diagnosed: bool = False       # same (line, error_class) was already diagnosed on this question


@dataclass(frozen=True)
class Charge:
    kind: Literal["feedback", "hint", "recheck", "example", "transfer_issued"]


@dataclass(frozen=True)
class Decision:
    act: Act
    next_phase: Phase
    charge: Charge | None = None
    wait_inputs: tuple[str, ...] = field(default=())   # () ends the group without WAIT
    hint_rung: int | None = None          # set only for CONCEPT_HINT


INK = ("ink",)
VOICE_TEXT = ("voice", "text")
INK_TEXT = ("ink", "text")


def _hint(p: PolicyInput) -> Decision:
    if p.budgets.hints_left > 0:
        return Decision(Act.CONCEPT_HINT, Phase.WAIT_MARK, Charge("hint"), INK,
                        hint_rung=hint_rung(p.budgets.hints_given))
    return Decision(Act.HINT_LIMIT, Phase.OBSERVE)


def _mark(p: PolicyInput) -> Decision:
    m = p.mark
    if p.assessment_result is not None:
        # A mark of the open transfer or review item, judged.
        act = Act.ASSESS_RESULT if p.assessment_result == "correct" else Act.ASSESS_RETRY
        return Decision(act, Phase.OBSERVE)
    if m is None or (not m.has_steps and not m.first_error):
        return Decision(Act.SHOW_WORKING, Phase.OBSERVE)
    if m.oracle == "bare_limit":
        return Decision(Act.SHOW_WORKING, Phase.OBSERVE)
    if m.oracle == "final_limit":
        return Decision(Act.FINAL_LIMIT, Phase.OBSERVE)
    if m.error_class == "final_without_working":
        # A guess: ask for the working, charge nothing. With the hints used up, the hint
        # limit card says so and also asks for a step.
        act = Act.SHOW_WORKING if p.budgets.hints_left > 0 else Act.HINT_LIMIT
        return Decision(act, Phase.OBSERVE)
    if not m.first_error:
        if not m.complete:
            return Decision(Act.ACK_STEP, Phase.OBSERVE)
        # After help, an unseen transfer item gives the independent evidence, unless one was
        # answered already, one is open, or the transfer budget is spent. A stopped item leaves
        # the state "issued", so a later completion may get a new one (D20).
        if p.budgets.assistance_so_far == 0 or p.transfer_state == "answered" or p.assessment_open \
                or p.transfers_left <= 0:
            return Decision(Act.ACK_COMPLETE, Phase.OBSERVE)
        if p.region_available and p.transfer_available:
            return Decision(Act.OFFER_TRANSFER, Phase.WAIT_ASSESS, Charge("transfer_issued"), INK_TEXT)
        return Decision(Act.ACK_COMPLETE, Phase.OBSERVE)
    if m.error_class == "arithmetic_slip":
        if p.budgets.hints_left > 0:
            return Decision(Act.RECHECK, Phase.WAIT_MARK, Charge("recheck"), INK)
        return Decision(Act.HINT_LIMIT, Phase.OBSERVE)
    if p.already_diagnosed:
        return _hint(p)
    return Decision(Act.DIAGNOSE, Phase.WAIT_DIAGNOSE, Charge("feedback"), VOICE_TEXT)


def _reply(p: PolicyInput) -> Decision:
    if p.phase is Phase.WAIT_ASSESS:
        act = Act.ASSESS_RESULT if p.assessment_result == "correct" else Act.ASSESS_RETRY
        return Decision(act, Phase.OBSERVE)
    if p.phase is Phase.WAIT_DIAGNOSE:
        step = p.diagnosis
        if step == "refuse_answer":
            return Decision(Act.REFUSE_ANSWER, Phase.WAIT_DIAGNOSE, None, VOICE_TEXT)
        if step == "simpler_probe":
            return Decision(Act.SIMPLER_PROBE, Phase.WAIT_DIAGNOSE, None, VOICE_TEXT)
        if step == "recheck":
            if p.budgets.hints_left > 0:
                return Decision(Act.RECHECK, Phase.WAIT_MARK, Charge("recheck"), INK)
            return Decision(Act.HINT_LIMIT, Phase.OBSERVE)
        # teach_example (and anything else the diagnostic engine returns)
        if p.region_available and p.budgets.examples_left > 0 and p.example_available:
            return Decision(Act.EXAMPLE_START, Phase.WAIT_EXAMPLE_1, Charge("example"), VOICE_TEXT)
        return _hint(p)
    if p.phase is Phase.WAIT_EXAMPLE_1:
        return Decision(Act.EXAMPLE_STEP, Phase.WAIT_EXAMPLE_2, None, VOICE_TEXT)
    if p.phase is Phase.WAIT_EXAMPLE_2:
        return Decision(Act.EXAMPLE_RETURN, Phase.WAIT_MARK, None, INK)
    # OBSERVE and WAIT_MARK have no checkpoint a reply can satisfy; the orchestrator answers
    # stale or wrong_input before deciding, so this row only keeps decide total.
    return Decision(Act.TRY_AGAIN, Phase.OBSERVE)


def decide(p: PolicyInput) -> Decision:
    """One action per turn (chapter 27). Total over every phase and intent."""
    if p.intent == "mark":
        return _mark(p)
    if p.intent == "reply":
        return _reply(p)
    if not p.has_question:
        return Decision(Act.SHOW_WORKING, Phase.OBSERVE)
    if p.assessment_open:
        # Independent submission: no help during the attempt (chapter 27); nothing is charged.
        # The item stays open and its WAIT accepts a mark or a typed answer.
        return Decision(Act.NO_HELP_NOW, Phase.WAIT_ASSESS, None, INK_TEXT)
    if p.intent == "ask" and p.ask_label == "asks_for_answer":
        if p.phase in REPLY_PHASES and p.reask_available:
            return Decision(Act.REFUSE_ANSWER, p.phase, None, VOICE_TEXT)
        return Decision(Act.REFUSE_ANSWER, Phase.WAIT_MARK, None, INK)
    return _hint(p)
