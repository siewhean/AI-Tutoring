# Decisions log

| Date | Decision | Why | Revisit when |
| --- | --- | --- | --- |
| 2026-12-07 | Closed output alpha: the model only reads lines and picks labels; students see only content pack text | Removes most of the leakage surface; see the architecture audit | After the 60 case evaluation exists |
| 2026-12-07 | Protocol 2.1: actions carry card references, never free text; the client writes captions and accessibility text from the pack | Fixes the audit probes where free text passed the schema | Any new action type |
| 2026-12-07 | Page revision is the operation log sequence and only rises; undo and redo are operations | Stale event checks stay sound | Never, without a protocol version change |
| 2026-12-07 | Week one store is one JSON line per operation with a flush per append, not SQLite | No plugin, easy to inspect, already the sync outbox | If replay of a full page is slow on the iPad (measure in G1) |
| 2026-12-07 | Line grouping: tallest strokes first, centre inside the band widened by half the median height | A first version split lines with flat minus signs; this one passes 1,000 strokes on 20 lines | If real handwriting from reviewers splits or merges lines |
| 2026-12-07 | Question and example regions are client objects with IDs `qr-<page>-<n>` and `ex-<page>-<n>` from a per page counter in `<page>.regions.jsonl`; choosing a region is not an operation and raises the cancel epoch instead. A stored op that breaks a rule moves it and the rest of the log to `<page>.quarantine.jsonl` | D10 and D21 (C01): lines never depend on the region, IDs never repeat after a restart, one bad op no longer locks a page | If regions need to sync between devices (then make them operations under a new protocol version) |
| 2026-12-09 | Review days start at 08:00 device local time | The owner's choice: early morning practice counts with the previous evening, so a student who works late and revises at 07:30 stays on the same review day. One function turns any time into a review day; `Rules.dayStartHour` holds the hour | If students are spread across time zones or a school wants another hour |
| pending | G0: Flutter capture or native PencilKit capture | Fill in from docs/g0-bakeoff.md | |
