"""Subject router (ARCHITECTURE 3.4): pick the adapter for a question, or abstain with a code.

One adapter in the alpha (one variable linear equations). An Unsupported result always
becomes fallback.unsupported; no adapter means no marking.
"""
from __future__ import annotations

from dataclasses import dataclass
from typing import Protocol

from .algebra import AlgebraError, parse_equation
from .curriculum import CurriculumPack, ExampleFamily
from .vault import SolutionVault


@dataclass(frozen=True)
class Unsupported:
    code: str   # nonlinear, unsupported, no_variable, no_single_answer, division, too_long, unreadable


class SubjectAdapter(Protocol):
    adapter_id: str
    concept_id: str

    def open_vault(self, question_text: str, key: bytes) -> SolutionVault | Unsupported: ...

    def example_family(self) -> ExampleFamily: ...


class AlgebraLinearAdapter:
    adapter_id = "algebra-linear"

    def __init__(self, pack: CurriculumPack) -> None:
        self.pack = pack
        self.concept_id = pack.concept.concept_id

    def open_vault(self, question_text: str, key: bytes) -> SolutionVault | Unsupported:
        try:
            eq = parse_equation(question_text)
        except AlgebraError as e:
            return Unsupported(e.code)
        if eq.var is None:
            return Unsupported("no_variable")
        if eq.has_division:
            return Unsupported("division")
        try:
            return SolutionVault(eq, key)
        except AlgebraError:
            return Unsupported("no_single_answer")

    def example_family(self) -> ExampleFamily:
        return self.pack.family()


class SubjectRouter:
    def __init__(self, adapters: list[SubjectAdapter]) -> None:
        self.adapters = list(adapters)

    def route(self, question_text: str, key: bytes) -> SolutionVault | Unsupported:
        last: Unsupported = Unsupported("unsupported")
        for adapter in self.adapters:
            got = adapter.open_vault(question_text, key)
            if isinstance(got, SolutionVault):
                return got
            last = got
        return last
