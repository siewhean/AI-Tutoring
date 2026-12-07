"""Distinct example and transfer item generator (ARCHITECTURE 3.9).

Draws a v + b = c (or a v - b = c, when the pack family lists that form) with a whole number
answer, from the family ranges in the content pack, so that no number in it (a, b, c, the
answer, or the value on its path) is protected for the original question, its multiplier and
letter differ from the original's, and it repeats nothing already shown for this question. The
draw is seeded, so a given question key and attempt always give the same item. When no such
item exists it returns None and the policy falls back (D08).
"""
from __future__ import annotations

import hashlib
import random
from dataclasses import dataclass
from fractions import Fraction
from typing import Iterable, Literal

PLUS = "a v + b = c"
MINUS = "a v - b = c"


@dataclass(frozen=True)
class Item:
    a: int
    b: int
    c: int
    solution: int
    var: str
    form: str = PLUS

    @property
    def d(self) -> int:
        """The value on the item's own path: a v = d."""
        return self.c - self.b if self.form == PLUS else self.c + self.b

    def numbers(self) -> set[int]:
        return {self.a, self.b, self.c, self.solution, self.d}

    def as_text(self) -> str:
        sign = "+" if self.form == PLUS else "-"
        return f"{self.a}{self.var} {sign} {self.b} = {self.c}"


class NoDistinctItem(RuntimeError):
    """Kept for callers of the old interface; generate now returns None instead."""


@dataclass(frozen=True)
class ExampleRequest:
    purpose: Literal["example", "transfer"]
    protected: frozenset[Fraction]
    original_numbers: frozenset[int]
    original_var: str
    avoid: tuple[tuple[int, int, int], ...]   # examples and transfer items already shown for this question
    seed: str                                  # question key, purpose and count


def _family(f) -> dict:
    if isinstance(f, dict):
        return f
    return {"a": list(f.a), "b": list(f.b), "solution": list(f.solution), "variables": list(f.variables),
            "forms": list(f.forms)}


def generate(family, req: ExampleRequest | None = None, *, protected: Iterable[Fraction] | None = None,
             original_numbers: Iterable[int] | None = None, avoid: list[dict] | None = None,
             seed: str | None = None, original_var: str | None = None) -> Item | None:
    """generate(family, ExampleRequest) or, as before, generate(family, protected=..., ...)."""
    if req is None:
        req = ExampleRequest("example", frozenset(protected or ()), frozenset(original_numbers or ()),
                             original_var or "x", tuple((x["a"], x["b"], x["c"]) for x in (avoid or [])), seed or "")
    fam = _family(family)
    rng = random.Random(int(hashlib.sha256(req.seed.encode()).hexdigest(), 16))
    lo_a, hi_a = fam["a"]
    lo_b, hi_b = fam["b"]
    lo_s, hi_s = fam["solution"]
    forms = [f for f in fam.get("forms", [PLUS]) if f in (PLUS, MINUS)] or [PLUS]
    variables = [v for v in fam["variables"] if v != req.original_var] or ["y"]
    banned = {abs(int(v)) for v in req.protected if Fraction(v).denominator == 1}
    shown = set(req.avoid)
    for _ in range(500):
        a = rng.randint(lo_a, hi_a)
        b = rng.randint(lo_b, hi_b)
        s = rng.randint(lo_s, hi_s)
        form = rng.choice(forms)
        c = a * s + b if form == PLUS else a * s - b
        if c < 1:
            continue
        item = Item(a, b, c, s, rng.choice(variables), form)
        if {abs(n) for n in item.numbers()} & banned:
            continue
        if a in req.original_numbers or (a, b, c) in shown:
            continue  # a different multiplier keeps the example from mapping onto the original
        return item
    return None
