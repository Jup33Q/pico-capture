#!/usr/bin/env python3
"""生成 PicoCap 应用图标。

设计：深蓝→紫渐变 + Big Sur 圆角矩形底，中央白色 VR 头显面罩（带鼻托缺口），
四周青色取景器角框（capture 意象），右上红色录制点。

用法：
    python3 tools/make_icon.py            # 生成 assets/icon_1024.png
    python3 tools/make_icon.py --iconset  # 额外生成 assets/PicoCap.iconset 与 PicoCap.icns
"""
import subprocess
import sys
from pathlib import Path

import numpy as np
from PIL import Image, ImageDraw, ImageFilter

S = 1024
ROOT = Path(__file__).resolve().parent.parent
ASSETS = ROOT / "assets"

# 配色
NAVY = np.array([0x17, 0x21, 0x44], dtype=float)      # 渐变起点（深藏青）
VIOLET = np.array([0x42, 0x1E, 0x6E], dtype=float)    # 渐变终点（紫）
VISOR = (244, 247, 255, 255)                          # 头显面罩（近白）
CYAN = (125, 211, 252, 240)                           # 取景器角框
RED = (255, 69, 58, 255)                              # 录制点


def gradient_background() -> Image.Image:
    """对角线渐变背景（左上深藏青 → 右下紫）。"""
    t = np.linspace(0, 1, S)
    diag = t[None, :] * 0.45 + t[:, None] * 0.55
    arr = (NAVY[None, None, :] * (1 - diag[..., None])
           + VIOLET[None, None, :] * diag[..., None]).astype(np.uint8)
    return Image.fromarray(arr, "RGB").convert("RGBA")


def add_top_glow(img: Image.Image) -> Image.Image:
    """顶部一层柔和的冷光，增加通透感。"""
    glow = Image.new("RGBA", (S, S), (0, 0, 0, 0))
    gd = ImageDraw.Draw(glow)
    gd.ellipse([-260, -620, S + 260, 260], fill=(130, 150, 255, 70))
    glow = glow.filter(ImageFilter.GaussianBlur(90))
    return Image.alpha_composite(img, glow)


def draw_visor(img: Image.Image) -> None:
    """白色 VR 头显面罩：圆角矩形 + 底部中央鼻托半圆缺口 + 顶部高光条。"""
    vx0, vy0, vx1, vy1 = 232, 336, 792, 688
    radius = 150
    notch_cx, notch_cy, notch_r = S // 2, vy1, 98

    visor = Image.new("RGBA", (S, S), (0, 0, 0, 0))
    vd = ImageDraw.Draw(visor)
    # 投影（先画在面罩层下方）
    shadow = Image.new("RGBA", (S, S), (0, 0, 0, 0))
    sd = ImageDraw.Draw(shadow)
    sd.rounded_rectangle([vx0 + 8, vy0 + 26, vx1 + 8, vy1 + 26], radius=radius,
                         fill=(0, 0, 0, 110))
    shadow = shadow.filter(ImageFilter.GaussianBlur(22))
    img.alpha_composite(shadow)

    vd.rounded_rectangle([vx0, vy0, vx1, vy1], radius=radius, fill=VISOR)
    # 鼻托缺口：从 alpha 中挖掉圆形
    hole = Image.new("L", (S, S), 0)
    ImageDraw.Draw(hole).ellipse(
        [notch_cx - notch_r, notch_cy - notch_r, notch_cx + notch_r, notch_cy + notch_r],
        fill=255)
    zero = Image.new("L", (S, S), 0)
    visor.putalpha(Image.composite(zero, visor.getchannel("A"), hole))
    # 面罩顶部高光条（玻璃反光意象）
    sheen = Image.new("RGBA", (S, S), (0, 0, 0, 0))
    ImageDraw.Draw(sheen).rounded_rectangle(
        [vx0 + 56, vy0 + 52, vx1 - 56, vy0 + 138], radius=44,
        fill=(125, 211, 252, 95))
    sheen = sheen.filter(ImageFilter.GaussianBlur(6))
    visor = Image.alpha_composite(visor, sheen)
    img.alpha_composite(visor)


def draw_viewfinder(img: Image.Image) -> None:
    """四角取景器框线（capture 意象），线宽 38、臂长 132。"""
    d = ImageDraw.Draw(img)
    fx0, fy0, fx1, fy1 = 148, 168, S - 148, S - 168
    L, W = 132, 38
    # 左上
    d.line([(fx0 + L, fy0), (fx0, fy0), (fx0, fy0 + L)], fill=CYAN, width=W, joint="curve")
    # 右上
    d.line([(fx1 - L, fy0), (fx1, fy0), (fx1, fy0 + L)], fill=CYAN, width=W, joint="curve")
    # 左下
    d.line([(fx0, fy1 - L), (fx0, fy1), (fx0 + L, fy1)], fill=CYAN, width=W, joint="curve")
    # 右下
    d.line([(fx1 - L, fy1), (fx1, fy1), (fx1, fy1 - L)], fill=CYAN, width=W, joint="curve")


def draw_record_dot(img: Image.Image) -> None:
    """右上红色录制点，带光晕；放在取景框内、避开角框线。"""
    cx, cy, r = S - 270, 268, 52
    halo = Image.new("RGBA", (S, S), (0, 0, 0, 0))
    ImageDraw.Draw(halo).ellipse([cx - r - 26, cy - r - 26, cx + r + 26, cy + r + 26],
                                 fill=(255, 69, 58, 120))
    halo = halo.filter(ImageFilter.GaussianBlur(18))
    img.alpha_composite(halo)
    ImageDraw.Draw(img).ellipse([cx - r, cy - r, cx + r, cy + r], fill=RED)


def rounded_mask() -> Image.Image:
    mask = Image.new("L", (S, S), 0)
    ImageDraw.Draw(mask).rounded_rectangle([0, 0, S - 1, S - 1], radius=224, fill=255)
    return mask


def main() -> int:
    ASSETS.mkdir(exist_ok=True)
    img = gradient_background()
    img = add_top_glow(img)
    draw_viewfinder(img)
    draw_visor(img)
    draw_record_dot(img)
    img.putalpha(rounded_mask())

    out = ASSETS / "icon_1024.png"
    img.save(out)
    print(f"written: {out}")

    if "--iconset" in sys.argv:
        iconset = ASSETS / "PicoCap.iconset"
        iconset.mkdir(exist_ok=True)
        specs = [
            (16, "icon_16x16.png"), (32, "icon_16x16@2x.png"),
            (32, "icon_32x32.png"), (64, "icon_32x32@2x.png"),
            (128, "icon_128x128.png"), (256, "icon_128x128@2x.png"),
            (256, "icon_256x256.png"), (512, "icon_256x256@2x.png"),
            (512, "icon_512x512.png"), (1024, "icon_512x512@2x.png"),
        ]
        for size, name in specs:
            img.resize((size, size), Image.LANCZOS).save(iconset / name)
        icns = ASSETS / "PicoCap.icns"
        subprocess.run(["iconutil", "-c", "icns", str(iconset), "-o", str(icns)], check=True)
        print(f"written: {icns}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())