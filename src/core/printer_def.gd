# SPDX-License-Identifier: GPL-3.0-or-later
## 打印机定义（GDD §6.1）。对应 data/printers.json 的单条记录。
##
## 做成 Resource 而不是裸 JSON，是为了在编辑器里可视化编辑、并让 .tres 可被
## 强类型加载。原型期字段保持与正式数据同构，迁移时只换加载器。
class_name PrinterDef
extends Resource

@export var id: StringName = &""
@export var display_name: String = ""
## 相对速度：1.0 为标准档基准
@export var base_speed: float = 1.0
## 每小时基础失败概率（标准档）
@export var base_fail_rate: float = 0.06
@export var nozzle_cost: int = 40
@export var nozzle_life_h: float = 320.0
@export var slot_count: int = 2
@export var price: int = 1200
@export var tags: PackedStringArray = PackedStringArray()
