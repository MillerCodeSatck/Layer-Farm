# SPDX-License-Identifier: GPL-3.0-or-later
## PrintJob 核心逻辑单测（GUT）。不依赖任何 UI / 场景。
extends GutTest

const TIER_STD := &"standard"


func _make_job(layers: int = 100, spl: float = 1.0, fail: float = 0.0) -> PrintJob:
	var job := PrintJob.new(layers, spl, fail)
	var rng := RandomNumberGenerator.new()
	rng.seed = 12345
	job.set_rng(rng)
	return job


func test_starts_idle_and_progress_zero() -> void:
	var job := _make_job()
	assert_eq(job.state, PrintJob.State.IDLE, "初始应为 IDLE")
	assert_eq(job.progress_ratio(), 0.0, "初始进度应为 0")
	assert_eq(job.current_layer(), 0, "初始层号应为 0")


func test_advance_reaches_done_without_failure() -> void:
	var job := _make_job(10, 1.0, 0.0)
	job.start()
	job.advance(20.0, PrintSpeedTier.by_id(TIER_STD))
	assert_eq(job.state, PrintJob.State.DONE, "无失败率时应完成")
	assert_eq(job.progress_ratio(), 1.0, "进度应满")
	assert_eq(job.current_layer(), 10, "层号应等于总层数")


func test_speed_multiplier_shortens_time() -> void:
	# 同样推进 5 游戏秒：标准档走 5 层，过载档(1.8×)走 9 层
	var std_job := _make_job(100, 1.0, 0.0)
	std_job.start()
	std_job.advance(5.0, PrintSpeedTier.by_id(&"standard"))

	var od_job := _make_job(100, 1.0, 0.0)
	od_job.start()
	od_job.advance(5.0, PrintSpeedTier.by_id(&"overdrive"))

	assert_eq(std_job.current_layer(), 5, "标准档 5 秒应完成 5 层")
	assert_eq(od_job.current_layer(), 9, "过载档 5 秒应完成 9 层（1.8×）")
	assert_gt(od_job.current_layer(), std_job.current_layer(), "过载应更快")


func test_guaranteed_failure_stops_progress() -> void:
	# 极高失败率：必须在完成前进入 FAILED，且 failure_layer 有效
	var job := _make_job(1000, 1.0, 1.0e9)
	job.start()
	job.advance(5.0, PrintSpeedTier.by_id(TIER_STD))
	assert_eq(job.state, PrintJob.State.FAILED, "必然失败时应进入 FAILED")
	assert_between(job.failure_layer, 1, 1000, "失败层号应在合法区间")
	assert_lt(job.progress_ratio(), 1.0, "失败时进度不应满")


func test_cannot_advance_after_done() -> void:
	var job := _make_job(5, 1.0, 0.0)
	job.start()
	job.advance(100.0, PrintSpeedTier.by_id(TIER_STD))
	var before := job.progress_ratio()
	var changed := job.advance(10.0, PrintSpeedTier.by_id(TIER_STD))
	assert_false(changed, "完成后再推进应返回 false")
	assert_eq(job.progress_ratio(), before, "完成后进度不应变化")


func test_advance_without_rng_is_rejected() -> void:
	var job := PrintJob.new(10, 1.0, 0.0)
	job.start()
	# 未注入 rng：应报错并返回 false，不允许在不确定随机源下运行
	var changed := job.advance(1.0, PrintSpeedTier.by_id(TIER_STD))
	assert_false(changed, "无 rng 时应拒绝推进")


func test_tier_presets_are_complete() -> void:
	var tiers := PrintSpeedTier.presets()
	assert_eq(tiers.size(), 3, "应有三档")
	assert_eq(tiers[0].id, &"standard", "第一档为标准")
	assert_eq(tiers[1].id, &"overdrive", "第二档为过载")
	assert_eq(tiers[2].id, &"silent", "第三档为静默")
	# GDD §4.1 / §10.1：过载更快但失败率显著更高；静默更慢但更安全
	assert_gt(tiers[1].speed_multiplier, tiers[0].speed_multiplier, "过载应更快")
	assert_gt(tiers[1].failure_multiplier, tiers[0].failure_multiplier, "过载应更险")
	assert_lt(tiers[2].speed_multiplier, tiers[0].speed_multiplier, "静默应更慢")
	assert_lt(tiers[2].failure_multiplier, tiers[0].failure_multiplier, "静默应更安全")


func test_by_id_falls_back_to_standard() -> void:
	var t := PrintSpeedTier.by_id(&"does_not_exist")
	assert_eq(t.id, &"standard", "未知档位应回落到标准档")
