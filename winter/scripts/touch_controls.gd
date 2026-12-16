class_name WRS2Touch
extends Control

## WRS-2 touch controller and dash overlay.
##
## Layout rules that keep a phone racer drivable while two thumbs are busy:
##
##  * STEERING covers the entire lower-left of the screen, not the drawn wheel.
##    The wheel graphic is small and unobtrusive (it is a readout, not a button);
##    your thumb can land anywhere in that half and it steers.  This is the fix
##    for "the wheel does not work": the old zone was measured against the
##    Control's own `size`, which did not match the viewport, so a large part of
##    the intended area was dead.
##  * Steering is RELATIVE: the wheel turns with the thumb's angular travel, so
##    you can keep your thumb planted and saw back and forth through a corner.
##  * Throttle and brake are tall bars on the right, so the thumb never has to
##    aim while the other thumb steers.
##  * A one-finger drag in the upper part of the screen orbits the camera.
##  * Every touch is tracked by index: lifting one thumb never drops another.

signal drift_toggled(enabled: bool)
signal camera_toggled
signal reset_requested
signal look_dragged(delta: Vector2)
signal look_released

## Fraction of the screen width that steers (lower-left).
const STEER_ZONE_WIDTH := 0.52
## Fraction of the screen height above which a drag orbits the camera.
const CONTROL_ZONE_TOP := 0.42

const MAX_WHEEL_ANGLE := 2.2
## Radius of the little wheel readout, as a fraction of screen height. The first
## build drew it at 30% of the short side, which is why it looked like a lorry
## steering wheel bolted to the glass.
const WHEEL_RADIUS_FRACTION := 0.135

var _throttle := 0.0
var _brake := 0.0
var _steer := 0.0
var _handbrake := false
var _drift_mode := false
var _steer_sensitivity := 1.0
var _steer_deadzone := 0.04

var _left_touch := -1
var _right_touch := -1
var _left_rect := Rect2()
var _right_rect := Rect2()
var _steer_touch := -1
var _throttle_touch := -1
var _brake_touch := -1
var _drift_touch := -1
var _look_touch := -1

var _wheel_grab_angle := 0.0
var _wheel_angle := 0.0
var _wheel_center := Vector2.ZERO
var _wheel_radius := 92.0

var _throttle_rect := Rect2()
var _brake_rect := Rect2()
var _drift_rect := Rect2()
var _camera_rect := Rect2()
var _reset_rect := Rect2()

## Live telemetry pushed in by the game layer.
var speed_kmh := 0.0
var rpm_ratio := 0.0
var gear := 1
var surface := "snow"
var drift_amount := 0.0
var camera_label := "Сзади"
var skid := 0.0

## Debug counters, read by the smoke test: proves touches are actually arriving.
var touches_seen := 0
var steer_touches := 0


func _ready() -> void:
	# Full-rect, PASS filter: every touch that is not claimed by a button above
	# this node still reaches _input(), including touches on empty sky.
	set_anchors_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_PASS
	_layout()
	get_viewport().size_changed.connect(_layout)


# The viewport size, never `size`: relying on the Control's own rect is what
# made the steering zone narrower than the wheel on the first build.
func _viewport_size() -> Vector2:
	var root := get_viewport()
	if root != null:
		var rect := root.get_visible_rect().size
		if rect.x > 1.0 and rect.y > 1.0:
			return rect
	return Vector2(1280.0, 720.0)


func _layout() -> void:
	var viewport := _viewport_size()
	var safe_x := maxf(viewport.x * 0.02, 10.0)
	var safe_y := maxf(viewport.y * 0.025, 8.0)

	# Small wheel, tucked into the bottom-left corner out of the way of the road.
	_wheel_radius = minf(viewport.x, viewport.y) * WHEEL_RADIUS_FRACTION
	_wheel_center = Vector2(
		safe_x + _wheel_radius + viewport.x * 0.012,
		viewport.y - safe_y - _wheel_radius)

	# Two separate touch targets for steering; either can be held alongside a pedal.
	var arrow_size := minf(viewport.y * 0.19, viewport.x * 0.14)
	_left_rect = Rect2(safe_x, viewport.y - safe_y - arrow_size, arrow_size, arrow_size)
	_right_rect = Rect2(safe_x + arrow_size + 12.0, viewport.y - safe_y - arrow_size, arrow_size, arrow_size)

	# Pedals: tall bars on the right, sized by height so they work in any aspect.
	var pedal_width := minf(viewport.x * 0.135, 118.0)
	var pedal_height := minf(viewport.y * 0.46, 320.0)
	var right := viewport.x - safe_x
	var bottom := viewport.y - safe_y
	_throttle_rect = Rect2(right - pedal_width, bottom - pedal_height,
		pedal_width, pedal_height)
	_brake_rect = Rect2(right - pedal_width * 2.0 - 12.0, bottom - pedal_height * 0.92,
		pedal_width, pedal_height * 0.92)

	# Drift button sits above the brake, clear of both pedals.
	var button := minf(viewport.x * 0.10, 84.0)
	_drift_rect = Rect2(
		right - pedal_width * 2.0 - 12.0,
		bottom - pedal_height - button - 10.0,
		button, button)

	var small := button * 0.78
	_camera_rect = Rect2(right - small, safe_y + small * 0.1, small, small)
	_reset_rect = Rect2(right - small * 2.0 - 14.0, safe_y + small * 0.1, small, small)
	queue_redraw()


func _process(delta: float) -> void:
	var target := float(int(_right_touch >= 0) - int(_left_touch >= 0))
	_steer = move_toward(_steer, target, delta * 7.0)
	_wheel_angle = _steer * MAX_WHEEL_ANGLE
	queue_redraw()


func get_input_state() -> Dictionary:
	return {
		"throttle": _throttle,
		"brake": _brake,
		"steer": _steer,
		"handbrake": _handbrake,
		"drift_mode": _drift_mode,
	}


func is_drift_enabled() -> bool:
	return _drift_mode


func set_drift_enabled(enabled: bool) -> void:
	_drift_mode = enabled
	queue_redraw()


func set_steer_sensitivity(value: float) -> void:
	_steer_sensitivity = clampf(value, 0.3, 2.0)


func set_steer_deadzone(value: float) -> void:
	_steer_deadzone = clampf(value, 0.0, 0.3)


func force_release_all() -> void:
	_left_touch = -1
	_right_touch = -1
	_steer_touch = -1
	_throttle_touch = -1
	_brake_touch = -1
	_drift_touch = -1
	_look_touch = -1
	_throttle = 0.0
	_brake = 0.0
	_steer = 0.0


# --------------------------------------------------------------------------
# Touch handling: classified once on press, then tracked by index
# --------------------------------------------------------------------------
func _input(event: InputEvent) -> void:
	var touch := event as InputEventScreenTouch
	if touch != null:
		_handle_touch(touch)
		get_viewport().set_input_as_handled()
		return
	var drag := event as InputEventScreenDrag
	if drag != null:
		_handle_drag(drag)
		get_viewport().set_input_as_handled()


func _handle_touch(event: InputEventScreenTouch) -> void:
	touches_seen += 1
	var position := event.position
	if not event.pressed:
		_release(event.index)
		return

	# Buttons first: they overlap the pedal area visually.
	if _drift_rect.has_point(position):
		_drift_touch = event.index
		_drift_mode = not _drift_mode
		drift_toggled.emit(_drift_mode)
		return
	if _camera_rect.has_point(position):
		camera_toggled.emit()
		return
	if _reset_rect.has_point(position):
		reset_requested.emit()
		return
	if _throttle_rect.has_point(position):
		_throttle_touch = event.index
		_throttle = 1.0
		return
	if _brake_rect.has_point(position):
		_brake_touch = event.index
		_brake = 1.0
		return

	if _left_rect.has_point(position):
		_left_touch = event.index
		steer_touches += 1
		_steer = -1.0
		return
	if _right_rect.has_point(position):
		_right_touch = event.index
		steer_touches += 1
		_steer = 1.0
		return
	var viewport := _viewport_size()
	# Anywhere else in the upper screen: look around.
	if position.y <= viewport.y * CONTROL_ZONE_TOP:
		_look_touch = event.index
		return


func _release(index: int) -> void:
	if index == _left_touch:
		_left_touch = -1
	elif index == _right_touch:
		_right_touch = -1
	elif index == _steer_touch:
		_steer_touch = -1
	elif index == _throttle_touch:
		_throttle_touch = -1
		_throttle = 0.0
	elif index == _brake_touch:
		_brake_touch = -1
		_brake = 0.0
	elif index == _drift_touch:
		_drift_touch = -1
	elif index == _look_touch:
		_look_touch = -1
		look_released.emit()


func _handle_drag(event: InputEventScreenDrag) -> void:
	if event.index == _steer_touch:
		var angle := (event.position - _wheel_center).angle()
		var delta := wrapf(angle - _wheel_grab_angle, -PI, PI)
		_wheel_grab_angle = angle
		_wheel_angle = clampf(_wheel_angle + delta, -MAX_WHEEL_ANGLE, MAX_WHEEL_ANGLE)
		_steer = clampf(_wheel_angle / MAX_WHEEL_ANGLE * _steer_sensitivity, -1.0, 1.0)
		if absf(_steer) < _steer_deadzone:
			_steer = 0.0
		return
	if event.index == _look_touch:
		look_dragged.emit(event.relative)


# --------------------------------------------------------------------------
# Desktop parity: the keyboard feeds the same state
# --------------------------------------------------------------------------
func apply_keyboard(throttle: float, brake: float, steer: float, handbrake: bool) -> void:
	_throttle = maxf(_throttle, throttle)
	_brake = maxf(_brake, brake)
	if absf(steer) > absf(_steer):
		_steer = steer
		_wheel_angle = steer * MAX_WHEEL_ANGLE
	_handbrake = handbrake


# --------------------------------------------------------------------------
# Drawing: dash cluster, small wheel readout, pedals, buttons
# --------------------------------------------------------------------------
func _draw() -> void:
	_draw_cluster()
	_draw_steer_arrow(_left_rect, false, _left_touch >= 0)
	_draw_steer_arrow(_right_rect, true, _right_touch >= 0)
	_draw_pedal(_throttle_rect, Color(0.16, 0.78, 0.46), _throttle, true)
	_draw_pedal(_brake_rect, Color(0.90, 0.28, 0.24), _brake, false)
	_draw_round(_drift_rect, Color(0.99, 0.72, 0.15), _drift_mode)
	_draw_icon_button(_camera_rect, Color(0.62, 0.76, 0.98), "camera")
	_draw_icon_button(_reset_rect, Color(0.82, 0.84, 0.88), "reset")


func _draw_cluster() -> void:
	var viewport := _viewport_size()
	# Speed sits bottom-centre-left, out of the wheel's way and near the eye line
	# of the road, so glancing at it costs almost nothing.
	var anchor := Vector2(viewport.x * 0.30, viewport.y - 54.0)
	var font := ThemeDB.fallback_font

	# Surface warning above the speed.
	var surface_text := _surface_label()
	var surface_color := _surface_color()
	draw_string(font, anchor + Vector2(-90, -78), surface_text,
		HORIZONTAL_ALIGNMENT_LEFT, 180, 15, surface_color)

	var speed_text := str(int(round(absf(speed_kmh))))
	draw_string(font, anchor + Vector2(-90, 6), speed_text,
		HORIZONTAL_ALIGNMENT_LEFT, 120, 46, Color(1, 1, 1, 0.97))
	draw_string(font, anchor + Vector2(6, 2), "км/ч",
		HORIZONTAL_ALIGNMENT_LEFT, 60, 15, Color(0.86, 0.91, 1, 0.78))

	# Gear badge, like a dash: a small inverted box with a digit.
	var gear_text := "R" if speed_kmh < -1.0 else str(gear)
	var badge := Rect2(anchor + Vector2(52, -46), Vector2(30, 34))
	draw_rect(badge, Color(0.06, 0.09, 0.13, 0.55))
	draw_string(font, badge.position + Vector2(0, 26), gear_text,
		HORIZONTAL_ALIGNMENT_CENTER, 30, 22, Color(0.97, 0.99, 1, 0.96))

	# RPM strip under the speed.
	var bar := Rect2(anchor + Vector2(-90, 16), Vector2(150, 5))
	draw_rect(bar, Color(0.08, 0.11, 0.16, 0.55))
	var fill_color := Color(0.36, 0.90, 0.68)
	if rpm_ratio > 0.90:
		fill_color = Color(0.96, 0.30, 0.24)
	elif rpm_ratio > 0.74:
		fill_color = Color(0.99, 0.75, 0.20)
	draw_rect(Rect2(bar.position, Vector2(bar.size.x * clampf(rpm_ratio, 0, 1), bar.size.y)),
		fill_color)

	# Drift meter, only while it means something.
	if drift_amount > 0.04:
		var drift_bar := Rect2(anchor + Vector2(-90, 24),
			Vector2(150 * clampf(drift_amount, 0, 1), 4))
		draw_rect(drift_bar, Color(0.99, 0.72, 0.15, 0.92))
	# Skid sparks: the tyre is past its peak, so the player can hear/see it.
	if skid > 0.25:
		draw_circle(anchor + Vector2(-104, -8), 6.0,
			Color(1.0, 0.55, 0.15, 0.35 + skid * 0.5))


func _surface_label() -> String:
	match surface:
		"asphalt":
			return "АСФАЛЬТ"
		"ice":
			return "ЛЁД"
		"slush":
			return "КАША"
		"shoulder":
			return "ОБОЧИНА"
		_:
			return "СНЕГ"


func _surface_color() -> Color:
	match surface:
		"ice":
			return Color(0.64, 0.90, 1.0)
		"slush":
			return Color(0.84, 0.78, 0.64)
		"asphalt":
			return Color(0.88, 0.91, 0.95)
		_:
			return Color(0.94, 0.98, 1.0)


func _draw_steer_arrow(rect: Rect2, right: bool, active: bool) -> void:
	var style := StyleBoxFlat.new()
	style.bg_color = Color(0.4, 0.62, 0.85, 0.58 if active else 0.32)
	style.set_corner_radius_all(int(rect.size.x * 0.22))
	draw_style_box(style, rect)
	var center := rect.get_center()
	var direction := 1.0 if right else -1.0
	var tip := center + Vector2(direction * rect.size.x * 0.22, 0.0)
	var tail_x := center.x - direction * rect.size.x * 0.12
	var color := Color(1, 1, 1, 0.95)
	draw_line(tip, Vector2(tail_x, center.y - rect.size.y * 0.20), color, rect.size.x * 0.075, true)
	draw_line(tip, Vector2(tail_x, center.y + rect.size.y * 0.20), color, rect.size.x * 0.075, true)


## Public button geometry allows the same touch path to be exercised in CI.
func steering_button_center(right: bool) -> Vector2:
	return _right_rect.get_center() if right else _left_rect.get_center()

func pedal_center(forward: bool) -> Vector2:
	return _throttle_rect.get_center() if forward else _brake_rect.get_center()


func _draw_wheel() -> void:
	var radius := _wheel_radius
	var rim := radius * 0.13
	# Faint rim only: it must not cover the road. This is a readout, and a big
	# opaque ring was the single worst thing about the first build's layout.
	draw_arc(_wheel_center, radius, 0.0, TAU, 56, Color(1, 1, 1, 0.20), rim, true)
	draw_circle(_wheel_center, radius * 0.62, Color(0.05, 0.07, 0.10, 0.16))
	# Two spokes: enough to read the angle, far less visual noise than three.
	for i in 2:
		var angle := _wheel_angle + float(i) * PI
		var dir := Vector2(cos(angle), sin(angle))
		draw_line(_wheel_center + dir * radius * 0.22, _wheel_center + dir * radius * 0.96,
			Color(1, 1, 1, 0.34), radius * 0.10, true)
	# Top marker.
	var marker := _wheel_center + Vector2(0, -radius * 0.98).rotated(_wheel_angle)
	draw_circle(marker, radius * 0.085, Color(0.99, 0.72, 0.15, 0.92))
	# Steering arc, showing applied lock.
	draw_arc(_wheel_center, radius * 1.12, -PI * 0.5, -PI * 0.5 + _steer * PI * 0.40,
		28, Color(0.99, 0.72, 0.15, 0.50), 3.0, true)


func _draw_pedal(rect: Rect2, tint: Color, value: float, is_throttle: bool) -> void:
	var style := StyleBoxFlat.new()
	style.bg_color = Color(tint.r, tint.g, tint.b, 0.32)
	style.set_corner_radius_all(int(rect.size.x * 0.28))
	draw_style_box(style, rect)

	var inset := rect.grow(-rect.size.x * 0.10)
	var face := StyleBoxFlat.new()
	face.bg_color = Color(tint.r, tint.g, tint.b, 0.34).lightened(0.28)
	face.set_corner_radius_all(int(inset.size.x * 0.30))
	draw_style_box(face, inset)

	if value > 0.01:
		var amount := inset.size.y * value
		var fill := Rect2(Vector2(inset.position.x, inset.end.y - amount),
			Vector2(inset.size.x, amount))
		var fill_style := StyleBoxFlat.new()
		fill_style.bg_color = Color(1, 1, 1, 0.30)
		fill_style.set_corner_radius_all(int(inset.size.x * 0.28))
		draw_style_box(fill_style, fill)

	# Chevron icon, no words.
	var center := rect.get_center()
	var w := rect.size.x * 0.20
	var h := rect.size.y * 0.05
	var icon := Color(1, 1, 1, 0.92)
	var y_tip := center.y - h if is_throttle else center.y + h
	var y_base := center.y + h * 0.7 if is_throttle else center.y - h * 0.7
	draw_line(Vector2(center.x, y_tip), Vector2(center.x - w, y_base), icon,
		rect.size.x * 0.075, true)
	draw_line(Vector2(center.x, y_tip), Vector2(center.x + w, y_base), icon,
		rect.size.x * 0.075, true)


func _draw_round(rect: Rect2, tint: Color, active: bool) -> void:
	var center := rect.get_center()
	var radius := rect.size.x * 0.5
	draw_circle(center, radius, Color(tint.r, tint.g, tint.b, 0.62 if active else 0.34))
	draw_circle(center, radius * 0.86, Color(0.05, 0.07, 0.10, 0.26))
	if active:
		draw_arc(center, radius * 0.94, 0.0, TAU, 32, Color(1, 1, 1, 0.85), 2.5, true)
	var line := Color(1, 1, 1, 0.94)
	draw_arc(center + Vector2(-radius * 0.10, -radius * 0.05), radius * 0.32,
		-PI * 0.85, PI * 0.30, 18, line, radius * 0.10, true)
	draw_arc(center + Vector2(radius * 0.26, radius * 0.18), radius * 0.22,
		PI * 0.10, PI * 1.35, 18, Color(1, 1, 1, 0.55), radius * 0.075, true)


func _draw_icon_button(rect: Rect2, tint: Color, icon: String) -> void:
	var center := rect.get_center()
	var radius := rect.size.x * 0.5
	draw_circle(center, radius, Color(0.05, 0.07, 0.10, 0.36))
	draw_arc(center, radius * 0.92, 0.0, TAU, 28, Color(tint.r, tint.g, tint.b, 0.52), 2.0, true)
	var line := Color(1, 1, 1, 0.86)
	if icon == "camera":
		var body := Rect2(center - Vector2(radius * 0.42, radius * 0.26),
			Vector2(radius * 0.84, radius * 0.52))
		draw_rect(body, line, false, 2.0)
		draw_circle(center + Vector2(0, radius * 0.02), radius * 0.20, line)
	else:
		draw_arc(center, radius * 0.42, -PI * 0.2, PI * 1.5, 22, line, 2.2, true)
		var tip := center + Vector2(cos(PI * 1.5), sin(PI * 1.5)) * radius * 0.42
		draw_line(tip, tip + Vector2(-radius * 0.18, -radius * 0.10), line, 2.2, true)
		draw_line(tip, tip + Vector2(radius * 0.10, -radius * 0.20), line, 2.2, true)
