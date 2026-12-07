"""T15 (D05 rest, D20 rest): transfer and review items answered by a normal mark, help refused
while an item is open, typed answers checked with their letter."""
from .harness import T, slots, wait_of


def _to_transfer(t):
    t.send("mark", ["3x + 7 = 22", "3x = 22 + 7"])
    t.send("hint")
    status, body = t.send("mark", ["3x + 7 = 22", "3x = 15", "x = 5"])
    assert body["envelope"]["purpose"] == "assessment"
    p = [a for a in body["envelope"]["actions"] if a["type"] == "EQUATION"][0]["card"]["params"]
    return p


def _item_lines(p):
    s = (p["c"] - p["b"]) // p["a"]
    return [f"{p['a']}{p['v']} + {p['b']} = {p['c']}", f"{p['a']}{p['v']} = {p['c'] - p['b']}", f"{p['v']} = {s}"]


def test_transfer_answered_by_mark(tmp_path):
    t = T(tmp_path)
    p = _to_transfer(t)
    status, body = t.send("mark", _item_lines(p), typed=True)
    v = body["verdict"]
    assert v["assessment_type"] == "transfer" and v["independent"] is True and v["verdict"] == "correct"
    assert v["item_id"] == f"transfer-{p['a']}-{p['b']}-{p['c']}"
    assert body["envelope"]["purpose"] == "acknowledge" and slots(body["envelope"]) == ["assess.result_correct"]


def test_transfer_wrong_first_attempt_by_mark(tmp_path):
    t = T(tmp_path)
    p = _to_transfer(t)
    lines = _item_lines(p)
    lines[1] = f"{p['a']}{p['v']} = {p['c'] + p['b']}"
    status, body = t.send("mark", lines[:2], typed=True)
    v = body["verdict"]
    assert v["assessment_type"] == "transfer" and v["verdict"] == "incorrect" and v["independent"] is True


def test_typed_answer_wrong_letter_is_incorrect(tmp_path):
    t = T(tmp_path)
    p = _to_transfer(t)
    s = (p["c"] - p["b"]) // p["a"]
    wrong = "q" if p["v"] != "q" else "z"
    status, body = t.send("reply", reply=f"{wrong} = {s}")
    assert body["verdict"]["verdict"] == "incorrect"


def test_no_help_during_item(tmp_path):
    t = T(tmp_path)
    p = _to_transfer(t)
    status, body = t.send("hint")
    assert body["envelope"]["purpose"] == "assessment" and slots(body["envelope"]) == ["assess.no_help"]
    assert wait_of(body["envelope"])["accepted_inputs"] == ["ink", "text"]
    status, body = t.send("ask", ask="can you give me a hint?")
    assert slots(body["envelope"]) == ["assess.no_help"]
    status, body = t.send("mark", _item_lines(p), typed=True)
    assert body["verdict"]["independent"] is True and body["verdict"]["assessment_type"] == "transfer"


def test_review_item_is_retrieval(tmp_path):
    t = T(tmp_path)
    status, body = t.send("mark", ["4m + 9 = 37", "4m = 28", "m = 7"], typed=True)
    v = body["verdict"]
    assert v["assessment_type"] == "retrieval" and v["item_id"] == "rb-001" and v["independent"] is True


def test_review_item_can_be_independent_again_in_a_new_session(tmp_path):
    t = T(tmp_path)
    t.send("mark", ["4m + 9 = 37", "4m = 28", "m = 7"], typed=True)
    t.new_session()
    status, body = t.send("mark", ["4m + 9 = 37", "4m = 28", "m = 7"], typed=True)
    assert body["verdict"]["assessment_type"] == "retrieval" and body["verdict"]["independent"] is True


def test_stop_closes_item(tmp_path):
    t = T(tmp_path)
    _to_transfer(t)
    assert t.c.post(f"/v1/sessions/{t.sid}/cancel", json={"cancel_epoch": 1}, headers=t.h).status_code == 200
    t.epoch = 1
    status, body = t.send("hint")
    assert body["envelope"]["purpose"] == "hint"      # the item is closed, so help is given again
    status, body = t.send("mark", ["3x + 7 = 22", "3x = 15", "x = 5"])
    assert body["envelope"]["purpose"] == "assessment"   # a new item within the transfer budget
