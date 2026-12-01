"""层积农场 · 平衡模拟器（原型 P1）

用途：在没有引擎的情况下验证 GDD §10.1 的核心判据——
    "过载档期望收益 / 标准档 应落在 1.08—1.20"

关键建模决定（P1 迭代得出）：
    只比较"成功时的速度"是错的。真实农场里失败 = 已投入的时间沉没、必须重打，
    还要加维修与重新装料的空窗。因此这里比较【单位时间期望有效产出】：

        E[产出/小时] = 完成率 / 平均单次总耗时

    第一版模拟只算完成率与成功耗时，导致过载档恒为 1.8× 优势，
    无法解释"为什么不该无脑过载"——这正是本文件要修正的地方。

用法：
    python tools/balance_sim/p1_tier_sim.py --runs 20000
    python tools/balance_sim/p1_tier_sim.py --runs 20000 --spl 60 --json

SPDX-License-Identifier: GPL-3.0-or-later
"""
from __future__ import annotations

import argparse
import json
import random
import statistics
from dataclasses import dataclass, asdict


@dataclass(frozen=True)
class Tier:
    id: str
    name: str
    speed: float          # 时间流速倍率
    failure: float        # 单位时间失败概率倍率
    wear: float           # 磨损倍率（P1 不参与计算，留作 P3 经济层）


TIERS = [
    Tier("standard", "标准", 1.0, 1.0, 1.0),
    # 过载倍率经 solve_overdrive.py 校准：2.2× 时产出比达 1.73（无脑最优），
    # 7.5× 时降到 1.19，落在 GDD §10.1 的 1.08—1.20 区间。
    # 必须与 src/core/print_speed_tier.gd 的 presets() 保持一致！
    Tier("overdrive", "过载", 1.8, 7.5, 1.6),
    Tier("silent", "静默", 0.8, 0.6, 0.5),
]


@dataclass(frozen=True)
class Model:
    layers: int = 180
    seconds_per_layer: float = 60.0      # 标准档每层游戏秒（整单 3 小时量级）
    fail_rate_per_hour: float = 0.30     # 机型每小时基础失败率
    recovery_seconds: float = 900.0      # 失败后的恢复空窗（维修 + 重新装料）


def simulate_once(model: Model, tier: Tier, rng: random.Random) -> dict:
    """复刻 print_job.gd 的 advance()：逐层判定、逐层推进，并计入失败空窗。"""
    layer_hours = (model.seconds_per_layer / tier.speed) / 3600.0
    p_fail = model.fail_rate_per_hour * tier.failure * layer_hours
    elapsed = 0.0
    for layer in range(1, model.layers + 1):
        elapsed += model.seconds_per_layer / tier.speed
        if rng.random() < p_fail:
            return {"done": False, "layers": layer, "seconds": elapsed,
                    "total_time": elapsed + model.recovery_seconds}
    return {"done": True, "layers": model.layers, "seconds": elapsed,
            "total_time": elapsed}


def run(model: Model, tier: Tier, runs: int, seed: int = 20261101) -> dict:
    rng = random.Random(seed)  # 固定种子：同一命令反复跑结果一致
    results = [simulate_once(model, tier, rng) for _ in range(runs)]
    completion = sum(1 for r in results if r["done"]) / runs
    mean_total = statistics.fmean(r["total_time"] for r in results)
    throughput = (completion / (mean_total / 3600.0)) if mean_total > 0 else 0.0
    return {
        "tier": tier.id,
        "name": tier.name,
        "runs": runs,
        "completion_rate": completion,
        "mean_total_seconds": mean_total,
        "mean_hours": mean_total / 3600.0,
        "throughput_per_hour": throughput,
        "expected_layers": statistics.fmean(r["layers"] for r in results),
    }


def build_model(args: argparse.Namespace) -> Model:
    return Model(
        layers=args.layers,
        seconds_per_layer=args.spl,
        fail_rate_per_hour=args.fail_rate,
        recovery_seconds=args.recovery,
    )


def main() -> int:
    ap = argparse.ArgumentParser(description="Prototype P1: compare speed tiers")
    ap.add_argument("--runs", type=int, default=20000)
    ap.add_argument("--layers", type=int, default=Model.layers)
    ap.add_argument("--spl", type=float, default=Model.seconds_per_layer,
                    help="每层游戏秒数；60 表示整单 3 小时量级")
    ap.add_argument("--fail-rate", type=float, default=Model.fail_rate_per_hour)
    ap.add_argument("--recovery", type=float, default=Model.recovery_seconds,
                    help="失败后的恢复空窗（秒）")
    ap.add_argument("--json", action="store_true", help="output raw JSON")
    args = ap.parse_args()

    model = build_model(args)
    rows = {t.id: run(model, t, args.runs) for t in TIERS}

    if args.json:
        print(json.dumps({"model": asdict(model), "tiers": list(rows.values())},
                         ensure_ascii=False, indent=2))
        return 0

    print(f"模型：{model.layers} 层 × {model.seconds_per_layer:g} 游戏秒/层"
          f" = 整单 {model.layers * model.seconds_per_layer / 3600.0:.2f} 小时，"
          f"失败率 {model.fail_rate_per_hour}/h，恢复空窗 {model.recovery_seconds:.0f}s，"
          f"模拟 {args.runs} 次\n")
    print(f"{'档位':<6}{'完成率':>9}{'期望耗时(h)':>13}{'期望层数':>10}{'产出(件/h)':>12}{'相对标准':>10}")
    print("-" * 70)
    base = rows["standard"]["throughput_per_hour"]
    for r in rows.values():
        rel = r["throughput_per_hour"] / base if base else 0.0
        print(f"{r['name']:<8}{r['completion_rate']:>8.1%}{r['mean_hours']:>13.2f}"
              f"{r['expected_layers']:>10.1f}{r['throughput_per_hour']:>12.3f}{rel:>10.3f}")

    over = rows["overdrive"]["throughput_per_hour"] / base if base else 0.0
    silent = rows["silent"]["throughput_per_hour"] / base if base else 0.0
    lo, hi = 1.08, 1.20
    verdict = "PASS" if lo <= over <= hi else ("TOO LOW" if over < lo else "TOO HIGH")

    print("\nGDD §10.1 判据检查")
    print(f"  过载/标准 期望产出比 = {over:.3f}  （目标 {lo}—{hi}） -> {verdict}")
    print(f"  静默/标准 期望产出比 = {silent:.3f}  （应 < 1：用速度换成功率与寿命）")
    print(f"  过载完成率 {rows['overdrive']['completion_rate']:.1%}"
          f" vs 标准 {rows['standard']['completion_rate']:.1%}"
          f"（差值应可感知，否则赌注无代价）")
    return 0 if verdict == "PASS" else 1


if __name__ == "__main__":
    raise SystemExit(main())
