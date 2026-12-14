#!/usr/bin/env python3
"""
10-Scenario Extreme Lighting & Budget Camera Stress Benchmark for SwiftRide's 3-Model CNIC Suite.

Tests 110 unseen Pakistani CNIC Front & Back cards across 10 scenarios locally AND
sends live HTTP requests to the deployed Cloud Run `/predict` endpoint.
"""

import base64
import io
import json
import random
import re
import time
import urllib.request
from pathlib import Path
from typing import Dict, List, Tuple

import cv2
import numpy as np
from PIL import Image, ImageDraw, ImageEnhance, ImageFilter

from generate_cnic_dataset import (
    _compose_on_scene,
    _render_cnic_back_card,
    _render_cnic_front_card,
    _render_non_cnic,
    apply_budget_and_extreme_lighting,
)
from illumination_normalizer import normalize_for_cnic_inference
import serve_cnic_detector as srv

LIVE_PREDICT_URL = "https://cnic-detector-113634488038.us-central1.run.app/predict"

SCENARIOS = [
    "ideal_daylight",
    "night_dim_0.28x_iso_noise",
    "harsh_sunlight_1.55x",
    "split_shadow_gradient",
    "warm_tungsten_2700k",
    "cool_led_6500k",
    "specular_flash_glare",
    "budget_5mp_fixed_focus",
    "budget_whatsapp_recompressed",
    "rotated_90_180_270_dim_tilt",
]


def _render_unseen_front_with_gt(rng: random.Random) -> Tuple[Image.Image, str]:
    # Render a clean front card with known CNIC number on a 460x290 canvas
    card, _ = _render_cnic_front_card(rng)
    return card, "cnic_front"


def _apply_scenario(img: Image.Image, scenario: str, rng: random.Random) -> Image.Image:
    if scenario == "ideal_daylight":
        return img
    if scenario == "night_dim_0.28x_iso_noise":
        arr = np.asarray(img, dtype=np.float32) * 0.28
        noise = np.random.default_rng(rng.randint(0, 999999)).normal(0.0, 12.0, size=arr.shape)
        return Image.fromarray(np.clip(arr + noise, 0, 255).astype(np.uint8), mode="RGB")
    if scenario == "harsh_sunlight_1.55x":
        arr = np.clip(np.asarray(img, dtype=np.float32) * 1.55, 0, 255).astype(np.uint8)
        return ImageEnhance.Contrast(Image.fromarray(arr, mode="RGB")).enhance(0.82)
    if scenario == "split_shadow_gradient":
        return apply_budget_and_extreme_lighting(img, "split_shadow", rng)
    if scenario == "warm_tungsten_2700k":
        return apply_budget_and_extreme_lighting(img, "warm_tungsten", rng)
    if scenario == "cool_led_6500k":
        return apply_budget_and_extreme_lighting(img, "cool_led", rng)
    if scenario == "specular_flash_glare":
        return apply_budget_and_extreme_lighting(img, "specular_glare", rng)
    if scenario == "budget_5mp_fixed_focus":
        small = img.resize((640, 400), Image.Resampling.BILINEAR).filter(ImageFilter.GaussianBlur(radius=0.8))
        buf = io.BytesIO()
        small.save(buf, format="JPEG", quality=25)
        buf.seek(0)
        return Image.open(buf).convert("RGB").resize(img.size, Image.Resampling.BICUBIC)
    if scenario == "budget_whatsapp_recompressed":
        small = img.resize((480, 300), Image.Resampling.BILINEAR)
        buf = io.BytesIO()
        small.save(buf, format="JPEG", quality=18)
        buf.seek(0)
        return Image.open(buf).convert("RGB").resize(img.size, Image.Resampling.BICUBIC)
    if scenario == "rotated_90_180_270_dim_tilt":
        deg = rng.choice([90, 180, 270])
        dim = apply_budget_and_extreme_lighting(img, "night_dim", rng)
        return dim.rotate(-deg, expand=True)
    return img


def _run_local_benchmark() -> List[Dict[str, object]]:
    rng = random.Random(7777)
    rows: List[Dict[str, object]] = []

    for scenario in SCENARIOS:
        total = 11  # 11 * 10 = 110 unseen cards
        card_hits = 0
        cnic_valid_count = 0
        front_count = 0
        latencies_ms: List[float] = []
        ocr_confs: List[float] = []

        for i in range(total):
            is_front = i < 8  # 8 front + 3 back per scenario
            if is_front:
                base_card, expected_cls = _render_unseen_front_with_gt(rng)
                front_count += 1
            else:
                base_card, _ = _render_cnic_back_card(rng)
                expected_cls = "cnic_back"

            tilt = rng.uniform(-10.0, 10.0) if scenario == "rotated_90_180_270_dim_tilt" else rng.uniform(-5.0, 5.0)
            composed = _compose_on_scene(base_card, rng, tilt_deg=tilt, scale=rng.uniform(0.76, 0.92), perspective=False)
            stressed = _apply_scenario(composed, scenario, rng)

            buf = io.BytesIO()
            stressed.save(buf, format="JPEG", quality=90)
            b64 = base64.b64encode(buf.getvalue()).decode("ascii")

            t0 = time.perf_counter()
            res = srv.predict(srv.PredictRequest(imageBase64=b64, mimeType="image/jpeg", docType=expected_cls))
            lat_ms = (time.perf_counter() - t0) * 1000.0
            latencies_ms.append(lat_ms)

            if res["predictedClass"] == expected_cls:
                card_hits += 1
            if is_front:
                ocr_confs.append(float(res.get("ocrConfidence", 0.0)))
                ef = res.get("extractedFields") or {}
                cnic = ef.get("cnicNumber")
                if isinstance(cnic, str) and re.match(r"^[1-7]\d{4}-\d{7}-\d$", cnic):
                    cnic_valid_count += 1

        p95_ms = float(np.percentile(latencies_ms, 95))
        rows.append(
            {
                "scenario": scenario,
                "samples": total,
                "cardAcc": round(100.0 * card_hits / total, 1),
                "cnicStructPct": round(100.0 * cnic_valid_count / max(1, front_count), 1),
                "meanOcrConf": round(float(np.mean(ocr_confs)), 3),
                "p95LatencyMs": round(p95_ms, 1),
            }
        )
    return rows


def _post_live(img: Image.Image, doc_type: str) -> Tuple[int, Dict[str, object], float]:
    buf = io.BytesIO()
    img.save(buf, format="JPEG", quality=88)
    b64 = base64.b64encode(buf.getvalue()).decode("ascii")
    payload = json.dumps({"imageBase64": b64, "mimeType": "image/jpeg", "docType": doc_type}).encode("utf-8")
    req = urllib.request.Request(
        LIVE_PREDICT_URL,
        data=payload,
        headers={"Content-Type": "application/json"},
        method="POST",
    )
    t0 = time.perf_counter()
    with urllib.request.urlopen(req, timeout=30) as resp:
        lat_ms = (time.perf_counter() - t0) * 1000.0
        return resp.status, json.loads(resp.read().decode("utf-8")), lat_ms


def main() -> None:
    print("=== 1. Local 10-Scenario Extreme Lighting & Budget Camera Stress Benchmark (110 Unseen Cards) ===")
    rows = _run_local_benchmark()
    print("| Scenario | Samples | Card Acc (%) | Valid 13-Digit CNIC (%) | Mean OCR Conf | p95 Latency (ms) |")
    print("| --- | ---: | ---: | ---: | ---: | ---: |")
    for r in rows:
        print(
            f"| `{r['scenario']}` | {r['samples']} | {r['cardAcc']}% | "
            f"{r['cnicStructPct']}% | {r['meanOcrConf']} | {r['p95LatencyMs']} |"
        )

    print("\n=== 2. Live Cloud Run `/predict` Stress Verification ===")
    rng = random.Random(9991)
    base_front, _ = _render_cnic_front_card(rng)
    scene_front = _compose_on_scene(base_front, rng, tilt_deg=3.0, scale=0.84, perspective=False)

    live_cases = [
        ("night_dim", _apply_scenario(scene_front, "night_dim_0.28x_iso_noise", rng), "cnic_front"),
        ("harsh_sunlight", _apply_scenario(scene_front, "harsh_sunlight_1.55x", rng), "cnic_front"),
        ("budget_5mp_fixed_focus", _apply_scenario(scene_front, "budget_5mp_fixed_focus", rng), "cnic_front"),
        ("rotated_dim", _apply_scenario(scene_front, "rotated_90_180_270_dim_tilt", rng), "cnic_front"),
        ("non_cnic_negative", _render_non_cnic(rng), "cnic_front"),
    ]
    for name, img, doc_type in live_cases:
        status, body, lat = _post_live(img, doc_type)
        print(
            f"- `{name}`: HTTP {status} ({lat:.0f} ms) | predictedClass={body.get('predictedClass')} | "
            f"conf={body.get('confidence')} | rot={body.get('detectedRotationDeg')} | "
            f"ocrConf={body.get('ocrConfidence')} | accepted={body.get('accepted')}"
        )


if __name__ == "__main__":
    main()
