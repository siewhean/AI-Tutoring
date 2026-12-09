# Adult Alpha Readiness Checklist (S01 / S02)

| Control | Implementation | Status |
| --- | --- | --- |
| Token storage on iOS | `KeychainPlugin.swift` + `KeychainTokenStore` (`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`) with automatic one-time migration from legacy `documents/tutor/token` | Done |
| Invite & token lifecycle | Single-use/bounded invites (`backend/tools/issue_invites.py`), in-app reviewer invite prompt (`More -> Enter Invite Code`), 60-day expiry, instant revocation (`backend/tools/revoke_token.py`), monthly spend & daily turn caps | Done |
| Kill switch | `TUTOR_ENABLED=0` or `TUTOR_KILL_SWITCH=1` disables `/turn` and `/sessions` immediately while keeping local notebook functional | Done |
| Signed pack delivery | Signed `pack.json` + `pack.sig` bundled in `apps/learning_app/assets/content/` (and verified against `PACK_PUBLIC_KEY` with local `Documents/content/` override support) | Done |
| Closed output & answer gate | `contracts/validate.py` + `backend/app/gate.py` + `backend/eval/run.py` (`119/119`, `0` protected-number leaks) | Done |
| Zero-content server logging | Server logs route, status, timing, and sweep counts only; no student ink, crops, or reply text written to logs | Done |
| Retention sweeps | `backend/app/store.py` sweeps expired tokens, old usage counters, and closed ledger rows on startup | Done |
| On-device OCR privacy | Apple Vision (`VisionOcrPlugin.swift`) + optional CoreML stroke model (`CoreMLMathOcr.swift`) run on-device; Phase B dataset recording is opt-in and off by default | Done |
| On-device speech (`V01`) | `SpeechPlugin.swift` (`AVSpeechSynthesizer`) speaks pack captions locally; halts on `Stop` or student edit; mutable in `More` | Done |
| PDF threat controls (`S01` / `N03`) | Local-only `PdfImportPlugin.swift` + `pdf_safety.dart` (20 MB / 50 pages / 1536 px caps, `%PDF-` header, active-content token blocklist, encryption block, flat PNG rasterization, temp cleanup) | Done |
