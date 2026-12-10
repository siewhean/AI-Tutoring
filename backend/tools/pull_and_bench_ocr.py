"""Pull recorded Phase B OCR samples from a connected iPad and benchmark Vision accuracy (A02).

Usage:
  .venv/bin/python -I backend/tools/pull_and_bench_ocr.py --pull
  .venv/bin/python -I backend/tools/pull_and_bench_ocr.py --dataset-dir var/ocr_dataset \\
    --emit-manifest var/ocr_dataset/manifest.json
"""
from __future__ import annotations

import argparse
from collections import Counter
import json
import subprocess
import sys
from pathlib import Path
from typing import Any

ROOT = Path(__file__).resolve().parents[2]
if str(ROOT) not in sys.path:
    sys.path.insert(0, str(ROOT))

from backend.app.algebra import parse_equation  # noqa: E402

DEFAULT_DEVICE = "00008103-000A50590A6A201E"
DEFAULT_BUNDLE_ID = "com.siewhean.ainotebook"


def _canonical_eq(text: str | None) -> str | None:
    if text is None or not str(text).strip():
        return None
    try:
        return parse_equation(str(text)).text
    except Exception:
        return None


def pull_from_ipad(
    dataset_dir: Path,
    *,
    device: str = DEFAULT_DEVICE,
    bundle_id: str = DEFAULT_BUNDLE_ID,
) -> bool:
    """Copy Documents/handwriting_dataset from a connected iPad into dataset_dir.

    Returns True if files were copied, False if Documents/handwriting_dataset does not exist yet
    on the device. Raises RuntimeError on unexpected devicectl errors.
    """
    dataset_dir.mkdir(parents=True, exist_ok=True)
    cmd = [
        "xcrun",
        "devicectl",
        "device",
        "copy",
        "from",
        "--device",
        device,
        "--domain-type",
        "appDataContainer",
        "--domain-identifier",
        bundle_id,
        "--source",
        "Documents/handwriting_dataset",
        "--destination",
        str(dataset_dir),
    ]
    proc = subprocess.run(cmd, capture_output=True, text=True, check=False)
    if proc.returncode == 0:
        return True
    combined = f"{proc.stdout}\n{proc.stderr}"
    if (
        "No such file" in combined
        or "doesn't exist" in combined
        or "not found" in combined.lower()
        or "Failed to retrieve the file node" in combined
    ):
        return False
    raise RuntimeError(f"devicectl copy failed (exit {proc.returncode}): {combined.strip()}")


def load_samples(dataset_dir: Path) -> list[dict[str, Any]]:
    """Read samples.jsonl, skipping torn lines and deduplicating superseded sample_ids."""
    samples_path = dataset_dir / "samples.jsonl"
    if not samples_path.exists():
        return []
    raw_records: list[dict[str, Any]] = []
    for line in samples_path.read_text(encoding="utf-8").splitlines():
        if not line.strip():
            continue
        try:
            obj = json.loads(line)
        except json.JSONDecodeError:
            continue
        if isinstance(obj, dict) and obj.get("sample_id"):
            raw_records.append(obj)

    superseded = {
        str(rec["supersedes_sample_id"])
        for rec in raw_records
        if rec.get("supersedes_sample_id")
    }
    return [rec for rec in raw_records if str(rec["sample_id"]) not in superseded]


def evaluate_recorded_samples(samples: list[dict[str, Any]]) -> dict[str, Any]:
    """Score two-pass on-device OCR readings against recorded ground_truth."""
    by_source: Counter[str] = Counter()
    confusions: Counter[tuple[str, str]] = Counter()
    exact_agreed = 0
    clarify = 0
    wrong_agreed = 0

    for rec in samples:
        by_source[str(rec.get("source") or "unknown")] += 1
        gt_raw = str(rec.get("ground_truth") or "")
        gt = _canonical_eq(gt_raw)
        p0_raw = rec.get("ocr_pass0")
        p1_raw = rec.get("ocr_pass1")
        p0 = _canonical_eq(p0_raw)
        p1 = _canonical_eq(p1_raw)

        if p0 is not None and p1 is not None and p0 == p1:
            if gt is not None and p0 == gt:
                exact_agreed += 1
            else:
                wrong_agreed += 1
        else:
            clarify += 1

        for raw_reading, canon_reading in ((p0_raw, p0), (p1_raw, p1)):
            if raw_reading is None:
                continue
            if gt is not None and canon_reading == gt:
                continue
            reading_str = str(raw_reading).strip()
            if reading_str and reading_str != gt_raw.strip():
                confusions[(reading_str, gt_raw.strip())] += 1

    total = len(samples)
    return {
        "total": total,
        "exact_agreed": exact_agreed,
        "clarify": clarify,
        "wrong_agreed": wrong_agreed,
        "clarify_rate": round(clarify / total, 4) if total else 0.0,
        "wrong_rate": round(wrong_agreed / total, 4) if total else 0.0,
        "by_source": dict(sorted(by_source.items())),
        "top_confusions": [
            {"ocr": ocr, "ground_truth": gt, "count": count}
            for (ocr, gt), count in confusions.most_common(10)
        ],
    }


def write_bench_manifest(samples: list[dict[str, Any]], dataset_dir: Path, out_path: Path) -> int:
    """Write a bench_vision.py-compatible manifest for samples with existing crop PNGs."""
    entries: list[dict[str, Any]] = []
    out_dir = out_path.parent.resolve()
    for rec in samples:
        crop_rel = rec.get("crop_file")
        gt = str(rec.get("ground_truth") or "").strip()
        if not crop_rel or not gt:
            continue
        crop_abs = (dataset_dir / str(crop_rel)).resolve()
        if not crop_abs.exists():
            continue
        try:
            rel_to_manifest = crop_abs.relative_to(out_dir).as_posix()
        except ValueError:
            rel_to_manifest = str(crop_abs)
        entries.append({
            "name": str(rec["sample_id"]),
            "image": rel_to_manifest,
            "labels": ["L1"],
            "expected": {"L1": gt},
        })
    out_path.parent.mkdir(parents=True, exist_ok=True)
    out_path.write_text(json.dumps(entries, indent=2) + "\n", encoding="utf-8")
    return len(entries)


def format_report(summary: dict[str, Any]) -> str:
    lines = [
        "# On-Device OCR Dataset Report (A02)",
        "",
        "| Total | Exact agreed | Clarify | Wrong agreed | Clarify rate | Wrong rate |",
        "| --- | --- | --- | --- | --- | --- |",
        (
            f"| {summary['total']} | {summary['exact_agreed']} | {summary['clarify']} | "
            f"{summary['wrong_agreed']} | {summary['clarify_rate']:.1%} | {summary['wrong_rate']:.1%} |"
        ),
    ]
    if summary["by_source"]:
        lines.extend(["", "## Samples by Source", ""])
        for src, count in summary["by_source"].items():
            lines.append(f"- `{src}`: {count}")
    if summary["top_confusions"]:
        lines.extend([
            "",
            "## Top OCR Confusions",
            "",
            "| OCR Reading | Ground Truth | Count |",
            "| --- | --- | --- |",
        ])
        for c in summary["top_confusions"]:
            lines.append(f"| `{c['ocr']}` | `{c['ground_truth']}` | {c['count']} |")
    return "\n".join(lines)


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Pull and benchmark recorded iPad OCR samples.")
    parser.add_argument("--dataset-dir", type=Path, default=ROOT / "var/ocr_dataset")
    parser.add_argument("--pull", action="store_true", help="Copy Documents/ocr_dataset from connected iPad first.")
    parser.add_argument("--device", default=DEFAULT_DEVICE)
    parser.add_argument("--bundle-id", default=DEFAULT_BUNDLE_ID)
    parser.add_argument("--emit-manifest", type=Path, default=None, help="Optional bench_vision.py manifest path.")
    args = parser.parse_args(argv)

    if args.pull:
        pulled = pull_from_ipad(args.dataset_dir, device=args.device, bundle_id=args.bundle_id)
        if not pulled:
            print(
                f"No Documents/handwriting_dataset found yet on device {args.device} "
                "(enable 'Record OCR Samples' in More)."
            )

    samples = load_samples(args.dataset_dir)
    summary = evaluate_recorded_samples(samples)
    print(format_report(summary))

    if args.emit_manifest is not None:
        written = write_bench_manifest(samples, args.dataset_dir, args.emit_manifest)
        print(f"\nWrote {written} manifest entries to {args.emit_manifest}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
