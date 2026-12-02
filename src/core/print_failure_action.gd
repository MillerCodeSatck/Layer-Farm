# SPDX-License-Identifier: GPL-3.0-or-later
## 失败处置（"炒面"后的四选一）的纯逻辑模型。GDD §4.1。
##
## == 为什么单独一个类 ==
## 四个选项必须"后果不同"，否则玩家不会真的做选择。这些后果全是数值：
## 花钱、耗材、失败率修正、进度保留。把它们从 UI 里拆出来，才能：
##   ① 被单测钉住（每个选项改了什么、改了多少）；
##   ② 以后被 Python 模拟器复用；
##   ③ 改平衡时不碰演出代码。
##
## 本类不引用任何 UI / 场景节点，可独立单测。
class_name PrintFailureAction
extends RefCounted

## 处置选项
enum Action {
	REPAIR,        ## 维修：花钱少，保留大部分进度，但没解决根因
	REPLACE_NOZZLE,## 换喷嘴：花钱多，永久降低该机失效率（本局有效）
	TUNE_RETRY,    ## 调参重打：不花钱，从头打；赌一次，成了永久降失效率
	ABANDON,       ## 弃单：赔违约金，立刻开下一单，进度全丢
}

## 四个选项的基准参数（GDD §4.1 的初始假设，由 P4b 试玩校准）
const REPAIR_MONEY := -40
const REPAIR_KEEP := 0.60
const REPAIR_RECOVERY := 900.0

const NOZZLE_MONEY := -120
const NOZZLE_FAIL_MULT := 0.70
const NOZZLE_RECOVERY := 120.0

const TUNE_SUCCESS_FAIL_MULT := 0.60   ## 赌赢：永久降失效率
const TUNE_FAIL_FAIL_MULT := 1.20      ## 赌输：永久升失效率
const TUNE_SUCCESS_CHANCE := 0.50
const TUNE_RECOVERY := 300.0

const ABANDON_MONEY := -80


## 选项的静态描述（不含随机结果），供 UI 在点击前展示。
static func describe(action: Action) -> PrintFailureOutcome:
	var o := PrintFailureOutcome.new()
	match action:
		Action.REPAIR:
			o.continues = true
			o.keep_progress = REPAIR_KEEP
			o.money_delta = REPAIR_MONEY
			o.recovery_game_seconds = REPAIR_RECOVERY
			o.summary = "修好继续打，进度保留 %d%%，耗材 %d 元" % [
				int(REPAIR_KEEP * 100.0), -REPAIR_MONEY]
		Action.REPLACE_NOZZLE:
			o.continues = true
			o.keep_progress = REPAIR_KEEP
			o.money_delta = NOZZLE_MONEY
			o.fail_rate_multiplier = NOZZLE_FAIL_MULT
			o.recovery_game_seconds = NOZZLE_RECOVERY
			o.summary = "换新喷嘴 %d 元，之后失效率 ×%.2f" % [
				-NOZZLE_MONEY, NOZZLE_FAIL_MULT]
		Action.TUNE_RETRY:
			o.continues = true
			o.keep_progress = 0.0
			o.money_delta = 0
			o.recovery_game_seconds = TUNE_RECOVERY
			o.is_gamble = true
			o.summary = "从头重打，%d%% 概率把失效率压到 ×%.2f，否则升到 ×%.2f" % [
				int(TUNE_SUCCESS_CHANCE * 100.0), TUNE_SUCCESS_FAIL_MULT, TUNE_FAIL_FAIL_MULT]
		Action.ABANDON:
			o.continues = false
			o.keep_progress = 0.0
			o.money_delta = ABANDON_MONEY
			o.recovery_game_seconds = 0.0
			o.summary = "赔违约金 %d 元，立刻开下一单" % [-ABANDON_MONEY]
	return o


## 结算随机结果。只有 TUNE_RETRY 会消耗 RNG。
## 返回的 Outcome 已把赌博结果写进 fail_rate_multiplier 与 summary。
static func resolve(action: Action, rng: RandomNumberGenerator) -> PrintFailureOutcome:
	var o := describe(action)
	if not o.is_gamble:
		return o
	if rng == null:
		push_error("PrintFailureAction.resolve(): 赌博选项需要注入 rng")
		return o
	if rng.randf() < TUNE_SUCCESS_CHANCE:
		o.fail_rate_multiplier = TUNE_SUCCESS_FAIL_MULT
		o.summary = "调参成了！失效率永久 ×%.2f，从头重打" % TUNE_SUCCESS_FAIL_MULT
	else:
		o.fail_rate_multiplier = TUNE_FAIL_FAIL_MULT
		o.summary = "调糟了……失效率永久 ×%.2f，从头重打" % TUNE_FAIL_FAIL_MULT
	o.is_gamble = false
	return o


static func action_name(action: Action) -> String:
	match action:
		Action.REPAIR: return "维修"
		Action.REPLACE_NOZZLE: return "换喷嘴"
		Action.TUNE_RETRY: return "调参重打"
		Action.ABANDON: return "弃单"
	return "?"


## 给 UI 用的完整列表（顺序即按钮顺序）
static func all_actions() -> Array[Action]:
	return [Action.REPAIR, Action.REPLACE_NOZZLE, Action.TUNE_RETRY, Action.ABANDON]
