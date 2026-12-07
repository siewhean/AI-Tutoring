from fractions import Fraction as F

import pytest

from backend.app.algebra import (AlgebraError, check_lines, check_question, fingerprint, parse_equation,
                                 protected_numbers, solve)

KEY = b"test-key"


@pytest.mark.parametrize("text,value", [
    ("3x + 7 = 22", 5), ("3x+7=22", 5), ("7 + 3x = 22", 5), ("22 = 3x + 7", 5),
    ("2(x + 1) = 10", 4), ("5x + 2 = 2x + 11", 3), ("-x = 4", -4), ("x/2 = 3", 6),
    ("4 − x = 1", 3), ("3 × x = 12", 4), ("2x - 3 = -7", -2),
])
def test_solves(text, value):
    assert solve(parse_equation(text)).value == F(value)


@pytest.mark.parametrize("text,code", [
    ("x*x = 4", "nonlinear"), ("2/x = 1", "nonlinear"), ("x + y = 2", "unsupported"),
    ("3x + 7", "unreadable"), ("x = = 2", "unreadable"), ("x = 1/0", "unreadable"),
    ("import os = 1", "unsupported"), ("x = 1234567", "too_long"), ("((((((((x)))))))) = 1", "too_long"),
    ("x = 2; drop", "unreadable"), ("__import__('os') = 1", "unreadable"), ("x" + "+1" * 70 + "=2", "too_long"),
])
def test_refuses(text, code):
    with pytest.raises(AlgebraError) as e:
        parse_equation(text)
    assert e.value.code == code


def test_question_scope():
    check_question(parse_equation("3x + 7 = 22"))
    for bad in ["x/2 = 3", "2x = 2x + 1", "x + 1 = x + 1", "3 = 3"]:
        with pytest.raises(AlgebraError):
            check_question(parse_equation(bad))


def test_fingerprint_survives_restating_and_intermediate_lines():
    fp = fingerprint(parse_equation("3x + 7 = 22"), KEY)
    for same in ["7 + 3x = 22", "22 = 3x + 7", "3x = 15", "3x - 15 = 0", "15 = 3x"]:
        assert fingerprint(parse_equation(same), KEY) == fp, same
    assert fingerprint(parse_equation("3x + 8 = 22"), KEY) != fp
    assert fingerprint(parse_equation("3x + 7 = 22"), b"other") != fp


def test_protected_numbers():
    p = protected_numbers(parse_equation("3x + 7 = 22"))
    assert {F(5), F(15), F(-5), F(-15)} <= p
    assert F(3) not in p and F(7) not in p and F(22) not in p
    # the answer stays protected even when it is printed in the question
    assert F(2) in protected_numbers(parse_equation("2x + 2 = 6"))


Q = parse_equation("3x + 7 = 22")


@pytest.mark.parametrize("lines,first_error,cls,complete", [
    (["3x = 15", "x = 5"], None, None, True),
    (["3x = 22 - 7", "3x = 15", "x = 5"], None, None, True),
    (["3x = 15"], None, None, False),
    (["3x = 22 + 7", "3x = 29"], 0, "moved_term_kept_sign", False),
    (["3x + 7 = 15"], 0, "operation_one_side", False),
    (["3x = 15", "x = 12"], 1, "inverse_operation_wrong", False),
    (["3x = 15", "x = 45"], 1, "inverse_operation_wrong", False),
    (["3x = 16"], 0, "arithmetic_slip", False),
    (["3x = 15", "x = 6"], 1, "arithmetic_slip", False),
    (["2x = 30"], 0, "unclassified", False),
    (["3x = 1S"], 0, None, False),
])
def test_line_checking(lines, first_error, cls, complete):
    v = check_lines(Q, lines)
    assert v.first_error == first_error
    assert v.error_class == cls
    assert v.complete == complete


def test_kept_sign_for_variable_terms():
    q = parse_equation("5x + 2 = 2x + 11")
    assert check_lines(q, ["5x + 2x + 2 = 11"]).error_class == "moved_term_kept_sign"
    assert check_lines(q, ["3x + 2 = 11", "3x = 9", "x = 3"]).complete


def test_kept_sign_when_collecting_both_sides():
    q = parse_equation("5x + 2 = 2x + 11")
    assert check_lines(q, ["3x = 13"]).error_class == "moved_term_kept_sign"
    assert check_lines(parse_equation("6x - 4 = 3x + 11"), ["3x = 7"]).error_class == "moved_term_kept_sign"
