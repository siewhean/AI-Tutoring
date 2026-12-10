"""Reference implementation of the notebook core: operation log, revisions and line objects.

This is the executable specification for packages/universal_ink (Dart). Both must give
identical results on contracts/fixtures/ops/*.json, which tools/make_ops_fixtures.py writes
from this module. Keep the arithmetic simple (min, max, +, -, *, comparisons) so the two
languages agree bit for bit on IEEE doubles.

Rules (see contracts/schemas/notebook-op-2.1.schema.json):
  * seq rises by exactly 1 per operation; undo and redo are operations too.
  * stroke IDs are never reused, even after erase or undo.
  * a student writes only student_ink; the AI writes only ai_mark or ai_teaching.
  * an AI operation never touches a student_ink stroke.
  * undo targets the author's latest effective operation; redo targets the author's
    latest undo, and any new edit by that author clears their redo stack.
  * an undo or redo whose strokes have since been changed by someone else is refused.
"""
from __future__ import annotations

import json
from copy import deepcopy
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any

from contracts.validate import ContractError, check_schema

AUTHOR_LAYERS = {"student": {"student_ink"}, "ai": {"ai_mark", "ai_teaching"}}


class OpError(ContractError):
    pass


@dataclass
class Effect:
    removed: list[dict]  # strokes as they were before the op
    added: list[dict]    # strokes as they are after the op


@dataclass
class Page:
    page_id: str
    width: float
    height: float
    seq: int = 0
    strokes: dict[str, dict] = field(default_factory=dict)        # live strokes by id
    stroke_version: dict[str, int] = field(default_factory=dict)  # seq of the op that last wrote each live stroke
    ever_ids: set[str] = field(default_factory=set)
    op_ids: set[str] = field(default_factory=set)
    effects: dict[str, Effect] = field(default_factory=dict)      # op_id -> effect (edits and redos)
    undo_target: dict[str, str] = field(default_factory=dict)     # undo op id -> op it undid
    undo_stack: dict[str, list[str]] = field(default_factory=lambda: {"student": [], "ai": []})
    redo_stack: dict[str, list[str]] = field(default_factory=lambda: {"student": [], "ai": []})

    @property
    def revision(self) -> int:
        return self.seq

    # ------------------------------------------------------------------ apply
    def apply(self, op: dict) -> None:
        check_schema("notebook-op-2.1.schema.json", op)
        if op["page_id"] != self.page_id:
            raise OpError("wrong_page", op["page_id"])
        if op["seq"] != self.seq + 1:
            raise OpError("seq_gap", f"expected {self.seq + 1}, got {op['seq']}")
        if op["op_id"] in self.op_ids:
            raise OpError("duplicate_op", op["op_id"])

        author, kind, p = op["author"], op["kind"], op["payload"]
        if kind == "undo":
            effect = self._undo(op, author, p["target_op_id"])
        elif kind == "redo":
            effect = self._redo(op, author, p["target_op_id"])
        else:
            effect = self._edit(author, kind, p)
            self.redo_stack[author].clear()
            self.undo_stack[author].append(op["op_id"])

        # Commit: only now does state change, so a refused op leaves the page untouched.
        self._swap(effect, op["seq"])
        self.effects[op["op_id"]] = effect
        self.op_ids.add(op["op_id"])
        self.seq = op["seq"]

    def _swap(self, effect: Effect, seq: int) -> None:
        for s in effect.removed:
            self.strokes.pop(s["stroke_id"], None)
            self.stroke_version.pop(s["stroke_id"], None)
        for s in effect.added:
            self.strokes[s["stroke_id"]] = s
            self.stroke_version[s["stroke_id"]] = seq
            self.ever_ids.add(s["stroke_id"])

    def _check_new_stroke(self, author: str, s: dict, taken: set[str]) -> None:
        if s["stroke_id"] in self.ever_ids or s["stroke_id"] in taken:
            raise OpError("duplicate_stroke", s["stroke_id"])
        if s["layer"] not in AUTHOR_LAYERS[author]:
            raise OpError("layer_author", f"{author} cannot write {s['layer']}")
        last_t = -1
        for pt in s["points"]:
            if pt["x"] > self.width or pt["y"] > self.height:
                raise OpError("out_of_page", s["stroke_id"])
            if pt["t_ms"] < last_t:
                raise OpError("time_order", s["stroke_id"])
            last_t = pt["t_ms"]

    def _live_targets(self, author: str, ids: list[str]) -> list[dict]:
        out = []
        for sid in ids:
            s = self.strokes.get(sid)
            if s is None:
                raise OpError("unknown_stroke", sid)
            if author == "ai" and s["layer"] == "student_ink":
                raise OpError("ai_touches_student", sid)
            out.append(s)
        return out

    def _edit(self, author: str, kind: str, p: dict) -> Effect:
        if kind == "add_stroke":
            s = deepcopy(p["stroke"])
            self._check_new_stroke(author, s, set())
            if s["parent_stroke_ids"]:
                raise OpError("bad_lineage", "a new stroke has no parents")
            return Effect(removed=[], added=[s])
        if kind == "erase_strokes":
            return Effect(removed=self._live_targets(author, p["stroke_ids"]), added=[])
        if kind == "split_stroke":
            (orig,) = self._live_targets(author, [p["stroke_id"]])
            taken: set[str] = set()
            pieces = []
            for r in p["replacements"]:
                r = deepcopy(r)
                self._check_new_stroke(author, r, taken)
                if r["layer"] != orig["layer"] or r["parent_stroke_ids"] != [orig["stroke_id"]]:
                    raise OpError("bad_lineage", r["stroke_id"])
                taken.add(r["stroke_id"])
                pieces.append(r)
            return Effect(removed=[orig], added=pieces)
        if kind == "transform":
            a, b, c, d, tx, ty = p["matrix"]
            olds = self._live_targets(author, p["stroke_ids"])
            news = []
            for s in olds:
                n = deepcopy(s)
                for pt in n["points"]:
                    x, y = pt["x"], pt["y"]
                    pt["x"] = a * x + c * y + tx
                    pt["y"] = b * x + d * y + ty
                    if not (0 <= pt["x"] <= self.width and 0 <= pt["y"] <= self.height):
                        raise OpError("out_of_page", s["stroke_id"])
                news.append(n)
            return Effect(removed=olds, added=news)
        raise OpError("unknown_kind", kind)

    def _matches_now(self, strokes: list[dict]) -> bool:
        return all(self.strokes.get(s["stroke_id"]) == s for s in strokes)

    def _absent_now(self, strokes: list[dict]) -> bool:
        return all(s["stroke_id"] not in self.strokes for s in strokes)

    def _undo(self, op: dict, author: str, target: str) -> Effect:
        stack = self.undo_stack[author]
        if not stack or stack[-1] != target:
            raise OpError("undo_target", f"{target} is not {author}'s latest operation")
        eff = self.effects[target]
        if not self._matches_now(eff.added) or not self._absent_now(
                [s for s in eff.removed if s["stroke_id"] not in {a["stroke_id"] for a in eff.added}]):
            raise OpError("undo_conflict", target)
        stack.pop()
        self.redo_stack[author].append(op["op_id"])
        self.undo_target[op["op_id"]] = target
        return Effect(removed=eff.added, added=eff.removed)

    def _redo(self, op: dict, author: str, target: str) -> Effect:
        stack = self.redo_stack[author]
        if not stack or stack[-1] != target:
            raise OpError("redo_target", f"{target} is not {author}'s latest undo")
        original = self.undo_target[target]
        eff = self.effects[original]
        if not self._matches_now(eff.removed) or not self._absent_now(
                [s for s in eff.added if s["stroke_id"] not in {r["stroke_id"] for r in eff.removed}]):
            raise OpError("redo_conflict", target)
        stack.pop()
        self.undo_stack[author].append(op["op_id"])
        return Effect(removed=deepcopy(eff.removed), added=deepcopy(eff.added))


# ---------------------------------------------------------------------- lines
def stroke_bounds(s: dict) -> tuple[float, float, float, float]:
    xs = [pt["x"] for pt in s["points"]]
    ys = [pt["y"] for pt in s["points"]]
    return min(xs), min(ys), max(xs), max(ys)


def group_lines(strokes: list[dict], region: tuple[float, float, float, float] | None = None) -> list[list[str]]:
    """Group student strokes into lines. Returns stroke ID lists, lines ordered top to
    bottom, strokes in each line left to right.

    1. typical = the upper median of stroke heights in the region (at least 1.0).
    2. Visit strokes tallest first (then by centre y, left x, id), so tall strokes set the
       line bands before small marks such as minus signs and dots are placed.
    3. A stroke joins a line when its centre y lies inside that line's band widened by
       typical / 2 on each side; if several qualify, the band whose centre is nearest
       wins, then the earliest line. Otherwise it starts a new line.
    Only min, max, +, -, *, / and comparisons are used so Dart gives identical results.
    """
    items = []
    for s in strokes:
        if s["layer"] != "student_ink" or s.get("brush_version", "").startswith("highlighter"):
            continue  # highlighter marks are never handwriting (Dart: Stroke.isHighlight)
        x0, y0, x1, y1 = stroke_bounds(s)
        cy = (y0 + y1) / 2
        if region is not None:
            cx = (x0 + x1) / 2
            rx0, ry0, rx1, ry1 = region
            if not (rx0 <= cx <= rx1 and ry0 <= cy <= ry1):
                continue
        items.append((s["stroke_id"], x0, y0, x1, y1, cy))
    if not items:
        return []
    heights = sorted(it[4] - it[2] for it in items)
    typical = max(1.0, heights[len(heights) // 2])
    margin = typical / 2
    column_gap = max(typical * 5.0, 65.0)
    bounds_by_id = {it[0]: (it[1], it[2], it[3], it[4]) for it in items}
    items.sort(key=lambda it: (-(it[4] - it[2]), it[5], it[1], it[0]))

    lines: list[dict] = []
    for sid, x0, y0, x1, y1, cy in items:
        best, best_dist = None, None
        for ln in lines:
            if ln["top"] - margin <= cy <= ln["bottom"] + margin:
                dist = abs(cy - (ln["top"] + ln["bottom"]) / 2)
                if best_dist is None or dist < best_dist:
                    best, best_dist = ln, dist
        if best is None:
            lines.append({"ids": [sid], "top": y0, "bottom": y1})
        else:
            best["ids"].append(sid)
            best["top"] = min(best["top"], y0)
            best["bottom"] = max(best["bottom"], y1)

    segments: list[tuple[float, float, float, list[str]]] = []
    for ln in lines:
        ordered = sorted(ln["ids"], key=lambda i: (bounds_by_id[i][0], i))
        seg = [ordered[0]]
        b0 = bounds_by_id[ordered[0]]
        seg_max_x1 = b0[2]
        seg_top, seg_bottom, seg_left = b0[1], b0[3], b0[0]
        for sid in ordered[1:]:
            b = bounds_by_id[sid]
            if b[0] - seg_max_x1 > column_gap:
                segments.append((seg_top, seg_bottom, seg_left, seg))
                seg = [sid]
                seg_max_x1 = b[2]
                seg_top, seg_bottom, seg_left = b[1], b[3], b[0]
            else:
                seg.append(sid)
                seg_max_x1 = max(seg_max_x1, b[2])
                seg_top = min(seg_top, b[1])
                seg_bottom = max(seg_bottom, b[3])
        segments.append((seg_top, seg_bottom, seg_left, seg))

    segments.sort(key=lambda s: (s[0], s[1], s[2]))
    return [s[3] for s in segments]


@dataclass
class LineIndex:
    """Keeps stable, never reused line object IDs across revisions.

    The index never depends on the question region (D10): lines are grouped over the whole
    page, so choosing a region cannot invalidate a line or bring an ID back for different
    strokes at the same revision. A region only filters which live lines go into a crop
    (plan_crop). Refreshing twice at the same revision changes nothing."""
    page_id: str
    objects: dict[str, dict] = field(default_factory=dict)

    def refresh(self, page: Page) -> None:
        rev = page.revision
        groups = group_lines(list(page.strokes.values()))
        live = {oid: o for oid, o in self.objects.items() if o["invalidated_rev"] is None}
        by_signature = {o["_signature"]: oid for oid, o in live.items()}
        kept = set()
        new_objects = []
        for k, ids in enumerate(groups):
            sig = tuple((sid, page.stroke_version[sid]) for sid in sorted(ids))
            if sig in by_signature:
                kept.add(by_signature[sig])
                continue
            boxes = [stroke_bounds(page.strokes[sid]) for sid in ids]
            x0 = min(b[0] for b in boxes); y0 = min(b[1] for b in boxes)
            x1 = max(b[2] for b in boxes); y1 = max(b[3] for b in boxes)
            new_objects.append({
                "schema_version": "2.1",
                "object_id": f"line-{self.page_id}-r{rev}-{k}",
                "kind": "line",
                "page_id": self.page_id,
                "created_rev": rev,
                "invalidated_rev": None,
                "bounds": {"x": x0, "y": y0, "w": x1 - x0, "h": y1 - y0},
                "stroke_ids": list(ids),
                "transcription": None,
                "_signature": sig,
            })
        for oid in live:
            if oid not in kept:
                self.objects[oid]["invalidated_rev"] = rev
        for o in new_objects:
            self.objects[o["object_id"]] = o

    def live_lines(self) -> list[dict]:
        out = [o for o in self.objects.values() if o["invalidated_rev"] is None]
        return sorted(out, key=lambda o: (o["bounds"]["y"], o["bounds"]["x"]))

    def public(self, o: dict) -> dict:
        return {k: v for k, v in o.items() if not k.startswith("_")}


def plan_crop(index: LineIndex, page: Page, question_bounds: tuple[float, float, float, float]) -> dict:
    """The crop for a mark: live lines whose centre lies inside the question region
    (x0, y0, x1, y1), labelled L1 (the top line, the question) then the rest top to bottom.
    bounds is the union of those lines as [x, y, w, h], or None when no line is inside.
    The page is not used for selection; it is passed so the Dart port has the same shape."""
    del page
    rx0, ry0, rx1, ry1 = question_bounds
    chosen = []
    for o in index.live_lines():
        b = o["bounds"]
        cx, cy = b["x"] + b["w"] / 2, b["y"] + b["h"] / 2
        if rx0 <= cx <= rx1 and ry0 <= cy <= ry1:
            chosen.append(o)
    chosen.sort(key=lambda o: (o["bounds"]["y"], o["bounds"]["x"], o["object_id"]))
    if not chosen:
        return {"labels": {}, "bounds": None}
    x0 = min(o["bounds"]["x"] for o in chosen)
    y0 = min(o["bounds"]["y"] for o in chosen)
    x1 = max(o["bounds"]["x"] + o["bounds"]["w"] for o in chosen)
    y1 = max(o["bounds"]["y"] + o["bounds"]["h"] for o in chosen)
    r = lambda v: round(v, 3)
    return {"labels": {f"L{i + 1}": o["object_id"] for i, o in enumerate(chosen)},
            "bounds": [r(x0), r(y0), r(x1 - x0), r(y1 - y0)]}


def snapshot(page: Page, index: LineIndex) -> dict:
    """The state the golden fixtures compare after every operation."""
    r = lambda v: round(v, 3)
    return {
        "revision": page.revision,
        "live_strokes": sorted(page.strokes),
        "lines": [
            {"object_id": o["object_id"], "stroke_ids": o["stroke_ids"],
             "bounds": [r(o["bounds"]["x"]), r(o["bounds"]["y"]), r(o["bounds"]["w"]), r(o["bounds"]["h"])]}
            for o in index.live_lines()
        ],
        "invalidated": sorted(oid for oid, o in index.objects.items() if o["invalidated_rev"] is not None),
    }


def replay(page_meta: dict, ops: list[dict]) -> list[dict]:
    """Apply ops one by one. Each step yields either a snapshot or {"error": code};
    a refused op leaves page and lines unchanged."""
    page = Page(page_meta["page_id"], page_meta["width"], page_meta["height"])
    index = LineIndex(page_meta["page_id"])
    out = []
    for op in ops:
        try:
            page.apply(op)
        except ContractError as e:
            out.append({"error": e.code})
            continue
        index.refresh(page)
        out.append(snapshot(page, index))
    return out


if __name__ == "__main__":
    import sys
    data = json.loads(Path(sys.argv[1]).read_text())
    print(json.dumps(replay(data["page"], data["ops"]), indent=2))
