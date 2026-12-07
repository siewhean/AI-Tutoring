"""D08, D13, D19 (part): typed errors instead of 500s, bounded sessions, idempotency hygiene."""
import asyncio
import json

import pytest

from backend.app import policy

from .harness import T, slots

ROUTES = ["/v1/access/redeem", "/v1/sessions", "/v1/sessions/{sid}/turn", "/v1/sessions/{sid}/cancel"]


@pytest.mark.parametrize("route", ROUTES)
def test_malformed_json_is_422(tmp_path, route):
    t = T(tmp_path)
    r = t.c.post(route.format(sid=t.sid), content=b"{not json", headers={**t.h, "content-type": "application/json"})
    assert r.status_code == 422 and r.json()["error"] == "bad_request"


@pytest.mark.parametrize("route", ROUTES)
def test_non_object_body_is_422(tmp_path, route):
    t = T(tmp_path)
    r = t.c.post(route.format(sid=t.sid), json=[1, 2], headers=t.h)
    assert r.status_code == 422 and r.json()["error"] == "bad_request"


GREEDY = "2x + 3x + 4x + 5x + 6x + 7x + 8x + 9x = 88"


def test_generator_exhaustion_falls_back(tmp_path):
    t = T(tmp_path)
    status, body = t.send("mark", [GREEDY, "44x = 87"], typed=True)
    assert status == 200
    status, body = t.send("mark", [GREEDY, "44x = 88", "x = 2"], typed=True)
    assert status == 200, body
    assert body["envelope"]["purpose"] == "acknowledge" and "ack.complete" in slots(body["envelope"])
    assert body["verdict"]["verdict"] == "correct" and body["verdict"]["independent"] is False


def test_overlapping_ids_are_bad_request(tmp_path):
    t = T(tmp_path)
    status, body = t.send("mark", ["3x + 7 = 22", "3x = 15"], typed=True, labels={"L1": "obj-1", "L2": "obj-2"},
                          region_ids=["obj-2"])
    assert status == 422 and body["error"] == "bad_request"
    status, body = t.send("mark", ["3x + 7 = 22", "3x = 15"], typed=True, labels={"L1": "obj-1", "L2": "obj-1"})
    assert status == 422 and body["error"] == "bad_request"


def test_self_check_failure_is_fallback(tmp_path, monkeypatch):
    t = T(tmp_path)
    real, calls = policy.validate_envelope, []

    def once(env, ctx):
        calls.append(1)
        if len(calls) == 1:
            raise policy.ContractError("target_kind", "test")
        return real(env, ctx)

    monkeypatch.setattr(policy, "validate_envelope", once)
    status, body = t.send("mark", ["3x + 7 = 22", "3x = 22 + 7"], typed=True)
    assert status == 200 and slots(body["envelope"]) == ["fallback.try_again"]
    assert "verdict" not in body


def test_sessions_per_token_cap(tmp_path):
    t = T(tmp_path)
    first = t.sid
    for _ in range(9):
        t.new_session()
    mine = [s for s in t.app.state.sessions.values() if s.token_hash == t.app.state.sessions[t.sid].token_hash]
    assert len(mine) == 3
    t.sid = first
    status, body = t.send("mark", ["3x + 7 = 22", "3x = 15"], typed=True)
    assert status == 410 and body["error"] == "expired"


def test_idempotency_mismatch(tmp_path):
    t = T(tmp_path)
    req = t.request("mark", ["3x + 7 = 22", "3x = 15"], typed=True)
    assert t.post(req, image=False)[0] == 200
    req2 = dict(req, page_revision=req["page_revision"] + 1)
    status, body = t.post(req2, image=False)
    assert status == 422 and body["error"] == "idempotency_mismatch"


def test_retry_is_not_counted(tmp_path):
    t = T(tmp_path)
    req = t.request("mark", ["3x + 7 = 22", "3x = 15"], typed=True)
    first = t.post(req, image=False)
    again = t.post(req, image=False)
    assert first == again
    rows = t.app.state.store._db.execute("SELECT turns FROM usage_day").fetchall()
    assert rows == [(1,)]


def test_idempotency_cache_is_bounded(tmp_path):
    t = T(tmp_path)
    for _ in range(40):
        assert t.send("mark", ["3x + 7 = 22", "3x = 15"], typed=True)[0] == 200
    assert len(t.app.state.sessions[t.sid].idem) <= 32


def test_bad_content_length_is_400(tmp_path):
    t = T(tmp_path)
    sent = []

    async def receive():
        return {"type": "http.request", "body": b"{}", "more_body": False}

    async def send(msg):
        sent.append(msg)

    scope = {"type": "http", "asgi": {"version": "3.0"}, "http_version": "1.1", "method": "POST", "scheme": "http",
             "path": "/v1/sessions", "raw_path": b"/v1/sessions", "query_string": b"", "root_path": "",
             "headers": [(b"content-length", b"abc"), (b"content-type", b"application/json")],
             "client": ("127.0.0.1", 1), "server": ("test", 80)}
    asyncio.run(t.app(scope, receive, send))
    start = [m for m in sent if m["type"] == "http.response.start"][0]
    body = b"".join(m.get("body", b"") for m in sent if m["type"] == "http.response.body")
    assert start["status"] == 400 and json.loads(body)["error"] == "bad_request"
