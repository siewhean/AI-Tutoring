# G0 ink bake off: protocol and record sheet

Goal: decide, on the real iPad Air 5, whether Flutter's own pointer capture is good enough for
student ink, or whether capture should move to a native PencilKit view with Flutter overlays.
Gate G0 passes when the numbers below are recorded and the decision is written in
`docs/decisions.md`. The thresholds are the report's provisional targets, not promises.

## Setup (same for both renderers)

| Item | Value |
| --- | --- |
| Device | iPad Air 5, iPadOS version: ______ |
| Pencil | Apple Pencil (2nd generation) |
| Mac, Xcode, Flutter versions | ______ |
| Build | release (`flutter run --release`), Low Power Mode off, battery above 50 percent |
| Scene | One page, ruled, no PDF |

## Stroke set

Write each block three times with each renderer, at 100 percent zoom.

1. `3x + 7 = 22` then `3x = 22 + 7` (normal speed)
2. Ten fast loops across the page (stress)
3. `x^2`, a fraction bar and a minus sign (small marks)
4. Rest your palm on the screen, then write line 1 again (palm rejection)
5. Fill the page to about 1,000 strokes with the stress script or by hand, then write line 1 again

## What to record

| Measure | How | Flutter | PencilKit | Target |
| --- | --- | --- | --- | --- |
| Median and P95 frame time | G0 probe JSON (`total`) | | Instruments | P95 near 16.7 ms |
| Slow frames over 16.7 ms | G0 probe JSON | | Instruments | as few as possible, report the count |
| Move event interval, median | G0 probe JSON (`strokes`) | | n/a | compare with PencilKit feel |
| Pressure and tilt reported | G0 probe JSON | | yes | yes |
| Pen down to visible ink, median and P95 | film at 240 fps, count frames | | | P95 at most 50 ms (provisional) |
| Lost strokes in block 1 to 4 | count | | | 0 |
| Palm marks in block 4 | count | | | 0 |
| Overlay drift after rotate | draw a tutor box, rotate twice, measure | | | none visible |
| Coalesced and predicted touches | does ink lead or lag the nib on fast loops? | | | no visible lag |
| Your preference | one line | | | |

## How to run the Flutter side

```
cd apps/learning_app
flutter run --release --dart-define=G0_PROBE=true
```

Write the stroke set. Open More, choose Save G0 Results, and copy the JSON from the app's
Documents folder (Files app, after enabling file sharing in Info.plist with
`UIFileSharingEnabled` and `LSSupportsOpeningDocumentsInPlace`) into `docs/g0/`.

## Decision rule

Keep Flutter capture if every target is met or the gap to PencilKit is not visible in the
filmed latency. Move to native capture if the filmed P95 is clearly worse, strokes are lost,
or palm marks appear, and keep Flutter for overlays and chrome as chapter 22 allows. Either
way, the canonical stroke and operation log in `packages/universal_ink` stay the same.

## Not covered by the probe

Touch to photon latency needs the high frame rate video. Whether iOS predicted touches reach
Flutter cannot be read from Dart; judge it from the fast loops against PencilKit.
