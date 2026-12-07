import json
from pathlib import Path

import pytest

from contracts.validate import (ContractError, check_schema, validate_envelope, validate_evidence,
                                validate_stroke)

FIX = Path(__file__).resolve().parents[2] / "contracts" / "fixtures"


def load(kind):
    return [json.loads(p.read_text()) for p in sorted((FIX / kind).glob("*.json"))]


def run(kind, fx):
    if kind == "envelope":
        validate_envelope(fx["doc"], fx["context"])
    elif kind == "stroke":
        validate_stroke(fx["doc"])
    elif kind == "verdict":
        check_schema("turn-response-2.1.schema.json", fx["doc"])
    else:
        validate_evidence(fx["doc"], set(fx["context"]["earlier_event_ids"]))


@pytest.mark.parametrize("kind", ["envelope", "stroke", "evidence", "verdict"])
def test_every_fixture_gives_its_expected_result(kind):
    cases = load(kind)
    assert cases, f"no {kind} fixtures"
    for fx in cases:
        if fx["expect"] == "ok":
            run(kind, fx)
        else:
            with pytest.raises(ContractError) as err:
                run(kind, fx)
            assert err.value.code == fx["expect"], f"{fx['name']}: got {err.value.code}, {err.value.detail}"
