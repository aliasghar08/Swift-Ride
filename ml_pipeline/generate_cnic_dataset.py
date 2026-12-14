#!/usr/bin/env python3
"""
6,000-Image Multi-Orientation & Quality-Stress Dataset Generator for Pakistani NADRA CNICs.

Replicates all three active Pakistani NADRA card generations:
  1. Smart NIC (SNIC) — gold EMV chip, secondary ghost portrait, bilingual Urdu/English
  2. QR-Code CNIC — front QR security patch, holographic seal, bilingual Urdu/English
  3. Teslin Computerized NIC — green-and-cream Teslin security tint, laminated sheen

Generates balanced 288x288 RGB samples across:
  - card_class: 0=cnic_front, 1=cnic_back, 2=screen_spoof, 3=non_cnic
  - orientation_class: 0=0deg, 1=90deg, 2=180deg, 3=270deg
  - slice_tag: upright_clean | rotated | low_quality | harsh_lighting | screen_spoof
"""

import io
import math
import os
import random
from dataclasses import dataclass
from pathlib import Path
from typing import List, Optional, Tuple

import cv2
import numpy as np
from PIL import Image, ImageDraw, ImageEnhance, ImageFilter, ImageFont

from illumination_normalizer import normalize_for_cnic_inference

CLASSES = ["cnic_front", "cnic_back", "screen_spoof", "non_cnic"]
ORIENTATIONS = [0, 90, 180, 270]
TARGET_SIZE = 288

_FONT_CACHE: dict[tuple[int, bool, bool], ImageFont.FreeTypeFont | ImageFont.ImageFont] = {}


def get_font(size: int, bold: bool = False, urdu: bool = False):
    key = (size, bold, urdu)
    if key in _FONT_CACHE:
        return _FONT_CACHE[key]
    if urdu:
        candidates = [
            "/System/Library/Fonts/GeezaPro.ttc",
            "/System/Library/Fonts/Supplemental/Tahoma.ttf",
            "/System/Library/Fonts/Supplemental/Baghdad.ttc",
            "/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf",
        ]
    else:
        candidates = [
            "/System/Library/Fonts/Supplemental/Arial Bold.ttf" if bold else "/System/Library/Fonts/Supplemental/Arial.ttf",
            "/System/Library/Fonts/Helvetica.ttc",
            "/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf" if bold else "/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf",
        ]
    for p in candidates:
        if os.path.exists(p):
            try:
                f = ImageFont.truetype(p, size)
                _FONT_CACHE[key] = f
                return f
            except Exception:
                continue
    f = ImageFont.load_default()
    _FONT_CACHE[key] = f
    return f


@dataclass
class CnicSampleMeta:
    image: Image.Image
    card_class: int
    orientation_class: int
    slice_tag: str
    variant: str = "snic"


def _random_background(rng: random.Random, w: int, h: int) -> Image.Image:
    style = rng.choice(["wood", "dashboard", "fabric", "desk"])
    if style == "wood":
        base = (rng.randint(105, 165), rng.randint(68, 115), rng.randint(40, 75))
    elif style == "dashboard":
        v = rng.randint(28, 65)
        base = (v, v + 3, v + 8)
    elif style == "fabric":
        base = (rng.randint(60, 140), rng.randint(65, 140), rng.randint(75, 155))
    else:
        v = rng.randint(155, 220)
        base = (v, v - 5, v - 12)

    arr = np.zeros((h, w, 3), dtype=np.uint8)
    arr[:, :] = base
    noise = np.random.default_rng(rng.randint(0, 999999)).integers(-14, 15, size=(h, w, 3))
    arr = np.clip(arr.astype(np.int16) + noise, 0, 255).astype(np.uint8)
    img = Image.fromarray(arr, mode="RGB")
    if style == "wood":
        img = img.filter(ImageFilter.GaussianBlur(radius=1.0))
    return img


def _draw_crescent_star(
    draw: ImageDraw.ImageDraw,
    cx: int,
    cy: int,
    r: int,
    fg_color: tuple[int, int, int],
    cut_color: tuple[int, int, int],
) -> None:
    draw.ellipse([cx - r, cy - r, cx + r, cy + r], fill=fg_color)
    draw.ellipse(
        [cx - int(r * 0.42), cy - int(r * 0.85), cx + int(r * 1.15), cy + int(r * 0.85)],
        fill=cut_color,
    )
    sx, sy = cx + int(r * 0.42), cy - int(r * 0.22)
    sr = max(4, int(r * 0.34))
    pts = []
    for i in range(10):
        ang = math.radians(i * 36 - 90)
        rad = sr if i % 2 == 0 else sr * 0.42
        pts.append((sx + rad * math.cos(ang), sy + rad * math.sin(ang)))
    draw.polygon(pts, fill=fg_color)


def _create_nadra_substrate(cw: int, ch: int, variant: str, rng: random.Random) -> Tuple[Image.Image, tuple[int, int, int]]:
    """Creates ISO/IEC 7810 ID-1 rounded substrate with sinusoidal guilloche security mesh & watermark."""
    if variant == "snic":
        base_bg = (241, 247, 242)
        wave_tint = (212, 232, 217)
        header_color = (12, 88, 44)
    elif variant == "qr_cnic":
        base_bg = (237, 245, 238)
        wave_tint = (205, 228, 210)
        header_color = (16, 98, 50)
    else:  # teslin
        base_bg = (227, 241, 225)
        wave_tint = (195, 222, 196)
        header_color = (22, 114, 58)

    card = Image.new("RGB", (cw, ch), base_bg)
    draw = ImageDraw.Draw(card)

    # Multi-frequency sinusoidal guilloche security waves
    phase = rng.uniform(0, math.pi * 2)
    for row_y in range(52, ch - 8, 9):
        pts = []
        for x in range(0, cw, 6):
            y_off = 3.2 * math.sin(x * 0.045 + phase + row_y * 0.03) + 1.8 * math.cos(x * 0.11 - row_y * 0.05)
            pts.append((x, row_y + y_off))
        draw.line(pts, fill=wave_tint, width=1)

    # Subtle central crescent-and-star watermark
    _draw_crescent_star(draw, cw // 2 - 12, ch // 2 + 12, 42, (226, 238, 228), base_bg)

    # Outer security border
    draw.rounded_rectangle([1, 1, cw - 2, ch - 2], radius=14, outline=header_color, width=3)
    return card, header_color


def _draw_qr_matrix(draw: ImageDraw.ImageDraw, qx: int, qy: int, qs: int, rng: random.Random) -> None:
    draw.rectangle([qx, qy, qx + qs, qy + qs], fill=(255, 255, 255), outline=(25, 30, 26), width=1)
    cell = max(3, qs // 17)
    grid = (qs - 4) // cell
    for r in range(grid):
        for c in range(grid):
            in_tl = r < 4 and c < 4
            in_tr = r < 4 and c >= grid - 4
            in_bl = r >= grid - 4 and c < 4
            if in_tl or in_tr or in_bl:
                lr = r if r < 4 else r - (grid - 4)
                lc = c if c < 4 else c - (grid - 4)
                filled = lr in (0, 3) or lc in (0, 3) or (lr in (1, 2) and lc in (1, 2) and False)
                if lr == 1 and lc == 1:
                    filled = False
                if (lr in (0, 3) or lc in (0, 3)) or (1 <= lr <= 2 and 1 <= lc <= 2 and lr == lc):
                    filled = True
            else:
                filled = rng.random() > 0.46
            if filled:
                x0 = qx + 2 + c * cell
                y0 = qy + 2 + r * cell
                draw.rectangle([x0, y0, x0 + cell - 1, y0 + cell - 1], fill=(15, 20, 18))


def _draw_pdf417(draw: ImageDraw.ImageDraw, bx: int, by: int, bw: int, bh: int, rng: random.Random) -> None:
    draw.rectangle([bx, by, bx + bw, by + bh], fill=(255, 255, 255), outline=(25, 30, 26), width=1)
    rows = 6
    row_h = max(3, (bh - 6) // rows)
    for r in range(rows):
        ry = by + 3 + r * row_h
        # Start guard bars
        draw.rectangle([bx + 3, ry, bx + 5, ry + row_h - 1], fill=(12, 16, 14))
        draw.rectangle([bx + 7, ry, bx + 8, ry + row_h - 1], fill=(12, 16, 14))
        x = bx + 11
        while x < bx + bw - 10:
            w = rng.choice([1, 2, 3])
            gap = rng.choice([1, 2])
            draw.rectangle([x, ry, min(x + w, bx + bw - 10), ry + row_h - 1], fill=(15, 20, 18))
            x += w + gap
        # Stop guard bars
        draw.rectangle([bx + bw - 8, ry, bx + bw - 6, ry + row_h - 1], fill=(12, 16, 14))
        draw.rectangle([bx + bw - 4, ry, bx + bw - 3, ry + row_h - 1], fill=(12, 16, 14))


def _draw_portrait(draw: ImageDraw.ImageDraw, px: int, py: int, pw: int, ph: int, skin: tuple[int, int, int], shirt: tuple[int, int, int], ghost: bool = False) -> None:
    if ghost:
        # Faded secondary ghost portrait inside oval
        draw.ellipse([px, py, px + pw, py + ph], fill=(224, 234, 227), outline=(170, 195, 178), width=1)
        g_skin = tuple(min(245, int(c * 0.45 + 140)) for c in skin)
        g_shirt = tuple(min(245, int(c * 0.45 + 145)) for c in shirt)
        draw.ellipse([px + int(pw * 0.28), py + int(ph * 0.16), px + int(pw * 0.72), py + int(ph * 0.56)], fill=g_skin)
        draw.pieslice([px + int(pw * 0.14), py + int(ph * 0.58), px + int(pw * 0.86), py + int(ph * 1.15)], start=180, end=360, fill=g_shirt)
        return

    draw.rounded_rectangle([px, py, px + pw, py + ph], radius=6, fill=(230, 238, 233), outline=(14, 92, 48), width=2)
    draw.ellipse([px + int(pw * 0.27), py + int(ph * 0.15), px + int(pw * 0.73), py + int(ph * 0.52)], fill=skin)
    # Hair arc
    draw.pieslice([px + int(pw * 0.25), py + int(ph * 0.12), px + int(pw * 0.75), py + int(ph * 0.42)], start=180, end=360, fill=(32, 28, 26))
    draw.pieslice([px + int(pw * 0.12), py + int(ph * 0.55), px + int(pw * 0.88), py + int(ph * 1.12)], start=180, end=360, fill=shirt)


def _render_cnic_front_card(rng: random.Random, forced_variant: Optional[str] = None) -> Tuple[Image.Image, str]:
    cw, ch = 460, 290
    variant = forced_variant or rng.choices(["snic", "qr_cnic", "teslin"], weights=[0.50, 0.25, 0.25], k=1)[0]
    card, header_color = _create_nadra_substrate(cw, ch, variant, rng)
    draw = ImageDraw.Draw(card)

    # Top Pakistan Green Header
    draw.rounded_rectangle([2, 2, cw - 3, 48], radius=10, fill=header_color)
    draw.rectangle([2, 28, cw - 3, 48], fill=header_color)
    _draw_crescent_star(draw, 28, 25, 13, (255, 255, 255), header_color)

    draw.text((50, 8), "PAKISTAN", font=get_font(10, True), fill=(195, 240, 208))
    draw.text((110, 8), "ISLAMIC REPUBLIC OF PAKISTAN", font=get_font(12, True), fill=(255, 255, 255))
    draw.text((50, 25), "National Identity Card  •  NADRA", font=get_font(10, True), fill=(225, 248, 230))
    draw.text((cw - 115, 23), "قومی شناختی کارڈ", font=get_font(10, False, urdu=True), fill=(230, 250, 235))

    skin = (rng.randint(120, 185), rng.randint(85, 135), rng.randint(65, 105))
    shirt = (rng.randint(35, 80), rng.randint(45, 95), rng.randint(60, 115))

    # Main Portrait on Right
    px, py, pw, ph = cw - 108, 58, 88, 108
    _draw_portrait(draw, px, py, pw, ph, skin, shirt, ghost=False)

    # Left Security Feature by Variant
    if variant == "snic":
        # Gold EMV Contact-Pad Chip
        draw.rounded_rectangle([20, 62, 68, 98], radius=6, fill=(216, 178, 72), outline=(140, 105, 25), width=2)
        draw.line([(36, 62), (36, 98)], fill=(140, 105, 25), width=1)
        draw.line([(52, 62), (52, 98)], fill=(140, 105, 25), width=1)
        draw.line([(20, 80), (68, 80)], fill=(140, 105, 25), width=1)
        draw.rounded_rectangle([30, 71, 58, 89], radius=3, outline=(140, 105, 25), width=1)
        # Faded secondary ghost portrait
        _draw_portrait(draw, cw - 100, 176, 46, 56, skin, shirt, ghost=True)
    elif variant == "qr_cnic":
        # Front QR Security Patch + Holographic Seal
        _draw_qr_matrix(draw, 20, 58, 48, rng)
        draw.ellipse([cw - 92, 178, cw - 52, 218], fill=(195, 232, 208), outline=(28, 118, 62), width=2)
        _draw_crescent_star(draw, cw - 72, 198, 9, (255, 255, 255), (195, 232, 208))
    else:
        # Teslin Computerized NIC: metallic holographic seal & laminated sheen
        draw.ellipse([22, 60, 66, 104], fill=(185, 226, 198), outline=(30, 118, 62), width=2)
        _draw_crescent_star(draw, 44, 82, 10, (255, 255, 255), (185, 226, 198))

    prov = rng.choice(["1", "2", "3", "4", "5", "6", "7"])
    last = rng.choice(["1", "2", "3", "4", "5", "6", "7", "8", "9", "0"])
    cnic_str = f"{prov}{rng.randint(1000,9999)}-{rng.randint(1000000,9999999)}-{last}"
    names = ["TARIQ MEHMOOD", "BILAL AHMED", "USMAN KHAN", "AYESHA NOOR", "ZAINAB BIBI", "HAMZA ALI", "SALMAN RAZA"]
    father_names = ["MUHAMMAD YOUSAF", "ABDUL REHMAN", "GHULAM RASOOL", "MUHAMMAD AKRAM", "KHALID MAHMOOD"]

    # Bilingual English + Urdu Fields
    draw.text((78, 56), "Name", font=get_font(8, True), fill=(65, 88, 74))
    draw.text((130, 54), "نام", font=get_font(9, False, urdu=True), fill=(65, 88, 74))
    draw.text((78, 68), rng.choice(names), font=get_font(12, True), fill=(15, 24, 19))

    draw.text((78, 88), "Father Name", font=get_font(8, True), fill=(65, 88, 74))
    draw.text((150, 86), "ولدیت", font=get_font(9, False, urdu=True), fill=(65, 88, 74))
    draw.text((78, 100), rng.choice(father_names), font=get_font(11, True), fill=(15, 24, 19))

    draw.text((22, 122), "Gender  جنس", font=get_font(8, True), fill=(65, 88, 74))
    draw.text((22, 134), "M" if int(last) % 2 else "F", font=get_font(11, True), fill=(15, 24, 19))
    draw.text((118, 122), "Country of Stay", font=get_font(8, True), fill=(65, 88, 74))
    draw.text((118, 134), "Pakistan", font=get_font(11, True), fill=(15, 24, 19))

    draw.text((22, 160), "Identity Number  شناختی کارڈ نمبر", font=get_font(8, True), fill=(65, 88, 74))
    draw.text((22, 173), cnic_str, font=get_font(16, True), fill=(10, 50, 28))

    is_lifetime = rng.random() < 0.15
    exp_text = "Lifetime" if is_lifetime else f"{rng.randint(10,28)}.0{rng.randint(1,9)}.203{rng.randint(0,6)}"
    draw.text((22, 204), "Date of Birth  تاریخ پیدائش", font=get_font(8, True), fill=(65, 88, 74))
    draw.text((22, 217), f"{rng.randint(10,28)}.0{rng.randint(1,9)}.19{rng.randint(70,99)}", font=get_font(10, True), fill=(20, 30, 24))

    draw.text((168, 204), "Date of Issue  تاریخ اجرا", font=get_font(8, True), fill=(65, 88, 74))
    draw.text((168, 217), f"15.08.202{rng.randint(0,4)}", font=get_font(10, True), fill=(20, 30, 24))

    draw.text((22, 240), "Date of Expiry  تاریخ تنسیخ", font=get_font(8, True), fill=(65, 88, 74))
    draw.text((22, 253), exp_text, font=get_font(10, True), fill=(150, 35, 28) if not is_lifetime else (14, 92, 48))

    # Holder signature scribble
    sx0, sy0 = cw - 110, 252
    sig_pts = [(sx0 + i * 8, sy0 + int(6 * math.sin(i * 1.4 + rng.random()))) for i in range(11)]
    draw.line(sig_pts, fill=(22, 32, 55), width=2)
    draw.text((sx0, 266), "Holder's Signature", font=get_font(7), fill=(80, 95, 85))

    if variant == "teslin":
        # Subtle diagonal laminated surface sheen
        sheen = Image.new("RGBA", card.size, (0, 0, 0, 0))
        sdraw = ImageDraw.Draw(sheen)
        sdraw.polygon([(80, 0), (190, 0), (90, ch), (0, ch)], fill=(255, 255, 255, 28))
        card = Image.alpha_composite(card.convert("RGBA"), sheen).convert("RGB")

    return card, variant


def _render_cnic_back_card(rng: random.Random) -> Tuple[Image.Image, str]:
    cw, ch = 460, 290
    variant = rng.choices(["snic", "qr_cnic", "teslin"], weights=[0.50, 0.25, 0.25], k=1)[0]
    card, header_color = _create_nadra_substrate(cw, ch, variant, rng)
    draw = ImageDraw.Draw(card)

    draw.rounded_rectangle([2, 2, cw - 3, 44], radius=10, fill=header_color)
    draw.rectangle([2, 26, cw - 3, 44], fill=header_color)
    _draw_crescent_star(draw, 28, 23, 12, (255, 255, 255), header_color)
    draw.text((50, 8), "ISLAMIC REPUBLIC OF PAKISTAN", font=get_font(12, True), fill=(255, 255, 255))
    draw.text((50, 24), "NATIONAL IDENTITY CARD  •  NADRA", font=get_font(9, True), fill=(215, 245, 222))

    # QR code matrix & high-density PDF417 2D barcode on left
    _draw_qr_matrix(draw, 18, 56, 76, rng)
    _draw_pdf417(draw, 18, 142, 114, 52, rng)

    # Circular green Registrar General seal/stamp
    cx, cy, r = 74, 234, 28
    draw.ellipse([cx - r, cy - r, cx + r, cy + r], outline=(18, 112, 56), width=2)
    draw.ellipse([cx - r + 5, cy - r + 5, cx + r - 5, cy + r - 5], outline=(18, 112, 56), width=1)
    draw.text((cx - 20, cy - 6), "NADRA", font=get_font(9, True), fill=(18, 112, 56))
    draw.text((18, 266), "Registrar General of Pakistan", font=get_font(8, True), fill=(65, 88, 74))

    prov = rng.choice(["1", "2", "3", "4", "5", "6", "7"])
    last = rng.choice(["1", "2", "3", "4", "5", "6", "7", "8", "9", "0"])
    cnic_str = f"{prov}{rng.randint(1000,9999)}-{rng.randint(1000000,9999999)}-{last}"
    cities = [
        ("Lahore", "Punjab"),
        ("Jhang", "Punjab"),
        ("Karachi", "Sindh"),
        ("Islamabad", "ICT"),
        ("Rawalpindi", "Punjab"),
        ("Peshawar", "KP"),
        ("Quetta", "Balochistan"),
    ]
    city, province = rng.choice(cities)

    rx = 148
    draw.text((rx, 54), "Identity Number  شناختی کارڈ نمبر", font=get_font(8, True), fill=(65, 88, 74))
    draw.text((rx, 67), cnic_str, font=get_font(14, True), fill=(10, 50, 28))

    draw.text((rx, 94), "Present Address", font=get_font(8, True), fill=(65, 88, 74))
    draw.text((rx + 92, 92), "موجودہ پتہ", font=get_font(9, False, urdu=True), fill=(65, 88, 74))
    draw.text((rx, 107), f"House {rng.randint(1,99)}, Street {rng.randint(1,24)},", font=get_font(10, True), fill=(15, 24, 19))
    draw.text((rx, 121), f"Satellite Town, {city}, {province}", font=get_font(10, True), fill=(15, 24, 19))

    draw.text((rx, 146), "Permanent Address", font=get_font(8, True), fill=(65, 88, 74))
    draw.text((rx + 104, 144), "مستقل پتہ", font=get_font(9, False, urdu=True), fill=(65, 88, 74))
    draw.text((rx, 159), f"Mohallah Civil Lines, Tehsil {city},", font=get_font(10, True), fill=(15, 24, 19))
    draw.text((rx, 173), f"District {city}, Pakistan", font=get_font(10, True), fill=(15, 24, 19))

    draw.text((rx, 206), f"Serial No: {rng.randint(1000000000,9999999999)}", font=get_font(9, True), fill=(25, 35, 28))
    draw.text((rx, 222), f"Tracking ID: {rng.randint(100000000,999999999)}-{rng.randint(1,9)}", font=get_font(9), fill=(45, 58, 50))

    # Mini 1D tracking barcode bottom right
    for x in range(rx, cw - 24, 4):
        w = rng.choice([1, 2])
        draw.rectangle([x, 242, x + w, 266], fill=(15, 20, 18))

    return card, variant


def _apply_screen_spoof_effects(card: Image.Image, rng: random.Random) -> Image.Image:
    """Simulates LCD monitor/phone bezel, RGB subpixel moiré, backlight bleed, or B&W photocopy."""
    is_photocopy = rng.random() < 0.35
    cw, ch = card.size
    if is_photocopy:
        gray = card.convert("L")
        gray = ImageEnhance.Contrast(gray).enhance(rng.uniform(1.35, 1.95))
        return gray.convert("RGB")

    bezel = Image.new("RGB", (cw + 44, ch + 44), (18, 20, 24))
    bezel.paste(card, (22, 22))
    arr = np.array(bezel, dtype=np.float32)

    h, w, _ = arr.shape
    yy, xx = np.meshgrid(np.arange(h), np.arange(w), indexing="ij")
    moire = 18.0 * np.sin(xx * rng.uniform(0.7, 1.4)) + 14.0 * np.cos(yy * rng.uniform(0.8, 1.5))
    arr[:, :, 0] += moire * 0.9
    arr[:, :, 1] += moire * 0.4
    arr[:, :, 2] += moire * 1.1
    arr[:, :, 2] += 16.0  # LCD backlight blue tint
    arr = np.clip(arr, 0, 255).astype(np.uint8)
    return Image.fromarray(arr, mode="RGB")


def _render_non_cnic(rng: random.Random) -> Image.Image:
    kind = rng.choice(["receipt", "utility_bill", "road", "blank_glare", "steering_hand"])
    img = _random_background(rng, 420, 320)
    draw = ImageDraw.Draw(img)
    if kind == "receipt":
        draw.rectangle([70, 30, 340, 290], fill=(248, 248, 245), outline=(180, 180, 175), width=2)
        draw.text((130, 44), "CASH RECEIPT", font=get_font(14, True), fill=(40, 40, 45))
        for y in range(75, 260, 22):
            draw.line([(95, y), (rng.randint(180, 315), y)], fill=(70, 70, 75), width=3)
    elif kind == "utility_bill":
        draw.rectangle([40, 20, 380, 300], fill=(245, 242, 232), outline=(140, 130, 120), width=2)
        draw.rectangle([40, 20, 380, 56], fill=(45, 80, 140))
        draw.text((60, 30), "ELECTRICITY BILL", font=get_font(13, True), fill=(255, 255, 255))
        for y in range(80, 270, 26):
            draw.rectangle([60, y, 360, y + 12], outline=(160, 160, 165), width=1)
    elif kind == "road":
        draw.rectangle([0, 0, 420, 130], fill=(120, 175, 225))
        draw.rectangle([0, 130, 420, 320], fill=(65, 68, 74))
        draw.polygon([(195, 130), (225, 130), (260, 320), (160, 320)], fill=(230, 205, 80))
    elif kind == "steering_hand":
        draw.ellipse([90, 40, 330, 280], outline=(30, 32, 36), width=24)
        draw.ellipse([160, 110, 260, 210], fill=(40, 42, 46))
    else:
        v = rng.choice([240, 15])
        img = Image.new("RGB", (420, 320), (v, v, v))
    return img


def _find_perspective_coeffs(src_pts: List[Tuple[float, float]], dst_pts: List[Tuple[float, float]]) -> List[float]:
    matrix = []
    for p1, p2 in zip(dst_pts, src_pts):
        matrix.append([p1[0], p1[1], 1, 0, 0, 0, -p2[0] * p1[0], -p2[0] * p1[1]])
        matrix.append([0, 0, 0, p1[0], p1[1], 1, -p2[1] * p1[0], -p2[1] * p1[1]])
    a = np.matrix(matrix, dtype=float)
    b = np.array(src_pts).reshape(8)
    res = np.dot(np.linalg.inv(a.T * a) * a.T, b)
    return np.array(res).reshape(8).tolist()


def _compose_on_scene(card: Optional[Image.Image], rng: random.Random, tilt_deg: float, scale: float, perspective: bool) -> Image.Image:
    scene = _random_background(rng, TARGET_SIZE, TARGET_SIZE)
    if card is None:
        return scene

    cw, ch = card.size
    target_w = int(TARGET_SIZE * scale)
    target_h = max(40, int(target_w * (ch / cw)))
    resized = card.resize((target_w, target_h), Image.Resampling.BICUBIC)

    if perspective:
        margin_x = target_w * 0.10
        margin_y = target_h * 0.10
        src = [(0, 0), (target_w, 0), (target_w, target_h), (0, target_h)]
        dst = [
            (rng.uniform(0, margin_x), rng.uniform(0, margin_y)),
            (target_w - rng.uniform(0, margin_x), rng.uniform(0, margin_y)),
            (target_w - rng.uniform(0, margin_x), target_h - rng.uniform(0, margin_y)),
            (rng.uniform(0, margin_x), target_h - rng.uniform(0, margin_y)),
        ]
        try:
            coeffs = _find_perspective_coeffs(src, dst)
            resized = resized.transform((target_w, target_h), Image.Transform.PERSPECTIVE, coeffs, Image.Resampling.BICUBIC)
        except Exception:
            pass

    rgba = resized.convert("RGBA")
    if abs(tilt_deg) > 0.5:
        rgba = rgba.rotate(tilt_deg, expand=True, resample=Image.Resampling.BICUBIC)

    px = (TARGET_SIZE - rgba.width) // 2 + rng.randint(-14, 14)
    py = (TARGET_SIZE - rgba.height) // 2 + rng.randint(-14, 14)
    out = scene.convert("RGBA")
    out.paste(rgba, (px, py), rgba)
    return out.convert("RGB")


def _apply_quality_degradation(img: Image.Image, mode: str, rng: random.Random) -> Image.Image:
    if mode == "low_quality":
        if rng.random() < 0.6:
            img = img.filter(ImageFilter.GaussianBlur(radius=rng.uniform(1.1, 2.2)))
        else:
            k = ImageFilter.Kernel((3, 3), [0, 0, 0, 1, 1, 1, 0, 0, 0], scale=3)
            img = img.filter(k)
        buf = io.BytesIO()
        img.save(buf, format="JPEG", quality=rng.randint(25, 45))
        buf.seek(0)
        return Image.open(buf).convert("RGB")

    if mode == "harsh_lighting":
        if rng.random() < 0.45:
            img = ImageEnhance.Brightness(img).enhance(rng.uniform(0.45, 0.65))
        else:
            img = ImageEnhance.Brightness(img).enhance(rng.uniform(1.28, 1.48))
        glare = Image.new("RGBA", img.size, (0, 0, 0, 0))
        gdraw = ImageDraw.Draw(glare)
        gx, gy = rng.randint(50, 220), rng.randint(50, 220)
        gr = rng.randint(28, 65)
        gdraw.ellipse([gx - gr, gy - gr, gx + gr, gy + gr], fill=(255, 255, 245, rng.randint(85, 145)))
        glare = glare.filter(ImageFilter.GaussianBlur(radius=14))
        img = Image.alpha_composite(img.convert("RGBA"), glare).convert("RGB")
        return img

    img = ImageEnhance.Color(img).enhance(rng.uniform(0.88, 1.15))
    buf = io.BytesIO()
    img.save(buf, format="JPEG", quality=rng.randint(72, 95))
    buf.seek(0)
    return Image.open(buf).convert("RGB")


def export_preview_samples(out_dir: str | Path = "ml_pipeline/dist/preview_samples", seed: int = 2026) -> List[Path]:
    """Exports 12 representative NADRA visual preview renders for inspection."""
    rng = random.Random(seed)
    dest = Path(out_dir)
    dest.mkdir(parents=True, exist_ok=True)
    saved: List[Path] = []

    snic_front, _ = _render_cnic_front_card(rng, forced_variant="snic")
    qr_front, _ = _render_cnic_front_card(rng, forced_variant="qr_cnic")
    teslin_front, _ = _render_cnic_front_card(rng, forced_variant="teslin")
    back_card, _ = _render_cnic_back_card(rng)

    previews: list[tuple[str, Image.Image]] = [
        ("01_snic_front_upright.png", snic_front.resize((512, 320), Image.Resampling.BICUBIC)),
        ("02_qr_cnic_front_upright.png", qr_front.resize((512, 320), Image.Resampling.BICUBIC)),
        ("03_teslin_front_upright.png", teslin_front.resize((512, 320), Image.Resampling.BICUBIC)),
        ("04_cnic_back_upright.png", back_card.resize((512, 320), Image.Resampling.BICUBIC)),
        ("05_snic_front_rot90.png", _compose_on_scene(snic_front, rng, 12, 0.85, True).rotate(-90)),
        ("06_snic_front_rot180.png", _compose_on_scene(snic_front, rng, -10, 0.85, True).rotate(180)),
        ("07_back_rot270.png", _compose_on_scene(back_card, rng, 8, 0.84, True).rotate(-270)),
        ("08_low_light_snic.png", _apply_quality_degradation(_compose_on_scene(snic_front, rng, -15, 0.80, True), "harsh_lighting", rng)),
        ("09_blurry_jpeg_teslin.png", _apply_quality_degradation(_compose_on_scene(teslin_front, rng, 10, 0.78, True), "low_quality", rng)),
        ("10_screen_spoof_moire.png", _compose_on_scene(_apply_screen_spoof_effects(snic_front, random.Random(11)), rng, 4, 0.84, False)),
        ("11_photocopy_spoof.png", _compose_on_scene(_apply_screen_spoof_effects(snic_front, random.Random(2)), rng, -6, 0.84, True)),
        ("12_non_cnic_receipt.png", _compose_on_scene(_render_non_cnic(rng), rng, 0, 0.90, False)),
    ]

    for fname, img in previews:
        p = dest / fname
        img.save(p)
        saved.append(p)
    return saved


def generate_dataset(total_samples: int = 6000, seed: int = 2026) -> List[CnicSampleMeta]:
    rng = random.Random(seed)
    per_class = total_samples // 4
    samples: List[CnicSampleMeta] = []

    for cls_idx in range(4):
        for _ in range(per_class):
            variant = "none"
            if cls_idx == 0:
                base_card, variant = _render_cnic_front_card(rng)
            elif cls_idx == 1:
                base_card, variant = _render_cnic_back_card(rng)
            elif cls_idx == 2:
                raw_card, variant = _render_cnic_front_card(rng) if rng.random() > 0.45 else _render_cnic_back_card(rng)
                base_card = _apply_screen_spoof_effects(raw_card, rng)
            else:
                base_card = _render_non_cnic(rng)

            if cls_idx == 2:
                slice_tag = "screen_spoof"
                orient_idx = rng.randint(0, 3)
                tilt = rng.uniform(-22, 22)
                scale = rng.uniform(0.62, 0.94)
                persp = rng.random() < 0.65
                quality_mode = rng.choice(["clean", "harsh_lighting"])
            else:
                r = rng.random()
                if r < 0.22:
                    slice_tag = "upright_clean"
                    orient_idx = 0
                    tilt = rng.uniform(-6, 6)
                    scale = rng.uniform(0.74, 0.96)
                    persp = rng.random() < 0.25
                    quality_mode = "clean"
                elif r < 0.56:
                    slice_tag = "rotated"
                    orient_idx = rng.choice([1, 2, 3]) if rng.random() > 0.2 else 0
                    tilt = rng.uniform(-45, 45)
                    scale = rng.uniform(0.55, 0.95)
                    persp = rng.random() < 0.8
                    quality_mode = "clean"
                elif r < 0.78:
                    slice_tag = "low_quality"
                    orient_idx = rng.randint(0, 3)
                    tilt = rng.uniform(-28, 28)
                    scale = rng.uniform(0.58, 0.92)
                    persp = rng.random() < 0.6
                    quality_mode = "low_quality"
                else:
                    slice_tag = "harsh_lighting"
                    orient_idx = rng.randint(0, 3)
                    tilt = rng.uniform(-28, 28)
                    scale = rng.uniform(0.58, 0.92)
                    persp = rng.random() < 0.6
                    quality_mode = "harsh_lighting"

            composed = _compose_on_scene(base_card, rng, tilt_deg=tilt, scale=scale, perspective=persp)
            if orient_idx == 1:
                composed = composed.rotate(-90)
            elif orient_idx == 2:
                composed = composed.rotate(180)
            elif orient_idx == 3:
                composed = composed.rotate(-270)

            final_img = _apply_quality_degradation(composed, quality_mode, rng)
            samples.append(
                CnicSampleMeta(
                    image=final_img,
                    card_class=cls_idx,
                    orientation_class=orient_idx,
                    slice_tag=slice_tag,
                    variant=variant,
                )
            )

    rng.shuffle(samples)
    return samples


ZONE_CLASSES = ["cnic_number", "full_name", "father_name", "dob", "issue_expiry", "emv_or_qr"]
ZONE_SIZE = 320
OCR_HEIGHT = 32
OCR_WIDTH = 320

# Base pixel boxes on 460x290 CNIC Front card: (x1, y1, x2, y2)
_BASE_FRONT_BOXES: list[tuple[int, int, int, int]] = [
    (20, 171, 218, 195),   # 0: cnic_number
    (76, 66, 330, 86),     # 1: full_name
    (76, 98, 330, 118),    # 2: father_name
    (20, 215, 130, 234),   # 3: dob
    (20, 251, 138, 269),   # 4: issue_expiry
    (18, 56, 70, 108),     # 5: emv_or_qr
]


def _transform_box_after_compose(
    box: tuple[int, int, int, int],
    cw: int,
    ch: int,
    target_w: int,
    target_h: int,
    tilt_deg: float,
    paste_x: int,
    paste_y: int,
    rot_w: int,
    rot_h: int,
) -> tuple[float, float, float, float]:
    """Computes normalized [cx, cy, w, h] in ZONE_SIZE x ZONE_SIZE after resize + rotate + paste."""
    sx = target_w / cw
    sy = target_h / ch
    x1, y1, x2, y2 = box[0] * sx, box[1] * sy, box[2] * sx, box[3] * sy
    corners = [(x1, y1), (x2, y1), (x2, y2), (x1, y2)]

    # PIL Image.rotate(tilt_deg, expand=True) rotates counter-clockwise around image center
    rad = math.radians(-tilt_deg)
    cos_a, sin_a = math.cos(rad), math.sin(rad)
    cx_src, cy_src = target_w / 2.0, target_h / 2.0
    cx_dst, cy_dst = rot_w / 2.0, rot_h / 2.0

    xs, ys = [], []
    for px, py in corners:
        dx, dy = px - cx_src, py - cy_src
        rx = dx * cos_a - dy * sin_a + cx_dst + paste_x
        ry = dx * sin_a + dy * cos_a + cy_dst + paste_y
        xs.append(max(0.0, min(float(ZONE_SIZE), rx)))
        ys.append(max(0.0, min(float(ZONE_SIZE), ry)))

    bx1, bx2 = min(xs), max(xs)
    by1, by2 = min(ys), max(ys)
    return (
        ((bx1 + bx2) / 2.0) / ZONE_SIZE,
        ((by1 + by2) / 2.0) / ZONE_SIZE,
        max(1e-3, (bx2 - bx1) / ZONE_SIZE),
        max(1e-3, (by2 - by1) / ZONE_SIZE),
    )


def apply_budget_and_extreme_lighting(
    img: Image.Image,
    scenario: str,
    rng: random.Random,
) -> Image.Image:
    """Applies extreme lighting or budget 5-8MP camera degradations for training & stress testing."""
    arr = np.asarray(img, dtype=np.float32)
    h, w, _ = arr.shape

    if scenario == "night_dim":
        factor = rng.uniform(0.25, 0.40)
        arr *= factor
        noise = np.random.default_rng(rng.randint(0, 999999)).normal(0.0, rng.uniform(8.0, 14.0), size=arr.shape)
        arr = np.clip(arr + noise, 0, 255).astype(np.uint8)
        return Image.fromarray(arr, mode="RGB")

    if scenario == "harsh_sunlight":
        factor = rng.uniform(1.45, 1.65)
        arr = np.clip(arr * factor, 0, 255).astype(np.uint8)
        return ImageEnhance.Contrast(Image.fromarray(arr, mode="RGB")).enhance(0.82)

    if scenario == "split_shadow":
        split_ratio = rng.uniform(0.40, 0.60)
        xs = np.linspace(0.0, 1.0, w, dtype=np.float32)[None, :, None]
        mask = np.clip((xs - split_ratio) * 8.0, 0.0, 1.0)
        if rng.random() < 0.5:
            mask = 1.0 - mask
        shade = 0.28 + 0.72 * mask
        arr = np.clip(arr * shade, 0, 255).astype(np.uint8)
        return Image.fromarray(arr, mode="RGB")

    if scenario == "warm_tungsten":
        arr[:, :, 0] *= rng.uniform(1.18, 1.32)
        arr[:, :, 1] *= rng.uniform(0.98, 1.08)
        arr[:, :, 2] *= rng.uniform(0.58, 0.72)
        return Image.fromarray(np.clip(arr, 0, 255).astype(np.uint8), mode="RGB")

    if scenario == "cool_led":
        arr[:, :, 0] *= rng.uniform(0.72, 0.85)
        arr[:, :, 1] *= rng.uniform(0.92, 1.02)
        arr[:, :, 2] *= rng.uniform(1.18, 1.32)
        return Image.fromarray(np.clip(arr, 0, 255).astype(np.uint8), mode="RGB")

    if scenario == "specular_glare":
        glare = Image.new("RGBA", (w, h), (0, 0, 0, 0))
        gdraw = ImageDraw.Draw(glare)
        gx, gy = rng.randint(int(w * 0.2), int(w * 0.8)), rng.randint(int(h * 0.2), int(h * 0.8))
        gr = rng.randint(max(18, int(min(w, h) * 0.12)), max(30, int(min(w, h) * 0.24)))
        gdraw.ellipse([gx - gr, gy - gr, gx + gr, gy + gr], fill=(255, 255, 248, rng.randint(105, 165)))
        glare = glare.filter(ImageFilter.GaussianBlur(radius=12))
        return Image.alpha_composite(img.convert("RGBA"), glare).convert("RGB")

    if scenario == "budget_5mp":
        dw, dh = rng.choice([(480, 300), (640, 400)])
        small = img.resize((dw, dh), Image.Resampling.BILINEAR)
        small = small.filter(ImageFilter.GaussianBlur(radius=rng.uniform(0.6, 1.1)))
        buf = io.BytesIO()
        small.save(buf, format="JPEG", quality=rng.randint(18, 35))
        buf.seek(0)
        recomp = Image.open(buf).convert("RGB")
        return recomp.resize((w, h), Image.Resampling.BICUBIC)

    return img


def generate_zone_dataset(
    out_dir: str | Path = "ml_pipeline/data/zones",
    num_cards: int = 4000,
    seed: int = 2026,
) -> Path:
    """Generates 320x320 upright & mildly tilted NADRA cards with exact 6-class bounding boxes."""
    rng = random.Random(seed)
    dest = Path(out_dir)
    dest.mkdir(parents=True, exist_ok=True)

    images = np.zeros((num_cards, ZONE_SIZE, ZONE_SIZE, 3), dtype=np.uint8)
    boxes = np.zeros((num_cards, len(ZONE_CLASSES), 4), dtype=np.float32)

    for i in range(num_cards):
        card, _ = _render_cnic_front_card(rng)
        cw, ch = card.size
        scale = rng.uniform(0.72, 0.95)
        tilt = rng.uniform(-12.0, 12.0)

        target_w = int(ZONE_SIZE * scale)
        target_h = max(40, int(target_w * (ch / cw)))
        resized = card.resize((target_w, target_h), Image.Resampling.BICUBIC).convert("RGBA")
        if abs(tilt) > 0.2:
            rotated = resized.rotate(tilt, expand=True, resample=Image.Resampling.BICUBIC)
        else:
            rotated = resized
            tilt = 0.0

        rot_w, rot_h = rotated.size
        paste_x = (ZONE_SIZE - rot_w) // 2 + rng.randint(-10, 10)
        paste_y = (ZONE_SIZE - rot_h) // 2 + rng.randint(-10, 10)

        scene = _random_background(rng, ZONE_SIZE, ZONE_SIZE).convert("RGBA")
        scene.paste(rotated, (paste_x, paste_y), rotated)
        composed = scene.convert("RGB")

        scenario = rng.choices(
            ["clean", "night_dim", "harsh_sunlight", "split_shadow", "warm_tungsten", "cool_led", "specular_glare", "budget_5mp"],
            weights=[0.25, 0.14, 0.10, 0.12, 0.10, 0.08, 0.09, 0.12],
            k=1,
        )[0]
        degraded = apply_budget_and_extreme_lighting(composed, scenario, rng)
        bgr = cv2.cvtColor(np.asarray(degraded, dtype=np.uint8), cv2.COLOR_RGB2BGR)
        norm_bgr, _ = normalize_for_cnic_inference(bgr)
        images[i] = cv2.cvtColor(norm_bgr, cv2.COLOR_BGR2RGB)

        for cls_idx, base_box in enumerate(_BASE_FRONT_BOXES):
            boxes[i, cls_idx] = _transform_box_after_compose(
                base_box, cw, ch, target_w, target_h, tilt, paste_x, paste_y, rot_w, rot_h
            )

    out_path = dest / "zones_dataset.npz"
    np.savez_compressed(out_path, images=images, boxes=boxes)
    return out_path


_EN_FIRST = [
    "TARIQ", "BILAL", "USMAN", "AYESHA", "ZAINAB", "HAMZA", "SALMAN", "ALI", "UMER", "FAHAD",
    "SAAD", "HASSAN", "MUHAMMAD", "ABDUL", "GHULAM", "KHALID", "IMRAN", "KAMRAN", "FARHAN", "NOMAN",
]
_EN_LAST = [
    "MEHMOOD", "AHMED", "KHAN", "NOOR", "BIBI", "ALI", "RAZA", "REHMAN", "RASOOL", "AKRAM",
    "MAHMOOD", "YOUSAF", "SIDDIQUI", "QURESHI", "MALIK", "BHATTI", "CHAUDHRY", "SHEIKH",
]
_UR_NAMES = [
    "طارق محمود", "محمد یوسف", "عثمان خان", "عائشہ نور", "زینب بی بی", "حمزہ علی",
    "سلمان رضا", "بلال احمد", "عبدالرحمن", "غلام رسول", "محمد اکرم", "خالد محمود",
    "علی رضا", "عمر فاروق", "فہد ملک", "سعد قریشی", "حسن شیح", "عمران بھٹی",
]
_UR_DIGITS = "۰۱۲۳۴۵۶۷۸۹"


def _to_urdu_digits(s: str) -> str:
    return "".join(_UR_DIGITS[int(c)] if "0" <= c <= "9" else c for c in s)


def generate_ocr_strips_dataset(
    out_dir: str | Path = "ml_pipeline/data/ocr_strips",
    num_strips: int = 60000,
    seed: int = 2026,
) -> Path:
    """Generates 60,000 32x320 bilingual English + Urdu text strips with exact ground truth."""
    rng = random.Random(seed + 1)
    dest = Path(out_dir)
    dest.mkdir(parents=True, exist_ok=True)

    strips = np.zeros((num_strips, OCR_HEIGHT, OCR_WIDTH), dtype=np.uint8)
    labels: list[str] = []

    for i in range(num_strips):
        kind = rng.choices(["cnic", "en_name", "ur_name", "date"], weights=[0.32, 0.33, 0.20, 0.15], k=1)[0]
        is_urdu = False
        if kind == "cnic":
            prov = rng.choice(["1", "2", "3", "4", "5", "6", "7"])
            text = f"{prov}{rng.randint(1000,9999)}-{rng.randint(1000000,9999999)}-{rng.randint(0,9)}"
            if rng.random() < 0.25:
                text = _to_urdu_digits(text)
                is_urdu = True
        elif kind == "en_name":
            text = f"{rng.choice(_EN_FIRST)} {rng.choice(_EN_LAST)}"
        elif kind == "ur_name":
            text = rng.choice(_UR_NAMES)
            is_urdu = True
        else:
            r_d = rng.random()
            if r_d < 0.18:
                text = "Lifetime"
            elif r_d < 0.28:
                text = "تاحیات"
                is_urdu = True
            else:
                text = f"{rng.randint(1,28):02d}.{rng.randint(1,12):02d}.{rng.randint(1965,2035)}"

        labels.append(text)

        # Render strip with NADRA pale green/cream tint + subtle security wave
        bg_val = rng.randint(218, 248)
        strip_img = Image.new("L", (OCR_WIDTH, OCR_HEIGHT), bg_val)
        draw = ImageDraw.Draw(strip_img)
        if rng.random() < 0.65:
            wave_val = max(160, bg_val - rng.randint(16, 28))
            phase = rng.uniform(0, math.pi * 2)
            for wy in (8, 16, 24):
                pts = [(x, wy + 2.0 * math.sin(x * 0.06 + phase)) for x in range(0, OCR_WIDTH, 8)]
                draw.line(pts, fill=wave_val, width=1)

        font_size = rng.randint(15, 20) if not is_urdu else rng.randint(14, 18)
        font = get_font(font_size, bold=(not is_urdu and rng.random() < 0.7), urdu=is_urdu)
        ink = rng.randint(8, 45)
        tx = rng.randint(6, 24)
        ty = rng.randint(2, 7)
        draw.text((tx, ty), text, font=font, fill=ink)

        if rng.random() < 0.35:
            strip_img = strip_img.rotate(rng.uniform(-2.5, 2.5), fillcolor=bg_val, resample=Image.Resampling.BICUBIC)
        if rng.random() < 0.30:
            strip_img = strip_img.filter(ImageFilter.GaussianBlur(radius=rng.uniform(0.4, 1.0)))

        if rng.random() < 0.50:
            # Apply extreme lighting + defocus + budget JPEG compression followed by normalize_for_cnic_inference
            scen = rng.choice(["night_dim", "harsh_sunlight", "split_shadow", "budget_5mp"])
            rgb_strip = strip_img.convert("RGB")
            if scen == "budget_5mp":
                small_s = rgb_strip.resize((160, 16), Image.Resampling.BILINEAR).filter(ImageFilter.GaussianBlur(radius=0.6))
                s_buf = io.BytesIO()
                small_s.save(s_buf, format="JPEG", quality=rng.randint(18, 40))
                s_buf.seek(0)
                rgb_strip = Image.open(s_buf).convert("RGB").resize((OCR_WIDTH, OCR_HEIGHT), Image.Resampling.BICUBIC)
            else:
                rgb_strip = apply_budget_and_extreme_lighting(rgb_strip, scen, rng)
                if rng.random() < 0.5:
                    s_buf = io.BytesIO()
                    rgb_strip.save(s_buf, format="JPEG", quality=rng.randint(22, 42))
                    s_buf.seek(0)
                    rgb_strip = Image.open(s_buf).convert("RGB")
            bgr_strip = cv2.cvtColor(np.asarray(rgb_strip, dtype=np.uint8), cv2.COLOR_RGB2BGR)
            norm_bgr_s, _ = normalize_for_cnic_inference(bgr_strip)
            strips[i] = cv2.cvtColor(norm_bgr_s, cv2.COLOR_BGR2GRAY)
        else:
            arr = np.asarray(strip_img, dtype=np.int16)
            if rng.random() < 0.50:
                noise = np.random.default_rng(rng.randint(0, 999999)).integers(-8, 9, size=(OCR_HEIGHT, OCR_WIDTH))
                arr = np.clip(arr + noise, 0, 255)
            strips[i] = arr.astype(np.uint8)

    out_path = dest / "ocr_strips_dataset.npz"
    np.savez_compressed(out_path, strips=strips, labels=np.array(labels, dtype=object))
    return out_path


def generate_ocr_and_zone_datasets(
    out_dir: str | Path = "ml_pipeline/data",
    num_cards: int = 4000,
    num_strips: int = 60000,
) -> tuple[Path, Path]:
    base = Path(out_dir)
    z_path = generate_zone_dataset(base / "zones", num_cards=num_cards)
    o_path = generate_ocr_strips_dataset(base / "ocr_strips", num_strips=num_strips)
    return z_path, o_path


if __name__ == "__main__":
    paths = export_preview_samples()
    print(f"Exported {len(paths)} preview samples to ml_pipeline/dist/preview_samples/")
