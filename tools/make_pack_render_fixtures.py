"""Write contracts/fixtures/pack_render/*.json: the rendered text of every slot of the content
pack for fixed sample params, so the Dart renderer (client task C02) can be checked against the
Python one. One file per slot: {"name", "pack_sha256", "ref", "expect_text"}.

Run from the repo root:  python3 -I tools/make_pack_render_fixtures.py
The output is committed; tests/backend/test_pack_contract.py fails when it is out of date.
"""
from __future__ import annotations

import json
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))

from backend.app.content import Pack  # noqa: E402

PACK_DIR = ROOT / "content" / "packs" / "algebra-linear-v1"
OUT = ROOT / "contracts" / "fixtures" / "pack_render"
SAMPLE = {"a": 2, "b": 4, "c": 12, "d": 8, "s": 4, "line": 2}


def sample(name: str, kind: str):
    if kind == "var":
        return "y"
    return SAMPLE.get(name, 3)


def main() -> None:
    pack = Pack.load(PACK_DIR / "pack.json")
    OUT.mkdir(parents=True, exist_ok=True)
    for old in OUT.glob("*.json"):
        old.unlink()
    slots = pack.doc["cards"][pack.card_id]["slots"]
    for slot, spec in sorted(slots.items()):
        ref = pack.ref(slot, **{k: sample(k, t) for k, t in spec["params"].items()})
        body = {"name": slot, "pack_sha256": pack.sha256, "ref": ref, "expect_text": pack.render(ref)}
        (OUT / f"{slot}.json").write_text(json.dumps(body, indent=2, sort_keys=True, ensure_ascii=False) + "\n",
                                          encoding="utf-8")
    print(f"wrote {len(slots)} pack render fixtures")


if __name__ == "__main__":
    main()
