from copy import deepcopy

import pytest

from contracts.validate import ContractError, check_schema, validate_turn_request

REQ = {
    "protocol_version": "2.1",
    "idempotency_key": "3f2a9c1e-5b7d-4e8a-9c21-7d4e5f6a8b90",
    "session_id": "s-12", "page_id": "p1", "page_revision": 57, "cancel_epoch": 3,
    "intent": "mark",
    "crop": {"image_ref": "upload-1", "scale": 2.0, "labels": {"L1": "line-9f2", "L2": "line-a71"}},
    "question": {"object_id": "qr-1", "confirmed_text": None},
    "offered_regions": [{"id": "rgn-ex-7", "w": 300, "h": 180}],
    "checkpoint_reply": None,
}
LIVE = {"line-9f2", "line-a71", "qr-1", "rgn-ex-7"}


def test_valid_mark_request():
    validate_turn_request(REQ, LIVE)


@pytest.mark.parametrize("mut,code", [
    (lambda r: r.update(intent="reply"), "schema"),  # reply needs a checkpoint_reply
    (lambda r: r.update(checkpoint_reply={"checkpoint_id": "cp-1", "input": "text", "text": "subtract"}), "schema"),
    (lambda r: r["crop"]["labels"].update(L25="line-x"), "schema"),
    (lambda r: r["crop"]["labels"].update(L3="line-gone"), "dead_target"),
    (lambda r: r["offered_regions"].append({"id": "rgn-gone", "w": 1, "h": 1}), "unknown_region"),
    (lambda r: r.update(idempotency_key="not-a-uuid"), "schema"),
])
def test_invalid_requests(mut, code):
    r = deepcopy(REQ)
    mut(r)
    with pytest.raises(ContractError) as e:
        validate_turn_request(r, LIVE)
    assert e.value.code == code


def test_valid_reply_request():
    r = deepcopy(REQ)
    r.update(intent="reply", crop=None, checkpoint_reply={"checkpoint_id": "cp-1", "input": "text", "text": "I added 7"})
    validate_turn_request(r, LIVE)


OBJ = {"schema_version": "2.1", "object_id": "line-9f2", "kind": "line", "page_id": "p1", "created_rev": 57,
       "invalidated_rev": None, "bounds": {"x": 40, "y": 300, "w": 220, "h": 36}, "stroke_ids": ["s-1", "s-2"],
       "transcription": {"candidates": ["3x = 22 + 7"], "confirmed": None}}


def test_semantic_object_rules():
    check_schema("semantic-object-2.1.schema.json", OBJ)
    empty_line = dict(OBJ, stroke_ids=[])
    region_with_strokes = dict(OBJ, kind="example_region", transcription=None)
    for bad in (empty_line, region_with_strokes):
        with pytest.raises(ContractError):
            check_schema("semantic-object-2.1.schema.json", bad)
    check_schema("semantic-object-2.1.schema.json", dict(OBJ, kind="example_region", stroke_ids=[], transcription=None))


def test_confirmed_lines_and_ask_text():
    r = deepcopy(REQ)
    r["confirmed_lines"] = {"L2": "3x = 22 + 7"}
    validate_turn_request(r, LIVE)
    r.update(intent="ask", ask_text="why is it minus?")
    validate_turn_request(r, LIVE)
    r["ask_text"] = None
    with pytest.raises(ContractError):
        validate_turn_request(r, LIVE)
    r2 = deepcopy(REQ)
    r2.update(intent="ask")
    with pytest.raises(ContractError):
        validate_turn_request(r2, LIVE)
