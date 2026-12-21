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
## 开局送几卷耗材，够打几单但不至于让人忘记补料
const STARTING_FILAMENT := 3

## 机型基础失败率。**已不再硬编码**：唯一出处是 data/printers.json
## （GDD §13.2 / S0）。
##
## S0 起它需要 `printer_id`：以前全项目只有一台机、只有一个失效率，
## 现在机型是一张表，这里不传 id 就等价于"问第一号机型的失效率"——
## 那正是新机被买来时的默认行为，所以默认参数留空是**对的**。
static func base_fail_rate(printer_id: StringName = &"") -> float:
	return Balance.printer_base_fail_rate(printer_id)

var money: int = STARTING_MONEY
## P6：耗材库存（卷）。每完成一单消耗 1 卷。
var filament_rolls: int = STARTING_FILAMENT
## P6：全部产线。第 0 条是开局那台，之后通过商店增加。
var lines: Array[ProductionLine] = []
## 相对机型基础失败率的累计乘数。1.0 = 原样。
##
## P6 起这只是**第一条产线**的值，真正的判定在 ProductionLine 上。
##
## Stage 4 起改为属性投影：它不再有独立存储，就是 `lines[0].fail_rate_multiplier`。
## 之前靠 `_sync_first_line()` 在三个地方手工同步（apply / apply_to_line / reset），
## 而 `apply_to_line` 又反过来从产线抄一次——两边互相抄，谁先谁后都对不上。
var fail_rate_multiplier: float:
	get:
		return lines[0].fail_rate_multiplier if not lines.is_empty() else 1.0
	set(value):
		if not lines.is_empty():
			lines[0].fail_rate_multiplier = value
## P6：已购买的商品次数，按 ShopItem.id 计
var purchase_counts: Dictionary = {}

## 统计（不参与玩法，供验收看板与测试断言）
var jobs_completed: int = 0
var jobs_failed: int = 0
var total_spent: int = 0
## P5：订单统计
var orders_delivered: int = 0
var orders_on_time: int = 0
var orders_late: int = 0
var orders_breached: int = 0
var total_earned: int = 0
## 已应用的处置次数，按 PrintFailureAction.Action 计
var action_counts: Dictionary = {}


## ⚠ 只给测试用的旧入口：**写死作用在 lines[0]**。
##
## 游戏内请一律用 `apply_to_line(outcome, line)` —— 让它自己挑产线的，
## 迟早会变成"给 2 号换喷嘴，1 号却变强了"（P6 真出过这个 bug）。
## 保留它只是因为 `tests/run_tests.gd` 里几条旧断言还在用单产线场景。
func apply(outcome: PrintFailureOutcome) -> void:
	money += outcome.money_delta
	if outcome.money_delta < 0:
		total_spent += -outcome.money_delta
	# 直接写在 lines[0] 上（属性投影），不再需要事后同步
	fail_rate_multiplier = maxf(0.01, fail_rate_multiplier * outcome.fail_rate_multiplier)


## P6：应用一次处置到**指定产线**。
##
## 与 apply() 的区别：只改那一条产线的失效率。
## 换喷嘴只影响你按下按钮的那台机器，否则"多买一台机"就变成
## "所有机器一起变强"，改造失去意义。
func apply_to_line(outcome: PrintFailureOutcome, line: ProductionLine) -> void:
	money += outcome.money_delta
	if outcome.money_delta < 0:
		total_spent += -outcome.money_delta
	if line != null:
		line.multiply_fail_rate(outcome.fail_rate_multiplier)
	# 不需要再"同步回 fail_rate_multiplier"——它读的就是 line 自己。
	# 曾经这里是 `fail_rate_multiplier = line.fail_rate_multiplier`，
	# 而 apply() 又反过来把 fail_rate_multiplier 抄进 line，两边互抄。


## P6：初始化第一条产线
##
## ⚠ 顺序：先 append 再动 fail_rate_multiplier。属性投影在 lines 为空时
## 读写都会退化成"无操作"，先写会静默丢失。
##
## S0：多一个可选的 `printer_id`。`base_fail < 0` 表示"不覆盖数值、按 id 查表"，
## 这是游戏路径；测试仍然可以给一个显式数值造对比场景。
func init_first_line(base_fail: float, tier: PrintSpeedTier,
		printer_id: StringName = &"") -> void:
	lines.clear()
	var line := ProductionLine.new(1, base_fail, tier, printer_id)
	lines.append(line)
	fail_rate_multiplier = 1.0


## P6：增加一条产线（买机器时调用）
##
## `base_fail` 默认取单一真源，而不是再写一个 0.06 字面量。
## 显式传参仍然保留：测试要造"两台机失效率不同"的场景。
##
## S0：`printer_id` 决定这台新机是**哪种机型**。传空 = 第一号机型。
## `base_fail` 传 -1（默认）表示"不要覆盖，按 printer_id 去表里取"——
## 这是商店买机的路径；若这里写死一个数字，S1 的三台机就不可能有不同失效率。
func add_line(tier: PrintSpeedTier, base_fail: float = -1.0,
		printer_id: StringName = &"") -> ProductionLine:
	var line := ProductionLine.new(lines.size() + 1, base_fail, tier, printer_id)
	lines.append(line)
	return line


func line_count() -> int:
	return lines.size()


## 面板用的产线快照（一行 = 一列）。UI 只读这个，不自己算时间。
##
## == 为什么单独做一个快照 ==
## 面板每帧刷新 4 列 × 2 行文字。若 UI 里各写一遍"剩余多少小时"的算法，
## 就会和 `ProductionLine.model_hours_left()` 慢慢走偏——
## 界面上写 1.2h、实际 0.9h 打完，这种偏差最难查。
## 所以算法留在数据层，UI 只做字符串拼装。
##
## 每项字段：
##   index      产线序号（1 起）
##   exists     是否已购买
##   model_left 模型剩余游戏小时（打印中）
##   order_name 当前订单类型名
##   order_left 订单剩余游戏小时（负数 = 已超时）
##   state      一句话状态：打印中 / 维修中 / 等料 / 空闲
func line_snapshots() -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for line in lines:
		var st := "打印中"
		if line.is_in_recovery():
			st = "维修中"
		elif line.job == null:
			st = "等料" if filament_rolls <= 0 else "空闲"
		elif line.job.state == PrintJob.State.FAILED:
			st = "炒面"
		elif line.is_idle():
			st = "空闲"
		out.append({
			"index": line.index,
			"exists": true,
			# S1：带型号名与速度倍率，面板据此显示"这台是什么机器、快多少"。
			# 型号名从机型表取（唯一真源），不在 UI 里另存一份。
			"printer_name": String(Balance.by_printer(line.printer_id).get("display_name", "")),
			"printer_speed": line.printer_speed(),
			"model_left": line.model_hours_left(),
			"order_name": line.order.display_name if line.order != null else "",
			"order_left": line.order_hours_left(),
			"state": st,
		})
	return out


## 找一条空闲产线（没在打印也没在维修）
func idle_line() -> ProductionLine:
	for line in lines:
		if not line.is_busy():
			return line
	return null


## 玩家点了第 N 列之后，到底该选中哪一条产线。
##
## UI 上"点了"和"选中了"不是一回事：
##   点未购买的列 → 不该选中它（那没有机器可以展示），保持原来的选中不变；
##   买机器后列表变长 → 保持原选中；
##   某种原因产线变少（重开一局）→ 选中的下标会越界，必须夹回合法范围。
##
## 这些规则写在数据层而不是控件里，是因为它们直接影响"渲染区显示的是哪台机"，
## 而这是本项目最容易出错的一处（见 CHANGELOG：后台产线冻结、主产线不入账）。
## 放进纯函数后能直接被单测覆盖。
##
## 返回合法的产线下标（保证 0 <= 返回值 < lines.size()）。
static func resolve_selection(current: int, clicked: int, count: int) -> int:
	if count <= 0:
		return 0
	# 点了已存在的一列：接受
	if clicked >= 0 and clicked < count:
		return clicked
	# 点了未购买的列或越界：保持原选中，但原选中本身也可能越界
	return clampi(current, 0, count - 1)


func record_purchase(item_id: StringName) -> void:
	purchase_counts[item_id] = int(purchase_counts.get(item_id, 0)) + 1


## == S5（G4）：候选订单池 ==
##
## 当前可接的几个模型（= 几张候选单）。空 = 还没生成。
##
## == 为什么存 id 而不是 OrderDef ==
## `OrderDef` 是「模型表 + 相位热度」的**快照**：相位变了，同一条模型
## 的订单内容（占比/报酬）会变。存 id 的话每次读都重新从表算，
## 相位一改立刻生效；存 OrderDef 就得手工刷新，忘了就是"数据改了没反应"。
##
## == 为什么是 3 ==
## 2 个太少（选不起来），5 个太多（读不过来）。3 是"一眼看完"的上限。
const CANDIDATE_COUNT := 3

## 当前候选（模型 id）。由 `roll_candidates()` 生成。
var candidates: Array[StringName] = []
## 当前需求相位（0..3）。每交付一单 +1 循环。
##
## == 为什么相位在**交单**时推进而不是按时间 ==
## 按时间推进的话，玩家挂机 10 分钟回来相位转了几圈，同一个模型今天划算
## 明天不划算，而"为什么变了"没有任何线索。按交单推进则是可数的：
## 你打了 4 单，相位转了一圈。玩家能自己心算。
var demand_phase: int = 0

## == S3：技能树（GDD §5.2）==
## 玩家手上的技能点（由交付订单获得，见 `grant_skill_point`）。
var skill_points: int = 0
## 已解锁的技能 id（`data/skills.json` 的 id）。
##
## == 为什么存 id 数组、不存效果数值 ==
## 与机型 / 模型 / 模组同一条纪律（G8/G9/S2）：**数值真源永远是表**。
## 存 id 的话，`skills.json` 里调了 reward_mult，旧档立刻跟着变；
## 而"玩家点了哪些技能"是局内事实，才应该存档。
var unlocked_skills: Array[StringName] = []


## 给玩家技能点（每交付一单 +1）。
func grant_skill_point(n: int = 1) -> void:
	skill_points = maxi(0, skill_points + n)


## 能不能点这个技能：存在、未解锁、技能点够、前置满足。
func can_unlock_skill(skill_id: StringName) -> bool:
	var s := SkillDef.by_id(skill_id)
	if s == null:
		return false
	if unlocked_skills.has(skill_id):
		return false
	if skill_points < s.cost:
		return false
	return s.requires_met(unlocked_skills)


## 点技能。成功返回 true（扣技能点、记入 `unlocked_skills`）。
func unlock_skill(skill_id: StringName) -> bool:
	if not can_unlock_skill(skill_id):
		return false
	var s := SkillDef.by_id(skill_id)
	skill_points -= s.cost
	unlocked_skills.append(skill_id)
	return true


## 某条路径下已解锁技能的**累计**效果（唯一口径，见 `SkillDef.path_effects`）。
## 门禁 / 模拟器 / UI 都走这里，不各自乘一遍。
func skill_effects(model_row: Dictionary, printer_row: Dictionary) -> Dictionary:
	return SkillDef.path_effects(unlocked_skills, model_row, printer_row)


## 按当前相位热度抽出 N 个候选模型。
##
## 加权抽样（Efraimidis-Spirakis）：每个模型算 `u^(1/w)` 取最大的 N 个，
## 等价于按 w 加权无放回抽样。
##
## == 为什么不是"直接取热度最高的 3 个" ==
## 那会让候选池**永远不变**——热度是 4 个相位轮转的，而玩家只会在相位里
## 看到"同样的 3 个模型反复出现"，看不出需求在变。抽样保证高热度更常出现，
## 但不独占；轮转看起来才像"市场"而不是"固定菜单"。
##
## `rng` 必须传进来（而不是内部 new 一个）：同一档重进两次候选必须相同，
## 否则"同一存档两次不同"会让任何可复现性讨论失效。
func roll_candidates(rng: RandomNumberGenerator, count: int = CANDIDATE_COUNT) -> Array[StringName]:
	var models := Balance.models()
	if models.is_empty():
		candidates = []
		return candidates
	var scored: Array = []
	for row in models:
		if not (row is Dictionary):
			continue
		var d: Dictionary = row
		var mid := String(d.get("id", ""))
		if mid.is_empty():
			continue
		var w := demand_weight(mid)
		# 权重 <= 0 的模型不进池（0 权重 = 这个相位没有需求）
		if w <= 0.0:
			continue
		# u^(1/w)：w 越大越接近 1（越容易被选中）。u 取 (0,1]。
		var u := maxf(rng.randf(), 1e-9)
		scored.append([pow(u, 1.0 / w), mid])
	# 按 score 降序取前 count 个
	scored.sort_custom(func(a, b): return a[0] > b[0])
	var out: Array[StringName] = []
	for i in range(mini(count, scored.size())):
		out.append(StringName(scored[i][1]))
	candidates = out
	return candidates


## 某个模型在当前相位的需求热度（`demand_by_phase` 里本相位那一项）。
##
## 缺失字段时返回 1.0（= 不比别人更热也不更冷），而不是 0——
## 0 会让那个模型**永远进不了候选池**，而那是个不会报错的静默消失。
func demand_weight(model_id: String) -> float:
	var row := Balance.by_model(StringName(model_id))
	var arr: Variant = row.get("demand_by_phase", [])
	if not (arr is Array):
		return 1.0
	var a: Array = arr
	if a.is_empty():
		return 1.0
	var idx := demand_phase % a.size()
	return maxf(0.0, float(a[idx]))


## 相位推进（交单时调用）。
func advance_demand_phase() -> void:
	demand_phase += 1


## 接单：把选中的模型变成 `line` 上的订单。
##
## 这里必须**同时**把 `line.model_id` 设过去——只设 `line.order` 而不设
## `model_id` 的话，`ProductionLine.for_line` 会按 model_id 造任务，
## 而界面显示的是 order 的模型名：**打印的不是你接的那件**。
## 这个分裂在 S5 之前就存在过（model_id 永远停在默认第一号，
## 而 order 在轮转），只是当时 1 个模型看不出来。
func accept_candidate(line: ProductionLine, model_id: StringName) -> bool:
	if line == null or not candidates.has(model_id):
		return false
	line.model_id = model_id
	line.order = OrderDef.from_model(model_id)
	line.elapsed_h = 0.0
	candidates.erase(model_id)
	return true


## S8：从候选池里**取走**一张卡（不接到任何产线上）。
##
## == 为什么要把「取卡」与「接单」拆开 ==
## 拖拽式接单的语义是：**候选池是牌堆，拖到机器 = 把这张牌放到那台机的
## 订单列表**。牌堆里被拖走的那一张必须从池里消失（否则一张牌能被拖
## 给三台机）。而 `accept_candidate` 的语义是「直接变成这台机正在打的单」
## ——它同时设 `model_id` / `order` / `elapsed_h`，那是「接手开打」，
## 不是「入队」。
##
## 两个语义现在都是合法路径：`accept_candidate` 留给「立即开打」的
## 直接调用（Q/W/E 快捷键 / 门禁），`take_candidate` 给拖拽入队用。
func take_candidate(model_id: StringName) -> bool:
	if not candidates.has(model_id):
		return false
	candidates.erase(model_id)
	return true


## 首次生成候选（开局/读档缺候选时）。
func ensure_candidates(rng: RandomNumberGenerator) -> void:
	if candidates.is_empty():
		roll_candidates(rng)


func record_action(action: int) -> void:
	action_counts[action] = int(action_counts.get(action, 0)) + 1


## 应用一次订单结算。返回本次净收益（供 UI 直接显示）。
##
## 单独一个入口而不是让 UI 自己改 money，是为了让"结算"只有一条路径可被测试。
func apply_settlement(r: OrderSettlement.Result) -> int:
	money += r.payment
	if r.payment > 0:
		total_earned += r.payment
	elif r.payment < 0:
		total_spent += -r.payment

	if r.breached:
		orders_breached += 1
	else:
		orders_delivered += 1
		if r.on_time:
			orders_on_time += 1
			# S3：按期交付 = +1 技能点。**唯一发点**（违约 / 超时不给——
			# 否则玩家可以靠超时或弃单刷技能点）。
			grant_skill_point(1)
		else:
			orders_late += 1
	return r.payment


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
	filament_rolls = STARTING_FILAMENT
	lines.clear()
	fail_rate_multiplier = 1.0
	jobs_completed = 0
	jobs_failed = 0
	total_spent = 0
	total_earned = 0
	orders_delivered = 0
	orders_on_time = 0
	orders_late = 0
	orders_breached = 0
	action_counts.clear()
	# S5（G4）：候选池与相位也要复位。忘记清的话，`reset()` 后
	# `ensure_candidates` 会觉得"已经有候选了"而不重抽，玩家重开一局
	# 看到的还是上一局那 3 张。
	candidates.clear()
	demand_phase = 0
	# S3：技能点与已解锁技能也要复位（同一条理由：不清的话重开一局
	# 会看到上一局点过的技能）。
	skill_points = 0
	unlocked_skills.clear()


# --- 存档（G2，GDD §13.3）-----------------------------------------------------
#
# 这里只负责"把一局的状态摊平成 Dictionary 再收回来"，**不碰文件、不碰路径**。
# 落盘在 SaveGame 里。分开的理由和 Balance/模拟器一样：数据形状要能被单测
# 逐字段断言，而文件操作要能被门禁注入坏数据。
#
# ⚠ 只存 `layer_progress` 与 `elapsed_game_seconds`，**不存 RNG 内部状态**。
# 这是口径 C 下的刻意选择（GDD §13.3.2），不是漏了：
# RNG 只影响"重进之后"的失败判定，不影响任何已发生的进度。
# 存 RNG 是为了让"重放"逐位一致，原型不需要重放。
# 如果哪天有人为了"重现 bug"想加它，请先读 GDD §13.3.1 第 1 条。

## 存档格式版本。**改动字段语义时必须 +1**（不是加字段就必须 +1：
## 加字段且给了默认值属于兼容改动；改语义、改单位、改含义必须升版本）。
##
## v1 → v2（S4，2026-12-16）：`PrintJob.State.DONE` 的语义从「可以收钱」
## 变成「可以开始后处理」。产线多了 `postproc_pending` 标记——
## **有默认值（false）本身是兼容改动**，但语义变了：
## v1 里的 `DONE` 产线读进 v2 会立刻被结算（少了后处理），
## 而 v2 里的「待后处理」读进 v1 会被当成空闲立刻开下一单。
## 两边都是**静默的行为差异**，不是字段缺失——所以必须升版本，不能靠默认值兜。
const SAVE_VERSION := 2

## 全局字段 + 统计字段。产线列表由 `lines_to_array` 单独处理。
func to_dict() -> Dictionary:
	return {
		"money": money,
		"filament_rolls": filament_rolls,
		"jobs_completed": jobs_completed,
		"jobs_failed": jobs_failed,
		"total_spent": total_spent,
		"total_earned": total_earned,
		"orders_delivered": orders_delivered,
		"orders_on_time": orders_on_time,
		"orders_late": orders_late,
		"orders_breached": orders_breached,
		# Dictionary 必须转成可序列化的普通类型：StringName 键在 JSON 里会变成
		# 字符串，回读时用 `int()` 转回枚举值，这里统一存成 "3" 这样的字符串键。
		"purchase_counts": _counts_to_dict(purchase_counts),
		"action_counts": _counts_to_dict(action_counts),
		# S5（G4）：候选池与需求相位。**必须存**：
		# 不存候选，读档后玩家会看到一轮全新的候选（"我昨天没选的那张去哪了"），
		# 而候选是 `rng` 抽出来的——只要 seed 回灌就能重现，但前提是
		# `demand_phase` 也在档里。两者缺一，读档的候选就是另一组。
		"candidates": _sn_to_arr(candidates),
		"demand_phase": demand_phase,
		# S3：技能点 + 已解锁技能。**加字段 + 给默认值（0 / 空数组）= 兼容改动
		# → SAVE_VERSION 不升**（与 S2 的 `mods`、S5 的 `candidates` 同一条判据）。
		"skill_points": skill_points,
		"unlocked_skills": _sn_to_arr(unlocked_skills),
	}


## `Array[StringName]` 在 JSON 里直接写会变成字符串数组，回读要转回 StringName。
static func _sn_to_arr(src: Array[StringName]) -> Array:
	var out: Array = []
	for x in src:
		out.append(String(x))
	return out


static func _arr_to_sn(src: Variant) -> Array[StringName]:
	var out: Array[StringName] = []
	if src is Array:
		for x in (src as Array):
			out.append(StringName(String(x)))
	return out


## 从存档恢复。**缺字段用默认值，绝不整体失败**（GDD §13.3.2 的写入门禁）。
##
## == 为什么每条都包一层 int()/float() ==
## JSON 里所有数字都会变成 float。money 读回来是 500.0，直接赋给 int 字段
## 在 GDScript 里会**静默截断**（500.0 → 500 看起来没事），
## 但 `st.money == 500` 这种字面量比较在 float 下可能因为 499.99999 而失败。
## 显式转换把"JSON 没有整型"这件事收在一个地方。
func from_dict(d: Dictionary) -> void:
	money = int(d.get("money", STARTING_MONEY))
	filament_rolls = int(d.get("filament_rolls", STARTING_FILAMENT))
	jobs_completed = int(d.get("jobs_completed", 0))
	jobs_failed = int(d.get("jobs_failed", 0))
	total_spent = int(d.get("total_spent", 0))
	total_earned = int(d.get("total_earned", 0))
	orders_delivered = int(d.get("orders_delivered", 0))
	orders_on_time = int(d.get("orders_on_time", 0))
	orders_late = int(d.get("orders_late", 0))
	orders_breached = int(d.get("orders_breached", 0))
	purchase_counts = _counts_from_dict(d.get("purchase_counts", {}))
	action_counts = _counts_from_dict(d.get("action_counts", {}))
	# S5（G4）：缺候选 = 老档（v1）→ 空数组，由 `ensure_candidates` 在用到时现抽。
	# 这与"缺字段用默认值"一致：不崩，也不假装记得玩家昨天看到的是哪 3 张。
	candidates = _arr_to_sn(d.get("candidates", []))
	demand_phase = int(d.get("demand_phase", 0))
	# S3：缺字段 = 老档 → 0 点技能 / 没点过任何技能（与「缺字段用默认值」一致）。
	skill_points = int(d.get("skill_points", 0))
	unlocked_skills = _arr_to_sn(d.get("unlocked_skills", []))
	# lines 由调用方（SaveGame）恢复后再 append 进来；这里清空避免叠加。
	lines.clear()


## 统计字典的键可能是 StringName / int，统一转成字符串再存。
static func _counts_to_dict(src: Dictionary) -> Dictionary:
	var out: Dictionary = {}
	for k in src:
		out[str(k)] = int(src[k])
	return out


## 读回时恢复成"整数键"——action_counts 的键是枚举值。
## 判断依据：字符串能不能解析成整数。解析不了就保留字符串（如商品 id）。
static func _counts_from_dict(src: Variant) -> Dictionary:
	var out: Dictionary = {}
	if not (src is Dictionary):
		return out
	var d: Dictionary = src
	for k in d:
		var key: Variant = k
		var s := str(k)
		if s.is_valid_int():
			key = s.to_int()
		out[key] = int(d[k])
	return out
