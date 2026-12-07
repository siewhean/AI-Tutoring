"""Algebra engine for one variable linear equations: the SolutionVault.

Everything here is deterministic and exact (fractions, no floats, no eval). The protected
answer is computed in memory for one request and never leaves this module except as a
set of numbers the gate must avoid. Nothing in this module talks to a model.

Supported input: integers, one single letter variable, + - * /, parentheses, implicit
multiplication (3x, 2(x+1)), one equals sign. Products of two variable terms and division
by a variable are refused as nonlinear. Size limits stop pathological input.
"""
from __future__ import annotations

import hashlib
import hmac
from dataclasses import dataclass
from fractions import Fraction

MAX_CHARS = 120
MAX_TOKENS = 80
MAX_DEPTH = 6
MAX_DIGITS = 6

_TRANSLATE = str.maketrans({"−": "-", "–": "-", "—": "-", "×": "*", "·": "*", "÷": "/", "∗": "*"})


class AlgebraError(ValueError):
    """code: unreadable, nonlinear, unsupported, too_long."""

    def __init__(self, code: str, detail: str = "") -> None:
        super().__init__(f"{code}: {detail}" if detail else code)
        self.code = code


@dataclass(frozen=True)
class Lin:
    """a * v + b"""
    a: Fraction
    b: Fraction

    def __add__(self, o: "Lin") -> "Lin":
        return Lin(self.a + o.a, self.b + o.b)

    def __sub__(self, o: "Lin") -> "Lin":
        return Lin(self.a - o.a, self.b - o.b)

    def __neg__(self) -> "Lin":
        return Lin(-self.a, -self.b)

    def scale(self, k: Fraction) -> "Lin":
        return Lin(self.a * k, self.b * k)


@dataclass(frozen=True)
class Equation:
    lhs: Lin
    rhs: Lin
    var: str | None          # None when no variable appears
    literals: frozenset      # every integer literal as written (absolute values)
    has_division: bool
    text: str                # normalised text, safe to echo: it only holds grammar tokens
    side_factors: tuple = (None, None)   # k when a side is exactly k(...) at top level, else None


@dataclass(frozen=True)
class SolutionSet:
    kind: str                # "one", "none", "all"
    value: Fraction | None = None


def _tokens(s: str) -> list[str]:
    out, i = [], 0
    while i < len(s):
        ch = s[i]
        if ch.isdigit():
            j = i
            while j < len(s) and s[j].isdigit():
                j += 1
            if j - i > MAX_DIGITS:
                raise AlgebraError("too_long", "number has too many digits")
            out.append(s[i:j])
            i = j
        elif ch.isascii() and ch.isalpha():
            out.append(ch)
            i += 1
        elif ch in "+-*/()=":
            out.append(ch)
            i += 1
        else:
            raise AlgebraError("unreadable", f"unexpected character {ch!r}")
    if len(out) > MAX_TOKENS:
        raise AlgebraError("too_long", "too many symbols")
    return out


class _Parser:
    def __init__(self, toks: list[str]) -> None:
        self.t = toks
        self.i = 0
        self.var: str | None = None
        self.literals: set[int] = set()
        self.division = False

    def peek(self) -> str | None:
        return self.t[self.i] if self.i < len(self.t) else None

    def take(self) -> str:
        tok = self.peek()
        if tok is None:
            raise AlgebraError("unreadable", "line ends too early")
        self.i += 1
        return tok

    def expr(self, depth: int) -> Lin:
        if depth > MAX_DEPTH:
            raise AlgebraError("too_long", "too deeply nested")
        node = self.term(depth)
        while self.peek() in ("+", "-"):
            op = self.take()
            right = self.term(depth)
            node = node + right if op == "+" else node - right
        return node

    def term(self, depth: int) -> Lin:
        node = self.unary(depth)
        while True:
            nxt = self.peek()
            if nxt == "*":
                self.take()
                node = self._mul(node, self.unary(depth))
            elif nxt == "/":
                self.take()
                den = self.unary(depth)
                if den.a != 0:
                    raise AlgebraError("nonlinear", "division by the variable")
                if den.b == 0:
                    raise AlgebraError("unreadable", "division by zero")
                self.division = True
                node = node.scale(1 / den.b)
            elif nxt is not None and (nxt.isdigit() or nxt.isalpha() or nxt == "("):
                node = self._mul(node, self.unary(depth))  # implicit: 3x, 2(x+1), x(2)
            else:
                return node

    @staticmethod
    def _mul(x: Lin, y: Lin) -> Lin:
        if x.a != 0 and y.a != 0:
            raise AlgebraError("nonlinear", "variable times variable")
        if x.a == 0:
            return y.scale(x.b)
        return x.scale(y.b)

    def unary(self, depth: int) -> Lin:
        if self.peek() == "-":
            self.take()
            return -self.unary(depth)
        if self.peek() == "+":
            self.take()
            return self.unary(depth)
        return self.atom(depth)

    def atom(self, depth: int) -> Lin:
        tok = self.take()
        if tok.isdigit():
            self.literals.add(int(tok))
            return Lin(Fraction(0), Fraction(int(tok)))
        if tok.isalpha():
            if self.var is None:
                self.var = tok
            elif tok != self.var:
                raise AlgebraError("unsupported", "more than one variable")
            return Lin(Fraction(1), Fraction(0))
        if tok == "(":
            node = self.expr(depth + 1)
            if self.take() != ")":
                raise AlgebraError("unreadable", "missing closing bracket")
            return node
        raise AlgebraError("unreadable", f"unexpected {tok!r}")


def _bracket_factor(toks: list[str]) -> int | None:
    """k when the side is exactly k(...) or k*(...) with one bracket closing at the end."""
    if len(toks) < 4 or not toks[0].isdigit():
        return None
    i = 2 if toks[1] == "*" else 1
    if toks[i] != "(" or toks[-1] != ")":
        return None
    depth = 0
    for j in range(i, len(toks)):
        depth += {"(": 1, ")": -1}.get(toks[j], 0)
        if depth == 0 and j != len(toks) - 1:
            return None   # the first bracket closes before the end: k(...) + ...
    k = int(toks[0])
    return k if k not in (0, 1) else None


def parse_equation(text: str) -> Equation:
    if len(text) > MAX_CHARS:
        raise AlgebraError("too_long", "line is too long")
    s = "".join(text.translate(_TRANSLATE).split())
    if s.count("=") != 1:
        raise AlgebraError("unreadable", "a line needs exactly one equals sign")
    toks = _tokens(s)
    left_toks = toks[: toks.index("=")]
    right_toks = toks[toks.index("=") + 1:]
    if not left_toks or not right_toks:
        raise AlgebraError("unreadable", "one side is empty")
    p = _Parser(left_toks)
    lhs = p.expr(0)
    if p.peek() is not None:
        raise AlgebraError("unreadable", f"unexpected {p.peek()!r}")
    q = _Parser(right_toks)
    q.var = p.var
    rhs = q.expr(0)
    if q.peek() is not None:
        raise AlgebraError("unreadable", f"unexpected {q.peek()!r}")
    return Equation(lhs, rhs, q.var or p.var, frozenset(p.literals | q.literals),
                    p.division or q.division, s, (_bracket_factor(left_toks), _bracket_factor(right_toks)))


def solve(eq: Equation) -> SolutionSet:
    d = eq.lhs - eq.rhs
    if d.a != 0:
        return SolutionSet("one", -d.b / d.a)
    return SolutionSet("all" if d.b == 0 else "none")


def check_question(eq: Equation) -> None:
    """The alpha topic: integer coefficients, no division, one solution."""
    if eq.var is None:
        raise AlgebraError("unsupported", "the question has no variable")
    if eq.has_division:
        raise AlgebraError("unsupported", "questions with division are outside this topic")
    if solve(eq).kind != "one":
        raise AlgebraError("unsupported", "the question has no single answer")


def fingerprint(eq: Equation, key: bytes) -> str:
    """Keyed hash of lhs - rhs with a positive variable coefficient, so restating the
    question or submitting a correct intermediate line maps to the same fingerprint."""
    d = eq.lhs - eq.rhs
    if d.a < 0 or (d.a == 0 and d.b < 0):
        d = -d
    canon = f"{d.a.numerator}/{d.a.denominator},{d.b.numerator}/{d.b.denominator}"
    return hmac.new(key, canon.encode(), hashlib.sha256).hexdigest()


def answer_key(eq: Equation, key: bytes) -> str:
    """Keyed hash of the reduced solution. For one variable linear equations two equations are
    equivalent exactly when they share the solution, so every restatement, scaled copy,
    intermediate line and the final line share this key (D09). It keys the oracle counters."""
    v = solve(eq).value
    if v is None:
        raise AlgebraError("unsupported", "no single solution")
    return hmac.new(key, f"{v.numerator}/{v.denominator}".encode(), hashlib.sha256).hexdigest()


def final_value_key(value: Fraction, key: bytes) -> str:
    """Keyed hash of a value the student proposed on a final line, for the distinct final
    values counter. Domain separated from answer_key."""
    return hmac.new(key, f"final:{value.numerator}/{value.denominator}".encode(), hashlib.sha256).hexdigest()


def protected_numbers(question: Equation) -> frozenset[Fraction]:
    """Numbers the tutor must not show: the answer, and every value on the canonical path
    a1 x + b1 = a2 x + b2  ->  (a1 - a2) x = b2 - b1  ->  x = s, except numbers already
    printed in the question (the answer stays protected even then). Signs both ways."""
    a1, b1, a2, b2 = question.lhs.a, question.lhs.b, question.rhs.a, question.rhs.b
    sol = solve(question).value
    path = {a1 - a2, b2 - b1, b1 - b2, a2 - a1}
    # The divide first path (D15): k(...) = c gives (...) = c / k as a natural first step.
    for k, other in zip(question.side_factors, (question.rhs, question.lhs)):
        if k and other.a == 0 and (other.b / k).denominator == 1:
            path.add(other.b / k)
    printed = {Fraction(v) for v in question.literals}
    out = {v for v in path if abs(v) not in printed} | {sol}
    return frozenset(out | {-v for v in out})


# ----------------------------------------------------------------- line checking
@dataclass(frozen=True)
class LineResult:
    index: int               # 0 based index into the student's lines
    status: str              # "valid", "error", "unreadable", "check" (no variable: never an error, never judged)
    error_class: str | None = None
    code: str | None = None
    is_final_form: bool = False   # "v = k" or "k = v" after canonical forms, whatever k is


@dataclass(frozen=True)
class Verdict:
    lines: list[LineResult]
    first_error: int | None  # index of the first wrong or unreadable line
    complete: bool           # last line is "v = s" (or "s = v") with the right s
    error_class: str | None
    has_working: bool = False             # some valid line is neither the question restated nor a final form
    final_values: tuple[Fraction, ...] = ()   # values proposed on judged final form lines (the student's numbers)


def _same_side_forms(l: Equation, lhs: Lin, rhs: Lin) -> bool:
    return (l.lhs == lhs and l.rhs == rhs) or (l.lhs == rhs and l.rhs == lhs)


def _coeffs_match(l: Equation, lhs: Lin, rhs: Lin) -> bool:
    return (l.lhs.a == lhs.a and l.rhs.a == rhs.a) or (l.lhs.a == rhs.a and l.rhs.a == lhs.a)


def _near(got: Fraction, want: Fraction) -> bool:
    """A near miss: within 2, the negative (a sign slip, which also covers a subtraction done
    the wrong way round), or, for numbers of two digits or more, one digit different."""
    if abs(got - want) <= 2 or got == -want:
        return True
    if got.denominator == 1 and want.denominator == 1:
        g, w = str(abs(got.numerator)), str(abs(want.numerator))
        if len(g) == len(w) >= 2 and (got < 0) == (want < 0) and sum(a != b for a, b in zip(g, w)) == 1:
            return True
    return False


def _proportional(x: Lin, y: Lin) -> bool:
    """x = k y for a constant k other than 0 and 1."""
    if y.a == 0 and y.b == 0:
        return False
    k = x.a / y.a if y.a != 0 else x.b / y.b
    return k not in (0, 1) and x == y.scale(k)


def classify_step(prev: Equation, line: Equation) -> tuple[str, str | None]:
    """Name the error between two lines whose solution sets differ (ARCHITECTURE 3.6).
    Returns (error class, code); the code refines the probe (constant_operation)."""
    a1, b1, a2, b2 = prev.lhs.a, prev.lhs.b, prev.rhs.a, prev.rhs.b
    F0 = Fraction(0)
    # 1. A term crossed the equals sign and kept its sign.
    kept_sign = [
        (Lin(a1, F0), Lin(a2, b2 + b1)),            # constant left -> right
        (Lin(a1, b1 + b2), Lin(a2, F0)),            # constant right -> left
        (Lin(a1 + a2, b1), Lin(F0, b2)),            # variable right -> left
        (Lin(F0, b1), Lin(a2 + a1, b2)),            # variable left -> right
        (Lin(a1 - a2, F0), Lin(F0, b2 + b1)),       # both collected, constant kept its sign
        (Lin(F0, b2 + b1), Lin(a1 - a2, F0)),
    ]
    for lhs, rhs in kept_sign:
        if (lhs, rhs) != (prev.lhs, prev.rhs) and _same_side_forms(line, lhs, rhs):
            return "moved_term_kept_sign", None
    # 2. Only one side changed (canonical forms, so tidying a side never counts as a change).
    #    By a term of the line before, or by a factor: an operation done to one side only.
    #    Otherwise the side was rewritten into something of a different value (for example a
    #    bracket expanded wrongly): a rewrite error, not a one sided operation (D06).
    for old_kept, old_changed in ((prev.lhs, prev.rhs), (prev.rhs, prev.lhs)):
        for new_kept, new_changed in ((line.lhs, line.rhs), (line.rhs, line.lhs)):
            if new_kept == old_kept and new_changed != old_changed:
                terms = {Lin(a1, F0), Lin(F0, b1), Lin(a2, F0), Lin(F0, b2)} - {Lin(F0, F0)}
                diff = new_changed - old_changed
                if diff in terms or -diff in terms or _proportional(new_changed, old_changed):
                    return "operation_one_side", None
                return "rewrite_error", None
    # 3. Wrong inverse operation. At the last step a x = c -> x = ?; or a constant combined by
    #    division or multiplication where a subtraction was needed: a x + b = c -> a x = c / b.
    for (la, lb, ra, rb), (na, nb, nra, nrb) in (((a1, b1, a2, b2), (line.lhs.a, line.lhs.b, line.rhs.a, line.rhs.b)),
                                                 ((a2, b2, a1, b1), (line.rhs.a, line.rhs.b, line.lhs.a, line.lhs.b))):
        if ra == 0 and lb == 0 and la not in (0, 1) and na in (0, 1) and nra in (0, 1) and na + nra == 1:
            got = nrb if na == 1 else nb
            if got in (rb - la, rb + la, rb * la, la / rb if rb != 0 else None):
                return "inverse_operation_wrong", None
        if ra == 0 and lb not in (0,) and na == la and nb == 0 and nra == 0:
            if nrb in (rb / lb, rb * lb, lb / rb if rb != 0 else None):
                return "inverse_operation_wrong", "constant_operation"
    # 4. Right operation, a near miss on the arithmetic: the variable coefficients match a
    #    correct next step and every constant that differs is near the right one.
    correct = [
        (Lin(a1, F0), Lin(a2, b2 - b1)),
        (Lin(a1 - a2, b1), Lin(F0, b2)),
        (Lin(a1 - a2, F0), Lin(F0, b2 - b1)),
    ]
    if a1 - a2 != 0:
        correct.append((Lin(Fraction(1), F0), Lin(F0, (b2 - b1) / (a1 - a2))))
    for lhs, rhs in correct:
        for got_l, got_r in ((line.lhs, line.rhs), (line.rhs, line.lhs)):
            if got_l.a == lhs.a and got_r.a == rhs.a:
                pairs = [(got_l.b, lhs.b), (got_r.b, rhs.b)]
                if all(g == w or _near(g, w) for g, w in pairs) and any(g != w for g, w in pairs):
                    return "arithmetic_slip", None
    return "unclassified", None


def _is_final(eq: Equation, value: Fraction) -> bool:
    return (eq.lhs == Lin(Fraction(1), Fraction(0)) and eq.rhs == Lin(Fraction(0), value)) or \
           (eq.rhs == Lin(Fraction(1), Fraction(0)) and eq.lhs == Lin(Fraction(0), value))


def final_form_value(eq: Equation) -> Fraction | None:
    """k when the line reads v = k or k = v in canonical form (x + 0 = 5, 1x = 5, 5 = x ...)."""
    one, zero = Fraction(1), Fraction(0)
    if eq.lhs.a == one and eq.lhs.b == zero and eq.rhs.a == zero:
        return eq.rhs.b
    if eq.rhs.a == one and eq.rhs.b == zero and eq.lhs.a == zero:
        return eq.lhs.b
    return None


def _restates(eq: Equation, question: Equation) -> bool:
    return _same_side_forms(eq, question.lhs, question.rhs)


def check_lines(question: Equation, lines: list[str]) -> Verdict:
    """Check the student's lines in order against the question. The first line whose
    solution set differs from the question's is the error line; later lines are not judged."""
    target = solve(question)
    prev = question
    results: list[LineResult] = []
    first_error, error_class = None, None
    has_working, finals = False, []
    for i, text in enumerate(lines):
        try:
            eq = parse_equation(text)
        except AlgebraError as e:
            results.append(LineResult(i, "unreadable", code=e.code))
            first_error = i
            break
        if eq.var is not None and question.var is not None and eq.var != question.var:
            results.append(LineResult(i, "unreadable", code="unsupported"))
            first_error = i
            break
        if eq.var is None:
            # A substitution check such as 3(5) + 7 = 22: not a step, so never an error and
            # never judged; judging it would make it an oracle (D06).
            results.append(LineResult(i, "check"))
            continue
        final = final_form_value(eq)
        if final is not None and final not in finals:
            finals.append(final)
        if solve(eq) != target:
            # A final line with no working before it is a guess, not a step to diagnose.
            if final is not None and not has_working:
                error_class, code = "final_without_working", None
            else:
                error_class, code = classify_step(prev, eq)
            results.append(LineResult(i, "error", error_class=error_class, code=code, is_final_form=final is not None))
            first_error = i
            break
        results.append(LineResult(i, "valid", is_final_form=final is not None))
        if final is None and not _restates(eq, question):
            has_working = True
        prev = eq
    complete = first_error is None and bool(lines) and _is_final(prev, target.value)
    return Verdict(results, first_error, complete, error_class, has_working, tuple(finals))
