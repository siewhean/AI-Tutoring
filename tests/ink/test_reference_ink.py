import json
import random
import time
from pathlib import Path

from tools.reference_ink import LineIndex, Page, group_lines, plan_crop, replay

FIX = Path(__file__).resolve().parents[2] / "contracts" / "fixtures" / "ops"
CROPS = Path(__file__).resolve().parents[2] / "contracts" / "fixtures" / "crops"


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
        strokes_of: dict[str, list[str]] = {}   # an ID always names the same stroke list
        dead: set[str] = set()                  # once invalidated, an ID never comes back
        for e in d["expect"]:
            if "error" in e:
                continue
            live = {ln["object_id"] for ln in e["lines"]}
            assert not (set(e["invalidated"]) & live), d["name"]
            assert not (live & dead), (d["name"], live & dead)
            for ln in e["lines"]:
                assert strokes_of.setdefault(ln["object_id"], ln["stroke_ids"]) == ln["stroke_ids"], d["name"]
            dead |= set(e["invalidated"])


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


def _add(page, n, stroke):
    page.apply({"schema_version": "2.1", "op_id": f"op-{n}", "page_id": "p1", "seq": n, "author": "student",
                "kind": "add_stroke", "payload": {"stroke": stroke}})


def test_region_does_not_change_line_objects():
    """D10: choosing a question region at the same revision must not invalidate lines or
    reuse an object ID for different strokes; the region only filters the crop."""
    page = Page("p1", 768.0, 1024.0)
    _add(page, 1, _stroke("a1", 40, 100))
    _add(page, 2, _stroke("a2", 100, 100))
    _add(page, 3, _stroke("b1", 40, 200))
    idx = LineIndex("p1")
    idx.refresh(page)
    before = {oid: (o["stroke_ids"], o["invalidated_rev"]) for oid, o in idx.objects.items()}
    whole = plan_crop(idx, page, (0, 0, 768, 1024))
    only_b = plan_crop(idx, page, (0, 180, 768, 260))
    left = plan_crop(idx, page, (0, 0, 65, 1024))
    after = {oid: (o["stroke_ids"], o["invalidated_rev"]) for oid, o in idx.objects.items()}
    assert before == after and all(v[1] is None for v in after.values())
    assert len(whole["labels"]) == 2 and len(only_b["labels"]) == 1 and len(left["labels"]) == 1
    assert whole["labels"]["L2"] == only_b["labels"]["L1"]
    assert left["labels"]["L1"] == whole["labels"]["L2"]   # the a line spans 40 to 112, centre 76
    idx.refresh(page)   # refreshing again at the same revision changes nothing
    assert {oid: (o["stroke_ids"], o["invalidated_rev"]) for oid, o in idx.objects.items()} == after


def test_multicolumn_lines_split_horizontally():
    """Side-by-side columns on the same Y-rows split into separate LineObjects so boxing
    one column finds its lines instead of centering between columns."""
    page = Page("p1", 768.0, 1024.0)
    # 3 columns x 2 rows (y=460 and y=495)
    _add(page, 1, _stroke("l1", 80, 460))
    _add(page, 2, _stroke("m1", 300, 460))
    _add(page, 3, _stroke("r1a", 500, 460))
    _add(page, 4, _stroke("r1b", 535, 460))
    _add(page, 5, _stroke("l2", 80, 495))
    _add(page, 6, _stroke("m2", 300, 495))
    _add(page, 7, _stroke("r2", 500, 495))
    idx = LineIndex("p1")
    idx.refresh(page)
    assert [o["stroke_ids"] for o in idx.live_lines()] == [
        ["l1"], ["m1"], ["r1a", "r1b"], ["l2"], ["m2"], ["r2"]
    ]
    plan = plan_crop(idx, page, (485, 450, 595, 515))
    assert [idx.objects[plan["labels"][f"L{i}"]]["stroke_ids"] for i in (1, 2)] == [
        ["r1a", "r1b"], ["r2"]
    ]


def test_crop_plan_orders_lines():
    page = Page("p1", 768.0, 1024.0)
    _add(page, 1, _stroke("c", 40, 300))
    _add(page, 2, _stroke("a", 40, 100))
    _add(page, 3, _stroke("b", 40, 200))
    idx = LineIndex("p1")
    idx.refresh(page)
    plan = plan_crop(idx, page, (0, 50, 400, 400))
    strokes = [idx.objects[plan["labels"][f"L{i}"]]["stroke_ids"] for i in (1, 2, 3)]
    assert strokes == [["a"], ["b"], ["c"]]
    assert plan["bounds"] == [40.0, 100.0, 12.0, 214.0]
    assert plan_crop(idx, page, (500, 500, 600, 600)) == {"labels": {}, "bounds": None}


def test_crop_fixtures_replay():
    files = sorted(CROPS.glob("*.json"))
    assert files
    for f in files:
        d = json.loads(f.read_text())
        page = Page(d["page"]["page_id"], d["page"]["width"], d["page"]["height"])
        idx = LineIndex(d["page"]["page_id"])
        for op in d["ops"]:
            page.apply(op)
            idx.refresh(page)
        got = [plan_crop(idx, page, tuple(r)) for r in d["regions"]]
        assert got == d["expect"], d["name"]


def test_group_lines_excludes_highlighter_strokes():
    strokes = [
        {
            "stroke_id": "s1",
            "layer": "student_ink",
            "tool": "stylus",
            "brush_version": "pen-2",
            "width": 2.5,
            "color": "#1C1C1E",
            "points": [{"x": 80, "y": 100, "t_ms": 0}, {"x": 110, "y": 120, "t_ms": 16}],
            "parent_stroke_ids": [],
        },
        {
            "stroke_id": "hl1",
            "layer": "student_ink",
            "tool": "stylus",
            "brush_version": "highlighter-1",
            "width": 18.0,
            "color": "#FFE042",
            "points": [{"x": 70, "y": 110, "t_ms": 0}, {"x": 200, "y": 110, "t_ms": 16}],
            "parent_stroke_ids": [],
        },
    ]
    assert group_lines(strokes) == [["s1"]]
