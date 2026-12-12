"""Draws the vanta-inventory item icons (original flat art, MIT like the repository).

Every icon is built here from basic shapes; no game asset or third-party image is used.
Run from the repository root:  python -I mods/vanta-inventory/icons/make_icons.py
Writes 64x64 RGBA PNGs next to this file, one per item id, plus unknown.png, and the overlay
menu's banner (banner.png, 864x192).
Needs Pillow. The output is deterministic for a given Pillow version.
"""
from pathlib import Path

from PIL import Image, ImageDraw

SIZE = 64
SCALE = 4  # drawn at 256x256, then downsampled for smooth edges
OUT = Path(__file__).resolve().parent


def canvas():
    img = Image.new("RGBA", (SIZE * SCALE, SIZE * SCALE), (0, 0, 0, 0))
    return img, ImageDraw.Draw(img)


def s(*values):
    """Scales 64-px design coordinates to the drawing canvas."""
    return [v * SCALE for v in values]


def outline(color):
    return {"outline": color, "width": 2 * SCALE}


DARK = (24, 27, 33, 255)


def water_bottle(d):
    d.rounded_rectangle(s(26, 6, 38, 14), radius=2 * SCALE, fill=(40, 90, 170, 255), **outline(DARK))  # cap
    d.rounded_rectangle(s(22, 14, 42, 22), radius=4 * SCALE, fill=(150, 200, 240, 255), **outline(DARK))  # neck
    d.rounded_rectangle(s(18, 20, 46, 58), radius=8 * SCALE, fill=(120, 185, 240, 255), **outline(DARK))  # body
    d.rectangle(s(19, 34, 45, 46), fill=(240, 245, 250, 255))  # label
    d.polygon(s(32, 37, 28, 43, 36, 43), fill=(60, 140, 220, 255))  # drop
    d.rounded_rectangle(s(23, 24, 27, 32), radius=2 * SCALE, fill=(210, 235, 255, 255))  # shine


def canned_food(d):
    d.rounded_rectangle(s(14, 14, 50, 56), radius=4 * SCALE, fill=(175, 180, 188, 255), **outline(DARK))
    d.ellipse(s(14, 8, 50, 20), fill=(205, 210, 216, 255), **outline(DARK))  # lid
    d.ellipse(s(20, 11, 44, 17), outline=(140, 145, 152, 255), width=SCALE)
    d.rectangle(s(15, 26, 49, 46), fill=(200, 70, 50, 255))  # label
    d.ellipse(s(26, 30, 38, 42), fill=(250, 200, 80, 255))  # label mark


def bandage(d):
    d.rounded_rectangle(s(8, 22, 56, 42), radius=8 * SCALE, fill=(235, 205, 170, 255), **outline(DARK))
    d.rounded_rectangle(s(24, 24, 40, 40), radius=2 * SCALE, fill=(250, 245, 235, 255))  # pad
    d.rectangle(s(30, 26, 34, 38), fill=(210, 50, 50, 255))  # cross
    d.rectangle(s(26, 30, 38, 34), fill=(210, 50, 50, 255))
    for x in (12, 16, 46, 50):
        d.ellipse(s(x, 30, x + 2, 32), fill=(200, 170, 135, 255))  # holes


def scrap(d):
    d.polygon(s(10, 44, 22, 24, 34, 30, 30, 50), fill=(120, 126, 134, 255), **outline(DARK))
    d.polygon(s(30, 20, 52, 14, 54, 34, 36, 36), fill=(160, 120, 90, 255), **outline(DARK))  # rusty plate
    d.polygon(s(28, 40, 50, 40, 56, 54, 24, 56), fill=(150, 156, 164, 255), **outline(DARK))
    for x, y in ((40, 24), (46, 28), (38, 47)):
        d.ellipse(s(x, y, x + 3, y + 3), fill=DARK)  # bolt holes


def cloth(d):
    d.rounded_rectangle(s(10, 30, 54, 54), radius=3 * SCALE, fill=(70, 110, 160, 255), **outline(DARK))
    d.rounded_rectangle(s(12, 18, 52, 38), radius=3 * SCALE, fill=(95, 140, 190, 255), **outline(DARK))
    d.rounded_rectangle(s(14, 8, 50, 26), radius=3 * SCALE, fill=(125, 170, 215, 255), **outline(DARK))
    for y in (14, 20):
        d.line(s(18, y, 46, y), fill=(160, 195, 230, 255), width=SCALE)  # weave


def duct_tape(d):
    d.ellipse(s(8, 10, 56, 54), fill=(150, 155, 162, 255), **outline(DARK))
    d.ellipse(s(22, 22, 42, 42), fill=(205, 175, 120, 255), **outline(DARK))  # cardboard core
    d.ellipse(s(26, 26, 38, 38), fill=(0, 0, 0, 0))
    d.polygon(s(44, 44, 58, 52, 54, 58, 40, 50), fill=(150, 155, 162, 255), **outline(DARK))  # loose end


def jerry_can(d):
    d.rounded_rectangle(s(12, 16, 52, 58), radius=4 * SCALE, fill=(200, 45, 40, 255), **outline(DARK))
    d.rounded_rectangle(s(16, 8, 36, 16), radius=2 * SCALE, fill=(170, 35, 30, 255), **outline(DARK))  # handle
    d.rectangle(s(40, 8, 46, 18), fill=(70, 70, 75, 255), **outline(DARK))  # spout
    d.line(s(18, 24, 46, 52), fill=(150, 30, 25, 255), width=3 * SCALE)  # embossed X
    d.line(s(46, 24, 18, 52), fill=(150, 30, 25, 255), width=3 * SCALE)


def repair_kit(d):
    d.rounded_rectangle(s(8, 22, 56, 54), radius=4 * SCALE, fill=(235, 150, 40, 255), **outline(DARK))
    d.rounded_rectangle(s(22, 12, 42, 24), radius=3 * SCALE, outline=DARK, width=3 * SCALE)  # handle
    d.rectangle(s(9, 32, 55, 35), fill=(190, 110, 20, 255))  # lid line
    d.rounded_rectangle(s(18, 40, 46, 45), radius=2 * SCALE, fill=(90, 95, 105, 255))  # wrench shaft
    d.ellipse(s(40, 37, 50, 48), fill=(90, 95, 105, 255))
    d.ellipse(s(44, 40, 49, 45), fill=(235, 150, 40, 255))  # wrench mouth


def cash(d):
    d.rounded_rectangle(s(6, 22, 54, 50), radius=3 * SCALE, fill=(70, 140, 80, 255), **outline(DARK))
    d.rounded_rectangle(s(10, 16, 58, 44), radius=3 * SCALE, fill=(100, 175, 105, 255), **outline(DARK))
    d.ellipse(s(26, 22, 42, 38), fill=(70, 140, 80, 255))
    d.rectangle(s(33, 25, 35, 35), fill=(200, 235, 200, 255))  # coin-like mark
    d.rectangle(s(30, 28, 38, 30), fill=(200, 235, 200, 255))
    d.rectangle(s(30, 32, 38, 34), fill=(200, 235, 200, 255))


def unknown(d):
    d.rounded_rectangle(s(12, 12, 52, 52), radius=6 * SCALE, fill=(90, 95, 105, 255), **outline(DARK))
    d.ellipse(s(28, 42, 36, 50), fill=(220, 225, 230, 255))  # dot
    d.arc(s(22, 14, 42, 34), start=180, end=40, fill=(220, 225, 230, 255), width=4 * SCALE)
    d.line(s(39, 29, 32, 34), fill=(220, 225, 230, 255), width=4 * SCALE)
    d.line(s(32, 33, 32, 39), fill=(220, 225, 230, 255), width=4 * SCALE)


ICONS = {
    "water_bottle": water_bottle,
    "canned_food": canned_food,
    "bandage": bandage,
    "scrap": scrap,
    "cloth": cloth,
    "duct_tape": duct_tape,
    "jerry_can": jerry_can,
    "repair_kit": repair_kit,
    "cash": cash,
    "unknown": unknown,
}


def banner():
    """The overlay menu's banner, 864x192 (drawn at 432x96 on a 1080p screen). No text: the
    menu draws its title on top."""
    w, h = 864, 192
    img = Image.new("RGBA", (w * SCALE, h * SCALE), (0, 0, 0, 0))
    d = ImageDraw.Draw(img)
    top, bottom = (70, 30, 120), (30, 12, 56)
    for y in range(h * SCALE):
        t = y / (h * SCALE - 1)
        c = tuple(round(top[i] + (bottom[i] - top[i]) * t) for i in range(3)) + (245,)
        d.line([(0, y), (w * SCALE, y)], fill=c)
    layer = Image.new("RGBA", img.size, (0, 0, 0, 0))
    ld = ImageDraw.Draw(layer)
    for x in range(-h, w + h, 72):  # faint diagonal stripes, blended
        ld.polygon(s(x, h, x + 24, h, x + 24 + h, 0, x + h, 0), fill=(150, 100, 220, 28))
    img = Image.alpha_composite(img, layer)
    d = ImageDraw.Draw(img)
    d.rectangle(s(0, h - 6, w, h), fill=(231, 172, 80, 255))  # gold base line
    img = img.resize((w, h), Image.LANCZOS)
    img.save(OUT / "banner.png", optimize=True)
    print("banner.png")


def main():
    for name, paint in ICONS.items():
        img, d = canvas()
        paint(d)
        img = img.resize((SIZE, SIZE), Image.LANCZOS)
        img.save(OUT / f"{name}.png", optimize=True)
        print(f"{name}.png")
    banner()


if __name__ == "__main__":
    main()
