# SPDX-License-Identifier: GPL-3.0-or-later
## 平衡数值的唯一读取入口（GDD §13.2）。
##
## == 为什么要有这个类 ==
## 在这之前，"标准档失败率 0.06"同时住在四个地方：
##   · data/prototype/printer_p1.tres        —— 正确，但没人加载它（G3）
##   · src/ui/p1_demo.gd:49 `_base_fail_rate` —— 游戏实际在用的那份
##   · src/core/production_line.gd:19 / farm_run_state.gd:93 的参数默认值
##   · tools/balance_sim/p1_tier_sim.py:69 `Model.fail_rate_per_hour`
## 它们**今天恰好相等，只是因为有人手动抄对了**。没有任何机制在维护这件事。
## 改平衡时只要漏一处，Python 模拟器就会继续对着旧数字喊 PASS——
## 那不是"可能有偏差"，那是**平衡门禁本身失效**。
##
## 现在：数值只写在 data/balance/*.json，游戏与模拟器都读同一份文件。
##
## == 为什么不直接把数字放进 PrinterDef.tres ==
## .tres 只有 Godot 能读，Python 读不了。要么 Python 去调引擎（重、慢、CI 依赖图形栈），
## 要么两边各读各的格式（就是回到原点）。JSON 是两边都能读、而且 diff 好看的最小公约数。
##
## == 容错策略 ==
## 读失败不抛错、不中断游戏，退回 `_FALLBACK` 并 `push_warning`。
## 理由：数值文件损坏时，"画面还能动、只是数字是旧的一套"远比"启动即崩"好排查；
## 而 `--verify-balance-parity` 与 `_test_balance_single_source` 会把这种漂移报出来。
class_name Balance
extends RefCounted

## 与 data/balance/balance_p1.json 同构的兜底数据（**仅**在文件缺失/损坏时使用）。
##
## ⚠ 档位数值的兜底真源是 `PrintSpeedTier._DEFAULT_TIERS`，这里**不再抄第二份**。
## 曾经想过两边各留一份"以防万一"，但那样兜底本身就有了两个版本——
## 文件一坏，连"兜底的是哪一个"都查不清楚。
const PATH := "res://data/balance/balance_p1.json"

## 机型层的最小字段（其余字段仍在 .tres 里，见 G3 的实现说明）
const _FALLBACK := {
	"printer": { "id": "p1_benchtop", "base_fail_rate": 0.06 },
	"model": { "id": "p1_dragon_figurine", "layers": 180, "seconds_per_layer": 60.0 },
	"targets": {
		"standard_completion": 0.835,
		"min_overdrive_completion": 0.68,
		"overdrive_ratio_min": 1.08,
		"overdrive_ratio_max": 1.60,
	},
	"recovery_seconds": 900.0,
}

static var _cache: Dictionary = {}


## 整份平衡数据。返回**副本**：调用方改了也不会污染缓存。
static func all() -> Dictionary:
	_ensure()
	return _cache.duplicate(true)


## 三档速度的原始行（含 id / display_name / speed / failure / wear）
static func speed_tiers() -> Array:
	_ensure()
	var tiers: Array = _cache.get("speed_tiers", [])
	if tiers.is_empty():
		# 文件里没写档位（只写了机型/判据）：退回代码里的默认三档，
		# 而不是返回空数组——空档位会让 _tiers[0] 直接越界崩在 _ready。
		var out: Array = []
		for row in PrintSpeedTier._DEFAULT_TIERS:
			out.append({
				"id": String(row["id"]),
				"display_name": String(row["name"]),
				"speed": float(row["speed"]),
				"failure": float(row["failure"]),
				"wear": float(row["wear"]),
			})
		return out
	return tiers


## GDD §10.1 判据
static func targets() -> Dictionary:
	_ensure()
	return _cache.get("targets", _FALLBACK["targets"]).duplicate()


## 失败后的恢复空窗（游戏秒）。模拟器与游戏共用。
static func recovery_seconds() -> float:
	_ensure()
	return float(_cache.get("recovery_seconds", _FALLBACK["recovery_seconds"]))


## 机型层数值（G3）。**不是** PrinterDef 的完整替代：
## slot_count / nozzle_life_h / tags 这类"只有游戏读"的字段仍留在 .tres 里。
## 这里只放"模拟器也必须读到"的那几个——它们才是单一真源要解决的问题。
static func printer() -> Dictionary:
	_ensure()
	return _cache.get("printer", _FALLBACK["printer"]).duplicate()


## 打印物数值（G3）。同上，只放模拟器也需要的字段。
static func model() -> Dictionary:
	_ensure()
	return _cache.get("model", _FALLBACK["model"]).duplicate()


## 机型每小时基础失败率——**全项目唯一出处**。
##
## 以前 p1_demo 里是 `var _base_fail_rate: float = 0.06`，
## ProductionLine 的构造参数默认值是 0.06，FarmRunState.add_line 的默认值也是 0.06。
## 三处"各自写得一样"，改平衡时不可能同时改对。
static func printer_base_fail_rate() -> float:
	return float(printer().get("base_fail_rate", 0.06))


## 打印物层数 / 每层游戏秒
static func model_layers() -> int:
	return int(model().get("layers", 180))


static func model_seconds_per_layer() -> float:
	return float(model().get("seconds_per_layer", 60.0))


## 整单标准档时长（游戏小时）。判据 83.5% 就是按它算的。
static func standard_job_hours() -> float:
	return float(model_layers()) * model_seconds_per_layer() / 3600.0


## 强制重新读盘。只在测试与 `--verify-balance-parity` 里用。
static func reload() -> void:
	_cache = {}


## 是否真的读到了文件（false = 正在用兜底值）。
## 验收与测试用它区分"数值一致"和"两边都退回了同一份兜底"。
static func is_loaded_from_file() -> bool:
	_ensure()
	return _cache.has("_from_file")


static func _ensure() -> void:
	if not _cache.is_empty():
		return
	_cache = _read_json(PATH)


## 读 JSON 并做**逐字段合并**：文件里缺的键用兜底补，不整体失败。
##
## 为什么要合并而不是直接用读到的：存档/数据文件少一个字段就让整局起不来，
## 是最难排查的一类故障（玩家看到黑屏，日志里只有一句 parse error）。
static func _read_json(path: String) -> Dictionary:
	if not FileAccess.file_exists(path):
		push_warning("Balance: 找不到 %s，使用内置兜底数值" % path)
		return _merged({})
	var text := FileAccess.get_file_as_string(path)
	var parsed: Variant = JSON.parse_string(text)
	if not (parsed is Dictionary):
		push_warning("Balance: %s 不是合法 JSON 对象，使用内置兜底数值" % path)
		return _merged({})
	var raw: Dictionary = parsed
	var out := _merged(raw)
	# 只有真的拿到了档位与机型数值才算"读到了"
	if raw.has("speed_tiers") or raw.has("printer"):
		out["_from_file"] = true
	return out


static func _merged(raw: Dictionary) -> Dictionary:
	var out: Dictionary = {}
	# 标量
	out["recovery_seconds"] = float(raw.get("recovery_seconds", _FALLBACK["recovery_seconds"]))
	# 档位：文件里给了就用文件的，没给就不放键（speed_tiers() 会退回代码默认）
	if raw.has("speed_tiers") and raw["speed_tiers"] is Array and not (raw["speed_tiers"] as Array).is_empty():
		out["speed_tiers"] = raw["speed_tiers"]
	# 子字典逐键合并
	for key in ["targets", "printer", "model"]:
		var merged: Dictionary = (_FALLBACK[key] as Dictionary).duplicate()
		if raw.has(key) and raw[key] is Dictionary:
			for k in raw[key]:
				merged[k] = raw[key][k]
		out[key] = merged
	return out
