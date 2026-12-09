from __future__ import annotations

import hashlib
import json
import re
from pathlib import Path

from backend.app.content import canonical_bytes
from backend.tools.export_educator_review import SUITES, main, render_educator_packet, render_slot_sample

ROOT = Path(__file__).resolve().parents[2]


def test_educator_packet_contains_all_slots_bank_and_eval_cases(tmp_path: Path) -> None:
    pack_path = ROOT / "content/packs/algebra-linear-v1/source.json"
    cases_dir = ROOT / "backend/eval/cases"

    pack_doc = json.loads(pack_path.read_text(encoding="utf-8"))
    pack_sha = hashlib.sha256(canonical_bytes(pack_doc)).hexdigest()
    cases_by_suite = {s: json.loads((cases_dir / f"{s}.json").read_text(encoding="utf-8")) for s in SUITES}

    md_a = render_educator_packet(pack_doc, cases_by_suite, pack_sha256=pack_sha)
    md_b = render_educator_packet(pack_doc, cases_by_suite, pack_sha256=pack_sha)
    assert md_a == md_b

    # Preserves draft review status faithfully (never fabricates educator sign-off).
    assert "draft, not yet reviewed by an educator" in md_a
    assert pack_sha in md_a

    # Every card slot renders cleanly with zero unresolved {placeholders}.
    slots = pack_doc["cards"]["math.algebra.linear.inverse_ops"]["slots"]
    assert len(slots) == 36
    for slot_key, slot_val in slots.items():
        assert f"`{slot_key}`" in md_a
        rendered = render_slot_sample(slot_val)
        assert not re.search(r"\{[a-z_]+\}", rendered), f"Unresolved placeholder in {slot_key}: {rendered}"
        assert rendered in md_a

    # All 12 review bank items are present.
    assert len(pack_doc["review_bank"]) == 12
    for item in pack_doc["review_bank"]:
        assert f"`{item['item_id']}`" in md_a

    # All 119 eval case IDs across all 4 suites are present.
    total = 0
    for suite in SUITES:
        for case in cases_by_suite[suite]["cases"]:
            total += 1
            assert f"`{case['id']}`" in md_a
    assert total == 119

    # CLI writes output file cleanly.
    out = tmp_path / "packet.md"
    assert main(["--out", str(out)]) == 0
    assert out.read_text(encoding="utf-8") == md_a
