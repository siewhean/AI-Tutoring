"""Phase B handwriting dataset CLI: pull from iPad, validate/analyze, and export Phase C splits.

Usage:
  .venv/bin/python -I backend/tools/dataset_tools.py pull --device <udid> --out var/handwriting_dataset
  .venv/bin/python -I backend/tools/dataset_tools.py stats --dataset var/handwriting_dataset
  .venv/bin/python -I backend/tools/dataset_tools.py export --dataset var/handwriting_dataset --out var/export
"""
from __future__ import annotations

import argparse
import hashlib
import json
import math
import shutil
import subprocess
import sys
from collections import Counter
from pathlib import Path
from typing import Any

ROOT = Path(__file__).resolve().parents[2]
if str(ROOT) not in sys.path:
    sys.path.insert(0, str(ROOT))

from backend.app.algebra import AlgebraError, parse_equation  # noqa: E402

PNG_MAGIC = b"\x89PNG\r\n\x1a\n"


def _valid_strokes(strokes: object) -> bool:
    if not isinstance(strokes, list) or not strokes:
        return False
    for st in strokes:
        if not isinstance(st, dict):
            return False
        pts = st.get("points")
        if not isinstance(pts, list) or not pts:
            return False
        for pt in pts:
            if not isinstance(pt, list) or len(pt) < 3:
                return False
            for idx in range(3):
                val = pt[idx]
                if not isinstance(val, (int, float)) or not math.isfinite(float(val)):
                    return False
    return True


def load_and_validate(dataset_dir: Path) -> dict[str, Any]:
    """Load `samples.jsonl`, resolve supersede chains, and validate crops, strokes, and equations."""
    samples_path = dataset_dir / "samples.jsonl"
    if not samples_path.exists():
        return {"active": [], "superseded_count": 0, "invalid": [], "total_raw": 0}

    raw_records: list[dict[str, Any]] = []
    invalid: list[dict[str, str]] = []
    for line_no, raw_line in enumerate(samples_path.read_text(encoding="utf-8").splitlines(), 1):
        if not raw_line.strip():
            continue
        try:
            rec = json.loads(raw_line)
        except json.JSONDecodeError as e:
            invalid.append({"sample_id": f"line-{line_no}", "reason": f"bad_json: {e}"})
            continue
        if isinstance(rec, dict):
            raw_records.append(rec)

    superseded_ids = {
        str(r["supersedes_sample_id"])
        for r in raw_records
        if r.get("supersedes_sample_id")
    }

    active: list[dict[str, Any]] = []
    for rec in raw_records:
        sid = str(rec.get("sample_id", ""))
        if sid in superseded_ids:
            continue
        gt = rec.get("ground_truth")
        if not isinstance(gt, str) or not gt.strip():
            invalid.append({"sample_id": sid, "reason": "empty_ground_truth"})
            continue
        try:
            canonical = parse_equation(gt).text
        except AlgebraError as e:
            invalid.append({"sample_id": sid, "reason": f"unparseable_equation: {e.code}"})
            continue

        crop_rel = rec.get("crop_file")
        if not isinstance(crop_rel, str):
            invalid.append({"sample_id": sid, "reason": "missing_crop_file"})
            continue
        crop_path = (dataset_dir / crop_rel).resolve()
        if not crop_path.exists() or crop_path.read_bytes()[:8] != PNG_MAGIC:
            invalid.append({"sample_id": sid, "reason": "invalid_png"})
            continue

        if not _valid_strokes(rec.get("strokes")):
            invalid.append({"sample_id": sid, "reason": "invalid_strokes"})
            continue

        enriched = dict(rec)
        enriched["canonical"] = canonical
        active.append(enriched)

    return {
        "active": active,
        "superseded_count": len(superseded_ids),
        "invalid": invalid,
        "total_raw": len(raw_records),
    }


def compute_stats(dataset_dir: Path) -> dict[str, Any]:
    """Compute counts, Apple Vision accuracy metrics, vocabulary, and top OCR confusions."""
    loaded = load_and_validate(dataset_dir)
    active: list[dict[str, Any]] = loaded["active"]
    by_source = Counter(str(r.get("source", "unknown")) for r in active)
    char_freq: Counter[str] = Counter()
    confusions: Counter[tuple[str, str]] = Counter()

    pass0_total = 0
    pass0_exact = 0
    two_pass_total = 0
    two_pass_agreed = 0

    for r in active:
        gt = str(r["ground_truth"])
        canon = str(r["canonical"])
        char_freq.update(canon)
        p0 = r.get("ocr_pass0")
        p1 = r.get("ocr_pass1")
        if isinstance(p0, str) and p0.strip():
            pass0_total += 1
            if p0.strip() == gt:
                pass0_exact += 1
            else:
                confusions[(p0.strip(), gt)] += 1
        if isinstance(p0, str) and isinstance(p1, str) and p0.strip() and p1.strip():
            two_pass_total += 1
            if p0.replace(" ", "").lower() == p1.replace(" ", "").lower():
                two_pass_agreed += 1

    return {
        "total_raw": loaded["total_raw"],
        "active_count": len(active),
        "superseded_count": loaded["superseded_count"],
        "invalid_count": len(loaded["invalid"]),
        "invalid": loaded["invalid"],
        "by_source": dict(by_source),
        "pass0_exact_rate": round(pass0_exact / pass0_total, 4) if pass0_total else None,
        "two_pass_agreement_rate": round(two_pass_agreed / two_pass_total, 4) if two_pass_total else None,
        "vocab": sorted(char_freq.keys()),
        "char_freq": dict(char_freq),
        "top_confusions": [
            {"ocr_pass0": ocr, "ground_truth": gt, "count": n}
            for (ocr, gt), n in confusions.most_common(10)
        ],
    }


def _split_bucket(canonical: str, seed: int, val_ratio: float, test_ratio: float) -> str:
    digest = hashlib.sha256(f"{seed}:{canonical}".encode("utf-8")).digest()
    frac = int.from_bytes(digest[:8], "big") / float(1 << 64)
    if frac < test_ratio:
        return "test"
    if frac < test_ratio + val_ratio:
        return "val"
    return "train"


def export_dataset(
    dataset_dir: Path,
    out_dir: Path,
    *,
    val_ratio: float = 0.15,
    test_ratio: float = 0.15,
    seed: int = 42,
) -> dict[str, Any]:
    """Export grouped train/val/test JSONLs, vocab.json, self-contained crops/, and bench_manifest.json."""
    if val_ratio < 0 or test_ratio < 0 or val_ratio + test_ratio >= 1.0:
        raise ValueError("val_ratio + test_ratio must be in [0, 1)")

    loaded = load_and_validate(dataset_dir)
    active: list[dict[str, Any]] = loaded["active"]
    out_crops = out_dir / "crops"
    out_crops.mkdir(parents=True, exist_ok=True)

    splits: dict[str, list[dict[str, Any]]] = {"train": [], "val": [], "test": []}
    bench_manifest: list[dict[str, Any]] = []
    vocab_chars: set[str] = set()

    for rec in active:
        sid = str(rec["sample_id"])
        canon = str(rec["canonical"])
        gt = str(rec["ground_truth"])
        vocab_chars.update(canon)

        src_crop = (dataset_dir / str(rec["crop_file"])).resolve()
        dst_crop_rel = f"crops/{sid}.png"
        shutil.copy2(src_crop, out_dir / dst_crop_rel)

        bucket = _split_bucket(canon, seed, val_ratio, test_ratio)
        splits[bucket].append({
            "sample_id": sid,
            "ground_truth": gt,
            "canonical": canon,
            "source": rec.get("source"),
            "line_role": rec.get("line_role", "work"),
            "bounds": rec.get("bounds"),
            "strokes": rec["strokes"],
            "crop_file": dst_crop_rel,
        })
        bench_manifest.append({
            "name": sid,
            "image": dst_crop_rel,
            "labels": ["L1"],
            "expected": {"L1": gt},
        })

    for name, rows in splits.items():
        body = "".join(json.dumps(r, ensure_ascii=False) + "\n" for r in rows)
        (out_dir / f"{name}.jsonl").write_text(body, encoding="utf-8")

    (out_dir / "vocab.json").write_text(
        json.dumps({"chars": sorted(vocab_chars)}, indent=2, ensure_ascii=False) + "\n",
        encoding="utf-8",
    )
    (out_dir / "bench_manifest.json").write_text(
        json.dumps(bench_manifest, indent=2, ensure_ascii=False) + "\n",
        encoding="utf-8",
    )
    return {
        "train": len(splits["train"]),
        "val": len(splits["val"]),
        "test": len(splits["test"]),
        "vocab_size": len(vocab_chars),
        "invalid_skipped": len(loaded["invalid"]),
    }


def _print_stats(stats: dict[str, Any]) -> None:
    print("# Handwriting Dataset Stats\n")
    print(f"- Raw records: {stats['total_raw']}")
    print(f"- Active valid samples: {stats['active_count']}")
    print(f"- Superseded corrections: {stats['superseded_count']}")
    print(f"- Invalid records: {stats['invalid_count']}")
    print(f"- By source: {json.dumps(stats['by_source'])}")
    print(f"- Apple Vision pass-0 exact match rate: {stats['pass0_exact_rate']}")
    print(f"- Two-pass agreement rate: {stats['two_pass_agreement_rate']}")
    print(f"- Vocab ({len(stats['vocab'])}): {''.join(stats['vocab'])}")
    if stats["top_confusions"]:
        print("\n## Top OCR Confusions\n| Pass 0 | Ground Truth | Count |\n| --- | --- | --- |")
        for c in stats["top_confusions"]:
            print(f"| `{c['ocr_pass0']}` | `{c['ground_truth']}` | {c['count']} |")


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Phase B handwriting dataset tooling.")
    sub = parser.add_subparsers(dest="cmd", required=True)

    p_pull = sub.add_parser("pull", help="Pull Documents/handwriting_dataset from a paired iPad.")
    p_pull.add_argument("--device", required=True, help="iPad UDID")
    p_pull.add_argument("--out", required=True, type=Path, help="Local destination directory")
    p_pull.add_argument("--bundle-id", default="com.siewhean.ainotebook")

    p_stats = sub.add_parser("stats", help="Validate and summarize a local dataset.")
    p_stats.add_argument("--dataset", required=True, type=Path)

    p_export = sub.add_parser("export", help="Export grouped train/val/test splits + bench_manifest.json.")
    p_export.add_argument("--dataset", required=True, type=Path)
    p_export.add_argument("--out", required=True, type=Path)
    p_export.add_argument("--val-ratio", type=float, default=0.15)
    p_export.add_argument("--test-ratio", type=float, default=0.15)
    p_export.add_argument("--seed", type=int, default=42)

    args = parser.parse_args(argv)
    if args.cmd == "pull":
        args.out.parent.mkdir(parents=True, exist_ok=True)
        subprocess.run(
            [
                "xcrun",
                "devicectl",
                "device",
                "copy",
                "from",
                "--device",
                args.device,
                "--domain-type",
                "appDataContainer",
                "--domain-identifier",
                args.bundle_id,
                "--source",
                "Documents/handwriting_dataset",
                "--destination",
                str(args.out),
            ],
            check=True,
        )
        _print_stats(compute_stats(args.out))
        return 0

    if args.cmd == "stats":
        _print_stats(compute_stats(args.dataset))
        return 0

    summary = export_dataset(
        args.dataset,
        args.out,
        val_ratio=args.val_ratio,
        test_ratio=args.test_ratio,
        seed=args.seed,
    )
    print(json.dumps(summary, indent=2))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
