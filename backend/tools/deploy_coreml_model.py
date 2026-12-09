"""Compile a CoreML `.mlpackage` (if needed), validate `vocab.json`, and deploy to an iPad.

Usage:
  .venv/bin/python -I backend/tools/deploy_coreml_model.py \\
    --model var/math_ocr_coreml/MathLineOCR.mlpackage \\
    --vocab var/math_ocr_coreml/vocab.json \\
    --device 00008103-000A50590A6A201E
"""
from __future__ import annotations

import argparse
import json
import subprocess
import tempfile
from pathlib import Path
from typing import Any


def validate_vocab(vocab_path: Path) -> dict[str, Any]:
    """Validate `vocab.json` matches the Swift CoreMLMathOcr contract."""
    doc = json.loads(vocab_path.read_text(encoding="utf-8"))
    if not isinstance(doc, dict):
        raise ValueError("vocab.json must be a JSON object")
    chars = doc.get("chars")
    if not isinstance(chars, list) or not chars or not all(isinstance(c, str) and len(c) == 1 for c in chars):
        raise ValueError("vocab.json 'chars' must be a non-empty list of single-character strings")
    for key in ("max_steps", "downsample"):
        val = doc.get(key)
        if not isinstance(val, int) or val <= 0:
            raise ValueError(f"vocab.json '{key}' must be a positive int")
    step_norm = doc.get("step_norm")
    if not isinstance(step_norm, (int, float)) or float(step_norm) <= 0:
        raise ValueError("vocab.json 'step_norm' must be a positive number")
    return doc


def compile_model(model_path: Path, out_dir: Path) -> Path:
    """Compile `.mlpackage` / `.mlmodel` into `.mlmodelc` via Xcode's `coremlcompiler`."""
    if model_path.suffix == ".mlmodelc" and model_path.is_dir():
        return model_path
    out_dir.mkdir(parents=True, exist_ok=True)
    subprocess.run(
        ["xcrun", "coremlcompiler", "compile", str(model_path), str(out_dir)],
        check=True,
    )
    compiled = out_dir / f"{model_path.stem}.mlmodelc"
    if not compiled.exists():
        candidates = list(out_dir.glob("*.mlmodelc"))
        if not candidates:
            raise FileNotFoundError(f"coremlcompiler produced no .mlmodelc in {out_dir}")
        compiled = candidates[0]
    return compiled


def deploy_to_device(compiled_dir: Path, vocab_path: Path, device_udid: str, bundle_id: str) -> None:
    """Copy `MathLineOCR.mlmodelc` and `vocab.json` into `Documents/models/` on the iPad."""
    for src, dst in (
        (compiled_dir, "Documents/models/MathLineOCR.mlmodelc"),
        (vocab_path, "Documents/models/vocab.json"),
    ):
        subprocess.run(
            [
                "xcrun",
                "devicectl",
                "device",
                "copy",
                "to",
                "--device",
                device_udid,
                "--domain-type",
                "appDataContainer",
                "--domain-identifier",
                bundle_id,
                "--source",
                str(src),
                "--destination",
                dst,
            ],
            check=True,
        )


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Compile and deploy Phase C CoreML Math OCR model to iPad.")
    parser.add_argument("--model", required=True, type=Path, help="Path to MathLineOCR.mlpackage or .mlmodelc")
    parser.add_argument("--vocab", required=True, type=Path, help="Path to vocab.json")
    parser.add_argument("--device", required=True, help="Target iPad UDID")
    parser.add_argument("--bundle-id", default="com.siewhean.ainotebook")
    args = parser.parse_args(argv)

    validate_vocab(args.vocab)
    with tempfile.TemporaryDirectory(prefix="coreml_build_") as tmp:
        compiled = compile_model(args.model, Path(tmp))
        deploy_to_device(compiled, args.vocab, args.device, args.bundle_id)
    print(f"Deployed {args.model.name} + {args.vocab.name} to {args.device} ({args.bundle_id})")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
