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
    folders = [ROOT / "contracts" / "fixtures" / "ops", ROOT / "contracts" / "fixtures" / "crops"]
    before = {(f.name, p.name): p.read_bytes() for f in folders for p in f.glob("*.json")}
    subprocess.run([sys.executable, "-I", str(ROOT / "tools" / "make_ops_fixtures.py")], check=True, capture_output=True)
    after = {(f.name, p.name): p.read_bytes() for f in folders for p in f.glob("*.json")}
    assert before == after, "op or crop fixtures are out of date: run tools/make_ops_fixtures.py and commit"


def test_committed_crop_fixtures_match_generator():
    folder = ROOT / "contracts" / "fixtures" / "crops"
    before = {p.name: p.read_bytes() for p in folder.glob("*.json")}
    assert before, "no crop fixtures"
    subprocess.run([sys.executable, "-I", str(ROOT / "tools" / "make_ops_fixtures.py")], check=True, capture_output=True)
    assert before == {p.name: p.read_bytes() for p in folder.glob("*.json")}


def test_committed_retention_fixtures_match_generator():
    folder = ROOT / "contracts" / "fixtures" / "retention"
    before = {p.name: p.read_bytes() for p in folder.glob("*.json")}
    assert before, "no retention fixtures"
    subprocess.run([sys.executable, "-I", str(ROOT / "tools" / "make_retention_fixtures.py")], check=True,
                   capture_output=True)
    assert before == {p.name: p.read_bytes() for p in folder.glob("*.json")}, \
        "retention fixtures are out of date: run tools/make_retention_fixtures.py and commit"


def test_committed_dart_schemas_match_generator():
    out = ROOT / "packages" / "education_protocol" / "lib" / "src" / "schemas.g.dart"
    before = out.read_bytes()
    subprocess.run([sys.executable, "-I", str(ROOT / "tools" / "make_dart_schemas.py")], check=True,
                   capture_output=True)
    assert before == out.read_bytes(), "Dart schemas are out of date: run tools/make_dart_schemas.py and commit"
