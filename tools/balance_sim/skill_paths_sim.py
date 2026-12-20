"""S3 技能树三条路径的数值探索（决策工具，判据成立后转门禁）。

== 这个脚本回答什么 ==

ROADMAP 的 `--verify-skill-paths` 要求：

    在 S1 × S5 × S2 的收益矩阵上，对每条路径求「该路径下的最优策略」，
    断言**三者的 argmax 互不相同**。
    若三者 argmax 相同，说明某条路径只是数值更强，切片的核心假设失效。

== 为什么先算再写数据（S1 / S5 的教训）==

S1 的教训：按 ROADMAP 表里的数值直接写代码，结果门禁必红——收益口径里只有
一个变量（交付耗时），速度直接换钱、失效率只能间接换钱。
S5 的教训：`demand_by_phase` 原来写成全局标量，argmax 恒定 → 判据②在数学上
永远为假。
这次同样可能成立或崩塌，所以先把口径写下来、先算出来，再去写 `skills.json`。

== 口径（与 demand_matrix_sim.py / printer_niche_sim.py 同一套）==

    整单钟表时长  hours  = (layers * 机型 seconds_per_layer / 3600) / 机型速度 / 档位速度
    完成率        p      = e^(-基础失效率 * 机型失效率倍率 * 档位失败倍率 * hours)
    期望耗时      eh     = (hours + 恢复空窗)/p - 恢复空窗
    按期收益      payoff = reward + reward*early*(deadline - eh)   [按期]
                          reward*0.35                                [超时]
    期望收益/小时        = payoff / eh

== 「策略」是什么 ==

一个策略 = (机型, 模型, 档位)。三条路径各有一个「最优策略」= 在该路径的
技能效果加成下，期望收益/小时最高的那个 (机型, 模型, 档位) 组合。

用法：
    python -X utf8 tools/balance_sim/skill_paths_sim.py
    python -X utf8 tools/balance_sim/skill_paths_sim.py --verify   # 门禁口径

SPDX-License-Identifier: GPL-3.0-or-later
"""
from __future__ import annotations

import argparse
import json
import math
import pathlib

ROOT = pathlib.Path(__file__).resolve().parents[2]
MODELS_PATH = ROOT / "data" / "models.json"
PRINTERS_PATH = ROOT / "data" / "printers.json"
BALANCE_PATH = ROOT / "data" / "balance" / "balance_p1.json"
SKILLS_PATH = ROOT / "data" / "skills.json"

RECOVERY_H = 900.0 / 3600.0
REJECT_RATE = 0.35

# 三条路径的 id（与 GDD §6.1 skills.json 的 `path` 枚举一致）
PATHS = ["artisan", "merchant", "automation"]


def load(path: pathlib.Path) -> dict:
    if not path.exists():
        raise SystemExit(f"[skill] 找不到 {path}")
    return json.loads(path.read_text(encoding="utf-8"))


def fits(model: dict, printer: dict) -> bool:
    need = model.get("required_tags", [])
    have = set(printer.get("tags", []))
    return all(t in have for t in need)


def model_hours(model: dict, printer: dict, tier_speed: float) -> float:
    """整单时长：层数（模型）× 每层秒（机型）/ 机型速度 / 档位速度。"""
    return float(model["layers"]) * float(printer["seconds_per_layer"]) \
        / float(printer["base_speed"]) / tier_speed / 3600.0


def expected_hours(model: dict, printer: dict, tier: dict, fail_mult: float = 1.0) -> float:
    h = model_hours(model, printer, float(tier["speed"]))
    p = math.exp(-float(printer["base_fail_rate"]) * fail_mult
                 * float(tier["failure"]) * h)
    if p <= 1e-9:
        return float("inf")
    return (h + RECOVERY_H) / p - RECOVERY_H


def payoff(model: dict, eh: float, reward_mult: float = 1.0,
           early_mult: float = 1.0) -> float:
    deadline = float(model.get("deadline_h", 0.0))
    reward = float(model.get("reward_base", 0.0))
    early = float(model.get("early_bonus_per_hour", 0.0))
    if deadline <= 0 or reward <= 0:
        return 0.0
    if eh > deadline:
        return reward * reward_mult * REJECT_RATE * early_mult
    return reward * reward_mult + reward * reward_mult * early * early_mult * (deadline - eh)


def value_of(model: dict, printer: dict, tier: dict, mods: dict) -> float:
    """一个 (机型, 模型, 档位) 在该路径技能加成下的期望收益/h。"""
    eh = expected_hours(model, printer, tier, mods.get("fail_mult", 1.0))
    if eh <= 0 or math.isinf(eh):
        return -1e9
    if not fits(model, printer):
        return -1e9
    return payoff(model, eh, mods.get("reward_mult", 1.0),
                  mods.get("early_mult", 1.0)) / eh


def best_strategy(models: list[dict], printers: list[dict], tiers: list[dict],
                  mods: dict) -> dict:
    """该路径下的最优策略 = (机型, 模型, 档位) 中期望收益/h 最高的那个。"""
    best = None
    for pr in printers:
        for mo in models:
            for ti in tiers:
                v = value_of(mo, pr, ti, mods)
                if v <= -1e8:
                    continue
                cand = (v, pr["id"], mo["id"], ti["id"])
                if best is None or cand[0] > best[0]:
                    best = cand
    if best is None:
        return {"value": -1e9, "printer": None, "model": None, "tier": None}
    return {"value": best[0], "printer": best[1], "model": best[2], "tier": best[3]}


def load_path_skills() -> dict:
    """从 data/skills.json 读每条路径的节点（**数值真源**，不在脚本里再抄）。

    返回 {path: [skill_row, ...]}，按表里顺序。
    """
    rows = load(SKILLS_PATH).get("skills", [])
    out: dict = {p: [] for p in PATHS}
    for r in rows:
        p = r.get("path", "")
        if p in out:
            out[p].append(r)
    return out


def apply_path(path_skills: list, model: dict, printer: dict, tier: dict) -> float:
    """把一条路径的**所有节点**（按叠加规则）作用到一个 (机型, 模型, 档位) 上。

    与 `SkillDef.path_effects(path, unlocked)` 同一口径：作用域内的乘数相乘，
    `value_mult` 直接乘在期望收益/h 上（「后台产线速度 +」）。
    这里不检查 `requires`——门禁口径是「两节点全点的累计效果」。
    """
    eff = {"reward_mult": 1.0, "early_mult": 1.0, "fail_mult": 1.0, "value_mult": 1.0}
    tags = model.get("required_tags", [])
    for row in path_skills:
        e = row.get("effect", {}) or {}
        if e.get("tag") and e["tag"] not in tags:
            continue
        if e.get("printer") and e["printer"] != printer["id"]:
            continue
        for k in ("reward_mult", "early_mult", "fail_mult", "value_mult"):
            if k in e:
                eff[k] *= float(e[k])
    v = value_of(model, printer, tier, eff)
    if v <= -1e8:
        return v
    return v * eff["value_mult"]


def best_for_path(models: list, printers: list, tiers: list, path_skills: list) -> dict:
    best = None
    for pr in printers:
        for mo in models:
            for ti in tiers:
                v = apply_path(path_skills, mo, pr, ti)
                if v <= -1e8:
                    continue
                cand = (v, pr["id"], mo["id"], ti["id"])
                if best is None or cand[0] > best[0]:
                    best = cand
    if best is None:
        return {"value": -1e9, "printer": None, "model": None, "tier": None}
    return {"value": best[0], "printer": best[1], "model": best[2], "tier": best[3]}


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--verify", action="store_true", help="门禁口径：判据不成立时退出码 1")
    args = ap.parse_args()

    models = load(MODELS_PATH).get("models", [])
    printers = load(PRINTERS_PATH).get("printers", [])
    tiers = load(BALANCE_PATH).get("speed_tiers", [])
    by_path = load_path_skills()

    print(f"[skill] 模型 {len(models)} / 机型 {len(printers)} / 档位 {len(tiers)} / 路径 {len(PATHS)}")
    for p in PATHS:
        print(f"[skill]   {p:<11} 节点 {len(by_path[p])} 个：{', '.join(r.get('id','?') for r in by_path[p])}")

    # ---- 判据①：三条路径都要有节点 ----
    ok = True
    for p in PATHS:
        if not by_path[p]:
            print(f"[skill] ✗ 路径 {p} 没有任何技能节点")
            ok = False

    # ---- 判据②：三条路径的 argmax 互不相同 ----
    bests = {}
    for p in PATHS:
        b = best_for_path(models, printers, tiers, by_path[p])
        bests[p] = b
        print(f"[skill] {p:<11} 最优={b['printer']}/{b['model']}/{b['tier']}  收益/h={b['value']:.1f}")

    sigs = {p: (bests[p]["printer"], bests[p]["model"], bests[p]["tier"]) for p in PATHS}
    distinct = len(set(sigs.values())) == len(PATHS)
    if not distinct:
        print("\n[skill] ✗ 三条路径的 argmax 有重合：路径只是数值更强，不是有意义取舍")
        seen = {}
        for p, s in sigs.items():
            seen.setdefault(s, []).append(p)
        for s, ps in seen.items():
            if len(ps) > 1:
                print(f"[skill]   撞车：{s} ← {', '.join(ps)}")
        ok = False

    # ---- 判据③（不加严）：只报出「最优机型是否各不相同」，不作为判据 ----
    # ROADMAP 原文判据只有一条「三者的 argmax 互不相同」。曾加严成「机型也必须
    # 各不相同」，但数据里符合工艺标签的机型只有三台、且 mercury 的 tags 只有
    # bronze（入门机专属）、fine 只有树脂机、bulk/fdm 只有中型机——三台都在的话
    # 那条判据会逼着「自动化」落到中型机（它本来就是全局最优），路径反而没意义。
    # 所以保留原文判据，机型分布只作诊断输出。
    printers_used = {sigs[p][0] for p in PATHS}

    print(f"\n[skill] 三条路径的最优策略：{sigs}")
    print(f"[skill] argmax 互不相同：{'是' if distinct else '否'}")
    print(f"[skill] 最优机型分布：{sorted(printers_used)}（仅诊断，不判）")
    print(f"\n[skill] 判定：{'PASS' if ok else 'FAIL'}")
    return (0 if ok else 1) if args.verify else 0


if __name__ == "__main__":
    raise SystemExit(main())
