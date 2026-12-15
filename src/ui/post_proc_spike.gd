# SPDX-License-Identifier: GPL-3.0-or-later
## S4 灰盒 spike：**只做"拆支撑"一个动作**（ROADMAP 第 0—3 天）。
##
## == 为什么它是灰盒、不是正式实现 ==
## ROADMAP 的硬要求：3 天内回答"重复 200 次烦不烦"。答案若是否定的，
## 整片 S4 降级或砍掉——所以这个文件必须**便宜、可弃、不粘在主流程上**。
## 全部用 `ColorRect`/`_draw()` 的矩形块代替美术；无音效、无计分、无失败。
##
## == 怎么玩 ==
## 一块面板上铺着"模型"（暗色格子）与"支撑"（亮色小块）。
## **点掉所有支撑** = 拆完一件。之后立刻换下一件（随机难度），
## 屏幕上只留三个数字：第几件、这一件点了几次、这一件花了多久。
##
## == 怎么跑 ==
##   · 可玩：`godot --path . -- --postproc-spike`（窗口模式，手动点）
##   · bench：`--verify-postproc-bench`（无头，由 p1_verify 调 `run_bench()`）
##
## == 它**不**验证什么（必须写在这里，免得被误读） ==
## 它不验证手感、美术、音效，也不验证"质检/分拣"两道工序。
## 手感只能靠人连做 50 次自己判断（ROADMAP 原文）。
class_name PostProcSpike
extends Control

## 面板尺寸（设计分辨率下的像素）
const PANEL_W := 720.0
const PANEL_H := 420.0
## 格子边长与间距
const CELL := 46.0
const GAP := 6.0
## 颜色：模型 / 支撑 / 已拆 / 背景
const COLOR_MODEL := Color(0.35, 0.38, 0.42)
const COLOR_SUPPORT := Color(0.95, 0.78, 0.25)
const COLOR_REMOVED := Color(0.16, 0.18, 0.20)
const COLOR_BG := Color(0.10, 0.11, 0.13)
## 面板在窗口中的左上角（居中摆放，由 _ready 算）
var _origin := Vector2(20.0, 60.0)

## 这一件：哪些格子是支撑（true=还没拆的支撑）
var _blocks: Array[Rect2] = []
var _support_flags: Array[bool] = []
var _support_removed: Array[bool] = []
## 本件的状态
var _difficulty: int = 3
var _clicks: int = 0
var _elapsed_ms: float = 0.0
var _item_done: bool = false
var _item_index: int = 0
## 累计记录（供手工试玩时看）
var _done_ms: Array[float] = []
var _done_clicks: Array[int] = []
## bench 模式：不开窗口循环，由 `run_bench()` 驱动
var _bench_mode: bool = false


func _ready() -> void:
	# ⚠ 不要在这里用 `set_anchors_preset(PRESET_FULL_RECT)`：它只改 anchors、
	# 不改 offsets → size 仍是 0 → 鼠标命中测试全落空（点方块没反应）。
	# 尺寸由挂载方（p1_verify._run_postproc_spike）用
	# `set_anchors_and_offsets_preset` 设。这里只设 mouse_filter。
	mouse_filter = Control.MOUSE_FILTER_STOP
	if not _bench_mode:
		_start_item()


## 开始一件（随机难度 1—5）—— 这里是**手工试玩**的入口。
func _start_item() -> void:
	var rng := RandomNumberGenerator.new()
	rng.randomize()
	_difficulty = rng.randi_range(1, 5)
	_build_layout(_difficulty)
	_clicks = 0
	_elapsed_ms = 0.0
	_item_done = false
	_item_index += 1
	queue_redraw()


## 按难度摆格子：在 12×6 的网格里随机挑 n 个位置当支撑。
func _build_layout(difficulty: int) -> void:
	_blocks.clear()
	_support_flags.clear()
	_support_removed.clear()
	var n := PostProc.supports_blocks(difficulty)
	var cols := int(minf(12.0, floor((PANEL_W - GAP) / (CELL + GAP))))
	var rows := int(minf(6.0, floor((PANEL_H - GAP) / (CELL + GAP))))
	var cells: Array[Vector2i] = []
	for r in rows:
		for c in cols:
			cells.append(Vector2i(c, r))
	cells.shuffle()
	for i in cells.size():
		var p: Vector2i = cells[i]
		var rect := Rect2(_origin + Vector2(p.x * (CELL + GAP), p.y * (CELL + GAP)),
				Vector2(CELL, CELL))
		_blocks.append(rect)
		_support_flags.append(i < n)
		_support_removed.append(false)


func _draw() -> void:
	draw_rect(Rect2(Vector2.ZERO, size), COLOR_BG)
	for i in _blocks.size():
		var rect: Rect2 = _blocks[i]
		if _support_flags[i]:
			if _support_removed[i]:
				draw_rect(rect, COLOR_REMOVED)
			else:
				draw_rect(rect, COLOR_SUPPORT)
		else:
			draw_rect(rect, COLOR_MODEL)
	# 文字：第几件 / 点击 / 耗时
	var font := ThemeDB.fallback_font
	var status := "第 %d 件   难度 %d   点击 %d   %.0fms" % [
		_item_index, _difficulty, _clicks, _elapsed_ms]
	draw_string(font, Vector2(_origin.x, _origin.y - 18.0), status,
			HORIZONTAL_ALIGNMENT_LEFT, -1, 20, Color.WHITE)
	if _item_done:
		draw_string(font, Vector2(_origin.x, _origin.y + PANEL_H + 28.0),
				"拆完！点一下继续下一件", HORIZONTAL_ALIGNMENT_LEFT, -1, 18,
				Color(0.6, 0.95, 0.6))


func _gui_input(event: InputEvent) -> void:
	if _bench_mode:
		return
	if event is InputEventMouseButton and event.pressed and event.button_index == MOUSE_BUTTON_LEFT:
		_click_at((event as InputEventMouseButton).position)


## 一次点击的落点处理。**拆支撑的唯一动作**。
func _click_at(pos: Vector2) -> void:
	if _item_done:
		# 结算这一件
		_done_ms.append(_elapsed_ms)
		_done_clicks.append(_clicks)
		_start_item()
		return
	_clicks += 1
	for i in _blocks.size():
		if _support_flags[i] and not _support_removed[i] and _blocks[i].has_point(pos):
			_support_removed[i] = true
			break
	var remain := 0
	for i in _blocks.size():
		if _support_flags[i] and not _support_removed[i]:
			remain += 1
	if remain == 0:
		_item_done = true
	queue_redraw()


func _process(delta: float) -> void:
	if _bench_mode or _item_done:
		return
	_elapsed_ms += delta * 1000.0
	queue_redraw()


## PR：把 bench 的 200 次结果跑出来。返回 [stats, [通过,理由]]。
## 由 `p1_verify._verify_postproc_bench()` 调用。
##
## `ms_per_click` 可覆盖——真人试玩时用秒表量一次"点一下要多久"填进来，
## 得到的分布比默认 700ms 更可信（spike 的结论就靠这个数字）。
static func run_bench(n: int = 200, ms_per_click: float = PostProc.MS_PER_CLICK) -> Array:
	var stats := PostProc.bench_with(n, ms_per_click, [1, 1, 1, 1, 1], 20261215)
	return [stats, PostProc.bench_judge(stats)]
