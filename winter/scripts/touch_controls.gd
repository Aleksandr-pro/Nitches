class_name WRS2Touch
extends Control

## WRS-2 touch controller.
##
## This replaced the first HUD's input handling, which is why nothing was
## drivable: that version only received events routed to a CanvasLayer with
## mouse_filter=IGNORE, so touches aimed at empty screen space never arrived.
##
## Design rules that make a touch racer actually playable:
##  * The whole lower-left quadrant is the steering wheel. You do not have to hit
##    a small circle with your thumb while looking at the road - any touch there
##    grabs the wheel at that angle.
##  * Steering is RELATIVE to where the thumb landed (or absolute, configurable):
##    rel = angle delta from the grab point, abs = the wheel follows the thumb.
##    Relative feels right for long corners, absolute for tight ones.
##  * Throttle and brake are full-height bars on the right, so a thumb never has
##    to aim precisely while the other thumb steers.
##  * Every release is handled by touch index, so lifting one thumb never drops
##    the other pedal.
##  * Multi-touch is mandatory: steering + throttle + drift at the same time.

signal drift_toggled(enabled: bool)
signal camera_toggled
signal reset_requested

const STEER_MODE_RELATIVE := 0
const STEER_MODE_ABSOLUTE := 1

## Fraction of screen width that belongs to the steering zone.
const STEER_ZONE_WIDTH := 0.46
## Fraction of screen height below which touches count as controls.
const CONTROL_ZONE_TOP := 0.34

const MAX_WHEEL_ANGLE := 2.35  # radians, ~135 degrees each way

var _throttle := 0.0
var _brake := 0.0
var _steer := 0.0
var _handbrake := false
var _drift_mode := false
var _steer_mode := STEER_MODE_RELATIVE
var _steer_sensitivity := 1.0
var _steer_deadzone := 0.06
var _wheel_size_scale := 1.0

var _steer_touch := -1
var _throttle_touch := -1
var _brake_touch := -1
var _drift_touch := -1

var _wheel_grab_angle := 0.0
var _wheel_angle := 0.0
var _wheel_center := Vector2.ZERO
var _wheel_radius := 120.0

var _drift_pressed_at := 0.0

var _throttle_rect := Rect2()
var _brake_rect := Rect2()
var _drift_rect := Rect2()
var _camera_rect := Rect2()
var _reset_rect := Rect2()

var _hover_drift := false

## Set by the game layer each frame so the HUD can show live telemetry.
var speed_kmh := 0.0
var rpm_ratio := 0.0
var gear := 1
var surface := "snow"
var drift_amount := 0.0


func _ready() -> void:
	# The controller must receive every touch, including ones that start on
	# empty screen space, so it covers the viewport and stops nothing above it.
	set_anchors_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_PASS
	_layout()
	get_viewport().size_changed.connect(_layout)


func _layout() -> void:
	var viewport_size := get_viewport().get_visible_rect().size
	var safe_x := maxf(viewport_size.x * 0.02, 12.0)
	var safe_y := maxf(viewport_size.y * 0.03, 10.0)

	# --- steering wheel: lower-left quadrant ------------------------------
	_wheel_radius = minf(viewport_size.x * 0.19, viewport_size.y * 0.30) * _wheel_size_scale
	_wheel_center = Vector2(
		safe_x + _wheel_radius + viewport_size.x * 0.02,
		viewport_size.y - safe_y - _wheel_radius)

	# --- pedals: right edge, full height of the lower zone ------------------
	# Tall bars, because a thumb on a moving phone needs a huge target and the
	# travel distance is what gives a sense of throttle.
	var pedal_width := minf(viewport_size.x * 0.155, 132.0)
	var pedal_height := minf(viewport_size.y * 0.42, 300.0)
	var right := viewport_size.x - safe_x
	var bottom := viewport_size.y - safe_y
	_throttle_rect = Rect2(right - pedal_width, bottom - pedal_height,
		pedal_width, pedal_height)
	_brake_rect = Rect2(right - pedal_width * 2.0 - 10.0, bottom - pedal_height * 0.86,
		pedal_width, pedal_height * 0.86)

	# --- round buttons ------------------------------------------------------
	var button := minf(viewport_size.x * 0.115, 96.0)
	_drift_rect = Rect2(
		right - pedal_width - button - 18.0,
		bottom - pedal_height - button - 12.0,
		button, button)
	var small := button * 0.72
	_camera_rect = Rect2(right - small, safe_y + small * 0.2, small, small)
	_reset_rect = Rect2(right - small * 2.0 - 12.0, safe_y + small * 0.2, small, small)
	queue_redraw()


func _process(delta: float) -> void:
	# The wheel springs back to centre when the thumb lifts, like a real rack.
	if _steer_touch < 0:
		_wheel_angle = lerpf(_wheel_angle, 0.0, clampf(delta * 6.5, 0.0, 1.0))
		var target := _wheel_angle / MAX_WHEEL_ANGLE * _steer_sensitivity
		_steer = move_toward(_steer, clampf(target, -1.0, 1.0), delta * 5.0)
		if absf(_steer) < _steer_deadzone:
			_steer = 0.0
	queue_redraw()


# --------------------------------------------------------------------------
# Voice input: what the vehicle should do this frame
# --------------------------------------------------------------------------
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


func set_steer_mode(mode: int) -> void:
	_steer_mode = mode


func set_steer_sensitivity(value: float) -> void:
	_steer_sensitivity = clampf(value, 0.3, 2.0)


func set_steer_deadzone(value: float) -> void:
	_steer_deadzone = clampf(value, 0.0, 0.3)


func set_wheel_size(value: float) -> void:
	_wheel_size_scale = clampf(value, 0.7, 1.4)
	_layout()


func get_steer_settings() -> Dictionary:
	return {
		"mode": _steer_mode,
		"sensitivity": _steer_sensitivity,
		"deadzone": _steer_deadzone,
		"wheel_size": _wheel_size_scale,
	}


# --------------------------------------------------------------------------
# Touch handling.  Deliberately explicit: every touch is classified once on
# press and tracked by index until it is released.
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
	var position := event.position
	if event.pressed:
		# Round buttons first: they sit inside the pedal zone visually.
		if _drift_rect.has_point(position):
			_drift_touch = event.index
			_drift_mode = not _drift_mode
			_drift_pressed_at = Time.get_ticks_msec() / 1000.0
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
		# Everything in the lower-left quadrant steers, not just the drawn wheel.
		if position.x < size.x * STEER_ZONE_WIDTH and position.y > size.y * CONTROL_ZONE_TOP:
			_steer_touch = event.index
			if _steer_mode == STEER_MODE_ABSOLUTE:
				_wheel_grab_angle = 0.0
				_update_absolute_steer(position)
			else:
				# Grab the wheel where the thumb landed: the touch point itself is
				# treated as the current rim position, so no sudden jump.
				_wheel_grab_angle = (position - _wheel_center).angle()
				_wheel_angle = clampf(
					((position - _wheel_center).angle() + PI * 0.5) , -MAX_WHEEL_ANGLE, MAX_WHEEL_ANGLE)
			return
		return

	# --- release -----------------------------------------------------------
	if event.index == _steer_touch:
		_steer_touch = -1
	elif event.index == _throttle_touch:
		_throttle_touch = -1
		_throttle = 0.0
	elif event.index == _brake_touch:
		_brake_touch = -1
		_brake = 0.0
	elif event.index == _drift_touch:
		_drift_touch = -1


func _handle_drag(event: InputEventScreenDrag) -> void:
	if event.index != _steer_touch:
		return
	if _steer_mode == STEER_MODE_ABSOLUTE:
		_update_absolute_steer(event.position)
		return
	var angle := (event.position - _wheel_center).angle()
	var delta := wrapf(angle - _wheel_grab_angle, -PI, PI)
	_wheel_grab_angle = angle
	_wheel_angle = clampf(_wheel_angle + delta, -MAX_WHEEL_ANGLE, MAX_WHEEL_ANGLE)
	_steer = clampf(_wheel_angle / MAX_WHEEL_ANGLE * _steer_sensitivity, -1.0, 1.0)
	if absf(_steer) < _steer_deadzone:
		_steer = 0.0


## Absolute mode: the wheel points at the thumb, scaled by how far it is from
## the wheel centre.  Simple, predictable, and the default for a new player.
func _update_absolute_steer(position: Vector2) -> void:
	var offset := position - _wheel_center
	var angle := offset.angle() + PI * 0.5
	_wheel_angle = clampf(angle, -MAX_WHEEL_ANGLE, MAX_WHEEL_ANGLE)
	_steer = clampf(_wheel_angle / MAX_WHEEL_ANGLE * _steer_sensitivity, -1.0, 1.0)
	if absf(_steer) < _steer_deadzone:
		_steer = 0.0


func force_release_all() -> void:
	_steer_touch = -1
	_throttle_touch = -1
	_brake_touch = -1
	_drift_touch = -1
	_throttle = 0.0
	_brake = 0.0
	_steer = 0.0


# --------------------------------------------------------------------------
# Drawing
# --------------------------------------------------------------------------
func _draw() -> void:
	_draw_cluster()
	_draw_wheel()
	_draw_pedal(_throttle_rect, Color(0.16, 0.74, 0.44), _throttle, true)
	_draw_pedal(_brake_rect, Color(0.88, 0.26, 0.24), _brake, false)
	_draw_round(_drift_rect, Color(0.99, 0.72, 0.15), _drift_mode)
	_draw_icon_button(_camera_rect, Color(0.58, 0.72, 0.96), "camera")
	_draw_icon_button(_reset_rect, Color(0.80, 0.82, 0.86), "reset")


func _draw_cluster() -> void:
	# Speed cluster top-centre: the only place the player looks away from the road.
	var center := Vector2(size.x * 0.5, size.y * 0.085)
	var panel := Rect2(center - Vector2(118, 46), Vector2(236, 92))
	var style := StyleBoxFlat.new()
	style.bg_color = Color(0.04, 0.06, 0.09, 0.46)
	style.set_corner_radius_all(20)
	style.content_margin_left = 18
	style.content_margin_right = 18
	draw_style_box(style, panel)

	var font := ThemeDB.fallback_font
	var speed_text := str(int(round(speed_kmh)))
	draw_string(font, center + Vector2(-100, 14), speed_text,
		HORIZONTAL_ALIGNMENT_CENTER, 200, 54, Color(1, 1, 1, 0.96))
	draw_string(font, center + Vector2(-100, 38), "км/ч",
		HORIZONTAL_ALIGNMENT_CENTER, 200, 15, Color(0.85, 0.9, 1, 0.72))

	# Gear + surface line under the speed.
	var gear_text := "R" if speed_kmh < -1.0 else str(gear)
	draw_string(font, panel.position + Vector2(12, panel.size.y - 12), gear_text,
		HORIZONTAL_ALIGNMENT_LEFT, -1, 20, Color(0.95, 0.98, 1, 0.92))
	var surface_text := _surface_label()
	draw_string(font, panel.position + Vector2(52, panel.size.y - 12), surface_text,
		HORIZONTAL_ALIGNMENT_LEFT, -1, 15, _surface_color())

	# RPM strip.
	var bar := Rect2(panel.position + Vector2(12, panel.size.y - 6),
		Vector2(panel.size.x - 24, 4))
	draw_rect(bar, Color(0.1, 0.13, 0.18, 0.55))
	var fill_color := Color(0.35, 0.88, 0.66)
	if rpm_ratio > 0.9:
		fill_color = Color(0.95, 0.30, 0.24)
	elif rpm_ratio > 0.72:
		fill_color = Color(0.98, 0.74, 0.20)
	draw_rect(Rect2(bar.position, Vector2(bar.size.x * clampf(rpm_ratio, 0, 1), bar.size.y)), fill_color)

	# Drift meter: a bar that fills while sliding, so the player can feel it.
	if drift_amount > 0.05:
		var drift_bar := Rect2(panel.position + Vector2(12, panel.size.y + 6),
			Vector2((panel.size.x - 24) * clampf(drift_amount, 0, 1), 3))
		draw_rect(drift_bar, Color(0.99, 0.72, 0.15, 0.9))


func _surface_label() -> String:
	match surface:
		"asphalt":
			return "АСФАЛЬТ"
		"ice":
			return "ЛЁД"
		"slush":
			return "КАША"
		_:
			return "СНЕГ"


func _surface_color() -> Color:
	match surface:
		"ice":
			return Color(0.62, 0.88, 1.0)
		"slush":
			return Color(0.82, 0.76, 0.62)
		"asphalt":
			return Color(0.86, 0.89, 0.94)
		_:
			return Color(0.93, 0.97, 1.0)


func _draw_wheel() -> void:
	var radius := _wheel_radius
	var rim_width := radius * 0.19
	# Rim: soft white, low opacity so the road stays visible underneath.
	draw_arc(_wheel_center, radius, 0.0, TAU, 72, Color(0.03, 0.05, 0.08, 0.34), rim_width + 3.0, true)
	draw_arc(_wheel_center, radius, 0.0, TAU, 72, Color(1, 1, 1, 0.50), rim_width, true)
	# Hub.
	draw_circle(_wheel_center, radius * 0.30, Color(0.04, 0.06, 0.09, 0.40))
	draw_circle(_wheel_center, radius * 0.26, Color(1, 1, 1, 0.16))
	# Three spokes, rotated with the wheel.
	for i in 3:
		var angle := _wheel_angle + float(i) * TAU / 3.0 - PI * 0.5
		var dir := Vector2(cos(angle), sin(angle))
		draw_line(_wheel_center + dir * radius * 0.24, _wheel_center + dir * radius * 0.94,
			Color(1, 1, 1, 0.46), radius * 0.115, true)
	# Top marker: reads the wheel angle at a glance.
	var marker := _wheel_center + Vector2(0, -radius * 0.94).rotated(_wheel_angle)
	draw_circle(marker, radius * 0.075, Color(0.99, 0.72, 0.15, 0.9))
	# Steering input arc, so the driver can see how much lock is applied.
	draw_arc(_wheel_center, radius * 1.10, -PI * 0.5, -PI * 0.5 + _steer * PI * 0.42,
		32, Color(0.99, 0.72, 0.15, 0.55), 4.0, true)


func _draw_pedal(rect: Rect2, tint: Color, value: float, is_throttle: bool) -> void:
	var radius := int(rect.size.x * 0.30)
	var style := StyleBoxFlat.new()
	style.bg_color = Color(tint.r, tint.g, tint.b, 0.40)
	style.set_corner_radius_all(radius)
	draw_style_box(style, rect)

	var inset := rect.grow(-rect.size.x * 0.09)
	var face := StyleBoxFlat.new()
	face.bg_color = Color(tint.r, tint.g, tint.b, 0.42).lightened(0.30)
	face.set_corner_radius_all(int(inset.size.x * 0.32))
	draw_style_box(face, inset)

	if value > 0.01:
		var amount := inset.size.y * value
		var fill := Rect2(Vector2(inset.position.x, inset.end.y - amount),
			Vector2(inset.size.x, amount))
		var fill_style := StyleBoxFlat.new()
		fill_style.bg_color = Color(1, 1, 1, 0.34)
		fill_style.set_corner_radius_all(int(inset.size.x * 0.30))
		draw_style_box(fill_style, fill)

	# Icon: chevron, no words (house rule).
	var center := rect.get_center()
	var w := rect.size.x * 0.21
	var h := rect.size.y * 0.055
	var icon := Color(1, 1, 1, 0.94)
	var y_tip := center.y - h if is_throttle else center.y + h
	var y_base := center.y + h * 0.7 if is_throttle else center.y - h * 0.7
	draw_line(Vector2(center.x, y_tip), Vector2(center.x - w, y_base), icon, rect.size.x * 0.085, true)
	draw_line(Vector2(center.x, y_tip), Vector2(center.x + w, y_base), icon, rect.size.x * 0.085, true)


func _draw_round(rect: Rect2, tint: Color, active: bool) -> void:
	var center := rect.get_center()
	var radius := rect.size.x * 0.5
	draw_circle(center, radius, Color(tint.r, tint.g, tint.b, 0.62 if active else 0.40))
	draw_circle(center, radius * 0.88, Color(0.05, 0.07, 0.10, 0.28))
	if active:
		draw_arc(center, radius * 0.96, 0.0, TAU, 40, Color(1, 1, 1, 0.85), 3.0, true)
	# Drift icon: a car slewing sideways - body plus two slip marks.
	var line := Color(1, 1, 1, 0.94)
	draw_arc(center + Vector2(-radius * 0.10, -radius * 0.05), radius * 0.34,
		-PI * 0.85, PI * 0.30, 20, line, radius * 0.10, true)
	draw_arc(center + Vector2(radius * 0.26, radius * 0.18), radius * 0.24,
		PI * 0.10, PI * 1.35, 20, Color(1, 1, 1, 0.55), radius * 0.075, true)


func _draw_icon_button(rect: Rect2, tint: Color, icon: String) -> void:
	var center := rect.get_center()
	var radius := rect.size.x * 0.5
	draw_circle(center, radius, Color(0.05, 0.07, 0.10, 0.38))
	draw_arc(center, radius * 0.92, 0.0, TAU, 32, Color(tint.r, tint.g, tint.b, 0.55), 2.0, true)
	var line := Color(1, 1, 1, 0.85)
	if icon == "camera":
		# Simple camera body + lens.
		var body := Rect2(center - Vector2(radius * 0.42, radius * 0.26), Vector2(radius * 0.84, radius * 0.52))
		draw_rect(body, line, false, 2.0)
		draw_circle(center + Vector2(0, radius * 0.02), radius * 0.20, line)
	else:
		# Circular arrow for "reset".
		draw_arc(center, radius * 0.42, -PI * 0.2, PI * 1.5, 24, line, 2.4, true)
		var tip := center + Vector2(cos(PI * 1.5), sin(PI * 1.5)) * radius * 0.42
		draw_line(tip, tip + Vector2(-radius * 0.18, -radius * 0.10), line, 2.4, true)
		draw_line(tip, tip + Vector2(radius * 0.10, -radius * 0.20), line, 2.4, true)


# --------------------------------------------------------------------------
# Desktop parity: keyboard gets merged into the same state by the game layer.
# --------------------------------------------------------------------------
func apply_keyboard(throttle: float, brake: float, steer: float, handbrake: bool) -> void:
	_throttle = maxf(_throttle, throttle)
	_brake = maxf(_brake, brake)
	if absf(steer) > absf(_steer):
		_steer = steer
		_wheel_angle = steer * MAX_WHEEL_ANGLE
	_handbrake = handbrake
