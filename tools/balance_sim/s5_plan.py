"""S5 模型表的数值规划（研究用）。

⚠ **已过时（2026-12-20）**：本脚本按「layers × seconds_per_layer 恒 = 10800」
（3.0h 等价）规划 S5 的 10 行——那条约束已废弃：每层秒数搬到 printers.json
（每台机 40 秒/层），整单时长 = layers × 40 / base_speed，横跨 0.24h—13.62h。
保留它只是作为当初决策的记录（为什么旧表长那样）。**不要照它再写数据。**

原文如下：

约束（来自 p1_tier_sim.py，实测已确认）：
    每种机型的标准档完成率 = exp(-base_fail_rate * hours) 必须 ≈ 83.5%
    hours = layers * seconds_per_layer / base_speed / 3600
  → base_fail_rate 是**机型级**的，只有 3 个数字去匹配 10 个模型，
    所以 10 个模型的 layers * seconds_per_layer 必须都是 10800（3.0h 等价）。

用法：python -X utf8 tools/balance_sim/s5_plan.py
"""
from __future__ import annotations

import json
import math
import pathlib

ROOT = pathlib.Path(__file__).resolve().parents[2]
TARGET_H = 10800.0  # 180 层 × 60 秒 = 3.0h；与 p1_dragon_figurine 等价

# 真实 .3mf 量出来的层数（tools/balance_sim/probe_geom.py 的 _geom.txt）
REAL_LAYERS = {
    "delta": 22,        # 三角洲实验数据 0.2mm × 4.2mm
    "nunchaku": 727,    # 双截棍 0.28 × 203.3
    "star": 483,        # 星形解压玩具 0.28 × 135.0
    "slider": 915,      # 滑动变祖器 0.2 × 182.9
    "whale": 329,       # 鲸鱼娘 0.08 × 26.2
    "goddess": 1226,    # 古风女侠 0.2 × 245.1
}

print(f"目标 10800 游戏秒 = 3.0h")
print(f"{'key':<10}{'layers':>8}{'seconds/层':>12}{'层数×秒':>10}{'总时长(h)':>10}")
for k, n in REAL_LAYERS.items():
    spl = TARGET_H / n
    print(f"{k:<10}{n:>8}{spl:>12.2f}{n * spl:>10.0f}{n * spl / 3600:>10.2f}")

# 验证：任意 speed 下完成率都是 83.5%
print("\n完成率验算（base_fail_rate 固定，speed 变）：")
for speed, fail in ((1.0, 0.06), (1.2, 0.0721), (0.85, 0.0511)):
    for k, n in REAL_LAYERS.items():
        h = TARGET_H / speed / 3600.0
        p = math.exp(-fail * h)
        if k == "delta":
            print(f"  speed={speed} fail={fail}: h={h:.2f} p={p:.4f}")
            break
