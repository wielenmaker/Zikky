"""Builds P0's app icon (assets/P0.icns), preview (design/icon.png), and
256px logo (assets/logo.png) from logo.png (1024x1024 RGBA macOS icon).

Usage: python3 design/icon.py  (needs Pillow)
"""
import os, subprocess, sys, tempfile
from PIL import Image

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
canvas = Image.open(os.path.join(ROOT, "logo.png")).convert("RGBA").resize((1024, 1024), Image.LANCZOS)

canvas.resize((256, 256), Image.LANCZOS).save(os.path.join(ROOT, "assets", "logo.png"))

with tempfile.TemporaryDirectory() as tmp:
    iconset = os.path.join(tmp, "P0.iconset")
    os.mkdir(iconset)
    for pt in (16, 32, 128, 256, 512):
        for scale in (1, 2):
            name = f"icon_{pt}x{pt}{'@2x' if scale == 2 else ''}.png"
            canvas.resize((pt * scale,) * 2, Image.LANCZOS).save(os.path.join(iconset, name))
    out = os.path.join(ROOT, "assets", "P0.icns")
    subprocess.run(["iconutil", "-c", "icns", iconset, "-o", out], check=True)
canvas.save(os.path.join(ROOT, "design", "icon.png"))
print("wrote assets/P0.icns, assets/logo.png, design/icon.png", file=sys.stderr)
