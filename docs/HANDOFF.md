# AI-Tutoring: handoff to Claude Code

Written 7 December 2026 at the end of a long Claude chat. Give this file to Claude Code at the start of
the session (or save it in the repo as `docs/HANDOFF.md`) so it knows where the project stands.

## The project

AI Learning Notebook: an iPad tutor for learners aged 11 to 15. The student writes with Apple Pencil.
An AI pen circles the wrong line, asks one diagnostic question, waits, shows a different worked example
in a reserved area, then hands the pen back. It must never reveal the original answer. Learning is
measured by unseen independent attempts, which feed spaced review.

Alpha target, 15 January 2027: iPad Air 5, one topic (one variable linear equations with integer
coefficients), adult reviewers, synthetic data only, no child cloud use. Solo founder, budget under S$500.

Source documents (outside the repo): AI_Learning_Notebook_Master_Report_v2.pdf,
AI_Learning_Notebook_Engineering_Pack_v2.zip, Engineering_Backlog_v2.csv.

## Repo and state

- GitHub: https://github.com/siewhean/AI-Tutoring. All work is merged into `main` (PR #1, merge commit `cb146d7`).
- CI (`.github/workflows/ci.yml`) is green on `main`. It runs three jobs: Python tests and the evaluation;
  Dart analyze and test for `packages/universal_ink`; and Flutter analyze and test for `apps/learning_app`.
- The branch `week1-backend` still exists and can be deleted.

Last measured results: 300 Python tests pass. The evaluation (`python3 -I backend/eval/run.py`) passes
119 of 119 synthetic cases, with 0 answer leaks in 130 scanned envelopes. 12 Dart tests and 3 Flutter tests pass.

## Decisions already made (keep these unless the founder changes them)

1. **Closed output alpha.** The model only reads labelled handwriting lines (two independent reads that
   must agree) and classifies student replies into a fixed label list. Every word a student sees or
   hears comes from a signed content pack, referenced by card ID and typed parameters.
2. **Protocol 2.1 contracts** in `contracts/schemas/`. The runtime rules are in `contracts/validate.py`.
   The shared fixtures in `contracts/fixtures/` are produced by the generators in `tools/`. Edit the
   generators, never the fixtures; a test fails if the two drift apart.
3. **The client owns the page.** It creates every stroke ID and line object ID, and IDs are never
   reused. The page revision is the operation log sequence and only ever rises; undo and redo are new
   operations.
4. **Deterministic algebra marking.** The first line whose solution set changes is the error line. The
   answer is recomputed in memory on each request and never stored.
5. **Structural answer gate.** No protected number (the answer, or a value on the solution path) can
   appear in any card parameter or rendered text, unless the student already wrote it.
6. **Disclosure ledger.** Keyed by a token hash and an HMAC fingerprint of the question, so hint limits
   survive new sessions and restated questions.
7. **Week one storage.** One JSON line per operation, flushed after each append, instead of SQLite.
   Recorded in `docs/decisions.md`.
8. **Flutter imports.** The app uses `package:cupertino_ui`, because `flutter/cupertino.dart` is deprecated.

## Where things are

| Path | Contents |
| --- | --- |
| `backend/app/` | Tutor server: algebra, vault, router, perception, diagnosis, planner, policy (a pure `decide` function), tutor (`TurnRunner`), gate, ledger, assessment, curriculum, content, store, FastAPI `api.py` |
| `backend/eval/` | Evaluation runner, cases and report. The leak scan uses SymPy, independently of the engine |
| `content/packs/algebra-linear-v1/` | Content pack: `source.json` is built into `pack.json` with `tools/build_pack.py`. All text is still a draft |
| `packages/universal_ink/` | Dart notebook core: strokes, operation log, line objects, durable store |
| `apps/learning_app/` | Flutter iPad app: notebook screen, ink capture, the G0 probe |
| `tools/` | Python reference implementations and the fixture generators |
| `docs/engines/` | Engine audit (21 defects), architecture, implementation plan |
| `docs/` | `backend.md` (how to run the server), `design/notebook-screen.md` (Apple design plan), `g0-bakeoff.md`, `decisions.md`, `BACKLOG.csv` |

The architecture audit (a separate artifact, not in the repo) proposed the closed output design and the
revised schedule. It is also summarised in `docs/engines/ARCHITECTURE.md`.

## Not done, or not checked

- Nothing has run on an iPad. The G0 ink bake off (Flutter against PencilKit) still needs the device and
  `docs/g0-bakeoff.md`. The native PencilKit spike is not built.
- No model provider is connected. Which provider to use is the founder's decision, and the data terms
  need checking first. `backend/app/perception.py` has the adapter interface, and the tests use scripted fakes.
- Client engines from the "Later" section of `docs/engines/IMPLEMENTATION_PLAN.md` (C01 to C07, about 58
  hours) are not built: semantic notebook updates (the Dart half of defect D10, and D21), the protocol
  validator and pack renderer in Dart, the tutor client, the lesson player, AI writing and layout, and the
  evidence store.
- Partly built: the three step hint ladder (ARCHITECTURE 3.8). Independence for review items is counted
  per sitting.
- All tutor wording, reply labels, the evaluation expectations and the retention rules are Claude's
  drafts and need an educator's review before they count as release evidence.
- Open founder decisions: weekly hours (the alpha needs about 32 hours a week to reach 15 January),
  how many bare answer checks to allow, the session idle timeout, voice in the alpha, and the provider.

## Suggested next steps in Claude Code

1. Clone the repo on the Mac and install Flutter. Run the Python tests, `dart test` in
   `packages/universal_ink`, and `flutter create --platforms=ios,android --org com.example.notebook .`
   followed by `flutter test` in `apps/learning_app`.
2. Run the app on the iPad with `flutter run --release --dart-define=G0_PROBE=true`, fill in
   `docs/g0-bakeoff.md`, and record the decision in `docs/decisions.md`.
3. Work through the client engine tasks (C01 onward) in `docs/engines/IMPLEMENTATION_PLAN.md`.
4. Choose a model provider and implement `VisionProvider` and `ReplyClassifier` in `backend/app/perception.py`.
