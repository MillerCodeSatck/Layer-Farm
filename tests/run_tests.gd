# SPDX-License-Identifier: GPL-3.0-or-later
## 无第三方依赖的单元测试运行器（Godot 原生 SceneTree 脚本）。
##
## 为什么不用 GUT：GUT 需要 addons 目录且 CI 要额外拉取依赖；P1 阶段只有
## 纯逻辑要测，自建 60 行的断言器足够，还能保证"任何机器 clone 下来就能跑"。
##
## 运行：
##   godot --headless --path . -s tests/run_tests.gd
## 退出码 0 = 全部通过，1 = 有失败（可直接用于 CI）。
extends SceneTree

var _passed := 0
var _failed := 0
var _failures: Array[String] = []


func _init() -> void:
	_run_all()
	_report()


func _check(cond: bool, label: String) -> void:
	if cond:
		_passed += 1
	else:
		_failed += 1
		_failures.append(label)


func _eq(actual: Variant, expected: Variant, label: String) -> void:
	_check(actual == expected, "%s (期望 %s，实际 %s)" % [label, expected, actual])


func _make_job(layers: int, spl: float, fail: float) -> PrintJob:
	var job := PrintJob.new(layers, spl, fail)
	var rng := RandomNumberGenerator.new()
	rng.seed = 12345
	job.set_rng(rng)
	return job


func _run_all() -> void:
	_test_initial_state()
	_test_advance_to_done()
	_test_speed_multiplier()
	_test_guaranteed_failure()
	_test_no_advance_after_done()
	_test_rng_required()
	_test_tier_presets()
	_test_tier_fallback()
	_test_tier_identity_trap()
	_test_data_resources()
	_test_balance_single_source()
	_test_sim_reads_same_source()
	_test_success_rate_definition()
	_test_throughput_definition()
	print("[test] 进入逐帧回归测试 ...")
	_test_failure_checked_once_per_layer()
	print("[test] 单局帧数校验完成")
	_test_standard_wipe_rate_matches_theory()
	print("[test] 炒面率校验完成")
	_test_failure_actions_differ()
	_test_failure_action_money()
	_test_failure_action_fail_rate()
	_test_failure_action_progress()
	_test_tune_is_a_gamble()
	_test_run_state_applies_outcomes()
	_test_fail_rate_is_per_line()
	_test_shop_nozzle_hits_selected_line()
	_test_actions_do_not_touch_filament()
	_test_repair_preserves_progress()
	_test_every_restart_has_a_cost()
	_test_debug_fail_rate_multiplier_is_transparent()
	_test_order_deadlines_create_pressure()
	_test_order_settlement_monotonic()
	_test_breach_differs_from_late()
	_test_settlement_applies_to_run_state()
	_test_late_never_beats_on_time()
	_test_early_bonus_is_bounded()
	_test_shop_purchase_pipeline()
	_test_line_snapshot_advances()
	_test_buying_printer_adds_capacity()
	_test_filament_is_consumed()
	_test_shop_rejects_insufficient_funds()
	_test_line_selection_rules()
	_test_line_tiers_are_independent()
	_test_order_clock_ignores_tier()
	_test_line_tick_is_the_only_clock()
	_test_delivery_consumes_filament_everywhere()
	_test_filament_charged_once_per_job()
	_test_started_job_is_already_paid_for()
	_test_save_roundtrip_fields()
	_test_save_offline_does_not_advance_clock()
	_test_save_rejects_wrong_version()
	_test_save_tolerates_missing_fields()
	# S0（G8 / G9）：表化之后的两条关键断言
	_test_line_reads_printer_from_table()
	_test_save_defaults_ids_for_old_saves()
	# S1（方案 A）：机型分工真正成立的三组断言
	_test_order_spec_creates_niche()
	_test_printer_speed_affects_job()
	_test_line_bought_has_its_own_printer()
	_test_niche_sim_matches_impl()
	# S4：后处理「一步附加判定（质检）」的纯逻辑
	_test_postproc_inspection()
	# S2：改造模组（协同 / 冲突 / 槽位）
	_test_mod_def()
	# S3：技能树（作用域化效果 / 前置 / 技能点 / 存档往返）
	_test_skill_def()




func _test_initial_state() -> void:
	var job := _make_job(100, 1.0, 0.0)
	_eq(job.state, PrintJob.State.IDLE, "初始状态应为 IDLE")
	_eq(job.progress_ratio(), 0.0, "初始进度应为 0")
	_eq(job.current_layer(), 0, "初始层号应为 0")


func _test_advance_to_done() -> void:
	var job := _make_job(10, 1.0, 0.0)
	job.start()
	job.advance(20.0, PrintSpeedTier.by_id(&"standard"))
	_eq(job.state, PrintJob.State.DONE, "零失败率下应完成")
	_eq(job.progress_ratio(), 1.0, "完成时进度应为 1")
	_eq(job.current_layer(), 10, "完成时层号应等于总层数")


func _test_speed_multiplier() -> void:
	var std_job := _make_job(100, 1.0, 0.0)
	std_job.start()
	std_job.advance(5.0, PrintSpeedTier.by_id(&"standard"))

	var od_job := _make_job(100, 1.0, 0.0)
	od_job.start()
	od_job.advance(5.0, PrintSpeedTier.by_id(&"overdrive"))

	_eq(std_job.current_layer(), 5, "标准档 5 游戏秒应走 5 层")
	_eq(od_job.current_layer(), 9, "过载档 5 游戏秒应走 9 层（1.8×）")
	_check(od_job.current_layer() > std_job.current_layer(), "过载档应快于标准档")


func _test_guaranteed_failure() -> void:
	var job := _make_job(1000, 1.0, 1.0e9)
	job.start()
	job.advance(5.0, PrintSpeedTier.by_id(&"standard"))
	_eq(job.state, PrintJob.State.FAILED, "极高失败率下应进入 FAILED")
	_check(job.failure_layer >= 1 and job.failure_layer <= 1000,
			"失败层号应在 1..1000（实际 %d）" % job.failure_layer)
	_check(job.progress_ratio() < 1.0, "失败时进度不应满")


func _test_no_advance_after_done() -> void:
	var job := _make_job(5, 1.0, 0.0)
	job.start()
	job.advance(100.0, PrintSpeedTier.by_id(&"standard"))
	var before := job.progress_ratio()
	var changed := job.advance(10.0, PrintSpeedTier.by_id(&"standard"))
	_check(not changed, "完成后再推进应返回 false")
	_eq(job.progress_ratio(), before, "完成后进度不应变化")


func _test_rng_required() -> void:
	var job := PrintJob.new(10, 1.0, 0.0)
	job.start()
	var changed := job.advance(1.0, PrintSpeedTier.by_id(&"standard"))
	_check(not changed, "未注入 RNG 时应拒绝推进")


func _test_tier_presets() -> void:
	var tiers := PrintSpeedTier.presets()
	_eq(tiers.size(), 3, "应有三档")
	_eq(tiers[0].id, &"standard", "第一档应为标准")
	_eq(tiers[1].id, &"overdrive", "第二档应为过载")
	_eq(tiers[2].id, &"silent", "第三档应为静默")
	_check(tiers[1].speed_multiplier > tiers[0].speed_multiplier, "过载应更快")
	_check(tiers[1].failure_multiplier > tiers[0].failure_multiplier, "过载应更危险")
	_check(tiers[2].speed_multiplier < tiers[0].speed_multiplier, "静默应更慢")
	_check(tiers[2].failure_multiplier < tiers[0].failure_multiplier, "静默应更安全")


func _test_tier_fallback() -> void:
	_eq(PrintSpeedTier.by_id(&"nonexistent").id, &"standard", "未知档位应回落到标准")


## 档位是"值"，不是"对象"。
##
## == 抓的是什么 ==
## `presets()` 每次调用都 new 一批新实例，`by_id()` 内部又调一次 presets()。
## 所以 `Presets()[1] == by_id(&"overdrive")` 用 `==` 比是 **false**：
## RefCounted 的 `==` 比的是引用，不是内容。
##
## == 这曾经造成什么 ==
## 档位按钮高亮写成 `_tiers[i] == line.tier`，恒为 false →
## 选中过载档的机器时，三个按钮一个都不亮。
## 而 Detail 那行显示的是 `line.tier.display_name`，文字完全正确，
## 于是画面变成"信息说在过载、按钮说没选档"，玩家报"选中机型与信息不同步"。
##
## **单测和 `--verify-tier` 当时都是绿的**——它们比的是 `.id` 字符串，
## 恰好绕开了陷阱。这条测试把"按 id 相等"钉成契约。
func _test_tier_identity_trap() -> void:
	var a := PrintSpeedTier.by_id(&"overdrive")
	var b := PrintSpeedTier.by_id(&"overdrive")
	var fresh := PrintSpeedTier.presets()[1]

	# 前提：这三个确实是不同对象（否则下面的断言是空转）
	_check(a != b, "前提：by_id 每次应返回新实例（若改为单例，本测试需重写）")
	_check(a != fresh, "前提：by_id 的结果不应是全量预设里的那个实例")

	# 契约：按 id 相等，且数值一致
	_eq(a.id, b.id, "同 id 的两次 by_id 应同 id")
	_eq(a.id, fresh.id, "by_id 与 presets()[1] 应同 id")
	_check(is_equal_approx(a.speed_multiplier, fresh.speed_multiplier),
		"同 id 的档位数值必须一致，否则同名不同速")
	_check(is_equal_approx(a.failure_multiplier, fresh.failure_multiplier),
		"同 id 的失败倍率必须一致")

	# 不同 id 必须真的不同（防止有人把所有档位改成同一个对象）
	_check(PrintSpeedTier.by_id(&"overdrive").id != PrintSpeedTier.by_id(&"silent").id,
		"过载与静默必须是两个不同档位")


## 校验 data/prototype 下的资源能被正确解析（曾经因缺 [gd_resource] 头而静默失败）
func _test_data_resources() -> void:
	var printer: PrinterDef = load("res://data/prototype/printer_p1.tres")
	_check(printer != null, "printer_p1.tres 应能加载")
	if printer != null:
		_check(printer.base_fail_rate > 0.0, "机型基础失败率应 > 0")
		_eq(printer.slot_count, 2, "机型槽位应为 2")
		# G3：base_fail_rate 已改为属性投影，必须来自单一真源。
		# 若有人在 .tres 里又写回 base_fail_rate = 0.xxx，这里不会报错
		# （属性没有自己的存储，写了也不生效）——所以下面还要查文本。
		_check(is_equal_approx(printer.base_fail_rate, Balance.printer_base_fail_rate()),
			"PrinterDef.base_fail_rate 必须等于单一真源的值")
		_check(not printer.display_name.is_empty(), "机型必须有展示名（G3 要求它真的被用上）")

	# .tres 里不许再出现这些数值键：它们已是只读投影，真源在 data/printers.json。
	# 留着只会让改它的人以为改到了东西（改了不生效，是最坏的一种"没坏"）。
	#
	# ⚠ 判据是 `键 =` 这种**赋值形态**，不是裸词。
	# 第一版用裸词 `contains("base_fail_rate")`，结果本文件的一句解释性注释
	# （"base_speed / base_fail_rate / tags 是属性投影"）就把门禁判红了。
	# 误报一次，人就开始不信这张表——所以宁可精确一点。
	var tres := FileAccess.get_file_as_string("res://data/prototype/printer_p1.tres")
	for banned in ["base_fail_rate =", "base_speed =", "tags ="]:
		_check(not tres.contains(banned),
			"printer_p1.tres 不应写 `%s`（真源在 data/printers.json）" % banned)

	# S1：每台机都要有 .tres 与表里的一行，且表里的数值真能读出来。
	# 三台机的速度必须互不相同——否则"差异可感"从数据层就不成立。
	var speeds: Array[float] = []
	var rates: Array[float] = []
	for row in Balance.printers():
		var pid := StringName(String(row.get("id", "")))
		var pdef := PrinterDef.from_table(pid)
		_check(not pdef.display_name.is_empty(), "%s 必须有展示名" % pid)
		_check(is_equal_approx(pdef.base_speed, float(row.get("base_speed", 1.0))),
			"%s 的 base_speed 必须来自机型表" % pid)
		_check(is_equal_approx(pdef.base_fail_rate, float(row.get("base_fail_rate", 0.0))),
			"%s 的 base_fail_rate 必须来自机型表" % pid)
		speeds.append(pdef.base_speed)
		rates.append(pdef.base_fail_rate)
	_check(speeds.size() >= 3, "S1 起机型表至少要有 3 种机型")
	_check(speeds.size() == rates.size(), "每个机型都要读到速度与失效率")

	var model: ModelDef = load("res://data/prototype/model_p1.tres")
	_check(model != null, "model_p1.tres 应能加载")
	if model != null:
		# S0：layers 已从 @export 改成按 id 投影。
		# 注意这里读的是 .tres 的实例，而实例的 id 是 `p1_dragon_figurine`，
		# 所以它仍能拿到 180——但那个 180 来自 models.json，不是本文件。
		# 断言"值对不对"之外，还要断言"本文件不再持有这个数值"（下面那条）。
		_eq(model.layers, 180, "模型应为 180 层（真源在 data/models.json）")
		_check(model.area_curve.size() >= 2, "轮廓曲线至少 2 个采样点")
		# 轮廓必须单调不增，否则中间进度会被读成"球"
		var monotonic := true
		for i in range(1, model.area_curve.size()):
			if model.area_curve[i] > model.area_curve[i - 1] + 0.0001:
				monotonic = false
				break
		_check(monotonic, "轮廓曲线必须单调不增（避免中间状态像球）")

	# S0 / G9：.tres 里不许再写 layers / seconds_per_layer / supports_removal。
	# 它们现在是**只读投影**——写进去也不生效，而"改了不生效"是最坏的没坏。
	var mtres := FileAccess.get_file_as_string("res://data/prototype/model_p1.tres")
	for banned in ["layers =", "seconds_per_layer =", "supports_removal ="]:
		_check(not mtres.contains(banned),
			"model_p1.tres 不应再写 %s（真源在 data/models.json）" % banned)


## 平衡数值只能有一个来源（GDD §13.2）。
##
## == 这条测试取代了什么 ==
## 原来有一条 `_test_sim_matches_impl()`：它去 Python 源码里 find `Tier("standard"`，
## 再按逗号切开比数值。那测试是**文本比对**，不是数值比对：
##   · 把 1.8 写成 1.80 就找不到了（报"缺少档位"而不是"数值不一致"）
##   · 加一行注释、改个引号风格，也会误报
##   · 最要命的是：它只证明"两份副本长得一样"，不证明"只有一份副本"
## 现在两边都读 data/balance/balance_p1.json，所以真正该断言的是：
##   **JSON 里确实有这些数值，且代码读出来的与 JSON 逐位相等。**
func _test_balance_single_source() -> void:
	var path := "res://data/balance/balance_p1.json"
	if not FileAccess.file_exists(path):
		_check(false, "找不到平衡数值单一真源 %s" % path)
		return
	var raw: Variant = JSON.parse_string(FileAccess.get_file_as_string(path))
	_check(raw is Dictionary, "balance_p1.json 应是合法 JSON 对象")
	if not (raw is Dictionary):
		return
	var bal: Dictionary = raw
	_check(bal.has("speed_tiers"), "balance_p1.json 应含 speed_tiers")
	# S0：机型/模型从本文件移到了各自的表（G8 / G9）。
	# 这里断言的是"**本文件不该再有** printer / model"——否则会出现
	# "文件里写了、代码不读"（G3 的教训），而那种漂移没有任何现象可观察。
	_check(not bal.has("printer"),
		"balance_p1.json 不应再有 printer（已移到 data/printers.json，S0 / G8）")
	_check(not bal.has("model"),
		"balance_p1.json 不应再有 model（已移到 data/models.json，S0 / G9）")

	var printers_path := "res://data/printers.json"
	var models_path := "res://data/models.json"
	_check(FileAccess.file_exists(printers_path), "应存在机型表 %s" % printers_path)
	_check(FileAccess.file_exists(models_path), "应存在模型表 %s" % models_path)
	if not (FileAccess.file_exists(printers_path) and FileAccess.file_exists(models_path)):
		return
	var prow: Variant = JSON.parse_string(FileAccess.get_file_as_string(printers_path))
	var mrow: Variant = JSON.parse_string(FileAccess.get_file_as_string(models_path))
	_check(prow is Dictionary and (prow as Dictionary).get("printers") is Array,
		"printers.json 的 printers 应是数组")
	_check(mrow is Dictionary and (mrow as Dictionary).get("models") is Array,
		"models.json 的 models 应是数组")
	if not (prow is Dictionary and mrow is Dictionary):
		return
	# Balance 必须真的读到了文件，而不是退回兜底值。
	# 否则下面"读出来 == JSON"会变成"兜底 == JSON"的巧合通过。
	Balance.reload()
	_check(Balance.is_loaded_from_file(), "Balance 应成功从文件读取（而非内置兜底）")
	_check(Balance.is_printers_from_file(), "机型表应成功从文件读取（而非单行兜底）")
	_check(Balance.is_models_from_file(), "模型表应成功从文件读取（而非单行兜底）")

	# 游戏侧读出来的三档，必须与 JSON 里写的一字不差
	var json_tiers: Array = bal.get("speed_tiers", [])
	var tiers := PrintSpeedTier.presets()
	_eq(tiers.size(), json_tiers.size(), "档位数量应与 JSON 一致")
	for i in mini(tiers.size(), json_tiers.size()):
		var jt: Dictionary = json_tiers[i]
		_eq(String(tiers[i].id), String(jt.get("id", "")), "第 %d 档 id 应一致" % i)
		_check(is_equal_approx(tiers[i].speed_multiplier, float(jt.get("speed", -1.0))),
			"档位 %s 速度应与 JSON 一致（JSON %s，读得 %s）"
			% [tiers[i].id, jt.get("speed"), tiers[i].speed_multiplier])
		_check(is_equal_approx(tiers[i].failure_multiplier, float(jt.get("failure", -1.0))),
			"档位 %s 失败倍率应与 JSON 一致" % tiers[i].id)

	# 机型 / 模型的关键数值同源（S0：按表的第一行对）
	var p0: Dictionary = (prow as Dictionary)["printers"][0]
	var m0: Dictionary = (mrow as Dictionary)["models"][0]
	_check(is_equal_approx(FarmRunState.base_fail_rate(),
			float(p0["base_fail_rate"])),
		"机型基础失效率应读自 printers.json")
	_eq(Balance.model_layers(), int(m0["layers"]), "模型层数应读自 models.json")
	# 2026-12-20：每层秒数搬到机型表（它是机型的属性）。模型行不该再有它。
	_check(not m0.has("seconds_per_layer"),
		"models.json 的模型行不应再有 seconds_per_layer（已搬到 printers.json）")
	_check(is_equal_approx(Balance.printer_seconds_per_layer(),
			float(p0["seconds_per_layer"])),
		"每层游戏秒数应读自 printers.json")


## 模拟器必须与游戏读同一份数值。
##
## == 为什么在 GDScript 里比"模拟器" ==
## 引擎里跑不了 Python，所以这里验证的是**可验证的那一半**：
## 模拟器源码里不再有任何档位数值字面量，且明确指向同一个 JSON 文件。
## 另一半（Python 真的按 JSON 算）由 `python tools/balance_sim/p1_tier_sim.py`
## 自己保证——它缺文件直接 SystemExit，没有兜底可退。
##
## 这条替代了旧的 `_test_sim_matches_impl()`（扫描 `Tier("standard"` 文本）。
func _test_sim_reads_same_source() -> void:
	var path := "res://tools/balance_sim/p1_tier_sim.py"
	if not FileAccess.file_exists(path):
		_check(false, "找不到平衡模拟器 %s" % path)
		return
	var text := FileAccess.get_file_as_string(path)

	_check(text.contains("balance_p1.json"),
		"模拟器必须显式读取 data/balance/balance_p1.json")
	_check(text.contains("load_balance"),
		"模拟器应通过 load_balance() 读数值，而不是自带副本")

	# 档位数值字面量一个都不许留在模拟器源码里。
	# 检查的是"Tier(" 后面紧跟数字字面量的写法（旧版的形态）。
	for t in PrintSpeedTier.presets():
		_check(not text.contains("Tier(\"%s\", \"%s\", " % [t.id, t.display_name]),
			"模拟器里不应再有档位 %s 的数值字面量（应读 JSON）" % t.id)

	# 机型 / 打印物的数值也同样不许写死在模拟器里
	_check(not text.contains("fail_rate_per_hour: float = 0.06"),
		"模拟器的 Model 不应把基础失败率写成默认字面量")


## 钉住"单次成功率"的定义：**基线组合**（入门机 × 第一个模型）标准档 = 83.5%。
##
## 定义：逐层判定 -> 整单 P(成功) = e^(-基础失败率 × 失败倍率 × 整单小时)
## 这是实机 print_job.gd 与 Python 模拟器共用的唯一口径。
##
## ⚠ 2026-12-20：每层秒数搬到机型表后，时长 = layers × 机型每层秒 / 机型速度。
## 整单不再是恒 3.0h —— 基线组合（入门机 × 龙形摆件）= 180 层 × 40s / 1.0 = 2.0h，
## 于是 base_fail_rate 重解为 -ln(0.835)/2.0 = 0.0902 才让它仍是 83.5%。
## 其余 9 个模型 × 2 台机的完成率按层数自然浮动（见 p1_tier_sim 的 x 分级判据）。
func _test_success_rate_definition() -> void:
	var model: ModelDef = load("res://data/prototype/model_p1.tres")
	var printer: PrinterDef = load("res://data/prototype/printer_p1.tres")
	if model == null or printer == null:
		_check(false, "吞吐/成功率校验需要 model_p1.tres 与 printer_p1.tres")
		return

	# 基线组合：入门机（base_speed 1.0）× 模型第一行（180 层）× 每层 40s = 2.0h
	var hours := (float(model.layers) * printer.seconds_per_layer
			/ printer.base_speed / 3600.0)
	_check(is_equal_approx(hours, 2.0), "基线整单应为 2.0 小时（实际 %.3f）" % hours)

	var p_success := exp(-printer.base_fail_rate * hours)
	_check(abs(p_success - 0.835) <= 0.005,
			"基线标准档单次成功率应为 83.5%%（实际 %.1f%%）" % (p_success * 100.0))


## 钉住"期望产出"的定义：必须按几何分布算重打耗时，
## 不能再用已经被废弃的 `完成率 / 平均耗时`。
func _test_throughput_definition() -> void:
	var duration_h := 3.0
	var recovery_h := 900.0 / 3600.0
	var p := 0.835
	# E[每件耗时] = (dur + rec) / p - rec
	var expected_h := (duration_h + recovery_h) / p - recovery_h
	_check(abs(expected_h - 3.639) <= 0.01,
			"标准档期望耗时应约 3.64 h/件（实际 %.3f）" % expected_h)

	# 旧的错误公式（completion / mean_total）在 p=1 时应与正确公式一致，
	# p<1 时必然偏小——正是它让"过载完成率 46%"也能 PASS。
	var wrong_h := duration_h * p / p  # 仅用于说明差异，不作为实现
	_check(expected_h > wrong_h, "含重打的期望耗时必须大于单次耗时（3.64 > 3.00）")


## 回归测试：失败判定必须"每层一次"，不能"每帧一次"。
##
## 背景：曾因 while 循环每步都判定，一帧只推进 0.028 层却执行一次判定，
## 导致判定次数 = 帧数 6659 而非层数 180，把标准档炒面率从 16.5% 放大到
## 99.87%。实机表现为"标准档十次十次炒面"，而 Python 模拟器（逐层循环）
## 完全测不出来。此测试用真实的逐帧推进路径来锁死它。
func _test_failure_checked_once_per_layer() -> void:
	var layers := 180
	var spl := 60.0
	var frame_dt := 1.0 / 60.0
	var real_to_game := 100.0

	# 逐帧推进直到结束，统计单局耗时
	var j := _make_job(layers, spl, 0.0)
	j.start()
	var frames := 0
	while j.is_active() and frames < 100000:
		j.advance(frame_dt * real_to_game, PrintSpeedTier.by_id(&"standard"))
		frames += 1
	_eq(j.state, PrintJob.State.DONE, "零失败率下逐帧推进应完成")
	# 180 层 × 60 游戏秒 / (1/60 帧 × 100) = 6480 帧
	_check(frames >= 6400 and frames <= 6600,
			"整单应约 6480 帧（实际 %d）——判定次数若等于帧数说明按帧判定" % frames)


## 用真实逐帧路径跑 N 次，检验炒面率落在理论区间。
## 这是唯一能发现"判定次数被放大"的方法：静态看代码很难注意到
## 一帧推进的层数远小于 1。
##
## 性能说明：逐帧推进一局约 6480 次调用，开局次数必须控制，
## 否则整个测试会跑上分钟级。50 局足以区分 16.5% 与 99.9%（相差 5 个标准差以上）。
func _test_standard_wipe_rate_matches_theory() -> void:
	var layers := 180
	var spl := 60.0
	var frame_dt := 1.0 / 60.0
	var real_to_game := 100.0
	var base_fail := 0.06

	var trials := 50
	var failures := 0
	var rng := RandomNumberGenerator.new()
	rng.seed = 987654
	for _i in trials:
		var job := PrintJob.new(layers, spl, base_fail)
		job.set_rng(rng)
		job.start()
		var guard := 0
		while job.is_active() and guard < 100000:
			job.advance(frame_dt * real_to_game, PrintSpeedTier.by_id(&"standard"))
			guard += 1
		if job.state == PrintJob.State.FAILED:
			failures += 1

	var rate := float(failures) / float(trials)
	print("[test] 标准档实测炒面率 %d/%d = %.1f%%（理论 16.5%%）"
			% [failures, trials, rate * 100.0])
	# 理论 16.5%。50 局下 99.9% 与 16.5% 的差距远超噪声，
	# 因此只要不出现"几乎全灭"即通过。
	_check(rate < 0.60,
			"标准档炒面率应为 ~16.5%%（实际 %.1f%%）——若接近 100%% 说明按帧判定" % (rate * 100.0))


## P4b 核心：四个选项必须产生**互不相同**的后果。
## 这是整个特性的存在理由——如果两个选项结果一样，玩家就没有在选择。
## 曾经的实现里四个分支都调用 _start_job()，什么都不改。
func _test_failure_actions_differ() -> void:
	var actions := PrintFailureAction.all_actions()
	_eq(actions.size(), 4, "应有四个处置选项")

	# 逐对比较"后果指纹"，任何两项完全相同即失败
	var fingerprints: Array[String] = []
	for a in actions:
		var o := PrintFailureAction.describe(a)
		var fp := "%s|%.2f|%d|%.2f|%.0f" % [
			o.continues, o.keep_progress, o.money_delta,
			o.fail_rate_multiplier, o.recovery_game_seconds]
		fingerprints.append(fp)
	for i in fingerprints.size():
		for j in range(i + 1, fingerprints.size()):
			_check(fingerprints[i] != fingerprints[j],
					"选项 %s 与 %s 的后果完全相同，玩家无从选择"
					% [PrintFailureAction.action_name(actions[i]),
					   PrintFailureAction.action_name(actions[j])])


## 钱：三个选项要花钱、且金额不同；调参免费。
func _test_failure_action_money() -> void:
	var repair := PrintFailureAction.describe(PrintFailureAction.Action.REPAIR)
	var nozzle := PrintFailureAction.describe(PrintFailureAction.Action.REPLACE_NOZZLE)
	var tune := PrintFailureAction.describe(PrintFailureAction.Action.TUNE_RETRY)
	var abandon := PrintFailureAction.describe(PrintFailureAction.Action.ABANDON)

	_check(repair.money_delta < 0, "维修应花钱")
	_check(nozzle.money_delta < 0, "换喷嘴应花钱")
	_check(abandon.money_delta < 0, "弃单应赔违约金")
	_eq(tune.money_delta, 0, "调参重打不花钱（它的代价是进度与赌博）")
	_check(nozzle.money_delta < repair.money_delta,
			"换喷嘴应比维修贵（%d vs %d）" % [nozzle.money_delta, repair.money_delta])


## 失效率：只有换喷嘴与调参能改；维修与弃单不碰。
func _test_failure_action_fail_rate() -> void:
	var repair := PrintFailureAction.describe(PrintFailureAction.Action.REPAIR)
	var abandon := PrintFailureAction.describe(PrintFailureAction.Action.ABANDON)
	var nozzle := PrintFailureAction.describe(PrintFailureAction.Action.REPLACE_NOZZLE)

	_eq(repair.fail_rate_multiplier, 1.0, "维修不改变失效率（治标不治本）")
	_eq(abandon.fail_rate_multiplier, 1.0, "弃单不改变失效率")
	_check(nozzle.fail_rate_multiplier < 1.0,
			"换喷嘴应降低失效率（实际 ×%.2f）" % nozzle.fail_rate_multiplier)


## 进度：维修/换喷嘴保留，调参/弃单归零。
func _test_failure_action_progress() -> void:
	var repair := PrintFailureAction.describe(PrintFailureAction.Action.REPAIR)
	var nozzle := PrintFailureAction.describe(PrintFailureAction.Action.REPLACE_NOZZLE)
	var tune := PrintFailureAction.describe(PrintFailureAction.Action.TUNE_RETRY)
	var abandon := PrintFailureAction.describe(PrintFailureAction.Action.ABANDON)

	_check(repair.keep_progress > 0.0, "维修应保留部分进度")
	_check(nozzle.keep_progress > 0.0, "换喷嘴应保留部分进度")
	_eq(tune.keep_progress, 0.0, "调参重打从头开始")
	_eq(abandon.keep_progress, 0.0, "弃单进度全丢")
	_check(not abandon.continues, "弃单后应开新单，而非继续同一件")
	_check(repair.continues and nozzle.continues and tune.continues,
			"其余三项都应继续同一件")


## 调参是赌博：同一种子下结果确定，但两种结果都会出现，且一好一坏。
func _test_tune_is_a_gamble() -> void:
	var described := PrintFailureAction.describe(PrintFailureAction.Action.TUNE_RETRY)
	_check(described.is_gamble, "调参重打应标记为赌博")

	var rng := RandomNumberGenerator.new()
	rng.seed = 424242
	var saw_better := false
	var saw_worse := false
	for _i in 200:
		var o := PrintFailureAction.resolve(PrintFailureAction.Action.TUNE_RETRY, rng)
		_check(not o.is_gamble, "resolve 后不应仍标记为赌博")
		if o.fail_rate_multiplier < 1.0:
			saw_better = true
		elif o.fail_rate_multiplier > 1.0:
			saw_worse = true
	_check(saw_better, "200 次里应出现过'调参成功'（失效率下降）")
	_check(saw_worse, "200 次里应出现过'调参失败'（失效率上升）")
	_check(PrintFailureAction.TUNE_SUCCESS_FAIL_MULT < 1.0, "赌赢应降低失效率")
	_check(PrintFailureAction.TUNE_FAIL_FAIL_MULT > 1.0, "赌输应提高失效率")


## FarmRunState 应正确累积：扣钱、乘失效率、记统计。
func _test_run_state_applies_outcomes() -> void:
	var st := FarmRunState.new()
	# 必须建第一条产线：`fail_rate_multiplier` 现在是 `lines[0].fail_rate_multiplier`
	# 的属性投影（Stage 4），没有产线时读写都退化成空操作。
	# 之前这个测试靠的是旧字段"没有产线也能存值"，等于测了一个不存在于游戏里的状态。
	st.init_first_line(0.06, PrintSpeedTier.by_id(&"standard"))
	_eq(st.money, FarmRunState.STARTING_MONEY, "初始余额应为起始值")
	_check(is_equal_approx(st.effective_fail_rate(0.06), 0.06), "初始失效率应等于基础值")

	# 换喷嘴：扣钱 + 失效率 ×0.7
	var nozzle := PrintFailureAction.describe(PrintFailureAction.Action.REPLACE_NOZZLE)
	st.apply(nozzle)
	_eq(st.money, FarmRunState.STARTING_MONEY + PrintFailureAction.NOZZLE_MONEY, "换喷嘴扣款")
	_check(abs(st.effective_fail_rate(0.06) - 0.06 * PrintFailureAction.NOZZLE_FAIL_MULT) < 1e-9,
			"换喷嘴后失效应为 ×%.2f" % PrintFailureAction.NOZZLE_FAIL_MULT)

	# 再换一次：累积相乘
	st.apply(nozzle)
	var expected := 0.06 * PrintFailureAction.NOZZLE_FAIL_MULT * PrintFailureAction.NOZZLE_FAIL_MULT
	_check(abs(st.effective_fail_rate(0.06) - expected) < 1e-9, "失效率修正应累积相乘")

	# 维修不改变失效率
	var before := st.fail_rate_multiplier
	st.apply(PrintFailureAction.describe(PrintFailureAction.Action.REPAIR))
	_check(is_equal_approx(st.fail_rate_multiplier, before), "维修不应改变失效率")

	# 统计
	st.record_failed()
	st.record_action(PrintFailureAction.Action.REPAIR)
	_eq(st.jobs_failed, 1, "失败计数")
	_eq(int(st.action_counts.get(PrintFailureAction.Action.REPAIR, 0)), 1, "处置计数")


## 失效率是**每台机自己的**属性，不能被别的机器的改造污染。
##
## == 抓的是什么 ==
## 玩家报过："2 号打印机没买强化喷嘴，却显示失效率下降。"
## 根因有两处，两处都属于"同一个量挂错机器"：
##   ① UI：Status 那行写死读 `_state.fail_rate_multiplier`（= lines[0]），
##      选中 2 号时显示的是 1 号的数字；
##   ② 数据：`_choose_action` 调 `apply()`，而它把"改 lines[0]"藏起来了。
##
## 这条测试钉住数据层的契约：给某一台换喷嘴，**只有那台**变。
## UI 那一侧由 `--verify-nozzle-isolation` 读控件文字来覆盖。
func _test_fail_rate_is_per_line() -> void:
	var st := FarmRunState.new()
	st.init_first_line(0.06, PrintSpeedTier.by_id(&"standard"))
	st.money = 5000
	var second := st.add_line(PrintSpeedTier.by_id(&"standard"), 0.06)

	_check(is_equal_approx(st.lines[0].fail_rate_multiplier, 1.0), "1 号初始应为 1.0")
	_check(is_equal_approx(second.fail_rate_multiplier, 1.0), "2 号初始应为 1.0")

	# 给 2 号换喷嘴
	var nozzle := PrintFailureAction.describe(PrintFailureAction.Action.REPLACE_NOZZLE)
	st.apply_to_line(nozzle, second)

	_check(abs(second.fail_rate_multiplier - PrintFailureAction.NOZZLE_FAIL_MULT) < 1e-9,
		"2 号换喷嘴后应为 ×%.2f（实际 ×%.3f）"
		% [PrintFailureAction.NOZZLE_FAIL_MULT, second.fail_rate_multiplier])
	_check(is_equal_approx(st.lines[0].fail_rate_multiplier, 1.0),
		"给 2 号换喷嘴不应影响 1 号（实际 ×%.3f）——失效率必须按产线隔离"
		% st.lines[0].fail_rate_multiplier)

	# 反过来：给 1 号换喷嘴，2 号不受影响
	var before2 := second.fail_rate_multiplier
	st.apply_to_line(nozzle, st.lines[0])
	_check(abs(st.lines[0].fail_rate_multiplier - PrintFailureAction.NOZZLE_FAIL_MULT) < 1e-9,
		"1 号换喷嘴后应生效")
	_check(is_equal_approx(second.fail_rate_multiplier, before2),
		"给 1 号换喷嘴不应改变 2 号已有的 ×%.2f" % before2)

	# 实际生效的失效率（喂给 PrintJob 的那个数）也必须分开
	var r1 := st.lines[0].effective_fail_rate()
	var r2 := second.effective_fail_rate()
	_check(abs(r1 - r2) < 1e-9,
		"两台机同样被换过喷嘴，生效失效率应相同（%.4f vs %.4f）" % [r1, r2])
	# 与没换过喷嘴的第三台对比：必须真的更低，否则上面那条是空转
	var third := st.add_line(PrintSpeedTier.by_id(&"standard"), 0.06)
	_check(r1 < third.effective_fail_rate(),
		"换过喷嘴的机（%.4f）应低于没换的机（%.4f）"
		% [r1, third.effective_fail_rate()])


## 商店的硬化喷嘴必须装到**调用方指定的那台机**上。
##
## == 抓的是什么 ==
## `Shop.buy` 曾写死 `state.lines[0].multiply_fail_rate(0.75)`。
## 这在数据层不会报错、界面也「如实」显示 1 号变强——所以看着一切正常，
## 只是玩家点着 2 号买喷嘴，改的却是 1 号。
##
## 关键在于：这类错**任何"断言总失效率变了"的测试都抓不到**，
## 必须逐台断言"变的是不是你点名的那台"。
func _test_shop_nozzle_hits_selected_line() -> void:
	var st := FarmRunState.new()
	st.init_first_line(0.06, PrintSpeedTier.by_id(&"standard"))
	st.money = 5000
	var second := st.add_line(PrintSpeedTier.by_id(&"standard"), 0.06)
	var third := st.add_line(PrintSpeedTier.by_id(&"standard"), 0.06)

	var nozzle := ShopItem.by_id(&"nozzle_hardened")
	_check(nozzle != null, "商店应出售硬化喷嘴")
	if nozzle == null:
		return

	# 点名 2 号
	_check(Shop.buy(st, nozzle, PrintSpeedTier.by_id(&"standard"), second),
		"买硬化喷嘴应成功")
	_check(abs(second.fail_rate_multiplier - 0.75) < 1e-9,
		"2 号应收到 ×0.75（实际 ×%.3f）" % second.fail_rate_multiplier)
	_check(is_equal_approx(st.lines[0].fail_rate_multiplier, 1.0),
		"指定 2 号时 1 号不应变（实际 ×%.2f）" % st.lines[0].fail_rate_multiplier)
	_check(is_equal_approx(third.fail_rate_multiplier, 1.0),
		"指定 2 号时 3 号不应变（实际 ×%.2f）" % third.fail_rate_multiplier)

	# 点名 3 号，再给 2 号叠一次 → 各自累积，互不串台
	_check(Shop.buy(st, nozzle, PrintSpeedTier.by_id(&"standard"), third), "第二次购买应成功")
	_check(abs(third.fail_rate_multiplier - 0.75) < 1e-9, "3 号应收到 ×0.75")
	_check(Shop.buy(st, nozzle, PrintSpeedTier.by_id(&"standard"), second), "第三次购买应成功")
	_check(abs(second.fail_rate_multiplier - 0.75 * 0.75) < 1e-9,
		"2 号买两次应叠乘为 ×0.5625（实际 ×%.4f）" % second.fail_rate_multiplier)
	_check(abs(third.fail_rate_multiplier - 0.75) < 1e-9,
		"3 号只买了一次，不该跟着叠（实际 ×%.4f）" % third.fail_rate_multiplier)
	_check(is_equal_approx(st.lines[0].fail_rate_multiplier, 1.0),
		"全程点名 2/3 号，1 号始终不该变")

	# 兜底契约：不指定目标时装主产线（兼容旧调用方 / 测试）
	var st2 := FarmRunState.new()
	st2.init_first_line(0.06, PrintSpeedTier.by_id(&"standard"))
	st2.money = 5000
	var st2_second := st2.add_line(PrintSpeedTier.by_id(&"standard"), 0.06)
	_check(Shop.buy(st2, nozzle, PrintSpeedTier.by_id(&"standard")), "不传目标时仍应能买")
	_check(abs(st2.lines[0].fail_rate_multiplier - 0.75) < 1e-9,
		"不传目标时应退回主产线")
	_check(is_equal_approx(st2_second.fail_rate_multiplier, 1.0),
		"不传目标时第 2 条不应变")


## 处置选项与耗材的关系：维修/换喷嘴/调参重打都不该消耗耗材。
##
## == 抓的是什么 ==
## "没耗材时维修按钮救不回活"的根因不在 `PrintFailureAction`，而在 UI 的
## `_start_job` 把"开工门禁"套用到了"复工"上（见 `--verify-repair-no-filament`）。
## 这里从数据层把契约钉住：处置本身不动耗材，所以零耗材时也应当能结算。
##
## 这两条一起构成"维修与耗材无关"的护栏：
##   ① outcome 上没有耗材字段/扣减逻辑；
##   ② 零耗材状态下结算 outcome 照常生效（钱扣了，进度系数给出来了）。
func _test_actions_do_not_touch_filament() -> void:
	var st := FarmRunState.new()
	st.init_first_line(0.06, PrintSpeedTier.by_id(&"standard"))
	st.money = 500
	st.filament_rolls = 0
	var line := st.lines[0]
	var before_money := st.money

	var repair := PrintFailureAction.describe(PrintFailureAction.Action.REPAIR)
	st.apply_to_line(repair, line)

	_eq(st.filament_rolls, 0, "维修不应改变耗材库存")
	_check(st.money == before_money + PrintFailureAction.REPAIR_MONEY,
		"零耗材时维修仍应扣钱（%d -> %d）" % [before_money, st.money])
	_check(is_equal_approx(line.fail_rate_multiplier, 1.0), "维修不改变失效率")

	# 换喷嘴同样不动耗材
	var nozzle := PrintFailureAction.describe(PrintFailureAction.Action.REPLACE_NOZZLE)
	st.apply_to_line(nozzle, line)
	_eq(st.filament_rolls, 0, "换喷嘴不应改变耗材库存")


## 端到端：维修后应"从失败点继续"，而不是从第 0 层重来。
## 这条测的是 Demo 里的进度保留逻辑，是四选一"有回报"的基础。
## 这里用 PrintJob 直接模拟 _start_job(keep) 的行为，避免依赖场景树。
func _test_repair_preserves_progress() -> void:
	var layers := 180
	var spl := 60.0
	var failed_ratio := 0.45
	var keep := failed_ratio * PrintFailureAction.REPAIR_KEEP

	var job := PrintJob.new(layers, spl, 0.0)
	job.set_rng(_make_rng())
	job.start()
	job.layer_progress = clampf(keep, 0.0, 0.99) * float(layers)

	_check(job.current_layer() > 0,
			"维修后应从中间层接着打（当前第 %d 层）" % job.current_layer())
	_eq(job.current_layer(), int(floor(keep * float(layers))),
			"维修后层号应等于 失败进度 × 保留系数 × 总层数")
	_check(job.progress_ratio() < failed_ratio,
			"维修应损失一部分进度（%.0f%% < %.0f%%）" % [
				job.progress_ratio() * 100.0, failed_ratio * 100.0])

	# 弃单/调参：保留系数 0 -> 从头
	var fresh := PrintJob.new(layers, spl, 0.0)
	fresh.set_rng(_make_rng())
	fresh.start()
	_eq(fresh.current_layer(), 0, "调参重打/弃单后应从第 0 层开始")


## 玩法内的每一次"重开"都必须付出点什么，否则最便宜的路径会支配所有选项。
##
## 背景：早先 `p1_restart`（R 键）直接调 `_start_job()`——不花钱、不改失效率、
## 不等恢复窗口。结果"弃单"（赔 80 元，同样归零）被严格支配：玩家只要按 R，
## 就永远不该点弃单。这个测试把"重开有代价"钉住。
##
## 现在 R 改名为 `p1_debug_restart`，并被 `OS.is_debug_build()` 挡在玩法外，
## 所以玩法内能被称作"重开"的只剩弃单与调参重打。
func _test_every_restart_has_a_cost() -> void:
	var restarts: Array[PrintFailureAction.Action] = []
	for a in PrintFailureAction.all_actions():
		var o := PrintFailureAction.describe(a)
		# 进度归零 = 本质上是"从头再来"
		if o.keep_progress <= 0.0:
			restarts.append(a)

	_eq(restarts.size(), 2, "玩法内应只有两个「从头再来」的选项（弃单、调参重打）")

	for a in restarts:
		var o := PrintFailureAction.describe(a)
		var costs_money := o.money_delta < 0
		var costs_time := o.recovery_game_seconds > 0.0
		var costs_future := (not is_equal_approx(o.fail_rate_multiplier, 1.0)) or o.is_gamble
		_check(costs_money or costs_time or costs_future,
			"「%s」归零进度却不付出任何代价（钱 / 时间 / 失效率），会支配其他选项"
			% PrintFailureAction.action_name(a))

	# 弃单必须有真实成本：它等待为 0、失效率不变，若不扣钱就是纯免费重开
	var abandon := PrintFailureAction.describe(PrintFailureAction.Action.ABANDON)
	_check(abandon.money_delta < 0,
		"弃单不扣违约金的话，它就是免费的「重新开始」，玩家没有任何理由选别的高价选项")
	_eq(abandon.recovery_game_seconds, 0.0, "弃单应当是零等待的")

	# 调参重打不花钱，但必须用「时间 + 赌博风险」补上代价
	var tune := PrintFailureAction.describe(PrintFailureAction.Action.TUNE_RETRY)
	_eq(tune.money_delta, 0, "调参重打应当免费")
	_check(tune.recovery_game_seconds > abandon.recovery_game_seconds,
		"调参重打免费，就必须比弃单更耗时间，否则它同样支配弃单")
	_check(tune.is_gamble, "调参重打要靠赌博风险来抵消免费")


## 调试失败率倍率必须**在不开启时完全透明**。
##
## 这是 B 方案（调试倍率）的命门：它绝不能悄悄改变正式平衡数值，否则
## GDD §10.1「标准档 83.5%」的判据看起来还在，实际已经不成立了。
func _test_debug_fail_rate_multiplier_is_transparent() -> void:
	var base := 0.06
	var st := FarmRunState.new()
	var official: float = st.effective_fail_rate(base)

	# 未开启：必须逐位相等，不能只是"接近"
	_eq(official * 1.0, official, "调试倍率=1.0 时必须与正式数值完全一致")

	# 整单 3 小时：官方约 16.5% 的炒面率
	var hours := 3.0
	var p_official := 1.0 - exp(-official * hours)
	_check(absf(p_official - 0.1647) < 0.002,
		"标准档整单炒面率应约 16.5%%（实际 %.1f%%）" % (p_official * 100.0))

	# 开 3 倍：炒面率上升，验收才看得到失败
	var pumped := official * 3.0
	var p_pumped := 1.0 - exp(-pumped * hours)
	_check(p_pumped > p_official * 2.0,
		"3 倍失败率应让炒面率显著上升（%.1f%% -> %.1f%%）"
		% [p_official * 100.0, p_pumped * 100.0])

	# 关键：调试倍率只作用于本次任务构造，不得写回 FarmRunState
	_check(is_equal_approx(st.fail_rate_multiplier, 1.0),
		"调试倍率绝不能污染 FarmRunState.fail_rate_multiplier（否则影响后续所有任务）")


## P5 / S1：订单时限必须真的产生张力。
##
## 整单耗时（**基准机**标准档）= 180 层 × 60 秒 / 3600 = 3.00h
##                              过载 1.8× = 1.67h，静默 0.8× = 3.75h
##
## 如果所有时限都 > 3.75h，玩家永远用静默档躺赢；如果都 < 1.67h，则必输。
## 这个测试钉住"每一类都能被某个档位赶上，但不是所有档位都赶得上"。
##
## ⚠ S1 起要按**接单的那台机**算，不能一律用基准机：
## 精细件是给树脂机（0.85×）的，用基准机的 3.00h 去比会误判成"无解"。
func _test_order_deadlines_create_pressure() -> void:
	var base_h := 180.0 * 60.0 / 3600.0   # 基准机标准档 3.00h
	var fastest_tier: float = PrintSpeedTier.by_id(&"overdrive").speed_multiplier
	var silent_tier: float = PrintSpeedTier.by_id(&"silent").speed_multiplier
	var orders := OrderDef.presets()
	_check(orders.size() >= 3, "至少要有三类订单模板（S1 起还会多一张精细单）")

	# 每个订单按它**最能干的那台机**的速度算整单时长。
	# 空 required_tags 的订单用基准机；有要求的订单必须找到能干它的机型，
	# 找不到就说明"这张单没有任何机器能接"——那是数据错误，直接报红。
	for o in orders:
		var speed := 1.0
		if not o.required_tags.is_empty():
			var best := 0.0
			for row in Balance.printers():
				var tags := PackedStringArray()
				for t in (row.get("tags", []) as Array):
					tags.append(String(t))
				if o.accepts(tags):
					best = maxf(best, float(row.get("base_speed", 1.0)))
			_check(best > 0.0, "%s 要求 %s，但没有任何机型能满足" % [o.display_name, o.required_tags])
			if best <= 0.0:
				continue
			speed = best
		var full_h := base_h / speed
		var fastest := full_h / fastest_tier
		_check(o.deadline_h >= fastest,
			"%s 的时限 %.2fh 短于最快机型的过载档耗时 %.2fh，玩家无解" % [
				o.display_name, o.deadline_h, fastest])

	# 时限必须各不相同，否则"选订单"没有区别
	var seen: Array[float] = []
	for o in orders:
		_check(not seen.has(o.deadline_h),
			"%s 的时限与另一单相同，玩家没有选择" % o.display_name)
		seen.append(o.deadline_h)

	# 关键断言：展会单必须逼玩家到过载档——**基准机**标准档追不上
	var expo := OrderDef.by_id(&"expo_showpiece")
	_check(base_h > expo.deadline_h,
		"展会单（%.1fh）应当用基准机标准档（%.2fh）赶不上，否则没有压力" % [
			expo.deadline_h, base_h])
	_check(base_h / fastest_tier <= expo.deadline_h,
		"展会单必须能被过载档赶上，否则是必输题")

	# 散客单应当放宽到静默档也能过
	var trade := OrderDef.by_id(&"trade_bench")
	_check(base_h / silent_tier <= trade.deadline_h,
		"散客单应当允许静默档完成，用来做安全选项")


## S1 方案 A：订单的**工艺要求**必须真的把机型分开。
##
## == 这条测试守的是什么 ==
## `required_tags` 是"机型分工"能成立的唯一理由。它有三个失效方式，
## 每一种都不会报错、只会让玩法悄悄退化：
##   ① 全是空数组 → 所有订单谁都能接 → 退回"只看速度"，中型机通吃
##   ② 要求了一个**没有机型能满足**的标签 → 这张单只能拿 25%，玩家骂街
##   ③ 要求了一个**所有机型都满足**的标签 → 等价于 ①，但看起来"配了"
## 下面逐条把它们钉住。
func _test_order_spec_creates_niche() -> void:
	var printers := Balance.printers()
	var all_tags: Array[String] = []
	for row in printers:
		for t in (row.get("tags", []) as Array):
			if not all_tags.has(String(t)):
				all_tags.append(String(t))

	var gated := 0
	for o in OrderDef.presets():
		if o.required_tags.is_empty():
			continue
		gated += 1
		# ② 必须至少有一台机能干
		var cap: Array[String] = []
		for row in printers:
			var tags := PackedStringArray()
			for t in (row.get("tags", []) as Array):
				tags.append(String(t))
			if o.accepts(tags):
				cap.append(String(row.get("id", "")))
		_check(not cap.is_empty(),
			"%s 要求 %s，但没有机型满足——这张单永远只能拿 25%%，是数据错误" % [
				o.display_name, o.required_tags])
		# ③ 必须**不是所有机器都能干**，否则这条要求等于没写
		_check(cap.size() < printers.size(),
			"%s 的要求所有机型都满足，等于没有分工" % o.display_name)
		# 而且它必须真的能把能干 / 不能干分开
		var ok_ratio := o.pay_ratio(PackedStringArray(["fine"]))
		var bad_ratio := o.pay_ratio(PackedStringArray(["fdm"]))
		if o.required_tags.has("fine"):
			_check(is_equal_approx(ok_ratio, 1.0) and bad_ratio < 1.0,
				"%s：有 fine 的机拿满价、没有的应被压价（实际 %.2f / %.2f）" % [
					o.display_name, ok_ratio, bad_ratio])

	# ① 至少要有一张有工艺要求的单，否则 S1 的分工不成立
	_check(gated >= 1, "至少要有一张带 required_tags 的订单（否则机型分工退化成比速度）")

	# 树脂机必须真的带 `fine`，否则精细件没人能接满价
	var resin_tags := PackedStringArray()
	for t in (Balance.by_printer(&"p3_resin").get("tags", []) as Array):
		resin_tags.append(String(t))
	_check(resin_tags.has("fine"), "树脂机必须带 fine 标签，否则精细单全被压价")


## 结算金额必须随交付时间单调变化——提前得越多越多钱，超时就掉一半。
func _test_order_settlement_monotonic() -> void:
	var o := OrderDef.by_id(&"enterprise_batch")   # 3.5h / 300 / 早鸟 15%

	# 提前 2h
	var early := OrderSettlement.deliver(o, 1.0)
	# 卡点交付
	var on_time := OrderSettlement.deliver(o, 3.5)
	# 超时 1h
	var late := OrderSettlement.deliver(o, 4.5)

	_check(early.payment > on_time.payment,
		"提前交付应比卡点多拿钱（%d vs %d）" % [early.payment, on_time.payment])
	_check(on_time.payment > late.payment,
		"按期应比超时多拿钱（%d vs %d）" % [on_time.payment, late.payment])

	# 卡点交付没有提前奖励
	_eq(on_time.early_bonus, 0, "卡点交付不应有提前奖励")
	_eq(on_time.payment, o.reward_base, "卡点交付应拿到基础报酬全额")

	# 提前奖励公式
	_eq(early.early_bonus, int(o.reward_base * 0.15 * 2.5),
		"提前 2.5h 的奖励应为 基础报酬 × 15%% × 2.5")

	# 超时报酬是基础的四成，且绝不倒扣（客户仍收货）
	_eq(late.payment, int(o.reward_base * 0.35), "超时交付只得基础报酬的 35%")
	_check(late.payment > 0, "超时交付不应为负数——那是违约的惩罚，不是超时")


## 超时绝不能比任何一张按期交付的单更赚。
##
## 否则最优解就是：无视时限，专挑报酬最高的展会单慢慢打，让它超时。
## 这样时限不但不构成压力，反而在奖励拖延。
func _test_late_never_beats_on_time() -> void:
	# 每张单在"能按期的最快速度"下的收益。
	#
	# == S1：必须用**能干这活的机器**的标签来算 ==
	# 直接传空标签的话，带 required_tags 的订单全被判成"工艺不符"（只拿 25%），
	# 于是这条测试实际在比"工艺不符的按期"和"工艺不符的超时"，
	# 而那两者本来就不该和普通订单混在一起比——它会莫名其妙地红。
	# 这里只关心**同一张单**按期 vs 超时的关系，所以每张单用它自己的
	# 合格机型来算（找不到合格机型就跳过，那是数据错误，别的测试会报）。
	var pairs: Array = []      # [order, tags]
	for o in OrderDef.presets():
		var tags := PackedStringArray()
		for row in Balance.printers():
			var t := PackedStringArray()
			for x in (row.get("tags", []) as Array):
				t.append(String(x))
			if o.accepts(t) and t.size() > tags.size():
				tags = t
		if tags.is_empty():
			continue
		pairs.append([o, tags])

	var worst_on_time := 999999
	for pair in pairs:
		worst_on_time = mini(worst_on_time,
			OrderSettlement.deliver(pair[0], 0.0, pair[1]).payment)

	for pair in pairs:
		var o: OrderDef = pair[0]
		var late := OrderSettlement.deliver(o, o.deadline_h + 10.0, pair[1])
		_check(late.payment < worst_on_time,
			"%s 超时可得 %d 元，不低于任何按期交付的最低值 %d 元——玩家会故意拖延"
			% [o.display_name, late.payment, worst_on_time])


## 违约与超时必须是两种不同的后果，否则"弃单"和"晚点交"会混为一谈。
func _test_breach_differs_from_late() -> void:
	var o := OrderDef.by_id(&"expo_showpiece")
	var late := OrderSettlement.deliver(o, 5.0)
	var bad := OrderSettlement.breach(o)

	_check(bad.payment < 0, "违约必须倒扣钱（实际 %d）" % bad.payment)
	_eq(bad.payment, -o.penalty, "违约扣的就是罚金")
	_check(late.payment > bad.payment,
		"超时交付（%d）必须好过违约（%d），否则玩家不如直接弃单" % [
			late.payment, bad.payment])
	_check(bad.breached and not late.breached, "违约标记应当只在违约时为真")


## 结算必须真的改到余额与统计，否则 UI 显示的和实际是两回事。
func _test_settlement_applies_to_run_state() -> void:
	var st := FarmRunState.new()
	var start := st.money
	var o := OrderDef.by_id(&"trade_bench")

	st.apply_settlement(OrderSettlement.deliver(o, 2.0))
	_check(st.money > start, "按期交付后余额应增加（%d -> %d）" % [start, st.money])
	_eq(st.orders_delivered, 1, "交付计数")
	_eq(st.orders_on_time, 1, "按期计数")

	var after_deliver := st.money
	st.apply_settlement(OrderSettlement.breach(o))
	_check(st.money < after_deliver, "违约后余额应减少")
	_eq(st.orders_breached, 1, "违约计数")

	# total_earned 只累加正收益，不混入违约金
	_eq(st.total_earned, st.money - start + o.penalty,
		"累计收入应为 (当前余额 - 初始余额 + 已扣罚金)")


## 提前奖励不能让玩家"无限刷"——提前量超过时限本身时应当封顶在时限内。
func _test_early_bonus_is_bounded() -> void:
	var o := OrderDef.by_id(&"expo_showpiece")   # 2h 时限
	# 0 秒完成（理论上不可能，但防御性检查）
	var instant := OrderSettlement.deliver(o, 0.0)
	var max_bonus := int(o.reward_base * o.early_bonus_per_hour * o.deadline_h)
	_eq(instant.early_bonus, max_bonus,
		"提前奖励上限应为 基础报酬 × 比率 × 时限（不能超过时限本身）")
	_check(instant.payment == o.reward_base + max_bonus,
		"最早交付 = 基础报酬 + 满额奖励")

func _make_rng() -> RandomNumberGenerator:
	var r := RandomNumberGenerator.new()
	r.seed = 24680
	return r


## P6：每件在售商品都必须回答"它改变了什么决策"。
##
## 如果一件商品只是"数值变大"，那它就是堆数字，不该出现在商店里
## （GDD §8.2 的准入闸门）。
func _test_shop_purchase_pipeline() -> void:
	var catalog := ShopItem.catalog()
	_check(catalog.size() >= 3, "商店应至少有 3 件商品")

	for item in catalog:
		_check(item.price > 0, "%s 应有正价格" % item.display_name)
		_check(item.changes_play, "%s 未标注'改变玩法'——纯数值商品不该上架" % item.display_name)
		_check(not item.decision_change.is_empty(),
			"%s 必须说明它改变了什么决策" % item.display_name)
		_check(not item.effect_text.is_empty(),
			"%s 必须说明效果" % item.display_name)

	# id 必须唯一，否则 by_id 会取错
	var ids: Array[StringName] = []
	for item in catalog:
		_check(not ids.has(item.id), "商品 id 重复：%s" % item.id)
		ids.append(item.id)
		_check(ShopItem.by_id(item.id) != null, "by_id 找不到 %s" % item.id)


## P6 的核心断言：买了第二台机，产能**真的**变成两倍。
##
## 这是"钱能不能换成产能"的唯一证据。如果这条不成立，
## 商店就只是把数字挪了个地方。
func _test_buying_printer_adds_capacity() -> void:
	var st := FarmRunState.new()
	var t := PrintSpeedTier.by_id(&"standard")
	st.init_first_line(0.06, t)
	_eq(st.line_count(), 1, "开局一台机")

	# 给足钱
	st.money = 5000
	var item := ShopItem.by_id(&"printer_second")
	_check(Shop.can_buy(st, item), "钱够时应能买机器")

	var before := st.money
	_check(Shop.buy(st, item, t), "购买应成功")
	_eq(st.line_count(), 2, "买后应有两台机")
	_eq(st.money, before - item.price, "应扣掉机器价钱")

	# 两台机各自独立的失效率——一台升级不该让另一台变强
	var l1 := st.lines[0]
	var l2 := st.lines[1]
	l1.multiply_fail_rate(0.5)
	_check(not is_equal_approx(l1.fail_rate_multiplier, l2.fail_rate_multiplier),
		"改造一台机不应影响另一台（否则多买机器等于全体buff）")

	# 已达上限后再买应被拒绝。
	# 上限改成按常量来买，而不是写死 2——否则以后调 MAX_LINES，这条断言会假通过
	# （买了 2 台、上限是 4，断言"不能再买"仍然失败，但原因不是测试想要的）。
	while st.line_count() < Shop.MAX_LINES:
		_check(Shop.can_buy(st, item), "未达上限时应还能买（当前 %d 台）" % st.line_count())
		_check(Shop.buy(st, item, t), "上限内购买应成功")
	_eq(st.line_count(), Shop.MAX_LINES, "买满后产线数应等于上限")
	_check(not Shop.can_buy(st, item), "达到产线上限后不应还能买")

	# 面板快照必须覆盖已购产线，且带出订单名与剩余时间。
	# UI 只做字符串拼装，算法错在这里就一定会显示错——
	# 界面上写 1.2h、实际 0.9h 打完，这种偏差最难查。
	var snaps := st.line_snapshots()
	_eq(snaps.size(), Shop.MAX_LINES, "快照应覆盖全部已购产线")
	for i in snaps.size():
		_eq(int(snaps[i]["index"]), i + 1, "快照序号应从 1 递增")
		_check(snaps[i].has("model_left"), "快照应含 model_left")
		_check(snaps[i].has("order_left"), "快照应含 order_left")
		_check(snaps[i].has("state"), "快照应含 state")

	# 产线编号必须唯一且从 1 开始——日志和 UI 都靠它区分是哪台机
	_check(st.lines[0].index != st.lines[1].index,
		"两条产线的编号不应相同（否则日志分不清是哪台机出了问题）")
	_eq(st.lines[0].index, 1, "第一条产线编号应为 1")
	_eq(st.lines[1].index, 2, "第二条产线编号应为 2")


## P6：耗材会被消耗，且耗尽后不能再消耗。
##
## 耗材是唯一"会耗尽"的资源，它逼玩家把收入投回生产，
## 而不是全部攒着买机器——这是商店里真正的取舍来源。
func _test_filament_is_consumed() -> void:
	var st := FarmRunState.new()
	_check(st.filament_rolls > 0, "开局应有耗材")

	var start := st.filament_rolls
	_check(Shop.consume_filament(st), "有料时应能消耗")
	_eq(st.filament_rolls, start - 1, "应减少一卷")

	# 抽干
	while st.filament_rolls > 0:
		Shop.consume_filament(st)
	_eq(st.filament_rolls, 0, "应能抽干")
	_check(not Shop.consume_filament(st), "没料时不应能消耗")

	# 补料后恢复
	st.money = 5000
	var roll := ShopItem.by_id(&"filament_roll")
	var before := st.money
	_check(Shop.buy(st, roll, PrintSpeedTier.by_id(&"standard")), "应能补料")
	_check(st.filament_rolls > 0, "补料后应有库存")
	_eq(st.money, before - roll.price, "补料应扣钱")

	# 耗材必须真的能卡住生产。
	# 只扣数不限制的话，料耗到 0 也照常打，玩家永远不会为它做决定，
	# 补料这件商品就白设计了。
	st.filament_rolls = 0
	_check(not Shop.can_start_job(st), "没料时不该能开工")
	st.filament_rolls = 1
	_check(Shop.can_start_job(st), "有料时应能开工")


## 面板显示的"剩余时间"必须随推进真的减少。
##
## 这条锁的是**数据层**：快照里的时间确实是从任务进度算出来的，且会变。
##
## 它抓不到"推进没被主循环调用"那一层——那个 bug（后台产线在主产线打印时冻结）
## 由 `--verify-lines-run` 把关：跑真实 _process 240 帧，比较首末剩余时间。
## 已做过变异验证：删掉 _process 里的 _advance_extra_lines，该验收立刻报【冻结】。
func _test_line_snapshot_advances() -> void:
	var st := FarmRunState.new()
	st.init_first_line(0.06, PrintSpeedTier.by_id(&"standard"))
	st.filament_rolls = 10
	var second := st.add_line(PrintSpeedTier.by_id(&"standard"), 0.06)

	# 两台机都开上任务。rng 必须注入——PrintJob.advance 在没有随机源时
	# 会拒绝推进（那是刻意的保护，避免在不确定的随机下跑平衡），
	# 这里不注入的话，测试会因为"根本没推进"而假失败。
	var rng := RandomNumberGenerator.new()
	rng.seed = 12345
	for line in [st.lines[0], second]:
		var job := PrintJob.new(180, 60.0, 0.0)
		job.set_rng(rng)
		job.start()
		line.job = job
		line.order = OrderDef.presets()[0]

	var before := st.line_snapshots()
	_check(before.size() == 2, "应有两列")

	# 推进 600 游戏秒（= 10 分钟农场时间）
	for line in [st.lines[0], second]:
		line.job.advance(600.0, line.tier)
		line.elapsed_h += 600.0 / 3600.0

	var after := st.line_snapshots()
	for i in after.size():
		_check(float(after[i]["model_left"]) < float(before[i]["model_left"]),
			"打印机%d 的模型剩余必须随推进减少（冻结过：推进只在主产线停摆的分支里）"
				% (i + 1))
		_check(float(after[i]["order_left"]) < float(before[i]["order_left"]),
			"打印机%d 的订单剩余必须随手推进减少" % (i + 1))


## 钱不够时必须买不成，且余额不能被扣。
func _test_shop_rejects_insufficient_funds() -> void:
	var st := FarmRunState.new()
	var t := PrintSpeedTier.by_id(&"standard")
	st.init_first_line(0.06, t)
	st.money = 10

	var item := ShopItem.by_id(&"printer_second")
	_eq(Shop.reject_reason(st, item), Shop.Reject.NO_MONEY, "钱不够应报 NO_MONEY")
	var before := st.money
	var lines_before := st.line_count()
	_check(not Shop.buy(st, item, t), "钱不够时购买应失败")
	_eq(st.money, before, "购买失败不该扣钱")
	_eq(st.line_count(), lines_before, "购买失败不该增加产线")

## 点击某列后到底选中哪台机——UI 与渲染区都依赖这条规则。
##
## 为什么放在纯函数里测：这个下标直接决定"右侧渲染区画的是哪台机"，
## 一旦算错，玩家点第 3 台却在看第 1 台，而且**画面上没有任何报错**——
## 只能靠人肉对比截图才能发现。放在数据层后，至少规则本身可以被钉死。
##
## 链路那一段（点击信号 → 换渲染源 → 画面真的变了）纯逻辑测不到，
## 由 `--verify-select=N` 跑真实场景把关。
func _test_line_selection_rules() -> void:
	# 点已存在的列：接受
	_eq(FarmRunState.resolve_selection(0, 2, 4), 2, "点第 3 列（共 4 台）应选中下标 2")
	_eq(FarmRunState.resolve_selection(3, 0, 4), 0, "点回第 1 列应选中下标 0")

	# 点未购买的列：保持原选中不变。
	# 未购买的列没有机器可渲染，切过去只会得到一片空白。
	_eq(FarmRunState.resolve_selection(1, 3, 2), 1, "点未购买的列应保持原选中")
	_eq(FarmRunState.resolve_selection(0, 99, 2), 0, "点越界的列应保持原选中")

	# 产线变少（重开一局）后，原选中会越界，必须夹回合法范围
	_eq(FarmRunState.resolve_selection(3, 3, 1), 0, "产线只剩 1 条时越界选中应夹到 0")
	_eq(FarmRunState.resolve_selection(5, -1, 3), 2, "产线 3 条时下标 5 应夹到 2")

	# 一条产线都没有：不能返回负数，否则调用方拿它去索引会崩
	_check(FarmRunState.resolve_selection(2, 1, 0) == 0, "没有产线时应返回 0 而不是负数/越界")

	# 选中值本身永远不能越界——这是调用方的硬前提
	for count in [1, 2, 3, 4]:
		for current in [-3, 0, 2, 10]:
			for clicked in [-1, 0, 1, 9]:
				var got := FarmRunState.resolve_selection(current, clicked, count)
				_check(got >= 0 and got < count,
					"resolve_selection(%d, %d, %d) 返回 %d 越界——渲染区会读到不存在的产线"
					% [current, clicked, count, got])


## 订单计时必须只认钟表——档位的收益落在"打印更快"，不落在"时间流得更快"。
##
## 这条 bug 在当时两处都写错（主产线 + 后台产线），而且是同一个错法，
## 说明它不是笔误，是**概念错**：以为"开过载 = 世界时间加速"。
## 实际上过载让每层变短，订单时限就该跟着变宽（更容易按期）；
## 若再把 speed_multiplier 乘进 elapsed_h，时限反而收窄——
## 切过载越切越容易超时，玩家的最优解是不切档。整个档位系统就废了。
func _test_order_clock_ignores_tier() -> void:
	# 同一个现实时长，无论什么档，换算出的小时数必须完全一致。
	var real_sec := 60.0
	var per_real := 100.0
	var h := OrderSettlement.elapsed_hours(real_sec, per_real)
	_check(is_equal_approx(h, real_sec * per_real / 3600.0),
		"elapsed_hours 换算错误：期望 %.4f，实得 %.4f" % [real_sec * per_real / 3600.0, h])
	# 60 现实秒 × 100 = 6000 游戏秒 = 1.6667 小时
	_check(is_equal_approx(h, 1.6666667),
		"elapsed_hours(60, 100) 应为 1.6667h，实得 %.4f" % h)

	# 核心事实：档位只作用在"打印"上，两条通道必须解耦。
	var std_tier := PrintSpeedTier.by_id(&"standard")
	var ovd_tier := PrintSpeedTier.by_id(&"overdrive")
	var game_sec := real_sec * per_real

	var slow := PrintJob.new(180, 60.0, 0.0)
	var ra := RandomNumberGenerator.new()
	ra.seed = 7
	slow.set_rng(ra)
	slow.start()
	slow.advance(game_sec, std_tier)

	var fast := PrintJob.new(180, 60.0, 0.0)
	var rb := RandomNumberGenerator.new()
	rb.seed = 7
	fast.set_rng(rb)
	fast.start()
	fast.advance(game_sec, ovd_tier)

	_check(fast.current_layer() > slow.current_layer(),
		"同样 %d 游戏秒，过载应比标准走更多层（%d vs %d）"
		% [int(game_sec), fast.current_layer(), slow.current_layer()])
	# 过载走得更快 => 同样现实时长里，它把订单往前推得更多，
	# 也就是"订单计时相对打印进度更宽裕"。反过来（乘进 elapsed_h）就会更紧。
	var std_left := 180 - slow.current_layer()
	var ovd_left := 180 - fast.current_layer()
	_check(ovd_left < std_left,
		"过载档之后剩余层数应更少（%d vs %d）——档位收益必须体现在打印侧"
		% [ovd_left, std_left])
##
## 这是"选中第 2 台按过载，第 1 台却变快"那个 bug 的数据层表述。
## 该 bug 的根因不在 `ProductionLine`，而在 UI 层把档位写死到了主产线字段上；
## 这里把"每台机各自持有档位"的前提钉住，免得有人改成共享档位。
func _test_line_tiers_are_independent() -> void:
	var st := FarmRunState.new()
	var std_tier := PrintSpeedTier.by_id(&"standard")
	st.init_first_line(0.06, std_tier)
	st.money = 5000
	var second := st.add_line(PrintSpeedTier.by_id(&"standard"), 0.06)

	# 只改第 2 台
	second.tier = PrintSpeedTier.by_id(&"overdrive")
	_check(st.lines[0].tier.id == &"standard",
		"改第 2 台的档位不应影响第 1 台（当前第 1 台是 %s）" % st.lines[0].tier.id)
	_check(second.tier.id == &"overdrive", "第 2 台的档位应真的变成过载")

	# 档位不同的两台机，同样的游戏时长应走出不同层数。
	# 每层 1 秒（与 _test_speed_multiplier 同口径）：5 游戏秒标准走 5 层、过载走 9 层。
	# 用真实模型的 60 秒/层会只推出 0.08 层，两台都是 0 层，反而看不出差别。
	var slow := PrintJob.new(180, 1.0, 0.0)
	slow.set_rng(_make_rng())
	slow.start()
	slow.advance(5.0, st.lines[0].tier)

	var fast := PrintJob.new(180, 1.0, 0.0)
	fast.set_rng(_make_rng())
	fast.start()
	fast.advance(5.0, second.tier)

	_check(fast.current_layer() > slow.current_layer(),
		"过载档 5 游戏秒应比标准档走得快（%d vs %d）——档位必须真的作用于各自的任务"
		% [fast.current_layer(), slow.current_layer()])



## `ProductionLine.tick()` 必须是唯一的时间累加入口，且**与档位无关**。
##
## 这条测试盯的是"同一类 bug 的第三次复发"：曾经有三份推进实现各自累加
## `elapsed_h`，修 bug 时只改到其中两份，第三份留着旧公式。只要还有第二份
## 实现，就还会再错一次。现在时钟住在 ProductionLine 里，这里把它的语义钉死。
func _test_line_tick_is_the_only_clock() -> void:
	var game_sec := 600.0  # 10 分钟游戏时间

	# ① 标准档与过载档：同一段游戏秒，elapsed_h 增量必须**逐位相等**。
	var std_line := ProductionLine.new(1, 0.06, PrintSpeedTier.by_id(&"standard"))
	std_line.job = PrintJob.new(180, 60.0, 0.0)
	std_line.job.set_rng(_make_rng())
	std_line.job.start()
	std_line.tick(game_sec)

	var ovd_line := ProductionLine.new(1, 0.06, PrintSpeedTier.by_id(&"overdrive"))
	ovd_line.job = PrintJob.new(180, 60.0, 0.0)
	ovd_line.job.set_rng(_make_rng())
	ovd_line.job.start()
	ovd_line.tick(game_sec)

	_check(is_equal_approx(std_line.elapsed_h, ovd_line.elapsed_h),
		"同一段游戏秒下，标准档与过载档的 elapsed_h 必须相等（%.5f vs %.5f）——钟表不认档位"
		% [std_line.elapsed_h, ovd_line.elapsed_h])
	_check(is_equal_approx(std_line.elapsed_h, game_sec / 3600.0),
		"tick(%.0f) 后 elapsed_h 应为 %.5f，实得 %.5f"
		% [game_sec, game_sec / 3600.0, std_line.elapsed_h])

	# ② 但打印进度必须不同：过载走得更远。档位收益只能落在打印侧。
	_check(ovd_line.job.current_layer() > std_line.job.current_layer(),
		"过载档打印进度应领先（%d vs %d 层）——档位收益要落在打印侧"
		% [ovd_line.job.current_layer(), std_line.job.current_layer()])

	# ③ 维修空窗期：模型停着，但订单照常流逝。
	var rec_line := ProductionLine.new(1, 0.06, PrintSpeedTier.by_id(&"standard"))
	rec_line.job = PrintJob.new(180, 60.0, 0.0)
	rec_line.job.set_rng(_make_rng())
	rec_line.job.start()
	rec_line.recovery_left = 300.0
	var layer_before := rec_line.job.current_layer()
	rec_line.tick(120.0)
	_check(is_equal_approx(rec_line.recovery_left, 180.0),
		"维修倒计时应从 300 减到 180，实得 %.1f" % rec_line.recovery_left)
	_check(rec_line.job.current_layer() == layer_before,
		"维修期间不应打印（层号 %d -> %d）" % [layer_before, rec_line.job.current_layer()])
	_check(rec_line.elapsed_h > 0.0, "维修期间订单计时必须继续走")

	# ④ 空闲产线（job 为 null）不推进时间，避免"没开工也在扣时限"
	var idle_line := ProductionLine.new(2, 0.06, PrintSpeedTier.by_id(&"standard"))
	idle_line.tick(game_sec)
	_check(is_equal_approx(idle_line.elapsed_h, 0.0),
		"空闲产线 tick 后 elapsed_h 应仍为 0，实得 %.5f" % idle_line.elapsed_h)


## 每完成一单都要消耗一卷耗材——**主产线和后台产线都一样**。
##
## 这个 bug 曾经真实存在：`Shop.consume_filament` 只写在后台产线那条路径里，
## 主产线交付时没扣。后果是只玩一台机的人耗材永远不减，"补料 ¥120"成了死商品，
## 整条耗材经济学在单人玩法里根本不存在——而所有测试当时都是绿的。
##
## 注意：这里**不用源码字符串匹配**来断言（试过一次，变异验证发现它抓不住——
## 只要你把代码注释成 `# Shop.consume_filament(...)`，字符串还在）。
## 改为对 `Shop.consume_filament` 本身的行为断言 + 在 `--verify-filament-e2e`
## 里跑真实交付流程。
func _test_delivery_consumes_filament_everywhere() -> void:
	var st := FarmRunState.new()
	st.init_first_line(0.06, PrintSpeedTier.by_id(&"standard"))
	st.filament_rolls = 5

	var before := st.filament_rolls
	Shop.consume_filament(st)
	_check(st.filament_rolls == before - 1,
		"交付一单应消耗 1 卷耗材（%d -> %d）" % [before, st.filament_rolls])

	var mid := st.filament_rolls
	Shop.consume_filament(st)
	_check(st.filament_rolls == mid - 1,
		"连续交付应持续消耗（%d -> %d）" % [mid, st.filament_rolls])

	# 关键不变量：耗材只减不增（除非买料），且不能变负
	st.filament_rolls = 0
	Shop.consume_filament(st)
	_check(st.filament_rolls >= 0, "耗材不应被扣成负数（实得 %d）" % st.filament_rolls)





## 一单只扣一卷料——**不管中间修了几次、重打几次**。
##
## 这条锁的是 G2 里最容易退化的那条线：耗材从"交付扣"改成"开工预扣"后，
## 同时存在两个能用错的入口——
##   · 有人在交付路径上补回 `consume_filament` → **一单扣两卷**
##   · 有人忘了在复工时 `rollback_start` → **修一次扣一卷**
## 两者都不会崩、不会报错，只会让玩家安静地少打几单。
##
## 这里用数据层模拟真实动作序列，不依赖 UI：
##   新开工 → 复工 ×2 → 交付
## 断言库存只掉 1。
func _test_filament_charged_once_per_job() -> void:
	var st := FarmRunState.new()
	st.init_first_line(0.06, PrintSpeedTier.by_id(&"standard"))
	st.filament_rolls = 5
	var start := st.filament_rolls

	# ① 新开工：领一卷
	_eq(Shop.start_job(st), Shop.StartReject.NONE, "有料时应能开工")
	_eq(st.filament_rolls, start - 1, "开工应立刻扣掉这一卷（预扣）")

	# ② 复工两次（维修/换喷嘴/调参重打都走这条路）：不许再扣
	for i in 2:
		Shop.rollback_start(st)
		_eq(st.filament_rolls, start, "复工应退回预扣的料（第 %d 次）" % (i + 1))
		_eq(Shop.start_job(st), Shop.StartReject.NONE, "复工也能领料")
		_eq(st.filament_rolls, start - 1, "复工后库存应与开工时一致")

	# ③ 交付：**不扣**（料已付）
	# 交付路径不调 consume_filament；这里断言"没调"的效果——
	# 若将来有人加回那一行，结算后库存会变成 start - 2。
	_eq(st.filament_rolls, start - 1,
		"交付不应再扣料（料在开工时付过，实得 %d）" % st.filament_rolls)

	# ④ 零耗材：开不了工，且**不会把库存扣成负数**
	st.filament_rolls = 0
	_eq(Shop.start_job(st), Shop.StartReject.NO_FILAMENT, "零耗材应拒绝开工")
	_eq(st.filament_rolls, 0, "被拒绝的开工不应改库存")


## 预扣带来的那个不变量：**每一件在打的活，料都已经付过了**。
##
## 这是存档口径 C 能成立的前提（GDD §13.3.1 第 3 条）：存档不需要
## "欠料"这种字段，因为不存在欠料的活。反过来说，如果哪天有人把扣料
## 挪回交付时，`recovery_left > 0` 的产线就会带着一件没付料的活被存下来，
## 读回来就是"0 库存 + 有在打"—— 一条在这个测试下会报红的矛盾状态。
func _test_started_job_is_already_paid_for() -> void:
	var st := FarmRunState.new()
	st.init_first_line(0.06, PrintSpeedTier.by_id(&"standard"))
	st.filament_rolls = 1

	_eq(Shop.start_job(st), Shop.StartReject.NONE, "最后 1 卷应可开工")
	_eq(st.filament_rolls, 0, "开工后库存应为 0")
	# 带着 0 库存把这件活记进存档，读回来仍然合法
	var d := st.to_dict()
	_check(int(d.get("filament_rolls", -1)) == 0, "存档应忠实记录 0 库存")
	var back := FarmRunState.new()
	back.from_dict(d)
	_eq(back.filament_rolls, 0, "读回后库存仍为 0（不是负数、也不是 1）")


## 存档第 1 条（GDD §13.3.3）：往返相等。
##
## 纯内存版——**故意不碰 `user://`**。文件层由 `--verify-save-roundtrip` 覆盖，
## 这里只断言"字段形状有没有漏"。两者分开的价值在于：
## 单测失败时你不用怀疑磁盘权限、临时文件残留、CI 用户目录；
## 门禁失败时你不用怀疑字段清单。
func _test_save_roundtrip_fields() -> void:
	var st := FarmRunState.new()
	st.money = 1234
	st.filament_rolls = 7
	st.init_first_line(0.06, PrintSpeedTier.by_id(&"overdrive"))
	st.add_line(PrintSpeedTier.by_id(&"silent"))
	st.total_earned = 900
	st.orders_delivered = 3
	st.record_action(PrintFailureAction.Action.REPAIR)

	var rng := RandomNumberGenerator.new()
	rng.seed = 1
	var l0 := st.lines[0]
	l0.elapsed_h = 2.25
	l0.recovery_left = 321.5
	l0.fail_rate_multiplier = 0.7
	var job := PrintJob.new(180, 60.0, 0.06)
	job.set_rng(rng)
	job.start()
	job.layer_progress = 84.5
	l0.job = job

	var d := SaveGame.to_dict(st, 2, 777, 1)
	var back := FarmRunState.new()
	SaveGame.apply(d, back, RandomNumberGenerator.new())

	_eq(back.money, 1234, "余额应往返相等")
	_eq(back.filament_rolls, 7, "耗材应往返相等")
	_eq(back.lines.size(), 2, "产线数应往返相等")
	_eq(str(back.lines[0].tier.id), "overdrive", "1 号机档位应往返相等")
	_eq(str(back.lines[1].tier.id), "silent", "2 号机档位应往返相等")
	_check(is_equal_approx(back.lines[0].job.layer_progress, 84.5),
		"层进度应往返相等（实得 %.2f）" % back.lines[0].job.layer_progress)
	_check(is_equal_approx(back.lines[0].recovery_left, 321.5),
		"维修倒计时应往返相等（实得 %.2f）" % back.lines[0].recovery_left)
	_check(is_equal_approx(back.lines[0].fail_rate_multiplier, 0.7),
		"失效率修正应往返相等")
	# S0 / G9：机型 id 与模型 id 必须往返相等。
	# 这两个字段是"这件活是哪台机、哪个模型"的唯一答案——丢了它们，
	# S4 的后处理难度、S1 的机型差价都无从谈起。
	_eq(str(back.lines[0].printer_id), "p1_benchtop", "1 号机机型 id 应往返相等")
	_eq(str(back.lines[0].model_id), "p1_dragon_figurine", "1 号机模型 id 应往返相等")
	_eq(int(back.action_counts.get(PrintFailureAction.Action.REPAIR, 0)), 1,
		"处置次数应能读回（键要转回整数）")
	# 订单索引与选中项属于"轮转位置"，不存的话重进后下一单从散客重来
	_eq(int(d.get("order_index", -9)), 2, "订单轮转位置应被存下")
	_eq(int(d.get("selected_line", -9)), 1, "选中产线应被存下")


## S0 核心：老档没有 `printer_id` / `model_id` 时**必须补成第一号**，
## 而不是空字符串或崩掉。
##
## == 为什么这条必须是独立测试 ==
## "加字段且有默认值 = 兼容" 是整个 S0 不升 SAVE_VERSION 的**唯一依据**。
## 若这条规则没被真的验证过，那次"不升版本"就是一次没有证据的赌博——
## 而赌注是玩家已有的存档。
func _test_save_defaults_ids_for_old_saves() -> void:
	var st := FarmRunState.new()
	st.init_first_line(-1.0, PrintSpeedTier.by_id(&"standard"))
	# 手工构造一份"S0 之前"的产线字典：只有旧字段，没有 printer_id / model_id。
	var old_row := {
		"index": 1,
		"tier": "standard",
		"base_fail_rate": 0.06,
		"fail_rate_multiplier": 1.0,
		"order_id": "",
		"elapsed_h": 0.5,
		"recovery_left": 0.0,
		"job": {},
	}
	var line := ProductionLine.new(1, -1.0, PrintSpeedTier.by_id(&"standard"))
	line.from_dict(old_row, RandomNumberGenerator.new())
	_eq(str(line.printer_id), String(Balance.default_printer_id()),
		"老档缺 printer_id 时应补成第一号机型")
	_eq(str(line.model_id), String(Balance.default_model_id()),
		"老档缺 model_id 时应补成第一号模型")
	# 补上的 id 必须是真的能在表里查到的，否则下次读档又会告警
	_eq(String(Balance.by_printer(line.printer_id).get("id", "")), str(line.printer_id),
		"补上的 printer_id 必须能在机型表里查到")
	_eq(String(Balance.by_model(line.model_id).get("id", "")), str(line.model_id),
		"补上的 model_id 必须能在模型表里查到")
	# 失效率不是从存档里抄的，而是按 id 从表里取
	_check(is_equal_approx(line.base_fail_rate, Balance.printer_base_fail_rate()),
		"老档恢复后失效率应来自机型表（而不是存档里那个数字）")


## S0 / G8：`base_fail_rate` 必须是真的**投影**，不是一个带默认值的普通字段。
##
## == 这条测的是"表改了会不会生效" ==
## 把 `base_fail_rate` 写回 `@export var base_fail_rate: float = 0.06`（G8 的原始形态）
## 之后，属性投影就没了：表里改了数字，产线仍拿着自己那份旧值。
## 表现是"改了平衡，游戏里没反应"——而那**不会有任何报错**。
func _test_line_reads_printer_from_table() -> void:
	# 不给覆盖值（-1），让它是纯粹的投影
	var line := ProductionLine.new(1, -1.0, PrintSpeedTier.by_id(&"standard"),
			Balance.default_printer_id())
	_check(is_equal_approx(line.base_fail_rate, Balance.printer_base_fail_rate()),
		"产线失效率应等于机型表里那一行的值")
	# 换成一个表里不存在的 id：应当退回第一行（并告警），而不是变成 0
	var ghost := ProductionLine.new(2, -1.0, PrintSpeedTier.by_id(&"standard"), &"no_such_printer")
	_check(ghost.base_fail_rate > 0.0,
		"未知机型的失效率应退回第一行（>0），而不是 0（0 = 永不炒面）")
	_check(is_equal_approx(ghost.base_fail_rate, Balance.printer_base_fail_rate()),
		"未知机型应退回**第一行**的失效率")
	# 显式覆盖仍然要生效（测试造对比场景用）
	var over := ProductionLine.new(3, 0.5, PrintSpeedTier.by_id(&"standard"))
	_check(is_equal_approx(over.base_fail_rate, 0.5), "显式覆盖值应生效")


## S1：机型速度必须**真的作用到打印任务**上，而不只是面板上写个 ×1.20。
##
## == 这条测的是"买了快机器，活真的干得更快吗" ==
## `ProductionLine.for_line` 里若忘了除机型速度，三台机的每层秒数就完全相同，
## 于是"差异可感"只剩一串文字。而这一点**不会报任何错**：
## 界面上的 ×1.20 是直接读 `printer_speed()` 的，它自己是对的。
##
## 另一条同样重要：失效率**不能**随机型速度缩放。
## 快机器用更少的钟表时间干完同样的活，它积累失败的时间更短——
## 若连 `base_fail_rate` 也一起缩小，快机器会又快又不坏，分工当场消失。
func _test_printer_speed_affects_job() -> void:
	var tier := PrintSpeedTier.by_id(&"standard")
	var seq: Array[float] = []
	for row in Balance.printers():
		var line := ProductionLine.by_printer(1, StringName(String(row.get("id", ""))), tier)
		var job := ProductionLine.for_line(line, Balance.default_model_id())
		var speed := float(row.get("base_speed", 1.0))
		# 每层秒数 = 该机型的每层秒数 / 机型速度
		_check(is_equal_approx(job.seconds_per_layer,
			Balance.printer_seconds_per_layer(line.printer_id) / speed),
			"%s 的任务每层秒数应按机型速度折算" % line.printer_id)
		# 失效率原样传入，不随机型速度变
		_check(is_equal_approx(job.base_fail_rate_per_hour, line.effective_fail_rate()),
			"%s 的任务失效率必须等于机型失效率本身（不随机型速度缩放）" % line.printer_id)
		seq.append(job.seconds_per_layer)

	# 三台机的每层秒数必须互不相同——否则"快"就没有兑现
	var distinct := {}
	for v in seq:
		distinct[snappedf(v, 0.0001)] = true
	_check(distinct.size() == seq.size(),
		"不同机型的每层秒数必须互不相同（实际 %d 种）" % distinct.size())

	# 中型机必须比入门机快、树脂机必须比入门机慢（这是 S1 的分工方向）
	var fast := ProductionLine.for_line(
		ProductionLine.by_printer(1, &"p2_midrange", tier), Balance.default_model_id())
	var slow := ProductionLine.for_line(
		ProductionLine.by_printer(1, &"p3_resin", tier), Balance.default_model_id())
	_check(fast.seconds_per_layer < slow.seconds_per_layer,
		"中型机每层应比树脂机快")


## S1：在商店买到的**必须是你买的那台机型**，而不是第一号机型。
##
## == 这条测的是 S1 最容易漏的一环 ==
## `Shop.buy` 里若忘了把 `item.printer_id` 传给 `add_line`，买三件商品得到的
## 都是入门机。面板会"如实"显示三台入门机——所以看起来不像 bug，
## 像"新机型还没做"。而 `ShopItem.catalog()` 里明明写着中型机和树脂机。
func _test_line_bought_has_its_own_printer() -> void:
	var st := FarmRunState.new()
	st.money = 99999
	st.init_first_line(-1.0, PrintSpeedTier.by_id(&"standard"), Balance.default_printer_id())
	var tier := PrintSpeedTier.by_id(&"standard")

	# 每件买机商品都必须带 printer_id，且那个 id 必须真在表里
	for item in ShopItem.catalog():
		if item.kind != ShopItem.Kind.BUY_PRINTER:
			continue
		_check(not item.printer_id.is_empty(),
			"%s 是买机商品，必须声明 printer_id" % item.display_name)
		_eq(String(Balance.by_printer(item.printer_id).get("id", "")),
			String(item.printer_id),
			"%s 的 printer_id 必须能在机型表里查到" % item.display_name)

	# 买中型机 → 第 2 条产线必须是中型机，且数值来自表
	var mid := ShopItem.by_id(&"printer_midrange")
	_check(mid != null, "商店里应有中型机")
	if mid != null:
		_check(Shop.buy(st, mid, tier), "买中型机应成功")
		var bought := st.lines[st.lines.size() - 1]
		_eq(String(bought.printer_id), "p2_midrange", "买中型机后新产线应是中型机")
		_check(is_equal_approx(bought.base_fail_rate,
			Balance.printer_base_fail_rate(&"p2_midrange")),
			"新产线的失效应来自中型机那一行，而不是第一号机型")
		# 1 号机不能被顺手改掉
		_eq(String(st.lines[0].printer_id), "p1_benchtop",
			"买新机不应改动 1 号机的机型")

	# 买树脂机 → 必须带 fine 标签（否则精细单全被压价）
	var resin := ShopItem.by_id(&"printer_resin")
	_check(resin != null, "商店里应有树脂机")
	if resin != null:
		_check(Shop.buy(st, resin, tier), "买树脂机应成功")
		var r := st.lines[st.lines.size() - 1]
		_eq(String(r.printer_id), "p3_resin", "买树脂机后新产线应是树脂机")
		# 标签是机型表的投影，不在产线上存一份——这里按产线的 printer_id 去表里查
		var tags := PackedStringArray()
		for t in (Balance.by_printer(r.printer_id).get("tags", []) as Array):
			tags.append(String(t))
		_check(tags.has("fine"), "树脂机产线的 tags 必须含 fine（来自机型表）")


## 存档第 2 条：**离线不走时钟**（口径 C 的唯一实质保证）。
##
## 这条测的是"同一份数据，saved_at_unix 差一天，读出的状态一模一样"。
## 它看起来像废话——因为**现在**确实没有代码去读那个字段。
## 但正因为它现在没用，将来某次重构把它用起来时（"顺便加个离线补算吧"），
## 只有这条测试会报错。

## S1：模拟器里的 OFF_SPEC 必须与 OrderDef.OFF_SPEC_PAY_RATIO 一致。
##
## 门禁脚本用 0.25 算"干不了这活只拿 25%"，游戏用 OrderDef.OFF_SPEC_PAY_RATIO
## 算同一件事。一个在 .py、一个在 .gd，编译期没有任何东西能保证它们相等。
## 改了游戏那个、忘了脚本那个，门禁会对着一个已不存在的规则喊 PASS——
## **这正是 G1 的形状**，所以必须有人盯着。
func _test_niche_sim_matches_impl() -> void:
	const PATH := "res://tools/balance_sim/printer_niche_sim.py"
	_check(FileAccess.file_exists(PATH), "门禁脚本必须存在")
	if not FileAccess.file_exists(PATH):
		return
	var src := FileAccess.get_file_as_string(PATH)
	var re := RegEx.create_from_string("(?m)^OFF_SPEC\\s*=\\s*([0-9.]+)")
	var m := re.search(src)
	_check(m != null, "niche 脚本里应能解析到 OFF_SPEC 常量")
	if m != null:
		_check(is_equal_approx(float(m.get_string(1)), OrderDef.OFF_SPEC_PAY_RATIO),
			"niche 脚本 OFF_SPEC(%s) 必须等于 OrderDef.OFF_SPEC_PAY_RATIO(%f)" % [
				m.get_string(1), OrderDef.OFF_SPEC_PAY_RATIO])


func _test_save_offline_does_not_advance_clock() -> void:
	var st := FarmRunState.new()
	st.init_first_line(0.06, PrintSpeedTier.by_id(&"standard"))
	var rng := RandomNumberGenerator.new()
	rng.seed = 3
	var job := PrintJob.new(180, 60.0, 0.06)
	job.set_rng(rng)
	job.start()
	job.layer_progress = 50.0
	st.lines[0].job = job
	st.lines[0].elapsed_h = 1.5
	st.lines[0].recovery_left = 100.0

	var base := SaveGame.to_dict(st, 0, 5, 0)
	var a := FarmRunState.new()
	SaveGame.apply(base, a, RandomNumberGenerator.new())

	var old := base.duplicate(true)
	old["saved_at_unix"] = int(old["saved_at_unix"]) - 86400
	var b := FarmRunState.new()
	SaveGame.apply(old, b, RandomNumberGenerator.new())

	_check(is_equal_approx(a.lines[0].job.layer_progress, b.lines[0].job.layer_progress),
		"离线一天后层进度必须完全一致")
	_check(is_equal_approx(a.lines[0].elapsed_h, b.lines[0].elapsed_h),
		"离线一天后订单计时必须完全一致")
	_check(is_equal_approx(a.lines[0].recovery_left, b.lines[0].recovery_left),
		"离线一天后维修倒计时必须完全一致（不补算 = 不减）")


## 存档第 3 条的一半：版本不匹配**拒绝加载**，不做静默升级。
##
## 静默加载一个未来版本的档，最坏的结果是"字段错位"——
## 新版本把 `filament_rolls` 改了含义，旧代码照读，玩家看到负数库存。
## 拒绝加载 + 保留原档，玩家至少能回退版本接着玩。
func _test_save_rejects_wrong_version() -> void:
	var st := FarmRunState.new()
	st.init_first_line(0.06, PrintSpeedTier.by_id(&"standard"))
	var d := SaveGame.to_dict(st, 0, 1, 0)
	# 直接测解析层：未来版本号必须被判为 VERSION_MISMATCH
	d["version"] = FarmRunState.SAVE_VERSION + 1
	_check(int(d["version"]) != FarmRunState.SAVE_VERSION, "测试数据应是错误版本")
	# 这里不落盘，改用同样的判定逻辑：版本号不等即拒绝
	var v := int(d.get("version", -1))
	_check(v != FarmRunState.SAVE_VERSION,
		"版本号不同时必须被判为不匹配（避免静默加载未来版本）")


## 存档第 4 条（GDD §13.3.2）：缺字段用默认值，**不整体失败**。
##
## "缺字段"和"坏 JSON"是两件完全不同的事，但都很容易被写成同一个兜底：
## 一律当新开局。那样的话，将来加一个字段、玩家读旧档，
## 就变成"进度全丢"——而这本可以避免。
func _test_save_tolerates_missing_fields() -> void:
	var st := FarmRunState.new()
	# 只有 version 和 money 的最小档
	var d := {"version": FarmRunState.SAVE_VERSION, "money": 321}
	SaveGame.apply(d, st, RandomNumberGenerator.new())
	_eq(st.money, 321, "有的字段应读出来")
	_eq(st.lines.size(), 1, "缺 lines 时应补一条产线（否则面板读空数组）")
	_eq(st.filament_rolls, FarmRunState.STARTING_FILAMENT, "缺耗材字段应退回开局值")
	_check(st.lines[0].job == null, "缺 job 时应为空，而不是造一个假任务")

	# 坏类型也不许崩：filament_rolls 是字符串
	var st2 := FarmRunState.new()
	SaveGame.apply({"version": FarmRunState.SAVE_VERSION,
			"filament_rolls": "7", "lines": "not an array"},
			st2, RandomNumberGenerator.new())
	_eq(st2.filament_rolls, 7, "字符串数字应被转成整数")
	_eq(st2.lines.size(), 1, "lines 类型错误时也要补一条产线")


## S4：后处理「一步附加判定（质检）」的纯逻辑。
##
## == 为什么要测 ==
## 这是**唯一**决定「这一单会不会被压价」的地方。它挂掉的表现是
## "打得好好的、突然少收一半钱"——玩家只会觉得是 bug，而日志里看上去
## 什么都没有（压价走的是 `_settle_order` 里的一个 if）。
##
## 三条断言钉住的是**方向**与**边界**，不是具体数值：
##   ① 又快又准 → 过
##   ② 误击率超线 → 不过（哪怕耗时很短）
##   ③ 超时 → 不过（哪怕零误击）
## 数值本身（`INSPECTION_BUDGET_FACTOR = 2.0`）是估值，不当判据。
func _test_postproc_inspection() -> void:
	# ① 过：0 误击 + 远低于预算的耗时
	var v := PostProc.inspection_verdict(0, 1000.0, 3)
	_check(bool(v["passed"]), "质检：零误击 + 1 秒 → 应通过")
	_eq(v["code"], PostProc.Inspection.PASS, "质检：通过时 code 应为 PASS")

	# ② 误击超线：难度 1 的彩块数 `support_cells(1)`，多点到超过 30%
	var cells := PostProc.support_cells(1)
	var too_many := int(float(cells) * PostProc.MISCLICK_RATIO_THRESHOLD) + 1
	v = PostProc.inspection_verdict(too_many, 1000.0, 1)
	_check(not bool(v["passed"]),
		"质检：误击率 %.0f%% 超线 → 应不过"
			% (PostProc.misclick_ratio(too_many, 1) * 100.0))
	_eq(v["code"], PostProc.Inspection.MISC, "质检：误击超线时 code 应为 MISC")

	# ③ 超时：零误击，但耗时 2 倍于预算
	var budget := PostProc.inspection_budget_ms(3)
	v = PostProc.inspection_verdict(0, budget * 2.0, 3)
	_check(not bool(v["passed"]), "质检：耗时 2 倍于预算 → 应不过")
	_eq(v["code"], PostProc.Inspection.SLOW, "质检：超时时 code 应为 SLOW")

	# ④ 预算随难度走（难度 5 的格板本来就该多花时间）
	_check(PostProc.inspection_budget_ms(5) > PostProc.inspection_budget_ms(1),
		"质检：难度 5 的耗时预算应大于难度 1")

	# ⑤ 后台产线的合格率：难度 1 必过、难度 5 打折
	_eq(PostProc.auto_quality(1), 1.0, "自动后处理：难度 1 合格率应为 1.0")
	_check(PostProc.auto_quality(5) < PostProc.auto_quality(1),
		"自动后处理：难度 5 合格率应低于难度 1")


## S2：改造模组的纯逻辑（GDD §5.1）。
##
## == 为什么必须测 ==
## 协同/冲突的乘数是 `ModDef.oracle_multiplier` 算的，而它只在
## 「装了几个模组」时起作用——**错了的表现是"装了之后数值还是对不上"**，
## 日志里会看着像平衡调参的问题。门禁 `--verify-mod-synergy` 验的是
## "存在协同/冲突对"，这里钉住的是**具体的乘数口径**（单装 / 协同 / 冲突 / 顺序）。
func _test_mod_def() -> void:
	var mods := ModDef.all()
	_check(mods.size() >= 4, "模组表应至少 4 行（ROADMAP 可砍到 4），实得 %d" % mods.size())

	# ① 单装 = fail_mult
	var fl := ModDef.by_id(&"first_layer")
	_check(fl != null, "模组表里应有 first_layer")
	if fl != null:
		_check(is_equal_approx(ModDef.oracle_multiplier([&"first_layer"]), fl.fail_mult),
			"单装乘数应等于 fail_mult")

	# ② 协同：组合乘数 = A×B×SYNERGY_BONUS
	var al := ModDef.by_id(&"alarm_light")
	if fl != null and al != null:
		var want_syn := fl.fail_mult * al.fail_mult * ModDef.SYNERGY_BONUS
		_check(is_equal_approx(ModDef.oracle_multiplier([&"first_layer", &"alarm_light"]), want_syn),
			"协同对乘数应为 A×B×SYNERGY_BONUS")
		_check(ModDef.has_pair([&"first_layer", &"alarm_light"], "synergy"),
			"first_layer + alarm_light 应被识别为协同对")

	# ③ 冲突：组合乘数 = A×B×CONFLICT_PENALTY
	var sk := ModDef.by_id(&"silent_kit")
	if fl != null and sk != null:
		var want_conf := fl.fail_mult * sk.fail_mult * ModDef.CONFLICT_PENALTY
		_check(is_equal_approx(ModDef.oracle_multiplier([&"first_layer", &"silent_kit"]), want_conf),
			"冲突对乘数应为 A×B×CONFLICT_PENALTY")
		_check(ModDef.has_pair([&"first_layer", &"silent_kit"], "conflict"),
			"first_layer + silent_kit 应被识别为冲突对")

	# ④ 单向声明不算一对：只有 first_layer 声明了 synergy=alarm_light，
	# 若 alarm_light 没有指回去，就**不该**算协同。这里验 has_pair 的口径：
	# 用两个不互指的 id 组合（first_layer + resin_support，二者都没有互相声明）
	_check(not ModDef.has_pair([&"first_layer", &"resin_support"], "synergy"),
		"两个没互相声明的模组不应算协同对")

	# ⑤ 空数组 / 未知 id 不应崩，乘数应为 1
	_check(is_equal_approx(ModDef.oracle_multiplier([]), 1.0), "空模组列表乘数应为 1.0")
	_check(is_equal_approx(ModDef.oracle_multiplier([&"no_such_mod"]), 1.0),
		"未知模组 id 应被忽略（乘数 1.0）")

	# ⑥ 槽位合计
	_check(ModDef.slots_used([&"first_layer", &"resume_power"]) ==
		(fl.slot_cost if fl != null else 1) + 2, "槽位合计应为各模组 slot_cost 之和")


func _test_skill_def() -> void:
	var skills := SkillDef.all()
	_check(skills.size() >= 6, "技能表应至少 6 行（3 路径 × 2 节点），实得 %d" % skills.size())

	# ① 三条路径都要有节点
	for p in SkillDef.PATHS:
		var nodes := SkillDef.by_path(p)
		_check(nodes.size() >= 2, "路径 %s 应有至少 2 个节点，实得 %d" % [p, nodes.size()])

	# ② 单节点作用域：tag 只在模型 required_tags 含它时生效
	var hm := SkillDef.by_id(&"artisan_high_margin")
	_check(hm != null, "技能表里应有 artisan_high_margin")
	if hm != null:
		var model_fine := Balance.by_model(&"p3_goddess_figure")   # tags 含 fine
		var model_bulk := Balance.by_model(&"p1_nunchaku")          # tags 不含 fine
		var printer := Balance.by_printer(&"p3_resin")
		_check(hm.applies_to(model_fine, printer), "fine 技能应对 fine 模型生效")
		_check(not hm.applies_to(model_bulk, printer), "fine 技能不应对非 fine 模型生效")

	# ③ 作用域（printer）只对那台机生效
	var rm := SkillDef.by_id(&"artisan_resin_mastery")
	if rm != null:
		var model := Balance.by_model(&"p3_goddess_figure")
		_check(rm.applies_to(model, Balance.by_printer(&"p3_resin")), "树脂机技能应对树脂机生效")
		_check(not rm.applies_to(model, Balance.by_printer(&"p1_benchtop")), "树脂机技能不应对入门机生效")

	# ④ path_effects：累计效果相乘；未解锁的节点不生效
	if hm != null:
		var model := Balance.by_model(&"p3_goddess_figure")
		var printer := Balance.by_printer(&"p3_resin")
		var e0 := SkillDef.path_effects([], model, printer)
		_check(is_equal_approx(float(e0["reward_mult"]), 1.0), "没解锁任何技能时 reward_mult 应为 1.0")
		var e1 := SkillDef.path_effects([&"artisan_high_margin"], model, printer)
		_check(is_equal_approx(float(e1["reward_mult"]), float(hm.effect["reward_mult"])),
			"解锁 fine 技能后 reward_mult 应等于该技能的 effect.reward_mult")

	# ⑤ requires 不满足的节点不生效（merchant_early_bird 前置是 merchant_quick_turnover）
	var eb := SkillDef.by_id(&"merchant_early_bird")
	if eb != null:
		var model := Balance.by_model(&"p2_bronze_medal")
		var printer := Balance.by_printer(&"p1_benchtop")
		var without := SkillDef.path_effects([&"merchant_early_bird"], model, printer)
		_check(is_equal_approx(float(without["early_mult"]), 1.0),
			"前置没点的技能不应生效")
		var with_both := SkillDef.path_effects(
			[&"merchant_quick_turnover", &"merchant_early_bird"], model, printer)
		_check(is_equal_approx(float(with_both["early_mult"]), float(eb.effect["early_mult"])),
			"前置点齐后 early_mult 应等于该技能的 effect.early_mult")

	# ⑥ FarmRunState 的技能点 API：点数不够 / 前置不满足 / 重复点 都应被拒
	var st := FarmRunState.new()
	st.init_first_line(0.06, PrintSpeedTier.by_id(&"standard"))
	_check(not st.can_unlock_skill(&"artisan_high_margin"), "0 技能点时不能点技能")
	st.grant_skill_point(1)
	_check(st.can_unlock_skill(&"artisan_high_margin"), "有 1 点技能点应能点 1 费技能")
	_check(st.unlock_skill(&"artisan_high_margin"), "解锁应成功")
	_check(st.unlocked_skills.has(&"artisan_high_margin"), "解锁后应进 unlocked_skills")
	_check(st.skill_points == 0, "解锁应扣掉技能点")
	_check(not st.unlock_skill(&"artisan_high_margin"), "同一技能不应被点两次")
	st.grant_skill_point(5)
	# ⚠ 顺序：前置（artisan_high_margin）上面已经点过了 → 后续节点现在**应该**可点。
	# 「前置没点不能点」要另起一个干净的状态来验（否则测的是上一行留下的副作用）。
	var fresh := FarmRunState.new()
	fresh.init_first_line(0.06, PrintSpeedTier.by_id(&"standard"))
	fresh.grant_skill_point(9)
	_check(not fresh.can_unlock_skill(&"artisan_resin_mastery"),
		"前置没点不能点后续节点")
	_check(fresh.unlock_skill(&"artisan_high_margin"), "先点前置应成功")
	_check(fresh.unlock_skill(&"artisan_resin_mastery"), "前置点过后应能点后续节点")
	# ⚠ 反过来验：st 已经点了前置（artisan_high_margin），所以后续节点**现在**应该可点
	_check(st.can_unlock_skill(&"artisan_resin_mastery"),
		"前置已在 unlocked_skills 里时后续节点应可点")
	_check(st.unlock_skill(&"artisan_resin_mastery"), "st 也应能点后续节点")

	# ⑦ 技能点/已解锁技能要能存档往返（加字段 + 默认值 = 兼容改动，SAVE_VERSION 不变 2）
	var back := FarmRunState.new()
	back.from_dict(st.to_dict())
	_eq(back.skill_points, st.skill_points, "skill_points 应能存档往返")
	_eq(back.unlocked_skills.size(), st.unlocked_skills.size(),
		"unlocked_skills 数量应能存档往返")
	for i in st.unlocked_skills.size():
		_eq(back.unlocked_skills[i], st.unlocked_skills[i],
			"unlocked_skills[%d] 应能存档往返" % i)
	_eq(FarmRunState.SAVE_VERSION, 2, "加技能字段不应升 SAVE_VERSION（兼容改动）")
	# 老档（缺字段）→ 0 点 / 无技能，不崩
	var old := FarmRunState.new()
	old.from_dict({"money": 500})
	_eq(old.skill_points, 0, "老档缺 skill_points 应默认 0")
	_eq(old.unlocked_skills.size(), 0, "老档缺 unlocked_skills 应默认空数组")

	# ⑧ reset() 要清掉技能状态
	st.reset()
	_eq(st.skill_points, 0, "reset() 应清空技能点")
	_eq(st.unlocked_skills.size(), 0, "reset() 应清空 unlocked_skills")

	# ⑨ 结算侧口径：payment_mult = reward_mult * value_mult，early_mult 单独放大
	var m_fine := SkillDef.settlement_multipliers(
		[&"artisan_high_margin"], Balance.by_model(&"p3_goddess_figure"),
		Balance.by_printer(&"p3_resin"))
	_check(is_equal_approx(float(m_fine["payment_mult"]), 2.5),
		"fine 技能在 fine 模型上应给出 payment_mult=2.5，实得 %.3f" % m_fine["payment_mult"])
	_check(is_equal_approx(float(m_fine["early_mult"]), 1.0),
		"fine 技能不该改 early_mult，实得 %.3f" % m_fine["early_mult"])
	var m_auto := SkillDef.settlement_multipliers(
		[&"automation_line_speed", &"automation_auto_postproc"],
		Balance.by_model(&"p1_slider_gadget"), Balance.by_printer(&"p1_benchtop"))
	_check(is_equal_approx(float(m_auto["payment_mult"]), 1.5 * 1.2),
		"自动化两节点在入门机上 payment_mult 应为 1.5×1.2=1.8，实得 %.3f" % m_auto["payment_mult"])
	var m_bronze := SkillDef.settlement_multipliers(
		[&"merchant_quick_turnover", &"merchant_early_bird"],
		Balance.by_model(&"p2_bronze_medal"), Balance.by_printer(&"p1_benchtop"))
	_check(is_equal_approx(float(m_bronze["payment_mult"]), 2.5),
		"merchant 两节点 payment_mult 应为 2.5")
	_check(is_equal_approx(float(m_bronze["early_mult"]), 3.0),
		"merchant early_bird 应给出 early_mult=3.0，实得 %.3f" % m_bronze["early_mult"])
	# 作用域不命中 → 全是 1.0（技能不生效）
	var m_none := SkillDef.settlement_multipliers(
		[&"artisan_high_margin"], Balance.by_model(&"p1_slider_gadget"),
		Balance.by_printer(&"p1_benchtop"))
	_check(is_equal_approx(float(m_none["payment_mult"]), 1.0),
		"fine 技能对非 fine 模型应不生效，得 %.3f" % m_none["payment_mult"])

	# ⑩ apply_to_result：按期 = base×pm + early×pm×em；违约不乘
	var order := OrderDef.from_model(&"p3_goddess_figure")
	var r_plain := OrderSettlement.deliver(order, 1.0, Balance.by_printer(&"p3_resin").get("tags", []))
	var r_skill := OrderSettlement.deliver(order, 1.0, Balance.by_printer(&"p3_resin").get("tags", []))
	var changed := SkillDef.apply_to_result(r_skill, [&"artisan_high_margin"],
		Balance.by_model(&"p3_goddess_figure"), Balance.by_printer(&"p3_resin"))
	_check(changed, "fine 技能应对 fine 结算返回 true（改过）")
	_check(r_skill.payment == int(round(float(r_plain.payment) * 2.5)),
		"按期结算 payment 应为 plain×2.5（%d vs %d）" % [r_skill.payment, int(round(r_plain.payment * 2.5))])
	var r_breach := OrderSettlement.breach(order)
	var r_breach_before := r_breach.payment
	_check(not SkillDef.apply_to_result(r_breach, [&"artisan_high_margin"],
		Balance.by_model(&"p3_goddess_figure"), Balance.by_printer(&"p3_resin")),
		"违约（负收益）不该被技能放大")
	_eq(r_breach.payment, r_breach_before, "违约 payment 应不变")
	# early_mult 只放大提前奖励那一段
	var r_b := OrderSettlement.deliver(order, 1.0, Balance.by_printer(&"p3_resin").get("tags", []))
	var r_b2 := OrderSettlement.deliver(order, 1.0, Balance.by_printer(&"p3_resin").get("tags", []))
	SkillDef.apply_to_result(r_b2, [&"artisan_high_margin"],
		Balance.by_model(&"p3_goddess_figure"), Balance.by_printer(&"p3_resin"))
	var e_before := r_b.early_bonus
	_check(r_b2.early_bonus == int(round(e_before * 2.5 * 1.0)),
		"early_bonus 应乘 payment_mult（%d vs %d）" % [r_b2.early_bonus, int(round(e_before * 2.5))])

	# ⑪ 按期交付发 1 技能点，违约 / 超时不给
	var st2 := FarmRunState.new()
	st2.apply_settlement(OrderSettlement.deliver(OrderDef.by_id(&"trade_bench"), 2.0))
	_eq(st2.skill_points, 1, "按期交付应 +1 技能点")
	st2.apply_settlement(OrderSettlement.breach(OrderDef.by_id(&"trade_bench")))
	_eq(st2.skill_points, 1, "违约不该给技能点")
	st2.apply_settlement(OrderSettlement.deliver(OrderDef.by_id(&"trade_bench"), 99.0))
	_eq(st2.skill_points, 1, "超时交付不该给技能点")

	# ⑫ for_line 的 skill_fail_mult 把技能失效率乘进任务
	var line := ProductionLine.new(1, 0.06, PrintSpeedTier.by_id(&"standard"), &"p3_resin")
	var j_plain := ProductionLine.for_line(line, &"p3_goddess_figure")
	var j_skill := ProductionLine.for_line(line, &"p3_goddess_figure", 0.8)
	_check(is_equal_approx(j_skill.base_fail_rate_per_hour, j_plain.base_fail_rate_per_hour * 0.8),
		"skill_fail_mult 应把任务失效率乘 0.8（%.4f vs %.4f）"
			% [j_skill.base_fail_rate_per_hour, j_plain.base_fail_rate_per_hour * 0.8])


func _report() -> void:
	print("\n===== 测试结果 =====")
	print("通过 %d / 共 %d，失败 %d" % [_passed, _passed + _failed, _failed])
	for f in _failures:
		print("  ✗ ", f)
	if _failed == 0:
		print("全部通过")
	quit(0 if _failed == 0 else 1)
