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
	CRAFTSMAN,  ## 精细活（S1）：要求特定工艺，能干的机器才有满价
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
## 这件活要求打印机能胜任哪些工艺（空 = 不限）。
##
## == 为什么需要它（S1 / 方案 A）==
## 在加这个字段之前，三类订单只比"多久能交"，而收益又只由交付耗时决定，
## 于是**速度是唯一的货币**：谁快谁赢，谁稳谁输。
## `tools/balance_sim/printer_niche_sim.py` 把这件事算死了——
## 中型机吃掉全部 9 个「档位 × 订单」组合，网格搜索 108 组参数里
## 最好的可行解只领先 1.078×，而 S1 的门禁要求 ≥1.15×。
##
## 病根不是数值没调好，是**收益模型里只有一个变量**。
## `required_tags` 引入第二个变量：**能不能干**。
## 不能干 = 报酬 × 0.25（客户压价，"这不是我要的东西"），
## 于是哪怕那台机快一倍，也不如一台能干这活的慢机器。
## 这条是"分工"能成立的前提，也是 S5 需求表的地基。
@export var required_tags: PackedStringArray = PackedStringArray()
## 干不了这件活时，报酬还剩多少。
##
## 0.25 的取法：必须**低于**任何"能干但慢"的情形，否则玩家会拿快机器硬吃。
## 具体对照见 `printer_niche_sim.py --verify` 的输出。
const OFF_SPEC_PAY_RATIO := 0.25


## 这台机能不能干这件活。
##
## `printer_tags` 用 PackedStringArray 而不是读机型：
## 这里只需要一组字符串，让订单不必认识 PrinterDef。
## 空 required_tags = 任何机器都能干（三类现有订单在 S1 之前就是这种）。
func accepts(printer_tags: PackedStringArray) -> bool:
	for need in required_tags:
		if not printer_tags.has(need):
			return false
	return true


## 报酬系数：能干 = 1.0，干不了 = OFF_SPEC_PAY_RATIO。
func pay_ratio(printer_tags: PackedStringArray) -> float:
	return 1.0 if accepts(printer_tags) else OFF_SPEC_PAY_RATIO


static func client_type_name(t: ClientType) -> String:
	match t:
		ClientType.TRADE: return "散客"
		ClientType.ENTERPRISE: return "企业"
		ClientType.EXPO: return "展会"
		ClientType.CRAFTSMAN: return "精细活"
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

	# == S1：第四单"精细件"，让"机型分工"第一次成立 ==
	#
	# 前三单都不限工艺，于是只有"谁快"有意义。这一单要求 `bronze` 工艺——
	# 只有入门机（tags 含 bronze）能干满价，另外两台接了只拿 25%。
	#
	# ⚠ 为什么不是"精细件只有树脂机能干"：
	# 实测过那条路（`printer_niche_sim.py --verify`）。若要求的是树脂机独有能力，
	# 那么剩下三张无要求的单会被**中型机全吃**——因为按 83.5% 判据反解后，
	# 中型机又快又不脆，对入门机是严格上位（扫过 speed 1.00—1.30，全是 9:0）。
	# 结果是"入门机一次都赢不了"：它从数据上就不该存在。
	#
	# 所以入门机必须有**自己独有**的活。它的定位本来就是"便宜、能干的粗活用它"，
	# 于是给它 `bronze`：老款黄铜摆件，公差松、客户不挑，但只有入门机在产。
	var bronze := OrderDef.new()
	bronze.id = &"bronze_ornament"
	bronze.display_name = "黄铜小摆件"
	bronze.client_type = ClientType.CRAFTSMAN
	bronze.deadline_h = 5.0
	bronze.reward_base = 420
	bronze.penalty = 180
	bronze.early_bonus_per_hour = 0.12
	bronze.required_tags = PackedStringArray(["bronze"])
	out.append(bronze)

	# == S1：第五单"精细件"——树脂机的主场 ==
	# 要求 `fine`，只有树脂机能干满价。时限给得很松（6.5h），
	# 因为它本来就慢（0.85×，标准档整单 3.53h）；限时太紧就变成"只有过载档能接"，
	# 那测的就不是机型分工而是档位了。
	var resin := OrderDef.new()
	resin.id = &"fine_detail"
	resin.display_name = "精细树脂件"
	resin.client_type = ClientType.CRAFTSMAN
	resin.deadline_h = 6.5
	resin.reward_base = 620
	resin.penalty = 240
	resin.early_bonus_per_hour = 0.10
	resin.required_tags = PackedStringArray(["fine"])
	out.append(resin)

	return out


static func by_id(order_id: StringName) -> OrderDef:
	for o in presets():
		if o.id == order_id:
			return o
	return presets()[0]


## == S5（G4）：订单就是「某个模型的订单」 ==
##
## `models.json` 里每个模型一行带着 `reward_base` / `deadline_h` /
## `early_bonus_per_hour` / `required_tags` / `demand_by_phase` ——
## 这五项**本来就是订单口径**（GDD §6.1），S5 只是把它们和模型放同一行。
##
## == 为什么不再另建一份 orders.json ==
## 另建一张订单表，就得给每条订单再写一遍"它是什么模型"——
## 于是模型表说 `p1_dragon_figurine` 是 180 层，订单表说它是 200 层，
## 两边都能改、都能错，而玩家看到的会是订单表的那个。
## 现在只有一行，改一次两边都变。
##
## 订单的 `id` 用模型 id（`p1_dragon_figurine`），
## 因为**一个模型在原型期只对应一种订单**；S6 之后若需要
## "同一模型的急单/慢单"，再给 `OrderDef.id` 加后缀区分。
static func from_model(model_id: StringName) -> OrderDef:
	var row := Balance.by_model(model_id)
	var o := OrderDef.new()
	o.id = StringName(String(row.get("id", "")))
	o.display_name = String(row.get("display_name", o.id))
	# 客户类型：按工艺标签推断（下单界面要显示"这是精细活"）
	var tags := _row_tags(row)
	if tags.has("fine") or tags.has("bronze"):
		o.client_type = ClientType.CRAFTSMAN
	elif tags.has("bulk"):
		o.client_type = ClientType.ENTERPRISE
	else:
		o.client_type = ClientType.TRADE
	o.deadline_h = float(row.get("deadline_h", 4.0))
	o.reward_base = int(row.get("reward_base", 200))
	o.early_bonus_per_hour = float(row.get("early_bonus_per_hour", 0.10))
	o.required_tags = tags
	# 违约金：原型的 3 张预设单里是 reward_base 的 ~1/3（180→60 / 300→150 / 520→260），
	# 这里沿用同一口径，免得模型表还要多一列"违约金"。
	o.penalty = int(round(float(o.reward_base) / 3.0))
	return o


## 模型行的 `required_tags`（JSON 里是 Array，转成 PackedStringArray）。
static func _row_tags(row: Dictionary) -> PackedStringArray:
	var out := PackedStringArray()
	var raw: Variant = row.get("required_tags", [])
	if raw is Array:
		for t in (raw as Array):
			out.append(String(t))
	return out


## 全部模型的订单，按模型表顺序（S5 的"候选池"就取这个）。
static func from_models() -> Array[OrderDef]:
	var out: Array[OrderDef] = []
	for row in Balance.models():
		if row is Dictionary:
			out.append(from_model(StringName(String((row as Dictionary).get("id", "")))))
	return out
