"""T19: the example generator returns a result, never raises; forms are separate."""
from pathlib import Path

from backend.app import examples
from backend.app.content import Pack
from backend.app.curriculum import CurriculumPack, ExampleFamily
from backend.app.vault import SolutionVault

ROOT = Path(__file__).resolve().parents[2]
CP = CurriculumPack(Pack.load(ROOT / "content" / "packs" / "algebra-linear-v1" / "pack.json"))
KEY = b"k" * 32


def _req(text, seed="s", avoid=()):
    v = SolutionVault.open(text, KEY)
    return examples.ExampleRequest("example", v.protected().values, v.printed, v.variable, tuple(avoid), seed)


def test_exhaustion_returns_none():
    req = _req("2x + 3x + 4x + 5x + 6x + 7x + 8x + 9x = 88")
    assert examples.generate(CP.family(), req) is None


def test_same_seed_same_item():
    a = examples.generate(CP.family(), _req("3x + 7 = 22", "seed-1"))
    b = examples.generate(CP.family(), _req("3x + 7 = 22", "seed-1"))
    assert a == b and a is not None


def test_subtraction_form_obeys_distinctness():
    fam = ExampleFamily("t", (2, 9), (1, 20), (1, 12), ("y", "n", "k", "m"), (examples.MINUS,))
    v = SolutionVault.open("3x + 7 = 22", KEY)
    banned = {abs(int(n)) for n in v.protected().values if n.denominator == 1}
    shown = []
    for k in range(5):
        item = examples.generate(fam, _req("3x + 7 = 22", f"m{k}", shown))
        assert item.form == examples.MINUS and item.c == item.a * item.solution - item.b and item.c >= 1
        assert not ({abs(n) for n in item.numbers()} & banned)
        assert item.a != 3 and item.var != "x" and (item.a, item.b, item.c) not in shown
        assert SolutionVault.open(item.as_text(), KEY).answer_is_integer()
        shown.append((item.a, item.b, item.c))


def test_pack_family_lists_only_the_reviewed_form():
    assert CP.family().forms == (examples.PLUS,)
