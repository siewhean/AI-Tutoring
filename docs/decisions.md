# Decisions log

| Date | Decision | Why | Revisit when |
| --- | --- | --- | --- |
| 2026-12-07 | Closed output alpha: the model only reads lines and picks labels; students see only content pack text | Removes most of the leakage surface; see the architecture audit | After the 60 case evaluation exists |
| 2026-12-07 | Protocol 2.1: actions carry card references, never free text; the client writes captions and accessibility text from the pack | Fixes the audit probes where free text passed the schema | Any new action type |
| 2026-12-07 | Page revision is the operation log sequence and only rises; undo and redo are operations | Stale event checks stay sound | Never, without a protocol version change |
| 2026-12-07 | Week one store is one JSON line per operation with a flush per append, not SQLite | No plugin, easy to inspect, already the sync outbox | If replay of a full page is slow on the iPad (measure in G1) |
| 2026-12-07 | Line grouping: tallest strokes first, centre inside the band widened by half the median height | A first version split lines with flat minus signs; this one passes 1,000 strokes on 20 lines | If real handwriting from reviewers splits or merges lines |
| 2026-12-07 | Question and example regions are client objects with IDs `qr-<page>-<n>` and `ex-<page>-<n>` from a per page counter in `<page>.regions.jsonl`; choosing a region is not an operation and raises the cancel epoch instead. A stored op that breaks a rule moves it and the rest of the log to `<page>.quarantine.jsonl` | D10 and D21 (C01): lines never depend on the region, IDs never repeat after a restart, one bad op no longer locks a page | If regions need to sync between devices (then make them operations under a new protocol version) |
| 2026-12-08 | Lesson player: an edit stops a group that is playing or a turn in flight, but leaves an open WAIT open; a question region change or Stop ends it. The player uses the tutor client's cancel epoch, so the device has one epoch | Writing is how the student answers an ink only WAIT, and a cancel would close the server's checkpoint and make a typed reply stale (C04) | After the first reviewer sessions, if students expect an edit to dismiss a question |
| pending | G0: Flutter capture or native PencilKit capture | Fill in from docs/g0-bakeoff.md | |
