#!/usr/bin/env python3
"""
Illumination-Invariant & Budget-Camera OpenCV Preprocessing for NADRA CNIC Inference.
"""

from typing import Dict, Tuple
import cv2
import numpy as np


def _gray_world_white_balance(bgr: np.ndarray) -> np.ndarray:
    b, g, r = cv2.split(bgr.astype(np.float32))
    mean_b, mean_g, mean_r = float(np.mean(b)), float(np.mean(g)), float(np.mean(r))
    mean_gray = (mean_b + mean_g + mean_r) / 3.0
    if mean_gray < 1.0:
        return bgr
    gain_b = float(np.clip(mean_gray / max(mean_b, 1.0), 0.75, 1.35))
    gain_g = float(np.clip(mean_gray / max(mean_g, 1.0), 0.75, 1.35))
    gain_r = float(np.clip(mean_gray / max(mean_r, 1.0), 0.75, 1.35))
    balanced = cv2.merge([b * gain_b, g * gain_g, r * gain_r])
    return np.clip(balanced, 0, 255).astype(np.uint8)


def normalize_for_cnic_inference(bgr_img: np.ndarray) -> Tuple[np.ndarray, Dict[str, float]]:
    if bgr_img is None or bgr_img.size == 0:
        return bgr_img, {
            "rawBrightness": 0.0,
            "normalizedBrightness": 0.0,
            "contrastGain": 1.0,
            "sharpnessScore": 0.0,
            "glareRatio": 0.0,
        }

    gray_raw = cv2.cvtColor(bgr_img, cv2.COLOR_BGR2GRAY)
    raw_brightness = float(np.mean(gray_raw) / 255.0)
    raw_std = float(np.std(gray_raw)) + 1e-5
    sharpness_score = float(cv2.Laplacian(gray_raw, cv2.CV_64F).var())
    glare_ratio = float(np.mean(gray_raw >= 245))

    lab_probe = cv2.cvtColor(bgr_img, cv2.COLOR_BGR2LAB)
    median_l = float(np.median(lab_probe[:, :, 0]))
    is_low_light = median_l < 85.0

    # 1. Pre-stretch denoising on dark frames so gamma/CLAHE does not amplify ISO noise into fake moiré
    working = bgr_img.copy()
    if is_low_light:
        working = cv2.fastNlMeansDenoisingColored(working, None, h=9, hColor=9, templateWindowSize=7, searchWindowSize=15)

    # 2. Clamped Gray-World white balance (neutralizes 2700K tungsten / 6500K cool LED casts)
    wb_bgr = _gray_world_white_balance(working)

    # 3. Adaptive CIE LAB gamma LUT + gentle CLAHE
    lab = cv2.cvtColor(wb_bgr, cv2.COLOR_BGR2LAB)
    l_chan, a_chan, b_chan = cv2.split(lab)
    med_l = float(np.median(l_chan))

    if med_l < 95.0:
        gamma = float(np.clip(np.log(128.0 / 255.0) / np.log(max(med_l, 18.0) / 255.0), 0.45, 0.85))
        lut = np.array([((i / 255.0) ** gamma) * 255.0 for i in range(256)], dtype=np.uint8)
        l_chan = cv2.LUT(l_chan, lut)
    elif med_l > 180.0:
        gamma = float(np.clip(np.log(145.0 / 255.0) / np.log(min(med_l, 245.0) / 255.0), 1.15, 1.75))
        lut = np.array([((i / 255.0) ** gamma) * 255.0 for i in range(256)], dtype=np.uint8)
        l_chan = cv2.LUT(l_chan, lut)

    clahe_clip = 1.25 if is_low_light else 2.0
    clahe = cv2.createCLAHE(clipLimit=clahe_clip, tileGridSize=(8, 8))
    l_chan = clahe.apply(l_chan)

    merged = cv2.cvtColor(cv2.merge([l_chan, a_chan, b_chan]), cv2.COLOR_LAB2BGR)

    # 4. Bilateral smoothing + conditional unsharp mask (disabled in low light to avoid sharpening noise)
    denoised = cv2.bilateralFilter(merged, d=5, sigmaColor=30, sigmaSpace=30)
    if is_low_light:
        final_bgr = denoised
    else:
        blurred = cv2.GaussianBlur(denoised, (0, 0), sigmaX=1.0)
        final_bgr = cv2.addWeighted(denoised, 1.18, blurred, -0.18, 0)

    gray_norm = cv2.cvtColor(final_bgr, cv2.COLOR_BGR2GRAY)
    norm_brightness = float(np.mean(gray_norm) / 255.0)
    contrast_gain = float((np.std(gray_norm) + 1e-5) / raw_std)

    return final_bgr, {
        "rawBrightness": round(raw_brightness, 4),
        "normalizedBrightness": round(norm_brightness, 4),
        "contrastGain": round(contrast_gain, 3),
        "sharpnessScore": round(sharpness_score, 2),
        "glareRatio": round(glare_ratio, 4),
    }
