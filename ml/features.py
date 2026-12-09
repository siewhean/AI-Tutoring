"""Shared online-stroke feature extraction and CTC decoding (Python <-> Swift CoreML contract).

`CoreMLMathOcr.swift` implements the exact same resampling, normalization, and CTC greedy
decoding rules so training in Colab and inference on the iPad Neural Engine match bit-for-bit.
"""
from __future__ import annotations

import math
from typing import Any, Sequence

STEP_NORM = 0.15
MAX_STEPS = 256
DOWNSAMPLE = 4
DEFAULT_VOCAB: list[str] = list(" ()*+-/0123456789=abcdefghijklmnopqrstuvwxyz")


def _resample_polyline(pts: list[tuple[float, float]], step: float) -> list[tuple[float, float]]:
    if len(pts) <= 1:
        return list(pts)
    cum = [0.0]
    for i in range(1, len(pts)):
        dx = pts[i][0] - pts[i - 1][0]
        dy = pts[i][1] - pts[i - 1][1]
        cum.append(cum[-1] + math.hypot(dx, dy))
    total = cum[-1]
    if total <= 1e-6:
        return [pts[0]]

    n_seg = max(1, int(math.ceil(total / step)))
    out: list[tuple[float, float]] = [pts[0]]
    seg_idx = 0
    for k in range(1, n_seg):
        target = total * k / n_seg
        while seg_idx + 1 < len(cum) and cum[seg_idx + 1] < target:
            seg_idx += 1
        s0, s1 = cum[seg_idx], cum[seg_idx + 1]
        alpha = 0.0 if s1 <= s0 else (target - s0) / (s1 - s0)
        x = pts[seg_idx][0] + alpha * (pts[seg_idx + 1][0] - pts[seg_idx][0])
        y = pts[seg_idx][1] + alpha * (pts[seg_idx + 1][1] - pts[seg_idx][1])
        out.append((x, y))
    out.append(pts[-1])
    return out


def extract_stroke_features(
    strokes: Sequence[dict[str, Any]],
    height: float,
    *,
    max_steps: int = MAX_STEPS,
    step: float = STEP_NORM,
) -> tuple[list[list[float]], int]:
    """Convert normalized stroke dicts into `(max_steps, 4)` `[dx, dy, pen_down, pen_up]` features."""
    inv_h = 1.0 / max(float(height), 1.0)
    feats: list[list[float]] = []
    has_prev = False
    prev_x = 0.0
    prev_y = 0.0

    for st in strokes:
        raw_pts = st.get("points") or []
        scaled = [(float(p[0]) * inv_h, float(p[1]) * inv_h) for p in raw_pts if len(p) >= 2]
        if not scaled:
            continue
        resampled = _resample_polyline(scaled, step)
        last_idx = len(resampled) - 1
        for idx, (x, y) in enumerate(resampled):
            dx = 0.0 if not has_prev else (x - prev_x)
            dy = 0.0 if not has_prev else (y - prev_y)
            is_last = idx == last_idx
            feats.append([dx, dy, 0.0 if is_last else 1.0, 1.0 if is_last else 0.0])
            prev_x, prev_y, has_prev = x, y, True
            if len(feats) >= max_steps:
                return feats, max_steps

    valid_steps = len(feats)
    while len(feats) < max_steps:
        feats.append([0.0, 0.0, 0.0, 0.0])
    return feats, valid_steps


def ctc_greedy_decode(
    indices: Sequence[int],
    vocab_chars: Sequence[str],
    *,
    valid_frames: int | None = None,
) -> str:
    """Collapse consecutive duplicate indices and drop blank `0`."""
    limit = len(indices) if valid_frames is None else max(0, min(len(indices), valid_frames))
    out: list[str] = []
    prev = -1
    for i in range(limit):
        idx = int(indices[i])
        if idx != 0 and idx != prev and 1 <= idx <= len(vocab_chars):
            out.append(vocab_chars[idx - 1])
        prev = idx
    return "".join(out).strip()


def character_error_rate(pred: str, target: str) -> float:
    """Levenshtein edit distance normalized by `max(len(target), 1)`."""
    n, m = len(pred), len(target)
    if m == 0:
        return 0.0 if n == 0 else 1.0
    dp = list(range(m + 1))
    for i in range(1, n + 1):
        prev = dp[0]
        dp[0] = i
        for j in range(1, m + 1):
            cur = dp[j]
            cost = 0 if pred[i - 1] == target[j - 1] else 1
            dp[j] = min(dp[j] + 1, dp[j - 1] + 1, prev + cost)
            prev = cur
    return dp[m] / float(m)
