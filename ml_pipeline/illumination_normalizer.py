#!/usr/bin/env python3
"""
Illumination-Invariant & Budget-Camera Preprocessing for Pakistani NADRA CNICs.

Runs in <15ms on CPU using OpenCV:
  1. Gray-World White Balance (clamped channel gains [0.75, 1.35])
  2. Adaptive Luminance Gamma Correction (from median CIE LAB L)
  3. LAB-Space CLAHE (clipLimit=2.2, tileGridSize=(8, 8))
  4. Edge-Preserving Bilateral Denoise + Mild Unsharp Mask
"""

from typing import Dict, Tuple

import cv2
import numpy as np


def _gray_world_white_balance(bgr: np.ndarray) -> np.ndarray:
    b_mean = float(np.mean(bgr[:, :, 0])) + 1e-5
    g_mean = float(np.mean(bgr[:, :, 1])) + 1e-5
    r_mean = float(np.mean(bgr[:, :, 2])) + 1e-5
    gray_mean = (b_mean + g_mean + r_mean) / 3.0

    b_gain = float(np.clip(gray_mean / b_mean, 0.75, 1.35))
    g_gain = float(np.clip(gray_mean / g_mean, 0.75, 1.35))
    r_gain = float(np.clip(gray_mean / r_mean, 0.75, 1.35))

    out = bgr.astype(np.float32)
    out[:, :, 0] *= b_gain
    out[:, :, 1] *= g_gain
    out[:, :, 2] *= r_gain
    return np.clip(out, 0, 255).astype(np.uint8)


def _apply_gamma_lut(l_channel: np.ndarray, gamma: float) -> np.ndarray:
    inv_gamma = 1.0 / max(gamma, 1e-3)
    table = np.array(
        [np.clip(((i / 255.0) ** inv_gamma) * 255.0, 0, 255) for i in range(256)],
        dtype=np.uint8,
    )
    return cv2.LUT(l_channel, table)


def normalize_for_cnic_inference(bgr_img: np.ndarray) -> Tuple[np.ndarray, Dict[str, float]]:
    """Normalizes extreme lighting, color casts, and budget-camera grain before inference."""
    if bgr_img is None or bgr_img.size == 0:
        raise ValueError("Empty image passed to normalize_for_cnic_inference")

    raw_gray = cv2.cvtColor(bgr_img, cv2.COLOR_BGR2GRAY)
    raw_brightness = float(np.mean(raw_gray) / 255.0)
    raw_std = float(np.std(raw_gray)) + 1e-5
    glare_ratio = float(np.mean(raw_gray > 242))

    # 1. Gray-World White Balance
    wb = _gray_world_white_balance(bgr_img)

    # 2. Adaptive Luminance Gamma Correction in CIE LAB
    lab = cv2.cvtColor(wb, cv2.COLOR_BGR2LAB)
    l_ch, a_ch, b_ch = cv2.split(lab)
    median_l = float(np.median(l_ch))

    if median_l < 95.0:
        gamma = float(np.clip(median_l / 130.0, 0.45, 0.92))
        l_ch = _apply_gamma_lut(l_ch, gamma)
    elif median_l > 180.0:
        gamma = float(np.clip(median_l / 155.0, 1.10, 1.45))
        l_ch = _apply_gamma_lut(l_ch, gamma)

    # 3. LAB-Space CLAHE (8x8 tiles neutralize split shadows)
    clahe = cv2.createCLAHE(clipLimit=2.2, tileGridSize=(8, 8))
    l_eq = clahe.apply(l_ch)
    merged_lab = cv2.merge((l_eq, a_ch, b_ch))
    balanced_bgr = cv2.cvtColor(merged_lab, cv2.COLOR_LAB2BGR)

    # 4. Edge-preserving bilateral denoise + mild unsharp mask
    denoised = cv2.bilateralFilter(balanced_bgr, d=5, sigmaColor=35, sigmaSpace=35)
    blurred = cv2.GaussianBlur(denoised, (0, 0), sigmaX=1.0)
    sharpened = cv2.addWeighted(denoised, 1.25, blurred, -0.25, 0)

    norm_gray = cv2.cvtColor(sharpened, cv2.COLOR_BGR2GRAY)
    norm_brightness = float(np.mean(norm_gray) / 255.0)
    norm_std = float(np.std(norm_gray))
    sharpness_score = float(cv2.Laplacian(norm_gray, cv2.CV_32F).var())

    metrics = {
        "rawBrightness": round(raw_brightness, 4),
        "normalizedBrightness": round(norm_brightness, 4),
        "contrastGain": round(norm_std / raw_std, 3),
        "sharpnessScore": round(sharpness_score, 2),
        "glareRatio": round(glare_ratio, 4),
    }
    return sharpened, metrics
