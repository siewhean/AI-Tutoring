# Tutor server

A single FastAPI process (backlog A01 to A05, C01, L01, Q01). Pure Python; no model is wired in
yet because the provider and its data terms are still an open decision. Without a provider the
server still marks lines the student has typed or confirmed, and answers `offline` for crops.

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
S$90 model budget), `TUTOR_SESSION_IDLE_SECONDS` (2700).

## Routes

| Route | Does |
| --- | --- |
| `GET /health` | Status and the content pack hash |
| `POST /v1/access/redeem` | Single use invite code to a token bound to a device key ID |
| `POST /v1/sessions` | Starts a session; refuses a client whose pack hash differs |
| `POST /v1/sessions/{id}/turn` | `{"request": <turn request 2.1>, "image_base64": <PNG or JPEG, or null>}` returns `{"envelope", "verdict"?}` or a typed error |
| `POST /v1/sessions/{id}/cancel` | Raises the cancel epoch and closes the open question |
| `DELETE /v1/sessions/{id}` | Drops the session |

Typed errors: `clarify` (422, with `lines[].candidates`, each a parsed equation, never raw model
text), `unsupported`, `bad_request`, `stale` and `epoch` (409), `pack` (409), `quota` (429),
`forbidden` (403), `expired` (410), `offline` and `disabled` (503).

## How a turn works

`backend/app/policy.py`. L1 of the crop is always the question line. Two closed reads per line
(`perception.py`); disagreement means `clarify`. The algebra engine (`algebra.py`) finds the first
line whose solution set changes and names the error. The policy picks one action; the gate
(`gate.py`) checks slots per purpose and the protected number rule; then the envelope is checked
again with `contracts/validate.py`, exactly as the client will.

## What the server keeps

| Data | Where | How long |
| --- | --- | --- |
| Invite and token hashes, device key ID | SQLite | Until revoked |
| Turn counts per day, model spend per month | SQLite | Not purged yet: add a job before any real use |
| Disclosure ledger: hint and example counts, example parameters, keyed by token hash and an HMAC fingerprint of the question | SQLite | `Store.delete_ledger_older_than` exists; schedule it |
| Session state, the question as parsed, the student's numbers | Memory only | Idle timeout, or a restart |
| Images, transcriptions, replies, answers | Nowhere | Used inside one request only |

Logs hold route, status and time. Uvicorn's access log also prints the request path, which
contains the session ID; turn that log off in production if session IDs should not be logged.

## Evaluation

`python3 -I backend/eval/run.py` runs 60 synthetic cases (32 line checks, 10 dialogues, 18
adversarial) and scans every envelope for protected numbers computed with SymPy, independently of
the engine. The expected labels are Claude's judgement and need an educator's review before
they count as G6 evidence.
