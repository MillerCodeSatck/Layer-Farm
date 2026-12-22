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

## S4：后台产线「自动后处理未过关」时，这一单的报酬压到多少。
##
## 与 S1 的 `OrderDef.OFF_SPEC_PAY_RATIO = 0.25`（工艺不符）同一类口径：
## 「东西交出去了，但不对」→ 只付一小部分。取 0.5 = 半价，
## 让「难拆支撑的模型」在后台跑明显更亏（该用玩家手动拆），但不至于亏到崩盘。
const POSTPROC_FAIL_PAY_RATIO := 0.5

@onready var _view: LayerStackView = $LayerStackView
@onready var _panel: VBoxContainer = $UI/Root/LinePanel
@onready var _public_info: Label = $UI/Root/PublicInfo
@onready var _render_slot: Control = $UI/Root/Body/RenderSlot
@onready var _detail: Label = $UI/Root/Detail
@onready var _status: Label = $UI/Root/Status
@onready var _hint: Label = $UI/Root/Hint
@onready var _tier_box: HBoxContainer = $UI/Root/TierBox
@onready var _action_box: HBoxContainer = $UI/ActionBox
## S8：候选订单拖拽条（3 张可拖拽的卡，落到 `LinePanel` 的某列上）。
@onready var _dragger: VBoxContainer = $UI/OrderDragger
## S6：商店浮窗（独立浮窗，非模态）。`B` 键开/关。
@onready var _shop_window: PanelContainer = $UI/ShopWindow
## S6：技能树浮窗（独立浮窗，非模态）。`K` 键开/关。
@onready var _skill_window: PanelContainer = $UI/SkillWindow

var _rng: RandomNumberGenerator
var _tiers: Array[PrintSpeedTier] = []
var _watching: bool = false          ## 失败后是否处于"处置选择"状态
var _fail_layer: int = -1

## S4：主产线打完 → 先做后处理（拆支撑小游戏）→ 才结算。
##
## == 为什么要有这个开关 ==
## 「打完即结算」是 G4 之前（以及 23 条现有门禁）的全部假设：
## `--verify-filament-e2e` / `--verify-clock` / `--verify-lines-run` …
## 都直接跑到交付打款。若把后处理无条件插进去，它们全部会红。
##
## 所以：**玩法路径 true，验收路径 false**（判据同 `_is_clean_start()`），
## 由专门的 `--verify-postproc-flow` 去验「开关打开时的完整链路」。
## 这不是「测试专用旁路」——`_is_clean_start()` 本来就是全项目「验收模式」的
## 定义（见那里的说明：带任何 `--` 参数）。
var _postproc_enabled: bool = true
## S4：后处理面板（拆支撑小游戏）。只在有待处理件时存在，做完即销毁。
var _postproc_panel: PostProcSpike = null
## S4：后处理面板的置顶 canvas 层（见 `_open_postproc_panel` 的说明）。
## 只在面板存在期间存在；`_close_postproc_panel()` 一起销毁。
var _postproc_layer: CanvasLayer = null
## S4：这次后处理的是哪件活（`supports_removal` = 拆支撑难度 1—5）。
var _postproc_difficulty: int = 1
## S4：读档恢复出的「待后处理」标记（`_load_or_new_game` 设，`_ready` 用它开面板）。
var _postproc_pending_on_load: bool = false
## S4：拆支撑之后那**一步附加判定**（质检）的结果。
##
## == 为什么它是字段、不是 `_settle_order` 的入参 ==
## 质检结论在 `_on_postproc_item_finished` 里算出，而结算在 `_settle_order` 里发生；
## 两者之间隔着一次 `finish_postproc()` 与一次 `_settle_order()` 调用——
## 把结论塞进参数会污染 `_settle_order` 的签名（它还从 `_choose_action` 的弃单
## 与 `--verify-*` 的直调进来，那些路径**没有**质检这回事）。
## 所以结论存成字段、并给 `_settle_order` 一个默认 `true` 的语义：
## 没有后处理过的单（弃单 / 验收直调）当"质检已过"处理，不做任何压价。
var _postproc_inspection_passed: bool = true
## S4：质检不过时给玩家看的原因（"误击率 40% > 30%" / "拆支撑用了 17.3 秒 > 8.4 秒"）。
var _postproc_inspection_note: String = ""
## S4：**上一单**的质检结论（留给门禁 / 状态栏看）。
## `_postproc_inspection_passed` 是「这一单还没结算的结论」——结算时用完即弃
## （见 `_settle_order` 末尾的复位），所以结算后就查不到刚才那一单过没过。
## 这两个字段是它的存档：结算后仍然可读。
var _last_postproc_inspection_passed: bool = true
var _last_postproc_inspection_note: String = ""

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
## 上一次渲染候选提示时的候选快照（用于跳过无意义的每帧重建）。
var _hint_candidates_cache: Array[StringName] = []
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

## G6：验收门禁全部搬到了 p1_verify.gd。
##
## 这里只保留一个引用。方向是**单向**的：玩法知道验收存在（`_process`
## 截图分支要调它），验收也读玩法状态——但验收**绝不修改玩法逻辑**。
##
## 以前 1479 行验收代码和玩法挤在同一文件里，改一行玩法要滚过上千行无关代码，
## 而近期三次 UI 接线 bug 全都出在这个文件里。
@onready var _verify: Node = $Verify


## 窗口最小尺寸。设计分辨率是 1280×720，LinePanel 四列各有 288px 硬最小宽
## （4×288 + 3×12 间距 + Root 两侧各 32 = 1252px）。窗口一旦被拉得比这更窄或更矮，
## 内容最小宽度就把容器撑出画布，**左侧被裁掉**（实测：打印机1 显示成「机1」）。
##
## `stretch/aspect="keep"` 保证画面比例不变，但窗口本身仍可以被拉成很小的尺寸 ——
## 那时候内容缩到看不清楚。所以再加一道最小窗口尺寸。
##
## 1024×576 = 16:9。为什么不是更小的 960×540：content 最小宽现在是 980
## （4 列 × 220 + 3×12 间距 + Root 两侧各 32），窗口再小就装不下。
const MIN_WINDOW_SIZE := Vector2i(1024, 576)


func _ready() -> void:
	_rng = RandomNumberGenerator.new()
	_rng.randomize()

	# B：锁窗口最小尺寸（headless 下没有窗口，跳过；验收模式也不改窗口）
	if DisplayServer.get_name() != "headless":
		DisplayServer.window_set_min_size(MIN_WINDOW_SIZE)
		# 万一启动时窗口比最小尺寸还小（比如上次被拉扁了），当场纠正回来。
		var win := get_window()
		if win != null:
			var cur := win.size
			if cur.x < MIN_WINDOW_SIZE.x or cur.y < MIN_WINDOW_SIZE.y:
				win.size = Vector2i(maxi(cur.x, MIN_WINDOW_SIZE.x), maxi(cur.y, MIN_WINDOW_SIZE.y))

	# S4：验收模式关掉后处理门槛 —— 23 条现有门禁都假设「打完即结算」。
	# 判据与 `_is_clean_start()` 同一口径（带任何 `--` 参数）。
	# 想让某条门禁验「开关打开」时，由它自己把 `_postproc_enabled = true` 设回来
	# （`--verify-postproc-flow` 就是这么做的）。
	_postproc_enabled = not _is_clean_start()

	_tiers = PrintSpeedTier.presets()

	# G3：机型数据真的要读。以前这个 .tres 存在但 0 个加载点——
	# 文件写得很完整，游戏却用另一套散落的常量，改 .tres 毫无效果。
	#
	# S0：改成从机型表造（`from_table`），不再直接 load .tres。
	# 直接 load 的问题是：它只给出 .tres 里的字段，而 id / 展示名 / 失效率的
	# 真源在 `data/printers.json`——两个来源并存时，谁赢取决于哪段代码在跑。
	# `from_table` 把"表给数值、.tres 给演出"的合并规则收到了一处。
	_printer = PrinterDef.from_table(Balance.default_printer_id())
	if _printer == null:
		push_error("p1_demo: 无法从机型表构造机型，机型展示名将缺失")

	# 主产线必须进 _state.lines，否则它是"账外"的一条线：
	# 面板读不到它、失效率改造同步不回 _state、买机器时编号还会从 1 重来。
	# 之前只在这里漏了这一步，4 列面板第一版因此把它们全显示成"未购买"。
	#
	# ⚠ 顺序陷阱：`_tier` 现在是 `lines[0].tier` 的属性投影，
	# **必须先 init_first_line 再赋值**。反过来写的话 lines 还是空的，
	# setter 会静默丢弃（属性没有自己的存储），这一行等于没执行。
	#
	# S0：失效率传 -1（不覆盖），让第一号产线按机型表取；
	# 同时把机型 id 落到产线上，读档/存档才能回答"这台是哪种机"。
	_state.init_first_line(-1.0, _tiers[0], Balance.default_printer_id())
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
	_build_shop_window()
	_build_skill_window()
	# 点某一列 → 右侧渲染区换成那台机
	if _panel != null:
		_panel.line_selected.connect(_on_line_selected)
	# S8：候选订单拖拽条接线。
	#   · 落点矩形 ← LinePanel（`column_rect(i)`）
	#   · 拖动高亮 → LinePanel（`set_drag_target(i)`）
	#   · 松手 → `_drag_order_to_line(model_id, col)`
	if _dragger != null:
		if _dragger.has_method("set_column_rect_provider") and _panel != null:
			_dragger.set_column_rect_provider(Callable(_panel, "column_rect"))
		if _dragger.has_method("set_drop_highlight_provider") and _panel != null:
			_dragger.set_drop_highlight_provider(Callable(_panel, "set_drag_target"))
		if _dragger.has_signal("dropped"):
			_dragger.connect("dropped", _on_order_dropped)
	# 容器排版时序在 headless / 首帧下不可靠（实测 Body 拿不到剩余高度），
	# 显式声明一次垂直伸缩，避免依赖 .tscn 里那行 size_flags 是否被解析。
	var body := _render_slot.get_parent() as Control
	if body != null:
		body.size_flags_vertical = Control.SIZE_EXPAND_FILL
		_render_slot.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		_render_slot.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_refresh_hint()
	# G2：读档恢复出「炒面待处置」→ 把四选一（维修/换喷嘴/调参重打/弃单）重新铺开。
	# 漏这一步的后果：玩家在四选一界面关掉游戏再进来，`_watching` 仍是 true
	# （状态栏也写着"有活待处置"），但**按钮一个都没有**——按钮是 `_show_actions()`
	# 现场建的，读档不会重建。玩家卡在"机器坏了但没得修"里，只能靠 R/弃档。
	# 必须放在 `_refresh_hint()` 之后：`_show_actions()` 会把 `_hint` 改成四项后果说明，
	# 反过来写的话会被上面那行覆盖回去。
	if _watching and not _postproc_pending_on_load:
		_show_actions()
	# S4：读档恢复的「待后处理」→ 重新弹出拆支撑面板（见 `_load_or_new_game`）。
	# 必须在这之后、`_start_job` 之前：`_start_job` 会把 `_postproc_pending` 覆盖掉。
	if _postproc_pending_on_load:
		_open_postproc_panel(_postproc_difficulty)
	# 读档成功就不开工：那件活还在，`_push_view_state` 会把进度画出来。
	# 这里开工会让读档后的第一帧闪一下"第 0 层"，并且多扣一卷料。
	if not loaded:
		# == S5（G4）/ S8：新开局不再自动开工 ==
		#
		# 正常玩法下开局是"候选待选"（`_order == null`），玩家**把候选单拖到
		# 某台机上**（或按 Q/W/E 快捷方式）才开工。
		# 但**所有验收门禁都假设开局就在打**（它们验的是"选中的档位/进度/结算"），
		# 让它们每次先拖一次单是没必要耦合的——所以：
		# 带任何 `--` 参数的运行（验收/截图模式）自动把第一张候选拖到 1 号机，
		# 与 S8 之前的行为逐位一致，既有门禁一行都不用改。
		#
		# 判据与 `_is_clean_start()` 同一口径（`OS.get_cmdline_user_args()` 非空）。
		_start_job()          # 只洗候选（普通玩法：等玩家拖/按 QWE）
		if _is_clean_start():
			_pick_candidate(0)    # 验收模式：自动「把第 1 张拖到当前选中的机」
	# 一次性打印布局信息，便于排查"模型跑到右下角/过小"的问题
	if _view != null:
		_view._debug_dump_layout()
	# 验收辅助：带 --capture-frame=N 启动时，第 N 帧后把视口存成 PNG 并退出。
	# 这样做是因为外部屏幕截图会受窗口缩放/DPI 影响，不能作为验收依据。
	# ⚠ 必须先 bind 再 setup：`_setup_capture` 会往玩法侧写 `_debug_fail_mult`。
	_verify.bind(self)
	_verify._setup_capture()
	# 验收辅助：--demo-buy=N 开局直接买 N 台机器并给足钱，
	# 用于截图核对 4 列面板在多机下的样子（手动点不到这么多台）。
	# ⚠ 必须在 dispatch **之前**：`--verify-lines-run` 等门禁要求场上已有多条产线，
	# 顺序反了它们会报"只有 1 条产线，无法验证"。
	_verify._apply_demo_buy()
	# 验收门禁统一由 p1_verify.dispatch() 分发（原先这里是 20 个连续 if）。
	_verify.dispatch(OS.get_cmdline_user_args())
	# 验收辅助：--demo-select=N 截图用，开局就选中第 N 台
	_verify._apply_demo_select()
	# 验收辅助：--demo-tier=standard|overdrive|silent 开局按档位键，
	# 配合 --demo-select 截图，用来肉眼核对"档位有没有落到选中那台上"。
	# 必须在 _apply_demo_select 之后：切档作用于"当前选中"。
	_verify._apply_demo_tier()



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
	# == S5（G4）：`new_order` 不再自动"轮转到下一张单" ==
	#
	# 以前这里 `if new_order or _order == null: _advance_order()`——
	# 玩家**完全没有选择**，一轮一轮自动换。现在 `_advance_order()`
	# 只负责洗候选池，`_order` 由玩家按 Q/W/E 决定（`_pick_candidate`）。
	#
	# 所以这里要区分三种调用：
	#   · 首单 / 交单后：`_order == null` → **不开工**，显示候选
	#   · 维修/换喷嘴/调参重打：`_order != null` → 照常开工（保留进度）
	#   · 弃单：`_order` 被清空 → 回候选
	#
	# 注意 `_advance_order` 在这里**不再重复调**——它已经在交单/弃单时调过，
	# 再调一次会把相位多推一格（交 4 单就转了两圈，玩家算不明白）。
	if _order == null:
		# S8：主产线没有在打的单 → **看它的订单列表**。
		#   · 列表有单 → 取一张开打（`_pump_line_queue`）；
		#   · 列表空 → 什么都不开，只把候选洗出来（玩家要拖才能开工）。
		# ⚠ 这里**不再调 `_advance_order()`**：它已经会在交付/补牌时调，
		# 每帧都调会把候选池刷得根本看不清（同一帧 3 张全换了）。
		_pump_line_queue(_state.lines[0])
		if _order == null:
			_state.ensure_candidates(_rng)
			_order_elapsed_h = 0.0
			_refresh_candidates_hint()
			_refresh_status()
			return
		# 列表里取到单了 → 走下面正常开工路径（_order 已被 `_pump_line_queue` 设好）

	# P6：没耗材就开不了工。主产线同样受约束，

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

	# 复工（keep_ratio > 0）不需要新料，见上面的门禁说明。
	# 调参重打是 keep_ratio == 0，但它也是"接着打同一单"，所以看 new_order 判断。
	_start_job_on(_state.lines[0], keep_ratio, not new_order)
	# 主产线的任务要接失败信号（后台产线靠轮询状态，见 _advance_extra_lines）
	if _job != null and not _job.failed_at_layer.is_connected(_on_failed):
		_job.failed_at_layer.connect(_on_failed)
	# S0：模型也从表造（层数/每层秒数真源在 data/models.json，.tres 只给 area_curve）。
	# 统一走 `_sync_view_model` —— 以前这里自己设 `_view.model_data`，而**读档**
	# 不走 `_start_job`（见 `_sync_view_model` 注释），读档后就丢了。
	_sync_view_model(_state.lines[0])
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


## 换下一单。（S5 / G4：从「按索引轮转 5 张预设」改成「接候选池里的一张」）
##
## == 现在不再自己决定接什么单 ==
## 以前这里直接 `all[_order_index]` —— 玩家**没有任何选择**，
## 于是"这台机适合什么活"这件事在界面里根本不存在。
##
## 现在：候选池由 `_state.roll_candidates()` 生成（按需求相位加权），
## 玩家点一张才 `accept_candidate()`。这里只负责**重新洗一轮候选**。
##
## == 相位谁来推 ==
## 只在**交付一单**时推（`_settle_order` 末尾调 `_state.advance_demand_phase()`）。
## 起初我把它写在 `_advance_order` 里，而 `_advance_order` 在 `_start_job`
## 的"没有在打的单"分支也会被调——于是**开局就白推了一格**，
## 且每次交单后会连推两格（`_settle_order` 一次 + `_start_job` 一次）。
## 玩家算不明白相位，因为它不按交单次数走。
##
## == 为什么 `_order_index` 还留着 ==
## 存档里有 `order_index` 字段（v1 档），读档时也要兼容。
## 它现在只是"候选池的轮次"，不再索引 `OrderDef.presets()`。
func _advance_order() -> void:
	_state.roll_candidates(_rng)
	_order_index += 1
	_order_elapsed_h = 0.0
	_last_settlement_text = ""
	_settlement_ttl = 0.0
	_last_outcome_text = ""


## S8：把候选池补满 3 张。
##
## 拖拽式接单之后，候选池是**牌堆**：玩家每拖走一张，池里就少一张。
## 所以「补牌」必须发生在一个固定的时机——这里选**交付一单之后**
## （以及开局时一次）。
##
## == 为什么不是「一拖走就补」==
## 那样玩家把一张单拖走后牌堆立刻换一张新牌，可以无限拖——候选池
## 就退化成 "随便挑模型" 的菜单了，S5 的「需求相位加权抽样」失去意义
## （相位只影响你看到什么，但你永远能拖到想要的）。
##
## 补满的调法是 `roll_candidates()`：它本来就按需求相位加权无放回抽 3 个，
## 再抽一次就是一轮新的选择。旧的候选如果还剩（玩家没拖完）——
## 也一起换掉：**交付这件事就该刷新市场**，否则那几张旧牌会挂很久。
func _fill_candidates() -> void:
	_state.roll_candidates(_rng)


## S8：玩家把候选池里的一张单**拖到了某台机**上。
##
## == 这是订单列表的唯一入口 ==
## 拖拽 = 「从候选池取走这张卡」+「放进这台机的订单列表末尾」，两步原子完成：
##   · 卡不在池里 → 拒绝（可能是拖拽的两个事件重复触发 / 被别的流程消耗了）
##   · 这台机没买（index 越界）→ 拒绝
##   · 台机正在维修 / 待后处理 → **照入队**（排产计划不该被临时状态挡住），
##     只是不会立刻开打（`_pump_line_queue` 会等它空了再取）
##   · 台机现在空闲 → 立刻 `_pump_line_queue`，玩家会看到它马上开打
##
## 返回值：这张单有没有被收下（给门禁与调用方判断用）。
## S8：拖拽条把一张候选单拖到了第 `col` 列上（信号回调）。
## 只做转接 —— 真正的逻辑在 `_drag_order_to_line`（门禁也直接调那个）。
func _on_order_dropped(model_id: StringName, col: int) -> void:
	_drag_order_to_line(model_id, col)


func _drag_order_to_line(model_id: StringName, line_index: int) -> bool:
	if _state.lines.is_empty():
		return false
	if line_index < 0 or line_index >= _state.lines.size():
		return false
	if not _state.take_candidate(model_id):
		return false
	var line: ProductionLine = _state.lines[line_index]
	line.enqueue_model(model_id)
	# 这台机现在能开工就立刻开工（队列里还有别的单也不管——
	# `_pump_line_queue` 只取队头一张，剩下的打完再取）。
	_pump_line_queue(line)
	# 玩家的拖拽立刻落盘：拖完两张、关掉游戏，回来得是同样两张排产计划。
	_save_game()
	_refresh_status()
	return true


## 本单已耗游戏小时。炒面、恢复空窗、重打全算——这正是"失败会花钱"的路径。
func _order_hours() -> float:
	return _order_elapsed_h


## 按**当前档位**算，打完这件模型还剩多少游戏小时。
##
## 取商店第 n 件商品。越界返回 null（`_try_buy` 已经容忍 null）。
##
## == 为什么不直接 `catalog()[n]` ==
## 商店清单会随切片增长（S1 从 3 件变 5 件），写死下标会在某次改动后越界。
## 越界时 Godot 直接报错崩掉——一个按键崩游戏，比"按了没反应"糟得多。
func _shop_item_at(n: int) -> ShopItem:
	var cat := ShopItem.catalog()
	return cat[n] if n >= 0 and n < cat.size() else null


## 当前档位下打完这件还要多久——按档位与机型速度算。
## 注意与 `_order_elapsed_h` 区分：那个是订单已经花掉的时间（含维修等待），
## 这个是"从现在起还要打多久"。两者之差才是真正的余量。
func _model_hours_left() -> float:
	if _job == null or not _job.is_active():
		return 0.0
	var remain_layers := float(_job.total_layers) - _job.layer_progress
	if remain_layers <= 0.0:
		return 0.0
	# 层耗时按档位与**机型速度**折算（`job.seconds_per_layer` 已在
	# ProductionLine.for_line 里除过机型速度，这里只需再乘档位）。
	var sec_per_layer := float(_job.seconds_per_layer) / maxf(_tier.speed_multiplier, 0.01)
	return remain_layers * sec_per_layer / 3600.0


## 按模型参数算"这一单从头打到尾要多少游戏小时"（标准档）。
func _full_job_hours() -> float:
	if _job == null:
		return 0.0
	return float(_job.total_layers) * float(_job.seconds_per_layer) / 3600.0


## S4：主产线打完 → 进入「待后处理」并弹出拆支撑面板。
##
## 这一刻**还没结算**（钱没进账、订单没清）。门禁 `--verify-postproc-state`
## 钉住的正是这条语义：`postproc_pending == true` 且 `is_idle() == false`。
##
## `_watching` 一起置真：它在 `_process` 里是「主产线这一帧不推进」的总闸
## （四选一等待时也是它）。不置的话 `_process` 会拿 DONE 的 job 继续
## `tick()`——虽然 tick 会直接返回，但 `_advance_extra_lines` 之外的分支
## 会走到 `_settle_order()` 去，等于把后处理跳过去。
func _begin_postproc() -> void:
	var line := _state.lines[0]
	if not line.begin_postproc():
		# 不是 DONE（或没有 job）——不该走到这里。落回直接结算，
		# 免得卡在「永远不结算」的状态里（比 Red 更糟的是静默卡死）。
		push_warning("[postproc] begin_postproc() 拒绝：job 不是 DONE，改为直接结算")
		_settle_order()
		return
	_watching = true
	# 难度取**这份模型**的 supports_removal（不是随机）：玩家要能看出
	# 「这件本来就难拆」而不是「我手抖」。S5 起模型是表里的一行。
	_postproc_difficulty = Balance.model_supports_removal(line.model_id)
	# 新一件开始 → 上一次的质检结论作废（否则上一件没过、这一件会被连坐压价）。
	_postproc_inspection_passed = true
	_postproc_inspection_note = ""
	_open_postproc_panel(_postproc_difficulty)


## S4：开拆支撑面板（灰盒）。挂到**置顶 canvas 层**、玩家点完发 `item_finished`。
##
## ⚠ **为什么面板必须挂在独立 CanvasLayer（layer=100）下**（2026-12 修「拆支撑拆不动」）：
## 玩家报「拆支撑拆不动」——方块画出来了、但**点上去没反应**。实测复现：
##   · 面板挂在 `self`（Node2D → CanvasLayer 0）；
##   · 场景里的 `UI` 是 **CanvasLayer `layer=1`**，画在面板**之上**；
##   · `UI/Root` 的 `Body/LeftColumn` / `Body/RenderSlot`（两个 `Control`，
##     默认 `mouse_filter=STOP`，各占 608×940）正好铺在方块板上；
##   · 鼠标点方块 → 先被这两个 Control 吃掉 → `PostProcSpike._gui_input` 收不到
##     （实测：走 viewport 的点击 `clicks=0`，直接调 `_gui_input` 则 `clicks=1`）。
##   · 视觉上也是同一件事：截图里色块被「打印机卡片 / 还剩耗材 / 底部状态」盖住。
## 之前的「`fit_to_viewport()` 让底色铺满」只解决了**画**（盖住 2.5D 模型），
## 没解决 **UI 在它上面** 这一层；现在 put 到 layer=100，画和鼠标都在 UI 之上。
## （同 `--postproc-spike` 可玩入口的做法，见 `p1_verify._run_postproc_spike()`。）
##
## == 现在面板摆进 RenderSlot（与模型同一个位置） ==
## 原来是全屏覆盖层（`fit_to_viewport()`），整块底色盖住整个界面——
## 玩家拆支撑时看不到打印机/订单/耗材。现在改成 `fit_to_rect(render_slot rect)`：
## 面板只占右侧渲染区那一格，其余 UI 照常可见。
## 尺寸/位置仍由 `PostProcSpike` 自己设（不靠 anchors：CanvasLayer 不是 Control，
## anchors 算不出 RenderSlot 的几何——见 `fit_to_rect` 的说明）。
func _open_postproc_panel(difficulty: int) -> void:
	_close_postproc_panel()
	# 置顶 canvas 层：layer 100 >> UI 的 layer 1（越大的层越靠上、越先收鼠标）。
	var layer := CanvasLayer.new()
	layer.name = "PostProcLayer"
	layer.layer = 100
	add_child(layer)
	_postproc_layer = layer
	var panel := PostProcSpike.new()
	panel.one_shot = true
	layer.add_child(panel)
	# 面板摆进 **RenderSlot**（与 2.5D 模型 / 打印机同一个位置），不再铺满整个视口。
	# 尺寸/位置要在 `begin_one_shot` 之前设好：`begin_one_shot` 会调 `_build_layout`，
	# 而 `_build_layout` 按 `_panel_size` 排格子——顺序反了格子还按兜底 720×420 摆。
	panel.fit_to_rect(_render_slot_rect_in_layer(layer))
	panel.begin_one_shot(difficulty)
	panel.item_finished.connect(_on_postproc_item_finished)
	_postproc_panel = panel
	_settlement_ttl = 0.0
	_last_settlement_text = ""
	_last_outcome_text = "后处理：点掉全部支撑组（同色一组），误击率 > 30%% 会报废重来"
	_refresh_status()


## 把 RenderSlot 的矩形换算成**面板自己那个 CanvasLayer 的坐标**。
##
## == 为什么需要换算 ==
## `_render_slot.get_global_rect()` 拿到的是 **UI CanvasLayer（layer 1）坐标系**下的
## 矩形；而面板挂在 `PostProcLayer`（layer 100）下，两层的 canvas transform 不同
## （layer 1 可能有自己的 offset/scale，尤其窗口缩放时）。
## 直接把 UI 层的坐标塞给面板 → 面板错位（和 `_layout_render_slot` 当年踩的坑同款）。
##
## 换算方式：把矩形从「画布坐标」转成「视口坐标」再转成面板层的画布坐标——
## 与 `_layout_render_slot` 里 `- canvas_transform.affine_inverse().origin` 同一个口径，
## 只是方向反过来（那里是把视口坐标转成画布坐标）。
##
## 兜底：布局还没算完时 `_render_slot.size` 是 (0,0)（首帧 / headless 早期），
## 此时退回整个视口——面板至少能被看见（不会 size=0 导致点不动，门禁 `--verify-postproc-flow`
## 的 ②b 断言「size 非 0」也靠这条兜底）。
func _render_slot_rect_in_layer(layer: CanvasLayer) -> Rect2:
	if _render_slot != null:
		var slot_rect := _render_slot.get_global_rect()
		if slot_rect.size.x >= 1.0 and slot_rect.size.y >= 1.0:
			# UI 层坐标 → 视口坐标：乘上 UI 层的 final transform。
			# ⚠ CanvasLayer **没有** canvas_transform（那是 CanvasItem 的属性）——
			# 用 get_final_transform() 才是 CanvasLayer 的正确 API。踩过一次：
			# 「Invalid access to property or key 'canvas_transform' on a CanvasLayer」。
			# 用完整的 2D 仿射变换（不是只取 .origin 加减），这样将来给 UI 层加
			# offset / scale / rotation 也不会算错。
			var ui_layer_node := get_node_or_null("UI")
			var viewport_rect := slot_rect
			if ui_layer_node is CanvasLayer:
				viewport_rect = (ui_layer_node as CanvasLayer).get_final_transform() * slot_rect
			# 视口坐标 → 目标层（面板层）画布坐标：乘目标层 final transform 的逆。
			var target_inv: Transform2D = layer.get_final_transform().affine_inverse()
			return target_inv * viewport_rect
	# 兜底：视口整块（不让面板变成 0 尺寸）。
	var vp := get_viewport()
	if vp != null:
		return Rect2(Vector2.ZERO, vp.get_visible_rect().size)
	return Rect2(Vector2.ZERO, Vector2(PostProcSpike.PANEL_W, PostProcSpike.PANEL_H))


## S4：拆完一件 → 收面板 → `finish_postproc()` → **一步附加判定（质检）** → 才真正结算。
##
## == 这一步是什么（ROADMAP S4 的降级条款） ==
## 原文：「质检 / 分拣两道工序降级为『拆支撑后一步附加判定』，完整三工序留到 EA」。
## 所以这里**不弹第二道小游戏、不新增点击**：拆完直接出判定结论
## （`PostProc.inspection_verdict`），过了全额、没过按 `POSTPROC_FAIL_PAY_RATIO` 压价。
func _on_postproc_item_finished(clicks: int, misclicks: int, elapsed_ms: float) -> void:
	print("[postproc] 拆完：难度 %d，有效点击 %d，误击 %d，耗时 %.0fms"
		% [_postproc_difficulty, clicks, misclicks, elapsed_ms])
	_close_postproc_panel()
	var line := _state.lines[0]
	line.finish_postproc()
	_watching = false
	# ---- 一步附加判定（质检）----
	# 先判后结算：判据只用来决定"这一单的报酬打不打折"，
	# 不改 `postproc_pending` 的语义（那条由 `finish_postproc()` 单独管）。
	var verdict := PostProc.inspection_verdict(misclicks, elapsed_ms, _postproc_difficulty)
	_postproc_inspection_passed = bool(verdict["passed"])
	_postproc_inspection_note = str(verdict["summary"])
	# 存档版（结算后仍可读，见字段说明）。
	_last_postproc_inspection_passed = _postproc_inspection_passed
	_last_postproc_inspection_note = _postproc_inspection_note
	print("[postproc] 质检：%s（%s）" % [
		"通过" if _postproc_inspection_passed else "不过", _postproc_inspection_note])
	_last_outcome_text = ""
	_settle_order()


## S4：收起并销毁后处理面板（结算前 / 重开时都要调，避免残留面板挡住 UI）。
func _close_postproc_panel() -> void:
	if _postproc_panel != null and is_instance_valid(_postproc_panel):
		_postproc_panel.queue_free()
	_postproc_panel = null
	# 置顶 canvas 层一起销毁（面板没了还留着空层没意义，而且下次 `_open` 会重建）。
	if _postproc_layer != null and is_instance_valid(_postproc_layer):
		_postproc_layer.queue_free()
	_postproc_layer = null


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
	var r := OrderSettlement.deliver(_order, _order_elapsed_h, line.tags())
	# S4：**一步附加判定（质检）** 的后果 —— 没过就按 `POSTPROC_FAIL_PAY_RATIO` 压价。
	# 只在「刚做过后处理」时生效（`_postproc_inspection_passed` 默认 true：
	# 弃单 / 验收直调进来的单没有质检这回事，不做任何改动）。
	# 与后台产线 `_settle_line` 里那条折算是**同一个常量、同一个口径**——
	# 手动拆的那台按实际拆没拆好算，后台那几台按合格率折算。
	if _postproc_enabled and not _postproc_inspection_passed:
		r.payment = int(float(r.payment) * POSTPROC_FAIL_PAY_RATIO)
		print("[postproc] 结算压价：%s → 报酬 ×%.2f = %d 元"
			% [_postproc_inspection_note, POSTPROC_FAIL_PAY_RATIO, r.payment])
	# S3：技能效果**在最终金额上乘**（唯一口径在 `SkillDef.apply_to_result`）。
	# 放在质检压价**之后**：技能是玩家加成，不该把「这单没做好」也一起放大。
	SkillDef.apply_to_result(r, _state.unlocked_skills,
		Balance.by_model(line.model_id), Balance.by_printer(line.printer_id))
	var paid := _state.apply_settlement(r)
	# ⚠ G2 起**交付不再扣料**：那一卷在开工时就领掉了（Shop.start_job）。
	# 曾经这里有一行 `Shop.consume_filament(_state)`，那是"只玩一台机耗材永远不减"
	# 那个 bug 的补丁。改成开工预扣后，留着它就是双重扣料——
	# 一单扣两卷，一条产线的产能在几单内就会被凭空吃掉。
	# `_test_filament_charged_once_per_job` 会在交付路径上重复扣料时报红。
	var text := "【%s】%s" % [_order.display_name, r.summary]
	# S4：质检没过要让玩家**看见原因**，否则"这单怎么少了钱"只能靠猜。
	if _postproc_enabled and not _postproc_inspection_passed:
		text += "（%s）" % _postproc_inspection_note
	var stats := "余额 %d，交付 %d 单（按期 %d / 超时 %d / 违约 %d）" % [
		_state.money, _state.orders_delivered,
		_state.orders_on_time, _state.orders_late, _state.orders_breached]
	print("[order] %s 用时 %.2fh / 时限 %.1fh -> %+d 元，%s"
		% [r.order.display_name, r.delivered_h, r.order.deadline_h, paid, stats])
	# 清掉已成交的订单，再开下一单（_advance_order 会清结算文字，所以文字最后写）
	line.order = null
	# S4：质检结论**用完即弃**——它是「这一单」的结论，留着会污染下一单
	# （`_postproc_inspection_passed` 默认 true 的语义就是"没有质检这回事"）。
	_postproc_inspection_passed = true
	_postproc_inspection_note = ""
	# S5（G4）：交付一单 = 需求相位前进一格。这是相位**唯一**的推进点，
	# 写在 `_advance_order` 里会被"没有在打的单"分支重复调用（见那里的说明）。
	_state.advance_demand_phase()
	# S8（订单拖拽）：交付后**不再自动接单**。
	# 旧代码 `_start_job(0.0, true)` 会从候选池里"轮转下一张"——玩家没有
	# 决定过打什么；而拖拽式订单列表的规则是「这台机的列表里有什么就打什么」。
	# 现在：
	#   · 列表还有单 → `_pump_line_queue` 取下一张接着打；
	#   · 列表空 → 什么都不开，`_push_view_state` 会画「空闲中」，等玩家拖单。
	# 候选池补牌也挪到这里：一张牌被用掉之后马上洗一轮新的（池子始终满 3 张）。
	_pump_line_queue(line)
	_fill_candidates()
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

		# S8：空闲 → 从这台机的**订单列表**取下一张。
		#
		# == 为什么不再「有空就自动开工」（用户 2026-12-20：「订单做成拖拽式，
		# 可以放到一台机子上面，加入该机订单列表，按顺序打印」「停在空闲中」）==
		# 旧的 `_start_job_on(line, 0.0)` 会凭空造一张单——玩家完全不知道它在打
		# 什么（`_start_job_on` 兜底 `OrderDef.from_model(line.model_id)`），
		# 而且拖拽这件事就失去意义了：机器自己会抢单。
		# 现在列表空 → 什么都不做 → 面板/渲染区停在「空闲中」，等玩家拖单进来。
		if line.job == null or not line.job.is_active():
			_pump_line_queue(line)
			continue

		if line.tick(game_sec):
			_settle_line(line)


## S8：这台机的订单列表里有单、而且它现在能开打 → 取一张开打。
##
## == 为什么单独一个函数（主/副产线共用）==
## 「空闲 → 从队列取单」这件事必须**只有一份实现**：1 号机在 `_process` 里、
## 2/3/4 号机在 `_advance_extra_lines` 里，两处各写一遍迟早会分叉
## （这个仓库已经吃过\"两条推进路径不一致\"的亏：`_advance_extra_lines_by`）。
##
## 只在「能开打」时取单：
##   · `recovery_left > 0`（维修空窗）→ 不取（那段时间机器停着）
##   · `postproc_pending`（打完待拆支撑）→ 不取（否则待处理那件被顶掉）
##   · `job` 还活着 → 不取（不打断正在打的那件）
## 没料（`filament_rolls <= 0`）时**照取**：`_start_job_on` 会把它变成
## `job = null` + 面板显示「等料」，而单子已经从队列里出队了——
## 这正是「这单已开不了工」该在的状态（玩家补料后它会从原本要打的那张开始）。
func _pump_line_queue(line: ProductionLine) -> void:
	if line == null:
		return
	if line.recovery_left > 0.0 or line.postproc_pending:
		return
	if line.job != null and line.job.is_active():
		return
	var mid := line.dequeue_model()
	if mid.is_empty():
		return
	line.model_id = mid
	line.order = OrderDef.from_model(mid)
	line.elapsed_h = 0.0
	_start_job_on(line, 0.0)


## 主产线的 `job` 换了（列表取单 / 维修复工）→ 把失败信号重新接上。
##
## 这个连接原先只在 `_start_job` 里做。S8 之后主产线的 job 可能由
## `_pump_line_queue` 造出来（不经过 `_start_job`），漏接的话
## **下一次炒面不会弹四选一**——玩家只能看着一坨面停在那里。
## 后台产线靠轮询状态，不需要这个信号。
func _sync_primary_failed_signal() -> void:
	if _job == null:
		return
	if not _job.failed_at_layer.is_connected(_on_failed):
		_job.failed_at_layer.connect(_on_failed)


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
	# 现在唯一出处是 data/models.json，模拟器读同一份。
	#
	# S0：按**这条产线自己的** model_id 取，而不是全局唯一值——
	# 否则 S5 的 10 个模型在实机里全都会按第一号模型的层数去打。
	if line.model_id.is_empty():
		line.model_id = Balance.default_model_id()

	# S5：订单**跟着模型走**。以前这里按 `(line.index-1) % 5` 取预设单，
	# 于是订单和模型可以各说各话（订单叫"企业批量件"，实际在打龙形摆件）。
	# 现在只有一条推导：`line.model_id` → `OrderDef.from_model()`。
	# 玩家选的候选模型在 `accept_candidate()` 里已经设好 `line.order`；
	# 这里补的是**那些没有经过选单的路径**（读老档、后台产线自动开工、
	# 测试直接造线），它们不该凭空拿到一张和模型无关的单。
	if line.order == null:
		line.order = OrderDef.from_model(line.model_id)
	if keep_ratio <= 0.0:
		line.elapsed_h = 0.0

	# S1：任务由**产线**构造，机型速度在这里生效（`ProductionLine.for_line`）。
	# 以前这里是 `PrintJob.new(层数, 每层秒数, 失效率)` 三个裸数值，
	# 所有机型共用同一份每层秒数——于是"买了快机器"在画面上只是名号变了。
	# 现在每层秒数按机型 base_speed 缩放，而失效率原样传入：
	# 快机器的代价是"同样的活在更少的钟表时间里积累失败"。
	var job := ProductionLine.for_line(line, line.model_id, _skill_fail_mult_for(line))
	job.set_rng(_rng)
	job.start()
	if keep_ratio > 0.0:
		job.layer_progress = clampf(keep_ratio, 0.0, 0.99) * float(job.total_layers)
	line.job = job


## 这条线当前吃到的技能失效率乘数（S3）。
##
## 查表口径与结算侧同一个函数（`SkillDef.settlement_multipliers`），
## 这里只取 `fail_mult`。没点技能 / 作用域不命中时返回 1.0。
func _skill_fail_mult_for(line: ProductionLine) -> float:
	var m := SkillDef.settlement_multipliers(
		_state.unlocked_skills,
		Balance.by_model(line.model_id),
		Balance.by_printer(line.printer_id))
	return float(m["fail_mult"])


## 额外产线交付一单。只结算，不抢玩家焦点。
##
## == S4：后台产线**不弹小游戏** ==
## ROADMAP S4 原文：「后台产线：自动后处理，按 `supports_removal` 折算合格率，
## **不塞小游戏**」。理由也在那儿：多机之后若每台都要手动拆支撑，玩家会被迫
## 重复 4 次，"重复感"当场坐实——而 GDD 风险 3 正是最担心这个。
##
## 所以这里走**折算**：本件模型越难拆（supports_removal 越高），
## 自动后处理的合格率越低 → 不合格按 `POSTPROC_FAIL_PAY_RATIO` 压价。
## 主产线那边是玩家亲手拆的，只判「拆没拆完」（拆完 = 合格），不压价。
func _settle_line(line: ProductionLine) -> void:
	if line.order == null:
		return
	var r := OrderSettlement.deliver(line.order, line.elapsed_h, line.tags())
	# S4：自动后处理的合格率折算（仅开关打开时；验收模式走原路）。
	# 合格率 `auto_quality(难度)`：难度 1 = 1.0（必过），5 = 0.5（一半过关）。
	# 过关与否用 `_rng` 掷——口径 C 下读档会回灌 seed，所以**同一档案重进两次
	# 结果一致**（这正是「同一存档重进两次结果不同会让 bug 无法复现」那条纪律）。
	var postproc_penalty := 1.0
	if _postproc_enabled:
		var diff := Balance.model_supports_removal(line.model_id)
		var q := PostProc.auto_quality(diff)
		if _rng.randf() >= q:
			postproc_penalty = POSTPROC_FAIL_PAY_RATIO
			r.payment = int(float(r.payment) * postproc_penalty)
			print("[postproc] L%d 自动后处理未过关（难度 %d，合格率 %.0f%%）→ 报酬 ×%.2f"
				% [line.index, diff, q * 100.0, postproc_penalty])
	# S3：技能效果（与主产线同一口径，唯一实现 `SkillDef.apply_to_result`）
	SkillDef.apply_to_result(r, _state.unlocked_skills,
		Balance.by_model(line.model_id), Balance.by_printer(line.printer_id))
	var paid := _state.apply_settlement(r)
	# 同上：交付不扣料，料在 _start_job_on 领过了。
	print("[order] L%d %s 用时 %.2fh / 时限 %.1fh -> %+d 元，余额 %d，耗材 %d"
		% [line.index, r.order.display_name, r.delivered_h, r.order.deadline_h,
		   paid, _state.money, _state.filament_rolls])
	line.order = null
	# S8：交付后从这台机的**订单列表**取下一张（不是凭空造一张）。
	# 队列空 → 保持空闲（渲染「空闲中」），等玩家把候选单拖过来。
	_pump_line_queue(line)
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
	# 改造/模组装到**当前选中**的那台机上——玩家点着 2 号买喷嘴，就该改 2 号。
	# 这里必须显式传：Shop.buy 拿不到"界面选中了谁"这个状态。
	# ⚠ S2：`reject_reason` 也要传 target——模组槽位是**这台机**的，
	# 不传就会拿主产线去判（给 2 号买会被 1 号的槽位误判）。
	var target := _selected_line_obj()
	var r := Shop.reject_reason(_state, item, target)
	if r != Shop.Reject.NONE:
		_last_settlement_text = "买不了：%s（%s）" % [item.display_name, Shop.reject_text(r)]
		_settlement_ttl = SETTLEMENT_TEXT_LIFETIME
		_refresh_status()
		return false

	var before_lines := _state.line_count()
	var ok := Shop.buy(_state, item, PrintSpeedTier.by_id(&"standard"), target)
	if not ok:
		return false
	# 改造类商品要说清落在哪台机上，否则玩家只看到"花了 420"却不确认效果在哪。
	if item.kind == ShopItem.Kind.MOD and target != null:
		_last_settlement_text = "购入 %s，花费 %d 元（装于%s，失效率 ×%.2f，槽 %d/%d）" % [
			item.display_name, item.price, _line_prefix(target),
			target.mod_fail_multiplier(), target.mod_slots_used(), target.mod_slots()]
	elif item.kind == ShopItem.Kind.UPGRADE_NOZZLE and target != null:
		_last_settlement_text = "购入 %s，花费 %d 元（装于%s失效率 ×%.2f）" % [
			item.display_name, item.price, _line_prefix(target), target.fail_rate_multiplier]
	else:
		_last_settlement_text = "购入 %s，花费 %d 元" % [item.display_name, item.price]
	_settlement_ttl = SETTLEMENT_TEXT_LIFETIME

	match item.kind:
		ShopItem.Kind.BUY_PRINTER:
			# S8：新机器**不再自动开工**（旧行为是 `_start_job_on(line, 0.0)`
			# 凭空造一张单）。现在它是一台空机：渲染区画「空闲中」，
			# 等玩家把候选单拖过去。这正是「订单列表 + 拖拽」的语义。
			if _state.line_count() > before_lines:
				_pump_line_queue(_state.lines[_state.line_count() - 1])
		ShopItem.Kind.BUY_FILAMENT:
			# 买料后主产线若在停摆，立刻复工——玩家买料就是为了继续干活，
			# 不该再要求他多做一步。
			# S8：但现在「复工」的含义变成了「从订单列表取一张」：
			# 列表有单才开工；列表空 → 仍停在「空闲中」，等玩家拖单。
			if _job == null:
				_start_job()
			for line in _extra_lines:
				if line.job == null:
					_pump_line_queue(line)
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

	# S4：读档时若主产线是「待后处理」，**要重新弹出拆支撑面板**。
	# 这是 `--verify-postproc-state` 门禁的核心语义：
	# 不恢复的话玩家等于在拆支撑界面关掉游戏，重进后那件活**凭空变成可结算**
	# （后处理小游戏跳过）——而链上不会有任何地方报错，只能靠这条断言钉住。
	if first.postproc_pending:
		_watching = true
		_postproc_pending_on_load = true
		_postproc_difficulty = Balance.model_supports_removal(first.model_id)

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


## 给 `_view.model_data` 缓存：`ModelDef.from_table()` 会 load() .tres，
## 每帧（`_push_view_state` 是每帧调的）重复调用会白读资源。
var _view_model_id: StringName = &""


## 当前视口该画哪个模型。以前只在 `_start_job()` 里设一次——
## **读档不走 `_start_job()`**（`_load_or_new_game()` 成功后 `if not loaded` 整段跳过），
## 于是读档后 `_view.model_data == null`：
##   · `_radius_at()` 没有 area_curve → 回退到兜底**锥形**（玩家看到形状变了）；
##   · `_total_layers()` 回退到 180 → 缩放公式按 180 层算 → 915 层的单被放大顶穿；
##   · 换台机器看时也还是上一台的模型（`--verify-select` 只查了进度/档位）。
## 所以改成**跟着选中产线走**，在 `_push_view_state()` 里同步。
func _sync_view_model(line: ProductionLine) -> void:
	if _view == null or line == null:
		return
	if _view_model_id == line.model_id:
		return
	_view_model_id = line.model_id
	_view.model_data = ModelDef.from_table(line.model_id)
	# model_data 换了 → 总层数变了 → 缩放也得重算（`_region_scale` 读 `_total_layers()`）。
	_view.set_region(Rect2())        # 先强制清一次缓存，下面 `_layout_render_slot` 会重新喂
	_layout_render_slot()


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
	_sync_view_model(line)
	# 这台机手上没有活 → 渲染区画「空闲中」（用户：「在打印机空闲时渲染空闲中」）。
	#
	# == 为什么这里从「return 保留上次画面」改成「画空闲中」 ==
	# 旧写法是：没开工就直接 return，画面停在上一件打完的样子（层数满的模型）。
	# 问题在于玩家点了另一台空闲机时，看到的是**上一台机的满模型**——
	# 他会以为这台也在打，而且打完了。空机需要自己的画面，不能沿用别人的。
	#
	# 注意与「进度 0」（刚开工一层没打）区分：那时 job != null，走下面的正常绘制。
	# `idle` 是独立字段、不看 progress，就是为了不让这两种状态在画面上糊成一片。
	if line.job == null:
		_view.idle = true
		_view.set_print_state(0.0, line.tier, false)
		return
	_view.idle = false
	# 四选一待处置是**主产线专属**的状态；看别的机器时不该把它带过去，
	# 否则第 3 台明明打得好好的，画面上却是一坨炒面。
	#
	# `_watching` 不只代表"四选一"：**拆支撑（后处理）也是它**（`_begin_postproc` 里置真）。
	# 一律当 failed 的话，打完了进入拆支撑那一刻，模型顶上会冒出一坨炒面——
	# 而玩家正在拆的就是这件的支撑。所以只在「真的在等四选一」时才盖 failed。
	var failed := line.job.state == PrintJob.State.FAILED
	if line == _state.lines[0] and _watching and _action_visible():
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
	# S8：候选订单拖拽条跟着候选池刷新（幂等，无变化就跳过）。
	# 放在这里而不是某处专属调用点：候选池一变（拖走 / 交付补牌 / 弃单）
	# 下一个 `_refresh_status` 就会把它画对。
	# S8.1：**打开商店 / 四选一（修理）时把拖拽条收起来**。
	# 用户 2026-12-22：「打开 shop 时、修理时不显示订单列表。」
	# 这两个时候底部分别被商店面板 / 四选一按钮条占住，拖拽条留着只会挤在一起
	# → 不显示更干净。关掉商店 / 选完处置后 `_refresh_status()` 下一帧就放回来。
	if _dragger != null:
		_dragger.visible = not (_any_window_open() or _action_visible())
		if _dragger.has_method("refresh"):
			_dragger.refresh(_state.candidates)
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
	# S6：商店/技能树搬进独立浮窗后，这行只留操作说明——
	# 不再把所有商品塞成一行字（那会把四行提示全挤成一坨）。
	if _order == null:
		_refresh_candidates_hint()
		return
	_hint.text = "1 标准 · 2 过载 · 3 静默 · B 商店 · K 技能树 · R 重打 · Esc 退出"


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
	# S7：炒面待处置时，**1 / 2 / 3 / 4 优先走四选一**。
	# 这几个键平时分别是切换档位（1/2/3）和买第 4 项（4）——
	# 处置界面占了红线的模态位，那些操作此刻本就不该生效
	# （机器坏了，调档/买东西都没意义；按 1 反而会把档切了、人还没修机器）。
	if _watching and _action_visible() and event is InputEventKey \
			and event.pressed and not event.echo:
		var idx := ACTION_HOTKEYS.find((event as InputEventKey).physical_keycode)
		if idx >= 0:
			var acts: Array = PrintFailureAction.all_actions()
			if idx < acts.size():
				_choose_action(PrintFailureAction.action_name(acts[idx]))
			get_viewport().set_input_as_handled()
			return
	# S6：浮窗开关。非模态，打开时不影响其他输入。
	if event.is_action_pressed(&"p1_open_shop"):
		_toggle_shop_window()
		return
	if event.is_action_pressed(&"p1_open_skills"):
		_toggle_skill_window()
		return
	# S5（G4）：候选选单。Q/W/E 只在"没有在打的单"时有效。
	if event.is_action_pressed(&"p1_pick_1"):
		_pick_candidate(0)
		return
	elif event.is_action_pressed(&"p1_pick_2"):
		_pick_candidate(1)
		return
	elif event.is_action_pressed(&"p1_pick_3"):
		_pick_candidate(2)
		return
	elif event.is_action_pressed(&"p1_tier_standard"):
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
	elif event.is_action_pressed(&"p1_buy_4"):
		_try_buy(_shop_item_at(3))
	elif event.is_action_pressed(&"p1_buy_5"):
		_try_buy(_shop_item_at(4))
	elif event.is_action_pressed(&"ui_cancel"):
		# S6：浮窗开着时，Esc 只关浮窗——不退出游戏（否则玩家一按 Esc 就丢进度）。
		if _close_windows():
			return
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


## == S8：候选接单（拖拽时代的 Q/W/E 快捷方式）==
##
## 用户 2026-12-20：「订单做成拖拽式，可以放到一台机子上面，加入该机订单列表，
## 按顺序打印」。
##
## 主力操作是鼠标拖拽（`OrderDragger` → `_drag_order_to_line`）；
## Q / W / E 保留为**键盘快捷方式**：等于「把候选池第 1/2/3 张拖到当前选中的那台机」。
## 保留它是因为：① 键盘操作比拖拽快；② 门禁 `--verify-postproc-flow` 等
## 在验收模式下靠它自动接单（`_pick_candidate(0)`）。
##
## ⚠ 语义与旧版不同：
##   · 旧版永远作用在 `lines[0]`（主产线）；
##   · 现在作用在**当前选中的那台**（与「点哪台就改哪台」的档位/喷嘴同一条规则）。
##   旧版对 `_order != null` 直接 return（"有单在打就别换"）。现在这条门禁
##   挪进了 `_pump_line_queue`：有活时**照单入队**（进列表排队），而不是丢弃。
func _pick_candidate(idx: int) -> void:
	if _state.lines.is_empty():
		return
	# 候选为空时先洗一轮（首次启动 / 读档后 / 补牌前）
	_state.ensure_candidates(_rng)
	if idx < 0 or idx >= _state.candidates.size():
		return
	var mid := _state.candidates[idx]
	# 拖到「当前选中」的那台机 —— 与拖拽同一条路径（同一个函数），
	# 免得键盘和鼠标走两套逻辑。
	if _drag_order_to_line(mid, _selected_line):
		var picked := OrderDef.from_model(mid)
		_last_settlement_text = "接了：%s（限 %.1fh，%d 元）" % [
			picked.display_name, picked.deadline_h, picked.reward_base]
		_settlement_ttl = SETTLEMENT_TEXT_LIFETIME
		_refresh_status()


## 候选单的一行描述（给 hint 用）。
func _candidate_line(n: int) -> String:
	if n < 0 or n >= _state.candidates.size():
		return ""
	var mid := _state.candidates[n]
	var o := OrderDef.from_model(mid)
	var tags := ""
	if o.required_tags.size() > 0:
		tags = "  [%s]" % ",".join(o.required_tags)
	return "%s  %s  限 %.1fh  %d 元%s" % [
		"QWE"[n] if n < 3 else str(n + 1),
		o.display_name, o.deadline_h, o.reward_base, tags]


## 没有在打的单时，把候选单写进 hint 区。
##
## == 为什么用 hint 而不是新建 Label ==
## `_hint` 在 `_refresh_hint()` 里本来就被"按键说明"占用，而候选单
## 正是"现在该按什么键"——两者是同一类信息。新建一个控件反而要处理
## 排版、缩放、遮挡，而这一版的目标只是"让玩家看见选项"。
func _refresh_candidates_hint() -> void:
	if _hint == null or _order != null:
		return
	# 每帧都要调的 —— 所以只做最小事：
	# 候选没变（同一批 id）就直接复用上次拼好的文字。
	# 变一次才去拼（`OrderDef.from_model` 会深拷贝模型表，每帧 3 次太浪费）。
	if _hint_candidates_cache == _state.candidates:
		return
	_hint_candidates_cache = _state.candidates.duplicate()
	_state.ensure_candidates(_rng)
	var rows: Array[String] = ["可接的活（按 Q / W / E 选一张）："]
	for i in range(_state.candidates.size()):
		var row := _candidate_line(i)
		if not row.is_empty():
			rows.append("  " + row)
	_hint.text = "\n".join(rows)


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
	# S5（G4）：**空机也允许调档**。
	#
	# 以前这里要求 `line.job.is_active()`——因为"没在打的活，调档没意义"。
	# 但 G4 之后开局是"候选待选"，`job == null` 成了常态，
	# 于是你点哪台机按 1/2/3 都没反应（门禁 tier 就是这么红的）。
	#
	# 玩家视角也站得住：先调好档位再开工是完全合理的操作。
	# 真正"调档无意义"的只有维修中的机器（它连活都停了）。
	if line.recovery_left > 0.0:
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


## 机器名前缀，如 "打印机2（中型机 · 主力）   "。没有产线时返回空串。
##
## Detail 与 Status 两处都用它，避免一个写"打印机2"、另一个写"2号"——
## 同一个玩家概念应该是同一个词。
func _line_prefix(line: ProductionLine) -> String:
	if line == null:
		return ""
	# == S1：每台机都要标型号，不再只标 1 号 ==
	# P6 时期只有 1 号机有型号名，后台机全是"买同一型号"，所以只标 1 号还说得过去。
	# S1 起商店里能买到**三种不同机型**，不标型号的话玩家根本分不清
	# 第 2 台是中型的还是树脂的——而它们的打法完全不一样。
	#
	# 型号名从机型表取（`Balance.by_printer`），不读 `_printer`：
	# `_printer` 只装了开局那一台，拿它给别的机器起名会把三台都叫成入门机。
	var pname := String(Balance.by_printer(line.printer_id).get("display_name", ""))
	if not pname.is_empty():
		return "打印机%d（%s）   " % [line.index, pname]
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
	# S6：商店浮窗里的模组按钮跟着选中那台走（槽位/已装/可买都是这台机的状态）
	_refresh_shop_window()
	# S6：技能浮窗按钮的可用状态跟着技能点/前置走
	_refresh_skill_window()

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


## S6：建商店浮窗（独立浮窗，非模态，`B` 键开/关）。
##
## == 为什么从底部的按钮行/提示行改成浮窗 ==
## S2 的模组按钮行 + S3 的技能按钮行 + 商店提示行，一起把主界面底部挤满了。
## 现在商店浮窗一屏列出全部商品（机器/改造/耗材/模组），玩家点一下就买；
## 浮窗不暂停时间（非模态）——打印照常跑，玩家边看边买。
func _build_shop_window() -> void:
	if _shop_window == null:
		return
	_settlement_ttl = 0.0
	for c in _shop_window.get_children():
		c.queue_free()
	_shop_window.visible = false

	var root := VBoxContainer.new()
	root.add_theme_constant_override("separation", 8)
	_shop_window.add_child(root)

	var title := Label.new()
	title.name = "Title"
	title.text = "商店（B 关闭）  余额 ¥%d" % _state.money
	title.add_theme_font_size_override("font_size", 22)
	root.add_child(title)

	var body := HBoxContainer.new()
	body.name = "Body"
	body.add_theme_constant_override("separation", 16)
	root.add_child(body)

	# 左列：设备 / 改造 / 耗材；右列：模组（每个模组一个按钮，装到选中那台机）。
	var plain_col := VBoxContainer.new()
	plain_col.name = "Plain"
	plain_col.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	body.add_child(plain_col)

	var mod_col := VBoxContainer.new()
	mod_col.name = "Mods"
	mod_col.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	body.add_child(mod_col)

	var plain_title := Label.new()
	plain_title.text = "设备 / 改造 / 耗材"
	plain_title.add_theme_font_size_override("font_size", 18)
	plain_col.add_child(plain_title)

	var mod_title := Label.new()
	mod_title.text = "改造模组（装到选中的那台机）"
	mod_title.add_theme_font_size_override("font_size", 18)
	mod_col.add_child(mod_title)

	for item in ShopItem.catalog():
		if item == null:
			continue
		var b := Button.new()
		b.name = "Item_%s" % String(item.id)
		b.alignment = HORIZONTAL_ALIGNMENT_LEFT
		b.text = "%s  ¥%d" % [item.display_name, item.price]
		b.tooltip_text = "%s\n%s" % [item.effect_text, item.decision_change]
		b.pressed.connect(_try_buy.bind(item))
		if item.kind == ShopItem.Kind.MOD:
			mod_col.add_child(b)
		else:
			plain_col.add_child(b)

	_refresh_shop_window()


## S6：刷商店浮窗：标题余额、每件商品按钮的可用状态与提示。
##
## 唯一判据仍是 `Shop.reject_reason`（和旧 `_refresh_mod_buttons` 同一口径：
## 不在这里重复写规则，只把结论画成按钮状态）。
func _refresh_shop_window() -> void:
	if _shop_window == null:
		return
	# ⚠ 浮窗关闭时**不要**刷新：`_refresh_status()` 每帧调这里，而
	# `ShopItem.catalog()` 会经 `ModDef.all()` 读一次 mods.json（磁盘 IO）。
	# 每帧做 1 次 IO 会让 `--verify-filament-e2e` 那种 600 帧循环超时。
	if not _shop_window.visible:
		return
	var title := _shop_window.find_child("Title", true, false) as Label
	if title != null:
		title.text = "商店（B 关闭）  余额 ¥%d" % _state.money
	var line := _selected_line_obj()
	for item in ShopItem.catalog():
		if item == null:
			continue
		var b := _shop_window.find_child("Item_%s" % String(item.id), true, false) as Button
		if b == null:
			continue
		var r := Shop.reject_reason(_state, item, line)
		b.disabled = r != Shop.Reject.NONE
		if r != Shop.Reject.NONE:
			b.tooltip_text = "%s\n%s\n（%s）" % [
				item.effect_text, item.decision_change, Shop.reject_text(r)]
		else:
			b.tooltip_text = "%s\n%s" % [item.effect_text, item.decision_change]


## S6：建技能树浮窗（独立浮窗，非模态，`K` 键开/关）。
## 三条路径分列展示（artisan / merchant / automation），每节点带成本与效果说明。
func _build_skill_window() -> void:
	if _skill_window == null:
		return
	for c in _skill_window.get_children():
		c.queue_free()
	_skill_window.visible = false

	var root := VBoxContainer.new()
	root.add_theme_constant_override("separation", 8)
	_skill_window.add_child(root)

	var title := Label.new()
	title.name = "Title"
	title.text = "技能树（K 关闭）  技能点 %d" % _state.skill_points
	title.add_theme_font_size_override("font_size", 22)
	root.add_child(title)

	var body := HBoxContainer.new()
	body.name = "Body"
	body.add_theme_constant_override("separation", 16)
	root.add_child(body)

	for p in SkillDef.PATHS:
		var col := VBoxContainer.new()
		col.name = "Path_%s" % String(p)
		col.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		body.add_child(col)

		var head := Label.new()
		head.text = _skill_path_name(p)
		head.add_theme_font_size_override("font_size", 18)
		col.add_child(head)

		for s in SkillDef.by_path(p):
			var b := Button.new()
			b.name = "Skill_%s" % String(s.id)
			b.alignment = HORIZONTAL_ALIGNMENT_LEFT
			b.tooltip_text = "%s\n%s" % [s.effect_text, s.decision_change]
			b.pressed.connect(_choose_skill.bind(s.id))
			col.add_child(b)

	_refresh_skill_window()


## S6：按技能点 / 前置 / 已解锁状态刷技能浮窗的按钮。
## 唯一判据是 `FarmRunState.can_unlock_skill`（不在这里重复写规则）。
func _refresh_skill_window() -> void:
	if _skill_window == null:
		return
	# 同 `_refresh_shop_window`：关闭时跳过（`SkillDef.all()` 每次读 skills.json）。
	if not _skill_window.visible:
		return
	var title := _skill_window.find_child("Title", true, false) as Label
	if title != null:
		title.text = "技能树（K 关闭）  技能点 %d" % _state.skill_points
	for s in SkillDef.all():
		var b := _skill_window.find_child("Skill_%s" % String(s.id), true, false) as Button
		if b == null:
			continue
		var owned := _state.unlocked_skills.has(s.id)
		b.disabled = owned or not _state.can_unlock_skill(s.id)
		b.text = "%s  %s" % [s.display_name,
			"✓ 已解锁" if owned else "（%d 点）" % s.cost]


## 技能路径的中文显示名（与 GDD §5.2 一致性：匠人 / 商人 / 自动化）。
func _skill_path_name(p: StringName) -> String:
	match p:
		&"artisan": return "匠人"
		&"merchant": return "商人"
		&"automation": return "自动化"
	return String(p)


## S3：点技能。成功就刷新 + 存盘（技能点与解锁状态都是局内事实）。
func _choose_skill(skill_id: StringName) -> void:
	if not _state.unlock_skill(skill_id):
		_last_settlement_text = "技能点不够 / 前置未满足"
		_settlement_ttl = SETTLEMENT_TEXT_LIFETIME
		_refresh_status()
		return
	var s := SkillDef.by_id(skill_id)
	_last_settlement_text = "已解锁技能：%s（%s）" % [s.display_name, s.effect_text]
	_settlement_ttl = SETTLEMENT_TEXT_LIFETIME
	_refresh_status()
	_save_game()


## S6：开/关商店浮窗（`B` 键）。非模态：不暂停时间、不锁主界面。
func _toggle_shop_window() -> void:
	if _shop_window == null:
		return
	_shop_window.visible = not _shop_window.visible
	if _shop_window.visible:
		_refresh_shop_window()


## S6：开/关技能树浮窗（`K` 键）。非模态：不暂停时间、不锁主界面。
func _toggle_skill_window() -> void:
	if _skill_window == null:
		return
	_skill_window.visible = not _skill_window.visible
	if _skill_window.visible:
		_refresh_skill_window()


## S6：任意浮窗是否打开（`Esc` 判定：有浮窗先关，无则退出）。
func _any_window_open() -> bool:
	return (_shop_window != null and _shop_window.visible) \
		or (_skill_window != null and _skill_window.visible)


## S6：关掉所有浮窗（返回是否有关掉一个）。
func _close_windows() -> bool:
	var closed := false
	if _shop_window != null and _shop_window.visible:
		_shop_window.visible = false
		closed = true
	if _skill_window != null and _skill_window.visible:
		_skill_window.visible = false
		closed = true
	return closed


## 四选一按钮上的键号（1 起）。`_unhandled_input` 与按钮文字共用这一份，
## 免得"按钮写着 [2]、按 2 却没反应"这种事再发生。
const ACTION_HOTKEYS := [KEY_1, KEY_2, KEY_3, KEY_4]


func _show_actions() -> void:
	if _action_box == null:
		return
	for c in _action_box.get_children():
		c.queue_free()
	# 四选一：对应 GDD §4.1 的失败处置。
	# 按钮上直接写出"这次会付出什么"，否则玩家无从比较（P4b 的核心）。
	#
	# S7：「按不动、也没有按键说明」——原来的按钮只是一个 20px 高的小黑块，
	# 后果全挤在底部 Hint 的小字里（还被其它提示挤掉过）。现在把
	# **键号 + 名字 + 后果** 全部写进按钮本身，并把按钮做高做大。
	var acts: Array = PrintFailureAction.all_actions()
	for i in acts.size():
		var act: PrintFailureAction.Action = acts[i]
		var o := PrintFailureAction.describe(act)
		var b := Button.new()
		b.text = "[%d] %s\n%s" % [i + 1, PrintFailureAction.action_name(act), o.summary]
		b.tooltip_text = o.summary
		b.custom_minimum_size = Vector2(0, 64)
		b.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		b.add_theme_font_size_override("font_size", 18)
		# 文字必须**换行**：四个按钮各自的后果有 20—30 字，不换行时 Button 的
		# 最小宽度按整行长字算（最长的「调参重打」约 420px）→ HBox 总宽 > 1280
		# → 把 Root 顶出视口 → 左边被裁（实测「打印机1」只剩「机1」）、
		# 最后一个按钮「[4] 弃单」被切掉一半（玩家点不到 = 「按不动」）。
		b.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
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
	# 提示行：**按键说明**（后果已经写在按钮上了，不再重复挤在这里）。
	_hint.text = "机器炒面了——按 1 / 2 / 3 / 4 或直接点下面的按钮选一项处置。"


func _hide_actions() -> void:
	if _action_box != null:
		_action_box.visible = false


## 四选一的按钮此刻是否真的在屏幕上。
##
## == 为什么不直接用 `_watching` ==
## `_watching` 有两个来源：① 炒面待处置（四选一）② 待后处理（拆支撑面板）。
## 后者的 `_watching = true` 也成立，但那时按 1/2/3/4 应该是拆支撑的点击，
## 而不是偷偷帮玩家选了「维修」。所以键盘通道只看「按钮真的摆出来了没有」。
func _action_visible() -> bool:
	return _action_box != null and _action_box.visible \
		and not _action_box.get_children().is_empty()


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
		# S5（G4）/ S8：弃单 = 这套活作废。
		# 必须先把 `_order` 清掉，否则 `_start_job` 看到 `_order != null`
		# 会当"继续打同一单"，玩家就再也看不到候选了（被弃的单还在打）。
		# S8 起：清掉之后**不自动开新单**——看订单列表有没有单要接着打；
		# 列表空 → 停在「空闲中」，等玩家重新把候选拖过来。
		if not _state.lines.is_empty():
			_state.lines[0].order = null
		# 被弃的那张单也回到候选池（`_fill_candidates` 洗一轮新的）：
		# 「弃单」是止损，不是「这张牌消失了」——否则玩家会心疼：明明能反悔的单
		# 弃了就没了。候选池固定 3 张，所以洗一轮就够。
		_fill_candidates()
		_pump_line_queue(_state.lines[0])
		_refresh_status()
	# 四选一做完立刻存：这是最容易"刚花完钱就关游戏"的时刻。
	_save_game()


func _parse_action(name: String) -> int:
	match name:
		"维修": return PrintFailureAction.Action.REPAIR
		"换喷嘴": return PrintFailureAction.Action.REPLACE_NOZZLE
		"调参重打": return PrintFailureAction.Action.TUNE_RETRY
		"弃单": return PrintFailureAction.Action.ABANDON
	return -1


# --- 自动截图的参数与实现都在 p1_verify.gd ---
# `_process` 仍要读它们，所以这里用属性投影把验收侧的状态接进来。
# 比"在玩法文件里再留 5 个只有验收才用的变量"更清楚：谁的东西放在谁那儿。
var _capture_frame: int:
	get:
		return _verify._capture_frame
	set(value):
		_verify._capture_frame = value

var _capture_path: String:
	get:
		return _verify._capture_path
	set(value):
		_verify._capture_path = value

var _capture_progress: float:
	get:
		return _verify._capture_progress
	set(value):
		_verify._capture_progress = value

var _capture_fail: bool:
	get:
		return _verify._capture_fail
	set(value):
		_verify._capture_fail = value

var _auto_action: String:
	get:
		return _verify._auto_action
	set(value):
		_verify._auto_action = value


func _process(delta: float) -> void:
	# 拆支撑面板在 RenderSlot 里：窗口缩放 / 布局变化后 RenderSlot 的几何会变，
	# 面板得跟着挪（否则它会停在旧位置 / 压到别的 UI 上）。每帧重算很便宜
	# （只是一次 get_global_rect + 一次 fit_to_rect），且只在面板存在时做。
	if _postproc_panel != null and is_instance_valid(_postproc_panel) \
			and _postproc_layer != null and is_instance_valid(_postproc_layer):
		var want := _render_slot_rect_in_layer(_postproc_layer)
		if not _postproc_panel.get_rect().is_equal_approx(want):
			_postproc_panel.fit_to_rect(want)
	# 结算文字到点自动消失，否则它会一直挂着，看起来像"同时有两个订单"
	if _settlement_ttl > 0.0:
		_settlement_ttl = maxf(0.0, _settlement_ttl - delta)
		if _settlement_ttl <= 0.0:
			_last_settlement_text = ""
	if _capture_frame > 0 and Engine.get_process_frames() >= _capture_frame:
		_capture_frame = -1
		_verify._save_viewport_png(_capture_path)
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
		# S8：主产线手上没活 → 先看它的**订单列表**里有没有单。
		# 有单就立刻开打（和 2/3/4 号机同一个 `_pump_line_queue`）；
		# 列表空 → 保持空闲，渲染区画「空闲中」，等玩家把候选单拖过来。
		# ⚠ 必须在「等料」提示之前：列表里有单、但没料 → `_pump_line_queue`
		# 会调 `_start_job_on`（它自己会判没料并留 `job = null`），
		# 然后我们照常显示「等料」——两条路径不冲突。
		_pump_line_queue(_state.lines[0])
		# 等料：没耗材时主产线停摆。显示原因，别让玩家以为是卡住了。
		if _job == null and not Shop.can_start_job(_state) and not _state.lines[0].queued_models.is_empty():
			_last_outcome_text = "耗材用完——按 3 补料才能开工"
		_advance_extra_lines(delta)
		_sync_primary_failed_signal()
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
			# S4：打完 → 先做后处理（拆支撑），**做完才结算**。
			# 开关 `_postproc_enabled` 在验收模式下是 false（见 `_ready`），
			# 所以 23 条既有门禁的行为一位都没变。
			if _postproc_enabled:
				_begin_postproc()
			else:
				_settle_order()
	# 额外产线每帧都要推进，不能只在主产线停摆时才推进。
	# 之前只在 `_job == null` 分支里调用，等于"主产线一开工，后台机器就冻住"——
	# 4 列面板上表现为打印机 2/3/4 的剩余时间纹丝不动（截图核对时发现）。
	# `--verify-lines-run` 会抓这个：移除这行后，2/3/4 全部报【冻结】。
	_advance_extra_lines(delta)
	_refresh_status()
	_push_view_state()


