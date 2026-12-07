"""D02: the tutor must not become an answer oracle. Bare checks and distinct final values are
capped per answer key, so rewriting the final line or scaling the question does not help."""
import pytest

from backend.app.algebra import check_lines, parse_equation

from .harness import T, slots

Q = "3x + 7 = 22"


def mark(t, lines):
    status, body = t.send("mark", [Q] + lines, typed=True)
    assert status == 200, body
    return body


@pytest.mark.parametrize("lines", [
    ["x = +5"], ["x + 0 = 5"], ["1x = 5"], ["+x = 5"], ["5 = x"], ["x = 5", "x = 5"], ["3x + 7 = 22", "x = 5"],
])
def test_bare_forms(tmp_path, lines):
    v = check_lines(parse_equation(Q), lines)
    assert not v.has_working and any(r.is_final_form for r in v.lines)
    t = T(tmp_path)
    mark(t, ["x = 1"])
    mark(t, ["x = 2"])
    body = mark(t, lines)
    assert body["envelope"]["purpose"] == "fallback" and slots(body["envelope"]) == ["mark.show_working"]
    assert "verdict" not in body


def test_final_value_cap(tmp_path):
    t = T(tmp_path)
    for k in (1, 2, 3, 4):
        body = mark(t, ["3x = 22 - 7", f"x = {k}"])
        assert slots(body["envelope"]) not in (["mark.final_limit"], ["mark.show_working"]), k
    body = mark(t, ["3x = 22 - 7", "x = 6"])
    assert slots(body["envelope"]) == ["mark.final_limit"] and "verdict" not in body
    body = mark(t, ["3x = 22 - 7", "x = 2"])
    assert slots(body["envelope"]) != ["mark.final_limit"]


def test_caps_shared_by_scaled_question(tmp_path):
    t = T(tmp_path)
    mark(t, ["x = 4"])
    mark(t, ["x = 4"])
    status, body = t.send("mark", ["6x + 14 = 44", "x = 4"], typed=True)
    assert slots(body["envelope"]) == ["mark.show_working"]


def test_full_working_is_never_capped(tmp_path):
    t = T(tmp_path)
    body = mark(t, ["3x = 15", "x = 5"])
    assert body["envelope"]["purpose"] == "acknowledge" and "ack.complete" in slots(body["envelope"])


def test_working_is_not_bare():
    v = check_lines(parse_equation(Q), ["3x = 15", "x = 5"])
    assert v.has_working and v.final_values == (5,)
    v = check_lines(parse_equation(Q), ["3x = 16", "x = 5"])
    assert not v.has_working and v.final_values == ()
