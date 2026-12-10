# Phase 4 Physical-Device QA Runbook (`Celeste’s iPad`)

Run this checklist on the iPad Air 5 (`00008103-000A50590A6A201E`, bundle `com.siewhean.ainotebook`) after installing the Phase 4 release build.

## Pre-Flight
- [ ] Backend reachable: `curl -s http://192.168.68.55:8080/health` returns `{"ok":true,"tutor_enabled":true,...}`.
- [ ] Token stored in iOS Keychain (`Documents/tutor/token` is absent in `xcrun devicectl device info files --device 00008103-000A50590A6A201E --domain-type appDataContainer --domain-identifier com.siewhean.ainotebook --subdirectory Documents/tutor`).

## 1. Ink Canvas & Persistence (`N01`, `N02`)
- [ ] Write 5+ equations with Apple Pencil: smoothed 240 Hz ink, pen color/size picker, partial eraser, lasso move/resize, undo/redo all respond without dropped strokes or palm marks.
- [ ] Force-quit the app and reopen it: all prior ink strokes, question region, and page numbers (`p1.jsonl`, `p2.jsonl`) restore intact.

## 2. AI Writing, Balance Diagram & Lesson Player (`N04`, `N05`, `N06`, `I02`, `V01`)
- [ ] Tap **Mark** on a multi-line solution with an error (e.g. `3x + 7 = 22` / `3x = 22 + 7`): AI pen cursor draws the `balance_scale` diagram legibly, `AVSpeechSynthesizer` reads the prompt, and `TutorCaption` stays in sync.
- [ ] Reply in the dialogue so the example steps through subtraction and division: verify the `balance_scale` diagram updates visually across steps rather than repeating the same question.
- [ ] Tap **Stop** mid-speech/mid-drawing: voice and AI pen halt immediately and half-written AI cards are discarded.
- [ ] Test **Hide Tutor Ink** and **More → Mute Tutor Voice**.

## 3. Accessibility & Dynamic Type (`Q02`)
- [ ] iPadOS Settings → Accessibility → Display & Text Size → Larger Text (maximum size): check portrait and landscape `NotebookScreen` toolbar, `TutorCaption`, `ClarifySheet`, and `Review` screens for zero clipping or overlapping text.
- [ ] Enable **VoiceOver** briefly and swipe across toolbar (`Notebooks`, `Pen`, `Eraser`, `Lasso`, `Undo`, `Redo`, `Hint`, `Ask`, `Mark`, `More`) and `AI tutor` caption live region.
- [ ] Enable **Reduce Motion** and trigger a tutor turn: AI cards appear immediately without animated pen playback.

## 4. Phase B → C Live OCR Sample Collection (`A02`)
- [ ] Open **More → Record OCR Samples** (toggle on) and work through 10–20 linear equations (include intentional corrections via `ClarifySheet` / `That's Not What I Wrote`).
- [ ] Pull and benchmark on Mac:
  ```bash
  .venv/bin/python -I backend/tools/pull_and_bench_ocr.py --pull --emit-manifest var/ocr_dataset/manifest.json
  ```
- [ ] Confirm `wrong_agreed == 0` (or inspect top confusions) before Phase 6 CoreML training.

## 5. Educator Content & Eval Sign-Off (`C01`, `Q01`)
- [ ] Review [educator-review-packet.md](file:///Users/Siew%20Hean/Documents/GitHub/AI-Tutoring/docs/educator-review-packet.md) (36 card slots, 12 review bank items, 119 frozen eval cases).
- [ ] Once approved, update `review_status` in `content/packs/algebra-linear-v1/source.json` and re-sign with `tools/build_pack.py`.
