# SPDX-License-Identifier: GPL-3.0-or-later
## 改造模组定义（S2 / GDD §5.1）。对应 data/mods.json 的单条记录。
##
## == 为什么必须有协同 / 冲突 ==
## GDD §5.1 的原话是「调校一台属于自己的机器」。若每个模组只是「失效率 ×0.9」，
## 那它就退化成纯数值升级——六个模组里挑数值最大的那个，选谁都是在做加法，
## 决策是假的。**协同对**（一起装更划算）与**冲突对**（一起装反而更差）
## 才是让"选哪些"有意义的东西。`--verify-mod-synergy` 就是来钉这一条的。
##
## == 数值真源 ==
## 与 `ModelDef` / `PrinterDef` 同构：**真源是 data/mods.json**，本类只是读它的
## 一个静态门面（`by_id` / `all`），不存第二份数字。
##
## 纯逻辑，不引用 UI，可独立单测（GDD §7.1）。
class_name ModDef
extends RefCounted

## == 协同 / 冲突的乘数（唯一实现在这里）==
##
## 单装的效果 = `fail_mult`（越小越好）。
## 一对模组同时装时再乘一次：协同 → `SYNERGY_BONUS`（<1，更好）；冲突 →
## `CONFLICT_PENALTY`（>1，更差）。
##
## 「收益」的口径用**失效率下降量**：收益 = 1 − fail_mult。
## 判据是（`--verify-mod-synergy` 两条）：
##   协同对：组合收益 > 单装之和   （1 − A×B×bonus > (1−A) + (1−B)）
##   冲突对：组合收益 < 任一单装   （1 − A×B×penalty < min(1−A, 1−B)）
##
## ⚠ 这两个数不能随手取：`bonus = 0.90` 时协同对（0.88 × 0.97 × 0.90 = 0.768）
## 的收益 = 0.232 > 0.12 + 0.03 = 0.15 ✓；`penalty = 1.15` 时
## 冲突对（0.88 × 1.08 × 1.15 = 0.901）的收益 = 0.099 < 任一单装（0.12 / 0.08）✓。
## 改 `data/mods.json` 的 fail_mult 之后要跑 `--verify-mod-synergy` 复算。
const SYNERGY_BONUS := 0.90
const CONFLICT_PENALTY := 1.15


var id: StringName = &""
var display_name: String = ""
## 占这台机几个槽（上限 = 机型 .tres 的 slot_count）
var slot_cost: int = 1
## 单装时本机失效率乘数（<1 更好；1.0 = 无效果）
var fail_mult: float = 1.0
var price: int = 0
## 协同 / 冲突的模组 id（空字符串 = 没有）。**必须互相指向才算一对**。
var synergy: StringName = &""
var conflict: StringName = &""
var effect_text: String = ""
## 一句话说明它改变了什么决策（GDD §8.2 闸门：每件商品必须回答这条）
var decision_change: String = ""


## 全部模组（data/mods.json 的 mods 数组，转成 ModDef）。
## 读不到表时返回空数组 —— 调用方（Shop 的模组商品 / 门禁）要判空。
static func all() -> Array[ModDef]:
	var out: Array[ModDef] = []
	for row in Balance.mods():
		out.append(_from_row(row))
	return out


static func by_id(mod_id: StringName) -> ModDef:
	for m in all():
		if m.id == mod_id:
			return m
	return null


static func _from_row(row: Dictionary) -> ModDef:
	var m := ModDef.new()
	m.id = StringName(String(row.get("id", "")))
	m.display_name = String(row.get("display_name", ""))
	m.slot_cost = maxi(1, int(row.get("slot_cost", 1)))
	m.fail_mult = float(row.get("fail_mult", 1.0))
	m.price = int(row.get("price", 0))
	m.synergy = StringName(String(row.get("synergy", "")))
	m.conflict = StringName(String(row.get("conflict", "")))
	m.effect_text = String(row.get("effect_text", ""))
	m.decision_change = String(row.get("decision_change", ""))
	return m


## 这组已装模组里，是否存在**单向或双向**的协同/冲突关系。
##
## 判定口径：只看 `synergy` / `conflict` 字段的**互相指向**——
## A.synergy == B.id **且** B.synergy == A.id 才算一对。
## 单向声明只是一个"愿望"，不是已经成立的关系；若按单向算，
## 会出现「装了 A 就自动变强，但 B 还没装」这种说不清的状态。
static func has_pair(ids: Array, field: String) -> bool:
	# field: "synergy" 或 "conflict"
	for i in ids.size():
		for j in range(i + 1, ids.size()):
			var a := by_id(StringName(str(ids[i])))
			var b := by_id(StringName(str(ids[j])))
			if a == null or b == null:
				continue
			var a_to_b := (a.synergy == b.id) if field == "synergy" else (a.conflict == b.id)
			var b_to_a := (b.synergy == a.id) if field == "synergy" else (b.conflict == a.id)
			if a_to_b and b_to_a:
				return true
	return false


## 一台机**装着这些模组**时的失效率乘数（唯一实现）。
##
## == 为什么是"一个函数算总账"而不是每个模组自己乘 ==
## 协同/冲突是**组合**的性质：单看一个模组不知道它会不会触发协同。
## 若每个模组装上时各自 `multiply_fail_rate(fail_mult)`，协同就没地方乘了；
## 再在外面补一次，就又变成两处各算一半——改一处忘一处不会有任何报错。
## 所以：**唯一出口是这里**，`ProductionLine.mod_fail_multiplier()` 只是转发。
##
## `ids` 的顺序不影响结果（乘法可交换）。
static func oracle_multiplier(ids: Array) -> float:
	var mult := 1.0
	for raw in ids:
		var m := by_id(StringName(str(raw)))
		if m == null:
			continue  # 表里没这个 id：跳过（不报错，由门禁抓表的问题）
		mult *= m.fail_mult
	# 先协同后冲突：冲突要能抵消协同的收益，否则一个冲突对等于没做。
	if has_pair(ids, "synergy"):
		mult *= SYNERGY_BONUS
	if has_pair(ids, "conflict"):
		mult *= CONFLICT_PENALTY
	return mult


## 这组模组的**收益**（失效率下降量，= 1 − 乘数）。门禁与 UI 共用这个口径。
static func benefit(ids: Array) -> float:
	return 1.0 - oracle_multiplier(ids)


## 占用的槽位数合计（`Shop` 的槽位校验用）。
static func slots_used(ids: Array) -> int:
	var n := 0
	for raw in ids:
		var m := by_id(StringName(str(raw)))
		if m == null:
			continue
		n += m.slot_cost
	return n
