# SPDX-License-Identifier: GPL-3.0-or-later
## 商店条目（P6）。纯数据 + 纯逻辑，不引用 UI，可独立单测。
##
## == 为什么需要商店 ==
## P5 之前余额只能涨不能花，于是"报价"对玩家没有意义——赚多赚少都一样。
## 商店让钱第一次能换到"改变玩法的东西"。
##
## == 商品设计的硬约束 ==
## 每件商品必须回答"它是否改变玩家的决策"，否则只是数值堆叠（GDD §8.2 闸门）。
## 见每项的 `changes_play` 与 `decision_change` 字段。
class_name ShopItem
extends RefCounted

enum Kind {
	BUY_PRINTER,    ## 增加一条产线：能同时打更多单，但要分别管理
	UPGRADE_NOZZLE, ## 永久降低本机失效率（可叠加，有衰减）
	BUY_FILAMENT,   ## 补充耗材，避免"没料可打"
	## S2：改造模组。装到**选中的那台机**上，占它的槽位（机型 .tres 的 slot_count）。
	## 效果落点是 `ProductionLine.mods` → `effective_fail_rate()`，
	## 槽位校验在 `Shop.reject_reason` → `Reject.NO_SLOT`。
	MOD,
}

var id: StringName = &""
var display_name: String = ""
var kind: Kind = Kind.BUY_PRINTER
var price: int = 0
## 买机器时这条商品对应**哪种机型**（S1）。
## 空 = 沿用第一号机型 / 与机型无关的商品。
##
## == 为什么不复用 `price` 或 `id` 去推 ==
## 商品 id 是商品 id（`printer_second`），机型 id 是机型 id（`p2_midrange`）。
## 让 `Shop.buy` 从商品 id 里"猜"机型，等于把一张映射表藏进字符串前缀——
## 改个商品名就静默买错机器。显式一个字段，读的人一眼看得出。
##
## 真源在 `data/printers.json`：这里只存 id，价格/速度/失效率都从表里取。
var printer_id: StringName = &""
## S2：买的是哪个**模组**（`data/mods.json` 的 id）。
##
## == 为什么不在商品上抄一份效果数值 ==
## 与 `printer_id` 同一条理由：商品是"卖什么"，模组的数值真源在
## `data/mods.json`（`ModDef`）。抄一份 `fail_mult` 到商品上，
## 后来调平衡时就要改两处，而"改了商品那处"和"改了表那处"看不出区别。
## 商品只存 id，`ModDef.by_id(id)` 现查。
var mod_id: StringName = &""
## 这件商品是否改变玩法（而非仅数值）。所有在售商品都必须为 true。
var changes_play: bool = true
## 一句话说明它改变了什么决策
var decision_change: String = ""
## 展示给玩家的效果说明
var effect_text: String = ""


static func kind_name(k: Kind) -> String:
	match k:
		Kind.BUY_PRINTER: return "设备"
		Kind.UPGRADE_NOZZLE: return "改造"
		Kind.BUY_FILAMENT: return "耗材"
		Kind.MOD: return "模组"
	return "?"


## 在售清单。价格按"打几单能赚回来"推导，见下方注释。
##
## 订单收益基准（P5 实测）：散客 180—198 / 企业 300—322 / 展会 520—554。
## 一单平均约 300 元。
static func catalog() -> Array[ShopItem]:
	var out: Array[ShopItem] = []

	var p2 := ShopItem.new()
	p2.id = &"printer_second"
	p2.display_name = "入门机 · 二号"
	p2.kind = Kind.BUY_PRINTER
	p2.price = 900
	p2.printer_id = &"p1_benchtop"
	p2.decision_change = "从「一单一次决策」变成「两条产线抢同一段时间」"
	p2.effect_text = "多一条产线，两台机各自选档位、各自可能炒面"
	out.append(p2)

	# == S1：另外两种机型 ==
	#
	# 价格不是"越大越贵"的线性排序，而是**回本单数**：
	#   中型机 ¥2400，快 20%、槽位 4，但失效率翻倍 → 适合冲量，炒面会更频繁
	#   树脂机 ¥1800，慢 15%、槽位 1，但能干精细件 → 精细单只有它能拿满价
	# 两者都不是"入门机的升级"，玩家得看着手头的单子挑。
	var mid := ShopItem.new()
	mid.id = &"printer_midrange"
	mid.display_name = "中型机 · 主力"
	mid.kind = Kind.BUY_PRINTER
	mid.price = 2400
	mid.printer_id = &"p2_midrange"
	mid.decision_change = "机器快 20% 但失效率翻倍：赶时限的单交给它，慢工出细活的不行"
	mid.effect_text = "多一条产线，速度 ×1.20、失效率 ×2.00；精细件只能拿 25% 报酬"
	out.append(mid)

	var resin := ShopItem.new()
	resin.id = &"printer_resin"
	resin.display_name = "树脂机 · 精细"
	resin.kind = Kind.BUY_PRINTER
	resin.price = 1800
	resin.printer_id = &"p3_resin"
	resin.decision_change = "慢但稳、且**只有它能接精细件**：精细单的活要不要专门养一台机"
	resin.effect_text = "多一条产线，速度 ×0.85、失效率 ×0.60，可接精细件"
	out.append(resin)

	var nozzle := ShopItem.new()
	nozzle.id = &"nozzle_hardened"
	nozzle.display_name = "硬化喷嘴"
	nozzle.kind = Kind.UPGRADE_NOZZLE
	nozzle.price = 420
	nozzle.decision_change = "装在哪台机上：把 ¥420 压在最有产能的那台，还是平摊"
	nozzle.effect_text = "装在你选中的那台机上，失效率 ×0.75，可与换喷嘴叠加"
	out.append(nozzle)

	var fil := ShopItem.new()
	fil.id = &"filament_roll"
	fil.display_name = "耗材 · 一卷"
	fil.kind = Kind.BUY_FILAMENT
	fil.price = 120
	fil.decision_change = "决定先补料还是先攒钱买机器"
	fil.effect_text = "+1 卷耗材，每单消耗 1 卷"
	out.append(fil)

	# == S2：改造模组商品 ==
	# **从 `data/mods.json` 现读**（`ModDef.all()`），不在这里再抄一份模组数值。
	# 表里加一行模组 → 商店自动多一件商品。抄一份的话，加模组要改两个地方，
	# 而"改了表没改商品"的症状只是「表里有但这个买不到」。
	#
	# ⚠ 顺序：接在上面 5 件之后。UI 的数字键（p1_buy_1..5）是按
	# `catalog()` 的下标绑的，插到中间会让「按 3 补料」变成买别的。
	for m in ModDef.all():
		var item := ShopItem.new()
		item.id = StringName("mod_%s" % String(m.id))
		item.display_name = m.display_name
		item.kind = Kind.MOD
		item.price = m.price
		item.mod_id = m.id
		item.decision_change = m.decision_change
		item.effect_text = "%s（占 %d 槽）" % [m.effect_text, m.slot_cost]
		out.append(item)

	return out


static func by_id(item_id: StringName) -> ShopItem:
	for i in catalog():
		if i.id == item_id:
			return i
	return null
