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

## 与数据文件同构的兜底数据（**仅**在文件缺失/损坏时使用）。
##
## ⚠ 档位数值的兜底真源是 `PrintSpeedTier._DEFAULT_TIERS`，这里**不再抄第二份**。
## 曾经想过两边各留一份"以防万一"，但那样兜底本身就有了两个版本——
## 文件一坏，连"兜底的是哪一个"都查不清楚。
##
## S0：机型/模型的兜底同理——它们的兜底真源是**表的第一行**。
## 表读不到时 `_first_row()` 会退回，而不是在这里再抄一份数值。
const PATH := "res://data/balance/balance_p1.json"

## 机型表与模型表（S0 / G8 / G9）。
##
## == 为什么拆成两个文件 ==
## `balance_p1.json` 装的是**真·全局单值**（档位系数、判据阈值、恢复空窗）——
## 全项目只有一份，改就是全体生效。
## 而机型/模型是**一对多**：S1 要 3 种机型、S5 要 10 个模型。
## 把一对多的表塞进"全局单值"文件里，会让 `_FALLBACK` 的逐字段合并
## 从"补一个缺失的标量"变成"补一整张表的缺行"——后者没有合理的默认行为。
const PRINTERS_PATH := "res://data/printers.json"
const MODELS_PATH := "res://data/models.json"
## 改造模组表（S2 / GDD §5.1）。与机型/模型表同一套读法。
const MODS_PATH := "res://data/mods.json"
## 技能树表（S3 / GDD §5.2）。与机型/模型/模组表同一套读法。
const SKILLS_PATH := "res://data/skills.json"

## 全局部分的兜底（机型/模型**不在这里**，见上面的说明）
const _FALLBACK := {
	"targets": {
		"standard_completion": 0.835,
		"min_overdrive_completion": 0.68,
		"overdrive_ratio_min": 1.08,
		"overdrive_ratio_max": 1.60,
		"overdrive_breakeven_x": 0.5917,
	},
	"recovery_seconds": 900.0,
}

## 表读不到时的最后一道兜底：**单个 id + 单个数值**。
##
## 这里必须留一份，因为"表文件整个丢了"时没有任何行可以退——而游戏
## 不能因为一个数据文件缺失就起不来。代价是这份兜底**只覆盖第一行**；
## 若表里真有第二种机型，它读不到就是读不到（`by_printer` 会 push_warning），
## 这比"随便挑一行顶上"诚实。
const _PRINTER_FALLBACK := {
	"id": "p1_benchtop", "display_name": "入门机 · 一号",
	"base_fail_rate": 0.0902, "seconds_per_layer": 40.0,
}
const _MODEL_FALLBACK := {
	"id": "p1_dragon_figurine", "display_name": "龙形摆件",
	"layers": 180, "supports_removal": 3,
}

static var _cache: Dictionary = {}
static var _printers: Array = []
static var _models: Array = []
static var _mods: Array = []
static var _skills: Array = []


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


## 机型表全部行（S0）。返回**副本**，调用方改了不会污染缓存。
##
## 表是空的（文件缺失/损坏）时返回**单行兜底**，而不是空数组——
## 调用方普遍假设"至少有一台机"（`_base_fail_rate`、`add_line()` 默认值都是
## 从第一行取的），返回空数组会让它们在启动时直接崩。
static func printers() -> Array:
	_ensure()
	if _printers.is_empty():
		return [_PRINTER_FALLBACK.duplicate()]
	return _printers.duplicate(true)


## 按 id 取机型行。**找不到时退回第一行并 push_warning**。
##
## == 为什么不返回空字典 ==
## 调用方拿到空字典后只能自己判空，而"忘了判空"的表现是 `base_fail_rate` 变成
## 0.0 —— 那台机就永远不炒面了，且**没有任何报错**。这是最坏的一种失败：
## 数值静默失真。宁可给一台"最普通的机"，也好过给一台"不会坏的机"。
static func by_printer(printer_id: StringName) -> Dictionary:
	return _row_by_id(printers(), String(printer_id), _PRINTER_FALLBACK, "机型")


## 模型表全部行（S0）。
static func models() -> Array:
	_ensure()
	if _models.is_empty():
		return [_MODEL_FALLBACK.duplicate()]
	return _models.duplicate(true)


## 按 id 取模型行。同样**找不到退回第一行并 push_warning**（理由同上：
## 层数/每层秒数退化成 0 会让整单瞬间完成，且不会报错）。
static func by_model(model_id: StringName) -> Dictionary:
	return _row_by_id(models(), String(model_id), _MODEL_FALLBACK, "模型")


## 第一号机型 / 模型的 id。存档缺 `printer_id` / `model_id` 时用它兜底——
## "老档默认第一号"这条兼容规则只写在**一个地方**，就是这里。
static func default_printer_id() -> StringName:
	return StringName(String(by_printer(&"").get("id", _PRINTER_FALLBACK["id"])))


static func default_model_id() -> StringName:
	return StringName(String(by_model(&"").get("id", _MODEL_FALLBACK["id"])))


## 在表里找一行。找不到时告警并退回兜底行，**绝不静默返回空字典**。
static func _row_by_id(rows: Array, want: String, fallback: Dictionary, what: String) -> Dictionary:
	for row in rows:
		if row is Dictionary and String((row as Dictionary).get("id", "")) == want:
			return (row as Dictionary).duplicate(true)
	# want 为空 = 调用方没指定（老档 / 默认值路径），不算异常，不告警
	if not want.is_empty():
		push_warning("Balance: 找不到%s id=%s，退回第一行（%s）"
			% [what, want, String(fallback.get("id", "?"))])
	return fallback.duplicate(true)


## 机型每小时基础失败率——**全项目唯一出处**。
##
## 以前 p1_demo 里是 `var _base_fail_rate: float = 0.06`，
## ProductionLine 的构造参数默认值是 0.06，FarmRunState.add_line 的默认值也是 0.06。
## 三处"各自写得一样"，改平衡时不可能同时改对。
##
## S0：参数从"无"变成 `printer_id`。默认空 → 第一号机型。
## **单一真源没有变**：仍然只有一个数字，只是从"全局一个"变成"表里一行一个"。
static func printer_base_fail_rate(printer_id: StringName = &"") -> float:
	return float(by_printer(printer_id).get("base_fail_rate", _PRINTER_FALLBACK["base_fail_rate"]))


## 打印物层数 / 后处理难度（S0：都按 `model_id` 取）
##
## ⚠ 模型的时长属性只有 `layers`。「每层打多久」是机型属性（`printer_seconds_per_layer`）——
## 时长 = 层数 × 机型每层秒 / 机型速度。这条分工是 2026-12-20 的重构，
## 原来每层秒数住在模型表里，并靠 layers × seconds_per_layer == 10800 把时长钉成 3.0h。
static func model_layers(model_id: StringName = &"") -> int:
	return int(by_model(model_id).get("layers", _MODEL_FALLBACK["layers"]))


static func model_supports_removal(model_id: StringName = &"") -> int:
	return int(by_model(model_id).get("supports_removal", _MODEL_FALLBACK["supports_removal"]))


## 机型每层游戏秒（S1 重构后住在 printers.json）。
##
## 这是「这台机打一层要多久」的唯一出处。它乘在层数上得到整单时长：
## 快机器（base_speed 大）同一个模型的整单更短 → 「换台快机器真的能省时间」。
static func printer_seconds_per_layer(printer_id: StringName = &"") -> float:
	return float(by_printer(printer_id).get("seconds_per_layer", _PRINTER_FALLBACK["seconds_per_layer"]))


## 整单标准档时长（游戏小时）：层数（模型）× 每层秒（机型）/ 机型速度。
##
## ⚠ 它随**两个**变量变：模型的 layers 和机型的 seconds_per_layer / base_speed。
## 旧版（2026-12-20 之前）是 layers × model.seconds_per_layer / 3600，其中
## 每层秒数被 constraints 钉成 10800/layers，于是时长恒为 3.0h、不看机型。
## 现在不再有「标准档完成率恒 83.5%」的保证（见 models.json 的 _doc_cost_pricing）。
##
## printer_id 缺省 = 入门机（`printer_base_fail_rate` 的同一套口径）。
static func standard_job_hours(model_id: StringName = &"", printer_id: StringName = &"") -> float:
	var speed := float(by_printer(printer_id).get("base_speed", 1.0))
	return float(model_layers(model_id)) * printer_seconds_per_layer(printer_id) / maxf(speed, 0.01) / 3600.0


## 强制重新读盘。只在测试与 `--verify-balance-parity` 里用。
static func reload() -> void:
	_cache = {}
	_printers = []
	_models = []
	_mods = []
	_skills = []


## 是否真的读到了文件（false = 正在用兜底值）。
## 验收与测试用它区分"数值一致"和"两边都退回了同一份兜底"。
static func is_loaded_from_file() -> bool:
	_ensure()
	return _cache.has("_from_file")


## 机型表 / 模型表是否真的读到了文件。
##
## 分开报是因为它们**分别可能缺失**：改了 `printers.json` 的路径不会影响
## `balance_p1.json`，而"两者都报 OK"和"主表读了、表没读"是完全不同的故障。
static func is_printers_from_file() -> bool:
	_ensure()
	return bool(_cache.get("_printers_from_file", false))


static func is_models_from_file() -> bool:
	_ensure()
	return bool(_cache.get("_models_from_file", false))


## 改造模组表全部行（S2）。读不到表时返回**空数组**——这里不设单行兜底：
## 模组是"可选的增强"，表缺失时退化成"没有模组可装"是安全的行为
## （不像机型/模型缺失会让整局起不来）。
static func mods() -> Array:
	_ensure()
	return _mods.duplicate(true)


static func is_mods_from_file() -> bool:
	_ensure()
	return bool(_cache.get("_mods_from_file", false))


## 技能树表全部行（S3）。读不到表时返回**空数组**——技能是可选养成，
## 表缺失时退化成「没有技能可点」是安全行为。
static func skills() -> Array:
	_ensure()
	return _skills.duplicate(true)


static func is_skills_from_file() -> bool:
	_ensure()
	return bool(_cache.get("_skills_from_file", false))


static func _ensure() -> void:
	if not _cache.is_empty():
		return
	_cache = _read_json(PATH)
	_printers = _read_table(PRINTERS_PATH, "printers")
	_models = _read_table(MODELS_PATH, "models")
	_mods = _read_table(MODS_PATH, "mods")
	_skills = _read_table(SKILLS_PATH, "skills")
	_cache["_printers_from_file"] = not _printers.is_empty()
	_cache["_models_from_file"] = not _models.is_empty()
	_cache["_mods_from_file"] = not _mods.is_empty()
	_cache["_skills_from_file"] = not _skills.is_empty()


## 读一张表。**读不到返回空数组**，让 `printers()` / `models()` 走单行兜底。
##
## 与 `_read_json` 的策略一致：不抛错、不中断游戏。
## 但这里**不做逐行合并**——表里缺一行就是缺一个内容，补一个"看起来差不多"的
## 假机型比少一个机型危险得多（玩家会买到一台数据不对的机器）。
static func _read_table(path: String, key: String) -> Array:
	if not FileAccess.file_exists(path):
		push_warning("Balance: 找不到 %s，使用单行兜底" % path)
		return []
	var parsed: Variant = JSON.parse_string(FileAccess.get_file_as_string(path))
	if not (parsed is Dictionary):
		push_warning("Balance: %s 不是合法 JSON 对象，使用单行兜底" % path)
		return []
	var rows: Variant = (parsed as Dictionary).get(key, [])
	if not (rows is Array):
		push_warning("Balance: %s 的 %s 不是数组，使用单行兜底" % [path, key])
		return []
	var out: Array = []
	var seen: Dictionary = {}
	for row in (rows as Array):
		if not (row is Dictionary):
			continue
		var id := String((row as Dictionary).get("id", ""))
		if id.is_empty():
			push_warning("Balance: %s 有一行缺少 id，已跳过" % path)
			continue
		# 同 id 两行 = 表内真值自相矛盾，**只保留第一行并告警**。
		# 静默保留后者会让"我改了下面那行怎么不生效"变成一次考古。
		if seen.has(id):
			push_warning("Balance: %s 里 id=%s 重复出现，只采用第一条" % [path, id])
			continue
		seen[id] = true
		out.append((row as Dictionary).duplicate(true))
	return out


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
	# 只有真的拿到了档位才算"读到了"。
	#
	# S0 之前这里还有 `or raw.has("printer")`——那时机型数值住在本文件里。
	# 现在机型/模型搬去了各自的表，这条判据就必须跟着收窄：
	# 留着"printer"分支的话，一个只写了 printer 的旧文件会让本函数报"读到了"，
	# 而档位其实正在用兜底值。
	if raw.has("speed_tiers"):
		out["_from_file"] = true
	return out


static func _merged(raw: Dictionary) -> Dictionary:
	var out: Dictionary = {}
	# 标量
	out["recovery_seconds"] = float(raw.get("recovery_seconds", _FALLBACK["recovery_seconds"]))
	# 档位：文件里给了就用文件的，没给就不放键（speed_tiers() 会退回代码默认）
	if raw.has("speed_tiers") and raw["speed_tiers"] is Array and not (raw["speed_tiers"] as Array).is_empty():
		out["speed_tiers"] = raw["speed_tiers"]
	# 子字典逐键合并。
	#
	# ⚠ 这里**只剩 targets**。S0 把 printer / model 移出去之后，若还有人把它们
	# 写回 balance_p1.json，这段代码不会读、也不会报错——那正是 G3 的教训
	# （"文件里写了、代码没读"）。所以 --verify-balance-parity 要断言
	# 本文件**不含** printer / model 键，把"写了没人读"变成门禁能抓的东西。
	for key in ["targets"]:
		var merged: Dictionary = (_FALLBACK[key] as Dictionary).duplicate()
		if raw.has(key) and raw[key] is Dictionary:
			for k in raw[key]:
				merged[k] = raw[key][k]
		out[key] = merged
	return out
