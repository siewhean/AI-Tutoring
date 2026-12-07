"""A small driver for the tutor API, shared by the backend tests (the AUDIT.md Appendix A harness)."""
from __future__ import annotations

import base64
import uuid

from fastapi.testclient import TestClient

from backend.app.api import Config, create_app
from backend.eval.fakes import PNG, ScriptedVision

IMG = base64.b64encode(PNG).decode()


class T:
    def __init__(self, tmp, vision=None, replies=None, **cfg):
        self.vision = vision or ScriptedVision()
        self.app = create_app(Config(fp_key=b"k" * 32, data_dir=tmp, **cfg), vision=self.vision, replies=replies)
        self.c = TestClient(self.app, raise_server_exceptions=False)
        code = self.app.state.store.create_invites(1)[0]
        tok = self.c.post("/v1/access/redeem", json={"invite_code": code, "device_key_id": "probe-device"}).json()["token"]
        self.token = tok
        self.h = {"Authorization": f"Bearer {tok}"}
        self.new_session()

    def new_session(self):
        r = self.c.post("/v1/sessions", json={"page_id": "p1", "pack_sha256": self.app.state.pack.sha256}, headers=self.h)
        self.sid, self.rev, self.epoch, self.last = r.json()["session_id"], 10, 0, None

    def request(self, intent, lines=None, *, typed=False, reply=None, ask=None, regions=True, checkpoint=None,
                reply_input="text", labels=None, region_ids=None, rev=None, question_text=None):
        """lines[0] is the question. typed=True sends them as confirmed text (no model);
        otherwise each item is what the scripted vision reads (a tuple gives two different reads)."""
        self.rev = self.rev + 1 if rev is None else rev
        if labels is None and lines:
            labels = {f"L{i+1}": f"line-{self.rev}-{i}" for i in range(len(lines))}
        offered = [{"id": rid, "w": 300, "h": 200} for rid in (region_ids or ["rgn-ex-1"])] if regions else []
        req = {"protocol_version": "2.1", "idempotency_key": str(uuid.uuid4()), "session_id": self.sid,
               "page_id": "p1", "page_revision": self.rev, "cancel_epoch": self.epoch, "intent": intent,
               "crop": {"image_ref": "inline", "scale": 2.0, "labels": labels} if labels else None,
               "question": {"object_id": "qr-1",
                            "confirmed_text": question_text if question_text is not None else
                            (lines[0] if (lines and typed) else None)},
               "offered_regions": offered, "checkpoint_reply": None}
        if lines and typed and len(lines) > 1:
            req["confirmed_lines"] = {f"L{i+1}": t for i, t in enumerate(lines) if i > 0}
        elif lines:
            self.vision.set(**{f"L{i+1}": t for i, t in enumerate(lines)})
        if intent == "reply":
            cp = checkpoint or [a for a in self.last["actions"] if a["type"] == "WAIT"][0]["checkpoint_id"]
            req["checkpoint_reply"] = {"checkpoint_id": cp, "input": reply_input, "text": reply}
        if ask is not None:
            req["ask_text"] = ask
        return req

    def post(self, req, image=True):
        r = self.c.post(f"/v1/sessions/{self.sid}/turn", headers=self.h,
                        json={"request": req, "image_base64": IMG if image else None})
        j = r.json() if r.headers.get("content-type", "").startswith("application/json") else {"raw": r.text}
        if "envelope" in j:
            self.last = j["envelope"]
        return r.status_code, j

    def send(self, intent, lines=None, *, typed=False, **kw):
        req = self.request(intent, lines, typed=typed, **kw)
        return self.post(req, image=bool(lines and not typed))


def slots(env):
    return [a["card"]["slot"] for a in env["actions"] if "card" in a]


def wait_of(env):
    w = [a for a in env["actions"] if a["type"] == "WAIT"]
    return w[0] if w else None
