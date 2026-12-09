"""Pure-stdlib synthetic algebra handwriting generator for Phase C CoreML warm-start training.

Produces augmented online stroke trajectories in the exact Phase B `samples.jsonl` schema.

Usage:
  .venv/bin/python -I ml/synth_data.py --count 2000 --out var/synth --seed 42
"""
from __future__ import annotations

import argparse
import json
import math
import random
import sys
from pathlib import Path
from typing import Any

ROOT = Path(__file__).resolve().parents[1]
if str(ROOT) not in sys.path:
    sys.path.insert(0, str(ROOT))

from backend.app.algebra import parse_equation  # noqa: E402
from ml.features import DEFAULT_VOCAB  # noqa: E402

# Normalized 0..10-height centerline glyphs matching the algebra vocabulary.
_GLYPHS: dict[str, tuple[list[tuple[float, float]], ...]] = {
    "0": ([(3, 0), (5.5, 2), (5.5, 8), (3, 10), (0.5, 8), (0.5, 2), (3, 0)],),
    "1": ([(1.5, 2), (3, 0), (3, 10)],),
    "2": ([(0.5, 2.5), (3, 0), (5.5, 2.5), (0.5, 10), (5.8, 10)],),
    "3": ([(0.5, 1.5), (3, 0), (5.5, 2.5), (2.5, 5), (5.5, 7.5), (3, 10), (0.5, 8.5)],),
    "4": ([(4.5, 10), (4.5, 0), (0.5, 7), (6, 7)],),
    "5": ([(5.5, 0), (1, 0), (0.8, 4.5), (4.2, 4.5), (5.5, 7.5), (3, 10), (0.8, 9)],),
    "6": ([(5, 1), (2.5, 0), (0.5, 4), (0.5, 8.5), (3, 10), (5.5, 8), (3, 5.5), (0.5, 7)],),
    "7": ([(0.5, 0), (5.8, 0), (2, 10)],),
    "8": ([(3, 5), (1, 2.5), (3, 0), (5, 2.5), (3, 5), (0.5, 7.5), (3, 10), (5.5, 7.5), (3, 5)],),
    "9": ([(5.5, 3), (3, 0), (0.5, 2.5), (3, 5), (5.5, 3), (5.2, 10)],),
    "+": ([(0.5, 5), (5.5, 5)], [(3, 2.5), (3, 7.5)]),
    "-": ([(0.5, 5), (5.5, 5)],),
    "*": ([(1, 3), (5, 7)], [(5, 3), (1, 7)]),
    "/": ([(0.5, 10), (5, 0)],),
    "=": ([(0.5, 4), (5.5, 4)], [(0.5, 6.8), (5.5, 6.8)]),
    "(": ([(4.5, 0), (1.8, 3), (1.8, 7), (4.5, 10)],),
    ")": ([(1.5, 0), (4.2, 3), (4.2, 7), (1.5, 10)],),
    "a": ([(5.2, 4.5), (2.5, 4), (0.5, 6.8), (2.8, 10), (5.2, 8.5)], [(5.2, 4), (5.4, 10)]),
    "b": ([(0.8, 0), (0.8, 10)], [(0.8, 6.5), (3.5, 4), (5.5, 6.8), (3.5, 10), (0.8, 8.5)]),
    "c": ([(5.2, 5), (3, 4), (0.5, 7), (3, 10), (5.2, 9)],),
    "d": ([(5.2, 5), (2.8, 4), (0.5, 7), (2.8, 10), (5.2, 8.5)], [(5.2, 0), (5.2, 10)]),
    "e": ([(0.5, 7), (5.2, 6.8), (3, 4), (0.5, 7), (3, 10), (5.2, 9)],),
    "f": ([(4.8, 1.5), (2.8, 0), (2.4, 10)], [(0.8, 4.5), (4.5, 4.5)]),
    "g": ([(5, 5), (2.5, 4), (0.5, 7), (2.8, 10), (5, 8)], [(5, 4), (5, 12), (2.5, 13)]),
    "h": ([(0.8, 0), (0.8, 10)], [(0.8, 6.5), (3, 4), (5.2, 6.5), (5.2, 10)]),
    "i": ([(2, 4), (2, 10)], [(2, 1.5), (2.2, 1.8)]),
    "j": ([(3.5, 4), (3.5, 11.5), (1.5, 12.5)], [(3.5, 1.5), (3.7, 1.8)]),
    "k": ([(0.8, 0), (0.8, 10)], [(4.8, 4), (0.8, 7), (5, 10)]),
    "l": ([(2, 0), (2, 10)],),
    "m": ([(0.5, 4), (0.5, 10)], [(0.5, 6), (2.5, 4), (4, 6.5), (4, 10)], [(4, 6), (5.8, 4), (7.2, 6.5), (7.2, 10)]),
    "n": ([(0.5, 4), (0.5, 10)], [(0.5, 6), (3, 4), (5.2, 6.5), (5.2, 10)]),
    "o": ([(3, 4), (5.5, 7), (3, 10), (0.5, 7), (3, 4)],),
    "p": ([(0.8, 4), (0.8, 13)], [(0.8, 6.5), (3.5, 4), (5.5, 7), (3.5, 10), (0.8, 8.5)]),
    "q": ([(5, 5), (2.5, 4), (0.5, 7), (2.8, 10), (5, 8)], [(5, 4), (5, 13)]),
    "r": ([(0.8, 4), (0.8, 10)], [(0.8, 6.5), (3, 4), (5, 5.2)]),
    "s": ([(5, 4.8), (2.8, 4), (1, 5.5), (4.8, 7.8), (3, 10), (0.8, 9)],),
    "t": ([(2.5, 1), (2.5, 9.5), (4.5, 10)], [(0.5, 4.5), (4.8, 4.5)]),
    "u": ([(0.8, 4), (0.8, 8.5), (3, 10), (5, 8)], [(5, 4), (5, 10)]),
    "v": ([(0.5, 4), (3, 10), (5.5, 4)],),
    "w": ([(0.5, 4), (2, 10), (3.5, 5.5), (5, 10), (6.5, 4)],),
    "x": ([(0.5, 4), (5.5, 10)], [(5.5, 4), (0.5, 10)]),
    "y": ([(0.5, 4), (3, 10)], [(5.5, 4), (1.5, 13)]),
    "z": ([(0.5, 4), (5.2, 4), (0.5, 10), (5.2, 10)],),
}

_VARS = ["x", "y", "n", "m", "k", "p", "a", "b", "t", "z"]


def _random_equation(rng: random.Random) -> str:
    v = rng.choice(_VARS)
    kind = rng.randint(0, 5)
    a = rng.randint(2, 12)
    b = rng.randint(1, 25)
    s = rng.randint(1, 15)
    if kind == 0:
        return f"{a}{v} + {b} = {a * s + b}"
    if kind == 1:
        return f"{a}{v} - {b} = {a * s - b}"
    if kind == 2:
        return f"{a}{v} = {a * s}"
    if kind == 3:
        return f"{v} = {s}"
    if kind == 4:
        return f"{a}({v} + {b}) = {a * (s + b)}"
    d = rng.randint(1, a - 1) if a > 2 else 1
    e = rng.randint(1, 20)
    return f"{a}{v} + {b} = {d}{v} + {e}"


def render_synthetic_strokes(text: str, rng: random.Random) -> tuple[list[dict[str, Any]], float, float]:
    """Render augmented centerline handwriting strokes normalized to `(0, 0)`."""
    scale = rng.uniform(2.4, 3.8)
    slant = rng.uniform(-0.18, 0.22)
    wave_amp = rng.uniform(0.0, 1.8)
    wave_freq = rng.uniform(0.015, 0.04)
    cursor_x = 0.0
    t_ms = 0
    raw_strokes: list[list[list[float]]] = []

    for ch in text:
        if ch == " ":
            cursor_x += rng.uniform(4.0, 7.5) * scale
            continue
        glyph = _GLYPHS.get(ch)
        if glyph is None:
            continue
        char_dy = rng.gauss(0.0, 0.45) * scale
        char_scale = scale * rng.uniform(0.9, 1.1)
        max_gx = 0.0
        for poly in glyph:
            pts: list[list[float]] = []
            # Subdivide each segment slightly and add realistic jitter.
            for idx in range(len(poly)):
                gx, gy = poly[idx]
                max_gx = max(max_gx, gx)
                px = cursor_x + gx * char_scale + (10.0 - gy) * slant * char_scale + rng.gauss(0.0, 0.25)
                py = gy * char_scale + char_dy + wave_amp * math.sin(px * wave_freq) + rng.gauss(0.0, 0.25)
                pts.append([px, py, float(t_ms), round(rng.uniform(0.35, 0.85), 3)])
                t_ms += rng.randint(10, 24)
            raw_strokes.append(pts)
            t_ms += rng.randint(35, 80)
        cursor_x += (max_gx + rng.uniform(1.6, 3.0)) * char_scale

    all_x = [p[0] for st in raw_strokes for p in st]
    all_y = [p[1] for st in raw_strokes for p in st]
    min_x, max_x = min(all_x), max(all_x)
    min_y, max_y = min(all_y), max(all_y)
    width = max(round(max_x - min_x, 2), 1.0)
    height = max(round(max_y - min_y, 2), 1.0)

    strokes: list[dict[str, Any]] = []
    for st in raw_strokes:
        strokes.append({
            "width": round(rng.uniform(2.0, 3.2), 2),
            "points": [
                [round(p[0] - min_x, 2), round(p[1] - min_y, 2), int(p[2]), p[3]]
                for p in st
            ],
        })
    return strokes, width, height


def generate_synthetic_dataset(count: int, out_dir: Path, *, seed: int = 42) -> dict[str, Any]:
    rng = random.Random(seed)
    out_dir.mkdir(parents=True, exist_ok=True)
    rows: list[str] = []
    for i in range(count):
        eq_raw = _random_equation(rng)
        canonical = parse_equation(eq_raw).text
        # Mix spaced and compact forms matching real student writing.
        gt = canonical.replace(" ", "") if rng.random() < 0.3 else canonical
        strokes, w, h = render_synthetic_strokes(gt, rng)
        rec = {
            "schema_version": "1.0",
            "sample_id": f"synth-{seed}-{i + 1:06d}",
            "source": "synthetic",
            "line_role": "work" if rng.random() < 0.7 else "question",
            "ground_truth": gt,
            "canonical": canonical,
            "bounds": {"width": w, "height": h},
            "strokes": strokes,
        }
        rows.append(json.dumps(rec, ensure_ascii=False) + "\n")

    (out_dir / "samples.jsonl").write_text("".join(rows), encoding="utf-8")
    (out_dir / "vocab.json").write_text(
        json.dumps({"chars": DEFAULT_VOCAB}, indent=2, ensure_ascii=False) + "\n",
        encoding="utf-8",
    )
    return {"count": count, "vocab_size": len(DEFAULT_VOCAB), "out": str(out_dir)}


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Generate synthetic Phase C algebra stroke data.")
    parser.add_argument("--count", type=int, default=2000)
    parser.add_argument("--out", type=Path, required=True)
    parser.add_argument("--seed", type=int, default=42)
    args = parser.parse_args(argv)
    summary = generate_synthetic_dataset(args.count, args.out, seed=args.seed)
    print(json.dumps(summary, indent=2))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
