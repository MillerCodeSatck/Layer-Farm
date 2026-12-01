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
const BED_SIZE := 360.0
## 轮廓采样点数量。越多越圆滑，越贵。
const PROFILE_POINTS := 72
## 每层在屏幕上的高度（像素）。与 LAYERS 相乘 ≈ 模型总高度。
const LAYER_HEIGHT_PX := 1.15
## 等距压扁比：椭圆的 y 半径 = x 半径 × 该值
const ISO_SQUASH := 0.55
## 顶面厚度（像素）。顶面必须极扁，否则中间状态会鼓成球。
const CAP_HALF_HEIGHT := 2.0

@export var model_data: Resource

## 由 demo 控制器注入：0..1 的打印进度
var progress: float = 0.0
## 当前速度档位（影响走线颜色）
var tier: PrintSpeedTier
## 是否处于失败状态（炒面）
var failed: bool = false


func _ready() -> void:
	set_process(true)


## 供控制器在每帧调用
func set_print_state(p_progress: float, p_tier: PrintSpeedTier, p_failed: bool) -> void:
	progress = clampf(p_progress, 0.0, 1.0)
	tier = p_tier
	failed = p_failed
	queue_redraw()


## 底部原点：让模型坐在底板中央
func _bed_origin() -> Vector2:
	return Vector2(0.0, BED_SIZE * 0.42)


## 从 Resource 安全取 area_curve（属性不存在或类型不符时返回空数组）
func _model_curve() -> PackedFloat32Array:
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
	return int(_model_float(&"layers", 180.0))


## 轮廓半径（像素）：按 area_curve 线性插值，得到"塔状"剪影
func _radius_at(ratio: float) -> float:
	var curve := _model_curve()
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
## 对每一屏幕行，从最高层往下找第一个覆盖它的层，用该层在此行的宽度填充。
## 这样既不会上层遮住下层，也不会在半径变化处漏缝。
func _draw_solid(solid_layers: int) -> void:
	if solid_layers <= 0:
		return
	var origin := _bed_origin()
	var r0 := _radius_at(0.0)
	var y_lowest := origin.y + r0 * ISO_SQUASH + 2.0
	var y_highest := origin.y - float(solid_layers - 1) * LAYER_HEIGHT_PX
	var y := int(floor(y_highest))
	while float(y) <= y_lowest:
		var best_i := -1
		var best_half := 0.0
		var i := solid_layers - 1
		while i >= 0:
			var ri := _radius_at(float(i) / float(_total_layers()))
			var ryi := ri * ISO_SQUASH
			var dy := float(y) - (origin.y - float(i) * LAYER_HEIGHT_PX)
			if dy >= 0.0 and dy <= ryi:
				var half := _half_width(ri, dy / maxf(0.0001, ryi))
				if half > 0.5:
					best_i = i
					best_half = half
					break
			i -= 1
		if best_i >= 0:
			var shade := 0.50 + 0.50 * (float(best_i) / float(maxi(1, solid_layers)))
			var col := SOLID_COLOR * shade
			col.a = 1.0
			draw_rect(Rect2(Vector2(origin.x - best_half, float(y)), Vector2(best_half * 2.0, 1.0)), col, true)
		y += 1


## 层纹：每隔 2 层描一次轮廓，颜色压暗 20%
func _draw_layer_rings(solid_layers: int) -> void:
	var origin := _bed_origin()
	var i := 0
	while i < solid_layers:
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


## 顶面：等距视角下是极扁的椭圆（高度 ≈ CAP_HALF_HEIGHT），宽度 = 当前层半径。
## 若按 r*ISO_SQUASH 画高椭圆，中间状态会鼓成一个球。
func _draw_top_cap(solid_layers: int) -> void:
	if solid_layers <= 0:
		return
	var top_i := solid_layers - 1
	var r_top := _radius_at(float(top_i) / float(_total_layers()))
	var y_top := _bed_origin().y - float(top_i) * LAYER_HEIGHT_PX
	var shade := 0.50 + 0.50 * (float(top_i) / float(maxi(1, solid_layers)))
	var cap := SOLID_COLOR * (shade * 1.10)
	cap.a = 1.0
	var pts := PackedVector2Array()
	for j in PROFILE_POINTS:
		var a := TAU * float(j) / float(PROFILE_POINTS)
		pts.append(Vector2(cos(a) * r_top, sin(a) * CAP_HALF_HEIGHT))
	draw_set_transform(Vector2(_bed_origin().x, y_top), 0.0, Vector2.ONE)
	draw_colored_polygon(pts, cap)
	draw_set_transform(Vector2.ZERO, 0.0, Vector2.ONE)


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
	var center := Vector2(_bed_origin().x, _bed_origin().y - float(solid_layers) * LAYER_HEIGHT_PX)
	draw_circle(center, 110.0, Color(0.91, 0.33, 0.24, 0.07))
	var rng := RandomNumberGenerator.new()
	rng.seed = 20261101  # 固定种子：每次失败长相一致，便于反复比对
	var blob := Color(0.91, 0.33, 0.24, 0.95)
	for i in 9:
		var pts := PackedVector2Array()
		var r0 := rng.randf_range(26.0, 66.0)
		for j in 24:
			var a := TAU * float(j) / 24.0
			var rr := r0 * (0.75 + 0.45 * sin(a * 3.0 + float(i)))
			pts.append(center + Vector2(cos(a) * rr, sin(a) * rr * 0.5 + float(i) * 2.0))
		pts.append(pts[0])
		draw_polyline(pts, blob.darkened(0.18 * float(i)), 3.0, true)
	# 塌陷的散丝
	for _k in 5:
		var sx := center.x + rng.randf_range(-30.0, 30.0)
		draw_line(
			Vector2(sx, center.y + 8.0),
			Vector2(sx + rng.randf_range(-24.0, 24.0), center.y + rng.randf_range(24.0, 52.0)),
			blob.darkened(0.25), 1.4
		)
