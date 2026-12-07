import json
from pathlib import Path

from jsonschema import Draft202012Validator

SCHEMAS = Path(__file__).resolve().parents[2] / "contracts" / "schemas"


def test_all_schemas_are_valid_draft_2020_12():
    files = sorted(SCHEMAS.glob("*.json"))
    # The six 2.1 protocol schemas plus turn-response-2.1 (added by IMPLEMENTATION_PLAN T08).
    assert len(files) == 7
    for f in files:
        Draft202012Validator.check_schema(json.loads(f.read_text()))
