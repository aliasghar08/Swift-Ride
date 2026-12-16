#!/usr/bin/env python3
"""Generate photorealistic desk-placed Pakistani NADRA SNIC specimen images."""

import math
import os
import random
from PIL import Image, ImageDraw, ImageFilter, ImageFont

WIDTH, HEIGHT = 1600, 1000
CARD_W = 1220
CARD_H = int(CARD_W / 1.586)  # ~769 px (ID-1 aspect ratio 1.586:1)
CARD_X = (WIDTH - CARD_W) // 2
CARD_Y = (HEIGHT - CARD_H) // 2
CORNER_RADIUS = 36


def load_font(size: int, bold: bool = False) -> ImageFont.FreeTypeFont:
    candidates = [
        "/System/Library/Fonts/Supplemental/Arial Bold.ttf" if bold else "/System/Library/Fonts/Supplemental/Arial.ttf",
        "/System/Library/Fonts/Helvetica.ttc",
        "/Library/Fonts/Arial.ttf",
    ]
    for path in candidates:
        if os.path.exists(path):
            try:
                return ImageFont.truetype(path, size)
            except Exception:
                continue
    return ImageFont.load_default()


def make_wood_background() -> Image.Image:
    rng = random.Random(42)
    img = Image.new("RGB", (WIDTH, HEIGHT), (138, 96, 62))
    draw = ImageDraw.Draw(img)
    for y in range(HEIGHT):
        wave = int(10 * math.sin(y * 0.04) + rng.randint(-4, 4))
        r = max(80, min(180, 138 + wave))
        g = max(55, min(130, 96 + int(wave * 0.7)))
        b = max(35, min(95, 62 + int(wave * 0.5)))
        draw.line([(0, y), (WIDTH, y)], fill=(r, g, b))
    return img.filter(ImageFilter.GaussianBlur(radius=1.2))


def draw_card_base(bg: Image.Image) -> tuple[Image.Image, ImageDraw.ImageDraw]:
    # Drop shadow
    shadow = Image.new("RGBA", (WIDTH, HEIGHT), (0, 0, 0, 0))
    sdraw = ImageDraw.Draw(shadow)
    sdraw.rounded_rectangle(
        [CARD_X + 10, CARD_Y + 14, CARD_X + CARD_W + 10, CARD_Y + CARD_H + 14],
        radius=CORNER_RADIUS,
        fill=(0, 0, 0, 110),
    )
    shadow = shadow.filter(ImageFilter.GaussianBlur(radius=12))

    base = bg.convert("RGBA")
    base = Image.alpha_composite(base, shadow)

    # Card body (soft off-white / pale green SNIC tint)
    card = Image.new("RGBA", (WIDTH, HEIGHT), (0, 0, 0, 0))
    cdraw = ImageDraw.Draw(card)
    cdraw.rounded_rectangle(
        [CARD_X, CARD_Y, CARD_X + CARD_W, CARD_Y + CARD_H],
        radius=CORNER_RADIUS,
        fill=(242, 247, 243, 255),
        outline=(20, 95, 52, 255),
        width=4,
    )
    # Dark green NADRA header bar
    cdraw.rounded_rectangle(
        [CARD_X, CARD_Y, CARD_X + CARD_W, CARD_Y + 115],
        radius=CORNER_RADIUS,
        fill=(14, 92, 48, 255),
    )
    cdraw.rectangle(
        [CARD_X, CARD_Y + 60, CARD_X + CARD_W, CARD_Y + 115],
        fill=(14, 92, 48, 255),
    )

    combined = Image.alpha_composite(base, card)
    return combined, ImageDraw.Draw(combined)


def draw_crescent_star(draw: ImageDraw.ImageDraw, cx: int, cy: int, r: int) -> None:
    # White crescent
    draw.ellipse([cx - r, cy - r, cx + r, cy + r], fill=(255, 255, 255, 255))
    draw.ellipse(
        [cx - int(r * 0.55), cy - int(r * 0.85), cx + int(r * 1.15), cy + int(r * 0.85)],
        fill=(14, 92, 48, 255),
    )
    # 5-point star
    sx, sy = cx + int(r * 0.45), cy - int(r * 0.25)
    sr = int(r * 0.35)
    pts = []
    for i in range(10):
        angle = math.radians(i * 36 - 90)
        rad = sr if i % 2 == 0 else sr * 0.42
        pts.append((sx + rad * math.cos(angle), sy + rad * math.sin(angle)))
    draw.polygon(pts, fill=(255, 255, 255, 255))


def draw_specimen_stamp(img: Image.Image) -> Image.Image:
    stamp_layer = Image.new("RGBA", (700, 180), (0, 0, 0, 0))
    sdraw = ImageDraw.Draw(stamp_layer)
    font = load_font(22, bold=True)
    sdraw.rounded_rectangle([10, 10, 680, 76], radius=10, outline=(190, 25, 25, 165), width=4)
    sdraw.text((28, 30), "SPECIMEN - FOR TESTING PURPOSES ONLY", font=font, fill=(190, 25, 25, 175))
    rotated = stamp_layer.rotate(18, expand=True, resample=Image.BICUBIC)
    out = img.copy()
    out.paste(rotated, (CARD_X + CARD_W - rotated.width - 18, CARD_Y + CARD_H - rotated.height - 10), rotated)
    return out


def generate_front(out_path: str) -> None:
    bg = make_wood_background()
    img, draw = draw_card_base(bg)

    f_header = load_font(28, bold=True)
    f_sub = load_font(22, bold=True)
    f_label = load_font(18, bold=True)
    f_val = load_font(25, bold=True)
    f_small = load_font(20, bold=False)

    draw_crescent_star(draw, CARD_X + 75, CARD_Y + 58, 34)
    draw.text((CARD_X + 135, CARD_Y + 24), "ISLAMIC REPUBLIC OF PAKISTAN", font=f_header, fill=(255, 255, 255, 255))
    draw.text((CARD_X + 135, CARD_Y + 62), "NATIONAL IDENTITY CARD  •  NADRA", font=f_sub, fill=(220, 245, 228, 255))

    # Gold EMV chip
    chip_x, chip_y = CARD_X + 55, CARD_Y + 150
    draw.rounded_rectangle([chip_x, chip_y, chip_x + 115, chip_y + 88], radius=12, fill=(214, 175, 72, 255), outline=(140, 105, 25, 255), width=3)
    draw.line([(chip_x + 38, chip_y), (chip_x + 38, chip_y + 88)], fill=(140, 105, 25, 255), width=2)
    draw.line([(chip_x + 76, chip_y), (chip_x + 76, chip_y + 88)], fill=(140, 105, 25, 255), width=2)
    draw.line([(chip_x, chip_y + 44), (chip_x + 115, chip_y + 44)], fill=(140, 105, 25, 255), width=2)

    # Portrait box on right
    px, py, pw, ph = CARD_X + CARD_W - 280, CARD_Y + 150, 220, 270
    draw.rounded_rectangle([px, py, px + pw, py + ph], radius=14, fill=(216, 228, 220, 255), outline=(14, 92, 48, 255), width=2)
    # Stylized head & shoulders silhouette
    draw.ellipse([px + 65, py + 45, px + 155, py + 135], fill=(82, 102, 92, 255))
    draw.pieslice([px + 30, py + 145, px + 190, py + 310], start=180, end=360, fill=(82, 102, 92, 255))

    # Left/center identity fields
    fx = CARD_X + 55
    draw.text((fx, CARD_Y + 265), "Name", font=f_label, fill=(75, 95, 82, 255))
    draw.text((fx, CARD_Y + 290), "TARIQ MEHMOOD", font=f_val, fill=(15, 25, 20, 255))

    draw.text((fx, CARD_Y + 345), "Father Name", font=f_label, fill=(75, 95, 82, 255))
    draw.text((fx, CARD_Y + 370), "MUHAMMAD YOUSAF", font=f_val, fill=(15, 25, 20, 255))

    draw.text((fx, CARD_Y + 430), "Gender", font=f_label, fill=(75, 95, 82, 255))
    draw.text((fx, CARD_Y + 455), "M", font=f_val, fill=(15, 25, 20, 255))

    draw.text((fx + 140, CARD_Y + 430), "Country of Stay", font=f_label, fill=(75, 95, 82, 255))
    draw.text((fx + 140, CARD_Y + 455), "Pakistan", font=f_val, fill=(15, 25, 20, 255))

    draw.text((fx, CARD_Y + 520), "Identity Number", font=f_label, fill=(75, 95, 82, 255))
    draw.text((fx, CARD_Y + 546), "33202-4819273-5", font=load_font(32, bold=True), fill=(10, 50, 28, 255))

    draw.text((fx + 390, CARD_Y + 520), "Date of Birth", font=f_label, fill=(75, 95, 82, 255))
    draw.text((fx + 390, CARD_Y + 548), "12.04.1988", font=f_small, fill=(15, 25, 20, 255))

    draw.text((fx, CARD_Y + 625), "Date of Issue", font=f_label, fill=(75, 95, 82, 255))
    draw.text((fx, CARD_Y + 650), "15.08.2022", font=f_small, fill=(15, 25, 20, 255))

    draw.text((fx + 240, CARD_Y + 625), "Date of Expiry", font=f_label, fill=(75, 95, 82, 255))
    draw.text((fx + 240, CARD_Y + 650), "15.08.2032", font=f_small, fill=(15, 25, 20, 255))

    img = draw_specimen_stamp(img)
    img.convert("RGB").save(out_path, quality=95)


def generate_back(out_path: str) -> None:
    bg = make_wood_background()
    img, draw = draw_card_base(bg)

    f_header = load_font(28, bold=True)
    f_sub = load_font(22, bold=True)
    f_label = load_font(18, bold=True)
    f_val = load_font(24, bold=True)
    f_small = load_font(20, bold=False)

    draw_crescent_star(draw, CARD_X + 75, CARD_Y + 58, 34)
    draw.text((CARD_X + 135, CARD_Y + 24), "ISLAMIC REPUBLIC OF PAKISTAN", font=f_header, fill=(255, 255, 255, 255))
    draw.text((CARD_X + 135, CARD_Y + 62), "NATIONAL IDENTITY CARD  •  REVERSE / BACK", font=f_sub, fill=(220, 245, 228, 255))

    # QR code matrix on left
    qx, qy, qsize = CARD_X + 55, CARD_Y + 150, 170
    draw.rectangle([qx, qy, qx + qsize, qy + qsize], fill=(255, 255, 255, 255), outline=(20, 20, 20, 255), width=2)
    rng = random.Random(99)
    cell = 10
    for r in range(1, qsize // cell - 1):
        for c in range(1, qsize // cell - 1):
            if rng.random() > 0.45:
                draw.rectangle(
                    [qx + c * cell, qy + r * cell, qx + (c + 1) * cell - 1, qy + (r + 1) * cell - 1],
                    fill=(15, 25, 20, 255),
                )

    # PDF417-style 1D/2D barcode below QR
    bx, by, bw, bh = CARD_X + 55, CARD_Y + 350, 230, 95
    draw.rectangle([bx, by, bx + bw, by + bh], fill=(255, 255, 255, 255), outline=(20, 20, 20, 255), width=2)
    for x in range(bx + 10, bx + bw - 10, 5):
        w = 2 if rng.random() > 0.5 else 4
        draw.rectangle([x, by + 10, x + w, by + bh - 10], fill=(15, 25, 20, 255))

    # Right side back fields
    rx = CARD_X + 330
    draw.text((rx, CARD_Y + 150), "Identity Number", font=f_label, fill=(75, 95, 82, 255))
    draw.text((rx, CARD_Y + 176), "33202-4819273-5", font=load_font(30, bold=True), fill=(10, 50, 28, 255))

    draw.text((rx, CARD_Y + 240), "Present Address", font=f_label, fill=(75, 95, 82, 255))
    draw.text((rx, CARD_Y + 266), "House No. 18, Street 4, Satellite Town,", font=f_val, fill=(15, 25, 20, 255))
    draw.text((rx, CARD_Y + 298), "Jhang, Punjab, Pakistan", font=f_val, fill=(15, 25, 20, 255))

    draw.text((rx, CARD_Y + 365), "Permanent Address", font=f_label, fill=(75, 95, 82, 255))
    draw.text((rx, CARD_Y + 391), "House No. 18, Street 4, Satellite Town,", font=f_val, fill=(15, 25, 20, 255))
    draw.text((rx, CARD_Y + 423), "Jhang, Punjab, Pakistan", font=f_val, fill=(15, 25, 20, 255))

    draw.text((rx, CARD_Y + 495), "Family No.", font=f_label, fill=(75, 95, 82, 255))
    draw.text((rx, CARD_Y + 520), "9876543-2", font=f_small, fill=(15, 25, 20, 255))

    draw.text((rx + 260, CARD_Y + 495), "Date of Issue", font=f_label, fill=(75, 95, 82, 255))
    draw.text((rx + 260, CARD_Y + 520), "15.08.2022", font=f_small, fill=(15, 25, 20, 255))

    # Registrar signature block
    draw.line([(CARD_X + 55, CARD_Y + 640), (CARD_X + 310, CARD_Y + 640)], fill=(40, 60, 48, 255), width=2)
    draw.text((CARD_X + 55, CARD_Y + 650), "Registrar General of Pakistan", font=f_label, fill=(75, 95, 82, 255))

    img = draw_specimen_stamp(img)
    img.convert("RGB").save(out_path, quality=95)


if __name__ == "__main__":
    generate_front("/tmp/tariq_mehmood_cnic_front.jpg")
    generate_back("/tmp/tariq_mehmood_cnic_back.jpg")
    print("Generated /tmp/tariq_mehmood_cnic_front.jpg and /tmp/tariq_mehmood_cnic_back.jpg")
