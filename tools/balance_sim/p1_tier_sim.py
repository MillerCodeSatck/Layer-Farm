"""层积农场 · 平衡模拟器（原型 P1）

用途：在没有引擎的情况下验证 GDD §10.1 的核心判据。

== 两个核心定义的唯一权威（改这里，别处不许再各算一套）==

1) 单次成功率（completion rate）
   逐层判定，单层失败概率 = 基础失败率 × 档位失败倍率 × 单层占比，
   整单概率取指数分布极限：
       P(整单成功) = e^(-基础失败率 × 失败倍率 × 整单时长h)
   整单时长 = layers（模型）× seconds_per_layer（机型）/ base_speed / 档位速度。
   ⚠ 2026-12-20：每层秒数从 models.json 搬到 printers.json，时长不再恒 3.0h
   （旧版用 layers × seconds_per_layer == 10800 约束钉死），因此「标准档完成率
   恒 83.5%」这条判据**已不成立**，p1_tier_sim 的逐组合 83.5% 断言据此改口径。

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
    档位 / 机型*表* / 模型*表* / 三条判据阈值，
    全部来自 data/balance/balance_p1.json + data/printers.json + data/models.json
    ——与游戏侧同源。本文件里不再保留任何数值字面量；
    改平衡只改那几个 JSON，然后跑一次本脚本确认判据仍 PASS。

== S0：为什么输出变成矩阵 ==
    表化之前全项目只有一台机、一个模型，所以脚本只输出「1 机型 × 3 档位」。
    S1 要加机型、S5 要加模型，判据必须**对每一台机都成立**——
    否则玩家买到的第二台机可能产出比超标（= 无脑最优）而没人发现。
    现在默认遍历表里所有机型 × 所有档位，任何一个格子不达判据就整体 FAIL。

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
PRINTERS_PATH = ROOT / "data" / "printers.json"
MODELS_PATH = ROOT / "data" / "models.json"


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


def load_table(path: pathlib.Path, key: str) -> list:
    """读机型/模型表。**同样不提供兜底**，理由同上。

    表为空数组也算失败：那意味着「零台机」或「零个模型」，
    任何判据都无从谈起，而静默跳过会让 CI 对着空集合喊 PASS。
    """
    if not path.exists():
        raise SystemExit(f"[balance] 找不到表 {path}（S0 起机型/模型在这里）")
    data = json.loads(path.read_text(encoding="utf-8"))
    rows = data.get(key)
    if not isinstance(rows, list) or not rows:
        raise SystemExit(f"[balance] {path} 的 {key} 不是非空数组")
    ids = [str(r.get("id", "")) for r in rows]
    if any(not i for i in ids):
        raise SystemExit(f"[balance] {path} 里有行缺少 id")
    dup = {i for i in ids if ids.count(i) > 1}
    if dup:
        raise SystemExit(f"[balance] {path} 里 id 重复：{sorted(dup)}")
    return rows


_BALANCE = load_balance()
_PRINTERS = load_table(PRINTERS_PATH, "printers")
_MODELS = load_table(MODELS_PATH, "models")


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
    """一次「机型 × 模型」组合下的判据输入。

    S0 之前它只有 layers / seconds_per_layer / fail_rate_per_hour，
    因为全项目只有一台机一个模型。现在一个组合 = 机型表的一行 × 模型表的一行。

    S1 多了 `speed`：机型自己的速度倍率。它作用在**整单时长**上
    （每层秒数 / speed），不作用在失效率上——快机器用更少的钟表时间
    干完同样的活，它积累失败的时间更短，这就是"快"的代价。

    ⚠ 2026-12-20：`seconds_per_layer` 改为读**机型**（printers.json），
    不再读模型（models.json 里已删）。整单时长 = layers × 机型每层秒 / speed。
    """
    layers: int
    seconds_per_layer: float             # 每层游戏秒 —— 来自**机型**（printers.json）
    fail_rate_per_hour: float            # 机型每小时基础失败率
    recovery_seconds: float              # 失败后的恢复空窗（维修 + 重新装料）
    speed: float = 1.0                   # 机型速度倍率（S1）

    @staticmethod
    def from_tables(printer: dict, model: dict, balance: dict) -> "Model":
        return Model(
            layers=int(model["layers"]),
            seconds_per_layer=float(printer["seconds_per_layer"]),
            fail_rate_per_hour=float(printer["base_fail_rate"]),
            recovery_seconds=float(balance["recovery_seconds"]),
            speed=float(printer.get("base_speed", 1.0)),
        )


# GDD §10.1 判据，同样来自 JSON。产出比上限从 1.20 放宽到 1.60：
# 旧的 1.08—1.20 在数学上要求过载"基本必败"，与"玩家愿意按"直接冲突。
TARGET_STD_COMPLETE = float(_BALANCE["targets"]["standard_completion"])
MIN_OVERDRIVE_COMPLETE = float(_BALANCE["targets"]["min_overdrive_completion"])
OVERDRIVE_RATIO_MIN = float(_BALANCE["targets"]["overdrive_ratio_min"])
OVERDRIVE_RATIO_MAX = float(_BALANCE["targets"]["overdrive_ratio_max"])
# 「过载比 = 1」的临界 x = fail_rate × 整单时长。**与 fail_rate 无关**，只由
# 档位 speed (1.8) / failure (3.5) 决定 —— 见 balance_p1.json 的 _doc_x_grading。
# 非基线组合（时长随层数变 0.24—13.6h）只断言「过载比的符号与临界一致」。
OVERDRIVE_BREAKEVEN_X = float(_BALANCE["targets"].get("overdrive_breakeven_x", 0.5917))


def simulate_once(model: Model, tier: Tier, rng: random.Random) -> dict:
    """复刻 print_job.gd 的 advance()：逐层判定、逐层推进，并计入失败空窗。

    S1：每层秒数先除以**机型速度**（`model.speed`），再按档位折算。
    这与游戏侧 `ProductionLine.for_line` 完全同构：那里也是
    `每层秒数 / base_speed` 后交给 `PrintJob`，由 `advance()` 再乘档位。
    """
    layer_sec = model.seconds_per_layer / model.speed
    layer_hours = (layer_sec / tier.speed) / 3600.0
    p_fail = model.fail_rate_per_hour * tier.failure * layer_hours
    elapsed = 0.0
    for layer in range(1, model.layers + 1):
        elapsed += layer_sec / tier.speed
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
    # S1：整单时长 = 层数 × 每层秒数 / 机型速度 / 档位速度。
    duration_h = model.layers * model.seconds_per_layer / model.speed / tier.speed / 3600.0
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


def solve_base_fail_rate(target_complete: float, hours: float) -> float:
    """给定目标单次成功率，反解每小时基础失败率：f = -ln(p) / h"""
    if not 0.0 < target_complete < 1.0:
        raise ValueError("target_complete 必须落在 (0, 1)")
    return -math.log(target_complete) / hours


def evaluate_combo(model: Model, runs: int, is_baseline: bool = False) -> dict:
    """跑一个组合的三档，返回 {tier_id: row} 与判据结论。

    判据**按 x = fail_rate × 整单时长分级**（见 _verdict）：
      · 基线组合（入门机 × 第一个模型）→ 标准档 83.5%±0.5% + 过载 ≥68% + 产出比 ∈ [1.08,1.6]
      · 其余组合 → 只断言过载比的符号与临界 x = 0.5917 一致
    任何一格不达标，整张矩阵 FAIL。

    ⚠ 2026-12-20：整单时长不再是恒 3.0h → 「每个组合都 83.5%」不再成立，见 _verdict。
    """
    rows = {t.id: run(model, t, runs) for t in TIERS}
    # S1：标准档整单时长按机型速度折算（否则中型机的完成率会被算成入门机的）
    std_hours = model.layers * model.seconds_per_layer / model.speed / 3600.0
    x = model.fail_rate_per_hour * std_hours
    expected_std = math.exp(-x)
    return {
        "rows": rows,
        "standard_hours": std_hours,
        "expected_std": expected_std,
        "x": x,
        "solved_rate": solve_base_fail_rate(TARGET_STD_COMPLETE, std_hours),
        "verdict": _verdict(rows, expected_std, is_baseline, x),
    }


def main() -> int:
    ap = argparse.ArgumentParser(description="Prototype P1: compare speed tiers")
    ap.add_argument("--runs", type=int, default=20000)
    ap.add_argument("--printer", default="", help="只跑这台机型（默认全部）")
    ap.add_argument("--model", default="", help="只跑这个模型（默认全部）")
    ap.add_argument("--recovery", type=float, default=None,
                    help="覆盖恢复空窗（秒），默认读 balance_p1.json")
    ap.add_argument("--json", action="store_true", help="output raw JSON")
    args = ap.parse_args()

    printers = [p for p in _PRINTERS if not args.printer or p["id"] == args.printer]
    models = [m for m in _MODELS if not args.model or m["id"] == args.model]
    if not printers:
        raise SystemExit(f"[balance] 机型表里没有 id={args.printer}")
    if not models:
        raise SystemExit(f"[balance] 模型表里没有 id={args.model}")

    balance = dict(_BALANCE)
    if args.recovery is not None:
        balance["recovery_seconds"] = args.recovery

    matrix = []
    # 基线组合 = 表第一行的机型 × 表第一行的模型（入门机 × 龙形摆件）。
    # 只有它需要钉 83.5% —— 其它组合的时长随层数变（0.24h ~ 13.6h），完成率自然浮动。
    for p in printers:
        for m in models:
            md = Model.from_tables(p, m, balance)
            is_baseline = (p["id"] == _PRINTERS[0]["id"] and m["id"] == _MODELS[0]["id"])
            res = evaluate_combo(md, args.runs, is_baseline)
            matrix.append({"printer": p, "model": m, "input": asdict(md),
                           "is_baseline": is_baseline, **res})

    all_pass = all(c["verdict"] == "PASS" for c in matrix)

    if args.json:
        print(json.dumps({
            "target_standard_completion": TARGET_STD_COMPLETE,
            "printers": [p["id"] for p in printers],
            "models": [m["id"] for m in models],
            "combos": [
                {
                    "printer": c["printer"]["id"],
                    "model": c["model"]["id"],
                    "input": c["input"],
                    "solved_fail_rate_for_target": c["solved_rate"],
                    "verdict": c["verdict"],
                    "tiers": list(c["rows"].values()),
                }
                for c in matrix
            ],
            "verdict": "PASS" if all_pass else "FAIL",
        }, ensure_ascii=False, indent=2))
        return 0 if all_pass else 1

    print(f"判据（GDD §10.1）：标准档 {TARGET_STD_COMPLETE:.1%}、"
          f"过载完成率 ≥{MIN_OVERDRIVE_COMPLETE:.0%}、"
          f"过载产出比 {OVERDRIVE_RATIO_MIN}—{OVERDRIVE_RATIO_MAX}")
    print(f"矩阵 {len(printers)} 机型 × {len(models)} 模型 = {len(matrix)} 个组合，"
          f"每档模拟 {args.runs} 次")
    print()

    bad = 0
    for c in matrix:
        p, m, rows = c["printer"], c["model"], c["rows"]
        hours = c["standard_hours"]
        print(f"── {p['display_name']}（{p['id']}）× {m['display_name']}（{m['id']}）"
              f"  {c['input']['layers']} 层 × {c['input']['seconds_per_layer']:g}s"
              f" = 整单 {hours:.2f}h，基础失效率 {c['input']['fail_rate_per_hour']}/h")
        print(f"   标准档单次成功率 = {c['expected_std']:.1%}"
              f"（目标 {TARGET_STD_COMPLETE:.1%}，对应失效率 {c['solved_rate']:.4f}/h）")
        print(f"   {'档位':<6}{'成功率':>8}{'单次(h)':>10}{'期望h/件':>11}"
              f"{'产出(件/h)':>13}{'相对标准':>10}")
        base = rows["standard"]["throughput_per_hour"]
        for r in rows.values():
            rel = r["throughput_per_hour"] / base if base else 0.0
            dur = hours / next(t.speed for t in TIERS if t.id == r["tier"])
            print(f"   {r['name']:<6}{r['completion_rate']:>8.1%}{dur:>10.2f}"
                  f"{r['analytic_hours_per_part']:>11.2f}"
                  f"{r['throughput_per_hour']:>13.3f}{rel:>10.3f}")
        std_gap = abs(c["expected_std"] - TARGET_STD_COMPLETE)
        over = rows["overdrive"]["throughput_per_hour"] / base if base else 0.0
        od = rows["overdrive"]["completion_rate"]
        is_base_combo = c.get("is_baseline", False)
        if is_base_combo:
            std_note = (f"标准档偏差 {std_gap:.4f} {'OK' if std_gap <= 0.005 else 'FAIL'}"
                        f" / 过载完成率 {od:.1%} "
                        f"{'OK' if od >= MIN_OVERDRIVE_COMPLETE else 'FAIL'}"
                        f" / 产出比 {over:.3f} "
                        f"{'OK' if OVERDRIVE_RATIO_MIN <= over <= OVERDRIVE_RATIO_MAX else 'FAIL'}")
        else:
            side = ">" if c["x"] < OVERDRIVE_BREAKEVEN_X else "<"
            got = ">" if over > 1.0 else "<"
            std_note = (f"x={c['x']:.3f}（临界 {OVERDRIVE_BREAKEVEN_X}）"
                        f" → 过载比应{side}1.0（实得 {over:.3f} {got}1.0）"
                        f" {'OK' if side == got else 'FAIL'}")
        print(f"   判据：{std_note}  → {c['verdict']}")
        if c["verdict"] != "PASS":
            bad += 1
        print()

    print(f"总判定：{'PASS' if all_pass else 'FAIL'}（{len(matrix) - bad}/{len(matrix)} 个组合达标）")
    return 0 if all_pass else 1


def _verdict(rows: dict, expected_std: float, is_baseline: bool = False,
             x: float = 0.0) -> str:
    """判据如下——**按 x = fail_rate × 标准档整单时长 分级**。

    ⚠ 2026-12-20：整单时长不再是恒 3.0h（每层秒数搬到机型表，时长 = 层数 × 40 / speed），
    横跨 0.24h—13.62h。完成率 = e^(-x) 随 x 急剧衰减，所以：
      基线组合（入门机 × 第一个模型，x ≈ 0.18）：
        · 标准档完成率 83.5%±0.5%
        · 过载完成率 ≥ 68%
        · 过载/标准产出比 ∈ [1.08, 1.60]
      其余组合（x 从 0.02 到 1.23）：
        · **只判符号**：x < 0.5917 ⇒ 过载比 > 1.0；x ≥ 0.5917 ⇒ 过载比 < 1.0
        （解析可证：过载提速 1.8× 但失败率 ×3.5，净吞吐比 > 1 的临界 x = 0.5917，
          与 fail_rate 无关 → 长短单/快慢机都适用，不用手抄区间）
    """
    base = rows["standard"]["throughput_per_hour"]
    if base <= 0:
        return "FAIL"
    over = rows["overdrive"]["throughput_per_hour"] / base
    od_complete = rows["overdrive"]["completion_rate"]
    if is_baseline:
        if abs(expected_std - TARGET_STD_COMPLETE) > 0.005:
            return "FAIL"
        if od_complete < MIN_OVERDRIVE_COMPLETE:
            return "FAIL"
        if not OVERDRIVE_RATIO_MIN <= over <= OVERDRIVE_RATIO_MAX:
            return "FAIL"
        return "PASS"
    # 非基线：只断言过载比落在「x 决定的那一侧」
    if x < OVERDRIVE_BREAKEVEN_X:
        return "PASS" if over > 1.0 else "FAIL"
    return "PASS" if over < 1.0 else "FAIL"


if __name__ == "__main__":
    raise SystemExit(main())
