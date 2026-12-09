from __future__ import annotations

from ml.train_math_ocr import mix_rows


def test_mix_rows_oversamples_real_and_preserves_synthetic() -> None:
    real = [{"id": "r1"}, {"id": "r2"}]
    synth = [{"id": "s1"}, {"id": "s2"}, {"id": "s3"}]
    mixed = mix_rows(real, synth, real_repeat=3)
    assert len(mixed) == 2 * 3 + 3
    assert mixed[:6] == real * 3
    assert mixed[6:] == synth
    assert mix_rows([], synth, real_repeat=20) == synth
