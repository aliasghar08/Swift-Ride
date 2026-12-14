#!/usr/bin/env python3
"""
Bilingual English + Urdu CRNN OCR Trainer (ResNet-BiLSTM-CTC -> ONNX) on Apple Silicon MPS.

Input:  [B, 1, 32, 320] grayscale text strip
Output: [B, 80, vocab_size] CTC logits
Outputs:
  - ml_pipeline/dist/nadra_crnn_bilingual.onnx
  - ml_pipeline/dist/nadra_crnn_vocab.json
"""

import os

os.environ.setdefault("PYTORCH_ENABLE_MPS_FALLBACK", "1")

import json
import time
from pathlib import Path
from typing import Dict, List, Tuple

import numpy as np
import onnxruntime as ort
import torch
import torch.nn as nn
import torch.nn.functional as F
from torch.utils.data import DataLoader, Dataset

from generate_cnic_dataset import OCR_HEIGHT, OCR_WIDTH, generate_ocr_strips_dataset

BASE_CHARS = list(
    "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-./, "
    "آأؤإئابتثجحخدذرزسشصضطظعغفقكلمنهوىيٹپچڈڑژکگںھہیے۰۱۲۳۴۵۶۷۸۹"
)


def build_vocab(labels: List[str]) -> Tuple[List[str], Dict[str, int]]:
    chars = set(BASE_CHARS)
    for lbl in labels:
        for ch in lbl:
            chars.add(ch)
    vocab = ["<blank>"] + sorted(chars)
    char_to_idx = {ch: idx for idx, ch in enumerate(vocab)}
    return vocab, char_to_idx


class OcrStripDataset(Dataset):
    def __init__(self, strips: np.ndarray, labels: List[str], char_to_idx: Dict[str, int]):
        self.strips = strips
        self.labels = labels
        self.char_to_idx = char_to_idx

    def __len__(self) -> int:
        return len(self.strips)

    def __getitem__(self, idx: int):
        img = (self.strips[idx].astype(np.float32) / 255.0 - 0.5) / 0.5
        tensor = torch.from_numpy(img).unsqueeze(0)  # [1, 32, 320]
        text = self.labels[idx]
        encoded = [self.char_to_idx[c] for c in text if c in self.char_to_idx]
        return tensor, torch.tensor(encoded, dtype=torch.long), len(encoded), text


def collate_ocr(batch):
    imgs, targets, target_lens, texts = zip(*batch)
    imgs_b = torch.stack(imgs, dim=0)
    flat_targets = torch.cat(targets, dim=0)
    lens_b = torch.tensor(target_lens, dtype=torch.long)
    return imgs_b, flat_targets, lens_b, list(texts)


class ResidualBlock(nn.Module):
    def __init__(self, in_ch: int, out_ch: int):
        super().__init__()
        self.conv1 = nn.Conv2d(in_ch, out_ch, 3, padding=1, bias=False)
        self.bn1 = nn.BatchNorm2d(out_ch)
        self.conv2 = nn.Conv2d(out_ch, out_ch, 3, padding=1, bias=False)
        self.bn2 = nn.BatchNorm2d(out_ch)
        self.skip = nn.Conv2d(in_ch, out_ch, 1, bias=False) if in_ch != out_ch else nn.Identity()

    def forward(self, x: torch.Tensor) -> torch.Tensor:
        out = F.relu(self.bn1(self.conv1(x)), inplace=True)
        out = self.bn2(self.conv2(out))
        return F.relu(out + self.skip(x), inplace=True)


class NadraBilingualCRNN(nn.Module):
    def __init__(self, vocab_size: int):
        super().__init__()
        # Width: 320 -> 160 -> 80 (exact seq_len = 80)
        # Height: 32 -> 16 -> 8 -> 4 -> 2 -> 1
        self.cnn = nn.Sequential(
            ResidualBlock(1, 48),
            nn.MaxPool2d((2, 2)),  # [B, 48, 16, 160]
            ResidualBlock(48, 96),
            nn.MaxPool2d((2, 2)),  # [B, 96, 8, 80]
            ResidualBlock(96, 192),
            nn.MaxPool2d((2, 1)),  # [B, 192, 4, 80]
            ResidualBlock(192, 256),
            nn.MaxPool2d((2, 1)),  # [B, 256, 2, 80]
            nn.Conv2d(256, 256, kernel_size=(2, 1), bias=False),
            nn.BatchNorm2d(256),
            nn.ReLU(inplace=True),  # [B, 256, 1, 80]
        )
        self.rnn = nn.LSTM(
            input_size=256,
            hidden_size=128,
            num_layers=2,
            bidirectional=True,
            batch_first=True,
            dropout=0.15,
        )
        self.fc = nn.Linear(256, vocab_size)

    def forward(self, x: torch.Tensor) -> torch.Tensor:
        feat = self.cnn(x).squeeze(2).permute(0, 2, 1)  # [B, 80, 256]
        seq, _ = self.rnn(feat)
        return self.fc(seq)  # [B, 80, vocab_size]


def greedy_decode(logits: np.ndarray, vocab: List[str]) -> List[str]:
    preds = np.argmax(logits, axis=-1)  # [B, T]
    results = []
    for row in preds:
        chars = []
        prev = 0
        for idx in row:
            if idx != 0 and idx != prev and idx < len(vocab):
                chars.append(vocab[idx])
            prev = int(idx)
        results.append("".join(chars))
    return results


def edit_distance(a: str, b: str) -> int:
    la, lb = len(a), len(b)
    dp = list(range(lb + 1))
    for i in range(1, la + 1):
        prev = dp[0]
        dp[0] = i
        for j in range(1, lb + 1):
            cur = dp[j]
            cost = 0 if a[i - 1] == b[j - 1] else 1
            dp[j] = min(dp[j] + 1, dp[j - 1] + 1, prev + cost)
            prev = cur
    return dp[lb]


def main() -> None:
    device = torch.device("mps" if torch.backends.mps.is_available() else "cpu")
    print(f"Bilingual CRNN OCR using device: {device}")

    npz_path = Path("ml_pipeline/data/ocr_strips/ocr_strips_dataset.npz")
    if not npz_path.exists():
        print("Generating 60,000 bilingual 32x320 NADRA OCR strips...")
        t0 = time.time()
        npz_path = generate_ocr_strips_dataset(num_strips=60000)
        print(f"Generated OCR strips in {time.time() - t0:.1f}s -> {npz_path}")

    data = np.load(npz_path, allow_pickle=True)
    strips = data["strips"]
    labels = [str(x) for x in data["labels"]]

    vocab, char_to_idx = build_vocab(labels)
    print(f"Vocabulary size: {len(vocab)}")

    split = int(len(strips) * 0.90)
    train_ds = OcrStripDataset(strips[:split], labels[:split], char_to_idx)
    val_ds = OcrStripDataset(strips[split:], labels[split:], char_to_idx)

    train_loader = DataLoader(train_ds, batch_size=256, shuffle=True, num_workers=0, collate_fn=collate_ocr)
    val_loader = DataLoader(val_ds, batch_size=256, shuffle=False, num_workers=0, collate_fn=collate_ocr)

    model = NadraBilingualCRNN(len(vocab)).to(device)
    criterion = nn.CTCLoss(blank=0, zero_infinity=True)
    epochs = 10
    optimizer = torch.optim.AdamW(model.parameters(), lr=1.5e-3, weight_decay=1e-4)
    scheduler = torch.optim.lr_scheduler.OneCycleLR(
        optimizer, max_lr=3e-3, epochs=epochs, steps_per_epoch=len(train_loader)
    )

    best_cer = 1.0
    best_cnic_acc = 0.0
    best_state = None

    for epoch in range(1, epochs + 1):
        model.train()
        total_loss = 0.0
        for imgs, targets, target_lens, _ in train_loader:
            imgs = imgs.to(device)
            logits = model(imgs)  # [B, 80, V]
            log_probs = F.log_softmax(logits, dim=-1).permute(1, 0, 2)  # [80, B, V]
            input_lens = torch.full((imgs.size(0),), logits.size(1), dtype=torch.long)

            loss = criterion(log_probs.cpu(), targets, input_lens, target_lens)
            optimizer.zero_grad()
            loss.backward()
            torch.nn.utils.clip_grad_norm_(model.parameters(), 5.0)
            optimizer.step()
            scheduler.step()
            total_loss += loss.item()

        model.eval()
        total_edits = 0
        total_chars = 0
        cnic_total = 0
        cnic_exact = 0
        sample_pairs: List[Tuple[str, str]] = []

        with torch.no_grad():
            for imgs, _, _, texts in val_loader:
                logits = model(imgs.to(device)).cpu().numpy()
                decoded = greedy_decode(logits, vocab)
                for pred_txt, gt_txt in zip(decoded, texts):
                    total_edits += edit_distance(pred_txt, gt_txt)
                    total_chars += max(1, len(gt_txt))
                    if "-" in gt_txt and len(gt_txt) == 15:
                        cnic_total += 1
                        if pred_txt == gt_txt:
                            cnic_exact += 1
                    if len(sample_pairs) < 5:
                        sample_pairs.append((gt_txt, pred_txt))

        cer = total_edits / max(1, total_chars)
        cnic_acc = cnic_exact / max(1, cnic_total)
        print(
            f"Epoch {epoch:02d}/{epochs} | loss={total_loss/len(train_loader):.4f} | "
            f"val CER={cer:.4f} | CNIC exact={cnic_acc:.4f}"
        )

        if cer < best_cer:
            best_cer = cer
            best_cnic_acc = cnic_acc
            best_state = {k: v.cpu().clone() for k, v in model.state_dict().items()}
            Path("ml_pipeline/dist").mkdir(parents=True, exist_ok=True)
            torch.save({"state_dict": best_state, "vocab": vocab, "cer": best_cer, "cnic_acc": best_cnic_acc}, "ml_pipeline/dist/nadra_crnn_best.pt")
        if best_cer < 0.006 and best_cnic_acc >= 0.94 and epoch >= 8:
            break

    print("Sample decoded predictions (GT -> Pred):")
    for gt, pr in sample_pairs:
        print(f"  {gt!r} -> {pr!r}")

    assert best_cer < 0.05, f"CER {best_cer:.4f} >= 0.05"
    assert best_cnic_acc >= 0.90, f"CNIC exact match {best_cnic_acc:.4f} < 0.90"

    dist_dir = Path("ml_pipeline/dist")
    dist_dir.mkdir(parents=True, exist_ok=True)
    onnx_path = dist_dir / "nadra_crnn_bilingual.onnx"
    vocab_path = dist_dir / "nadra_crnn_vocab.json"
    vocab_path.write_text(json.dumps({"vocab": vocab}, ensure_ascii=False, indent=2))

    export_model = NadraBilingualCRNN(len(vocab)).cpu()
    if best_state is not None:
        export_model.load_state_dict(best_state)
    export_model.eval()

    dummy = torch.randn(1, 1, OCR_HEIGHT, OCR_WIDTH)
    torch.onnx.export(
        export_model,
        dummy,
        str(onnx_path),
        input_names=["strip"],
        output_names=["logits"],
        dynamic_axes={"strip": {0: "batch"}, "logits": {0: "batch"}},
        opset_version=17,
        dynamo=False,
    )

    sess = ort.InferenceSession(str(onnx_path), providers=["CPUExecutionProvider"])
    out = sess.run(None, {"strip": dummy.numpy()})[0]
    print(f"Exported & verified ONNX -> {onnx_path} | output shape={out.shape} | best CER={best_cer:.4f} | CNIC exact={best_cnic_acc:.4f}")


if __name__ == "__main__":
    main()
