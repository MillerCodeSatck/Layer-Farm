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
	## 给玩家看的一句话
	var summary: String = ""


## 按期 / 超时交付的结算。
## elapsed_h = 从下单到打完整件所花掉的游戏小时数（含等待与重打）。
static func deliver(order: OrderDef, elapsed_h: float) -> Result:
	var r := Result.new()
	r.order = order
	r.delivered_h = elapsed_h
	r.on_time = elapsed_h <= order.deadline_h

	if not r.on_time:
		# 超时：客户仍收货，但只付三成五，没有提前奖励。
		# 为什么压这么低：五成时"故意拖到超时去接高报酬的展会单"比老老实实
		# 打散客单还赚（260 > 198），时限就失去意义了。现在展会超时只有 182，
		# 低于任何一张按期交付的单，玩家没有拖延的动机。
		r.payment = int(order.reward_base * 0.35)
		r.summary = "超时 %.1fh 交付，客户压价，只得 %d 元" % [
			elapsed_h - order.deadline_h, r.payment]
		return r

	# 按期：基础报酬 + 提前奖励
	var early_h := order.deadline_h - elapsed_h
	r.early_bonus = int(order.reward_base * order.early_bonus_per_hour * early_h)
	r.payment = order.reward_base + r.early_bonus
	if r.early_bonus > 0:
		r.summary = "提前 %.1fh 交付，%d 元（含奖励 %d）" % [
			early_h, r.payment, r.early_bonus]
	else:
		r.summary = "按期交付，%d 元" % r.payment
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
