"""层积农场 · 平衡模拟器（原型 P1）

用途：在没有引擎的情况下验证 GDD §10.1 的核心判据。

== 两个核心定义的唯一权威（改这里，别处不许再各算一套）==

1) 单次成功率（completion rate）
   逐层判定，单层失败概率 = 基础失败率 × 档位失败倍率 × 单层占比，
   整单概率取指数分布极限：
       P(整单成功) = e^(-基础失败率 × 失败倍率 × 整单时长h)
   基准确认：标准档基础失败率 0.06/h × 整单 3.0h
       e^(-0.18) = 83.5%   <- GDD 采纳的"均衡成功率"，是硬约束

2) 期望产出（throughput）
   失败必须重打，且每次失败后要付恢复空窗。一次成功需 1/p 次尝试
   （几何分布），故：
       E[每件耗时] = (单次时长 + 恢复空窗) / p - 恢复空窗
       E[产出/小时] = 1 / E[每件耗时]
   产出比 = 该档 E[产出] / 标准档 E[产出]

== 为什么不用"完成率 ÷ 平均耗时" ==

   曾有版本用 `completion / mean_total_seconds`，那是错的：它把
   "失败那一次的耗时"直接摊进分母，等价于假设玩家失败后就永远放弃，
   既不符合真实玩家行为，又会在失败率不同时与几何分布解严重偏离。
   两套定义曾经并存，导致参数被调到"过载完成率仅 46%"的荒谬状态，
   而判据照样 PASS。现在只保留一种。

用法：
    python tools/balance_sim/p1_tier_sim.py
    python tools/balance_sim/p1_tier_sim.py --runs 50000 --json

== 数值从哪来（GDD §13.2）==
    档位 / 机型失败率 / 层数与每层秒数 / 三条判据阈值，
    全部来自 data/balance/balance_p1.json——与游戏侧同源。
    本文件里不再保留任何数值字面量；改平衡只改那个 JSON，
    然后跑一次本脚本确认判据仍 PASS。

SPDX-License-Identifier: GPL-3.0-or-later
"""
from __future__ import annotations

import argparse
import json
import math
import pathlib
import random
import statistics
from dataclasses import dataclass, asdict

# 仓库根（本文件在 tools/balance_sim/ 下）
ROOT = pathlib.Path(__file__).resolve().parents[2]
BALANCE_PATH = ROOT / "data" / "balance" / "balance_p1.json"


def load_balance(path: pathlib.Path = BALANCE_PATH) -> dict:
    """读平衡数值的单一真源。**缺文件直接失败，不提供兜底。**

    与游戏侧（src/core/balance.gd）的策略刻意相反：
    游戏宁可退回旧数值也要能启动，模拟器则是门禁——它如果悄悄用上兜底值，
    CI 会对着一个没人维护的数字喊 PASS，那比报错危险得多。
    """
    if not path.exists():
        raise SystemExit(
            f"[balance] 找不到 {path}\n"
            f"          平衡数值必须来自单一真源（GDD §13.2），模拟器不允许自带一份。")
    return json.loads(path.read_text(encoding="utf-8"))


_BALANCE = load_balance()


@dataclass(frozen=True)
class Tier:
    id: str
    name: str
    speed: float          # 时间流速倍率
    failure: float        # 单位时间失败概率倍率
    wear: float           # 磨损倍率（P1 不参与计算，留作 P3 经济层）


# 数值来自 data/balance/balance_p1.json（游戏侧 src/core/print_speed_tier.gd 读同一份）。
# 这里**不再保留任何字面量**：曾经是一份手抄副本 + 一条扫描源码文本的单测，
# 那是约定不是机制（改数值格式就能绕过）。现在两边同源。
TIERS = [
    Tier(t["id"], t["display_name"], float(t["speed"]), float(t["failure"]), float(t["wear"]))
    for t in _BALANCE["speed_tiers"]
]


@dataclass(frozen=True)
class Model:
    layers: int
    seconds_per_layer: float             # 标准档每层游戏秒（整单 3 小时量级）
    fail_rate_per_hour: float            # 机型每小时基础失败率（= 标准档 83.5%）
    recovery_seconds: float              # 失败后的恢复空窗（维修 + 重新装料）

    @staticmethod
    def from_balance(d: dict) -> "Model":
        return Model(
            layers=int(d["model"]["layers"]),
            seconds_per_layer=float(d["model"]["seconds_per_layer"]),
            fail_rate_per_hour=float(d["printer"]["base_fail_rate"]),
            recovery_seconds=float(d["recovery_seconds"]),
        )


# GDD §10.1 判据，同样来自 JSON。产出比上限从 1.20 放宽到 1.60：
# 旧的 1.08—1.20 在数学上要求过载"基本必败"，与"玩家愿意按"直接冲突。
TARGET_STD_COMPLETE = float(_BALANCE["targets"]["standard_completion"])
MIN_OVERDRIVE_COMPLETE = float(_BALANCE["targets"]["min_overdrive_completion"])
OVERDRIVE_RATIO_MIN = float(_BALANCE["targets"]["overdrive_ratio_min"])
OVERDRIVE_RATIO_MAX = float(_BALANCE["targets"]["overdrive_ratio_max"])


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
    """蒙特卡洛：逐次独立尝试，失败后重打（含恢复空窗）。"""
    rng = random.Random(seed)  # 固定种子：同一命令反复跑结果一致
    results = [simulate_once(model, tier, rng) for _ in range(runs)]
    completion = sum(1 for r in results if r["done"]) / runs
    mean_total = statistics.fmean(r["total_time"] for r in results)

    # 产出按几何分布期望计算（见模块 docstring）。monte 值仅作交叉校验：
    # 若两者偏离过大，说明 simulate_once 与解析模型不同构。
    duration_h = model.layers * model.seconds_per_layer / tier.speed / 3600.0
    recovery_h = model.recovery_seconds / 3600.0
    p = completion
    analytic_hours_per_part = (duration_h + recovery_h) / p - recovery_h
    throughput = 1.0 / analytic_hours_per_part

    return {
        "tier": tier.id,
        "name": tier.name,
        "runs": runs,
        "completion_rate": completion,
        "mean_total_seconds": mean_total,
        "mean_hours": mean_total / 3600.0,
        "analytic_hours_per_part": analytic_hours_per_part,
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


def solve_base_fail_rate(target_complete: float, hours: float) -> float:
    """给定目标单次成功率，反解每小时基础失败率：f = -ln(p) / h"""
    if not 0.0 < target_complete < 1.0:
        raise ValueError("target_complete 必须落在 (0, 1)")
    return -math.log(target_complete) / hours


def main() -> int:
    ap = argparse.ArgumentParser(description="Prototype P1: compare speed tiers")
    defaults = Model.from_balance(_BALANCE)
    ap.add_argument("--runs", type=int, default=20000)
    ap.add_argument("--layers", type=int, default=defaults.layers)
    ap.add_argument("--spl", type=float, default=defaults.seconds_per_layer,
                    help="每层游戏秒数；60 表示整单 3 小时量级")
    ap.add_argument("--fail-rate", type=float, default=defaults.fail_rate_per_hour)
    ap.add_argument("--recovery", type=float, default=defaults.recovery_seconds,
                    help="失败后的恢复空窗（秒）")
    ap.add_argument("--json", action="store_true", help="output raw JSON")
    args = ap.parse_args()

    model = build_model(args)
    rows = {t.id: run(model, t, args.runs) for t in TIERS}

    std_hours = model.layers * model.seconds_per_layer / 3600.0
    expected_std = math.exp(-model.fail_rate_per_hour * std_hours)
    solved_rate = solve_base_fail_rate(TARGET_STD_COMPLETE, std_hours)

    if args.json:
        print(json.dumps({
            "model": asdict(model),
            "target_standard_completion": TARGET_STD_COMPLETE,
            "solved_fail_rate_for_target": solved_rate,
            "tiers": list(rows.values()),
        }, ensure_ascii=False, indent=2))
        return 0 if _verdict(rows, expected_std) == "PASS" else 1

    print(f"模型：{model.layers} 层 × {model.seconds_per_layer:g} 游戏秒/层"
          f" = 整单 {std_hours:.2f} 小时，基础失败率 {model.fail_rate_per_hour}/h，"
          f"恢复空窗 {model.recovery_seconds:.0f}s，模拟 {args.runs} 次")
    print(f"标准档单次成功率 = e^(-{model.fail_rate_per_hour}×{std_hours:.2f}) "
          f"= {expected_std:.1%}"
          f"  （目标 {TARGET_STD_COMPLETE:.1%}，对应基础失败率 {solved_rate:.4f}/h）")
    print()
    print(f"{'档位':<6}{'成功率':>8}{'单次(h)':>10}{'期望h/件':>11}"
          f"{'产出(件/h)':>13}{'相对标准':>10}")
    print("-" * 62)
    base = rows["standard"]["throughput_per_hour"]
    for r in rows.values():
        rel = r["throughput_per_hour"] / base if base else 0.0
        dur = std_hours / next(t.speed for t in TIERS if t.id == r["tier"])
        print(f"{r['name']:<6}{r['completion_rate']:>8.1%}{dur:>10.2f}"
              f"{r['analytic_hours_per_part']:>11.2f}"
              f"{r['throughput_per_hour']:>13.3f}{rel:>10.3f}")

    over = rows["overdrive"]["throughput_per_hour"] / base if base else 0.0
    silent = rows["silent"]["throughput_per_hour"] / base if base else 0.0
    verdict = _verdict(rows, expected_std)

    print("\nGDD §10.1 判据检查")
    std_gap = abs(expected_std - TARGET_STD_COMPLETE)
    print(f"  标准档成功率 {expected_std:.1%} vs 目标 {TARGET_STD_COMPLETE:.1%}"
          f"  -> {'PASS' if std_gap <= 0.005 else 'FAIL'}")
    od = rows["overdrive"]["completion_rate"]
    print(f"  过载成功率 {od:.1%}（须 >= {MIN_OVERDRIVE_COMPLETE:.0%}，"
          f"否则玩家不愿按）-> {'PASS' if od >= MIN_OVERDRIVE_COMPLETE else 'FAIL'}")
    print(f"  过载/标准 产出比 = {over:.3f}"
          f"（目标 {OVERDRIVE_RATIO_MIN}—{OVERDRIVE_RATIO_MAX}）"
          f" -> {'PASS' if OVERDRIVE_RATIO_MIN <= over <= OVERDRIVE_RATIO_MAX else 'FAIL'}")
    print(f"  静默/标准 产出比 = {silent:.3f}（应 < 1：用速度换成功率与寿命）")
    print(f"\n总判定：{verdict}")
    return 0 if verdict == "PASS" else 1


def _verdict(rows: dict, expected_std: float) -> str:
    """三条件全过才算 PASS。"""
    base = rows["standard"]["throughput_per_hour"]
    if base <= 0:
        return "FAIL"
    over = rows["overdrive"]["throughput_per_hour"] / base
    od_complete = rows["overdrive"]["completion_rate"]
    if abs(expected_std - TARGET_STD_COMPLETE) > 0.005:
        return "FAIL"
    if od_complete < MIN_OVERDRIVE_COMPLETE:
        return "FAIL"
    if not OVERDRIVE_RATIO_MIN <= over <= OVERDRIVE_RATIO_MAX:
        return "FAIL"
    return "PASS"


if __name__ == "__main__":
    raise SystemExit(main())
