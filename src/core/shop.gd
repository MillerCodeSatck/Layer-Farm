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
	NO_SLOT,       ## S2：模组槽位不够（或这台机已经装过同一个模组）
}

## 产线上限。UI 是 4 列并排面板（设计稿），因此上限对齐 4——
## 面板列数与可达产线数不一致的话，界面会长期有两列永远空着，
## 玩家读不出\"还能买几台\"。
const MAX_LINES := 4


static func reject_reason(state: FarmRunState, item: ShopItem,
		target_line: ProductionLine = null) -> Reject:
	if item == null:
		return Reject.ALREADY_OWNED
	if item.kind == ShopItem.Kind.BUY_PRINTER and state.line_count() >= MAX_LINES:
		return Reject.MAX_LINES
	# S2：模组的槽位校验**放在 Shop**（ROADMAP S2 原文：「不要在 UI 里算」）。
	# 没传 target_line 时退回主产线——与 `buy` 的兜底口径一致（测试/旧调用方）。
	if item.kind == ShopItem.Kind.MOD:
		var mod_line := target_line if target_line != null else _first_line(state)
		if mod_line != null and not mod_line.can_add_mod(item.mod_id):
			return Reject.NO_SLOT
	if state.money < item.price:
		return Reject.NO_MONEY
	return Reject.NONE


static func can_buy(state: FarmRunState, item: ShopItem,
		target_line: ProductionLine = null) -> bool:
	return reject_reason(state, item, target_line) == Reject.NONE


static func reject_text(r: Reject) -> String:
	match r:
		Reject.NO_MONEY: return "余额不足"
		Reject.ALREADY_OWNED: return "已拥有"
		Reject.MAX_LINES: return "已达产线上限"
		Reject.NO_SLOT: return "槽位不足（或这台机已装过该模组）"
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
	# ⚠ 槽位校验要带上 `target_line`：模组是「装到这台机上」的，
	# 槽位是**这台机**的。忘了传就会用主产线去判，玩家给 2 号买会被判成
	# "1 号还有槽"或"1 号没槽"——两种都错，而且不会报错。
	if not can_buy(state, item, target_line):
		return false

	state.money -= item.price
	state.total_spent += item.price
	state.record_purchase(item.id)

	match item.kind:
		ShopItem.Kind.BUY_PRINTER:
			# S1：把商品上的 `printer_id` 传给 add_line。
			# 以前这里只传档位，于是**不管买哪件，买到的都是第一号机型**——
			# 而面板如实显示"又是入门机"，看起来像"新机型还没做"，
			# 而不是"买了但没买到"。
			# 商品没写 printer_id（旧测试/旧数据）时退回默认机型，行为与 S1 之前一致。
			state.add_line(tier_for_new_line, -1.0, item.printer_id)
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
		ShopItem.Kind.MOD:
			# S2：装到被指定的那台机上。槽位在 `can_buy` 里已经验过
			# （`ProductionLine.can_add_mod`），这里再调一次只是走唯一入口。
			var mod_line := target_line if target_line != null else _first_line(state)
			if mod_line != null:
				mod_line.add_mod(item.mod_id)
	return true


static func _first_line(state: FarmRunState) -> ProductionLine:
	return state.lines[0] if not state.lines.is_empty() else null


## 每完成一单消耗一卷耗材。返回是否真消耗了（没有料则为 false）。
##
## 耗材是本轮唯一会"耗尽"的资源：它在逼玩家把一部分收入投回生产，
## 而不是全部攒着买机器。
##
## ⚠ **G2 起交付不再调用它**——耗材改为"开工时预扣"（见 `start_job`）。
## 保留这个函数是因为它仍是"从库存扣一卷"的唯一实现，`start_job` 就调它；
## 而且历史上交付路径曾漏掉扣料，留个可单独断言的函数比到处写 `-= 1` 好。
## 若将来又有人在交付路径上加一行 `consume_filament`，就是**双重扣料**——
## `_test_filament_charged_once_per_job` 会抓。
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


## 开工被拒的原因
enum StartReject {
	NONE,
	NO_FILAMENT,
}


static func start_reject_text(r: StartReject) -> String:
	match r:
		StartReject.NO_FILAMENT: return "耗材用完"
	return ""


## 领料开工：**在这一刻扣掉这一单的耗材**，扣成功才算开工。
##
## == 为什么从"交付时扣"改成"开工时扣"（GDD §13.3.1 第 3 条）==
## 旧实现是开工只**检查**、交付才**扣**。于是存在一个窗口：
##
##   开工时 3 卷 → 三台机各领一件活（都检查通过，都不扣）→ 库存还是 3 →
##   第一件交付扣成 2 … 第三件交付时库存 0，但仍照常交货收钱。
##
## 更糟的是它与存档冲突：`recovery_left > 0` 的产线（模型停着、订单在走）
## 手里有一件"没付过料钱的活"。存下来再读回来，就是
## "零耗材 + 有在活"这种自相矛盾的状态——而存档无法表达"欠料"，
## 因为它不是库存里的一件东西。
##
## 预扣之后不变量变成一句话：**每一件在打的活，料都已经付过了**。
## 于是存档只要忠实记录库存数字即可，不需要额外字段。
##
## 代价是"复工"必须回滚（`rollback_start`）：
## 维修/换喷嘴/调参重打都是接着打原来那件活，料在它**第一次**开工时付过。
## 不回滚的话，每修一次就白扣一卷——玩家会看到"修好一次，料少一卷"，
## 而机器根本没打出新东西。
static func start_job(state: FarmRunState) -> StartReject:
	if not consume_filament(state):
		return StartReject.NO_FILAMENT
	return StartReject.NONE


## 把一次 `start_job` 领掉的料退回库存。
##
## 只给两类调用方用，且都必须是"这次 `start_job` 确实扣过料"的场景：
##   ① 复工（维修/换喷嘴/调参重打）—— 活是原来那件，料付过了
##   ② 开工后发现这台机本来就有活 —— 领了料却没用上，必须还回去
## 用在不该用的地方（比如交付）会造成"料越打越多"。
static func rollback_start(state: FarmRunState) -> void:
	state.filament_rolls += 1
