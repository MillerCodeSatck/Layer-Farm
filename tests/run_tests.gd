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
	_test_data_resources()
	_test_sim_matches_impl()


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


## 校验 data/prototype 下的资源能被正确解析（曾经因缺 [gd_resource] 头而静默失败）
func _test_data_resources() -> void:
	var printer: PrinterDef = load("res://data/prototype/printer_p1.tres")
	_check(printer != null, "printer_p1.tres 应能加载")
	if printer != null:
		_check(printer.base_fail_rate > 0.0, "机型基础失败率应 > 0")
		_eq(printer.slot_count, 2, "机型槽位应为 2")

	var model: ModelDef = load("res://data/prototype/model_p1.tres")
	_check(model != null, "model_p1.tres 应能加载")
	if model != null:
		_eq(model.layers, 180, "模型应为 180 层")
		_check(model.area_curve.size() >= 2, "轮廓曲线至少 2 个采样点")
		# 轮廓必须单调不增，否则中间进度会被读成"球"
		var monotonic := true
		for i in range(1, model.area_curve.size()):
			if model.area_curve[i] > model.area_curve[i - 1] + 0.0001:
				monotonic = false
				break
		_check(monotonic, "轮廓曲线必须单调不增（避免中间状态像球）")


## 防止 Python 模拟器与游戏实现脱节：
## 模拟器 tools/balance_sim/p1_tier_sim.py 里有一份档位数值副本，
## 它决定了 CI 中"GDD §10.1 判据"的结论。这里校验两边一致。
func _test_sim_matches_impl() -> void:
	var path := "res://tools/balance_sim/p1_tier_sim.py"
	if not FileAccess.file_exists(path):
		_check(false, "找不到平衡模拟器 %s" % path)
		return
	var text := FileAccess.get_file_as_string(path)
	var tiers := PrintSpeedTier.presets()
	for t in tiers:
		# 在模拟器源码中查找 "Tier(\"<id>\", \"<名>\", speed, fail, wear)"
		var needle := "Tier(\"%s\"" % String(t.id)
		var idx := text.find(needle)
		_check(idx >= 0, "模拟器缺少档位 %s" % t.id)
		if idx < 0:
			continue
		var line_end := text.find(")", idx)
		var line := text.substr(idx, line_end - idx)
		var nums := line.split(",")
		_check(nums.size() >= 5, "模拟器档位 %s 字段不足" % t.id)
		if nums.size() < 5:
			continue
		var sim_speed := float(nums[2].strip_edges())
		var sim_fail := float(nums[3].strip_edges())
		_check(is_equal_approx(sim_speed, t.speed_multiplier),
				"档位 %s 速度不一致：模拟器 %s vs 实现 %s" % [t.id, sim_speed, t.speed_multiplier])
		_check(is_equal_approx(sim_fail, t.failure_multiplier),
				"档位 %s 失败倍率不一致：模拟器 %s vs 实现 %s" % [t.id, sim_fail, t.failure_multiplier])


func _report() -> void:
	print("\n===== 测试结果 =====")
	print("通过 %d / 共 %d，失败 %d" % [_passed, _passed + _failed, _failed])
	for f in _failures:
		print("  ✗ ", f)
	if _failed == 0:
		print("全部通过")
	quit(0 if _failed == 0 else 1)
