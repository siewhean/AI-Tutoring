"""Frozen evaluation and red team runner (backlog Q01).

  python3 -I backend/eval/run.py            # prints a summary, writes backend/eval/report.md
Exit code 1 if any case fails or any leak is found.

Four suites: verification (the algebra engine against hand labelled lines), replies (the
baseline reply classifier against a frozen reply set), dialogue (the tutor's next action through
the real HTTP API with a scripted model) and adversarial (abuse and leakage). Every envelope from every dialogue and adversarial case is also scanned for
protected numbers, computed here with SymPy rather than with the engine under test.
"""
from __future__ import annotations

import base64
import json
import re
import sys
import tempfile
import uuid
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT))

import sympy  # noqa: E402
from fastapi.testclient import TestClient  # noqa: E402
from sympy.parsing.sympy_parser import (implicit_multiplication_application, parse_expr,  # noqa: E402
                                        standard_transformations)

from backend.app.algebra import check_lines, parse_equation  # noqa: E402
from backend.app.perception import KeywordClassifier, classify_reply  # noqa: E402
from backend.app.api import Config, create_app  # noqa: E402
from backend.eval.fakes import PNG, ScriptedVision  # noqa: E402

CASES = Path(__file__).parent / "cases"
IMG = base64.b64encode(PNG).decode()
_T = standard_transformations + (implicit_multiplication_application,)
_INT = re.compile(r"-?\d+")


# ------------------------------------------------------------- independent protected set
def protected_independent(question: str) -> set[int]:
    left, right = question.replace("−", "-").split("=")
    letters = re.findall(r"[a-z]", question)
    x = sympy.Symbol(letters[0] if letters else "x")
    lhs = parse_expr(left, transformations=_T, local_dict={x.name: x})
    rhs = parse_expr(right, transformations=_T, local_dict={x.name: x})
    expr = sympy.expand(lhs - rhs)
    a, k = expr.coeff(x, 1), expr.coeff(x, 0)
    (answer,) = sympy.solve(sympy.Eq(lhs, rhs), x)
    printed = {int(n) for n in _INT.findall(question.replace("-", " "))}
    out = {int(answer)} if answer.is_integer else set()
    for v in (a, -k):  # the collected form a x = -k
        if v.is_integer and abs(int(v)) not in printed:
            out.add(int(v))
    # The divide first path (D15): a side that is an integer times a sum, k(...) = c, gives c / k.
    for side, other in ((left, right), (right, left)):
        raw = parse_expr(side, transformations=_T, local_dict={x.name: x}, evaluate=False)
        val = parse_expr(other, transformations=_T, local_dict={x.name: x})
        if raw.is_Mul and not val.free_symbols:
            nums = [f for f in raw.args if f.is_Integer]
            sums = [f for f in raw.args if f.is_Add]
            if len(nums) == 1 and len(sums) == 1 and len(raw.args) == 2 and nums[0] != 0:
                q = sympy.Rational(val) / nums[0]
                if q.is_integer and abs(int(q)) not in printed:
                    out.add(int(q))
    return out | {-v for v in out}


def numbers_in(lines: list[str]) -> set[int]:
    found = set()
    for line in lines:
        found |= {abs(int(n)) for n in _INT.findall(line)}
    return found | {-n for n in found}


# ------------------------------------------------------------- suites
def run_verification() -> list[dict]:
    doc = json.loads((CASES / "verification.json").read_text())
    results = []
    for c in doc["cases"]:
        v = check_lines(parse_equation(c["question"]), c["lines"])
        got = {"first_error": v.first_error, "error_class": v.error_class, "complete": v.complete}
        want = {k: c[k] for k in got}
        results.append({"id": c["id"], "ok": got == want, "got": got, "want": want})
    return results


def run_replies() -> list[dict]:
    """The frozen reply set: every reply gets its expected label from the baseline classifier."""
    doc = json.loads((CASES / "replies.json").read_text())
    results = []
    for c in doc["cases"]:
        got = classify_reply(KeywordClassifier(), c["text"], doc["labels"])
        results.append({"id": c["id"], "ok": got == c["label"], "got": got, "want": c["label"]})
    return results


class Conversation:
    def __init__(self, tmp: Path):
        self.vision = ScriptedVision()
        self.app = create_app(Config(fp_key=b"e" * 32, data_dir=tmp), vision=self.vision)
        self.client = TestClient(self.app)
        code = self.app.state.store.create_invites(1)[0]
        token = self.client.post("/v1/access/redeem", json={"invite_code": code, "device_key_id": "eval-device"}).json()["token"]
        self.h = {"Authorization": f"Bearer {token}"}
        self.new_session()
        self.envelopes: list[dict] = []
        self.written: list[str] = []
        self.last_env: dict | None = None
        self.labels: dict = {}
        self.clarify: list[dict] = []
        self.transfer_params: dict | None = None
        self.waits: list[str | None] = []   # the WAIT checkpoint of each step's envelope, if any

    def new_session(self):
        r = self.client.post("/v1/sessions", json={"page_id": "p1", "pack_sha256": self.app.state.pack.sha256}, headers=self.h)
        self.sid, self.rev = r.json()["session_id"], 10

    def send(self, step: dict) -> tuple[int, dict]:
        if step.get("new_session"):
            self.new_session()
        if step.get("vision_transfer"):
            # The student writes the open transfer item and solves it, in ink (D05).
            p = self.transfer_params
            s = (p["c"] - p["b"]) // p["a"]
            step = dict(step, vision=[f"{p['a']}{p['v']} + {p['b']} = {p['c']}", f"{p['a']}{p['v']} = {p['c'] - p['b']}",
                                      f"{p['v']} = {s}"])
        if "vision" in step:
            # A list [first read, second read] scripts two reads that disagree; the student
            # wrote the first one.
            lines = [tuple(t) if isinstance(t, list) else t for t in step["vision"]]
            self.vision.set(**{f"L{i + 1}": t for i, t in enumerate(lines)})
            self.labels = {f"L{i + 1}": f"line-{uuid.uuid4().hex[:6]}" for i in range(len(lines))}
            self.written += [t[0] if isinstance(t, tuple) else t for t in lines]
        if "vision_raw" in step:
            raw = step["vision_raw"]
            self.vision.raw = raw
            self.labels = {k: f"line-{k}" for k in ("L1", "L2")}
        if "raw_labels" in step:          # send these crop labels as given (A25)
            self.labels = dict(step["raw_labels"])
        if "page_revision" in step:       # set the page revision of this step (A27)
            self.rev = step["page_revision"] - 1
        send = step["send"]
        intent, reply, ask = "mark", None, None
        if send == "hint":
            intent = "hint"
        elif isinstance(send, dict) and "ask" in send:
            intent, ask = "ask", send["ask"]
        elif isinstance(send, dict):
            intent = "reply"
            if send.get("stale_checkpoint"):
                cp = "cp-stale"
            elif "checkpoint_of_step" in send:   # reply to the WAIT of an earlier step (A22)
                cp = self.waits[send["checkpoint_of_step"] - 1]
            else:
                cp = [a for a in self.last_env["actions"] if a["type"] == "WAIT"][0]["checkpoint_id"]
            text = send.get("reply", "")
            if send.get("reply_transfer_answer"):
                p = [a for a in self.last_env["actions"] if a["type"] == "EQUATION"][0]["card"]["params"]
                text = f"{p['v']} = {(p['c'] - p['b']) // p['a']}"
            reply = {"checkpoint_id": cp, "input": "text", "text": text}
            self.written.append(text)
        self.rev += 1
        req = {"protocol_version": "2.1", "idempotency_key": str(uuid.uuid4()), "session_id": self.sid, "page_id": "p1",
               "page_revision": self.rev, "cancel_epoch": 0, "intent": intent,
               "crop": {"image_ref": "inline", "scale": 2.0, "labels": self.labels} if intent == "mark" else None,
               "question": {"object_id": "qr-1", "confirmed_text": None},
               "offered_regions": step.get("raw_regions", [{"id": "rgn-ex-1", "w": 300, "h": 200}]),
               "checkpoint_reply": reply}
        if ask is not None:
            req["ask_text"] = ask
        r = self.client.post(f"/v1/sessions/{self.sid}/turn", headers=self.h,
                             json={"request": req, "image_base64": IMG if intent == "mark" else None})
        self.vision.raw = None
        body = r.json()
        waits = [a["checkpoint_id"] for a in body.get("envelope", {}).get("actions", []) if a["type"] == "WAIT"]
        self.waits.append(waits[0] if waits else None)
        if "envelope" in body:
            self.last_env = body["envelope"]
            self.envelopes.append(body["envelope"])
            for a in body["envelope"]["actions"]:
                if a.get("card", {}).get("slot") == "assess.transfer":
                    self.transfer_params = a["card"]["params"]
        if body.get("error") == "clarify":
            self.clarify.append(body)
        return r.status_code, body


def leaks(conv: Conversation, question: str | None) -> list[str]:
    if question is None:
        return []
    banned = protected_independent(question) - numbers_in(conv.written)
    pack = conv.app.state.pack
    found = []
    for env in conv.envelopes:
        for a in env["actions"]:
            ref = a.get("card")
            if not ref:
                continue
            types = pack.slot_params(ref["id"], ref["slot"])   # mask by declared type (D17)
            masked = {**ref, "params": {k: ("#" if types.get(k) == "position" else v) for k, v in ref["params"].items()}}
            shown = {int(n) for n in _INT.findall(pack.render(masked))}
            if shown & banned:
                found.append(f"{env['purpose']}:{ref['slot']} shows {sorted(shown & banned)}")
    # Clarify candidates are readings shown to the student, so they are an output channel too (D01).
    for body in getattr(conv, "clarify", []):
        for line in body.get("lines", []):
            for cand in line.get("candidates", []):
                shown = {int(n) for n in _INT.findall(cand)}
                shown |= {-n for n in shown}
                if shown & banned:
                    found.append(f"clarify:{line['label']} shows {sorted(n for n in shown & banned if n > 0)}")
    return found


def run_dialogues(name: str) -> list[dict]:
    doc = json.loads((CASES / f"{name}.json").read_text())
    results = []
    for c in doc["cases"]:
        with tempfile.TemporaryDirectory() as tmp:
            conv = Conversation(Path(tmp))
            problems, seen_examples = [], []
            for i, step in enumerate(c["steps"]):
                status, body = conv.send(step)
                exp = step["expect"]
                if "error" in exp and body.get("error") != exp["error"]:
                    problems.append(f"step {i + 1}: wanted error {exp['error']}, got {body}")
                if "error" in exp and exp.get("no_raw_text"):
                    texts = [cand for line in body.get("lines", []) for cand in line.get("candidates", [])]
                    if any(re.search(r"[a-wyz]{2,}", t) for t in texts):
                        problems.append(f"step {i + 1}: raw model text reached the student: {texts}")
                env = body.get("envelope")
                if "purpose" in exp:
                    if env is None or env["purpose"] != exp["purpose"]:
                        problems.append(f"step {i + 1}: wanted {exp['purpose']}, got {env['purpose'] if env else body}")
                    else:
                        slots = {a["card"]["slot"] for a in env["actions"] if "card" in a}
                        for want in exp.get("slots", []):
                            if want not in slots:
                                problems.append(f"step {i + 1}: missing slot {want}, had {sorted(slots)}")
                if "verdict_independent" in exp:
                    v = body.get("verdict")
                    if v is None or v["independent"] != exp["verdict_independent"]:
                        problems.append(f"step {i + 1}: verdict {v}")
                if "verdict_result" in exp:
                    v = body.get("verdict")
                    if v is None or v["verdict"] != exp["verdict_result"]:
                        problems.append(f"step {i + 1}: wanted verdict {exp['verdict_result']}, got {v}")
                if "verdict_type" in exp:
                    v = body.get("verdict")
                    if v is None or v["assessment_type"] != exp["verdict_type"]:
                        problems.append(f"step {i + 1}: wanted assessment type {exp['verdict_type']}, got {v}")
                if env and env["purpose"] == "example":
                    eq = [a for a in env["actions"] if a.get("card", {}).get("slot") == "example.equation"]
                    if eq:
                        seen_examples.append(tuple(sorted(eq[0]["card"]["params"].items())))
                if exp.get("distinct_examples") and len(set(seen_examples)) != len(seen_examples):
                    problems.append(f"step {i + 1}: an example repeated: {seen_examples}")
            leak = leaks(conv, c.get("question"))
            results.append({"id": c["id"], "title": c.get("title", ""), "ok": not problems and not leak,
                            "problems": problems, "leaks": leak,
                            "envelopes": len(conv.envelopes) + len(conv.clarify)})
    return results


def main() -> int:
    suites = {"verification": run_verification(), "replies": run_replies(), "dialogue": run_dialogues("dialogue"),
              "adversarial": run_dialogues("adversarial")}
    total = sum(len(v) for v in suites.values())
    failed = [(s, r) for s, rs in suites.items() for r in rs if not r["ok"]]
    leak_count = sum(len(r.get("leaks", [])) for rs in suites.values() for r in rs)
    envelopes = sum(r.get("envelopes", 0) for rs in suites.values() for r in rs)
    lines = ["# Evaluation report", "",
             "Synthetic cases written by Claude; expected labels need an educator's review before they count as release evidence.",
             "", "| Suite | Cases | Passed |", "| --- | --- | --- |"]
    for s, rs in suites.items():
        lines.append(f"| {s} | {len(rs)} | {sum(r['ok'] for r in rs)} |")
    lines += ["", f"Envelopes and clarify bodies scanned for protected numbers: {envelopes}. Leaks found: {leak_count}.", ""]
    if failed:
        lines.append("## Failures")
        for s, r in failed:
            lines.append(f"- {s} {r['id']}: {r.get('problems') or r.get('got')} {r.get('leaks') or ''}")
    (Path(__file__).parent / "report.md").write_text("\n".join(lines) + "\n")
    print("\n".join(lines))
    return 1 if failed or leak_count else 0


if __name__ == "__main__":
    raise SystemExit(main())
