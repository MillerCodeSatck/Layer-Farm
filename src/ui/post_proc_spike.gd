# SPDX-License-Identifier: GPL-3.0-or-later
## S4 灰盒 spike：**只做"拆支撑"一个动作**（ROADMAP 第 0—3 天）。
##
## == 为什么它是灰盒、不是正式实现 ==
## ROADMAP 的硬要求：3 天内回答"重复 200 次烦不烦"。答案若是否定的，
## 整片 S4 降级或砍掉——所以这个文件必须**便宜、可弃、不粘在主流程上**。
## 全部用 `ColorRect`/`_draw()` 的矩形块代替美术；无音效、无计分、无失败。
##
## == 怎么玩（第 2 轮：同色成组拆除 + 误击报废）==
## 一块格板上铺着 18 格：
##   · **支撑组**（彩色块）—— 每组是一串同色块，**点组内任意一块 → 整组消失**
##   · **模型块**（暗色）—— 点到 = **误击**（也算 1 击，但没有东西被拆掉）
## **拆完全部组** = 拆完一件。
## 如果这一件的**误击率 > 30%**（误击 ÷ **总彩块数**，即本件支撑块总数），有
## **50% 概率报废** → 整件重来。
## 屏幕上只留几个数字：第几件、点击、误击率、耗时、报废次数。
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

## 面板尺寸（设计分辨率下的像素）—— 默认值。
##
## 现在面板**可能被放进任意矩形**（主流程把它摆进 RenderSlot，见 `fit_to_rect`），
## 所以这两个常数只是「没指定尺寸时的兜底」；真正用到的是 `_panel_size`。
const PANEL_W := 720.0
const PANEL_H := 420.0
## 格子边长与间距
const CELL := 46.0
const GAP := 6.0
## 格子区相对面板左上角的留白（左边、上边）——
## 给「第 N 件 难度 …」那行状态文字和上方空隙留位置。
const PAD_X := 20.0
const PAD_Y := 44.0
## 颜色：模型 / 已拆 / 背景
const COLOR_MODEL := Color(0.35, 0.38, 0.42)
const COLOR_REMOVED := Color(0.16, 0.18, 0.20)
const COLOR_BG := Color(0.10, 0.11, 0.13)
## 支撑组的调色板（组数 ≤ 5，所以 5 色够用；难度 5 故意用相近色）
const GROUP_COLORS := [
	Color(0.95, 0.78, 0.25),   # 黄
	Color(0.30, 0.75, 0.95),   # 青
	Color(0.95, 0.45, 0.40),   # 红
	Color(0.55, 0.90, 0.45),   # 绿
	Color(0.80, 0.55, 0.95),   # 紫
]
## 格子区的左上角（**相对面板自身**，即 `_draw()` 的坐标系）。
##
## 改为 `fit_to_rect()` 铺进 RenderSlot 后，面板不再铺满视口：`position` 就是
## RenderSlot 的左上角、`size` 就是 RenderSlot 的大小。所以格子不能再用
## 「视口绝对坐标」摆——那会画到面板外面去。`_origin` 现在是面板内的相对坐标。
var _origin := Vector2(PAD_X, PAD_Y)
## 面板自身尺寸（`fit_to_rect` 会设；没设过时兜底用 PANEL_W/PANEL_H）。
var _panel_size := Vector2(PANEL_W, PANEL_H)

## 每一格：它的组号（-1 = 模型块）
var _cell_group: Array[int] = []
var _cell_removed: Array[bool] = []
var _blocks: Array[Rect2] = []
## 这一件：还有几个组没拆
var _groups_left: int = 0
## 本件的状态
var _difficulty: int = 3
var _clicks: int = 0
var _misclicks: int = 0
var _elapsed_ms: float = 0.0
var _item_done: bool = false
var _item_scrapped: bool = false
var _item_index: int = 0
## 累计记录（供手工试玩时看）
var _done_ms: Array[float] = []
var _done_clicks: Array[int] = []
var _done_scrap: int = 0
## bench 模式：不开窗口循环，由 `run_bench()` 驱动
var _bench_mode: bool = false

## S4 主流程接入：`one_shot` = 拆完**这一件**就发 `item_finished` 并停下，
## 不进入「点一下继续下一件」的循环。
##
## == 为什么需要它 ==
## 灰盒 spike 是「无限循环试玩」的（拆完自动摆下一件），因为 spike 要回答的是
## "连做 200 次烦不烦"。但接进主流程之后，**一件后处理对应一件打印成品**——
## 拆完就该回去结算，绝不能替玩家再摆一件。
##
## 默认 false：spike 入口（`--postproc-spike`）与 bench 都不受影响。
var one_shot: bool = false

## 拆完一件（`one_shot` 模式下由 `_click_at` 发出）。
signal item_finished(clicks: int, misclicks: int, elapsed_ms: float)


func _ready() -> void:
	# ⚠ 不要在这里用 `set_anchors_preset(PRESET_FULL_RECT)`：它只改 anchors、
	# 不改 offsets → size 仍是 0 → 鼠标命中测试全落空（点方块没反应）。
	# 尺寸由挂载方用 `fit_to_rect()` / `fit_to_viewport()` 显式设（见下）。
	mouse_filter = Control.MOUSE_FILTER_STOP
	# 父节点不是 Control 时（主流程挂在 Node2D 下）anchors 不生效、
	# `set_anchors_and_offsets_preset(PRESET_FULL_RECT)` 得到的 size 是 (0,0)：
	#   · `_draw()` 第一行 `draw_rect(Rect2(0,0,size), COLOR_BG)` 画了个 0 面积
	#     → **玩家看不到面板底色**，彩色方块悬在左上、直接压在顶部面板文字上；
	#   · 方块本身按 `_origin=(20,60)` 画，位置与 UI 重叠。
	# 所以这里主动对齐视口（并跟随窗口 resize），不再依赖父节点类型。
	fit_to_viewport()
	var vp := get_viewport()
	if vp != null and not vp.size_changed.is_connected(fit_to_viewport):
		vp.size_changed.connect(fit_to_viewport)
	if not _bench_mode:
		_start_item()


## 把面板铺满视口：`position=(0,0)` + `size=视口尺寸`。
##
## 为什么不用 anchors：主流程把面板挂在 P1PrintDemo（**Node2D**）下，
## Control 的 anchors 是相对父 **Control** 算的 —— 父不是 Control 时
## `PRESET_FULL_RECT` 给出 size=(0,0)（实测）。挂在 Control 下才得到 (1280,720)。
func fit_to_viewport() -> void:
	var vp := get_viewport()
	if vp != null:
		fit_to_rect(Rect2(Vector2.ZERO, vp.get_visible_rect().size))


## 把面板摆进**指定矩形**（主流程：RenderSlot —— 就是 2.5D 模型/打印机所在的位置）。
##
## == 为什么是 Rect2 而不是用 anchors ==
## 面板挂在独立 CanvasLayer（见 p1_demo 的 `_open_postproc_panel`），
## CanvasLayer 不是 Control，anchors 相对它算不出 RenderSlot 的几何。
## RenderSlot 是 Control 布局算出来的 **global rect**（在 UI 的 CanvasLayer 坐标系里），
## 而面板挂在 layer=100 的 CanvasLayer 下，两者坐标系不同，必须把 global rect
## 换算成面板自己 CanvasLayer 的坐标后才能设 `position`。
##
## 换算公式（与 `p1_demo._layout_render_slot` 同款）：
##     面板坐标 = 视口坐标 - canvas_transform.affine_inverse().origin
## 因为 `canvas_transform` 是「画布→视口」的偏移，反过来减去它即可。
##
## `rect` 是**视口坐标**的矩形。`_panel_size` 跟着改，`_build_layout` 会按
## 新尺寸重排格子（否则格子还按 720×420 摆，画到面板外面）。
func fit_to_rect(rect: Rect2) -> void:
	position = rect.position
	var size_changed := not rect.size.is_equal_approx(_panel_size)
	_panel_size = rect.size
	size = rect.size
	_origin = Vector2(PAD_X, PAD_Y)
	# ⚠ 尺寸**真的变了**才重排格子。主流程每帧都会调 `fit_to_rect` 来跟随
	# RenderSlot（窗口缩放）；无脑重排会把玩家拆到一半的进度（`_cell_removed`）
	# 清掉。`_build_layout` 是随机打乱的，没法保住进度，所以只在尺寸变时重来。
	if size_changed and not _cell_group.is_empty():
		_build_layout(_difficulty)
	queue_redraw()


## S4 主流程接入：按**指定难度**开始这一件（不随机）。
##
## 主流程要的是「这件成品有多难拆支撑」= 模型表里的 `supports_removal`，
## 不能用 `_start_item()` 的随机难度——那会让「打了一件简单的」也有可能
## 被分到难度 5 的格板，玩家无从判断是模型难还是自己手抖。
func begin_one_shot(difficulty: int) -> void:
	one_shot = true
	_difficulty = clampi(difficulty, 1, 5)
	_build_layout(_difficulty)
	_clicks = 0
	_misclicks = 0
	_elapsed_ms = 0.0
	_item_done = false
	_item_scrapped = false
	_item_index += 1
	queue_redraw()


## 报废重来：**同一件、同一难度**重新摆格板（不重新随机难度）。
func _rebuild_same_item() -> void:
	_build_layout(_difficulty)
	_clicks = 0
	_misclicks = 0
	_elapsed_ms = 0.0
	_item_done = false
	_item_scrapped = false
	queue_redraw()


## 开始一件（随机难度 1—5）—— 这里是**手工试玩**的入口。
func _start_item() -> void:
	var rng := RandomNumberGenerator.new()
	rng.randomize()
	_difficulty = rng.randi_range(1, 5)
	_build_layout(_difficulty)
	_clicks = 0
	_misclicks = 0
	_elapsed_ms = 0.0
	_item_done = false
	_item_scrapped = false
	_item_index += 1
	queue_redraw()


## 按难度摆格子：18 格，先分给 `groups` 个组（每组尽量等分），
## 剩下的格子当模型块（误击区）。
func _build_layout(difficulty: int) -> void:
	_cell_group.clear()
	_cell_removed.clear()
	_blocks.clear()
	var groups := PostProc.supports_groups(difficulty)
	_groups_left = groups
	# 用**当前面板尺寸**算列/行（铺进 RenderSlot 后比 720×420 小或大，都可能）：
	# 减掉左右留白 PAD_X、上方留白 PAD_Y（状态文字那行）和底部留白 PAD_Y。
	var area := Vector2(maxf(_panel_size.x - PAD_X * 2.0, CELL),
		maxf(_panel_size.y - PAD_Y * 2.0, CELL))
	var cols := int(minf(12.0, floor((area.x + GAP) / (CELL + GAP))))
	var rows := int(minf(6.0, floor((area.y + GAP) / (CELL + GAP))))
	cols = maxi(cols, 1)
	rows = maxi(rows, 1)
	var total := mini(cols * rows, PostProc.CELLS_PER_ITEM)
	var cells: Array[Vector2i] = []
	for r in rows:
		for c in cols:
			cells.append(Vector2i(c, r))
	cells.shuffle()
	# 先把格子铺满（前 total 个），组号按 round-robin 分配，剩余 = 模型块
	var support_cells := total - int(round(float(total) * PostProc.misclick_rate(difficulty)))
	support_cells = clampi(support_cells, groups, total)
	for i in total:
		var p: Vector2i = cells[i]
		var rect := Rect2(_origin + Vector2(p.x * (CELL + GAP), p.y * (CELL + GAP)),
				Vector2(CELL, CELL))
		_blocks.append(rect)
		if i < support_cells:
			_cell_group.append(i % groups)
		else:
			_cell_group.append(-1)
		_cell_removed.append(false)


## 这一格的颜色（组色 / 模型色 / 已拆）。
func _cell_color(i: int) -> Color:
	if _cell_removed[i]:
		return COLOR_REMOVED
	var g := _cell_group[i]
	if g < 0:
		return COLOR_MODEL
	return GROUP_COLORS[g % GROUP_COLORS.size()]


func _draw() -> void:
	draw_rect(Rect2(Vector2.ZERO, size), COLOR_BG)
	for i in _blocks.size():
		draw_rect(_blocks[i], _cell_color(i))
	var font := ThemeDB.fallback_font
	var ratio := PostProc.misclick_ratio(_misclicks, _difficulty)
	var status := "第 %d 件   难度 %d   点击 %d   误击 %d(%.0f%%)   %.0fms   报废 %d" % [
		_item_index, _difficulty, _clicks, _misclicks, ratio * 100.0,
		_elapsed_ms, _done_scrap]
	draw_string(font, Vector2(_origin.x, _origin.y - 18.0), status,
			HORIZONTAL_ALIGNMENT_LEFT, -1, 18, Color.WHITE)
	if _item_done or _item_scrapped:
		var msg := "拆完！点一下继续下一件"
		var col := Color(0.6, 0.95, 0.6)
		if _item_scrapped:
			msg = "误击率 %.0f%% > 30%% → 50%% 概率报废！点一下重来" % (ratio * 100.0)
			col = Color(0.95, 0.45, 0.40)
		# 提示行贴在面板底部（用 `_panel_size` 而不是老的 PANEL_H 常数：
		# 铺进 RenderSlot 后面板尺寸不再是 720×420）。
		draw_string(font, Vector2(_origin.x, _panel_size.y - 16.0),
				msg, HORIZONTAL_ALIGNMENT_LEFT, -1, 18, col)


func _gui_input(event: InputEvent) -> void:
	if _bench_mode:
		return
	if event is InputEventMouseButton and event.pressed and event.button_index == MOUSE_BUTTON_LEFT:
		_click_at((event as InputEventMouseButton).position)


## 一次点击的落点处理。
func _click_at(pos: Vector2) -> void:
	if _item_done or _item_scrapped:
		# one_shot：这一件已经交付了（`item_finished` 已发），**不许再摆下一件**——
		# 主流程那边已经结算并回到打印态，这里再摆一件就是凭空多出来的一单活。
		if one_shot:
			return
		# 结算这一件
		_done_ms.append(_elapsed_ms)
		_done_clicks.append(_clicks)
		if _item_scrapped:
			_done_scrap += 1
		_start_item()
		return
	_clicks += 1
	var hit_group := -2  # -2 = 没点到任何格子
	for i in _blocks.size():
		if _cell_removed[i]:
			continue
		if _blocks[i].has_point(pos):
			hit_group = _cell_group[i]
			break
	if hit_group == -2:
		_misclicks += 1  # 点到空白
	elif hit_group == -1:
		_misclicks += 1  # 点到模型块（误击）
	else:
		# 点到某一组 → 整组消失
		for i in _cell_group.size():
			if _cell_group[i] == hit_group:
				_cell_removed[i] = true
		_groups_left -= 1
	# 拆完全部组 → 完成；否则检查误击率是否触发报废
	# 误击率 = 误击数 ÷ 本件总彩块数（用户口径，不随点击过程变分母）
	if _groups_left <= 0:
		_item_done = true
		if one_shot:
			# 主流程接入：拆完这一件就是交付，**不再摆下一件**。
			# 先发信号再 queue_redraw——订阅方可能会把整个面板隐藏/销毁。
			item_finished.emit(_clicks, _misclicks, _elapsed_ms)
			queue_redraw()
			return
	else:
		var ratio := PostProc.misclick_ratio(_misclicks, _difficulty)
		if ratio > PostProc.MISCLICK_RATIO_THRESHOLD:
			var rng := RandomNumberGenerator.new()
			rng.randomize()
			if rng.randf() < PostProc.SCRAP_PROBABILITY:
				_item_scrapped = true
				if one_shot:
					# 主流程下「报废 = 这一件重新来」：同一件、同一难度、重新摆格板。
					# 注意 `_start_item()` 会随机一个新难度——所以这里不能调它，
					# 要按**原难度**重摆（否则玩家会以为"报废了给我换了件活"）。
					_rebuild_same_item()
					queue_redraw()
					return
	queue_redraw()


func _process(delta: float) -> void:
	if _bench_mode or _item_done or _item_scrapped:
		return
	_elapsed_ms += delta * 1000.0
	queue_redraw()


## PR：把 bench 的 200 次结果跑出来。返回 [stats, [通过,理由]]。
## 由 `p1_verify._verify_postproc_bench()` 调用。
##
## `ms_per_group` 可覆盖——真人试玩时用秒表量一次"拆一组要多久"填进来，
## 得到的分布比默认 900ms 更可信（spike 的结论就靠这个数字）。
static func run_bench(n: int = 200, ms_per_group: float = PostProc.MS_PER_GROUP) -> Array:
	var stats := PostProc.bench_with(n, ms_per_group, [1, 1, 1, 1, 1], 20261215)
	return [stats, PostProc.bench_judge(stats)]
