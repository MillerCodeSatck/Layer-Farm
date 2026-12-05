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
}

var id: StringName = &""
var display_name: String = ""
var kind: Kind = Kind.BUY_PRINTER
var price: int = 0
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
	return "?"


## 在售清单。价格按"打几单能赚回来"推导，见下方注释。
##
## 订单收益基准（P5 实测）：散客 180—198 / 企业 300—322 / 展会 520—554。
## 一单平均约 300 元。
static func catalog() -> Array[ShopItem]:
	var out: Array[ShopItem] = []

	var p2 := ShopItem.new()
	p2.id = &"printer_second"
	p2.display_name = "二手入门机 · 二号"
	p2.kind = Kind.BUY_PRINTER
	p2.price = 900
	p2.decision_change = "从「一单一次决策」变成「两条产线抢同一段时间」"
	p2.effect_text = "多一条产线，两台机各自选档位、各自可能炒面"
	out.append(p2)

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

	return out


static func by_id(item_id: StringName) -> ShopItem:
	for i in catalog():
		if i.id == item_id:
			return i
	return null
