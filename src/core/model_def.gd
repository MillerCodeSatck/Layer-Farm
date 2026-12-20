# SPDX-License-Identifier: GPL-3.0-or-later
## 打印物（模型）定义（GDD §6.1）。对应 data/models.json 的单条记录。
##
## == S0：数值字段改为属性投影（G9）==
## `layers` 决定「要做多少层」（模型属性）；每层秒数住在 `data/printers.json`
## （机型属性）—— 时长 = layers × 机型 seconds_per_layer / base_speed。
## 模拟器读不到 .tres，所以真源是 `data/models.json` 里本模型那一行。
##
## ⚠ 2026-12-20：`seconds_per_layer` 已从本类**移除**（它从来不是模型属性）。
## 要用它请 `Balance.printer_seconds_per_layer(printer_id)`。
##
## 原先这三个字段是 `@export` 的**独立存储**，值与 JSON 各存一份，靠
## `--verify-balance-parity` 比对"两边是否相等"。S0 把它们改成投影之后，
## ".tres 里写了没用"这个问题**从结构上消失**了——因为已经没有第二份存储。
##
## 演出字段（area_curve / supports_from/to / material_kg）**仍是真源在本文件**：
## 模拟器不需要它们，游戏每帧要读，放 JSON 反而多一次解析。
class_name ModelDef
extends Resource

@export var id: StringName = &""
@export var display_name: String = ""
## 逐层半径占底板半宽的比例（layer 0 → 顶层）。必须单调收窄，否则中间进度像"球"。
@export var area_curve: PackedFloat32Array = PackedFloat32Array()
## 支撑结构的层区间（归一化 0..1）
@export var supports_from: float = 0.18
@export var supports_to: float = 0.86
@export var material_kg: float = 0.21

## 打印层数（决定演出长度）。**按本模型的 id 读单一真源。**
var layers: int:
	get:
		return Balance.model_layers(id)

## 后处理难度 1-5（S4 按它折算合格率）
var supports_removal: int:
	get:
		return Balance.model_supports_removal(id)


## 按 id 从模型表造一个（S0 起读模型的唯一入口）。
##
## 与 `PrinterDef.from_table` 同构：表提供数值，.tres 提供演出。
##
## == 文件名约定为什么不直接用 id ==
## id 是 `p1_dragon_figurine`，而文件叫 `model_p1.tres`——`p1` 是**原型期代号**，
## 不是 id 的前缀。第一版按 `model_<id>.tres` 拼路径，结果是"永远找不到文件"，
## 而症状只是 `area_curve` 为空、模型渲染成默认形状，**不会报任何错**。
## 现在按 id 里的原型段拼（`p1_xxx` → `model_p1.tres`），并支持
## `model_<id>.tres` 作为优先匹配（S5 给每个模型各配一个 .tres 时用得上）。
static func from_table(model_id: StringName) -> ModelDef:
	var row := Balance.by_model(model_id)
	var out := ModelDef.new()
	out.id = StringName(String(row.get("id", "")))
	out.display_name = String(row.get("display_name", ""))
	for path in tres_candidates(out.id):
		if ResourceLoader.exists(path):
			var res := load(path)
			if res is ModelDef and res != out:
				var src := res as ModelDef
				out.area_curve = src.area_curve
				out.supports_from = src.supports_from
				out.supports_to = src.supports_to
				out.material_kg = src.material_kg
			break
	return out


## .tres 的候选路径，按优先级排列。
##
## ① `model_<完整 id>.tres`：S5 起每个模型一个文件的形态
## ② `model_<原型段>.tres`：原型期共用一个文件的形态（`p1_dragon_figurine` → `model_p1`）
##
## 公开（不带下划线）是因为门禁 `--verify-balance-parity` 也要按同一套规则
## 找文件。门禁若自己再拼一遍路径，就会出现"实际加载 A、检查 B"——
## 这个 bug 在本片真实发生过一次。
static func tres_candidates(res_id: StringName) -> Array[String]:
	var out: Array[String] = []
	var full := String(res_id)
	if not full.is_empty():
		out.append("res://data/prototype/model_%s.tres" % full)
	# 原型段 = 第一个下划线之前的部分（p1 / p2 …）
	var proto := full.get_slice("_", 0)
	if not proto.is_empty() and proto != full:
		out.append("res://data/prototype/model_%s.tres" % proto)
	return out
