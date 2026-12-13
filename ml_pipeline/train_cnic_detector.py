#!/usr/bin/env python3
"""
Dual-Head EfficientNet-B0 Pakistani NADRA CNIC Detector Trainer (Apple Silicon MPS).

Outputs:
  - ml_pipeline/dist/cnic_detector_best.pt
  - ml_pipeline/dist/cnic_detector_meta.json
"""

import argparse
import json
import os
import time
from pathlib import Path
from typing import Dict, List, Tuple

import numpy as np
import torch
import torch.nn as nn
from PIL import Image
from torch.utils.data import DataLoader, Dataset
from torchvision import models, transforms

from generate_cnic_dataset import CLASSES, ORIENTATIONS, TARGET_SIZE, CnicSampleMeta, generate_dataset


class DualHeadCnicNet(nn.Module):
    def __init__(self, pretrained: bool = True):
        super().__init__()
        weights = models.EfficientNet_B0_Weights.DEFAULT if pretrained else None
        backbone = models.efficientnet_b0(weights=weights)
        in_features = backbone.classifier[1].in_features
        backbone.classifier = nn.Identity()
        self.backbone = backbone
        self.dropout = nn.Dropout(p=0.25)
        self.class_head = nn.Linear(in_features, len(CLASSES))
        self.orientation_head = nn.Linear(in_features, len(ORIENTATIONS))

    def forward(self, x: torch.Tensor) -> Tuple[torch.Tensor, torch.Tensor]:
        feat = self.dropout(self.backbone(x))
        return self.class_head(feat), self.orientation_head(feat)


class CnicDataset(Dataset):
    def __init__(self, samples: List[CnicSampleMeta], transform):
        self.samples = samples
        self.transform = transform

    def __len__(self) -> int:
        return len(self.samples)

    def __getitem__(self, idx: int):
        s = self.samples[idx]
        tensor = self.transform(s.image)
        return tensor, s.card_class, s.orientation_class, s.slice_tag


def load_real_samples(real_dir: str) -> List[CnicSampleMeta]:
    root = Path(real_dir)
    if not root.exists():
        return []
    out: List[CnicSampleMeta] = []
    for cls_idx, cls_name in enumerate(CLASSES):
        cdir = root / cls_name
        if not cdir.exists():
            continue
        for img_path in cdir.glob("*"):
            if img_path.suffix.lower() not in (".jpg", ".jpeg", ".png", ".webp"):
                continue
            try:
                img = Image.open(img_path).convert("RGB").resize((TARGET_SIZE, TARGET_SIZE), Image.Resampling.BICUBIC)
                out.append(CnicSampleMeta(image=img, card_class=cls_idx, orientation_class=0, slice_tag="upright_clean"))
            except Exception:
                continue
    return out


def stratified_split(samples: List[CnicSampleMeta], val_ratio: float = 0.2) -> Tuple[List[CnicSampleMeta], List[CnicSampleMeta]]:
    by_class: Dict[int, List[CnicSampleMeta]] = {i: [] for i in range(len(CLASSES))}
    for s in samples:
        by_class[s.card_class].append(s)
    train_list: List[CnicSampleMeta] = []
    val_list: List[CnicSampleMeta] = []
    for cls_idx, items in by_class.items():
        n_val = max(1, int(len(items) * val_ratio))
        val_list.extend(items[:n_val])
        train_list.extend(items[n_val:])
    return train_list, val_list


def compute_macro_f1(y_true: List[int], y_pred: List[int], num_classes: int = 4) -> float:
    f1s: List[float] = []
    for c in range(num_classes):
        tp = sum(1 for yt, yp in zip(y_true, y_pred) if yt == c and yp == c)
        fp = sum(1 for yt, yp in zip(y_true, y_pred) if yt != c and yp == c)
        fn = sum(1 for yt, yp in zip(y_true, y_pred) if yt == c and yp != c)
        if tp + fp == 0 or tp + fn == 0:
            if any(yt == c for yt in y_true):
                f1s.append(0.0)
            continue
        prec = tp / (tp + fp)
        rec = tp / (tp + fn)
        f1s.append(2 * prec * rec / (prec + rec) if (prec + rec) > 0 else 0.0)
    return sum(f1s) / max(1, len(f1s))


def evaluate_slices(
    model: nn.Module,
    val_loader: DataLoader,
    device: torch.device,
) -> Tuple[float, float, Dict[str, Tuple[int, float, float]]]:
    model.eval()
    all_true: List[int] = []
    all_pred: List[int] = []
    all_orient_true: List[int] = []
    all_orient_pred: List[int] = []
    slice_records: Dict[str, Tuple[List[int], List[int]]] = {}

    with torch.no_grad():
        for imgs, cls_y, orient_y, slice_tags in val_loader:
            imgs = imgs.to(device)
            cls_logits, orient_logits = model(imgs)
            cls_preds = torch.argmax(cls_logits, dim=1).cpu().tolist()
            orient_preds = torch.argmax(orient_logits, dim=1).cpu().tolist()
            cls_trues = cls_y.tolist()
            orient_trues = orient_y.tolist()

            all_true.extend(cls_trues)
            all_pred.extend(cls_preds)
            all_orient_true.extend(orient_trues)
            all_orient_pred.extend(orient_preds)

            for yt, yp, tag in zip(cls_trues, cls_preds, slice_tags):
                if tag not in slice_records:
                    slice_records[tag] = ([], [])
                slice_records[tag][0].append(yt)
                slice_records[tag][1].append(yp)

    overall_acc = sum(1 for yt, yp in zip(all_true, all_pred) if yt == yp) / max(1, len(all_true))
    orient_acc = sum(1 for yt, yp in zip(all_orient_true, all_orient_pred) if yt == yp) / max(1, len(all_orient_true))

    slice_metrics: Dict[str, Tuple[int, float, float]] = {}
    for tag in ["upright_clean", "rotated", "low_quality", "harsh_lighting", "screen_spoof"]:
        trues, preds = slice_records.get(tag, ([], []))
        if not trues:
            slice_metrics[tag] = (0, 1.0, 1.0)
            continue
        acc = sum(1 for yt, yp in zip(trues, preds) if yt == yp) / len(trues)
        f1 = compute_macro_f1(trues, preds, len(CLASSES))
        slice_metrics[tag] = (len(trues), acc, f1)

    return overall_acc, orient_acc, slice_metrics


def main() -> None:
    parser = argparse.ArgumentParser(description="Train Dual-Head EfficientNet-B0 CNIC Detector on M1 Pro MPS")
    parser.add_argument("--total-samples", type=int, default=6000)
    parser.add_argument("--real-data-dir", default="")
    parser.add_argument("--epochs", type=int, default=25)
    parser.add_argument("--batch-size", type=int, default=32)
    parser.add_argument("--patience", type=int, default=5)
    parser.add_argument("--out-dir", default="ml_pipeline/dist")
    args = parser.parse_args()

    device = torch.device("mps" if torch.backends.mps.is_available() else "cpu")
    print(f"Using training device: {device}")

    t0 = time.time()
    print(f"Generating {args.total_samples} multi-angle / stress-augmented 288x288 samples...")
    samples = generate_dataset(total_samples=args.total_samples, seed=2026)
    if args.real_data_dir:
        real = load_real_samples(args.real_data_dir)
        print(f"Blended {len(real)} real samples from {args.real_data_dir}")
        samples.extend(real)

    train_samples, val_samples = stratified_split(samples, val_ratio=0.2)
    print(f"Dataset ready in {time.time() - t0:.1f}s -> Train: {len(train_samples)}, Val: {len(val_samples)}")

    train_tf = transforms.Compose([
        transforms.ColorJitter(brightness=0.12, contrast=0.12, saturation=0.10),
        transforms.ToTensor(),
        transforms.Normalize([0.485, 0.456, 0.406], [0.229, 0.224, 0.225]),
    ])
    val_tf = transforms.Compose([
        transforms.ToTensor(),
        transforms.Normalize([0.485, 0.456, 0.406], [0.229, 0.224, 0.225]),
    ])

    train_loader = DataLoader(CnicDataset(train_samples, train_tf), batch_size=args.batch_size, shuffle=True, num_workers=0)
    val_loader = DataLoader(CnicDataset(val_samples, val_tf), batch_size=args.batch_size, shuffle=False, num_workers=0)

    model = DualHeadCnicNet(pretrained=True).to(device)
    optimizer = torch.optim.AdamW(model.parameters(), lr=3e-4, weight_decay=1e-4)
    scheduler = torch.optim.lr_scheduler.CosineAnnealingLR(optimizer, T_max=args.epochs)
    criterion = nn.CrossEntropyLoss(label_smoothing=0.05)

    out_dir = Path(args.out_dir)
    out_dir.mkdir(parents=True, exist_ok=True)
    ckpt_path = out_dir / "cnic_detector_best.pt"
    meta_path = out_dir / "cnic_detector_meta.json"

    best_score = -1.0
    no_improve = 0

    for epoch in range(1, args.epochs + 1):
        model.train()
        ep_loss = 0.0
        for imgs, cls_y, orient_y, _ in train_loader:
            imgs = imgs.to(device)
            cls_y = cls_y.to(device)
            orient_y = orient_y.to(device)

            optimizer.zero_grad()
            cls_logits, orient_logits = model(imgs)
            loss = criterion(cls_logits, cls_y) + 0.35 * criterion(orient_logits, orient_y)
            loss.backward()
            optimizer.step()
            ep_loss += float(loss.item())

        scheduler.step()
        val_acc, orient_acc, slice_metrics = evaluate_slices(model, val_loader, device)
        min_slice_acc = min(m[1] for m in slice_metrics.values() if m[0] > 0)
        composite = 0.7 * val_acc + 0.3 * orient_acc

        print(
            f"Epoch {epoch:02d}/{args.epochs} | loss={ep_loss / max(1, len(train_loader)):.4f} | "
            f"val_acc={val_acc:.4f} | orient_acc={orient_acc:.4f} | min_slice={min_slice_acc:.4f}"
        )

        if composite > best_score:
            best_score = composite
            no_improve = 0
            torch.save(
                {
                    "state_dict": model.state_dict(),
                    "classes": CLASSES,
                    "orientations": ORIENTATIONS,
                    "input_size": TARGET_SIZE,
                    "backbone": "efficientnet_b0",
                },
                ckpt_path,
            )
        else:
            no_improve += 1
            if no_improve >= args.patience and val_acc >= 0.96 and min_slice_acc >= 0.93:
                print(f"Early stopping triggered at epoch {epoch} (quality gate exceeded).")
                break

    # Load best checkpoint and run final 5-slice benchmark
    best_ckpt = torch.load(ckpt_path, map_location=device, weights_only=True)
    model.load_state_dict(best_ckpt["state_dict"])
    overall_acc, orient_acc, slice_metrics = evaluate_slices(model, val_loader, device)

    print("\n=== 5-Slice Robustness Benchmark (Held-Out Validation) ===")
    print(f"{'Slice':<18} | {'Count':>5} | {'Accuracy':>8} | {'Macro-F1':>8}")
    print("-" * 48)
    for tag in ["upright_clean", "rotated", "low_quality", "harsh_lighting", "screen_spoof"]:
        cnt, acc, f1 = slice_metrics[tag]
        print(f"{tag:<18} | {cnt:>5} | {acc * 100:>7.2f}% | {f1 * 100:>7.2f}%")
    print("-" * 48)
    print(f"Overall Val Accuracy : {overall_acc * 100:.2f}%")
    print(f"Orientation Accuracy : {orient_acc * 100:.2f}%")

    meta = {
        "backbone": "efficientnet_b0",
        "inputSize": TARGET_SIZE,
        "classes": CLASSES,
        "orientations": ORIENTATIONS,
        "overallAccuracy": round(overall_acc, 4),
        "orientationAccuracy": round(orient_acc, 4),
        "sliceMetrics": {
            k: {"count": v[0], "accuracy": round(v[1], 4), "macroF1": round(v[2], 4)}
            for k, v in slice_metrics.items()
        },
    }
    meta_path.write_text(json.dumps(meta, indent=2))
    print(f"\nSaved checkpoint -> {ckpt_path}")
    print(f"Saved metadata   -> {meta_path}")

    # Enforce quality gate
    failing = [k for k, v in slice_metrics.items() if v[0] > 0 and v[1] < 0.92]
    if overall_acc < 0.95 or failing:
        raise SystemExit(
            f"Quality gate failed: overall_acc={overall_acc:.4f} (need >=0.95), failing_slices={failing}"
        )
    print("PASS: All robustness slices >= 92.0% and overall accuracy >= 95.0%.")


if __name__ == "__main__":
    main()
