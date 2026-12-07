"""Tutor policy: the server side state machine of chapter 27, for the closed output alpha.

One active turn per session. WAIT ends a turn; the checkpoint is kept in the session and a
reply starts a new turn. Every reply envelope is built from card references, checked by the
gate, then checked again by contracts.validate exactly as the client will check it.
"""
from __future__ import annotations

import logging
import re
import threading
import time
import uuid
from dataclasses import dataclass, field
from fractions import Fraction
from typing import Any, Callable

from contracts.validate import ContractError, check_schema, validate_envelope

from . import examples, gate
from .algebra import AlgebraError, Equation, answer_key, check_lines, check_question, final_value_key, fingerprint, \
    parse_equation, protected_numbers, solve
from .content import Pack
from .ledger import DisclosureLedger, LedgerEntry
from .perception import KeywordClassifier, LineReading, ProviderUnavailable, ReplyClassifier, VisionProvider, \
    classify_reply, read_twice
from .store import Store

POLICY_VERSION = "policy-0.1"
log = logging.getLogger("tutor")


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
    final_values_per_answer: int = 4


@dataclass(frozen=True)
class Checkpoint:
    checkpoint_id: str
    accepted_inputs: tuple[str, ...]      # ("ink",) means "resolved by the next mark"
    issued_revision: int


REPLY_PHASES = ("wait_diagnose", "wait_example_1", "wait_example_2")


@dataclass
class Session:
    session_id: str
    token_hash: str
    page_id: str
    epoch: int = 0
    last_used: float = field(default_factory=time.time)
    question: Equation | None = None
    question_object: str | None = None
    fp: str | None = None            # question key (HMAC)
    ak: str | None = None            # answer key (HMAC of the solution)
    phase: str = "observe"           # observe, wait_diagnose, wait_example_1, wait_example_2, wait_mark, wait_assess
    checkpoint: Checkpoint | None = None
    open_ask: dict | None = None     # the card of the last ASK, repeated when an answer request is refused
    max_revision: int = -1           # highest page revision accepted (D18)
    error_label: str | None = None   # crop label of the error line, e.g. "L3"
    error_class: str | None = None
    example: examples.Item | None = None
    assess_item: examples.Item | None = None
    example_region: str | None = None
    student_numbers: set[int] = field(default_factory=set)
    idem: dict[str, tuple[str, dict]] = field(default_factory=dict)   # key -> (request digest, body), last 32
    lock: threading.Lock = field(default_factory=threading.Lock, repr=False, compare=False)
    turn_no: int = 0


def _label_no(label: str) -> int:
    return int(label[1:])


class Reservation:
    """Model spend reserved before a provider call; released when the call fails (D19)."""

    def __init__(self, release: Callable[[], None] | None = None) -> None:
        self._release = release

    def release(self) -> None:
        if self._release is not None:
            self._release()
            self._release = None

    def commit(self) -> None:
        self._release = None


class SpendBudget:
    """reserve(cents) raises TurnError('quota') when the monthly cap would be passed."""

    def __init__(self, reserve: Callable[[float], bool], release: Callable[[float], None]) -> None:
        self._reserve, self._release = reserve, release

    def reserve(self, cents: float) -> Reservation:
        if cents <= 0:
            return Reservation()
        if not self._reserve(cents):
            raise TurnError("quota", 429, detail="monthly model budget reached")
        return Reservation(lambda: self._release(cents))

    @classmethod
    def unlimited(cls) -> "SpendBudget":
        return cls(lambda c: True, lambda c: None)


@dataclass
class TurnContext:
    """Everything that belongs to one turn. Helpers get it as an argument; nothing about a
    request is stored on the shared Tutor (D04). Ledger charges are collected here and written
    only after the final envelope passed the gate (D14)."""
    req: dict
    image: bytes | None
    spend: "SpendBudget"
    turn_no: int
    q_charges: list[Callable[[LedgerEntry], None]] = field(default_factory=list)
    a_charges: list[Callable[[LedgerEntry], None]] = field(default_factory=list)
    blocked: bool = False


class Tutor:
    def __init__(self, pack: Pack, store: Store, vision: VisionProvider, replies: ReplyClassifier | None,
                 fp_key: bytes, limits: Limits | None = None) -> None:
        self.pack = pack
        self.store = store
        self.ledger = DisclosureLedger(store)
        self.vision = vision
        self.replies = replies or KeywordClassifier()
        self.fp_key = fp_key
        self.limits = limits or Limits()
        self.provider_timeout_s = 8.0
        self.family = pack.doc["example_families"]["distinct_integer_linear_equation"]
        self.error_classes = pack.doc["error_classes"]
        self.reply_labels = list(pack.doc["reply_labels"])

    # ------------------------------------------------------------------ entry
    def turn(self, s: Session, req: dict, image: bytes | None, spend: SpendBudget) -> dict:
        """Runs in a worker thread; the caller holds the session lock (one turn per session)."""
        try:
            check_schema("turn-request-2.1.schema.json", req)
        except ContractError as e:
            raise TurnError("bad_request", 422, detail=e.detail) from e
        if req["session_id"] != s.session_id or req["page_id"] != s.page_id:
            raise TurnError("forbidden", 403)
        if req["cancel_epoch"] < s.epoch:
            raise TurnError("epoch", 409)
        s.epoch = req["cancel_epoch"]
        _distinct_ids(req)
        if req["page_revision"] < s.max_revision:
            raise TurnError("stale", 409, detail="a later page revision was already answered")
        s.max_revision = req["page_revision"]

        s.turn_no += 1
        ctx = TurnContext(req, image, spend, s.turn_no)
        intent = req["intent"]
        if intent == "mark":
            body = self._mark(s, ctx)
        elif intent == "reply":
            body = self._reply(s, ctx)
        elif intent == "hint":
            body = self._hint(s, ctx)
        else:
            body = self._ask(s, ctx)
        try:
            check_schema("turn-response-2.1.schema.json", body)   # what the client will check
        except ContractError as e:
            log.warning("response_self_check_failed code=%s", e.code)
            ctx.blocked = True
            body = {"envelope": self._fallback(s, ctx, "fallback.try_again")}
        self._commit(s, ctx)
        s.last_used = time.time()
        return body

    def _commit(self, s: Session, ctx: TurnContext) -> None:
        """Charge what was delivered: the ledger is written once, after the envelope is final."""
        if ctx.blocked:
            return
        for kind, k, charges in (("q", s.fp, ctx.q_charges), ("a", s.ak, ctx.a_charges)):
            if charges and k:
                self.ledger.update(s.token_hash, (kind, k), lambda e, cs=charges: [c(e) for c in cs])

    # ------------------------------------------------------------------ helpers
    def _read(self, s: Session) -> LedgerEntry:
        """A snapshot with this turn's pending charges not yet applied."""
        return self.ledger.read(s.token_hash, ("q", s.fp)) if s.fp else LedgerEntry()

    def _read_answer(self, s: Session) -> LedgerEntry:
        return self.ledger.read(s.token_hash, ("a", s.ak)) if s.ak else LedgerEntry()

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

    def _head(self, s: Session, ctx: TurnContext, purpose: str) -> dict:
        return {
            "protocol_version": "2.1", "event_id": f"evt-{uuid.uuid4().hex[:16]}", "session_id": s.session_id,
            "turn_id": f"turn-{ctx.turn_no}", "page_id": s.page_id, "page_revision": ctx.req["page_revision"],
            "cancel_epoch": ctx.req["cancel_epoch"], "purpose": purpose, "policy_version": POLICY_VERSION,
        }

    def _envelope(self, s: Session, ctx: TurnContext, purpose: str, actions: list[dict], *,
                  verification: str = "verified", confidence: str = "not_applicable", model: str = "none") -> dict:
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
            **self._head(s, ctx, purpose),
            "model_version": model, "gate_version": gate.GATE_VERSION, "gate_decision_id": "pending",
            "pack_sha256": self.pack.sha256, "verification_status": verification, "confidence": confidence,
            "interrupt_policy": "cancel_on_edit_or_stop", "actions": out,
        }
        if s.question is not None:
            try:
                decision = gate.check(env, self.pack, protected_numbers(s.question), s.student_numbers)
            except gate.GateBlock:
                ctx.blocked = True  # nothing is delivered, so nothing is charged
                return self._fallback(s, ctx, "fallback.try_again")
            env["gate_decision_id"] = decision.decision_id
        else:
            env["gate_decision_id"] = f"gd-none-{uuid.uuid4().hex[:8]}"
        try:
            validate_envelope(env, self._ctx(ctx.req, s))  # the same rules the client applies
        except ContractError as e:
            # The server's own envelope failed the client's rules: never a 500 (D08).
            log.warning("self_check_failed code=%s", e.code)
            ctx.blocked = True
            return self._fallback(s, ctx, "fallback.try_again")
        return env

    def _fallback(self, s: Session, ctx: TurnContext, slot: str) -> dict:
        s.phase, s.checkpoint = "observe", None  # a fallback always ends the current flow
        env = {
            **self._head(s, ctx, "fallback"),
            "model_version": "none", "gate_version": gate.GATE_VERSION, "gate_decision_id": f"gd-fb-{uuid.uuid4().hex[:8]}",
            "pack_sha256": self.pack.sha256, "verification_status": "not_applicable", "confidence": "not_applicable",
            "interrupt_policy": "cancel_on_edit_or_stop",
            "actions": [{"seq": 1, "type": "SPEAK", "start_ms": 0, "duration_ms": 1500, "card": self.pack.ref(slot)}],
        }
        validate_envelope(env, self._ctx(ctx.req, s))
        return env

    def _body(self, ctx: TurnContext, env: dict, verdict: dict | None = None) -> dict:
        """A verdict is sent only with the envelope it belongs to; a blocked envelope has none."""
        if verdict is None or ctx.blocked:
            return {"envelope": env}
        return {"envelope": env, "verdict": verdict}

    def _ref(self, slot: str, **p: Any) -> dict:
        return self.pack.ref(slot, **p)

    def _wait(self, s: Session, ctx: TurnContext, inputs: list[str]) -> dict:
        """A WAIT after an ASK accepts voice and text; a WAIT with only ink is resolved by the
        next mark (D11). The accepted inputs are kept with the checkpoint."""
        cp = Checkpoint(f"cp-{uuid.uuid4().hex[:10]}", tuple(inputs), ctx.req["page_revision"])
        s.checkpoint = cp
        return {"type": "WAIT", "checkpoint_id": cp.checkpoint_id, "accepted_inputs": list(inputs)}

    def _ask_action(self, s: Session, card: dict, **extra: Any) -> dict:
        s.open_ask = card
        return {"type": "ASK", "checkpoint_id": "pending", "card": card, **extra}

    def _refuse_answer(self, s: Session, ctx: TurnContext) -> dict:
        """No answer, ever. While a question to the student is open, ask it again and keep
        the phase; otherwise the next mark resolves the WAIT."""
        if s.phase in REPLY_PHASES and s.open_ask is not None:
            purpose = "hint" if s.open_ask["slot"].startswith("probe.") else "example"
            return {"envelope": self._envelope(s, ctx, purpose, [
                {"type": "SPEAK", "card": self._ref("ask.no_answer")}, self._ask_action(s, s.open_ask),
                self._wait(s, ctx, ["voice", "text"])])}
        s.phase = "observe"
        return {"envelope": self._envelope(s, ctx, "hint", [{"type": "SPEAK", "card": self._ref("ask.no_answer")},
                                                             self._wait(s, ctx, ["ink"])])}

    def _ask(self, s: Session, ctx: TurnContext) -> dict:
        text = ctx.req["ask_text"]
        if s.question is None:
            return {"envelope": self._fallback(s, ctx, "mark.show_working")}
        label = self._classify(text, ctx.spend)
        if label == "asks_for_answer":
            return self._refuse_answer(s, ctx)
        return self._hint(s, ctx)

    def _classify(self, text: str, spend: SpendBudget) -> str:
        res = spend.reserve(self.replies.cost_cents_per_call)
        try:
            label = classify_reply(self.replies, text, self.reply_labels)
            res.commit()
            return label
        except ProviderUnavailable:
            res.release()
            return classify_reply(KeywordClassifier(), text, self.reply_labels)

    # ------------------------------------------------------------------ mark
    def _readings(self, ctx: TurnContext) -> dict[str, LineReading]:
        req, image, spend = ctx.req, ctx.image, ctx.spend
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
            res = spend.reserve(2 * self.vision.cost_cents_per_call)
            try:
                for r in read_twice(self.vision, image, unread, timeout_s=self.provider_timeout_s):
                    out[r.label] = r
            except ProviderUnavailable as e:
                res.release()
                raise TurnError("offline", 503, detail=str(e)) from e
            res.commit()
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
            s.ak = answer_key(q, self.fp_key)
            s.student_numbers = {int(v) for v in q.literals}
        s.question_object = object_id
        return q

    def _mark(self, s: Session, ctx: TurnContext) -> dict:
        req = ctx.req
        readings = self._readings(ctx)
        labels = list(readings)
        first = readings[labels[0]]
        if first.problem is not None:
            return {"envelope": self._fallback(s, ctx, "fallback.unsupported")}
        if first.text is None:
            # The question line itself is unsure: gate the candidates with the session's current
            # question, if there is one (a new question's answer is not known yet).
            self._clarify(s, None, readings, [{"label": first.label, "candidates": list(first.candidates),
                                               "problem": "unsure"}])
        qtext, work_labels = first.text, labels[1:]
        try:
            self._set_question(s, qtext, req["question"]["object_id"])
        except TurnError as e:
            if e.code == "unsupported":
                return {"envelope": self._fallback(s, ctx, "fallback.unsupported")}
            raise
        unsure = [readings[l] for l in work_labels if readings[l].text is None]
        if unsure:
            self._clarify(s, s.question, readings, [{"label": r.label, "candidates": list(r.candidates),
                                                     "problem": r.problem or "unsure"} for r in unsure])
        # Perception succeeded: this mark closes any open checkpoint (D07).
        s.checkpoint, s.open_ask = None, None
        if s.phase != "observe":
            s.phase = "observe"
        texts = [readings[l].text for l in work_labels]
        confidence = "high" if all(readings[l].confidence == "high" for l in work_labels) else "medium"
        typed = set(req.get("confirmed_lines") or {}) | ({labels[0]} if req["question"]["confirmed_text"] else set())
        model = self.vision.model_version if any(l not in typed for l in labels) else "none"
        ledger = self._read(s)
        verdict = check_lines(s.question, texts)
        for i, res in enumerate(verdict.lines):
            if res.status == "valid":
                s.student_numbers |= {int(v) for v in parse_equation(texts[i]).literals}

        steps = [l for l, res in zip(work_labels, verdict.lines) if res.status != "check"]
        if not work_labels or (not steps and verdict.first_error is None):
            return {"envelope": self._fallback(s, ctx, "mark.show_working")}

        # The oracle rule (D02): counted per answer key, so a restated, rewritten or scaled
        # question shares the counts (D09). Only HMACs of the final values are stored.
        decision = gate.oracle(verdict, self._read_answer(s),
                               tuple(final_value_key(v, self.fp_key) for v in verdict.final_values),
                               bare_answer_checks=self.limits.bare_answer_checks,
                               final_values_per_answer=self.limits.final_values_per_answer)
        if decision.charge_bare:
            ctx.a_charges.append(lambda e: setattr(e, "bare_checks", e.bare_checks + 1))
        if decision.new_final_keys:
            ctx.a_charges.append(lambda e, ks=decision.new_final_keys: e.final_keys.extend(
                k for k in ks if k not in e.final_keys))
        if not decision.judge_final:
            slot = "mark.show_working" if decision.reason == "bare_limit" else "mark.final_limit"
            return {"envelope": self._fallback(s, ctx, slot)}

        if verdict.first_error is not None and verdict.lines[verdict.first_error].status == "unreadable":
            bad = work_labels[verdict.first_error]
            self._clarify(s, s.question, readings, [{"label": bad, "candidates": list(readings[bad].candidates),
                                                     "problem": verdict.lines[verdict.first_error].code}])

        if verdict.error_class == "final_without_working":
            # A guess: ask for the working; nothing is charged and nothing is judged (D06). When
            # the hints for this question are used up, the hint limit card says so and also asks
            # for a step.
            slot = "hint.limit" if ledger.hints >= self.limits.hints_per_question else "mark.show_working"
            return {"envelope": self._fallback(s, ctx, slot)}

        # Evidence (D03, D05): the first judged attempt on the item is the one that can be
        # independent; later attempts give a verdict only when they complete the work. A correct
        # but unfinished submission is not judged.
        judged = verdict.first_error is not None or verdict.complete
        item_id = f"q-{s.fp[:12]}"
        evidence = None
        if judged:
            first = ledger.first_attempt == "none"
            independent = first and ledger.assistance_total == 0
            if first:
                result = "correct" if verdict.complete else "incorrect"
                ctx.q_charges.append(lambda e, r=result: setattr(e, "first_attempt", r) if e.first_attempt == "none" else None)
            if first or verdict.complete:
                evidence = self._verdict(ctx, item_id, "correct" if verdict.complete else "incorrect",
                                         independent=independent, assistance=ledger.assistance_total, kind="procedural")

        if verdict.first_error is None:
            last = req["crop"]["labels"][steps[-1]]   # the last step, not a check line
            if not verdict.complete:
                return {"envelope": self._envelope(s, ctx, "acknowledge", [
                    {"type": "HIGHLIGHT", "target_id": last}, {"type": "SPEAK", "card": self._ref("ack.correct_step")}],
                    confidence=confidence, model=model)}
            # Finished and right.
            assistance = ledger.assistance_total
            if assistance == 0 or ledger.transfer_state != "none":
                env = self._envelope(s, ctx, "acknowledge", [
                    {"type": "HIGHLIGHT", "target_id": last},
                    {"type": "SPEAK", "card": self._ref("ack.complete", v=s.question.var)}],
                    confidence=confidence, model=model)
                return self._body(ctx, env, evidence)
            # Helped earlier: finish with an unseen transfer item to get independent evidence.
            region = self._region(req)
            if region is None:
                env = self._envelope(s, ctx, "acknowledge", [
                    {"type": "SPEAK", "card": self._ref("ack.complete", v=s.question.var)}], model=model)
                return self._body(ctx, env, evidence)
            try:
                item = self._new_item(s, ctx, ledger, "assess")
            except examples.NoDistinctItem:
                # No distinct transfer item exists for this question (D08): finish without one.
                env = self._envelope(s, ctx, "acknowledge", [
                    {"type": "HIGHLIGHT", "target_id": last},
                    {"type": "SPEAK", "card": self._ref("ack.complete", v=s.question.var)}], model=model)
                return self._body(ctx, env, evidence)
            s.assess_item, s.phase = item, "wait_assess"
            ctx.q_charges.append(lambda e: setattr(e, "transfer_state", "issued"))
            env = self._envelope(s, ctx, "assessment", [
                {"type": "SPEAK", "card": self._ref("ack.complete", v=s.question.var)},
                {"type": "EQUATION", "region_id": region, "placement": "reserved_example",
                 "card": self._ref("assess.transfer", a=item.a, b=item.b, c=item.c, v=item.var)},
                self._wait(s, ctx, ["ink", "text"])], model=model)
            return self._body(ctx, env, evidence)

        # A wrong step.
        k = verdict.first_error
        s.error_label = work_labels[k]
        s.error_class = verdict.error_class
        target = req["crop"]["labels"][s.error_label]
        line_no = _label_no(s.error_label)
        if verdict.error_class == "arithmetic_slip":
            if ledger.hints >= self.limits.hints_per_question:
                return self._body(ctx, self._fallback(s, ctx, "hint.limit"), evidence)
            ctx.q_charges.append(_hint_charge("recheck"))
            s.phase = "observe"
            env = self._envelope(s, ctx, "hint", [
                {"type": "POINT", "target_id": target},
                {"type": "SPEAK", "card": self._ref("hint.recheck_arithmetic", line=line_no)},
                self._wait(s, ctx, ["ink"])], confidence=confidence, model=model)
            return self._body(ctx, env, evidence)
        probe = self.error_classes[verdict.error_class]["probe"]
        params = {"line": line_no} if "line" in self.pack.slot_params(self.pack.card_id, probe) else {"v": s.question.var}
        s.phase = "wait_diagnose"
        ctx.q_charges.append(lambda e: e.charge("feedback"))  # a circled line and a probe is help (D03)
        env = self._envelope(s, ctx, "diagnose", [
            {"type": "POINT", "target_id": target, "duration_ms": 600},
            {"type": "CIRCLE", "target_id": target, "duration_ms": 900},
            self._ask_action(s, self._ref(probe, **params), duration_ms=2500),
            self._wait(s, ctx, ["voice", "text"])], confidence=confidence, model=model)
        return self._body(ctx, env, evidence)

    def _clarify(self, s: Session, question: Equation | None, readings: dict[str, LineReading],
                 lines: list[dict]) -> None:
        """Every clarify body leaves through the gate (D01): candidates holding a protected
        number that the student has not typed or agreed in this request are dropped."""
        q = question if question is not None else s.question
        agreed: set[int] = set()
        for r in readings.values():
            if r.text is not None:
                agreed |= {int(v) for v in parse_equation(r.text).literals}
        if q is None:
            out = gate.filter_clarify(lines, None, frozenset(), frozenset(agreed))
        else:
            out = gate.filter_clarify(lines, protected_numbers(q), frozenset(int(v) for v in q.literals),
                                      frozenset(agreed))
        raise TurnError("clarify", 422, lines=out)

    def _region(self, req: dict) -> str | None:
        return req["offered_regions"][0]["id"] if req["offered_regions"] else None

    def _new_item(self, s: Session, ctx: TurnContext, ledger: LedgerEntry, purpose: str) -> examples.Item:
        avoid = list(ledger.examples) + list(ledger.transfers)
        if s.assess_item:
            avoid.append({"a": s.assess_item.a, "b": s.assess_item.b, "c": s.assess_item.c})
        item = examples.generate(self.family, protected=protected_numbers(s.question),
                                 original_numbers={int(v) for v in s.question.literals}, avoid=avoid,
                                 seed=f"{s.fp}:{purpose}:{len(avoid)}", original_var=s.question.var)
        shown = {"a": item.a, "b": item.b, "c": item.c}
        if purpose == "assess":
            ctx.q_charges.append(lambda e: e.transfers.append(shown))
        else:
            ctx.q_charges.append(lambda e: e.examples.append(shown))
        return item

    def _verdict(self, ctx: TurnContext, item_id: str, verdict: str, *, independent: bool, assistance: int,
                 kind: str) -> dict:
        return {"verdict_id": f"v-{uuid.uuid4().hex[:12]}", "turn_id": f"turn-{ctx.turn_no}", "item_id": item_id,
                "item_version": "1", "concept_id": self.pack.card_id, "assessment_type": kind,
                "independent": independent, "assistance_count": 0 if independent else assistance,
                "assistance_source": "server_ledger", "verdict": verdict, "verification": "verified",
                "policy_version": POLICY_VERSION, "rubric_version": "1"}

    # ------------------------------------------------------------------ reply
    def _reply(self, s: Session, ctx: TurnContext) -> dict:
        req = ctx.req
        r = req["checkpoint_reply"]
        if s.checkpoint is None or r["checkpoint_id"] != s.checkpoint.checkpoint_id:
            raise TurnError("stale", 409, detail="that question is no longer open")
        if r["input"] not in s.checkpoint.accepted_inputs:
            # An ink only WAIT is resolved by the next mark, and a question is answered in
            # voice or text (D11).
            raise TurnError("wrong_input", 409, accepted_inputs=list(s.checkpoint.accepted_inputs))
        s.checkpoint = None
        ledger = self._read(s)
        phase = s.phase

        if phase == "wait_assess":
            return self._assess(s, ctx, r["text"])

        if phase == "wait_diagnose":
            label = self._classify(r["text"], ctx.spend)
            if label == "asks_for_answer":
                return self._refuse_answer(s, ctx)
            if label == "slip":
                if ledger.hints >= self.limits.hints_per_question:
                    return {"envelope": self._fallback(s, ctx, "hint.limit")}
                ctx.q_charges.append(_hint_charge("recheck"))
                s.phase = "observe"
                return {"envelope": self._envelope(s, ctx, "hint", [
                    {"type": "SPEAK", "card": self._ref("hint.recheck_arithmetic", line=_label_no(s.error_label))},
                    self._wait(s, ctx, ["ink"])])}
            return self._start_example(s, ctx, ledger)

        if phase == "wait_example_1":
            ex = s.example
            s.phase = "wait_example_2"
            return {"envelope": self._envelope(s, ctx, "example", [
                {"type": "EQUATION", "region_id": s.example_region, "placement": "reserved_example",
                 "card": self._ref("example.step_result", a=ex.a, b=ex.b, d=ex.d, v=ex.var)},
                self._ask_action(s, self._ref("example.solve_divide", v=ex.var)),
                self._wait(s, ctx, ["voice", "text"])])}

        if phase == "wait_example_2":
            ex = s.example
            s.phase, s.open_ask = "wait_mark", None
            return {"envelope": self._envelope(s, ctx, "return", [
                {"type": "SPEAK", "card": self._ref("example.final", v=ex.var, s=ex.solution)},
                {"type": "RETURN_TO_ORIGINAL", "target_id": req["question"]["object_id"]},
                {"type": "SPEAK", "card": self._ref("return.try_original")},
                self._wait(s, ctx, ["ink"])])}

        raise TurnError("stale", 409, detail="no question is open")

    def _start_example(self, s: Session, ctx: TurnContext, ledger: LedgerEntry) -> dict:
        region = self._region(ctx.req)
        if region is None or len(ledger.examples) >= self.limits.examples_per_question:
            return self._hint(s, ctx)
        try:
            ex = self._new_item(s, ctx, ledger, "example")
        except examples.NoDistinctItem:
            return self._hint(s, ctx)
        ctx.q_charges.append(lambda e: e.charge("example"))
        s.example, s.phase, s.example_region = ex, "wait_example_1", region
        p = dict(a=ex.a, b=ex.b, c=ex.c, v=ex.var)
        return {"envelope": self._envelope(s, ctx, "example", [
            {"type": "EQUATION", "region_id": region, "placement": "reserved_example", "card": self._ref("example.equation", **p)},
            {"type": "DRAW", "region_id": region, "placement": "reserved_example", "template": "balance_scale",
             "card": self._ref("example.balance", **p)},
            self._ask_action(s, self._ref("example.step_subtract", b=ex.b)),
            self._wait(s, ctx, ["voice", "text"])])}

    def _assess(self, s: Session, ctx: TurnContext, text: str) -> dict:
        item = s.assess_item
        s.phase = "observe"
        try:
            ok = solve(parse_equation(text)) == solve(parse_equation(item.as_text()))
            final = re.fullmatch(r"-?[a-z]=-?\d+|-?\d+=-?[a-z]", parse_equation(text).text) is not None
        except AlgebraError:
            ok, final = False, False
        correct = ok and final
        ctx.q_charges.append(lambda e: setattr(e, "transfer_state", "answered"))
        verdict = self._verdict(ctx, f"transfer-{item.a}-{item.b}-{item.c}", "correct" if correct else "incorrect",
                                independent=True, assistance=0, kind="transfer")
        if correct:
            env = self._envelope(s, ctx, "acknowledge", [{"type": "SPEAK", "card": self._ref("assess.result_correct")}])
        else:
            env = self._fallback(s, ctx, "assess.result_retry")
        return self._body(ctx, env, verdict)

    # ------------------------------------------------------------------ hint
    def _hint(self, s: Session, ctx: TurnContext) -> dict:
        req = ctx.req
        if s.question is None:
            return {"envelope": self._fallback(s, ctx, "mark.show_working")}
        ledger = self._read(s)
        if ledger.hints >= self.limits.hints_per_question:
            return {"envelope": self._fallback(s, ctx, "hint.limit")}
        ctx.q_charges.append(_hint_charge("hint"))
        slot = "hint.balance" if s.error_class == "operation_one_side" else "hint.inverse_operation"
        actions: list[dict] = []
        region = self._region(req)
        if s.error_label and req["crop"] and s.error_label in req["crop"]["labels"]:
            actions.append({"type": "POINT", "target_id": req["crop"]["labels"][s.error_label]})
        if region:
            actions.append({"type": "WRITE", "region_id": region, "placement": "concept_note", "card": self._ref(slot)})
        else:
            actions.append({"type": "SPEAK", "card": self._ref(slot)})
        actions.append(self._wait(s, ctx, ["ink"]))
        s.phase, s.open_ask = "observe", None
        return {"envelope": self._envelope(s, ctx, "hint", actions)}


def _distinct_ids(req: dict) -> None:
    """Crop label IDs, the question object ID and offered region IDs name different objects;
    a request that reuses one would make a target ambiguous (D08)."""
    ids = list((req["crop"] or {}).get("labels", {}).values()) + [req["question"]["object_id"]] + \
        [r["id"] for r in req["offered_regions"]]
    if len(ids) != len(set(ids)):
        raise TurnError("bad_request", 422, detail="object IDs in the request must be distinct")


def _hint_charge(kind: str) -> Callable[[LedgerEntry], None]:
    def apply(e: LedgerEntry) -> None:
        e.hints += 1
        e.charge(kind)
    return apply
