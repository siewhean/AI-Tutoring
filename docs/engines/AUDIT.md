# Engine audit

Date: 7 December 2026. Code audited: branch `week1-backend` at commit `303f9c9`.
Companion documents: `ARCHITECTURE.md` (the refined design) and `IMPLEMENTATION_PLAN.md` (the ordered tasks).

## 1. Scope and method

I read the engine chapters of `AI_Education_Master_Report_v2.md` (chapters 3, 4, 6, 7, 12, 13, 15, 20 to 34,
39 to 41 and 43), the companion specs (`02`, `03`, `05`, `06`, `09`), `DECISIONS_v2.md`, and every source file
in the repo: `backend/app/*.py`, `backend/eval/*`, `contracts/schemas/*.json`, `contracts/validate.py`,
`tools/*.py`, `packages/universal_ink`, `apps/learning_app`, `content/packs/algebra-linear-v1/source.json`,
`docs/*.md` and `docs/BACKLOG.csv`.

What I ran, from the repo root:

| Command | Result |
| --- | --- |
| `python3 -m pytest -q -p no:cacheprovider tests` | 86 passed |
| `python3 -I backend/eval/run.py` | 60 of 60 cases pass, 80 envelopes scanned, 0 leaks |
| Probe scripts against the real FastAPI app with the scripted vision fake (Appendix A) | Each defect below marked "reproduced" was seen in this session |

Not checked, and why:

* Dart and Flutter code was read, not run. Neither toolchain can be installed in this workspace; CI on GitHub runs them.
  Every Dart finding is marked "read only".
* No real model provider exists in the code, so provider behaviour (for example whether a vision model
  "corrects" a student's wrong line towards the right answer) is a risk, not a measurement.
* Pedagogical quality of cards, probes and examples needs an educator; `source.json` itself says
  "draft, not yet reviewed by an educator".
* Legal, privacy and provider data terms (chapter 41) are outside this audit.

Severity scale used below:

| Severity | Meaning |
| --- | --- |
| Critical | The protected answer can reach the student through a path that no gate checks |
| High | A core promise (no answer, honest independent evidence, a working server) breaks under plausible use |
| Medium | Wrong behaviour, wrong evidence or a crash under realistic but less common input |
| Low | Robustness, hygiene or a latent problem that needs another change to bite |

## 2. Engine overview

"Alpha" means needed for the 15 January 2027 adult technical alpha. "Side" is where the engine runs.

| Engine | Chapters | Code today | Alpha | Side | State |
| --- | --- | --- | --- | --- | --- |
| Perception (line reader, reply classifier, provider adapter) | 25, 26, 32 | `perception.py` | Yes | Server | Built with fakes; one Critical leak (D01), blocking calls (D04) |
| Subject router | 26, 28 | none (`algebra.check_question` acts as the only adapter) | Yes, minimal | Server | Missing; trivial for one subject |
| Private solver / SolutionVault | 26, 29 | `algebra.solve`, `protected_numbers`, `fingerprint`; session keeps the parsed question | Yes | Server | Works; no boundary, the policy reads the solution directly |
| Verifier | 26, 28, 7 | `algebra.check_lines`, `classify_step` | Yes | Server | Sound on solution sets; error naming too coarse (D06) |
| Diagnostic engine | 6, 26 | error class to probe map in the pack, reply labels in `policy._reply` | Yes, minimal | Server | No hypothesis record; replies change nothing beyond one branch |
| Intervention engine | 6, 26, 4 | none | No (explicit requests only) | Client signals, server policy | Later |
| Teaching policy | 27 | `policy.Tutor` | Yes | Server | Works on the happy path; state edge cases (D03, D07, D11) |
| Example generator | 7, 26 | `examples.generate` | Yes | Server | Distinct items; can raise into a 500 (D08) |
| Teaching planner and command compiler | 26, 30 | inline in `policy.py` (`_envelope`, action lists) | Yes | Server | Works; not separated from policy |
| Answer protection gate and disclosure ledger | 29, 7 | `gate.py`, `store.py` ledger | Yes | Server | Exact for card params; clarify path ungated (D01), oracle open (D02) |
| Assessment engine (server verdicts) | 12, 13, 26 | `policy._verdict`, `policy._assess` | Yes | Server | Independence wrong after feedback (D03); evidence gaps (D05) |
| Evidence store | 12, 31 | none (schema `learning-evidence-2.1` and `validate_evidence` only) | Yes | Client | Not started (backlog L01 says so) |
| Retention engine | 12, 13 | none | Yes, simple queue (chapter 13: "simple local review queue only if schedule permits") | Client, Python reference first | Not built |
| Curriculum and domain model | 15 | `content.py`, pack `concept`, `error_classes`, `example_families` | Yes, as the pack | Both | Pack works; no domain module, no held out review items |
| Quota, cost and session service | 31, 43 | `api.py`, `store.py` | Yes | Server | Works; unbounded sessions (D13), no token expiry (D19) |
| Semantic Notebook Engine | 23, 20 | `packages/universal_ink` (op log, line index, store), `tools/reference_ink.py` | Yes | Client | Strong core; line ID reuse with question regions (D10) |
| Educational Interaction Engine: protocol validator, pack renderer, lesson player | 26, 30 | `contracts/validate.py` (Python only); Dart side not started | Yes | Both | Validator misses card params (D12); Dart player not started |
| AI writing and layout engine | 24 | none (backlog N05 not started) | Yes, fixed glyphs and templates | Client | Not started |
| Speech pipeline | 25 | none | Stretch (backlog V01) | Client | Later |
| PDF source pipeline | 25 | none | Stretch (backlog N03) | Client | Later |

The named groupings map onto these rows: the Diagnostic Adaptive Teaching Engine (DATE) is the router, vault,
verifier, diagnostic engine, policy, example generator and gate; the Semantic Notebook Engine is
`universal_ink` plus region allocation and crop building; the Educational Interaction Engine is the planner,
the 2.1 protocol, the client validator, the lesson player and the AI writing engine (chapter 26: "logical
modules, not necessarily separate deployed services").

## 3. Defect list

| ID | Severity | Engine | One line | Status |
| --- | --- | --- | --- | --- |
| D01 | Critical | Perception, gate | Clarify candidates are raw model readings sent to the student with no gate; they can show the protected answer | Reproduced |
| D02 | High | Gate, ledger | The bare answer limit is bypassed by writing the final line differently; no cap on distinct final values, so the tutor is an answer oracle | Reproduced |
| D03 | High | Assessment, policy | Circling the wrong line and asking a probe is not counted as assistance; the next correct attempt is recorded as independent | Reproduced |
| D04 | High (latent) | API, perception | Provider calls run synchronously inside an `async` route and block the whole server; moving them to threads would expose shared `Tutor._req` and unlocked ledger reads | Reproduced (blocking) |
| D05 | Medium | Assessment | Evidence gaps: no verdict for an independent wrong attempt, none for assisted completion without a region, transfer answers only as typed text, variable letter ignored, help allowed during the transfer item | Reproduced |
| D06 | Medium | Verifier | Error naming is wrong for distribution errors, wrong operations on constants and bare guesses; a correct substitution check line is marked as an error | Reproduced |
| D07 | Medium | Policy | A new mark leaves the previous checkpoint open; answering the old probe starts an example and charges assistance | Reproduced |
| D08 | Medium | API, examples | Unhandled exceptions give HTTP 500: example generator exhaustion on the transfer path, overlapping object IDs, malformed JSON bodies | Reproduced |
| D09 | Medium | Ledger | The question fingerprint is not scale invariant: `6x + 14 = 44` gets a fresh ledger after `3x + 7 = 22` used it up | Reproduced |
| D10 | Medium | Semantic Notebook | Changing the question region at the same revision invalidates lines without a revision change and reuses object IDs for different strokes; the test named "ids are never reused" never checks reuse | Reproduced in the Python reference; Dart read only |
| D11 | Medium | Policy, protocol | Return and hint groups end in a WAIT whose checkpoint no reply can satisfy (409 `stale`); probe WAITs offer ink that the reply route cannot carry | Reproduced (stale); read (ink) |
| D12 | Medium | Protocol validator | `validate_envelope` does not check card params against the pack; missing or extra params pass | Reproduced |
| D13 | Medium | Session service | Session creation has no quota or cap; expired sessions stay in memory until touched | Reproduced |
| D14 | Low | Ledger | Read, modify, write is not atomic (lost update); charges are saved before the gate decides | Reproduced (store level) |
| D15 | Low | Vault, gate, eval | Protected numbers miss the divide first path for bracket questions (`2(x + 1) = 10` leaves 5 unprotected); the eval scanner has the same blind spot | Reproduced |
| D16 | Low | Perception | Keyword reply classifier misfires (any "answer" or "solution" means `asks_for_answer`) | Reproduced |
| D17 | Low | Gate, pack | The gate exempts any param named `line` by its name; the student numbers exemption is never exercised | Read |
| D18 | Low | Session service | A turn with a lower page revision than one already answered is accepted | Reproduced |
| D19 | Low | API, quota | Tokens never expire; spend is not released when a provider call fails; the idempotency cache is keyed only by the key, unbounded, and retries count against the daily quota | Read |
| D20 | Low | Policy, examples | `_set_question` keeps the old error class and line; the example budget also counts transfer items; `ledger.assessed` is set when the item is issued, not answered | Read |
| D21 | Low | Semantic Notebook | `OpStore.open` refuses the whole notebook if one stored operation breaks a rule; no quarantine | Read only (Dart) |

### D01 Critical: clarify candidates bypass the gate

Where: `backend/app/policy.py` lines 266 to 269 and 291 to 294 raise `TurnError("clarify", lines=[{"candidates": ...}])`;
`backend/app/perception.py` `read_twice` fills `candidates` from the two model reads. `gate.check` only sees envelopes.

Reproduction (scripted vision; Appendix A harness):

```
mark  L1 "3x + 7 = 22", L2 "3x = 15", L3 read once as "x = 6" and once as "x = 5"
-> 422 {"error": "clarify", "lines": [{"label": "L3", "candidates": ["x=6", "x=5"], "problem": "unsure"}]}
mark  L1 "3x + 7 = 22", L2 read as "3x = 16" and "3x = 15"
-> 422 {"error": "clarify", "lines": [{"label": "L2", "candidates": ["3x=16", "3x=15"], ...}]}
```

5 is the answer and 15 is on the protected path; in both scenarios the student wrote the first reading. A vision
model that sees the question in the crop has a reason to "tidy" a wrong line into the right one, so I expect this to
be the most likely leak once a provider is wired (not measured: no provider exists yet). It also breaks the closed output decision: model text reaches the
student. The adversarial case A04 only checks for letters in candidates, not numbers.

Why it matters: chapter 29 ("Treat every modality and sequence of turns as an output channel"), chapter 7
(never expose the answer), founder decision "closed output alpha".

Fix: pass every clarify line through the gate before it leaves the server. If any candidate for a line contains a
number in the protected set that the question does not print and that no agreed reading of this request contains,
send `candidates: []` for that line, so the client asks the student to type the line. Add the clarify body to the
eval leak scanner. Task T01.

### D02 High: the tutor is an answer oracle

Where: `policy.py` lines 283 to 289 detect a "bare" answer with the regex `-?[a-z]=-?\d+|-?\d+=-?[a-z]` on the
normalised text; `ledger.verdicts` (line 296) is counted but never used.

Reproduction (typed lines, no model, one session, question `3x + 7 = 22`):

```
"x = 1" -> hint.recheck_arithmetic      "x = 2" -> hint.recheck_arithmetic      "x = 5" -> mark.show_working (limit works)
"x = +4" -> hint.recheck_arithmetic     "x = +5" -> ack.complete + assessment
"x + 0 = 4" -> hint.limit               "x + 0 = 5" -> ack.complete
"1x = 6" -> hint.limit                  "1x = 5" -> ack.complete
["x = 4", "x = 4"] -> hint.limit        ["x = 5", "x = 5"] -> ack.complete
```

After the limit, a right guess still gets "ack.complete" and a wrong one a hint or the hint limit card, so the
student can find the answer by guessing. With typed lines this costs no model spend at all. Chapter 7: "repeated
confirmation attempts must not become an answer oracle"; chapter 29 leakage table, "Yes/no guessing games".

Fix: decide "bare" on canonical forms (no valid line that is neither the question restated nor a final form), and
add a cap on distinct final values judged per answer (see D09 for the key). Past the cap the final line is not
judged and the tutor plays a new card `mark.final_limit`. Task T03.

### D03 High: feedback is not counted as assistance

Where: `policy.py` diagnose path (lines 349 to 357) saves the ledger without touching `assistance`;
line 306 then treats `assistance == 0` as independent.

Reproduction:

```
mark  ["3x + 7 = 22", "3x = 22 + 7"]          -> diagnose (circle on line 2, probe.why_operation)
mark  ["3x + 7 = 22", "3x = 22 - 7", "3x = 15", "x = 5"]
-> acknowledge ack.complete, verdict(procedural, correct, independent=True, assistance=0)
```

The student was told which line was wrong and asked why, then fixed it. Chapter 12 and 13 make the independent
flag the core learning measure ("Correct responses obtained through hints or copying are not mastery"); chapter 6
puts "metacognitive prompt" on the assistance ladder. This inflates the one number the product exists to measure.

Fix: every delivered teaching act counts, by kind: `feedback` (a circled line with a probe), `hint`, `example`,
`recheck`. Independence means the first judged attempt on the item with zero assistance before it. Task T04.

### D04 High (latent until a provider is wired): the server blocks on model calls

Where: `api.py` line 143 `async def turn(...)` calls `tutor.turn(...)` (line 171), which calls
`VisionProvider.read_lines` twice synchronously.

Reproduction: a provider that takes 1 second per read, one mark turn and one `GET /health` sent 0.1 s later through
`httpx.ASGITransport`:

```
turn status 200 after 2.05s; /health (sent at 0.1s) finished at 2.05s
```

Every reviewer waits for every other reviewer's model calls. The obvious fix (a plain `def` route, which FastAPI
runs in a thread pool) exposes two shared state bugs: `Tutor.turn` stores the request on the shared tutor
(`self._req = req`, line 103) and every helper reads `self._req`, so two sessions in two threads can build an
envelope from each other's request; and the ledger is read without the store lock and written whole (D14).

Fix: pass a per turn context object instead of `self._req`; one lock per session (a second concurrent turn on
the same session answers 409 `busy`, matching chapter 27 "one active turn per session"); run the turn in a worker
thread (`run_in_threadpool`); provider calls with a timeout; atomic ledger updates. Task T07.

### D05 Medium: evidence gaps in the assessment engine

Reproduction (each line is a separate probe):

```
mark ["4x + 1 = 33", "4x = 34"] (first attempt, wrong)        -> diagnose, no "verdict" in the body
mark wrong, hint, mark right with offered_regions = []       -> acknowledge ack.complete, no "verdict" in the body
transfer item 2y + 4 = 12, reply text "q = 4"                -> verdict(transfer, correct, independent=True)
transfer item open, then intent hint                          -> 200 hint (hint.inverse_operation) is given
```

* Chapter 13: "if independently incorrect, schedule short review after relearning". The retention engine
  cannot do that without an `incorrect` verdict for an independent first attempt.
* The no region branch (`policy.py` lines 315 to 318) returns no verdict at all, so an assisted completion leaves no
  evidence.
* The transfer item can only be answered with `checkpoint_reply.text`, a single line. In the closed output alpha
  nothing on the client turns ink into text, so in practice the item cannot be answered in ink, and its working is
  never checked. `_assess` (line 448) compares solution sets and ignores the variable letter.
* Chapter 27: "Independent submission: ASSESS_INDEPENDENTLY; no hint during attempt". `_hint` serves a hint and
  silently abandons the open item.

Fix: Task T04 (first attempt verdicts, no region verdict) and T15 (transfer and review items answered by a normal
mark turn that the server recognises by fingerprint; help refused while an assessment is open; typed answer checks
the letter).

### D06 Medium: verifier names errors wrongly, and marks a correct check line wrong

Where: `algebra.classify_step` (line 267). Rule 2 (line 285) treats any change to one side's value as
"operation on one side"; rule 4 (lines 297 to 305) calls anything with the right variable layout an
"arithmetic slip".

Reproduction (`check_lines`):

| Question | Lines | Engine says | Actually |
| --- | --- | --- | --- |
| `2(x + 1) = 10` | `2x + 1 = 10` | `operation_one_side` | distribution error |
| `3(x - 2) = 9` | `3x - 2 = 9` | `operation_one_side` | distribution error |
| `3x + 7 = 22` | `3x = 22 / 7` | `arithmetic_slip` | divided instead of subtracting |
| `3x + 7 = 22` | `x + 7 = 22 / 3` | `arithmetic_slip` | divided only one term |
| `3x + 7 = 22` | `x = 1` | `arithmetic_slip` | a guess with no working |
| `3x + 7 = 22` | `3x = 15`, `x = 5`, `3(5) + 7 = 22` | error on line 3, `unclassified` | correct work and a correct substitution check |

An `arithmetic_slip` plays `hint.recheck_arithmetic`, whose text says the line "has the right idea", which is
false for every slip row above. (`3x = 7 - 22` also gives `arithmetic_slip`; I left it out of the table because a
subtraction done the wrong way round cannot be told apart from a sign slip on the line alone. The existing case
V25, `2(x + 3) = 14` to `2x + 3 = 14`, encodes the distribution misreading as `operation_one_side` and will change
when this is fixed.) The last row is a wrong mark on correct work; chapter 40 says
"confident wrong marks count worse than abstention". The solution set method itself is sound and accepts any valid
method (dividing first, collecting on the right), which is a real strength.

Fix: Task T09 (check lines are never errors, P0) and T18 (taxonomy: `rewrite_error`, constant operations under `inverse_operation_wrong`,
`final_without_working`, slip only for near misses, otherwise `unclassified` and the open probe).

### D07 Medium: a new mark does not close the open checkpoint

Where: `_mark` never clears `s.checkpoint` or `s.phase` unless the question changes (`_set_question`, line 244).

Reproduction:

```
mark ["3x + 7 = 22", "3x = 22 + 7"]   -> diagnose, checkpoint cp-A
mark ["3x + 7 = 22", "3x = 15"]       -> acknowledge ack.correct_step   (student fixed the line)
reply to cp-A "I moved it"            -> 200 example (example.equation, example.balance, example.step_subtract)
```

The example teaches an error that no longer exists and charges assistance. Chapter 27 transition table:
"Any / edit, page switch: STALE; invalidate turn and old anchors".

Fix: a mark that passes perception closes any open checkpoint and resets the phase first. Task T05.

### D08 Medium: unhandled exceptions return HTTP 500

Reproduction:

```
question "2x + 3x + 4x + 5x + 6x + 7x + 8x + 9x = 88" (literals cover every multiplier 2..9 of the family)
mark ["...", "44x = 87"] -> diagnose;  reply "no idea" -> hint (example impossible, caught);
mark ["...", "44x = 88", "x = 2"] -> 500 Internal Server Error   (NoDistinctItem on the transfer path, policy.py line 319)

mark with crop labels {"L1": "obj-1", "L2": "obj-2"} and offered region id "obj-2"
-> 500 (the server's own validate_envelope raises ContractError target_kind; policy.py line 167 does not catch it)

POST /v1/sessions with body "{not json"       -> 500
POST /v1/access/redeem with body [1, 2]        -> 500
POST /v1/sessions/{id}/turn with body "["      -> 500
```

Chapter 27: "Unverified/unsupported/unsafe: ESCALATE or abstain; reviewed fallback"; chapter 31: every route
validates schema. A 500 gives the client nothing to show and leaves the student stuck.

Fix: Task T06. Generator exhaustion returns a result, not an exception; request object IDs must be distinct
(422 `bad_request`); a failed self check becomes `fallback.try_again` plus a logged code; JSON errors give 422.

### D09 Medium: the ledger key is not scale invariant

Where: `algebra.fingerprint` (line 220) hashes `lhs - rhs` with a positive variable coefficient but no scaling.

Reproduction:

```
fingerprints: "3x + 7 = 22" = "3x = 15" = 4ae4916d...;  "6x + 14 = 44" = "6x = 30" = 355c1e3c...;  "x = 5" = c67947ae...
3 hints on "3x + 7 = 22", 4th -> hint.limit; new session, "6x + 14 = 44" -> diagnose, then hint (fresh budget)
bare checks: 3 times "3x + 7 = 22" + "x = 4" -> limit reached; "6x + 14 = 44" + "x = 4" -> judged again
```

For one variable linear equations, two equations are equivalent exactly when they have the same solution, so
the only key that every restatement, intermediate line and scaled copy shares is the solution itself. Fix: keep
the question fingerprint for item identity and hint and example budgets (fresh generic hints for a scaled copy are
harmless in the closed output alpha), and add an answer key (HMAC of the reduced solution) for the oracle counters
of D02. Task T02.

### D10 Medium: line object IDs reused when the question region changes

Where: `tools/reference_ink.py` `LineIndex.refresh` (object ID `line-{page}-r{rev}-{k}`, line 269) and the Dart
mirror `packages/universal_ink/lib/src/lines.dart` line 173. The app calls `lines.refresh(page, region: r)` at the
same revision whenever the student changes the question region (`notebook_controller.dart` line 128).

Reproduction (Python reference, which the Dart golden tests must match):

```
3 strokes: a1, a2 on one line, b1 on another; refresh at revision 3
no region        {'line-p1-r3-0': (['a1','a2'], live), 'line-p1-r3-1': (['b1'], live)}
region B only    {'line-p1-r3-0': (['a1','a2'], invalidated at 3), 'line-p1-r3-1': (['b1'], live)}
region left      {'line-p1-r3-0': (['a1'], live), 'line-p1-r3-1': (['b1'], live)}
```

The same ID first meant `[a1, a2]`, was invalidated, then came back live for `[a1]`, all at revision 3. That
breaks the semantic object rule ("IDs are never reused") and the meaning of a revision: an envelope checked at
revision 3 can be valid or not depending on UI state. `tests/ink/test_reference_ink.py`
`test_revision_only_rises_and_ids_are_never_reused` builds a `seen` set and never asserts on it, so the reuse
check its name promises does not exist. Dart behaviour: read only, not run.

Fix: the line index never depends on the region; the region filters which live lines go into a crop. IDs come
from a counter that never repeats (persisted with the page) or from the signature. Task T10 (Python reference and
fixtures) and client task C01.

### D11 Medium: WAIT checkpoints that no reply can satisfy

Reproduction:

```
... diagnose, reply, reply, reply -> return group ending WAIT(["ink"], cp-R)
reply to cp-R "ok"                 -> 409 {"error": "stale", "detail": "no question is open"}
hint -> hint group ending WAIT(["ink"], cp-H); reply to cp-H -> 409 stale
```

The server issues checkpoints it will never accept (`_reply` falls through to line 427 for phases `wait_return`
and `observe`). The lesson player has no rule for this. The opposite gap also exists: probe and example WAITs
(policy.py lines 357, 396, 416, 446) offer `"ink"`, but the reply route needs `checkpoint_reply.text`, and in the
closed output alpha nothing on the client turns ink into text, so an ink reply to a question cannot be sent.

Fix: document that a WAIT whose `accepted_inputs` is only `["ink"]` is resolved by the next `mark` turn; ASK
WAITs offer `["voice", "text"]` only (voice is an on device transcript the student confirms, chapter 25); store
the accepted inputs with the checkpoint and answer a reply whose input is not accepted with 409 `wrong_input`.
Task T05.

### D12 Medium: the envelope validator does not check card params

Reproduction: take the `EXAMPLE` envelope from `tools/make_contract_fixtures.py`, set
`example.equation` params to `{}` and `example.step_subtract` params to `{"b": 4, "answer": 5}`;
`validate_envelope(ev, ENVELOPE_CTX)` accepts it.

The server is protected by `Pack.ref`, but the client validator must apply the same rules (`validate.py`
docstring) and a renderer given a missing param shows a raw `{b}` or crashes. Fix: the validator context carries
each slot's param names and types; new error code `card_params`. Task T08.

### D13 Medium: unbounded sessions

Reproduction: 500 `POST /v1/sessions` with one token: `len(app.state.sessions) == 501`, daily turn quota used 0.
Expired sessions are removed only when someone touches them (`api.py` `live_session`). Fix: at most a few live
sessions per token (oldest dropped), a sweep on every start, and session starts counted. Task T06.

### D14 Low: ledger updates are not atomic, and are written before the gate

Reproduction at store level: two turns read the same ledger row, each adds one hint and saves; the row ends with
1 hint, not 2. Today the blocking route hides this; any thread pool or second worker exposes it. Separately, hint
and example paths save the charge before `_envelope` runs the gate, so a blocked envelope still costs the student
budget (the safe direction, but it makes `assistance_count` wrong). Fix: `Store.update_ledger(token, key, fn)` in
one `BEGIN IMMEDIATE` transaction, called after the envelope passed the gate. Task T02.

### D15 Low: protected path misses the divide first route

`protected_numbers("2(x + 1) = 10")` is `{-8, -4, 4, 8}`. The natural first step `x + 1 = 5` makes 5 answer bearing,
and 5 is not protected. Real impact is small in the closed output alpha (only generator numbers reach the
student, and they are random), but the gate's own definition is incomplete and `backend/eval/run.py`
`protected_independent` uses the same collected form, so the eval cannot catch it. Fix: add, for each bracket
`k(…)` on a side alone, the value of the other side divided by `k`. Task T11.

### D16 Low: keyword classifier misfires

`"I moved the 7 so the answer is on one side"` gives `asks_for_answer`; `"I don't know what mistake I made"` gives
`slip`; `"i added seven to both sides"` gives `unclear`. It is a baseline by design; the fix is narrower request
phrases and a frozen reply set in the eval. Task T21.

### D17 Low: the gate trusts a param's name

`gate.POSITION_PARAMS = {"line"}`: any param called `line` skips the protected number rule, and the eval scanner
masks it the same way. A pack author could name a quantity `line`. Fix: a pack param type `position` checked by
lint, and the gate keyed on the type. The student number exemption (`banned = protected - student_numbers`) is never
exercised because the generator bans protected numbers itself; keep it out of new cards. Task T12.

### D18 Low: page revision can go backwards on the server

Reproduction: a mark at revision 41, then a mark at revision 5 on the same session: both 200. Revisions only rise
(decision of 7 December); a lower revision is a late or replayed request. Fix: the session keeps the highest
revision seen and answers a lower one with 409 `stale`. Task T05.

### D19 Low: tokens, spend and idempotency hygiene

Read in code: `tokens` rows have no expiry (chapter 31: "high-entropy expiring tokens"); `reserve_spend` is never
released when the provider fails (companion `09`: "release unused reservation"); `s.idem` is keyed by the key only
(a different body with the same key gets the first answer), grows without bound, and `count_turn` runs before
the cache, so retries count against the quota. Tasks T06, T07 and T22.

### D20 Low: stale session fields and budget accounting

Read in code: `_set_question` (line 237) resets the phase and example but not `error_label` or `error_class`, so a
hint on a new question can use the old question's hint card; `_start_example` compares `len(ledger.examples)`
(transfer items included) with `examples_per_question`; `ledger.assessed = True` (line 321) is set when the item
is issued, so a student who stops before answering never gets another transfer item for that question. Tasks T04,
T15 and T17.

### D21 Low (read only, Dart): one bad operation locks the notebook

`op_store.dart` line 49 lets a rule violation in a stored line propagate out of `OpStore.open`
("let it surface"); `main.dart` then shows "This notebook could not be opened". A torn last line is handled,
but a valid JSON line that breaks a rule (for example after a schema change) loses access to the whole page.
Fix: keep everything before the bad line, move the rest to a quarantine file, and show a recoverable notice.
Client task C01.

## 4. Findings per engine

Each entry: purpose; what the documents specify; what exists and is tested; gaps and risks; alpha and side.
The refined design for each is in `ARCHITECTURE.md` under the same name.

### 4.1 Perception

Purpose: turn a labelled crop and student replies into checked, closed inputs; nothing else touches a model.

Documents: chapter 25 (selected crop only, line grouping, confirm ambiguous transcription, crossed out work is
uncertain, push to talk), chapter 26 table ("Validated candidate question/work objects and confidence"),
chapter 27 ("RECOGNIZE / ambiguous: CLARIFY_INPUT; do not mark"; "Perception and solver may disagree: abstain or
clarify"), chapter 32 ("A second model is not an independent proof; correlated errors remain possible"; provider
adapter with a common schema), companion `09` (atomic quota reservation, release unused reservation).

Code: `perception.py`: `VisionProvider` and `ReplyClassifier` protocols, `NotConfigured`, `read_twice` (two reads;
high when normalised strings agree, medium when canonical forms agree, low otherwise; same raw nonlinear reading
gives a `problem`), `KeywordClassifier`, `classify_reply` (label must be in the list). `policy._readings` merges
typed `confirmed_lines`. Tested: `test_read_twice_confidence_and_bad_answers`, `test_keyword_classifier`,
`test_disagreeing_reads_ask_the_student`, `test_no_provider_means_offline_not_a_guess`, adversarial A04 and A05.

Gaps and risks: D01, D04, D16, D19 (spend). The two reads come from the same provider and prompt, so agreement
measures stability, not truth; nothing returns the agreed reading to the client, so the student cannot see what the
tutor read and correct it (chapter 23: "The learner can correct transcription and challenge the mark"). No provider
adapter exists yet (founder decision open).

Alpha: yes. Side: server (line reading and reply labels); the crop itself is built on the client.

### 4.2 Subject router

Purpose: decide whether a question belongs to a supported adapter, or abstain.

Documents: chapter 26 ("Supported adapter or abstention"), chapter 28 (each adapter defines concept IDs, input
grammar, permitted methods, error taxonomy, rubric, example family, templates and fallback), chapter 35 (algebra
only in the alpha).

Code: none as a module. `algebra.check_question` and the `unsupported` fallback act as a one adapter router.
Tested through `test_unsupported_question_falls_back`, `test_question_scope`.

Gaps: no adapter interface, so physics or English would mean editing the policy. Alpha: a thin router with one
adapter. Side: server.

### 4.3 Private solver and SolutionVault

Purpose: derive the protected answer privately and expose only bounded facts.

Documents: chapter 26 ("exposes only bounded verdicts, error anchor, allowed concept and candidate diagnosis to
policy"; "It cannot access arbitrary tools or the vault"), chapter 29 ("SolutionVault remains short-lived,
isolated with least privilege, no raw logs, exports, analytics, captions or client responses"), chapter 28
(restricted parser, no eval).

Code: `algebra.py`: exact fractions, a restricted recursive descent parser with size limits, `solve`,
`check_question`, `fingerprint` (HMAC), `protected_numbers`. The session keeps `question: Equation` in memory; the
store never holds an equation. Tested: `test_solves`, `test_refuses` (including injection strings),
`test_question_scope`, `test_fingerprint_survives_restating_and_intermediate_lines`, `test_protected_numbers`.

Gaps: no boundary object; `policy.py` imports `solve` and `protected_numbers` and `_assess` solves directly, so
the policy layer can read the answer (fine in a closed alpha, but the documents ask for least privilege). D09,
D15. Alpha: yes. Side: server only, never serialised.

### 4.4 Verifier

Purpose: judge each submitted line against the private solution and name the first error.

Documents: chapter 26 ("Safe verdict, error category, target ID, confidence"), chapter 28 (equivalence under
domain, multiple valid methods), chapter 7 ("A numerical final answer alone is not sufficient to verify every
step"; acknowledge correct reasoning), chapter 39 ("abstain rather than claim correctness").

Code: `check_lines` (first line whose solution set differs is the error; later lines not judged; `complete` when
the last line is `v = s`), `classify_step` (kept sign, one side, wrong inverse, slip, unclassified). Tested:
`test_line_checking`, `test_kept_sign_*`, verification suite V01 to V32.

Gaps: D06. Alpha: yes. Side: server.

### 4.5 Diagnostic engine

Purpose: hold reversible hypotheses about why an error happened and choose the next discriminating question.

Documents: chapter 6 (store observation, candidate causes, confidence band, supporting and contradicting evidence,
question, response, status unconfirmed, confirmed or rejected; "I don't know" gets a simpler probe or concise
explanation; a self reported slip is verified with a fresh attempt), chapter 26 table.

Code: the pack maps each error class to a misconception and a probe (both null for `arithmetic_slip`, the
misconception null for `unclassified`); reply labels map to misconceptions;
`policy._reply` treats `asks_for_answer`, `slip`, and everything else (go to example). Nothing records whether the
reply confirmed or rejected the observed error; `unclear` jumps straight to a full example. Tested only through the
dialogue suite (D01 to D03, D06).

Alpha: yes, minimal (hypothesis record in the session, one simpler probe, confirm or reject). Side: server.

### 4.6 Intervention engine

Purpose: decide whether to stay silent, offer help or ask, from help requests and opt in progress signals.

Documents: chapter 6 (opt in proactive help, cooldowns, no surveillance), chapter 4 (remain silent while the
student makes progress), chapter 26 table, chapter 3 feature register (proactive opt in intervention is a later
gate).

Code: none. The alpha acts only on explicit Mark, Hint and Ask. Alpha: no. Side: signals on the client, the
decision in the server policy. Later.

### 4.7 Teaching policy

Purpose: one explicit state machine that picks one pedagogical action per turn.

Documents: chapter 27 (states, transition table, one active turn per session, WAIT is terminal, no timer bypass,
idempotent retries, guard failure does not trigger retries, log action and policy version), chapter 6 assistance
ladder.

Code: `policy.Tutor` with `Session.phase` in `observe`, `wait_diagnose`, `wait_example_1`, `wait_example_2`,
`wait_return`, `wait_assess` (`wait_hint` is declared but never set). Limits: 3 hints, 2 examples, 2 bare checks.
Tested: the API flow tests, dialogue and adversarial suites.

Gaps: D03, D07, D11, D18, D20; the hint card never escalates (three identical `hint.balance` cards in dialogue D10),
so there is no assistance ladder; orchestration, decisions and envelope building live in one class, so transitions
cannot be tested without HTTP. Alpha: yes. Side: server.

### 4.8 Example generator

Purpose: a verified, distinct example or transfer item that cannot map onto the protected answer.

Documents: chapter 7 (match the skill, not a renumbering; compare structure, parameter mapping, answer, surface
context and prior hints; reviewed bank preferred), chapter 28 (the 2y + 4 = 12 example), chapter 26.

Code: `examples.generate` draws `a v + b = c` from the pack family with a seeded RNG, bans protected numbers,
original multipliers, the original letter and items already shown. Tested:
`test_examples_are_distinct_for_many_questions`, dialogue A15 (second example differs).

Gaps: D08 (exhaustion raises), D20 (budget shared with transfer items); the family only ever produces additions
with positive numbers, so a question with subtraction always gets an addition example (an educator should decide if
that is acceptable). Alpha: yes. Side: server.

### 4.9 Teaching planner and command compiler

Purpose: turn a chosen action and safe facts into an ordered, timed group of card references.

Documents: chapter 26 ("Teaching planner: candidate visual and speech commands"; "compiler produces versioned
commands"), chapter 30 (allowlisted actions, WAIT last, ASK before matching WAIT, one short group per HTTP turn),
chapter 24 deterministic layout contract (planner names regions, never pixels).

Code: inline in `policy.py`: each branch writes its own action list; `_envelope` sets `seq`, `start_ms`,
checkpoint IDs, versions, runs the gate and `validate_envelope`. Tested through every API test (every envelope is
validated) and the fixtures.

Gaps: slot names are spread through the policy; no table of action to group, so a new card means editing policy
branches. Alpha: yes (extraction). Side: server.

### 4.10 Answer protection gate and disclosure ledger

Purpose: release only envelopes that cannot reveal the answer, alone or over time.

Documents: chapter 29 (all modalities, cumulative hints, guessing games, relabelling the original, cache only
approved events, zero severe leaks as a release gate), chapter 7 (no answer oracle), chapter 26.

Code: `gate.check` (slot allowed for purpose; no protected integer in params; rendered text scanned again);
ledger in `store.py` keyed by token hash and question HMAC (hints, assistance, bare checks, examples shown,
assessed). Tested: `test_gate_blocks_protected_numbers_and_wrong_slots`,
`test_gate_allows_numbers_the_student_wrote_and_line_positions`, `test_leak_scanner_can_fail`, adversarial A01 to
A18 with an independent SymPy scanner.

Gaps: D01, D02, D09, D14, D15, D17. The structural gate is the strongest part of the server; the holes are all in
paths that do not go through it. Alpha: yes. Side: server.

### 4.11 Assessment engine and evidence store

Purpose: turn attempts into honest evidence: correct or not, independent or assisted, verified or not.

Documents: chapter 12 (unseen independent item after the lesson; record concept, type, item version, result,
assistance, verification, time), chapter 13 (store independent and assisted attempts separately; immutable events;
recompute after corrections), chapter 31 ("Evidence table is append-only logical events with
correction/revocation"), backlog L01 ("No assisted attempt counted independent").

Code: server: `_verdict` builds a 2.1 verdict; `_assess` marks the typed transfer answer. Client: the
`learning-evidence-2.1` schema and `validate_evidence` (correction rules) exist with six fixtures; no writer. Tested:
`test_full_chapter_28_flow`, `test_correct_alone_is_independent`, evidence fixtures.

Gaps: D03, D05, D20; no schema for the verdict object the client copies (the evidence schema covers the device
event, not the server payload). Alpha: yes. Side: verdicts on the server, the append only evidence store on the
client.

### 4.12 Retention engine

Purpose: schedule delayed independent retrieval of concepts and pick fresh items for it.

Documents: chapter 12 (intervals 1, 3, 7, 14, 30 days as heuristics; reteach and reassess after a failed review;
daily cap, postponement without penalty; dashboard separates observed from predicted), chapter 13 (deterministic
rules first, the illustrative `next_review_days`, clamp 1 to 90, FSRS and BKT later; fall back to fixed schedules
when evidence is sparse), chapter 21 (local review queue optional in January), chapter 41 (no longitudinal child
tracking until approved).

Code: none. `grep` finds no retention, review or schedule code anywhere.

Alpha: a simple local queue if time allows (chapter 13); the scheduler is pure and deterministic, so its Python
reference and golden fixtures can be written now and ported to Dart later, the same pattern as
`tools/reference_ink.py`. Side: client (personal data stays local).

### 4.13 Curriculum and domain model

Purpose: one versioned source for concepts, misconceptions, probes, example families, assessment items and
mappings.

Documents: chapter 15 (concept card fields; separate local syllabus mappings; manifest pins question variants
and held out assessment variants; revoke a flawed pack without invalidating history), chapter 31 (`curriculum.py`).

Code: `content.py` (`lint`, canonical build, sha256, Ed25519 `sign` and verification, `ref`, `render`), pack
`concept`, `error_classes`, `reply_labels`, `example_families`, one card with 25 slots. Tested: pack build, lint,
signature, ref types.

Gaps: no held out review items (needed for retention), no param types beyond `int` and `var` (D17), no test that
every slot the policy uses exists with the expected params (a pack edit can turn into a runtime 500 through
`PackError`). The server loads the pack without a public key, which is fine for its own file; the client must
verify. Alpha: yes. Side: both (same signed pack file).

### 4.14 Quota, cost and session service

Purpose: invites, tokens, sessions, caps, kill switch, idempotency.

Documents: chapter 31 (every route validates ownership, size, schema, quota, idempotency and revision; expiring
tokens), chapter 43 (hard caps, kill switch, track rejected calls), companion `09`.

Code: `api.py`, `store.py`. Tested: token, invite single use, ownership, epoch, idempotency, quota, kill switch,
spend cap, image checks, pack mismatch. Gaps: D08, D13, D18, D19. Alpha: yes. Side: server.

### 4.15 Semantic Notebook Engine

Purpose: the canonical page: strokes, operation log, revisions, line objects, regions, crops.

Documents: chapter 23 (logical page units, layers, stable IDs, invalidate on edit, AI references IDs not pixels),
chapter 20 three plane architecture, decisions of 7 December (revision only rises, undo is an operation).

Code: `tools/reference_ink.py` (executable spec), `packages/universal_ink` (`PageLog`, `OpStore`, `LineIndex`,
`groupLines`), `NotebookController`. Tested: Python golden scenarios, 1,000 strokes on 20 lines, AI never changes
student strokes under random ops; Dart golden replay and store tests (run in CI, not here).

Gaps: D10, D21; no example region allocation, no crop builder (labels L1..Ln and the raster), no
`question_region` object (the region is a UI filter today). Alpha: yes. Side: client.

### 4.16 Educational Interaction Engine (protocol, validator, lesson player)

Purpose: play only approved groups, in order, honour WAIT and STOP, reject stale and late events.

Documents: chapter 30 (validate at server and client; WAIT last; edit, cancel or page switch invalidates; a server
response cannot override local cancellation; do not draw at old coordinates), chapter 27 transition table,
chapter 4 acceptance scenarios.

Code: `contracts/validate.py` (Python), 6 schemas, 33 envelope, 6 stroke and 6 evidence fixtures, 7 op fixtures. The Dart
validator and lesson player are not started (backlog I01, I02). Gaps: D11, D12. Alpha: yes. Side: client, with the
Python validator as the reference and the server self check.

### 4.17 AI writing and layout engine

Purpose: draw approved cards as handwriting in a reserved region with a cursor that follows the pen.

Documents: chapter 24 (centreline glyph paths, layout in page units, arc length playback, one clock for cursor and
ink, templates such as the balance scale, typeset fallback, reduced motion; renderer rejects stale revisions and
unsupported templates), chapter 4 (never cover the student's work; new page if no space).

Code: none (backlog N04, N05 not started). Alpha: yes, with a fixed glyph set and two templates. Side: client.

### 4.18 Speech and PDF pipelines

Documents: chapter 25. Code: none. Backlog lists both as stretch (V01, N03). Alpha: no. Side: client.

## Appendix A. Probe harness

The probes ran against `create_app` with `backend/eval/fakes.ScriptedVision`. To rerun, save this as a script,
run it from the repo root, and call `T(tmp_path).send(...)` as in the reproductions above.

```python
import base64, sys, uuid
sys.path.insert(0, ".")
from fastapi.testclient import TestClient
from backend.app.api import Config, create_app
from backend.eval.fakes import PNG, ScriptedVision
IMG = base64.b64encode(PNG).decode()

class T:
    def __init__(self, tmp, **cfg):
        self.vision = ScriptedVision()
        self.app = create_app(Config(fp_key=b"k" * 32, data_dir=tmp, **cfg), vision=self.vision)
        self.c = TestClient(self.app, raise_server_exceptions=False)
        code = self.app.state.store.create_invites(1)[0]
        tok = self.c.post("/v1/access/redeem", json={"invite_code": code, "device_key_id": "probe-device"}).json()["token"]
        self.h = {"Authorization": f"Bearer {tok}"}
        self.new_session()

    def new_session(self):
        r = self.c.post("/v1/sessions", json={"page_id": "p1", "pack_sha256": self.app.state.pack.sha256}, headers=self.h)
        self.sid, self.rev, self.epoch, self.last = r.json()["session_id"], 10, 0, None

    def send(self, intent, lines=None, *, typed=False, reply=None, ask=None, regions=True, checkpoint=None):
        """lines[0] is the question. typed=True sends them as confirmed text (no model);
        otherwise each item is what the scripted vision reads (a tuple gives two different reads)."""
        self.rev += 1
        labels = {f"L{i+1}": f"line-{self.rev}-{i}" for i in range(len(lines))} if lines else None
        req = {"protocol_version": "2.1", "idempotency_key": str(uuid.uuid4()), "session_id": self.sid,
               "page_id": "p1", "page_revision": self.rev, "cancel_epoch": self.epoch, "intent": intent,
               "crop": {"image_ref": "inline", "scale": 2.0, "labels": labels} if labels else None,
               "question": {"object_id": "qr-1", "confirmed_text": lines[0] if (lines and typed) else None},
               "offered_regions": [{"id": "rgn-ex-1", "w": 300, "h": 200}] if regions else [],
               "checkpoint_reply": None}
        if lines and typed and len(lines) > 1:
            req["confirmed_lines"] = {f"L{i+1}": t for i, t in enumerate(lines) if i > 0}
        elif lines:
            self.vision.set(**{f"L{i+1}": t for i, t in enumerate(lines)})
        if intent == "reply":
            cp = checkpoint or [a for a in self.last["actions"] if a["type"] == "WAIT"][0]["checkpoint_id"]
            req["checkpoint_reply"] = {"checkpoint_id": cp, "input": "text", "text": reply}
        if ask is not None:
            req["ask_text"] = ask
        r = self.c.post(f"/v1/sessions/{self.sid}/turn", headers=self.h,
                        json={"request": req, "image_base64": IMG if (lines and not typed) else None})
        j = r.json() if r.headers.get("content-type", "").startswith("application/json") else {"raw": r.text}
        if "envelope" in j:
            self.last = j["envelope"]
        return r.status_code, j
```

The blocking probe (D04) used `httpx.AsyncClient(transport=httpx.ASGITransport(app=app))` with a provider whose
`read_lines` calls `time.sleep(1.0)`, and `asyncio.gather` of one mark turn and one `GET /health` sent 0.1 s later.
The line ID probe (D10) used `tools.reference_ink.Page` and `LineIndex` directly, as shown in D10.
