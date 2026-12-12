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
## 这台机的基础失效率（来自机型数据，/小时）
##
## 默认值曾经是字面量 0.06，而"真实生效值"由 `FarmRunState.init_first_line()`
## 传入——两者默默各自成立，改一处忘一处不会有任何东西报错。
## 现在默认值也取单一真源（GDD §13.2），只剩一个数字需要维护。
var base_fail_rate: float = Balance.printer_base_fail_rate()
## 这台机累积的失效率修正（换喷嘴 / 硬化喷嘴会改）
var fail_rate_multiplier: float = 1.0
## 当前正在打的订单；null 表示空闲
var order: OrderDef = null
## 当前订单已耗游戏小时（含维修等待）
var elapsed_h: float = 0.0
## 当前打印任务
var job: PrintJob = null
## 当前档位
var tier: PrintSpeedTier = null
## 恢复空窗剩余（游戏秒）
var recovery_left: float = 0.0


func _init(p_index: int, p_base_fail: float, p_tier: PrintSpeedTier) -> void:
	index = p_index
	base_fail_rate = p_base_fail
	tier = p_tier


## 实际生效的失效率（/小时）
func effective_fail_rate(debug_mult: float = 1.0) -> float:
	return maxf(0.0, base_fail_rate * fail_rate_multiplier * debug_mult)


func is_idle() -> bool:
	return job == null or job.state == PrintJob.State.DONE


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
		"tier": str(tier.id) if tier != null else "standard",
		"base_fail_rate": base_fail_rate,
		"fail_rate_multiplier": fail_rate_multiplier,
		"order_id": str(order.id) if order != null else "",
		"elapsed_h": elapsed_h,
		"recovery_left": recovery_left,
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
	tier = PrintSpeedTier.by_id(StringName(str(d.get("tier", "standard"))))
	# base_fail_rate 回读后要 clamp：坏档里出现 0 会让这台机永不出错，
	# 出现负数会让 maxf 兜住但语义已经错了。用单一真源做上界。
	base_fail_rate = maxf(0.0, float(d.get("base_fail_rate", Balance.printer_base_fail_rate())))
	fail_rate_multiplier = maxf(0.01, float(d.get("fail_rate_multiplier", 1.0)))
	var oid := str(d.get("order_id", ""))
	order = OrderDef.by_id(StringName(oid)) if not oid.is_empty() else null
	elapsed_h = maxf(0.0, float(d.get("elapsed_h", 0.0)))
	recovery_left = maxf(0.0, float(d.get("recovery_left", 0.0)))

	var jd: Variant = d.get("job", {})
	if not (jd is Dictionary) or (jd as Dictionary).is_empty():
		job = null
		return
	var j: Dictionary = jd
	var pj := PrintJob.new(
			int(j.get("total_layers", Balance.model_layers())),
			float(j.get("seconds_per_layer", Balance.model_seconds_per_layer())),
			float(j.get("base_fail_rate_per_hour", Balance.printer_base_fail_rate())))
	pj.set_rng(rng)
	pj.state = _state_from_str(str(j.get("state", "idle")))
	pj.layer_progress = clampf(float(j.get("layer_progress", 0.0)),
			0.0, float(pj.total_layers))
	pj.elapsed_game_seconds = maxf(0.0, float(j.get("elapsed_game_seconds", 0.0)))
	pj.failure_layer = int(j.get("failure_layer", -1))
	job = pj
