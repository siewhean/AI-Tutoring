"""Turn orchestrator (ARCHITECTURE 3.2): runs one turn through the engines in a fixed order.

perception -> router and vault -> verifier -> gate oracle -> assessment -> diagnosis ->
policy.decide -> planner -> gate -> self check -> commit (ledger charges and session state).

It is the only writer of session state during a turn, and nothing about a request is stored on
the shared runner (D04). Ledger charges are written once, after the final envelope passed the
gate and the self check (D14). An unexpected exception in an engine becomes fallback.try_again,
never a 500 (D08).
"""
from __future__ import annotations

import logging
import threading
import time
import uuid
from dataclasses import dataclass, field
from typing import Any, Callable

from contracts.validate import ContractError, check_schema, validate_envelope

from . import examples, gate
from .algebra import parse_equation
from .assessment import AssessmentEngine, AssessmentItemRef
from .content import Pack
from .curriculum import CurriculumPack
from .diagnosis import DiagnosticEngine, Hypothesis
from .ledger import DisclosureLedger, LedgerEntry
from .perception import KeywordClassifier, LineReading, ProviderUnavailable, ReplyClassifier, VisionProvider, \
    classify_reply, read_twice
from .planner import FALLBACK_SLOTS, EnvelopeDraft, EnvelopeHead, Planner, SafeFacts
from .policy import POLICY_VERSION, REPLY_PHASES, Act, BudgetView, Charge, Decision, MarkFacts, Phase, PolicyInput, \
    decide
from .router import AlgebraLinearAdapter, SubjectRouter, Unsupported
from .store import Store
from .vault import SolutionVault

log = logging.getLogger("tutor")


class TurnError(Exception):
    """A typed outcome that is not an envelope: clarify, unsupported, stale, epoch, quota,
    forbidden, expired, offline, disabled, bad_request, wrong_input, busy."""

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
    transfers_per_question: int = 2


@dataclass(frozen=True)
class Checkpoint:
    checkpoint_id: str
    accepted_inputs: tuple[str, ...]      # ("ink",) means "resolved by the next mark"
    issued_revision: int


@dataclass
class Session:
    """SessionState of ARCHITECTURE 3.1. Memory only; the vault is never serialised."""
    session_id: str
    token_hash: str
    page_id: str
    epoch: int = 0
    last_used: float = field(default_factory=time.time)
    vault: SolutionVault | None = None
    question_object: str | None = None
    phase: Phase = Phase.OBSERVE
    checkpoint: Checkpoint | None = None
    open_ask: dict | None = None          # the card of the open ASK, repeated when an answer request is refused
    max_revision: int = -1                # highest page revision accepted (D18)
    error_label: str | None = None        # crop label of the error line, e.g. "L3"
    error_class: str | None = None
    hypothesis: Hypothesis | None = None  # labels only, never reply text
    diagnosed_errors: set[tuple[str, str | None]] = field(default_factory=set)
    example: examples.Item | None = None
    pending: AssessmentItemRef | None = None   # the open transfer item, until answered, stopped or replaced
    assess_item: examples.Item | None = None   # its params
    seen_items: dict = field(default_factory=dict)   # review items this session: key -> [baseline, judged]
    example_region: str | None = None
    student_numbers: set[int] = field(default_factory=set)
    idem: dict[str, tuple[str, dict]] = field(default_factory=dict)   # key -> (request digest, body), last 32
    lock: threading.Lock = field(default_factory=threading.Lock, repr=False, compare=False)
    turn_no: int = 0

    @property
    def fp(self) -> str | None:           # question key (HMAC)
        return self.vault.question_key if self.vault else None

    @property
    def ak(self) -> str | None:           # answer key (HMAC of the solution)
        return self.vault.answer_key if self.vault else None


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
    request is stored on the shared runner (D04). Ledger charges are collected here and written
    only after the final envelope passed the gate (D14)."""
    req: dict
    image: bytes | None
    spend: SpendBudget
    turn_no: int
    q_charges: list[Callable[[LedgerEntry], None]] = field(default_factory=list)
    a_charges: list[Callable[[LedgerEntry], None]] = field(default_factory=list)
    x_charges: list[tuple[tuple[str, str], Callable[[LedgerEntry], None]]] = field(default_factory=list)
    blocked: bool = False
    model: str = "none"
    confidence: str = "not_applicable"


class TurnRunner:
    def __init__(self, pack: Pack, store: Store, vision: VisionProvider, replies: ReplyClassifier | None,
                 fp_key: bytes, limits: Limits | None = None) -> None:
        self.pack = pack
        self.curriculum = CurriculumPack(pack)
        self.store = store
        self.ledger = DisclosureLedger(store)
        self.router = SubjectRouter([AlgebraLinearAdapter(self.curriculum)])
        self.planner = Planner(self.curriculum)
        self.assessment = AssessmentEngine(self.curriculum, fp_key, POLICY_VERSION)
        self.diagnosis = DiagnosticEngine(self.curriculum)
        self.vision = vision
        self.replies = replies or KeywordClassifier()
        self.fp_key = fp_key
        self.limits = limits or Limits()
        self.provider_timeout_s = 8.0
        self.reply_labels = self.curriculum.reply_labels()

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
        try:
            if intent == "mark":
                body = self._mark(s, ctx)
            elif intent == "reply":
                body = self._reply(s, ctx)
            elif intent == "hint":
                body = self._hint(s, ctx)
            else:
                body = self._ask(s, ctx)
        except TurnError:
            raise
        except Exception as e:  # noqa: BLE001 - an engine fault is a fallback, never a 500 (D08)
            log.warning("engine_fault type=%s", type(e).__name__)
            ctx.blocked = True
            body = {"envelope": self._fallback(s, ctx, Act.TRY_AGAIN)}
        try:
            check_schema("turn-response-2.1.schema.json", body)   # what the client will check
        except ContractError as e:
            log.warning("response_self_check_failed code=%s", e.code)
            ctx.blocked = True
            body = {"envelope": self._fallback(s, ctx, Act.TRY_AGAIN)}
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
        for key, fn in ctx.x_charges:
            self.ledger.update(s.token_hash, key, fn)

    # ------------------------------------------------------------------ envelopes
    def _read(self, s: Session) -> LedgerEntry:
        """A snapshot with this turn's pending charges not yet applied."""
        return self.ledger.read(s.token_hash, ("q", s.fp)) if s.fp else LedgerEntry()

    def _read_answer(self, s: Session) -> LedgerEntry:
        return self.ledger.read(s.token_hash, ("a", s.ak)) if s.ak else LedgerEntry()

    def _budgets(self, e: LedgerEntry) -> BudgetView:
        return BudgetView(hints_left=max(0, self.limits.hints_per_question - e.hints),
                          examples_left=max(0, self.limits.examples_per_question - len(e.examples)),
                          assistance_so_far=e.assistance_total,
                          hints_given=e.assistance.get("hint", 0))

    def _validation_ctx(self, req: dict, s: Session) -> dict:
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

    def _head(self, s: Session, ctx: TurnContext) -> EnvelopeHead:
        return EnvelopeHead(s.session_id, f"turn-{ctx.turn_no}", s.page_id, ctx.req["page_revision"],
                            ctx.req["cancel_epoch"], self.pack.sha256, ctx.model, ctx.confidence)

    def _fallback(self, s: Session, ctx: TurnContext, act: Act) -> dict:
        """A fallback always ends the current flow. Fixed cards with no params; not gated."""
        s.phase, s.checkpoint, s.open_ask = Phase.OBSERVE, None, None
        # Built without Planner.compile, so a planner fault still has a way out.
        draft = EnvelopeDraft("fallback", ({"type": "SPEAK", "card": self.pack.ref(FALLBACK_SLOTS[act])},), ())
        env = self.planner.finish(draft, self._head(s, ctx), None, f"gd-fb-{uuid.uuid4().hex[:8]}", gate.GATE_VERSION)
        validate_envelope(env, self._validation_ctx(ctx.req, s))
        return env

    def _emit(self, s: Session, ctx: TurnContext, d: Decision, facts: SafeFacts,
              verdict: dict | None = None) -> dict:
        """Plan, gate, self check, then (only then) move the session on and register the charge."""
        draft = self.planner.compile(d.act, facts)
        if draft.purpose == "fallback":
            return self._body(ctx, self._fallback(s, ctx, d.act), verdict)
        cp = Checkpoint(f"cp-{uuid.uuid4().hex[:10]}", draft.wait_inputs, ctx.req["page_revision"]) \
            if draft.wait_inputs else None
        env = self.planner.finish(draft, self._head(s, ctx), cp.checkpoint_id if cp else None, "pending",
                                  gate.GATE_VERSION)
        try:
            if s.vault is not None:
                env["gate_decision_id"] = gate.check(env, self.pack, s.vault.protected().values,
                                                     s.student_numbers).decision_id
            else:
                env["gate_decision_id"] = f"gd-none-{uuid.uuid4().hex[:8]}"
        except gate.GateBlock as e:
            log.info("gate_block code=%s", e.code)
            ctx.blocked = True   # nothing is delivered, so nothing is charged
            return {"envelope": self._fallback(s, ctx, Act.TRY_AGAIN)}
        try:
            validate_envelope(env, self._validation_ctx(ctx.req, s))   # the same rules the client applies
        except ContractError as e:
            # The server's own envelope failed the client's rules: never a 500 (D08).
            log.warning("self_check_failed code=%s", e.code)
            ctx.blocked = True
            return {"envelope": self._fallback(s, ctx, Act.TRY_AGAIN)}
        s.phase, s.checkpoint = d.next_phase, cp
        asks = [a["card"] for a in draft.actions if a["type"] == "ASK"]
        s.open_ask = asks[0] if asks else None
        if d.charge is not None:
            ctx.q_charges.append(self._charge(d.charge, facts))
        return self._body(ctx, env, verdict)

    @staticmethod
    def _charge(c: Charge, facts: SafeFacts) -> Callable[[LedgerEntry], None]:
        item = {"a": facts.item.a, "b": facts.item.b, "c": facts.item.c} if facts.item else None

        def apply(e: LedgerEntry) -> None:
            if c.kind in ("hint", "recheck"):
                e.hints += 1
            if c.kind == "example":
                e.examples.append(item)
            if c.kind == "transfer_issued":
                e.transfers.append(item)
                e.transfer_state = "issued"
            else:
                e.charge(c.kind)
        return apply

    @staticmethod
    def _body(ctx: TurnContext, env: dict, verdict: dict | None = None) -> dict:
        """A verdict is sent only with the envelope it belongs to; a blocked envelope has none."""
        if verdict is None or ctx.blocked:
            return {"envelope": env}
        return {"envelope": env, "verdict": verdict}

    def _verdict(self, ctx: TurnContext, item_id: str, verdict: str, *, independent: bool, assistance: int,
                 kind: str) -> dict:
        return {"verdict_id": f"v-{uuid.uuid4().hex[:12]}", "turn_id": f"turn-{ctx.turn_no}", "item_id": item_id,
                "item_version": "1", "concept_id": self.pack.card_id, "assessment_type": kind,
                "independent": independent, "assistance_count": 0 if independent else assistance,
                "assistance_source": "server_ledger", "verdict": verdict, "verification": "verified",
                "policy_version": POLICY_VERSION, "rubric_version": "1"}

    def _classify(self, text: str, spend: SpendBudget) -> str:
        res = spend.reserve(self.replies.cost_cents_per_call)
        try:
            label = classify_reply(self.replies, text, self.reply_labels)
            res.commit()
            return label
        except ProviderUnavailable:
            res.release()
            return classify_reply(KeywordClassifier(), text, self.reply_labels)

    @staticmethod
    def _region(req: dict) -> str | None:
        return req["offered_regions"][0]["id"] if req["offered_regions"] else None

    def _error_target(self, s: Session, req: dict) -> str | None:
        crop = req["crop"]
        if s.error_label and crop and s.error_label in crop["labels"]:
            return crop["labels"][s.error_label]
        return None

    def _hint_slot(self, s: Session) -> str:
        return (self.curriculum.error_class(s.error_class).hint if s.error_class else None) or "hint.inverse_operation"

    # ------------------------------------------------------------------ perception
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
                except Exception as e:  # noqa: BLE001 - AlgebraError: the student retypes it
                    raise TurnError("clarify", 422, lines=[{"label": l, "candidates": [],
                                                            "problem": getattr(e, "code", "unreadable")}]) from e
                out[l] = LineReading(l, (eq.text,), eq.text, "high")
        return {l: out[l] for l in labels}

    def _clarify(self, s: Session, vault: SolutionVault | None, readings: dict[str, LineReading],
                 lines: list[dict]) -> None:
        """Every clarify body leaves through the gate (D01): candidates holding a protected
        number that the student has not typed or agreed in this request are dropped."""
        agreed: set[int] = set()
        for r in readings.values():
            if r.text is not None:
                agreed |= {int(v) for v in parse_equation(r.text).literals}
        if vault is None:
            out = gate.filter_clarify(lines, None, frozenset(), frozenset(agreed))
        else:
            out = gate.filter_clarify(lines, vault.protected().values, vault.printed, frozenset(agreed))
        raise TurnError("clarify", 422, lines=out)

    def _set_question(self, s: Session, text: str, object_id: str) -> SolutionVault | Unsupported:
        vault = self.router.route(text, self.fp_key)
        if isinstance(vault, Unsupported):
            return vault
        if vault.question_key != s.fp:
            # A new question: nothing from the old one carries over (D20). The open transfer item
            # stays open when this is the item itself or its original question.
            keep = s.pending is not None and vault.question_key in (s.pending.question_key, s.pending.origin_key)
            if not keep:
                s.pending, s.assess_item = None, None
            s.vault, s.phase, s.example, s.example_region = vault, Phase.OBSERVE, None, None
            s.error_label = s.error_class = s.hypothesis = None
            s.diagnosed_errors.clear()
            s.student_numbers = set(vault.printed)
        s.question_object = object_id
        return s.vault

    # ------------------------------------------------------------------ mark
    def _mark(self, s: Session, ctx: TurnContext) -> dict:
        req = ctx.req
        readings = self._readings(ctx)
        labels = list(readings)
        first = readings[labels[0]]
        if first.problem is not None:
            return self._emit(s, ctx, decide_unsupported(s), SafeFacts())
        if first.text is None:
            # The question line itself is unsure: gate the candidates with the session's current
            # question, if there is one (a new question's answer is not known yet).
            self._clarify(s, s.vault, readings, [{"label": first.label, "candidates": list(first.candidates),
                                                  "problem": "unsure"}])
        work_labels = labels[1:]
        if isinstance(self._set_question(s, first.text, req["question"]["object_id"]), Unsupported):
            return self._emit(s, ctx, decide_unsupported(s), SafeFacts())
        vault = s.vault
        unsure = [readings[l] for l in work_labels if readings[l].text is None]
        if unsure:
            self._clarify(s, vault, readings, [{"label": r.label, "candidates": list(r.candidates),
                                                "problem": r.problem or "unsure"} for r in unsure])
        # Perception succeeded: this mark closes any open checkpoint (D07).
        s.checkpoint, s.open_ask, s.phase = None, None, Phase.OBSERVE
        texts = [readings[l].text for l in work_labels]
        ctx.confidence = "high" if all(readings[l].confidence == "high" for l in work_labels) else "medium"
        typed = set(req.get("confirmed_lines") or {}) | ({labels[0]} if req["question"]["confirmed_text"] else set())
        ctx.model = self.vision.model_version if any(l not in typed for l in labels) else "none"
        verdict = vault.check(texts)
        for i, res in enumerate(verdict.lines):
            if res.status == "valid":
                s.student_numbers |= {int(v) for v in parse_equation(texts[i]).literals}
        if verdict.first_error is not None and verdict.lines[verdict.first_error].status == "unreadable":
            bad = work_labels[verdict.first_error]
            self._clarify(s, vault, readings, [{"label": bad, "candidates": list(readings[bad].candidates),
                                                "problem": verdict.lines[verdict.first_error].code}])
        steps = [l for l, res in zip(work_labels, verdict.lines) if res.status != "check"]
        q_entry = self._read(s)

        mark = None
        if work_labels and (steps or verdict.first_error is not None):
            # The oracle rule (D02), counted per answer key (D09). Only HMACs of final values are stored.
            o = gate.oracle(verdict, self._read_answer(s), tuple(vault.final_value_key(v) for v in verdict.final_values),
                            bare_answer_checks=self.limits.bare_answer_checks,
                            final_values_per_answer=self.limits.final_values_per_answer)
            if o.charge_bare:
                ctx.a_charges.append(lambda e: setattr(e, "bare_checks", e.bare_checks + 1))
            if o.new_final_keys:
                ctx.a_charges.append(lambda e, ks=o.new_final_keys: e.final_keys.extend(
                    k for k in ks if k not in e.final_keys))
            mark = MarkFacts(has_steps=bool(steps), first_error=verdict.first_error is not None,
                             complete=verdict.complete, error_class=verdict.error_class, oracle=o.reason)

        # Evidence (D03, D05): the first judged attempt on the item is the one that can be
        # independent; later attempts give a verdict only when they complete the work. A correct
        # but unfinished submission, a guess and a refused final line are not judged.
        ref = self.assessment.identify(vault.question_key, s.pending, vault.variable)
        judged = mark is not None and mark.oracle == "ok" and verdict.error_class != "final_without_working" \
            and (verdict.first_error is not None or verdict.complete)
        sitting = s.seen_items.setdefault(vault.question_key, [q_entry.assistance_total, False]) \
            if ref.assessment_type == "retrieval" else None
        evidence = self.assessment.on_mark(ref, judged=judged, complete=verdict.complete, entry=q_entry,
                                           turn_id=f"turn-{ctx.turn_no}",
                                           baseline=sitting[0] if sitting else None,
                                           seen_judged=sitting[1] if sitting else False)
        if judged:
            result = "correct" if verdict.complete else "incorrect"
            ctx.q_charges.append(lambda e, r=result: setattr(e, "first_attempt", r)
                                 if e.first_attempt == "none" else None)
            if sitting is not None:
                sitting[1] = True
        item_result = None
        if ref.assessment_type == "transfer" and judged:
            # The open transfer item was answered by a mark of the item (D05).
            item_result = "correct" if verdict.complete else "incorrect"
            ctx.x_charges.append((("q", ref.origin_key), lambda e: setattr(e, "transfer_state", "answered")))
            s.pending, s.assess_item = None, None

        region = self._region(req)
        transfer = None
        transfers_left = self.limits.transfers_per_question - len(q_entry.transfers)
        if mark is not None and verdict.complete and q_entry.assistance_total > 0 and transfers_left > 0 \
                and q_entry.transfer_state != "answered" and s.pending is None and region is not None \
                and ref.assessment_type == "procedural":
            transfer = self._new_item(s, q_entry, "assess")
        err_label = work_labels[verdict.first_error] if verdict.first_error is not None else None
        budgets = self._budgets(q_entry)
        already_diagnosed = (
            err_label is not None
            and (err_label, verdict.error_class) in s.diagnosed_errors
            and budgets.examples_left == 0
        )
        d = decide(PolicyInput("mark", s.phase, budgets, mark=mark, region_available=region is not None,
                               transfer_available=transfer is not None, transfer_state=q_entry.transfer_state,
                               transfers_left=transfers_left if ref.assessment_type == "procedural" else 0,
                               assessment_open=s.pending is not None, assessment_result=item_result,
                               already_diagnosed=already_diagnosed))

        facts = SafeFacts(variable=vault.variable, question_object=s.question_object,
                          last_target=req["crop"]["labels"][steps[-1]] if steps else None, region=region)
        if d.act in (Act.DIAGNOSE, Act.RECHECK):
            s.error_label, s.error_class = err_label, verdict.error_class
            target = req["crop"]["labels"][s.error_label]
            s.hypothesis = self.diagnosis.observe(verdict.error_class, s.error_label, target,
                                                  verdict.lines[verdict.first_error].code)
            if d.act is Act.DIAGNOSE:
                s.diagnosed_errors.add((err_label, verdict.error_class))
            probe = self.diagnosis.first_step(s.hypothesis).probe_slot if d.act is Act.DIAGNOSE else None
            facts = SafeFacts(variable=vault.variable, question_object=s.question_object, error_target=target,
                              error_line_no=_label_no(s.error_label), probe_slot=probe)
        elif d.act is Act.CONCEPT_HINT and err_label is not None:
            s.error_label, s.error_class = err_label, verdict.error_class
            target = req["crop"]["labels"][err_label]
            facts = SafeFacts(variable=vault.variable, question_object=s.question_object, error_target=target,
                              error_line_no=_label_no(err_label), hint_slot=self._hint_slot(s),
                              hint_rung=d.hint_rung or 1, region=region)
        if d.act is Act.OFFER_TRANSFER:
            facts = SafeFacts(variable=vault.variable, region=region, item=transfer)
            s.assess_item = transfer
            s.pending = self.assessment.transfer_ref(transfer, vault.question_key)
        return self._emit(s, ctx, d, facts, evidence)

    def _new_item(self, s: Session, ledger: LedgerEntry, purpose: str) -> examples.Item | None:
        avoid = list(ledger.examples) + list(ledger.transfers)
        if s.assess_item:
            avoid.append({"a": s.assess_item.a, "b": s.assess_item.b, "c": s.assess_item.c})
        req = examples.ExampleRequest("transfer" if purpose == "assess" else "example", s.vault.protected().values,
                                      s.vault.printed, s.vault.variable,
                                      tuple((x["a"], x["b"], x["c"]) for x in avoid), f"{s.fp}:{purpose}:{len(avoid)}")
        return examples.generate(self.curriculum.family(), req)   # None: the policy falls back (D08)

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
        if s.phase not in REPLY_PHASES and s.phase is not Phase.WAIT_ASSESS:
            raise TurnError("stale", 409, detail="no question is open")
        s.checkpoint = None
        q_entry = self._read(s)
        budgets = self._budgets(q_entry)
        region = self._region(req)

        if s.phase is Phase.WAIT_ASSESS:
            return self._assess_typed(s, ctx, r["text"])

        if s.phase is Phase.WAIT_DIAGNOSE:
            label = self._classify(r["text"], ctx.spend)   # the text is used here and dropped
            step = self.diagnosis.interpret(s.hypothesis, label) if s.hypothesis is not None else None
            kind = step.kind if step is not None else "teach_example"
            example = None
            if kind == "teach_example" and region is not None and budgets.examples_left > 0:
                example = self._new_item(s, q_entry, "example")
            d = decide(PolicyInput("reply", s.phase, budgets, diagnosis=kind, region_available=region is not None,
                                   example_available=example is not None, reask_available=s.open_ask is not None))
            if d.act is Act.REFUSE_ANSWER:
                return self._emit(s, ctx, d, SafeFacts(reask=s.open_ask))
            if d.act is Act.RECHECK:
                return self._emit(s, ctx, d, SafeFacts(error_line_no=_label_no(s.error_label)))
            if d.act is Act.SIMPLER_PROBE:
                return self._emit(s, ctx, d, SafeFacts(variable=s.vault.variable, probe_slot=step.probe_slot,
                                                       error_line_no=_label_no(s.hypothesis.line_label)))
            if d.act is Act.EXAMPLE_START:
                s.example, s.example_region = example, region
                return self._emit(s, ctx, d, SafeFacts(item=example, region=region))
            return self._emit(s, ctx, d, SafeFacts(hint_slot=self._hint_slot(s), region=region,
                                                   error_target=self._error_target(s, req),
                                                   hint_rung=d.hint_rung or 1))

        d = decide(PolicyInput("reply", s.phase, budgets))
        return self._emit(s, ctx, d, SafeFacts(item=s.example, region=s.example_region,
                                               question_object=req["question"]["object_id"],
                                               error_target=self._error_target(s, req)))

    def _assess_typed(self, s: Session, ctx: TurnContext, text: str) -> dict:
        """A one line typed answer to the open transfer item: the letter and the final form count."""
        ref, item = s.pending, s.assess_item
        if ref is None or item is None:
            raise TurnError("stale", 409, detail="no item is open")
        entry = self.ledger.read(s.token_hash, ("q", ref.question_key))
        verdict = self.assessment.mark_typed(ref, item, text, entry, f"turn-{ctx.turn_no}")
        ctx.x_charges.append((("q", ref.question_key), lambda e, r=verdict["verdict"]: setattr(e, "first_attempt", r)
                              if e.first_attempt == "none" else None))
        ctx.x_charges.append((("q", ref.origin_key), lambda e: setattr(e, "transfer_state", "answered")))
        s.pending, s.assess_item = None, None
        d = decide(PolicyInput("reply", Phase.WAIT_ASSESS, self._budgets(self._read(s)),
                               assessment_result=verdict["verdict"]))
        return self._emit(s, ctx, d, SafeFacts(), verdict)

    # ------------------------------------------------------------------ hint and ask
    def _hint(self, s: Session, ctx: TurnContext, ask_label: str | None = None) -> dict:
        req = ctx.req
        q_entry = self._read(s)
        d = decide(PolicyInput(req["intent"], s.phase, self._budgets(q_entry), has_question=s.vault is not None,
                               ask_label=ask_label, reask_available=s.open_ask is not None,
                               assessment_open=s.pending is not None))
        if d.act is Act.REFUSE_ANSWER:
            reask = s.open_ask if d.wait_inputs != ("ink",) else None
            return self._emit(s, ctx, d, SafeFacts(reask=reask))
        return self._emit(s, ctx, d, SafeFacts(hint_slot=self._hint_slot(s), region=self._region(req),
                                               error_target=self._error_target(s, req),
                                               hint_rung=d.hint_rung or 1))

    def _ask(self, s: Session, ctx: TurnContext) -> dict:
        if s.vault is None or s.pending is not None:
            return self._hint(s, ctx)   # no question, or help is refused during an item: no model call
        return self._hint(s, ctx, ask_label=self._classify(ctx.req["ask_text"], ctx.spend))


# The API module imports this name.
Tutor = TurnRunner


def decide_unsupported(s: Session) -> Decision:
    return Decision(Act.UNSUPPORTED, Phase.OBSERVE)


def _distinct_ids(req: dict) -> None:
    """Crop label IDs, the question object ID and offered region IDs name different objects;
    a request that reuses one would make a target ambiguous (D08)."""
    ids = list((req["crop"] or {}).get("labels", {}).values()) + [req["question"]["object_id"]] + \
        [r["id"] for r in req["offered_regions"]]
    if len(ids) != len(set(ids)):
        raise TurnError("bad_request", 422, detail="object IDs in the request must be distinct")
