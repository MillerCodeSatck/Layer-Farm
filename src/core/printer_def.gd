# SPDX-License-Identifier: GPL-3.0-or-later
## 打印机定义（GDD §6.1）。对应 data/printers.json 的单条记录。
##
## 做成 Resource 而不是裸 JSON，是为了在编辑器里可视化编辑、并让 .tres 可被
## 强类型加载。原型期字段保持与正式数据同构，迁移时只换加载器。
##
## == base_fail_rate 是属性投影（G3）==
## `base_fail_rate` 同时也是平衡数值：Python 模拟器按它算 83.5% 判据。
## 但 .tres 只有 Godot 能读，模拟器读不到——所以**真源是
## `data/balance/balance_p1.json` 的 `printer.base_fail_rate`**。
##
## 这里不声明自己的 `@export base_fail_rate`：两个可编辑字段放同一个数字，
## 迟早一个改了另一个没改，而且从 .tres 上根本看不出哪个在生效。
## 同理 `.tres` 里那行 `base_fail_rate = 0.06` 也已经删掉——
## 它留在那里只会让改它的人以为改到了东西。
class_name PrinterDef
extends Resource

@export var id: StringName = &""
@export var display_name: String = ""
## 相对速度：1.0 为标准档基准
@export var base_speed: float = 1.0
## 每小时基础失败概率（标准档）。**读单一真源，不可在 .tres 里改。**
var base_fail_rate: float:
	get:
		return Balance.printer_base_fail_rate()
@export var nozzle_cost: int = 40
@export var nozzle_life_h: float = 320.0
@export var slot_count: int = 2
@export var price: int = 1200
@export var tags: PackedStringArray = PackedStringArray()
