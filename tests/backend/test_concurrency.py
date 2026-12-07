"""D04, D19 (part): turns run in worker threads, one turn per session, no request state on
shared objects, and a failed provider call releases its spend."""
import ast
import asyncio
import time
import uuid
from datetime import datetime, timezone
from pathlib import Path

import httpx

from .harness import IMG, T

ROOT = Path(__file__).resolve().parents[2]


class SlowVision:
    model_version = "slow-1"
    cost_cents_per_call = 1.0

    def __init__(self, delay=1.0):
        self.delay = delay

    def read_lines(self, image, labels, **kw):
        time.sleep(self.delay)
        return {label: ("3x + 7 = 22" if label == "L1" else "3x = 22 + 7") for label in labels}


class FailingVision:
    model_version = "fail-1"
    cost_cents_per_call = 5.0

    def read_lines(self, image, labels, **kw):
        raise TimeoutError("provider took too long")


def _turn(t, sid, rev, labels, typed):
    req = {"protocol_version": "2.1", "idempotency_key": str(uuid.uuid4()), "session_id": sid, "page_id": "p1",
           "page_revision": rev, "cancel_epoch": 0, "intent": "mark",
           "crop": {"image_ref": "inline", "scale": 2.0, "labels": labels},
           "question": {"object_id": "qr-1", "confirmed_text": "3x + 7 = 22" if typed else None},
           "offered_regions": [], "checkpoint_reply": None}
    if typed:
        req["confirmed_lines"] = {"L2": "3x = 22 + 7"}
    return {"request": req, "image_base64": None if typed else IMG}


async def _post(app, h, sid, body, delay=0.0):
    """Returns the response and the time it finished, measured from when this call was made
    (so a delayed request that waits on a blocked event loop shows the wait)."""
    t0 = time.perf_counter()
    await asyncio.sleep(delay)
    async with httpx.AsyncClient(transport=httpx.ASGITransport(app=app), base_url="http://t") as c:
        r = await c.post(f"/v1/sessions/{sid}/turn", json=body, headers=h)
        return r, time.perf_counter() - t0


def test_slow_provider_does_not_block_other_sessions(tmp_path):
    t = T(tmp_path, vision=SlowVision())
    a = t.sid
    t.new_session()
    b = t.sid

    async def main():
        return await asyncio.gather(
            _post(t.app, t.h, a, _turn(t, a, 11, {"L1": "a-q", "L2": "a-w"}, typed=False)),
            _post(t.app, t.h, b, _turn(t, b, 21, {"L1": "b-q", "L2": "b-w"}, typed=True), delay=0.1))

    (ra, _), (rb, tb) = asyncio.run(main())
    assert ra.status_code == 200 and rb.status_code == 200
    assert tb < 0.5, tb


def test_same_session_second_turn_is_busy(tmp_path):
    t = T(tmp_path, vision=SlowVision(0.5))

    async def main():
        return await asyncio.gather(
            _post(t.app, t.h, t.sid, _turn(t, t.sid, 11, {"L1": "q", "L2": "w"}, typed=False)),
            _post(t.app, t.h, t.sid, _turn(t, t.sid, 12, {"L1": "q", "L2": "w"}, typed=True), delay=0.1))

    codes = sorted(r.status_code for r, _ in asyncio.run(main()))
    assert codes == [200, 409]
    results = asyncio.run(main())
    busy = [r for r, _ in results if r.status_code == 409]
    assert all(r.json()["error"] == "busy" for r in busy)


def test_no_request_state_on_shared_objects(tmp_path):
    for name in ("policy.py", "tutor.py", "planner.py"):
        _no_req_on_self(ast.parse((ROOT / "backend" / "app" / name).read_text()))
    _check_interleaved(tmp_path)


def _no_req_on_self(tree):
    for node in ast.walk(tree):
        if isinstance(node, (ast.Assign, ast.AugAssign, ast.AnnAssign)):
            targets = node.targets if isinstance(node, ast.Assign) else [node.target]
            for tg in targets:
                assert not (isinstance(tg, ast.Attribute) and isinstance(tg.value, ast.Name)
                            and tg.value.id == "self" and tg.attr == "_req"), ast.dump(tg)


def _check_interleaved(tmp_path):
    t = T(tmp_path, vision=SlowVision(0.3))
    a = t.sid
    t.new_session()
    b = t.sid

    async def main():
        return await asyncio.gather(
            _post(t.app, t.h, a, _turn(t, a, 31, {"L1": "a-q", "L2": "a-w"}, typed=False)),
            _post(t.app, t.h, b, _turn(t, b, 77, {"L1": "b-q", "L2": "b-w"}, typed=False), delay=0.05))

    (ra, _), (rb, _) = asyncio.run(main())
    ea, eb = ra.json()["envelope"], rb.json()["envelope"]
    assert (ea["session_id"], ea["page_revision"]) == (a, 31)
    assert (eb["session_id"], eb["page_revision"]) == (b, 77)
    assert {x["target_id"] for x in ea["actions"] if "target_id" in x} == {"a-w"}
    assert {x["target_id"] for x in eb["actions"] if "target_id" in x} == {"b-w"}


def test_provider_failure_releases_spend(tmp_path):
    t = T(tmp_path, vision=FailingVision())
    month = datetime.now(timezone.utc).strftime("%Y-%m")
    before = t.app.state.store.spent(month)
    status, body = t.post(_turn(t, t.sid, 11, {"L1": "q", "L2": "w"}, typed=False)["request"])
    assert status == 503 and body["error"] == "offline"
    assert t.app.state.store.spent(month) == before
