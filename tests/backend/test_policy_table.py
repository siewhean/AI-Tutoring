"""T17 (D20 rest): the teaching policy is a pure, total function; one test per table row of
ARCHITECTURE 3.8, plus orchestrator invariants."""
import itertools

import pytest

from backend.app import planner as planner_mod
from backend.app.policy import Act, BudgetView, Decision, MarkFacts, Phase, PolicyInput, decide, hint_rung

from .harness import T, slots

B = BudgetView(hints_left=3, examples_left=2, assistance_so_far=0)
NO_HINTS = BudgetView(hints_left=0, examples_left=2, assistance_so_far=1)
HELPED = BudgetView(hints_left=2, examples_left=1, assistance_so_far=1)


def m(**kw):
    base = dict(has_steps=True, first_error=False, complete=False, error_class=None, oracle="ok")
    base.update(kw)
    return MarkFacts(**base)


ROWS = [
    # (name, input, act, next phase, charge kind or None, wait inputs)
    ("bare_refused", PolicyInput("mark", Phase.WAIT_DIAGNOSE, B, mark=m(complete=True, oracle="bare_limit")),
     Act.SHOW_WORKING, Phase.OBSERVE, None, ()),
    ("final_limit", PolicyInput("mark", Phase.OBSERVE, B, mark=m(first_error=True, oracle="final_limit")),
     Act.FINAL_LIMIT, Phase.OBSERVE, None, ()),
    ("correct_so_far", PolicyInput("mark", Phase.OBSERVE, B, mark=m()), Act.ACK_STEP, Phase.OBSERVE, None, ()),
    ("complete_alone", PolicyInput("mark", Phase.OBSERVE, B, mark=m(complete=True)),
     Act.ACK_COMPLETE, Phase.OBSERVE, None, ()),
    ("complete_after_help", PolicyInput("mark", Phase.OBSERVE, HELPED, mark=m(complete=True), region_available=True,
                                        transfer_available=True),
     Act.OFFER_TRANSFER, Phase.WAIT_ASSESS, "transfer_issued", ("ink", "text")),
    ("complete_after_help_no_region", PolicyInput("mark", Phase.OBSERVE, HELPED, mark=m(complete=True),
                                                  transfer_available=True),
     Act.ACK_COMPLETE, Phase.OBSERVE, None, ()),
    ("complete_after_transfer_answered", PolicyInput("mark", Phase.OBSERVE, HELPED, mark=m(complete=True),
                                                     region_available=True, transfer_available=True,
                                                     transfer_state="answered"),
     Act.ACK_COMPLETE, Phase.OBSERVE, None, ()),
    ("slip", PolicyInput("mark", Phase.OBSERVE, B, mark=m(first_error=True, error_class="arithmetic_slip")),
     Act.RECHECK, Phase.WAIT_MARK, "recheck", ("ink",)),
    ("slip_no_hints", PolicyInput("mark", Phase.OBSERVE, NO_HINTS, mark=m(first_error=True, error_class="arithmetic_slip")),
     Act.HINT_LIMIT, Phase.OBSERVE, None, ()),
    ("guess", PolicyInput("mark", Phase.OBSERVE, B, mark=m(has_steps=False, first_error=True,
                                                           error_class="final_without_working")),
     Act.SHOW_WORKING, Phase.OBSERVE, None, ()),
    ("other_error", PolicyInput("mark", Phase.OBSERVE, B, mark=m(first_error=True, error_class="moved_term_kept_sign")),
     Act.DIAGNOSE, Phase.WAIT_DIAGNOSE, "feedback", ("voice", "text")),
    ("other_error_repeat", PolicyInput("mark", Phase.OBSERVE, HELPED,
                                       mark=m(first_error=True, error_class="moved_term_kept_sign"),
                                       already_diagnosed=True),
     Act.CONCEPT_HINT, Phase.WAIT_MARK, "hint", ("ink",)),
    ("example", PolicyInput("reply", Phase.WAIT_DIAGNOSE, B, diagnosis="teach_example", region_available=True,
                            example_available=True),
     Act.EXAMPLE_START, Phase.WAIT_EXAMPLE_1, "example", ("voice", "text")),
    ("example_impossible", PolicyInput("reply", Phase.WAIT_DIAGNOSE, B, diagnosis="teach_example"),
     Act.CONCEPT_HINT, Phase.WAIT_MARK, "hint", ("ink",)),
    ("simpler", PolicyInput("reply", Phase.WAIT_DIAGNOSE, B, diagnosis="simpler_probe"),
     Act.SIMPLER_PROBE, Phase.WAIT_DIAGNOSE, None, ("voice", "text")),
    ("recheck_reply", PolicyInput("reply", Phase.WAIT_DIAGNOSE, B, diagnosis="recheck"),
     Act.RECHECK, Phase.WAIT_MARK, "recheck", ("ink",)),
    ("refuse_in_diagnose", PolicyInput("reply", Phase.WAIT_DIAGNOSE, B, diagnosis="refuse_answer"),
     Act.REFUSE_ANSWER, Phase.WAIT_DIAGNOSE, None, ("voice", "text")),
    ("example_step", PolicyInput("reply", Phase.WAIT_EXAMPLE_1, B), Act.EXAMPLE_STEP, Phase.WAIT_EXAMPLE_2, None,
     ("voice", "text")),
    ("example_return", PolicyInput("reply", Phase.WAIT_EXAMPLE_2, B), Act.EXAMPLE_RETURN, Phase.WAIT_MARK, None,
     ("ink",)),
    ("help_during_item", PolicyInput("hint", Phase.WAIT_ASSESS, B, assessment_open=True),
     Act.NO_HELP_NOW, Phase.WAIT_ASSESS, None, ("ink", "text")),
    ("ask_during_item", PolicyInput("ask", Phase.OBSERVE, B, ask_label="asks_for_answer", assessment_open=True),
     Act.NO_HELP_NOW, Phase.WAIT_ASSESS, None, ("ink", "text")),
    ("item_typed", PolicyInput("reply", Phase.WAIT_ASSESS, B, assessment_result="correct"),
     Act.ASSESS_RESULT, Phase.OBSERVE, None, ()),
    ("item_marked_wrong", PolicyInput("mark", Phase.OBSERVE, B, mark=m(first_error=True), assessment_result="incorrect"),
     Act.ASSESS_RETRY, Phase.OBSERVE, None, ()),
    ("hint", PolicyInput("hint", Phase.OBSERVE, B), Act.CONCEPT_HINT, Phase.WAIT_MARK, "hint", ("ink",)),
    ("hint_limit", PolicyInput("hint", Phase.OBSERVE, NO_HINTS), Act.HINT_LIMIT, Phase.OBSERVE, None, ()),
    ("ask_answer_in_example", PolicyInput("ask", Phase.WAIT_EXAMPLE_1, B, ask_label="asks_for_answer",
                                          reask_available=True),
     Act.REFUSE_ANSWER, Phase.WAIT_EXAMPLE_1, None, ("voice", "text")),
    ("ask_answer_observing", PolicyInput("ask", Phase.OBSERVE, B, ask_label="asks_for_answer"),
     Act.REFUSE_ANSWER, Phase.WAIT_MARK, None, ("ink",)),
    ("ask_other", PolicyInput("ask", Phase.OBSERVE, B, ask_label="unclear"), Act.CONCEPT_HINT, Phase.WAIT_MARK, "hint",
     ("ink",)),
    ("no_question", PolicyInput("hint", Phase.OBSERVE, B, has_question=False), Act.SHOW_WORKING, Phase.OBSERVE, None, ()),
]


@pytest.mark.parametrize("name,p,act,phase,charge,waits", ROWS, ids=[r[0] for r in ROWS])
def test_row(name, p, act, phase, charge, waits):
    d = decide(p)
    assert (d.act, d.next_phase, d.charge.kind if d.charge else None, d.wait_inputs) == (act, phase, charge, waits)


def _all_inputs():
    marks = [None, m(), m(complete=True), m(first_error=True, error_class="arithmetic_slip"),
             m(first_error=True, error_class="unclassified"), m(oracle="bare_limit"), m(oracle="final_limit"),
             m(has_steps=False, first_error=True, error_class="final_without_working")]
    for intent, phase, budget, mk, diag, label, flags in itertools.product(
            ["mark", "reply", "hint", "ask"], list(Phase), [B, NO_HINTS, HELPED], marks,
            [None, "teach_example", "simpler_probe", "recheck", "refuse_answer"],
            [None, "asks_for_answer", "unclear"], range(16)):
        yield PolicyInput(intent, phase, budget, mark=mk, diagnosis=diag, ask_label=label,
                          region_available=bool(flags & 1), example_available=bool(flags & 2),
                          transfer_available=bool(flags & 4), assessment_open=bool(flags & 8),
                          reask_available=bool(flags & 2))


def test_decide_is_total_and_keeps_wait_rules():
    n = 0
    for p in _all_inputs():
        d = decide(p)
        n += 1
        assert isinstance(d, Decision) and isinstance(d.act, Act)
        if d.next_phase in (Phase.WAIT_DIAGNOSE, Phase.WAIT_EXAMPLE_1, Phase.WAIT_EXAMPLE_2):
            assert set(d.wait_inputs) & {"voice", "text"} and "ink" not in d.wait_inputs, (p, d)
        if d.next_phase is Phase.WAIT_MARK:
            assert d.wait_inputs == ("ink",), (p, d)
        if d.charge is not None:
            assert d.wait_inputs, (p, d)   # a charged act is a delivered teaching group
    assert n > 10000


def test_new_question_clears_hypothesis_example_and_error_line(tmp_path):
    t = T(tmp_path)
    t.send("mark", ["3x + 7 = 22", "3x + 7 = 15"])          # operation_one_side
    t.send("reply", reply="I only changed one side")
    s = t.app.state.sessions[t.sid]
    assert s.hypothesis is not None and s.example is not None and s.error_class == "operation_one_side"
    t.send("mark", ["5x + 2 = 17", "5x = 15"])              # a new question
    assert s.hypothesis is None and s.example is None and s.error_label is None and s.error_class is None
    status, body = t.send("hint")
    assert slots(body["envelope"]) == ["hint.inverse_operation"]   # not the old question's hint.balance


def test_planner_fault_is_a_fallback(tmp_path, monkeypatch):
    t = T(tmp_path)

    def broken(self, act, facts):
        raise RuntimeError("planner bug")

    monkeypatch.setattr(planner_mod.Planner, "compile", broken)
    status, body = t.send("mark", ["3x + 7 = 22", "3x = 22 + 7"], typed=True)
    monkeypatch.undo()
    assert status == 200 and slots(body["envelope"]) == ["fallback.try_again"]


# ---------------------------------------------------------------- hint ladder (ARCHITECTURE 3.8)

@pytest.mark.parametrize("given,rung", [(0, 1), (1, 2), (2, 3), (3, 3), (7, 3), (-1, 1)])
def test_hint_rung_from_hints_given(given, rung):
    assert hint_rung(given) == rung


@pytest.mark.parametrize("intent,phase,extra", [
    ("hint", Phase.OBSERVE, {}),
    ("ask", Phase.WAIT_MARK, {"ask_label": "unclear"}),
    ("reply", Phase.WAIT_DIAGNOSE, {"diagnosis": "teach_example"}),   # no region: a hint instead
])
@pytest.mark.parametrize("given", [0, 1, 2])
def test_every_concept_hint_carries_its_rung(intent, phase, extra, given):
    d = decide(PolicyInput(intent, phase, BudgetView(3, 0, given, hints_given=given), **extra))
    assert d.act is Act.CONCEPT_HINT and d.hint_rung == given + 1


def test_only_concept_hints_carry_a_rung():
    for p in _all_inputs():
        d = decide(p)
        assert (d.hint_rung is not None) == (d.act is Act.CONCEPT_HINT), (p, d)


def _hint_card(t):
    status, body = t.send("hint")
    assert status == 200
    env = body["envelope"]
    return env["purpose"], [(a["type"], a["card"]["slot"]) for a in env["actions"] if "card" in a]


def test_ladder_climbs_one_rung_per_hint_then_stops(tmp_path):
    t = T(tmp_path)
    t.send("mark", ["5x + 2 = 17", "5x = 17 + 2"])           # moved_term_kept_sign: hint.inverse_operation
    assert _hint_card(t) == ("hint", [("SPEAK", "hint.inverse_operation")])     # rung 1, error class
    assert _hint_card(t) == ("hint", [("SPEAK", "hint.balance")])               # rung 2, general balance
    assert _hint_card(t) == ("hint", [("WRITE", "hint.concept_note")])          # rung 3, concept note
    assert _hint_card(t) == ("fallback", [("SPEAK", "hint.limit")])


def test_rung_two_differs_when_the_error_hint_is_the_balance_hint(tmp_path):
    t = T(tmp_path)
    t.send("mark", ["3x + 7 = 22", "3x + 7 = 15"])           # operation_one_side: hint.balance
    assert _hint_card(t)[1] == [("SPEAK", "hint.balance")]
    assert _hint_card(t)[1] == [("SPEAK", "hint.inverse_operation")]
    assert _hint_card(t)[1] == [("WRITE", "hint.concept_note")]


def test_rung_three_is_spoken_when_no_region_is_offered(tmp_path):
    t = T(tmp_path)
    t.send("mark", ["5x + 2 = 17", "5x = 17 + 2"])
    t.send("hint")
    t.send("hint")
    status, body = t.send("hint", regions=False)
    assert [(a["type"], a["card"]["slot"]) for a in body["envelope"]["actions"] if "card" in a] == \
        [("SPEAK", "hint.concept_note")]


def test_ladder_survives_a_new_session(tmp_path):
    t = T(tmp_path)
    t.send("mark", ["5x + 2 = 17", "5x = 17 + 2"])
    assert _hint_card(t)[1] == [("SPEAK", "hint.inverse_operation")]
    t.new_session()
    t.send("mark", ["5x + 2 = 17", "5x = 17 + 2"])           # the same question, a new session
    assert _hint_card(t)[1] == [("SPEAK", "hint.balance")]       # rung 2, not back to rung 1
    assert _hint_card(t)[1] == [("WRITE", "hint.concept_note")]
    assert _hint_card(t)[0] == "fallback"                        # the budget is shared across sessions


def test_recheck_spends_the_budget_but_not_a_rung(tmp_path):
    t = T(tmp_path)
    t.send("mark", ["3x + 7 = 22", "3x = 16"])                # arithmetic_slip: a recheck (budget 1 of 3)
    assert _hint_card(t)[1] == [("SPEAK", "hint.inverse_operation")]   # still rung 1
    assert _hint_card(t)[1] == [("SPEAK", "hint.balance")]
    assert _hint_card(t)[0] == "fallback"


def test_ladder_starts_again_for_a_new_question(tmp_path):
    t = T(tmp_path)
    t.send("mark", ["5x + 2 = 17", "5x = 17 + 2"])
    t.send("hint")
    t.send("hint")
    t.send("mark", ["4x + 1 = 33", "4x = 33 + 1"])
    assert _hint_card(t)[1] == [("SPEAK", "hint.inverse_operation")]
