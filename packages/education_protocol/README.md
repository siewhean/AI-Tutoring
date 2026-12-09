# education_protocol

Client half of protocol 2.1 (task C02 in `docs/engines/IMPLEMENTATION_PLAN.md`).

* `validateEnvelope`, `validateTurnResponse`, `validateStroke`, `validateEvidence`, `validateTurnRequest`:
  the rules of `contracts/validate.py`, with the same `ContractError` codes, including `card_params`.
* `JsonSchema`: a checker for the draft 2020-12 keywords `contracts/schemas` uses. An unknown keyword
  throws, so a schema change that needs one fails the tests instead of being ignored.
* `ContentPack.load`: checks the Ed25519 signature (`pack.sig`) with the app's public key, the SHA-256,
  that the bytes are canonical, and the pack lint. There is no unsigned load.
* `ContentPack.render`: card reference to text. The reference must name a known card, version and slot,
  with exactly the declared params of the declared types; nothing is ever shown as a raw placeholder.

The schemas are embedded in `lib/src/schemas.g.dart`, written by `python3 -I tools/make_dart_schemas.py`.
Edit the schemas, then rerun the generator; a Python test fails if it is out of date.

Tests run the shared fixtures in `contracts/fixtures` (`envelope`, `stroke`, `evidence`, `verdict`,
`pack_render`), so Python and Dart give the same result for each.

Python (`contracts/validate.py`) applies the same string rules as Dart: `format: date-time` is checked
with the same RFC 3339 rule, and a `pattern`'s `$` matches only at the true end of the string, so
`"y\n"` and `"abc\n"` are rejected on both sides. Fixtures named `*_trailing_newline` and
`observed_at_*` cover this.
