# SPDX-License-Identifier: GPL-3.0-or-later
## 产线面板：4 台打印机并排，每台两行（机器剩余 / 订单还要多久）。
##
## == 为什么从"一个状态栏"改成"四列面板" ==
## P6 之前全场只有一台机，一行状态栏就够。买了第二台之后，
## 旧界面只在末尾写"产线 N 条"——玩家知道有几台，但**不知道其他几台在干嘛**。
## 那等于多买机器的人只能看主机的进度，产能翻倍在画面上不可见。
##
## 设计稿：
##   打印机1还剩 --h   打印机2还剩 --h   打印机3还剩 --h   打印机4还剩 --h
##   【订单类型】还需 --h 【订单类型】还需 --h 【订单类型】还需 --h 【订单类型】还需 --h
##   还剩耗材--卷   还有--￥
##
## 只读 FarmRunState.line_snapshots() 的结果，不自己算时间——
## 算法两边各写一遍，迟早会和真实剩余对不上（详见 farm_run_state 的注释）。
extends VBoxContainer

## 尚未购买的产线占位文字。保持列宽稳定，避免买机器时其他列左右跳动。
const EMPTY_SLOT := "打印机%d  未购买"

## 未开工时的占位
const NO_ORDER := "——"

@export var slot_count: int = 4

var _header_row: HBoxContainer
var _order_row: HBoxContainer
var _footer: Label
var _headers: Array[Label] = []
var _orders: Array[Label] = []


func _ready() -> void:
	_build()


func _build() -> void:
	for c in get_children():
		c.queue_free()
	_headers.clear()
	_orders.clear()

	_header_row = HBoxContainer.new()
	_header_row.add_theme_constant_override("separation", 24)
	_header_row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	add_child(_header_row)

	_order_row = HBoxContainer.new()
	_order_row.add_theme_constant_override("separation", 24)
	_order_row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	add_child(_order_row)

	_footer = Label.new()
	_footer.add_theme_font_size_override("font_size", 20)
	add_child(_footer)

	for i in slot_count:
		var h := Label.new()
		h.add_theme_font_size_override("font_size", 22)
		h.custom_minimum_size = Vector2(288, 0)
		h.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		h.text = EMPTY_SLOT % (i + 1)
		_header_row.add_child(h)
		_headers.append(h)

		var o := Label.new()
		o.add_theme_font_size_override("font_size", 18)
		o.add_theme_color_override("font_color", Color(0.72, 0.76, 0.80, 1.0))
		o.custom_minimum_size = Vector2(288, 0)
		o.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		o.text = NO_ORDER
		_order_row.add_child(o)
		_orders.append(o)


## 每帧由控制器调用。
func refresh(snapshots: Array[Dictionary], filament: int, money: int) -> void:
	if _footer == null:
		return

	for i in slot_count:
		if i < snapshots.size():
			var s: Dictionary = snapshots[i]
			var idx: int = int(s.get("index", i + 1))
			var state: String = s.get("state", "")
			_headers[i].text = "打印机%d 还剩 %.1fh%s" % [
				idx, float(s.get("model_left", 0.0)), _state_tag(state)]
			_headers[i].add_theme_color_override("font_color", _state_color(state))
			_orders[i].text = _order_text(s)
			_orders[i].visible = true
		else:
			# 未购买：两行都写占位，列宽不变
			_headers[i].text = EMPTY_SLOT % (i + 1)
			_headers[i].add_theme_color_override("font_color", Color(0.45, 0.47, 0.50, 1.0))
			_orders[i].text = NO_ORDER
			_orders[i].visible = true

	_footer.text = "还剩耗材 %d 卷    还有 ¥%d" % [filament, money]
	_footer.add_theme_color_override("font_color",
		Color(0.95, 0.55, 0.35, 1.0) if filament <= 0 else Color(0.85, 0.88, 0.91, 1.0))


func _order_text(s: Dictionary) -> String:
	var name: String = s.get("order_name", "")
	if name.is_empty():
		return NO_ORDER
	var left := float(s.get("order_left", 0.0))
	# 超时不显示负数倒计时，改成"已超"——正负号在这个字号下容易读错（P5 的旧坑）
	if left > 0.0:
		return "【%s】还需 %.1fh" % [name, left]
	return "【%s】已超 %.1fh" % [name, -left]


## 状态后缀。只有异常状态才追加，正常打印不啰嗦。
func _state_tag(state: String) -> String:
	match state:
		"维修中": return "（维修）"
		"炒面": return "（炒面）"
		"等料": return "（等料）"
		"空闲": return "（空闲）"
	return ""


func _state_color(state: String) -> Color:
	match state:
		"维修中", "炒面": return Color(0.95, 0.55, 0.35, 1.0)
		"等料": return Color(0.90, 0.40, 0.35, 1.0)
		"空闲": return Color(0.55, 0.58, 0.62, 1.0)
	return Color(0.90, 0.93, 0.96, 1.0)
