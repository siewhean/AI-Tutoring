"""Tests for Phase C ML features, CTC decoding, synthetic stroke generator, Colab notebook, and deploy CLI."""
import json
from pathlib import Path

import pytest

from backend.app.algebra import parse_equation
from backend.tools.deploy_coreml_model import validate_vocab
from ml.features import (
    DEFAULT_VOCAB,
    MAX_STEPS,
    STEP_NORM,
    character_error_rate,
    ctc_greedy_decode,
    extract_stroke_features,
)
from ml.synth_data import generate_synthetic_dataset

ROOT = Path(__file__).resolve().parents[2]


def test_extract_stroke_features_shape_and_pen_flags():
    strokes = [
        {"width": 2.5, "points": [[0.0, 0.0, 0, 0.5], [30.0, 0.0, 20, 0.5]]},
        {"width": 2.5, "points": [[40.0, 0.0, 40, 0.5], [40.0, 10.0, 60, 0.5]]},
    ]
    feats, valid = extract_stroke_features(strokes, height=20.0)
    assert len(feats) == MAX_STEPS
    assert all(len(row) == 4 for row in feats)
    assert 4 <= valid < MAX_STEPS
    # First point starts with dx=0, dy=0, pen_down=1.0, pen_up=0.0
    assert feats[0] == [0.0, 0.0, 1.0, 0.0]
    # All padded steps are zero
    assert all(row == [0.0, 0.0, 0.0, 0.0] for row in feats[valid:])
    # Exactly 2 strokes -> exactly 2 pen_up == 1.0 flags
    assert sum(1 for row in feats[:valid] if row[3] == 1.0) == 2


def test_extract_stroke_features_truncates_at_max_steps():
    long_stroke = {"points": [[float(i * 10), 0.0, i, 0.5] for i in range(400)]}
    feats, valid = extract_stroke_features([long_stroke], height=10.0)
    assert len(feats) == MAX_STEPS
    assert valid == MAX_STEPS


def test_ctc_greedy_decode_and_cer():
    vocab = DEFAULT_VOCAB
    # index 1=' ', 17='0'..'25'='9', 26='='? Use dynamic lookup so it never hardcodes offsets.
    i3 = vocab.index("3") + 1
    ix = vocab.index("x") + 1
    ieq = vocab.index("=") + 1
    i5 = vocab.index("5") + 1
    seq = [i3, i3, 0, ix, ieq, 0, i5, i5, 0, i5]  # last i5 is past valid_frames
    assert ctc_greedy_decode(seq, vocab, valid_frames=8) == "3x=5"
    assert character_error_rate("3x=5", "3x=5") == 0.0
    assert character_error_rate("3x=4", "3x=5") == pytest.approx(0.25)
    assert character_error_rate("", "ab") == 1.0


def test_generate_synthetic_dataset_is_algebra_valid(tmp_path: Path):
    out = tmp_path / "synth"
    summary = generate_synthetic_dataset(40, out, seed=123)
    assert summary["count"] == 40
    lines = (out / "samples.jsonl").read_text(encoding="utf-8").splitlines()
    assert len(lines) == 40
    for line in lines:
        rec = json.loads(line)
        assert rec["source"] == "synthetic"
        assert parse_equation(rec["ground_truth"]).text == rec["canonical"]
        assert rec["strokes"]
        feats, valid = extract_stroke_features(rec["strokes"], rec["bounds"]["height"])
        assert len(feats) == MAX_STEPS and valid > 0

    vocab_doc = json.loads((out / "vocab.json").read_text(encoding="utf-8"))
    assert vocab_doc["chars"] == DEFAULT_VOCAB


def test_colab_notebook_and_deploy_vocab_validation(tmp_path: Path):
    nb = json.loads((ROOT / "ml" / "colab_train.ipynb").read_text(encoding="utf-8"))
    assert nb["nbformat"] == 4 and len(nb["cells"]) >= 4

    good_vocab = tmp_path / "vocab.json"
    good_vocab.write_text(json.dumps({
        "chars": DEFAULT_VOCAB,
        "max_steps": MAX_STEPS,
        "step_norm": STEP_NORM,
        "downsample": 4,
    }))
    assert validate_vocab(good_vocab)["max_steps"] == MAX_STEPS

    bad_vocab = tmp_path / "bad_vocab.json"
    bad_vocab.write_text(json.dumps({"chars": [], "max_steps": 256, "step_norm": 0.15, "downsample": 4}))
    with pytest.raises(ValueError):
        validate_vocab(bad_vocab)
