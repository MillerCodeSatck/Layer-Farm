# SPDX-License-Identifier: GPL-3.0-or-later
## 订单交付结算（P5）。纯逻辑，不引用 UI / 场景，可独立单测。
##
## == 结算规则 ==
##   按期交付  reward_base，并加提前奖励
##   超时交付  只得 reward_base 的一半（客户仍收货，但压价），不倒扣
##   违约/弃单 倒扣 penalty
## 炒面导致重打时，时间照样流逝——所以失败不仅浪费时间，还可能让订单从
## "按期"滑到"超时"。这让 P4b 的四选一第一次和钱挂上钩。
class_name OrderSettlement
extends RefCounted


## 结算结果。金额与结论文本一起返回，UI 直接显示，测试直接比对数值。
class Result:
	extends RefCounted
	var order: OrderDef
	## 实际交付时刻（游戏小时，从下单起算）
	var delivered_h: float = 0.0
	## 是否按期
	var on_time: bool = true
	## 是否违约（未交付就放弃）
	var breached: bool = false
	## 净收益（正=赚，负=赔）
	var payment: int = 0
	## 提前奖励部分（已含在 payment 里，单列供 UI 说明）
	var early_bonus: int = 0
	## 接单的那台机干不了这件活（工艺不符，S1）。此时报酬按 OFF_SPEC_PAY_RATIO 折算。
	var off_spec: bool = false
	## 给玩家看的一句话
	var summary: String = ""


## 把**现实流逝**换算成订单计时用的游戏小时。
##
## == 只认钟表，不认档位 ==
## `elapsed_h` 记的是"这单从下单到现在过了多久"，是钟表时间。
## 钟表时间只有一个流速，跟机器开多快**无关**。
##
## == 曾经错在这里 ==
## 早先两处都写成 `elapsed_h += game_sec * tier.speed_multiplier / 3600`。
## 漏乘 3600 是一个错，但更根本的错是**乘了 speed_multiplier**：
## 过载档（×1.8）会让**订单流速**也变成 1.8 倍，于是打印机快了 1.8 倍，
## 订单时限却走得比打印还快——切过载反而更容易超时。
## 静默档（×0.8）则相反，显示"还剩 3h"却永远打不完。
##
## 档位的收益**已经**由 `PrintJob.advance()` 内部乘 speed_multiplier 兑现了
## （每层更快 = 少花钟表时间）。这里再乘一次是重复计算，而且方向是反的。
##
## 一切"经过多少小时"的累加都必须走这个函数，别再手写 `/ 3600.0`。
static func elapsed_hours(real_delta_seconds: float, game_seconds_per_real_second: float) -> float:
	return real_delta_seconds * game_seconds_per_real_second / 3600.0


## 按期 / 超时交付的结算。
## elapsed_h = 从下单到打完整件所花掉的游戏小时数（含等待与重打）。
##
## `printer_tags` 是**接这单的那台机**的工艺标签（S1）。
## 缺省空数组 = 不检查工艺，等价于 S1 之前的行为——这样所有旧调用方与旧测试
## 都不必改，而游戏路径会显式传进来。
##
## == 干不了这单会怎样 ==
## 不拦着不让接（那需要选单界面，属于 S5 的 G4），而是在结算时压价到
## `OFF_SPEC_PAY_RATIO`：客户收到的东西不对，只付四分之一。
## 这样"用快机器硬吃精细单"仍然可行，但**不划算**——
## 玩家能自己算出该用哪台，而不需要界面拦他。
static func deliver(order: OrderDef, elapsed_h: float,
		printer_tags: PackedStringArray = PackedStringArray()) -> Result:
	var r := Result.new()
	r.order = order
	r.delivered_h = elapsed_h
	r.on_time = elapsed_h <= order.deadline_h
	r.off_spec = not order.accepts(printer_tags)
	var ratio := order.pay_ratio(printer_tags)

	if not r.on_time:
		# 超时：客户仍收货，但只付三成五，没有提前奖励。
		# 为什么压这么低：五成时"故意拖到超时去接高报酬的展会单"比老老实实
		# 打散客单还赚（260 > 198），时限就失去意义了。现在展会超时只有 182，
		# 低于任何一张按期交付的单，玩家没有拖延的动机。
		#
		# S1：**工艺系数必须同时压在超时上**，而且压得更狠（再乘 0.35）。
		# 只乘一次的话，会出现"干不了这活 → 故意拖到超时更划算"：
		#   黄铜件 420 × 0.25 = 105（按期但工艺不符）
		#   黄铜件 420 × 0.35 = 147（超时）
		# 玩家于是学会"接了精细单就磨到超时"——那是纯粹的反玩法。
		# `_test_late_never_beats_on_time` 会抓这种倒挂，它就是因此红的。
		r.payment = int(order.reward_base * 0.35 * ratio * (1.0 if not r.off_spec else 0.35))
		r.summary = "超时 %.1fh 交付，客户压价，只得 %d 元" % [
			elapsed_h - order.deadline_h, r.payment]
		return _append_off_spec(r)

	# 按期：基础报酬 + 提前奖励。**两段都乘工艺系数**——
	# 只压基础报酬的话，"提前干完"的奖励仍是全额，快机器硬吃精细单照样赚。
	var early_h := order.deadline_h - elapsed_h
	r.early_bonus = int(order.reward_base * order.early_bonus_per_hour * early_h * ratio)
	r.payment = int(order.reward_base * ratio) + r.early_bonus
	if r.early_bonus > 0:
		r.summary = "提前 %.1fh 交付，%d 元（含奖励 %d）" % [
			early_h, r.payment, r.early_bonus]
	else:
		r.summary = "按期交付，%d 元" % r.payment
	return _append_off_spec(r)


## 干不了这单时，在结论后面补一句——否则玩家只看到"钱变少了"，不知道为什么。
## 这类"数值变了但界面上找不到原因"的体验，是 P5 那一轮被批评过的原话。
static func _append_off_spec(r: Result) -> Result:
	if r.off_spec:
		r.summary += "（工艺不符，只按 %.0f%% 付）" % (OrderDef.OFF_SPEC_PAY_RATIO * 100.0)
	return r


## 违约（弃单、或明确放弃订单）。
static func breach(order: OrderDef, reason: String = "") -> Result:
	var r := Result.new()
	r.order = order
	r.on_time = false
	r.breached = true
	r.payment = -order.penalty
	r.summary = "违约，赔 %d 元%s" % [order.penalty,
		"" if reason.is_empty() else "（" + reason + "）"]
	return r


## 本次交付还能剩多少小时。用于 UI 实时倒计时。
static func hours_left(order: OrderDef, elapsed_h: float) -> float:
	return order.deadline_h - elapsed_h


## 按当前已用时间，判断按期交付需要多快。
## 返回所需的平均速度倍率（相对标准档）；> 1.8 表示过载档也追不上。
static func required_speed_mult(order: OrderDef, elapsed_h: float, full_job_h: float) -> float:
	var remain_h := hours_left(order, elapsed_h)
	if remain_h <= 0.0:
		return INF
	return full_job_h / remain_h
