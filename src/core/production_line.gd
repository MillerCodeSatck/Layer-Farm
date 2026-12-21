# SPDX-License-Identifier: GPL-3.0-or-later
## 一条产线 = 一台正在工作的打印机。
##
## == 为什么把"产线"独立出来 ==
## P6 之前全场只有一台机，所有状态（进度、档位、失效率）都平铺在 Demo 里。
## 买了第二台机后，这些状态必须**各自独立**：
##   · 每台机自己选档位（过载的那台可能炒面，静默的那台不会）
##   · 每台机自己的失效率修正（硬化喷嘴只装在一台上）
##   · 每台机自己的进度与订单
## 否则"多一台机"就退化成"进度条走得快一点"——正是竞品被批评的地方。
##
## 纯逻辑，不引用 UI，可独立单测。
class_name ProductionLine
extends RefCounted

## 产线序号（从 1 开始，用于展示）
var index: int = 1
## 这台机的机型 id / 当前在打的模型 id（S0 / G8 / G9）。
##
## == 为什么这两个 id 必须住在产线上 ==
## G9 指出：存档里没有 `model_id`，模型一多就读档后无法回答"这件活是哪个模型"。
## 而 `base_fail_rate` 本身是**机型**的属性、不是产线的属性——旧代码把它
## 直接抄成产线字段，等于"每台机各自记一份本该从表里查的东西"。
## 现在产线只记 id，数值一律 `Balance.by_printer/printer_id` 现查。
var printer_id: StringName = &""
var model_id: StringName = &""
## 这台机的基础失效率（来自机型数据，/小时）
##
## 默认值曾经是字面量 0.06，而"真实生效值"由 `FarmRunState.init_first_line()`
## 传入——两者默默各自成立，改一处忘一处不会有任何东西报错。
## 现在默认值也取单一真源（GDD §13.2），只剩一个数字需要维护。
##
## S0：从"全局唯一值"变成"按本机型的 id 去表里取"。`printer_id` 为空时
## 退回第一号机型——与存档兼容规则共用同一个入口（`Balance.by_printer`）。
var base_fail_rate: float:
	get:
		if _base_fail_override >= 0.0:
			return _base_fail_override
		return Balance.printer_base_fail_rate(printer_id)
## 这台机累积的失效率修正（换喷嘴 / 硬化喷嘴会改）
var fail_rate_multiplier: float = 1.0
## 当前正在打的订单；null 表示空闲
var order: OrderDef = null
## 订单列表（S8 订单拖拽）：**等着的**单，不含正在打的这一件。
##
## == 为什么是产线字段 ==
## 玩家把候选单拖到某台机上 = 「这台机按顺序打这几张」。顺序属于这台机自己的
## 排产计划（1 号打完自己的再打 2 号，或者 1 号连打三张）——它是局内事实，
## 就跟 `tier` / `mods` 一样，必须存进档。
##
## 元素是**模型 id**（不是 OrderDef）：与 `candidates` 同一条纪律——
## 数值真源永远是表，存 id 才能在 phase 变了之后立刻生效。
## 按顺序打印 = 队列头先出（`dequeue_model()`）。
var queued_models: Array[StringName] = []
## 当前订单已耗游戏小时（含维修等待）
var elapsed_h: float = 0.0
## 当前打印任务
var job: PrintJob = null
## 当前档位
var tier: PrintSpeedTier = null
## 恢复空窗剩余（游戏秒）
var recovery_left: float = 0.0
## S4：打印打完了、但还没做后处理（拆支撑）。
##
## == 为什么是产线上的一个标记，而不是 PrintJob.State 的第五个状态 ==
## ROADMAP S4 写的是「`DONE` 的语义从"可以收钱"变成"可以开始后处理"」。
## 如果在 `PrintJob.State` 里加 `AWAITING_POSTPROC`，`PrintJob.advance`
## 的三处状态判断（`state != PRINTING` 早退、`while` 循环条件、`finished`
## 信号）都要跟着改，而 `PrintJob` 是纯打印模型，不该知道后处理的存在。
##
## 挂在产线上只有一处代价：`is_idle()` 必须同时看这个标记，
## 否则「打完待处理」会被当成"空闲"，自动开工逻辑立刻把下一单顶掉。
var postproc_pending: bool = false
## S2：这台机装着的改造模组（`data/mods.json` 的 id）。
##
## == 为什么是 id 数组、不是直接存乘数 ==
## 与机型/模型同一条纪律（G8/G9）：**数值真源永远是表**。
## 存乘数的话，`mods.json` 里调了 fail_mult，旧档还是旧数字；
## 而"这台机装了哪些模组"是局内事实，才应该存档。
##
## 有副作用的地方只有一个：`effective_fail_rate()` 会乘上
## `ModDef.oracle_multiplier(mods)`。所以**装了模组之后必须重建 job**
## 才生效——不过 `for_line()` 每次都读 `effective_fail_rate()`，
## 新开的单自然带上；正在打的那件保持旧值（见 `from_dict` 里那条注释）。
var mods: Array[StringName] = []


## 显式覆盖值。< 0 表示"不覆盖，按 id 查表"。
##
## ⚠ 必须声明在 `_init` **之前**：GDScript 的字段初始化在 `_init` 之后执行，
## 若声明在后面，`_init` 里写的值会被 `= -1.0` 覆盖掉，结果是"覆盖永远不生效"——
## 而症状是测试造的两台机失效率一样，看起来像测试写错了。
var _base_fail_override: float = -1.0


## 构造（S0 起按 id 造，不再传一个裸数值）。
##
## `p_base_fail` 保留为**可选覆盖**：测试要造"两台机失效率不同"的场景时，
## 直接给值比往表里塞临时行要轻。但游戏路径一律走
## `ProductionLine.by_printer(index, printer_id, tier)`，不让 UI 去查表。
func _init(p_index: int, p_base_fail: float, p_tier: PrintSpeedTier, p_printer_id: StringName = &"") -> void:
	index = p_index
	printer_id = p_printer_id
	# 只有调用方显式覆盖时才写；否则让它走属性投影（-1 = 未覆盖）。
	# 不能写 `base_fail_rate = p_base_fail`，那样 base_fail_rate 变成有存储的
	# 普通字段，机型表改了也不会生效——G8 的问题会原样长回来。
	if p_base_fail >= 0.0:
		_base_fail_override = p_base_fail
	tier = p_tier


## 用本机型的速度造一个任务（S1）。这是**任务构造从产线出发的唯一正路**。
##
## == 为什么速度必须在这里乘，而不是在外面改 seconds_per_layer ==
## `advance()` 里已经乘过档位（`real_seconds = delta * tier.speed_multiplier`），
## 失败判定也按该档位的单层时长算。若在外面把 `seconds_per_layer` 除以机型速度，
## 层数推进变快了，但 `layer_hours` 也随之变短——**失效率被连带缩小**，
## 快机器反而更不易炒面。那是把"快"和"稳"绑在了一起，S1 的分工就不成立了。
##
## 所以正确做法是：每层时长按机型速度缩放（打印更快），
## 而 `base_fail_rate_per_hour` **原样传入**（每小时失败概率不随机型速度变）。
## 快机器的代价因此真实存在：同样的活，它在更少的钟表时间里积累失败。
##
## == 2026-12-20 重构：每层秒数从模型表搬到机型表 ==
## 时长现在是「层数（模型）× 每层秒数（机型）/ 机型速度」——快机器省时间这件事
## 第一次真的落在数字上。原来每层秒数住在 models.json 并用 10800 约束把时长钉成 3.0h。
##
## `model_id` 给的是**这条产线上的模型**——S5 起不同产线可能打不同模型。
##
## `skill_fail_mult`（S3）：已解锁技能里 `fail_mult` 的累计乘数
## （`SkillDef.settlement_multipliers(...).fail_mult`，缺省 1.0 = 没点技能）。
## 与 `mod_fail_multiplier()` 同一条纪律：**效果在造 job 时落地**，不原地改正在打的这单。
## 它是**可选的**——旧调用方（测试、验收）不传就是 1.0，行为一位不变。
static func for_line(line: ProductionLine, model_id: StringName,
		skill_fail_mult: float = 1.0) -> PrintJob:
	var row := Balance.by_printer(line.printer_id)
	var speed := maxf(float(row.get("base_speed", 1.0)), 0.01)
	var job := PrintJob.new(
			Balance.model_layers(model_id),
			Balance.printer_seconds_per_layer(line.printer_id) / speed,
			maxf(0.0, line.effective_fail_rate() * skill_fail_mult))
	return job


## 这台机型每层相对标准档的真实耗时倍率（1.0 = 与基准机相同）。
## 用于 UI 展示"这台机快多少"，与 `for_line` 用同一个来源，不会两处走偏。
func printer_speed() -> float:
	return maxf(float(Balance.by_printer(printer_id).get("base_speed", 1.0)), 0.01)

##
## 表里找不到这个 id 时 `Balance.by_printer` 会告警并退回第一行；
## `printer_id` 会被改写成表里真实存在的那个，避免存档里落下一个
## "查不到但有名字"的 id——那种 id 会让下次读档时再告警一次。
static func by_printer(p_index: int, p_printer_id: StringName, p_tier: PrintSpeedTier) -> ProductionLine:
	var row := Balance.by_printer(p_printer_id)
	var line := ProductionLine.new(p_index, -1.0, p_tier, StringName(String(row.get("id", ""))))
	return line


## 这台机型的工艺标签（S1）。**是投影，不在这里存一份**。
##
## == 结算为什么需要它 ==
## `OrderSettlement.deliver` 要判断"接这单的机器干不干得了这活"。
## 判定依据是机型表里的 `tags`，产线只记 `printer_id`——
## 把 tags 抄成产线字段，就会出现"表里改了标签、旧产线还是老一套"，
## 与 `base_fail_rate` 当初那个问题一模一样（G8）。
func tags() -> PackedStringArray:
	var raw: Variant = Balance.by_printer(printer_id).get("tags", [])
	var out := PackedStringArray()
	if raw is Array:
		for t in (raw as Array):
			out.append(String(t))
	return out


## 实际生效的失效率（/小时）
func effective_fail_rate(debug_mult: float = 1.0) -> float:
	# S2：模组的失效率乘数也算进来。**唯一实现在 `ModDef.oracle_multiplier`**——
	# 这里只转发，不在产线上再算一遍（协同要按整组算，单看一个模组算不出来）。
	return maxf(0.0, base_fail_rate * fail_rate_multiplier * mod_fail_multiplier() * debug_mult)


## S2：这台机装的模组带来的失效率乘数（1.0 = 没装 / 抵消到 1）。
func mod_fail_multiplier() -> float:
	if mods.is_empty():
		return 1.0
	return ModDef.oracle_multiplier(mods)


## S2：这台机有多少个模组槽。上限来自机型 .tres 的 `slot_count`
## （入门机 2 / 中型机 4 / 树脂机 1）。没有机型 .tres 时退回 2（入门机）。
func mod_slots() -> int:
	var row := Balance.by_printer(printer_id)
	var pid := StringName(String(row.get("id", "")))
	var def := PrinterDef.from_table(pid)
	return maxi(1, def.slot_count)


## S2：已占用的模组槽数。
func mod_slots_used() -> int:
	return ModDef.slots_used(mods)


## S2：还能不能装这个模组（槽位够 + 没装过同一个）。
func can_add_mod(mod_id: StringName) -> bool:
	if mods.has(mod_id):
		return false
	var m := ModDef.by_id(mod_id)
	if m == null:
		return false
	return mod_slots_used() + m.slot_cost <= mod_slots()


## S2：装一个模组。成功返回 true（不改 job —— 下一单自然带上）。
func add_mod(mod_id: StringName) -> bool:
	if not can_add_mod(mod_id):
		return false
	mods.append(mod_id)
	return true


## S8：把一张单放进这台机的订单列表末尾（按顺序打印）。
##
## 允许同一模型重复入队：候选池是**发牌**（同一张卡只能用一次），
## 但两个不同时间抽到的同一模型是两张独立的活。
func enqueue_model(model_id: StringName) -> void:
	if model_id.is_empty():
		return
	queued_models.append(model_id)


## S8：从订单列表头取下一张（`pop_front` 语义）。空队列返回 `&""`。
## 调用方拿它去 `_start_job_on`；返回空串 = 「这台机列表空了 → 停在空闲」。
func dequeue_model() -> StringName:
	if queued_models.is_empty():
		return &""
	return queued_models.pop_front()


## S8：订单列表长度（不包含正在打的这一件）。
func queue_size() -> int:
	return queued_models.size()


## S8：清空订单列表（弃单 / 重开一局 / 读档兜底）。
func clear_queue() -> void:
	queued_models.clear()


func is_idle() -> bool:
	# S4：「打完待后处理」**不是**空闲。只看 job.state==DONE 的话，
	# `_advance_extra_lines` 会认为这台机没事干，立刻开下一单——
	# 待处理的那件就被顶掉了（后处理小游戏永远等不到玩家点）。
	if postproc_pending:
		return false
	return job == null or job.state == PrintJob.State.DONE


## S4：这件活打完了、进入「待后处理」。
##
## 只有 `job.state == DONE` 时才允许进入。别的状态调用是**编程错误**
## （打印中/炒面都没有可拆的支撑），因此返回 false 而不是静默改标记——
## 静默改会让「打了一半就被标记待后处理」这种 bug 藏起来。
func begin_postproc() -> bool:
	if job == null or job.state != PrintJob.State.DONE:
		return false
	postproc_pending = true
	return true


## S4：后处理做完 → 这件活回到「可结算」状态（`is_idle()` 为真）。
##
## `job` 保留不动：结算要读它（`elapsed_h` 之外，`progress_ratio()` 也还在用）。
## 清标记即可，下一次 `_start_job_on` 会用新 job 整个覆盖。
func finish_postproc() -> void:
	postproc_pending = false


func is_printing() -> bool:
	return job != null and job.state == PrintJob.State.PRINTING


func is_in_recovery() -> bool:
	return recovery_left > 0.0


## 这条产线当前忙不忙（打印中或维修中）
func is_busy() -> bool:
	return is_printing() or is_in_recovery()


## 按当前档位，打完剩下的层还要多少游戏小时
func model_hours_left() -> float:
	if job == null or not job.is_active():
		return 0.0
	var remain := float(job.total_layers) - job.layer_progress
	if remain <= 0.0:
		return 0.0
	var sec_per_layer := float(job.seconds_per_layer) / maxf(tier.speed_multiplier if tier else 1.0, 0.01)
	return remain * sec_per_layer / 3600.0


## 订单倒计时（负数 = 已超时）
func order_hours_left() -> float:
	if order == null:
		return 0.0
	return OrderSettlement.hours_left(order, elapsed_h)


## 换装硬化喷嘴之类：把修正乘进去
func multiply_fail_rate(m: float) -> void:
	fail_rate_multiplier = maxf(0.01, fail_rate_multiplier * m)


## 推进这台机 game_sec 游戏秒（时钟）。
##
## == 为什么时钟必须住在这里 ==
## "推进一台机"曾经有三份实现，三份都各自累加 elapsed_h：
##   ① p1_demo._process 里的内联代码
##   ② p1_demo._advance_extra_lines(delta)        —— 收现实秒
##   ③ p1_demo._advance_extra_lines_by(game_sec)  —— 收游戏秒
## 修 bug 时只改到了 ①②，③ 里留着旧公式（乘了 speed_multiplier），
## 而且 ③ 的参数单位和另外两份不同——那个 bug 就是从单位错配里长出来的。
##
## 收敛规则：**时间累加只允许有一个实现，就放在拥有 elapsed_h 的类上**。
## 所有调用方（不管手里是现实秒还是游戏秒）都先换算成游戏秒，再调这里。
##
## 钟表时间是绝对的：乘档位只会让"开过载反而更容易超时"，
## 提速的收益已经由 job.advance(job 内部乘档位) 兑现过了。
##
## 这里**只做时间流逝该做的事**：恢复倒计时、打印推进、订单计时。
## 不碰钱、不开新单、不选失败处置——那些是策略，归调用方（UI 层）。
##
## 返回 true 表示"这一 tick 内刚好打完了"。
func tick(game_sec: float) -> bool:
	if game_sec <= 0.0:
		return false
	# 维修/恢复空窗：模型停着不动，但订单照常流逝
	if recovery_left > 0.0:
		recovery_left = maxf(0.0, recovery_left - game_sec)
		elapsed_h += game_sec / 3600.0
		return false
	if job == null or not job.is_active():
		return false
	job.advance(game_sec, tier)
	elapsed_h += game_sec / 3600.0
	return job.state == PrintJob.State.DONE


# --- 存档（G2，GDD §13.3.2）---------------------------------------------------
#
# 序列化放在字段拥有者身上，和 tick 是同一个道理：`elapsed_h`、
# `recovery_left` 住在这里，它们的"存什么、怎么恢复"就该和它们住在一起。
# 放进 FarmRunState 或 SaveGame 会让那两处不得不去读别人的私有状态。
#
# 存档里带了档位 id **和** 当时的修正倍率，两者都要存。这不是冗余：
#   · `tier` 决定速度（秒/层），加载后从单一真源读，改平衡会立刻对旧档生效——
#     这是对的，速度不影响已经打出来的层。
#   · `fail_rate_multiplier` 是**这台机身上已经发生的事**（换过喷嘴、硬化过），
#     属于局内状态而不是平衡参数，必须原样恢复，否则玩家的改装会凭空蒸发。
# 代价是：`balance_p1.json` 之后若调整档位的失效率系数，**进行中的活不会跟着变**。
# 原型期接受这一点；真要解决得存 `balance_version`，加载时版本不符就清空在打的活，
# 成本高于收益（见 CHANGELOG「本地存档（G2）」）。

func to_dict() -> Dictionary:
	return {
		"index": index,
		# S0：存机型 id / 模型 id，而不是存 base_fail_rate 那个数字。
		# 存数字的问题是"改平衡后旧档永远是旧数字"，而机型/模型的归属是
		# **局内事实**，不该随平衡表漂移。
		"printer_id": str(printer_id),
		"model_id": str(model_id),
		"tier": str(tier.id) if tier != null else "standard",
		# 仍然存一份数值快照：读档时如果表里那个 id 的失效率被改了，
		# 这里能让 `--verify-save-roundtrip` 看出差异（只诊断，不参与玩法）。
		"base_fail_rate": base_fail_rate,
		"fail_rate_multiplier": fail_rate_multiplier,
		"order_id": str(order.id) if order != null else "",
		"elapsed_h": elapsed_h,
		"recovery_left": recovery_left,
		# S4：待后处理标记。**必须存**——不存的话玩家打完一件、关掉游戏，
		# 回来发现那件活已经「可结算」了，后处理小游戏凭空跳过。
		# ROADMAP 里 S4 的 `SAVE_VERSION` 升到 2 正是因为这条语义变化。
		"postproc_pending": postproc_pending,
		# S2：模组 id 数组。**存 id 不存乘数**（数值真源在 data/mods.json）。
		# 这是「加字段 + 给默认值（空数组）」的兼容改动 → SAVE_VERSION 不升。
		"mods": mods.map(func(x): return str(x)),
		# S8：订单列表（等着的单，按顺序）。**必须存**：不存的话玩家拖完的
		# 排产计划关掉游戏就没了，回来发现队列空了。同「加字段 + 给默认值」→ 不升版本。
		"queued_models": queued_models.map(func(x): return str(x)),
		"job": _job_to_dict(),
	}


func _job_to_dict() -> Dictionary:
	if job == null:
		return {}
	return {
		"total_layers": job.total_layers,
		"seconds_per_layer": job.seconds_per_layer,
		"base_fail_rate_per_hour": job.base_fail_rate_per_hour,
		"state": _state_to_str(job.state),
		"layer_progress": job.layer_progress,
		"elapsed_game_seconds": job.elapsed_game_seconds,
		"failure_layer": job.failure_layer,
	}


static func _state_to_str(s: PrintJob.State) -> String:
	match s:
		PrintJob.State.PRINTING: return "printing"
		PrintJob.State.DONE: return "done"
		PrintJob.State.FAILED: return "failed"
	return "idle"


static func _state_from_str(s: String) -> PrintJob.State:
	match s:
		"printing": return PrintJob.State.PRINTING
		"done": return PrintJob.State.DONE
		"failed": return PrintJob.State.FAILED
	return PrintJob.State.IDLE


## 从存档恢复这条产线。**每条字段都容忍缺失**，缺了就用一个合理的默认，
## 绝不整体失败——坏档的最后一道防线是"能玩，只是差一点"，
## 而不是"弹窗报错然后什么都没有"（GDD §13.3.2）。
##
## `rng` 必须由调用方注入：`PrintJob.advance` 在没有随机源时会拒绝推进，
## 不注入的话重进后这条产线会**静默卡住**——面板显示"打印中"但永不前进。
func from_dict(d: Dictionary, rng: RandomNumberGenerator) -> void:
	index = int(d.get("index", index))
	# S0：老档没有这两个字段 → 默认第一号。这是**加字段且给默认值**的兼容改动，
	# 所以 SAVE_VERSION 不升（判据见 farm_run_state.gd:256-258）。
	#
	# 用 `Balance.default_*_id()` 而不是写死 `&"p1_benchtop"`：那条规则
	# 只能有一个出处，否则挪动表的第一行时，这里会静默指向一个不存在的 id。
	printer_id = StringName(str(d.get("printer_id", "")))
	if printer_id.is_empty():
		printer_id = Balance.default_printer_id()
	model_id = StringName(str(d.get("model_id", "")))
	if model_id.is_empty():
		model_id = Balance.default_model_id()
	tier = PrintSpeedTier.by_id(StringName(str(d.get("tier", "standard"))))
	# base_fail_rate 现在**不从这里读**了（它是机型表的投影）。
	# 老档里那个数字只作诊断：与当前表值不同说明平衡被改过，
	# 这是正常现象（速度/失效率属于"跟着平衡走"的量），不告警也不 clamp。
	# 换喷嘴累积的倍率是局内事实，必须原样恢复。
	fail_rate_multiplier = maxf(0.01, float(d.get("fail_rate_multiplier", 1.0)))
	var oid := str(d.get("order_id", ""))
	order = OrderDef.by_id(StringName(oid)) if not oid.is_empty() else null
	elapsed_h = maxf(0.0, float(d.get("elapsed_h", 0.0)))
	recovery_left = maxf(0.0, float(d.get("recovery_left", 0.0)))
	# S4：老档（v1）没有这个字段 → false。语义上「打完即结算」是 v1 的旧行为，
	# 缺字段时给出的是**旧行为**而不是新行为——这是 GDD §13.3.2
	# 「缺字段用默认值，不整体失败」的直接推论，也与 `SAVE_VERSION` 升到 2 一致：
	# v1 档被拒绝加载（`apply()` 会先看版本），所以这里其实只会读到 v2 档。
	# 留默认值是为了让「手工改过的档」「测试直接造 dict」也不崩。
	postproc_pending = bool(d.get("postproc_pending", false))
	# S2：模组。老档（v2）没有这个字段 → 空数组 = 没装模组 = 旧行为。
	# 类型/内容都容忍：不是数组就当空；数组里不是字符串的跳过。
	mods.clear()
	var raw_mods: Variant = d.get("mods", [])
	if raw_mods is Array:
		for raw in (raw_mods as Array):
			if raw is String and not (raw as String).is_empty():
				mods.append(StringName(raw as String))
	# S8：订单列表。老档没有这个字段 → 空列表 = 没有排产计划 = 停在空闲
	#（"缺字段用默认值，不整体失败"，与 mods / postproc_pending 同一条判据）。
	queued_models.clear()
	var raw_q: Variant = d.get("queued_models", [])
	if raw_q is Array:
		for raw in (raw_q as Array):
			if raw is String and not (raw as String).is_empty():
				queued_models.append(StringName(raw as String))

	var jd: Variant = d.get("job", {})
	if not (jd is Dictionary) or (jd as Dictionary).is_empty():
		job = null
		return
	var j: Dictionary = jd
	# S0：层数/每层秒数的兜底按 `model_id` 取（上面已经解析好了）。
	# 以前这里读 `Balance.model_layers()`（全局唯一值），模型一多，
	# 老档缺字段时就会给这件活套上"第一号模型"的层数——而它可能不是第一号。
	# 2026-12-20：每层秒数兜底改用**本档的机型**（printer_id 上面已解析），
	# 而不再是模型表——每层秒数现在住 printers.json。存档里显式存着就优先用它。
	var pj := PrintJob.new(
			int(j.get("total_layers", Balance.model_layers(model_id))),
			float(j.get("seconds_per_layer", Balance.printer_seconds_per_layer(printer_id))),
			float(j.get("base_fail_rate_per_hour", base_fail_rate)))
	pj.set_rng(rng)
	pj.state = _state_from_str(str(j.get("state", "idle")))
	pj.layer_progress = clampf(float(j.get("layer_progress", 0.0)),
			0.0, float(pj.total_layers))
	pj.elapsed_game_seconds = maxf(0.0, float(j.get("elapsed_game_seconds", 0.0)))
	pj.failure_layer = int(j.get("failure_layer", -1))
	job = pj
