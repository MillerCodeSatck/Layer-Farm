# SPDX-License-Identifier: GPL-3.0-or-later
## 原型 P1 主控：驱动 PrintJob 推进、把状态喂给 LayerStackView、处理三档切换与失败处置。
##
## 验收目标（docs/ROADMAP.md P1 / GDD 风险 4）：
##   ① 静看 60 秒不腻；
##   ② 三档速度的差异肉眼可辨；
##   ③ 失败（炒面）与四种处置都能闭环回主循环。
extends Node2D

## 现实 1 秒对应多少"游戏秒"。
## 整单 = 180 层 × 60 游戏秒 = 10800 游戏秒。
## 取 100 → 单次演示约 108 现实秒，既能看清逐层堆叠，又不至于让人等到放弃。
## 验收时若觉得太快看不清层，调小此值（如 60 → 180 秒）；这只是演出参数，
## 不影响任何平衡数值（失败判定按游戏秒计）。
const REAL_SECONDS_TO_GAME_SECONDS := 100.0

@onready var _view: LayerStackView = $LayerStackView
@onready var _status: Label = $UI/Root/Status
@onready var _hint: Label = $UI/Root/Hint
@onready var _tier_box: HBoxContainer = $UI/Root/TierBox
@onready var _action_box: HBoxContainer = $UI/Root/ActionBox

var _job: PrintJob
var _rng: RandomNumberGenerator
var _tier: PrintSpeedTier
var _tiers: Array[PrintSpeedTier] = []
var _watching: bool = false          ## 失败后是否处于"处置选择"状态
var _fail_layer: int = -1


func _ready() -> void:
	_rng = RandomNumberGenerator.new()
	_rng.randomize()

	_tiers = PrintSpeedTier.presets()
	_tier = _tiers[0]

	_build_tier_buttons()
	_start_job()
	# 一次性打印布局信息，便于排查"模型跑到右下角/过小"的问题
	if _view != null:
		_view._debug_dump_layout()
	# 验收辅助：带 --capture-frame=N 启动时，第 N 帧后把视口存成 PNG 并退出。
	# 这样做是因为外部屏幕截图会受窗口缩放/DPI 影响，不能作为验收依据。
	_setup_capture()


## 用 GDD §6.1 的字段口径构造任务；数值来自 res://data/prototype/。
## model.seconds_per_layer 是"游戏秒"（60 = 1 游戏秒代表 1 分钟农场时间），
## 再乘 GAME_SECONDS_PER_REAL_SECOND 换算成现实秒，使原型能在 1—2 分钟内演完 3 小时的一单。
func _start_job() -> void:
	var model := load("res://data/prototype/model_p1.tres")
	var printer := load("res://data/prototype/printer_p1.tres")
	var layers := 180
	var sec_per_layer := 60.0
	var fail_rate := 0.06
	if model != null:
		layers = int(model.layers)
		sec_per_layer = float(model.seconds_per_layer)
	if printer != null:
		fail_rate = float(printer.base_fail_rate)

	_job = PrintJob.new(layers, sec_per_layer, fail_rate)
	_job.set_rng(_rng)
	_job.failed_at_layer.connect(_on_failed)
	_job.start()
	if _view != null:
		_view.model_data = model
	_watching = false
	_fail_layer = -1
	_hide_actions()
	_refresh_status()


func _push_view_state() -> void:
	if _view == null:
		return
	_view.set_print_state(_job.progress_ratio(), _tier, _watching or _job.state == PrintJob.State.FAILED)


func _unhandled_input(event: InputEvent) -> void:
	if event.is_action_pressed(&"p1_tier_standard"):
		_switch_tier(&"standard")
	elif event.is_action_pressed(&"p1_tier_overdrive"):
		_switch_tier(&"overdrive")
	elif event.is_action_pressed(&"p1_tier_silent"):
		_switch_tier(&"silent")
	elif event.is_action_pressed(&"p1_restart"):
		_start_job()
	elif event.is_action_pressed(&"ui_cancel"):
		get_tree().quit()


func _switch_tier(tier_id: StringName) -> void:
	if not _job.is_active():
		return
	_tier = PrintSpeedTier.by_id(tier_id)
	_refresh_status()


func _on_failed(layer_index: int) -> void:
	_watching = true
	_fail_layer = layer_index
	_show_actions()
	_refresh_status()


func _refresh_status() -> void:
	if _status == null or _job == null:
		return
	var lines: Array[String] = []
	if _job.state == PrintJob.State.FAILED:
		lines.append("第 %d 层炒面了。" % _fail_layer)
	elif _job.state == PrintJob.State.DONE:
		lines.append("打完了。这一批可以收了。")
	else:
		lines.append("第 %d / %d 层" % [_job.current_layer(), _job.total_layers])
	lines.append("档位：%s" % _tier.display_name)
	lines.append("进度：%d%%" % int(_job.progress_ratio() * 100.0))
	_status.text = "\n".join(lines)
	_hint.text = "1 标准 · 2 过载 · 3 静默 · R 重打 · Esc 退出"


func _build_tier_buttons() -> void:
	if _tier_box == null:
		return
	for tier in _tiers:
		var b := Button.new()
		b.text = tier.display_name
		b.pressed.connect(_switch_tier.bind(tier.id))
		_tier_box.add_child(b)


func _show_actions() -> void:
	if _action_box == null:
		return
	for c in _action_box.get_children():
		c.queue_free()
	# 四选一：对应 GDD §4.1 的失败处置
	var options := [
		["维修", "耗时 + 耗材，进度保留一半"],
		["换喷嘴", "花钱，本局后续失败率下降"],
		["调参重打", "赌一次，成功则永久降低该机型失效率"],
		["弃单", "赔违约金，保住其他订单窗口"],
	]
	for opt in options:
		var b := Button.new()
		b.text = "%s" % opt[0]
		b.tooltip_text = opt[1]
		b.pressed.connect(_choose_action.bind(opt[0]))
		_action_box.add_child(b)
	_action_box.visible = true


func _hide_actions() -> void:
	if _action_box != null:
		_action_box.visible = false


func _choose_action(action: String) -> void:
	# 原型阶段只验证"能否闭环回到主循环"，經濟结算留 P5/P6
	match action:
		"弃单":
			_start_job()
		_:
			_start_job()


# --- 验收辅助：自动截图 -------------------------------------------------------

var _capture_frame: int = -1
var _capture_path: String = ""
var _capture_progress: float = -1.0
var _capture_fail: bool = false


## 解析命令行：--capture-frame=N --capture-path=P [--capture-progress=X]
func _setup_capture() -> void:
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--capture-frame="):
			_capture_frame = int(arg.get_slice("=", 1))
		elif arg.begins_with("--capture-path="):
			_capture_path = arg.get_slice("=", 1)
		elif arg.begins_with("--capture-progress="):
			_capture_progress = float(arg.get_slice("=", 1))
	if _capture_frame <= 0:
		return
	if _capture_path.is_empty():
		_capture_path = "user://capture.png"
	# --capture-fail：直接把任务标记为失败，用于验收炒面演出
	for arg in OS.get_cmdline_user_args():
		if arg == "--capture-fail":
			_capture_fail = true


func _process(delta: float) -> void:
	if _capture_frame > 0 and Engine.get_process_frames() >= _capture_frame:
		_capture_frame = -1
		_save_viewport_png(_capture_path)
		get_tree().quit()
		return
	if _capture_progress > 0.0 and _job != null:
		# 直接把任务推进到指定进度，便于抓取固定画面
		_watching = false
		_job.state = PrintJob.State.PRINTING
		_job.layer_progress = _capture_progress * float(_job.total_layers)
		_capture_progress = -1.0
	if _capture_fail and _job != null and _job.is_active():
		_on_failed(_job.current_layer())
		_capture_fail = false
	if _job == null:
		return
	if _job.is_active() and not _watching:
		_job.advance(delta * REAL_SECONDS_TO_GAME_SECONDS, _tier)
		_refresh_status()
	_push_view_state()


func _save_viewport_png(path: String) -> void:
	await RenderingServer.frame_post_draw
	var img := get_viewport().get_texture().get_image()
	var err := img.save_png(path)
	print("[capture] ", path, " err=", err, " size=", img.get_size())
