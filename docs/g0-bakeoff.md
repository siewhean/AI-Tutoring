# G0 ink bake off: protocol and record sheet

Goal: decide, on the real iPad Air 5, whether Flutter's own pointer capture is good enough for
student ink, or whether capture should move to a native PencilKit view with Flutter overlays.
Gate G0 passes when the numbers below are recorded and the decision is written in
`docs/decisions.md`. The thresholds are the report's provisional targets, not promises.

## Setup (same for both renderers)

| Item | Value |
| --- | --- |
| Device | iPad Air 5 (iPad13,16), iPadOS 27.2.1 |
| Pencil | Apple Pencil (2nd generation) |
| Mac, Xcode, Flutter versions | macOS 27.3, Xcode 27.0, Flutter 3.50.1 |
| Build | release (`flutter run --release`), Low Power Mode off, battery above 50 percent. Built with `G0_PROBE` and free personal team signing |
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
| Median and P95 frame time | G0 probe JSON (`total`) | Blocks 1 to 4: median 3.7 ms, P95 6.3 ms. After block 5: median 5.8 ms, P95 7.7 ms | not built | P95 near 16.7 ms |
| Slow frames over 16.7 ms | G0 probe JSON | Blocks 1 to 4: 6 of 3,622. After block 5: 8 of 15,793 | not built | as few as possible, report the count |
| Move event interval, median | G0 probe JSON (`strokes`) | 16 to 17 ms per stroke (about 60 events per second); median P95 17 ms, worst stroke P95 30 ms | n/a | compare with PencilKit feel |
| Pressure and tilt reported | G0 probe JSON | Yes, on 1,009 of 1,009 Pencil strokes | not built | yes |
| Pen down to visible ink, median and P95 | film at 240 fps, count frames | Not measured (no 240 fps video) | not built | P95 at most 50 ms (provisional) |
| Lost strokes in block 1 to 4 | count | 0 | not built | 0 |
| Palm marks in block 4 | count | 0 | not built | 0 |
| Overlay drift after rotate | draw a tutor box, rotate twice, measure | None visible (checked with line labels; no tutor box in this build yet) | not built | none visible |
| Coalesced and predicted touches | does ink lead or lag the nib on fast loops? | No visible lag compared with Apple Notes | Apple Notes used as the feel reference | no visible lag |
| Your preference | one line | "Good enough" | | |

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

## Results, 2026-12-09

Tester: sh. Device: iPad Air 5 (iPad13,16), iPadOS 27.2.1, Apple Pencil 2nd generation. Mac:
macOS 27.3, Xcode 27.0, Flutter 3.50.1. Release build with `G0_PROBE`, free personal team
signing. Only the Flutter side was run. There is no PencilKit build, so Apple Notes (which uses
PencilKit) was the feel reference instead of an instrumented PencilKit spike.

Probe files, both in `docs/g0/`:

- `g0_flutter_2026-12-09T04-38-09.664151Z.json`: after blocks 1 to 4, 24 strokes.
- `g0_flutter_2026-12-09T04-41-40.408468Z.json`: after block 5, about 1,000 strokes. This file is
  cumulative, so it includes blocks 1 to 4.

### Frame time

Frame total is the build plus raster span.

| Point | Frames | Median | P95 | Over 16.7 ms |
| --- | --- | --- | --- | --- |
| After blocks 1 to 4 | 3,622 | 3.7 ms | 6.3 ms | 6 |
| After block 5 (cumulative) | 15,793 | 5.8 ms | 7.7 ms | 8 |

After block 5, build P95 was 5.1 ms and raster P95 was 2.7 ms. P95 stays well under the
16.7 ms budget even with about 1,000 strokes on the page.

### Pencil input

- Move event interval: median 16 to 17 ms per stroke, median P95 17 ms, worst stroke P95 30 ms.
  That is about 60 events per second, which matches the iPad Air 5's 60 Hz display. Flutter
  delivers one Pencil sample per frame, not the Pencil's coalesced 240 Hz samples.
- Pressure and tilt were reported on every Pencil stroke (1,009 of 1,009).
- One stroke in the log has kind `touch` (a finger). The tester reported 0 palm marks, so this is
  treated as an incidental finger touch while toggling settings, not a palm mark.

### Tester observations

| Check | Result |
| --- | --- |
| Lost strokes, blocks 1 to 4 | 0 |
| Palm marks, block 4 | 0 |
| Lag behind the tip on fast loops, compared with Apple Notes | None |
| Slowdown on the crowded page (about 1,000 strokes) | No |
| Line labels drift after rotating twice | No |
| Preference | "Good enough" |

### Not measured

- Pen down to visible ink in ms. No 240 fps video was filmed.
- PencilKit frame times and slow frame counts. There is no PencilKit build.
- Overlay drift was checked with line labels because there is no tutor box in this build yet.

### Decision

Keep Flutter capture. Every measured target was met and there is no visible gap to Apple Notes.
The decision is recorded in `docs/decisions.md`.

### Caveats

- Input is sampled at 60 Hz, so fast strokes carry fewer points than PencilKit would (60 versus
  240 per second). Revisit if handwriting recognition or stroke smoothing needs denser samples.
  Reading iOS coalesced touches would need a native plugin.
- Latency in ms is still unmeasured. Film at 240 fps if a reviewer reports lag.
