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

## `supports_removal`（1—5，data/models.json）→ 灰盒里的**支撑块数**。
##
## 为什么不是线性 1:1：难度 1 和 5 的感受差要拉得足够大，spike 才看得出
## "高难度真的更烦"；同时 5 档最多 16 块，仍保证点击数 ≤ 5（每块 1 点击）
## ——超过这个数，GDD §10.1 的判据本身就违背了（那说明灰盒设计错了）。
const BLOCKS_BY_DIFFICULTY := {1: 3, 2: 5, 3: 8, 4: 12, 5: 16}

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

## 人工反应模型：每次点击间的固定耗时（毫秒）。
## 取值来自"看见 → 瞄准 → 点下"的常见量级；spike 期先用保守值，
## 真人试玩的实测值可以直接覆盖它（`--bench-ms-per-click=`）。
const MS_PER_CLICK := 700.0
## 每次"一件"的固定开销（看清局面 + 收尾），不随块数变。
const MS_PER_ITEM_BASE := 500.0


## 难度 → 支撑块数。越界钳到 1—5，避免表里写错时算出 0 块。
static func supports_blocks(supports_removal: int) -> int:
	var k := clampi(supports_removal, 1, 5)
	return int(BLOCKS_BY_DIFFICULTY[k])


## 一次"拆一件"的参数模型耗时（毫秒）。
static func item_ms(supports_removal: int, ms_per_click: float = MS_PER_CLICK) -> float:
	return MS_PER_ITEM_BASE + float(supports_blocks(supports_removal)) * ms_per_click


## 一次"拆一件"的点击数 = 块数（灰盒里 1 块 1 击 + 0 次误击）。
static func item_clicks(supports_removal: int) -> int:
	return supports_blocks(supports_removal)


## 跑 n 次 bench，返回统计字典：{median, p90, max, min, mean, clicks_max, samples}。
## `ms_per_click` 允许覆盖（真人试玩量出来的值）。
static func bench_with(n: int, ms_per_click: float,
		weights: Array = [1, 1, 1, 1, 1], seed_val: int = 20261215) -> Dictionary:
	var rng := RandomNumberGenerator.new()
	rng.seed = seed_val
	var wsum := 0.0
	for w in weights:
		wsum += maxf(0.0, float(w))
	var samples: Array[float] = []
	var clicks_max := 0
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
		samples.append(item_ms(difficulty, ms_per_click))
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
		"samples": samples,
		"difficulty_counts": diff_counts,
	}


## bench 结论：返回 (是否通过, 理由)。两条判据的**出处不同**，别混：
##   · 单件耗时 3—8 秒 —— **GDD §10.1** 的「后处理单件耗时」判据
##   · 每件点击数 ≤ 5   —— **ROADMAP S4 spike 指标表**（"过多则手累"）
## 不通过不是 bug —— 它就是要 spike 在"投入 15 天"之前把话挑明。
static func bench_judge(stats: Dictionary) -> Array:
	var median := float(stats.get("median", 0.0))
	var p90 := float(stats.get("p90", 0.0))
	var clicks := int(stats.get("clicks_max", 0))
	if median < TARGET_MS_MIN:
		return [false, "中位数低于 3 秒：%.0fms（太快，没有触感）" % median]
	if p90 > TARGET_MS_MAX:
		return [false, "P90 超过 8 秒：%.0fms（GDD §10.1 判据，超过 10 秒即堆积感）" % p90]
	if clicks > TARGET_CLICKS_MAX:
		return [false, "每件点击数 %d > %d（ROADMAP S4 spike 指标）"
				% [clicks, TARGET_CLICKS_MAX]]
	return [true, "median=%.0fms p90=%.0fms clicks_max=%d"
			% [median, p90, clicks]]
