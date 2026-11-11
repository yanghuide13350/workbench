#!/usr/bin/env python3
"""把一张方形 logo（白底、圆角方块铺满画布）做成应用图标和侧边栏小标。

用法：python3 tools/make_icon.py <源图.png>
输出：
  Resources/AppIcon.icns   按 macOS 图标网格：1024 画布里图形占 824，留透明边和投影
  Resources/BrandMark.png  侧边栏用：抠掉白角、去掉留白，256×256
"""
import os
import shutil
import subprocess
import sys
import tempfile

from PIL import Image, ImageFilter

HERE = os.path.dirname(os.path.abspath(__file__))
RES = os.path.join(HERE, "..", "Resources")


def outer_white(im):
    """从四个角往里漫，连着画布边的白色才算背景（中间发光的白色不算），再外扩几像素盖住抗锯齿边。"""
    w, h = im.size
    src = im.load()
    seen = bytearray(w * h)
    stack = [(0, 0), (w - 1, 0), (0, h - 1), (w - 1, h - 1)]
    while stack:
        x, y = stack.pop()
        if x < 0 or y < 0 or x >= w or y >= h or seen[y * w + x] or min(src[x, y]) < 200:
            continue
        seen[y * w + x] = 1
        stack += [(x + 1, y), (x - 1, y), (x, y + 1), (x, y - 1)]
    mask = Image.frombytes("L", (w, h), bytes(v * 255 for v in seen))
    return mask.filter(ImageFilter.MaxFilter(9)).load()


def cut_out(path):
    """白角变透明：只在外圈背景里按"离白色多远"算不透明度，再把边缘混进去的白色减掉，避免白边。"""
    im = Image.open(path).convert("RGB")
    out = Image.new("RGBA", im.size)
    src, dst = im.load(), out.load()
    background = outer_white(im)
    w, h = im.size
    for y in range(h):
        for x in range(w):
            r, g, b = src[x, y]
            if not background[x, y]:
                dst[x, y] = (r, g, b, 255)
                continue
            a = min(1.0, max(0.0, (250 - min(r, g, b)) / 120))
            if a <= 0:
                dst[x, y] = (0, 0, 0, 0)
                continue
            # 颜色 = a·前景 + (1-a)·白 → 反解前景
            un = lambda c: int(max(0, min(255, (c - (1 - a) * 255) / a)))
            dst[x, y] = (un(r), un(g), un(b), int(a * 255))
    box = out.getchannel("A").point(lambda v: 255 if v > 8 else 0).getbbox()
    return out.crop(box)


def icon_canvas(shape, size=1024, body=824):
    shape = shape.resize((body, body), Image.LANCZOS)
    canvas = Image.new("RGBA", (size, size), (0, 0, 0, 0))
    offset = ((size - body) // 2, (size - body) // 2 - 6)
    shadow = Image.new("RGBA", (size, size), (0, 0, 0, 0))
    alpha = shape.getchannel("A").point(lambda v: int(v * 0.32))
    shadow.paste((0, 0, 0, 255), (offset[0], offset[1] + 12), alpha)
    canvas = Image.alpha_composite(canvas, shadow.filter(ImageFilter.GaussianBlur(14)))
    canvas.alpha_composite(shape, offset)
    return canvas


def main():
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    shape = cut_out(sys.argv[1])
    shape.resize((256, 256), Image.LANCZOS).save(os.path.join(RES, "BrandMark.png"))
    icon = icon_canvas(shape)
    work = tempfile.mkdtemp()
    try:
        iconset = os.path.join(work, "AppIcon.iconset")
        os.mkdir(iconset)
        for pt in (16, 32, 128, 256, 512):
            for scale in (1, 2):
                px = pt * scale
                name = f"icon_{pt}x{pt}{'@2x' if scale == 2 else ''}.png"
                icon.resize((px, px), Image.LANCZOS).save(os.path.join(iconset, name))
        subprocess.run(["iconutil", "-c", "icns", iconset, "-o", os.path.join(RES, "AppIcon.icns")], check=True)
    finally:
        shutil.rmtree(work)
    print("已生成 Resources/AppIcon.icns 和 Resources/BrandMark.png")


if __name__ == "__main__":
    main()
