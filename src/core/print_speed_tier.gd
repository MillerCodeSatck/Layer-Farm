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
## 过载倍率最初拍定为 2.2×，但经 tools/balance_sim 蒙特卡洛求解后发现：
##   "提速 1.8× 却只付 2.2× 失败率" 会让过载几乎无脑最优（期望产出 1.45—1.73×），
##   偏离 GDD §10.1 的 1.08—1.20 目标区间。校准后取 7.5×（基线失败率 0.06/h，
##   整单 3 小时量级），此时产出比 1.188、过载完成率约 46%。
## 若后续调整基础失败率或工时，必须重跑：
##   python tools/balance_sim/solve_overdrive.py --base-fail <值>
static func presets() -> Array[PrintSpeedTier]:
	var tiers: Array[PrintSpeedTier] = []
	tiers.append(PrintSpeedTier.new(&"standard", "标准", 1.0, 1.0, 1.0))
	tiers.append(PrintSpeedTier.new(&"overdrive", "过载", 1.8, 7.5, 1.6))
	tiers.append(PrintSpeedTier.new(&"silent", "静默", 0.8, 0.6, 0.5))
	return tiers


static func by_id(tier_id: StringName) -> PrintSpeedTier:
	for tier in presets():
		if tier.id == tier_id:
			return tier
	return presets()[0]


func _to_string() -> String:
	return "PrintSpeedTier(%s x%.2f fail x%.2f)" % [id, speed_multiplier, failure_multiplier]
