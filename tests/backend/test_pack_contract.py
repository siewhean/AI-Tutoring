"""T12 (D17): the pack format, its lint rules, and the contract between the policy and the pack."""
import ast
import json
import subprocess
import sys
from copy import deepcopy
from fractions import Fraction
from pathlib import Path

import pytest

from backend.app import gate
from backend.app.algebra import parse_equation, protected_numbers
from backend.app.content import Pack, lint
from backend.app.curriculum import CurriculumPack

ROOT = Path(__file__).resolve().parents[2]
PACK_DIR = ROOT / "content" / "packs" / "algebra-linear-v1"
PACK = Pack.load(PACK_DIR / "pack.json")
SRC = json.loads((PACK_DIR / "source.json").read_text())


def _bank_item(**kw):
    item = {"item_id": "rb-900", "version": 1, "text": "2y + 3 = 9", "slot": "review.item",
            "params": {"a": 2, "b": 3, "c": 9, "v": "y"}}
    item.update(kw)
    return item


@pytest.mark.parametrize("item,needle", [
    (_bank_item(text="2y + = 9"), "does not parse"),
    (_bank_item(text="y/2 + 3 = 9"), "outside the topic"),
    (_bank_item(text="4m + 9 = 37", params={"a": 4, "b": 9, "c": 37, "v": "m"}), "duplicates"),
    (_bank_item(params={"a": 2, "b": 3, "c": 10, "v": "y"}), "does not render"),
])
def test_lint_rejects_bad_review_items(item, needle):
    doc = deepcopy(SRC)
    doc["review_bank"].append(item)
    assert any(needle in p for p in lint(doc)), lint(doc)


def test_lint_rejects_position_param_on_example_slot():
    doc = deepcopy(SRC)
    doc["cards"][PACK.card_id]["slots"]["example.step_subtract"]["params"]["b"] = "position"
    assert any("position" in p for p in lint(doc))


def test_source_lints_clean_and_has_a_review_bank():
    assert lint(SRC) == []
    cp = CurriculumPack(PACK)
    assert len(cp.review_bank()) >= 12
    assert "retrieval" in cp.concept.assessment_types
    for name in SRC["error_classes"]:
        spec = cp.error_class(name)
        for slot in (spec.probe, spec.simpler_probe, spec.hint):
            assert slot is None or cp.has_slot(slot)


def _ref_calls(path: Path):
    tree = ast.parse(path.read_text())
    for node in ast.walk(tree):
        if isinstance(node, ast.Call) and isinstance(node.func, (ast.Attribute, ast.Name)):
            name = node.func.attr if isinstance(node.func, ast.Attribute) else node.func.id
            if name in ("_ref", "ref") and node.args and isinstance(node.args[0], ast.Constant) \
                    and isinstance(node.args[0].value, str):
                kws = [k.arg for k in node.keywords]
                yield node.args[0].value, (None if None in kws else set(kws))


def test_pack_contract():
    """Every slot the server names exists, with exactly the params passed."""
    slots = PACK.doc["cards"][PACK.card_id]["slots"]
    seen = 0
    for path in sorted((ROOT / "backend" / "app").glob("*.py")):
        for slot, params in _ref_calls(path):
            seen += 1
            assert slot in slots, f"{path.name} names missing slot {slot}"
            if params is not None:
                assert params == set(slots[slot]["params"]), f"{path.name}: {slot} {params}"
    assert seen > 12
    # slots named through tables rather than literal calls
    from backend.app.planner import FALLBACK_SLOTS
    for slot in FALLBACK_SLOTS.values():
        assert slot in slots and slots[slot]["params"] == {}, slot
    cp = CurriculumPack(PACK)
    for name in PACK.doc["error_classes"]:
        spec = cp.error_class(name)
        for slot in (spec.probe, spec.simpler_probe):   # the planner fills only positions and the letter
            if slot:
                assert set(slots[slot]["params"].values()) <= {"position", "var"}, slot
        if spec.hint:
            assert slots[spec.hint]["params"] == {}, spec.hint


def test_gate_uses_types_not_names():
    doc = deepcopy(PACK.doc)
    doc["cards"][PACK.card_id]["slots"]["probe.trap"] = {"text": "Look at {line}.", "params": {"line": "int"}}
    trap = Pack(doc, "0" * 64)
    prot = protected_numbers(parse_equation("3x + 7 = 22"))
    env = {"purpose": "diagnose", "actions": [{"type": "SPEAK", "card": trap.ref("probe.trap", line=5)}]}
    with pytest.raises(gate.GateBlock) as e:
        gate.check(env, trap, prot, set())
    assert e.value.code == "protected_number"
    # the same number in a declared position param is a line number, and passes
    ok = {"purpose": "diagnose", "actions": [{"type": "SPEAK", "card": PACK.ref("probe.why_operation", line=5)}]}
    gate.check(ok, PACK, prot, set())
    assert Fraction(5) in prot


def test_pack_render_fixtures_match_generator():
    folder = ROOT / "contracts" / "fixtures" / "pack_render"
    before = {p.name: p.read_bytes() for p in folder.glob("*.json")}
    assert len(before) == len(PACK.doc["cards"][PACK.card_id]["slots"])
    subprocess.run([sys.executable, "-I", str(ROOT / "tools" / "make_pack_render_fixtures.py")], check=True,
                   capture_output=True)
    assert before == {p.name: p.read_bytes() for p in folder.glob("*.json")}
    for p in folder.glob("*.json"):
        fx = json.loads(p.read_text())
        assert PACK.render(fx["ref"]) == fx["expect_text"]
