"""Distinct example and transfer item generator.

Draws a x + b = c with a whole number answer, from the family ranges in the content pack,
so that no number in it (a, b, c, the answer, or c - b on its path) is protected for the
original question, its answer differs, and it repeats nothing already shown for this
question. The draw is seeded, so a given fingerprint and attempt always give the same item.
"""
from __future__ import annotations

import hashlib
import random
from dataclasses import dataclass
from fractions import Fraction


@dataclass(frozen=True)
class Item:
    a: int
    b: int
    c: int
    solution: int
    var: str

    @property
    def d(self) -> int:
        return self.c - self.b

    def numbers(self) -> set[int]:
        return {self.a, self.b, self.c, self.solution, self.d}

    def as_text(self) -> str:
        return f"{self.a}{self.var} + {self.b} = {self.c}"


class NoDistinctItem(RuntimeError):
    pass


def generate(family: dict, *, protected: frozenset[Fraction], original_numbers: set[int],
             avoid: list[dict], seed: str, original_var: str) -> Item:
    rng = random.Random(int(hashlib.sha256(seed.encode()).hexdigest(), 16))
    lo_a, hi_a = family["a"]
    lo_b, hi_b = family["b"]
    lo_s, hi_s = family["solution"]
    variables = [v for v in family["variables"] if v != original_var] or ["y"]
    banned = {int(v) for v in protected if v.denominator == 1} | {abs(int(v)) for v in protected if v.denominator == 1}
    shown = {(x["a"], x["b"], x["c"]) for x in avoid}
    for _ in range(500):
        a = rng.randint(lo_a, hi_a)
        b = rng.randint(lo_b, hi_b)
        s = rng.randint(lo_s, hi_s)
        item = Item(a, b, a * s + b, s, rng.choice(variables))
        nums = item.numbers()
        if nums & banned:
            continue
        if a in original_numbers or (a, b, item.c) in shown:
            continue  # a different multiplier keeps the example from mapping onto the original
        return item
    raise NoDistinctItem("no distinct item found in the family ranges")
