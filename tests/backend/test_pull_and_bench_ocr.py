from __future__ import annotations

import json
from pathlib import Path

from backend.tools.bench_vision import _load_manifest
from backend.tools.pull_and_bench_ocr import (
    evaluate_recorded_samples,
    format_report,
    load_samples,
    main,
    write_bench_manifest,
)


def test_empty_dataset_handles_missing_file_cleanly(tmp_path: Path) -> None:
    samples = load_samples(tmp_path)
    assert samples == []
    summary = evaluate_recorded_samples(samples)
    assert summary["total"] == 0
    assert summary["exact_agreed"] == 0
    assert summary["clarify"] == 0
    assert summary["wrong_agreed"] == 0
    assert "Total | Exact agreed" in format_report(summary)
    assert main(["--dataset-dir", str(tmp_path)]) == 0


def test_dedup_scoring_confusions_and_manifest_generation(tmp_path: Path) -> None:
    crops_dir = tmp_path / "crops"
    crops_dir.mkdir()
    png_stub = b"\x89PNG\r\n\x1a\n"
    for sid in ("s1", "s2", "s3", "s4"):
        (crops_dir / f"{sid}.png").write_bytes(png_stub)

    records = [
        # s1 is superseded by s2 (clarify_corrected), so only s2 should be scored.
        {
            "sample_id": "s1",
            "source": "ocr_agreed",
            "ground_truth": "3x = 15",
            "ocr_pass0": "3x = 15",
            "ocr_pass1": "3x = 15",
            "crop_file": "crops/s1.png",
        },
        {
            "sample_id": "s2",
            "source": "clarify_corrected",
            "supersedes_sample_id": "s1",
            "ground_truth": "3x = 18",
            "ocr_pass0": "3x = 15",
            "ocr_pass1": "3x = 16",
            "crop_file": "crops/s2.png",
        },
        # s3: exact_agreed (Unicode minus vs ASCII minus normalizes identically)
        {
            "sample_id": "s3",
            "source": "ocr_agreed",
            "ground_truth": "2y - 4 = 10",
            "ocr_pass0": "2y − 4 = 10",
            "ocr_pass1": "2y - 4 = 10",
            "crop_file": "crops/s3.png",
        },
        # s4: dangerous wrong_agreed (both passes agree on wrong number)
        {
            "sample_id": "s4",
            "source": "clarify_confirmed",
            "ground_truth": "5k = 35",
            "ocr_pass0": "5k = 36",
            "ocr_pass1": "5k = 36",
            "crop_file": "crops/s4.png",
        },
    ]
    jsonl = "\n".join(json.dumps(r) for r in records) + '\n{"torn":'
    (tmp_path / "samples.jsonl").write_text(jsonl, encoding="utf-8")

    samples = load_samples(tmp_path)
    assert [s["sample_id"] for s in samples] == ["s2", "s3", "s4"]

    summary = evaluate_recorded_samples(samples)
    assert summary["total"] == 3
    assert summary["exact_agreed"] == 1
    assert summary["clarify"] == 1
    assert summary["wrong_agreed"] == 1
    assert summary["by_source"] == {"clarify_confirmed": 1, "clarify_corrected": 1, "ocr_agreed": 1}
    assert any(c["ocr"] == "5k = 36" and c["ground_truth"] == "5k = 35" for c in summary["top_confusions"])

    manifest_path = tmp_path / "manifest.json"
    count = write_bench_manifest(samples, tmp_path, manifest_path)
    assert count == 3
    loaded = _load_manifest(manifest_path)
    assert len(loaded) == 3
    assert loaded[0]["expected"] == {"L1": "3x = 18"}
