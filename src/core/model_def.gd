# SPDX-License-Identifier: GPL-3.0-or-later
## 打印物（模型）定义（GDD §6.1）。原型 P1 只需要"长得像什么"的参数。
class_name ModelDef
extends Resource

@export var id: StringName = &""
@export var display_name: String = ""
## 打印层数（决定演出长度）
@export var layers: int = 180
## 每层游戏秒数（标准档 1.0×）。60 = 1 游戏秒代表 1 分钟农场时间。
@export var seconds_per_layer: float = 60.0
## 逐层半径占底板半宽的比例（layer 0 → 顶层）。必须单调收窄，否则中间进度像"球"。
@export var area_curve: PackedFloat32Array = PackedFloat32Array()
## 支撑结构的层区间（归一化 0..1）
@export var supports_from: float = 0.18
@export var supports_to: float = 0.86
@export var material_kg: float = 0.21
## 后处理难度 1-5
@export var supports_removal: int = 3
