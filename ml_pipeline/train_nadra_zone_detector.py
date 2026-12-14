#!/usr/bin/env python3
"""
NADRA Field Zone Detector Trainer (MobileNetV3-Small FPN -> ONNX) on Apple Silicon MPS.

Predicts [B, 6, 5] -> (obj_logit, cx, cy, w, h) normalized to [0, 1] for:
  0: cnic_number, 1: full_name, 2: father_name, 3: dob, 4: issue_expiry, 5: emv_or_qr
Outputs:
  - ml_pipeline/dist/nadra_zone_detector.onnx
"""

import os

os.environ.setdefault("PYTORCH_ENABLE_MPS_FALLBACK", "1")

import time
from pathlib import Path

import numpy as np
import onnxruntime as ort
import torch
import torch.nn as nn
import torch.nn.functional as F
from torch.utils.data import DataLoader, Dataset
from torchvision import models

from generate_cnic_dataset import ZONE_CLASSES, ZONE_SIZE, generate_zone_dataset


class ZoneDataset(Dataset):
    def __init__(self, images: np.ndarray, boxes: np.ndarray):
        self.images = images
        self.boxes = boxes

    def __len__(self) -> int:
        return len(self.images)

    def __getitem__(self, idx: int):
        img = self.images[idx].astype(np.float32) / 255.0
        # ImageNet normalization
        mean = np.array([0.485, 0.456, 0.406], dtype=np.float32)
        std = np.array([0.229, 0.224, 0.225], dtype=np.float32)
        img = (img - mean) / std
        tensor = torch.from_numpy(img.transpose(2, 0, 1))
        target = torch.from_numpy(self.boxes[idx])
        return tensor, target


class MobileNetZoneDetector(nn.Module):
    def __init__(self, num_classes: int = len(ZONE_CLASSES)):
        super().__init__()
        backbone = models.mobilenet_v3_small(weights=models.MobileNet_V3_Small_Weights.DEFAULT)
        self.features = backbone.features
        # FPN-style spatial pooling + conv head
        self.fpn_conv = nn.Sequential(
            nn.Conv2d(576, 256, kernel_size=3, padding=1),
            nn.BatchNorm2d(256),
            nn.SiLU(inplace=True),
            nn.Conv2d(256, 256, kernel_size=3, padding=1),
            nn.BatchNorm2d(256),
            nn.SiLU(inplace=True),
        )
        self.head = nn.Sequential(
            nn.AdaptiveAvgPool2d((1, 1)),
            nn.Flatten(),
            nn.Linear(256, 128),
            nn.SiLU(inplace=True),
            nn.Linear(128, num_classes * 5),
        )
        self.num_classes = num_classes

    def forward(self, x: torch.Tensor) -> torch.Tensor:
        feat = self.fpn_conv(self.features(x))
        out = self.head(feat).view(-1, self.num_classes, 5)
        obj = out[:, :, 0:1]
        coords = torch.sigmoid(out[:, :, 1:5])
        return torch.cat([obj, coords], dim=-1)


def _box_cxcywh_to_xyxy(boxes: torch.Tensor) -> torch.Tensor:
    cx, cy, w, h = boxes.unbind(-1)
    return torch.stack([cx - 0.5 * w, cy - 0.5 * h, cx + 0.5 * w, cy + 0.5 * h], dim=-1)


def compute_iou(pred_boxes: torch.Tensor, target_boxes: torch.Tensor) -> torch.Tensor:
    p = _box_cxcywh_to_xyxy(pred_boxes)
    t = _box_cxcywh_to_xyxy(target_boxes)
    ix1 = torch.maximum(p[..., 0], t[..., 0])
    iy1 = torch.maximum(p[..., 1], t[..., 1])
    ix2 = torch.minimum(p[..., 2], t[..., 2])
    iy2 = torch.minimum(p[..., 3], t[..., 3])
    inter = torch.clamp(ix2 - ix1, min=0) * torch.clamp(iy2 - iy1, min=0)
    area_p = torch.clamp(p[..., 2] - p[..., 0], min=0) * torch.clamp(p[..., 3] - p[..., 1], min=0)
    area_t = torch.clamp(t[..., 2] - t[..., 0], min=0) * torch.clamp(t[..., 3] - t[..., 1], min=0)
    union = area_p + area_t - inter + 1e-6
    return inter / union


def compute_giou_loss(pred_boxes: torch.Tensor, target_boxes: torch.Tensor) -> torch.Tensor:
    p = _box_cxcywh_to_xyxy(pred_boxes)
    t = _box_cxcywh_to_xyxy(target_boxes)
    iou = compute_iou(pred_boxes, target_boxes)
    cx1 = torch.minimum(p[..., 0], t[..., 0])
    cy1 = torch.minimum(p[..., 1], t[..., 1])
    cx2 = torch.maximum(p[..., 2], t[..., 2])
    cy2 = torch.maximum(p[..., 3], t[..., 3])
    c_area = torch.clamp(cx2 - cx1, min=0) * torch.clamp(cy2 - cy1, min=0) + 1e-6
    ix1 = torch.maximum(p[..., 0], t[..., 0])
    iy1 = torch.maximum(p[..., 1], t[..., 1])
    ix2 = torch.minimum(p[..., 2], t[..., 2])
    iy2 = torch.minimum(p[..., 3], t[..., 3])
    inter = torch.clamp(ix2 - ix1, min=0) * torch.clamp(iy2 - iy1, min=0)
    area_p = torch.clamp(p[..., 2] - p[..., 0], min=0) * torch.clamp(p[..., 3] - p[..., 1], min=0)
    area_t = torch.clamp(t[..., 2] - t[..., 0], min=0) * torch.clamp(t[..., 3] - t[..., 1], min=0)
    union = area_p + area_t - inter + 1e-6
    giou = iou - (c_area - union) / c_area
    return (1.0 - giou).mean()


def main() -> None:
    device = torch.device("mps" if torch.backends.mps.is_available() else "cpu")
    print(f"Zone Detector using device: {device}")

    npz_path = Path("ml_pipeline/data/zones/zones_dataset.npz")
    if not npz_path.exists():
        print("Generating 4,000 auto-annotated 320x320 NADRA zone cards...")
        t0 = time.time()
        npz_path = generate_zone_dataset(num_cards=4000)
        print(f"Generated zones dataset in {time.time() - t0:.1f}s -> {npz_path}")

    data = np.load(npz_path)
    images, boxes = data["images"], data["boxes"]
    split = int(len(images) * 0.85)
    train_ds = ZoneDataset(images[:split], boxes[:split])
    val_ds = ZoneDataset(images[split:], boxes[split:])

    train_loader = DataLoader(train_ds, batch_size=64, shuffle=True, num_workers=0)
    val_loader = DataLoader(val_ds, batch_size=64, shuffle=False, num_workers=0)

    model = MobileNetZoneDetector().to(device)
    optimizer = torch.optim.AdamW(model.parameters(), lr=1e-3, weight_decay=1e-4)
    epochs = 18
    scheduler = torch.optim.lr_scheduler.CosineAnnealingLR(optimizer, T_max=epochs)

    best_map = 0.0
    best_state = None

    for epoch in range(1, epochs + 1):
        model.train()
        total_loss = 0.0
        for imgs, tgt in train_loader:
            imgs, tgt = imgs.to(device), tgt.to(device)
            pred = model(imgs)
            pred_coords = pred[:, :, 1:5].contiguous()
            obj_loss = F.binary_cross_entropy_with_logits(pred[:, :, 0].contiguous(), torch.ones_like(pred[:, :, 0]))
            box_l1 = F.smooth_l1_loss(pred_coords, tgt)
            giou_loss = compute_giou_loss(pred_coords, tgt)
            loss = 5.0 * box_l1 + 2.0 * giou_loss + 0.2 * obj_loss

            optimizer.zero_grad()
            loss.backward()
            optimizer.step()
            total_loss += loss.item()
        scheduler.step()

        model.eval()
        ious = []
        with torch.no_grad():
            for imgs, tgt in val_loader:
                imgs, tgt = imgs.to(device), tgt.to(device)
                pred = model(imgs)
                iou = compute_iou(pred[:, :, 1:5], tgt)
                ious.append((iou >= 0.50).float().cpu().numpy())
        all_hits = np.concatenate(ious, axis=0)
        map50 = float(all_hits.mean())
        print(f"Epoch {epoch:02d}/{epochs} | loss={total_loss/len(train_loader):.4f} | val mAP@0.5={map50:.4f}")

        if map50 >= best_map:
            best_map = map50
            best_state = {k: v.cpu().clone() for k, v in model.state_dict().items()}
        if best_map >= 0.98 and epoch >= 10:
            break

    assert best_map >= 0.90, f"mAP@0.5 {best_map:.4f} below 0.90 gate"

    dist_dir = Path("ml_pipeline/dist")
    dist_dir.mkdir(parents=True, exist_ok=True)
    onnx_path = dist_dir / "nadra_zone_detector.onnx"

    export_model = MobileNetZoneDetector().cpu()
    if best_state is not None:
        export_model.load_state_dict(best_state)
    export_model.eval()

    dummy = torch.randn(1, 3, ZONE_SIZE, ZONE_SIZE)
    torch.onnx.export(
        export_model,
        dummy,
        str(onnx_path),
        input_names=["image"],
        output_names=["zones"],
        dynamic_axes={"image": {0: "batch"}, "zones": {0: "batch"}},
        opset_version=17,
        dynamo=False,
    )

    sess = ort.InferenceSession(str(onnx_path), providers=["CPUExecutionProvider"])
    out = sess.run(None, {"image": dummy.numpy()})[0]
    print(f"Exported & verified ONNX -> {onnx_path} | output shape={out.shape} | best val mAP@0.5={best_map:.4f}")


if __name__ == "__main__":
    main()
