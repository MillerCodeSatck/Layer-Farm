"""参数反解：在给定基线下，找出让「过载/标准 期望产出比」落入 1.08—1.20 的
过载档失败倍率。

⚠ **已过时（2026-12-20）**：它构造 `Model(seconds_per_layer=spl)` 时按旧结构
（每层秒数在模型上、时长恒 3.0h）调用。现在 `Model.seconds_per_layer` 读的是
**机型表**的值，且 83.5% 判据已改为按 x = fail_rate×h 分级（见 balance_p1.json
的 _doc_x_grading）。留作当初「为什么是 3.5×」的推导记录。

背景（P1 的建模教训）：
    过载优势 = 提速收益 / 失败代价。产出比随"基础失败率"单调上升——
    - 失败很少时：过载几乎白拿 1.8× 速度  -> 无脑最优，赌注失效
    - 失败很多时：过载大量报废              -> 无人使用，机制成摆设
    因此必须求解"恰好有张力"的参数点，而不是拍一个 2.2 了事。

用法：
    python tools/balance_sim/solve_overdrive.py
    python tools/balance_sim/solve_overdrive.py --base-fail 0.3 --spl 60

SPDX-License-Identifier: GPL-3.0-or-later
"""
from __future__ import annotations

import argparse

from p1_tier_sim import Model, Tier, run


def throughput_ratio(base_fail: float, spl: float, over_fail_mult: float,
                     runs: int = 8000) -> tuple[float, float, float]:
    """返回 (产出比, 标准完成率, 过载完成率)"""
    model = Model(fail_rate_per_hour=base_fail, seconds_per_layer=spl)
    std = run(model, Tier("standard", "标准", 1.0, 1.0, 1.0), runs)
    over = run(model, Tier("overdrive", "过载", 1.8, over_fail_mult, 1.6), runs)
    ratio = (over["throughput_per_hour"] / std["throughput_per_hour"]
             if std["throughput_per_hour"] else 0.0)
    return ratio, std["completion_rate"], over["completion_rate"]


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--base-fail", type=float, default=0.30, help="基础失败率 /h")
    ap.add_argument("--spl", type=float, default=60.0, help="每层游戏秒")
    ap.add_argument("--runs", type=int, default=8000)
    ap.add_argument("--target", type=float, nargs=2, default=(1.08, 1.20))
    args = ap.parse_args()

    lo, hi = args.target
    print(f"基线：失败率 {args.base_fail}/h，{args.spl:g} 秒/层"
          f"（整单 3h 量级），目标产出比 {lo}—{hi}\n")
    print(f"{'过载失败倍率':>12}{'产出比':>9}{'标准完成率':>11}{'过载完成率':>11}  判定")
    print("-" * 60)

    best = None
    mult = 1.0
    while mult <= 12.0:
        ratio, std_c, over_c = throughput_ratio(args.base_fail, args.spl, mult, args.runs)
        inside = lo <= ratio <= hi
        print(f"{mult:>12.1f}{ratio:>9.3f}{std_c:>10.1%}{over_c:>11.1%}"
              f"  {'<== OK' if inside else ''}")
        if inside and best is None:
            best = (mult, ratio, over_c)
        mult += 0.25

    print()
    if best is None:
        print("在 1.0—12.0 倍率内无法落入目标区间：说明基线失败率下"
              "「1.8× 提速」整体偏强，应下调过载的速度倍率或提高失败惩罚。")
        return 1

    mult, ratio, over_c = best
    print(f"建议：过载失败倍率 ≈ {mult:.2f}（产出比 {ratio:.3f}，过载完成率 {over_c:.1%}）")
    print("注意：该值仅在上述基线下成立；失败率或工时变化后需重跑本脚本。")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
