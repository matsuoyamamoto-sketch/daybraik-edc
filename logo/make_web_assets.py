"""DaybrAIk のロゴ（暫定、2026-12-12）から画面用の画像を作る。

使い方（リポジトリの一番上で）:
    python logo/make_web_assets.py logo/DaybrAIk_icon.jpeg logo/DaybrAIk_logo.jpeg web/public

作るもの（web/public の下）: icon.png（512、背景は透明）、icon-maskable.png（512、白の背景・余白を広く）、
apple-touch-icon.png（180、白の背景）、favicon.ico（16・32・48）、brand/daybraik-mark.png（上の帯のマーク）、
brand/daybraik-logo.png（ログイン前の画面の文字入りのロゴ、幅 840）、brand/daybraik-logo-print.png（CRF 見本・aCRF の
ページの左下のロゴ、幅 300。高さ 5.5mm で印刷する）。元の JPEG の白い背景は透明にする。
元のロゴと同じフォルダにも、リポジトリの README.md 用の daybraik-readme-light.png（明るい背景用）と daybraik-readme-dark.png
（暗い背景用。紺の部分を明るくする）を作る（幅 640。README では半分の 320 で表示する）。
Pillow と numpy が要る。
"""
import os
import sys
import numpy as np
from PIL import Image
src_icon, src_logo, out = sys.argv[1], sys.argv[2], sys.argv[3]

def to_rgba(path):
    a = np.asarray(Image.open(path).convert("RGB")).astype(np.float64)
    m = a.min(axis=2)
    # 白の上に描いた色を透明の背景に戻す（JPEG の白のにじみは消す）
    alpha = np.clip((255 - 10 - m) / (255 - 10 - 70), 0, 1)
    safe = np.where(alpha > 0, alpha, 1)[..., None]
    rgb = np.clip((a - (1 - alpha[..., None]) * 255) / safe, 0, 255)
    img = np.dstack([rgb, alpha * 255]).astype(np.uint8)
    return Image.fromarray(img, "RGBA")

def for_dark(img):
    """暗い背景で読めるよう、暗い色ほど白に近づける（水色の部分はほぼそのまま）"""
    a = np.asarray(img).astype(np.float64)
    rgb = a[..., :3]
    luma = rgb @ np.array([0.2126, 0.7152, 0.0722])
    lift = np.clip((150 - luma) / 110, 0, 1)[..., None] * 0.88
    out = np.dstack([rgb + (255 - rgb) * lift, a[..., 3]])
    return Image.fromarray(np.round(out).astype(np.uint8), "RGBA")

def crop(img, pad_ratio):
    bbox = img.getchannel("A").point(lambda v: 255 if v > 24 else 0).getbbox()
    c = img.crop(bbox)
    w, h = c.size
    side_pad = int(max(w, h) * pad_ratio)
    return c, side_pad

def square(img, size, pad_ratio, bg=None):
    c, _ = crop(img, 0)
    w, h = c.size
    inner = int(size * (1 - 2 * pad_ratio))
    scale = inner / max(w, h)
    c = c.resize((max(1, round(w * scale)), max(1, round(h * scale))), Image.LANCZOS)
    canvas = Image.new("RGBA", (size, size), bg or (255, 255, 255, 0))
    canvas.alpha_composite(c, ((size - c.width) // 2, (size - c.height) // 2))
    return canvas

os.makedirs(f"{out}/brand", exist_ok=True)
mark = to_rgba(src_icon)
logo = to_rgba(src_logo)
square(mark, 512, 0.04).save(f"{out}/icon.png", optimize=True)
square(mark, 512, 0.14, (255, 255, 255, 255)).convert("RGB").save(f"{out}/icon-maskable.png", optimize=True)
square(mark, 180, 0.08, (255, 255, 255, 255)).convert("RGB").save(f"{out}/apple-touch-icon.png", optimize=True)
square(mark, 256, 0.04).save(f"{out}/favicon.ico", sizes=[(16, 16), (32, 32), (48, 48)])
square(mark, 96, 0.0).save(f"{out}/brand/daybraik-mark.png", optimize=True)
c, _ = crop(logo, 0)
target_w = 840
c = c.resize((target_w, round(c.height * target_w / c.width)), Image.LANCZOS)
c.save(f"{out}/brand/daybraik-logo.png", optimize=True)
print("logo size", c.size)
p, _ = crop(logo, 0)
p = p.resize((300, round(p.height * 300 / p.width)), Image.LANCZOS)
p.save(f"{out}/brand/daybraik-logo-print.png", optimize=True)
print("print logo size", p.size)
r, _ = crop(logo, 0)
r = r.resize((640, round(r.height * 640 / r.width)), Image.LANCZOS)
for name, image in (("light", r), ("dark", for_dark(r))):
    image.quantize(256, method=Image.Quantize.FASTOCTREE).save(os.path.join(os.path.dirname(src_logo), f"daybraik-readme-{name}.png"), optimize=True)
print("readme logo size", r.size)
