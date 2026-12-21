#!/usr/bin/env python3
"""Draws Resources/IvyAppIcon.png: the companion's own pixel-art face, cut from its first sprite, put back on its
pixel grid so it stays crisp, on a sprout-green rounded square on the macOS icon grid (824 of 1024).
Needs Pillow. Then run scripts/make-app-icon.sh to rebuild AppIcon.icns."""
import pathlib
from PIL import Image, ImageDraw, ImageFilter

ROOT = pathlib.Path(__file__).resolve().parent.parent
SPRITES = ROOT / "Sources/Ivy/Resources/IvyCompanionSprites.png"

def pixel_head(grid=6.0, box=(75, 25, 295, 245)):
    head = Image.open(SPRITES).convert("RGBA").crop(box)
    n = round((box[2] - box[0]) / grid)
    small = head.resize((n, n), Image.BOX)
    small.putalpha(small.getchannel("A").point(lambda a: 255 if a > 110 else 0))
    return small

def lerp(a, b, t): return tuple(round(a[i] + (b[i] - a[i]) * t) for i in range(3))

def icon(top, bottom, size=1024, glow=None):
    canvas = Image.new("RGBA", (size, size), (0, 0, 0, 0))
    body = (100, 100, 924, 924)            # macOS grid: 824 body on a 1024 canvas
    radius = 185
    mask = Image.new("L", (size, size), 0)
    ImageDraw.Draw(mask).rounded_rectangle(body, radius, fill=255)
    # soft drop shadow
    shadow = Image.new("RGBA", (size, size), (0, 0, 0, 0))
    shadow.putalpha(mask.point(lambda a: int(a * 0.32)).filter(ImageFilter.GaussianBlur(18)))
    canvas.alpha_composite(shadow, (0, 12))
    # vertical gradient fill
    fill = Image.new("RGBA", (size, size))
    d = ImageDraw.Draw(fill)
    for y in range(size):
        d.line([(0, y), (size, y)], fill=lerp(top, bottom, max(0, min(1, (y - 100) / 824))) + (255,))
    if glow:  # soft light behind the head
        g = Image.new("L", (size, size), 0)
        ImageDraw.Draw(g).ellipse((262, 200, 762, 700), fill=110)
        fill = Image.composite(Image.new("RGBA", (size, size), glow + (255,)), fill, g.filter(ImageFilter.GaussianBlur(90)))
    # pixel head, crisp, anchored to the bottom edge
    head = pixel_head()
    scale = 18                              # 37 art pixels -> 666 px
    big = head.resize((head.width * scale, head.height * scale), Image.NEAREST)
    x = (size - big.width) // 2
    y = 924 - big.height + 2
    layer = fill.copy()
    layer.alpha_composite(big, (x, y))
    layer.putalpha(mask)
    canvas.alpha_composite(layer)
    # hairline edge
    ImageDraw.Draw(canvas).rounded_rectangle(body, radius, outline=(255, 255, 255, 38), width=3)
    return canvas

if __name__ == "__main__":
    icon((150, 208, 150), (58, 140, 82), glow=(214, 240, 205)).save(ROOT / "Sources/Ivy/Resources/IvyAppIcon.png")
    print("Wrote Sources/Ivy/Resources/IvyAppIcon.png")
