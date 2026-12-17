# SPDX-License-Identifier: GPL-3.0-or-later
## 技能树定义（S3 / GDD §5.2）。对应 data/skills.json 的单条记录。
##
## == 为什么技能效果必须作用域化 ==
## ROADMAP S3 原文的三句话（高壁垒订单报酬 + / 早鸟奖励 + / 后台产线速度 +）
## 若直译成**全局乘数**，三条路径的 argmax 会完全相同
## （都是 p2_midrange/p1_nunchaku/overdrive）——`--verify-skill-paths` 于是永远红，
## 切片的核心假设（三条路径有意义取舍）不成立。
## 所以 `effect` 带作用域：`tag`（只对 required_tags 含该 tag 的模型生效）与
## `printer`（只对这台机型生效）。门禁的收益矩阵就是这么算的。
##
## == 数值真源 ==
## 与 `ModDef` / `ModelDef` 同构：**真源是 data/skills.json**，本类只是读它的
## 一个静态门面（`all` / `by_id` / `by_path`），不存第二份数字。
##
## 纯逻辑，不引用 UI，可独立单测（GDD §7.1）。
class_name SkillDef
extends RefCounted

## 三条路径（GDD §5.2 / GDD §6.1 skills.json 的 `path` 枚举）。
const PATHS: Array[StringName] = [&"artisan", &"merchant", &"automation"]


var id: StringName = &""
var path: StringName = &""
var display_name: String = ""
## 技能点成本
var cost: int = 1
## 前置技能 id 数组（空 = 无前置）
var requires: Array[StringName] = []
## 作用域化效果（见类头「为什么技能效果必须作用域化」）：
##   tag        只对 required_tags 含该 tag 的模型生效（空 = 全部）
##   printer    只对这台机型生效（空 = 全部）
##   reward_mult / early_mult / fail_mult / value_mult
var effect: Dictionary = {}
var effect_text: String = ""
var decision_change: String = ""


## 全部技能（data/skills.json 的 skills 数组，转成 SkillDef）。
## 读不到表时返回空数组 —— 调用方要判空。
static func all() -> Array[SkillDef]:
	var out: Array[SkillDef] = []
	for row in Balance.skills():
		out.append(_from_row(row))
	return out


static func by_id(skill_id: StringName) -> SkillDef:
	for s in all():
		if s.id == skill_id:
			return s
	return null


## 某条路径上的全部节点（按表里顺序）。
static func by_path(p: StringName) -> Array[SkillDef]:
	var out: Array[SkillDef] = []
	for s in all():
		if s.path == p:
			out.append(s)
	return out


static func _from_row(row: Dictionary) -> SkillDef:
	var s := SkillDef.new()
	s.id = StringName(String(row.get("id", "")))
	s.path = StringName(String(row.get("path", "")))
	s.display_name = String(row.get("display_name", ""))
	s.cost = maxi(1, int(row.get("cost", 1)))
	var req: Variant = row.get("requires", [])
	if req is Array:
		for r in (req as Array):
			s.requires.append(StringName(String(r)))
	var eff: Variant = row.get("effect", {})
	s.effect = (eff as Dictionary).duplicate() if eff is Dictionary else {}
	s.effect_text = String(row.get("effect_text", ""))
	s.decision_change = String(row.get("decision_change", ""))
	return s


## 这条技能是否已满足前置（`unlocked` 是已解锁的 id 列表）。
func requires_met(unlocked: Array) -> bool:
	for r in requires:
		if not unlocked.has(r):
			return false
	return true


## 这条技能的效果能否作用到 (机型, 模型) 上。
## 判据与 `skill_paths_sim.py: apply_path` 一致（**唯一口径**）：
##   tag 非空 → 模型的 required_tags 必须含它；
##   printer 非空 → 机型 id 必须等于它。
func applies_to(model_row: Dictionary, printer_row: Dictionary) -> bool:
	var tag := String(effect.get("tag", ""))
	if not tag.is_empty():
		var tags: Variant = model_row.get("required_tags", [])
		if not (tags is Array):
			return false
		var tag_list: Array = tags
		if not tag_list.has(tag):
			return false
	var pid := String(effect.get("printer", ""))
	if not pid.is_empty() and pid != String(printer_row.get("id", "")):
		return false
	return true


## 一组已解锁技能对 (机型, 模型) 的**累计**效果。
##
## 与 `ModDef.oracle_multiplier` 同一思路：组合的效果只有一个实现，
## 调用方（模拟器 / 门禁 / UI）都走这里，不各自乘一遍。
## `unlocked` 里 `requires` 不满足的节点**不生效**。
static func path_effects(unlocked: Array, model_row: Dictionary,
		printer_row: Dictionary) -> Dictionary:
	var out := {
		"reward_mult": 1.0,
		"early_mult": 1.0,
		"fail_mult": 1.0,
		"value_mult": 1.0,
	}
	var unlocked_ids: Array = []
	for raw in unlocked:
		unlocked_ids.append(StringName(String(raw)))
	for s in all():
		if not unlocked_ids.has(s.id):
			continue
		if not s.requires_met(unlocked_ids):
			continue
		if not s.applies_to(model_row, printer_row):
			continue
		for k in ["reward_mult", "early_mult", "fail_mult", "value_mult"]:
			if s.effect.has(k):
				out[k] = float(out[k]) * float(s.effect[k])
	return out


## 结算侧的两个乘数（**唯一口径**，接进玩法时只有这一处换算）。
##
## 与 `skill_paths_sim.py: payoff()` 对齐：
##   payment_mult = reward_mult * value_mult
##     `value_mult` 在模拟器里乘的是「期望收益/小时」。工时 eh 不变时，
##     乘 v 等价于乘 payoff —— 所以结算侧它就是第二个 reward_mult。
##     （不乘到工时上：那是 S1 的错——快不该靠改时钟来「变快」。）
##   early_mult   只放大**提前奖励**那一段（模拟器里 reward*early*early_mult*early_h）
##
## `fail_mult` 不在这里：它管的是打印失败率，走 `ProductionLine.for_line`。
static func settlement_multipliers(unlocked: Array, model_row: Dictionary,
		printer_row: Dictionary) -> Dictionary:
	var e := path_effects(unlocked, model_row, printer_row)
	var payment_mult := float(e["reward_mult"]) * float(e["value_mult"])
	return {
		"payment_mult": payment_mult,
		"early_mult": float(e["early_mult"]),
		"fail_mult": float(e["fail_mult"]),
	}


## 把一个 `OrderSettlement.Result` 按技能效果调整（**原地改**，返回是否改过）。
##
## == 违约不乘 ==
## 违约金是惩罚，不该被技能放大（放大 = 玩家宁可弃单）。
## 所以只有 `payment > 0` 的结算才乘。
##
## == early_bonus 单独乘 ==
## `Result.early_bonus` 是「已含在 payment 里」的拆分字段（见 OrderSettlement）。
## payment 整体乘 payment_mult，early_bonus 再补乘 early_mult——
## 口径与模拟器 `reward*rm + reward*rm*early*em*(deadline-eh)` 完全一致。
static func apply_to_result(r: OrderSettlement.Result, unlocked: Array,
		model_row: Dictionary, printer_row: Dictionary) -> bool:
	if r == null or r.payment <= 0:
		return false
	var m := settlement_multipliers(unlocked, model_row, printer_row)
	var pm := float(m["payment_mult"])
	var em := float(m["early_mult"])
	if is_equal_approx(pm, 1.0) and is_equal_approx(em, 1.0):
		return false
	var before := r.payment
	var base_before := float(before - r.early_bonus)
	var early_before := float(r.early_bonus)
	var base_after := base_before * pm
	var early_after := early_before * pm * em
	r.payment = int(round(base_after + early_after))
	r.early_bonus = int(round(early_after))
	var note := "（技能：%s）" % _mult_note(pm, em)
	if not is_equal_approx(pm, 1.0):
		note = "（技能：报酬 ×%.2f%s）" % [pm,
			("，提前奖励 ×%.2f" % em) if not is_equal_approx(em, 1.0) else ""]
	elif not is_equal_approx(em, 1.0):
		note = "（技能：提前奖励 ×%.2f）" % em
	r.summary += note
	return true


static func _mult_note(pm: float, em: float) -> String:
	var parts: Array[String] = []
	if not is_equal_approx(pm, 1.0):
		parts.append("报酬 ×%.2f" % pm)
	if not is_equal_approx(em, 1.0):
		parts.append("提前奖励 ×%.2f" % em)
	return "，".join(parts)
