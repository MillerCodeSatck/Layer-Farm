# SPDX-License-Identifier: GPL-3.0-or-later
## S8：候选订单拖拽条。
##
## 用户 2026-12-20：「订单做成拖拽式，可以放到一台机子上面，加入该机
## 订单列表，按顺序打印」。
##
## == 它是什么 ==
## 横排 3 张「卡片」（候选池 = `FarmRunState.candidates`，3 张）。
## 按住某张卡 → 拖动 → 松手时落在**某台机的列**里 → emit `dropped(model_id, col)`。
##
## == 为什么不用 Godot 内建的 `_get_drag_data` / `_can_drop_data` ==
## 那套东西依赖窗口系统的拖拽，在 `--headless` 下没法被验收——而本仓库的
## 规则是**每条行为都要有门禁**。自己用 `mouse_filter = STOP` + `_gui_input`
## 实现的拖拽更像普通输入，也能在门禁里直接调 `_begin_drag_at()` + `_drop_at()`。
##
## == 落点怎么判断 ==
## 拖动时每帧问注入的 provider 拿「第 i 列的视口矩形」（`LinePanel.column_rect(i)`），
## 松手那一刻看鼠标落在哪个矩形里。不依赖 Control 的拖放系统，
## 也不依赖 `InputEventMouseMotion` 的 `button_mask`（headless 下不可靠）。
extends VBoxContainer

## 玩家把一张候选单拖到了第 `col` 列（列下标 0 起）上。
## 参数：`model_id`（模型 id = 订单 id）、`col`（列下标 = 产线下标）。
signal dropped(model_id: StringName, col: int)

## 卡与卡之间的间距
const CARD_GAP := 8
## 卡片高度（两行字：模型名 + 限时/报酬）
const CARD_HEIGHT := 56
## 正常/拖动中的底色。拖动中偏亮一点（玩家要知道「这张卡被抄起来了」）。
const CARD_BG := Color(0.17, 0.20, 0.24, 1.0)
const CARD_BG_DRAG := Color(0.28, 0.40, 0.52, 1.0)
const CARD_BORDER := Color(0.33, 0.37, 0.42, 1.0)

## 横排容器（建在 `_ready` 里）
var _row: HBoxContainer = null
## 每张卡 + 绑定的 model_id
var _cards: Array[PanelContainer] = []
var _card_model: Array[StringName] = []
## 现在被「抄起来」的卡下标（-1 = 没在拖）
var _drag_index: int = -1
## 上一次刷新时的候选快照（跳过无变化的重建；`_refresh_status` 每帧都调）
var _last_ids: Array[StringName] = []
## 列矩形 provider：给定列下标 → 该列在**视口坐标**里的 Rect2
var _column_rect_provider: Callable = Callable()
## 目标列高亮 provider：给定列下标（-1 = 无）→ 设置高亮
var _highlight_provider: Callable = Callable()


## 由 `p1_demo._ready()` 注入：给定列下标，返回该列在视口坐标系里的矩形。
## 返回空 Rect2 表示「这一列不存在 / 还没买」——拖到它上面 = 无效落点。
func set_column_rect_provider(provider: Callable) -> void:
	_column_rect_provider = provider


## 注入「拖动时高亮目标列」的 provider（参数：列下标，-1 = 清除）。
func set_drop_highlight_provider(provider: Callable) -> void:
	_highlight_provider = provider


func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_theme_constant_override("separation", 6)
	_row = HBoxContainer.new()
	_row.name = "Cards"
	_row.add_theme_constant_override("separation", CARD_GAP)
	_row.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(_row)
	_build_cards()


## 建 3 张空卡（文字由 `refresh()` 填）。
##
## == 为什么卡数跟着 `FarmRunState.CANDIDATE_COUNT` 走 ==
## 候选池大小是常量（3）。写死 3 的话，以后改池子大小这边不会跟着变。
func _build_cards() -> void:
	for i in FarmRunState.CANDIDATE_COUNT:
		var card := PanelContainer.new()
		card.name = "Card%d" % i
		card.custom_minimum_size = Vector2(0, CARD_HEIGHT)
		card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		card.mouse_filter = Control.MOUSE_FILTER_STOP
		card.mouse_default_cursor_shape = Control.CURSOR_DRAG
		card.gui_input.connect(_on_card_input.bind(i))
		card.add_theme_stylebox_override("panel", _card_style(CARD_BG))
		_row.add_child(card)
		_cards.append(card)
		_card_model.append(&"")
		card.set_meta("draggable", false)


## 每帧由控制器调用（`_refresh_status()` 里）。
##
## `candidates` 是模型 id 数组（长度 ≤ 3）。空位保持占位（`——`），
## 不隐藏——隐藏会导致其余卡左右跳动（玩家会以为「牌被换了」）。
##
## ⚠ **必须幂等**：`_refresh_status` 每帧都调。对比 StringName 之后无变化
## 就直接返回（否则每帧重建 3 个 Label）。
func refresh(candidates: Array[StringName]) -> void:
	if _cards.is_empty():
		return
	if _last_ids == candidates:
		return
	_last_ids = candidates.duplicate()
	for i in _cards.size():
		var card := _cards[i]
		var mid: StringName = candidates[i] if i < candidates.size() else &""
		_card_model[i] = mid
		var title := card.get_node_or_null("Texts/Title") as Label
		var sub := card.get_node_or_null("Texts/Sub") as Label
		if title == null:
			# 第一次（或换了卡）：建两个 Label
			var box := VBoxContainer.new()
			box.name = "Texts"
			box.mouse_filter = Control.MOUSE_FILTER_IGNORE
			box.add_theme_constant_override("separation", 0)
			card.add_child(box)
			title = Label.new()
			title.name = "Title"
			title.mouse_filter = Control.MOUSE_FILTER_IGNORE
			title.add_theme_font_size_override("font_size", 17)
			box.add_child(title)
			sub = Label.new()
			sub.name = "Sub"
			sub.mouse_filter = Control.MOUSE_FILTER_IGNORE
			sub.add_theme_font_size_override("font_size", 14)
			sub.add_theme_color_override("font_color", Color(0.72, 0.76, 0.80, 1.0))
			box.add_child(sub)
		if mid.is_empty():
			title.text = "（无候选单）"
			sub.text = ""
			card.modulate = Color(1.0, 1.0, 1.0, 0.45)
			card.mouse_default_cursor_shape = Control.CURSOR_ARROW
			card.set_meta("draggable", false)
		else:
			var o := OrderDef.from_model(mid)
			var tags := ""
			if o.required_tags.size() > 0:
				tags = "  [%s]" % ",".join(o.required_tags)
			title.text = "%s%s" % [o.display_name, tags]
			sub.text = "限 %.1fh   %d 元   （拖到打印机上）" % [o.deadline_h, o.reward_base]
			card.modulate = Color(1.0, 1.0, 1.0, 1.0)
			card.mouse_default_cursor_shape = Control.CURSOR_DRAG
			card.set_meta("draggable", true)
	# 拖动中的那张卡变了（候选池洗牌）→ 结束拖动，避免拖着一张不存在的牌
	if _drag_index >= 0 and _drag_index < _card_model.size() and _card_model[_drag_index].is_empty():
		_cancel_drag()


## 这张卡现在是不是「有牌且可以拖」。
func _is_draggable(i: int) -> bool:
	if i < 0 or i >= _cards.size():
		return false
	return bool(_cards[i].get_meta("draggable", false)) and not _card_model[i].is_empty()


## 鼠标事件（卡片上的）。只处理左键按下/松开。
func _on_card_input(event: InputEvent, i: int) -> void:
	if not _is_draggable(i):
		return
	if event is InputEventMouseButton:
		var mb := event as InputEventMouseButton
		if mb.button_index != MOUSE_BUTTON_LEFT:
			return
		if mb.pressed:
			_begin_drag_at(i)
			accept_event()
		elif _drag_index == i:
			_drop_at(_event_vp(mb), i)
			accept_event()


## 把鼠标事件的「控件局部坐标」换成视口坐标。
func _event_vp(event: InputEventMouse) -> Vector2:
	if _cards.is_empty():
		return event.position
	return _cards[0].get_global_rect().position + event.position


## 开始拖第 `i` 张卡（**验收/自动化也直接调它**，见文件头）。
func _begin_drag_at(i: int) -> void:
	if not _is_draggable(i):
		return
	_drag_index = i
	var card := _cards[i]
	card.add_theme_stylebox_override("panel", _card_style(CARD_BG_DRAG))
	card.z_index = 50
	_refresh_highlights(_mouse_vp())


## 鼠标松开时调用：判断是否落在某台机的列里 → emit `dropped`。
##
## `vp` 是松手时的**视口坐标**；`i` 是松手时对应的卡下标
## （可能和 `_drag_index` 不同——玩家可能滚轮滚动/候选刷新了）。
func _drop_at(vp: Vector2, i: int) -> void:
	_end_drag_visual()
	if i < 0 or i >= _card_model.size():
		return
	var mid: StringName = _card_model[i]
	if mid.is_empty():
		return
	var col := _column_at(vp)
	if col < 0:
		# 没落在任何机器上 → 当作放弃（卡不动，也不消耗）
		return
	dropped.emit(mid, col)


## 取消拖动（候选刷新 / Esc / 鼠标移出窗口）。
func _cancel_drag() -> void:
	_end_drag_visual()


## 收掉拖动视觉（高亮、z_index、样式）。
func _end_drag_visual() -> void:
	if _drag_index >= 0 and _drag_index < _cards.size():
		var card := _cards[_drag_index]
		card.add_theme_stylebox_override("panel", _card_style(CARD_BG))
		card.z_index = 0
	_drag_index = -1
	_refresh_highlights(Vector2.INF)


## 给定视口坐标，返回它落在哪一列上（-1 = 没落在任何列）。
func _column_at(vp: Vector2) -> int:
	if not _column_rect_provider.is_valid():
		return -1
	for i in _cards.size():
		var r: Rect2 = _column_rect_provider.call(i)
		if r.size.x > 1.0 and r.has_point(vp):
			return i
	return -1


## 拖动中每帧把鼠标位置转给目标列高亮。只在拖动中有意义。
##
## 用 `Input.warp_mouse` 之外的办法拿鼠标坐标：`get_global_mouse_position()`
## 在 headless 下恒为 (0,0)，但门禁**直接调 `_drop_at(vp, i)`**（不走这条），
## 所以这里不用为 headless 做特殊处理。
func _process(_delta: float) -> void:
	if _drag_index < 0:
		return
	_refresh_highlights(_mouse_vp())


func _mouse_vp() -> Vector2:
	var vp := get_viewport()
	if vp == null:
		return Vector2.ZERO
	return vp.get_mouse_position()


func _refresh_highlights(vp: Vector2) -> void:
	if not _highlight_provider.is_valid():
		return
	_highlight_provider.call(_column_at(vp))


## 卡片样式（切换底色）。
func _card_style(bg: Color) -> StyleBoxFlat:
	var s := StyleBoxFlat.new()
	s.bg_color = bg
	s.border_color = CARD_BORDER
	s.border_width_left = 2
	s.border_width_right = 2
	s.border_width_top = 2
	s.border_width_bottom = 2
	s.corner_radius_top_left = 4
	s.corner_radius_top_right = 4
	s.corner_radius_bottom_left = 4
	s.corner_radius_bottom_right = 4
	s.content_margin_left = 10
	s.content_margin_right = 10
	s.content_margin_top = 6
	s.content_margin_bottom = 6
	return s


## 当前是否有卡在拖动（给门禁查用）。
func is_dragging() -> bool:
	return _drag_index >= 0
