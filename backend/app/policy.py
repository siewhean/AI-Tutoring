"""Tutor policy: the server side state machine of chapter 27, for the closed output alpha.

One active turn per session. WAIT ends a turn; the checkpoint is kept in the session and a
reply starts a new turn. Every reply envelope is built from card references, checked by the
gate, then checked again by contracts.validate exactly as the client will check it.
"""
from __future__ import annotations

import re
import time
import uuid
from dataclasses import dataclass, field
from fractions import Fraction
from typing import Any

from contracts.validate import ContractError, check_schema, validate_envelope

from . import examples, gate
from .algebra import AlgebraError, Equation, check_lines, check_question, fingerprint, parse_equation, \
    protected_numbers, solve
from .content import Pack
from .perception import KeywordClassifier, LineReading, ProviderUnavailable, ReplyClassifier, VisionProvider, \
    classify_reply, read_twice
from .store import LedgerEntry, Store

POLICY_VERSION = "policy-0.1"


class TurnError(Exception):
    """A typed outcome that is not an envelope: clarify, unsupported, stale, epoch, quota,
    forbidden, expired, offline, disabled."""

    def __init__(self, code: str, status: int, **extra: Any) -> None:
        super().__init__(code)
        self.code = code
        self.status = status
        self.extra = extra


@dataclass
class Limits:
    hints_per_question: int = 3
    examples_per_question: int = 2
    bare_answer_checks: int = 2


@dataclass
class Session:
    session_id: str
    token_hash: str
    page_id: str
    epoch: int = 0
    last_used: float = field(default_factory=time.time)
    question: Equation | None = None
    question_object: str | None = None
    fp: str | None = None
    phase: str = "observe"           # observe, wait_diagnose, wait_example_1, wait_example_2, wait_return, wait_assess, wait_hint
    checkpoint: str | None = None
    error_label: str | None = None   # crop label of the error line, e.g. "L3"
    error_class: str | None = None
    example: examples.Item | None = None
    assess_item: examples.Item | None = None
    example_region: str | None = None
    student_numbers: set[int] = field(default_factory=set)
    idem: dict[str, dict] = field(default_factory=dict)
    turn_no: int = 0


def _label_no(label: str) -> int:
    return int(label[1:])


class Tutor:
    def __init__(self, pack: Pack, store: Store, vision: VisionProvider, replies: ReplyClassifier | None,
                 fp_key: bytes, limits: Limits | None = None) -> None:
        self.pack = pack
        self.store = store
        self.vision = vision
        self.replies = replies or KeywordClassifier()
        self.fp_key = fp_key
        self.limits = limits or Limits()
        self.family = pack.doc["example_families"]["distinct_integer_linear_equation"]
        self.error_classes = pack.doc["error_classes"]
        self.reply_labels = list(pack.doc["reply_labels"])

    # ------------------------------------------------------------------ entry
    def turn(self, s: Session, req: dict, image: bytes | None, spend: Any) -> dict:
        """spend(cents) reserves model spend and raises TurnError('quota') when the cap is hit."""
        try:
            check_schema("turn-request-2.1.schema.json", req)
        except ContractError as e:
            raise TurnError("bad_request", 422, detail=e.detail) from e
        if req["session_id"] != s.session_id or req["page_id"] != s.page_id:
            raise TurnError("forbidden", 403)
        if req["cancel_epoch"] < s.epoch:
            raise TurnError("epoch", 409)
        s.epoch = req["cancel_epoch"]
        key = req["idempotency_key"]
        if key in s.idem:
            return s.idem[key]

        s.turn_no += 1
        self._req = req
        intent = req["intent"]
        if intent == "mark":
            body = self._mark(s, req, image, spend)
        elif intent == "reply":
            body = self._reply(s, req, spend)
        elif intent == "hint":
            body = self._hint(s, req)
        else:
            body = self._ask(s, req, spend)
        s.idem[key] = body
        s.last_used = time.time()
        return body

    # ------------------------------------------------------------------ helpers
    def _ledger(self, s: Session) -> LedgerEntry:
        return self.store.ledger(s.token_hash, s.fp) if s.fp else LedgerEntry()

    def _save(self, s: Session, e: LedgerEntry) -> None:
        if s.fp:
            self.store.save_ledger(s.token_hash, s.fp, e)

    def _ctx(self, req: dict, s: Session) -> dict:
        objects = {oid: {"kind": "line", "created_rev": 0, "invalidated_rev": None}
                   for oid in (req["crop"] or {}).get("labels", {}).values()}
        objects[req["question"]["object_id"]] = {"kind": "question_region", "created_rev": 0, "invalidated_rev": None}
        for r in req["offered_regions"]:
            objects[r["id"]] = {"kind": "example_region", "created_rev": 0, "invalidated_rev": None}
        if s.example_region and s.example_region not in objects:
            objects[s.example_region] = {"kind": "example_region", "created_rev": 0, "invalidated_rev": None}
        if s.question_object and s.question_object not in objects:
            objects[s.question_object] = {"kind": "question_region", "created_rev": 0, "invalidated_rev": None}
        return {"page_id": req["page_id"], "page_revision": req["page_revision"], "cancel_epoch": req["cancel_epoch"],
                "pack_sha256": self.pack.sha256, "objects": objects, "cards": self.pack.cards_ctx()}

    def _envelope(self, s: Session, purpose: str, actions: list[dict], *, verification: str = "verified",
                  confidence: str = "not_applicable", model: str = "none") -> dict:
        t, out = 0, []
        for i, a in enumerate(actions):
            a = dict(a, seq=i + 1, start_ms=t)
            if a["type"] != "WAIT":
                a.setdefault("duration_ms", 1500)
                t += a["duration_ms"] + 100
            out.append(a)
        waits = [a for a in out if a["type"] == "WAIT"]
        for a in out:
            if a["type"] == "ASK" and waits:
                a["checkpoint_id"] = waits[0]["checkpoint_id"]
        env = {
            "protocol_version": "2.1", "event_id": f"evt-{uuid.uuid4().hex[:16]}", "session_id": s.session_id,
            "turn_id": f"turn-{s.turn_no}", "page_id": s.page_id, "page_revision": self._req["page_revision"],
            "cancel_epoch": self._req["cancel_epoch"], "purpose": purpose, "policy_version": POLICY_VERSION,
            "model_version": model, "gate_version": gate.GATE_VERSION, "gate_decision_id": "pending",
            "pack_sha256": self.pack.sha256, "verification_status": verification, "confidence": confidence,
            "interrupt_policy": "cancel_on_edit_or_stop", "actions": out,
        }
        if s.question is not None:
            try:
                decision = gate.check(env, self.pack, protected_numbers(s.question), s.student_numbers)
            except gate.GateBlock:
                return self._fallback(s, "fallback.try_again")
            env["gate_decision_id"] = decision.decision_id
        else:
            env["gate_decision_id"] = f"gd-none-{uuid.uuid4().hex[:8]}"
        validate_envelope(env, self._ctx(self._req, s))  # the same rules the client applies
        return env

    def _fallback(self, s: Session, slot: str) -> dict:
        s.phase, s.checkpoint = "observe", None  # a fallback always ends the current flow
        env = {
            "protocol_version": "2.1", "event_id": f"evt-{uuid.uuid4().hex[:16]}", "session_id": s.session_id,
            "turn_id": f"turn-{s.turn_no}", "page_id": s.page_id, "page_revision": self._req["page_revision"],
            "cancel_epoch": self._req["cancel_epoch"], "purpose": "fallback", "policy_version": POLICY_VERSION,
            "model_version": "none", "gate_version": gate.GATE_VERSION, "gate_decision_id": f"gd-fb-{uuid.uuid4().hex[:8]}",
            "pack_sha256": self.pack.sha256, "verification_status": "not_applicable", "confidence": "not_applicable",
            "interrupt_policy": "cancel_on_edit_or_stop",
            "actions": [{"seq": 1, "type": "SPEAK", "start_ms": 0, "duration_ms": 1500, "card": self.pack.ref(slot)}],
        }
        validate_envelope(env, self._ctx(self._req, s))
        return env

    def _ref(self, slot: str, **p: Any) -> dict:
        return self.pack.ref(slot, **p)

    def _wait(self, s: Session, inputs: list[str]) -> dict:
        s.checkpoint = f"cp-{uuid.uuid4().hex[:10]}"
        return {"type": "WAIT", "checkpoint_id": s.checkpoint, "accepted_inputs": inputs}

    def _ask(self, s: Session, req: dict, spend: Any) -> dict:
        text = req["ask_text"]
        if s.question is None:
            return {"envelope": self._fallback(s, "mark.show_working")}
        label = self._classify(text, spend)
        if label == "asks_for_answer":
            return {"envelope": self._envelope(s, "hint", [{"type": "SPEAK", "card": self._ref("ask.no_answer")},
                                                            self._wait(s, ["ink", "voice", "text"])])}
        return self._hint(s, req)

    def _classify(self, text: str, spend: Any) -> str:
        try:
            spend(self.replies.cost_cents_per_call)
            return classify_reply(self.replies, text, self.reply_labels)
        except ProviderUnavailable:
            return classify_reply(KeywordClassifier(), text, self.reply_labels)

    # ------------------------------------------------------------------ mark
    def _readings(self, req: dict, image: bytes | None, spend: Any) -> dict[str, LineReading]:
        crop = req["crop"]
        if crop is None:
            raise TurnError("bad_request", 422, detail="mark needs a crop")
        labels = sorted(crop["labels"], key=_label_no)
        confirmed = dict(req.get("confirmed_lines") or {})
        if req["question"]["confirmed_text"] is not None:
            confirmed[labels[0]] = req["question"]["confirmed_text"]  # L1 is always the question line
        out: dict[str, LineReading] = {}
        unread = [l for l in labels if l not in confirmed]
        if unread:
            if image is None:
                raise TurnError("bad_request", 422, detail="mark needs the crop image")
            spend(2 * self.vision.cost_cents_per_call)
            try:
                for r in read_twice(self.vision, image, unread):
                    out[r.label] = r
            except ProviderUnavailable as e:
                raise TurnError("offline", 503, detail=str(e)) from e
        for l in labels:
            if l in confirmed:
                try:
                    eq = parse_equation(confirmed[l])
                except AlgebraError as e:
                    raise TurnError("clarify", 422, lines=[{"label": l, "candidates": [], "problem": e.code}]) from e
                out[l] = LineReading(l, (eq.text,), eq.text, "high")
        return {l: out[l] for l in labels}

    def _set_question(self, s: Session, text: str, object_id: str) -> Equation:
        try:
            q = parse_equation(text)
            check_question(q)
        except AlgebraError as e:
            raise TurnError("unsupported", 422, detail=e.code) from e
        fp = fingerprint(q, self.fp_key)
        if fp != s.fp:
            s.question, s.fp, s.phase, s.example, s.assess_item = q, fp, "observe", None, None
            s.student_numbers = {int(v) for v in q.literals}
        s.question_object = object_id
        return q

    def _mark(self, s: Session, req: dict, image: bytes | None, spend: Any) -> dict:
        readings = self._readings(req, image, spend)
        labels = list(readings)
        first = readings[labels[0]]
        if first.problem is not None:
            return {"envelope": self._fallback(s, "fallback.unsupported")}
        if first.text is None:
            raise TurnError("clarify", 422, lines=[{"label": first.label, "candidates": list(first.candidates),
                                                    "problem": "unsure"}])
        qtext, work_labels = first.text, labels[1:]
        try:
            self._set_question(s, qtext, req["question"]["object_id"])
        except TurnError as e:
            if e.code == "unsupported":
                return {"envelope": self._fallback(s, "fallback.unsupported")}
            raise
        unsure = [readings[l] for l in work_labels if readings[l].text is None]
        if unsure:
            raise TurnError("clarify", 422, lines=[{"label": r.label, "candidates": list(r.candidates),
                                                    "problem": r.problem or "unsure"} for r in unsure])
        texts = [readings[l].text for l in work_labels]
        confidence = "high" if all(readings[l].confidence == "high" for l in work_labels) else "medium"
        typed = set(req.get("confirmed_lines") or {}) | ({labels[0]} if req["question"]["confirmed_text"] else set())
        model = self.vision.model_version if any(l not in typed for l in labels) else "none"
        ledger = self._ledger(s)
        verdict = check_lines(s.question, texts)
        for i, res in enumerate(verdict.lines):
            if res.status == "valid":
                s.student_numbers |= {int(v) for v in parse_equation(texts[i]).literals}

        if not work_labels:
            return {"envelope": self._fallback(s, "mark.show_working")}

        bare = len(work_labels) == 1 and verdict.lines and verdict.lines[0].status != "unreadable" and \
            re.fullmatch(r"-?[a-z]=-?\d+|-?\d+=-?[a-z]", texts[0]) is not None
        if bare:
            ledger.bare_checks += 1
            self._save(s, ledger)
            if ledger.bare_checks > self.limits.bare_answer_checks:
                return {"envelope": self._fallback(s, "mark.show_working")}

        if verdict.first_error is not None and verdict.lines[verdict.first_error].status == "unreadable":
            bad = work_labels[verdict.first_error]
            raise TurnError("clarify", 422, lines=[{"label": bad, "candidates": list(readings[bad].candidates),
                                                    "problem": verdict.lines[verdict.first_error].code}])

        ledger.verdicts += 1
        if verdict.first_error is None:
            last = req["crop"]["labels"][work_labels[-1]]
            if not verdict.complete:
                self._save(s, ledger)
                return {"envelope": self._envelope(s, "acknowledge", [
                    {"type": "HIGHLIGHT", "target_id": last}, {"type": "SPEAK", "card": self._ref("ack.correct_step")}],
                    confidence=confidence, model=model)}
            # Finished and right.
            item_id = f"q-{s.fp[:12]}"
            if ledger.assistance == 0 or ledger.assessed:
                self._save(s, ledger)
                return {"envelope": self._envelope(s, "acknowledge", [
                    {"type": "HIGHLIGHT", "target_id": last}, {"type": "SPEAK", "card": self._ref("ack.complete", v=s.question.var)}],
                    confidence=confidence, model=model),
                    "verdict": self._verdict(s, item_id, "correct", independent=ledger.assistance == 0,
                                             assistance=ledger.assistance, kind="procedural")}
            # Helped earlier: finish with an unseen transfer item to get independent evidence.
            region = self._region(req)
            if region is None:
                self._save(s, ledger)
                return {"envelope": self._envelope(s, "acknowledge", [
                    {"type": "SPEAK", "card": self._ref("ack.complete", v=s.question.var)}], model=model)}
            item = self._new_item(s, ledger, "assess")
            s.assess_item, s.phase = item, "wait_assess"
            ledger.assessed = True
            self._save(s, ledger)
            return {"envelope": self._envelope(s, "assessment", [
                {"type": "SPEAK", "card": self._ref("ack.complete", v=s.question.var)},
                {"type": "EQUATION", "region_id": region, "placement": "reserved_example",
                 "card": self._ref("assess.transfer", a=item.a, b=item.b, c=item.c, v=item.var)},
                self._wait(s, ["ink", "text"])], model=model),
                "verdict": self._verdict(s, item_id, "correct", independent=False, assistance=ledger.assistance,
                                         kind="procedural")}

        # A wrong step.
        k = verdict.first_error
        s.error_label = work_labels[k]
        s.error_class = verdict.error_class
        target = req["crop"]["labels"][s.error_label]
        line_no = _label_no(s.error_label)
        if verdict.error_class == "arithmetic_slip":
            if ledger.hints >= self.limits.hints_per_question:
                self._save(s, ledger)
                return {"envelope": self._fallback(s, "hint.limit")}
            ledger.hints += 1
            ledger.assistance += 1
            self._save(s, ledger)
            s.phase = "observe"
            return {"envelope": self._envelope(s, "hint", [
                {"type": "POINT", "target_id": target},
                {"type": "SPEAK", "card": self._ref("hint.recheck_arithmetic", line=line_no)},
                self._wait(s, ["ink"])], confidence=confidence, model=model)}
        probe = self.error_classes[verdict.error_class]["probe"]
        params = {"line": line_no} if "line" in self.pack.slot_params(self.pack.card_id, probe) else {"v": s.question.var}
        self._save(s, ledger)
        s.phase = "wait_diagnose"
        return {"envelope": self._envelope(s, "diagnose", [
            {"type": "POINT", "target_id": target, "duration_ms": 600},
            {"type": "CIRCLE", "target_id": target, "duration_ms": 900},
            {"type": "ASK", "checkpoint_id": "pending", "card": self._ref(probe, **params), "duration_ms": 2500},
            self._wait(s, ["ink", "voice", "text"])], confidence=confidence, model=model)}

    def _region(self, req: dict) -> str | None:
        return req["offered_regions"][0]["id"] if req["offered_regions"] else None

    def _new_item(self, s: Session, ledger: LedgerEntry, purpose: str) -> examples.Item:
        avoid = list(ledger.examples)
        if s.assess_item:
            avoid.append(s.assess_item.__dict__)
        item = examples.generate(self.family, protected=protected_numbers(s.question),
                                 original_numbers={int(v) for v in s.question.literals}, avoid=avoid,
                                 seed=f"{s.fp}:{purpose}:{len(avoid)}", original_var=s.question.var)
        ledger.examples.append({"a": item.a, "b": item.b, "c": item.c})
        return item

    def _verdict(self, s: Session, item_id: str, verdict: str, *, independent: bool, assistance: int, kind: str) -> dict:
        return {"verdict_id": f"v-{uuid.uuid4().hex[:12]}", "turn_id": f"turn-{s.turn_no}", "item_id": item_id,
                "item_version": "1", "concept_id": self.pack.card_id, "assessment_type": kind,
                "independent": independent, "assistance_count": 0 if independent else assistance,
                "assistance_source": "server_ledger", "verdict": verdict, "verification": "verified",
                "policy_version": POLICY_VERSION, "rubric_version": "1"}

    # ------------------------------------------------------------------ reply
    def _reply(self, s: Session, req: dict, spend: Any) -> dict:
        r = req["checkpoint_reply"]
        if s.checkpoint is None or r["checkpoint_id"] != s.checkpoint:
            raise TurnError("stale", 409, detail="that question is no longer open")
        s.checkpoint = None
        ledger = self._ledger(s)
        phase = s.phase

        if phase == "wait_assess":
            return self._assess(s, ledger, r["text"])

        if phase == "wait_diagnose":
            label = self._classify(r["text"], spend)
            if label == "asks_for_answer":
                s.phase = "wait_diagnose"
                return {"envelope": self._envelope(s, "hint", [
                    {"type": "SPEAK", "card": self._ref("ask.no_answer")}, self._wait(s, ["ink", "voice", "text"])])}
            if label == "slip":
                if ledger.hints >= self.limits.hints_per_question:
                    return {"envelope": self._fallback(s, "hint.limit")}
                ledger.hints += 1
                ledger.assistance += 1
                self._save(s, ledger)
                s.phase = "observe"
                return {"envelope": self._envelope(s, "hint", [
                    {"type": "SPEAK", "card": self._ref("hint.recheck_arithmetic", line=_label_no(s.error_label))},
                    self._wait(s, ["ink"])])}
            return self._start_example(s, ledger)

        if phase == "wait_example_1":
            ex = s.example
            s.phase = "wait_example_2"
            return {"envelope": self._envelope(s, "example", [
                {"type": "EQUATION", "region_id": s.example_region, "placement": "reserved_example",
                 "card": self._ref("example.step_result", a=ex.a, b=ex.b, d=ex.d, v=ex.var)},
                {"type": "ASK", "checkpoint_id": "pending", "card": self._ref("example.solve_divide", v=ex.var)},
                self._wait(s, ["ink", "voice", "text"])])}

        if phase == "wait_example_2":
            ex = s.example
            s.phase = "wait_return"
            return {"envelope": self._envelope(s, "return", [
                {"type": "SPEAK", "card": self._ref("example.final", v=ex.var, s=ex.solution)},
                {"type": "RETURN_TO_ORIGINAL", "target_id": req["question"]["object_id"]},
                {"type": "SPEAK", "card": self._ref("return.try_original")},
                self._wait(s, ["ink"])])}

        raise TurnError("stale", 409, detail="no question is open")

    def _start_example(self, s: Session, ledger: LedgerEntry) -> dict:
        region = self._region(self._req)
        if region is None or len(ledger.examples) >= self.limits.examples_per_question:
            return self._hint(s, self._req)
        try:
            ex = self._new_item(s, ledger, "example")
        except examples.NoDistinctItem:
            return self._hint(s, self._req)
        ledger.assistance += 1
        self._save(s, ledger)
        s.example, s.phase, s.example_region = ex, "wait_example_1", region
        p = dict(a=ex.a, b=ex.b, c=ex.c, v=ex.var)
        return {"envelope": self._envelope(s, "example", [
            {"type": "EQUATION", "region_id": region, "placement": "reserved_example", "card": self._ref("example.equation", **p)},
            {"type": "DRAW", "region_id": region, "placement": "reserved_example", "template": "balance_scale",
             "card": self._ref("example.balance", **p)},
            {"type": "ASK", "checkpoint_id": "pending", "card": self._ref("example.step_subtract", b=ex.b)},
            self._wait(s, ["ink", "voice", "text"])])}

    def _assess(self, s: Session, ledger: LedgerEntry, text: str) -> dict:
        item = s.assess_item
        s.phase = "observe"
        try:
            ok = solve(parse_equation(text)) == solve(parse_equation(item.as_text()))
            final = re.fullmatch(r"-?[a-z]=-?\d+|-?\d+=-?[a-z]", parse_equation(text).text) is not None
        except AlgebraError:
            ok, final = False, False
        correct = ok and final
        verdict = self._verdict(s, f"transfer-{item.a}-{item.b}-{item.c}", "correct" if correct else "incorrect",
                                independent=True, assistance=0, kind="transfer")
        if correct:
            env = self._envelope(s, "acknowledge", [{"type": "SPEAK", "card": self._ref("assess.result_correct")}])
        else:
            env = self._fallback(s, "assess.result_retry")
        return {"envelope": env, "verdict": verdict}

    # ------------------------------------------------------------------ hint
    def _hint(self, s: Session, req: dict) -> dict:
        if s.question is None:
            return {"envelope": self._fallback(s, "mark.show_working")}
        ledger = self._ledger(s)
        if ledger.hints >= self.limits.hints_per_question:
            return {"envelope": self._fallback(s, "hint.limit")}
        ledger.hints += 1
        ledger.assistance += 1
        self._save(s, ledger)
        slot = "hint.balance" if s.error_class == "operation_one_side" else "hint.inverse_operation"
        actions: list[dict] = []
        region = self._region(req)
        if s.error_label and req["crop"] and s.error_label in req["crop"]["labels"]:
            actions.append({"type": "POINT", "target_id": req["crop"]["labels"][s.error_label]})
        if region:
            actions.append({"type": "WRITE", "region_id": region, "placement": "concept_note", "card": self._ref(slot)})
        else:
            actions.append({"type": "SPEAK", "card": self._ref(slot)})
        actions.append(self._wait(s, ["ink"]))
        s.phase = "observe"
        return {"envelope": self._envelope(s, "hint", actions)}
