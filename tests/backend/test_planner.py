"""T14: the teaching planner compiles every Act into a valid group of card references."""
import dataclasses
import typing
from pathlib import Path

import pytest

from backend.app.content import Pack
from backend.app.curriculum import CurriculumPack
from backend.app.examples import Item
from backend.app.planner import EnvelopeHead, Planner, SafeFacts
from backend.app.policy import Act
from contracts.validate import validate_envelope

ROOT = Path(__file__).resolve().parents[2]
PACK = Pack.load(ROOT / "content" / "packs" / "algebra-linear-v1" / "pack.json")
PLANNER = Planner(CurriculumPack(PACK))
ITEM = Item(2, 4, 12, 4, "y")
FACTS = SafeFacts(variable="x", question_object="qr-1", error_target="line-b", error_line_no=2,
                  last_target="line-b", region="rgn-ex-1", item=ITEM, probe_slot="probe.why_operation",
                  hint_slot="hint.balance")
CTX = {"page_id": "p1", "page_revision": 12, "cancel_epoch": 0, "pack_sha256": PACK.sha256,
       "objects": {"qr-1": {"kind": "question_region", "created_rev": 0, "invalidated_rev": None},
                   "line-b": {"kind": "line", "created_rev": 10, "invalidated_rev": None},
                   "rgn-ex-1": {"kind": "example_region", "created_rev": 12, "invalidated_rev": None}},
       "cards": PACK.cards_ctx()}
HEAD = EnvelopeHead("s-1", "turn-1", "p1", 12, 0, PACK.sha256, "fake-1", "high")

# act -> (facts override, purpose, action types, slots)
TABLE = {
    Act.UNSUPPORTED: ({}, "fallback", ["SPEAK"], ["fallback.unsupported"]),
    Act.SHOW_WORKING: ({}, "fallback", ["SPEAK"], ["mark.show_working"]),
    Act.FINAL_LIMIT: ({}, "fallback", ["SPEAK"], ["mark.final_limit"]),
    Act.TRY_AGAIN: ({}, "fallback", ["SPEAK"], ["fallback.try_again"]),
    Act.HINT_LIMIT: ({}, "fallback", ["SPEAK"], ["hint.limit"]),
    Act.ASSESS_RETRY: ({}, "fallback", ["SPEAK"], ["assess.result_retry"]),
    Act.ACK_STEP: ({}, "acknowledge", ["HIGHLIGHT", "SPEAK"], ["ack.correct_step"]),
    Act.ACK_COMPLETE: ({}, "acknowledge", ["HIGHLIGHT", "SPEAK"], ["ack.complete"]),
    Act.OFFER_TRANSFER: ({}, "assessment", ["SPEAK", "EQUATION", "WAIT"], ["ack.complete", "assess.transfer"]),
    Act.NO_HELP_NOW: ({}, "assessment", ["SPEAK", "WAIT"], ["assess.no_help"]),
    Act.ASSESS_RESULT: ({}, "acknowledge", ["SPEAK"], ["assess.result_correct"]),
    Act.DIAGNOSE: ({}, "diagnose", ["POINT", "CIRCLE", "ASK", "WAIT"], ["probe.why_operation"]),
    Act.SIMPLER_PROBE: ({"probe_slot": "probe.simpler"}, "diagnose", ["POINT", "ASK", "WAIT"], ["probe.simpler"]),
    Act.RECHECK: ({}, "hint", ["POINT", "SPEAK", "WAIT"], ["hint.recheck_arithmetic"]),
    Act.CONCEPT_HINT: ({}, "hint", ["POINT", "SPEAK", "WAIT"], ["hint.balance"]),
    Act.REFUSE_ANSWER: ({}, "hint", ["SPEAK", "WAIT"], ["ask.no_answer"]),
    Act.EXAMPLE_START: ({}, "example", ["EQUATION", "DRAW", "SPEAK", "ASK", "WAIT"],
                        ["example.equation", "example.balance", "example.balance_intro", "example.step_subtract"]),
    Act.EXAMPLE_STEP: ({}, "example", ["DRAW", "SPEAK", "ASK", "WAIT"],
                       ["example.balance_step", "example.step_result", "example.solve_divide"]),
    Act.EXAMPLE_RETURN: ({}, "return", ["DRAW", "SPEAK", "RETURN_TO_ORIGINAL", "POINT", "SPEAK", "WAIT"],
                         ["example.final_balance", "example.final", "return.try_original"]),
}


def test_table_covers_every_act():
    assert set(TABLE) == set(Act)


@pytest.mark.parametrize("act", list(Act))
def test_compile(act):
    override, purpose, types, slots = TABLE[act]
    draft = PLANNER.compile(act, dataclasses.replace(FACTS, **override))
    env = PLANNER.finish(draft, HEAD, "cp-1" if draft.wait_inputs else None, "gd-1", "gate-0.1")
    assert env["purpose"] == purpose
    assert [a["type"] for a in env["actions"]] == types
    assert [a["card"]["slot"] for a in env["actions"] if "card" in a] == slots
    validate_envelope(env, CTX)
    waits = [a for a in env["actions"] if a["type"] == "WAIT"]
    if waits:
        after_ask = len(env["actions"]) > 1 and env["actions"][-2]["type"] == "ASK"
        assert set(waits[0]["accepted_inputs"]) <= ({"voice", "text"} if after_ask else {"ink", "text"})


def test_refusal_repeats_an_open_question():
    probe = PACK.ref("probe.why_operation", line=2)
    env = PLANNER.finish(PLANNER.compile(Act.REFUSE_ANSWER, dataclasses.replace(FACTS, reask=probe)), HEAD, "cp-1",
                         "gd-1", "gate-0.1")
    assert [a["type"] for a in env["actions"]] == ["SPEAK", "ASK", "WAIT"]
    assert env["actions"][-1]["accepted_inputs"] == ["voice", "text"]
    validate_envelope(env, CTX)


def test_safe_facts_hold_no_solution():
    hints = typing.get_type_hints(SafeFacts)
    for name, tp in hints.items():
        text = str(tp)
        for banned in ("Fraction", "Equation", "SolutionVault", "ProtectedSet", "Verdict"):
            assert banned not in text, (name, text)


# The hint ladder (ARCHITECTURE 3.8): error class hint, general balance hint, concept note.
LADDER = [
    # (error class hint, rung, region, action types, slot)
    ("hint.inverse_operation", 1, "rgn-ex-1", ["POINT", "SPEAK", "WAIT"], "hint.inverse_operation"),
    ("hint.inverse_operation", 2, "rgn-ex-1", ["POINT", "SPEAK", "WAIT"], "hint.balance"),
    ("hint.inverse_operation", 3, "rgn-ex-1", ["POINT", "WRITE", "WAIT"], "hint.concept_note"),
    ("hint.balance", 1, "rgn-ex-1", ["POINT", "SPEAK", "WAIT"], "hint.balance"),
    ("hint.balance", 2, "rgn-ex-1", ["POINT", "SPEAK", "WAIT"], "hint.inverse_operation"),
    ("hint.rewrite", 2, None, ["POINT", "SPEAK", "WAIT"], "hint.balance"),
    ("hint.rewrite", 3, None, ["POINT", "SPEAK", "WAIT"], "hint.concept_note"),
    (None, 1, None, ["POINT", "SPEAK", "WAIT"], "hint.inverse_operation"),
]


@pytest.mark.parametrize("error_hint,rung,region,types,slot", LADDER)
def test_hint_ladder_rungs(error_hint, rung, region, types, slot):
    f = dataclasses.replace(FACTS, hint_slot=error_hint, hint_rung=rung, region=region)
    env = PLANNER.finish(PLANNER.compile(Act.CONCEPT_HINT, f), HEAD, "cp-1", "gd-1", "gate-0.1")
    assert [a["type"] for a in env["actions"]] == types
    assert [a["card"]["slot"] for a in env["actions"] if "card" in a] == [slot]
    assert env["actions"][-1]["accepted_inputs"] == ["ink"]
    validate_envelope(env, CTX)
    if "WRITE" in types:
        assert env["actions"][1]["placement"] == "concept_note" and env["actions"][1]["region_id"] == region


@pytest.mark.parametrize("error_hint", ["hint.inverse_operation", "hint.balance", "hint.rewrite", None])
def test_every_rung_is_a_different_card_without_params(error_hint):
    cards = [Planner.hint_ladder_slot(error_hint, r) for r in (1, 2, 3)]
    assert len(set(cards)) == 3
    for slot in cards:
        assert CurriculumPack(PACK).param_types(slot) == {}
