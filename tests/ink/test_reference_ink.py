import json
import random
import time
from pathlib import Path

from tools.reference_ink import LineIndex, Page, group_lines, replay

FIX = Path(__file__).resolve().parents[2] / "contracts" / "fixtures" / "ops"


def test_golden_scenarios_replay_exactly():
    files = sorted(FIX.glob("*.json"))
    assert len(files) == 7
    for f in files:
        d = json.loads(f.read_text())
        assert replay(d["page"], d["ops"]) == d["expect"], d["name"]


def test_revision_only_rises_and_ids_are_never_reused():
    for f in FIX.glob("*.json"):
        d = json.loads(f.read_text())
        revs = [e["revision"] for e in d["expect"] if "error" not in e]
        assert revs == sorted(set(revs)), d["name"]
        seen = set()
        for e in d["expect"]:
            if "error" in e:
                continue
            for ln in e["lines"]:
                seen.add(ln["object_id"])
            assert not (set(e["invalidated"]) & {ln["object_id"] for ln in e["lines"]})


def _stroke(sid, x, y, h=14.0, w=12.0):
    return {"stroke_id": sid, "layer": "student_ink", "tool": "stylus", "brush_version": "pen-1", "width": 2.5,
            "color": "#1C1C1E", "parent_stroke_ids": [],
            "points": [{"x": x, "y": y, "t_ms": 0}, {"x": x + w, "y": y + h, "t_ms": 16}]}


def test_thousand_strokes_twenty_lines_with_jitter():
    rng = random.Random(7)
    page = Page("p1", 768.0, 2000.0)
    seq = 0
    for line in range(20):
        base = 60.0 + line * 90.0
        for k in range(50):
            seq += 1
            jitter = rng.uniform(-4, 4)
            h = rng.choice([0.0, 6.0, 14.0, 22.0])  # flat minus, small, normal, tall
            y = base + jitter + (11.0 - h / 2)
            page.apply({"schema_version": "2.1", "op_id": f"op-{seq}", "page_id": "p1", "seq": seq,
                        "author": "student", "kind": "add_stroke",
                        "payload": {"stroke": _stroke(f"s-{seq}", 20.0 + k * 14.0, y, h)}})
    assert page.revision == 1000
    t = time.perf_counter()
    groups = group_lines(list(page.strokes.values()))
    elapsed = time.perf_counter() - t
    assert len(groups) == 20
    assert all(len(g) == 50 for g in groups)
    assert elapsed < 1.0  # Python reference; the Dart version should be far faster


def test_ai_never_changes_student_strokes_under_random_ops():
    rng = random.Random(11)
    page = Page("p1", 768.0, 1024.0)
    seq = 0
    n = 0
    for _ in range(400):
        author = rng.choice(["student", "ai"])
        kind = rng.choice(["add", "add", "erase", "transform", "undo"])
        live = list(page.strokes)
        before = {k: v for k, v in page.strokes.items() if v["layer"] == "student_ink"}
        n += 1
        if kind == "add":
            layer = "student_ink" if author == "student" else rng.choice(["ai_mark", "ai_teaching"])
            s = _stroke(f"s-{n}", rng.uniform(0, 700), rng.uniform(0, 950))
            s["layer"] = layer
            s["tool"] = "stylus" if author == "student" else "generated"
            payload, k = {"stroke": s}, "add_stroke"
        elif kind == "erase" and live:
            payload, k = {"stroke_ids": [rng.choice(live)]}, "erase_strokes"
        elif kind == "transform" and live:
            payload, k = {"stroke_ids": [rng.choice(live)], "matrix": [1, 0, 0, 1, rng.uniform(-5, 5), rng.uniform(-5, 5)]}, "transform"
        elif kind == "undo" and page.undo_stack[author]:
            payload, k = {"target_op_id": page.undo_stack[author][-1]}, "undo"
        else:
            continue
        op = {"schema_version": "2.1", "op_id": f"op-{n}", "page_id": "p1", "seq": seq + 1,
              "author": author, "kind": k, "payload": payload}
        try:
            page.apply(op)
            seq += 1
        except ValueError:
            assert page.revision == seq  # a refused op leaves the page unchanged
            continue
        if author == "ai":
            after = {k2: v for k2, v in page.strokes.items() if v["layer"] == "student_ink"}
            assert after == before
    assert seq > 100


def test_line_index_keeps_id_when_other_line_changes():
    page = Page("p1", 768.0, 1024.0)
    idx = LineIndex("p1")
    for i, (x, y) in enumerate([(40, 100), (80, 100), (40, 200)], start=1):
        page.apply({"schema_version": "2.1", "op_id": f"op-{i}", "page_id": "p1", "seq": i, "author": "student",
                    "kind": "add_stroke", "payload": {"stroke": _stroke(f"s-{i}", x, y)}})
        idx.refresh(page)
    first = [o["object_id"] for o in idx.live_lines()]
    page.apply({"schema_version": "2.1", "op_id": "op-4", "page_id": "p1", "seq": 4, "author": "student",
                "kind": "add_stroke", "payload": {"stroke": _stroke("s-4", 80, 200)}})
    idx.refresh(page)
    second = [o["object_id"] for o in idx.live_lines()]
    assert first[0] == second[0]      # line 1 untouched keeps its ID
    assert first[1] != second[1]      # line 2 changed, so it has a new ID


def test_tight_line_spacing_and_small_marks():
    # letters 20 tall, lines 30 apart (1.5 times the letter height), with a minus sign,
    # a dot and a raised exponent on line 1
    strokes = [_stroke("a1", 20, 100, 20), _stroke("a2", 40, 100, 20), _stroke("minus", 60, 110, 0),
               _stroke("dot", 80, 118, 2, 2), _stroke("exp", 95, 94, 8, 6),
               _stroke("b1", 20, 130, 20), _stroke("b2", 40, 131, 20), _stroke("b3", 60, 140, 0)]
    assert group_lines(strokes) == [["a1", "a2", "minus", "dot", "exp"], ["b1", "b2", "b3"]]
