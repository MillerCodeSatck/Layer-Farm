"""无引擎预览：用 Python 复刻 layer_stack_view.gd 的构图，输出 PNG 拼图。
用于在没装 Godot 时先判断"2.5D 逐层堆叠"的构图是否成立（GDD 风险 4）。
只依赖标准库（自写最小 PNG 编码），不引入 Pillow。

用法：python tools/preview/render_stack_preview.py --out preview.png
SPDX-License-Identifier: GPL-3.0-or-later
"""
from __future__ import annotations

import argparse
import math
import random
import struct
import zlib

PANEL_W, PANEL_H = 450, 350
BED_SIZE = 190.0
PROFILE_POINTS = 72
# 层高与层数的乘积决定模型总高度。要让"摆件"看起来是竖立的：
# 总高（如 2.2×底板半宽）需要 LAYER_HEIGHT_PX × LAYERS ≈ 200px。
# 之前取 1.0 时总高只有 180px 却配 240px 底宽，看起来像扁饼（第三版预览的教训）。
LAYER_HEIGHT_PX = 1.15
LAYERS = 180

# 轮廓曲线：索引 0 = 最底层，末尾 = 最顶层。数值 = 该层半径占底板半宽的比例。
# 造型意图："塔状摆件"——宽底座一段、然后单调收窄到尖顶。
#
# 重要教训（前八版预览踩过的坑）：
#   最初写成"底座→鼓腹→收尖"的花瓶曲线，结果任何中间进度看起来都像球/碗，
#   因为 35%—60% 区间恰好是半径最大段。对"逐层长出来"的阅读来说，
#   **单调收窄**比"有腰线"更容易被读成"正在成型的实体"。
AREA_CURVE = [
    0.60, 0.60, 0.60, 0.60,              # 底座直壁
    0.58, 0.56, 0.54, 0.52,              # 底座过渡
    0.50, 0.48, 0.46, 0.44, 0.42,        # 主体（每段稳定收窄）
    0.40, 0.38, 0.36, 0.34, 0.32,
    0.30, 0.28, 0.26, 0.24, 0.22,
    0.20, 0.18, 0.16, 0.14, 0.12,
    0.10, 0.09, 0.08, 0.07, 0.06,        # 颈部
    0.05, 0.04, 0.03, 0.02,              # 尖顶
]

BG = (30, 34, 38)
BED_FILL = (41, 46, 51)
BED_EDGE = (82, 89, 97)
SOLID = (140, 148, 158)
LINE = (201, 204, 209)
SUPPORT = (107, 115, 125)
OVERDRIVE = (255, 183, 0)
FAILED = (232, 84, 61)


class Canvas:
    def __init__(self, w: int, h: int) -> None:
        self.w, self.h = w, h
        self.px = bytearray(bytes(BG) * (w * h))

    def set(self, x: int, y: int, color, alpha: float = 1.0) -> None:
        if 0 <= x < self.w and 0 <= y < self.h:
            i = (y * self.w + x) * 3
            if alpha >= 1.0:
                self.px[i:i + 3] = bytes(color)
            else:
                for c in range(3):
                    old = self.px[i + c]
                    self.px[i + c] = int(old + (color[c] - old) * alpha)

    def rect(self, x0, y0, x1, y1, color) -> None:
        for y in range(max(0, int(y0)), min(self.h, int(y1))):
            base = y * self.w * 3
            for x in range(max(0, int(x0)), min(self.w, int(x1))):
                i = base + x * 3
                self.px[i:i + 3] = bytes(color)

    def line(self, x0, y0, x1, y1, color, width=1.0) -> None:
        steps = int(max(abs(x1 - x0), abs(y1 - y0)) * 2) + 1
        r = max(0, int(width / 2) - 1)
        for s in range(steps + 1):
            t = s / steps
            px = x0 + (x1 - x0) * t
            py = y0 + (y1 - y0) * t
            for dy in range(-r, r + 1):
                for dx in range(-r, r + 1):
                    self.set(int(px) + dx, int(py) + dy, color)

    def polyline(self, pts, color, width=1.5, close=False) -> None:
        for i in range(len(pts) - 1):
            self.line(pts[i][0], pts[i][1], pts[i + 1][0], pts[i + 1][1], color, width)
        if close and len(pts) > 2:
            self.line(pts[-1][0], pts[-1][1], pts[0][0], pts[0][1], color, width)

    def circle(self, cx, cy, r, color, alpha=1.0) -> None:
        for y in range(int(cy - r), int(cy + r) + 1):
            for x in range(int(cx - r), int(cx + r) + 1):
                if (x - cx) ** 2 + (y - cy) ** 2 <= r * r:
                    self.set(x, y, color, alpha)

    def fill_ellipse(self, cx, cy, rx, ry, color) -> None:
        # 扫描线填充：比逐像素判定圆更省，且能画出压扁的椭圆（等距底板/截面）
        for y in range(max(0, int(cy - ry)), min(self.h, int(cy + ry) + 1)):
            dy = (y - cy) / ry if ry else 0.0
            if abs(dy) > 1.0:
                continue
            half = rx * math.sqrt(max(0.0, 1.0 - dy * dy))
            base = y * self.w * 3
            for x in range(max(0, int(cx - half)), min(self.w, int(cx + half) + 1)):
                i = base + x * 3
                self.px[i:i + 3] = bytes(color)

    def save(self, path: str) -> None:
        # PNG 每行 = 1 字节 filter + RGB 数据；这里统一用 filter=0（无滤波）。
        raw = bytearray()
        stride = self.w * 3
        for y in range(self.h):
            raw.append(0)
            raw.extend(self.px[y * stride:(y + 1) * stride])

        def chunk(tag: bytes, data: bytes) -> bytes:
            return (struct.pack(">I", len(data)) + tag + data
                    + struct.pack(">I", zlib.crc32(tag + data) & 0xFFFFFFFF))

        png = (b"\x89PNG\r\n\x1a\n"
               + chunk(b"IHDR", struct.pack(">IIBBBBB", self.w, self.h, 8, 2, 0, 0, 0))
               + chunk(b"IDAT", zlib.compress(bytes(raw), 9))
               + chunk(b"IEND", b""))
        with open(path, "wb") as f:
            f.write(png)


def radius_at(ratio: float) -> float:
    last = len(AREA_CURVE) - 1
    pos = max(0.0, min(1.0, ratio)) * last
    i0 = int(pos)
    i1 = min(i0 + 1, last)
    t = pos - i0
    return (AREA_CURVE[i0] + (AREA_CURVE[i1] - AREA_CURVE[i0]) * t) * BED_SIZE * 0.5


def profile_at(layer: int, origin) -> list:
    ratio = layer / float(LAYERS)
    r = radius_at(ratio)
    oy = origin[1] - layer * LAYER_HEIGHT_PX
    pts = []
    for i in range(PROFILE_POINTS):
        a = math.tau * i / PROFILE_POINTS
        x = math.cos(a) * r + math.sin(a * 3.0) * r * 0.03
        y = math.sin(a) * r * 0.55
        pts.append((origin[0] + x, oy + y))
    return pts


def render_panel(progress: float, failed: bool, tint=None) -> Canvas:
    c = Canvas(PANEL_W, PANEL_H)
    origin = (PANEL_W * 0.5, PANEL_H * 0.82)

    # 底板（等距压扁）
    c.rect(origin[0] - BED_SIZE / 2, origin[1] - BED_SIZE * 0.275,
           origin[0] + BED_SIZE / 2, origin[1] + BED_SIZE * 0.275, BED_FILL)
    c.polyline([
        (origin[0] - BED_SIZE / 2, origin[1] - BED_SIZE * 0.275),
        (origin[0] + BED_SIZE / 2, origin[1] - BED_SIZE * 0.275),
        (origin[0] + BED_SIZE / 2, origin[1] + BED_SIZE * 0.275),
        (origin[0] - BED_SIZE / 2, origin[1] + BED_SIZE * 0.275),
    ], BED_EDGE, 1.5, close=True)

    solid = int(progress * LAYERS)
    # 等距堆积（正确解）：逐【屏幕行】扫描，对每一行找出"最靠前（最低）的那一层"，
    # 用它的宽度填充。这样永远不会有上层遮住下层、也不会在半径变化处漏缝。
    # 之前逐层刷椭圆的写法，先后试了"整椭圆 / 侧面带 / 下半弧"三种，
    # 都会在半径收缩处出现横向空洞——因为它们都在做"层 vs 层"的覆盖判断，
    # 而等距视图的正确判据是"行 vs 层"。
    if solid > 0:
        y_lowest = origin[1] + radius_at(0.0) * 0.55 + 2      # 最底层椭圆的底沿
        y_highest = origin[1] - (solid - 1) * LAYER_HEIGHT_PX
        for y in range(max(0, int(y_highest)), min(c.h, int(y_lowest) + 1)):
            # 从最高层往下找第一个覆盖该行的层
            best_i = -1
            best_half = 0.0
            for i in range(solid - 1, -1, -1):
                yi = origin[1] - i * LAYER_HEIGHT_PX
                ri = radius_at(i / LAYERS)
                ryi = ri * 0.55
                dy = y - yi
                if 0.0 <= dy <= ryi:
                    half = ri * math.sqrt(max(0.0, 1.0 - (dy / ryi) ** 2))
                    if half > 0.5:
                        best_i = i
                        best_half = half
                        break
            if best_i < 0:
                continue
            shade = 0.50 + 0.50 * (best_i / max(1, solid))
            col = tuple(min(255, int(SOLID[k] * shade)) for k in range(3))
            base = y * c.w * 3
            for x in range(max(0, int(origin[0] - best_half)), min(c.w, int(origin[0] + best_half) + 1)):
                ii = base + x * 3
                if 0 <= ii < len(c.px) - 2:
                    c.px[ii:ii + 3] = bytes(col)

    # 顶面：等距视角下，顶面是一个极扁的椭圆（高度≈1–3px），宽度=当前层半径。
    # 之前画 r*0.55 高的半椭圆，等于给模型套了个大口径"碗沿"，
    # 使 18% / 过载 / 炒面 三个中间状态全变成开口碗（第八版预览的教训）。
    if solid > 0:
        top_i = solid - 1
        r_top = radius_at(top_i / LAYERS)
        y_top = origin[1] - top_i * LAYER_HEIGHT_PX
        ry_cap = 2.0                              # 顶面厚度（像素），与半径无关
        shade = 0.50 + 0.50 * (top_i / max(1, solid))
        cap = tuple(min(255, int(SOLID[k] * shade * 1.10)) for k in range(3))
        for y in range(int(y_top - ry_cap), int(y_top + ry_cap) + 1):
            dy = (y - y_top) / ry_cap
            if abs(dy) > 1.0:
                continue
            half = r_top * math.sqrt(max(0.0, 1.0 - dy * dy))
            if half < 0.5 or not (0 <= y < c.h):
                continue
            base = y * c.w * 3
            for x in range(max(0, int(origin[0] - half)), min(c.w, int(origin[0] + half) + 1)):
                ii = base + x * 3
                if 0 <= ii < len(c.px) - 2:
                    c.px[ii:ii + 3] = bytes(cap)

    # 层纹：必须用比填充更深的颜色，否则会被填充吞掉；尖端半径过小时跳过，避免针状尖刺
    for i in range(0, solid, 2):
        r = radius_at(i / LAYERS)
        if r < 3.0:
            continue
        y = origin[1] - i * LAYER_HEIGHT_PX
        shade = 0.50 + 0.50 * (i / max(1, solid))
        base = tuple(int(SOLID[k] * shade) for k in range(3))
        stroke = tuple(max(0, int(v * 0.80)) for v in base)
        pts = []
        for j in range(PROFILE_POINTS):
            a = math.tau * j / PROFILE_POINTS
            pts.append((origin[0] + math.cos(a) * r,
                        y + math.sin(a) * r * 0.55))
        c.polyline(pts, stroke, 1.0, close=True)

    # 支撑：放在轮廓最宽处外侧，避免穿模（第二版预览暴露的问题）
    if solid > LAYERS * 0.18:
        widest = max(radius_at(k / LAYERS) for k in range(0, solid, 3))
        sx = origin[0] - (widest + 12.0)
        top = origin[1] - min(LAYERS * 0.86, solid) * LAYER_HEIGHT_PX
        c.line(sx, origin[1], sx, top, SUPPORT, 1.5)
        c.line(sx - 7, origin[1], sx + 7, origin[1], SUPPORT, 2.0)

    # 当前层走线（喷嘴正在画的那一层）
    if 0 < progress < 1 and not failed:
        c.polyline(profile_at(solid, origin), tint or LINE, 2.0, close=True)

    # 炒面：失败点应出现在停止的那一层（不是零点），已打部分作为半成品保留
    if failed:
        cx = origin[0]
        cy = origin[1] - solid * LAYER_HEIGHT_PX
        c.circle(cx, cy, 46, FAILED, 0.08)
        rng = random.Random(20261101)
        for i in range(9):
            pts = []
            r0 = rng.uniform(13, 33)
            for j in range(25):
                a = math.tau * j / 24
                rr = r0 * (0.75 + 0.45 * math.sin(a * 3 + i))
                pts.append((cx + math.cos(a) * rr, cy + math.sin(a) * rr * 0.5 + i))
            shade = 0.80 + 0.20 * (i / 9)
            col = tuple(int(FAILED[k] * shade) for k in range(3))
            c.polyline(pts, col, 1.6, close=True)
        # 塌陷：几根散落的耗材丝垂到半成品外
        for k in range(5):
            sx = cx + rng.uniform(-30, 30)
            c.line(sx, cy + 8, sx + rng.uniform(-24, 24), cy + rng.uniform(24, 52),
                   tuple(int(FAILED[m] * 0.75) for m in range(3)), 1.4)

    return c


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--out", default="preview_stack.png")
    ap.add_argument("--debug-curve", action="store_true")
    args = ap.parse_args()

    if args.debug_curve:
        # 打印曲线在各进度点的半径，用于确认"球状"是否来自数据本身
        for p in (0.05, 0.18, 0.35, 0.55, 0.62, 0.80, 1.0):
            i = int(p * LAYERS)
            print(f"progress={p:>4.2f} layer={i:>3} ratio={i / LAYERS:.3f} "
                  f"radius={radius_at(i / LAYERS):>6.1f}px")
        return 0

    panels = [
        ("18%", render_panel(0.18, False, LINE)),
        ("100%", render_panel(1.00, False, LINE)),
        ("overdrive 62%", render_panel(0.62, False, OVERDRIVE)),
        ("failed 55%", render_panel(0.55, True, None)),
    ]
    W, H = PANEL_W * 2, PANEL_H * 2
    sheet = Canvas(W, H)
    for idx, (_, p) in enumerate(panels):
        ox = (idx % 2) * PANEL_W
        oy = (idx // 2) * PANEL_H
        for y in range(p.h):
            for x in range(p.w):
                i = (y * p.w + x) * 3
                sheet.set(ox + x, oy + y, (p.px[i], p.px[i + 1], p.px[i + 2]))
    sheet.line(PANEL_W, 0, PANEL_W, H, (70, 76, 84), 1)
    sheet.line(0, PANEL_H, W, PANEL_H, (70, 76, 84), 1)
    sheet.save(args.out)
    print(f"written {args.out} ({W}x{H})")
    for idx, (label, _) in enumerate(panels):
        print(f"  panel {idx}: {label}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
