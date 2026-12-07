"""Write the golden operation log scenarios in contracts/fixtures/ops/.

Each file: {"name", "page", "ops", "expect"} where expect[i] is the snapshot after ops[i]
(or {"error": code} if that op must be refused). The expected values come from
tools/reference_ink.py; the Dart package must reproduce them exactly.

Also writes contracts/fixtures/crops/*.json: {"name", "page", "ops", "regions", "expect"}
where expect[i] is plan_crop for regions[i] (x0, y0, x1, y1) after all ops, with the line
index refreshed after every op. Choosing a region never changes line objects (D10).
Do not add files to ops/: packages/universal_ink/test/golden_test.dart asserts exactly 7.
Run from the repo root:  python3 -I tools/make_ops_fixtures.py
"""
from __future__ import annotations

import json
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))

from tools.reference_ink import LineIndex, Page, plan_crop, replay  # noqa: E402

OUT = ROOT / "contracts" / "fixtures" / "ops"
CROPS = ROOT / "contracts" / "fixtures" / "crops"
PAGE = {"page_id": "p1", "width": 768.0, "height": 1024.0}


class Log:
    def __init__(self):
        self.ops = []

    def _op(self, author, kind, payload, seq=None, op_id=None):
        n = len(self.ops) + 1
        self.ops.append({"schema_version": "2.1", "op_id": op_id or f"op-{n}", "page_id": "p1",
                         "seq": seq if seq is not None else n, "author": author, "kind": kind, "payload": payload})
        return self.ops[-1]["op_id"]

    def stroke(self, sid, pts, author="student", layer="student_ink", parents=None, t0=0):
        body = {"stroke_id": sid, "layer": layer, "tool": "stylus" if author == "student" else "generated",
                "brush_version": "pen-1", "width": 2.5, "color": "#1C1C1E" if author == "student" else "#3634A3",
                "points": [{"x": float(x), "y": float(y), "t_ms": t0 + 16 * i} for i, (x, y) in enumerate(pts)],
                "parent_stroke_ids": parents or []}
        return body

    def add(self, sid, pts, author="student", layer="student_ink", **kw):
        return self._op(author, "add_stroke", {"stroke": self.stroke(sid, pts, author, layer)}, **kw)

    def erase(self, ids, author="student", **kw):
        return self._op(author, "erase_strokes", {"stroke_ids": ids}, **kw)

    def split(self, sid, pieces, author="student"):
        reps = [self.stroke(pid, pts, author, parents=[sid]) for pid, pts in pieces]
        return self._op(author, "split_stroke", {"stroke_id": sid, "replacements": reps})

    def transform(self, ids, matrix, author="student"):
        return self._op(author, "transform", {"stroke_ids": ids, "matrix": matrix})

    def undo(self, target, author="student", **kw):
        return self._op(author, "undo", {"target_op_id": target}, **kw)

    def redo(self, target, author="student", **kw):
        return self._op(author, "redo", {"target_op_id": target}, **kw)


def line_one(log):
    # "3x + 7 = 22" written as a few strokes around y = 100
    log.add("s-3", [(40, 90), (52, 92), (44, 100), (54, 108), (40, 112)])
    log.add("s-x", [(62, 96), (74, 112)])
    log.add("s-plus", [(90, 104), (104, 104)])
    log.add("s-7", [(118, 92), (130, 92), (122, 112)])
    log.add("s-eq", [(146, 100), (160, 100)])  # flat stroke, height 0
    log.add("s-22", [(176, 92), (196, 112)])


def scenarios():
    out = {}

    log = Log(); line_one(log)
    log.add("s-l2a", [(40, 150), (60, 170)])
    log.add("s-l2b", [(80, 160), (100, 160)])
    log.add("s-l2c", [(120, 150), (140, 172)])
    out["write_two_lines"] = log.ops

    log = Log(); line_one(log)
    log.add("s-l2a", [(40, 150), (60, 170)])
    log.add("s-l2b", [(120, 150), (140, 172)])
    log.erase(["s-l2b"])
    log.add("s-l2c", [(120, 150), (140, 170)])
    out["erase_invalidates_line"] = log.ops

    log = Log()
    a = log.add("s-1", [(40, 100), (60, 110)])
    b = log.add("s-2", [(70, 100), (90, 110)])
    u = log.undo(b)
    log.redo(u)
    log.undo(b)  # refused: the latest effective operation is now the redo, not b
    out["undo_redo_revision_rises"] = log.ops

    log = Log()
    log.add("s-1", [(40, 100), (200, 100), (200, 104)])
    log.split("s-1", [("s-1a", [(40, 100), (90, 100)]), ("s-1b", [(150, 100), (200, 104)])])
    log.add("s-1", [(40, 300), (60, 310)])  # stroke IDs are never reused
    out["split_and_no_reuse"] = log.ops

    log = Log()
    log.add("s-1", [(40, 100), (60, 110)])
    log.add("s-2", [(70, 100), (90, 110)])
    log.transform(["s-1", "s-2"], [1, 0, 0, 1, 10.5, 200])
    log.transform(["s-1"], [1, 0, 0, 1, 2000, 0])  # would leave the page: refused
    out["transform_moves_line"] = log.ops

    log = Log()
    log.add("s-1", [(40, 100), (60, 110)])
    log.add("s-2", [(70, 100), (90, 110)], seq=5)                  # seq gap
    log.add("s-3", [(40, 100), (60, 110)], seq=2, op_id="op-1")    # duplicate op id
    log.add("a-1", [(40, 120), (60, 120)], author="ai", layer="student_ink", seq=2)   # AI on student layer
    log.add("s-4", [(40, 140), (60, 140)], layer="ai_mark", seq=2)                     # student on AI layer
    log.erase(["s-1"], author="ai", seq=2)                                             # AI erases student ink
    log.add("s-5", [(40, 1100), (60, 1100)], seq=2)                                    # off the page
    log.erase(["nope"], seq=2)                                                         # unknown stroke
    log.add("a-2", [(300, 100), (340, 100)], author="ai", layer="ai_mark", seq=2)      # accepted
    out["refused_ops"] = log.ops

    log = Log()
    ai = log.add("a-1", [(300, 100), (340, 100)], author="ai", layer="ai_mark")
    log.erase(["a-1"])            # student clears the AI mark
    log.undo(ai, author="ai", seq=3)  # refused: the student already removed that stroke
    s = log.add("s-1", [(40, 100), (60, 110)], seq=3)
    su = log.undo(s, seq=4)
    log.add("s-2", [(70, 100), (90, 110)], seq=5)
    log.redo(su, seq=6)               # refused: a new edit cleared the redo stack
    out["undo_conflicts_and_cleared_redo"] = log.ops

    return out


def crop_scenarios():
    out = {}

    log = Log(); line_one(log)
    log.add("s-l2a", [(40, 150), (60, 170)])
    log.add("s-l2b", [(80, 160), (100, 160)])
    log.add("s-l3", [(40, 220), (90, 236)])
    log.add("s-far", [(500, 600), (540, 620)])   # other work on the page, outside the region
    out["question_region_filters_lines"] = (log.ops, [(0, 0, 400, 300), (0, 130, 400, 300), (0, 0, 768, 1024),
                                                       (600, 0, 768, 80)])

    # The D10 scenario: a1 and a2 share a line, b1 is below; three regions at one revision.
    log = Log()
    log.add("a1", [(40, 100), (52, 114)])
    log.add("a2", [(300, 100), (312, 114)])
    log.add("b1", [(40, 200), (52, 214)])
    out["region_change_keeps_ids"] = (log.ops, [(0, 0, 768, 1024), (0, 180, 768, 260), (0, 0, 150, 1024)])
    return out


def crop_plans(ops, regions):
    page = Page(PAGE["page_id"], PAGE["width"], PAGE["height"])
    index = LineIndex(PAGE["page_id"])
    for op in ops:
        page.apply(op)
        index.refresh(page)
    return [plan_crop(index, page, r) for r in regions]


def main():
    OUT.mkdir(parents=True, exist_ok=True)
    for old in OUT.glob("*.json"):
        old.unlink()
    for name, ops in scenarios().items():
        expect = replay(PAGE, ops)
        body = {"name": name, "page": PAGE, "ops": ops, "expect": expect}
        (OUT / f"{name}.json").write_text(json.dumps(body, indent=2, sort_keys=True) + "\n", encoding="utf-8")
    CROPS.mkdir(parents=True, exist_ok=True)
    for old in CROPS.glob("*.json"):
        old.unlink()
    for name, (ops, regions) in crop_scenarios().items():
        body = {"name": name, "page": PAGE, "ops": ops, "regions": [list(r) for r in regions],
                "expect": crop_plans(ops, regions)}
        (CROPS / f"{name}.json").write_text(json.dumps(body, indent=2, sort_keys=True) + "\n", encoding="utf-8")
    print(f"wrote {len(scenarios())} op scenarios and {len(crop_scenarios())} crop scenarios")


if __name__ == "__main__":
    main()
