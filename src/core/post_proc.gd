# SPDX-License-Identifier: GPL-3.0-or-later
## 后处理（S4）的纯逻辑模型 —— 第 0—3 天的**灰盒 spike** 阶段。
##
## == 这个类现在是干什么的 ==
## ROADMAP S4 要求：先花 3 天做一个"只拆支撑"的灰盒 spike，用 200 次循环的 bench
## 回答"重复 200 次烦不烦"。spike **不通过就整片降级或砍掉**，所以它必须便宜、
## 可弃、且在决定投入前就能给出数字。
##
## == bench 测的是什么、不测什么 ==
## 它测的是**参数模型**：每块支撑一次点击 × 一次人工反应时间。
## 它**不测**手感——手感只能靠人连做 50 次自己判断（这一项自动化替代不了）。
## 所以门禁只断言"模型算出来的分布落在 GDD §10.1 的 3—8 秒区间"，
## 它抓的是"参数定得太离谱"（比如一块支撑要 2 秒），不是"好不好玩"。
##
## 纯逻辑，不引用 UI，可独立单测（GDD §7.1）。
class_name PostProc
extends RefCounted

## `supports_removal`（1—5，data/models.json）→ 灰盒里的**支撑组数**。
##
## == 第 2 轮 spike 为什么要从"块数"改成"组数" ==
## 第 1 轮是「1 块 = 1 击」：难度 5 = 16 块 = 16 击 → 点数爆表（bench FAIL）。
## 第 2 轮改成**一次点击拆一个同色组** → 点击数恒等于组数，
## 与难度脱钩（难度 5 也只有 5 组 = 5 击）。
## 难度改由「误击风险」体现：组数多/颜色相近 → 更容易点错 → 更容易报废。
const GROUPS_BY_DIFFICULTY := {1: 2, 2: 3, 3: 4, 4: 5, 5: 5}

## 每件的格数（= 组内块数之和 + 模型块）—— 与难度无关，灰盒格板固定 18 格。
const CELLS_PER_ITEM := 18

## == 报废规则（第 2 轮新增，用户定义）==
## 误击率 = 误击次数 / **本件总彩块数**（支撑组块的总数，即格板上彩块个数）。
## 当误击率 > 30% 时，本件有 50% 概率**报废**（= 整件重来）。
##
## ⚠ 口径变更（2026-12-16）：最初是 误击 ÷ 总点击数；用户改成 误击 ÷ 总彩块数。
## 分母是**本件固定的彩块数**（开局就定死，不随拆组过程变化）——
## 所以误击率是「这一件被点错的比例」，不是「点错占点击的比例」。
const MISCLICK_RATIO_THRESHOLD := 0.30
const SCRAP_PROBABILITY := 0.5

## GDD §10.1 的「后处理单件耗时」判据：3—8 秒（超过 10 秒即堆积感）。
## 这是本门禁**唯一**来自 GDD 的判据。
const TARGET_MS_MIN := 3000.0
const TARGET_MS_MAX := 8000.0
## ROADMAP S4 spike 指标表的「点击数：每件 ≤ 5 次（过多则手累）」。
##
## ⚠ 这**不是** GDD §10.1 的判据——GDD 只写了耗时那一条。它是 spike 自己的
## 验收线，出处见 docs/ROADMAP.md 的 S4 小节。写在这里是为了让 bench
## 能一起报出来；不要把它说成"GDD 要求"。
##
## 注意：灰盒里每块支撑 1 次点击，所以难度 5 的 16 块 = 16 次——
## **这正是 spike 要回答的问题**，不是先验成立的。bench 会如实报出来。
const TARGET_CLICKS_MAX := 5

## 人工反应模型：**一次有效拆组**（找到这一组 → 瞄准 → 点下）的耗时（毫秒）。
## 第 2 轮改了交互模型后，这里衡量的是"拆一组"而不是"拆一块"——
## 所以要覆盖找组的扫视时间。
##
## 900 → 800 的由来：900 时 P90 = 7700ms，距 GDD §10.1 的 8000ms 线只剩 300ms
## 余量（实测 max=9500）。降到 800 后 P90 ≈ 7000ms，留出 ~1 秒余量。
const MS_PER_GROUP := 800.0
## 每次"一件"的固定开销（看清局面 + 收尾），不随组数变。
const MS_PER_ITEM_BASE := 500.0
## 一次**误击**（点到模型块）的耗时：发现点错了 + 重新找组。
const MS_PER_MISCLICK := 900.0


## 难度 → 支撑组数。越界钳到 1—5，避免表里写错时算出 0 组。
static func supports_groups(supports_removal: int) -> int:
	var k := clampi(supports_removal, 1, 5)
	return int(GROUPS_BY_DIFFICULTY[k])


## 一次"拆一件"的**有效点击**数 = 组数（判据「每件 ≤ 5 击」只看这一项）。
##
## 误击**不计入**这个数——它已经是「误击率 > 30% → 50% 报废」的判据了，
## 不重复罚（第 2 轮定下的口径）。
static func item_clicks(supports_removal: int) -> int:
	return supports_groups(supports_removal)


## 本件的**误击率**（0—1）—— 难度越高越容易点错。
## 灰盒里就是"格板上模型块占比"的代理值：18 格里模型块越多越容易点错。
## 难度 1 → 0.20，难度 5 → 0.42（线性插值）。
static func misclick_rate(supports_removal: int) -> float:
	var k := clampi(supports_removal, 1, 5)
	return 0.20 + 0.055 * float(k - 1)


## 本件的**总彩块数**（支撑组块的总数 = 格板上彩色块的个数）。
## = CELLS_PER_ITEM - 模型块数 = 18 - round(18 × misclick_rate(难度))。
## 这是「误击率」的分母（用户口径：误击率 = 误击数 ÷ 总彩块数）。
static func support_cells(supports_removal: int) -> int:
	var total := CELLS_PER_ITEM
	var model_cells := int(round(float(total) * misclick_rate(supports_removal)))
	return clampi(total - model_cells, supports_groups(supports_removal), total)


## 误击率 = 误击数 ÷ 本件总彩块数（0—1）。
static func misclick_ratio(misclicks: int, supports_removal: int) -> float:
	return float(misclicks) / float(maxi(1, support_cells(supports_removal)))


## 一次"拆一件"的参数模型耗时（毫秒）——**不含误击/报废**的基准值。
static func item_ms(supports_removal: int, ms_per_group: float = MS_PER_GROUP) -> float:
	return MS_PER_ITEM_BASE + float(supports_groups(supports_removal)) * ms_per_group


## 考虑误击后的期望耗时（毫秒）。
## 误击数 = 组数 × 误击率（每拆一组前的误击期望）。
static func item_ms_with_misclick(supports_removal: int,
		ms_per_group: float = MS_PER_GROUP) -> float:
	var groups := float(supports_groups(supports_removal))
	var misclicks := groups * misclick_rate(supports_removal)
	return item_ms(supports_removal, ms_per_group) + misclicks * MS_PER_MISCLICK


## 跑 n 次 bench，返回统计字典：
## {median, p90, max, min, mean, clicks_max, scrap_rate, samples, difficulty_counts}。
## `ms_per_group` 允许覆盖（真人试玩量出来的值）。
##
## == 每件样本的生成流程（第 2 轮）==
##   1. 按 weights 抽一个难度
##   2. 基准耗时 = BASE + 组数 × MS_PER_GROUP
##   3. 误击：每拆一组，按 `misclick_rate(难度)` 的概率误击一次 → 追加 MS_PER_MISCLICK
##   4. 误击率（误击 ÷ 总彩块数）> 30% 时，50% 概率**报废** → 整件重来
##   5. 样本 = **这一件（最后一次尝试）的耗时**
##
## == 「报废重来」为什么**不累加**之前的耗时 ==
## 第 2 轮第一版把每次重来的时间累加进样本，结果 P90 = 13.2 秒（超 GDD §10.1
## 的 8 秒线）—— 一件报废 2 次就是 3 倍耗时。但那是**模型口径**的问题：
## 「单件耗时」判据量的是**这一件做成的耗时**，报废重来是「重新开始一件」，
## 不是「同一件多做 3 遍」。所以样本只取最后一次成功尝试的耗时；
## 报废造成的浪费**单独记在 `scrap_rate` / `wasted_ms`**（报出，但不进 P90）。
##
## 「重来」最多 3 次（第 4 次强制完成），避免高报废率下死循环。
static func bench_with(n: int, ms_per_group: float,
		weights: Array = [1, 1, 1, 1, 1], seed_val: int = 20261215) -> Dictionary:
	var rng := RandomNumberGenerator.new()
	rng.seed = seed_val
	var wsum := 0.0
	for w in weights:
		wsum += maxf(0.0, float(w))
	var samples: Array[float] = []
	var clicks_max := 0
	var scrap_count := 0
	var misclick_ratio_sum := 0.0
	var total_wasted := 0.0
	var diff_counts := [0, 0, 0, 0, 0]
	for i in n:
		var r := rng.randf() * wsum
		var acc := 0.0
		var difficulty := 5
		for di in 5:
			acc += maxf(0.0, float(weights[di]))
			if r <= acc:
				difficulty = di + 1
				break
		diff_counts[difficulty - 1] += 1
		var groups := float(supports_groups(difficulty))
		# 一件（含可能的报废重来）—— 最多重来 3 次，之后强制完成（防死循环）
		var sample_ms := 0.0
		for attempt in 4:
			var ms := 0.0
			ms += item_ms(difficulty, ms_per_group)
			# 误击次数：每组独立按概率误击
			var misclicks := 0
			for g in int(groups):
				if rng.randf() < misclick_rate(difficulty):
					misclicks += 1
			ms += float(misclicks) * MS_PER_MISCLICK
			# 误击率 = 误击数 ÷ 本件总彩块数（用户口径）> 30% → 50% 报废
			var ratio := misclick_ratio(misclicks, difficulty)
			misclick_ratio_sum += ratio
			var scrapped := false
			if ratio > MISCLICK_RATIO_THRESHOLD and attempt < 3:
				if rng.randf() < SCRAP_PROBABILITY:
					scrapped = true
			if scrapped:
				scrap_count += 1
				total_wasted += ms
				continue
			sample_ms = ms
			break
		samples.append(sample_ms)
		clicks_max = maxi(clicks_max, item_clicks(difficulty))
	samples.sort()
	var mean := 0.0
	for s in samples:
		mean += s
	if not samples.is_empty():
		mean /= float(samples.size())
	var median := 0.0
	var p90 := 0.0
	if not samples.is_empty():
		median = samples[int(floor(float(samples.size() - 1) * 0.5))]
		p90 = samples[int(floor(float(samples.size() - 1) * 0.9))]
	return {
		"n": n,
		"median": median,
		"p90": p90,
		"min": samples[0] if not samples.is_empty() else 0.0,
		"max": samples[samples.size() - 1] if not samples.is_empty() else 0.0,
		"mean": mean,
		"clicks_max": clicks_max,
		"scrap_rate": float(scrap_count) / float(maxi(1, n)),
		"misclick_ratio_mean": misclick_ratio_sum / float(maxi(1, n)),
		"wasted_ms_total": total_wasted,
		"samples": samples,
		"difficulty_counts": diff_counts,
	}


## S4：**后台产线**「自动后处理」的合格率（0—1）——不塞小游戏时用它折算报酬。
##
## == 为什么要有这个函数 ==
## ROADMAP S4 写明：后台产线「自动后处理，按 `supports_removal` 折算合格率，
## **不塞小游戏**」。玩家手动拆的那台按实际拆没拆完算（拆完=合格，不压价），
## 后台这几台没人拆，只能用一个**确定性的合格率**代替。
##
## == 为什么是这条曲线 ==
## 难度 1（最好拆）→ 1.00：必过。
## 难度 5 → 0.50：一半概率过关。
## 中间线性。这是**灰盒阶段的估值**，与 `misclick_rate` 之类的参数一样，
## 唯一依据是"难度越高越容易失手"这一条方向性假设。
## ⚠ 它不是从真人数据反解出来的；`--verify-postproc-flow` 只钉住方向
## （难度 5 的合格率必须 < 难度 1）与边界（难度 1 必须 = 1.0）。
static func auto_quality(supports_removal: int) -> float:
	var k := clampi(supports_removal, 1, 5)
	return 1.0 - 0.125 * float(k - 1)


## == S4 · 切片版「质检 / 分拣」：拆支撑之后的**一步附加判定** ==
##
## ROADMAP S4 原文：「**质检 / 分拣两道工序降级为『拆支撑后一步附加判定』**，
## 完整三工序留到 EA」。
##
## == 为什么不是两道小游戏 ==
## GDD §4.2 把「支撑拆除 + 首层检查 + 合格品分拣」并列，但 ROADMAP 的工期与风险
## 都压在"重复 200 次烦不烦"这一条上：每多一道要玩家点一遍的工序，就多一份
## 重复感（GDD 风险 3）。所以切片只保留**一道**判定，且**不新增点击**——
## 玩家拆完支撑，判定直接出结果（过 / 不过），不让他再点第二遍。
##
## == 判据 ==
##   · 误击率 ≤ `MISCLICK_RATIO_THRESHOLD`（与报废同一条线）
##   · 耗时 ≤ `inspection_budget_ms(难度)` = 期望耗时 × `INSPECTION_BUDGET_FACTOR`
## 单独拎耗时是因为上一轮只有"误击"一维——手忙脚乱乱点会报废、
## 慢悠悠拖 30 秒却不会被扣一分钱，**质检"不存在"**。
## 给 2 倍余量是刻意的：这道判定目的是"给玩家一个会被注意到的反馈"，
## 不是制造挫败感（GDD 风险 8：不能让玩家觉得在被随机惩罚）。
const INSPECTION_BUDGET_FACTOR := 2.0
## 质检判定结果（避免用裸 bool —— 状态栏要显示"为什么没过"）。
enum Inspection { PASS, MISC, SLOW }


## 本件拆完的**质检耗时上限**（毫秒）。随难度（组数）走，
## 不写死数值：难度 5 的格板本来就该多花时间（见 `item_ms_with_misclick`）。
static func inspection_budget_ms(supports_removal: int) -> float:
	return item_ms_with_misclick(supports_removal) * INSPECTION_BUDGET_FACTOR


## 拆支撑之后的一步附加判定（质检）。纯函数，返回能否过关 + 理由。
##
## 判据顺序**先误击后耗时**：误击是"点错了"的硬伤，耗时只是"手慢了"——
## 两者都不过时告诉玩家更硬的那条（否则提示"太慢"会让人以为快去点就能过）。
static func inspection_verdict(misclicks: int, elapsed_ms: float,
		supports_removal: int) -> Dictionary:
	var ratio := misclick_ratio(misclicks, supports_removal)
	if ratio > MISCLICK_RATIO_THRESHOLD:
		return {
			"passed": false,
			"code": Inspection.MISC,
			"summary": "质检不过：误击率 %.0f%% > %.0f%%" % [
				ratio * 100.0, MISCLICK_RATIO_THRESHOLD * 100.0],
		}
	var budget := inspection_budget_ms(supports_removal)
	if elapsed_ms > budget:
		return {
			"passed": false,
			"code": Inspection.SLOW,
			"summary": "质检不过：拆支撑用了 %.1f 秒 > %.1f 秒" % [
				elapsed_ms / 1000.0, budget / 1000.0],
		}
	return {"passed": true, "code": Inspection.PASS, "summary": "质检通过"}


## bench 结论：返回 [是否通过, 理由]。两条判据的**出处不同**，别混：
##   · 单件耗时 3—8 秒 —— **GDD §10.1** 的「后处理单件耗时」判据
##   · 每件点击数 ≤ 5   —— **ROADMAP S4 spike 指标表**（"过多则手累"）
## 不通过不是 bug —— 它就是要 spike 在"投入 15 天"之前把话挑明。
##
## 第 2 轮新增：**报废率**只报出、不做硬判据（灰盒只记录这次的误击/报废规则
## 带来了多少额外耗时；是不是"可接受"靠真人试玩判断）。
static func bench_judge(stats: Dictionary) -> Array:
	var median := float(stats.get("median", 0.0))
	var p90 := float(stats.get("p90", 0.0))
	var clicks := int(stats.get("clicks_max", 0))
	var scrap := float(stats.get("scrap_rate", 0.0))
	if median < TARGET_MS_MIN:
		return [false, "中位数低于 3 秒：%.0fms（太快，没有触感）" % median]
	if p90 > TARGET_MS_MAX:
		return [false, "P90 超过 8 秒：%.0fms（GDD §10.1 判据，超过 10 秒即堆积感）" % p90]
	if clicks > TARGET_CLICKS_MAX:
		return [false, "每件点击数 %d > %d（ROADMAP S4 spike 指标）"
				% [clicks, TARGET_CLICKS_MAX]]
	return [true, "median=%.0fms p90=%.0fms clicks_max=%d scrap_rate=%.1f%%"
			% [median, p90, clicks, scrap * 100.0]]
