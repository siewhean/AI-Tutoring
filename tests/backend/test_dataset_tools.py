"""Tests for Phase B handwriting dataset validation, stats, and grouped split export."""
import json
from pathlib import Path

from backend.tools.dataset_tools import PNG_MAGIC, compute_stats, export_dataset, load_and_validate


def _write_png(path: Path) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(PNG_MAGIC + b"\x00\x00\x00\x0dIHDR")


def _sample(sid: str, gt: str, *, source: str = "ocr_agreed", pass0: str | None = None,
            pass1: str | None = None, supersedes: str | None = None) -> dict:
    return {
        "schema_version": "1.0",
        "sample_id": sid,
        "recorded_at": "2026-12-09T12:00:00Z",
        "source": source,
        "line_role": "work",
        "ground_truth": gt,
        "ocr_pass0": pass0 if pass0 is not None else gt,
        "ocr_pass1": pass1 if pass1 is not None else gt,
        "supersedes_sample_id": supersedes,
        "crop_file": f"crops/{sid}.png",
        "bounds": {"width": 120.0, "height": 30.0},
        "strokes": [{"width": 2.5, "points": [[0.0, 0.0, 0, 0.5], [40.0, 4.0, 20, 0.7]]}],
    }


def test_load_validate_supersedes_and_stats(tmp_path: Path):
    ds = tmp_path / "ds"
    ds.mkdir()
    for sid in ("hs-1", "hs-2", "hs-3", "hs-4"):
        _write_png(ds / "crops" / f"{sid}.png")
    (ds / "crops" / "hs-bad.png").write_bytes(b"NOTAPNG!")

    records = [
        _sample("hs-1", "3x + 7 = 22", source="clarify_confirmed", pass0="3x + 1 = 22", pass1="3x + 7 = 22"),
        _sample("hs-2", "3x + 7 = 23", source="clarify_corrected", pass0="3x + 1 = 22", pass1="3x + 1 = 22",
                supersedes="hs-1"),
        _sample("hs-3", "3x = 15", source="ocr_agreed", pass0="3x = 15", pass1="3x = 15"),
        # Unparseable equation -> invalid
        _sample("hs-4", "x*** = ?", source="clarify_confirmed"),
        # Corrupt PNG -> invalid
        {**_sample("hs-5", "x = 5"), "crop_file": "crops/hs-bad.png"},
    ]
    (ds / "samples.jsonl").write_text("".join(json.dumps(r) + "\n" for r in records), encoding="utf-8")

    loaded = load_and_validate(ds)
    assert loaded["superseded_count"] == 1
    assert [r["sample_id"] for r in loaded["active"]] == ["hs-2", "hs-3"]
    assert len(loaded["invalid"]) == 2

    stats = compute_stats(ds)
    assert stats["active_count"] == 2
    assert stats["pass0_exact_rate"] == 0.5
    assert stats["two_pass_agreement_rate"] == 1.0
    assert stats["top_confusions"] == [{"ocr_pass0": "3x + 1 = 22", "ground_truth": "3x + 7 = 23", "count": 1}]


def test_export_groups_by_canonical_equation_and_writes_bench_manifest(tmp_path: Path):
    ds = tmp_path / "ds"
    ds.mkdir()
    equations = [
        ("hs-a1", "3x + 7 = 22"),
        ("hs-a2", "3x+7=22"),   # same canonical equation as hs-a1 -> must land in same split
        ("hs-b1", "2y + 4 = 12"),
        ("hs-c1", "5m + 1 = 26"),
        ("hs-d1", "4k + 3 = 19"),
        ("hs-e1", "6n + 2 = 20"),
        ("hs-f1", "7p + 5 = 33"),
    ]
    rows = []
    for sid, eq in equations:
        _write_png(ds / "crops" / f"{sid}.png")
        rows.append(_sample(sid, eq))
    (ds / "samples.jsonl").write_text("".join(json.dumps(r) + "\n" for r in rows), encoding="utf-8")

    out = tmp_path / "export"
    summary = export_dataset(ds, out, val_ratio=0.2, test_ratio=0.2, seed=7)
    assert summary["train"] + summary["val"] + summary["test"] == len(equations)

    split_canonicals: dict[str, set[str]] = {}
    for split_name in ("train", "val", "test"):
        split_rows = [
            json.loads(line)
            for line in (out / f"{split_name}.jsonl").read_text(encoding="utf-8").splitlines()
            if line.strip()
        ]
        split_canonicals[split_name] = {r["canonical"] for r in split_rows}
        for r in split_rows:
            assert (out / r["crop_file"]).exists()

    # Zero canonical equation leakage across splits.
    assert split_canonicals["train"].isdisjoint(split_canonicals["val"])
    assert split_canonicals["train"].isdisjoint(split_canonicals["test"])
    assert split_canonicals["val"].isdisjoint(split_canonicals["test"])

    vocab = json.loads((out / "vocab.json").read_text(encoding="utf-8"))["chars"]
    assert "=" in vocab and "+" in vocab and "x" in vocab

    # bench_manifest.json matches bench_vision.py manifest format.
    manifest = json.loads((out / "bench_manifest.json").read_text(encoding="utf-8"))
    assert len(manifest) == len(equations)
    for item in manifest:
        assert item["labels"] == ["L1"]
        assert "L1" in item["expected"]
        assert (out / item["image"]).read_bytes().startswith(PNG_MAGIC)
