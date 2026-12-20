"""S5 模型需求表的数值探索（决策工具，判据成立后转门禁）。

== 这个脚本回答什么 ==
ROADMAP 的 `--verify-demand-matrix` 要求两件事：

    ① 10 个模型里**不存在严格支配者**（至少 3 对互为非支配）
    ② 需求轮转后，**最优模型发生变化**（"追爆款"才成立）

== 为什么先算再写数据 ==
S1 的教训：按 ROADMAP 表里的数值直接写代码，结果门禁必红——
收益口径里只有一个变量（交付耗时），速度直接换钱、失效率只能间接换钱。
这次同样可能成立或崩塌，所以先把口径写下来、先算出来，
而不是把 10 行 JSON 写完再发现门禁报红。

== 口径 ==
    整单钟表时长  hours  = (layers * 机型 seconds_per_layer / 3600) / 机型速度 / 档位速度
    完成率        p      = e^(-基础失效率 * 机型失效率倍率 * 档位失败倍率 * hours)
    期望耗时      eh     = (hours + 恢复空窗)/p - 恢复空窗
    按期收益      payoff = reward + reward*early*(deadline - eh)   [按期]
                          reward*0.35                                [超时]
    期望收益/小时        = payoff / eh

== 支配怎么判 ==
模型 A 支配 B ⇔ 在**所有**需求相位下 A 的期望收益/小时都 ≥ B。
"至少 3 对互为非支配" = 存在 3 对 (i,j) 使 i 不支配 j 且 j 不支配 i。

== 需求热度的语义（2026-12-15 修正）==
`demand_by_phase` 是**每个模型自己**的 4 相位热度（不是全局标量）。
原来写成全局 `value * ph` → argmax 恒定 → 判据②在数学上永远为假。
详见文件内 `PHASES` 处的注释与 docs/ROADMAP.md「S5 实际落地」。

用法：
    python -X utf8 tools/balance_sim/demand_matrix_sim.py            # 只用现有表
    python -X utf8 tools/balance_sim/demand_matrix_sim.py --verify   # 门禁口径

SPDX-License-Identifier: GPL-3.0-or-later
"""
from __future__ import annotations

import argparse
import itertools
import json
import math
import pathlib

ROOT = pathlib.Path(__file__).resolve().parents[2]
MODELS_PATH = ROOT / "data" / "models.json"
PRINTERS_PATH = ROOT / "data" / "printers.json"
BALANCE_PATH = ROOT / "data" / "balance" / "balance_p1.json"

RECOVERY_H = 900.0 / 3600.0
REJECT_RATE = 0.35

# == 需求相位的语义（S5 口径，2026-12-15 修正）==
#
# 原来这里把 `base_demand` 当成一个**全局标量**，乘在每个模型的收益上：
#     best = max(models, key=lambda m: value(m) * ph)
# 但 `ph` 是正数、对所有模型相同，`argmax` 不变 —— 于是
# 「需求轮转后最优模型发生变化」这条判据**在数学上不可能成立**。
# 这正是 S1 踩过的「收益口径里少一个变量」：那时只有交付耗时一个变量，快永远压过稳。
#
# 现在：`base_demand` 是**模型自己**的热度，而且随相位变化：
#     模型 m 的相位热度 = m.demand_by_phase[i]    （i 为当前相位下标）
# 一个模型可以在第 0 相位最火、另一个在第 2 相位最火 —— 两周轮转后最优就换了人。
#
# PHASES 本身只剩「相位编号 + 显示名」。数值在各模型的 `demand_by_phase` 里。
PHASES = [
    {"id": "p0", "display_name": "淡季"},
    {"id": "p1", "display_name": "平季"},
    {"id": "p2", "display_name": "旺季"},
    {"id": "p3", "display_name": "爆款季"},
]
# 没有 `demand_by_phase` 的模型（老表）退回这个：全场同热度 → 相位不翻转。
DEFAULT_DEMAND_BY_PHASE = [1.0, 1.0, 1.0, 1.0]


def load(path: pathlib.Path) -> dict:
    if not path.exists():
        raise SystemExit(f"[demand] 找不到 {path}")
    return json.loads(path.read_text(encoding="utf-8"))


def model_hours(model: dict, printer: dict, tier_speed: float) -> float:
    """整单时长：层数（模型）× 每层秒（机型）/ 机型速度 / 档位速度。

    2026-12-20 重构：每层秒数从 models.json 搬到 printers.json（是机型属性）。
    原来 `model["seconds_per_layer"]` 被 10800 约束钉成 3.0h 等价——
    现在时长随层数和机型两个维度变。
    """
    spl = float(printer["seconds_per_layer"])
    return float(model["layers"]) * spl / float(printer["base_speed"]) / tier_speed / 3600.0


def expected_hours(model: dict, printer: dict, tier: dict) -> float:
    """期望耗时（h）：含重打与恢复空窗。"""
    h = model_hours(model, printer, float(tier["speed"]))
    p = math.exp(-float(printer["base_fail_rate"]) * float(tier["failure"]) * h)
    if p <= 1e-9:
        return float("inf")
    return (h + RECOVERY_H) / p - RECOVERY_H


def best_printer_for(model: dict, printers: list[dict], tiers: list[dict]) -> dict:
    """这台模型上，哪台机 × 哪档的期望收益/小时最高。"""
    best = None
    for pr in printers:
        for ti in tiers:
            eh = expected_hours(model, pr, ti)
            if eh <= 0 or math.isinf(eh):
                continue
            if not fits(model, pr):
                continue
            payoff = model_payoff(model, eh)
            if best is None or payoff / eh > best["value"]:
                best = {"printer": pr["id"], "tier": ti["id"], "value": payoff / eh}
    return best or {"printer": None, "tier": None, "value": -1e9}


def fits(model: dict, printer: dict) -> bool:
    """机型工艺标签是否满足模型要求。"""
    need = model.get("required_tags", [])
    have = set(printer.get("tags", []))
    return all(t in have for t in need)


def model_payoff(model: dict, eh: float) -> float:
    """按期或超时的收益（未乘需求热度）。"""
    deadline = float(model.get("deadline_h", 0.0))
    reward = float(model.get("reward_base", 0.0))
    early = float(model.get("early_bonus_per_hour", 0.0))
    if deadline <= 0 or reward <= 0:
        return 0.0
    if eh > deadline:
        return reward * REJECT_RATE
    return reward + reward * early * (deadline - eh)


def demand_of(model: dict, phase_index: int) -> float:
    """模型在该相位的热度（模型自带 demand_by_phase）。"""
    arr = model.get("demand_by_phase", DEFAULT_DEMAND_BY_PHASE)
    if not isinstance(arr, list) or phase_index >= len(arr):
        return 1.0
    return float(arr[phase_index])


def value_at(model: dict, printers: list[dict], tiers: list[dict], phase_index: int) -> float:
    """该模型在该相位下的期望收益/小时 = 最佳机型收益/h × 相位热度。"""
    return best_printer_for(model, printers, tiers)["value"] * demand_of(model, phase_index)


def is_dominated(a: dict, b: dict, printers: list[dict], tiers: list[dict]) -> bool:
    """a 是否在所有相位下都不如 b（b 支配 a）。"""
    for i in range(len(PHASES)):
        if value_at(b, printers, tiers, i) < value_at(a, printers, tiers, i):
            return False
    return True


def pairwise_non_dominated(models: list[dict], printers: list[dict], tiers: list[dict]) -> list[tuple[str, str]]:
    pairs = []
    for a, b in itertools.combinations(models, 2):
        if not is_dominated(a, b, printers, tiers) and not is_dominated(b, a, printers, tiers):
            pairs.append((a["id"], b["id"]))
    return pairs


def best_model_per_phase(models: list[dict], printers: list[dict], tiers: list[dict]) -> list[str]:
    out = []
    for i in range(len(PHASES)):
        best = max(models, key=lambda m: value_at(m, printers, tiers, i))
        out.append(best["id"])
    return out


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--verify", action="store_true", help="门禁口径：判据不成立时退出码 1")
    args = ap.parse_args()

    models = load(MODELS_PATH).get("models", [])
    printers = load(PRINTERS_PATH).get("printers", [])
    tiers = load(BALANCE_PATH).get("speed_tiers", [])

    if len(models) < 2:
        print(f"[demand] 模型数 {len(models)} < 2，无法判定（S5 要 10 个）")
        return 1 if args.verify else 0

    print(f"[demand] 模型 {len(models)} 个 / 机型 {len(printers)} 台 / 档位 {len(tiers)} 个")

    # 每模型的最佳机型 + 期望收益 + 四相位热度
    ph_names = "/".join(str(p["id"]) for p in PHASES)
    print(f"\n模型                  最佳机型/档位          期望收益/h   相位热度({ph_names})")
    for m in models:
        b = best_printer_for(m, printers, tiers)
        dem = "/".join(f"{demand_of(m, i):.2f}" for i in range(len(PHASES)))
        print(f"  {m['id']:<20} {str(b['printer'])+'/'+str(b['tier']):<22} {b['value']:>8.1f}   {dem}")

    pairs = pairwise_non_dominated(models, printers, tiers)
    print(f"\n[demand] 互为非支配的对：{len(pairs)}（要求 ≥3）")
    for a, b in pairs[:12]:
        print(f"    {a}  <->  {b}")

    bests = best_model_per_phase(models, printers, tiers)
    changed = len(set(bests)) > 1
    print(f"\n[demand] 各相位最优：{bests}")
    print(f"[demand] 需求轮转是否翻转最优：{'是' if changed else '否'}")

    ok = len(pairs) >= 3 and changed
    print(f"\n[demand] 判定：{'PASS' if ok else 'FAIL'}")
    return (0 if ok else 1) if args.verify else 0


if __name__ == "__main__":
    raise SystemExit(main())
