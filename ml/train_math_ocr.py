"""Train MathStrokeCTCNet (PyTorch) and export `MathLineOCR.mlpackage` (CoreML FP16, iOS 16+).

Designed for Google Colab's free T4 GPU (`ml/colab_train.ipynb`), with zero local ML
dependencies required on the Mac when running unit tests or the tutoring server.

Usage (in Colab):
  python ml/train_math_ocr.py --synth 12000 --epochs 25 --out runs/math_ocr
  python ml/train_math_ocr.py --dataset export/ --synth 8000 --epochs 30 --out runs/math_ocr
"""
from __future__ import annotations

import argparse
import json
import random
import sys
from pathlib import Path
from typing import Any

ROOT = Path(__file__).resolve().parents[1]
if str(ROOT) not in sys.path:
    sys.path.insert(0, str(ROOT))

from ml.features import (  # noqa: E402
    DEFAULT_VOCAB,
    DOWNSAMPLE,
    MAX_STEPS,
    STEP_NORM,
    character_error_rate,
    ctc_greedy_decode,
    extract_stroke_features,
)
from ml.synth_data import generate_synthetic_dataset  # noqa: E402


def _require_ml():
    try:
        import coremltools as ct
        import torch
        import torch.nn as nn
        from torch.utils.data import DataLoader, Dataset
        return torch, nn, DataLoader, Dataset, ct
    except ImportError as e:
        raise SystemExit(
            f"Missing ML dependency ({e.name}). Train on Google Colab's free T4 GPU using "
            "ml/colab_train.ipynb instead of installing PyTorch/CoreML locally."
        ) from e


def _load_jsonl(path: Path) -> list[dict[str, Any]]:
    if not path.exists():
        return []
    return [json.loads(line) for line in path.read_text(encoding="utf-8").splitlines() if line.strip()]


def _encode_text(text: str, char_to_idx: dict[str, int]) -> list[int]:
    return [char_to_idx[c] for c in text if c in char_to_idx]


def mix_rows(
    real_train: list[dict[str, Any]],
    synth_train: list[dict[str, Any]],
    *,
    real_repeat: int = 1,
) -> list[dict[str, Any]]:
    """Combine real Phase B samples (oversampled by `real_repeat`) with synthetic rows."""
    repeat = max(1, int(real_repeat))
    out: list[dict[str, Any]] = []
    if real_train:
        out.extend(real_train * repeat)
    out.extend(synth_train)
    return out


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Train online-stroke CTC math recognizer & export CoreML.")
    parser.add_argument("--dataset", type=Path, default=None, help="Phase B exported dir (train.jsonl/val.jsonl/test.jsonl)")
    parser.add_argument("--synth", type=int, default=8000, help="Number of synthetic samples to mix into training")
    parser.add_argument("--real-repeat", type=int, default=20, help="Repeat real Phase B training rows this many times when mixing with synthetic data")
    parser.add_argument("--epochs", type=int, default=25)
    parser.add_argument("--batch-size", type=int, default=64)
    parser.add_argument("--lr", type=float, default=1.5e-3)
    parser.add_argument("--seed", type=int, default=42)
    parser.add_argument("--out", type=Path, required=True)
    args = parser.parse_args(argv)

    torch, nn, DataLoader, Dataset, ct = _require_ml()
    torch.manual_seed(args.seed)
    random.seed(args.seed)

    args.out.mkdir(parents=True, exist_ok=True)
    vocab = list(DEFAULT_VOCAB)
    if args.dataset and (args.dataset / "vocab.json").exists():
        ds_vocab = json.loads((args.dataset / "vocab.json").read_text(encoding="utf-8"))["chars"]
        vocab = sorted(set(vocab) | set(ds_vocab))
    char_to_idx = {ch: i + 1 for i, ch in enumerate(vocab)}

    real_train: list[dict[str, Any]] = []
    val_rows: list[dict[str, Any]] = []
    test_rows: list[dict[str, Any]] = []
    if args.dataset:
        real_train.extend(_load_jsonl(args.dataset / "train.jsonl"))
        val_rows.extend(_load_jsonl(args.dataset / "val.jsonl"))
        test_rows.extend(_load_jsonl(args.dataset / "test.jsonl"))

    synth_train: list[dict[str, Any]] = []
    if args.synth > 0:
        synth_dir = args.out / "synth_tmp"
        generate_synthetic_dataset(args.synth, synth_dir, seed=args.seed)
        synth_rows = _load_jsonl(synth_dir / "samples.jsonl")
        if not val_rows:
            n_val = max(100, int(0.1 * len(synth_rows)))
            n_test = max(100, int(0.1 * len(synth_rows)))
            val_rows = synth_rows[:n_val]
            test_rows = synth_rows[n_val : n_val + n_test]
            synth_train = synth_rows[n_val + n_test :]
        else:
            synth_train = synth_rows
    train_rows = mix_rows(real_train, synth_train, real_repeat=args.real_repeat)

    class StrokeDataset(Dataset):
        def __init__(self, rows: list[dict[str, Any]]):
            self.items: list[tuple[list[list[float]], int, list[int], str]] = []
            for r in rows:
                gt = str(r["ground_truth"]).strip()
                target = _encode_text(gt, char_to_idx)
                if not target:
                    continue
                h = float((r.get("bounds") or {}).get("height") or 32.0)
                feats, valid_steps = extract_stroke_features(r["strokes"], h)
                if valid_steps == 0:
                    continue
                self.items.append((feats, valid_steps, target, gt))

        def __len__(self) -> int:
            return len(self.items)

        def __getitem__(self, idx: int):
            return self.items[idx]

    def collate(batch):
        xs = torch.tensor([b[0] for b in batch], dtype=torch.float32)
        in_lens = torch.tensor([max(1, (b[1] + DOWNSAMPLE - 1) // DOWNSAMPLE) for b in batch], dtype=torch.long)
        targets = torch.cat([torch.tensor(b[2], dtype=torch.long) for b in batch])
        t_lens = torch.tensor([len(b[2]) for b in batch], dtype=torch.long)
        gts = [b[3] for b in batch]
        return xs, in_lens, targets, t_lens, gts

    class MathStrokeCTCNet(nn.Module):
        def __init__(self, num_classes: int):
            super().__init__()
            self.conv = nn.Sequential(
                nn.Conv1d(4, 64, kernel_size=5, stride=2, padding=2),
                nn.BatchNorm1d(64),
                nn.GELU(),
                nn.Conv1d(64, 128, kernel_size=5, stride=2, padding=2),
                nn.BatchNorm1d(128),
                nn.GELU(),
            )
            self.rnn = nn.GRU(128, 128, num_layers=2, batch_first=True, bidirectional=True, dropout=0.15)
            self.head = nn.Linear(256, num_classes)

        def forward(self, strokes):
            # strokes: (B, 256, 4) -> logits: (B, 64, V+1)
            x = self.conv(strokes.transpose(1, 2)).transpose(1, 2)
            x, _ = self.rnn(x)
            return self.head(x)

    device = torch.device("cuda" if torch.cuda.is_available() else "cpu")
    model = MathStrokeCTCNet(len(vocab) + 1).to(device)
    ctc = nn.CTCLoss(blank=0, zero_infinity=True)
    opt = torch.optim.AdamW(model.parameters(), lr=args.lr, weight_decay=1e-4)
    sched = torch.optim.lr_scheduler.CosineAnnealingLR(opt, T_max=max(1, args.epochs))

    train_loader = DataLoader(StrokeDataset(train_rows), batch_size=args.batch_size, shuffle=True, collate_fn=collate)
    val_loader = DataLoader(StrokeDataset(val_rows), batch_size=args.batch_size, shuffle=False, collate_fn=collate)
    test_loader = DataLoader(StrokeDataset(test_rows), batch_size=args.batch_size, shuffle=False, collate_fn=collate)

    def eval_loader(loader):
        model.eval()
        exact = 0
        total = 0
        cer_sum = 0.0
        with torch.no_grad():
            for xs, in_lens, _, _, gts in loader:
                logits = model(xs.to(device))
                preds = logits.argmax(dim=-1).cpu().tolist()
                for seq, vf, gt in zip(preds, in_lens.tolist(), gts):
                    pred = ctc_greedy_decode(seq, vocab, valid_frames=vf)
                    if pred == gt:
                        exact += 1
                    cer_sum += character_error_rate(pred, gt)
                    total += 1
        return (exact / total if total else 0.0), (cer_sum / total if total else 1.0)

    best_exact = -1.0
    best_path = args.out / "best.pt"
    for epoch in range(1, args.epochs + 1):
        model.train()
        loss_sum = 0.0
        steps = 0
        for xs, in_lens, targets, t_lens, _ in train_loader:
            opt.zero_grad()
            logits = model(xs.to(device))
            log_probs = logits.log_softmax(dim=-1).transpose(0, 1)
            loss = ctc(log_probs, targets.to(device), in_lens.to(device), t_lens.to(device))
            loss.backward()
            torch.nn.utils.clip_grad_norm_(model.parameters(), 2.0)
            opt.step()
            loss_sum += float(loss.item())
            steps += 1
        sched.step()
        val_exact, val_cer = eval_loader(val_loader)
        print(f"epoch {epoch:02d}/{args.epochs} loss={loss_sum / max(steps, 1):.4f} val_exact={val_exact:.3f} val_cer={val_cer:.4f}")
        if val_exact >= best_exact:
            best_exact = val_exact
            torch.save(model.state_dict(), best_path)

    model.load_state_dict(torch.load(best_path, map_location="cpu"))
    model.to("cpu").eval()
    test_exact, test_cer = eval_loader(test_loader) if len(test_rows) else (best_exact, 0.0)
    print(f"best_val_exact={best_exact:.3f} test_exact={test_exact:.3f} test_cer={test_cer:.4f}")

    example_in = torch.zeros(1, MAX_STEPS, 4, dtype=torch.float32)
    traced = torch.jit.trace(model, example_in)
    mlmodel = ct.convert(
        traced,
        inputs=[ct.TensorType(name="strokes", shape=(1, MAX_STEPS, 4))],
        outputs=[ct.TensorType(name="logits")],
        minimum_deployment_target=ct.target.iOS16,
        compute_precision=ct.precision.FLOAT16,
    )
    mlpackage_path = args.out / "MathLineOCR.mlpackage"
    mlmodel.save(str(mlpackage_path))

    vocab_meta = {
        "chars": vocab,
        "max_steps": MAX_STEPS,
        "step_norm": STEP_NORM,
        "downsample": DOWNSAMPLE,
    }
    (args.out / "vocab.json").write_text(json.dumps(vocab_meta, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
    print(f"saved {mlpackage_path} and {args.out / 'vocab.json'}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
