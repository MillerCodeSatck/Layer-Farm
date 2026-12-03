# SPDX-License-Identifier: GPL-3.0-or-later
## 一条产线 = 一台正在工作的打印机。
##
## == 为什么把"产线"独立出来 ==
## P6 之前全场只有一台机，所有状态（进度、档位、失效率）都平铺在 Demo 里。
## 买了第二台机后，这些状态必须**各自独立**：
##   · 每台机自己选档位（过载的那台可能炒面，静默的那台不会）
##   · 每台机自己的失效率修正（硬化喷嘴只装在一台上）
##   · 每台机自己的进度与订单
## 否则"多一台机"就退化成"进度条走得快一点"——正是竞品被批评的地方。
##
## 纯逻辑，不引用 UI，可独立单测。
class_name ProductionLine
extends RefCounted

## 产线序号（从 1 开始，用于展示）
var index: int = 1
## 这台机的基础失效率（来自机型数据，/小时）
var base_fail_rate: float = 0.06
## 这台机累积的失效率修正（换喷嘴 / 硬化喷嘴会改）
var fail_rate_multiplier: float = 1.0
## 当前正在打的订单；null 表示空闲
var order: OrderDef = null
## 当前订单已耗游戏小时（含维修等待）
var elapsed_h: float = 0.0
## 当前打印任务
var job: PrintJob = null
## 当前档位
var tier: PrintSpeedTier = null
## 恢复空窗剩余（游戏秒）
var recovery_left: float = 0.0


func _init(p_index: int, p_base_fail: float, p_tier: PrintSpeedTier) -> void:
	index = p_index
	base_fail_rate = p_base_fail
	tier = p_tier


## 实际生效的失效率（/小时）
func effective_fail_rate(debug_mult: float = 1.0) -> float:
	return maxf(0.0, base_fail_rate * fail_rate_multiplier * debug_mult)


func is_idle() -> bool:
	return job == null or job.state == PrintJob.State.DONE


func is_printing() -> bool:
	return job != null and job.state == PrintJob.State.PRINTING


func is_in_recovery() -> bool:
	return recovery_left > 0.0


## 这条产线当前忙不忙（打印中或维修中）
func is_busy() -> bool:
	return is_printing() or is_in_recovery()


## 按当前档位，打完剩下的层还要多少游戏小时
func model_hours_left() -> float:
	if job == null or not job.is_active():
		return 0.0
	var remain := float(job.total_layers) - job.layer_progress
	if remain <= 0.0:
		return 0.0
	var sec_per_layer := float(job.seconds_per_layer) / maxf(tier.speed_multiplier if tier else 1.0, 0.01)
	return remain * sec_per_layer / 3600.0


## 订单倒计时（负数 = 已超时）
func order_hours_left() -> float:
	if order == null:
		return 0.0
	return OrderSettlement.hours_left(order, elapsed_h)


## 换装硬化喷嘴之类：把修正乘进去
func multiply_fail_rate(m: float) -> void:
	fail_rate_multiplier = maxf(0.01, fail_rate_multiplier * m)
