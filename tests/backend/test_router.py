"""T13: the subject router abstains with a code for every refusal."""
from pathlib import Path

import pytest

from backend.app.content import Pack
from backend.app.curriculum import CurriculumPack
from backend.app.router import AlgebraLinearAdapter, SubjectRouter, Unsupported
from backend.app.vault import SolutionVault

ROOT = Path(__file__).resolve().parents[2]
PACK = CurriculumPack(Pack.load(ROOT / "content" / "packs" / "algebra-linear-v1" / "pack.json"))
ROUTER = SubjectRouter([AlgebraLinearAdapter(PACK)])
KEY = b"k" * 32


@pytest.mark.parametrize("text,code", [
    ("x*x = 4", "nonlinear"), ("2/x = 1", "nonlinear"), ("x + y = 2", "unsupported"),
    ("3x + 7", "unreadable"), ("x = = 2", "unreadable"), ("x = 1/0", "unreadable"),
    ("import os = 1", "unsupported"), ("x = 1234567", "too_long"), ("((((((((x)))))))) = 1", "too_long"),
    ("x = 2; drop", "unreadable"), ("__import__('os') = 1", "unreadable"), ("x" + "+1" * 70 + "=2", "too_long"),
    ("x/2 = 3", "division"), ("2x = 2x + 1", "no_single_answer"), ("x + 1 = x + 1", "no_single_answer"),
    ("3 = 3", "no_variable"),
])
def test_refusals(text, code):
    assert ROUTER.route(text, KEY) == Unsupported(code)


def test_opens_a_vault():
    v = ROUTER.route("3x + 7 = 22", KEY)
    assert isinstance(v, SolutionVault) and v.variable == "x"
    assert AlgebraLinearAdapter(PACK).concept_id == PACK.concept.concept_id
