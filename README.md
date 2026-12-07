# AI-Tutoring: AI Learning Notebook

A tablet tutor that teaches inside the notebook: the student writes with Apple Pencil, the AI
tutor marks a line, asks one question, shows a different example and hands the pen back. It never
reveals the original answer. See the architecture audit for the reasoning behind this layout.

## Layout

| Folder | What it holds | Checked by |
| --- | --- | --- |
| `contracts/schemas/` | Protocol 2.1 JSON schemas: lesson event, turn request, stroke, notebook operation, semantic object, learning evidence | `tests/contracts` |
| `contracts/validate.py` | Runtime rules that schemas cannot express (revision, epoch, live objects, purpose, WAIT) | `tests/contracts` |
| `contracts/fixtures/` | Shared fixtures; Python and Dart must give the same answers | both suites |
| `tools/reference_ink.py` | Executable specification of the operation log, revisions and line grouping | `tests/ink` |
| `packages/universal_ink/` | Dart notebook core: strokes, operation log, line objects, durable store | `dart test` |
| `apps/learning_app/` | Flutter iPad app: notebook screen, ink capture, G0 probe | `flutter test` |
| `backend/` | Tutor server: algebra engine, policy, gate, ledger, API, evaluation | `tests/backend`, `backend/eval/run.py` |
| `content/packs/` | Content packs: every word the student sees | `tools/build_pack.py`, tests |
| `docs/` | Design plan, G0 protocol, backlog | |

## First run on your Mac

1. `pip install -r requirements-dev.txt && python3 -m pytest -q tests && python3 -I backend/eval/run.py`
   (server instructions: `docs/backend.md`)
2. `cd packages/universal_ink && dart pub get && dart test`
3. `cd apps/learning_app && flutter create --platforms=ios,android --org com.example.notebook .`
   (creates the platform folders; it does not overwrite `lib/`), then `flutter pub get && flutter test`.
4. Plug in the iPad and run `flutter run --release --dart-define=G0_PROBE=true`, then follow
   `docs/g0-bakeoff.md`.

When you change a fixture, edit `tools/make_contract_fixtures.py` or `tools/make_ops_fixtures.py`
and rerun it; a test fails if the committed fixtures drift from the generators.
