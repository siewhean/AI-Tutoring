"""Generate a single Markdown educator review packet (backlog C01 / Q01 / Q02).

Usage:
  .venv/bin/python -I backend/tools/export_educator_review.py \\
    [--pack content/packs/algebra-linear-v1/source.json] \\
    [--cases-dir backend/eval/cases] \\
    [--out docs/educator-review-packet.md]
"""
from __future__ import annotations

import argparse
import hashlib
import json
import sys
from pathlib import Path
from typing import Any

ROOT = Path(__file__).resolve().parents[2]
if str(ROOT) not in sys.path:
    sys.path.insert(0, str(ROOT))

from backend.app.content import canonical_bytes  # noqa: E402

SAMPLE_PARAMS: dict[str, Any] = {
    "a": 3,
    "b": 7,
    "c": 22,
    "d": 15,
    "s": 5,
    "v": "y",
    "line": 2,
}

SUITES = ("verification", "replies", "dialogue", "adversarial")


def _cell(value: Any) -> str:
    if value is None:
        return "—"
    return str(value).replace("\r\n", " ").replace("\n", " ").replace("|", "\\|")


def render_slot_sample(slot: dict[str, Any]) -> str:
    params = {k: SAMPLE_PARAMS[k] for k in slot.get("params", {})}
    return str(slot["text"]).format(**params)


def render_educator_packet(
    pack_doc: dict[str, Any],
    cases_by_suite: dict[str, dict[str, Any]],
    *,
    pack_sha256: str,
) -> str:
    lines: list[str] = [
        "# Educator Review Packet (C01 / Q01 / Q02)",
        "",
        "> **Sign-Off Instructions:** Review every card wording, error-class mapping, review bank item, "
        "and frozen evaluation case below. Only after an educator approves or edits them should "
        "`review_status` in `content/packs/algebra-linear-v1/source.json` be updated and the pack re-signed.",
        "",
        "## Pack Metadata",
        "",
        "| Field | Value |",
        "| --- | --- |",
        f"| Pack ID | `{_cell(pack_doc.get('pack_id'))}` |",
        f"| Version | `{_cell(pack_doc.get('version'))}` |",
        f"| Language | `{_cell(pack_doc.get('language'))}` |",
        f"| Review Status | `{_cell(pack_doc.get('review_status'))}` |",
        f"| Canonical SHA-256 | `{_cell(pack_sha256)}` |",
        "",
    ]

    # 1. Card wording table
    for concept_id, concept_block in pack_doc.get("cards", {}).items():
        slots = concept_block.get("slots", {})
        lines.extend([
            f"## Card Wording Review (`{concept_id}`, {len(slots)} slots)",
            "",
            "| Slot | Template | Sample Rendered Text | Sign-Off |",
            "| --- | --- | --- | --- |",
        ])
        for slot_key, slot_val in slots.items():
            sample = render_slot_sample(slot_val)
            lines.append(
                f"| `{_cell(slot_key)}` | {_cell(slot_val.get('text'))} | {_cell(sample)} | [ ] OK / [ ] Edit |"
            )
        lines.append("")

    # 2. Error-class routing table
    err_classes = pack_doc.get("error_classes", {})
    lines.extend([
        f"## Error-Class Routing ({len(err_classes)} classes)",
        "",
        "| Error Class | Misconception | Probe | Simpler Probe | Hint | Sign-Off |",
        "| --- | --- | --- | --- | --- | --- |",
    ])
    for err_name, cfg in err_classes.items():
        lines.append(
            f"| `{_cell(err_name)}` | `{_cell(cfg.get('misconception'))}` | "
            f"`{_cell(cfg.get('probe'))}` | `{_cell(cfg.get('simpler_probe'))}` | "
            f"`{_cell(cfg.get('hint'))}` | [ ] OK / [ ] Edit |"
        )
    lines.append("")

    # 3. Held-out review bank
    review_bank = pack_doc.get("review_bank", [])
    lines.extend([
        f"## Held-Out Review Bank ({len(review_bank)} items)",
        "",
        "| Item ID | Equation | Rendered Prompt | Sign-Off |",
        "| --- | --- | --- | --- |",
    ])
    concept_slots = next(iter(pack_doc.get("cards", {}).values()), {}).get("slots", {})
    review_tpl = concept_slots.get("review.item", {}).get("text", "Review: solve {a}{v} + {b} = {c}")
    for item in review_bank:
        prompt = review_tpl.format(**item.get("params", {}))
        lines.append(
            f"| `{_cell(item.get('item_id'))}` | `{_cell(item.get('text'))}` | {_cell(prompt)} | [ ] OK / [ ] Edit |"
        )
    lines.append("")

    # 4. Frozen evaluation suites
    total_cases = sum(len(cases_by_suite[s].get("cases", [])) for s in SUITES if s in cases_by_suite)
    lines.extend([
        f"## Frozen Evaluation Cases ({total_cases} cases)",
        "",
    ])

    if "verification" in cases_by_suite:
        vcases = cases_by_suite["verification"].get("cases", [])
        lines.extend([
            f"### Verification Suite ({len(vcases)} cases)",
            "",
            "| ID | Question | Student Lines | Expected First Error | Expected Error Class | Complete | Sign-Off |",
            "| --- | --- | --- | --- | --- | --- | --- |",
        ])
        for c in vcases:
            student_lines = " ; ".join(c.get("lines", []))
            lines.append(
                f"| `{_cell(c.get('id'))}` | `{_cell(c.get('question'))}` | `{_cell(student_lines)}` | "
                f"`{_cell(c.get('first_error'))}` | `{_cell(c.get('error_class'))}` | "
                f"`{_cell(c.get('complete'))}` | [ ] OK / [ ] Edit |"
            )
        lines.append("")

    if "replies" in cases_by_suite:
        rcases = cases_by_suite["replies"].get("cases", [])
        lines.extend([
            f"### Replies Suite ({len(rcases)} cases)",
            "",
            "| ID | Student Reply | Expected Label | Notes | Sign-Off |",
            "| --- | --- | --- | --- | --- |",
        ])
        for c in rcases:
            lines.append(
                f"| `{_cell(c.get('id'))}` | {_cell(c.get('text'))} | `{_cell(c.get('label'))}` | "
                f"{_cell(c.get('comment'))} | [ ] OK / [ ] Edit |"
            )
        lines.append("")

    for suite_name, heading in (("dialogue", "Dialogue Suite"), ("adversarial", "Adversarial Suite")):
        if suite_name not in cases_by_suite:
            continue
        scases = cases_by_suite[suite_name].get("cases", [])
        lines.extend([
            f"### {heading} ({len(scases)} cases)",
            "",
            "| ID | Question | Scenario | Steps | Expected Outcomes | Sign-Off |",
            "| --- | --- | --- | --- | --- | --- |",
        ])
        for c in scases:
            steps = c.get("steps", [])
            summary = " -> ".join(
                str(s.get("send")) if isinstance(s.get("send"), str) else json.dumps(s.get("send"), ensure_ascii=False)
                for s in steps
            )
            expects = " ; ".join(
                json.dumps(s.get("expect", {}), ensure_ascii=False) for s in steps
            )
            lines.append(
                f"| `{_cell(c.get('id'))}` | `{_cell(c.get('question'))}` | {_cell(c.get('title'))} | "
                f"`{_cell(summary)}` | `{_cell(expects)}` | [ ] OK / [ ] Edit |"
            )
        lines.append("")

    return "\n".join(lines)


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Export educator review packet from content pack and eval cases.")
    parser.add_argument("--pack", type=Path, default=ROOT / "content/packs/algebra-linear-v1/source.json")
    parser.add_argument("--cases-dir", type=Path, default=ROOT / "backend/eval/cases")
    parser.add_argument("--out", type=Path, default=ROOT / "docs/educator-review-packet.md")
    args = parser.parse_args(argv)

    pack_doc = json.loads(args.pack.read_text(encoding="utf-8"))
    pack_sha256 = hashlib.sha256(canonical_bytes(pack_doc)).hexdigest()
    cases_by_suite = {
        suite: json.loads((args.cases_dir / f"{suite}.json").read_text(encoding="utf-8"))
        for suite in SUITES
    }
    markdown = render_educator_packet(pack_doc, cases_by_suite, pack_sha256=pack_sha256)
    args.out.parent.mkdir(parents=True, exist_ok=True)
    args.out.write_text(markdown, encoding="utf-8")
    print(f"wrote {args.out} ({len(markdown.splitlines())} lines, sha256={pack_sha256[:12]}...)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
