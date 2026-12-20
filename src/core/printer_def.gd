# SPDX-License-Identifier: GPL-3.0-or-later
## 打印机定义（GDD §6.1）。对应 data/printers.json 的单条记录。
##
## 做成 Resource 而不是裸 JSON，是为了在编辑器里可视化编辑、并让 .tres 可被
## 强类型加载。原型期字段保持与正式数据同构，迁移时只换加载器。
##
## == base_fail_rate 是属性投影（G3 → S0）==
## `base_fail_rate` 同时也是平衡数值：Python 模拟器按它算 83.5% 判据。
## 但 .tres 只有 Godot 能读，模拟器读不到——所以**真源是
## `data/printers.json` 里**本机型那一行**的 `base_fail_rate`**。
##
## 这里不声明自己的 `@export base_fail_rate`：两个可编辑字段放同一个数字，
## 迟早一个改了另一个没改，而且从 .tres 上根本看不出哪个在生效。
##
## == S0：投影从「全局一个值」改成「按自己的 id 取一行」==
## G8 指出的问题：`Balance.printer_base_fail_rate()` 无参数，全项目一个值。
## 那时 S1 的 3 种机型只能共用同一个失效率，"差异可感"退化成"谁快谁好"。
## 现在投影带上了 `id`，单一真源不变——只是从"一个数字"变成"一张表，
## 表内每行仍是唯一出处"。
class_name PrinterDef
extends Resource

@export var id: StringName = &""
@export var display_name: String = ""
## 相对速度：1.0 为基准机。**按本机型的 id 读单一真源，不可在 .tres 里改。**
##
## == S1：为什么从 @export 改成投影 ==
## 模拟器（`tools/balance_sim/p1_tier_sim.py`）要算「这台机打一件要多久」，
## 而 Python 读不到 .tres。留在 .tres 里就意味着游戏一份、模拟器一份——
## 那就是 G1 修掉的病，会长回来。现在 `data/printers.json` 是唯一出处。
var base_speed: float:
	get:
		return float(Balance.by_printer(id).get("base_speed", 1.0))
## 每小时基础失败概率（标准档）。**按本机型的 id 读单一真源，不可在 .tres 里改。**
##
## `id` 为空时（数据没填）退回第一号机型，而不是返回 0——
## 0 意味着"永不出错"，那台机就废了，且不会有任何报错。
var base_fail_rate: float:
	get:
		return Balance.printer_base_fail_rate(id)
## 每层游戏秒（2026-12-20 从 models.json 搬到本表）。**按本机型的 id 读单一真源。**
##
## 整单时长 = 模型 layers × 本值 / base_speed —— 「每层打多久」是机型的属性，
## 「要打多少层」才是模型的属性。模拟器同样读 printers.json。
var seconds_per_layer: float:
	get:
		return Balance.printer_seconds_per_layer(id)
@export var nozzle_cost: int = 40
@export var nozzle_life_h: float = 320.0
@export var slot_count: int = 2
@export var price: int = 1200
## 工艺标签（`fine` 之类）。**同样是投影**：订单的 `required_tags` 要逐项比对它，
## 而模拟器算机型分工时也要知道"这台机能不能干这单"。
## 真源在 `data/printers.json`，.tres 里写的那份会被忽略。
var tags: PackedStringArray:
	get:
		var raw: Variant = Balance.by_printer(id).get("tags", [])
		var out := PackedStringArray()
		if raw is Array:
			for t in (raw as Array):
				out.append(String(t))
		return out


## 按 id 从机型表造一个（S0 起新机型的正规入口）。
##
## == 为什么不全靠 .tres ==
## 机型表里已经有 id / display_name / base_fail_rate；.tres 只提供
## 演出与经营字段。造一台机需要两者合并，而"合并规则"必须只写一处——
## 否则 S1 加第二台机时，商店一处、读档一处、测试一处，三处各拼各的。
##
## 表里找不到这个 id 时 `by_printer` 会告警并退回第一行；这里再核对一次
## 取回的 id 是否真的是要的那个，不是就**只保留演出字段、数值用表的第一行**，
## 并把 id 改回表的真实值——避免"叫 B 的机器卖着 A 的数值"。
static func from_table(printer_id: StringName) -> PrinterDef:
	var row := Balance.by_printer(printer_id)
	var out := PrinterDef.new()
	out.id = StringName(String(row.get("id", "")))
	out.display_name = String(row.get("display_name", ""))
	for path in tres_candidates(out.id):
		if ResourceLoader.exists(path):
			var res := load(path)
			if res is PrinterDef and res != out:
				var src := res as PrinterDef
				# ⚠ 只抄演出 / 经营字段。base_speed / base_fail_rate / tags
				# 是属性投影（S1），往只读属性上写值要么编译期报错、要么
				# 写进去又被下次读取覆盖——两种都很隐蔽。
				# 数值一律以 data/printers.json 为准。
				out.nozzle_cost = src.nozzle_cost
				out.nozzle_life_h = src.nozzle_life_h
				out.slot_count = src.slot_count
				out.price = src.price
				# 展示名以表为准：表是唯一真源，.tres 里的 display_name 只是副本
				break
	return out


# .tres 的候选路径，与 `ModelDef._tres_candidates` 同一套规则。
##
## ① `printer_<完整 id>.tres`（S1 起每种机型一个文件）
## ② `printer_<原型段>.tres`（原型期共用 `printer_p1.tres`）
static func tres_candidates(res_id: StringName) -> Array[String]:
	var out: Array[String] = []
	var full := String(res_id)
	if not full.is_empty():
		out.append("res://data/prototype/printer_%s.tres" % full)
	var proto := full.get_slice("_", 0)
	if not proto.is_empty() and proto != full:
		out.append("res://data/prototype/printer_%s.tres" % proto)
	return out
