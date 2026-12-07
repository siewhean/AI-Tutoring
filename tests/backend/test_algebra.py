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


# T09 (D06 part): a line with no variable is a check line, never an error and never judged.
def test_correct_substitution_check_is_not_an_error():
    v = check_lines(Q, ["3x = 15", "x = 5", "3(5) + 7 = 22"])
    assert v.first_error is None and v.complete is True
    assert v.lines[2].status == "check"


def test_wrong_check_line_is_not_judged():
    v = check_lines(Q, ["3x = 15", "3(4) + 7 = 22"])
    assert v.first_error is None and v.complete is False
    assert v.lines[1].status == "check"


@pytest.mark.parametrize("lines,index", [(["x = 1"], 0), (["3x + 7 = 22", "x = 2"], 1), (["5 = x"], None)])
def test_guess_without_working(lines, index):
    v = check_lines(Q, lines)
    if index is None:
        assert v.complete and v.first_error is None
    else:
        assert v.first_error == index and v.error_class == "final_without_working"


def test_guess_after_working_is_a_normal_error():
    assert check_lines(Q, ["3x = 15", "x = 6"]).error_class == "arithmetic_slip"


# T11 (D15): the divide first path of a bracket question is protected too.
def test_bracket_divide_first_path_is_protected():
    p = protected_numbers(parse_equation("2(x + 1) = 10"))
    assert F(5) in p and F(-5) in p
    assert parse_equation("2(x + 1) = 10").side_factors == (2, None)
    assert parse_equation("10 = 3(x - 2)").side_factors == (None, 3)
    assert parse_equation("2(x + 1) + 1 = 11").side_factors == (None, None)
    # a value printed in the question is not added (the answer always stays protected)
    assert F(2) in protected_numbers(parse_equation("3(x + 1) = 6"))
    assert F(3) not in protected_numbers(parse_equation("2(x + 3) = 6"))   # 6 / 2 = 3 is printed


def test_independent_scanner_has_the_divide_first_path():
    from backend.eval.run import protected_independent
    assert 5 in protected_independent("2(x + 1) = 10")


# T18 (D06 rest): the verifier names errors by what the student did.
@pytest.mark.parametrize("question,lines,cls", [
    ("2(x + 1) = 10", ["2x + 1 = 10"], "rewrite_error"),
    ("3(x - 2) = 9", ["3x - 2 = 9"], "rewrite_error"),
    ("2(x + 3) = 14", ["2x + 3 = 14"], "rewrite_error"),
    ("3x + 7 = 22", ["3x = 22 / 7"], "inverse_operation_wrong"),
    ("3x + 7 = 22", ["3x = 22 * 7"], "inverse_operation_wrong"),
    ("3x + 7 = 22", ["x + 7 = 22 / 3"], "unclassified"),
    ("3x + 7 = 22", ["x = 1"], "final_without_working"),
    ("3x + 7 = 22", ["3x = 7 - 22"], "arithmetic_slip"),
    ("3x + 7 = 22", ["3x = 15", "x = 1"], "unclassified"),
    # unchanged by the new rules
    ("3x + 7 = 22", ["3x + 7 = 15"], "operation_one_side"),
    ("5x + 2 = 2x + 11", ["5x + 2 = 11"], "operation_one_side"),
    ("3x + 7 = 22", ["3x + 7 = 22 / 3"], "operation_one_side"),
    ("3x + 7 = 22", ["3x = 14"], "arithmetic_slip"),
    ("3x + 7 = 22", ["3x = 15", "x = 6"], "arithmetic_slip"),
    ("-3x + 5 = 20", ["-3x = 15", "x = 5"], "arithmetic_slip"),
    ("3x + 7 = 22", ["3x = 15", "x = 12"], "inverse_operation_wrong"),
    ("2x - 3 = -7", ["2x = -4", "x = -8"], "inverse_operation_wrong"),
    ("3x + 7 = 22", ["2x = 30"], "unclassified"),
])
def test_error_taxonomy(question, lines, cls):
    assert check_lines(parse_equation(question), lines).error_class == cls


def test_constant_operation_has_its_own_probe_code():
    v = check_lines(Q, ["3x = 22 / 7"])
    assert v.lines[0].code == "constant_operation"


def test_divide_first_path_is_valid():
    assert check_lines(parse_equation("2(x + 3) = 14"), ["x + 3 = 7", "x = 4"]).complete
