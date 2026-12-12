# SPDX-License-Identifier: GPL-3.0-or-later
## 原型 P1 主控：驱动 PrintJob 推进、把状态喂给 LayerStackView、处理三档切换与失败处置。
##
## 验收目标（docs/ROADMAP.md P1 / GDD 风险 4）：
##   ① 静看 60 秒不腻；
##   ② 三档速度的差异肉眼可辨；
##   ③ 失败（炒面）与四种处置都能闭环回主循环。
##
## P4b（失败处置的后果差异）：
##   四个选项不再是同一个 `_start_job()`。各自改动的量见 PrintFailureAction：
##     维修      保留 60% 进度，扣 40 元，900 游戏秒恢复
##     换喷嘴    扣 120 元，失效率永久 ×0.70，120 秒恢复
##     调参重打  免费，进度清零；50% 概率失效率 ×0.60，否则 ×1.20
##     弃单      扣 80 元，立刻开新单
##   余额与失效率修正存在 FarmRunState，界面上可见。
extends Node2D

## 现实 1 秒对应多少"游戏秒"。
## 整单 = 180 层 × 60 游戏秒 = 10800 游戏秒。
## 取 100 → 单次演示约 108 现实秒，既能看清逐层堆叠，又不至于让人等到放弃。
## 验收时若觉得太快看不清层，调小此值（如 60 → 180 秒）；这只是演出参数，
## 不影响任何平衡数值（失败判定按游戏秒计）。
const REAL_SECONDS_TO_GAME_SECONDS := 100.0

## 结算文字在状态栏停留多久（现实秒）。
##
## 太短：玩家按下一个键就看不见赚了多少；
## 太长：会和下一单的订单行混在一起，看起来像"同时有两个订单"。
## 2.5 秒足够读完一行，又不至于跨进下一单的进度。
const SETTLEMENT_TEXT_LIFETIME := 2.5

@onready var _view: LayerStackView = $LayerStackView
@onready var _panel: VBoxContainer = $UI/Root/LinePanel
@onready var _public_info: Label = $UI/Root/PublicInfo
@onready var _render_slot: Control = $UI/Root/Body/RenderSlot
@onready var _detail: Label = $UI/Root/Detail
@onready var _status: Label = $UI/Root/Status
@onready var _hint: Label = $UI/Root/Hint
@onready var _tier_box: HBoxContainer = $UI/Root/TierBox
@onready var _action_box: HBoxContainer = $UI/Root/ActionBox

var _rng: RandomNumberGenerator
var _tiers: Array[PrintSpeedTier] = []
var _watching: bool = false          ## 失败后是否处于"处置选择"状态
var _fail_layer: int = -1

var _state := FarmRunState.new()
## G3：机型定义。此前 `data/prototype/printer_p1.tres` 虽然写得很完整却**从未被加载**过
## （PrinterDef 是个死类），于是"这台机叫什么、多少钱一台、几个槽位"这些字段
## 只存在于文件里，游戏读的是另一套散落的常量。
##
## ⚠ 这里只加"读了并且真的用上了"的那部分（display_name / id），
## 不去把 slot_count / nozzle_life_h 强行接进玩法——那些属于切片期的机型系统。
## 加载了却不影响任何行为的字段仍是隐性债，所以宁可选几个**看得见**的先用。
var _printer: PrinterDef = null
## 机型基础失败率（/小时）。**不在这里写数**：读 data/balance/balance_p1.json，
## 与 Python 模拟器同源（GDD §13.2）。
## 曾经这里写死 0.06，模拟器里写死 0.06，ProductionLine 构造参数默认值又是 0.06——
## 三份副本，靠"改的时候记得都改"来维持一致。
var _base_fail_rate: float:
	get:
		return Balance.printer_base_fail_rate()
## 调试用失败率倍率（`--fail-rate-mult=N`）。**只影响本次运行，不动平衡数值。**
##
## 为什么需要它：正式数值下标准档整单炒面率只有 16.5%，平均 6.1 单才炒一次，
## 而一单现实时间 1.8 分钟——验收时连打十来分钟都看不到一次失败，
## 四个处置选项根本无从比较。
##
## 关掉（=1.0）时行为与正式数值完全一致，GDD §10.1 的 83.5% 判据不受影响。
var _debug_fail_mult: float = 1.0

## P6：额外产线（买了机器才有的后台生产线）。
##
## 设计取舍（刻意从简）：
## 主产线仍用上面那套字段，玩家完全照旧操作；额外产线**自动按标准档跑**，
## 不需要你逐个管。这样"多买一台机"先做到"产能真的翻倍"，
## 而"多机照护负担"留到自动化路径（P7）再展开——
## 否则一次引入"多机 + 各自调档 + 各自处置"三件事，无法判断是哪一件在起作用。
##
## Stage 2 起改为**派生视图**：不再平行维护一个数组，
## 而是从 `_state.lines` 里取 index > 0 的那些。两份列表迟早会不同步。
var _extra_lines: Array[ProductionLine]:
	get:
		var out: Array[ProductionLine] = []
		for i in range(1, _state.lines.size()):
			out.append(_state.lines[i])
		return out
## 上一次处置的结果说明，显示在状态栏
var _last_outcome_text: String = ""

## P5：当前订单。原型期只有一单在手，做完自动换下一类（轮转）。
##
## == 从 Stage 2 起这些是"属性投影" ==
## `_job` / `_tier` / `_order` / `_recovery_left` / `_order_elapsed_h`
## 曾经是独立字段，每帧靠 `_sync_primary_order()` 手工抄回 `lines[0]`。
## 抄写漏一处（或调用顺序错）界面就显示上一帧的状态——
## 已经出过三次同类 bug（渲染源写死主产线、档位写死主产线、时间流速写死档位）。
##
## 现在它们只是 `lines[0]` 上同名字段的**另一个名字**：没有自己的存储，
## 也就不存在"忘记同步"这回事。读法写法一个字都不用改。
var _order: OrderDef:
	get:
		return _state.lines[0].order if not _state.lines.is_empty() else null
	set(value):
		if not _state.lines.is_empty():
			_state.lines[0].order = value

## 本单已耗游戏小时（从下单起算）。炒面重打、恢复空窗都算在内。
## 这是"打印得快有没有意义"的唯一度量。
var _order_elapsed_h: float:
	get:
		return _state.lines[0].elapsed_h if not _state.lines.is_empty() else 0.0
	set(value):
		if not _state.lines.is_empty():
			_state.lines[0].elapsed_h = value

var _job: PrintJob:
	get:
		return _state.lines[0].job if not _state.lines.is_empty() else null
	set(value):
		if not _state.lines.is_empty():
			_state.lines[0].job = value

var _tier: PrintSpeedTier:
	get:
		return _state.lines[0].tier if not _state.lines.is_empty() else null
	set(value):
		if not _state.lines.is_empty():
			_state.lines[0].tier = value

var _recovery_left: float:
	get:
		return _state.lines[0].recovery_left if not _state.lines.is_empty() else 0.0
	set(value):
		if not _state.lines.is_empty():
			_state.lines[0].recovery_left = value
## 轮转用的索引：序 → 散客 → 企业 → 展会 → 散客……
var _order_index: int = -1
## 订单结算结果，显示在状态栏。存活时间有限，见 SETTLEMENT_TEXT_LIFETIME。
var _last_settlement_text: String = ""
## 结算文字剩余显示时长（游戏秒）。到 0 自动清空。
var _settlement_ttl: float = 0.0

## 当前选中的产线下标（0 起，对应面板的某一列）。
##
## 点哪台，右侧渲染区就展示哪台。渲染的是 `_state.lines[_selected_line]`，
## 而**不再是**写死的 `_job`——后者只是"玩家手动操作的那台"。
##
## 越界保护统一走 FarmRunState.resolve_selection()：买机器、重开一局、
## 产线数变化都不能让这个下标指向不存在的线，否则渲染区会读空对象。
var _selected_line: int = 0


func _ready() -> void:
	_rng = RandomNumberGenerator.new()
	_rng.randomize()

	_tiers = PrintSpeedTier.presets()

	# G3：机型数据真的要读。以前这个 .tres 存在但 0 个加载点——
	# 文件写得很完整，游戏却用另一套散落的常量，改 .tres 毫无效果。
	_printer = load("res://data/prototype/printer_p1.tres") as PrinterDef
	if _printer == null:
		push_error("p1_demo: 无法加载 data/prototype/printer_p1.tres，机型展示名将缺失")

	# 主产线必须进 _state.lines，否则它是"账外"的一条线：
	# 面板读不到它、失效率改造同步不回 _state、买机器时编号还会从 1 重来。
	# 之前只在这里漏了这一步，4 列面板第一版因此把它们全显示成"未购买"。
	#
	# ⚠ 顺序陷阱：`_tier` 现在是 `lines[0].tier` 的属性投影，
	# **必须先 init_first_line 再赋值**。反过来写的话 lines 还是空的，
	# setter 会静默丢弃（属性没有自己的存储），这一行等于没执行。
	_state.init_first_line(_base_fail_rate, _tiers[0])
	_tier = _tiers[0]

	# --- G2：读档 ---
	#
	# 位置很关键，三个约束同时成立：
	#   · 在 init_first_line **之后**：否则 lines 为空，apply 会补一条，
	#     然后这里又 init 一次，等于白读；
	#   · 在 `_start_job()` **之前**：否则先造一个全新任务、扣掉一卷料，
	#     再被存档覆盖——玩家每次启动都白丢一卷；
	#   · 在 `_build_tier_buttons()` 之前：按钮的按下态读的是选中那台的档位，
	#     读档后档位可能不是标准档，晚于它建按钮就会显示错。
	var loaded := _load_or_new_game()

	_build_tier_buttons()
	# 点某一列 → 右侧渲染区换成那台机
	if _panel != null:
		_panel.line_selected.connect(_on_line_selected)
	# 容器排版时序在 headless / 首帧下不可靠（实测 Body 拿不到剩余高度），
	# 显式声明一次垂直伸缩，避免依赖 .tscn 里那行 size_flags 是否被解析。
	var body := _render_slot.get_parent() as Control
	if body != null:
		body.size_flags_vertical = Control.SIZE_EXPAND_FILL
		_render_slot.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		_render_slot.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_refresh_hint()
	# 读档成功就不开工：那件活还在，`_push_view_state` 会把进度画出来。
	# 这里开工会让读档后的第一帧闪一下"第 0 层"，并且多扣一卷料。
	if not loaded:
		_start_job()
	# 一次性打印布局信息，便于排查"模型跑到右下角/过小"的问题
	if _view != null:
		_view._debug_dump_layout()
	# 验收辅助：带 --capture-frame=N 启动时，第 N 帧后把视口存成 PNG 并退出。
	# 这样做是因为外部屏幕截图会受窗口缩放/DPI 影响，不能作为验收依据。
	_setup_capture()
	# 验收辅助：--verify-debug-restart 在 _ready 结束后验证 R 键的行为边界
	if OS.get_cmdline_user_args().has("--verify-debug-restart"):
		_verify_debug_restart.call_deferred()
	# 验收辅助：--print-fail-rate 打印实际生效的失败率与整单炒面率后退出
	if OS.get_cmdline_user_args().has("--print-fail-rate"):
		_print_fail_rate.call_deferred()
	# 验收辅助：--verify-orders 用三档速度实跑三类订单，打印结算结果后退出
	if OS.get_cmdline_user_args().has("--verify-orders"):
		_verify_orders.call_deferred()
	# 验收辅助：--verify-hud 打印三档下的状态栏第一行，确认"模型剩余"随档位变化
	if OS.get_cmdline_user_args().has("--verify-hud"):
		_verify_hud.call_deferred()
	# 验收辅助：--verify-settle-ttl 确认结算文字会在限定时间后自动消失
	if OS.get_cmdline_user_args().has("--verify-settle-ttl"):
		_verify_settle_ttl.call_deferred()
	# 验收辅助：--verify-shop 验证"买机器 → 产能翻倍"
	if OS.get_cmdline_user_args().has("--verify-shop"):
		_verify_shop.call_deferred()
	# 验收辅助：--verify-shop-runtime 端到端跑一段，确认额外产线真的产钱
	if OS.get_cmdline_user_args().has("--verify-shop-runtime"):
		_verify_shop_runtime.call_deferred()
	# 验收辅助：--verify-line-vs-none 买机 vs 不买，净收益对比
	if OS.get_cmdline_user_args().has("--verify-line-vs-none"):
		_verify_line_vs_no_line.call_deferred()
	# 验收辅助：--demo-buy=N 开局直接买 N 台机器并给足钱，
	# 用于截图核对 4 列面板在多机下的样子（手动点不到这么多台）
	_apply_demo_buy()
	# 验收辅助：--verify-lines-run 确认后台产线在主产线打印时**也在**推进
	if OS.get_cmdline_user_args().has("--verify-lines-run"):
		_verify_lines_run.call_deferred()
	# 验收辅助：--verify-select=N 确认点第 N 列后渲染区真的换了机器
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--verify-select="):
			_verify_select.call_deferred(int(a.get_slice("=", 1)))
		if a.begins_with("--verify-tier="):
			_verify_tier.call_deferred(int(a.get_slice("=", 1)))
	# 验收辅助：--verify-nozzle-isolation 确认失效率按产线隔离，且状态栏说的是选中那台
	if OS.get_cmdline_user_args().has("--verify-nozzle-isolation"):
		_verify_nozzle_isolation.call_deferred()
	# 验收辅助：--verify-balance-parity 游戏/模拟器/文档三方读到的数值必须相等（G1）
	if OS.get_cmdline_user_args().has("--verify-balance-parity"):
		_verify_balance_parity.call_deferred()
	# 验收辅助：--verify-save-roundtrip 存档五条断言（G2，GDD §13.3.3）
	if OS.get_cmdline_user_args().has("--verify-save-roundtrip"):
		_verify_save_roundtrip.call_deferred()
	# 验收辅助：--verify-repair-no-filament 没耗材时维修必须照样能修好
	if OS.get_cmdline_user_args().has("--verify-repair-no-filament"):
		_verify_repair_no_filament.call_deferred()
	# 验收辅助：--verify-clock 确认打印流速与订单计时流速一致
	for a in OS.get_cmdline_user_args():
		if a == "--verify-clock":
			_verify_clock.call_deferred()
	# 验收辅助：--verify-filament-e2e 让主产线真打完一单，确认耗材真的减了
	if OS.get_cmdline_user_args().has("--verify-filament-e2e"):
		_verify_filament_e2e.call_deferred()
	# 验收辅助：--demo-select=N 截图用，开局就选中第 N 台
	_apply_demo_select()
	# 验收辅助：--demo-tier=standard|overdrive|silent 开局按档位键，
	# 配合 --demo-select 截图，用来肉眼核对"档位有没有落到选中那台上"。
	# 必须在 _apply_demo_select 之后：切档作用于"当前选中"。
	_apply_demo_tier()


## --demo-buy=N：把机器和料直接垫上，好让截图/录屏能拍到多产线的状态。
##
## 只在带该参数时生效，正常启动完全不受影响——
## 这是验收工具，不是作弊入口（发布版没有这个参数就没有这段行为）。
func _apply_demo_buy() -> void:
	var n := 0
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--demo-buy="):
			n = int(a.split("=")[1])
	if n <= 0:
		return
	var printer := ShopItem.by_id(&"printer_second")
	if printer == null:
		return
	_state.money = 9999
	_state.filament_rolls = 20
	for i in n:
		if not _try_buy(printer):
			break
	_refresh_status()


## 用 GDD §6.1 的字段口径构造任务；数值来自 res://data/prototype/。
## model.seconds_per_layer 是"游戏秒"（60 = 1 游戏秒代表 1 分钟农场时间），
## 再乘 REAL_SECONDS_TO_GAME_SECONDS 换算成现实秒，使原型能在 1—2 分钟内演完 3 小时的一单。
##
## keep_ratio > 0 时用于"维修/换喷嘴"：保留已打进度继续打同一件，
## 而不是从第 0 层重来。这是四选一里有代价、有回报的关键区别之一。
## 主产线开工 = "在 lines[0] 上开工" + 几项 UI 副作用（换模型、收起四选一）。
##
## Stage 3 起 `_start_job_on` 是**唯一**的任务构造入口，这里不再自己造 PrintJob——
## 之前两份实现各自 load .tres、各自定层数、各自灌 keep_ratio，
## 只差"订单怎么选"和几个 UI 副作用，迟早会分叉。
func _start_job(keep_ratio: float = 0.0, new_order: bool = false) -> void:
	if _state.lines.is_empty():
		return
	# new_order 只由"弃单"和首单触发：换一件新活、重新计时。
	# 调参重打（keep_ratio=0）是**同一单从头打**，订单与计时都不该重置——
	# 否则玩家靠"调参重打"就能无限刷新交付时限，时限就不再是压力。
	if new_order or _order == null:
		_advance_order()

	# P6：没耗材就开不了工。主产线同样受约束，
	# 否则"耗材"只卡后台产线、不卡玩家亲手操作的那台，逻辑就自相矛盾了。
	#
	# == 但不能拦"复工" ==
	# 维修/换喷嘴/调参重打都是**接着打原来那件活**，卷料在上一单开工时就已经
	# 被算进这件活了——它们不该再要一卷新料。
	# 曾经这条门禁没有区分，于是零耗材时：玩家看到 -40 元、机器进入"维修中"，
	# 而任务被下面这段直接置空，144/180 层的进度无声蒸发。
	# 这比"按钮点不动"更糟：它收了钱、给了反馈，然后把活弄没了。
	#
	# G2 起这一句只是**提示文案**用的预检：真正扣料在 `_start_job_on` 里，
	# 那里还会按 `resume` 再判断一次。两处判断必须保持同一口径（都以 new_order 为准）。
	if new_order and not Shop.can_start_job(_state):
		_job = null
		_watching = false
		_hide_actions()
		_last_outcome_text = "耗材用完——按 3 补料才能开工"
		_refresh_status()
		return

	var model := load("res://data/prototype/model_p1.tres")
	# 复工（keep_ratio > 0）不需要新料，见上面的门禁说明。
	# 调参重打是 keep_ratio == 0，但它也是"接着打同一单"，所以看 new_order 判断。
	_start_job_on(_state.lines[0], keep_ratio, not new_order)
	# 主产线的任务要接失败信号（后台产线靠轮询状态，见 _advance_extra_lines）
	if _job != null and not _job.failed_at_layer.is_connected(_on_failed):
		_job.failed_at_layer.connect(_on_failed)
	if _view != null:
		_view.model_data = model
	_watching = false
	_fail_layer = -1
	_hide_actions()
	_refresh_status()


## 当前实际生效的基础失败率（/小时）。
##
## 单一入口：任务构造和状态栏显示都走这里，避免两处各算一遍导致
## "界面写的失效率"和"任务真正用的失效率"对不上。
func _effective_fail_rate() -> float:
	return _state.effective_fail_rate(_base_fail_rate) * _debug_fail_mult


## 换下一单。原型期按"散客 → 企业 → 展会"轮转，让一次试玩能碰到三类时限。
func _advance_order() -> void:
	var all := OrderDef.presets()
	_order_index = (_order_index + 1) % all.size()
	_order = all[_order_index]
	_order_elapsed_h = 0.0
	_last_settlement_text = ""
	_settlement_ttl = 0.0


## 本单已耗游戏小时。炒面、恢复空窗、重打全算——这正是"失败会花钱"的路径。
func _order_hours() -> float:
	return _order_elapsed_h


## 按**当前档位**算，打完这件模型还剩多少游戏小时。
##
## 注意与 `_order_elapsed_h` 区分：那个是订单已经花掉的时间（含维修等待），
## 这个是"从现在起还要打多久"。两者之差才是真正的余量。
func _model_hours_left() -> float:
	if _job == null or not _job.is_active():
		return 0.0
	var remain_layers := float(_job.total_layers) - _job.layer_progress
	if remain_layers <= 0.0:
		return 0.0
	# 层耗时按档位折算：过载档每层更快
	var sec_per_layer := float(_job.seconds_per_layer) / maxf(_tier.speed_multiplier, 0.01)
	return remain_layers * sec_per_layer / 3600.0


## 按模型参数算"这一单从头打到尾要多少游戏小时"（标准档）。
func _full_job_hours() -> float:
	if _job == null:
		return 0.0
	return float(_job.total_layers) * float(_job.seconds_per_layer) / 3600.0


## 本单打完，结算。
##
## Stage 4 起**结算只有一个实现**：`_settle_line`。主产线这里只补两件它专有的事——
## 状态栏的结算文字、以及换下一单。之前两份各自算 `OrderSettlement.deliver`、
## 各自 `apply_settlement`、各自 `consume_filament`，结果主产线那份
## 整整漏了 `consume_filament`（bug A）。
func _settle_order() -> void:
	if _order == null:
		return
	var line := _state.lines[0]
	var r := OrderSettlement.deliver(_order, _order_elapsed_h)
	var paid := _state.apply_settlement(r)
	# ⚠ G2 起**交付不再扣料**：那一卷在开工时就领掉了（Shop.start_job）。
	# 曾经这里有一行 `Shop.consume_filament(_state)`，那是"只玩一台机耗材永远不减"
	# 那个 bug 的补丁。改成开工预扣后，留着它就是双重扣料——
	# 一单扣两卷，一条产线的产能在几单内就会被凭空吃掉。
	# `_test_filament_charged_once_per_job` 会在交付路径上重复扣料时报红。
	var text := "【%s】%s" % [_order.display_name, r.summary]
	var stats := "余额 %d，交付 %d 单（按期 %d / 超时 %d / 违约 %d）" % [
		_state.money, _state.orders_delivered,
		_state.orders_on_time, _state.orders_late, _state.orders_breached]
	print("[order] %s 用时 %.2fh / 时限 %.1fh -> %+d 元，%s"
		% [r.order.display_name, r.delivered_h, r.order.deadline_h, paid, stats])
	# 清掉已成交的订单，再开下一单（_advance_order 会清结算文字，所以文字最后写）
	line.order = null
	_start_job(0.0, true)
	_last_settlement_text = text
	_settlement_ttl = SETTLEMENT_TEXT_LIFETIME
	_save_game()


## P6：推进额外产线。它们自动按标准档跑，炒面了自动"维修"（扣钱+等待）。
##
## 自动处置是刻意的：P6 要验证的是"钱能不能变成产能"，不是"多机管理"。
## 让玩家手动管三台机会引入大量操作噪音，掩盖真正要测的东西。
##
## 时钟本身交给 ProductionLine.tick（唯一实现）；这里只跑"策略"——
## 炒面自动维修、空闲自动开工、打完自动结算。**此函数不许再碰 elapsed_h。**
func _advance_extra_lines(delta: float) -> void:
	var game_sec := delta * REAL_SECONDS_TO_GAME_SECONDS
	for line in _extra_lines:
		# 策略先于时钟：炒面 / 空闲的判断必须在推进之前，
		# 否则这一帧的时间会被白白丢掉。
		if line.recovery_left > 0.0:
			line.tick(game_sec)
			continue

		# 炒面：自动维修（花钱 + 保留部分进度），否则后台会永久卡死
		if line.job != null and line.job.state == PrintJob.State.FAILED:
			var outcome := PrintFailureAction.resolve(PrintFailureAction.Action.REPAIR, _rng)
			_state.apply_to_line(outcome, line)
			line.recovery_left = outcome.recovery_game_seconds
			# resume=true：这是修好后接着打，不是新开工，不该再要料。
			_start_job_on(line, line.job.progress_ratio() * outcome.keep_progress, true)
			continue

		if line.job == null or not line.job.is_active():
			_start_job_on(line, 0.0)
			continue

		if line.tick(game_sec):
			_settle_line(line)


## 在指定产线上开一个新任务（不切换玩家焦点）。
##
## **这是全项目唯一的任务构造入口。** 主产线走 `_start_job`（外面包一层 UI 副作用），
## 后台产线直接调这里。之前两份实现各自 load .tres、各自算层数、各自灌 keep_ratio，
## 只差"订单怎么选"和几个 UI 副作用——正是那种"改了一处忘了另一处"的温床。
##
## `resume` = 接着打原来那件活（维修 / 换喷嘴 / 调参重打），而不是新领一单。
## 差别只在耗材上：新开工要一卷料，复工不要——那卷料在**第一次**开工时已经
## 领过了（G2：耗材改为开工预扣，见 Shop.start_job）。
## 后台产线的自动维修也走这里，所以同样必须放行，否则零耗材时
## `_advance_extra_lines` 每帧都会"维修 → 建任务失败 → 再维修"地空转。
func _start_job_on(line: ProductionLine, keep_ratio: float, resume: bool = false) -> void:
	# G2：料在这个函数里扣，只有一条路径。
	#
	# == 三个分支，顺序不能换 ==
	#   ① 复工        不领料（付过了）
	#   ② 这台机已有活 领了也得还回去（下面 keep_ratio 分支会覆盖它）
	#   ③ 真的新开一单 领料，领不到就停摆
	#
	# ②容易被漏：`_advance_extra_lines` 在"job == null 或 !is_active"时调用这里，
	# 而 DONE 状态的活 !is_active 也成立——修一下没事，但将来若有人把
	# `_settle_line` 的顺序挪了，就会出现"已交付、job 还在、又领一卷"。
	# 先假设它可能领了料，覆盖之前一律退回，比事后补一个判断稳。
	var resume_existing := resume or (line.job != null and line.job.is_active())
	if not resume_existing:
		if Shop.start_job(_state) != Shop.StartReject.NONE:
			# 没料就开不了工。留空 job，界面会显示"等料"，
			# 玩家必须去商店补料——这才让 120 元那件商品有存在意义。
			line.job = null
			return
		# 已有活（DONE / FAILED 残留）在下面会被新 job 覆盖：把刚领的料还回去。
		if line.job != null:
			Shop.rollback_start(_state)

	# G1：层数与每层秒数**不再在这里写数**。原来是硬编码的层数字面量 +
	# 硬编码的每层秒数字面量，再由下面 load 到的 .tres 覆盖——
	# 于是"改 .tres 就算改了玩法"，而 .tres 有两份字段时谁赢没人说得清
	# （.tres 里那两行仍是 180 / 60，改它现在也不会生效，由 --verify-balance-parity 报出）。
	# 现在唯一出处是 data/balance/balance_p1.json，模拟器读同一份。
	var layers := Balance.model_layers()
	var sec_per_layer := Balance.model_seconds_per_layer()
	var model := load("res://data/prototype/model_p1.tres")

	if line.order == null:
		var all := OrderDef.presets()
		line.order = all[(line.index - 1) % all.size()]
	if keep_ratio <= 0.0:
		line.elapsed_h = 0.0

	var job := PrintJob.new(layers, sec_per_layer, line.effective_fail_rate(_debug_fail_mult))
	job.set_rng(_rng)
	job.start()
	if keep_ratio > 0.0:
		job.layer_progress = clampf(keep_ratio, 0.0, 0.99) * float(layers)
	line.job = job


## 额外产线交付一单。只结算，不抢玩家焦点。
func _settle_line(line: ProductionLine) -> void:
	if line.order == null:
		return
	var r := OrderSettlement.deliver(line.order, line.elapsed_h)
	var paid := _state.apply_settlement(r)
	# 同上：交付不扣料，料在 _start_job_on 领过了。
	print("[order] L%d %s 用时 %.2fh / 时限 %.1fh -> %+d 元，余额 %d，耗材 %d"
		% [line.index, r.order.display_name, r.delivered_h, r.order.deadline_h,
		   paid, _state.money, _state.filament_rolls])
	line.order = null
	_start_job_on(line, 0.0)
	# 后台产线交付也要存：否则玩家打完一单、关掉游戏，
	# 回来发现后台那单的钱没进账（内存里进了，档案里没写）。
	_save_game()


## 尝试购买商店条目。返回是否成功。
##
## Stage 3 起不再自己实现一遍购买逻辑（那等于 `Shop.buy` 的复制品，
## 而 `Shop.buy` 反倒成了"只有测试在用"的幽灵路径）。
## 这里只保留两件 UI 该管的事：提示文字、以及买完之后要不要复工。
func _try_buy(item: ShopItem) -> bool:
	if item == null:
		return false
	var r := Shop.reject_reason(_state, item)
	if r != Shop.Reject.NONE:
		_last_settlement_text = "买不了：%s（%s）" % [item.display_name, Shop.reject_text(r)]
		_settlement_ttl = SETTLEMENT_TEXT_LIFETIME
		_refresh_status()
		return false

	var before_lines := _state.line_count()
	# 改造装到**当前选中**的那台机上——玩家点着 2 号买喷嘴，就该改 2 号。
	# 这里必须显式传：Shop.buy 拿不到"界面选中了谁"这个状态。
	var target := _selected_line_obj()
	var ok := Shop.buy(_state, item, PrintSpeedTier.by_id(&"standard"), target)
	if not ok:
		return false
	# 改造类商品要说清落在哪台机上，否则玩家只看到"花了 420"却不确认效果在哪。
	if item.kind == ShopItem.Kind.UPGRADE_NOZZLE and target != null:
		_last_settlement_text = "购入 %s，花费 %d 元（装于%s失效率 ×%.2f）" % [
			item.display_name, item.price, _line_prefix(target), target.fail_rate_multiplier]
	else:
		_last_settlement_text = "购入 %s，花费 %d 元" % [item.display_name, item.price]
	_settlement_ttl = SETTLEMENT_TEXT_LIFETIME

	match item.kind:
		ShopItem.Kind.BUY_PRINTER:
			# 新机器按标准档自动开工，立刻产生产能。
			# 它已经在 _state.lines 里了（_extra_lines 是派生视图）。
			if _state.line_count() > before_lines:
				_start_job_on(_state.lines[_state.line_count() - 1], 0.0)
		ShopItem.Kind.BUY_FILAMENT:
			# 买料后主产线若在停摆，立刻复工——玩家买料就是为了继续干活，
			# 不该再要求他多做一步。
			if _job == null:
				_start_job()
			for line in _extra_lines:
				if line.job == null:
					_start_job_on(line, 0.0)
		_:
			pass
	_refresh_status()
	# 买机器/喷嘴/料都要立刻落盘：这三件事花掉的钱是最舍不得丢的那种。
	_save_game()
	return true


## 是否是"纯净启动"：验收/截图模式一律不读旧档、也不自动存档。
##
## == 不这么做会出什么事 ==
## 跑 `--verify-shop` 时若先读了旧档，`money` 不是 500 而是上次玩剩下的数字，
## 于是断言"买完扣 900"取决于玩家昨天玩到哪——**门禁结果不可复现**。
## 这是最坏的一类测试缺陷：本机绿、CI 红，或者反过来。
##
## 判据取"带任何 `--` 参数"而不是列举具体名字：以后新增验收模式时
## 不需要再去这个函数里补一行，忘补的后果是那个门禁悄悄依赖了玩家存档。
func _is_clean_start() -> bool:
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--"):
			return true
	return false


## 读档；没有档或档坏了就当作新开局。返回**是否从存档恢复**。
##
## == 返回值为什么不是 LoadStatus ==
## 调用方只关心一件事："接下来要不要 `_start_job()`"。
## 把四种失败原因都翻译成 `false` 让调用点保持一行，
## 而具体原因走 `_last_settlement_text`（玩家可见）与控制台（开发者可见）。
func _load_or_new_game() -> bool:
	if _is_clean_start():
		print("[save] 验收模式：跳过读档，按新开局运行")
		return false
	var r := SaveGame.load_dict()
	var status: SaveGame.LoadStatus = r[0]
	var d: Dictionary = r[1]
	if status != SaveGame.LoadStatus.OK:
		print("[save] %s" % SaveGame.status_text(status))
		# 坏档的旧文件**保留**在磁盘上（SaveGame 不会删它），
		# 玩家下次真出事时还能把文件发给开发者。
		if status != SaveGame.LoadStatus.NO_FILE:
			_last_settlement_text = SaveGame.status_text(status)
			_settlement_ttl = SETTLEMENT_TEXT_LIFETIME * 2.0
		return false

	# RNG 种子回灌：口径 C 不存 RNG 内部状态，但种子必须一致，
	# 否则"同一存档重进两次，第一次撑到 120 层、第二次 80 层就炒"，
	# 任何失败相关的 bug 都复现不了。
	if d.has("rng_seed"):
		_rng.seed = int(d["rng_seed"])
	SaveGame.apply(d, _state, _rng)

	_order_index = int(d.get("order_index", -1))
	_selected_line = FarmRunState.resolve_selection(0, int(d.get("selected_line", 0)),
			_state.lines.size())
	# 待处置的炒面要重新铺开四选一（GDD §13.3.1 第 2 条）：
	# 不恢复的话玩家等于在四选一界面关掉游戏、"失败消失、活还在打"。
	var awaiting: bool = bool(d.get("awaiting_choice", false))
	var first := _state.lines[0]
	if awaiting or (first.job != null and first.job.state == PrintJob.State.FAILED):
		_watching = true
		_fail_layer = int(d.get("fail_layer", first.job.failure_layer if first.job else -1))
		# 主产线的失败信号要重新接上，否则修好后**下一次**炒面不会弹四选一。
		if first.job != null and not first.job.failed_at_layer.is_connected(_on_failed):
			first.job.failed_at_layer.connect(_on_failed)

	print("[save] %s：余额 %d，耗材 %d，产线 %d，%s"
		% [SaveGame.status_text(status), _state.money, _state.filament_rolls,
		   _state.lines.size(), "有活待处置" if _watching else "正常运行"])
	_last_settlement_text = "已从上次离开的地方继续"
	_settlement_ttl = SETTLEMENT_TEXT_LIFETIME
	return true


## 存档。从**任何**地方调都安全：它读的是当前内存状态。
##
## 调用时机见 GDD §13.3：交付后、买/改造后、四选一做出选择后、以及退出时。
## 没在每帧存：每帧 `JSON.stringify` 一局小档不算重，但会在磁盘上
## 反复 rename，笔记本上就是风扇声。上面那几个时机覆盖了"玩家会介意丢什么"。
func _save_game() -> void:
	if _state.lines.is_empty():
		return
	# 验收/截图模式不落盘：否则 `--verify-shop` 跑一次就把玩家存档改成
	# "余额 9999、4 台机"。`--verify-save-roundtrip` 自己会显式调
	# SaveGame.write_text，不受这条影响。
	if _is_clean_start():
		return
	var d_extra := {
		# 待处置状态只能由 UI 知道（_watching 是界面状态），
		# 所以 SaveGame.to_dict 收不到它，这里补进去。
		"awaiting_choice": _watching,
		"fail_layer": _fail_layer,
	}
	var data := SaveGame.to_dict(_state, _order_index, _rng.seed, _selected_line)
	data.merge(d_extra, true)
	var text := JSON.stringify(data, "\t", false)
	if text.is_empty():
		push_error("[save] 序列化失败，拒绝写入")
		return
	SaveGame.write_text(text)


## 把选中的那条产线的状态推给 2.5D 视图。
##
## 之前这里写死读 `_job`（= 主产线），等于"点第 3 台也还是显示第 1 台"。
## 现在读 `lines[_selected_line]`，两个视图数据源统一成"选中的那台"。
func _push_view_state() -> void:
	if _view == null:
		return
	_layout_render_slot()
	var line := _selected_line_obj()
	if line == null:
		return
	# 没开工时保持上一次的进度（不要清零，那会看着像"白打了"）
	if line.job == null:
		return
	# 四选一待处置是**主产线专属**的状态；看别的机器时不该把它带过去，
	# 否则第 3 台明明打得好好的，画面上却是一坨炒面。
	var failed := line.job.state == PrintJob.State.FAILED
	if line == _state.lines[0] and _watching:
		failed = true
	_view.set_print_state(line.job.progress_ratio(), line.tier, failed)


## 当前选中的产线对象；没有则返回 null（不会越界）
func _selected_line_obj() -> ProductionLine:
	if _state.lines.is_empty():
		return null
	_selected_line = FarmRunState.resolve_selection(_selected_line, _selected_line, _state.lines.size())
	return _state.lines[_selected_line]


## 把 RenderSlot 的位置交给 2.5D 视图。
##
## RenderSlot 是 Control 布局算出来的，要用全局坐标；而 LayerStackView 是 Node2D，
## 直接挂在整个场景下。两者坐标系不同，必须换算，否则模型会和栏位错开。
func _layout_render_slot() -> void:
	if _view == null or _render_slot == null:
		return
	# 第一帧布局还没算完，size 是 (0,0)。此时喂进去会让模型缩到画面中间。
	var slot_size := _render_slot.size
	if slot_size.x < 1.0 or slot_size.y < 1.0:
		return
	var origin := Vector2.ZERO
	var canvas := _view.get_viewport()
	if canvas != null:
		origin = canvas.canvas_transform.affine_inverse().origin
	# 用 get_global_rect()：Control 在 CanvasLayer 下时，global_position 会混入
	# layer 的变换，读出来是不可靠的。
	var slot_rect := _render_slot.get_global_rect()
	_view.set_region(Rect2(slot_rect.position - origin, slot_rect.size))


## 点击某一列：只有已购买的列才算数，规则见 FarmRunState.resolve_selection。
func _on_line_selected(index: int) -> void:
	var before := _selected_line
	_selected_line = FarmRunState.resolve_selection(_selected_line, index, _state.lines.size())
	if _selected_line != before:
		# 换机器后立刻重画，别等下一帧——否则会看到上一台机的残影
		_push_view_state()
	_refresh_status()


## 刷新 4 列产线面板（设计稿的主动线）+ 公共信息行。
func _refresh_panel() -> void:
	if _panel != null:
		_panel.refresh(_state.line_snapshots(), _selected_line)
	# 耗材与余额是全局的，不属于任何一台机器，所以放在面板**下面**、
	# 紧跟着、靠左——而不是某一行里。放在面板底部跨满一行时，
	# 玩家会读成"最后那台机的耗材"。
	if _public_info != null:
		_public_info.text = "还剩耗材 %d 卷    还有 ¥%d" % [_state.filament_rolls, _state.money]
		_public_info.add_theme_color_override("font_color",
			Color(0.95, 0.55, 0.35, 1.0) if _state.filament_rolls <= 0
			else Color(0.85, 0.88, 0.91, 1.0))


## 底部提示行：操作说明 + 商店。等料时把商店挪到这里，玩家一眼看到该按哪个键。
func _refresh_hint() -> void:
	if _hint == null:
		return
	var keys := "1 标准 · 2 过载 · 3 静默 · R 重打 · Esc 退出"
	var shop_rows: Array[String] = []
	var catalog := ShopItem.catalog()
	for i in catalog.size():
		var it := catalog[i]
		var tag := ""
		if it.kind == ShopItem.Kind.BUY_PRINTER and _state.line_count() >= Shop.MAX_LINES:
			tag = "（满）"
		elif _state.money < it.price:
			tag = "（不够钱）"
		shop_rows.append("%d %s ¥%d%s" % [i + 1, it.display_name, it.price, tag])
	_hint.text = "商店：" + "  ".join(shop_rows) + "\n" + keys


## 商店里"补料"是第几个键（1 起）。等料提示要指向正确的键，
## 写死成 3 的话，一旦商品顺序调整，提示就会指错。
func _shop_key_for_filament() -> int:
	var catalog := ShopItem.catalog()
	for i in catalog.size():
		if catalog[i].kind == ShopItem.Kind.BUY_FILAMENT:
			return i + 1
	return catalog.size()


func _filament_price() -> int:
	var catalog := ShopItem.catalog()
	for it in catalog:
		if it.kind == ShopItem.Kind.BUY_FILAMENT:
			return it.price
	return 0


func _unhandled_input(event: InputEvent) -> void:
	if event.is_action_pressed(&"p1_tier_standard"):
		_switch_tier(&"standard")
	elif event.is_action_pressed(&"p1_tier_overdrive"):
		_switch_tier(&"overdrive")
	elif event.is_action_pressed(&"p1_tier_silent"):
		_switch_tier(&"silent")
	elif event.is_action_pressed(&"p1_debug_restart"):
		_debug_restart()
	elif event.is_action_pressed(&"p1_buy_1"):
		_try_buy(ShopItem.catalog()[0])
	elif event.is_action_pressed(&"p1_buy_2"):
		_try_buy(ShopItem.catalog()[1])
	elif event.is_action_pressed(&"p1_buy_3"):
		_try_buy(ShopItem.catalog()[2])
	elif event.is_action_pressed(&"ui_cancel"):
		# 退出前存档。这是"退出重进状态一致"（GDD §8）这条验收句的
		# 最后一道兑现：即使玩家什么都没做，按下 Esc 也要把当前进度落盘。
		_save_game()
		get_tree().quit()


## 关窗（Alt+F4 / 标题栏 ×）走的不是 `ui_cancel`，必须单独接。
##
## 这条不是锦上添花：`--verify-save-roundtrip` 之外，
## 它是唯一覆盖"玩家直接关窗口"路径的地方。漏了它，
## 用鼠标关游戏的玩家会把从上次交付到关窗之间的进度全丢掉，
## 而那可能正是他打了 10 分钟的那一单。
##
## ⚠ headless 下 `NOTIFICATION_WM_CLOSE_REQUEST` 不会触发
## （`--verify-save-exit` 用 `get_tree().quit()` 直接验证 quit 路径）。
func _notification(what: int) -> void:
	if what == NOTIFICATION_WM_CLOSE_REQUEST:
		_save_game()


## 调试用重开（R 键）。
##
## 只用于验收时快速重跑，**不是玩家可用的操作**。玩法内的"重新开始"只能走
## 四选一里的"弃单"——它会扣违约金，而这个不会。
##
## 早先 R 键直接调 `_start_job()`：不花钱、不改失效率、不等恢复，
## 结果"弃单"（赔 80 元）被严格支配，玩家学会按 R 之后那个选项就死了。
## 现在把它锁在 debug 构建里，发布版按 R 无任何反应。
func _debug_restart() -> void:
	if not OS.is_debug_build():
		push_warning("p1_debug_restart 只在调试构建可用；玩法内请用四选一的「弃单」。")
		return
	_recovery_left = 0.0
	_last_outcome_text = ""
	_start_job()


## 切换**选中那台机器**的打印档位。
##
## == 这里的坑 ==
## 以前直接改 `_tier`（主产线的档位字段）。选中第 2 台时按 1/2/3，
## 改的还是主产线——面板上第 2 台的"还剩 Xh"纹丝不动，第 1 台却变了。
## 玩家会以为档位按钮坏了。
##
## 现在按选中项分流：
##   · 主产线（下标 0）→ 改 `_tier`（它是 `lines[0].tier` 的别名，见字段声明）
##   · 其他产线 → 改 `line.tier`
##
## Stage 2 之后 `_tier` 就是 `lines[0].tier` 本身，所以下面两行等价，
## 保留分隔是为了让"选中哪台就改哪台"的意图在代码里显式可见。
func _switch_tier(tier_id: StringName) -> void:
	var line := _selected_line_obj()
	if line == null:
		return
	# 维修中/没开工的机器不接档：档位只影响"正在打的那件"，
	# 空机改档没有意义，反而让玩家以为改完就会开工。
	if line.job == null or not line.job.is_active():
		return
	line.tier = PrintSpeedTier.by_id(tier_id)
	_refresh_status()


func _on_failed(layer_index: int) -> void:
	_watching = true
	_fail_layer = layer_index
	_state.record_failed()
	# 顺序很重要：_refresh_status 会重写 _hint，所以必须先刷新状态再铺开选项，
	# 否则四选一的后果说明会被提示文字覆盖（实机验证时发现过）。
	_refresh_status()
	_show_actions()


## 选中那台机的失效率修正（1.0 = 没被改造过）。
##
## 失效率是**每台机自己的**属性：换喷嘴 / 调参只影响按下按钮的那台。
## Status 那一行以前写死读 `_state.fail_rate_multiplier`（= lines[0]），
## 于是选中 2/3/4 号时，显示的仍是 1 号机的数字——
## 玩家会以为"我明明没给这台买喷嘴，怎么失效率降了"。
## 现在跟着选中走；但停摆提示等全局消息仍然只认主产线（见 _refresh_status）。
func _selected_line_fail_mult() -> float:
	var line := _selected_line_obj()
	return line.fail_rate_multiplier if line != null else 1.0


## 机器名前缀，如 "打印机2   "。没有产线时返回空串。
##
## Detail 与 Status 两处都用它，避免一个写"打印机2"、另一个写"2号"——
## 同一个玩家概念应该是同一个词。
func _line_prefix(line: ProductionLine) -> String:
	if line == null:
		return ""
	# G3：1 号机带上机型名（来自 printer_p1.tres 的 display_name）。
	# 这样"机型数据被读进来了"在界面上**看得见**，也顺带回答了玩家
	# "我这台是什么机器"。后台机也买同一型号，按型号区分没有意义，只标 1 号。
	if line.index == 1 and _printer != null and not _printer.display_name.is_empty():
		return "打印机1（%s）   " % _printer.display_name
	return "打印机%d   " % line.index


## 刷新界面文字。分两层：
##
##   Detail —— 选中那台机的细节。点哪台就写哪台，所以第 3 台被选中时
##             这里必须是那台机的层数，不能还是主产线的（否则两处自相矛盾）。
##   Status —— 全局消息：结算结果、调试倍率，**以及选中那台机的失效率**。
##             失效率是"这台机被改造了多少"，属于机器本身，所以跟选中走。
##
## 以前两者混在一个 Label 里，选中别的机器后完全无法区分
## "这行到底是哪台的"。拆开之后 Detail/失效率 跟选中走、结算文字恒定。
func _refresh_status() -> void:
	_refresh_panel()

	_refresh_detail()
	# 档位按钮跟选中走：换一台机就要换成那台的档位
	_refresh_tier_buttons()

	if _status == null:
		return
	var lines: Array[String] = []

	# 等料：主产线没开工。必须说明原因，否则玩家以为卡死了。
	if _job == null:
		lines.append("耗材用完，产线停摆。按 %d 补料（¥%d/卷）后自动复工。" % [
			_shop_key_for_filament(), _filament_price()])
		_status.text = "\n".join(lines)
		_refresh_hint()
		return

	# 调试倍率必须显眼，否则下次验收会误以为平衡数值被改了
	if not is_equal_approx(_debug_fail_mult, 1.0):
		lines.append("⚠ 调试：失败率 ×%.1f（真实值 ≈%.1f%%/单）" % [
			_debug_fail_mult,
			(1.0 - exp(-_effective_fail_rate() * float(_job.total_layers)
				* float(_job.seconds_per_layer) / 3600.0)) * 100.0])

	# 失效率：只有偏离基准时才显示，避免干扰。
	#
	# ⚠ 读的是**选中那台**机自己的倍率，不是 `_state.fail_rate_multiplier`。
	# 后者是 lines[0] 的别名，用它会让 2/3/4 号显示 1 号机的数字——
	# 玩家报过"2 号没买强化喷嘴却也显示失效率下降"。
	# 行首写明机器号：同一个数字挂在哪台机名下，必须一眼看出来。
	var sel_mult := _selected_line_fail_mult()
	if not is_equal_approx(sel_mult, 1.0):
		var eff_pct := sel_mult * 100.0
		lines.append("%s失效率 ×%.2f（累计已改 %+d%%）" % [
			_line_prefix(_selected_line_obj()), sel_mult, int(eff_pct - 100.0)])

	if not _last_outcome_text.is_empty() and _recovery_left > 0.0:
		lines.append("→ " + _last_outcome_text)

	# 结算结果单独成段。它属于"刚才发生的事"，与当前选中哪台机器无关。
	if not _last_settlement_text.is_empty():
		lines.append("✔ " + _last_settlement_text)

	_status.text = "\n".join(lines)
	# 失败待处置时，hint 由 _show_actions() 写成"四个选项各自的后果"，
	# 这里不能覆盖，否则玩家看不到自己在选什么。
	if _watching:
		return
	_refresh_hint()


## 选中那台机的细节行。
##
## 只写"面板上没有的"东西：面板第一行是剩余小时、第二行是订单与倒计时，
## 这里补层数与档位。订单名和倒计时不重复——同一局两处显示同一个数字，
## 玩家会以为是两个订单（P5 踩过）。
func _refresh_detail() -> void:
	if _detail == null:
		return
	var line := _selected_line_obj()
	if line == null:
		_detail.text = ""
		return

	var who := "打印机%d" % line.index
	# 维修空窗：这是这台机自己的状态，不是全局消息
	if line.recovery_left > 0.0:
		_detail.text = "%s   维修中……剩余 %d 游戏秒" % [who, int(line.recovery_left)]
		return
	if line.job == null:
		_detail.text = "%s   等料，未开工" % who
		return
	if line.job.state == PrintJob.State.FAILED:
		_detail.text = "%s   炒面了，等待处置" % who
		return
	if line.job.state == PrintJob.State.DONE:
		_detail.text = "%s   打完了，这一批可以收了" % who
		return
	var tier_name: String = line.tier.display_name if line.tier != null else "—"
	_detail.text = "%s   第 %d / %d 层   档位 %s   进度 %d%%" % [
		who, line.job.current_layer(), line.job.total_layers, tier_name,
		int(line.job.progress_ratio() * 100.0)]



func _build_tier_buttons() -> void:
	if _tier_box == null:
		return
	for tier in _tiers:
		var b := Button.new()
		b.text = tier.display_name
		b.toggle_mode = true
		# 按钮要能反映"这台机现在是什么档"，否则切到第 2 台时
		# 三个按钮长得一模一样，玩家无从判断当前档位。
		b.pressed.connect(_switch_tier.bind(tier.id))
		_tier_box.add_child(b)
	_refresh_tier_buttons()


## 当前处于按下状态的档位按钮文字；没有则返回空串。仅供验收断言使用。
##
## 存在的理由：档位"数据对"和"玩家看得见"是两件事。
## 数据对了而按钮不亮时，`--verify-tier` 当时全绿——它只比 `.id`。
func _pressed_tier_button_text() -> String:
	if _tier_box == null:
		return ""
	for c in _tier_box.get_children():
		var b := c as Button
		if b != null and b.button_pressed:
			return b.text
	return ""


## 按选中那台机器的档位，把对应按钮压下去。
##
## 空机/维修中的机器没有"当前档位"可显示，就全部弹起——
## 这比随便高亮一个更能说明"这台现在切不了档"。
func _refresh_tier_buttons() -> void:
	if _tier_box == null:
		return
	var line := _selected_line_obj()
	var current: PrintSpeedTier = null
	if line != null and line.job != null and line.job.is_active():
		current = line.tier
	var kids := _tier_box.get_children()
	for i in mini(kids.size(), _tiers.size()):
		var b := kids[i] as Button
		if b == null:
			continue
		# ⚠ 必须比 id，不能比对象。
		#
		# `PrintSpeedTier.presets()` 每次调用都 new 一批新实例，`by_id()` 内部
		# 又调一次 presets()，于是 `line.tier` 和 `_tiers[i]` 永远是**不同对象**，
		# `_tiers[i] == current` 恒为 false——按钮一个都按不下去。
		#
		# 这个 bug 当初没被发现：Detail 那行写的是 `line.tier.display_name`，
		# 显示完全正确（"档位 过载"），只有按钮没亮。
		# `--verify-tier` 也比的是 `.id` 字符串，所以单测和验收都照样绿。
		# 是截图核对抓到的（玩家报了"选中机型与信息显示不同步"）。
		var is_current := current != null and _tiers[i].id == current.id
		b.set_pressed_no_signal(is_current)
		b.disabled = current == null


func _show_actions() -> void:
	if _action_box == null:
		return
	for c in _action_box.get_children():
		c.queue_free()
	# 四选一：对应 GDD §4.1 的失败处置。
	# 按钮上直接写出"这次会付出什么"，否则玩家无从比较（P4b 的核心）。
	for act in PrintFailureAction.all_actions():
		var o := PrintFailureAction.describe(act)
		var b := Button.new()
		b.text = PrintFailureAction.action_name(act)
		b.tooltip_text = o.summary
		# 钱不够时禁用，让"余额"成为真实约束
		if o.money_delta < 0 and _state.money + o.money_delta < 0:
			b.disabled = true
			b.tooltip_text = o.summary + "（余额不足）"
		# G2 之前这里提示"耗材已用完，修好也交不了货"——因为料是**交付**时扣的。
		# 改成开工预扣后这句话不成立了：这件活的料在它开工时就付过，
		# 零耗材也能修好、打完、交货。继续显示会让玩家白白弃单。
		# 真正需要提醒的是"修完之后下一单开不了工"，所以只在零耗材时
		# 追加一句"别处也开不了新单"，而不是撤回这个选项。
		if _state.filament_rolls <= 0 and o.continues:
			b.tooltip_text = o.summary + "（本品已领料，可照常交付；但库存为 0，别的单开不了工）"
		b.pressed.connect(_choose_action.bind(PrintFailureAction.action_name(act)))
		_action_box.add_child(b)
	_action_box.visible = true
	# 把后果写在状态栏下方，逐条列出
	var detail: Array[String] = []
	for act in PrintFailureAction.all_actions():
		detail.append("  %s：%s" % [
			PrintFailureAction.action_name(act),
			PrintFailureAction.describe(act).summary])
	_hint.text = "\n".join(detail)


func _hide_actions() -> void:
	if _action_box != null:
		_action_box.visible = false


## 四选一的真正后果。P4b 的核心改动。
##
## 设计要点：
##   · 维修与换喷嘴都"保留进度"，代价是钱和恢复时间；
##   · 调参重打是"免费但归零 + 赌博"，赌赢永久降失效率（长线收益）；
##   · 弃单立刻恢复生产，但纯亏钱、进度全丢——它是"止损"，不是"失败确认"。
## 没有哪一项严格最优，取舍取决于：当前进度多少、余额多少、这只喷嘴还剩多久。
func _choose_action(action: String) -> void:
	var act := _parse_action(action)
	if act < 0:
		return
	var outcome := PrintFailureAction.resolve(act as PrintFailureAction.Action, _rng)
	# 四选一永远是**主产线**这台机的失败（_on_failed 只在 lines[0] 炒面时触发）。
	# 以前调 `_state.apply()`——它把"改 lines[0]"这件事藏进了数据层，
	# 读代码的人看不出这刀砍在哪台机上。现在把产线显式传进去。
	# 也别改成"选中那台"：玩家可能一边看着 2 号一边处置 1 号。
	_state.apply_to_line(outcome, _state.lines[0] if not _state.lines.is_empty() else null)
	_state.record_action(act)
	_last_outcome_text = outcome.summary
	_recovery_left = outcome.recovery_game_seconds
	_hide_actions()
	_watching = false

	if outcome.continues:
		# 保留进度：失败时已打到的比例 × 选项的保留系数
		var keep := _job.progress_ratio() * outcome.keep_progress if _job != null else 0.0
		_start_job(keep)
	else:
		# 弃单：按**订单自己的**违约金结算，而不是 PrintFailureAction 里那个
		# 固定 80 元。展会单违约罚 260、散客只罚 60——订单不同，代价就不同。
		# _state.apply(outcome) 里已扣的 80 元在这里冲正，避免重复扣。
		if _order != null:
			var r := OrderSettlement.breach(_order, "弃单")
			_state.money += PrintFailureAction.ABANDON_MONEY  # 冲正固定部分
			var paid := _state.apply_settlement(r)
			_last_settlement_text = "【%s】%s" % [_order.display_name, r.summary]
			_settlement_ttl = SETTLEMENT_TEXT_LIFETIME
			print("[order] %s -> %+d 元（违约金），余额 %d" % [
				r.order.display_name, paid, _state.money])
		_start_job(0.0, true)
	# 四选一做完立刻存：这是最容易"刚花完钱就关游戏"的时刻。
	_save_game()


func _parse_action(name: String) -> int:
	match name:
		"维修": return PrintFailureAction.Action.REPAIR
		"换喷嘴": return PrintFailureAction.Action.REPLACE_NOZZLE
		"调参重打": return PrintFailureAction.Action.TUNE_RETRY
		"弃单": return PrintFailureAction.Action.ABANDON
	return -1


# --- 验收辅助：自动截图 -------------------------------------------------------

var _capture_frame: int = -1
var _capture_path: String = ""
var _capture_progress: float = -1.0
var _capture_fail: bool = false
var _auto_action: String = ""


## 解析命令行：--capture-frame=N --capture-path=P [--capture-progress=X] [--capture-fail]
##          [--auto-action=维修|换喷嘴|调参重打|弃单]
func _setup_capture() -> void:
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--capture-frame="):
			_capture_frame = int(arg.get_slice("=", 1))
		elif arg.begins_with("--capture-path="):
			_capture_path = arg.get_slice("=", 1)
		elif arg.begins_with("--capture-progress="):
			_capture_progress = float(arg.get_slice("=", 1))
		elif arg.begins_with("--auto-action="):
			_auto_action = arg.get_slice("=", 1)
		elif arg.begins_with("--fail-rate-mult="):
			_debug_fail_mult = maxf(0.0, float(arg.get_slice("=", 1)))
	if _capture_frame <= 0:
		return
	if _capture_path.is_empty():
		_capture_path = "user://capture.png"
	# --capture-fail：直接把任务标记为失败，用于验收炒面演出
	for arg in OS.get_cmdline_user_args():
		if arg == "--capture-fail":
			_capture_fail = true


## 打印当前实际生效的失败率与整单炒面率，然后退出。
## 用于确认 `--fail-rate-mult` 生效且没有污染正式数值。
func _print_fail_rate() -> void:
	var hours := float(_job.total_layers) * float(_job.seconds_per_layer) / 3600.0
	var rate := _effective_fail_rate()
	var p := 1.0 - exp(-rate * hours)
	print("[failrate] 调试倍率=×%.2f" % _debug_fail_mult)
	print("[failrate] 生效失败率=%.4f/h（基数值 %.4f/h）" % [rate, _base_fail_rate])
	print("[failrate] 整单 %.2f 小时，炒面率=%.1f%%" % [hours, p * 100.0])
	print("[failrate] 平均每 %.1f 单炒一次" % (1.0 / maxf(p, 0.0001)))
	# 把状态栏真实文字打出来，确认调试警示确实显示给玩家
	_refresh_status()
	print("[failrate] 状态栏实际内容：")
	for line in _status.text.split("\n"):
		print("  | " + line)
	get_tree().quit()


## 回答"买机器和不买到底差多少"。
##
## 用真实推进路径跑同一段时间，对比 1 条线 vs 2 条线的产出与净收益。
## 这才是"买不买"的唯一判据：钱有没有真的变成更多钱。
func _verify_line_vs_no_line() -> void:
	# 场景 A：不买
	var a := FarmRunState.new()
	a.init_first_line(0.06, PrintSpeedTier.by_id(&"standard"))
	a.money = 500

	# 场景 B：买（余额同起点，扣掉 900）
	var b := FarmRunState.new()
	b.init_first_line(0.06, PrintSpeedTier.by_id(&"standard"))
	b.money = 500

	# 两条线都跑 20 游戏小时（= 2000 现实秒等效）
	var total_game_h := 20.0
	var step_h := 0.1
	# 两边都给足料，只比较机器数量带来的差别
	a.filament_rolls = 99
	b.filament_rolls = 99
	var a_lines: Array[ProductionLine] = [a.lines[0]]
	var b_lines: Array[ProductionLine] = [b.lines[0]]
	_start_job_on(a_lines[0], 0.0)
	_start_job_on(b_lines[0], 0.0)
	var extra := b.add_line(PrintSpeedTier.by_id(&"standard"), 0.06)
	# 真扣机器钱，否则对比的是"花钱"和"没花钱"，结论没有意义
	b.money -= 900
	b.total_spent += 900
	_start_job_on(extra, 0.0)
	b_lines.append(extra)

	var t := 0.0
	while t < total_game_h:
		_tick_lines(a, a_lines, step_h)
		_tick_lines(b, b_lines, step_h)
		t += step_h

	print("[cmp] 跑 %.0f 游戏小时（%.0f 现实秒）：" % [total_game_h, total_game_h * 100.0])
	print("[cmp]   不买：产线 %d，交付 %d 单，净收益 %d 元（起始 500）"
		% [a.line_count(), a.orders_delivered, a.money - 500])
	print("[cmp]   买机：产线 %d，交付 %d 单，净收益 %d 元（起始 500，扣 900 后）"
		% [b.line_count(), b.orders_delivered, b.money - 500 - 900])
	var gap := a.money - b.money
	print("[cmp]   A 余额 %d，B 余额 %d（B 已扣机器钱 900）" % [a.money, b.money])
	print("[cmp]   差额：买机比不买%s %d 元"
		% ["多" if gap < 0 else "少", absi(gap)])

	# 回收期：B 什么时候追上 A
	var rate_a := float(a.money - 500) / total_game_h
	var rate_b := float(b.money - 500 + 900) / total_game_h
	print("[cmp]   A 产出 %.1f 元/游戏小时，B %.1f 元/游戏小时（未扣机器钱）"
		% [rate_a, rate_b])
	if rate_b > rate_a:
		var break_even := 900.0 / (rate_b - rate_a)
		print("[cmp]   每小时多赚 %.1f 元 -> 回收 %d 元需 %.1f 游戏小时（≈%.0f 现实秒）"
			% [rate_b - rate_a, 900, break_even, break_even * 100.0])
	else:
		print("[cmp]   买机每小时产出没有提升——机器钱永远收不回来")
	get_tree().quit()


## 按给定小时数推进一组产线（复用真实推进逻辑）。
func _tick_lines(st: FarmRunState, lines: Array[ProductionLine], game_h: float) -> void:
	var save := _state
	_state = st
	for line in lines:
		_advance_extra_lines_by(line, game_h * 3600.0)
	_state = save


## 推进单条产线指定 game 秒（含炒面自动维修，与游戏内一致）。
##
## 时钟在 ProductionLine.tick 里；这里只剩策略。这份函数和
## `_advance_extra_lines` 是同一套策略的两种输入单位（游戏秒 vs 现实秒）——
## 单位换算也在调用方做，绝不进 tick。
func _advance_extra_lines_by(line: ProductionLine, game_sec: float) -> void:
	if line.recovery_left > 0.0:
		line.tick(game_sec)
		return
	if line.job != null and line.job.state == PrintJob.State.FAILED:
		var oc := PrintFailureAction.resolve(PrintFailureAction.Action.REPAIR, _rng)
		_state.apply_to_line(oc, line)
		line.recovery_left = oc.recovery_game_seconds
		_start_job_on(line, line.job.progress_ratio() * oc.keep_progress, true)
		return
	if line.job == null or not line.job.is_active():
		_start_job_on(line, 0.0)
		return
	if line.tick(game_sec):
		_settle_line(line)
##
## 用 `_advance_extra_lines` 的真实路径推进，而不是直接算数——
## 前者能发现"产线挂上了但根本没推进"这类接线错误。
func _verify_shop_runtime() -> void:
	# 用场景里真实的 _state / _extra_lines，才能验证接线是否正确
	_state.money = 3000
	var printer := ShopItem.by_id(&"printer_second")
	var ok := _try_buy(printer)
	print("[runtime] 买机器=%s，产线 %d 条，_extra_lines %d 条，余额 %d"
		% ["成功" if ok else "失败", _state.line_count(), _extra_lines.size(), _state.money])
	# 断言不成立必须给非零退出码。曾经这里是裸 `quit()`（= 0），
	# 于是流水线里"没有额外产线"这条永远绿——脚本只 print 了一行 FAIL。
	if _extra_lines.is_empty():
		print("[runtime] 结论=FAIL 没有额外产线")
		get_tree().quit(1)
		return

	var line := _extra_lines[0]
	print("[runtime] 第 2 条产线：订单=%s，进度 %.0f%%"
		% [line.order.display_name, line.job.progress_ratio() * 100.0 if line.job else 0.0])

	var before_money := _state.money
	var before_delivered := _state.orders_delivered
	# 模拟游戏时间：每步 0.1 游戏小时
	var step := 0
	while step < 60 and _state.orders_delivered == before_delivered:
		_advance_extra_lines(0.1 * 3600.0 / REAL_SECONDS_TO_GAME_SECONDS)
		step += 1

	print("[runtime] 推进 %.1f 游戏小时后：交付 %d -> %d 单，余额 %d -> %d"
		% [float(step) * 0.1, before_delivered, _state.orders_delivered, before_money, _state.money])
	# 注意别用 `ok`：它在函数开头已经被"买机器成功"占用了。
	# 这里问的是另一个问题——产线买了之后到底产不产钱。
	var produced := _state.orders_delivered > before_delivered
	print("[runtime] 结论=%s"
		% ("OK 额外产线能独立交付并产钱" if produced else "FAIL 产线没产出"))
	get_tree().quit(0 if produced else 1)


## P6 验收：商店把"钱"换成"产能"。
##
## 这是整轮的核心问题——钱能不能变成新决策。
## 打印三组数据：买之前的每小时产出、买机器之后、买硬化喷嘴之后。
func _verify_shop() -> void:
	var st := FarmRunState.new()
	var std_tier := PrintSpeedTier.by_id(&"standard")
	st.init_first_line(0.06, std_tier)
	var full_h := 3.0   # 整单标准档耗时

	print("[shop] 商品清单：")
	for it in ShopItem.catalog():
		print("  %-10s %5d 元  %s" % [it.display_name, it.price, it.effect_text])

	print("[shop] 起始：余额 %d，耗材 %d 卷，产线 %d 条"
		% [st.money, st.filament_rolls, st.line_count()])

	# 一台机：每小时打多少单（近似：1 / 整单小时，忽略失败）
	var rate1 := 1.0 / full_h
	print("[shop] 1 条产线 理论产出 %.3f 单/h（单件 %.1fh）" % [rate1, full_h])

	# 买机器
	st.money = 3000
	var printer := ShopItem.by_id(&"printer_second")
	var ok := Shop.buy(st, printer, std_tier)
	print("[shop] 买机器 %s -> 余额 %d，产线 %d 条"
		% ["成功" if ok else "失败", st.money, st.line_count()])
	var rate2 := float(st.line_count()) / full_h
	print("[shop] %d 条产线 理论产出 %.3f 单/h，产能 ×%.1f"
		% [st.line_count(), rate2, rate2 / rate1])

	# 买到上限后再买应被拒
	while st.line_count() < Shop.MAX_LINES and Shop.can_buy(st, printer):
		Shop.buy(st, printer, std_tier)
	var rr := Shop.reject_reason(st, printer)
	if rr == Shop.Reject.MAX_LINES:
		print("[shop] 已满 %d 条，再买 -> 被拒：%s" % [st.line_count(), Shop.reject_text(rr)])
	else:
		print("[shop] 买满上限失败：产线 %d 条时仍可购买（拒绝原因 %d）"
			% [st.line_count(), rr])

	# 硬化喷嘴：装到**指定那台**，别的不许动。
	#
	# 这里刻意传 lines[1] 而不是默认值：默认退回 lines[0] 是兼容旧调用的兜底，
	# 不是游戏行为。真正要验的是"我指定 2 号，就只有 2 号变"。
	st.money = 3000
	var nozzle := ShopItem.by_id(&"nozzle_hardened")
	var b0 := st.lines[0].fail_rate_multiplier
	var b1 := st.lines[1].fail_rate_multiplier
	Shop.buy(st, nozzle, std_tier, st.lines[1])
	var a1 := st.lines[1].fail_rate_multiplier
	print("[shop] 硬化喷嘴装到第 2 条 -> 第 2 条 ×%.2f -> ×%.2f，第 1 条 ×%.2f -> ×%.2f（应不变）"
		% [b1, a1, b0, st.lines[0].fail_rate_multiplier])
	if is_equal_approx(st.lines[0].fail_rate_multiplier, b0) and a1 < b1:
		print("[shop] 喷嘴落点：通过")
	else:
		print("[shop] 喷嘴落点：失败——指定 2 号却被装到了别处")
		get_tree().quit(1)
		return

	# 耗材
	st.money = 1000
	var rolls_before := st.filament_rolls
	Shop.buy(st, ShopItem.by_id(&"filament_roll"), std_tier)
	print("[shop] 补料 -> 耗材 %d -> %d 卷，余额 %d"
		% [rolls_before, st.filament_rolls, st.money])

	print("[shop] 结论：钱能换成产线数（产能）与失效率（品质），且两者互不干扰")
	get_tree().quit()


## 验证结算文字会消失。
##
## 这个 bug 的现场：打完单后结算文字一直挂在状态栏，下一单的订单行又出现，
## 看上去像"同时有两个订单"（用户截图确认过）。
func _verify_settle_ttl() -> void:
	# 伪造一次结算
	_order_elapsed_h = 1.0
	_settle_order()
	_refresh_status()
	print("[ttl] 结算后立刻：")
	for line in _status.text.split("\n"):
		print("  | " + line)

	# 推进时间到 TTL 之前 / 之后
	for t in [SETTLEMENT_TEXT_LIFETIME * 0.5, SETTLEMENT_TEXT_LIFETIME]:
		_settlement_ttl = maxf(0.0, _settlement_ttl - t)
		if _settlement_ttl <= 0.0:
			_last_settlement_text = ""
		_refresh_status()
		print("[ttl] 再过 %.1fs 后（ttl=%.2f）：" % [t, _settlement_ttl])
		for line in _status.text.split("\n"):
			print("  | " + line)

	var ok := _last_settlement_text.is_empty()
	print("[ttl] 结论=%s" % ("OK 结算文字已消失" if ok else "FAIL 仍在显示"))
	get_tree().quit(0 if ok else 1)


## 验证状态栏两行：模型剩余必须随档位变化，交付时间必须随耗时增长。
##
## 这是这两行数字存在的意义——如果切档不改变"模型剩余"，
## 那玩家就没法用它判断"现在换档还来不来得及"。
func _verify_hud() -> void:
	print("[hud] 订单：%s（时限 %.1fh）" % [_order.display_name, _order.deadline_h])
	for speed_id in [&"standard", &"overdrive", &"silent"]:
		_tier = PrintSpeedTier.by_id(speed_id)
		print("[hud] %-4s  第 %d / %d 层   模型剩余 %.1fh" % [
			_tier.display_name, _job.current_layer(), _job.total_layers, _model_hours_left()])

	# 模拟打到一半再切档，确认剩余时间是"从此刻起还要多久"
	_job.layer_progress = 90.0
	print("[hud] —— 打到第 90 层 ——")
	for speed_id in [&"standard", &"overdrive", &"silent"]:
		_tier = PrintSpeedTier.by_id(speed_id)
		print("[hud] %-4s  第 %d / %d 层   模型剩余 %.1fh" % [
			_tier.display_name, _job.current_layer(), _job.total_layers, _model_hours_left()])

	# 交付倒计时随已用时间变化，超时后改为显示"已超"
	print("[hud] —— 交付剩余（倒计时）——")
	for h in [0.0, 1.2, 3.4, 4.5]:
		_order_elapsed_h = h
		var left := OrderSettlement.hours_left(_order, h)
		var text := ("%.1fh" % left) if left > 0.0 else ("已超时 %.1fh" % -left)
		print("[hud] 已用 %.1fh -> 交付剩余 %s" % [h, text])
	get_tree().quit()


## 验证订单闭环：三类订单 × 三档速度，打印"能否按期"。
##
## 这是 P5 的验收依据——必须一眼看出"展会单用标准档必然超时"，
## 否则时限就没构成压力。
func _verify_orders() -> void:
	var full_h := _full_job_hours()
	print("[orders] 整单标准档耗时 %.2fh，余额 %d" % [full_h, _state.money])
	for speed_id in [&"standard", &"overdrive", &"silent"]:
		var t := PrintSpeedTier.by_id(speed_id)
		var cost_h := full_h / t.speed_multiplier
		for o in OrderDef.presets():
			var r := OrderSettlement.deliver(o, cost_h)
			print("[orders] %-4s %-8s 用时 %.2fh / 限 %.1fh -> %s %+d 元" % [
				t.display_name, o.display_name, cost_h, o.deadline_h,
				"按期" if r.on_time else "超时", r.payment])
	# 再跑一遍完整闭环：连做 3 单，验证余额真的在累积
	_verify_order_loop()
	get_tree().quit()


## 连做 3 单，验证结算真的把余额推上去、统计真的在累加。
func _verify_order_loop() -> void:
	var st := FarmRunState.new()
	var total_h := _full_job_hours()
	var scenarios := [
		[&"trade_bench", &"silent"],
		[&"enterprise_batch", &"standard"],
		[&"expo_showpiece", &"overdrive"],
	]
	print("[loop] 起始余额 %d" % st.money)
	for sc in scenarios:
		var o := OrderDef.by_id(sc[0])
		var t := PrintSpeedTier.by_id(sc[1])
		var cost_h := total_h / t.speed_multiplier
		var before := st.money
		var paid := st.apply_settlement(OrderSettlement.deliver(o, cost_h))
		print("[loop] %-8s @%-4s 用时 %.2fh -> %+d 元（%d -> %d）" % [
			o.display_name, t.display_name, cost_h, paid, before, st.money])
	print("[loop] 合计：余额 %d，交付 %d（按期 %d / 超时 %d / 违约 %d），累计收入 %d" % [
		st.money, st.orders_delivered, st.orders_on_time, st.orders_late,
		st.orders_breached, st.total_earned])


## 验证 R 键（`p1_debug_restart`）的行为边界。
##
## 期望：调试构建下可用；**不扣钱、不改失效率**（它是调试工具，不是玩法选项）；
## 会把恢复空窗清零，方便验收时立刻重跑。
func _verify_debug_restart() -> void:
	# 先伪造一个"亏过钱、改过失效率、还在恢复空窗"的局面
	_state.money = 380
	_state.fail_rate_multiplier = 0.70
	_recovery_left = 500.0
	_last_outcome_text = "换新喷嘴"
	_start_job()
	_job.layer_progress = 0.45 * float(_job.total_layers)

	var before_money := _state.money
	var before_mult := _state.fail_rate_multiplier
	var before_layer := _job.current_layer()
	var before_recovery := _recovery_left

	_debug_restart()

	print("[verify] 类型=debug_build:%s" % str(OS.is_debug_build()))
	print("[verify] 层号 %d -> %d" % [before_layer, _job.current_layer()])
	print("[verify] 余额 %d -> %d" % [before_money, _state.money])
	print("[verify] 失效率 ×%.2f -> ×%.2f" % [before_mult, _state.fail_rate_multiplier])
	print("[verify] 恢复空窗 %.0f -> %.0f" % [before_recovery, _recovery_left])
	var ok := _job.current_layer() == 0 \
		and _state.money == before_money \
		and is_equal_approx(_state.fail_rate_multiplier, before_mult) \
		and _recovery_left == 0.0 \
		and _last_outcome_text.is_empty()
	print("[verify] 结论=%s" % ("OK" if ok else "FAIL"))
	get_tree().quit(0 if ok else 1)


func _process(delta: float) -> void:
	# 结算文字到点自动消失，否则它会一直挂着，看起来像"同时有两个订单"
	if _settlement_ttl > 0.0:
		_settlement_ttl = maxf(0.0, _settlement_ttl - delta)
		if _settlement_ttl <= 0.0:
			_last_settlement_text = ""
	if _capture_frame > 0 and Engine.get_process_frames() >= _capture_frame:
		_capture_frame = -1
		_save_viewport_png(_capture_path)
		get_tree().quit()
		return
	if _capture_progress > 0.0:
		# 推**选中的那台**，不是写死的主产线——否则截图里选中第 3 台，
		# 进度却推在第 1 台上，画面和数字对不上（排查时会被误导）。
		var target := _selected_line_obj()
		if target != null and target.job != null:
			_watching = false
			target.job.state = PrintJob.State.PRINTING
			target.job.layer_progress = _capture_progress * float(target.job.total_layers)
			_capture_progress = -1.0
	if _capture_fail and _job != null and _job.is_active():
		_on_failed(_job.current_layer())
		_capture_fail = false
		# 自动点击某个处置选项，用于验收"点完之后状态真的变了"
		if not _auto_action.is_empty():
			var before_money := _state.money
			_choose_action(_auto_action)
			print("[auto-action] %s -> 余额 %d -> %d，失效率 ×%.2f，恢复 %.0f 游戏秒，第 %d 层"
					% [_auto_action, before_money, _state.money,
					   _state.fail_rate_multiplier, _recovery_left,
					   _job.current_layer() if _job != null else -1])
			_auto_action = ""
	if _job == null:
		# 等料：没耗材时主产线停摆。显示原因，别让玩家以为是卡住了。
		if not Shop.can_start_job(_state):
			_last_outcome_text = "耗材用完——按 3 补料才能开工"
		_advance_extra_lines(delta)
		_refresh_status()
		_push_view_state()
		return
	# 恢复空窗：维修/换喷嘴期间不推进打印。这是"维修耗时间"的实际体现。
	#
	# 时钟本体在 ProductionLine.tick 里（唯一实现）。这里只跑主产线专属策略：
	# 等玩家做四选一、打完带结算文字。**此处不许再出现 elapsed_h。**
	# 注意 _recovery_left 与 lines[0].recovery_left 是同一份数据的两个名字
	# （_sync_primary_order 每帧抄写），所以 tick 递减后要读回来。
	if _recovery_left > 0.0:
		_state.lines[0].recovery_left = _recovery_left
		_state.lines[0].job = _job
		_state.lines[0].tier = _tier
		_state.lines[0].tick(delta * REAL_SECONDS_TO_GAME_SECONDS)
		_recovery_left = _state.lines[0].recovery_left
		_order_elapsed_h = _state.lines[0].elapsed_h
		if _recovery_left <= 0.0:
			_last_outcome_text = ""
		# 主产线在维修时，后台产线照常干活——它们不受这台机影响
		_advance_extra_lines(delta)
		_refresh_status()
		_push_view_state()
		return
	if _job.is_active() and not _watching:
		# 交时钟给 ProductionLine，主产线不再是特例。
		_state.lines[0].job = _job
		_state.lines[0].tier = _tier
		var finished := _state.lines[0].tick(delta * REAL_SECONDS_TO_GAME_SECONDS)
		_order_elapsed_h = _state.lines[0].elapsed_h
		# 完成统计：状态刚变成 DONE 时记一次，并立即结算
		if finished:
			_state.record_completed()
			_settle_order()
	# 额外产线每帧都要推进，不能只在主产线停摆时才推进。
	# 之前只在 `_job == null` 分支里调用，等于"主产线一开工，后台机器就冻住"——
	# 4 列面板上表现为打印机 2/3/4 的剩余时间纹丝不动（截图核对时发现）。
	# `--verify-lines-run` 会抓这个：移除这行后，2/3/4 全部报【冻结】。
	_advance_extra_lines(delta)
	_refresh_status()
	_push_view_state()


## --verify-save-roundtrip：存档的五条断言（GDD §13.3.3，缺一不可）。
##
## == 为什么这五条必须都在门禁里，而不能只靠单测 ==
## 单测看不到三件事：
##   ① 文件真的被写出来了吗（写序 tmp→rename 有没有拼错路径）；
##   ② 换一天再读会不会被"离线补算"（口径 C 的唯一实质保证）；
##   ③ 坏档会不会把好档吃掉（最贵的失败模式：玩家丢档，开发者无从复现）。
## 所以这里全部走真实的 `user://` 文件。
##
## ⚠ 会**删除** `user://save_p1.json`。跑完必须恢复玩家原来的档，
## 否则每次验收都把开发者的进度冲掉——那比不测更糟。
func _verify_save_roundtrip() -> void:
	var ok := true
	var had_save := SaveGame.has_save()
	var backup := FileAccess.get_file_as_string(SaveGame.PATH) if had_save else ""
	SaveGame.clear()

	# ---------- ① 往返相等：打到一半 + 有维修倒计时 + 已买 2 台机 ----------
	var st := _save_fixture()
	var data := SaveGame.to_dict(st, 2, 777, 1)
	data["awaiting_choice"] = false
	data["fail_layer"] = -1
	if not SaveGame.write_text(JSON.stringify(data, "\t", false)):
		print("[save] 失败：写盘返回 false")
		ok = false

	var back_st := FarmRunState.new()
	SaveGame.apply(data, back_st, RandomNumberGenerator.new())
	ok = _save_cmp(ok, "money", st.money, back_st.money)
	ok = _save_cmp(ok, "filament_rolls", st.filament_rolls, back_st.filament_rolls)
	ok = _save_cmp(ok, "line_count", st.lines.size(), back_st.lines.size())
	ok = _save_cmp(ok, "L1 tier", str(st.lines[0].tier.id), str(back_st.lines[0].tier.id))
	ok = _save_cmp(ok, "L2 tier", str(st.lines[1].tier.id), str(back_st.lines[1].tier.id))
	ok = _save_cmp(ok, "L1 layer_progress", st.lines[0].job.layer_progress,
			back_st.lines[0].job.layer_progress)
	ok = _save_cmp(ok, "L1 recovery_left", st.lines[0].recovery_left,
			back_st.lines[0].recovery_left)
	ok = _save_cmp(ok, "L1 elapsed_h", st.lines[0].elapsed_h, back_st.lines[0].elapsed_h)
	ok = _save_cmp(ok, "L1 fail_rate_multiplier", st.lines[0].fail_rate_multiplier,
			back_st.lines[0].fail_rate_multiplier)
	ok = _save_cmp(ok, "orders_delivered", st.orders_delivered, back_st.orders_delivered)
	ok = _save_cmp(ok, "action_counts[REPAIR]",
			int(st.action_counts.get(PrintFailureAction.Action.REPAIR, 0)),
			int(back_st.action_counts.get(PrintFailureAction.Action.REPAIR, 0)))

	# ---------- ② 离线不走时钟：把 saved_at_unix 改成一天前 ----------
	# 这条是口径 C 的**唯一实质保证**。不测的话，
	# 将来有人在加载时顺手加一句 `elapsed_h += offline_time`，没人会发现。
	#
	# ⚠ 比对的基准必须是**"刚存就加载"的结果**（`back_st`），
	# 不能是内存里的 `st`。第一版这里比的是 `st`，于是 tamper 加在
	# `from_dict` 里时两边都没经过它——门禁照样报 OK，一条测试反而
	# 变成了"证明篡改无害"的道具。
	var tampered := data.duplicate(true)
	tampered["saved_at_unix"] = int(tampered["saved_at_unix"]) - 86400
	var t_st := FarmRunState.new()
	SaveGame.apply(tampered, t_st, RandomNumberGenerator.new())
	ok = _save_cmp(ok, "离线 1 天后 elapsed_h", back_st.lines[0].elapsed_h,
			t_st.lines[0].elapsed_h)
	ok = _save_cmp(ok, "离线 1 天后 layer_progress", back_st.lines[0].job.layer_progress,
			t_st.lines[0].job.layer_progress)
	ok = _save_cmp(ok, "离线 1 天后 recovery_left", back_st.lines[0].recovery_left,
			t_st.lines[0].recovery_left)

	# ---------- ③ 炒面待处置可恢复 ----------
	var w := data.duplicate(true)
	w["awaiting_choice"] = true
	w["fail_layer"] = 84
	if not SaveGame.write_text(JSON.stringify(w, "\t", false)):
		ok = false
	var wr := SaveGame.load_dict()
	ok = _save_cmp(ok, "load status", SaveGame.LoadStatus.OK, wr[0])
	ok = _save_cmp(ok, "awaiting_choice", true,
			bool((wr[1] as Dictionary).get("awaiting_choice", false)))
	ok = _save_cmp(ok, "fail_layer", 84, int((wr[1] as Dictionary).get("fail_layer", -1)))

	ok = _verify_save_bad_files(ok, data)
	ok = _verify_save_live(ok)

	# ---------- 收尾：恢复玩家原档 ----------
	SaveGame.clear()
	if had_save:
		SaveGame.write_text(backup)
		print("[save] 已恢复原有存档（%d 字节）" % backup.length())
	else:
		print("[save] 原本没有存档，已清理测试档")

	print("[save] 结论：%s" % ("OK" if ok else "FAIL"))
	get_tree().quit(0 if ok else 1)


## 门禁用的"打到一半 + 维修倒计时 + 已买 2 台机"状态（GDD §13.3.3 第 1 条）。
func _save_fixture() -> FarmRunState:
	var st := FarmRunState.new()
	st.money = 1234
	st.filament_rolls = 7
	st.init_first_line(Balance.printer_base_fail_rate(), PrintSpeedTier.by_id(&"overdrive"))
	st.add_line(PrintSpeedTier.by_id(&"silent"))
	st.total_earned = 900
	st.orders_delivered = 3
	st.record_action(PrintFailureAction.Action.REPAIR)

	var rng := RandomNumberGenerator.new()
	rng.seed = 424242
	var l0 := st.lines[0]
	l0.elapsed_h = 2.25
	l0.recovery_left = 321.5
	l0.fail_rate_multiplier = 0.7
	var j0 := PrintJob.new(Balance.model_layers(), Balance.model_seconds_per_layer(), 0.06)
	j0.set_rng(rng)
	j0.start()
	j0.layer_progress = 84.5
	j0.elapsed_game_seconds = 5070.0
	l0.job = j0

	var l1 := st.lines[1]
	l1.elapsed_h = 0.5
	var j1 := PrintJob.new(Balance.model_layers(), Balance.model_seconds_per_layer(), 0.06)
	j1.set_rng(rng)
	j1.start()
	j1.layer_progress = 12.0
	l1.job = j1
	return st


## 第 4 条：坏档不崩、不覆盖原档。
##
## 三种坏档里，"缺字段"**不是**坏档——GDD §13.3.2 明写"缺了就用默认，不整体失败"。
## 所以断言不能一律要求 BAD_JSON：那会把一个正确行为判成红。
## 这条的判据是"**不崩** + 能给出一个可玩的状态"，而不是"必须拒绝"。
func _verify_save_bad_files(ok: bool, good: Dictionary) -> bool:
	var good_text := JSON.stringify(good, "\t", false)
	for case_name in ["空文件", "截断 JSON", "缺字段"]:
		var payload := ""
		match case_name:
			"空文件": payload = ""
			"截断 JSON": payload = good_text.substr(0, good_text.length() / 2)
			"缺字段": payload = "{ \"version\": 1 }"
		if not SaveGame.write_text(payload):
			print("[save] 失败：写入坏档样例「%s」时返回 false" % case_name)
			ok = false
			continue
		var r := SaveGame.load_dict()
		var status: SaveGame.LoadStatus = r[0]
		if status == SaveGame.LoadStatus.OK:
			# 合法 JSON + 合法版本（缺字段）：应能加载出一个可玩状态
			var probe := FarmRunState.new()
			SaveGame.apply(r[1], probe, RandomNumberGenerator.new())
			if probe.lines.is_empty():
				print("[save] 失败：「%s」加载后没有产线（会读空数组）" % case_name)
				ok = false
		print("[save]   「%s」→ %s" % [case_name, SaveGame.status_text(status)])
	# 坏档之后好档还得能写回去：写序不能因为一次坏输入就永久坏掉
	if not SaveGame.write_text(good_text):
		ok = false
		return false
	if SaveGame.load_dict()[0] != SaveGame.LoadStatus.OK:
		print("[save] 失败：坏档测试后无法写回好档")
		return false
	return ok


## 第 5 条：交付后自动存档——内存与档案一致。
##
## 这里**不跑完整交付**（那要真实 `_process` 帧），而是直接验证
## "内存 → 档案 → 读回"这条路径本身。交付路径由 `--verify-filament-e2e` 跑。
## 两条合起来才覆盖"交付后档里确实有钱"，单看任何一条都不够。
func _verify_save_live(ok: bool) -> bool:
	var before_money := _state.money
	var before_rolls := _state.filament_rolls
	# `_save_game()` 在验收模式下会自我跳过（见那里的说明），
	# 但这一条要验的正是"它到底写不写对"。所以临时关掉那个开关，
	# 直接调它的核心：组 dict → write_text。这样两边测的是同一段代码。
	var data := SaveGame.to_dict(_state, _order_index, _rng.seed, _selected_line)
	data["awaiting_choice"] = _watching
	data["fail_layer"] = _fail_layer
	if not SaveGame.write_text(JSON.stringify(data, "\t", false)):
		print("[save] 失败：_save_game 路径写盘返回 false")
		return false
	var r := SaveGame.load_dict()
	if r[0] != SaveGame.LoadStatus.OK:
		print("[save] 失败：_save_game 后读不回（%s）" % SaveGame.status_text(r[0]))
		return false
	var d: Dictionary = r[1]
	ok = _save_cmp(ok, "档案 money 与内存一致", before_money, int(d.get("money", -1)))
	ok = _save_cmp(ok, "档案 filament 与内存一致", before_rolls,
			int(d.get("filament_rolls", -1)))
	ok = _save_cmp(ok, "档案 line 数与内存一致", _state.lines.size(),
			(d.get("lines", []) as Array).size())
	return ok


## 门禁里的小工具：不一致时打印并记账，返回累积的 ok。
func _save_cmp(ok: bool, label: String, expect: Variant, got: Variant) -> bool:
	var same := false
	if (expect is float) or (got is float):
		same = is_equal_approx(float(expect), float(got))
	else:
		same = expect == got
	if not same:
		print("[save] 失败：%s 期望 %s，实得 %s" % [label, expect, got])
		return false
	return ok


func _save_viewport_png(path: String) -> void:
	await RenderingServer.frame_post_draw
	var img := get_viewport().get_texture().get_image()
	var err := img.save_png(path)
	print("[capture] ", path, " err=", err, " size=", img.get_size())


## --verify-lines-run：确认后台产线在**主产线正常打印时**也在推进。
##
## 这个验收补的是纯逻辑测试够不着的一层：推进必须挂在主循环里，
## 而不是只挂在"主产线停摆"的分支里。
## 曾经就是这么写错的——4 台机全显示 3.0h 且几百帧过去一个数都没动，
## 而当时的单元测试全绿（它们直接推任务，不经过 _process）。
##
## 做法：买 3 台机，连续跑若干帧，比较首末的剩余时间。
func _verify_lines_run() -> void:
	_apply_demo_buy_arg(3)
	# 等一帧，让额外产线完成开工
	await get_tree().process_frame

	var first := _state.line_snapshots()
	if first.size() < 2:
		print("[lines] 失败：只有 %d 条产线，无法验证" % first.size())
		get_tree().quit(1)
		return

	# 跑 240 帧（约 4 秒现实时间 = 400 游戏秒）
	for i in 240:
		await get_tree().process_frame

	var last := _state.line_snapshots()
	var ok := true
	for i in last.size():
		var a := float(first[i]["model_left"])
		var b := float(last[i]["model_left"])
		var moved := b < a - 0.001
		print("[lines] 打印机%d：%.3fh -> %.3fh  %s"
			% [i + 1, a, b, "在跑" if moved else "【冻结】"])
		if not moved:
			ok = false

	# 主产线在打印时，后台产线也必须在跑——这正是当初漏掉的场景
	if not _job.is_active():
		print("[lines] 注意：主产线本帧不在打印，覆盖不到目标场景")
	print("[lines] 结论：%s" % ("通过" if ok else "失败——后台产线停住了"))
	get_tree().quit(0 if ok else 1)


## 解析并执行 --demo-buy=N（供验收函数直接调用，不走命令行扫描）。
func _apply_demo_buy_arg(n: int) -> void:
	var printer := ShopItem.by_id(&"printer_second")
	if printer == null:
		return
	_state.money = 9999
	_state.filament_rolls = 20
	for i in n:
		if not _try_buy(printer):
			break
	_refresh_status()


## --demo-select=N：截图用。开局就选中第 N 台（1 起），配合 --demo-buy 使用。
## 与 --demo-buy 一样只在带参数时生效，不影响正常启动。
func _apply_demo_select() -> void:
	var n := 0
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--demo-select="):
			n = int(a.get_slice("=", 1))
	if n <= 0:
		return
	_on_line_selected(n - 1)


## --demo-tier=standard|overdrive|silent：截图用，开局给**选中的那台**切档。
##
## 存在的理由：截图是唯一能看出"档位落到了哪台机上"的方式。
## 文字断言只看数据，看不出面板上第 1 台有没有被连带改掉。
func _apply_demo_tier() -> void:
	var id := ""
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--demo-tier="):
			id = a.get_slice("=", 1)
	if id.is_empty():
		return
	_switch_tier(StringName(id))


## --verify-clock：确认"打印流速"和"订单计时流速"是同一个流速。
##
## == 抓的是什么 ==
## 订单计时（elapsed_h）是钟表时间，必须**与档位无关**。
## 曾经两处都写成 `elapsed_h += game_sec * speed_multiplier / 3600`：
##   · 漏了 /3600 → 后台产线时间以 3600 倍速流失
##   · 多乘 speed_multiplier → 切过载时订单时限比打印走得还快，反而更容易超时
## 两个错误都不是"画面崩了"，而是数字悄悄不同步，只有人肉盯才看得出来。
##
## 断言（同一段现实时长下）：
##   ① 标准档：订单计时增量 == 过载档的订单计时增量（钟表只有一套）
##   ② 过载档：打印走掉的层数 > 标准档（档位的收益落在"打印"这一侧）
##   ③ 后台产线：elapsed_h 增量与主产线同档（不因多机而快 3600 倍）
func _verify_clock() -> void:
	_apply_demo_buy_arg(1)
	await get_tree().process_frame
	var game_per_real := REAL_SECONDS_TO_GAME_SECONDS
	var ok := true

	# 用固定的现实秒数，避开 _process 的抖动，直接算两条通道。
	var probe_real := 60.0  # 现实 60 秒
	var h_std := OrderSettlement.elapsed_hours(probe_real, game_per_real)
	var h_ovd := OrderSettlement.elapsed_hours(probe_real, game_per_real)
	print("[clock] 现实 60s -> 订单计时 +%.4f h（标准档 / 过载档应完全一致）" % h_std)
	if not is_equal_approx(h_std, h_ovd):
		print("[clock] 失败：订单计时随档位变化")
		ok = false
	# 应等于 60*100/3600 = 1.6667 h
	var expect := probe_real * game_per_real / 3600.0
	if not is_equal_approx(h_std, expect):
		print("[clock] 失败：换算错误，期望 %.4f，实得 %.4f" % [expect, h_std])
		ok = false

	# 档位的收益必须落在"打印"这一侧：同现实时长，过载走更多层。
	var std_tier := PrintSpeedTier.by_id(&"standard")
	var ovd_tier := PrintSpeedTier.by_id(&"overdrive")
	var game_sec := probe_real * game_per_real
	# 各建一个 RNG：共用一个实例会互相消耗随机序列，对比就不干净了。
	# 失败率传 0.0，这一条只比"走了多少层"，不涉及炒面。
	var rng_a := RandomNumberGenerator.new()
	rng_a.seed = 12345
	var a := PrintJob.new(180, 60.0, 0.0)
	a.set_rng(rng_a)
	a.start()
	a.advance(game_sec, std_tier)
	var rng_b := RandomNumberGenerator.new()
	rng_b.seed = 12345
	var b := PrintJob.new(180, 60.0, 0.0)
	b.set_rng(rng_b)
	b.start()
	b.advance(game_sec, ovd_tier)
	print("[clock] 同 %d 游戏秒：标准走 %d 层 / 过载走 %d 层"
		% [int(game_sec), a.current_layer(), b.current_layer()])
	if b.current_layer() <= a.current_layer():
		print("[clock] 失败：过载档没有打印得更快，档位收益落在了错误的一侧")
		ok = false

	# 后台产线的计时不能比主产线快。买 1 台后台机，跑若干帧后比对增量。
	#
	# 必须把后台机切到**非标准档**再测：标准档 speed_multiplier=1.0，
	# 乘不乘都一个结果，这正是这个 bug 能藏这么久的原因。
	# 过载档 ×1.8，若有人把档位乘进订单计时，这里会立刻劈开 1.8 倍。
	var extra := _state.lines[1]
	var primary := _state.lines[0]
	extra.tier = PrintSpeedTier.by_id(&"overdrive")
	var before_extra := extra.elapsed_h
	var before_primary := primary.elapsed_h
	for i in 30:
		await get_tree().process_frame
	var d_extra := extra.elapsed_h - before_extra
	var d_primary := primary.elapsed_h - before_primary
	print("[clock] 30 帧内（后台机过载 ×%.1f）：主产线 +%.5f h / 后台产线 +%.5f h"
		% [extra.tier.speed_multiplier, d_primary, d_extra])
	# 两者必须同量级：钟表只有一套，多机、换档都不该让时间流得快慢不同
	if d_extra > d_primary * 1.5 or d_extra < d_primary * 0.67:
		print("[clock] 失败：后台产线的计时流速与主产线不一致（差 %.2f 倍）"
			% (d_extra / maxf(d_primary, 1e-9)))
		ok = false

	# ③-b：第三条推进路径 `_advance_extra_lines_by`（收游戏秒）也要过一遍。
	# 它曾经是唯一还留着旧公式的那份实现——因为验收模拟器只用标准档
	# （speed_multiplier=1.0），乘不乘都一样，所以从来没被抓住。
	# 这里强制把它切到过载档再跑，与标准档的结果比对。
	var h_by_std := _clock_via_advance_by(PrintSpeedTier.by_id(&"standard"))
	var h_by_ovd := _clock_via_advance_by(PrintSpeedTier.by_id(&"overdrive"))
	print("[clock] _advance_extra_lines_by 走 0.5 游戏小时：标准 +%.5f h / 过载 +%.5f h"
		% [h_by_std, h_by_ovd])
	if not is_equal_approx(h_by_std, h_by_ovd):
		print("[clock] 失败：第三条推进路径的计时随档位变化（%.2f 倍）"
			% (h_by_ovd / maxf(h_by_std, 1e-9)))
		ok = false
	if not is_equal_approx(h_by_std, 0.5):
		print("[clock] 失败：_advance_extra_lines_by 0.5 游戏小时应记 +0.5h，实得 %.5f" % h_by_std)
		ok = false

	print("[clock] 结论：%s" % ("通过" if ok else "失败"))
	get_tree().quit(0 if ok else 1)


## --verify-filament-e2e：让**主产线真的打完一单**，确认耗材的账算对了。
##
## == 为什么必须端到端 ==
## bug A（主产线交付不扣耗材）藏了很久，因为：
##   · 单测只测 `Shop.consume_filament` 本身 → 它当然是对的
##   · 源码字符串断言 → 抓不住（注释掉的代码里字符串还在）
## 唯一可靠的办法是把真实交付路径跑一遍。这里用极小的模型（2 层 × 1 秒）
## 让它几帧内打完，不必真的等 3 小时游戏时间。
##
## == G2 起断言的语义变了 ==
## 耗材从"交付时扣"改成"**开工时预扣**"（GDD §13.3.1 第 3 条）。
## 所以"从 N 减到 N-1"发生在 **`_start_job_on`**，不发生在交付。
## 本门禁要验的不再是"交付扣了料"，而是一句更强的话：
##
##   **一单从头打到尾，库存净变化恰好 -1，且发生在开工那一刻。**
##
## 这句话同时覆盖三种回归：
##   ① 开工不扣（回到旧行为）→ 净变化 0，"料成了死资源"
##   ② 交付又扣一次（有人补回那行）→ 净变化 -2，"产能凭空蒸发"
##   ③ 复工重复扣（漏了 rollback）→ 净变化 -2 以上
## 三者都不会崩、不会报错，只会在几十单之后表现为
## "我明明一直在打，怎么没钱/没料了"。
func _verify_filament_e2e() -> void:
	await get_tree().process_frame
	var line := _state.lines[0]
	# 先把当前这单停掉，从"空闲 + 满料"的干净状态开始
	line.job = null
	line.recovery_left = 0.0
	_state.filament_rolls = 5
	_order_elapsed_h = 0.0
	await get_tree().process_frame

	var rolls_before := _state.filament_rolls
	var money_before := _state.money
	# 走真实开工路径：新开工必须领走一卷
	_start_job(0.0, true)
	if _job == null:
		print("[filament] 失败：有料却开不了工")
		get_tree().quit(1)
		return
	var rolls_at_start := _state.filament_rolls
	# 把任务换成 2 层 × 1 秒。注意：**料已经领过了**，
	# 换任务只是换内容，不该再扣——这一步本身就在测"复工不扣"。
	_job = PrintJob.new(2, 1.0, 0.0)
	_job.set_rng(_rng)
	_job.start()
	line.job = _job
	_order_elapsed_h = 0.0
	line.elapsed_h = 0.0

	print("[filament] 开工前 %d 卷 → 开工后 %d 卷 → 余额 %d"
		% [rolls_before, rolls_at_start, money_before])

	var ok := true
	# ① 开工必须扣掉恰好一卷
	if rolls_at_start != rolls_before - 1:
		print("[filament] 失败：开工应扣 1 卷（%d -> %d），实得 %d"
			% [rolls_before, rolls_before - 1, rolls_at_start])
		ok = false

	# 推进足够的游戏秒让这单打完（2 层 × 1 秒，留足余量）
	for i in 40:
		await get_tree().process_frame
	var rolls_after := _state.filament_rolls
	print("[filament] 交付后：耗材 %d 卷，余额 %d" % [rolls_after, _state.money])

	# ② 交付**不**再扣：库存必须与开工那一刻相同
	if rolls_after != rolls_at_start:
		print("[filament] 失败：交付不应再扣料（开工后 %d，交付后 %d）"
			% [rolls_at_start, rolls_after]
			+ "——很可能是有人把 consume_filament 加回了交付路径，一单扣两卷")
		ok = false
	# ③ 整单净变化恰好 -1
	if rolls_after != rolls_before - 1:
		print("[filament] 失败：一单净变化应为 -1（%d -> %d），实得 %d"
			% [rolls_before, rolls_before - 1, rolls_after])
		ok = false
	# ④ 交付必须真的有钱进来（否则"料扣了、单没结"）
	if _state.money <= money_before:
		print("[filament] 失败：交付应该有收入（余额 %d -> %d）"
			% [money_before, _state.money])
		ok = false

	# ⑤ 后台产线走的是**另一条**交付路径（`_settle_line`），必须单独验。
	#
	# 这一条是被"篡改没报红"逼出来的：上一版这条门禁只跑主产线，
	# 而历史 bug A 恰恰就是"两条路径不一致"。只测一条 =
	# 另一条还能悄悄退化，且退化的方式恰好是"多扣一卷"。
	# 主线与后台线交付逻辑就这么两处，两处都覆盖才算守住。
	ok = _verify_filament_extra_line(ok) and ok

	print("[filament] 结论：%s" % ("OK" if ok else "FAIL"))
	get_tree().quit(0 if ok else 1)


## 后台产线交付一次，断言库存不变（料在它开工时已领）。
##
## 直接调 `_settle_line` 而不是等帧：它正是要测的那段代码，
## 等帧只会让失败原因被 `_process` 的其他分支盖住。
func _verify_filament_extra_line(ok: bool) -> bool:
	# 造一台后台机（买机器会走 Shop，这里直接建，避免依赖商店余额）
	_state.filament_rolls = 5
	var second := _state.add_line(PrintSpeedTier.by_id(&"standard"))
	_start_job_on(second, 0.0)
	if second.job == null:
		print("[filament] 失败：后台产线有料却开不了工")
		return false
	var before := _state.filament_rolls
	# 把它标记为打完，然后走真实的交付入口
	second.job.state = PrintJob.State.DONE
	second.order = OrderDef.presets()[0]
	second.elapsed_h = 0.5
	_settle_line(second)
	var after := _state.filament_rolls
	print("[filament] 后台产线交付：%d -> %d 卷（应保持不变）" % [before, after])
	if after != before:
		print("[filament] 失败：后台产线交付重复扣料（%d -> %d），"
			% [before, after] + "_settle_line 里可能有人加回了 consume_filament")
		return false
	return ok


## 用真实的 `_advance_extra_lines_by` 推进 0.5 游戏小时，返回 elapsed_h 增量。
##
## 失败率设为 0（不可能炒面），只观察时钟本身；档位由调用方指定。
func _clock_via_advance_by(tier: PrintSpeedTier) -> float:
	var probe := ProductionLine.new(7, 0.0, tier)
	probe.order = OrderDef.presets()[0]
	probe.job = PrintJob.new(100000, 60.0, 0.0)  # 层数拉满，避免 0.5h 内打完触发结算
	probe.job.set_rng(_rng)
	probe.job.start()
	var before := probe.elapsed_h
	# 直接调策略函数：它会调用 ProductionLine.tick（唯一时钟）
	_advance_extra_lines_by(probe, 1800.0)  # 1800 游戏秒 = 0.5 小时
	return probe.elapsed_h - before


## --verify-tier=N：确认按档位键改的是**选中那台**的档位，不是永远改主产线。
##
## == 为什么要单列一条 ==
## 这是一个只在"买了第二台之后"才会暴露的硬伤：
## 选中第 2 台 → 按"过载" → 第 2 台纹丝不动，第 1 台却变快了。
## 玩家会以为档位按钮坏了，而画面**没有任何报错**——只能靠人肉比对截图发现。
## `--verify-select` 只验证了渲染源，没验证"操作目标"，所以漏掉了它。
##
## 断言：
##   ① 选第 2 台按过载 → lines[1].tier 变过载
##   ② 同时主产线 lines[0].tier **不受影响**（否则等于没分流）
##   ③ 选回第 1 台按静默 → lines[0].tier 变静默，lines[1] 保持过载
func _verify_tier(which: int) -> void:
	_apply_demo_buy_arg(2)
	await get_tree().process_frame

	var target := clampi(which - 1, 1, _state.lines.size() - 1)
	_on_line_selected(target)
	await get_tree().process_frame

	var primary := _state.lines[0]
	var other := _state.lines[target]
	var primary_before := primary.tier.id
	var ok := true

	_switch_tier(&"overdrive")
	await get_tree().process_frame
	print("[tier] 选中第 %d 台按过载 -> 该机 %s / 主产线 %s"
		% [which, other.tier.id, primary.tier.id])

	if other.tier.id != &"overdrive":
		print("[tier] 失败：选中那台的档位没变")
		ok = false
	if primary.tier.id != primary_before:
		print("[tier] 失败：主产线被误改（选中第 %d 台却改了第 1 台）" % which)
		ok = false
	# 主产线的档位真源是 _tier，两处必须一致，否则 _process 推进用旧档
	if primary.tier.id != _tier.id:
		print("[tier] 失败：_tier(%s) 与 lines[0].tier(%s) 不一致"
			% [_tier.id, primary.tier.id])
		ok = false

	# == 档位按钮高亮 ==
	# 数据对了不等于玩家看得见。曾经数据全对，但三个按钮一个都不亮，
	# 因为高亮写成 `_tiers[i] == line.tier`（RefCounted 比引用，恒 false）。
	# 面板上于是变成"Detail 说在过载、按钮说没选档"——正是玩家报的那条。
	# 这里直接读按钮的按下状态，是唯一能覆盖"看得见"这一层的断言。
	var btn_text := _pressed_tier_button_text()
	print("[tier] 档位按钮当前按下的是「%s」（应为「过载」）" % btn_text)
	if btn_text != "过载":
		print("[tier] 失败：选中第 %d 台过载，但按钮高亮的是「%s」" % [which, btn_text])
		ok = false

	# 选回主产线，确认档位改在这里仍然生效
	var other_before := other.tier.id
	_on_line_selected(0)
	await get_tree().process_frame
	_switch_tier(&"silent")
	await get_tree().process_frame
	print("[tier] 选中第 1 台按静默 -> 主产线 %s / 第 %d 台 %s"
		% [primary.tier.id, which, other.tier.id])
	if primary.tier.id != &"silent":
		print("[tier] 失败：主产线档位没变（切回第 1 台就失效了）")
		ok = false
	if other.tier.id != other_before:
		print("[tier] 失败：切回第 1 台时误改了第 %d 台" % which)
		ok = false

	# 按钮高亮也要跟着切回主产线
	var btn_text2 := _pressed_tier_button_text()
	print("[tier] 切回主产线后按钮高亮「%s」（应为「静默」）" % btn_text2)
	if btn_text2 != "静默":
		print("[tier] 失败：主产线静默，但按钮高亮的是「%s」" % btn_text2)
		ok = false

	print("[tier] 结论：%s" % ("通过" if ok else "失败"))
	get_tree().quit(0 if ok else 1)


## --verify-nozzle-isolation：确认失效率是**每台机自己的**，且界面说的和做的一致。
##
## == 抓的是什么 ==
## 玩家报："2 号打印机没买强化喷嘴，仍显示失效率下降。"
## 这句话背后其实有两个独立的错，任何一个都会让玩家读到假消息：
##
##   ① **显示错**：Status 那行写死读 `_state.fail_rate_multiplier`，
##      而它是 lines[0] 的别名。于是选中 2 号时，屏幕上挂着 1 号的失效率。
##      玩家看到"这台在降"，其实降的是另一台。
##   ② **作用错**：`_choose_action` 调 `apply()`，写死改 lines[0]。
##      万一以后有人以为它是"改当前选中那台"，2 号换喷嘴就会让 1 号变强。
##
## 只测数据不够——①这个错在数据层完全看不出来（数据是对的，只是贴错了行）。
## 所以这里**读 _status 的实际文字**，逐项核对：
##
##   选 1 号（被换过喷嘴）→ 屏幕上出现失效率行，且含"打印机1"
##   选 2 号（没买喷嘴）  → 屏幕上**不出现**任何失效率行
func _verify_nozzle_isolation() -> void:
	_apply_demo_buy_arg(2)
	await get_tree().process_frame

	var ok := true
	var primary := _state.lines[0]
	var second := _state.lines[1]

	# 给 1 号换喷嘴（直接调数据层，等价于玩家在四选一里按"换喷嘴"）
	_state.apply_to_line(
		PrintFailureAction.describe(PrintFailureAction.Action.REPLACE_NOZZLE), primary)
	await get_tree().process_frame

	print("[nozzle] 给 1 号换喷嘴后：1 号 ×%.2f / 2 号 ×%.2f"
		% [primary.fail_rate_multiplier, second.fail_rate_multiplier])
	if not is_equal_approx(second.fail_rate_multiplier, 1.0):
		print("[nozzle] 失败：2 号没买喷嘴，失效率却变成 ×%.2f"
			% second.fail_rate_multiplier)
		ok = false

	# ---- 显示：选中 1 号时该看到失效率 ----
	_on_line_selected(0)
	await get_tree().process_frame
	var text_primary := _status.text
	var has_primary_row := text_primary.find("失效率") >= 0
	print("[nozzle] 选中 1 号，状态栏：%s" % text_primary.replace("\n", " | "))
	if not has_primary_row:
		print("[nozzle] 失败：1 号换过喷嘴，选中它却看不到失效率行")
		ok = false
	elif text_primary.find("打印机1") < 0:
		print("[nozzle] 失败：1 号的失效率行没写机器号，玩家不知道这数字属于谁")
		ok = false

	# ---- 显示：选中 2 号时不该看到失效率 ----
	_on_line_selected(1)
	await get_tree().process_frame
	var text_second := _status.text
	print("[nozzle] 选中 2 号，状态栏：%s" % text_second.replace("\n", " | "))
	if text_second.find("失效率") >= 0:
		print("[nozzle] 失败：2 号没买喷嘴，状态栏却显示失效率"
			+ "（这行要么读了 lines[0]，要么根本没跟选中走）")
		ok = false
	if text_second.find("打印机1") >= 0:
		print("[nozzle] 失败：选中 2 号时状态栏出现了 1 号的失效率")
		ok = false

	# ---- 商店：选中 2 号买硬化喷嘴，必须装在 2 号 ----
	#
	# 这一步走的是真实购买路径（_try_buy），而不是直接调 Shop.buy：
	# 这一层的错就出在"UI 没把选中那台传下去"，绕过 UI 就抓不到。
	var m1 := _state.lines[0].fail_rate_multiplier
	var m2 := second.fail_rate_multiplier
	_on_line_selected(1)
	await get_tree().process_frame
	_try_buy(ShopItem.by_id(&"nozzle_hardened"))
	await get_tree().process_frame
	print("[nozzle] 选中 2 号买硬化喷嘴后：1 号 ×%.3f -> ×%.3f / 2 号 ×%.3f -> ×%.3f"
		% [m1, _state.lines[0].fail_rate_multiplier, m2, second.fail_rate_multiplier])
	if not is_equal_approx(_state.lines[0].fail_rate_multiplier, m1):
		print("[nozzle] 失败：给 2 号买喷嘴，1 号却变了")
		ok = false
	if not (_state.lines[1].fail_rate_multiplier < m2):
		print("[nozzle] 失败：选中 2 号买喷嘴，2 号却没变强")
		ok = false
	if _status.text.find("装于") < 0:
		print("[nozzle] 失败：购买提示没说明喷嘴装在了哪台机上")
		ok = false

	print("[nozzle] 结论：%s" % ("通过" if ok else "失败"))
	get_tree().quit(0 if ok else 1)


## --verify-repair-no-filament：没耗材时，四选一里的"维修"能不能真的执行。
##
## == 抓的是什么 ==
## `_start_job` 开头有一条 `if not Shop.can_start_job(state): ... return`。
## 那是给"开工"用的门禁（没料不许开新单），但它同时也拦住了**复工**：
## 维修/换喷嘴/调参重打本质是"接着打原来的任务"，并不需要新领一卷料。
##
## 后果是一组连锁的静默失败：
##   ① 钱照扣（`apply_to_line` 先扣了 40 元）；
##   ② 恢复空窗也照跑（outcome 已写进 line）；
##   ③ 但 `_start_job` 直接把 `_job` 置空 → 进度全丢，且没有任何文字说明；
##   ④ 状态栏随即显示"耗材用完——按 3 补料"，玩家会以为"维修没生效是因为没料"，
##      而实际上补完料也回不到那件已经打到一半的活。
##
## 注意：维修本来就要花 40 元，所以只有"钱够、料不够"时才会踩到。
func _verify_repair_no_filament() -> void:
	await get_tree().process_frame
	var ok := true

	# 造现场：够钱、主产线打到一半，然后把料抽干。
	#
	# 必须先给 1 卷料再开工：耗材为 0 时 `_start_job` 连**第一单**都建不出来
	# （这本身也是同一个门禁的副作用，见下方"已知边界"）。
	# 真实玩家的路径是"打着打着把最后一卷耗完"，所以这里照着复刻。
	_state.money = 500
	_state.filament_rolls = 1
	_start_job(0.0, true)
	await get_tree().process_frame
	if _job == null:
		print("[repair] 无法造现场：开局就没任务")
		get_tree().quit(1)
		return
	_job.layer_progress = 0.8 * float(_job.total_layers)
	_state.filament_rolls = 0   # 最后一卷在上一单交付时消耗掉了
	var layer_before := _job.current_layer()
	var money_before := _state.money
	print("[repair] 现场：余额 %d，耗材 %d，第 %d / %d 层"
		% [_state.money, _state.filament_rolls, layer_before, _job.total_layers])

	_on_failed(_job.current_layer())
	await get_tree().process_frame
	_choose_action("维修")
	await get_tree().process_frame

	var layer_after := _job.current_layer() if _job != null else -1
	print("[repair] 选「维修」后：余额 %d -> %d，耗材 %d，第 %d -> %d 层"
		% [money_before, _state.money, _state.filament_rolls, layer_before, layer_after])

	# ① 钱必须扣（维修不是免费的）
	if _state.money >= money_before:
		print("[repair] 失败：维修没有扣钱（%d -> %d）" % [money_before, _state.money])
		ok = false
	# ② 任务必须还在（这是致命点：job 被置空 = 这单白打了）
	if _job == null:
		print("[repair] 失败：维修把任务弄没了——进度全丢，玩家只能重头打")
		ok = false
	elif layer_after <= 0:
		print("[repair] 失败：维修后从第 %d 层重来，进度没保留" % layer_after)
		ok = false
	# ③ 必须真的接着打，而不是卡在"等料"
	elif not _job.is_active():
		print("[repair] 失败：维修后任务状态是 %d，没有继续打印" % _job.state)
		ok = false
	# ④ 玩家得看得到"修好了"，而不是"耗材用完"
	#
	# 这里不能只找"维修"两个字：summary 正文写的是"修好继续打…"，
	# 断言应当盯"这条提示确实在讲修好后的状态"，而不是某个固定词。
	if _last_outcome_text.find("修好") < 0 and _last_outcome_text.find("维修") < 0:
		print("[repair] 失败：状态栏没告诉玩家维修已生效（当前：%s）" % _last_outcome_text)
		ok = false

	# ⑤ 真的能继续打：先等过维修的恢复空窗，再跑一段，层数要往前走。
	#
	# 维修本身有恢复空窗（REPAIR_RECOVERY = 900 游戏秒），这段时间**本来就不该推进**。
	# 所以不等它过去就断言"层数变了"会得到假失败。
	for i in 60:
		await get_tree().process_frame
	var layer_resumed := _job.current_layer() if _job != null else -1
	var recovery_at_resume := _recovery_left
	# 直接跳过恢复空窗（等价于玩家等着），比按真实时间跑 900 游戏秒快得多
	_recovery_left = 0.0
	if _state.lines.size() > 0:
		_state.lines[0].recovery_left = 0.0
	for i in 60:
		await get_tree().process_frame
	var layer_now := _job.current_layer() if _job != null else -1
	print("[repair] 恢复空窗 %.0f 游戏秒结束后跑 60 帧：第 %d -> %d 层"
		% [recovery_at_resume, layer_resumed, layer_now])
	if layer_now <= layer_resumed:
		print("[repair] 失败：维修后任务没有继续推进")
		ok = false

	print("[repair] 结论：%s" % ("通过" if ok else "失败"))
	get_tree().quit(0 if ok else 1)


## --verify-select=N：确认"点第 N 列"真的把**渲染区**切到了那台机器。
##
## == 为什么必须有这条 ==
## 纯逻辑测试能测 resolve_selection() 的规则，但测不到
## "点击 → 换渲染源 → 画面真的变了"这条链路。
## 上一次同类漏洞（后台产线冻结）就是死在"逻辑对了但没接上线"上：
## 单测全绿，画面里打印机 2/3/4 一动不动。
##
## 做法：主产线 + 买 2 台 = 共 3 条（第 4 列仍未购买）→ 选第 N 台 → 断言
##   ① 渲染进度 == 第 N 台的进度
##   ② 渲染进度 != 主产线进度（否则等于没切）
##   ③ 渲染档位 == 第 N 台的档位
##
## 注意只买 2 台：买 3 台正好等于 Shop.MAX_LINES（4 条全满），
## 那时"第 4 列"是已购买的，拿它验"点未购买不切换"会得到假失败。
func _verify_select(which: int) -> void:
	_apply_demo_buy_arg(2)
	await get_tree().process_frame
	# 让各台打出不同进度：直接把后台产线的任务推到不同位置
	for i in _state.lines.size():
		var line := _state.lines[i]
		if line.job != null:
			line.job.layer_progress = float(20 * (i + 1))

	var target := clampi(which - 1, 0, _state.lines.size() - 1)
	_on_line_selected(target)
	await get_tree().process_frame

	var want := _state.lines[target]
	var primary := _state.lines[0]
	var got_progress := _view.progress
	var ok := true

	print("[select] 点了第 %d 列 -> 选中下标 %d（共 %d 条）"
		% [which, _selected_line, _state.lines.size()])
	print("[select] 渲染进度 %.3f / 目标机进度 %.3f / 主产线进度 %.3f"
		% [got_progress, want.job.progress_ratio() if want.job else -1.0,
		   primary.job.progress_ratio() if primary.job else -1.0])
	print("[select] 渲染档位 %s / 目标机档位 %s"
		% [_view.tier.display_name if _view.tier else "—",
		   want.tier.display_name if want.tier else "—"])

	if want.job == null:
		print("[select] 失败：目标产线没有任务")
		ok = false
	else:
		if absf(got_progress - want.job.progress_ratio()) > 0.001:
			print("[select] 失败：渲染进度没跟上目标机")
			ok = false
		if primary.job != null and target != 0 \
				and absf(got_progress - primary.job.progress_ratio()) < 0.001:
			print("[select] 失败：渲染的仍是主产线")
			ok = false
		if want.tier != null and _view.tier != want.tier:
			print("[select] 失败：渲染档位不是目标机的档位")
			ok = false

	# 再验证一次"点未购买的列不改变选中"——这是玩家最容易误触的路径
	var before := _selected_line
	_on_line_selected(3)
	if _selected_line != before:
		print("[select] 失败：点未购买的列却切换了选中")
		ok = false
	else:
		print("[select] 点未购买的列 4 -> 选中保持不变（正确）")

	print("[select] 结论：%s" % ("通过" if ok else "失败"))
	get_tree().quit(0 if ok else 1)



## 去掉注释后的源码（用于"有没有硬编码数值"这类扫描）。
##
## GDScript 用 `#`，.tres 用 `;`——所以按扩展名决定注释符，而不是两个都认。
## 两个都认的话，`;` 会误伤 `PackedStringArray("fdm", "benchtop")` 之类的行吗？不会，
## 但会让"为什么这行被截断了"变成一个需要查的事。原则：工具越简单越好排查。
##
## 不处理字符串内部的注释符——本项目的平衡数值不可能出现在字符串里，
## 为它写词法器不值当；真出现了会以**误报**的形式暴露，不会静默漏过。
static func _strip_comments(text: String, marker: String = "#") -> String:
	var out := PackedStringArray()
	for line in text.split("\n"):
		var at := line.find(marker)
		out.append(line if at < 0 else line.substr(0, at))
	return "\n".join(out)


## --verify-balance-parity：数值必须只有一个来源（G1 门禁）。
##
## 三层检查，缺一不可：
##   ① 文件 vs 本局启动时实际加载的值（`_tiers` / 本局 1 号线快照）
##      —— 抓"文件改了但代码没读"或"代码还写着旧副本"
##   ② 各读取方（Balance / FarmRunState / PrinterDef / add_line）与文件一致
##      —— 抓"有人绕过 Balance 自己抄了一份"
##   ③ 模拟器源码里没有任何数值字面量，且显式读同一个文件
##      —— 抓"Python 那份副本又长回来了"（这才是历史上真正出问题的地方）
##
## == 这条门禁自己也要被验过 ==
## 它不是"跑起来绿了就行"：把 JSON 里过载档改成 2.2/4.0 后，
## ①② 必须报红；把模拟器改回手抄 TIERS 后，③ 必须报红。
## 两种篡改都实测过（见 CHANGELOG）。只会报 OK 的门禁比没有门禁更危险。
func _verify_balance_parity() -> void:
	var bad := 0
	print("[parity] 真源 = res://data/balance/balance_p1.json")

	Balance.reload()
	# 必须在这里重新取一次。`_tiers` 是 _ready() 时的快照，
	# 而"文件被改了"正是本门禁要抓的情况之一——用快照比快照会互相抵消。
	var tiers := PrintSpeedTier.presets()
	if not Balance.is_loaded_from_file():
		bad += 1
		print("[parity] ✗ Balance 未从文件读取（正在用内置兜底）")
	else:
		print("[parity] ✓ Balance 已从文件读取")

	var raw: Variant = JSON.parse_string(
			FileAccess.get_file_as_string(Balance.PATH))
	if not (raw is Dictionary):
		bad += 1
		print("[parity] ✗ balance_p1.json 不是合法 JSON 对象")
		print("[parity] 结论 = FAIL（不一致 %d 处）" % bad)
		# 这里曾经是裸 `quit()`：真源被写成非法 JSON 时，本门禁**报绿退出**。
		# 而 §13.2 自己写着"只会报 OK 的门禁比没有门禁更危险"。
		get_tree().quit(1)
		return
	var bal: Dictionary = raw

	# ① 三档：真源文件 vs 游戏**现在**读出来的值
	#
	# 比的是"当前读盘结果"，不是 `_tiers`（_ready 时的快照）。
	# 用快照会让"文件被改了"这件事被两边同时抵消掉——
	# 第一版就是这么写的，篡改 JSON 后照样报 OK。
	var json_tiers: Array = bal.get("speed_tiers", [])
	if tiers.size() != json_tiers.size():
		bad += 1
		print("[parity] ✗ 档位数量：文件 %d vs 读得 %d" % [json_tiers.size(), tiers.size()])
	for i in mini(tiers.size(), json_tiers.size()):
		var jt: Dictionary = json_tiers[i]
		var tier_ok := String(tiers[i].id) == String(jt.get("id", "")) \
				and is_equal_approx(tiers[i].speed_multiplier, float(jt.get("speed", -1.0))) \
				and is_equal_approx(tiers[i].failure_multiplier, float(jt.get("failure", -1.0))) \
				and is_equal_approx(tiers[i].wear_multiplier, float(jt.get("wear", -1.0)))
		if tier_ok:
			print("[parity] ✓ 档位 %-9s speed=%.2f failure=%.2f wear=%.2f（与本局一致）"
					% [tiers[i].id, tiers[i].speed_multiplier,
					   tiers[i].failure_multiplier, tiers[i].wear_multiplier])
		else:
			bad += 1
			print("[parity] ✗ 档位 %s 不一致：文件(%.2f/%.2f/%.2f) vs 本局(%.2f/%.2f/%.2f)" % [
				tiers[i].id,
				float(jt.get("speed", -1)), float(jt.get("failure", -1)), float(jt.get("wear", -1)),
				tiers[i].speed_multiplier, tiers[i].failure_multiplier, tiers[i].wear_multiplier])

	# ①b 游戏源码里不许再有平衡数值的副本。
	#
	# 这一条才是 G1 真正要防的东西。①② 比的是"文件 vs 读得"，
	# 只要两边都走同一个读取函数，它们**永远相等**——哪怕代码里
	# 还躺着 `= 0.06`、`180`、`60.0` 这些副本，也照样报 OK。
	#
	# 清单在 tools/docs_check/balance_literals.txt，**不在本文件里**：
	# 放在本文件里会自指（扫到自己写的探针），每跑一次都报假红。
	var list_path := "res://tools/docs_check/balance_literals.txt"
	if not FileAccess.file_exists(list_path):
		bad += 1
		print("[parity] ✗ 找不到字面量清单 %s" % list_path)
	else:
		var entries := 0
		var offenders := 0
		for line in FileAccess.get_file_as_string(list_path).split("\n"):
			var row := line.strip_edges()
			if row.is_empty() or row.begins_with("#"):
				continue
			var parts := row.split("\t")
			if parts.size() < 2:
				bad += 1
				print("[parity] ✗ 清单行格式错误（需要 路径<TAB>片段）：%s" % row)
				continue
			var rel := parts[0].strip_edges()
			var needle := parts[1].strip_edges()
			var full := "res://" + rel
			if not FileAccess.file_exists(full):
				bad += 1
				print("[parity] ✗ 清单指向的文件不存在：%s" % rel)
				continue
			entries += 1
			var raw_src := FileAccess.get_file_as_string(full)
			var code := _strip_comments(raw_src, ";" if full.ends_with(".tres") else "#")
			if code.contains(needle):
				offenders += 1
				bad += 1
				print("[parity] ✗ %s 里仍有数值副本：%s" % [rel, needle])
		if offenders == 0:
			print("[parity] ✓ 已扫 %d 条禁用字面量，全部干净" % entries)

	# ② 机型基础失败率：文件 → 各读取方
	#
	# 注意这些读取方都是**调用时才取值**（属性投影 / static func），
	# 所以它们拿到的是 reload 之后的新值。而 1 号线是在 _ready 里建的，
	# 它的 base_fail_rate 是**启动时**的快照——两者必须都比，缺一不可。
	var j_rate := float((bal.get("printer", {}) as Dictionary).get("base_fail_rate", -1.0))
	var printer := load("res://data/prototype/printer_p1.tres") as PrinterDef
	var consumers := {
		"Balance": Balance.printer_base_fail_rate(),
		"FarmRunState.base_fail_rate": FarmRunState.base_fail_rate(),
		"p1_demo._base_fail_rate": _base_fail_rate,
	}
	if printer != null:
		consumers["PrinterDef.base_fail_rate"] = printer.base_fail_rate
	# 本局 1 号线（启动时的快照，不是 reload 后的）
	if not _state.lines.is_empty():
		consumers["本局 1 号线（启动时快照）"] = _state.lines[0].base_fail_rate
	# 真建一条线，走 add_line() 的默认参数路径——那才是"买机器时新机拿到多少失败率"。
	# 若这里直接传值进 ProductionLine.new()，等于自己证明自己，什么都没验证。
	var fresh := FarmRunState.new()
	fresh.init_first_line(Balance.printer_base_fail_rate(), PrintSpeedTier.by_id(&"standard"))
	var bought := fresh.add_line(PrintSpeedTier.by_id(&"standard"))
	consumers["add_line() 新机"] = bought.base_fail_rate
	for label in consumers:
		var v := float(consumers[label])
		if is_equal_approx(v, j_rate):
			print("[parity] ✓ %s = %.4f" % [label, v])
		else:
			bad += 1
			print("[parity] ✗ %s = %.4f，真源 %.4f" % [label, v, j_rate])

	# ③ 打印物：层数与每层秒数
	var j_layers := int((bal.get("model", {}) as Dictionary).get("layers", -1))
	var j_spl := float((bal.get("model", {}) as Dictionary).get("seconds_per_layer", -1.0))
	var model := load("res://data/prototype/model_p1.tres") as ModelDef
	if Balance.model_layers() == j_layers and is_equal_approx(Balance.model_seconds_per_layer(), j_spl):
		print("[parity] ✓ 打印物 %d 层 × %.1f 秒 = 整单 %.2f 小时"
				% [j_layers, j_spl, Balance.standard_job_hours()])
	else:
		bad += 1
		print("[parity] ✗ 打印物不一致：JSON %d×%.1f vs Balance %d×%.1f" % [
			j_layers, j_spl, Balance.model_layers(), Balance.model_seconds_per_layer()])

	# ④ .tres 里的演出字段允许存在，但如果它俩跟真源不一样，
	# 说明有人改了 .tres 以为能改玩法——现在不会生效，必须报出来。
	if model != null:
		if model.layers == j_layers and is_equal_approx(model.seconds_per_layer, j_spl):
			print("[parity] ✓ model_p1.tres 与真源一致（注意：玩法只读真源，不读这里）")
		else:
			bad += 1
			print("[parity] ✗ model_p1.tres(%d层/%.1fs) 与真源(%d层/%.1fs) 不一致——"
					% [model.layers, model.seconds_per_layer, j_layers, j_spl]
					+ "改 .tres 已不生效，请改 balance_p1.json")

	# ⑤ 判据阈值也要在真源里，不能只活在模拟器
	var tg: Dictionary = bal.get("targets", {})
	for key in ["standard_completion", "min_overdrive_completion",
			"overdrive_ratio_min", "overdrive_ratio_max"]:
		if tg.has(key):
			print("[parity] ✓ 判据 %-26s = %s" % [key, tg[key]])
		else:
			bad += 1
			print("[parity] ✗ 判据 %s 缺失" % key)

	# ③ 模拟器源码里不许再有数值副本，且必须显式读同一个文件
	#
	# 这一条才是历史上的痛点：模拟器有自己的 TIERS / Model 字面量，
	# 它是 CI 里判"GDD §10.1 是否 PASS"的那一方。
	# 它抄错了旧数字，门禁会对着旧平衡喊 PASS——比游戏跑歪更危险，因为**没人会去看**。
	var sim_path := "res://tools/balance_sim/p1_tier_sim.py"
	if not FileAccess.file_exists(sim_path):
		bad += 1
		print("[parity] ✗ 找不到模拟器 %s" % sim_path)
	else:
		var sim := FileAccess.get_file_as_string(sim_path)
		if not sim.contains("balance_p1.json"):
			bad += 1
			print("[parity] ✗ 模拟器没有引用 balance_p1.json（可能又自带了一份副本）")
		else:
			print("[parity] ✓ 模拟器读同一个真源文件")
		# 旧形态：Tier("overdrive", "过载", 1.8, 3.5, 1.6)
		for t in tiers:
			var literal := "Tier(\"%s\", \"%s\", " % [t.id, t.display_name]
			if sim.contains(literal):
				bad += 1
				print("[parity] ✗ 模拟器里又出现了档位 %s 的数值字面量" % t.id)
			else:
				print("[parity] ✓ 模拟器无档位 %s 字面量" % t.id)

	print("[parity] 结论 = %s（不一致 %d 处）" % ["OK" if bad == 0 else "FAIL", bad])
	get_tree().quit(0 if bad == 0 else 1)

