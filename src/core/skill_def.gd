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
