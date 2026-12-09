# Internal TestFlight & Regression Soak Runbook (`R02` / `R03`)

## 1. Pre-Flight Gates
- Hosted backend deployed and `/health` returning `{"ok":true,"tutor_enabled":true,"pack_sha256":"..."}` over HTTPS ([deploy-backend.md](file:///Users/Siew%20Hean/Documents/GitHub/AI-Tutoring/docs/deploy-backend.md)).
- All 6 verification suites + eval pass (`pytest`, `backend/eval/run.py` with 0 leaks, `universal_ink`, `education_protocol`, `handwriting_renderer`, `learning_app`).
- Adult QA & educator review sign-off recorded in [phase4-device-qa.md](file:///Users/Siew%20Hean/Documents/GitHub/AI-Tutoring/docs/phase4-device-qa.md) and [educator-review-packet.md](file:///Users/Siew%20Hean/Documents/GitHub/AI-Tutoring/docs/educator-review-packet.md).

## 2. Build & Upload (`R02`)
Do **not** bake `TUTOR_INVITE` into TestFlight builds—each reviewer receives their own single-use code and enters it via **More → Enter Invite Code** (or on first **Mark** / **Hint** / **Ask**).

```bash
export TUTOR_URL="https://<your-hosted-backend>"
export PACK_PUBLIC_KEY="L/wCSLKYpKMd9rKpT+IyY0lrV3hoZBhXLCDcTKSu55o="
./tools/build_testflight.sh
```

Upload `apps/learning_app/build/ipa/*.ipa` via Apple Transporter or `xcrun altool --upload-app`. App Store Connect will not prompt for export compliance because `ITSAppUsesNonExemptEncryption` is set to `false` in [Info.plist](file:///Users/Siew%20Hean/Documents/GitHub/AI-Tutoring/apps/learning_app/ios/Runner/Info.plist).

## 3. Issue Reviewer Invites
On the hosted backend (`TUTOR_DATA_DIR=/data`):
```bash
python3 -I backend/tools/issue_invites.py 5
```
Send one code per internal TestFlight reviewer along with [release-notes-alpha.md](file:///Users/Siew%20Hean/Documents/GitHub/AI-Tutoring/docs/release-notes-alpha.md).

## 4. Regression-Only Soak (`R03`)
- Only bugfixes and regressions reported by reviewers ship during soak; defer new features or curriculum packs to Phase 7.
- If a pack wording fix is made, re-sign `content/packs/algebra-linear-v1/`, copy the updated `pack.json` + `pack.sig` into `apps/learning_app/assets/content/`, and cut a new build number.
