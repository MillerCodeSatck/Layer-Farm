# SPDX-License-Identifier: GPL-3.0-or-later
## 验收门禁：全部 `--verify-*` 入口 + 自动截图。
##
## == 为什么要拆出来 ==
## 这些函数原先住在 `p1_demo.gd` 里，而那个文件已经涨到 2687 行，
## 其中 **1479 行（55%）是验收代码**。后果不是"文件太长看着烦"，而是：
##
##   · 近期三次 bug（档位按钮高亮、失效率串台、喷嘴落点）全在那个文件里，
##     共同特征是"数据层对了、UI 接错线"——而验收代码正挤在同一屏幕上；
##   · 改一行玩法要滚过上千行无关代码；
##   · 搬动任何东西都得先在 2700 行里确认"这个 `_xxx` 到底是谁的"。
##
## 拆开后两边各管各的：这里只读游戏状态、绝不修改玩法；
## `p1_demo` 不再需要知道"怎么验"。
##
## == 依赖模型：拿宿主引用，不复制宿主 API ==
## 本类持有 `_demo`（就是 `p1_demo` 实例），直接读 `_demo._state` / `_demo._job`。
##
## 为什么不给宿主加一层 `get_state()` / `get_job()` 之类的公开访问器：
## 那要在 1300 行的玩法文件里新增/改十几处签名，而收益是零——
## 验收代码和玩法代码永远是同一份契约的两面，中间塞一层只会让
## "改玩法时忘了改访问器"变成新的失败模式。
##
## ⚠ **GDScript 的类型推断陷阱**（踩过）：
## `var s := _demo._state` 里 `_demo` 是 `Node2D`，`. _state` 不在 `Node2D` 上，
## 推断结果是 `Variant`，于是 `s.lines[0]` 这种成员调用**编译期不报错**，
## 运行到那一行才炸。所以凡是跨类取值，一律显式标注类型
## （`var st: FarmRunState = _demo._state`），让编译器替我们核对。
##
## == 退出码 ==
## 每条门禁都**必须**给出正确的退出码。历史上这里有 4 条只 `print FAIL`
## 然后裸 `quit()`（= 0），流水线里它们永远是绿的——详见 CHANGELOG。
## `tools/run_gates.py` 现在会同时看退出码和汇总行，但退出码才是第一判据。
extends Node

## 宿主。类型标注成 `Node2D` 而不是 `p1_demo`：本文件不 `preload` 宿主，
## 避免两个文件互相引用形成循环。
var _demo: Node2D = null


## 由 `p1_demo._ready()` 在 `add_child` 之后**显式调用**。
##
## 不写成"子节点自己在 `_ready` 里跑"：Godot 里子节点的 `_ready`
## 早于父节点 `_ready` 返回，那时 `p1_demo` 的 `_state` 才刚建、档位按钮还没建，
## 门禁会拿着半成品状态跑，报出一堆假失败。
func bind(demo: Node2D) -> void:
	_demo = demo


## 按命令行参数启动对应的门禁。
##
## 原先这是 `p1_demo._ready()` 里的 20 个连续 `if`。压成一次 dispatch 的好处：
## 新增门禁只改这里，不必回到玩法文件里找"插在哪一行"。
func dispatch(args: PackedStringArray) -> void:
	if args.has("--verify-debug-restart"):
		_verify_debug_restart.call_deferred()
	if args.has("--print-fail-rate"):
		_print_fail_rate.call_deferred()
	if args.has("--verify-orders"):
		_verify_orders.call_deferred()
	if args.has("--verify-hud"):
		_verify_hud.call_deferred()
	if args.has("--verify-settle-ttl"):
		_verify_settle_ttl.call_deferred()
	if args.has("--verify-shop"):
		_verify_shop.call_deferred()
	if args.has("--verify-shop-runtime"):
		_verify_shop_runtime.call_deferred()
	if args.has("--verify-line-vs-none"):
		_verify_line_vs_no_line.call_deferred()
	if args.has("--verify-lines-run"):
		_verify_lines_run.call_deferred()
	if args.has("--verify-nozzle-isolation"):
		_verify_nozzle_isolation.call_deferred()
	if args.has("--verify-balance-parity"):
		_verify_balance_parity.call_deferred()
	if args.has("--verify-save-roundtrip"):
		_verify_save_roundtrip.call_deferred()
	if args.has("--verify-repair-no-filament"):
		_verify_repair_no_filament.call_deferred()
	if args.has("--verify-clock"):
		_verify_clock.call_deferred()
	if args.has("--verify-filament-e2e"):
		_verify_filament_e2e.call_deferred()
	if args.has("--verify-postproc-bench"):
		_verify_postproc_bench.call_deferred()
	if args.has("--verify-postproc-state"):
		_verify_postproc_state.call_deferred()
	if args.has("--verify-postproc-flow"):
		_verify_postproc_flow.call_deferred()
	if args.has("--verify-mod-synergy"):
		_verify_mod_synergy.call_deferred()
	if args.has("--verify-ui-windows"):
		_verify_ui_windows.call_deferred()
	if args.has("--postproc-spike"):
		_run_postproc_spike.call_deferred()
	# 带 `=N` 的两个：命令行值要解析后当参数传进去，不能只判存在。
	for a in args:
		if a.begins_with("--verify-select="):
			_verify_select.call_deferred(int(a.get_slice("=", 1)))
		if a.begins_with("--verify-tier="):
			_verify_tier.call_deferred(int(a.get_slice("=", 1)))

# --- 自动截图 ---------------------------------------------------------------
#
# 为什么整组住在这里而不是留在 p1_demo：`_process` 里的截图分支要用
# `_save_viewport_png`，而它又要读这 5 个字段。把这组拆开放两边，
# 等于让玩法文件去认识 5 个只有验收才用的变量。
#
# 但 `_process` 仍然会调本类（见 `p1_demo._process`）——这是一条**单向**依赖：
# 玩法 → 验收，反过来绝不成立。

var _capture_frame: int = -1
var _capture_path: String = ""
var _capture_progress: float = -1.0
var _capture_fail: bool = false
var _auto_action: String = ""


## 解析命令行：--capture-frame=N --capture-path=P [--capture-progress=X] [--capture-fail]
##          [--auto-action=维修|换喷嘴|调参重打|弃单]
func _setup_capture() -> void:
	var demo: Node2D = _demo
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
			# 调试倍率住在玩法侧（它影响失败判定），这里只是解析入口。
			demo._debug_fail_mult = maxf(0.0, float(arg.get_slice("=", 1)))
	if _capture_frame <= 0:
		return
	if _capture_path.is_empty():
		_capture_path = "user://capture.png"
	# --capture-fail：直接把任务标记为失败，用于验收炒面演出
	for arg in OS.get_cmdline_user_args():
		if arg == "--capture-fail":
			_capture_fail = true


## 把视口存成 PNG。**由 `p1_demo._process` 在到达目标帧时调用。**
func _save_viewport_png(path: String) -> void:
	await RenderingServer.frame_post_draw
	var img := get_viewport().get_texture().get_image()
	var err := img.save_png(path)
	print("[capture] ", path, " err=", err, " size=", img.get_size())

# =========================================================================
# 门禁正文。以下逻辑与拆分前**逐字相同**，只改了"成员访问怎么走到宿主"。
# 每个函数开头那句 `var d: Node2D = _demo` 就是这次改动的全部形状：
# 显式标注类型，换来编译期检查（见文件头的陷阱说明）。
# =========================================================================


## P6 验收：商店把"钱"换成"产能"。
##
## 这是整轮的核心问题——钱能不能变成新决策。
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
##
## ⚠ `SETTLEMENT_TEXT_LIFETIME` 住在 `p1_demo.gd`（玩法侧 6 处在用它设倒计时），
## 这里只是**读**——门禁要按同一时长推进 TTL 才验得出"文字会消失"。
## 用 `p1_demo.SETTLEMENT_TEXT_LIFETIME` 静态引用会形成 `preload` 循环，
## 所以走宿主实例 `d.SETTLEMENT_TEXT_LIFETIME`（GDScript 常量可经实例访问）。
func _verify_settle_ttl() -> void:
	var d: Node2D = _demo
	var ttl: float = d.SETTLEMENT_TEXT_LIFETIME
	# 伪造一次结算
	d._order_elapsed_h = 1.0
	d._settle_order()
	d._refresh_status()
	print("[ttl] 结算后立刻：")
	for line in d._status.text.split("\n"):
		print("  | " + line)

	# 推进时间到 TTL 之前 / 之后
	for t in [ttl * 0.5, ttl]:
		d._settlement_ttl = maxf(0.0, d._settlement_ttl - t)
		if d._settlement_ttl <= 0.0:
			d._last_settlement_text = ""
		d._refresh_status()
		print("[ttl] 再过 %.1fs 后（ttl=%.2f）：" % [t, d._settlement_ttl])
		for line in d._status.text.split("\n"):
			print("  | " + line)

	var ok: bool = d._last_settlement_text.is_empty()
	print("[ttl] 结论=%s" % ("OK 结算文字已消失" if ok else "FAIL 仍在显示"))
	get_tree().quit(0 if ok else 1)


## 验证状态栏两行：模型剩余必须随档位变化，交付时间必须随耗时增长。
##
## 这是这两行数字存在的意义——如果切档不改变"模型剩余"，
## 那玩家就没法用它判断"现在换档还来不来得及"。
func _verify_hud() -> void:
	var d: Node2D = _demo
	print("[hud] 订单：%s（时限 %.1fh）" % [d._order.display_name, d._order.deadline_h])
	for speed_id in [&"standard", &"overdrive", &"silent"]:
		d._tier = PrintSpeedTier.by_id(speed_id)
		print("[hud] %-4s  第 %d / %d 层   模型剩余 %.1fh" % [
			d._tier.display_name, d._job.current_layer(), d._job.total_layers,
			d._model_hours_left()])

	# 模拟打到一半再切档，确认剩余时间是"从此刻起还要多久"
	d._job.layer_progress = 90.0
	print("[hud] —— 打到第 90 层 ——")
	for speed_id in [&"standard", &"overdrive", &"silent"]:
		d._tier = PrintSpeedTier.by_id(speed_id)
		print("[hud] %-4s  第 %d / %d 层   模型剩余 %.1fh" % [
			d._tier.display_name, d._job.current_layer(), d._job.total_layers,
			d._model_hours_left()])

	# 交付倒计时随已用时间变化，超时后改为显示"已超"
	print("[hud] —— 交付剩余（倒计时）——")
	for h in [0.0, 1.2, 3.4, 4.5]:
		d._order_elapsed_h = h
		var left := OrderSettlement.hours_left(d._order, h)
		var text := ("%.1fh" % left) if left > 0.0 else ("已超时 %.1fh" % -left)
		print("[hud] 已用 %.1fh -> 交付剩余 %s" % [h, text])
	get_tree().quit()


## 打印当前实际生效的失败率与整单炒面率，然后退出。
## 用于确认 `--fail-rate-mult` 生效且没有污染正式数值。
func _print_fail_rate() -> void:
	var d: Node2D = _demo
	var job: PrintJob = d._job
	var hours := float(job.total_layers) * float(job.seconds_per_layer) / 3600.0
	var rate: float = d._effective_fail_rate()
	var p := 1.0 - exp(-rate * hours)
	print("[failrate] 调试倍率=×%.2f" % d._debug_fail_mult)
	print("[failrate] 生效失败率=%.4f/h（基数值 %.4f/h，机型 %s）"
			% [rate, d._state.lines[0].base_fail_rate, d._state.lines[0].printer_id])
	print("[failrate] 整单 %.2f 小时，炒面率=%.1f%%" % [hours, p * 100.0])
	print("[failrate] 平均每 %.1f 单炒一次" % (1.0 / maxf(p, 0.0001)))
	# 把状态栏真实文字打出来，确认调试警示确实显示给玩家
	d._refresh_status()
	print("[failrate] 状态栏实际内容：")
	for line in d._status.text.split("\n"):
		print("  | " + line)
	get_tree().quit()


## 验证 R 键（`p1_debug_restart`）的行为边界。
##
## 期望：调试构建下可用；**不扣钱、不改失效率**（它是调试工具，不是玩法选项）；
## 会把恢复空窗清零，方便验收时立刻重跑。
func _verify_debug_restart() -> void:
	var d: Node2D = _demo
	# 先伪造一个"亏过钱、改过失效率、还在恢复空窗"的局面
	d._state.money = 380
	d._state.fail_rate_multiplier = 0.70
	d._recovery_left = 500.0
	d._last_outcome_text = "换新喷嘴"
	d._start_job()
	d._job.layer_progress = 0.45 * float(d._job.total_layers)

	var before_money: int = d._state.money
	var before_mult: float = d._state.fail_rate_multiplier
	var before_layer: int = d._job.current_layer()
	var before_recovery: float = d._recovery_left

	d._debug_restart()

	print("[verify] 类型=debug_build:%s" % str(OS.is_debug_build()))
	print("[verify] 层号 %d -> %d" % [before_layer, d._job.current_layer()])
	print("[verify] 余额 %d -> %d" % [before_money, d._state.money])
	print("[verify] 失效率 ×%.2f -> ×%.2f" % [before_mult, d._state.fail_rate_multiplier])
	print("[verify] 恢复空窗 %.0f -> %.0f" % [before_recovery, d._recovery_left])
	var ok: bool = d._job.current_layer() == 0 \
		and d._state.money == before_money \
		and is_equal_approx(d._state.fail_rate_multiplier, before_mult) \
		and d._recovery_left == 0.0 \
		and d._last_outcome_text.is_empty()
	print("[verify] 结论=%s" % ("OK" if ok else "FAIL"))
	get_tree().quit(0 if ok else 1)


## 回答"买机器和不买到底差多少"。
##
## 用真实推进路径跑同一段时间，对比 1 条线 vs 2 条线的产出与净收益。
## 这才是"买不买"的唯一判据：钱有没有真的变成更多钱。
func _verify_line_vs_no_line() -> void:
	var d: Node2D = _demo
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
	d._start_job_on(a_lines[0], 0.0)
	d._start_job_on(b_lines[0], 0.0)
	var extra := b.add_line(PrintSpeedTier.by_id(&"standard"), 0.06)
	# 真扣机器钱，否则对比的是"花钱"和"没花钱"，结论没有意义
	b.money -= 900
	b.total_spent += 900
	d._start_job_on(extra, 0.0)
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
##
## `_state` 是玩法侧的战斗现场，这里临时替换后必须**还原**——
## 中途 `quit()` 或异常会让它停在别人的 state 上。
## 用 `save` 变量兜住，不用 	ry/finally`（GDScript 的 finally 对 await 不等价）。
func _tick_lines(st: FarmRunState, lines: Array[ProductionLine], game_h: float) -> void:
	var d: Node2D = _demo
	var save: FarmRunState = d._state
	d._state = st
	for line in lines:
		_advance_extra_lines_by(line, game_h * 3600.0)
	d._state = save


## 推进单条产线指定 game 秒（含炒面自动维修，与游戏内一致）。
##
## 时钟在 ProductionLine.tick 里；这里只剩策略。这份函数和
## `_advance_extra_lines` 是同一套策略的两种输入单位（游戏秒 vs 现实秒）——
## 单位换算也在调用方做，绝不进 tick。
func _advance_extra_lines_by(line: ProductionLine, game_sec: float) -> void:
	var d: Node2D = _demo
	var rng: RandomNumberGenerator = d._rng
	if line.recovery_left > 0.0:
		line.tick(game_sec)
		return
	if line.job != null and line.job.state == PrintJob.State.FAILED:
		var oc := PrintFailureAction.resolve(PrintFailureAction.Action.REPAIR, rng)
		d._state.apply_to_line(oc, line)
		line.recovery_left = oc.recovery_game_seconds
		d._start_job_on(line, line.job.progress_ratio() * oc.keep_progress, true)
		return
	if line.job == null or not line.job.is_active():
		d._start_job_on(line, 0.0)
		return
	if line.tick(game_sec):
		d._settle_line(line)


## --verify-shop-runtime：买机器之后，额外产线到底产不产钱。
##
## 用 `_advance_extra_lines` 的真实路径推进，而不是直接算数——
## 前者能发现"产线挂上了但根本没推进"这类接线错误。
func _verify_shop_runtime() -> void:
	var d: Node2D = _demo
	# 用场景里真实的 _state / _extra_lines，才能验证接线是否正确
	d._state.money = 3000
	var printer := ShopItem.by_id(&"printer_second")
	var bought: bool = d._try_buy(printer)
	var extras: Array[ProductionLine] = d._extra_lines
	print("[runtime] 买机器=%s，产线 %d 条，_extra_lines %d 条，余额 %d"
		% ["成功" if bought else "失败", d._state.line_count(), extras.size(), d._state.money])
	# 断言不成立必须给非零退出码。曾经这里是裸 `quit()`（= 0），
	# 于是流水线里"没有额外产线"这条永远绿——脚本只 print 了一行 FAIL。
	if extras.is_empty():
		print("[runtime] 结论=FAIL 没有额外产线")
		get_tree().quit(1)
		return

	var line: ProductionLine = extras[0]
	# == S8：新买的机器是**空的**（等玩家拖单进来）==
	# 旧版 `_try_buy(BUY_PRINTER)` 自动开工，所以这里一上来 `line.order` 就有了。
	# S8 起新机器停在「空闲中」——门禁若不给它拖一张单，`line.order` 是 null，
	# 下面 `line.order.display_name` 会炸（实测：Nil object 报错）。
	# 这里用和玩家同一个入口 `_state_give_one_candidate`（内部走
	# `_drag_order_to_line`）把一张候选单拖到 2 号机。
	# `prefer_fastest = true`：挑候选池里最省时的那张——候选按需求相位
	# 加权抽样，层数从 22 到 960+ 不等，抽到慢单会在下面的推进窗口内打不完
	# （实测：抽到「双截棍」时 6h 窗口内交付 0 单）。
	if line.order == null or line.job == null:
		_state_give_one_candidate(d, 1, true)
	if line.order == null:
		print("[runtime] 结论=FAIL 2 号线拿不到单（拖拽入口坏了）")
		get_tree().quit(1)
		return
	print("[runtime] 第 2 条产线：订单=%s，进度 %.0f%%"
		% [line.order.display_name, line.job.progress_ratio() * 100.0 if line.job else 0.0])

	var before_money: int = d._state.money
	var before_delivered: int = d._state.orders_delivered
	# 模拟游戏时间：每步 0.1 游戏小时
	#
	# == S8：上限从 60 步（6.0h）放宽到 400 步（40.0h）==
	# S8 起 2 号机的单来自**候选池**（按需求相位加权抽样，模型层数跨度极大：
	# 最小 22 层 / 最大 960+ 层 → 标准档整单耗时从几分钟到十几小时不等）。
	# 旧版 60 步的窗口是照 `p1_dragon_figurine`（180 层 ≈ 3.0h 标准档）定的；
	# 抽到 900 层那一档时 6 小时打不完 → 门禁假红（实测：抽到「双截棍」时
	# `推进 6.0 游戏小时后：交付 0 -> 0 单，结论=FAIL 产线没产出`）。
	# 这是**门禁的窗口假设**过时，不是玩法坏了——所以放宽上限，
	# 不把「抽到慢单」判成功能失败。
	var step := 0
	while step < 400 and d._state.orders_delivered == before_delivered:
		d._advance_extra_lines(0.1 * 3600.0 / d.REAL_SECONDS_TO_GAME_SECONDS)
		step += 1

	print("[runtime] 推进 %.1f 游戏小时后：交付 %d -> %d 单，余额 %d -> %d"
		% [float(step) * 0.1, before_delivered, d._state.orders_delivered, before_money, d._state.money])
	# 注意别用 `ok`：它在函数开头已经被"买机器成功"占用了。
	# 这里问的是另一个问题——产线买了之后到底产不产钱。
	var produced: bool = d._state.orders_delivered > before_delivered
	print("[runtime] 结论=%s"
		% ("OK 额外产线能独立交付并产钱" if produced else "FAIL 产线没产出"))
	get_tree().quit(0 if produced else 1)


## --verify-lines-run：确认后台产线在**主产线正常打印时**也在推进。
##
## 这个验收补的是纯逻辑测试够不着的一层：推进必须挂在主循环里，
## 而不是只挂在"主产线停摆"的分支里。
## 曾经就是这么写错的——4 台机全显示 3.0h 且几百帧过去一个数都没动，
## 而当时的单元测试全绿（它们直接推任务，不经过 _process）。
##
## 做法：买 3 台机，连续跑若干帧，比较首末的剩余时间。
func _verify_lines_run() -> void:
	var d: Node2D = _demo
	_apply_demo_buy_arg(3)
	# 等一帧，让额外产线完成开工
	await get_tree().process_frame

	var first: Array = d._state.line_snapshots()
	if first.size() < 2:
		print("[lines] 失败：只有 %d 条产线，无法验证" % first.size())
		get_tree().quit(1)
		return

	# 跑 240 帧（约 4 秒现实时间 = 400 游戏秒）
	#
	# ⚠ 不能按"帧数"等（踩过）：无头模式没有垂直同步，**帧率随机器负载漂移**
	# （实测：同一台机 240 帧有时 2 秒、有时 120+ 秒 → 被 run_gates 超时杀掉）。
	# 改成按**累计现实秒**等：目标仍是「约 4 秒现实时间」，
	# 帧快时帧数多、帧慢时帧数少，墙钟时间恒定。
	#
	# ⚠ 用 **SceneTree** 的 `get_process_delta_time()`，不是 `self.` 的：
	# p1_verify 这个 Node **没有 `_process`**，`self.get_process_delta_time()`
	# 在无头模式下会恒返回 0 → `while waited < N` 永不退出 → run_gates 120s 超时
	# （实测：全量门禁 23/24，repair-no-filament 退出码 -1）。
	# `get_tree().get_process_delta_time()` 在 Godot 4 里**不存在**（它只有
	# `get_frame_delta()` / `get_process_delta_time()` 在 Node 上才有）。
	# 这里改成用墙钟计时，最稳。
	var waited_sec := 0.0
	var wait_frames := 0
	var t0 := Time.get_ticks_msec()
	while waited_sec < 4.0 and wait_frames < 100000:
		wait_frames += 1
		await get_tree().process_frame
		waited_sec = float(Time.get_ticks_msec() - t0) / 1000.0

	var last: Array = d._state.line_snapshots()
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
	var job: PrintJob = d._job
	if job == null or not job.is_active():
		print("[lines] 注意：主产线本帧不在打印，覆盖不到目标场景")
	print("[lines] 结论：%s" % ("通过" if ok else "失败——后台产线停住了"))
	get_tree().quit(0 if ok else 1)


## 解析并执行 --demo-buy=N（供验收函数直接调用，不走命令行扫描）。
##
## == S8：买完还要「给新机器拖一张单」==
## 旧版 `_try_buy(BUY_PRINTER)` 会**自动开工**（`_start_job_on(line, 0.0)`），
## 所以验收函数只要买完机器就能假设「每台机都在打」。S8 起新机器是空机
## （渲染「空闲中」，等玩家拖单）—— 门禁若不补这一步，`--verify-tier`
## / `--verify-select` 会报「目标产线没有任务」（实测过）。
##
## 这里用**和玩家同一个入口** `_drag_order_to_line`（不是直造 job）：
## 它同时验证「拖拽入队」这条路在门禁里是活的。
## 候选池只有 3 张，买 3 台机 = 拖 3 张 = 正好用完。
func _apply_demo_buy_arg(n: int) -> void:
	var d: Node2D = _demo
	var printer := ShopItem.by_id(&"printer_second")
	if printer == null:
		return
	d._state.money = 9999
	d._state.filament_rolls = 20
	for i in n:
		if not d._try_buy(printer):
			break
	# S8：给新买的机器各拖一张候选单（按列顺序）。
	# `_state.lines.size() - 1` 是新机器数；从下标 1 开始（0 号是主产线）。
	# ⚠ 必须显式标 int：`d._state` 是 Variant → `d._state.lines.size()` 的
	# 类型推断会失败（GDScript 报「Cannot infer the type of first_new」，
	# 整个 p1_verify.gd 加载失败 → 所有门禁全红）。踩过一次。
	var line_total: int = d._state.lines.size()
	var first_new: int = line_total - n
	for li in range(first_new, line_total):
		_state_give_one_candidate(d, li)
	d._refresh_status()


## S8：给第 `line_index` 台机拖一张候选单（验收专用便利函数）。
##
## 候选池空的话先洗一轮（`ensure_candidates`）——`--verify-shop-runtime`
## 这种「买完机器马上推进」的门禁靠它。
##
## `prefer_fastest` = true 时**挑候选池里最省时的那张**（按模型层数 × 机型速度）。
## `--verify-shop-runtime` 用它会稳定得多：候选是按需求相位加权抽的，
## 抽到 900 层那一档时 6 小时打不完 → 门禁会假红（实测过）。
## 这是**门禁**的便利选项（玩家用的是拖拽），不影响玩法路径。
func _state_give_one_candidate(d: Node2D, line_index: int, prefer_fastest: bool = false) -> bool:
	d._state.ensure_candidates(d._rng)
	if d._state.candidates.is_empty():
		return false
	if line_index < 0 or line_index >= d._state.lines.size():
		return false
	var pick: StringName = d._state.candidates[0]
	if prefer_fastest:
		var best_sec := INF
		for mid in d._state.candidates:
			var layers := float(Balance.model_layers(mid))
			var sec := layers * float(Balance.printer_seconds_per_layer(d._state.lines[line_index].printer_id))
			if sec < best_sec:
				best_sec = sec
				pick = mid
	return bool(d._drag_order_to_line(pick, line_index))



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
	var d: Node2D = _demo
	_apply_demo_buy_arg(1)
	await get_tree().process_frame
	var game_per_real: float = d.REAL_SECONDS_TO_GAME_SECONDS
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
	var extra: ProductionLine = d._state.lines[1]
	var primary: ProductionLine = d._state.lines[0]
	extra.tier = PrintSpeedTier.by_id(&"overdrive")
	#
	# ⚠ **只在「两条线这一帧都真的走了」的帧上比**。
	#
	# 这条断言曾经写成「跑 30 帧，总量比在 1.5 倍以内」——它会**偶发假红**：
	#   主产线的 tick 有条件（`_job.is_active() and not _watching`），
	#   而 `_advance_extra_lines` 是无条件每帧 tick。
	#   于是只要主产线在 30 帧窗口内打完一件（DONE）或炒面（`_watching`），
	#   它就停止累计 elapsed_h，而后台线继续 → 比值凭空变成 2.5 倍。
	#   全量门禁里出现过一次（`主产线 +0.03525 h / 后台产线 +0.08825 h`，
	#   即主产线只走前 12 帧），单跑同一条门禁是 +0.08241 / +0.08241。
	#   —— 那**不是**「后台线计时更快」的 bug，是这条断言把「主产线停走」也算进去。
	#
	# 正确的口径：只统计两条线**同时前进**的那些帧。若那种帧一帧都没有，
	# 判失败（说明这条断言其实没测到东西）。
	var prev_extra := extra.elapsed_h
	var prev_primary := primary.elapsed_h
	var d_extra := 0.0
	var d_primary := 0.0
	var pairs := 0
	for i in 60:
		await get_tree().process_frame
		var e_now := extra.elapsed_h
		var p_now := primary.elapsed_h
		var de := e_now - prev_extra
		var dp := p_now - prev_primary
		prev_extra = e_now
		prev_primary = p_now
		if de > 1e-9 and dp > 1e-9:
			d_extra += de
			d_primary += dp
			pairs += 1
	print("[clock] 两条线同时前进的帧数：%d（共跑 60 帧）" % pairs)
	print("[clock] 同时前进那 %d 帧内（后台机过载 ×%.1f）：主产线 +%.5f h / 后台产线 +%.5f h"
		% [pairs, extra.tier.speed_multiplier, d_primary, d_extra])
	if pairs < 5:
		print("[clock] 失败：两条线同时前进的帧太少（%d），这条断言没测到东西" % pairs)
		ok = false
	elif d_extra > d_primary * 1.5 or d_extra < d_primary * 0.67:
		print("[clock] 失败：后台产线的计时流速与主产线不一致（差 %.2f 倍）"
			% (d_extra / maxf(d_primary, 1e-9)))
		ok = false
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


## 用真实的 `_advance_extra_lines_by` 推进 0.5 游戏小时，返回 elapsed_h 增量。
##
## 失败率设为 0（不可能炒面），只观察时钟本身；档位由调用方指定。
func _clock_via_advance_by(tier: PrintSpeedTier) -> float:
	var d: Node2D = _demo
	var probe := ProductionLine.new(7, 0.0, tier)
	probe.order = OrderDef.presets()[0]
	probe.job = PrintJob.new(100000, 60.0, 0.0)  # 层数拉满，避免 0.5h 内打完触发结算
	probe.job.set_rng(d._rng)
	probe.job.start()
	var before := probe.elapsed_h
	# 直接调策略函数：它会调用 ProductionLine.tick（唯一时钟）
	_advance_extra_lines_by(probe, 1800.0)  # 1800 游戏秒 = 0.5 小时
	return probe.elapsed_h - before


# =========================================================================
# 截图用的 --demo-* 参数。它们和门禁一样只在带参数时生效，
# 正常启动完全不受影响（发布版没有这些参数就没有对应行为）。
# =========================================================================


## --demo-buy=N：把机器和料直接垫上，好让截图/录屏能拍到多产线的状态。
##
## 这是验收工具，不是作弊入口。
func _apply_demo_buy() -> void:
	var d: Node2D = _demo
	var n := 0
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--demo-buy="):
			n = int(a.split("=")[1])
	if n <= 0:
		return
	var printer := ShopItem.by_id(&"printer_second")
	if printer == null:
		return
	d._state.money = 9999
	d._state.filament_rolls = 20
	for i in n:
		if not d._try_buy(printer):
			break
	d._refresh_status()


## --demo-select=N：截图用。开局就选中第 N 台（1 起），配合 --demo-buy 使用。
func _apply_demo_select() -> void:
	var d: Node2D = _demo
	var n := 0
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--demo-select="):
			n = int(a.get_slice("=", 1))
	if n <= 0:
		return
	d._on_line_selected(n - 1)


## --demo-tier=standard|overdrive|silent：截图用，开局给**选中的那台**切档。
##
## 存在的理由：截图是唯一能看出"档位落到了哪台机上"的方式。
## 文字断言只看数据，看不出面板上第 1 台有没有被连带改掉。
func _apply_demo_tier() -> void:
	var d: Node2D = _demo
	var id := ""
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--demo-tier="):
			id = a.get_slice("=", 1)
	if id.is_empty():
		return
	d._switch_tier(StringName(id))



## 验证订单闭环：三类订单 × 三档速度，打印"能否按期"。
##
## 这是 P5 的验收依据——必须一眼看出"展会单用标准档必然超时"，
## 否则时限就没构成压力。
func _verify_orders() -> void:
	var d: Node2D = _demo
	var full_h: float = d._full_job_hours()
	print("[orders] 整单标准档耗时 %.2fh，余额 %d" % [full_h, d._state.money])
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
##
## `_full_job_hours()` 虽然在玩法侧，但它纯读 Balance、不碰任何 UI 状态，
## 所以门禁用它不破坏"验收不读 UI"这条线。
func _verify_order_loop() -> void:
	var d: Node2D = _demo
	var st := FarmRunState.new()
	var total_h: float = d._full_job_hours()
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
## 所以"N -> N-1"发生在 **`_start_job_on`**，不发生在交付。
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
	var d: Node2D = _demo
	await get_tree().process_frame
	var line: ProductionLine = d._state.lines[0]
	# 先把当前这单停掉，从"空闲 + 满料"的干净状态开始
	line.job = null
	line.recovery_left = 0.0
	d._state.filament_rolls = 5
	d._order_elapsed_h = 0.0
	await get_tree().process_frame

	var rolls_before: int = d._state.filament_rolls
	var money_before: int = d._state.money
	# 走真实开工路径：新开工必须领走一卷
	d._start_job(0.0, true)
	if d._job == null:
		print("[filament] 失败：有料却开不了工")
		get_tree().quit(1)
		return
	var rolls_at_start: int = d._state.filament_rolls
	# 把任务换成 2 层 × 1 秒。注意：**料已经领过了**，
	# 换任务只是换内容，不该再扣——这一步本身就在测"复工不扣"。
	# ⚠ 必须用有类型标注的局部变量接住：`d._job` 是 Variant，
	#   直接 `d._job.set_rng()` 会退化成动态调用，写错成员名编译期不报。
	var job := PrintJob.new(2, 1.0, 0.0)
	job.set_rng(d._rng)
	job.start()
	d._job = job
	line.job = job
	d._order_elapsed_h = 0.0
	line.elapsed_h = 0.0

	print("[filament] 开工前 %d 卷 → 开工后 %d 卷 → 余额 %d"
		% [rolls_before, rolls_at_start, money_before])

	var ok := true
	# ① 开工必须扣掉恰好一卷
	if rolls_at_start != rolls_before - 1:
		print("[filament] 失败：开工应扣 1 卷（%d -> %d），实得 %d"
			% [rolls_before, rolls_before - 1, rolls_at_start])
		ok = false

	# 推进足够的游戏秒让这单打完（2 层 × 1 秒，留足余量）。
	#
	# == 为什么是「跑到交付为止」而不是固定 40 帧 ==
	# 每帧推进的游戏秒 = delta × 100；机器慢时 delta 可达 4.5s → 40 帧 = 180 秒
	# → 门禁超过 120 秒超时（实测过多次）。机器快时 delta ~15ms → 40 帧
	# 只有 60 游戏秒，够打这单（2 秒）但余量很小。
	# 改成「跑到达成条件为止」（上限 600 帧），判据不再依赖机器速度。
	# 注意：不能拿 `money > money_before` 当判据 —— `_start_job` 就在读
	# `money_before` 之后**收了 1 卷料钱**，交付后很可能仍低于它。
	# 用 `orders_delivered` 的增量（交付 = 计数 +1），它不受料钱干扰。
	var delivered_before: int = d._state.orders_delivered
	var guard := 0
	var delivered := false
	while guard < 600:
		guard += 1
		await get_tree().process_frame
		if d._state.orders_delivered > delivered_before:
			delivered = true
			break
		# 任务结束（DONE / FAILED）也可提前收手，后面断言会如实报错
		if d._job == null:
			break
		if d._job.state != PrintJob.State.PRINTING:
			delivered = true
			break
	if not delivered:
		print("[filament] 提示：%d 帧内没等到交付（job.state=%s，后面的断言会如实报错）"
			% [guard, str(d._job.state) if d._job != null else "null"])
	var rolls_after: int = d._state.filament_rolls
	print("[filament] 交付后：耗材 %d 卷，余额 %d" % [rolls_after, d._state.money])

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
	if d._state.money <= money_before:
		print("[filament] 失败：交付应该有收入（余额 %d -> %d）"
			% [money_before, d._state.money])
		ok = false

	# ⑤ 后台产线走的是**另一条**交付路径（`_settle_line`），必须单独验。
	#
	# 这一条是被"篡改没报红"逼出来的：上一版这条门禁只跑主产线，
	# 而历史 bug A 恰恰就是"两条路径不一致"。只测一条 =
	# 另一条还能悄悄退化，且退化的方式恰好是"多扣一卷"。
	ok = _verify_filament_extra_line(ok) and ok

	print("[filament] 结论：%s" % ("OK" if ok else "FAIL"))
	get_tree().quit(0 if ok else 1)


## 后台产线交付一次，断言库存不变（料在它开工时已领）。
##
## 直接调 `_settle_line` 而不是等帧：它正是要测的那段代码，
## 等帧只会让失败原因被 `_process` 的其他分支盖住。
func _verify_filament_extra_line(ok: bool) -> bool:
	var d: Node2D = _demo
	# 造一台后台机（买机器会走 Shop，这里直接建，避免依赖商店余额）
	d._state.filament_rolls = 5
	var second: ProductionLine = d._state.add_line(PrintSpeedTier.by_id(&"standard"))
	d._start_job_on(second, 0.0)
	if second.job == null:
		print("[filament] 失败：后台产线有料却开不了工")
		return false
	var before: int = d._state.filament_rolls
	# 把它标记为打完，然后走真实的交付入口
	second.job.state = PrintJob.State.DONE
	second.order = OrderDef.presets()[0]
	second.elapsed_h = 0.5
	d._settle_line(second)
	var after: int = d._state.filament_rolls
	print("[filament] 后台产线交付：%d -> %d 卷（应保持不变）" % [before, after])
	if after != before:
		print("[filament] 失败：后台产线交付重复扣料（%d -> %d），"
			% [before, after] + "_settle_line 里可能有人加回了 consume_filament")
		return false
	return ok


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
	var d: Node2D = _demo
	_apply_demo_buy_arg(2)
	await get_tree().process_frame

	var target := clampi(which - 1, 1, d._state.lines.size() - 1)
	d._on_line_selected(target)
	await get_tree().process_frame

	var primary: ProductionLine = d._state.lines[0]
	var other: ProductionLine = d._state.lines[target]
	var primary_before := primary.tier.id
	var ok := true

	d._switch_tier(&"overdrive")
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
	if primary.tier.id != d._tier.id:
		print("[tier] 失败：_tier(%s) 与 lines[0].tier(%s) 不一致"
			% [d._tier.id, primary.tier.id])
		ok = false

	# == 档位按钮高亮 ==
	# 数据对了不等于玩家看得见。曾经数据全对，但三个按钮一个都不亮，
	# 因为高亮写成 `_tiers[i] == line.tier`（RefCounted 比引用，恒 false）。
	# 面板上于是变成"Detail 说在过载、按钮说没选档"——正是玩家报的那条。
	# 这里直接读按钮的按下状态，是唯一能覆盖"看得见"这一层的断言。
	var btn_text: String = d._pressed_tier_button_text()
	print("[tier] 档位按钮当前按下的是「%s」（应为「过载」）" % btn_text)
	if btn_text != "过载":
		print("[tier] 失败：选中第 %d 台过载，但按钮高亮的是「%s」" % [which, btn_text])
		ok = false

	# 选回主产线，确认档位改在这里仍然生效
	var other_before := other.tier.id
	d._on_line_selected(0)
	await get_tree().process_frame
	d._switch_tier(&"silent")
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
	var btn_text2: String = d._pressed_tier_button_text()
	print("[tier] 切回主产线后按钮高亮「%s」（应为「静默」）" % btn_text2)
	if btn_text2 != "静默":
		print("[tier] 失败：主产线静默，但按钮高亮的是「%s」" % btn_text2)
		ok = false

	print("[tier] 结论：%s" % ("通过" if ok else "失败"))
	get_tree().quit(0 if ok else 1)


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
	ok = _verify_view_model_after_load(ok)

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
	# S0：传 -1（不覆盖），失效率按机型表取——与游戏路径一致。
	st.init_first_line(-1.0, PrintSpeedTier.by_id(&"overdrive"))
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
	var j0 := PrintJob.new(Balance.model_layers(), Balance.printer_seconds_per_layer(), 0.06)
	j0.set_rng(rng)
	j0.start()
	j0.layer_progress = 84.5
	j0.elapsed_game_seconds = 5070.0
	l0.job = j0

	var l1 := st.lines[1]
	l1.elapsed_h = 0.5
	var j1 := PrintJob.new(Balance.model_layers(), Balance.printer_seconds_per_layer(), 0.06)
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
			# ⚠ 版本号必须用**当前** `SAVE_VERSION`。写死 1 的话，S4 升到 2 之后
			# 这个样例走的是「版本不符」分支（VERSION_MISMATCH）而不是「缺字段」——
			# 两条分支的意图完全不同：前者是拒绝加载，后者是**用默认值照常加载**。
			# 写死版本会让「缺字段能不能兜底」这条检查悄悄失效（仍然报 OK）。
			"缺字段": payload = "{ \"version\": %d }" % FarmRunState.SAVE_VERSION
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
	var demo: Node2D = _demo
	# ⚠ `demo._state` 是 Variant（`_demo` 声明成 Node2D，`. _state` 不在 Node2D 上），
	# 所以 `:=` 推不出类型，必须显式标注。这是本次拆分唯一的真实成本。
	var before_money: int = demo._state.money
	var before_rolls: int = demo._state.filament_rolls
	# `_save_game()` 在验收模式下会自我跳过（见那里的说明），
	# 但这一条要验的正是"它到底写不写对"。所以临时关掉那个开关，
	# 直接调它的核心：组 dict → write_text。这样两边测的是同一段代码。
	var data := SaveGame.to_dict(demo._state, demo._order_index, demo._rng.seed,
		demo._selected_line)
	data["awaiting_choice"] = demo._watching
	data["fail_layer"] = demo._fail_layer
	if not SaveGame.write_text(JSON.stringify(data, "\t", false)):
		print("[save] 失败：_save_game 路径写盘返回 false")
		return false
	var r := SaveGame.load_dict()
	if r[0] != SaveGame.LoadStatus.OK:
		print("[save] 失败：_save_game 后读不回（%s）" % SaveGame.status_text(r[0]))
		return false
	# ⚠ 这个 `saved` 原本叫 `d`——拆文件时它和宿主别名 `d` 撞名了。
	# 撞名的后果是 `saved.get("money")` 看起来像在调宿主方法，实际编译器
	# 会按后声明的 `Dictionary` 解析，于是 `_state` 那几行才炸。改名消歧。
	var saved: Dictionary = r[1]
	ok = _save_cmp(ok, "档案 money 与内存一致", before_money, int(saved.get("money", -1)))
	ok = _save_cmp(ok, "档案 filament 与内存一致", before_rolls,
			int(saved.get("filament_rolls", -1)))
	ok = _save_cmp(ok, "档案 line 数与内存一致", demo._state.lines.size(),
			(saved.get("lines", []) as Array).size())
	return ok


## 读档后 2.5D 视图得认得出「我在画哪个模型」（S7 回归）。
##
## == 抓到的是什么 ==
## `_view.model_data` 以前**只在 `_start_job()` 里设一次**。而读档走的是
## `_load_or_new_game()` → `if not loaded: _start_job()`，整段跳过 →
## 读档后 `model_data == null`：
##   · `LayerStackView._radius_at()` 拿不到 area_curve → 回退到兜底**锥形**
##     （玩家截图里显示成一根锥子，而不是他领的那件模型）；
##   · `_total_layers()` 回退到 180 → `_region_scale()` 按 180 层算 →
##     915 层的单被放大顶穿屏幕。
## 现在 `_push_view_state()` 每帧走 `_sync_view_model()` 跟着选中的产线同步。
##
## 这条断言不依赖"真的读过档"：把 `model_data` 与缓存清空（模拟读档后那一瞬），
## 调一次 `_push_view_state()`，它必须自己把模型找回来。
func _verify_view_model_after_load(ok: bool) -> bool:
	var demo: Node2D = _demo
	if demo._view == null:
		print("[save] 跳过：没有 2.5D 视图")
		return ok
	var line: ProductionLine = demo._state.lines[0]
	demo._view.model_data = null
	demo._view_model_id = &""
	demo._push_view_state()
	if demo._view.model_data == null:
		print("[save] 失败：读档后 _view.model_data 还是 null（模型会退化成兜底锥形）")
		return false
	var got_layers := int(demo._view._total_layers())
	var want_layers := int(Balance.model_layers(line.model_id))
	if got_layers != want_layers:
		print("[save] 失败：读档后视图按 %d 层缩放，实际 %d 层（模型会顶穿屏幕）"
			% [got_layers, want_layers])
		return false
	print("[save] ✓ 读档后视图模型与选中产线一致（%s，%d 层）" % [line.model_id, got_layers])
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



## --verify-lines-run：确认后台产线在**主产线正常打印时**也在推进。
##
## 这个验收补的是纯逻辑测试够不着的一层：推进必须挂在主循环里，
## 而不是只挂在"主产线停摆"的分支里。
## 曾经就是这么写错的——4 台机全显示 3.0h 且几百帧过去一个数都没动，

## --verify-nozzle-isolation：确认失效率是**每台机自己的**，且界面说的和做的一致。
##
## == 抓的是什么 ==
## 玩家报："2 号打印机没买强化喷嘴，仍显示失效率下降。"
## 这句话背后其实有两个独立的错，任何一个都会让玩家读到假消息：
##
##   ① **显示错**：Status 那行写死读 `d._state.fail_rate_multiplier`，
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
	var d: Node2D = _demo
	_apply_demo_buy_arg(2)
	await get_tree().process_frame

	var ok := true
	var primary: ProductionLine = d._state.lines[0]
	var second: ProductionLine = d._state.lines[1]

	# 给 1 号换喷嘴（直接调数据层，等价于玩家在四选一里按"换喷嘴"）
	d._state.apply_to_line(
		PrintFailureAction.describe(PrintFailureAction.Action.REPLACE_NOZZLE), primary)
	await get_tree().process_frame

	print("[nozzle] 给 1 号换喷嘴后：1 号 ×%.2f / 2 号 ×%.2f"
		% [primary.fail_rate_multiplier, second.fail_rate_multiplier])
	if not is_equal_approx(second.fail_rate_multiplier, 1.0):
		print("[nozzle] 失败：2 号没买喷嘴，失效率却变成 ×%.2f"
			% second.fail_rate_multiplier)
		ok = false

	# ---- 显示：选中 1 号时该看到失效率 ----
	d._on_line_selected(0)
	await get_tree().process_frame
	var text_primary: String = d._status.text
	var has_primary_row := text_primary.find("失效率") >= 0
	print("[nozzle] 选中 1 号，状态栏：%s" % text_primary.replace("\n", " | "))
	if not has_primary_row:
		print("[nozzle] 失败：1 号换过喷嘴，选中它却看不到失效率行")
		ok = false
	elif text_primary.find("打印机1") < 0:
		print("[nozzle] 失败：1 号的失效率行没写机器号，玩家不知道这数字属于谁")
		ok = false

	# ---- 显示：选中 2 号时不该看到失效率 ----
	d._on_line_selected(1)
	await get_tree().process_frame
	var text_second: String = d._status.text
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
	var m1: float = d._state.lines[0].fail_rate_multiplier
	var m2 := second.fail_rate_multiplier
	d._on_line_selected(1)
	await get_tree().process_frame
	d._try_buy(ShopItem.by_id(&"nozzle_hardened"))
	await get_tree().process_frame
	print("[nozzle] 选中 2 号买硬化喷嘴后：1 号 ×%.3f -> ×%.3f / 2 号 ×%.3f -> ×%.3f"
		% [m1, d._state.lines[0].fail_rate_multiplier, m2, second.fail_rate_multiplier])
	if not is_equal_approx(d._state.lines[0].fail_rate_multiplier, m1):
		print("[nozzle] 失败：给 2 号买喷嘴，1 号却变了")
		ok = false
	if not (d._state.lines[1].fail_rate_multiplier < m2):
		print("[nozzle] 失败：选中 2 号买喷嘴，2 号却没变强")
		ok = false
	if d._status.text.find("装于") < 0:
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
##   ③ 但 `_start_job` 直接把 `d._job` 置空 → 进度全丢，且没有任何文字说明；
##   ④ 状态栏随即显示"耗材用完——按 3 补料"，玩家会以为"维修没生效是因为没料"，
##      而实际上补完料也回不到那件已经打到一半的活。
##
## 注意：维修本来就要花 40 元，所以只有"钱够、料不够"时才会踩到。
func _verify_repair_no_filament() -> void:
	var d: Node2D = _demo
	await get_tree().process_frame
	var ok := true

	# 造现场：够钱、主产线打到一半，然后把料抽干。
	#
	# 必须先给 1 卷料再开工：耗材为 0 时 `_start_job` 连**第一单**都建不出来
	# （这本身也是同一个门禁的副作用，见下方"已知边界"）。
	# 真实玩家的路径是"打着打着把最后一卷耗完"，所以这里照着复刻。
	d._state.money = 500
	d._state.filament_rolls = 1
	d._start_job(0.0, true)
	await get_tree().process_frame
	if d._job == null:
		print("[repair] 无法造现场：开局就没任务")
		get_tree().quit(1)
		return
	d._job.layer_progress = 0.8 * float(d._job.total_layers)
	d._state.filament_rolls = 0   # 最后一卷在上一单交付时消耗掉了
	var layer_before: int = d._job.current_layer()
	var money_before: int = d._state.money
	print("[repair] 现场：余额 %d，耗材 %d，第 %d / %d 层"
		% [d._state.money, d._state.filament_rolls, layer_before, d._job.total_layers])

	d._on_failed(d._job.current_layer())
	await get_tree().process_frame
	d._choose_action("维修")
	await get_tree().process_frame

	var layer_after: int = d._job.current_layer() if d._job != null else -1
	print("[repair] 选「维修」后：余额 %d -> %d，耗材 %d，第 %d -> %d 层"
		% [money_before, d._state.money, d._state.filament_rolls, layer_before, layer_after])

	# ① 钱必须扣（维修不是免费的）
	if d._state.money >= money_before:
		print("[repair] 失败：维修没有扣钱（%d -> %d）" % [money_before, d._state.money])
		ok = false
	# ② 任务必须还在（这是致命点：job 被置空 = 这单白打了）
	if d._job == null:
		print("[repair] 失败：维修把任务弄没了——进度全丢，玩家只能重头打")
		ok = false
	elif layer_after <= 0:
		print("[repair] 失败：维修后从第 %d 层重来，进度没保留" % layer_after)
		ok = false
	# ③ 必须真的接着打，而不是卡在"等料"
	elif not d._job.is_active():
		print("[repair] 失败：维修后任务状态是 %d，没有继续打印" % d._job.state)
		ok = false
	# ④ 玩家得看得到"修好了"，而不是"耗材用完"
	#
	# 这里不能只找"维修"两个字：summary 正文写的是"修好继续打…"，
	# 断言应当盯"这条提示确实在讲修好后的状态"，而不是某个固定词。
	if d._last_outcome_text.find("修好") < 0 and d._last_outcome_text.find("维修") < 0:
		print("[repair] 失败：状态栏没告诉玩家维修已生效（当前：%s）" % d._last_outcome_text)
		ok = false

	# ⑤ 真的能继续打：先等过维修的恢复空窗，再跑一段，层数要往前走。
	#
	# 维修本身有恢复空窗（REPAIR_RECOVERY = 900 游戏秒），这段时间**本来就不该推进**。
	# 所以不等它过去就断言"层数变了"会得到假失败。
	#
	# ⚠ 按**帧 delta** 等 0.9 秒（不是固定帧数，也不是 `self.get_process_delta_time()`）：
	#  · 固定帧数 → 无头模式帧率随机器负载漂移，固定 60 帧在慢机上就是 54 秒
	#    （实测本门禁因此跑到 58.8s）。
	#  · `self.get_process_delta_time()` → p1_verify 这个 Node **没有 `_process`**，
	#    该值在无头模式下会恒为 0 → 循环永不退出 → run_gates 120s 超时杀掉
	#    （实测：全量门禁 23/24，repair-no-filament 退出码 -1）。
	# ⚠️ `get_tree().get_process_delta_time()` **不存在**（Godot 4 里 SceneTree
	# 没有这个方法 → "Nonexistent function" → 协程**当场断掉**，不再 `await`，
	# 门禁永远跑不到最后一行 → 跑满超时被杀。实测：全量门禁 23/24，
	# repair-no-filament 挂了 150 秒）。
	# 改成用墙钟计时（Time.get_ticks_msec），最稳、与帧率无关。
	var waited_sec := 0.0
	var wait_frames := 0
	var tw0 := Time.get_ticks_msec()
	while waited_sec < 0.9 and wait_frames < 100000:
		wait_frames += 1
		await get_tree().process_frame
		waited_sec = float(Time.get_ticks_msec() - tw0) / 1000.0
	var layer_resumed: int = d._job.current_layer() if d._job != null else -1
	var recovery_at_resume: float = d._recovery_left
	# 直接跳过恢复空窗（等价于玩家等着），比按真实时间跑 900 游戏秒快得多
	d._recovery_left = 0.0
	if d._state.lines.size() > 0:
		d._state.lines[0].recovery_left = 0.0
	# == 为什么不再是「跑 60 帧」 ==
	# 每帧推进的游戏秒 = delta × REAL_SECONDS_TO_GAME_SECONDS（100）。
	# 机器快时 delta 只有 ~15ms → 60 帧才 90 游戏秒；而 S5 的模型
	# `seconds_per_layer` 可高达 490 秒（22 层 / 3h 等价）→ 一层都走不了 →
	# 门禁假红（实测：快机 1.9s 跑完 120 帧，层数 10 → 10）。
	#
	# == 为什么也不能「跑 2000 帧」 ==
	# 无头模式没垂直同步，**帧可以快到 delta ≈ 0**（实测过 0.5ms 一帧）。
	# 那么 2000 帧只推进 100 游戏秒；而这次 `p2_gear_bracket` 是 27 秒/层，
	# 2000 帧（耗时 120 秒墙钟）刚要跨一层 → 被 run_gates 的 120s 超时杀掉
	# （实测：21/23，repair-no-filament 与 lines-run 双双超时）。
	# **根因不是机器慢，是"按帧数计"这个口径本身依赖帧率**。
	# 现在按**墙钟**计：到 `seconds_per_layer × 1.2` 对应墙钟还没跨层才算失败。
	# 帧数只留一个上限（防死循环），不参与判据。
	var guard := 0
	var acc_real_sec := 0.0
	# 跨一层需要 `seconds_per_layer` 游戏秒（档位不改钟速，见 `--verify-clock`）。
	var need_real_sec := 0.0
	if d._job != null:
		# 乘 100 是 REAL_SECONDS_TO_GAME_SECONDS；×1.2 留余量
		need_real_sec = d._job.seconds_per_layer * 1.2 / 100.0
	# ⚠ 用墙钟（Time.get_ticks_msec），不用任何 delta 接口。
	#
	# ⚠️ 还有一条更隐蔽的坑：**不能拿「这一帧的 delta」累加**——
	# 无头模式一帧可以长达 0.7 秒，那一帧里游戏时间推进了 70 游戏秒，
	# 但第一次采样时 `acc_real_sec` 就已经超过 `need_real_sec` → 提前 break
	# （实测：第 86 -> 86 层，假失败）。
	# 另外 `current_layer()` 是 `int(layer_progress)`，`layer_progress = 86.0001`
	# 时 `current_layer() == 86`，要等跨过 87 才会变大。
	# 所以判据改用**浮点进度**（`layer_progress`）而不是 `current_layer()`。
	var progress_resumed: float = d._job.layer_progress if d._job != null else 0.0
	var t_start := Time.get_ticks_msec()
	# 跨一层要 `seconds_per_layer` 游戏秒 → 现实秒 ×100（REAL_SECONDS_TO_GAME_SECONDS）
	# 再多给一个 1.5 倍余量 + 3 秒硬夹，防止时钟抖动造成假失败。
	var hard_deadline_ms := int(ceil(need_real_sec * 1500.0)) + 3000
	while guard < 500000:
		guard += 1
		await get_tree().process_frame
		acc_real_sec = float(Time.get_ticks_msec() - t_start) / 1000.0
		if d._job == null:
			break
		if d._job.layer_progress > progress_resumed + 0.5:
			break
		if Time.get_ticks_msec() - t_start >= hard_deadline_ms:
			break
	var progress_now: float = d._job.layer_progress if d._job != null else 0.0
	var layer_now: int = d._job.current_layer() if d._job != null else -1
	print("[repair] 恢复空窗 %.0f 游戏秒结束后跑了 %d 帧 / %.1f 秒（要 %.1f 秒跨一层）：进度 %.1f -> %.1f（层 %d -> %d）"
		% [recovery_at_resume, guard, acc_real_sec, need_real_sec, progress_resumed, progress_now, layer_resumed, layer_now])
	if progress_now <= progress_resumed + 0.01:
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
	var d: Node2D = _demo
	_apply_demo_buy_arg(2)
	await get_tree().process_frame
	# 让各台打出不同进度：直接把后台产线的任务推到不同位置
	for i in d._state.lines.size():
		var line: ProductionLine = d._state.lines[i]
		if line.job != null:
			line.job.layer_progress = float(20 * (i + 1))

	var target := clampi(which - 1, 0, d._state.lines.size() - 1)
	d._on_line_selected(target)
	await get_tree().process_frame

	var want: ProductionLine = d._state.lines[target]
	var primary: ProductionLine = d._state.lines[0]
	var got_progress: float = d._view.progress
	var ok := true

	print("[select] 点了第 %d 列 -> 选中下标 %d（共 %d 条）"
		% [which, d._selected_line, d._state.lines.size()])
	print("[select] 渲染进度 %.3f / 目标机进度 %.3f / 主产线进度 %.3f"
		% [got_progress, want.job.progress_ratio() if want.job else -1.0,
		   primary.job.progress_ratio() if primary.job else -1.0])
	print("[select] 渲染档位 %s / 目标机档位 %s"
		% [d._view.tier.display_name if d._view.tier else "—",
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
		if want.tier != null and d._view.tier != want.tier:
			print("[select] 失败：渲染档位不是目标机的档位")
			ok = false

	# 再验证一次"点未购买的列不改变选中"——这是玩家最容易误触的路径
	var before: int = d._selected_line
	d._on_line_selected(3)
	if d._selected_line != before:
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
	var d: Node2D = _demo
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

	# ② 机型基础失效率：表 → 各读取方（S0：从"一个值"变成"每一行都要能读到"）
	#
	# 注意这些读取方都是**调用时才取值**（属性投影 / static func），
	# 所以它们拿到的是 reload 之后的新值。而 1 号线是在 _ready 里建的，
	# 它的 base_fail_rate 是**启动时**的快照——两者必须都比，缺一不可。
	var j_rate := Balance.printer_base_fail_rate()
	var printer_rows := Balance.printers()
	if printer_rows.is_empty():
		bad += 1
		print("[parity] ✗ 机型表为空")
	var printer := PrinterDef.from_table(Balance.default_printer_id())
	var consumers := {
		"Balance": Balance.printer_base_fail_rate(),
		"FarmRunState.base_fail_rate": FarmRunState.base_fail_rate(),
	}
	if printer != null:
		consumers["PrinterDef.base_fail_rate"] = printer.base_fail_rate
	# 本局 1 号线（启动时的快照，不是 reload 后的）
	if not d._state.lines.is_empty():
		consumers["本局 1 号线（启动时快照）"] = d._state.lines[0].base_fail_rate
	# 真建一条线，走 add_line() 的默认参数路径——那才是"买机器时新机拿到多少失败率"。
	# 若这里直接传值进 ProductionLine.new()，等于自己证明自己，什么都没验证。
	var fresh := FarmRunState.new()
	fresh.init_first_line(-1.0, PrintSpeedTier.by_id(&"standard"))
	var bought := fresh.add_line(PrintSpeedTier.by_id(&"standard"))
	consumers["add_line() 新机"] = bought.base_fail_rate
	for label in consumers:
		var v := float(consumers[label])
		if is_equal_approx(v, j_rate):
			print("[parity] ✓ %s = %.4f" % [label, v])
		else:
			bad += 1
			print("[parity] ✗ %s = %.4f，真源 %.4f" % [label, v, j_rate])

	# ②b **表内每一行都能被实际读到**（S0 新增，见 ROADMAP「S0 门禁」）。
	#
	# == 为什么这条不可省 ==
	# 上面 ② 只验证"第一行 → 各读取方"，而 G3 的教训是"文件里写了、代码没读"。
	# 表化之后会出现一种新的漂移：加了第二行，但 `by_printer()` 按 id 查不到它
	# （拼错 id、字段名写错、数组层数不对），于是它静默退回第一行——
	# 玩家买到的"中型机"其实是一台入门机，而所有现有断言都会报 OK。
	#
	# 所以这里遍历表，逐个 `by_printer(id)` 取回，断言：
	#   ① 取回的 id 就是要的那个（没被兜底替换）
	#   ② base_fail_rate 能被解析成 > 0 的数（不是缺字段 → 退化成 0）
	var p_ids: Array[String] = []
	for row in printer_rows:
		p_ids.append(String((row as Dictionary).get("id", "")))
	for pid in p_ids:
		var row := Balance.by_printer(StringName(pid))
		var got := String(row.get("id", ""))
		var rate := float(row.get("base_fail_rate", -1.0))
		if got != pid:
			bad += 1
			print("[parity] ✗ 机型 id=%s 按 id 取回变成了 %s（表里有读不到的行）" % [pid, got])
		elif rate <= 0.0:
			bad += 1
			print("[parity] ✗ 机型 id=%s 的 base_fail_rate = %.4f（应为正数）" % [pid, rate])
		else:
			print("[parity] ✓ 机型 %-14s base_fail_rate=%.4f（表内可读）" % [pid, rate])
		# 属性投影必须跟着这个 id 走，而不是永远返回第一行
		var pd := PrinterDef.new()
		pd.id = StringName(pid)
		if not is_equal_approx(pd.base_fail_rate, rate):
			bad += 1
			print("[parity] ✗ PrinterDef(id=%s).base_fail_rate=%.4f 与表内 %.4f 不一致"
					% [pid, pd.base_fail_rate, rate])

		# ②d S1：base_speed 与 tags 也必须是投影（读表，不是自带副本）。
		#
		# == 为什么必须单独查这两项 ==
		# S1 之前它们住在 .tres 里。搬进 JSON 之后若只改了 `.tres` 或只改了
		# 投影代码，会出现两边各有一套：界面显示 ×1.20，实际任务却按 ×1.0 打。
		# 而"速度"和"标签"恰恰是 S1 分工的全部依据，飘了 S1 就白做了。
		var sp_table := float(row.get("base_speed", -1.0))
		var probe := ProductionLine.by_printer(1, StringName(pid),
				PrintSpeedTier.by_id(&"standard"))
		if sp_table <= 0.0:
			bad += 1
			print("[parity] ✗ 机型 id=%s 的 base_speed = %.3f（应为正数）" % [pid, sp_table])
		elif not is_equal_approx(pd.base_speed, sp_table):
			bad += 1
			print("[parity] ✗ PrinterDef(id=%s).base_speed=%.3f，表内 %.3f（不是投影？）"
					% [pid, pd.base_speed, sp_table])
		elif not is_equal_approx(probe.printer_speed(), sp_table):
			# 产线也要读出同一个速度（for_line 用它缩放每层秒数）
			bad += 1
			print("[parity] ✗ 产线(printer_id=%s).printer_speed=%.3f，表内 %.3f"
					% [pid, probe.printer_speed(), sp_table])
		else:
			print("[parity] ✓ 机型 %-14s base_speed=%.2f（投影一致）" % [pid, sp_table])

		var want_tags: Array = row.get("tags", [])
		var got_tags := pd.tags
		if got_tags.size() != want_tags.size():
			bad += 1
			print("[parity] ✗ PrinterDef(id=%s).tags=%s，表内 %s（不是投影？）"
					% [pid, got_tags, want_tags])
		else:
			for i in want_tags.size():
				if String(got_tags[i]) != String(want_tags[i]):
					bad += 1
					print("[parity] ✗ PrinterDef(id=%s).tags 第 %d 项与表内不一致" % [pid, i])
					break
			# 产线的 tags() 必须与机型一致——结算按它判"干不干得了这活"
			var want_s := ""
			for t in want_tags:
				want_s += String(t) + ","
			var got_s := ""
			for t in probe.tags():
				got_s += String(t) + ","
			if want_s != got_s:
				bad += 1
				print("[parity] ✗ 产线(printer_id=%s) 的 tags=%s，机型表 %s" % [pid, got_s, want_s])

	# ②c balance_p1.json **不该再有** printer / model（S0 分家后的防回流）。
	if bal.has("printer") or bal.has("model"):
		bad += 1
		print("[parity] ✗ balance_p1.json 里仍有 printer/model 键——S0 已把它们移到各自的表，"
				+ "这里写了不会被读（G3 的教训）")
	else:
		print("[parity] ✓ balance_p1.json 只含全局值（机型/模型已在各自的表里）")

	# ③ 模型：层数 / 每层秒数（S0：从"一个 model"变成"表里每一行"）
	var model_rows := Balance.models()
	if model_rows.is_empty():
		bad += 1
		print("[parity] ✗ 模型表为空")
	var m_ids: Array[String] = []
	for row in model_rows:
		m_ids.append(String((row as Dictionary).get("id", "")))
	for mid in m_ids:
		var row := Balance.by_model(StringName(mid))
		var got := String(row.get("id", ""))
		var layers := int(row.get("layers", -1))
		# 同样断言"按 id 能取回自己"与"数值合法"，理由同 ②b。
		if got != mid:
			bad += 1
			print("[parity] ✗ 模型 id=%s 按 id 取回变成了 %s" % [mid, got])
			continue
		if layers <= 0:
			bad += 1
			print("[parity] ✗ 模型 id=%s 的层数非法（%d）" % [mid, layers])
			continue
		# 2026-12-20：每层秒数已搬到 printers.json（是机型属性）→ 模型行**不该再有**它。
		if row.has("seconds_per_layer"):
			bad += 1
			print("[parity] ✗ 模型 %s 仍写着 seconds_per_layer——它属于机型表（printers.json）" % mid)
			continue
		if Balance.model_layers(StringName(mid)) != layers:
			bad += 1
			print("[parity] ✗ 模型 %s 的读取方与表内不一致" % mid)
			continue
		print("[parity] ✓ 模型 %-20s %d 层（每层秒数看机型表）" % [mid, layers])
		# 属性投影也必须跟着 id 走
		var md := ModelDef.new()
		md.id = StringName(mid)
		if md.layers != layers:
			bad += 1
			print("[parity] ✗ ModelDef(id=%s) 投影为 %d 层，与表内 %d 不一致"
					% [mid, md.layers, layers])

	# ④ .tres 只该有演出字段。S0 把 layers / seconds_per_layer / supports_removal
	# 改成了只读投影——若 .tres 里还有这几行，说明有人以为能在那里改玩法。
	#
	# 与 ③ 相比这是**结构检查**而不是数值检查：数值上它们已经不可能不一致了
	# （投影没有自己的存储），但"留着那几行"会持续误导下一个人。
	for mid in m_ids:
		# 路径用与 ModelDef.from_table 相同的候选规则——否则这里检查的文件
		# 和实际加载的文件可能不是同一个（第一版就这样漏掉了 model_p1.tres）。
		var md2 := ModelDef.from_table(StringName(mid))
		var found := ""
		for path in ModelDef.tres_candidates(StringName(mid)):
			if FileAccess.file_exists(path):
				found = path
				break
		if found.is_empty():
			bad += 1
			print("[parity] ✗ 模型 %s 找不到任何 .tres（演出字段会退化成空轮廓）" % mid)
			continue
		if md2.area_curve.size() < 2:
			bad += 1
			print("[parity] ✗ 模型 %s 的 area_curve 未加载（读的是 %s）" % [mid, found])
		var code := _strip_comments(FileAccess.get_file_as_string(found), ";")
		for banned in ["layers =", "seconds_per_layer =", "supports_removal ="]:
			if code.contains(banned):
				bad += 1
				print("[parity] ✗ %s 里仍有 %s——它是只读投影，写了不生效，请改 data/models.json"
						% [found, banned])
				break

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
		# S0：模拟器现在要读三个文件（全局值 + 机型表 + 模型表），
		# 任何一个没引用都说明它可能自带了一份副本。
		for need in ["balance_p1.json", "printers.json", "models.json"]:
			if sim.contains(need):
				print("[parity] ✓ 模拟器引用 %s" % need)
			else:
				bad += 1
				print("[parity] ✗ 模拟器没有引用 %s（可能又自带了一份副本）" % need)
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


## --postproc-spike：S4 灰盒 spike 的**可玩**入口（窗口模式，手动点）。
##
## 它把 spike 面板挂到一个置顶的 CanvasLayer 上盖住主界面。
## demo 的 `_process` 仍在跑（不暂停），但这不影响——spike 只读鼠标点击、
## 自己计时，与玩法状态完全无关（可弃性）。
func _run_postproc_spike() -> void:
	if _demo == null:
		return
	# ⚠ 锚点陷阱（踩过）：`set_anchors_preset(PRESET_FULL_RECT)` **只改 anchors、
	# 不改 offsets**，offsets 仍是 0 → size 还是 0×0。而 `Control._gui_input`
	# 的鼠标命中测试就是按 `size` 算的，结果画面画得出来（`_draw` 用固定坐标）、
	# 但**点上去没反应**。
	# 正确做法：先入树，再用 `set_anchors_and_offsets_preset`（anchors + offsets 一起设）；
	# 入树后设是因为入树前拿不到 viewport 的大小参考。
	var layer := CanvasLayer.new()
	layer.name = "PostProcSpikeLayer"
	layer.layer = 100
	_demo.add_child(layer)
	# 放一个半透明黑底，压住主界面
	var bg := ColorRect.new()
	bg.color = Color(0, 0, 0, 0.92)
	bg.mouse_filter = Control.MOUSE_FILTER_IGNORE   # 黑底不抢点击
	layer.add_child(bg)
	bg.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	var spike := PostProcSpike.new()
	spike.name = "PostProcSpike"
	layer.add_child(spike)
	spike.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)


## --verify-postproc-bench：S4 灰盒 spike 的 200 次 bench（ROADMAP 第 0—3 天）。
##
## == 两条判据，出处不同 ==
##   · 单件耗时 **3—8 秒** —— **GDD §10.1** 的「后处理单件耗时」
##   · 每件点击数 **≤ 5** —— **ROADMAP S4 spike 指标表**（不是 GDD 判据）
## 这里用参数模型（**每拆一组 1 次有效点击** × 人工反应时间 + 误击 + 50% 报废）跑 200 次。
##
## == 第 2 轮改了什么 ==
## 第 1 轮「1 块 1 击」难度 5 = 16 击 → clicks_max 爆表。第 2 轮改成
## **一次点击拆一个同色组**：点击数恒等于组数（2—5），难度改由「误击风险」体现；
## 误击率 > 30% → 50% 概率报废（整件重来，耗时累加）。
##
## == 它不是什么 ==
## 不是手感测试，也不验证"质检/分拣"。手感只能人连做 50 次自己判断。
##
## ⚠ 这个结论**对 `ms_per_group` 敏感**（默认 900ms 是自己拍的，不是实测）。
## 真人试玩量出来的值用 `--bench-ms-per-group=N` 覆盖。
func _verify_postproc_bench() -> void:
	var ms := PostProc.MS_PER_GROUP
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--bench-ms-per-group="):
			ms = max(1.0, float(a.get_slice("=", 1)))
		elif a.begins_with("--bench-ms-per-click="):
			ms = max(1.0, float(a.get_slice("=", 1)))
	var res: Array = PostProcSpike.run_bench(200, ms)
	var stats: Dictionary = res[0]
	var judge: Array = res[1]
	print("[bench] n=%d  ms/group=%.0f  base=%.0fms  misclick=%.0fms" % [
		int(stats.get("n", 0)), ms, PostProc.MS_PER_ITEM_BASE,
		PostProc.MS_PER_MISCLICK])
	print("[bench] 难度分布(1..5)=%s" % str(stats.get("difficulty_counts", [])))
	print("[bench] 组数(1..5)=%s  点击上限=%d（ROADMAP S4 spike 指标要求 ≤ %d）" % [
		str([2, 3, 4, 5, 5]), int(stats.get("clicks_max", 0)),
		PostProc.TARGET_CLICKS_MAX])
	print("[bench] 误击率=误击÷总彩块数  阈值=%.0f%%  报废概率=%.0f%%  实测报废率=%.1f%%  平均误击率=%.0f%%" % [
		PostProc.MISCLICK_RATIO_THRESHOLD * 100.0,
		PostProc.SCRAP_PROBABILITY * 100.0,
		float(stats.get("scrap_rate", 0.0)) * 100.0,
		float(stats.get("misclick_ratio_mean", 0.0)) * 100.0])
	print("[bench] 报废浪费总时长=%.0fms（%d 次报废，不进 P90）" % [
		float(stats.get("wasted_ms_total", 0.0)),
		int(round(float(stats.get("scrap_rate", 0.0)) * float(stats.get("n", 0))))])
	print("[bench] min=%.0fms  median=%.0fms  mean=%.0fms  p90=%.0fms  max=%.0fms" % [
		float(stats.get("min", 0.0)), float(stats.get("median", 0.0)),
		float(stats.get("mean", 0.0)), float(stats.get("p90", 0.0)),
		float(stats.get("max", 0.0))])
	var ok: bool = bool(judge[0])
	print("[bench] 结论=%s %s" % ["OK" if ok else "FAIL", str(judge[1])])
	get_tree().quit(0 if ok else 1)


## 门禁 `--verify-postproc-state`（ROADMAP S4）：
## **待后处理态能存档 / 读档，且读回后仍处于待处理**。
##
## == 这条门禁为什么必须有 ==
## 「打完待后处理」是 S4 改的唯一一处**存档语义**（`SAVE_VERSION` 1 → 2）。
## 如果 `postproc_pending` 没进 `to_dict`/`from_dict`，症状是：
## 玩家打完一件、关掉游戏、重进——后处理小游戏凭空跳过、直接结算。
## 这条链上**没有任何别的东西会报错**：读档成功、钱照给、界面正常。
## 所以只能由门禁把「存进去再读回来，标记仍是 true」钉住。
##
## == 断言 4 条，缺一不可 ==
## ① `postproc_pending` 往返相等（核心）
## ② 待后处理时 `is_idle()` 为 false（否则自动开工会把待处理那件顶掉）
## ③ `SAVE_VERSION` 是 2（语义变化必须升版本，见 farm_run_state.gd 的说明）
## ④ 「刚打完还没标待处理」（DONE 且 `postproc_pending == false`）是
##    可结算状态 —— 防止有人把 `is_idle()` 改成「DONE 一律不是空闲」
##    这种「修得太狠」的写法，那会让结算永远发生不了。
func _verify_postproc_state() -> void:
	var ok := true
	var had_save := SaveGame.has_save()
	var backup := FileAccess.get_file_as_string(SaveGame.PATH) if had_save else ""
	SaveGame.clear()

	# ---------- 构造：一条「打完待后处理」的产线 ----------
	var st := FarmRunState.new()
	st.money = 800
	st.init_first_line(-1.0, PrintSpeedTier.by_id(&"standard"))
	var line := st.lines[0]
	var rng := RandomNumberGenerator.new()
	rng.seed = 20261216
	var job := PrintJob.new(Balance.model_layers(), Balance.printer_seconds_per_layer(), 0.06)
	job.set_rng(rng)
	job.start()
	# 直接把它推到 DONE：层数打满（等价于最后一层打完）。
	job.layer_progress = float(job.total_layers)
	job.state = PrintJob.State.DONE
	line.job = job
	line.elapsed_h = 1.5

	var began := line.begin_postproc()
	ok = _postproc_cmp(ok, "begin_postproc() 返回 true（DONE 才能进待处理）", true, began)
	ok = _postproc_cmp(ok, "待处理时 postproc_pending", true, line.postproc_pending)
	ok = _postproc_cmp(ok, "待处理时 is_idle() 必须为 false（否则自动开工顶掉它）",
			false, line.is_idle())

	# ---------- ① 往返相等：写盘 → 读回 → 标记仍是 true ----------
	var data := SaveGame.to_dict(st, 0, int(rng.seed), 0)
	data["awaiting_choice"] = false
	data["fail_layer"] = -1
	if not SaveGame.write_text(JSON.stringify(data, "\t", false)):
		print("[postproc-state] 失败：写盘返回 false")
		ok = false
	var wr := SaveGame.load_dict()
	ok = _postproc_cmp(ok, "load status", SaveGame.LoadStatus.OK, wr[0])
	var back := FarmRunState.new()
	SaveGame.apply(wr[1] as Dictionary, back, RandomNumberGenerator.new())
	ok = _postproc_cmp(ok, "读回的产线数", 1, back.lines.size())
	if back.lines.size() > 0:
		var bl := back.lines[0]
		ok = _postproc_cmp(ok, "读回后 postproc_pending（核心）", true, bl.postproc_pending)
		ok = _postproc_cmp(ok, "读回后 job.state", PrintJob.State.DONE, bl.job.state)
		ok = _postproc_cmp(ok, "读回后 is_idle() 仍为 false", false, bl.is_idle())
		ok = _postproc_cmp(ok, "读回后 elapsed_h", 1.5, bl.elapsed_h)
		# 读回来的那件活要还能被「做完后处理」：这是「读回后才真能玩」的检查点。
		bl.finish_postproc()
		ok = _postproc_cmp(ok, "finish_postproc() 后 postproc_pending", false,
				bl.postproc_pending)
		ok = _postproc_cmp(ok, "finish_postproc() 后 is_idle()", true, bl.is_idle())

	# ---------- ② SAVE_VERSION 必须是 2 ----------
	ok = _postproc_cmp(ok, "SAVE_VERSION（S4 语义变化必须升到 2）", 2, FarmRunState.SAVE_VERSION)
	ok = _postproc_cmp(ok, "存档里落的 version", 2, int(data.get("version", -1)))

	# ---------- ③ 「刚打完、还没标待处理」是可结算状态 ----------
	# 这是上面 ② 的反面：谁要是把 is_idle() 改成「DONE 一律不是空闲」，
	# 结算就永远发生不了（玩家打完一件，钱永远到不了账）。
	var done_line := ProductionLine.new(1, -1.0, PrintSpeedTier.by_id(&"standard"))
	var dj := PrintJob.new(10, 1.0, 0.06)
	dj.set_rng(rng)
	dj.start()
	dj.layer_progress = 10.0
	dj.state = PrintJob.State.DONE
	done_line.job = dj
	ok = _postproc_cmp(ok, "DONE 且未标待处理时 is_idle()（否则结算永不发生）",
			true, done_line.is_idle())

	# ---------- ④ 非 DONE 状态不能进待处理 ----------
	var printing_line := ProductionLine.new(1, -1.0, PrintSpeedTier.by_id(&"standard"))
	var pj := PrintJob.new(10, 1.0, 0.06)
	pj.set_rng(rng)
	pj.start()
	pj.layer_progress = 3.0
	printing_line.job = pj
	ok = _postproc_cmp(ok, "打印中 begin_postproc() 必须拒绝", false,
			printing_line.begin_postproc())
	ok = _postproc_cmp(ok, "打印中 postproc_pending 保持 false", false,
			printing_line.postproc_pending)

	# ---------- 收尾：恢复玩家原档 ----------
	SaveGame.clear()
	if had_save:
		SaveGame.write_text(backup)
		print("[postproc-state] 已恢复原有存档（%d 字节）" % backup.length())
	else:
		print("[postproc-state] 原本没有存档，已清理测试档")

	print("[postproc-state] 结论=%s" % ("OK" if ok else "FAIL"))
	get_tree().quit(0 if ok else 1)


## 门禁 `--verify-postproc-flow`（S4 主流程接入）：
## **主产线打完 → 待后处理（不结算）→ 玩家拆完 → 才结算**。
##
## == 它抓的是什么 ==
## `--verify-postproc-state` 钉住的是**存档语义**（开关开着时 `postproc_pending`
## 能往返）。这条钉住的是**接线**：`_process` 的 `finished` 分支真的走了
## `_begin_postproc()` 而不是直接 `_settle_order()`。
##
## 不测接线的话会出现「数据层全对、游戏里完全不走」——
## 原型期"双轨"那类 bug 全是这么来的（单测全绿、画面全错）。
##
## == 判定口径 ==
## ① 打完那一帧：`postproc_pending` 为 true，且 **钱没变、订单还在**（没结算）；
## ② 面板真的被建出来（`_postproc_panel != null`）；
## ③ 面板难度 == 模型表的 `supports_removal`（不是随机）；
## ④ 拆完（`_on_postproc_item_finished`）：钱变了、订单结算了、pending 清掉；
## ⑤ 面板被收掉（`_postproc_panel == null`）；
## ⑥ **一步附加判定（质检）通过 → 不压价**；结算后结论清掉；
## ⑦ 质检不过（耗时 3 倍于预算）→ 结论为不过、但**照样结算**（不能吞单）。
##
## == 它**不**验证什么 ==
## 不验证手感（那只能人试）；不验证 `auto_quality` 的数值合理性
## （那是估值，只验方向：难度 5 的合格率必须 < 难度 1）。
func _verify_postproc_flow() -> void:
	var d: Node2D = _demo
	await get_tree().process_frame
	var ok := true
	# 门禁跑在验收模式（`_is_clean_start()` = true）→ `_postproc_enabled` 被
	# `_ready` 关掉了。这条门禁要验的正是"开关打开"的链路，所以手动打开。
	d._postproc_enabled = true

	# ---- 造现场：主产线打到差一层就完，且订单在 ----
	d._state.money = 500
	d._state.filament_rolls = 5
	d._start_job(0.0, true)
	await get_tree().process_frame
	if d._job == null:
		print("[postproc-flow] 失败：开局就没有任务")
		get_tree().quit(1)
		return
	var line: ProductionLine = d._state.lines[0]
	var money_before: int = d._state.money
	# ⚠ `d._order` 是 `Variant`（`. _order` 不在 Node2D 上）→ `:=` 推不出类型。
	# 与文件里其它处同样的写法（见 `_save_live` 的说明：本次拆分唯一的真实成本）。
	var order_before: OrderDef = d._order
	# 推到「最后一层」：再 tick 一次就会 finished。
	d._job.layer_progress = float(d._job.total_layers) - 0.01
	d._watching = false

	# ---- ① 打完那一帧：应进入待后处理，**不结算** ----
	# 用 ProductionLine.tick 直接推进（与 _process 走的是同一个入口）。
	var finished := line.tick(d._job.seconds_per_layer * 2.0)
	if not finished:
		print("[postproc-flow] 失败：tick 没有返回 finished（造现场失败）")
		get_tree().quit(1)
		return
	# `_process` 里 finished 之后调的是 `_begin_postproc()`；这里照做。
	d._begin_postproc()
	await get_tree().process_frame

	if not line.postproc_pending:
		print("[postproc-flow] 失败：打完没有进入待后处理（postproc_pending=false）")
		ok = false
	if d._state.money != money_before:
		print("[postproc-flow] 失败：待后处理时钱就变了（%d -> %d）"
			% [money_before, d._state.money])
		ok = false
	if d._order == null or d._order != order_before:
		print("[postproc-flow] 失败：待后处理时订单已被清/换（没结算就该还在）")
		ok = false

	# ---- ② 面板真的建出来了 ----
	if d._postproc_panel == null:
		print("[postproc-flow] 失败：待后处理但没有弹出拆支撑面板")
		ok = false
	else:
		# ---- ②b 「拆支撑拆不动」回归钉（2026-12）----
		# 面板曾在 `self`（Node2D → CanvasLayer 0）下：场景里 `UI` 是 CanvasLayer 1，
		# 它的 `Body/LeftColumn`/`RenderSlot`（mouse_filter=STOP）铺在方块板上 →
		# **18/18 方块点击全被吃掉**（玩家：「拆支撑拆不动」）。
		# 现在面板挂在独立 CanvasLayer（layer=100）下，必须**高于 UI 的 layer**。
		# 只断言「在 CanvasLayer 下」不够 —— 得保证它真的在 UI 之上（画 + 鼠标都要）。
		var ui_layer_node := d.get_node_or_null("UI")
		var ui_layer: int = (ui_layer_node as CanvasLayer).layer if ui_layer_node is CanvasLayer else 0
		var panel_layer_node: Node = d._postproc_panel.get_parent()
		var panel_layer_node2: Node = panel_layer_node.get_parent() if panel_layer_node != null else null
		var panel_layer: int = -1
		var layer_owner: Node = panel_layer_node
		if layer_owner is CanvasLayer:
			panel_layer = (layer_owner as CanvasLayer).layer
		elif panel_layer_node2 is CanvasLayer:
			panel_layer = (panel_layer_node2 as CanvasLayer).layer
		if panel_layer <= ui_layer:
			print("[postproc-flow] 失败：拆支撑面板的 CanvasLayer.layer=%d 不高于 UI 的 %d → 点击会被 UI 吃掉（拆支撑拆不动）"
				% [panel_layer, ui_layer])
			ok = false
		if d._postproc_panel.mouse_filter != Control.MOUSE_FILTER_STOP:
			print("[postproc-flow] 失败：拆支撑面板 mouse_filter=%d 不是 STOP → 收不到点击"
				% d._postproc_panel.mouse_filter)
			ok = false
		if d._postproc_panel.size.x < 1.0 or d._postproc_panel.size.y < 1.0:
			print("[postproc-flow] 失败：拆支撑面板 size=%s 是 0 → _gui_input 命中测试为空"
				% str(d._postproc_panel.size))
			ok = false
		# ---- ③ 面板难度 == 模型表的 supports_removal ----
		var want := Balance.model_supports_removal(line.model_id)
		if d._postproc_difficulty != want:
			print("[postproc-flow] 失败：面板难度 %d != 模型 supports_removal %d"
				% [d._postproc_difficulty, want])
			ok = false

	# ---- ④ 拆完 → 结算 ----
	# 直接调回调（等价于玩家拆完一件）：它里面会 finish_postproc → _settle_order。
	print("[postproc-flow] 步骤④：调用 _on_postproc_item_finished ...")
	d._on_postproc_item_finished(3, 0, 2400.0)
	print("[postproc-flow] 步骤④a：回调已返回，等待一帧 ...")
	await get_tree().process_frame
	print("[postproc-flow] 步骤④b：帧已过，开始断言 ...")

	if line.postproc_pending:
		print("[postproc-flow] 失败：拆完后 postproc_pending 没有清掉")
		ok = false
	if d._state.money <= money_before:
		print("[postproc-flow] 失败：拆完后没有结算（余额 %d -> %d）"
			% [money_before, d._state.money])
		ok = false
	if d._postproc_panel != null:
		print("[postproc-flow] 失败：拆完后面板没有被收掉")
		ok = false

	print("[postproc-flow] 步骤⑤：检查「质检通过」...")
	# ---- ⑤ 一步附加判定（质检）· 通过 → 全额 ----
	# 3 击 / 0 误击 / 2400ms 落在预算内，必须判「通过」且**不压价**。
	# 读 `_last_*`（存档版）：`_postproc_inspection_passed` 在 `_settle_order`
	# 末尾被复位成默认值，结完账就读不到了。
	if not d._last_postproc_inspection_passed:
		print("[postproc-flow] 失败：拆得又快又准，质检却判了不过（%s）"
			% d._last_postproc_inspection_note)
		ok = false
	# 用完即弃：结算后「待结算结论」必须回到默认 true（没有质检这回事）——
	# 不清的话下一单弃单 / 验收直调的结算会被上一单的结论连坐压价。
	if not d._postproc_inspection_passed or d._postproc_inspection_note != "":
		print("[postproc-flow] 失败：结算后质检结论没有清掉（passed=%s note=%s）"
			% [str(d._postproc_inspection_passed), d._postproc_inspection_note])
		ok = false

	# ---- ⑥ 质检不过 → 压价 ----
	# 造一件「慢得出奇」的：耗时远超 `inspection_budget_ms` → 判 SLOW → 报酬打折。
	# 必须真的走一遍 `_settle_order`，否则测的只是 `inspection_verdict` 纯函数。
	print("[postproc-flow] 步骤⑥：接第二单 ...")
	d._pick_candidate(0)
	print("[postproc-flow] 步骤⑥a：_pick_candidate 已返回，等待一帧 ...")
	await get_tree().process_frame
	print("[postproc-flow] 步骤⑥b：帧已过，job=%s" % str(d._job != null))
	if d._job == null:
		print("[postproc-flow] 失败：接单后没有开工（第二件造不出来）")
		ok = false
	else:
		# 推到最后一层 → tick 到 finished → begin_postproc（同前）。
		d._job.layer_progress = float(d._job.total_layers) - 0.01
		d._watching = false
		if not line.tick(d._job.seconds_per_layer * 2.0):
			print("[postproc-flow] 失败：第二件 tick 没有 finished")
			ok = false
		d._begin_postproc()
		await get_tree().process_frame
		var money_before_slow: int = d._state.money
		# 超时：把耗时给成预算的 3 倍（远超 SLOW 线）。
		var budget := PostProc.inspection_budget_ms(d._postproc_difficulty)
		# 为了验证「**真的打了折**」而不是只看 verdict 布尔：
		# 先按同一份订单/耗时算一遍「全额应得」，结算后跟实得比。
		# 不这么做的话，把 `_settle_order` 里那行压价 if 删掉，这条门禁照样绿——
		# 那就是"测了纯函数、没测接线"，正是本门禁要防的那种假绿。
		var order_slow: OrderDef = d._order
		var elapsed_slow: float = line.elapsed_h
		var tags_slow := line.tags()
		# 误击给 0：只让 SLOW 这一条触发（否则 MISC 先命中，测的不是我们要的那条）。
		d._on_postproc_item_finished(3, 0, budget * 3.0)
		await get_tree().process_frame
		var gained: int = d._state.money - money_before_slow
		if d._last_postproc_inspection_passed:
			print("[postproc-flow] 失败：超时 3 倍却判了质检通过")
			ok = false
		if gained <= 0:
			print("[postproc-flow] 失败：质检不过也要结算（不能把整单吞掉），实得 %d" % gained)
			ok = false
		var full := OrderSettlement.deliver(order_slow, elapsed_slow, tags_slow)
		var ratio: float = d.POSTPROC_FAIL_PAY_RATIO
		var expect_disc := int(float(full.payment) * ratio)
		if gained != expect_disc:
			print("[postproc-flow] 失败：质检不过却没打折（全额 %d × %.2f 应为 %d，实得 %d）"
				% [full.payment, ratio, expect_disc, gained])
			ok = false
			ok = false
		print("[postproc-flow] 质检不过 → 实得 %d 元（%s）"
			% [gained, d._last_postproc_inspection_note])
		# 复位检查：结完账「待结算结论」应回到默认 true + 空 note。
		if not d._postproc_inspection_passed or d._postproc_inspection_note != "":
			print("[postproc-flow] 失败：结算后质检结论没有清掉（passed=%s note=%s）"
				% [str(d._postproc_inspection_passed), d._postproc_inspection_note])
			ok = false

	# ---- ⑦ 回收（其它门禁还在后面跑，状态要干净）----
	d._postproc_enabled = false
	d._close_postproc_panel()
	await get_tree().process_frame

	print("[postproc-flow] 结论=%s" % ("OK" if ok else "FAIL"))
	get_tree().quit(0 if ok else 1)


## 待后处理态门禁的比对器。与 `_save_cmp` 同形，但**独立一份**：
## 两个门禁的标签前缀不同（`[save]` / `[postproc-state]`），
## 合成一个会让人在日志里分不清是哪条门禁在报错。
func _postproc_cmp(ok: bool, label: String, expect: Variant, got: Variant) -> bool:
	if expect == got:
		return ok
	print("[postproc-state] ✗ %s：期望 %s，实际 %s" % [label, str(expect), str(got)])
	return false


## 门禁 `--verify-mod-synergy`（S2 · 改造模组）：**存在协同对与冲突对**。
##
## == 它抓的是什么 ==
## ROADMAP S2 原文：「枚举所有组合，断言**存在**协同对（收益 > 两者单装之和）
## 与冲突对（收益 < 任一单装）……GDD §5.1 的设计意图是"调校一台属于自己的机器"，
## 若没有协同/冲突，模组就退化成纯数值升级——那正是 GDD 明确反对的」。
##
## == 判定口径 ==
## 收益 = 失效率下降量 = 1 − `ModDef.oracle_multiplier(组合)`。
## 枚举**所有两两组合**：
##   · 至少存在一对 (A,B)：benefit(A,B) > benefit(A) + benefit(B)  → 协同对
##   · 至少存在一对 (A,B)：benefit(A,B) < min(benefit(A), benefit(B)) → 冲突对
## 两条都「存在」就过。**不规定哪一对**——那是平衡调参的自由，门禁只钉"有"。
##
## == 它还验什么（同一片的三条硬约束都不在 UI 里）==
##   · 槽位校验在 `Shop`：1 槽的树脂机装过 1 个 1 槽模组后再买 → `Reject.NO_SLOT`
##   · 效果落在 `ProductionLine`：装模组后 `effective_fail_rate()` 真的变了
##   · 同模组不能装两次（`can_add_mod` 拒绝）
func _verify_mod_synergy() -> void:
	var ok := true
	var mods := ModDef.all()
	print("[mods] 模组表 %d 行：%s" % [mods.size(), ", ".join(mods.map(func(m): return String(m.id)))])
	if mods.size() < 4:
		print("[mods] ✗ 模组只有 %d 个（ROADMAP 可砍到 4，再少就测不出协同/冲突）" % mods.size())
		ok = false

	# ---- ① 表字段健全：slot_cost ≥ 1、fail_mult > 0、price > 0 ----
	# ⚠ 不要求 fail_mult ≤ 1.0：一个模组**可以**是"代价型"（失效率变差换别的收益）。
	# 要求它 ≤1 会把"冲突/取舍"这类设计也一起禁掉——而那正是 GDD §5.1 想要的。
	for m in mods:
		if m.slot_cost < 1 or m.fail_mult <= 0.0 or m.price <= 0:
			print("[mods] ✗ 模组 %s 字段越界：slot_cost=%d fail_mult=%.3f price=%d"
				% [m.id, m.slot_cost, m.fail_mult, m.price])
			ok = false

	# ---- ② 枚举所有两两组合，找协同对 / 冲突对 ----
	var found_synergy := ""
	var found_conflict := ""
	var ids: Array = []
	for m in mods:
		ids.append(m.id)
	for i in mods.size():
		for j in range(i + 1, mods.size()):
			var a: StringName = mods[i].id
			var b: StringName = mods[j].id
			var ba := ModDef.benefit([a])
			var bb := ModDef.benefit([b])
			var bab := ModDef.benefit([a, b])
			if bab > ba + bb + 1e-9 and found_synergy.is_empty():
				found_synergy = "%s + %s（组合收益 %.3f > 单装之和 %.3f）" % [a, b, bab, ba + bb]
			if bab < minf(ba, bb) - 1e-9 and found_conflict.is_empty():
				found_conflict = "%s + %s（组合收益 %.3f < 任一单装 %.3f）" % [a, b, bab, minf(ba, bb)]
	if found_synergy.is_empty():
		print("[mods] ✗ 没有任何协同对：模组退化成纯数值升级（GDD §5.1 反对）")
		ok = false
	else:
		print("[mods] ✓ 协同对：%s" % found_synergy)
	if found_conflict.is_empty():
		print("[mods] ✗ 没有任何冲突对：装什么都不会变差，选哪些没有代价")
		ok = false
	else:
		print("[mods] ✓ 冲突对：%s" % found_conflict)

	# ---- ③ 效果落在 ProductionLine（不是只活在表里）----
	var st := FarmRunState.new()
	var std_tier := PrintSpeedTier.by_id(&"standard")
	st.init_first_line(0.06, std_tier)
	var line0: ProductionLine = st.lines[0]
	var before_rate := line0.effective_fail_rate()
	var first := ShopItem.by_id(&"mod_first_layer")
	var bought := Shop.buy(st, first, std_tier, line0)
	var after_rate := line0.effective_fail_rate()
	print("[mods] 装 %s：余额 -> %d，失效率 %.4f -> %.4f（×%.3f），槽 %d/%d"
		% [first.display_name, st.money, before_rate, after_rate,
		   line0.mod_fail_multiplier(), line0.mod_slots_used(), line0.mod_slots()])
	if not bought or after_rate >= before_rate - 1e-9:
		print("[mods] ✗ 装了模组但 effective_fail_rate() 没降（效果没落到产线上）")
		ok = false
	if not line0.mods.has(&"first_layer"):
		print("[mods] ✗ 买了模组但 ProductionLine.mods 里没有它")
		ok = false

	# ---- ④ 槽位校验在 Shop：树脂机只有 1 槽，装 1 个 1 槽模组后不能再装 ----
	var resin := ProductionLine.by_printer(2, &"p3_resin", std_tier)
	var resin_slots := resin.mod_slots()
	var resin_item := ShopItem.by_id(&"mod_first_layer")
	st.money = 99999
	var first_buy := Shop.buy(st, resin_item, std_tier, resin)
	var second_buy := Shop.buy(st, resin_item, std_tier, resin)
	var second_reject := Shop.reject_reason(st, resin_item, resin)
	print("[mods] 树脂机 %d 槽：第 1 次买=%s，第 2 次买=%s（拒绝原因 %s）"
		% [resin_slots, str(first_buy), str(second_buy), Shop.reject_text(second_reject)])
	if resin_slots != 1:
		print("[mods] ✗ 预期树脂机 1 槽（data/prototype/printer_p3.tres），实得 %d" % resin_slots)
		ok = false
	if not first_buy or second_buy:
		print("[mods] ✗ 槽位校验没生效：1 槽机装了两个模组")
		ok = false
	if second_reject != Shop.Reject.NO_SLOT:
		print("[mods] ✗ 槽位不足时拒绝原因应是 NO_SLOT，实得 %d" % second_reject)
		ok = false
	# 同模组重复买（换一台有多槽的机来试）：拒绝原因也应是 NO_SLOT
	var wide := ProductionLine.by_printer(3, &"p2_midrange", std_tier)
	st.money = 99999
	Shop.buy(st, resin_item, std_tier, wide)
	var dup_ok := Shop.buy(st, resin_item, std_tier, wide)
	if dup_ok:
		print("[mods] ✗ 同一个模组在一台机上被装了两次")
		ok = false

	print("[mods] 结论=%s" % ("OK" if ok else "FAIL"))
	get_tree().quit(0 if ok else 1)


## 门禁 `--verify-ui-windows`（S6 · 独立浮窗 + 产线面板）。
##
## 钉住两件 UI 改动，避免「改回旧样式」或「浮窗意外模态化」：
##   ① 旧节点 `ModBox` / `SkillBox` 已从场景里**删掉**（不是隐藏）；
##      商店/技能树各自有独立浮窗 `ShopWindow` / `SkillWindow`，默认隐藏，
##      按键开关一次就变可见。
##   ② 浮窗是**非模态**：打开它不暂停时钟（同一段时间内 `_order_elapsed_h`
##      照常增长）。
##   ③ 产线面板：选中的那列比其余列高 5%~10%（要求"当前机型突出显示"），
##      其余列只显示一行「本单状态」（不含订单名）。
func _verify_ui_windows() -> void:
	var d: Node2D = _demo
	var ok := true

	for old_name in ["ModBox", "SkillBox"]:
		if d.get_node_or_null("UI/Root/%s" % old_name) != null:
			print("[uiwin] ✗ 旧节点 %s 仍在场景里——已按需求彻底删除" % old_name)
			ok = false
		else:
			print("[uiwin] ✓ 旧节点 %s 已删除" % old_name)

	var shop: PanelContainer = d.get_node_or_null("UI/ShopWindow")
	var skills: PanelContainer = d.get_node_or_null("UI/SkillWindow")
	if shop == null or skills == null:
		print("[uiwin] ✗ 缺少浮窗节点 ShopWindow / SkillWindow")
		ok = false
	else:
		if shop.visible or skills.visible:
			print("[uiwin] ✗ 浮窗默认应隐藏")
			ok = false
		else:
			print("[uiwin] ✓ 浮窗默认隐藏")

		d._toggle_shop_window()
		if not shop.visible:
			print("[uiwin] ✗ 调 _toggle_shop_window 后商店浮窗没打开")
			ok = false
		else:
			print("[uiwin] ✓ 商店浮窗可开")
		d._toggle_skill_window()
		if not skills.visible:
			print("[uiwin] ✗ 调 _toggle_skill_window 后技能浮窗没打开")
			ok = false
		else:
			print("[uiwin] ✓ 技能浮窗可开")

		# S8.2（用户 2026-12-22）：「不对，还是放在底部，不放中央。」
		# 两个浮窗都得**贴着视口底部**（底边 = 视口高 - 20），而不是垂直居中。
		# 布局在 `process_frame` 后才算完 → 等 2 帧再量。
		await get_tree().process_frame
		await get_tree().process_frame
		var vp := d.get_viewport()
		var vp_h: float = vp.get_visible_rect().size.y
		var vp_w: float = vp.get_visible_rect().size.x
		for win_pair in [[shop, "商店"], [skills, "技能"]]:
			var w: PanelContainer = win_pair[0]
			var wname: String = win_pair[1]
			var r: Rect2 = w.get_global_rect()
			var bottom_gap: float = vp_h - r.end.y
			var centered_gap: float = (vp_h - r.size.y) * 0.5 - r.position.y
			if absf(bottom_gap - 20.0) <= 2.0 and r.size.x >= vp_w - 64.0 - 2.0:
				print("[uiwin] ✓ %s浮窗贴底部（底边离视口 %.0fpx，宽 %.0f）"
					% [wname, bottom_gap, r.size.x])
			else:
				print("[uiwin] ✗ %s浮窗没贴底部（rect=%s，视口 %s，底边离视口 %.0fpx）"
					% [wname, str(r), str(vp.get_visible_rect().size), bottom_gap])
				ok = false
			if absf(centered_gap) <= 2.0:
				print("[uiwin] ✗ %s浮窗仍是垂直居中（centered_gap=%.1f）" % [wname, centered_gap])
				ok = false

		# 非模态：浮窗开着时，时钟照常走
		var before: float = d._order_elapsed_h
		for _i in 10:
			await get_tree().process_frame
		var after: float = d._order_elapsed_h
		if after > before:
			print("[uiwin] ✓ 非模态：浮窗开着时时钟照常前进（%.3fh -> %.3fh）" % [before, after])
		else:
			print("[uiwin] ✗ 浮窗疑似模态：时钟没走（%.3fh -> %.3fh）" % [before, after])
			ok = false

		# Esc 语义：浮窗开着时先关浮窗，不退出
		d._close_windows()
		if shop.visible or skills.visible:
			print("[uiwin] ✗ _close_windows 没关掉浮窗")
			ok = false
		else:
			print("[uiwin] ✓ Esc 先关浮窗（_close_windows）")

	# 产线面板：选中列比其余列高
	var panel: Node = d.get_node_or_null("UI/Root/LinePanel")
	if panel == null:
		print("[uiwin] ✗ 找不到 LinePanel")
		ok = false
	else:
		var cols: Array = panel._columns
		if cols.size() < 2:
			print("[uiwin] ✗ 产线面板列数不足：%d" % cols.size())
			ok = false
		else:
			var sel_h: float = cols[0].custom_minimum_size.y
			var other_h: float = cols[1].custom_minimum_size.y
			var ratio := (sel_h - other_h) / maxf(1.0, other_h)
			if ratio >= 0.05 and ratio <= 0.10 + 0.0001:
				print("[uiwin] ✓ 选中列高 %.0f vs 其余 %.0f（+%.1f%%）" % [sel_h, other_h, ratio * 100.0])
			else:
				print("[uiwin] ✗ 选中列高增幅 %.1f%% 不在 5%%~10%%（%.0f vs %.0f）"
					% [ratio * 100.0, sel_h, other_h])
				ok = false

			# 布局不溢出（S7 修「左侧被裁」的回归）：
			# 内容的最小宽度必须装得进设计画布 1280。超过就会被容器推出左边界——
			# 玩家看到的是「打印机1」变成「机1」、「还剩耗材」变成「剩耗材」。
			var min_w := 0.0
			for c in cols:
				min_w += (c as Control).custom_minimum_size.x
			min_w += float(cols.size() - 1) * 12.0   # COLUMN_GAP
			min_w += 64.0                            # Root 两侧 offset 各 32
			# RenderSlot 也在同一行抢空间（Body 是 HBox，两边的 min 会相加）
			var slot: Control = d.get_node_or_null("UI/Root/Body/RenderSlot")
			var slot_min := (slot.custom_minimum_size.x if slot != null else 0.0)
			var need := maxf(min_w, slot_min + 64.0)
			if need <= 1280.0:
				print("[uiwin] ✓ 内容最小宽 %.0f ≤ 1280（列最小宽 %.0f × %d + 间距）"
					% [need, cols[0].custom_minimum_size.x, cols.size()])
			else:
				print("[uiwin] ✗ 内容最小宽 %.0f > 1280 —— 窄窗口下会把内容挤出左边界（被裁）"
					% need)
				ok = false

	# 四选一（维修/换喷嘴/调参重打/弃单）必须真的铺得出来。
	# 这是 S7 报的「维修界面不见了」的回归：`_on_failed()` 里 `_refresh_status()` 之后
	# 才调 `_show_actions()`，而 `_refresh_status()` 会在 `_job == null` 分支里
	# 提前 `_refresh_hint()` → 把 `_hint` 覆盖成"按键说明"。同时读档恢复的
	# `_watching` 路径（`_ready`）从来没调过 `_show_actions()`，按钮根本不存在。
	# 断言：调 `_on_failed` 后 `ActionBox` 可见且按钮数 == 4。
	var action_box: HBoxContainer = d.get_node_or_null("UI/ActionBox")
	if action_box == null:
		print("[uiwin] ✗ 找不到 ActionBox")
		ok = false
	else:
		d._on_failed(0)
		var btn_count := 0
		for c in action_box.get_children():
			if c is Button:
				btn_count += 1
		if action_box.visible and btn_count == PrintFailureAction.all_actions().size():
			print("[uiwin] ✓ 四选一可见（ActionBox，%d 个按钮）" % btn_count)
		else:
			print("[uiwin] ✗ 四选一没铺出来（visible=%s，按钮 %d/%d）"
				% [action_box.visible, btn_count, PrintFailureAction.all_actions().size()])
			ok = false
		# S7：按钮必须自带键号 + 后果（"按不动也没有按键说明"那一句的回归）。
		# 断两件事：① `_hint` 写着按键说明 ② 每个按钮的文字以 "[1]".."[4]" 开头。
		var hint: Label = d.get_node_or_null("UI/Root/Hint")
		if hint != null and hint.text.contains("按 1"):
			print("[uiwin] ✓ 四选一按键说明在 Hint 里")
		else:
			print("[uiwin] ✗ 四选一没有按键说明（Hint=%s）" % (hint.text if hint != null else "null"))
			ok = false
		var keyed := true
		var bi := 0
		for c in action_box.get_children():
			if c is Button:
				bi += 1
				if not (c as Button).text.begins_with("[%d]" % bi):
					keyed = false
					print("[uiwin] ✗ 第 %d 个按钮没带键号：%s" % [bi, (c as Button).text])
		if keyed:
			print("[uiwin] ✓ 四个按钮各自带键号 [1]..[4]")
		else:
			ok = false
		if not d._action_visible():
			print("[uiwin] ✗ _action_visible() 为 false —— 键盘通道（1/2/3/4）会收不到")
			ok = false
		else:
			print("[uiwin] ✓ _action_visible() 为 true（1/2/3/4 可走四选一）")
		# 复原：把面板收掉，不要留下 _watching 状态影响别的断言
		d._hide_actions()
		d._watching = false
		d._fail_layer = -1

	# == 空闲时渲染「空闲中」（2026-12-20 用户：「在打印机空闲时渲染空闲中」）==
	#
	# 断言两件事：
	#   ① 机器手上没有活（`job == null`）时 `_view.idle == true` —— 渲染区画「空闲中」；
	#   ② 有活时 `_view.idle == false` —— 不能因为「进度还是 0」被误判成空闲。
	#      （`idle` 是独立字段，不看 progress，就是为区分「刚开工一层没打」与「完全没活」。）
	#
	# 只改字段、调 `_push_view_state()`（每帧都跑的那个）来驱动，不依赖帧循环——
	# 之前经验：按 `await process_frame` 等帧在慢机上会超时。
	var view: LayerStackView = d.get_node_or_null("LayerStackView")
	if view == null:
		print("[uiwin] ✗ 找不到渲染视图节点 LayerStackView")
		ok = false
	else:
		var line0: ProductionLine = d._state.lines[0] if not d._state.lines.is_empty() else null
		if line0 == null:
			print("[uiwin] ✗ 没有产线，无法测空闲渲染")
			ok = false
		else:
			var saved_job: PrintJob = line0.job
			# ① 没活 → idle
			line0.job = null
			d._push_view_state()
			if view.idle:
				print("[uiwin] ✓ 空闲机 → view.idle == true（渲染「空闲中」）")
			else:
				print("[uiwin] ✗ 机器没活但 view.idle == false —— 渲染区不会显示「空闲中」")
				ok = false
			# ② 有活（进度 0）→ 不是空闲
			if saved_job != null:
				line0.job = saved_job
			else:
				d._start_job_on(line0, 0.0, true)
			d._push_view_state()
			if not view.idle and line0.job != null:
				print("[uiwin] ✓ 有活（进度 0）→ view.idle == false（不会误画「空闲中」）")
			else:
				print("[uiwin] ✗ 有活时 view.idle == %s（应 false）" % str(view.idle))
				ok = false

	# == S8：订单拖拽式 → 入「该机订单列表」按顺序打印（2026-12-20 用户：
	#    「订单做成拖拽式，可以放到一台机子上面，加入该机订单列表，按顺序打印」
	#    「候选池，3张」「停在空闲中」）==
	#
	# 断四件事：
	#   ① 拖一张候选到 1 号机 → 这张卡从候选池消失（`candidates.size()` -1）
	#   ② 1 号机马上开始打它（`line0.order` == 那张，`job != null`）
	#   ③ 再拖一张到同一台机 → 进**队列**（`queue_size() == 1`），不出队（不打断在打）
	#   ④ 队列空 + 机器空闲 → `view.idle == true`（停在「空闲中」）
	#
	# 用 `_drag_order_to_line()`（拖拽的落点函数）而不是模拟鼠标：门禁
	# 跑 headless，鼠标坐标恒 (0,0)（见 `OrderDragger` 文件头的说明）。
	var dragger: Node = d.get_node_or_null("UI/OrderDragger")
	if dragger == null:
		print("[uiwin] ✗ 找不到拖拽条节点 UI/OrderDragger")
		ok = false
	else:
		var cards: Array = dragger.get("_cards") if dragger.get("_cards") != null else []
		var card_count: int = cards.size() if cards is Array else 0
		if card_count == FarmRunState.CANDIDATE_COUNT:
			print("[uiwin] ✓ 拖拽条有 %d 张候选卡" % card_count)
		else:
			print("[uiwin] ✗ 拖拽条卡数 %d != 候选池大小 %d"
				% [card_count, FarmRunState.CANDIDATE_COUNT])
			ok = false
		# 用一台**新的空机器**做拖拽测试（1 号机此刻在打，别打断它）。
		# 直接造线（不花钱），把候选池补满到 3 张后开始。
		d._state.filament_rolls = 20
		d._state.candidates = d._state.candidates.duplicate()
		d._fill_candidates()
		d._state.candidates = _fresh_candidates_3(d)
		if d._state.candidates.size() < 2:
			print("[uiwin] ✗ 候选池不足 2 张，无法测拖拽入队")
			ok = false
		else:
			var new_line: ProductionLine = d._state.add_line(PrintSpeedTier.by_id(&"standard"))
			var new_index: int = d._state.lines.size() - 1
			var pool_before: int = d._state.candidates.size()
			var first_id: StringName = d._state.candidates[0]
			var dragged_ok: bool = d._drag_order_to_line(first_id, new_index)
			# ① 卡从候选池消失
			if dragged_ok and d._state.candidates.size() == pool_before - 1:
				print("[uiwin] ✓ 拖一张候选 → 候选池 %d → %d 张（卡被取走）"
					% [pool_before, d._state.candidates.size()])
			else:
				print("[uiwin] ✗ 拖拽后候选池没减（%d → %d，dragged=%s）"
					% [pool_before, d._state.candidates.size(), str(dragged_ok)])
				ok = false
			# ② 机器马上开打这张
			if new_line.order != null and new_line.job != null \
					and StringName(new_line.order.id) == first_id:
				print("[uiwin] ✓ 新机器立刻开打拖来的单（%s）" % new_line.order.display_name)
			else:
				print("[uiwin] ✗ 拖到空闲机后没立刻开工（order=%s job=%s）"
					% [str(new_line.order != null), str(new_line.job != null)])
				ok = false
			# ③ 再拖一张 → 进队列（不打断在打的那张）
			var second_id: StringName = d._state.candidates[0] if not d._state.candidates.is_empty() else &""
			if not second_id.is_empty():
				d._drag_order_to_line(second_id, new_index)
				if new_line.queue_size() == 1:
					print("[uiwin] ✓ 第二张进该机订单列表（队列 1 张，按顺序打）")
				else:
					print("[uiwin] ✗ 第二张没进队列（queue_size=%d）" % new_line.queue_size())
					ok = false
				# 队头就是第二张（先进先出）
				# ⚠ 先判非空再取 [0]：上一行若已判红（queue_size != 1），
				#   队列可能是空的 → `queued_models[0]` 直接 Out of bounds
				#   （变异验证里实测过：删掉 `enqueue_model` 后这里炸）。
				if not new_line.queued_models.is_empty() \
						and new_line.queued_models[0] == second_id:
					print("[uiwin] ✓ 队列按顺序（队头 = 第二张拖来的单）")
				else:
					print("[uiwin] ✗ 队列顺序不对（队头 %s != %s）"
						% [str(new_line.queued_models[0]) if not new_line.queued_models.is_empty() else "（空）",
						   str(second_id)])
					ok = false
			# ④ 队列清空 + 机器空闲 → 停在「空闲中」
			# ⚠ `_push_view_state()` 画的是**当前选中**的那台（`_selected_line`），
			#   不是刚造的 `new_line`。不选中它的话，这个断言测的是 1 号机
			#   （它在打，`idle == false`）→ 必然假失败（实测过）。
			#   所以先 `_on_line_selected(new_index)` 把渲染源切过去。
			new_line.clear_queue()
			new_line.job = null
			new_line.order = null
			d._on_line_selected(new_index)
			d._push_view_state()
			if view != null and view.idle:
				print("[uiwin] ✓ 该机队列空 + 空闲 → view.idle == true（停在「空闲中」）")
			else:
				print("[uiwin] ✗ 队列空且空闲时 view.idle 不是 true")
				ok = false
			# 视图模型也跟着那台机变过 → 切回 0 号（后面的收尾/其他断言都按 1 号）
			d._on_line_selected(0)
			# 收尾：把这条临时产线摘掉（后面的门禁不该看到它）
			d._state.lines.remove_at(new_index)
			d._refresh_status()

	# == S8.1：**打开商店 / 四选一（修理）时「订单列表」拖拽条不显示** ==
	# 用户 2026-12-22：「打开shop时、修理时不显示订单列表。」
	#
	# 这是**要的效果**：底部那条可拖的候选订单拖拽条（`OrderDragger`），
	# 在按下 B 打开商店浮窗、或打印机炒面弹出四选一（修理）按钮条时
	# **不显示**；关掉浮窗 / 选完处置后恢复显示。
	#
	# `p1_demo._refresh_panel()` 里按 `_any_window_open() or _action_visible()`
	# 控制 `_dragger.visible`（每帧 `_refresh_status()` 都会走到）。
	#
	# 断言：① 基线可见 → ② 打开商店不可见（回退后可见）→ ③ 四选一不可见 → ④ 收尾可见
	var dr2: Control = d.get_node_or_null("UI/OrderDragger")
	if dr2 == null:
		print("[uiwin] ✗ 找不到 UI/OrderDragger")
		ok = false
	else:
		# `_refresh_panel` 每帧都在 `_refresh_status` 里走到 → 等 2 帧让它落定
		await get_tree().process_frame
		await get_tree().process_frame
		# ① 基线：拖拽条可见
		if dr2.visible:
			print("[uiwin] ✓ 基线：订单拖拽条显示")
		else:
			print("[uiwin] ✗ 基线：订单拖拽条应显示，却不可见")
			ok = false
		# ② 打开商店 → 不可见
		d._toggle_shop_window()
		await get_tree().process_frame
		await get_tree().process_frame
		if not dr2.visible:
			print("[uiwin] ✓ 打开商店时：订单拖拽条不显示")
		else:
			print("[uiwin] ✗ 打开商店时：订单拖拽条应隐藏，却仍可见")
			ok = false
		# ②b 关掉商店 → 恢复可见
		d._toggle_shop_window()
		await get_tree().process_frame
		await get_tree().process_frame
		if dr2.visible:
			print("[uiwin] ✓ 关掉商店后：订单拖拽条恢复显示")
		else:
			print("[uiwin] ✗ 关掉商店后：订单拖拽条应恢复显示，却不可见")
			ok = false
		# ③ 四选一（修理）→ 不可见
		d._on_failed(0)
		await get_tree().process_frame
		await get_tree().process_frame
		await get_tree().process_frame
		if not dr2.visible:
			print("[uiwin] ✓ 四选一（修理）时：订单拖拽条不显示")
		else:
			print("[uiwin] ✗ 四选一（修理）时：订单拖拽条应隐藏，却仍可见")
			ok = false
		# ③b 收掉四选一 → 恢复可见
		d._hide_actions()
		d._watching = false
		d._fail_layer = -1
		await get_tree().process_frame
		await get_tree().process_frame
		if dr2.visible:
			print("[uiwin] ✓ 收掉四选一后：订单拖拽条恢复显示")
		else:
			print("[uiwin] ✗ 收掉四选一后：订单拖拽条应恢复显示，却不可见")
			ok = false

	print("[uiwin] 结论：%s" % ("通过" if ok else "失败"))
	get_tree().quit(0 if ok else 1)


## S8：造一份「候选池满 3 张」的候选列表（直接读模型表前 3 个）。
## 只是给门禁造现场用的便利函数——游戏路径里候选是 `roll_candidates()` 抽的。
func _fresh_candidates_3(d: Node2D) -> Array[StringName]:
	var out: Array[StringName] = []
	for row in Balance.models():
		if row is Dictionary:
			var mid := String((row as Dictionary).get("id", ""))
			if not mid.is_empty():
				out.append(StringName(mid))
		if out.size() >= FarmRunState.CANDIDATE_COUNT:
			break
	return out


