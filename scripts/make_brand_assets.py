#!/usr/bin/env python3
"""Renders BudgetFlow's brand assets (app icon, launch mark) into the asset catalog.

The mark: two rising "flow" ribbons on a deep navy-to-teal field, ending in a bright dot —
money in motion toward a forecast point. Run: python3 scripts/make_brand_assets.py
"""
import json, os, sys
from PIL import Image, ImageDraw, ImageFilter

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
XCASSETS = os.path.join(ROOT, "App", "Resources", "Assets.xcassets")

NAVY = (11, 27, 58)
DEEP_TEAL = (10, 92, 122)
TEAL = (25, 195, 177)
MINT = (124, 242, 201)
INDIGO = (122, 122, 255)

def lerp(a, b, t):
    return tuple(int(round(a[i] + (b[i] - a[i]) * t)) for i in range(len(a)))

def bezier(p0, p1, p2, p3, n=600):
    pts = []
    for i in range(n + 1):
        t = i / n
        mt = 1 - t
        x = mt**3 * p0[0] + 3 * mt**2 * t * p1[0] + 3 * mt * t**2 * p2[0] + t**3 * p3[0]
        y = mt**3 * p0[1] + 3 * mt**2 * t * p1[1] + 3 * mt * t**2 * p2[1] + t**3 * p3[1]
        pts.append((x, y))
    return pts

def stroke(draw, pts, width_start, width_end, color_start, color_end, alpha=255):
    n = len(pts)
    for i, (x, y) in enumerate(pts):
        t = i / (n - 1)
        r = (width_start + (width_end - width_start) * t) / 2
        c = lerp(color_start, color_end, t) + (alpha,)
        draw.ellipse((x - r, y - r, x + r, y + r), fill=c)

def mark(size, background=True):
    S = size * 2  # supersample
    img = Image.new("RGBA", (S, S), (0, 0, 0, 0))
    if background:
        bg = Image.new("RGBA", (S, S))
        px = bg.load()
        for y in range(S):
            for x in range(S):
                t = (x + y) / (2 * S)
                px[x, y] = lerp(NAVY, DEEP_TEAL, t) + (255,)
        img = bg
        glow = Image.new("RGBA", (S, S), (0, 0, 0, 0))
        gd = ImageDraw.Draw(glow)
        gd.ellipse((S * 0.45, S * 0.05, S * 1.15, S * 0.75), fill=TEAL + (70,))
        glow = glow.filter(ImageFilter.GaussianBlur(S * 0.08))
        img = Image.alpha_composite(img, glow)
    layer = Image.new("RGBA", (S, S), (0, 0, 0, 0))
    d = ImageDraw.Draw(layer)
    u = S / 1024.0
    # Lower ribbon (indigo, translucent)
    low = bezier((150 * u, 760 * u), (360 * u, 820 * u), (520 * u, 520 * u), (860 * u, 470 * u))
    stroke(d, low, 46 * u, 30 * u, INDIGO, (170, 170, 255), alpha=190)
    # Main ribbon (mint → teal), rising to the forecast point
    main = bezier((150 * u, 690 * u), (420 * u, 700 * u), (470 * u, 330 * u), (800 * u, 300 * u))
    stroke(d, main, 92 * u, 70 * u, MINT, TEAL)
    # Forecast dot with halo
    cx, cy = 815 * u, 296 * u
    d.ellipse((cx - 92 * u, cy - 92 * u, cx + 92 * u, cy + 92 * u), fill=(255, 255, 255, 60))
    d.ellipse((cx - 58 * u, cy - 58 * u, cx + 58 * u, cy + 58 * u), fill=(255, 255, 255, 255))
    img = Image.alpha_composite(img, layer)
    return img.resize((size, size), Image.LANCZOS)

def write_json(path, obj):
    with open(path, "w") as f:
        json.dump(obj, f, indent=2)
        f.write("\n")

def color_set(name, rgb, dark=None):
    d = os.path.join(XCASSETS, f"{name}.colorset")
    os.makedirs(d, exist_ok=True)
    def comp(c):
        return {"color-space": "srgb", "components": {"red": f"{c[0]/255:.3f}", "green": f"{c[1]/255:.3f}", "blue": f"{c[2]/255:.3f}", "alpha": "1.000"}}
    colors = [{"idiom": "universal", "color": comp(rgb)}]
    if dark:
        colors.append({"idiom": "universal", "appearances": [{"appearance": "luminosity", "value": "dark"}], "color": comp(dark)})
    write_json(os.path.join(d, "Contents.json"), {"colors": colors, "info": {"author": "xcode", "version": 1}})

def main():
    os.makedirs(XCASSETS, exist_ok=True)
    write_json(os.path.join(XCASSETS, "Contents.json"), {"info": {"author": "xcode", "version": 1}})
    icon_dir = os.path.join(XCASSETS, "AppIcon.appiconset")
    os.makedirs(icon_dir, exist_ok=True)
    icon = mark(1024).convert("RGB")  # App icons must be opaque
    icon.save(os.path.join(icon_dir, "AppIcon-1024.png"), optimize=True)
    write_json(os.path.join(icon_dir, "Contents.json"), {
        "images": [{"filename": "AppIcon-1024.png", "idiom": "universal", "platform": "ios", "size": "1024x1024"}],
        "info": {"author": "xcode", "version": 1}})
    launch_dir = os.path.join(XCASSETS, "LaunchMark.imageset")
    os.makedirs(launch_dir, exist_ok=True)
    for scale, px in ((2, 240), (3, 360)):
        mark(px, background=False).save(os.path.join(launch_dir, f"LaunchMark@{scale}x.png"), optimize=True)
    write_json(os.path.join(launch_dir, "Contents.json"), {
        "images": [{"idiom": "universal", "scale": "1x"},
                   {"filename": "LaunchMark@2x.png", "idiom": "universal", "scale": "2x"},
                   {"filename": "LaunchMark@3x.png", "idiom": "universal", "scale": "3x"}],
        "info": {"author": "xcode", "version": 1}})
    color_set("AccentColor", (15, 157, 138), dark=(46, 212, 191))
    color_set("LaunchBackground", NAVY)
    color_set("BrandNavy", NAVY, dark=(9, 20, 43))
    print("wrote", XCASSETS)

if __name__ == "__main__":
    sys.exit(main())
