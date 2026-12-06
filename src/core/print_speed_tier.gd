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


## 三档预设：标准 / 过载 / 静默。**数值来自 `data/balance/balance_p1.json`**。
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
## 据此取 1.8× 速度 / 3.5× 失败 → 过载成功率 70.4%，产出比 1.470。
##
## == 这组数字住在哪（GDD §13.2）==
## 早先这里和 tools/balance_sim/p1_tier_sim.py 的 TIERS 各写一份，
## 靠"两边都改"的自觉 + 一条字符串扫描单测维持一致。那是**约定**，不是**机制**：
## 单测只看源码文本，改错数值格式（如 1.8 → 1.80）它就抓不到。
## 现在两边都读 data/balance/balance_p1.json，改一处即全局生效。
## 文件读不到时**回落到下面的硬编码默认值**——宁可让游戏能跑，
## 也不要因为一个数据文件缺失而起不来（`--verify-balance-parity` 会报出这种漂移）。
## 注意两者的键名不同（这里 `name` / JSON 里 `display_name`）：默认值只在文件缺失时用，
## 让它与 JSON 长得一样只会诱导别人去"顺手同步"第 4 份副本。
const _DEFAULT_TIERS := [
	{ "id": &"standard", "name": "标准", "speed": 1.0, "failure": 1.0, "wear": 1.0 },
	{ "id": &"overdrive", "name": "过载", "speed": 1.8, "failure": 3.5, "wear": 1.6 },
	{ "id": &"silent", "name": "静默", "speed": 0.8, "failure": 0.6, "wear": 0.5 },
]

static func presets() -> Array[PrintSpeedTier]:
	var tiers: Array[PrintSpeedTier] = []
	for row in Balance.speed_tiers():
		tiers.append(PrintSpeedTier.new(
				StringName(row.get("id", "standard")),
				String(row.get("display_name", "")),
				float(row.get("speed", 1.0)),
				float(row.get("failure", 1.0)),
				float(row.get("wear", 1.0))))
	return tiers


static func by_id(tier_id: StringName) -> PrintSpeedTier:
	for tier in presets():
		if tier.id == tier_id:
			return tier
	return presets()[0]


func _to_string() -> String:
	return "PrintSpeedTier(%s x%.2f fail x%.2f)" % [id, speed_multiplier, failure_multiplier]
