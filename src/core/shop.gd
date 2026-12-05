# SPDX-License-Identifier: GPL-3.0-or-later
## 商店购买的逻辑层（P6）。决定"能不能买、买了发生什么"。
##
## 与 UI 分开的原因同 P4b：购买后的状态变化要能被单测断言，
## 而不是只能靠人点一遍看看。
class_name Shop
extends RefCounted


## 购买被拒绝的原因
enum Reject {
	NONE,
	NO_MONEY,
	ALREADY_OWNED,
	MAX_LINES,
}

## 产线上限。UI 是 4 列并排面板（设计稿），因此上限对齐 4——
## 面板列数与可达产线数不一致的话，界面会长期有两列永远空着，
## 玩家读不出\"还能买几台\"。
const MAX_LINES := 4


static func reject_reason(state: FarmRunState, item: ShopItem) -> Reject:
	if item == null:
		return Reject.ALREADY_OWNED
	if item.kind == ShopItem.Kind.BUY_PRINTER and state.line_count() >= MAX_LINES:
		return Reject.MAX_LINES
	if state.money < item.price:
		return Reject.NO_MONEY
	return Reject.NONE


static func can_buy(state: FarmRunState, item: ShopItem) -> bool:
	return reject_reason(state, item) == Reject.NONE


static func reject_text(r: Reject) -> String:
	match r:
		Reject.NO_MONEY: return "余额不足"
		Reject.ALREADY_OWNED: return "已拥有"
		Reject.MAX_LINES: return "已达产线上限"
	return ""


## 执行购买。成功返回 true。
##
## 副作用全部走 FarmRunState / ProductionLine 的方法，UI 不直接改字段——
## 保证"买了什么"只有一条路径可被测试。
##
## `target_line` 是**改造要装到哪台机**上（硬化喷嘴这类）。
## 只有像"买机器"这种自己决定落点的商品会忽略它。
## 必须显式传：以前这里写死 `lines[0]`，玩家给 2 号买喷嘴，
## 实际升级的却是 1 号——界面数字「如实」显示 1 号变强，所以不报错，
## 只是玩家做不到他想做的事。
static func buy(state: FarmRunState, item: ShopItem, tier_for_new_line: PrintSpeedTier,
		target_line: ProductionLine = null) -> bool:
	if not can_buy(state, item):
		return false

	state.money -= item.price
	state.total_spent += item.price
	state.record_purchase(item.id)

	match item.kind:
		ShopItem.Kind.BUY_PRINTER:
			state.add_line(tier_for_new_line)
		ShopItem.Kind.UPGRADE_NOZZLE:
			# 只装在被指定的那台机上。
			# 曾经这里遍历了所有产线，导致"给一台机换喷嘴"变成"全农场一起变强"——
			# 那样多买机器的意义就被抹平了。验收脚本抓到了这个 bug。
			# 修成"永远 lines[0]"是过度修正：不进则退，玩家依然无法给 2 号装。
			# 现在由调用方指明是哪台；没指明时才退回主产线（测试/旧调用方）。
			var line := target_line if target_line != null else _first_line(state)
			if line != null:
				line.multiply_fail_rate(0.75)
		ShopItem.Kind.BUY_FILAMENT:
			state.filament_rolls += 1
	return true


static func _first_line(state: FarmRunState) -> ProductionLine:
	return state.lines[0] if not state.lines.is_empty() else null


## 每完成一单消耗一卷耗材。返回是否真消耗了（没有料则为 false）。
##
## 耗材是本轮唯一会"耗尽"的资源：它在逼玩家把一部分收入投回生产，
## 而不是全部攒着买机器。
static func consume_filament(state: FarmRunState) -> bool:
	if state.filament_rolls <= 0:
		return false
	state.filament_rolls -= 1
	return true


## 能不能开工。没料就开不了工——这是耗材真正有约束力的地方。
##
## 只"消耗"不"限制"的话，耗材就只是个计数器：扣到 0 也照常打，
## 玩家永远不会为它做决定。补料那 120 元也就白设计了。
static func can_start_job(state: FarmRunState) -> bool:
	return state.filament_rolls > 0
