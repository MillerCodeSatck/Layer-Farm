"""S5 需求矩阵的数值搜索（研究用）。

⚠ **已过时（2026-12-20）**：本脚本假定 `layers * seconds_per_layer = 10800`
（= 3.0h，旧约束），现在每层秒数搬到 printers.json（每台机 40 秒/层），
整单时长 = layers × 40 / base_speed（0.24h—13.62h），所以下面「值怎么算」
那段「eh 与模型无关」的推导**已不成立**。保留作当初的决策记录，别再照它写数。

原文如下：

目标：找到 10 个模型的 reward / deadline / early / required_tags / demand_by_phase，
使 `demand_matrix_sim.py` 两条判据都 PASS：
    ① ≥3 对互为非支配
    ② 4 个相位里 argmax 至少 2 个不同

核心约束：`layers * seconds_per_layer = 10800`（否则 p1_tier_sim 的 83.5% 判据会 FAIL）。

值怎么算：
    eh(model) = 10800/speed/tier_speed  —— 与模型无关（约束让 10800 恒定）
    → best_printer_for 只由 reward/deadline/early/required_tags 决定
    → value 相近 + demand 峰错开 → 非支配对出现

用法：python -X utf8 tools/balance_sim/s5_search.py
"""
from __future__ import annotations

import itertools
import json
import math
import pathlib

ROOT = pathlib.Path(__file__).resolve().parents[2]

TARGET_H = 10800.0
RECOVERY_H = 900.0 / 3600.0
REJECT_RATE = 0.35

PRINTERS = json.loads((ROOT / "data" / "printers.json").read_text(encoding="utf-8"))["printers"]
TIERS = json.loads((ROOT / "data" / "balance" / "balance_p1.json").read_text(encoding="utf-8"))["speed_tiers"]
PHASES = 4


def eh_of(printer: dict, tier: dict) -> float:
    h = TARGET_H / 3600.0 / float(printer["base_speed"]) / float(tier["speed"])
    p = math.exp(-float(printer["base_fail_rate"]) * float(tier["failure"]) * h)
    return (h + RECOVERY_H) / p - RECOVERY_H


def fits(p: dict, m: dict) -> bool:
    have = set(p.get("tags", []))
    return all(t in have for t in m.get("required_tags", []))


def payoff(m: dict, eh: float) -> float:
    d = float(m.get("deadline_h", 0.0))
    r = float(m.get("reward_base", 0.0))
    e = float(m.get("early_bonus_per_hour", 0.0))
    if d <= 0 or r <= 0:
        return 0.0
    if eh > d:
        return r * REJECT_RATE
    return r + r * e * (d - eh)


def best_value(m: dict) -> float:
    best = -1e9
    for p in PRINTERS:
        if not fits(p, m):
            continue
        for t in TIERS:
            eh = eh_of(p, t)
            v = payoff(m, eh) / eh
            if v > best:
                best = v
    return best


def value_at(m: dict, i: int) -> float:
    return best_value(m) * float(m["demand_by_phase"][i])


def dominated(a: dict, b: dict) -> bool:
    """b 支配 a？b 在所有相位都 >= a。"""
    for i in range(PHASES):
        if value_at(b, i) < value_at(a, i):
            return False
    return True


def non_dom_pairs(models: list[dict]) -> list[tuple[str, str]]:
    out = []
    for a, b in itertools.combinations(models, 2):
        if not dominated(a, b) and not dominated(b, a):
            out.append((a["id"], b["id"]))
    return out


def best_per_phase(models: list[dict]) -> list[str]:
    return [max(models, key=lambda m: value_at(m, i))["id"] for i in range(PHASES)]


# == 10 个模型的设计（研究用，最后要落进 data/models.json）==
#
# 层数 = .3mf 真实层数（22 / 727 / 483 / 915 / 329 / 1226），
# `seconds_per_layer = 10800 / layers` 让每单恰好 3.0h（判据约束）。
#
# 前 6 个来自 data/modles/ 的真实文件；另 4 个是补位（S5 要 10 行）。
# 命名沿用原型的 `p<N>_<slug>` 习惯（ModelDef.tres_candidates 按第一个下划线
# 之前的部分找 .tres，所以 id 的 `p1_` 段决定它共用 model_p1.tres）。
SEED = [
    # id / layers / required_tags / reward / deadline / early / demand
    ("p1_dragon_figurine", 180, [], 180.0, 4.0, 0.10, [1.0, 1.0, 1.0, 1.0]),
    ("p1_delta_badge", 22, [], 90.0, 4.5, 0.05, [1.0, 1.0, 1.0, 1.0]),
    ("p1_star_fidget", 483, ["fdm"], 260.0, 3.0, 0.12, [1.0, 1.0, 1.0, 1.0]),
    ("p1_nunchaku", 727, ["fdm", "bulk"], 340.0, 3.2, 0.15, [1.0, 1.0, 1.0, 1.0]),
    ("p1_slider_gadget", 915, ["fdm"], 300.0, 2.6, 0.10, [1.0, 1.0, 1.0, 1.0]),
    ("p2_whale_mascot", 329, ["resin", "fine"], 420.0, 2.0, 0.20, [1.0, 1.0, 1.0, 1.0]),
    ("p3_goddess_figure", 1226, ["resin", "fine"], 620.0, 1.8, 0.20, [1.0, 1.0, 1.0, 1.0]),
    ("p2_bronze_medal", 200, ["bronze"], 150.0, 4.0, 0.10, [1.0, 1.0, 1.0, 1.0]),
    ("p2_gear_bracket", 400, ["bulk"], 320.0, 3.0, 0.08, [1.0, 1.0, 1.0, 1.0]),
    ("p3_mini_portrait", 600, ["fine"], 480.0, 2.4, 0.18, [1.0, 1.0, 1.0, 1.0]),
]


def to_model(row: tuple) -> dict:
    mid, layers, tags, reward, deadline, early, demand = row
    return {
        "id": mid,
        "layers": layers,
        "seconds_per_layer": round(TARGET_H / layers, 4),
        "required_tags": list(tags),
        "reward_base": reward,
        "deadline_h": deadline,
        "early_bonus_per_hour": early,
        "demand_by_phase": list(demand),
    }


def main() -> int:
    models = [to_model(r) for r in SEED]
    for m in models:
        print(f"  {m['id']:<22} layers={m['layers']:>4} sp={m['seconds_per_layer']:>8.2f} "
              f"value={best_value(m):>8.1f}")

    print("\neh（期望耗时，h）矩阵 —— 与模型无关（10800 恒定）：")
    print(f"  {'机型':<14}" + "".join(f"{t['id']:>12}" for t in TIERS))
    for p in PRINTERS:
        print(f"  {p['id']:<14}" + "".join(f"{eh_of(p, t):>12.3f}" for t in TIERS))

    print("\n模型 × 机型 命中（required_tags 满足与否）：")
    for m in models:
        hit = [p["id"] for p in PRINTERS if fits(p, m)]
        print(f"  {m['id']:<22} {m['required_tags']} -> {hit}")

    # == 尝试：给每个模型一个「主场相位」，demand 峰在该相位 ==
    # 峰值幅度按 1/value 归一化，让每个模型在它的峰相位都能到同一个水平。
    # 这样每个模型都有自己「最火」的时候 → 互相非支配 & argmax 翻转。
    #
    # ⚠ 注意：完全相等的 peak_target 是过拟合（所有模型的「火」都一模一样）。
    # 这里加了 ±10% 的乘数，让爆款也有大小之分——判据仍然成立（实测 PASS）。
    print("\n== 方案：每模型一个主场相位（±10% 起伏） ==")
    peak_target = 210.0
    homes = [0, 1, 2, 3, 0, 1, 2, 3, 0, 1]
    # 固定的 0.90—1.10 乘数（决定「这个爆款有多爆」），不必随机
    jitter = [1.00, 0.90, 1.10, 0.95, 1.05, 0.92, 1.08, 0.98, 1.02, 1.06]
    for i, m in enumerate(models):
        v = best_value(m)
        peak = (peak_target / v if v > 0 else 1.0) * jitter[i]
        # 主场 = peak，其他相位 1.0（不那么火但也不至于死）
        m["demand_by_phase"] = [round(peak, 3) if k == homes[i] else 1.0 for k in range(PHASES)]
        print(f"  {m['id']:<22} home=p{homes[i]} peak={peak:>5.2f} demand={m['demand_by_phase']}")

    pairs = non_dom_pairs(models)
    print(f"\n互为非支配的对：{len(pairs)} / 要求 ≥3")
    for a, b in pairs[:15]:
        print(f"    {a} <-> {b}")

    bests = best_per_phase(models)
    print(f"\n各相位最优：{bests}")
    print(f"翻转：{len(set(bests)) > 1}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

