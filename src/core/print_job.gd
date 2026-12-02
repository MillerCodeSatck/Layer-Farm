# SPDX-License-Identifier: GPL-3.0-or-later
## 单次打印任务的纯逻辑模型：层数推进 + 失败判定。
##
## 设计约束（GDD §7.1）：本类不引用任何 UI / 场景节点，可独立单测；
## 数值全部由外部注入（模型定义 + 机型基础失败率），不在此硬编码。
class_name PrintJob
extends RefCounted

## 任务状态
enum State {
	IDLE,      ## 未开始
	PRINTING,  ## 打印中
	DONE,      ## 完成
	FAILED,    ## 炒面
}

## 每"秒"（游戏时间）代表的层进度由 seconds_per_layer 换算
var total_layers: int = 1
var seconds_per_layer: float = 0.05
var base_fail_rate_per_hour: float = 0.012

var state: State = State.IDLE
var layer_progress: float = 0.0          ## 已完成的层数（浮点，用于插值）
var elapsed_game_seconds: float = 0.0    ## 已消耗的游戏时间
var failure_layer: int = -1              ## 失败发生的层号（-1 表示未失败）
var rng: RandomNumberGenerator

## 失败回调：(layer_index) -> void
signal failed_at_layer(layer_index: int)
signal layer_completed(layer_index: int)
signal finished


func _init(p_total_layers: int, p_seconds_per_layer: float, p_fail_rate_per_hour: float) -> void:
	total_layers = maxi(1, p_total_layers)
	seconds_per_layer = maxf(0.001, p_seconds_per_layer)
	base_fail_rate_per_hour = maxf(0.0, p_fail_rate_per_hour)


## 注入可复现的随机源，保证平衡模拟与实机一致（GDD §7.1）
func set_rng(p_rng: RandomNumberGenerator) -> void:
	rng = p_rng


func start() -> void:
	state = State.PRINTING
	layer_progress = 0.0
	elapsed_game_seconds = 0.0
	failure_layer = -1


## 推进 dt 游戏秒。返回是否发生了状态变化（用于 UI 刷新）。
func advance(delta_game_seconds: float, tier: PrintSpeedTier) -> bool:
	if state != State.PRINTING:
		return false
	if delta_game_seconds <= 0.0:
		return false
	if rng == null:
		push_error("PrintJob.advance(): rng 未注入，拒绝在不确定的随机源下运行")
		return false

	var before_layers := int(layer_progress)
	var real_seconds := delta_game_seconds * tier.speed_multiplier
	elapsed_game_seconds += real_seconds

	# 逐层推进。关键：失败判定必须"每层恰好一次"，不能每帧一次。
	#
	# 曾经的 bug：while 循环每执行一步就判定一次，而一帧只推进 0.028 层，
	# 于是判定次数 = 帧数（约 6659）而不是层数（180），把炒面率从 16.5%
	# 放大到 99.87%。实机表现为"标准档十次十次炒面"。
	# 修法：只在 layer_progress 跨过整数边界（= 一层打完）时判定。
	var layers_to_advance := real_seconds / seconds_per_layer
	var layer_hours := (seconds_per_layer / tier.speed_multiplier) / 3600.0
	var p_fail := base_fail_rate_per_hour * tier.failure_multiplier * layer_hours

	while layers_to_advance > 0.0 and state == State.PRINTING:
		var frac_into_layer := fposmod(layer_progress, 1.0)
		var step := minf(layers_to_advance, 1.0 - frac_into_layer)
		# 浮点误差可能让 (1.0 - frac) 归零却仍需求推进 -> 直接补齐到下一层边界，
		# 否则 layers_to_advance 不减，while 死循环。
		if step <= 0.0:
			step = minf(layers_to_advance, 1.0)

		var prev_layer := int(floor(layer_progress))
		layer_progress += step
		layers_to_advance -= step

		var done_layer := int(floor(layer_progress))
		if done_layer <= prev_layer:
			continue  # 本步没有打完整层，不判定

		before_layers = done_layer
		layer_completed.emit(done_layer)

		# 一层打完 -> 恰好一次失败判定
		if rng.randf() < p_fail:
			state = State.FAILED
			failure_layer = clampi(done_layer, 1, total_layers)
			failed_at_layer.emit(failure_layer)
			return true

		if layer_progress >= float(total_layers):
			layer_progress = float(total_layers)
			state = State.DONE
			finished.emit()
			return true

	return int(layer_progress) != before_layers


## 完成度 0..1，供演出层插值
func progress_ratio() -> float:
	return clampf(layer_progress / float(total_layers), 0.0, 1.0)


func current_layer() -> int:
	return clampi(int(floor(layer_progress)), 0, total_layers)


func is_active() -> bool:
	return state == State.PRINTING


## 标准档下完成整个任务所需游戏秒数（用于 UI 预估）
func estimated_seconds() -> float:
	return float(total_layers) * seconds_per_layer
