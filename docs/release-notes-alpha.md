# Internal Alpha / TestFlight Release Notes (R01)

## What's Included
1. **Notability-class Ink Canvas:** 240 Hz Apple Pencil coalesced + predicted ink, smoothed variable-width outlines, pen colours and sizes, partial eraser, lasso move/resize, zoom/pan, and multi-page navigation.
2. **Deterministic Linear-Algebra Tutor:** Line-by-line checking, misread clarification (`ClarifySheet`), diagnostic probing, in-place visual `balance_scale` worked examples, 3-rung hint ladder, transfer items, and daily spaced-repetition review (`08:00` local day).
3. **On-Device Math OCR & Data Flywheel:** Apple Vision two-pass recognition (plus CoreML online-stroke pass 0 when `MathLineOCR.mlmodelc` is deployed) with opt-in **Record OCR Samples** in `More` for Phase C model training.
4. **Alpha Hardening & Voice (`S02` / `V01`):** iOS Keychain token storage and on-device `AVSpeechSynthesizer` tutor voice with mute toggle.

## Educator Review Scope (`Q02`)
- Review wording and pedagogical tone of all cards in `content/packs/algebra-linear-v1/source.json`.
- Review the 119 synthetic eval cases (`backend/eval/cases/*.json`) before treating them as release sign-off evidence.
- Verify VoiceOver, Dynamic Type, and Reduce Motion (`MediaQuery.disableAnimationsOf`) on iPad Air 5.
