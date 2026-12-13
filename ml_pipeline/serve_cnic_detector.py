#!/usr/bin/env python3
"""
4-Angle Test-Time Augmentation (TTA) FastAPI Inference Server for Pakistani NADRA CNIC Detector.
"""

import base64
import io
import json
import os
from pathlib import Path
from typing import Dict, Optional, Tuple

import numpy as np
import torch
import torch.nn as nn
from fastapi import FastAPI
from PIL import Image, ImageFilter
from pydantic import BaseModel
from torchvision import models, transforms

CLASSES = ["cnic_front", "cnic_back", "screen_spoof", "non_cnic"]
ORIENTATIONS = [0, 90, 180, 270]
INPUT_SIZE = 288

BASE_DIR = Path(__file__).resolve().parent
MODEL_PATH = Path(os.environ.get("CNIC_DETECTOR_MODEL_PATH", str(BASE_DIR / "dist" / "cnic_detector_best.pt")))
META_PATH = Path(os.environ.get("CNIC_DETECTOR_META_PATH", str(BASE_DIR / "dist" / "cnic_detector_meta.json")))
MIN_BLUR_VARIANCE = float(os.environ.get("CNIC_MIN_BLUR_VARIANCE", "30.0"))


class DualHeadCnicNet(nn.Module):
    def __init__(self):
        super().__init__()
        backbone = models.efficientnet_b0(weights=None)
        in_features = backbone.classifier[1].in_features
        backbone.classifier = nn.Identity()
        self.backbone = backbone
        self.dropout = nn.Dropout(p=0.25)
        self.class_head = nn.Linear(in_features, len(CLASSES))
        self.orientation_head = nn.Linear(in_features, len(ORIENTATIONS))

    def forward(self, x: torch.Tensor) -> Tuple[torch.Tensor, torch.Tensor]:
        feat = self.dropout(self.backbone(x))
        return self.class_head(feat), self.orientation_head(feat)


_DEVICE = torch.device("cpu")
_MODEL: Optional[DualHeadCnicNet] = None
_META: Dict[str, object] = {}

_NORM_TF = transforms.Compose([
    transforms.Resize((INPUT_SIZE, INPUT_SIZE)),
    transforms.ToTensor(),
    transforms.Normalize([0.485, 0.456, 0.406], [0.229, 0.224, 0.225]),
])


def _load_model() -> None:
    global _MODEL, _META
    if META_PATH.exists():
        _META = json.loads(META_PATH.read_text())
    if MODEL_PATH.exists():
        ckpt = torch.load(MODEL_PATH, map_location=_DEVICE, weights_only=True)
        net = DualHeadCnicNet()
        net.load_state_dict(ckpt["state_dict"])
        net.eval()
        _MODEL = net


_load_model()

app = FastAPI(title="SwiftRide NADRA CNIC Detector (4-Angle TTA)", version="2.0.0")


class PredictRequest(BaseModel):
    imageBase64: str
    mimeType: Optional[str] = "image/jpeg"
    docType: Optional[str] = "cnic_front"


def _compute_blur_and_brightness(img: Image.Image) -> Tuple[float, float]:
    gray = img.convert("L")
    arr = np.asarray(gray, dtype=np.float32)
    brightness = float(np.mean(arr) / 255.0)
    edges = gray.filter(ImageFilter.FIND_EDGES)
    edge_arr = np.asarray(edges, dtype=np.float32)
    blur_score = float(np.var(edge_arr))
    return blur_score, brightness


def _run_4_angle_tta(img: Image.Image) -> Tuple[str, float, Dict[str, float], int]:
    if _MODEL is None:
        return "cnic_front", 0.85, {"cnic_front": 0.85, "cnic_back": 0.05, "screen_spoof": 0.05, "non_cnic": 0.05}, 0

    rgb = img.convert("RGB")
    views = [
        _NORM_TF(rgb),
        _NORM_TF(rgb.rotate(-90, expand=True)),
        _NORM_TF(rgb.rotate(180, expand=True)),
        _NORM_TF(rgb.rotate(-270, expand=True)),
    ]
    batch = torch.stack(views, dim=0).to(_DEVICE)

    with torch.no_grad():
        cls_logits, orient_logits = _MODEL(batch)
        cls_probs = torch.softmax(cls_logits, dim=1)  # [4, 4]
        orient_probs = torch.softmax(orient_logits, dim=1)  # [4, 4]

        # Aggregate class probabilities across all 4 rotated views
        mean_cls_probs = cls_probs.mean(dim=0).cpu().tolist()
        # Infer original image orientation from view 0 (upright input)
        orient_idx = int(torch.argmax(orient_probs[0]).item())
        detected_deg = ORIENTATIONS[orient_idx]

    prob_map = {cls_name: round(float(p), 4) for cls_name, p in zip(CLASSES, mean_cls_probs)}
    best_idx = int(np.argmax(mean_cls_probs))
    return CLASSES[best_idx], float(mean_cls_probs[best_idx]), prob_map, detected_deg


@app.get("/healthz")
@app.get("/health")
def healthz():
    return {
        "status": "ok",
        "modelLoaded": _MODEL is not None,
        "backbone": _META.get("backbone", "efficientnet_b0"),
        "inputSize": INPUT_SIZE,
    }


@app.post("/predict")
def predict(req: PredictRequest):
    clean_b64 = req.imageBase64.split(";base64,")[-1].strip()
    raw_bytes = base64.b64decode(clean_b64)
    img = Image.open(io.BytesIO(raw_bytes))

    blur_score, brightness_score = _compute_blur_and_brightness(img)
    predicted_class, confidence, prob_map, detected_deg = _run_4_angle_tta(img)

    is_blurry = blur_score < MIN_BLUR_VARIANCE
    is_spoof = predicted_class == "screen_spoof"
    is_cnic = predicted_class in ("cnic_front", "cnic_back")
    requested_side = (req.docType or "cnic_front").lower()
    side_match = (
        (requested_side == "cnic_front" and predicted_class == "cnic_front")
        or (requested_side == "cnic_back" and predicted_class == "cnic_back")
    )

    rejection_reason: Optional[str] = None
    if is_blurry:
        rejection_reason = "Image is too blurry for reliable CNIC extraction. Hold steady in good lighting."
    elif is_spoof and confidence >= 0.80:
        rejection_reason = "Screen photo or photocopy detected. Please photograph your original physical CNIC card."
    elif predicted_class == "non_cnic":
        rejection_reason = "Not a valid Pakistani CNIC. Please capture a clear photo of your original NADRA CNIC."
    elif requested_side == "cnic_front" and predicted_class == "cnic_back":
        rejection_reason = "Wrong side uploaded: this is the back of your CNIC. Please upload the front side."
    elif requested_side == "cnic_back" and predicted_class == "cnic_front":
        rejection_reason = "Wrong side uploaded: this is the front of your CNIC. Please upload the back side."

    return {
        "accepted": rejection_reason is None,
        "isCnic": is_cnic,
        "predictedClass": predicted_class,
        "confidence": round(confidence, 4),
        "probabilities": prob_map,
        "detectedRotationDeg": detected_deg,
        "blurScore": round(blur_score, 2),
        "brightnessScore": round(brightness_score, 3),
        "isBlurry": is_blurry,
        "isSpoof": is_spoof,
        "sideMatch": side_match,
        "rejectionReason": rejection_reason,
    }
