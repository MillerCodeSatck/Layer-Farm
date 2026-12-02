# SPDX-License-Identifier: GPL-3.0-or-later
## 一局原型的运行状态：余额、喷嘴（失败率修正）、统计。
##
## P4b 的目的不是做完整经济，而是让"处置有代价"。因此这里只保留
## 四个选项真正会改动的量：
##   money                余额（维修/换喷嘴/弃单会扣）
##   fail_rate_multiplier 累计的永久失效率修正（换喷嘴/调参会改）
##   以及用于验收的统计（成功/失败次数、总支出）
##
## 不引用 UI，可独立单测。
class_name FarmRunState
extends RefCounted

const STARTING_MONEY := 500

var money: int = STARTING_MONEY
## 相对机型基础失败率的累计乘数。1.0 = 原样。
var fail_rate_multiplier: float = 1.0

## 统计（不参与玩法，供验收看板与测试断言）
var jobs_completed: int = 0
var jobs_failed: int = 0
var total_spent: int = 0
## 已应用的处置次数，按 PrintFailureAction.Action 计
var action_counts: Dictionary = {}


func apply(outcome: PrintFailureOutcome) -> void:
	money += outcome.money_delta
	if outcome.money_delta < 0:
		total_spent += -outcome.money_delta
	fail_rate_multiplier = maxf(0.01, fail_rate_multiplier * outcome.fail_rate_multiplier)


func record_action(action: int) -> void:
	action_counts[action] = int(action_counts.get(action, 0)) + 1


func record_completed() -> void:
	jobs_completed += 1


func record_failed() -> void:
	jobs_failed += 1


## 当前实际生效的基础失败率
func effective_fail_rate(base: float) -> float:
	return maxf(0.0, base * fail_rate_multiplier)


func is_bankrupt() -> bool:
	# 原型不做破产结算，只用于 UI 提示"你已经在亏了"
	return money < 0


func reset() -> void:
	money = STARTING_MONEY
	fail_rate_multiplier = 1.0
	jobs_completed = 0
	jobs_failed = 0
	total_spent = 0
	action_counts.clear()
