# SPDX-License-Identifier: GPL-3.0-or-later
## 层积演出：用一条 Line2D 代表"当前层的走线"，随进度逐层抬高；
## 用已完成的轮廓多边形堆叠出"从底板长出来"的体积感。
##
## 这是原型 P1 的核心验证物（GDD 风险 4）：2.5D 能否承载"生长感"。
## 所有可见参数集中在本文件顶部常量，方便快速调参试拍。
extends Node2D

## 底面描边色（每层）
const LAYER_COLOR := Color(0.79, 0.80, 0.82, 1.0)
## 已完成层的填充色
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
const PROFILE_POINTS := 96
## 每层在屏幕上的高度（像素）。小 = 更"真实"，大 = 更"可见"。
const LAYER_HEIGHT_PX := 1.35
## 每帧刷新堆叠网格的最大层龄差（用于削峰）
const MAX_STACK_LAYERS := 220

@export var model_data: Resource

## 由 demo 控制器注入：0..1 的打印进度
var progress: float = 0.0
## 当前速度档位（影响走线颜色与速度感）
var tier: PrintSpeedTier
## 是否处于失败状态（炒面）
var failed: bool = false

var _stack: PackedVector2Array = PackedVector2Array()
var _last_stack_layer: int = 0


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
	return Vector2(0.0, BED_SIZE * 0.5)


## 轮廓半径：按 area_curve 插值，得到"下宽上尖"的形状
func _radius_at(ratio: float) -> float:
	var curve := _model_curve()
	if curve.size() < 2:
		# 兜底：一个简单的锥形，保证 demo 不会因数据缺失而空白
		return lerpf(0.46, 0.06, pow(ratio, 0.8))

	var last := curve.size() - 1
	var pos := clampf(ratio, 0.0, 1.0) * float(last)
	var i0 := int(floor(pos))
	var i1 := mini(i0 + 1, last)
	var t := pos - float(i0)
	return lerpf(curve[i0], curve[i1], t) * BED_SIZE * 0.5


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


## 生成某一层的闭合轮廓（等距视角：把圆压扁 + 抬升）
func _profile_at(layer_index: int) -> PackedVector2Array:
	var ratio := float(layer_index) / maxf(1.0, float(_total_layers()))
	var r := _radius_at(ratio)
	var y_lift := -float(layer_index) * LAYER_HEIGHT_PX
	var origin := _bed_origin() + Vector2(0.0, y_lift)

	var pts := PackedVector2Array()
	pts.resize(PROFILE_POINTS)
	for i in PROFILE_POINTS:
		var a := TAU * float(i) / float(PROFILE_POINTS)
		# 等距压缩：y 轴压到 0.55，制造俯视透视
		var local := Vector2(cos(a) * r, sin(a) * r * 0.55)
		# 轻微的不对称，避免"完美圆柱"的假感
		local.x += sin(a * 3.0) * r * 0.03
		pts[i] = origin + local
	return pts


func _total_layers() -> int:
	return int(_model_float(&"layers", 180.0))


func _draw() -> void:
	# 1. 底板
	var bed := Rect2(_bed_origin() - Vector2(BED_SIZE, BED_SIZE) * 0.5, Vector2(BED_SIZE, BED_SIZE))
	draw_rect(bed, Color(0.16, 0.18, 0.20, 1.0), true)
	draw_rect(bed, Color(0.32, 0.35, 0.38, 1.0), false, 2.0)

	# 2. 已完成的层：从下往上逐层描边，形成体积
	var solid_layers := mini(int(progress * float(_total_layers())), MAX_STACK_LAYERS)
	for i in range(0, solid_layers, 2):
		var pts := _profile_at(i)
		# 用折线闭合近似填充，成本远低于布尔多边形
		draw_colored_polygon(pts, SOLID_COLOR.darkened(0.25 * (1.0 - float(i) / float(maxi(1, solid_layers)))))

	# 3. 支撑结构（视觉铺垫，P1 不做交互）
	var sf := _model_float(&"supports_from", -1.0)
	var st := _model_float(&"supports_to", -1.0)
	if sf >= 0.0 and st > sf:
		var lf := float(_total_layers()) * sf
		var lt := minf(float(_total_layers()) * st, float(solid_layers))
		var x := -_radius_at(float(solid_layers) / maxf(1.0, float(_total_layers()))) * 0.7
		if lt > lf:
			draw_line(
				Vector2(x, _bed_origin().y),
				Vector2(x, _bed_origin().y - lt * LAYER_HEIGHT_PX),
				SUPPORT_COLOR, 1.5
			)

	# 4. 当前层走线（龙门架正在打的那一层）
	if progress > 0.0 and progress < 1.0 and not failed:
		var cur := int(progress * float(_total_layers()))
		var cur_pts := _profile_at(cur)
		var tint := LAYER_COLOR
		if tier != null:
			if tier.id == &"overdrive":
				tint = tint.lerp(OVERDRIVE_TINT, 0.65)
			elif tier.id == &"silent":
				tint = tint.lerp(SILENT_TINT, 0.5)
		# 闭合描边，模拟喷嘴走线
		cur_pts.append(cur_pts[0])
		draw_polyline(cur_pts, tint, 2.0, true)

	# 5. 失败：炒面（耗材缠成一团，抬离底板并畸变）
	if failed:
		_draw_spaghetti()


func _draw_spaghetti() -> void:
	var center := _bed_origin() + Vector2(0.0, -LAYER_HEIGHT_PX * float(_total_layers()) * progress * 0.6)
	var rng := RandomNumberGenerator.new()
	rng.seed = 20261101  # 固定种子：每次失败长相一致，便于反复比对
	var blob := Color(0.91, 0.33, 0.24, 0.95)
	for i in 9:
		var pts := PackedVector2Array()
		var r0 := rng.randf_range(30.0, 78.0)
		for j in 24:
			var a := TAU * float(j) / 24.0
			var rr := r0 * (0.75 + 0.45 * sin(a * 3.0 + float(i)))
			pts.append(center + Vector2(cos(a) * rr, sin(a) * rr * 0.5 + float(i) * 2.0))
		pts.append(pts[0])
		draw_polyline(pts, blob.darkened(0.18 * float(i)), 3.0, true)
	# 警示光晕，对应"机器亮红灯"
	draw_circle(center, 110.0, Color(0.91, 0.33, 0.24, 0.07))
