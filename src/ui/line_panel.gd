# SPDX-License-Identifier: GPL-3.0-or-later
## 产线面板：4 台打印机并排，每台两行（机器剩余 / 订单还要多久），可点击选中。
##
## == 为什么从"一个状态栏"改成"四列面板" ==
## P6 之前全场只有一台机，一行状态栏就够。买了第二台之后，
## 旧界面只在末尾写"产线 N 条"——玩家知道有几台，但**不知道其他几台在干嘛**。
## 那等于多买机器的人只能看主机的进度，产能翻倍在画面上不可见。
##
## == 为什么每一列要能点 ==
## 面板只写"还剩 2.8h"不够——你还要看那台机长什么样（2.5D 逐层生长）。
## 于是每一列就是一个可点击的条目：点谁，右侧渲染区就展示谁。
## 未购买的列不可点（mouse_filter = IGNORE），否则会点出"空机器"。
##
## 只读 FarmRunState.line_snapshots() 的结果，不自己算时间——
## 算法两边各写一遍，迟早会和真实剩余对不上（详见 farm_run_state 的注释）。
extends VBoxContainer

## 玩家点了某一列。参数是**列下标**（0 起），不是产线编号（1 起）。
## 由控制器用 FarmRunState.resolve_selection() 决定是否真的切换。
signal line_selected(index: int)

## 尚未购买的产线占位文字。保持列宽稳定，避免买机器时其他列左右跳动。
const EMPTY_SLOT := "打印机%d  未购买"

## 未开工时的占位
const NO_ORDER := "——"

## 列高。两行字（22px + 18px）加内边距，留出呼吸空间。
## 设计稿允许"增加该区域高度"，所以不吝啬：96 比贴边的 60 好读得多。
const COLUMN_HEIGHT := 96
## 选中列相对其余列**额外**的高度（96 × 8% ≈ 8px）。
## 只给选中列加高 5%~10%：让"当前机型"一眼可辨，又不会把其余列挤到换行。
const SELECTED_HEIGHT_BONUS := 8
## 列与列之间的间隔
const COLUMN_GAP := 12
## 选中态左侧竖条宽
const BAR_WIDTH := 4

## 每一列的**最小**宽度（= 基线宽）。288 是旧值：4×288 + 3×12 间距 + Root 两侧各 32
## = 1252 px，硬卡住了 1280 的设计宽——`stretch/aspect` 不是 16:9 时（比如 16:10 窗口
## 缩放后画布只有 1152 宽）内容塞不下，**左边缘被裁掉**（实测："打印机1" 显示成"机1"）。
## 现在降到 220：4×220 + 36 = 916，留出余量给缩放后的窄画布。
##
## 注意：`size_flags_horizontal = EXPAND_FILL` 仍会让列在空间够时**自动撑宽**回 288+
## —— 250 只是"压不动的地板"，不是"固定宽"。所以正常 1280 下观感不变。
const COLUMN_MIN_WIDTH := 250

@export var slot_count: int = 4

var _columns: Array[PanelContainer] = []
var _headers: Array[Label] = []
var _orders: Array[Label] = []
var _selected: int = 0


func _ready() -> void:
	_build()


func _build() -> void:
	for c in get_children():
		c.queue_free()
	_columns.clear()
	_headers.clear()
	_orders.clear()

	add_theme_constant_override("separation", 0)

	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", COLUMN_GAP)
	row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	add_child(row)

	for i in slot_count:
		var col := PanelContainer.new()
		col.custom_minimum_size = Vector2(COLUMN_MIN_WIDTH, COLUMN_HEIGHT)
		col.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		col.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
		col.gui_input.connect(_on_column_input.bind(i))
		row.add_child(col)

		var box := VBoxContainer.new()
		box.mouse_filter = Control.MOUSE_FILTER_IGNORE
		box.alignment = BoxContainer.ALIGNMENT_CENTER
		box.add_theme_constant_override("separation", 6)
		col.add_child(box)

		var h := Label.new()
		h.mouse_filter = Control.MOUSE_FILTER_IGNORE
		h.add_theme_font_size_override("font_size", 22)
		box.add_child(h)

		var o := Label.new()
		o.mouse_filter = Control.MOUSE_FILTER_IGNORE
		o.add_theme_font_size_override("font_size", 18)
		o.add_theme_color_override("font_color", Color(0.72, 0.76, 0.80, 1.0))
		box.add_child(o)

		_columns.append(col)
		_headers.append(h)
		_orders.append(o)

	_apply_selection_style()


func _on_column_input(event: InputEvent, index: int) -> void:
	if event is InputEventMouseButton:
		var mb := event as InputEventMouseButton
		if mb.button_index == MOUSE_BUTTON_LEFT and mb.pressed:
			line_selected.emit(index)
			accept_event()


## 每帧由控制器调用。
##
## 耗材与余额**不在这里**：它们属于"公共信息"，位置在面板下方靠左，
## 而面板只负责"每台机器自己"的信息。摆在一起会让玩家以为
## 耗材是某一台机器的属性。
func refresh(snapshots: Array[Dictionary], selected: int = 0) -> void:
	if _headers.is_empty():
		return

	_selected = clampi(selected, 0, slot_count - 1)

	for i in slot_count:
		var exists: bool = i < snapshots.size()
		var is_selected: bool = exists and i == _selected
		if exists:
			var s: Dictionary = snapshots[i]
			var idx: int = int(s.get("index", i + 1))
			var state: String = s.get("state", "")
			var pname: String = String(s.get("printer_name", ""))
			var pspeed: float = float(s.get("printer_speed", 1.0))
			if is_selected:
				# 当前机型的完整信息：型号名 + 速度倍率 + 模型剩余 + 订单。
				if pname.is_empty():
					_headers[i].text = "打印机%d 还剩 %.1fh%s" % [
						idx, float(s.get("model_left", 0.0)), _state_tag(state)]
				else:
					_headers[i].text = "打印机%d · %s ×%.2f  还剩 %.1fh%s" % [
						idx, _short_printer(pname), pspeed,
						float(s.get("model_left", 0.0)), _state_tag(state)]
				_headers[i].add_theme_color_override("font_color", _state_color(state))
				_orders[i].text = _order_text(s)
				_headers[i].visible = true
				_orders[i].visible = true
			else:
				# 其余打印机只显示「本单状态」：一行，不带订单名。
				_headers[i].text = "打印机%d  %s" % [idx, _order_state_text(s)]
				_headers[i].add_theme_color_override("font_color", _state_color(state))
				_headers[i].visible = true
				_orders[i].visible = false
		else:
			# 未购买：两行都写占位，列宽不变
			_headers[i].text = EMPTY_SLOT % (i + 1)
			_headers[i].add_theme_color_override("font_color", Color(0.45, 0.47, 0.50, 1.0))
			_headers[i].visible = true
			_orders[i].text = NO_ORDER
			_orders[i].visible = not is_selected

		# 未购买的列不可点：没有机器可展示，点它只会把渲染区清空。
		# IGNORE 同时让光标不再是手型，玩家一眼知道这台还没买。
		_columns[i].mouse_filter = (Control.MOUSE_FILTER_STOP if exists
			else Control.MOUSE_FILTER_IGNORE)
		_columns[i].mouse_default_cursor_shape = (Control.CURSOR_POINTING_HAND if exists
			else Control.CURSOR_ARROW)

	_apply_selection_style()


## 机型全名是"中型机 · 主力"这种形状，带中间点。列宽只有 288px 左右，
## 直接铺开会把"还剩 Xh"挤到换行。取 `·` 前那段就够辨识机型了。
static func _short_printer(name: String) -> String:
	var i := name.find("·")
	return name.substr(0, i).strip_edges() if i > 0 else name


## 选中态：淡底 + 左侧竖条 + 略微加高。两处一起用，因为只靠底色在深色主题下几乎看不出来。
func _apply_selection_style() -> void:
	for i in _columns.size():
		var col := _columns[i]
		if col == null:
			continue
		var box := StyleBoxFlat.new()
		box.bg_color = (Color(0.20, 0.24, 0.30, 1.0) if i == _selected
			else Color(0.13, 0.15, 0.17, 1.0))
		box.content_margin_left = 12
		box.content_margin_right = 12
		box.content_margin_top = 10
		box.content_margin_bottom = 10
		if i == _selected:
			box.border_width_left = BAR_WIDTH
			box.border_color = Color(0.36, 0.72, 0.98, 1.0)
		# S8：拖拽订单时的「落点高亮」——金色描边（比选中框更亮，一眼能看出
		# 「现在松手会落在这台机上」）。只在拖动期间出现（`_drag_target`）。
		if i == _drag_target:
			box.border_width_top = 2
			box.border_width_right = 2
			box.border_width_bottom = 2
			box.border_width_left = maxi(box.border_width_left, 2)
			box.border_color = Color(1.0, 0.78, 0.28, 1.0)
		col.add_theme_stylebox_override("panel", box)
		# 选中列高 5%~10%，其余列保持基准高度
		col.custom_minimum_size = Vector2(COLUMN_MIN_WIDTH,
			COLUMN_HEIGHT + (SELECTED_HEIGHT_BONUS if i == _selected else 0))


## S8：拖拽高亮的目标列下标（-1 = 没有）。由 `OrderDragger` 的
## highlight provider 每帧设置（见 `p1_demo._on_drag_highlight`）。
var _drag_target: int = -1


## S8：设置「拖拽落点高亮」的列。传 -1 = 清除。
##
## 只在**值变了**的时候才重刷样式——拖动中每帧都会调它，
## 每帧重建 4 个 StyleBoxFlat 是没必要的开销。
func set_drag_target(index: int) -> void:
	var want := index if index >= 0 and index < _columns.size() else -1
	if want == _drag_target:
		return
	_drag_target = want
	_apply_selection_style()


## 当前拖拽高亮的列（-1 = 没有）。给门禁断言用。
func drag_target() -> int:
	return _drag_target


## S8：第 `index` 列在**视口坐标**里的矩形（拖拽落点判断用）。
##
## 用 `get_global_rect()` 而不是 `position/size`：`UI/Root` 在 CanvasLayer 下，
## 百分比锚点算出来的 `position` 是相对父容器的，加 `get_global_rect()`
## 拿到的才是「画在屏幕哪」。`OrderDragger` 的宿主是同一个 CanvasLayer，
## 所以比对的口径一致。
##
## 未购买的列（`mouse_filter == IGNORE`）返回空 Rect2 → 拖上去不算落点。
func column_rect(index: int) -> Rect2:
	if index < 0 or index >= _columns.size():
		return Rect2()
	var col := _columns[index]
	if col == null:
		return Rect2()
	if col.mouse_filter == Control.MOUSE_FILTER_IGNORE:
		return Rect2()
	return col.get_global_rect()


## 当前选中列（供控制器读取，免得两边各存一份）
func selected() -> int:
	return _selected


func _order_text(s: Dictionary) -> String:
	var name: String = s.get("order_name", "")
	if name.is_empty():
		return NO_ORDER
	var left := float(s.get("order_left", 0.0))
	# 超时不显示负数倒计时，改成"已超"——正负号在这个字号下容易读错（P5 的旧坑）
	if left > 0.0:
		return "【%s】还需 %.1fh" % [name, left]
	return "【%s】已超 %.1fh" % [name, -left]


## 非选中列的一行状态摘要：**不带订单名**，只回答"这台机现在处于什么状态"。
##   维修中/炒面/等料/空闲 → 状态词
##   正常在打 → 还需 X.1h / 已超 X.1h
## 选中列才显示完整订单名（见 `_order_text`）。
func _order_state_text(s: Dictionary) -> String:
	var state: String = s.get("state", "")
	match state:
		"维修中", "炒面", "等料", "空闲":
			return state
	var left := float(s.get("order_left", 0.0))
	if left > 0.0:
		return "还需 %.1fh" % left
	return "已超 %.1fh" % -left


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
