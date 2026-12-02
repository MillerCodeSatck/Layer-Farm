# SPDX-License-Identifier: GPL-3.0-or-later
## 订单模板定义（GDD §6.1 orders）。
##
## == 为什么需要订单 ==
## P5 之前，打完一单什么都不发生，于是"打印得快"没有任何意义——按过载只是因为
## 画面更快。订单引入**报酬与时限**后，速度第一次有了价值，风险第一次有了代价：
## 提前交付多拿钱，超时要赔钱。
##
## 三类客户对应 GDD 的 client_type，时限刻意跨过三档打印速度的耗时：
##   标准档整单 3.00h / 过载 1.67h / 静默 3.75h
## 这样"选哪一档"才变成真问题，而不是永远按最快。
class_name OrderDef
extends Resource

## 客户类型（GDD §6.1 的 client_type）
enum ClientType {
	TRADE,      ## 散客：要求宽松，报酬一般
	ENTERPRISE, ## 企业：卡线交付，报酬稳定
	EXPO,       ## 展会：时限紧，报酬高，违约罚得狠
}

@export var id: StringName = &""
@export var display_name: String = ""
@export var client_type: ClientType = ClientType.TRADE
## 交付窗口（游戏小时）。从下单开始计时。
@export var deadline_h: float = 4.0
## 按期交付的基础报酬
@export var reward_base: int = 200
## 超时或弃单的违约金
@export var penalty: int = 80
## 提前交付奖励：每提前 1 小时额外给多少（相对 reward_base 的百分比）
## 让"按过载提前干完"真的能换钱，而不是只省时间。
@export var early_bonus_per_hour: float = 0.15
## 数量（同一订单要打几件）。原型期固定 1，字段留着与正式数据同构。
@export var qty: int = 1


static func client_type_name(t: ClientType) -> String:
	match t:
		ClientType.TRADE: return "散客"
		ClientType.ENTERPRISE: return "企业"
		ClientType.EXPO: return "展会"
	return "?"


## 三类预设定单（data/orders_p1/ 下的 .tres 从这里生成）。
##
## 时限的取法（整单标准档 3.00h、过载 1.67h）：
##   TRADE      4.0h  —— 标准档也能松快完成，静默档（3.75h）也刚好来得及
##   ENTERPRISE 3.5h  —— 标准档（3.00h）能过但没余量，维修一次就超时
##   EXPO       2.0h  —— 标准档**必然超时**，只有过载档能赶上
## 这三档让"按不按过载"第一次成为真决策：EXPO 不按就赔钱。
static func presets() -> Array[OrderDef]:
	var out: Array[OrderDef] = []

	var trade := OrderDef.new()
	trade.id = &"trade_bench"
	trade.display_name = "散客小单"
	trade.client_type = ClientType.TRADE
	trade.deadline_h = 4.0
	trade.reward_base = 180
	trade.penalty = 60
	trade.early_bonus_per_hour = 0.10
	out.append(trade)

	var ent := OrderDef.new()
	ent.id = &"enterprise_batch"
	ent.display_name = "企业批量件"
	ent.client_type = ClientType.ENTERPRISE
	ent.deadline_h = 3.5
	ent.reward_base = 300
	ent.penalty = 150
	ent.early_bonus_per_hour = 0.15
	out.append(ent)

	var expo := OrderDef.new()
	expo.id = &"expo_showpiece"
	expo.display_name = "展会样件"
	expo.client_type = ClientType.EXPO
	expo.deadline_h = 2.0
	expo.reward_base = 520
	expo.penalty = 260
	expo.early_bonus_per_hour = 0.20
	out.append(expo)

	return out


static func by_id(order_id: StringName) -> OrderDef:
	for o in presets():
		if o.id == order_id:
			return o
	return presets()[0]
