"""Benchmark a VisionProvider on a manifest of labelled handwriting crops.

Manifest format (JSON list):
  [
    {
      "name": "sample_1",
      "image": "crops/sample_1.png",
      "labels": ["L1", "L2"],
      "expected": {"L1": "3x + 7 = 22", "L2": "3x = 15"}
    }
  ]

Usage:
  python3 -I backend/tools/bench_vision.py --manifest path/to/cases.json \\
    --url http://127.0.0.1:11434/v1 --model qwen2.5vl:7b
"""
from __future__ import annotations

import argparse
import json
import os
import statistics
import sys
import time
from pathlib import Path
from typing import Any

ROOT = Path(__file__).resolve().parents[2]
if str(ROOT) not in sys.path:
    sys.path.insert(0, str(ROOT))

from backend.app.algebra import parse_equation  # noqa: E402
from backend.app.perception import OpenAICompatVisionProvider, ProviderUnavailable, VisionProvider, read_twice  # noqa: E402


def _percentile(values: list[float], pct: float) -> float:
    if not values:
        return 0.0
    ordered = sorted(values)
    idx = min(len(ordered) - 1, max(0, int(round((pct / 100.0) * (len(ordered) - 1)))))
    return ordered[idx]


def evaluate_cases(provider: VisionProvider, cases: list[dict[str, Any]], *, timeout_s: float = 20.0) -> dict[str, Any]:
    """Run read_twice on each case and classify into exact_agreed, clarify, wrong_agreed, or error."""
    exact_agreed = 0
    clarify = 0
    wrong_agreed = 0
    errors = 0
    latencies_ms: list[float] = []
    details: list[dict[str, Any]] = []

    for case in cases:
        name = str(case["name"])
        labels = list(case["labels"])
        expected = {k: parse_equation(v).text for k, v in dict(case["expected"]).items()}
        started = time.perf_counter()
        try:
            readings = read_twice(provider, bytes(case["image_bytes"]), labels, timeout_s=timeout_s)
        except ProviderUnavailable as e:
            ms = (time.perf_counter() - started) * 1000.0
            latencies_ms.append(ms)
            errors += 1
            details.append({"name": name, "outcome": "error", "ms": round(ms, 1), "detail": str(e)})
            continue
        ms = (time.perf_counter() - started) * 1000.0
        latencies_ms.append(ms)

        has_wrong = False
        has_clarify = False
        for r in readings:
            if r.text is None:
                has_clarify = True
            elif r.text != expected.get(r.label):
                has_wrong = True

        if has_wrong:
            wrong_agreed += 1
            outcome = "wrong_agreed"
        elif has_clarify:
            clarify += 1
            outcome = "clarify"
        else:
            exact_agreed += 1
            outcome = "exact_agreed"
        details.append({"name": name, "outcome": outcome, "ms": round(ms, 1)})

    return {
        "model": provider.model_version,
        "total": len(cases),
        "exact_agreed": exact_agreed,
        "clarify": clarify,
        "wrong_agreed": wrong_agreed,
        "errors": errors,
        "median_ms": round(statistics.median(latencies_ms), 1) if latencies_ms else 0.0,
        "p95_ms": round(_percentile(latencies_ms, 95.0), 1),
        "details": details,
    }


def _load_manifest(manifest_path: Path) -> list[dict[str, Any]]:
    raw = json.loads(manifest_path.read_text(encoding="utf-8"))
    base = manifest_path.parent
    cases = []
    for item in raw:
        img_path = (base / item["image"]).resolve()
        cases.append({
            "name": item["name"],
            "image_bytes": img_path.read_bytes(),
            "labels": list(item["labels"]),
            "expected": dict(item["expected"]),
        })
    return cases


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Benchmark a VisionProvider on labelled handwriting crops.")
    parser.add_argument("--manifest", required=True, type=Path, help="Path to JSON manifest of crop cases.")
    parser.add_argument("--url", default=os.environ.get("TUTOR_VISION_URL", "http://127.0.0.1:11434/v1"))
    parser.add_argument("--model", default=os.environ.get("TUTOR_VISION_MODEL", "qwen2.5vl:7b"))
    parser.add_argument("--model-b", default=os.environ.get("TUTOR_VISION_MODEL_B") or None)
    parser.add_argument("--api-key", default=os.environ.get("TUTOR_VISION_API_KEY") or None)
    parser.add_argument("--timeout", type=float, default=20.0)
    args = parser.parse_args(argv)

    provider = OpenAICompatVisionProvider(
        args.url,
        args.model,
        second_model=args.model_b,
        api_key=args.api_key,
    )
    summary = evaluate_cases(provider, _load_manifest(args.manifest), timeout_s=args.timeout)
    print(f"# Vision benchmark ({summary['model']})\n")
    print("| Total | Exact agreed | Clarify | Wrong agreed | Errors | Median ms | P95 ms |")
    print("| --- | --- | --- | --- | --- | --- | --- |")
    print(
        f"| {summary['total']} | {summary['exact_agreed']} | {summary['clarify']} | "
        f"{summary['wrong_agreed']} | {summary['errors']} | {summary['median_ms']} | {summary['p95_ms']} |"
    )
    return 0 if summary["errors"] == 0 else 1


if __name__ == "__main__":
    raise SystemExit(main())
