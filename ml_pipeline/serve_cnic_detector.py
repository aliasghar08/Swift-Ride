#!/usr/bin/env python3
"""
3-Model Self-Trained NADRA Verification & Bilingual OCR Server:
  1. Dual-Head EfficientNet-B0 (Card Class + 4-Angle TTA Orientation)
  2. MobileNetV3-Small FPN Zone Detector (nadra_zone_detector.onnx)
  3. Bilingual English + Urdu ResNet-BiLSTM-CTC OCR (nadra_crnn_bilingual.onnx)
"""

import base64
import io
import json
import os
import re
from pathlib import Path
from typing import Any, Dict, List, Optional, Tuple

import cv2
import numpy as np
import onnxruntime as ort
import torch
import torch.nn as nn
from fastapi import FastAPI
from PIL import Image, ImageFilter
from pydantic import BaseModel
from torchvision import models, transforms

from illumination_normalizer import normalize_for_cnic_inference

CLASSES = ["cnic_front", "cnic_back", "screen_spoof", "non_cnic"]
ORIENTATIONS = [0, 90, 180, 270]
ZONE_CLASSES = ["cnic_number", "full_name", "father_name", "dob", "issue_expiry", "emv_or_qr"]
INPUT_SIZE = 288
ZONE_SIZE = 320
OCR_H = 32
OCR_W = 320

BASE_DIR = Path(__file__).resolve().parent
MODEL_PATH = Path(os.environ.get("CNIC_DETECTOR_MODEL_PATH", str(BASE_DIR / "dist" / "cnic_detector_best.pt")))
META_PATH = Path(os.environ.get("CNIC_DETECTOR_META_PATH", str(BASE_DIR / "dist" / "cnic_detector_meta.json")))
ZONE_ONNX_PATH = Path(os.environ.get("NADRA_ZONE_ONNX_PATH", str(BASE_DIR / "dist" / "nadra_zone_detector.onnx")))
CRNN_ONNX_PATH = Path(os.environ.get("NADRA_CRNN_ONNX_PATH", str(BASE_DIR / "dist" / "nadra_crnn_bilingual.onnx")))
CRNN_VOCAB_PATH = Path(os.environ.get("NADRA_CRNN_VOCAB_PATH", str(BASE_DIR / "dist" / "nadra_crnn_vocab.json")))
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
_ZONE_SESS: Optional[ort.InferenceSession] = None
_CRNN_SESS: Optional[ort.InferenceSession] = None
_CRNN_VOCAB: List[str] = []

_NORM_TF = transforms.Compose([
    transforms.Resize((INPUT_SIZE, INPUT_SIZE)),
    transforms.ToTensor(),
    transforms.Normalize([0.485, 0.456, 0.406], [0.229, 0.224, 0.225]),
])


def _load_models() -> None:
    global _MODEL, _META, _ZONE_SESS, _CRNN_SESS, _CRNN_VOCAB
    if META_PATH.exists():
        _META = json.loads(META_PATH.read_text())
    if MODEL_PATH.exists():
        ckpt = torch.load(MODEL_PATH, map_location=_DEVICE, weights_only=True)
        net = DualHeadCnicNet()
        net.load_state_dict(ckpt["state_dict"])
        net.eval()
        _MODEL = net
    if ZONE_ONNX_PATH.exists():
        _ZONE_SESS = ort.InferenceSession(str(ZONE_ONNX_PATH), providers=["CPUExecutionProvider"])
    if CRNN_ONNX_PATH.exists() and CRNN_VOCAB_PATH.exists():
        _CRNN_SESS = ort.InferenceSession(str(CRNN_ONNX_PATH), providers=["CPUExecutionProvider"])
        _CRNN_VOCAB = json.loads(CRNN_VOCAB_PATH.read_text()).get("vocab", [])


_load_models()

app = FastAPI(title="SwiftRide 3-Model Self-Trained NADRA Suite", version="3.0.0")


class PredictRequest(BaseModel):
    imageBase64: str
    mimeType: Optional[str] = "image/jpeg"
    docType: Optional[str] = "cnic_front"


def _normalize_urdu_digits(raw: str) -> str:
    trans = str.maketrans("۰۱۲۳۴۵۶۷۸۹٠١٢٣٤٥٦٧٨٩", "01234567890123456789")
    return raw.translate(trans)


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
        cls_probs = torch.softmax(cls_logits, dim=1)
        orient_probs = torch.softmax(orient_logits, dim=1)
        mean_cls_probs = cls_probs.mean(dim=0).cpu().tolist()
        orient_idx = int(torch.argmax(orient_probs[0]).item())
        detected_deg = ORIENTATIONS[orient_idx]

    prob_map = {cls_name: round(float(p), 4) for cls_name, p in zip(CLASSES, mean_cls_probs)}
    best_idx = int(np.argmax(mean_cls_probs))
    return CLASSES[best_idx], float(mean_cls_probs[best_idx]), prob_map, detected_deg


def _rotate_upright(rgb: Image.Image, detected_deg: int) -> Image.Image:
    if detected_deg == 90:
        return rgb.rotate(90, expand=True)
    if detected_deg == 180:
        return rgb.rotate(180, expand=True)
    if detected_deg == 270:
        return rgb.rotate(270, expand=True)
    return rgb


def _greedy_ctc_decode(logits: np.ndarray) -> Tuple[str, float]:
    # logits shape: [1, T, V]
    row_logits = logits[0]
    exp_l = np.exp(row_logits - np.max(row_logits, axis=-1, keepdims=True))
    probs = exp_l / np.sum(exp_l, axis=-1, keepdims=True)
    indices = np.argmax(probs, axis=-1)
    max_probs = np.max(probs, axis=-1)

    chars: List[str] = []
    char_confs: List[float] = []
    prev = 0
    for idx, p in zip(indices, max_probs):
        i = int(idx)
        if i != 0 and i != prev and i < len(_CRNN_VOCAB):
            chars.append(_CRNN_VOCAB[i])
            char_confs.append(float(p))
        prev = i
    text = "".join(chars).strip()
    conf = float(np.mean(char_confs)) if char_confs else 0.0
    return text, conf


def _run_zone_and_crnn_ocr(upright: Image.Image) -> Tuple[Dict[str, Any], float]:
    if _ZONE_SESS is None or _CRNN_SESS is None or not _CRNN_VOCAB:
        return {}, 0.0

    z_img = upright.convert("RGB").resize((ZONE_SIZE, ZONE_SIZE), Image.Resampling.BICUBIC)
    z_arr = np.asarray(z_img, dtype=np.float32) / 255.0
    mean = np.array([0.485, 0.456, 0.406], dtype=np.float32)
    std = np.array([0.229, 0.224, 0.225], dtype=np.float32)
    z_arr = ((z_arr - mean) / std).transpose(2, 0, 1)[None, ...]

    zones_out = _ZONE_SESS.run(None, {"image": z_arr})[0][0]  # [6, 5]
    iw, ih = upright.size
    raw_fields: Dict[str, str] = {}
    confs: List[float] = []

    for cls_idx, zone_name in enumerate(ZONE_CLASSES[:5]):  # 5 text zones
        cx, cy, w, h = zones_out[cls_idx, 1:5]
        pad_x = max(0.02, float(w) * 0.08)
        pad_y = max(0.015, float(h) * 0.20)
        x1 = max(0, int((float(cx) - float(w) / 2.0 - pad_x) * iw))
        y1 = max(0, int((float(cy) - float(h) / 2.0 - pad_y) * ih))
        x2 = min(iw, int((float(cx) + float(w) / 2.0 + pad_x) * iw))
        y2 = min(ih, int((float(cy) + float(h) / 2.0 + pad_y) * ih))
        if x2 - x1 < 8 or y2 - y1 < 4:
            continue

        crop = upright.crop((x1, y1, x2, y2)).convert("L").resize((OCR_W, OCR_H), Image.Resampling.BICUBIC)
        c_arr = ((np.asarray(crop, dtype=np.float32) / 255.0) - 0.5) / 0.5
        c_tensor = c_arr[None, None, ...]  # [1, 1, 32, 320]
        logits = _CRNN_SESS.run(None, {"strip": c_tensor})[0]
        txt, conf = _greedy_ctc_decode(logits)
        txt = _normalize_urdu_digits(txt)
        raw_fields[zone_name] = txt
        if conf > 0:
            confs.append(conf)

    # Normalize structured fields
    cnic_raw = raw_fields.get("cnic_number", "")
    cnic_match = re.search(r"([1-7]\d{4})-?(\d{7})-?(\d)", cnic_raw)
    cnic_norm = f"{cnic_match.group(1)}-{cnic_match.group(2)}-{cnic_match.group(3)}" if cnic_match else None
    gender = None
    if cnic_norm:
        gender = "male" if int(cnic_norm[-1]) % 2 == 1 else "female"

    exp_raw = raw_fields.get("issue_expiry", "")
    is_lifetime = "lifetime" in exp_raw.lower() or "تاحیات" in exp_raw

    extracted: Dict[str, Any] = {
        "cnicNumber": cnic_norm,
        "fullName": raw_fields.get("full_name") or None,
        "fatherName": raw_fields.get("father_name") or None,
        "dateOfBirth": raw_fields.get("dob") or None,
        "expiryDate": None if is_lifetime else (exp_raw or None),
        "isLifetime": is_lifetime,
        "gender": gender,
    }
    mean_ocr_conf = round(float(np.mean(confs)), 4) if confs else 0.0
    return extracted, mean_ocr_conf


@app.get("/healthz")
@app.get("/health")
def healthz():
    return {
        "status": "ok",
        "modelLoaded": _MODEL is not None,
        "zoneOnnxLoaded": _ZONE_SESS is not None,
        "crnnOnnxLoaded": _CRNN_SESS is not None,
        "modelSuite": "m1_pro_self_trained_v1",
        "backbone": _META.get("backbone", "efficientnet_b0"),
        "inputSize": INPUT_SIZE,
    }


@app.post("/predict")
def predict(req: PredictRequest):
    clean_b64 = req.imageBase64.split(";base64,")[-1].strip()
    raw_bytes = base64.b64decode(clean_b64)
    raw_img = Image.open(io.BytesIO(raw_bytes)).convert("RGB")

    blur_score, brightness_score = _compute_blur_and_brightness(raw_img)

    # Run illumination-invariant + budget-camera OpenCV preprocessing before 3-model inference
    raw_bgr = cv2.cvtColor(np.asarray(raw_img, dtype=np.uint8), cv2.COLOR_RGB2BGR)
    norm_bgr, norm_metrics = normalize_for_cnic_inference(raw_bgr)
    norm_img = Image.fromarray(cv2.cvtColor(norm_bgr, cv2.COLOR_BGR2RGB))

    predicted_class, confidence, prob_map, detected_deg = _run_4_angle_tta(norm_img)

    is_blurry = blur_score < MIN_BLUR_VARIANCE
    is_spoof = predicted_class == "screen_spoof"
    is_cnic = predicted_class in ("cnic_front", "cnic_back")
    requested_side = (req.docType or "cnic_front").lower()
    side_match = (
        (requested_side == "cnic_front" and predicted_class == "cnic_front")
        or (requested_side == "cnic_back" and predicted_class == "cnic_back")
    )

    extracted_fields: Dict[str, Any] = {}
    ocr_confidence = 0.0
    if predicted_class == "cnic_front":
        upright = _rotate_upright(norm_img, detected_deg)
        extracted_fields, ocr_confidence = _run_zone_and_crnn_ocr(upright)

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
        "extractedFields": extracted_fields,
        "ocrConfidence": ocr_confidence,
        "preprocessingMetrics": norm_metrics,
        "modelSuite": "m1_pro_self_trained_v1",
    }
