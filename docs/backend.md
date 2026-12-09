# Tutor server

A single FastAPI process (backlog A01 to A05, C01, L01, Q01). Pure Python; no model is wired in
yet because the provider and its data terms are still an open decision. Without a provider the
server still marks lines the student has typed or confirmed, and answers `offline` for crops.

On iPadOS, on-device Apple Vision OCR (`ON_DEVICE_OCR=true` by default on iOS) reads handwritten
lines locally using `VNRecognizeTextRequest` and sends `question.confirmed_text` and
`confirmed_lines`, so the laptop only needs to run lightweight `uvicorn backend.app.api:app` with
**0 MB of local ML models**.

## Run it locally

```
pip install -r requirements.txt
export TUTOR_FP_KEY=$(python3 -c "import secrets; print(secrets.token_hex(32))")   # keep it stable in production
export TUTOR_DATA_DIR=./var
python3 -I backend/tools/issue_invites.py 3        # one code per reviewer, shown once
uvicorn backend.app.api:app --port 8080
```

Settings (environment): `TUTOR_ENABLED` (0 is the kill switch), `TUTOR_TURNS_PER_TOKEN_PER_DAY`
(300), `TUTOR_TURNS_GLOBAL_PER_DAY` (3000), `TUTOR_MONTHLY_SPEND_CAP_CENTS` (9000, the plan's
S$90 model budget), `TUTOR_SESSION_IDLE_SECONDS` (2700), `TUTOR_LEDGER_RETENTION_DAYS` (90). In code: at most 3 live sessions per
token (the least recently used is dropped when a fourth starts, and expired sessions are swept on
every start), 3 hints and 2 examples per question, 2 bare answer checks and 4 distinct final values
per answer.

### Local vision provider (free, Ollama / MLX-VLM)

To enable handwriting recognition at \$0 using a local open-weights VLM (e.g. `qwen2.5vl:7b` via Ollama or MLX-VLM):

```
brew install ollama
ollama pull qwen2.5vl:7b
export TUTOR_VISION_URL=http://127.0.0.1:11434/v1
export TUTOR_VISION_MODEL=qwen2.5vl:7b
export TUTOR_PROVIDER_TIMEOUT_S=20
```

Optional environment variables: `TUTOR_VISION_MODEL_B` (distinct second model for `variant=1`), `TUTOR_VISION_API_KEY`, `TUTOR_VISION_COST_CENTS` (default `0`). Benchmark a local VLM on labelled crop PNGs with `python3 -I backend/tools/bench_vision.py --manifest <cases.json>`.

## Connect the iPad app

The app talks to the tutor only when it is set up for it; otherwise the notebook works alone and Mark says the
tutor is offline.

1. Make a signing key once and sign the pack (the key never goes in the repo):
   `python3 -I tools/build_pack.py --new-key ~/.keys/pack_signing.pem` prints the public key;
   `python3 -I tools/build_pack.py content/packs/algebra-linear-v1 --key ~/.keys/pack_signing.pem` writes `pack.sig`.
2. Copy `pack.json` and `pack.sig` into the app's documents folder as `content/pack.json` and `content/pack.sig`
   (Finder file sharing, or the simulator's data folder).
3. Run the app with the server, an invite code and the public key:
   `flutter run --dart-define=TUTOR_URL=http://<mac>:8080/ --dart-define=TUTOR_INVITE=<code> --dart-define=PACK_PUBLIC_KEY=<base64>`

The device redeems the invite once and keeps its token in `tutor/token` in the documents folder (alpha only; the
Keychain before any real student). Code: `apps/learning_app/lib/tutor_session/`.

## Routes

| Route | Does |
| --- | --- |
| `GET /health` | Status and the content pack hash |
| `POST /v1/access/redeem` | Single use invite code to a token bound to a device key ID |
| `POST /v1/sessions` | Starts a session; refuses a client whose pack hash differs |
| `POST /v1/sessions/{id}/turn` | `{"request": <turn request 2.1>, "image_base64": <PNG or JPEG, or null>}` returns `{"envelope", "verdict"?}` (schema `contracts/schemas/turn-response-2.1.schema.json`, checked by the server before it answers) or a typed error |
| `POST /v1/sessions/{id}/cancel` | Raises the cancel epoch and closes the open question |
| `DELETE /v1/sessions/{id}` | Drops the session |

Typed errors: `clarify` (422, with `lines[].candidates`, each a parsed equation, never raw model
text; the list may be empty, which means "please type this line"), `unsupported`, `bad_request`
(422 for a body that is not a JSON object, a schema failure, or object IDs that repeat across crop
labels, the question object and offered regions; 400 for a `content-length` that is not a number),
`idempotency_mismatch` (422: the same idempotency key with a different request), `stale` (409: an
old checkpoint, or a page revision lower than one already answered), `wrong_input` (409: the reply's
`input` is not in the checkpoint's `accepted_inputs`), `busy` (409: another turn on this session is
still running), `epoch` (409), `pack` (409), `quota` (429), `forbidden` (403), `expired` (410),
`offline` and `disabled` (503). No route answers 500 for bad input.

Retries: the same idempotency key and the same request body get the cached answer and are not
counted against the daily quota again; the last 32 keys are kept per session.

WAIT semantics: a WAIT after an ASK accepts `voice` and `text`; a WAIT whose `accepted_inputs` is
only `["ink"]` (return, hint, recheck, refusal outside a question) is resolved by the next `mark`
turn, and a reply to it is `wrong_input`; the transfer item WAIT accepts `ink` (a mark) and `text`.
A mark that passes perception closes any open checkpoint.

## How a turn works

`backend/app/tutor.py` (the turn orchestrator) runs the engines in a fixed order: perception
(`perception.py`), the subject router and the SolutionVault (`router.py`, `vault.py`; only the
vault and `algebra.py` ever solve), the verifier (`algebra.py`), the gate's oracle rule
(`gate.py`), the assessment engine (`assessment.py`), the diagnostic engine (`diagnosis.py`),
the teaching policy (`policy.py`, a pure function `decide` from phase and findings to one act),
the planner (`planner.py`, the only module that names card slots), then the gate and the self
check, and only then the ledger (`ledger.py`) and session commit. The pack is read through
`curriculum.py`. L1 of the crop is always the question line. Two closed reads per line
(`perception.py`, with a provider timeout; a failed call releases its spend reservation and
answers `offline`); disagreement means `clarify`, and the clarify candidates pass the gate
(`gate.filter_clarify`): a candidate holding a protected number the student has not typed or
agreed in this request empties the list. The algebra engine (`algebra.py`) finds the first line
whose solution set changes and names the error; a line with no variable (a substitution check such
as `3(5) + 7 = 22`) is never judged, and a wrong final line with no working before it is a guess
(`final_without_working`, answered with `mark.show_working` and no charge). The gate's oracle rule
counts bare answer checks and distinct final values per answer key, so rewriting the final line or
scaling the question does not reset them (`mark.show_working`, `mark.final_limit`). The policy
picks one action; the gate (`gate.py`) checks slots per purpose and the protected number rule
(including the divide first path of a bracket question); then the envelope is checked again with
`contracts/validate.py` (card params included), exactly as the client will. A blocked or failed
self check becomes `fallback.try_again`, and nothing is charged.

The turn runs in a worker thread with one lock per session. Ledger charges (feedback for a circled
line and probe, hint, recheck, example, transfer issued) are written once, atomically, after the
envelope passed the gate. A verdict is sent for the first judged attempt on a question (correct or
incorrect; independent only when no help came before it) and for every later completion
(assisted).

Assessment items: after a completion with help, an unseen transfer item is offered (at most 2 per
question; a stopped item can be replaced). The student answers it by marking the item in ink (L1
is the item, `question.confirmed_text` set to the rendered item), or by a one line typed reply,
which must use the item's letter. While the item is open, hint and ask play `assess.no_help` and
charge nothing, so the answer stays independent evidence. A mark whose question is a review bank
item of the pack (same equation and letter) gives a `retrieval` verdict (`item_id` `rb-...`),
independent per sitting. Cancel closes an open item.

Diagnosis: one hypothesis per error (labels only, never reply text). A reply naming the same
misconception confirms it and a different one rejects it, then a worked example follows; "slip"
gets a recheck; an unclear reply gets `probe.simpler` once, then the example; asking for the answer
is refused and the probe is asked again.

## What the server keeps

| Data | Where | How long |
| --- | --- | --- |
| Invite and token hashes, device key ID | SQLite | Tokens expire 60 days after redemption (403 after that) or when revoked; expired token rows are deleted 90 days after expiry |
| Turn counts per day, model spend per month | SQLite | Swept: daily counts older than 35 days, monthly spend older than 12 months |
| Disclosure ledger: hint, example and assistance counts by kind, example and transfer item parameters, first attempt and transfer state, keyed by token hash and an HMAC of the question (`q:` rows); bare checks and HMACs of final values judged, keyed by an HMAC of the solution (`a:` rows) | SQLite | Swept: rows not updated for `TUTOR_LEDGER_RETENTION_DAYS` (90) |
| Session state, the question as parsed (the SolutionVault), the student's numbers, the diagnostic hypothesis (labels only), the open assessment item | Memory only | Idle timeout, at most 3 sessions per token, or a restart |
| Images, transcriptions, replies, answers | Nowhere | Used inside one request only |

The sweep (`Store.sweep`) runs at start up and then at most once a day, on a session start.
Revoke a reviewer's access with
`TUTOR_DATA_DIR=./var python3 -I backend/tools/revoke_token.py --token <token>` (or
`--device <device key ID>`); the next request with that token gets 403.

Logs hold route, status and time. Uvicorn's access log also prints the request path, which
contains the session ID; turn that log off in production if session IDs should not be logged.

## Evaluation

`python3 -I backend/eval/run.py` runs 119 synthetic cases (45 line checks, 32 frozen replies for
the baseline reply classifier, 15 dialogues, 27 adversarial) and scans every envelope and every clarify body for protected numbers computed with SymPy, independently of
the engine. The expected labels are Claude's judgement and need an educator's review before
they count as G6 evidence.

## Python references for the client

`tools/reference_ink.py` (operation log, line index independent of the question region, crop
plans) and `tools/reference_retention.py` (review ladder, due queue, postpone, item choice) are
executable specifications for the Dart ports. Their golden fixtures are in
`contracts/fixtures/ops`, `crops` and `retention`; `contracts/fixtures/pack_render` holds the
rendered text of every pack slot for the Dart renderer. Each generator is checked by a test that
fails when the committed fixtures are out of date.
