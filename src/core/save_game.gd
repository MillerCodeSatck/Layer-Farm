# SPDX-License-Identifier: GPL-3.0-or-later
## 存档的落盘层（G2，GDD §13.3，口径 C）。
##
## == 口径 C 是什么 ==
## **存完整态，离线不走时钟。** 重进后从存盘点那一刻接着走，
## 离开多久都不补算、不扣时间、不发"离线收益"。
##
## == 为什么这个类要和 FarmRunState 分开 ==
## FarmRunState 负责"一局是什么样"，这里负责"这个样怎么进出磁盘"。
## 合在一起的话，单测想验证"字段往返相等"就必须碰 `user://`——
## 而测试里写文件会互相污染，还会把 CI 环境状态带进断言。
## 分开之后：
##   · 数据形状 —— 单测断言（纯内存）
##   · 坏档/版本/半截文件 —— 门禁 `--verify-save-roundtrip` 注入真实文件
##
## == 为什么存 JSON 而不是二进制 ==
## 存档要能被玩家和开发者**直接打开看**。原型期排查"进度丢了"时，
## 能 `type save_p1.json` 一眼看出 money 是多少，比任何加密格式都值钱。
## 体量也完全不是问题（一局不到 2 KB）。
class_name SaveGame
extends RefCounted

## 存档路径。用 `user://` 而不是 `res://`：res 打包后在发布构建里只读。
const PATH := "user://save_p1.json"
## 写入中转文件。先写它再 rename，避免中途崩溃留下半个合法 JSON。
const TMP_PATH := "user://save_p1.json.tmp"


## 加载结果。**不要返回 null 让调用方自己猜**：
## "没有存档"和"存档坏了"在 UI 上是两种完全不同的提示
## （前者是第一次玩，后者是"你的档没救回来"，后者不能假装成前者）。
enum LoadStatus {
	OK,            ## 读到了合法档
	NO_FILE,       ## 第一次玩
	BAD_JSON,      ## 解析失败（空文件 / 截断）
	VERSION_MISMATCH, ## 版本不符，拒绝加载
	IO_ERROR,      ## 读文件本身失败
}


static func status_text(s: LoadStatus) -> String:
	match s:
		LoadStatus.OK: return "已读取存档"
		LoadStatus.NO_FILE: return "新开局"
		LoadStatus.BAD_JSON: return "存档损坏，已改用新开局（原档保留）"
		LoadStatus.VERSION_MISMATCH: return "存档版本不符，已改用新开局（原档保留）"
		LoadStatus.IO_ERROR: return "存档读取失败，已改用新开局（原档保留）"
	return "?"


static func has_save() -> bool:
	return FileAccess.file_exists(PATH)


## 把一局写进磁盘。返回是否成功。
##
## 写序：tmp → flush → rename。**不能直接覆盖 PATH**：
## 写到一半掉电/被 kill，直接覆盖会得到一个 0 字节或半截 JSON，
## 而原来的好档已经被毁了。rename 在大多数文件系统上是原子的，
## 最坏情况是"旧的还在、新的没上"。
static func save(state: FarmRunState, order_index: int, rng_seed: int,
		selected_line: int = 0) -> bool:
	var data := to_dict(state, order_index, rng_seed, selected_line)
	# 先打一份到字符串：`JSON.stringify` 在数据里混入 Variant 时可能失败，
	# 这一步失败要发生在动磁盘**之前**，否则好档已被 rename 走。
	var text := JSON.stringify(data, "\t", false)
	if text.is_empty():
		push_error("SaveGame.save(): 序列化失败，拒绝写入（旧档保持不动）")
		return false
	return write_text(text)


## 把已序列化好的文本写进磁盘。门禁也直接调它来造坏档。
static func write_text(text: String) -> bool:
	var f := FileAccess.open(TMP_PATH, FileAccess.WRITE)
	if f == null:
		push_error("SaveGame.write_text(): 无法打开 %s（err=%d）"
			% [TMP_PATH, FileAccess.get_open_error()])
		return false
	f.store_string(text)
	f.flush()
	f.close()
	# rename 前先删旧档：Windows 上 rename 到已存在的文件会失败。
	# 这一段在崩溃窗口里最危险（旧档已删、新档还是 tmp），但 tmp 本身
	# 是合法 JSON，下次启动的 `_recover_tmp` 会把它捞回来。
	if FileAccess.file_exists(PATH):
		DirAccess.remove_absolute(ProjectSettings.globalize_path(PATH))
	var err := DirAccess.rename_absolute(
		ProjectSettings.globalize_path(TMP_PATH),
		ProjectSettings.globalize_path(PATH))
	if err != OK:
		push_error("SaveGame.write_text(): rename 失败（err=%d）" % err)
		return false
	return true


## 组出存档的完整 Dictionary（与 GDD §13.3.2 的规格同构）。
##
## `saved_at_unix` **只用于显示"上次离开时间"**，加载时绝不参与任何计算。
## GDD §13.3.1 第 1 条：同一份档案隔 1 秒读和隔 1 天读，状态必须逐位相等。
static func to_dict(state: FarmRunState, order_index: int, rng_seed: int,
		selected_line: int = 0) -> Dictionary:
	var lines: Array = []
	for line in state.lines:
		lines.append(line.to_dict())
	var d := state.to_dict()
	d["version"] = FarmRunState.SAVE_VERSION
	d["saved_at_unix"] = int(Time.get_unix_time_from_system())
	d["order_index"] = order_index
	d["selected_line"] = selected_line
	# RNG 种子单独存：口径 C 不存 RNG **内部状态**（那是为了重放），
	# 但种子必须存，否则重进后每次启动的随机序列不同，
	# "同一存档重进两次结果不同"会让任何 bug 都无法复现。
	d["rng_seed"] = rng_seed
	d["lines"] = lines
	return d


## 读盘。返回 (LoadStatus, Dictionary)。
##
## 版本不符时**拒绝加载并把旧档留在原地**，绝不静默清零：
## 玩家换个版本试玩、发现进度没了，比"提示版本不符、请回退版本"糟糕得多。
static func load_dict() -> Array:
	if not FileAccess.file_exists(PATH):
		# 上一轮可能死在 rename 之前：tmp 是合法档的话捞回来。
		if FileAccess.file_exists(TMP_PATH):
			var recovered := _parse_file(TMP_PATH)
			if recovered[0] == LoadStatus.OK:
				push_warning("SaveGame: 主档缺失，已从 %s 恢复" % TMP_PATH)
				return recovered
		return [LoadStatus.NO_FILE, {}]
	return _parse_file(PATH)


static func _parse_file(path: String) -> Array:
	var text := FileAccess.get_file_as_string(path)
	if text.strip_edges().is_empty():
		return [LoadStatus.BAD_JSON, {}]
	# 用 JSON 实例而不是 `JSON.parse_string`：后者在失败时会让引擎
	# 往 stderr 打一条 `ERROR: Parse JSON failed`。那对**预期内**的坏档
	# 是噪音——每次跑 `--verify-save-roundtrip` 都会有两条红字，
	# 久了就没人再认真看日志里的 ERROR 了。用实例可以自己拿到 err。
	var j := JSON.new()
	if j.parse(text) != OK:
		return [LoadStatus.BAD_JSON, {}]
	var parsed: Variant = j.data
	if not (parsed is Dictionary):
		return [LoadStatus.BAD_JSON, {}]
	var d: Dictionary = parsed
	var v := int(d.get("version", -1))
	if v != FarmRunState.SAVE_VERSION:
		return [LoadStatus.VERSION_MISMATCH, d]
	return [LoadStatus.OK, d]


## 把读到的 Dictionary 灌进一个**新建的** FarmRunState。
##
## ⚠ 只接受 `LoadStatus.OK` 的数据。调用方不该自己判断版本——
## 把版本检查收在 `load_dict` 里，这个函数就只做"搬运"一件事。
static func apply(d: Dictionary, state: FarmRunState, rng: RandomNumberGenerator) -> void:
	state.reset()
	state.from_dict(d)
	var lines: Variant = d.get("lines", [])
	# `lines` 是字符串 / null / 缺字段时**不能直接 return**：
	# 那样会留下一个零产线的状态，而面板与 `_process` 都假设至少有一条
	# （`lines[0]` 到处都是）。坏档的正确表现是"少一台机"，不是"读空数组崩"。
	if lines is Array:
		for row in (lines as Array):
			if not (row is Dictionary):
				continue
			# S0：先读 printer_id 再造线。构造时传 -1（不覆盖），让失效率
			# 由机型表按 id 决定——与 `add_line()` 的游戏路径一致。
			# `from_dict` 会把缺失的 id 补成第一号。
			var line := ProductionLine.new(int((row as Dictionary).get("index", 1)),
					-1.0, PrintSpeedTier.by_id(&"standard"))
			line.from_dict(row, rng)
			state.lines.append(line)
	# 存档里一条产线都没有（坏档 / 类型错误）：补一条。
	if state.lines.is_empty():
		state.init_first_line(-1.0, PrintSpeedTier.by_id(&"standard"))


## 删档。只在门禁与"开新局"里用。
static func clear() -> void:
	if FileAccess.file_exists(PATH):
		DirAccess.remove_absolute(ProjectSettings.globalize_path(PATH))
	if FileAccess.file_exists(TMP_PATH):
		DirAccess.remove_absolute(ProjectSettings.globalize_path(TMP_PATH))
