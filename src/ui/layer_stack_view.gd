# SPDX-License-Identifier: GPL-3.0-or-later
## 层积演出：用逐层压扁椭圆堆出实体，模拟"从底板长出来"。
##
## 这是原型 P1 的核心验证物（GDD 风险 4）：2.5D 能否承载"生长感"。
## 渲染逻辑与 tools/preview/render_stack_preview.py 保持一致——
## 那个脚本可在没有引擎时先验证构图，两者必须同构，否则预览会骗人。
##
## 踩过的坑（均已修复，勿回退）：
##   1. 只画线框 → 像空碗；必须填充实体。
##   2. 逐层刷"整椭圆" → 露出下层内壁；正确做法见 _draw_solid()。
##   3. 顶面画成 r*0.55 高的大椭圆 → 中间状态鼓成球；顶面必须极扁（≈2px）。
##   4. 轮廓曲线带"鼓腹" → 35%—60% 进度看起来像球；曲线须单调收窄。
class_name LayerStackView
extends Node2D

## 底面描边色（每层）
const LAYER_COLOR := Color(0.79, 0.80, 0.82, 1.0)
## 实体填充基色
const SOLID_COLOR := Color(0.55, 0.58, 0.62, 1.0)
## 支撑结构色（更暗、更细）
const SUPPORT_COLOR := Color(0.42, 0.45, 0.49, 1.0)
## 过载档提示色
const OVERDRIVE_TINT := Color(1.0, 0.72, 0.0)
## 静默档提示色
const SILENT_TINT := Color(0.31, 0.64, 0.89)

## 底板方形边长（像素）
const BED_SIZE := 260.0
## 轮廓采样点数量。越多越圆滑，越贵。
const PROFILE_POINTS := 72
## 每层在屏幕上的高度（像素）。与层数相乘 ≈ 模型总高度。
## 约束：总高必须明显大于底宽，否则中间进度会被读成"扁碗"；
## 同时总高又不能超过画面可用高度。1280×720 下取 1.55 → 总高 279px，底宽 312px。
const LAYER_HEIGHT_PX := 1.55
## 等距压扁比：椭圆的 y 半径 = x 半径 × 该值
const ISO_SQUASH := 0.42
## 顶面厚度（像素）。顶面必须极扁，否则中间状态会鼓成球。
const CAP_HALF_HEIGHT := 2.0

## 设计分辨率：headless / 最小窗口下 get_visible_rect() 可能极小（实测 64×64），
## 布局时取"实际视口"与"设计分辨率"的较大者，保证 anchor 始终落在合法区域。
const DESIGN_RESOLUTION := Vector2(1280.0, 720.0)
## 缩放时在 RenderSlot 四周留出的小缝（像素）。
## 只为「不让描边/抗锯齿被槽边切掉」，不是设计余量——
## 「不溢出的最大」意味着模型就该顶到这个缝为止。
const REGION_PAD := 4.0
## 几何最大值只用到 75%（用户 2026-12-20：「最大降到现在的 75%」）。
##
## 别把它并进 REGION_PAD：那会让四边留白变成「槽边」的函数，
## 槽越大留白越大（这里要的是**比例**——不管槽多大都只用 75%）。
## 效果：各模型 scale 直接 ×0.75（如 22/180 层 → 1.7510，483 层 → 0.7974，
## 1226 层 → 0.3277），仍保证不溢出（缩小不会新增溢出）。
const SCALE_FILL := 0.75

@export var model_data: Resource

## 由 demo 控制器注入：0..1 的打印进度
var progress: float = 0.0
## 当前速度档位（影响走线颜色）
var tier: PrintSpeedTier
## 是否处于失败状态（炒面）
var failed: bool = false
## 是否**空闲**（没有在打的活）。为 true 时渲染区画「空闲中」而不是底板+模型。
##
## 为什么是独立字段、而不是从 `progress == 0` 推：
##   进度 0 也是「刚开工、一层还没打出来」的正常状态，那时该画底板 + 待长出的模型。
##   空闲则是「这台机手上没有活」——两者语义不同，画面也不同。
var idle: bool = false

## 右侧渲染栏的矩形（屏幕坐标）。由控制器每帧喂进来。
##
## == 为什么改成"外部给矩形" ==
## 以前 `_default_anchor()` 自己按视口比例猜一个位置（0.62w, 0.72h），
## 模型浮在画面右下方、没有任何边界——按钮一多就可能压到模型上。
## 现在布局里有明确的 RenderSlot，模型必须待在它里面。
##
## 注意：这里只改**摆放位置**，不改构图（曲线/填充/顶面/走线）。
## `tools/preview/render_stack_preview.py` 复刻的是构图，它自己传 origin，
## 所以本次改动**不需要**同步那个脚本。CONTRIBUTING 里"必须保持同构"
## 针对的是渲染逻辑，不是锚点。
var region: Rect2 = Rect2()


func _ready() -> void:
	# 自动定位：底板中心放在视口中下部，模型向上生长。
	# 不写死在 .tscn 里，是因为窗口尺寸、拉伸模式、摄像机都会改变可用区域——
	# 手工坐标在真机上会被叠加/裁剪（P1 首轮实机验证踩过）。
	position = _default_anchor()
	get_viewport().size_changed.connect(_on_viewport_resized)
	set_process(true)


## 视口净尺寸。
func _viewport_size() -> Vector2:
	var vp := get_viewport()
	if vp == null:
		return DESIGN_RESOLUTION
	var s := vp.get_visible_rect().size
	# 逻辑分辨率（stretch 后的坐标空间）才是有意义的布局基准
	return Vector2(maxf(s.x, DESIGN_RESOLUTION.x), maxf(s.y, DESIGN_RESOLUTION.y))


## 底板中心：由外部给的矩形决定；没给就退回旧的按比例猜。
##
## 有矩形时：水平居中于矩形，垂直放在「底板矩形下沿距槽底 = REGION_PAD」处。
## **必须和 `_region_scale()` 用同一个 REGION_PAD** —— 否则「按几何求最大」的
## 高度约束和实际摆放对不上：旧版这里硬编码 24，而 `_region_scale` 留的是
## 40+40，实际顶/底间隙是「顶部 = 槽高-24-包围盒高」，两侧不对称，且如果
## `_region_scale` 改成「恰好贴边(4px)」，底部的 24 就会让**顶端溢出 16px**。
func _default_anchor() -> Vector2:
	if region.size.x > 1.0 and region.size.y > 1.0:
		# 底板半高也要跟着 scale 放大，否则放大后底板会压到栏位下沿之外
		var s := _region_scale()
		var bottom_margin := BED_SIZE * ISO_SQUASH * 0.5 * s + REGION_PAD
		return Vector2(region.get_center().x, region.end.y - bottom_margin)
	var s2 := _viewport_size()
	return Vector2(s2.x * 0.62, s2.y * 0.72)


## 控制器每帧喂布局矩形。矩形没变就不重排，避免每帧无谓的重绘。
func set_region(r: Rect2) -> void:
	if r == region:
		return
	region = r
	# 先定缩放，再算锚点——锚点依赖缩放后的底板高度
	scale = Vector2.ONE * _region_scale()
	position = _default_anchor()
	queue_redraw()


## 模型基准总高（像素）：LAYER_HEIGHT_PX × 总层数。当前 1.55 × 180 ≈ 279。
func _model_height_px() -> float:
	return LAYER_HEIGHT_PX * float(_total_layers())


## 当前**已打**层数：与 `_draw()` 里 `solid_layers = int(progress * total)` 同一口径。
func _solid_layers() -> int:
	return clampi(int(progress * float(_total_layers())), 0, _total_layers())


## 当前**已打高度**（像素）——打印过程中实时变化，用来算「随时变化的缩放」。
##
## 用户 2026-12-20：「缩放是根据模型高度随时变化的」→ 按**当前已打出来的高度**
## 求 scale（不按总层数），这样屏幕上「已经打出来的部分」始终占槽的 ~75%，
## 模型往上长的时候 scale 慢慢变小、看上去像在打印机里真的长出来。
##
## 进度 0 时 solid_layers=0 → 用 1 层兜底（此时 `_draw_solid(0)` 画不出东西，
## 但底板仍画 → 用 1 层算出来的 scale 是「底板刚好铺满槽」那个尺寸，合理）。
func _printed_height_px() -> float:
	return LAYER_HEIGHT_PX * float(maxi(1, _solid_layers()))


## 栏位能容纳模型时放大到几何允许的最大值 ×SCALE_FILL（75%）；装不下时必须缩小。
##
## == 为什么下限从 1.0 改成 0.2 ==
## 旧下限写死 1.0 的前提是「模型最多 180 层 → 279px 高」。S1 加入了 915 层的
## 长单（滑动变祖器等），总高 = 1.55 × 915 = 1418px，但 RenderSlot 只有
## ~300px 高——`room / need ≈ 0.25` 被 clampf 的 1.0 下限截回去，模型就
## 以 1418px 硬塞进 300px 栏位：**顶穿上沿、穿到顶部面板后面、还被视口裁掉**
## （玩家看到的"打印出来一个大柱子"）。
## 缩小是把整个 Node2D 用 scale 等比缩（填充/层纹/走线一起缩），细节不丢。
##
## == 2026-12：改成「按真实包围盒求几何上限」（用户要求：可变缩放，不溢出时最大）==
## 旧版是：上限写死 1.6 + 用粗略的 `model_h` 当高度、采样半径当宽度、留白 80/40。
## 这有两个毛病：
##   ① **1.6 的人为上限**把小模型（180 层）卡在 1.6×，栏位明明还有大把空间
##      （实测 RenderSlot 615×862、483 层的单 → 几何允许 ~1.0，但 180 层的单
##      只用了槽的一半高度）。
##   ② 高度只算 `model_h`，**没把底板（260×109 的矩形）和顶面 cap 算进去**——
##      模型顶算「满」的时候，底板下沿已经压到下面去了；反过来，底板的 260 宽
##      也没参与宽度约束（模型最宽处通常只有 ~156），窄栏位时左右会溢出。
##
## 现在：直接求「未缩放的绘制包围盒」，再让 scale × 包围盒 恰好塞进 region。
## 包围盒口径（与 `_draw()` 的绘制一致）：
##   · 水平：max(底板宽, 2×最宽层半径)
##   · 垂直：底板矩形下沿 → 最顶层顶面 cap 上沿
## 上限不再是常数 —— 上限 = 几何；下限 0.05 保留（栏位几乎被压没时的兜底）。
## 留白常量 REGION_PAD（4px）只留一点防描边被切，不再拿它当「设计上限」。
##
## 宽度也要限：模型底宽 = curve[0] × BED_SIZE（未缩放 0.6 × 260 = 156px），
## 已经比"宽度够"的栏位小得多，所以通常不会触发；但栏位极窄（比如 400px 的
## RenderSlot 被其他列压到 150px）时它会成为主导约束，缺这一项会左右溢出。
func _region_scale() -> float:
	if region.size.y <= 1.0:
		return 1.0
	# ⚠ 高度用**当前已打高度**（不是总高）——用户：「缩放是根据模型高度随时变化的」。
	# 打印过程中每次 progress 变化都重算（见 `set_print_state`），已打部分始终占 75%。
	# 进度 0 时用 1 层兜底（底板仍要画）。
	var need := _printed_height_px()
	if need <= 1.0:
		return 1.0
	_ensure_model_cache()
	# 进度 0 兜底：1 层也算「顶面 cap」的位置。用 solid_layers 算 top_i ，
	# 但 0 层时 top_i = -1 → 取 0（与 `_draw_top_cap` 的 `solid_layers <= 0` 提前
	# return 一致，此时根本没有 top cap，取 0 不影响结果）。
	var top_i := maxi(0, _solid_layers() - 1)
	# 最宽层半径（未缩放，单位像素）。`_cache_radii` 是预计算表，直接扫一遍
	# 比旧版 `_radius_at(k/total)` 的插值采样更准（旧版 k+=3 可能漏掉最宽处）。
	var max_r := 0.0
	for r in _cache_radii:
		max_r = maxf(max_r, r)
	if max_r <= 0.0:
		max_r = _radius_at_raw(0.0, _cache_curve)
	# —— 未缩放包围盒 ——
	# 水平：底板矩形宽 BED_SIZE 是固定 260，模型最宽处是 2×max_r；取较大者。
	# （宽度按全模型最宽算 —— 用户只要求「高度随时变」，宽度不变。）
	var span_x := maxf(BED_SIZE, max_r * 2.0)
	# 垂直：从底板矩形下沿（+BED_SIZE×ISO_SQUASH×0.5）到**已打部分**的顶端。
	# 顶端 = 已打最高层（solid_layers-1）的椭圆中心 - 顶面 cap 的 y 半径（向上凸）。
	var top_r := _radius_at_raw(float(mini(top_i, maxi(0, _cache_layers - 1))) / float(maxi(1, _cache_layers)), _cache_curve)
	# `need` 是 LAYER_HEIGHT_PX × max(1, solid_layers)，比已打最高层中心高一层 —
	# 已是保守的顶端（顶面 cap 的凸出不超过一层高度，除非模型顶端很粗：
	# top_r×ISO_SQUASH 可能超过 1.55 → 用 max 取两者较大的那个）。
	var span_y := maxf(need, float(top_i) * LAYER_HEIGHT_PX + top_r * ISO_SQUASH)
	span_y += BED_SIZE * ISO_SQUASH * 0.5   # 底板矩形下沿
	# 极小的防描边留白（不再承担「给模型留生长余量」的职责——那是几何本身）。
	# 4px：底板描边 2px + 抗锯齿边缘，够；再多就不是「最大」了。
	var avail_x := maxf(1.0, region.size.x - REGION_PAD * 2.0)
	var avail_y := maxf(1.0, region.size.y - REGION_PAD * 2.0)
	var s_h := avail_y / maxf(1.0, span_y)
	var s_w := avail_x / maxf(1.0, span_x)
	# 下限 0.05：栏位几乎被压没时的兜底（1418px 长单还剩 71px 高，不至于消失）。
	# 几何最大值 ×SCALE_FILL（0.75）—— 用户要求「最大降到现在的 75%」。
	# 缩小不会新增溢出：包围盒 × s ≤ 框 × 0.75 < 框。所以仍满足「不溢出」。
	return maxf(minf(s_h, s_w) * SCALE_FILL, 0.05)


func _on_viewport_resized() -> void:
	scale = Vector2.ONE * _region_scale()
	position = _default_anchor()
	queue_redraw()


## 调试用：打印视口/窗口实际尺寸，确认等距排布是否落在可视区
func _debug_dump_layout() -> void:
	var vp := get_viewport()
	print("[layout] viewport_rect=", vp.get_visible_rect(), " window=", vp.get_window().size,
			" anchor=", position, " bed=", BED_SIZE, " height=", LAYER_HEIGHT_PX * float(_total_layers()))


## 供控制器在每帧调用
func set_print_state(p_progress: float, p_tier: PrintSpeedTier, p_failed: bool) -> void:
	var prev_solid := _solid_layers()
	progress = clampf(p_progress, 0.0, 1.0)
	tier = p_tier
	failed = p_failed
	# 用户 2026-12-20：「缩放是根据模型高度随时变化的」——已打高度变了就要重算
	# scale 和 anchor（anchor 依赖 scale）。只在「已打层数」真的变了时才重算，
	# 避免每帧无谓的几何计算（`_push_view_state` 每帧都调本函数）。
	if _solid_layers() != prev_solid:
		scale = Vector2.ONE * _region_scale()
		position = _default_anchor()
	queue_redraw()


## 底板中心在节点局部原点（0,0）。模型从这里向上生长（y 减小）。
## 之前把 _bed_origin() 写成绝对值 + 节点自带 position，坐标被叠加了两次，
## 导致模型跑到屏幕右下角且尺寸错乱。
func _bed_origin() -> Vector2:
	return Vector2.ZERO


## == 缓存（2026-12 性能修复）==
##
## `_draw_solid()` 的内循环每帧要跑**几十万次**，每次都会：
##   `_radius_at()` → `_model_curve()` → `model_data.get("area_curve")`
##   `_total_layers()` → `_model_float(&"layers")` → `model_data.get(...)`
## 而 `Object.get(String)` 在 Godot 4.7 上实测 **~65µs/次**（对比数组索引 ~0.05µs），
## 于是 180 层模型一帧 `_draw_solid` 就要 **~2 秒**（实测 180 层 28823 次迭代 2064ms，
## 其中 1901ms 全花在 `_total_layers()` 的 `get()` 上）；1226 层的「云海青娥手办」
## 直接把游戏卡成幻灯片（玩家报「现在开始卡了」）。
##
## 修法：`model_data` 换模型时才读一次，之后走缓存；`_draw_solid` 的内循环用
## 局部变量 + 预计算的半径数组。数值来源不变（还是 model_data 的 area_curve /
## layers），只是不再每次迭代都查一遍。
var _cache_curve: PackedFloat32Array = PackedFloat32Array()
var _cache_layers: int = 180
## 每层半径（像素）的预计算表。`_draw_solid` 内循环只查这张表。
var _cache_radii: PackedFloat32Array = PackedFloat32Array()
var _cache_model_id: int = 0


## 模型换了（或第一次）就重建缓存。`model_data` 由控制器直接赋值（`_view.model_data = ...`），
## 所以不能只靠 setter —— 用 `get_instance_id()` 比较，换了才重建。
func _ensure_model_cache() -> void:
	var mid: int = model_data.get_instance_id() if model_data != null else 0
	if mid == _cache_model_id and _cache_radii.size() > 0:
		return
	_cache_model_id = mid
	_cache_layers = int(_model_float(&"layers", 180.0))
	_cache_curve = _model_curve_raw()
	# 预计算每层半径（与旧 `_radius_at(i / total)` 完全一致）。
	_cache_radii = PackedFloat32Array()
	_cache_radii.resize(_cache_layers)
	for i in _cache_layers:
		_cache_radii[i] = _radius_at_raw(float(i) / float(_cache_layers), _cache_curve)


## 从 Resource 安全取 area_curve（属性不存在或类型不符时返回空数组）
func _model_curve_raw() -> PackedFloat32Array:
	if model_data == null:
		return PackedFloat32Array()
	var v: Variant = model_data.get("area_curve")
	if v is PackedFloat32Array:
		return v
	return PackedFloat32Array()


## 从 Resource 安全取数值属性
func _model_float(prop: StringName, fallback: float) -> float:
	if model_data == null:
		return fallback
	var v: Variant = model_data.get(prop)
	if v is float or v is int:
		return float(v)
	return fallback


func _total_layers() -> int:
	_ensure_model_cache()
	return _cache_layers


## 轮廓半径（像素）：按 area_curve 线性插值，得到"塔状"剪影
func _radius_at(ratio: float) -> float:
	_ensure_model_cache()
	return _radius_at_raw(ratio, _cache_curve)


## 不碰缓存的纯函数版（`_ensure_model_cache` 里重建预计算表时用它，避免递归）。
func _radius_at_raw(ratio: float, curve: PackedFloat32Array) -> float:
	if curve.size() < 2:
		# 兜底：单调收窄的锥形，保证 demo 不会因数据缺失而空白
		return lerpf(0.60, 0.02, clampf(ratio, 0.0, 1.0)) * BED_SIZE * 0.5
	var last := curve.size() - 1
	var pos := clampf(ratio, 0.0, 1.0) * float(last)
	var i0 := int(floor(pos))
	var i1 := mini(i0 + 1, last)
	var t := pos - float(i0)
	return lerpf(curve[i0], curve[i1], t) * BED_SIZE * 0.5


## 某层的屏幕 y（椭圆中心）
func _layer_y(layer_index: int) -> float:
	return _bed_origin().y - float(layer_index) * LAYER_HEIGHT_PX


## 某个截面椭圆在局部 dy 处的半宽
func _half_width(r: float, dy_norm: float) -> float:
	var k := clampf(1.0 - dy_norm * dy_norm, 0.0, 1.0)
	return r * sqrt(k)


func _draw() -> void:
	# 0. 空闲：这台机手上没有活 → 只画「空闲中」，不画底板和模型。
	#    放在最前面直接返回：底板/模型画出来会让人以为「它在打一件空活」。
	if idle:
		_draw_idle_label()
		return

	# 1. 底板
	var bed := Rect2(_bed_origin() - Vector2(BED_SIZE, BED_SIZE * ISO_SQUASH) * 0.5,
			Vector2(BED_SIZE, BED_SIZE * ISO_SQUASH))
	draw_rect(bed, Color(0.16, 0.18, 0.20, 1.0), true)
	draw_rect(bed, Color(0.32, 0.35, 0.38, 1.0), false, 2.0)

	# 2. 实体：逐行扫描，每行取"最靠前（最低）的覆盖层"的宽度
	var solid_layers := int(progress * float(_total_layers()))
	_draw_solid(solid_layers)

	# 3. 层纹：比填充更深的颜色，读出"一层一层"的打印痕
	_draw_layer_rings(solid_layers)

	# 4. 顶面：极扁椭圆，封住当前截面（否则像开口的碗）
	_draw_top_cap(solid_layers)

	# 5. 支撑结构（视觉铺垫，P1 不做交互）
	_draw_supports(solid_layers)

	# 6. 当前层走线（喷嘴正在打的那一层，按速度档着色）
	_draw_current_path(solid_layers)

	# 7. 失败：炒面
	if failed:
		_draw_spaghetti(solid_layers)


## 实体填充。等距视图的正确判据是"行 vs 层"，不是"层 vs 层"：
## 对每一屏幕行，取**最高**的、覆盖该行的层，用该层在此行的宽度填充。
## 这样既不会上层遮住下层，也不会在半径变化处漏缝。
##
## == 性能（2026-12 修复，玩家报「现在开始卡了」）==
## 本函数每帧都跑（`set_print_state` → `queue_redraw`）。旧版内循环每步调
## `_total_layers()` / `_radius_at()` → 每次 `model_data.get(String)` ~65µs（实测），
## 于是 180 层一帧 ~2 秒、1226 层的「云海青娥手办」直接卡死。两步修：
##   ① 每层半径预计算进 `_cache_radii`（`_ensure_model_cache()` 建一次）；
##   ② 换算法：旧版是「逐行从顶层往下扫」—— 行数 ≈ 层数×1.55，每行平均扫 ~600 次
##      → **O(层²)**（1226 层 = 1.19M 次迭代/帧）。新版是「逐层填行」：
##      从最高层往下，每层只碰它覆盖的那 ryi/h 行（≈ 40 行），**已经被更高层填过
##      的行直接跳过** → O(层 × 半径)（≈ 50k 次），结果与旧版逐行等价。
## ⚠ 试过「每行从 `i = (origin_y-y)/h` 开始扫」的剪枝 —— **会改变结果**（剪掉了
##    更高的层，那里才是"最高的覆盖层"），已废弃，不要改回去。
func _draw_solid(solid_layers: int) -> void:
	if solid_layers <= 0:
		return
	_ensure_model_cache()
	var radii := _cache_radii
	var total := maxi(1, _cache_layers)
	var top_i := mini(solid_layers, total) - 1
	if top_i < 0:
		return
	var origin := _bed_origin()
	var origin_y := origin.y
	var origin_x := origin.x
	var squash := ISO_SQUASH
	var layer_h := LAYER_HEIGHT_PX
	var y_hi := int(floor(origin_y - float(top_i) * layer_h))
	var y_lo := int(floor(origin_y + radii[0] * squash + 2.0))
	if y_lo < y_hi:
		return
	var nrows := y_lo - y_hi + 1
	# 行 → 最高的覆盖层（-1 = 没被任何层覆盖）与该层在此行的半宽
	var row_i := PackedInt32Array()
	row_i.resize(nrows)
	row_i.fill(-1)
	var row_half := PackedFloat32Array()
	row_half.resize(nrows)
	# 从最高层往下：先到先得 = 该行取最高的覆盖层（与旧版"逐行从顶往下扫"等价）。
	var i := top_i
	while i >= 0:
		var ri := radii[i]
		var ryi := ri * squash
		if ryi >= 0.5:
			var cy := origin_y - float(i) * layer_h
			var ya := int(ceil(cy))
			var yb := int(floor(cy + ryi))
			if ya < y_hi:
				ya = y_hi
			if yb > y_lo:
				yb = y_lo
			var inv_ryi := 1.0 / maxf(0.0001, ryi)
			var y := ya
			while y <= yb:
				var idx := y - y_hi
				if row_i[idx] >= 0:
					y += 1
					continue
				var dy := float(y) - cy
				var k := clampf(1.0 - (dy * inv_ryi) * (dy * inv_ryi), 0.0, 1.0)
				var half := ri * sqrt(k)
				if half > 0.5:
					row_i[idx] = i
					row_half[idx] = half
				y += 1
		i -= 1
	# 逐行画（顺序与旧版一致：y 从 y_hi 到 y_lo）
	var inv_solid := 1.0 / float(maxi(1, solid_layers))
	var y2 := y_hi
	while y2 <= y_lo:
		var idx2 := y2 - y_hi
		var bi := row_i[idx2]
		if bi >= 0:
			var shade := 0.50 + 0.50 * (float(bi) * inv_solid)
			var col := SOLID_COLOR * shade
			col.a = 1.0
			var h := row_half[idx2]
			draw_rect(Rect2(Vector2(origin_x - h, float(y2)), Vector2(h * 2.0, 1.0)), col, true)
		y2 += 1


## 层纹：每隔 2 层描一次轮廓，颜色压暗 20%。
## 不描最顶层——那是顶面，由 _draw_top_cap 负责，否则会与顶盖边缘打架。
func _draw_layer_rings(solid_layers: int) -> void:
	var origin := _bed_origin()
	var limit := solid_layers - 1
	var i := 0
	while i < limit:
		var r := _radius_at(float(i) / float(_total_layers()))
		if r >= 3.0:
			var shade := 0.50 + 0.50 * (float(i) / float(maxi(1, solid_layers)))
			var col := SOLID_COLOR * (shade * 0.80)
			col.a = 1.0
			draw_polyline(_ellipse_points(origin, r, origin.y - float(i) * LAYER_HEIGHT_PX), col, 1.0, true)
		i += 2


## 某个椭圆截面的闭合折线
func _ellipse_points(center: Vector2, r: float, y: float) -> PackedVector2Array:
	var pts := PackedVector2Array()
	for j in PROFILE_POINTS:
		var a := TAU * float(j) / float(PROFILE_POINTS)
		pts.append(Vector2(center.x + cos(a) * r, y + sin(a) * r * ISO_SQUASH))
	return pts


## 顶面 = 当前层椭圆的"上半部分"，尺寸必须与层纹椭圆完全一致，
## 否则会露出一圈亮边，看起来像杯沿（实机验证第 2 次发现）。
## 椭圆形变（r × ISO_SQUASH）与 _ellipse_points 保持一致。
func _draw_top_cap(solid_layers: int) -> void:
	if solid_layers <= 0:
		return
	var top_i := solid_layers - 1
	var r_top := _radius_at(float(top_i) / float(_total_layers()))
	var y_top := _bed_origin().y - float(top_i) * LAYER_HEIGHT_PX
	var ry := r_top * ISO_SQUASH
	var shade := 0.50 + 0.50 * (float(top_i) / float(maxi(1, solid_layers)))
	var cap := SOLID_COLOR * (shade * 1.12)
	cap.a = 1.0
	var rows := maxi(2, int(ceil(ry)))
	for k in rows + 1:
		# 只画上半弧（dy ∈ [-ry, 0]），这就是玩家俯视看到的顶面
		var dy := -ry + ry * (float(k) / float(rows))
		var norm := dy / maxf(0.001, ry)
		var half := r_top * sqrt(maxf(0.0, 1.0 - norm * norm))
		if half < 1.0:
			continue
		draw_rect(Rect2(Vector2(_bed_origin().x - half, y_top + dy), Vector2(half * 2.0, 1.2)), cap, true)


## 支撑：画在轮廓最宽处外侧，避免穿模
func _draw_supports(solid_layers: int) -> void:
	var sf := _model_float(&"supports_from", -1.0)
	var st := _model_float(&"supports_to", -1.0)
	if sf < 0.0 or st <= sf or solid_layers <= 0:
		return
	var origin := _bed_origin()
	var total := float(_total_layers())
	var lf := int(total * sf)
	if solid_layers <= lf:
		return
	var widest := 0.0
	var k := 0
	while k < solid_layers:
		widest = maxf(widest, _radius_at(float(k) / total))
		k += 3
	var x := origin.x - widest - 12.0
	var top := origin.y - float(mini(solid_layers, int(total * st))) * LAYER_HEIGHT_PX
	draw_line(Vector2(x, origin.y), Vector2(x, top), SUPPORT_COLOR, 1.5)
	draw_line(Vector2(x - 7.0, origin.y), Vector2(x + 7.0, origin.y), SUPPORT_COLOR, 2.0)


## 当前层走线：过载偏黄、静默偏蓝，标准为浅灰
func _draw_current_path(solid_layers: int) -> void:
	if failed or solid_layers <= 0 or solid_layers >= _total_layers():
		return
	var r := _radius_at(float(solid_layers) / float(_total_layers()))
	var y := _bed_origin().y - float(solid_layers) * LAYER_HEIGHT_PX
	var tint := LAYER_COLOR
	if tier != null:
		if tier.id == &"overdrive":
			tint = tint.lerp(OVERDRIVE_TINT, 0.65)
		elif tier.id == &"silent":
			tint = tint.lerp(SILENT_TINT, 0.50)
	draw_polyline(_ellipse_points(_bed_origin(), r, y), tint, 2.0, true)


## 炒面：已打部分保留为半成品，顶部塌成一团耗材，并垂下几根散丝
func _draw_spaghetti(solid_layers: int) -> void:
	var r_top := _radius_at(float(maxi(0, solid_layers - 1)) / float(_total_layers()))
	var center := Vector2(_bed_origin().x, _bed_origin().y - float(solid_layers) * LAYER_HEIGHT_PX)
	# 光晕半径跟随模型尺寸，避免小模型配大光晕
	draw_circle(center, maxf(60.0, r_top * 2.4), Color(0.91, 0.33, 0.24, 0.10))
	var rng := RandomNumberGenerator.new()
	rng.seed = 20261101  # 固定种子：每次失败长相一致，便于反复比对
	var blob := Color(0.91, 0.33, 0.24, 1.0)
	# 缠绕团：半径随模型顶面收敛，不超出轮廓太多
	var base_r := maxf(10.0, r_top * 0.85)
	for i in 8:
		var pts := PackedVector2Array()
		var r0 := base_r * rng.randf_range(0.75, 1.15)
		for j in 20:
			var a := TAU * float(j) / 20.0
			var rr := r0 * (0.72 + 0.42 * sin(a * 3.0 + float(i)))
			pts.append(center + Vector2(cos(a) * rr, sin(a) * rr * 0.45 + float(i) * 1.5))
		pts.append(pts[0])
		# 用红色系深浅变化，不用纯黑（黑丝会让人以为是 bug）
		draw_polyline(pts, blob.darkened(0.10 * float(i)), 2.2, true)
	# 塌陷的散丝：沿模型外壁向下垂，长度有限
	for _k in 4:
		var sx := center.x + rng.randf_range(-base_r, base_r)
		draw_line(
			Vector2(sx, center.y + 4.0),
			Vector2(sx + rng.randf_range(-8.0, 8.0), center.y + rng.randf_range(14.0, 30.0)),
			blob.darkened(0.22), 1.2
		)


## 空闲画面：在渲染槽正中画一行「空闲中」。
##
## 用 `draw_string` 而不是 Label 节点：视图是 Node2D（整棵 LayerStackView
## 靠 `scale` 缩放），Label 要放进 Control 层级并再同步一次尺寸/缩放，
## 而这里只有一行字——直接画在当前坐标系里最省事，也和其余 `draw_*` 一致。
##
## 位置：`region` 给定就用槽中心；没给定就退回设计分辨率中心（避免落到 (0,0)
## 这行字跑到画面左上角）。
func _draw_idle_label() -> void:
	var center := region.get_center() if region.size.x > 1.0 else DESIGN_RESOLUTION * 0.5
	var font := ThemeDB.fallback_font
	if font == null:
		return
	var text := "空闲中"
	var font_size := 36
	# 用 `get_string_size` 而不是 `get_rect().size`：中文没有大小写/升降部，
	# get_string_size 给的宽度更准，居中不会偏。
	var sz := font.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1, font_size)
	var pos := Vector2(center.x - sz.x * 0.5, center.y + sz.y * 0.25)
	# 描一层暗色底影：底板颜色是深灰，避免文字与背景几乎同色看不清。
	draw_string(font, pos + Vector2(2.0, 2.0), text, HORIZONTAL_ALIGNMENT_LEFT, -1, font_size,
		Color(0.0, 0.0, 0.0, 0.45))
	draw_string(font, pos, text, HORIZONTAL_ALIGNMENT_LEFT, -1, font_size, Color(0.55, 0.58, 0.62, 0.85))
