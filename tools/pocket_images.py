#!/usr/bin/env python3
"""The two pictures the Pocket's menu wants: the platform image (521 x 165) and the core's
icon (36 x 36). The platform image is core/art/platform.png (the user's picture, 2026-12-05;
sega-model-1.png in the project folder), the icon plain lettering for now.

    tools/pocket_images.py      writes core/dist/platforms/_images/segamodel1.bin and core/dist/icon.bin

Analogue's format: 2 bytes a pixel, the brightness in the first byte and 0 in the second, the
picture turned 90 degrees counter-clockwise, the brightness stored inverted (255 is black).
"""
import os

from PIL import Image, ImageDraw, ImageFont

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))


def to_bin(im, path):
    w, h = im.size
    px = im.load()
    b = bytearray(w * h * 2)
    for y in range(h):
        for x in range(w):
            b[((w - 1 - x) * h + y) * 2] = 255 - px[x, y]
    with open(path, "wb") as f:
        f.write(b)


def lettering(size, text, scale):
    small = Image.new("L", (size[0] // scale, size[1] // scale), 0)
    d = ImageDraw.Draw(small)
    font = ImageFont.load_default()
    box = d.textbbox((0, 0), text, font=font)
    d.text(((small.size[0] - box[2]) // 2, (small.size[1] - box[3]) // 2), text, fill=255, font=font)
    return small.resize((small.size[0] * scale, small.size[1] * scale), Image.NEAREST).crop((0, 0) + size)


def main():
    dist = os.path.join(ROOT, "core", "dist")
    os.makedirs(os.path.join(dist, "platforms", "_images"), exist_ok=True)
    art = os.path.join(ROOT, "core", "art", "platform.png")
    if os.path.exists(art):
        plat = Image.open(art).convert("L")
        assert plat.size == (521, 165), "the platform image is 521 x 165"
    else:
        plat = Image.new("L", (521, 165), 0)
        plat.paste(lettering((520, 164), "SEGA MODEL 1", 4), (0, 0))
    to_bin(plat, os.path.join(dist, "platforms", "_images", "model1.bin"))
    icon = Image.new("L", (36, 36), 0)
    icon.paste(lettering((36, 36), "M1", 2), (0, 0))
    to_bin(icon, os.path.join(dist, "icon.bin"))
    print("platform image and icon written to", dist)


if __name__ == "__main__":
    main()
