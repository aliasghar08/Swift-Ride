#!/usr/bin/env python3
"""
3-Model Self-Trained NADRA Verification & Bilingual OCR Server:
1. Dual-Head EfficientNet-B0 (Orientation-Weighted Card Class + 4-Angle TTA)
2. Card Deskew + MobileNetV3-Small FPN Zone Detector (nadra_zone_detector.onnx)
3. Multi-Crop Bilingual English + Urdu ResNet-BiLSTM-CTC OCR (nadra_crnn_bilingual.onnx)
"""

import base64
from datetime import datetime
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

app = FastAPI(title="SwiftRide 3-Model Self-Trained NADRA Suite", version="3.1.0")


class PredictRequest(BaseModel):
    imageBase64: str
    mimeType: Optional[str] = "image/jpeg"
    docType: Optional[str] = "cnic_front"


def _normalize_urdu_digits(raw: str) -> str:
    trans = str.maketrans("۰۱۲۳۴۵۶۷۸۹٠١٢٣٤٥٦٧٨٩", "01234567890123456789")
    return raw.translate(trans)


def _repair_cnic_digits(raw: str) -> str:
    """Maps common CTC visual lookalikes in numeric CNIC strips and recovers hyphenless 13-digit CNICs."""
    s = _normalize_urdu_digits(raw)
    confusables = str.maketrans({
        "O": "0", "o": "0", "Q": "0", "D": "0",
        "I": "1", "l": "1", "|": "1", "!": "1",
        "Z": "2", "z": "2",
        "S": "5", "s": "5",
        "G": "6", "b": "6",
        "T": "7",
        "B": "8",
        "g": "9", "q": "9",
    })
    s = s.translate(confusables)
    cleaned = re.sub(r"[^0-9\-]", "", s)
    if re.search(r"([1-7]\d{4})-(\d{7})-(\d)", cleaned):
        return cleaned
    digits_only = re.sub(r"[^0-9]", "", cleaned)
    m13 = re.search(r"([1-7]\d{4})(\d{7})(\d)", digits_only)
    if m13:
        return f"{m13.group(1)}-{m13.group(2)}-{m13.group(3)}"
    return cleaned


def _compute_blur_and_brightness(img: Image.Image) -> Tuple[float, float]:
    gray = img.convert("L")
    arr = np.asarray(gray, dtype=np.float32)
    brightness = float(np.mean(arr) / 255.0)
    edges = gray.filter(ImageFilter.FIND_EDGES)
    edge_arr = np.asarray(edges, dtype=np.float32)
    blur_score = float(np.var(edge_arr))
    return blur_score, brightness


def _run_4_angle_tta(img: Image.Image) -> Tuple[str, float, Dict[str, float], int, Image.Image]:
    rgb = img.convert("RGB")
    if _MODEL is None:
        return "cnic_front", 0.85, {"cnic_front": 0.85, "cnic_back": 0.05, "screen_spoof": 0.05, "non_cnic": 0.05}, 0, rgb

    rotated_pils = [
        rgb,
        rgb.rotate(-90, expand=True),
        rgb.rotate(180, expand=True),
        rgb.rotate(-270, expand=True),
    ]
    batch = torch.stack([_NORM_TF(v) for v in rotated_pils], dim=0).to(_DEVICE)

    with torch.no_grad():
        cls_logits, orient_logits = _MODEL(batch)
        cls_probs = torch.softmax(cls_logits, dim=1)
        orient_probs = torch.softmax(orient_logits, dim=1)

        view_weights = orient_probs[0]
        upright_idx = int(torch.argmax(view_weights).item())
        detected_deg = ORIENTATIONS[upright_idx]

        weighted_cls = (view_weights.unsqueeze(1) * cls_probs).sum(dim=0)
        blended_cls = (0.85 * weighted_cls + 0.15 * cls_probs[upright_idx]).cpu().tolist()

    prob_map = {cls_name: round(float(p), 4) for cls_name, p in zip(CLASSES, blended_cls)}
    best_idx = int(np.argmax(blended_cls))
    return CLASSES[best_idx], float(blended_cls[best_idx]), prob_map, detected_deg, rotated_pils[upright_idx]


def _estimate_text_line_skew_deg(gray: np.ndarray) -> float:
    """Estimates card skew from horizontal text-band contours when whole-card edges are obscured."""
    thresh = cv2.adaptiveThreshold(
        gray, 255, cv2.ADAPTIVE_THRESH_GAUSSIAN_C, cv2.THRESH_BINARY_INV, 25, 11
    )
    kernel = cv2.getStructuringElement(cv2.MORPH_RECT, (18, 3))
    dilated = cv2.dilate(thresh, kernel, iterations=1)
    contours, _ = cv2.findContours(dilated, cv2.RETR_EXTERNAL, cv2.CHAIN_APPROX_SIMPLE)
    angles: List[float] = []
    for cnt in contours:
        if cv2.contourArea(cnt) < 80:
            continue
        rect = cv2.minAreaRect(cnt)
        rw, rh = rect[1]
        if rw < 15 and rh < 15:
            continue
        ang = float(rect[2])
        if rw < rh:
            ang = ang - 90.0
        if ang > 45.0:
            ang -= 90.0
        elif ang < -45.0:
            ang += 90.0
        if -22.0 <= ang <= 22.0:
            angles.append(ang)
    return float(np.median(angles)) if angles else 0.0


def _embed_in_padded_zone_canvas(card_img: Image.Image) -> Image.Image:
    """Embeds rectified card in a 320x320 padded canvas matching zone-detector training scale (~0.84)."""
    cw, ch = card_img.size
    target_w = int(ZONE_SIZE * 0.84)
    target_h = max(40, int(target_w * (ch / max(1, cw))))
    if target_h > ZONE_SIZE - 16:
        target_h = ZONE_SIZE - 16
        target_w = max(40, int(target_h * (cw / max(1, ch))))
    resized = card_img.convert("RGB").resize((target_w, target_h), Image.Resampling.BICUBIC)
    canvas = Image.new("RGB", (ZONE_SIZE, ZONE_SIZE), (128, 128, 128))
    px = (ZONE_SIZE - target_w) // 2
    py = (ZONE_SIZE - target_h) // 2
    canvas.paste(resized, (px, py))
    return canvas


def _localize_and_deskew_card(upright: Image.Image) -> Image.Image:
    """
    Detects the rectangular CNIC card boundary (with text-line skew fallback for split
    shadows or dark edges) and warps it to an axis-aligned 460x290 card frame.
    """
    rgb_arr = np.asarray(upright, dtype=np.uint8)
    h, w = rgb_arr.shape[:2]
    gray = cv2.cvtColor(rgb_arr, cv2.COLOR_RGB2GRAY)
    blur = cv2.GaussianBlur(gray, (5, 5), 0)

    edges = cv2.Canny(blur, 40, 130)
    edges = cv2.dilate(edges, np.ones((3, 3), np.uint8), iterations=1)
    contours, _ = cv2.findContours(edges, cv2.RETR_EXTERNAL, cv2.CHAIN_APPROX_SIMPLE)

    best_rect = None
    best_area = 0.0
    img_area = float(w * h)

    for cnt in contours:
        area = cv2.contourArea(cnt)
        if area < 0.35 * img_area or area > 0.98 * img_area:
            continue
        rect = cv2.minAreaRect(cnt)
        rw, rh = rect[1]
        if rw < 10 or rh < 10:
            continue
        long_side, short_side = max(rw, rh), min(rw, rh)
        aspect = long_side / short_side
        if 1.35 <= aspect <= 1.85 and area > best_area:
            best_area = area
            best_rect = rect

    if best_rect is None:
        skew_deg = _estimate_text_line_skew_deg(gray)
        if abs(skew_deg) > 1.0:
            mat = cv2.getRotationMatrix2D((w / 2.0, h / 2.0), skew_deg, 1.0)
            rotated = cv2.warpAffine(rgb_arr, mat, (w, h), flags=cv2.INTER_CUBIC, borderMode=cv2.BORDER_REPLICATE)
            return Image.fromarray(rotated, mode="RGB")
        return upright

    box = cv2.boxPoints(best_rect).astype(np.float32)
    s = box.sum(axis=1)
    diff = np.diff(box, axis=1).reshape(-1)
    ordered = np.zeros((4, 2), dtype=np.float32)
    ordered[0] = box[np.argmin(s)]
    ordered[2] = box[np.argmax(s)]
    ordered[1] = box[np.argmin(diff)]
    ordered[3] = box[np.argmax(diff)]

    dx = ordered[1][0] - ordered[0][0]
    dy = ordered[1][1] - ordered[0][1]
    angle_deg = abs(float(np.degrees(np.arctan2(dy, dx))))
    if angle_deg > 22.0:
        return upright

    dst_w, dst_h = 460, 290
    dst_pts = np.array([[0, 0], [dst_w - 1, 0], [dst_w - 1, dst_h - 1], [0, dst_h - 1]], dtype=np.float32)
    M = cv2.getPerspectiveTransform(ordered, dst_pts)
    warped = cv2.warpPerspective(rgb_arr, M, (dst_w, dst_h), flags=cv2.INTER_CUBIC, borderMode=cv2.BORDER_REPLICATE)
    return Image.fromarray(warped, mode="RGB")


def _greedy_ctc_decode(logits: np.ndarray) -> Tuple[str, float]:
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


def _decode_crop(card_img: Image.Image, box: Tuple[int, int, int, int], use_adaptive_fusion: bool = False) -> Tuple[str, float]:
    assert _CRNN_SESS is not None
    crop = card_img.crop(box).convert("L").resize((OCR_W, OCR_H), Image.Resampling.BICUBIC)
    norm_u8 = np.asarray(crop, dtype=np.uint8)
    if use_adaptive_fusion:
        adap_u8 = cv2.adaptiveThreshold(
            norm_u8, 255, cv2.ADAPTIVE_THRESH_GAUSSIAN_C, cv2.THRESH_BINARY, 19, 8
        )
        fused = (0.65 * norm_u8.astype(np.float32) + 0.35 * adap_u8.astype(np.float32))
        c_arr = (fused / 255.0 - 0.5) / 0.5
    else:
        c_arr = (norm_u8.astype(np.float32) / 255.0 - 0.5) / 0.5
    logits = _CRNN_SESS.run(None, {"strip": c_arr[None, None, ...]})[0]
    return _greedy_ctc_decode(logits)


_VALID_DATE_RE = re.compile(
    r"\b(0[1-9]|[12]\d|3[01])[./-](0[1-9]|1[0-2])[./-](19\d{2}|20\d{2})\b"
)


def _extract_valid_date(raw_text: str) -> Optional[str]:
    """Extracts a valid DD.MM.YYYY / DD/MM/YYYY / DD-MM-YYYY calendar date, or None."""
    if not raw_text:
        return None
    normalized = _normalize_urdu_digits(raw_text)
    for m in _VALID_DATE_RE.finditer(normalized):
        day, month, year = int(m.group(1)), int(m.group(2)), int(m.group(3))
        try:
            datetime(year, month, day)
            return f"{day:02d}.{month:02d}.{year:04d}"
        except ValueError:
            continue
    return None


def _run_zone_and_crnn_ocr(upright: Image.Image) -> Tuple[Dict[str, Any], float]:
    if _ZONE_SESS is None or _CRNN_SESS is None or not _CRNN_VOCAB:
        return {}, 0.0

    card_img = _localize_and_deskew_card(upright)
    z_img = _embed_in_padded_zone_canvas(card_img)
    z_arr = np.asarray(z_img, dtype=np.float32) / 255.0
    mean = np.array([0.485, 0.456, 0.406], dtype=np.float32)
    std = np.array([0.229, 0.224, 0.225], dtype=np.float32)
    z_arr = ((z_arr - mean) / std).transpose(2, 0, 1)[None, ...]

    zones_out = _ZONE_SESS.run(None, {"image": z_arr})[0][0]
    iw, ih = z_img.size
    raw_fields: Dict[str, str] = {}
    confs: List[float] = []

    for cls_idx, zone_name in enumerate(ZONE_CLASSES[:5]):
        cx, cy, w, h = zones_out[cls_idx, 1:5]
        pad_x = max(0.015, float(w) * 0.06)
        pad_y = max(0.008, float(h) * 0.09)
        x1 = max(0, int((float(cx) - float(w) / 2.0 - pad_x) * iw))
        y1 = max(0, int((float(cy) - float(h) / 2.0 - pad_y) * ih))
        x2 = min(iw, int((float(cx) + float(w) / 2.0 + pad_x) * iw))
        y2 = min(ih, int((float(cy) + float(h) / 2.0 + pad_y) * ih))
        if x2 - x1 < 8 or y2 - y1 < 4:
            continue

        txt, conf = _decode_crop(z_img, (x1, y1, x2, y2))

        if zone_name == "cnic_number":
            repaired = _repair_cnic_digits(txt)
            if not re.search(r"([1-7]\d{4})-?(\d{7})-?(\d)", repaired) or conf < 0.85:
                dy_shift = max(2, int((y2 - y1) * 0.14))
                dx_pad = max(3, int((x2 - x1) * 0.04))
                candidates = [
                    ((x1, y1, x2, y2), True),
                    ((max(0, x1 - dx_pad), y1, min(iw, x2 + dx_pad), y2), False),
                    ((max(0, x1 - dx_pad), y1, min(iw, x2 + dx_pad), y2), True),
                    ((x1, max(0, y1 - dy_shift), x2, max(y1 + 6, y2 - dy_shift)), False),
                    ((x1, min(ih - 6, y1 + dy_shift), x2, min(ih, y2 + dy_shift)), False),
                ]
                best_txt, best_conf, best_valid = txt, conf, bool(re.search(r"([1-7]\d{4})-?(\d{7})-?(\d)", repaired))
                for c_box, use_adap in candidates:
                    c_txt, c_conf = _decode_crop(z_img, c_box, use_adaptive_fusion=use_adap)
                    c_valid = bool(re.search(r"([1-7]\d{4})-?(\d{7})-?(\d)", _repair_cnic_digits(c_txt)))
                    if (c_valid and not best_valid) or (c_valid == best_valid and c_conf > best_conf):
                        best_txt, best_conf, best_valid = c_txt, c_conf, c_valid
                txt, conf = best_txt, best_conf

        txt = _normalize_urdu_digits(txt)
        if zone_name == "issue_expiry" and (y2 - y1) >= 12:
            mid_y = y1 + (y2 - y1) // 2
            top_txt, top_conf = _decode_crop(z_img, (x1, y1, x2, mid_y))
            bot_txt, bot_conf = _decode_crop(z_img, (x1, mid_y, x2, y2))
            top_txt = _normalize_urdu_digits(top_txt)
            bot_txt = _normalize_urdu_digits(bot_txt)
            raw_fields["issue_date_raw"] = top_txt
            raw_fields["expiry_date_raw"] = bot_txt
            split_confs = [c for c in (top_conf, bot_conf) if c > 0]
            if split_confs:
                conf = float(np.mean(split_confs))
        raw_fields[zone_name] = txt
        if conf > 0:
            confs.append(conf)

    cnic_repaired = _repair_cnic_digits(raw_fields.get("cnic_number", ""))
    cnic_match = re.search(r"([1-7]\d{4})-?(\d{7})-?(\d)", cnic_repaired)
    cnic_norm = f"{cnic_match.group(1)}-{cnic_match.group(2)}-{cnic_match.group(3)}" if cnic_match else None
    gender = None
    if cnic_norm:
        gender = "male" if int(cnic_norm[-1]) % 2 == 1 else "female"

    exp_raw = raw_fields.get("issue_expiry", "")
    issue_raw = raw_fields.get("issue_date_raw", "")
    expiry_split_raw = raw_fields.get("expiry_date_raw", "")
    combined_exp = f"{issue_raw} {expiry_split_raw} {exp_raw}"
    is_lifetime = "lifetime" in combined_exp.lower() or "تاحیات" in combined_exp

    dob_clean = _extract_valid_date(raw_fields.get("dob", ""))
    issue_clean = _extract_valid_date(issue_raw)
    expiry_clean = None if is_lifetime else (
        _extract_valid_date(expiry_split_raw) or _extract_valid_date(exp_raw)
    )

    extracted: Dict[str, Any] = {
        "cnicNumber": cnic_norm,
        "fullName": raw_fields.get("full_name") or None,
        "fatherName": raw_fields.get("father_name") or None,
        "dateOfBirth": dob_clean,
        "issueDate": issue_clean,
        "expiryDate": expiry_clean,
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

    raw_bgr = cv2.cvtColor(np.asarray(raw_img, dtype=np.uint8), cv2.COLOR_RGB2BGR)
    norm_bgr, norm_metrics = normalize_for_cnic_inference(raw_bgr)
    norm_img = Image.fromarray(cv2.cvtColor(norm_bgr, cv2.COLOR_BGR2RGB))

    predicted_class, confidence, prob_map, detected_deg, upright_img = _run_4_angle_tta(norm_img)

    spoof_threshold = 0.93 if brightness_score < 0.20 else 0.80
    if predicted_class == "screen_spoof" and confidence < spoof_threshold:
        cnic_candidates = {k: prob_map[k] for k in ("cnic_front", "cnic_back", "non_cnic")}
        best_alt = max(cnic_candidates, key=cnic_candidates.get)
        if cnic_candidates[best_alt] >= 0.15:
            predicted_class = best_alt
            confidence = float(cnic_candidates[best_alt])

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
        extracted_fields, ocr_confidence = _run_zone_and_crnn_ocr(upright_img)
        if not extracted_fields.get("cnicNumber"):
            alt_fields, alt_conf = _run_zone_and_crnn_ocr(upright_img.rotate(180, expand=True))
            if alt_fields.get("cnicNumber") or alt_conf > ocr_confidence:
                extracted_fields, ocr_confidence = alt_fields, alt_conf

    rejection_reason: Optional[str] = None
    if is_blurry:
        rejection_reason = "Image is too blurry for reliable CNIC extraction. Hold steady in good lighting."
    elif is_spoof and confidence >= spoof_threshold:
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
