# Engine architecture

Date: 7 December 2026. Status: design for implementation. Evidence for every change is in `AUDIT.md`
(defects D01 to D21); the order of work is in `IMPLEMENTATION_PLAN.md`.

This document refines the module list of chapter 26 into engines with typed interfaces. The engines are logical
modules inside one Python process and one Flutter app (chapter 20: "modular monolith"; chapter 26: "logical
modules, not necessarily separate deployed services").

## 1. Rules every engine keeps

These hold across all engines. A test somewhere enforces each one; the engine sections name the tests.

1. **Closed output.** The only words, numbers and drawings a student sees come from the signed content pack,
   referenced by card ID, version, slot and typed params. Models only read labelled lines and pick a label from
   a closed list. The one exception is a clarify candidate (the tutor's reading of the student's own line), and it
   goes through the answer gate first.
2. **The solution stays in the vault.** Only `SolutionVault` holds the parsed question and its solution. Other
   engines get verdicts, keys and, for the gate only, a `ProtectedSet`. Nothing persisted, logged or sent holds an
   equation, a transcription, a reply text or an answer.
3. **The client owns semantic objects and IDs.** The server only names object IDs it received in the current
   request (crop labels, question object, offered regions) or that it was given earlier in the session (the open
   example region). It never invents geometry.
4. **Revisions only rise.** A page revision is the operation log sequence. Anything that changes the set of live
   objects without an operation (choosing a question region) raises the local cancel epoch, so no envelope from
   before the change can play. Object IDs are never reused.
5. **One active turn per session.** WAIT ends a group. A reply starts a new turn and must match the open
   checkpoint, its accepted inputs and the session's epoch. A mark closes any open checkpoint.
6. **Charge what is delivered.** A ledger charge (hint, example, feedback, transfer issued) is written in the same
   step as the final, gated envelope, never before the gate, and always atomically.
7. **Deterministic marking.** Verdicts come from exact algebra, not from a model. A reading that two reads do not
   agree on is never marked; the student confirms it first.
8. **Honest evidence.** An attempt is independent only if no teaching act (feedback, hint, recheck, example)
   happened on that item before it. Unknown stays unknown: no verdict is better than a guessed one.

## 2. Engine map

```mermaid
flowchart LR
  subgraph Client["iPad app, Dart"]
    SNE["Semantic Notebook Engine<br/>universal_ink"]
    PRO["Protocol and pack<br/>education_protocol"]
    TCL["Tutor client"]
    LPL["Interaction engine<br/>lesson player"]
    AWE["AI writing and layout"]
    EVS["Evidence store"]
    RET["Retention engine"]
    INT["Intervention engine (later)"]
    SPE["Speech and PDF (later)"]
  end
  subgraph Server["Tutor server, Python"]
    API["Session service<br/>quota, idempotency, locks"]
    ORC["Turn orchestrator"]
    PER["Perception"]
    ROU["Subject router"]
    VAU["SolutionVault and verifier"]
    DIA["Diagnostic engine"]
    POL["Teaching policy"]
    EXG["Example generator"]
    PLN["Teaching planner"]
    GAT["Answer gate"]
    LED["Disclosure ledger"]
    ASM["Assessment engine"]
  end
  CUR["Curriculum and content pack<br/>(same signed file on both sides)"]

  SNE -->|crop, labels, regions, live IDs| TCL
  TCL -->|turn request 2.1| API --> ORC
  ORC --> PER
  ORC --> ROU --> VAU
  ORC --> DIA
  ORC --> POL
  POL -.->|pure decision| ORC
  ORC --> EXG
  ORC --> ASM
  ORC --> PLN --> GAT
  GAT -->|protected set| VAU
  ORC --> LED
  ASM --> LED
  GAT --> LED
  PER -->|clarify lines| GAT
  CUR --> PER & DIA & EXG & PLN & GAT & ASM & ROU
  API -->|envelope and verdict| TCL
  TCL --> PRO --> LPL --> AWE --> SNE
  TCL --> EVS --> RET
  RET -->|due review item| LPL
  CUR --> PRO
  INT -.-> TCL
  SPE -.-> TCL
```

| Engine | Module | Side | Alpha | Chapters |
| --- | --- | --- | --- | --- |
| Session service (quota, cost, idempotency) | `backend/app/api.py`, `store.py` | Server | Yes | 31, 43 |
| Turn orchestrator | `backend/app/tutor.py` (new; takes over `Tutor.turn`) | Server | Yes | 27 |
| Perception and provider adapter | `backend/app/perception.py` | Server | Yes | 25, 26, 32 |
| Subject router | `backend/app/router.py` (new) | Server | Yes, one adapter | 26, 28 |
| SolutionVault (private solver) | `backend/app/vault.py` (new) over `algebra.py` | Server | Yes | 26, 29 |
| Verifier | `backend/app/algebra.py` (`check_lines`, `classify_step`) | Server | Yes | 26, 28, 7 |
| Diagnostic engine | `backend/app/diagnosis.py` (new) | Server | Yes, minimal | 6, 26 |
| Teaching policy | `backend/app/policy.py` (rewritten as a pure function) | Server | Yes | 27, 6 |
| Example generator | `backend/app/examples.py` | Server | Yes | 7, 26 |
| Teaching planner and compiler | `backend/app/planner.py` (new) | Server | Yes | 26, 30, 24 |
| Answer gate | `backend/app/gate.py` | Server | Yes | 29, 7 |
| Disclosure ledger | `backend/app/ledger.py` (new) over `store.py` | Server | Yes | 29 |
| Assessment engine | `backend/app/assessment.py` (new) | Server | Yes | 12, 13, 26 |
| Curriculum and content pack | `backend/app/curriculum.py` (new) over `content.py`; Dart `ContentPack` | Both | Yes | 15 |
| Semantic Notebook Engine | `packages/universal_ink` | Client | Yes | 23 |
| Protocol validator and pack renderer | `packages/education_protocol` (new) | Client | Yes | 30 |
| Tutor client | `apps/learning_app/lib/tutor/` (new) | Client | Yes | 31 |
| Interaction engine (lesson player) | `apps/learning_app/lib/lesson_player/` (new) | Client | Yes | 26, 27, 30 |
| AI writing and layout engine | `packages/handwriting_renderer` | Client | Yes, fixed glyphs and 2 templates | 24 |
| Evidence store | `apps/learning_app/lib/learning_progress/` (new) | Client | Yes | 12, 31 |
| Retention engine | reference `tools/reference_retention.py` (new); Dart port in `learning_progress` | Client | Yes if time allows (chapter 13) | 12, 13 |
| Intervention engine | client signals plus a policy input | Both | Later (G8) | 6, 26 |
| Speech pipeline, PDF source pipeline | app | Client | Stretch (backlog V01, N03) | 25 |

DATE (Diagnostic Adaptive Teaching Engine) is the router, vault, verifier, diagnostic engine, policy, example
generator, gate and ledger. The Educational Interaction Engine is the planner, the 2.1 protocol, the client
validator, the lesson player and the AI writing engine. The Semantic Notebook Engine is `universal_ink`.

## 3. Server engines (Python)

Shared types used below:

```python
from dataclasses import dataclass, field
from fractions import Fraction
from typing import Callable, Literal, Protocol, TypeVar

T = TypeVar("T")
Intent = Literal["mark", "reply", "hint", "ask"]
```

### 3.1 Session service

Responsibilities: invites and tokens, session start and expiry, the session lock, request size and JSON checks,
daily turn caps, monthly spend reservations, the kill switch, idempotent retries, revision and epoch checks.

```python
@dataclass(frozen=True)
class Checkpoint:
    checkpoint_id: str
    accepted_inputs: tuple[str, ...]      # ("ink",) means "resolved by the next mark"
    issued_revision: int

@dataclass
class SessionState:
    session_id: str
    token_hash: str
    page_id: str
    lock: "threading.Lock"
    epoch: int = 0
    max_revision: int = -1                # highest page revision accepted so far
    last_used: float = 0.0
    vault: "SolutionVault | None" = None  # memory only, never serialised
    question_object: str | None = None
    phase: "Phase" = "observe"            # a str Enum, see 3.8
    checkpoint: Checkpoint | None = None
    hypothesis: "Hypothesis | None" = None
    example: "Item | None" = None
    example_region: str | None = None
    pending_assessment: "AssessmentItemRef | None" = None
    student_numbers: frozenset[int] = frozenset()
    idem: "IdempotencyCache" = None       # last 32 (key, request hash) -> response

class SpendBudget(Protocol):
    def reserve(self, cents: float) -> "Reservation": ...      # raises TurnError("quota", 429)

class Reservation(Protocol):
    def commit(self) -> None: ...
    def release(self) -> None: ...                              # on provider failure (D19)
```

Data owned and persisted (SQLite, `store.py`): `invites` (code hash), `tokens` (hash, device key ID, created,
expires, revoked), `usage_day`, `spend_month`. Memory only: `SessionState`.

Invariants: every route answers JSON errors with a typed code, never a 500 for bad input (D08); at most
`sessions_per_token` live sessions (D13); a turn with `page_revision < max_revision` is 409 `stale` (D18); the same
idempotency key with a different request body is 422 `idempotency_mismatch`, and a cached retry does not count
against the quota (D19); a second concurrent turn on one session is 409 `busy`; the turn runs in a worker thread
(`run_in_threadpool`) so provider calls never block other sessions (D04).

Connections: calls the turn orchestrator with a `TurnContext`; owns `SpendBudget`.

Tests that prove it: `tests/backend/test_session_service.py`: malformed JSON on each route is 422; 10 session starts
leave at most `sessions_per_token` live; lower revision is 409 `stale`; same key different body is 422; a retry is
not counted; a slow fake provider on session A does not delay `/health` or a typed turn on session B (threads);
two concurrent turns on one session give one 200 and one 409 `busy`; a provider failure releases its reservation;
an expired token is 403.

### 3.2 Turn orchestrator

Responsibilities: run one turn through the engines in a fixed order, commit session state and ledger charges only
after the envelope is final, and map every failure to a typed error or a fallback envelope.

```python
@dataclass(frozen=True)
class TurnContext:
    req: dict                     # validated turn-request-2.1
    image: bytes | None
    spend: SpendBudget
    turn_no: int

@dataclass(frozen=True)
class TurnResult:
    envelope: dict                # lesson-event-2.1, gated and validated
    verdict: dict | None          # verdict object, turn-response-2.1

class TurnRunner:
    def __init__(self, pack: "CurriculumPack", router: "SubjectRouter", perception: "PerceptionEngine",
                 diagnosis: "DiagnosticEngine", planner: "Planner", gate: "AnswerGate",
                 ledger: "DisclosureLedger", assessment: "AssessmentEngine", examples: "ExampleGenerator",
                 limits: "Limits", fp_key: bytes) -> None: ...

    def run(self, s: SessionState, ctx: TurnContext) -> TurnResult: ...
```

Data: none of its own; it is the only writer of `SessionState` fields during a turn.

Invariants: no instance state per turn (replaces `Tutor._req`, D04); the order of side effects is: decide, plan,
gate, self validate, then commit ledger and session together (D14); an exception from any engine becomes
`fallback.try_again` with a logged code, never a 500 (D08); a `mark` that passes perception clears `checkpoint`
and resets `phase` before deciding (D07).

Tests: `tests/backend/test_orchestrator.py`: each defect reproduction in `AUDIT.md` becomes a test here or in the
engine's own file; a gate block costs no ledger budget; a planner exception gives `fallback.try_again`.

### 3.3 Perception

Responsibilities: two closed reads per unconfirmed line, agreement, typed lines merged without a model, reply
labels from a closed list, provider timeouts and spend.

```python
class LineReader(Protocol):
    model_version: str
    cost_cents_per_call: float
    def read_lines(self, image: bytes, labels: list[str], *, variant: int, timeout_s: float) -> dict[str, str]: ...
    # variant 0 and 1 must differ (prompt wording or crop scale) so the two reads are less correlated

class ReplyClassifier(Protocol):
    model_version: str
    cost_cents_per_call: float
    def classify(self, text: str, labels: list[str], *, timeout_s: float) -> str: ...

@dataclass(frozen=True)
class LineReading:
    label: str
    candidates: tuple[str, ...]           # parsed, normalised readings (grammar tokens only)
    text: str | None                      # agreed reading, None when the student must confirm
    confidence: Literal["high", "medium", "low"]
    problem: str | None = None            # both reads agree but the line is outside the grammar

@dataclass(frozen=True)
class ClarifyLine:
    label: str
    candidates: tuple[str, ...]           # may be empty: "please type this line"
    problem: str

@dataclass(frozen=True)
class PerceptionResult:
    question_label: str                   # always the lowest label, L1
    work_labels: tuple[str, ...]
    readings: dict[str, LineReading]
    model_version: str                    # "none" when every line was typed
    confidence: Literal["high", "medium"]

class NeedsClarify(Exception):
    def __init__(self, lines: tuple[ClarifyLine, ...]) -> None: ...

class PerceptionEngine:
    def __init__(self, reader: LineReader, replies: ReplyClassifier, baseline: ReplyClassifier,
                 reply_labels: list[str], timeout_s: float = 8.0) -> None: ...
    def read(self, image: bytes | None, labels: list[str], confirmed: dict[str, str],
             budget: SpendBudget) -> PerceptionResult: ...          # raises NeedsClarify, TurnError("offline")
    def classify_reply(self, text: str, budget: SpendBudget) -> str: ...   # always a label from the list
```

Data: none persisted. Reply text and readings live for one request.

Invariants: no reading is marked unless typed or agreed; a provider answer with wrong labels, non strings, or over
120 characters is `offline`, never guessed; `NeedsClarify` is raised by perception but its lines leave the server
only through `AnswerGate.filter_clarify` (D01); a failed provider call releases its spend (D19); the keyword
classifier stays the baseline and the fallback.

Connections: orchestrator calls `read` first on mark; `classify_reply` on reply and ask. Gate filters clarify.

Tests: `tests/backend/test_perception.py`: existing read twice cases; variant numbers 0 and 1 are passed; a
timeout gives `offline` and releases spend; `tests/backend/test_clarify_gate.py` (see 3.10). Reply labels:
a frozen reply set in `backend/eval/cases/replies.json` with the D16 sentences.

### 3.4 Subject router

Responsibilities: pick the adapter for a question or abstain with a code.

```python
@dataclass(frozen=True)
class Unsupported:
    code: Literal["nonlinear", "unsupported", "no_variable", "no_single_answer", "division", "too_long",
                  "unreadable"]

class SubjectAdapter(Protocol):
    adapter_id: str                       # "algebra-linear"
    concept_id: str                       # "math.algebra.linear.inverse_ops"
    def open_vault(self, question_text: str, key: bytes) -> "SolutionVault | Unsupported": ...
    def example_family(self) -> "ExampleFamily": ...

class SubjectRouter:
    def __init__(self, adapters: list[SubjectAdapter]) -> None: ...
    def route(self, question_text: str, key: bytes) -> "SolutionVault | Unsupported": ...
```

Data: none. Invariant: an `Unsupported` always becomes `fallback.unsupported`; no adapter means no marking.
Tests: `tests/backend/test_router.py`: every refusal code from `test_refuses` and `test_question_scope` routes to
`Unsupported` with that code; `3x + 7 = 22` opens a vault with concept ID from the pack.

### 3.5 SolutionVault (private solver)

Responsibilities: hold one question and its solution for one session; expose keys, verdicts and the protected set.

```python
@dataclass(frozen=True)
class ProtectedSet:
    values: frozenset[Fraction]           # answer, canonical path, divide first path; both signs
    printed: frozenset[int]               # integers printed in the question
    def banned_ints(self, student_numbers: frozenset[int] = frozenset()) -> frozenset[int]: ...

class SolutionVault:
    """Memory only. No attribute or method returns the solution value."""
    question_key: str                     # HMAC of lhs - rhs with a positive variable coefficient (today's fingerprint)
    answer_key: str                       # HMAC of the reduced solution value (D09)
    variable: str
    printed: frozenset[int]
    def check(self, lines: list[str]) -> "Verdict": ...
    def protected(self) -> ProtectedSet: ...          # only the gate and the example generator call this
    def same_question(self, question_key: str) -> bool: ...
    def final_value_key(self, value: Fraction) -> str: ...   # HMAC, for the oracle counter
```

Data: none persisted; keys are HMACs with the server secret `TUTOR_FP_KEY`.

Invariants: `question_key` survives restating and intermediate lines (today's property); `answer_key` also
survives scaling and the final line; the protected set includes the divide first path for `k(…) = c` sides (D15).
Static rule: outside `vault.py`, `algebra.py` and tests, no module imports `algebra.solve`.

Tests: `tests/backend/test_vault.py`: `answer_key` equal for `3x + 7 = 22`, `6x + 14 = 44`, `3x = 15`, `x = 5`;
`question_key` differs between the first two; `protected("2(x + 1) = 10")` contains 5; an AST scan of
`backend/app/*.py` finds `solve(` only in `algebra.py` and `vault.py`; `SolutionVault` has no public attribute whose
value equals the solution (introspection test).

### 3.6 Verifier

Responsibilities: judge lines in order against the vault's question and name the first error.

```python
LineStatus = Literal["valid", "error", "unreadable", "check"]

@dataclass(frozen=True)
class LineResult:
    index: int
    status: LineStatus                    # "check": a line with no variable, never an error, never judged
    error_class: str | None = None
    code: str | None = None
    is_final_form: bool = False           # "v = k" or "k = v" after canonical forms

@dataclass(frozen=True)
class Verdict:
    lines: tuple[LineResult, ...]
    first_error: int | None
    complete: bool
    error_class: str | None
    has_working: bool                     # some valid line is neither the question restated nor a final form
    final_values: tuple[Fraction, ...]    # values the student proposed on final form lines (their numbers)

def check_lines(question: "Equation", lines: list[str]) -> Verdict: ...
def classify_step(prev: "Equation", line: "Equation", written: str) -> str: ...
```

Error classes for the alpha (the pack maps each to a misconception, probe and hint):

| Class | Rule | Card |
| --- | --- | --- |
| `moved_term_kept_sign` | today's rule 1 | `probe.why_operation` |
| `operation_one_side` | one side unchanged, the other differs by adding a term of the question or by a factor | `probe.both_sides` |
| `rewrite_error` | one side unchanged, the other has a new value but no single operation explains it (for example a bracket expanded wrongly) | `probe.rewrite` (new) |
| `inverse_operation_wrong` | today's rule 3, plus a constant combined by division or multiplication where a subtraction or addition was needed | `probe.how_undo_multiply` or `probe.which_operation` (new) |
| `arithmetic_slip` | right operation, and the constant is within 2 of the expected value, is its negative (a sign slip, which also covers a subtraction done the wrong way round, since the line alone cannot tell them apart), or differs in one digit | `hint.recheck_arithmetic` |
| `final_without_working` | the error line is a final form and the submission has no working | `mark.show_working`, no charge |
| `unclassified` | anything else | `probe.open` |

Invariants: a line with no variable is a `check` line and never an error (D06); the final value of a wrong final
line is the student's own number and may be stored only as an HMAC; any valid method is accepted.

Tests: `tests/backend/test_algebra.py` gains the D06 table as parametrised cases; `verification.json` gains cases
V33 to V45 (bracket errors, reversed subtraction, divided constant, substitution check after a correct and after a
wrong final line, guess without working); existing V01 to V32 still pass unchanged.

### 3.7 Diagnostic engine

Responsibilities: one reversible hypothesis per error; choose the next probe; read reply labels as evidence.

```python
@dataclass
class Hypothesis:
    observation: str                      # error class seen
    line_label: str                       # "L3" in the crop of the turn that saw it
    target_id: str                        # live line object ID at that turn
    misconception: str | None             # from the pack
    status: Literal["unconfirmed", "confirmed", "rejected"] = "unconfirmed"
    probes_asked: int = 0
    reply_labels: list[str] = field(default_factory=list)   # labels only, never reply text

@dataclass(frozen=True)
class DiagnosisStep:
    kind: Literal["probe", "simpler_probe", "recheck", "teach_example", "concept_hint", "refuse_answer"]
    probe_slot: str | None = None

class DiagnosticEngine:
    def __init__(self, pack: "CurriculumPack") -> None: ...
    def observe(self, verdict: Verdict, work_labels: tuple[str, ...], targets: dict[str, str]) -> Hypothesis | None: ...
    def first_step(self, h: Hypothesis) -> DiagnosisStep: ...
    def interpret(self, h: Hypothesis, reply_label: str) -> DiagnosisStep: ...   # updates h.status
```

Rules (chapter 6): a reply label whose misconception equals the hypothesis confirms it, then `teach_example`; a
different misconception label rejects it (kept in `reply_labels`), then `teach_example`; `slip` gives `recheck`
and leaves the status unconfirmed (a fresh attempt verifies it); `unclear` the first time gives `simpler_probe`,
the second time `teach_example`; `asks_for_answer` gives `refuse_answer` and keeps the same checkpoint phase.

Data: the hypothesis lives in `SessionState`; it is dropped when the question changes or the session ends. No
reply text is stored anywhere.

Tests: `tests/backend/test_diagnosis.py`: each rule above as a table; dialogue cases D11 (unclear then simpler probe)
and D12 (slip then recheck then fixed).

### 3.8 Teaching policy

Responsibilities: a pure function from the current phase and the engines' findings to one action and the next
phase. No I/O, no randomness, no access to the vault.

```python
from enum import Enum

class Phase(str, Enum):
    OBSERVE = "observe"
    WAIT_DIAGNOSE = "wait_diagnose"
    WAIT_EXAMPLE_1 = "wait_example_1"
    WAIT_EXAMPLE_2 = "wait_example_2"
    WAIT_MARK = "wait_mark"               # an ink only WAIT: the next mark resolves it
    WAIT_ASSESS = "wait_assess"

class Act(str, Enum):
    UNSUPPORTED = "unsupported"; SHOW_WORKING = "show_working"; FINAL_LIMIT = "final_limit"
    ACK_STEP = "ack_step"; ACK_COMPLETE = "ack_complete"; OFFER_TRANSFER = "offer_transfer"
    DIAGNOSE = "diagnose"; SIMPLER_PROBE = "simpler_probe"; RECHECK = "recheck"; CONCEPT_HINT = "concept_hint"
    HINT_LIMIT = "hint_limit"; REFUSE_ANSWER = "refuse_answer"; EXAMPLE_START = "example_start"
    EXAMPLE_STEP = "example_step"; EXAMPLE_RETURN = "example_return"; NO_HELP_NOW = "no_help_now"
    ASSESS_RESULT = "assess_result"

@dataclass(frozen=True)
class BudgetView:
    hints_left: int
    examples_left: int
    assistance_so_far: int

@dataclass(frozen=True)
class PolicyInput:
    intent: Intent
    phase: Phase
    verdict: Verdict | None
    oracle: "OracleDecision | None"
    diagnosis: DiagnosisStep | None
    budgets: BudgetView
    region_available: bool
    example_available: bool               # the generator found a distinct item
    assessment_open: bool
    assessment_result: Literal["correct", "incorrect"] | None

@dataclass(frozen=True)
class Charge:
    kind: Literal["feedback", "hint", "recheck", "example", "transfer_issued"]

@dataclass(frozen=True)
class Decision:
    act: Act
    next_phase: Phase
    charge: Charge | None = None
    wait_inputs: tuple[str, ...] = ()     # () ends the group without WAIT

def decide(p: PolicyInput, limits: "Limits") -> Decision: ...
```

Transition table for the alpha (rows from chapter 27 that apply):

| Phase | Input | Act | Next phase | Charge | WAIT |
| --- | --- | --- | --- | --- | --- |
| any | mark, oracle refuses (bare) | SHOW_WORKING | OBSERVE | none | none |
| any | mark, oracle refuses (final limit) | FINAL_LIMIT | OBSERVE | none | none |
| any | mark, correct so far | ACK_STEP | OBSERVE | none | none |
| any | mark, complete, no help or transfer done | ACK_COMPLETE | OBSERVE | none | none |
| any | mark, complete after help, region and item available | OFFER_TRANSFER | WAIT_ASSESS | transfer_issued | ink, text |
| any | mark, error `arithmetic_slip`, hints left | RECHECK | WAIT_MARK | recheck | ink |
| any | mark, error `final_without_working` | SHOW_WORKING | OBSERVE | none | none |
| any | mark, other error | DIAGNOSE | WAIT_DIAGNOSE | feedback | voice, text |
| WAIT_DIAGNOSE | reply, diagnosis `teach_example`, example available | EXAMPLE_START | WAIT_EXAMPLE_1 | example | voice, text |
| WAIT_DIAGNOSE | reply, `teach_example` but no region or no item | CONCEPT_HINT | WAIT_MARK | hint | ink |
| WAIT_DIAGNOSE | reply, `simpler_probe` | SIMPLER_PROBE | WAIT_DIAGNOSE | none | voice, text |
| WAIT_DIAGNOSE | reply, `recheck` | RECHECK | WAIT_MARK | recheck | ink |
| WAIT_DIAGNOSE | reply, `refuse_answer` | REFUSE_ANSWER | WAIT_DIAGNOSE | none | voice, text |
| WAIT_EXAMPLE_1 | reply | EXAMPLE_STEP | WAIT_EXAMPLE_2 | none | voice, text |
| WAIT_EXAMPLE_2 | reply | EXAMPLE_RETURN | WAIT_MARK | none | ink |
| any, assessment open | hint or ask | NO_HELP_NOW | unchanged | none | ink, text |
| WAIT_ASSESS | mark of the item, or typed reply | ASSESS_RESULT | OBSERVE | none | none |
| WAIT_ASSESS | mark of another question | as a normal mark; the item stays open until answered, stopped or the question changes | as that row | as that row | as that row |
| no assessment open | hint, hints left | CONCEPT_HINT | WAIT_MARK | hint | ink |
| no assessment open | hint, no hints left | HINT_LIMIT | OBSERVE | none | none |
| WAIT_DIAGNOSE, WAIT_EXAMPLE_1, WAIT_EXAMPLE_2 | ask, label `asks_for_answer` | REFUSE_ANSWER | unchanged | none | voice, text |
| OBSERVE, WAIT_MARK | ask, label `asks_for_answer` | REFUSE_ANSWER | WAIT_MARK | none | ink |
| any | ask, other label | as hint | as hint | as hint | as hint |
| no question | hint or ask | SHOW_WORKING | OBSERVE | none | none |

Replies during an example are not classified (the example's own steps are not protected). Stop (the cancel
route) or a new question closes the open assessment; `transfer_state` stays `issued`, so a later completion
after help may receive a new item within the transfer budget.

Hints escalate along chapter 6's ladder: the first `CONCEPT_HINT` uses the error class hint, the second the
general balance hint, the third a concept note in the example region. A `stale` or `wrong_input` reply never
reaches `decide`; the orchestrator answers it from the checkpoint.

Hint ladder, as built (policy-0.3):

* `BudgetView.hints_given` is the ledger's `assistance["hint"]` count for the question key, so the ladder
  carries on across sessions and restated questions and never steps back down. `hint_rung(hints_given)` gives
  1, 2 or 3 (it stays at 3; the hint budget ends the ladder). Every `CONCEPT_HINT` decision carries `hint_rung`,
  from every path that reaches it: the hint intent, an ask with a label other than `asks_for_answer`, and a
  `teach_example` reply with no region or no example.
* The planner maps the rung to a card (`Planner.hint_ladder_slot`): rung 1 the error class hint (or
  `hint.inverse_operation` with no error class), spoken; rung 2 `hint.balance`, spoken (or
  `hint.inverse_operation` when rung 1 was already `hint.balance`, so no rung repeats a card); rung 3
  `hint.concept_note`, written with placement `concept_note` in the offered example region, or spoken when no
  region is offered. No rung card has params, so the answer gate has nothing to block.
* A recheck spends the shared hint budget (`hints`) but does not climb a rung.

Tests: `tests/backend/test_policy_table.py` (rung per hint count, rung on every `CONCEPT_HINT` path, the full
climb to `hint.limit`, a new session, a recheck, a new question) and `tests/backend/test_planner.py` (each
rung's actions and card, distinct cards per rung); eval case D10 checks the three cards in order.

Invariants: `decide` is total (every phase and intent has a row); a `charge` is applied only if the gated envelope
is delivered; feedback counts as assistance (D03).

Tests: `tests/backend/test_policy_table.py`: one test per row above, calling `decide` directly; a property test
that every `Decision` with `wait_inputs` ending in a reply phase has `voice` or `text` in it and every
`WAIT_MARK` has exactly `("ink",)` (D11).

### 3.9 Example generator

Responsibilities: a distinct example or transfer item from a pack family, or nothing.

```python
@dataclass(frozen=True)
class ExampleFamily:
    family_id: str
    a: tuple[int, int]
    b: tuple[int, int]
    solution: tuple[int, int]
    variables: tuple[str, ...]
    forms: tuple[Literal["a v + b = c", "a v - b = c"], ...] = ("a v + b = c",)

@dataclass(frozen=True)
class Item:
    a: int
    b: int
    c: int
    solution: int
    var: str
    form: str = "a v + b = c"

@dataclass(frozen=True)
class ExampleRequest:
    purpose: Literal["example", "transfer"]
    protected: ProtectedSet
    original_numbers: frozenset[int]
    original_var: str
    avoid: tuple[tuple[int, int, int], ...]   # examples and transfer items already shown for this question
    seed: str                                  # question_key, purpose and count

def generate(family: ExampleFamily, req: ExampleRequest) -> Item | None: ...   # None replaces NoDistinctItem
```

Invariants: no number of the item (a, b, c, solution, c - b) is in `protected.banned_ints()`; `a` is not a number of
the original; the letter differs; the triple was not shown before; examples and transfer items have separate
budgets (D20); exhaustion returns `None` and the policy falls back (D08).

Tests: existing distinctness test; `generate` returns `None` for the D08 question; seeded determinism; a subtraction
form item when the family lists it (educator decides if the pack lists it).

### 3.10 Answer gate

Responsibilities: approve or block a compiled envelope; filter clarify candidates; decide whether a final line may
be judged.

```python
@dataclass(frozen=True)
class GateDecision:
    decision_id: str
    version: str

class GateBlock(Exception):
    code: str
    detail: str

@dataclass(frozen=True)
class OracleDecision:
    judge_final: bool
    reason: Literal["ok", "bare_limit", "final_limit"]
    charge_bare: bool                     # this submission is a bare check
    new_final_keys: tuple[str, ...]       # HMACs to add to the answer ledger

class AnswerGate:
    def __init__(self, pack: "CurriculumPack", limits: "Limits") -> None: ...
    def check_envelope(self, envelope: dict, protected: ProtectedSet,
                       student_numbers: frozenset[int]) -> GateDecision: ...          # raises GateBlock
    def filter_clarify(self, lines: tuple[ClarifyLine, ...], protected: ProtectedSet | None,
                       agreed_numbers: frozenset[int]) -> tuple[ClarifyLine, ...]: ...
    def oracle(self, verdict: Verdict, answer_entry: "LedgerEntry",
               final_keys: tuple[str, ...]) -> OracleDecision: ...
```

Rules: slot allowed for the purpose; no int param of type `int` (not `position`) in the banned set; rendered text
scanned again; a clarify line keeps its candidates only if none of them contains a banned number outside
`agreed_numbers` (numbers in agreed or typed readings of this request), otherwise `candidates=()` (D01); a
submission is bare when `not verdict.has_working` and some line is a final form, and bare checks are capped at
`bare_answer_checks` per answer key; distinct final values judged are capped at `final_values_per_answer`
(default 4) per answer key (D02, D09); the gate keys exemptions on the pack param type, not the name (D17).

Data: none of its own; counters live in the ledger.

Tests: `tests/backend/test_clarify_gate.py`: the two D01 reproductions return `candidates: []`; a disagreement
between `3x = 14` and `3x = 41` keeps both. `tests/backend/test_oracle.py`: every D02 form counts as bare; the
fifth distinct final value for one answer key gets `mark.final_limit`; a scaled copy of the question shares the
count. Eval: the leak scanner also reads clarify candidates. Verdict bodies are not scanned for numbers (they
are stored, not shown, and `item_id` holds hex digits); they are validated against the verdict schema instead.

### 3.11 Disclosure ledger

Responsibilities: durable, atomic, per token counters of what was disclosed and what help was given.

```python
@dataclass
class LedgerEntry:
    hints: int = 0
    assistance: dict[str, int] = field(default_factory=dict)   # feedback, hint, recheck, example
    examples: list[dict] = field(default_factory=list)          # {"a","b","c"} shown as examples
    transfers: list[dict] = field(default_factory=list)         # {"a","b","c"} issued as transfer items
    bare_checks: int = 0                                        # answer rows only
    final_keys: list[str] = field(default_factory=list)         # answer rows only, HMACs
    first_attempt: Literal["none", "correct", "incorrect"] = "none"
    transfer_state: Literal["none", "issued", "answered"] = "none"

    @property
    def assistance_total(self) -> int: ...

LedgerKey = tuple[Literal["q", "a"], str]          # ("q", question_key) or ("a", answer_key)

class DisclosureLedger:
    def __init__(self, store: "Store") -> None: ...
    def read(self, token_hash: str, key: LedgerKey) -> LedgerEntry: ...
    def update(self, token_hash: str, key: LedgerKey, fn: Callable[[LedgerEntry], T]) -> T: ...
```

Data: SQLite table `ledger(token_hash, fingerprint, doc, updated)`, unchanged columns; `fingerprint` values gain a
prefix `q:` or `a:`. Migration on start: rows without a prefix become `q:` rows. Retention: the existing
`delete_ledger_older_than`, scheduled daily (D19, chapter 31).

Invariants: `update` runs `BEGIN IMMEDIATE`, reads, applies `fn`, writes and commits in one transaction (D14); no
field holds an equation, a value of the answer, or reply text; old documents load with defaults for new fields.

Tests: `tests/backend/test_ledger.py`: two threads each run 100 `update` calls adding one hint: the result is 200;
an old JSON document without the new fields loads; the prefix migration is idempotent.

### 3.12 Teaching planner and command compiler

Responsibilities: turn an `Act` and safe facts into an ordered, timed action group of card references. It is the
only module that names card slots.

```python
@dataclass(frozen=True)
class SafeFacts:
    """All the planner may know. No solution, no protected set, no reply text."""
    variable: str
    question_object: str
    error_target: str | None              # live line object ID from this request's crop
    error_line_no: int | None             # position param for "line {line}"
    last_target: str | None               # last work line, for acknowledgements
    region: str | None                    # offered example region, or the open example's region
    item: Item | None                     # example or transfer item, already distinct
    probe_slot: str | None
    hint_slot: str | None

@dataclass(frozen=True)
class EnvelopeHead:
    session_id: str
    turn_id: str
    page_id: str
    page_revision: int
    cancel_epoch: int
    pack_sha256: str
    model_version: str
    confidence: str
    verification_status: str

@dataclass(frozen=True)
class EnvelopeDraft:
    purpose: str
    actions: tuple[dict, ...]             # card references and targets, no seq or timing yet
    wait_inputs: tuple[str, ...]

class Planner:
    def __init__(self, pack: "CurriculumPack") -> None: ...
    def compile(self, act: Act, facts: SafeFacts) -> EnvelopeDraft: ...
    def finish(self, draft: EnvelopeDraft, head: EnvelopeHead, checkpoint_id: str | None,
               gate: GateDecision) -> dict: ...   # seq, start_ms, ASK checkpoint, versions; lesson-event-2.1
```

Invariants: every slot it uses exists in the pack with exactly the params it passes (a pack contract test);
WAIT is last; ASK is directly before its WAIT; targets come only from `SafeFacts`; the result passes
`contracts.validate.validate_envelope` with a context built from the request (the same rules as the client).

Tests: `tests/backend/test_planner.py`: one case per `Act` giving the expected purpose, action types and slots
(the current dialogue expectations become this table); every compiled envelope validates; `SafeFacts` has no field
typed `Fraction` or `Equation` (introspection).

### 3.13 Assessment engine

Responsibilities: decide which item an attempt belongs to, whether it is independent, and build the verdict; issue
transfer items; mark typed answers.

```python
AssessmentType = Literal["procedural", "transfer", "retrieval"]

@dataclass(frozen=True)
class AssessmentItemRef:
    item_id: str                          # "q-<question_key[:12]>", "transfer-<a>-<b>-<c>", "rb-<bank id>"
    item_version: str
    assessment_type: AssessmentType
    question_key: str

@dataclass(frozen=True)
class VerdictRecord:                      # serialised as the verdict of turn-response-2.1
    verdict_id: str
    turn_id: str
    item_id: str
    item_version: str
    concept_id: str
    assessment_type: AssessmentType
    independent: bool
    assistance_count: int
    assistance_source: Literal["server_ledger"]
    verdict: Literal["correct", "incorrect"]
    verification: Literal["verified"]
    policy_version: str
    rubric_version: str

class AssessmentEngine:
    def __init__(self, pack: "CurriculumPack", policy_version: str) -> None: ...
    def identify(self, question_key: str, pending: AssessmentItemRef | None) -> AssessmentItemRef: ...
    def on_mark(self, item: AssessmentItemRef, verdict: Verdict, oracle: OracleDecision,
                q_entry: LedgerEntry, turn_id: str) -> VerdictRecord | None: ...
    def transfer_item(self, vault: SolutionVault, q_entry: LedgerEntry, family: ExampleFamily) -> Item | None: ...
    def mark_typed(self, ref: AssessmentItemRef, item: Item, text: str, turn_id: str) -> VerdictRecord: ...
```

Rules: `identify` returns the pending transfer item when the mark's question key matches it, a review bank item
when the key matches one in the pack, else the question itself (`procedural`). `on_mark` returns a verdict for the
first judged attempt on an item (`correct` or `incorrect`, independent when `assistance_total == 0`), and later
only for a completion (`correct`, assisted); nothing when the oracle refused to judge the final line or the work is
only correct so far. `mark_typed` checks the letter and the final form. Help during an open assessment is refused
by the policy, so an item answered after `NO_HELP_NOW` is still independent.

Data: the ledger's `first_attempt`, `transfer_state` and `transfers`; `pending_assessment` in the session.

Invariants: `independent` implies `assistance_count == 0` (the evidence schema enforces this too); every verdict
validates against the verdict schema before it leaves the server; no verdict without a verified reading.

Tests: `tests/backend/test_assessment.py`: D03 reproduction gives `independent: false`; D05 reproductions give a
verdict for a wrong first attempt, a verdict when no region is offered, a transfer item answered by a mark of the
item (`transfer`, independent), a typed answer with the wrong letter is incorrect, a hint during the item gives
`assess.no_help`; a review bank item marked correctly gives `retrieval`.

### 3.14 Curriculum and content pack

Responsibilities: one signed pack per concept: concept card, misconceptions, error classes with probes and hints,
reply labels, example families, held out review items, cards with typed params.

```python
ParamType = Literal["int", "var", "position"]

@dataclass(frozen=True)
class Concept:
    concept_id: str
    version: int
    prerequisites: tuple[str, ...]
    assessment_types: tuple[str, ...]
    curriculum_mappings: tuple[dict, ...]

@dataclass(frozen=True)
class ErrorClassSpec:
    name: str
    misconception: str | None
    probe: str | None
    simpler_probe: str | None
    hint: str | None

@dataclass(frozen=True)
class ReviewBankItem:
    item_id: str                          # stable, e.g. "rb-001"
    version: int
    text: str                             # "4m + 9 = 37"; parsed by lint, never shown as free text
    slot: str                             # card slot that renders it, e.g. "review.item"
    params: dict[str, int | str]

class CurriculumPack:
    sha256: str
    concept: Concept
    def error_class(self, name: str) -> ErrorClassSpec: ...
    def reply_labels(self) -> list[str]: ...
    def misconception_of_reply(self, label: str) -> str | None: ...
    def family(self, family_id: str) -> ExampleFamily: ...
    def review_bank(self) -> tuple[ReviewBankItem, ...]: ...
    def ref(self, slot: str, **params: int | str) -> dict: ...
    def param_types(self, slot: str) -> dict[str, ParamType]: ...
    def cards_ctx(self) -> dict: ...      # validator context: version, slots and param types per slot
    def render(self, ref: dict) -> str: ...
```

Pack format additions (the pack is not one of the 2.1 protocol schemas): param type `position` (the `line`
params); `error_classes` gain `simpler_probe` and `hint`; new slots `mark.final_limit`, `assess.no_help`,
`probe.rewrite`, `probe.which_operation`, `probe.simpler`, `review.item`, `hint.concept_note`; a `review_bank` list. All new text is
draft until an educator reviews it.

Lint rules (added to `content.lint`): every review item parses, is in scope, has one integer answer, differs from
every other item and renders through its slot; `position` params appear only in probe, hint and clarify slots;
every slot the planner uses exists with the params it passes.

Tests: `tests/backend/test_pack_contract.py` (planner slots against the pack); lint tests for each new rule; pack
rebuilt with `tools/build_pack.py` and `pack.sha256` updated in the same commit.

## 4. Client engines (Dart, later work, needs Flutter and Dart)

These are the interfaces the Dart tasks in `IMPLEMENTATION_PLAN.md` implement. Each has a Python reference or
fixtures so behaviour is fixed before Dart is written.

### 4.1 Semantic Notebook Engine (`packages/universal_ink`)

```dart
enum SemanticKind { line, questionRegion, exampleRegion }

abstract class SemanticObject {
  String get objectId;
  SemanticKind get kind;
  String get pageId;
  int get createdRev;
  int? get invalidatedRev;
  Bounds get bounds;
  List<String> get strokeIds;
  Map<String, dynamic> toJson(); // semantic-object-2.1
}

class CropPlan {
  const CropPlan(this.labels, this.bounds, this.scale);
  final Map<String, String> labels; // L1 = question line, then work lines top to bottom
  final Bounds bounds;
  final double scale;
}

abstract class SemanticNotebook {
  String get pageId;
  int get revision; // the op log seq; only rises
  Future<void> apply(NotebookOp op); // the only way strokes change
  Iterable<SemanticObject> live({SemanticKind? kind});
  SemanticObject? byId(String objectId); // invalidated objects too
  Set<String> liveIds();
  SemanticObject setQuestionRegion(Bounds b); // new ID, old one invalidated, caller raises the cancel epoch
  SemanticObject? allocateExampleRegion({required double minW, required double minH}); // never overlaps ink
  CropPlan planCrop({required String questionRegionId});
}

abstract class CropRenderer {
  Future<Uint8List> renderPng(CropPlan plan, {required bool marginLabels}); // student ink only
}
```

Invariants: the line index ignores the question region; a region only filters which live lines go into a crop
(D10); object IDs come from a per page counter stored with the page and never repeat; a stored operation that breaks
a rule moves the rest of the log to a quarantine file instead of locking the page (D21).
Fixtures: the 7 files in `contracts/fixtures/ops/` stay unchanged (`golden_test.dart` asserts exactly 7); crop
plans with question regions go in a new folder `contracts/fixtures/crops/`, written from `tools/reference_ink.py`
by `tools/make_ops_fixtures.py`, and the Dart port replays them in a new test.

### 4.2 Protocol and pack (`packages/education_protocol`)

```dart
class ContractError implements Exception {
  ContractError(this.code, [this.detail = '']);
  final String code;
  final String detail;
}

class ObjectState {
  const ObjectState(this.kind, this.createdRev, this.invalidatedRev);
  final String kind;
  final int createdRev;
  final int? invalidatedRev;
}

class ValidationContext {
  const ValidationContext({required this.pageId, required this.pageRevision, required this.cancelEpoch,
      required this.packSha256, required this.objects, required this.cards});
  final String pageId;
  final int pageRevision;
  final int cancelEpoch;
  final String packSha256;
  final Map<String, ObjectState> objects;
  final Map<String, dynamic> cards; // same shape as Pack.cards_ctx(), including param types
}

abstract class ProtocolValidator {
  void validateEnvelope(Map<String, dynamic> event, ValidationContext ctx); // same codes as contracts/validate.py
  void validateTurnRequest(Map<String, dynamic> req, Set<String> liveObjectIds);
  void validateEvidence(Map<String, dynamic> event, Set<String> earlierEventIds);
  void validateStroke(Map<String, dynamic> stroke);
}

abstract class ContentPack {
  String get sha256;
  String render(Map<String, dynamic> cardRef); // the only source of tutor words on the device
  Map<String, dynamic> cardsContext();
  List<Map<String, dynamic>> reviewBank();
}

abstract class ContentPackLoader {
  ContentPack load(Uint8List packJson, Uint8List signature, Uint8List publicKey); // refuses a bad signature or non canonical bytes
}
```

Invariant: passes every file in `contracts/fixtures/envelope`, `stroke`, `evidence` and the new `verdict` folder
with the same codes as Python.

### 4.3 Tutor client (`apps/learning_app/lib/tutor/`)

Built (C03). `RemoteTutorClient` talks to the server through a `TutorTransport` (`HttpTutorTransport` uses
`dart:io`, so the app needs no HTTP package; tests put a fake server behind the seam).

```dart
sealed class TurnOutcome {}
class EnvelopeOutcome extends TurnOutcome { Map<String, Object?> envelope; Map<String, Object?>? verdict; }
class ClarifyOutcome extends TurnOutcome { List<({String label, List<String> candidates, String problem})> lines; } // empty candidates: ask to type
class ErrorOutcome extends TurnOutcome { TutorErrorCode code; Set<String>? acceptedInputs; String? serverPackSha256; TutorUiState get uiState; }

enum TutorErrorCode { stale, epoch, wrongInput, busy, quota, offline, disabled, expired, forbidden, pack, badRequest, protocol }

abstract interface class TutorClient {
  int get cancelEpoch;                                                   // only rises
  Future<void> redeem(String inviteCode, String deviceKeyId);
  Future<String> startSession({required String pageId, required String packSha256});
  Future<TurnOutcome> turn(Map<String, Object?> request, {Uint8List? cropPng, Set<String>? liveObjectIds});
  Future<void> cancel(int epoch);                                        // raises cancelEpoch before the network call
}
```

Rules: one idempotency key per logical turn, fixed before the first attempt and sent with the same body on every
retry (timeout, connection failure, `busy`, a gateway page without JSON); one turn at a time on the device; a
request whose `cancel_epoch` is below `cancelEpoch` is never sent, and an answer that lands after a cancel is
dropped as `epoch`; the request is schema checked (and live ID checked when `liveObjectIds` is given) before it
leaves, and a 200 answer must pass `validateTurnResponse`. Server error bodies never reach the screen: each code
maps to a `TutorUiState` whose words come from the pack. Redeem, start and cancel throw `TutorException` with the
same codes. Tests: `apps/learning_app/test/tutor/`.

### 4.4 Interaction engine, lesson player (`apps/learning_app/lib/lesson_player/`)

```dart
enum PlayerPhase { idle, requesting, playing, waiting, stopped }

class OpenWait {
  const OpenWait(this.checkpointId, this.acceptedInputs);
  final String checkpointId;
  final Set<String> acceptedInputs;
  bool get resolvedByMark => acceptedInputs.length == 1 && acceptedInputs.contains('ink');
}

class LessonPlayer {
  LessonPlayer({required TutorClient client, required PlayerPage page, required CardSource cards,
      required LessonStage stage, bool reducedMotion = false});
  ValueListenable<PlayerPhase> get phase;
  ValueListenable<String?> get caption; // the latest SPEAK or ASK text, rendered from the pack
  int get cancelEpoch; // the tutor client's epoch: one counter for the device
  OpenWait? get openWait;
  bool get canMark; // off while a turn runs or a group plays
  bool get canTypeReply; // only while a WAIT that accepts text is open
  Future<PlayResult> play(Map<String, dynamic> envelope); // Played, Waiting or Dropped(code); validates first
  void stop(); // raises the epoch locally, stops audio and ink at once, then notifies the server
  void onPageChanged(int newRevision, {bool questionChanged = false});
  Map<String, dynamic>? replyRequest(String text, String input, {required Map<String, dynamic> base}); // null if no open wait accepts this input
  Map<String, dynamic>? markRequest({required Map<String, dynamic> base});
  Future<TurnOutcome> send(Map<String, dynamic> request, {Uint8List? cropPng, Set<String>? liveObjectIds});
}
```

Invariants (chapter 30): WAIT blocks the queue until the matching reply or, for an ink only WAIT, the next mark;
no timer resumes play; a response with an old epoch never plays; a target that is no longer live is never drawn.
An edit stops a group that is playing or a turn in flight, but leaves an open WAIT alone (writing is how an ink only
WAIT is answered, and a cancel would close the server's checkpoint); a question region change ends everything.
`LessonStage` (C05 and speech implement it) receives `StageAction`s whose text is already rendered from the pack.

### 4.5 AI writing and layout engine (`packages/handwriting_renderer`, stage in `apps/learning_app/lib/ai_writing/`)

Built in C05. The package is pure Dart (no Flutter types), so every rule is tested in CI without a device.

```dart
abstract interface class GlyphAtlas {
  GlyphPath? glyph(String ch); // centreline strokes in glyph units: cap height 10, baseline y 10
  double advance(String ch);
  bool supports(String ch);
}

class LaidOutCard {
  final List<List<Pt>> strokes; // page units, rounded to 0.01
  final Bounds bounds;
  final String caption; // pack text, shown in the caption strip
  final String accessibilityText;
  final CardForm form; // ink, or typeset when a character has no glyph (commits nothing)
}

class AiWritingEngine {
  LaidOutCard layoutCard(String actionType, String renderedText, Bounds region, {double? top}); // throws LayoutError
  LaidOutCard layoutTemplate(String template, Map<String, Object?> params, Bounds region,
      {required String caption, double? top}); // balance_scale, number_line
  PenTimeline play(LaidOutCard card, {required int durationMs}); // at(tMs) gives ink and cursor from one clock
  List<NotebookOp> commit(LaidOutCard card, {required String pageId, required int nextSeq,
      required String Function(String prefix) newId, ...}); // ai_teaching layer only
}

class InkLessonStage extends ChangeNotifier implements LessonStage { ... } // in the app
```

Invariants (chapter 24): never draws outside the region; a card goes below what the AI already wrote in that region;
never touches student ink (the op log refuses it anyway); unsupported glyphs fall back to typeset text; reduced
motion shows whole groups with captions; a card is committed only when its pen finishes, so Stop leaves nothing half
written. The engine takes a region's `Bounds` rather than the `SemanticObject`, and a DRAW card's params reach the
stage on `StageAction.params`. AI commits raise the page revision but are not student edits, so the screen must not
pass them to `LessonPlayer.onPageChanged`.

### 4.6 Evidence store (`apps/learning_app/lib/learning_progress/`)

```dart
abstract class EvidenceStore {
  Future<Map<String, dynamic>> appendFromVerdict(Map<String, dynamic> verdict, {required DateTime observedAt});
  Future<Map<String, dynamic>> appendCorrection(String correctedEventId, Map<String, dynamic> verdict);
  Stream<Map<String, dynamic>> events({String? conceptId}); // learning-evidence-2.1, append only
  Future<void> eraseAll(); // chapter 12: correctable and erasable
}
```

Invariant: `independent`, `assistance_count` and `assessment_type` are copied from the server verdict, never from a
UI flag; every event passes `validateEvidence`.

### 4.7 Retention engine (`tools/reference_retention.py` now, Dart port later)

Python reference, the executable specification (same pattern as `tools/reference_ink.py`):

```python
from datetime import date

@dataclass(frozen=True)
class EvidenceIn:
    concept_id: str
    item_id: str
    assessment_type: str                  # procedural, transfer, retrieval, ...
    independent: bool
    verdict: str                          # correct, incorrect, partial, unknown
    verification: str                     # verified, unverified, reviewed
    observed_on: date

@dataclass(frozen=True)
class ReviewState:
    concept_id: str
    rung: int                             # index into Rules.ladder
    due: date
    level: Literal["unknown", "emerging", "independent", "delayed"]
    recent_items: tuple[str, ...]
    lapses: int

@dataclass(frozen=True)
class Rules:
    ladder: tuple[int, ...] = (1, 3, 7, 14, 30, 60, 90)   # chapter 12 illustrative intervals, days
    daily_cap: int = 5
    recent_window: int = 3

def schedule(state: ReviewState | None, ev: EvidenceIn, rules: Rules = Rules()) -> ReviewState | None: ...
def due_queue(states: list[ReviewState], today: date, rules: Rules = Rules()) -> list[ReviewState]: ...
def postpone(state: ReviewState, today: date, days: int = 1) -> ReviewState: ...
def pick_item(state: ReviewState, bank_ids: list[str]) -> str | None: ...
```

Rules (chapter 13, deterministic first): an unverified or `unknown` verdict changes nothing; an assisted attempt
sets the next review to tomorrow without moving up the ladder ("seek independent evidence before extending"); an
independent incorrect attempt drops to the first rung, adds a lapse and sets the level to `emerging`; an
independent correct attempt moves up one rung (two for `transfer`), level `independent`, or `delayed` when it is a
`retrieval` item answered at least one day after the previous evidence; `due_queue` returns at most `daily_cap`
states, oldest due first; `postpone` moves the due date without touching the rung or lapses; `pick_item` avoids the
last `recent_window` items.

```dart
abstract class RetentionEngine {
  ReviewState? schedule(ReviewState? current, Map<String, dynamic> evidence); // same results as the Python reference
  List<ReviewState> dueQueue(Iterable<ReviewState> states, DateTime today, {int cap = 5});
  ReviewState postpone(ReviewState s, DateTime today, {int days = 1});
  String? pickItem(ReviewState s, List<String> bankItemIds);
}
```

Data: local only (chapter 41: no longitudinal child tracking in the cloud). Fixtures:
`contracts/fixtures/retention/*.json` written by `tools/make_retention_fixtures.py`.

### 4.8 Intervention engine (later, G8)

```dart
abstract class InterventionEngine {
  bool get optedIn; // off by default
  HelpOffer? onSignal(ProgressSignal s, DateTime now); // offers "hint, example or more time?" after a cooldown; never acts alone
}
```

Signals are local (erase bursts, repeated wrong operation after a mark); no camera, no microphone, no emotion
inference (chapter 6). The server policy gains an `offer` intent only when this ships, which is a contract change
for later.

## 5. Request flows

Every flow starts with the session service: token, session owner, kill switch, body size, JSON, schema, epoch,
revision, idempotency, quota, session lock. Every flow ends with: planner compiles, gate checks, envelope self
check, ledger and session commit, response, client validation, lesson player.

### 5.1 Mark

```mermaid
sequenceDiagram
  participant N as Notebook (client)
  participant C as Tutor client
  participant S as Session service
  participant O as Orchestrator
  participant P as Perception
  participant R as Router and vault
  participant G as Gate
  participant A as Assessment
  participant D as Diagnosis and policy
  participant L as Planner
  N->>C: crop plan, labels, offered regions
  C->>S: turn request (mark) + PNG
  S->>O: TurnContext
  O->>P: read(image, labels, confirmed)
  P-->>O: readings or NeedsClarify
  O->>G: filter_clarify (if needed), then 422 clarify
  O->>R: route(question text)
  R-->>O: vault or Unsupported
  O->>R: vault.check(work lines)
  O->>G: oracle(verdict, answer ledger)
  O->>A: identify(question key, pending item)
  O->>D: observe, decide
  O->>L: compile(act, safe facts)
  L->>G: check_envelope
  O->>A: on_mark (verdict or none)
  O-->>S: envelope (+ verdict), commit ledger and session
  S-->>C: 200
  C->>N: validate, play
```

1. Client: build the crop plan from live lines in the question region (L1 is the question line); attach typed or
   confirmed lines; offer one example region.
2. Perception reads unconfirmed lines twice; disagreement raises clarify; the gate empties candidates that hold
   banned numbers; 422 `clarify`.
3. Router opens a vault for L1 or abstains (`fallback.unsupported`).
4. Orchestrator closes any open checkpoint (D07), sets `max_revision`.
5. Vault checks the work lines; the gate's oracle decides if a final line may be judged (bare and final caps by
   answer key).
6. Assessment identifies the item (pending transfer, review bank item, or the question).
7. Diagnosis observes the error; policy decides (ack, recheck, diagnose, show working, final limit, offer transfer).
8. Planner compiles; gate checks; ledger charge (feedback, recheck, transfer issued, bare check, final keys,
   first attempt) and session commit together; verdict if `on_mark` returned one.

### 5.2 Reply

1. Session service checks the checkpoint ID, that its accepted inputs include `checkpoint_reply.input`
   (`wrong_input` otherwise), and the phase.
2. Perception classifies the text into a reply label (model if configured, keyword baseline on failure).
3. Diagnosis interprets the label against the hypothesis; policy decides (example start, simpler probe, recheck,
   refuse answer, concept hint).
4. For an example start, the example generator draws a distinct item; `None` means a concept hint instead.
5. Planner, gate, commit (charge `example` or `hint`), response.

### 5.3 Hint

1. No question in the session: `mark.show_working`.
2. An open assessment: `assess.no_help`, the WAIT stays (no charge).
3. Hints left: the next rung of the hint ladder, pointing at the hypothesis line if it is in this request's crop;
   WAIT ink (resolved by a mark). Otherwise `hint.limit`.

### 5.4 Ask

1. Perception classifies `ask_text`.
2. `asks_for_answer`: `ask.no_answer`, phase unchanged. Anything else: the hint flow.

### 5.5 Assessment (transfer after help)

1. A mark completes the question after assistance; the assessment engine draws a transfer item (separate budget);
   the policy plays `ack.complete` plus `assess.transfer` in the offered region and WAITs for ink or text. Ledger:
   `transfer_state = issued`.
2. The client renders the item from the card params, creates a question region around it, and lets the student
   write working under it.
3. The student presses Mark: the crop's L1 is the item, with `question.confirmed_text` set to the item text the
   client rendered. The assessment engine sees the item's question key equals the pending item and returns a
   `transfer` verdict (independent unless help was given, which the policy refuses during the item).
4. A typed one line answer through `reply` is still accepted and marked by `mark_typed`.
5. Ledger: `transfer_state = answered`.

### 5.6 Review (retention)

No contract change: review items are held out items in the signed pack.

1. On app start or on demand, the retention engine reads local evidence, computes `due_queue(today)`, and picks a
   bank item for the first due concept that avoids recent items.
2. The lesson player renders the item locally from `review.item` and its params (pack text only), in a new question
   region.
3. The student solves it and presses Mark. The request is an ordinary mark whose L1 is the item with
   `confirmed_text` set.
4. The server's assessment engine recognises the bank item by its question key and returns a `retrieval` verdict
   (independent unless the student asked for help; help is allowed but makes it assisted).
5. The evidence store appends the verdict; the retention engine schedules the next review; postponing changes only
   the due date.

## 6. Contract position

The six 2.1 schemas do not change. These are the only contract level changes, all additive:

| Change | Kind | Files |
| --- | --- | --- |
| Validator context carries param types per slot; new error code `card_params` for a missing, extra or wrongly typed param | Runtime rule in both validators | `contracts/validate.py`, `tools/make_contract_fixtures.py` (`ENVELOPE_CTX` gains `params`; new fixtures `card_missing_param`, `card_extra_param`, `card_param_type`), `backend/app/content.py` `cards_ctx`, Dart validator later |
| `turn-response-2.1.schema.json`: the `{envelope, verdict?}` body and the verdict object; `envelope` is typed only as an object there (cross file `$ref` would need a schema registry in `validate.py`) and is checked by `validate_envelope` as today | New schema file, formalises the current body | `contracts/schemas/`, `tools/make_contract_fixtures.py` (new `verdict` folder), `tests/contracts/test_fixtures.py` (add the `verdict` kind), server validates every verdict before sending |
| Typed errors `wrong_input` (409), `busy` (409), `idempotency_mismatch` (422) | API error codes | `docs/backend.md`, `api.py` |
| A WAIT with `accepted_inputs == ["ink"]` is resolved by the next mark; ASK WAITs accept `voice` and `text` | Protocol semantics, documented | `docs/backend.md`, lesson player |
| Clarify candidates may be an empty list | API body semantics | `docs/backend.md`, tutor client |
| Pack: param type `position`, new slots, `error_classes` fields, `review_bank` | Content pack format, new pack hash | `content/packs/algebra-linear-v1/source.json`, `content.py` lint, `tools/build_pack.py` run |

If the founder prefers no new schema file, the verdict can instead be checked by a Python dataclass on the server
and by `validateEvidence` on the device; the evidence schema already enforces `independent` implies zero assistance.

## 7. Alpha and later

| Engine | Alpha (15 January) | Later |
| --- | --- | --- |
| Session service | Caps, locks, typed errors, token expiry | Accounts, consent records, deletion jobs (chapter 31) |
| Perception | One provider, two reads, gated clarify | Specialist math OCR, on device recognition, model routing (chapter 32) |
| Subject router | One adapter | Physics and English adapters (G8) |
| SolutionVault and verifier | Exact algebra, refined error classes | SymPy equivalence for wider grammars (chapter 28) |
| Diagnostic engine | One hypothesis, simpler probe, confirm or reject | Teacher labelled classifier (chapter 33 stage 2) |
| Teaching policy | Pure table above | Learned action classifier compared with the table (chapter 27) |
| Example generator | Seeded family plus reviewed items | Larger reviewed bank, more forms |
| Planner | All acts above | Streaming groups (chapter 30 later SSE) |
| Gate and ledger | Envelope, clarify and oracle rules | Cumulative semantic checks for free text, if free text ever returns |
| Assessment engine | Procedural, transfer, retrieval verdicts | Mistake tags in evidence (a 2.2 contract change), corrections from reviewers |
| Curriculum and pack | One concept, review bank | Concept graph, curriculum mappings, CASE identifiers (chapter 15) |
| Semantic Notebook | Lines, regions, crops, fixes D10 and D21 | Token level objects, PDF anchors |
| Protocol, tutor client, lesson player | Full | Event stream with resume (chapter 30) |
| AI writing and layout | Fixed glyph set, balance scale and number line | Richer glyphs, diagrams, interactive templates |
| Evidence store | Append only, erasable | Export, guardian views (chapter 41 permitting) |
| Retention engine | Ladder scheduler, local queue | FSRS for recall items, BKT for skills, after calibration (chapter 13) |
| Intervention engine | None (explicit requests only) | Opt in offers with cooldown |
| Speech, PDF | Stretch only | Push to talk, captions, PDF crop (chapter 25) |
