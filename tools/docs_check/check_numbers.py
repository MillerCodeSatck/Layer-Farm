"""文档与代码数值一致性校验。

GDD 里写的每个玩法数字，都必须在源码里有出处且完全相同。
目的：防止"文档写着 3.5h，代码改成 3.0h 却没人发现"这类漂移。

用法（从仓库根目录）：
    python tools/docs_check/check_numbers.py

SPDX-License-Identifier: GPL-3.0-or-later
"""
import json
import pathlib
import re
import sys

# 允许从仓库根目录调用；脚本所在目录是 tools/docs_check/
root = pathlib.Path(__file__).resolve().parents[2]
gdd = (root / "docs" / "GDD.md").read_text(encoding="utf-8")
order = (root / "src/core/order_def.gd").read_text(encoding="utf-8")
action = (root / "src/core/print_failure_action.gd").read_text(encoding="utf-8")
settle = (root / "src/core/order_settlement.gd").read_text(encoding="utf-8")

# 平衡数值的真源（GDD §13.2）。档位与基础失败率**不再**从 .gd / .tres 里抄，
# 因为它们已经不在那里了——继续从源码读，这脚本会永远报 FAIL，
# 然后有人会去"修"源码，把副本又写回去。文档检查必须跟着真源走。
balance = json.loads((root / "data/balance/balance_p1.json").read_text(encoding="utf-8"))
tiers_by_id = {t["id"]: t for t in balance["speed_tiers"]}

# S0 / G8：机型数值搬到了 data/printers.json 的**表**里。
# 取第一行的 base_fail_rate（与游戏侧 `Balance.printer_base_fail_rate()` 默认
# 无 id 时的行为一致）。这里刻意只取第一行而不是"所有行的平均值"——
# GDD §10.1 的 0.06 基准讲的就是入门机，S1 加机型时其余机型的失效率
# 各有各的判据，不能拉平。
printers = json.loads((root / "data/printers.json").read_text(encoding="utf-8"))["printers"]
base_fail_rate = printers[0]["base_fail_rate"]

checks = []


def src_value(text: str, pattern: str, label: str) -> str:
    m = re.search(pattern, text)
    if not m:
        checks.append((label, False, "源码中找不到"))
        return ""
    return m.group(1)


# --- 订单参数：GDD 表 vs order_def.gd ---
def check_order(gdd_row: str, gd_key: str, field: str, label: str) -> None:
    global checks
    src = src_value(order, rf"{gd_key}\.{field}\s*=\s*([\d.]+)", f"{label} 源码")
    gdd_ok = gdd_row in gdd
    src_ok = bool(src)
    match = bool(src) and src in gdd
    checks.append((label, gdd_ok and src_ok and match,
                   f"GDD行存在={gdd_ok} 源码值={src or '?'} 值出现在GDD={match}"))


check_order("| 散客 trade | 4.0h | 180 | 60 | 10%/h |", "trade", "deadline_h", "散客时限")
checks.append(("散客报酬", "trade.reward_base = 180" in order and "| 180 |" in gdd, ""))
checks.append(("散客违约金", "trade.penalty = 60" in order and "| 60 |" in gdd, ""))
checks.append(("散客早鸟", "trade.early_bonus_per_hour = 0.10" in order and "10%/h" in gdd, ""))

checks.append(("企业时限 3.5", "ent.deadline_h = 3.5" in order and "| 企业 enterprise | 3.5h" in gdd, ""))
checks.append(("企业报酬 300", "ent.reward_base = 300" in order and "| 300 |" in gdd, ""))
checks.append(("企业违约金 150", "ent.penalty = 150" in order and "| 150 |" in gdd, ""))
checks.append(("企业早鸟 15%", "ent.early_bonus_per_hour = 0.15" in order and "15%/h" in gdd, ""))

checks.append(("展会时限 2.0", "expo.deadline_h = 2.0" in order and "| 展会 expo | 2.0h" in gdd, ""))
checks.append(("展会报酬 520", "expo.reward_base = 520" in order and "| 520 |" in gdd, ""))
checks.append(("展会违约金 260", "expo.penalty = 260" in order and "| 260 |" in gdd, ""))
checks.append(("展会早鸟 20%", "expo.early_bonus_per_hour = 0.20" in order and "20%/h" in gdd, ""))

# --- 三档速度（读单一真源，GDD §13.2）---
def check_tier(tier_id: str, speed: float, failure: float, gdd_frag: str, label: str) -> None:
    t = tiers_by_id.get(tier_id, {})
    ok_src = abs(float(t.get("speed", -1)) - speed) < 1e-9 \
        and abs(float(t.get("failure", -1)) - failure) < 1e-9
    checks.append((label, ok_src and gdd_frag in gdd,
                   f"真源 {t.get('speed')}/{t.get('failure')} GDD含该行为={gdd_frag in gdd}"))


check_tier("overdrive", 1.8, 3.5, "| 过载 | 1.8× | ×3.5", "过载 1.8x/3.5x")
check_tier("silent", 0.8, 0.6, "| 静默 | 0.8×（但降低磨损） | ×0.6", "静默 0.8x/0.6x")

# --- 基础失败率（读单一真源）---
# 不再是硬编码 0.06：2026-12-20 每层秒数搬到机型表后，基线组合（入门机 × 龙形摆件）
# 的整单时长 = 180 层 × 40s / 1.0 = 2.0h，于是 base_fail_rate 重解为 -ln(0.835)/2.0
# = 0.0902 才让基线标准档仍是 83.5%。这里断言「真源的值与 GDD 里写的串一致」，
# 数值本身改了就改 GDD 的那句，而不是改这里的魔数。
_fr_str = f"{float(base_fail_rate):.4f}".rstrip("0")
checks.append((f"基础失败率 {_fr_str}",
               f"{base_fail_rate}/h" in gdd or f"{float(base_fail_rate):g}/h" in gdd,
               f"真源 {base_fail_rate}"))

# --- 四选一参数 ---
for label, const, gdd_frag in [
    ("维修扣款 40", "REPAIR_MONEY := -40", "| 维修 | −40 |"),
    ("维修保留 60%", "REPAIR_KEEP := 0.60", "60%"),
    ("换喷嘴扣款 120", "NOZZLE_MONEY := -120", "| 换喷嘴 | −120 |"),
    ("换喷嘴倍率 0.70", "NOZZLE_FAIL_MULT := 0.70", "×0.70"),
    ("调参成功 0.60", "TUNE_SUCCESS_FAIL_MULT := 0.60", "×0.60"),
    ("调参失败 1.20", "TUNE_FAIL_FAIL_MULT := 1.20", "×1.20"),
    ("弃单扣款 80", "ABANDON_MONEY := -80", "| 弃单 | −80 |"),
]:
    checks.append((label, const in action and gdd_frag in gdd, ""))

# --- 结算比例 35% ---
checks.append(("超时 35%", "order.reward_base * 0.35" in settle and "35%" in gdd, ""))

# --- 输出 ---
bad = 0
for label, ok, detail in checks:
    mark = "OK  " if ok else "FAIL"
    if not ok:
        bad += 1
    print(f"  [{mark}] {label}" + (f"  ({detail})" if detail and not ok else ""))

print()
if bad:
    print(f"{bad} 项不一致")
    sys.exit(1)
print(f"全部 {len(checks)} 项文档与代码一致")
