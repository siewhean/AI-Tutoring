"""D01: clarify candidates are model readings; they leave the server only through the gate."""
from fractions import Fraction as F

from backend.app import gate
from backend.app.algebra import parse_equation, protected_numbers

from .harness import T


def test_clarify_hides_answer(tmp_path):
    t = T(tmp_path)
    status, body = t.send("mark", ["3x + 7 = 22", "3x = 15", ("x = 6", "x = 5")])
    assert status == 422 and body["error"] == "clarify"
    assert body["lines"][0]["label"] == "L3"
    assert body["lines"][0]["candidates"] == []


def test_clarify_hides_path_number(tmp_path):
    t = T(tmp_path)
    status, body = t.send("mark", ["3x + 7 = 22", ("3x = 16", "3x = 15")])
    assert status == 422 and body["lines"][0]["label"] == "L2"
    assert body["lines"][0]["candidates"] == []


def test_clarify_keeps_harmless_candidates(tmp_path):
    t = T(tmp_path)
    status, body = t.send("mark", ["3x + 7 = 22", ("3x = 14", "3x = 41")])
    assert status == 422
    assert body["lines"][0]["candidates"] == ["3x=14", "3x=41"]


def test_question_line_candidates_kept(tmp_path):
    t = T(tmp_path)
    status, body = t.send("mark", [("3x + 7 = 22", "3x + 1 = 22"), "3x = 15"])
    assert status == 422 and body["lines"][0]["label"] == "L1"
    assert body["lines"][0]["candidates"] == ["3x+7=22", "3x+1=22"]


def test_question_line_after_a_question_uses_its_protected_set(tmp_path):
    t = T(tmp_path)
    assert t.send("mark", ["3x + 7 = 22", "3x = 15"])[0] == 200
    status, body = t.send("mark", [("x = 5", "x = 6"), "3x = 15"])
    assert status == 422 and body["lines"][0]["candidates"] == []


def test_filter_clarify_unit():
    q = parse_equation("3x + 7 = 22")
    prot = protected_numbers(q)
    lines = [{"label": "L3", "candidates": ["x=-5", "x=6"], "problem": "unsure"}]
    assert gate.filter_clarify(lines, prot, frozenset({3, 7, 22}), frozenset())[0]["candidates"] == []
    # a number the student agreed to elsewhere in this request is theirs
    out = gate.filter_clarify([{"label": "L3", "candidates": ["3x=15", "3x=16"], "problem": "unsure"}], prot,
                              frozenset({3, 7, 22}), frozenset({15}))
    assert out[0]["candidates"] == ["3x=15", "3x=16"]
    assert gate.filter_clarify(lines, None, frozenset(), frozenset()) == lines
    assert F(5) in prot
