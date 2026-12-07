"""SolutionVault (ARCHITECTURE 3.5): the private solver for one question.

Memory only, never serialised. It holds the parsed question and computes the solution inside
its own methods; no attribute holds the solution and no method returns it. Other engines get
keys (HMACs), verdicts and, for the gate and the example generator only, a ProtectedSet.
Static rule (tests/backend/test_vault.py): outside this module and algebra.py, no module of
backend/app calls algebra.solve.
"""
from __future__ import annotations

from dataclasses import dataclass
from fractions import Fraction

from . import algebra
from .algebra import Equation, Verdict


@dataclass(frozen=True)
class ProtectedSet:
    values: frozenset[Fraction]           # answer, canonical path, divide first path; both signs
    printed: frozenset[int]               # integers printed in the question

    def banned_ints(self, student_numbers: frozenset[int] = frozenset()) -> frozenset[int]:
        return frozenset(int(v) for v in self.values if v.denominator == 1) - frozenset(student_numbers)


class SolutionVault:
    """No attribute or method returns the solution value."""

    __slots__ = ("_q", "_key", "question_key", "answer_key", "variable", "printed")

    def __init__(self, question: Equation, key: bytes) -> None:
        algebra.check_question(question)
        self._q = question
        self._key = key
        self.question_key = algebra.fingerprint(question, key)
        self.answer_key = algebra.answer_key(question, key)
        self.variable: str = question.var
        self.printed: frozenset[int] = frozenset(int(v) for v in question.literals)

    @classmethod
    def open(cls, text: str, key: bytes) -> "SolutionVault":
        """Raises algebra.AlgebraError when the text does not parse or is out of the topic."""
        return cls(algebra.parse_equation(text), key)

    def check(self, lines: list[str]) -> Verdict:
        return algebra.check_lines(self._q, lines)

    def protected(self) -> ProtectedSet:
        """Only the gate and the example generator call this."""
        return ProtectedSet(algebra.protected_numbers(self._q), self.printed)

    def same_question(self, question_key: str) -> bool:
        return question_key == self.question_key

    def final_value_key(self, value: Fraction) -> str:
        return algebra.final_value_key(value, self._key)

    def answer_is_integer(self) -> bool:
        v = algebra.solve(self._q).value
        return v is not None and v.denominator == 1

    def solves_same_as(self, other: "SolutionVault") -> bool:
        return other.answer_key == self.answer_key
