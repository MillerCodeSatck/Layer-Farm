# SPDX-License-Identifier: GPL-3.0-or-later
## 速度档位定义（GDD §4.1）。数值为原型阶段的初始假设，需由 tools/balance_sim 校准。
##
## 这里只放"演出层"需要的字段；经济层（期望收益）在 P3 接入。
class_name PrintSpeedTier
extends RefCounted

## 档位标识
var id: StringName = &"standard"
## 显示名（走 i18n，正式版替换为 locale key）
var display_name: String = ""
## 时间流速倍率：>1 表示更快完成
var speed_multiplier: float = 1.0
## 单位时间失败概率倍率
var failure_multiplier: float = 1.0
## 耗材/喷嘴磨损倍率（静默档更低）
var wear_multiplier: float = 1.0


func _init(
	p_id: StringName,
	p_display_name: String,
	p_speed: float,
	p_failure: float,
	p_wear: float
) -> void:
	id = p_id
	display_name = p_display_name
	speed_multiplier = p_speed
	failure_multiplier = p_failure
	wear_multiplier = p_wear


## 三档预设：标准 / 过载 / 静默。
##
## == 判据的唯一权威在 tools/balance_sim/p1_tier_sim.py 的模块 docstring ==
##   标准档单次成功率 = e^(-基础失败率 × 整单时长) = e^(-0.06 × 3.0) = 83.5%
##   这是 GDD 采纳的"均衡成功率"，是硬约束（有单测钉住）。
##
## 过载档的历史教训：
##   最初拍 2.2× 失败倍率，模拟发现产出比 1.73（无脑最优）→ 调到 7.5×。
##   7.5× 确实把产出比压进当时 1.08—1.20 的区间，但代价是完成率只剩 46.9%。
##   实机试玩反馈"炒面率太高"——一半以上炒面不是"有风险的赌注"，是"基本必输"。
##
##   根因不在参数，在判据：只要提速 ≥1.6×，想把产出比压到 1.2 就必然把
##   完成率压到 60% 以下。1.08—1.20 这个区间本身要求过载近乎必败。
##
## 现判据（三项全过）：
##   ① 标准档成功率 = 83.5% ± 0.5%
##   ② 过载成功率 ≥ 68%（低于此玩家不愿按）
##   ③ 过载产出比 ∈ [1.08, 1.60]（上限从 1.20 放宽）
## 据此取 1.8× 速度 / 3.5× 失败 → 过载成功率 70.4%，产出比 1.474。
##
## 改任何数值都必须同步 tools/balance_sim/p1_tier_sim.py 的 TIERS 并跑：
##   python tools/balance_sim/p1_tier_sim.py
static func presets() -> Array[PrintSpeedTier]:
	var tiers: Array[PrintSpeedTier] = []
	tiers.append(PrintSpeedTier.new(&"standard", "标准", 1.0, 1.0, 1.0))
	tiers.append(PrintSpeedTier.new(&"overdrive", "过载", 1.8, 3.5, 1.6))
	tiers.append(PrintSpeedTier.new(&"silent", "静默", 0.8, 0.6, 0.5))
	return tiers


static func by_id(tier_id: StringName) -> PrintSpeedTier:
	for tier in presets():
		if tier.id == tier_id:
			return tier
	return presets()[0]


func _to_string() -> String:
	return "PrintSpeedTier(%s x%.2f fail x%.2f)" % [id, speed_multiplier, failure_multiplier]
