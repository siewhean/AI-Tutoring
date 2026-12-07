import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]


def test_committed_fixtures_match_generator(tmp_path):
    before = {p: p.read_bytes() for p in (ROOT / "contracts" / "fixtures").rglob("*.json")}
    subprocess.run([sys.executable, "-I", str(ROOT / "tools" / "make_contract_fixtures.py")], check=True, capture_output=True)
    after = {p: p.read_bytes() for p in (ROOT / "contracts" / "fixtures").rglob("*.json")}
    assert before == after, "fixtures are out of date: run tools/make_contract_fixtures.py and commit"


def test_committed_op_fixtures_match_generator():
    folder = ROOT / "contracts" / "fixtures" / "ops"
    before = {p.name: p.read_bytes() for p in folder.glob("*.json")}
    subprocess.run([sys.executable, "-I", str(ROOT / "tools" / "make_ops_fixtures.py")], check=True, capture_output=True)
    after = {p.name: p.read_bytes() for p in folder.glob("*.json")}
    assert before == after, "op fixtures are out of date: run tools/make_ops_fixtures.py and commit"
