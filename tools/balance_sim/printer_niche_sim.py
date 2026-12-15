"""S1 机型分工的数值探索（决策工具，不是临时脚本）。

== 这个脚本回答什么 ==
ROADMAP 的 `--verify-printer-niche` 要求：**对每种机型，存在一个「订单 × 档位」
组合，使其期望收益比另外两种机型高 ≥15%**。
若三种机型在任何组合下都分不出胜负，那它们实际上只有一种，S1 就白做了。

== 为什么把它写成脚本，而不是直接调数值 ==
按 ROADMAP 表里第一版数值（中型 1.3× 速 / 失效率 1.15×）实算，结果是
**中型机吃掉全部 9 个「档位 × 订单」组合**，入门机和树脂机一个冠军都拿不到。
根因不是数值没调好，而是**收益口径里只有一个变量在起作用**：

    收益 ≈ f(交付耗时)，而 交付耗时 ≈ 整单时长 / 速度
    => 速度直接缩短耗时；失效率只通过「重打」间接影响耗时
    => 「快」永远压过「稳」，除非失效率高到荒谬

所以先把口径写下来，让"分不出胜负"变成一个可计算的结论，
而不是靠试参数猜。

== 口径 ==
    整单钟表时长  hours  = 模型时长 / 机型速度 / 档位速度
    完成率        p      = e^(-基础失效率 × 机型失效率倍率 × 档位失败倍率 × hours)
    期望耗时      eh     = (hours + 恢复空窗)/p - 恢复空窗
    交付收益      payoff = 按期 ? reward + reward*early*(deadline - eh) : reward*0.35
    失败成本      cost   = (1/p - 1) × 每次失败的代价
    期望收益/h           = (payoff - cost) / eh

`--loss` 切换失败代价的口径，用来回答"加失败代价能不能让三机型分工"：
    time      只算时间（现状）：失败只让人重打
    filament  失败也费料：完成一件平均要 1/p 次尝试，每次一卷
    scrap     filament + 废件赔付

用法：
    python tools/balance_sim/printer_niche_sim.py
    python tools/balance_sim/printer_niche_sim.py --loss filament
    python tools/balance_sim/printer_niche_sim.py --min-margin 0.15

SPDX-License-Identifier: GPL-3.0-or-later
"""
from __future__ import annotations

import argparse
import itertools
import json
import math
import pathlib
import re

ROOT = pathlib.Path(__file__).resolve().parents[2]
BALANCE_PATH = ROOT / "data" / "balance" / "balance_p1.json"
ORDERS_PATH = ROOT / "src" / "core" / "order_def.gd"

RECOVERY_H = 900.0 / 3600.0
MODEL_H = 3.0              # 1 号模型 180 层 × 60 秒
FILAMENT_PRICE = 120.0     # 一卷料（ShopItem: filament_roll）
SCRAP_EXTRA = 12.0         # 废件的额外赔付
REJECT_RATE = 0.35         # 超时交付只付 35%（OrderSettlement.deliver）
## 工艺不符时只付 25%。必须与 `OrderDef.OFF_SPEC_PAY_RATIO` 一致，
## 由单测 `_test_niche_sim_matches_impl` 钉住（Python 读不到 GDScript 的 const）。
OFF_SPEC = 0.25


def load_json(path: pathlib.Path) -> dict:
    if not path.exists():
        raise SystemExit(f"[niche] 找不到 {path}")
    return json.loads(path.read_text(encoding="utf-8"))


# 订单参数的真源是 order_def.gd 的 presets()，但那是 GDScript。
# 为了不把订单数值再抄一份到 Python（那正是 G1 修掉的病），这里**从源码解析**；
# 解析失败就直接失败——宁可报错，也不要静默用一份可能过期的副本。
ORDER_FIELDS = {
    "id": r'\.id = &"([^"]+)"',
    "display_name": r'\.display_name = "([^"]+)"',
    "deadline_h": r"\.deadline_h = ([\d.]+)",
    "reward_base": r"\.reward_base = (\d+)",
    "early": r"\.early_bonus_per_hour = ([\d.]+)",
}
## `required_tags` 是可选的（大部分订单没有）。缺失 = 空数组，不报错。
RE_REQUIRED = r"\.required_tags = PackedStringArray\(\[([^\]]*)\]\)"


def parse_orders(path: pathlib.Path) -> list[dict]:
    if not path.exists():
        raise SystemExit(f"[niche] 找不到订单定义 {path}")
    src = path.read_text(encoding="utf-8")
    # == 只在 `presets()` 里解析（S5）==
    #
    # 原版是对**整个文件**按 `var x := OrderDef.new()` 切块。
    # S5 给 `order_def.gd` 加了 `OrderDef.from_model()`（订单=模型的订单），
    # 里面同样写 `var o := OrderDef.new()` —— 那个块没有 .id/.display_name 等字段，
    # 于是解析器报「订单块里解析不到 id」。
    #
    # 这里收窄到 `presets()` 的函数体：它才是"订单数值的真源"。
    # 不收窄的话，以后每加一个造 OrderDef 的函数都会把这里弄红。
    m = re.search(r"static func presets\(\)[^\n]*\n(.*?)\n\treturn out", src, re.S)
    if not m:
        raise SystemExit("[niche] 找不到 presets() 函数体，order_def.gd 结构可能变了")
    body = m.group(1)
    blocks = re.split(r"var \w+ := OrderDef\.new\(\)", body)[1:]
    out = []
    for b in blocks:
        row = {}
        for key, pat in ORDER_FIELDS.items():
            m = re.search(pat, b)
            if not m:
                raise SystemExit(
                    f"[niche] 订单块里解析不到 {key}，order_def.gd 结构可能变了")
            row[key] = m.group(1)
        out.append({
            "id": row["id"],
            "display_name": row["display_name"],
            "deadline_h": float(row["deadline_h"]),
            "reward_base": float(row["reward_base"]),
            "early": float(row["early"]),
            "required_tags": _parse_required(b),
        })
    if not out:
        raise SystemExit("[niche] 没有解析到任何订单")
    return out


def _parse_required(block: str) -> list:
    """从订单块里取 required_tags。没有这一行 = 空列表（大多数订单如此）。"""
    m = re.search(RE_REQUIRED, block)
    if not m:
        return []
    return [t.strip().strip('"&') for t in m.group(1).split(",") if t.strip()]


def job_hours(printer_speed: float, tier_speed: float) -> float:
    """整单钟表时长（h）：模型时长 / 机型速度 / 档位速度。"""
    return MODEL_H / printer_speed / tier_speed


def completion(fail_rate: float, hours: float) -> float:
    """整单完成率。逐层判定取指数极限，与 p1_tier_sim.py 同一口径。"""
    return math.exp(-fail_rate * hours)


def expected_hours(hours: float, p: float) -> float:
    """含重打与恢复空窗的期望耗时（几何分布）。"""
    return (hours + RECOVERY_H) / p - RECOVERY_H


def payoff(order: dict, hours_taken: float, ratio: float = 1.0) -> float:
    """交付收益。`ratio` 是工艺系数（1.0 = 能干活，OFF_SPEC = 干不了）。

    ⚠ 超时那一路必须**再乘一次 ratio**，与 `OrderSettlement.deliver` 一致。
    只乘一次会出现"干不了 → 拖到超时更划算"的倒挂（420×0.25 < 420×0.35）。
    """
    if hours_taken <= order["deadline_h"]:
        return order["reward_base"] * ratio * (
            1.0 + order["early"] * (order["deadline_h"] - hours_taken))
    if ratio < 1.0:
        return order["reward_base"] * REJECT_RATE * ratio * REJECT_RATE
    return order["reward_base"] * REJECT_RATE


def extra_cost(p: float, loss: str) -> float:
    """完成一件的**时间以外**的期望成本（元）。失败次数期望 = 1/p - 1。"""
    fails = max(0.0, 1.0 / p - 1.0)
    if loss == "time":
        return 0.0
    if loss == "filament":
        return fails * FILAMENT_PRICE
    return fails * (FILAMENT_PRICE + SCRAP_EXTRA)


def evaluate(printers, tiers, orders, base_fail: float, loss: str) -> dict:
    """{(机型, 档位, 订单): 明细}"""
    out = {}
    for pr, ti, od in itertools.product(printers, tiers, orders):
        hours = job_hours(pr["speed"], ti["speed"])
        p = completion(base_fail * pr["fail"] * ti["failure"], hours)
        eh = expected_hours(hours, p)
        net = payoff(od, eh) - extra_cost(p, loss)
        out[(pr["id"], ti["id"], od["id"])] = {
            "p": p,
            "hours": hours,
            "eh": eh,
            "net": net,
            "per_hour": net / max(eh, 1e-9),
        }
    return out


def championships(printers, tiers, orders, values: dict):
    """每个（档位, 订单）组合的第一名，以及领先第二名多少倍。"""
    champs = {p["id"]: [] for p in printers}
    detail = []
    for ti, od in itertools.product(tiers, orders):
        ranked = sorted(
            ((values[(p["id"], ti["id"], od["id"])]["per_hour"], p["id"])
             for p in printers), reverse=True)
        best_val, best_id = ranked[0]
        second_val = ranked[1][0]
        margin = (best_val / second_val) if second_val > 0 else float("inf")
        champs[best_id].append((ti["id"], od["id"]))
        detail.append(((ti["id"], od["id"]), best_id, margin))
    return champs, detail


# S1 要引入的三种机型。入门机 = 现状基准（S0 表里唯一一行）。
# 另外两行的数值是**待验证的候选**，不是结论——跑本脚本才知道能不能分工。
#
# ⚠ 第一版取 ROADMAP 表的 1.30× 速 / 1.15× 失效率，结果中型机吃掉全部 9 个
# 「档位 × 订单」组合。不是数值差一点，是**结构问题**：见模块 docstring。
# 用 `--printers 1.0,...` 之类的组合去扫，才知道速度/失效率各值多少。
PRINTERS = [
    {"id": "p1_benchtop", "name": "入门机", "speed": 1.00, "fail": 1.00},
    {"id": "p2_midrange", "name": "中型机", "speed": 1.30, "fail": 1.15},
    {"id": "p3_resin", "name": "树脂机", "speed": 0.85, "fail": 0.60},
]

# 扫描得到的唯一"三家都上榜"的配置。它和第一版的区别有两处，
# 两处都不是"微调数值"，而是改了口径：
#   ① 失败要**费料**（--loss filament）：失败的那次也吃掉一卷，
#      于是"稳"第一次有了独立于时间的价格。
#   ② 中型机失效率从 1.15× 提到 2.00×：速度优势必须付得起这个价钱。
# 见 `--sweep` 输出的那一行 1.20 / 2.00。
CANDIDATE = [
    {"id": "p1_benchtop", "name": "入门机", "speed": 1.00, "fail": 1.00},
    {"id": "p2_midrange", "name": "中型机", "speed": 1.20, "fail": 2.00},
    {"id": "p3_resin", "name": "树脂机", "speed": 0.85, "fail": 0.60},
]


def sweep(base_fail: float, tiers, orders, loss: str) -> None:
    """扫速度 × 失效率，看「中型机何时不再是全胜」。"""
    intro = PRINTERS[0]     # 入门机 = 基准
    resin = PRINTERS[2]     # 树脂机固定为候选值
    print(f"扫描：中型机的 speed × fail 如何影响冠军分布（口径 {loss}）")
    print(f"  基准入门机 {intro['speed']:.2f}/{intro['fail']:.2f}，"
          f"树脂机 {resin['speed']:.2f}/{resin['fail']:.2f}")
    print(f"  {'speed':>6}{'fail':>6}  {'中型冠军':>8}  {'树脂冠军':>8}  {'入门冠军':>8}")
    for speed in (1.00, 1.10, 1.20, 1.30):
        for fail in (1.00, 1.50, 2.00, 3.00, 4.50):
            mids = [
                {"id": "p1_benchtop", "name": "入门机", **{k: intro[k] for k in ("speed", "fail")}},
                {"id": "p2_midrange", "name": "中型机", "speed": speed, "fail": fail},
                {"id": "p3_resin", "name": "树脂机", **{k: resin[k] for k in ("speed", "fail")}},
            ]
            vals = evaluate(mids, tiers, orders, base_fail, loss)
            champs, _ = championships(mids, tiers, orders, vals)
            print(f"  {speed:>6.2f}{fail:>6.2f}  {len(champs['p2_midrange']):>8}"
                  f"  {len(champs['p3_resin']):>8}  {len(champs['p1_benchtop']):>8}")


def best_margin(printers, tiers, orders, base_fail: float, loss: str) -> tuple:
    """返回 (每家在它最好的组合上的领先倍数 dict, 全局最优领先)。"""
    vals = evaluate(printers, tiers, orders, base_fail, loss)
    _, detail = championships(printers, tiers, orders, vals)
    best = {p["id"]: 0.0 for p in printers}
    for (_t, _o), b, m in detail:
        best[b] = max(best[b], m)
    return best


def search(base_fail: float, tiers, orders, loss: str, min_margin: float) -> None:
    """在 中型机速度 × 失效率 × 树脂机失效率 上做网格搜索。

    == 为什么要搜，而不是手调 ==
    两个条件在互相拉扯：
      · 「三家都要有冠军」要求三家数值彼此靠近（谁也别全面压制）；
      · 「每家都要领先 ≥15%」要求彼此拉得开。
    贴得越近，越大可能两家都拿冠军但谁都不领先；拉得越开，越快出现一家通吃。
    这不是能靠"调一调"解决的，得把可行域扫出来看它是不是空的。
    """
    intro = PRINTERS[0]
    resin = PRINTERS[2]
    found = []
    for mid_speed in (1.10, 1.15, 1.20, 1.25, 1.30, 1.40):
        for mid_fail in (1.50, 2.00, 2.50, 3.00, 3.50, 4.00):
            for res_fail in (0.30, 0.60, 1.00):
                prs = [
                    {"id": "p1_benchtop", "name": "入门机",
                     "speed": intro["speed"], "fail": intro["fail"]},
                    {"id": "p2_midrange", "name": "中型机",
                     "speed": mid_speed, "fail": mid_fail},
                    {"id": "p3_resin", "name": "树脂机",
                     "speed": resin["speed"], "fail": res_fail},
                ]
                vals = evaluate(prs, tiers, orders, base_fail, loss)
                champs, _ = championships(prs, tiers, orders, vals)
                if any(not champs[p["id"]] for p in prs):
                    continue
                best = best_margin(prs, tiers, orders, base_fail, loss)
                worst = min(best.values())
                found.append((worst, mid_speed, mid_fail, res_fail, best))

    print(f"网格搜索（口径 {loss}，要求三家都有冠军且有领先 ≥{min_margin:.0%}）")
    print(f"  可行解 {len(found)} 个")
    if not found:
        print("  ⚠ 可行域为空：在 中型 speed∈[1.1,1.4] / fail∈[1.5,4.0]，"
              f"树脂 fail∈{{0.3,0.6,1.0}} 内没有满足条件的组合")
        return
    found.sort(reverse=True)
    print(f"  {'最弱那家的领先':>14}{'中型speed':>10}{'中型fail':>9}"
          f"{'树脂fail':>9}   各家最好领先")
    for worst, ms, mf, rf, best in found[:10]:
        detail = "  ".join(f"{k.split('_')[1]}:{v:.2f}" for k, v in best.items())
        print(f"  {worst:>14.3f}{ms:>10.2f}{mf:>9.2f}{rf:>9.2f}   {detail}")


def load_printers() -> list:
    """读机型表（S1 起三行）。**以表为唯一真源**，不再在本文件里写死候选值。"""
    rows = load_json(ROOT / "data" / "printers.json").get("printers", [])
    if not rows:
        raise SystemExit("[niche] data/printers.json 里没有打印机")
    out = []
    for r in rows:
        out.append({
            "id": str(r["id"]),
            "name": str(r.get("display_name", r["id"])),
            "speed": float(r.get("base_speed", 1.0)),
            "fail": float(r["base_fail_rate"]),
            "tags": [str(t) for t in r.get("tags", [])],
        })
    return out


def verify(base_fail_unused, tiers, orders, min_margin: float) -> int:
    """S1 门禁：**每台机都必须有一个组合，让它的期望收益领先第二名 ≥ min_margin**。

    == 为什么必须是「每台机」而不是「有一台机」 ==
    "至少有台机器能用"是废话——永远成立。要说"机型差异可感"，
    就得证明**三种机型各自都有不可替代的场合**；否则它们只是同一台机器的三个皮肤。

    == 口径 ==
    对每个「档位 × 订单」组合，算出每台机的期望收益/小时，取第一名，
    再对每台机找出它**最好的那个组合**的领先幅度。
    每台机都要有一个组合让它领先 ≥ min_margin，才判 PASS。
    """
    printers = load_printers()

    print(f"S1 机型分工门禁（要求每台机都领先 ≥ {min_margin:.0%}）")
    print(f"{'机型':<10}{'速度':>6}{'失效率':>9}  标签")
    for p in printers:
        print(f"{p['name']:<10}{p['speed']:>6.2f}{p['fail']:>9.4f}  {','.join(p['tags'])}")
    print()

    # 每个组合：谁能拿满价、谁被压价
    best = {p["id"]: 0.0 for p in printers}
    best_combo = {p["id"]: "" for p in printers}
    rows = []
    for ti, od in itertools.product(tiers, orders):
        vals = {}
        for p in printers:
            hours = job_hours(p["speed"], ti["speed"])
            p_done = completion(p["fail"] * ti["failure"], hours)
            eh = expected_hours(hours, p_done)
            ok = all(t in p["tags"] for t in od["required_tags"])
            ratio = 1.0 if ok else OFF_SPEC
            net = payoff(od, eh, ratio) - extra_cost(p_done, "filament")
            vals[p["id"]] = net / max(eh, 1e-9)
        ranked = sorted(vals.items(), key=lambda kv: kv[1], reverse=True)
        top, second = ranked[0], ranked[1]
        margin = top[1] / second[1] if second[1] > 0 else float("inf")
        if margin > best[top[0]]:
            best[top[0]] = margin
            best_combo[top[0]] = f"{ti['id']}/{od['id']}"
        rows.append((ti["id"], od["id"], od["required_tags"], top[0], margin))

    for t, o, req, who, m in rows:
        need = f" [需 {','.join(req)}]" if req else ""
        flag = "OK " if m >= 1.0 + min_margin else "   "
        print(f"  {flag}{t:<9}/{o:<16} 最优={who:<12} 领先 {m:.3f}×{need}")
    print()

    ok_all = True
    for p in printers:
        m = best[p["id"]]
        good = m >= 1.0 + min_margin
        ok_all = ok_all and good
        print(f"  {'✓' if good else '✗'} {p['name']:<10} 最好组合 {best_combo[p['id']] or '（无）':<24} "
              f"领先 {m:.3f}×  {'OK' if good else 'FAIL'}")
    print()
    print(f"结论：{'OK' if ok_all else 'FAIL'}（{sum(1 for p in printers if best[p['id']] >= 1.0 + min_margin)}/{len(printers)} 台机有专属场合）")
    return 0 if ok_all else 1


def sweep_medium(tiers, orders, min_margin: float) -> None:
    """扫中型机速度，看**入门机什么时候还能赢**。

    == 为什么要扫这个 ==
    中型机速度一提高，整单时长就缩短，于是它对应的 base_fail_rate 必须
    *降低*才守得住 83.5%（f = -ln(0.835)/时长）。结果是：**中型机又快又不脆**。
    按 83.5% 判据反解的机型，"快"几乎是纯粹的收益，失效率那点代价抵不回来。
    所以先把这个关系量化出来，再决定中型机的速度能不能高于 1.0。
    """
    import math
    orders_no_spec = [o for o in orders if not o["required_tags"]]
    print("中型机速度 → 它守住 83.5% 所需的失效率 → 是否全面压制入门机")
    print(f"  {'speed':>6}{'整单h':>8}{'所需失效':>10}{'中型冠军':>9}{'入门冠军':>9}")
    for sp in (1.00, 1.05, 1.10, 1.15, 1.20, 1.30):
        h = MODEL_H / sp
        rate = -math.log(0.835) / h
        mid = {"id": "p2_midrange", "name": "中型机", "speed": sp,
               "fail": rate, "tags": ["fdm"]}
        intro = {"id": "p1_benchtop", "name": "入门机", "speed": 1.0,
                 "fail": -math.log(0.835) / MODEL_H, "tags": ["fdm"]}
        prs = [intro, mid]
        vals = evaluate(prs, tiers, orders_no_spec, rate, "filament")
        champs, _ = championships(prs, tiers, orders_no_spec, vals)
        print(f"  {sp:>6.2f}{h:>8.2f}{rate:>10.4f}"
              f"{len(champs['p2_midrange']):>9}{len(champs['p1_benchtop']):>9}")
    print("  （组合数 = 档位 × 无工艺要求的订单）")


def main() -> int:
    ap = argparse.ArgumentParser(description="S1 机型分工探索")
    ap.add_argument("--loss", default="time", choices=["time", "filament", "scrap"],
                    help="失败的价格化口径（默认 time = 现状）")
    ap.add_argument("--min-margin", type=float, default=0.15,
                    help="每个机型至少要在某个组合上领先第二名多少（ROADMAP 要求 0.15）")
    ap.add_argument("--json", action="store_true")
    ap.add_argument("--candidate", action="store_true",
                    help="用 CANDIDATE（扫描出的三机型配置）而非 ROADMAP 第一版数值")
    ap.add_argument("--sweep", action="store_true",
                    help="扫速度 × 失效率，看冠军分布如何变化")
    ap.add_argument("--search", action="store_true",
                    help="网格搜索三家都分担且有领先的可行域")
    ap.add_argument("--verify", action="store_true",
                    help="S1 门禁：读 data/printers.json 真实数据判定分工是否成立")
    ap.add_argument("--sweep-medium", action="store_true",
                    help="扫中型机速度，看入门机何时还能赢")
    args = ap.parse_args()

    bal = load_json(BALANCE_PATH)
    # S0 起机型基础失效率在 printers.json 的首行；这里只取它作为基准倍率 1.0
    printers_json = load_json(ROOT / "data" / "printers.json")["printers"]
    base_fail = float(printers_json[0]["base_fail_rate"])
    tiers = [{"id": t["id"], "speed": float(t["speed"]), "failure": float(t["failure"])}
             for t in bal["speed_tiers"]]
    orders = parse_orders(ORDERS_PATH)

    if args.verify:
        return verify(None, tiers, orders, args.min_margin)

    if args.sweep_medium:
        sweep_medium(tiers, orders, args.min_margin)
        return 0

    values = evaluate(PRINTERS, tiers, orders, base_fail, args.loss)
    champs, detail = championships(PRINTERS, tiers, orders, values)

    if args.sweep:
        for loss in ("time", "filament"):
            sweep(base_fail, tiers, orders, loss)
            print()
        return 0

    if args.search:
        for loss in ("time", "filament"):
            search(base_fail, tiers, orders, loss, args.min_margin)
            print()
        return 0

    if args.candidate:
        values = evaluate(CANDIDATE, tiers, orders, base_fail, args.loss)
        champs, detail = championships(CANDIDATE, tiers, orders, values)
    printers = CANDIDATE if args.candidate else PRINTERS

    if args.json:
        print(json.dumps({
            "loss": args.loss,
            "printers": printers,
            "champions": {k: [list(x) for x in v] for k, v in champs.items()},
            "detail": [{"combo": list(c), "best": b, "margin": m}
                       for c, b, m in detail],
        }, ensure_ascii=False, indent=2))
        return 0

    print(f"失败代价口径 = {args.loss}（每件额外成本 = (1/p-1) × 单价）")
    print(f"订单：{' / '.join(o['display_name'] for o in orders)}")
    print(f"{'机型':<8}{'速度':>6}{'失效率×':>8}  冠军组合")
    for p in printers:
        got = champs[p["id"]]
        print(f"{p['name']:<8}{p['speed']:>6.2f}{p['fail']:>8.2f}  "
              f"{len(got)} 个: {', '.join(f'{t}/{o}' for t, o in got) or '（无）'}")
    print()
    for (t, o), best, margin in detail:
        flag = "OK " if margin >= 1.0 + args.min_margin else "弱 "
        print(f"  {flag}{t:<9}/{o:<16} 最优={best:<10} 领先 {margin:.3f}×")
    print()
    missing = [p["name"] for p in printers if not champs[p["id"]]]
    weak = [p["name"] for p in printers
            if not any(m >= 1.0 + args.min_margin
                       for c, b, m in detail if b == p["id"])]
    print(f"没有冠军的机型：{missing or '无'}")
    print(f"有冠军但领先不足 {args.min_margin:.0%} 的机型：{weak or '无'}")
    ok = not missing and not weak
    print(f"总判定：{'PASS' if ok else 'FAIL'}")
    return 0 if ok else 1


if __name__ == "__main__":
    raise SystemExit(main())
