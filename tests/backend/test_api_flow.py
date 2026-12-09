"""End to end turns through the HTTP API with a scripted model."""
import base64
import uuid

import pytest
from fastapi.testclient import TestClient

from backend.app.api import Config, create_app
from backend.app.content import Pack
from contracts.validate import validate_envelope, validate_turn_response

from backend.eval.fakes import PNG, ScriptedVision

IMG = base64.b64encode(PNG).decode()


@pytest.fixture
def env(tmp_path):
    vision = ScriptedVision()
    cfg = Config(fp_key=b"k" * 32, data_dir=tmp_path)
    app = create_app(cfg, vision=vision)
    client = TestClient(app)
    code = app.state.store.create_invites(1)[0]
    token = client.post("/v1/access/redeem", json={"invite_code": code, "device_key_id": "ipad-air-5-test"}).json()["token"]
    return client, vision, {"Authorization": f"Bearer {token}"}, app


def start(client, h, app):
    r = client.post("/v1/sessions", json={"page_id": "p1", "pack_sha256": app.state.pack.sha256}, headers=h)
    assert r.status_code == 200, r.text
    return r.json()["session_id"]


class Turns:
    def __init__(self, client, h, sid):
        self.client, self.h, self.sid = client, h, sid
        self.rev, self.epoch = 10, 0

    def send(self, intent, labels=None, *, reply=None, confirmed_question=None, confirmed_lines=None, ask=None,
             image=True, regions=True):
        self.rev += 1
        req = {
            "protocol_version": "2.1", "idempotency_key": str(uuid.uuid4()), "session_id": self.sid,
            "page_id": "p1", "page_revision": self.rev, "cancel_epoch": self.epoch, "intent": intent,
            "crop": {"image_ref": "inline", "scale": 2.0, "labels": labels} if labels else None,
            "question": {"object_id": "qr-1", "confirmed_text": confirmed_question},
            "offered_regions": [{"id": "rgn-ex-1", "w": 300, "h": 200}] if regions else [],
            "checkpoint_reply": reply,
        }
        if confirmed_lines:
            req["confirmed_lines"] = confirmed_lines
        if ask is not None:
            req["ask_text"] = ask
        body = {"request": req, "image_base64": IMG if (image and labels) else None}
        r = self.client.post(f"/v1/sessions/{self.sid}/turn", json=body, headers=self.h)
        return r, req


def check_response(body):
    """Every 200 body with a verdict passes turn-response-2.1 (T08)."""
    validate_turn_response(body)
    return body


def checkpoint(env_):
    return [a for a in env_["actions"] if a["type"] == "WAIT"][0]["checkpoint_id"]


def test_needs_a_token(env):
    client, _, _, app = env
    assert client.post("/v1/sessions", json={"page_id": "p1"}).status_code == 403
    assert client.post("/v1/sessions", json={"page_id": "p1"}, headers={"Authorization": "Bearer nope"}).status_code == 403


def test_invite_is_single_use(env):
    client, _, _, app = env
    code = app.state.store.create_invites(1)[0]
    assert client.post("/v1/access/redeem", json={"invite_code": code, "device_key_id": "device-0001"}).status_code == 200
    assert client.post("/v1/access/redeem", json={"invite_code": code, "device_key_id": "device-0002"}).status_code == 403


def test_full_chapter_28_flow(env):
    client, vision, h, app = env
    t = Turns(client, h, start(client, h, app))
    labels = {"L1": "line-q", "L2": "line-w1"}

    # 1. Mark: the student moved +7 across and kept its sign.
    vision.set(L1="3x + 7 = 22", L2="3x = 22 + 7")
    r, req = t.send("mark", labels)
    assert r.status_code == 200, r.text
    e = r.json()["envelope"]
    assert e["purpose"] == "diagnose"
    assert [a["type"] for a in e["actions"]] == ["POINT", "CIRCLE", "ASK", "WAIT"]
    assert e["actions"][1]["target_id"] == "line-w1"
    assert e["actions"][2]["card"]["slot"] == "probe.why_operation"
    assert e["model_version"] == "fake-vision-1" and e["confidence"] == "high"

    # 2. Reply shows the misconception: a different example appears.
    r, _ = t.send("reply", reply={"checkpoint_id": checkpoint(e), "input": "text",
                                  "text": "because the 7 moves to the other side"})
    e = r.json()["envelope"]
    assert e["purpose"] == "example"
    eq = e["actions"][0]["card"]["params"]
    assert eq["v"] != "x" and eq["a"] != 3
    assert (eq["c"] - eq["b"]) % eq["a"] == 0 and (eq["c"] - eq["b"]) // eq["a"] != 5

    # 3 and 4. Example steps, then the pen goes back to the original.
    r, _ = t.send("reply", reply={"checkpoint_id": checkpoint(e), "input": "text", "text": "take away"})
    e = r.json()["envelope"]
    assert e["purpose"] == "example"
    r, _ = t.send("reply", reply={"checkpoint_id": checkpoint(e), "input": "text", "text": "divide"})
    e = r.json()["envelope"]
    assert e["purpose"] == "return"
    assert [a["type"] for a in e["actions"]] == ["DRAW", "SPEAK", "RETURN_TO_ORIGINAL", "SPEAK", "WAIT"]

    # 5. The student fixes their work: right, but they had help, so an unseen transfer item follows.
    vision.set(L1="3x + 7 = 22", L2="3x = 22 - 7", L3="3x = 15", L4="x = 5")
    r, _ = t.send("mark", {"L1": "line-q", "L2": "line-w2", "L3": "line-w3", "L4": "line-w4"})
    body = check_response(r.json())
    assert body["envelope"]["purpose"] == "assessment"
    assert body["verdict"]["independent"] is False and body["verdict"]["assistance_count"] >= 1
    item = [a for a in body["envelope"]["actions"] if a["type"] == "EQUATION"][0]["card"]["params"]

    # 6. Independent transfer answer.
    s = (item["c"] - item["b"]) // item["a"]
    r, _ = t.send("reply", reply={"checkpoint_id": checkpoint(body["envelope"]), "input": "text",
                                  "text": f"{item['v']} = {s}"})
    body = check_response(r.json())
    assert body["verdict"]["independent"] is True and body["verdict"]["verdict"] == "correct"
    assert body["verdict"]["assistance_count"] == 0


def test_correct_alone_is_independent(env):
    client, vision, h, app = env
    t = Turns(client, h, start(client, h, app))
    vision.set(L1="3x + 7 = 22", L2="3x = 15", L3="x = 5")
    r, _ = t.send("mark", {"L1": "q", "L2": "w1", "L3": "w2"})
    body = check_response(r.json())
    assert body["envelope"]["purpose"] == "acknowledge"
    assert body["verdict"]["independent"] is True


def test_disagreeing_reads_ask_the_student(env):
    client, vision, h, app = env
    t = Turns(client, h, start(client, h, app))
    vision.set(L1="3x + 7 = 22", L2=("3x = 14", "3x = 16"))
    r, _ = t.send("mark", {"L1": "q", "L2": "w1"})
    assert r.status_code == 422
    body = r.json()
    assert body["error"] == "clarify"
    assert body["lines"][0]["label"] == "L2" and set(body["lines"][0]["candidates"]) == {"3x=14", "3x=16"}
    # D01 (T01): a reading that holds a protected number (15 is on the path to x = 5) is never
    # shown; the candidates are emptied and the client asks the student to type the line.
    vision.set(L1="3x + 7 = 22", L2=("3x = 15", "3x = 16"))
    r, _ = t.send("mark", {"L1": "q", "L2": "w1"})
    assert r.status_code == 422 and r.json()["error"] == "clarify"
    assert r.json()["lines"][0]["label"] == "L2" and r.json()["lines"][0]["candidates"] == []
    # The student confirms; no second model read of that line is needed.
    calls = vision.calls
    r, _ = t.send("mark", {"L1": "q", "L2": "w1"}, confirmed_question="3x + 7 = 22", confirmed_lines={"L2": "3x = 15"})
    assert r.json()["envelope"]["purpose"] == "acknowledge"
    assert vision.calls == calls


def test_arithmetic_slip_gets_a_short_hint(env):
    client, vision, h, app = env
    t = Turns(client, h, start(client, h, app))
    vision.set(L1="3x + 7 = 22", L2="3x = 16")
    e = t.send("mark", {"L1": "q", "L2": "w1"})[0].json()["envelope"]
    assert e["purpose"] == "hint" and e["actions"][1]["card"]["slot"] == "hint.recheck_arithmetic"


def test_unsupported_question_falls_back(env):
    client, vision, h, app = env
    t = Turns(client, h, start(client, h, app))
    vision.set(L1="x*x = 4", L2="x = 2")
    e = t.send("mark", {"L1": "q", "L2": "w"})[0].json()["envelope"]
    assert e["purpose"] == "fallback"
    vision.set(L1="x + y = 4", L2="x = 2")
    e = t.send("mark", {"L1": "q", "L2": "w"})[0].json()["envelope"]
    assert e["actions"][0]["card"]["slot"] == "fallback.unsupported"


def test_epoch_stale_checkpoint_and_idempotency(env):
    client, vision, h, app = env
    sid = start(client, h, app)
    t = Turns(client, h, sid)
    vision.set(L1="3x + 7 = 22", L2="3x = 22 + 7")
    r, req = t.send("mark", {"L1": "q", "L2": "w"})
    first = r.json()
    # Same idempotency key: same answer, no new model call.
    calls = vision.calls
    again = client.post(f"/v1/sessions/{sid}/turn", json={"request": req, "image_base64": IMG}, headers=h).json()
    assert again == first and vision.calls == calls
    # Cancel raises the epoch; an old epoch is refused and the open question closes.
    assert client.post(f"/v1/sessions/{sid}/cancel", json={"cancel_epoch": 1}, headers=h).status_code == 200
    r, _ = t.send("reply", reply={"checkpoint_id": checkpoint(first["envelope"]), "input": "text", "text": "hm"})
    assert r.json()["error"] == "epoch"
    t.epoch = 1
    r, _ = t.send("reply", reply={"checkpoint_id": checkpoint(first["envelope"]), "input": "text", "text": "hm"})
    assert r.status_code == 409 and r.json()["error"] == "stale"


def test_other_token_cannot_use_session(env):
    client, vision, h, app = env
    sid = start(client, h, app)
    code = app.state.store.create_invites(1)[0]
    other = client.post("/v1/access/redeem", json={"invite_code": code, "device_key_id": "device-other"}).json()["token"]
    t = Turns(client, {"Authorization": f"Bearer {other}"}, sid)
    vision.set(L1="3x + 7 = 22", L2="3x = 15")
    assert t.send("mark", {"L1": "q", "L2": "w"})[0].status_code == 403


def test_quota_and_kill_switch(tmp_path):
    vision = ScriptedVision()
    cfg = Config(fp_key=b"k" * 32, data_dir=tmp_path, turns_per_token_per_day=2)
    app = create_app(cfg, vision=vision)
    client = TestClient(app)
    tok = client.post("/v1/access/redeem", json={"invite_code": app.state.store.create_invites(1)[0],
                                                 "device_key_id": "device-0001"}).json()["token"]
    h = {"Authorization": f"Bearer {tok}"}
    t = Turns(client, h, start(client, h, app))
    vision.set(L1="3x + 7 = 22", L2="3x = 15")
    assert t.send("mark", {"L1": "q", "L2": "w"})[0].status_code == 200
    assert t.send("mark", {"L1": "q", "L2": "w"})[0].status_code == 200
    assert t.send("mark", {"L1": "q", "L2": "w"})[0].json()["error"] == "quota"
    cfg.tutor_enabled = False
    assert client.post("/v1/sessions", json={"page_id": "p1", "pack_sha256": app.state.pack.sha256}, headers=h).json()["error"] == "disabled"


def test_monthly_spend_cap(tmp_path):
    vision = ScriptedVision()  # 1 cent a read, 2 reads a mark
    cfg = Config(fp_key=b"k" * 32, data_dir=tmp_path, monthly_spend_cap_cents=3)
    app = create_app(cfg, vision=vision)
    client = TestClient(app)
    tok = client.post("/v1/access/redeem", json={"invite_code": app.state.store.create_invites(1)[0],
                                                 "device_key_id": "device-0001"}).json()["token"]
    h = {"Authorization": f"Bearer {tok}"}
    t = Turns(client, h, start(client, h, app))
    vision.set(L1="3x + 7 = 22", L2="3x = 15")
    assert t.send("mark", {"L1": "q", "L2": "w"})[0].status_code == 200
    r = t.send("mark", {"L1": "q", "L2": "w"})[0]
    assert r.status_code == 429 and r.json()["error"] == "quota"


def test_no_provider_means_offline_not_a_guess(tmp_path):
    app = create_app(Config(fp_key=b"k" * 32, data_dir=tmp_path))  # NotConfigured provider
    client = TestClient(app)
    tok = client.post("/v1/access/redeem", json={"invite_code": app.state.store.create_invites(1)[0],
                                                 "device_key_id": "device-0001"}).json()["token"]
    h = {"Authorization": f"Bearer {tok}"}
    t = Turns(client, h, start(client, h, app))
    r = t.send("mark", {"L1": "q", "L2": "w"})[0]
    assert r.status_code == 503 and r.json()["error"] == "offline"
    # Typed lines still work without any model.
    r = t.send("mark", {"L1": "q", "L2": "w", "L3": "w2"}, confirmed_question="3x + 7 = 22",
               confirmed_lines={"L2": "3x = 15", "L3": "x = 5"}, image=False)[0]
    assert r.json()["envelope"]["purpose"] == "acknowledge"


def test_bad_images_are_refused(env):
    client, vision, h, app = env
    sid = start(client, h, app)
    t = Turns(client, h, sid)
    vision.set(L1="3x + 7 = 22", L2="3x = 15")
    _, req = t.send("mark", {"L1": "q", "L2": "w"})
    req["idempotency_key"] = str(uuid.uuid4())
    for img in ["not base64!!", base64.b64encode(b"GIF89a....").decode()]:
        r = client.post(f"/v1/sessions/{sid}/turn", json={"request": req, "image_base64": img}, headers=h)
        assert r.status_code == 422


def test_pack_mismatch_is_refused(env):
    client, _, h, app = env
    r = client.post("/v1/sessions", json={"page_id": "p1", "pack_sha256": "0" * 64}, headers=h)
    assert r.status_code == 409 and r.json()["error"] == "pack"


def test_repeated_mark_same_error_does_not_repeat_diagnose(env):
    client, vision, h, app = env
    t = Turns(client, h, start(client, h, app))
    labels = {"L1": "line-q", "L2": "line-w1"}

    # First Mark of wrong Line 2 -> diagnose -> example 1 -> return.
    vision.set(L1="3x + 7 = 22", L2="3x = 22 + 7")
    r, _ = t.send("mark", labels)
    assert r.status_code == 200 and r.json()["envelope"]["purpose"] == "diagnose"
    e = t.send("reply", reply={"checkpoint_id": checkpoint(r.json()["envelope"]), "input": "text",
                               "text": "moved it"})[0].json()["envelope"]
    e = t.send("reply", reply={"checkpoint_id": checkpoint(e), "input": "text",
                               "text": "subtract"})[0].json()["envelope"]
    t.send("reply", reply={"checkpoint_id": checkpoint(e), "input": "text", "text": "divide"})

    # Second Mark of wrong Line 2 -> diagnose -> example 2 -> return (consumes 2nd example budget).
    r, _ = t.send("mark", labels)
    assert r.status_code == 200 and r.json()["envelope"]["purpose"] == "diagnose"
    e = t.send("reply", reply={"checkpoint_id": checkpoint(r.json()["envelope"]), "input": "text",
                               "text": "moved it"})[0].json()["envelope"]
    e = t.send("reply", reply={"checkpoint_id": checkpoint(e), "input": "text",
                               "text": "subtract"})[0].json()["envelope"]
    t.send("reply", reply={"checkpoint_id": checkpoint(e), "input": "text", "text": "divide"})

    # Third Mark of the same wrong Line 2 (examples exhausted): gives a hint instead of repeating Line 2's probe.
    r, _ = t.send("mark", labels)
    assert r.status_code == 200
    assert r.json()["envelope"]["purpose"] == "hint"

    # Fixing Line 2 and making a new error on Line 3 still diagnoses Line 3.
    vision.set(L1="3x + 7 = 22", L2="3x = 15", L3="x = 12")
    r, _ = t.send("mark", {"L1": "line-q", "L2": "line-w2", "L3": "line-w3"})
    assert r.status_code == 200
    e3 = r.json()["envelope"]
    assert e3["purpose"] == "diagnose"
    assert e3["actions"][1]["target_id"] == "line-w3"
