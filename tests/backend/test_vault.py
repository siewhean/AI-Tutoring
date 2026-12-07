"""T13: the SolutionVault boundary."""
import ast
import inspect
from fractions import Fraction
from pathlib import Path

from backend.app.algebra import parse_equation
from backend.app.vault import ProtectedSet, SolutionVault

ROOT = Path(__file__).resolve().parents[2]
KEY = b"k" * 32


def test_keys():
    v = [SolutionVault.open(t, KEY) for t in ["3x + 7 = 22", "6x + 14 = 44", "3x = 15", "x = 5"]]
    assert len({x.answer_key for x in v}) == 1
    assert v[0].question_key != v[1].question_key
    assert v[0].same_question(SolutionVault.open("7 + 3x = 22", KEY).question_key)


def test_protected_has_divide_first_path():
    assert Fraction(5) in SolutionVault.open("2(x + 1) = 10", KEY).protected().values
    p = SolutionVault.open("3x + 7 = 22", KEY).protected()
    assert isinstance(p, ProtectedSet) and p.banned_ints(frozenset({15})) == frozenset({5, -5, -15})


def test_solve_is_called_only_in_algebra_and_vault():
    for path in sorted((ROOT / "backend" / "app").glob("*.py")):
        if path.name in ("algebra.py", "vault.py"):
            continue
        tree = ast.parse(path.read_text())
        for node in ast.walk(tree):
            if isinstance(node, ast.Call):
                name = node.func.attr if isinstance(node.func, ast.Attribute) else getattr(node.func, "id", None)
                assert name != "solve", f"{path.name} calls solve"
            if isinstance(node, ast.ImportFrom) and node.module and node.module.endswith("algebra"):
                assert "solve" not in {a.name for a in node.names}, f"{path.name} imports solve"


def test_vault_exposes_no_solution():
    for text, solution in [("3x + 7 = 22", 5), ("2x + 9 = 3", -3), ("4x - 1 = 2x + 7", 4)]:
        v = SolutionVault.open(text, KEY)
        values = [getattr(v, name) for name in v.__slots__ if not name.startswith("_")]
        for name, member in inspect.getmembers(v, predicate=inspect.ismethod):
            if name.startswith("_"):
                continue
            params = [p for p in inspect.signature(member).parameters.values()
                      if p.default is inspect.Parameter.empty]
            if not params:
                values.append(member())
        for val in values:
            assert not (isinstance(val, (int, Fraction)) and not isinstance(val, bool) and val == solution), val
            assert not (isinstance(val, str) and val.strip() == str(solution))
        assert not hasattr(v, "__dict__")
