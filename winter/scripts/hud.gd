class_name WRS2Hud
extends CanvasLayer

## WRS-2 touch HUD.
##
## Layout follows the house rules: everything sized for a phone held in two
## hands, controls at 42-52% opacity so the world stays visible, 56 dp minimum
## targets, and a big visual steering wheel on the left because that is what the
## driver actually wants to grab.  Right side: tall throttle and brake with
## depth, with the round drift and handbrake buttons between them.
##
## The HUD never drives the car directly - it publishes an input state the game
## layer reads, so keyboard and gamepad can feed the same state.

signal drift_toggled(enabled: bool)
signal camera_toggled
signal reset_requested

const DP := 1.0
const WHEEL_RADIUS_DP := 118.0
const PEDAL_WIDTH_DP := 86.0
const PEDAL_HEIGHT_DP := 168.0
const ROUND_BUTTON_DP := 62.0
const SAFE_MARGIN_X := 0.03
const SAFE_MARGIN_Y := 0.04

var _throttle := 0.0
var _brake := 0.0
var _steer := 0.0
var _handbrake := false
var _drift_mode := false

var _wheel_center := Vector2.ZERO
var _wheel_radius_px := 0.0
var _wheel_touch_id := -1
var _wheel_grab_angle := 0.0
var _wheel_angle := 0.0

var _throttle_touch_id := -1
var _brake_touch_id := -1

var _throttle_panel: Control
var _brake_panel: Control
var _speed_label: Label
var _gear_label: Label
var _surface_label: Label
var _drift_button: Control
var _rpm_bar: Control

var _root: Control
var _redraw_timer := 0.0


func _ready() -> void:
	layer = 10
	_build()


func _build() -> void:
	_root = Control.new()
	_root.name = "Root"
	_root.set_anchors_preset(Control.PRESET_FULL_RECT)
	_root.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(_root)

	# ---- speed cluster, top centre -----------------------------------------
	var cluster := PanelContainer.new()
	cluster.name = "Cluster"
	cluster.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var cluster_style := StyleBoxFlat.new()
	cluster_style.bg_color = Color(0.05, 0.07, 0.10, 0.42)
	cluster_style.set_corner_radius_all(22)
	cluster_style.content_margin_left = 26
	cluster_style.content_margin_right = 26
	cluster_style.content_margin_top = 10
	cluster_style.content_margin_bottom = 10
	cluster.add_theme_stylebox_override("panel", cluster_style)
	cluster.set_anchors_preset(Control.PRESET_CENTER_TOP)
	cluster.anchor_left = 0.5
	cluster.anchor_right = 0.5
	cluster.offset_left = -150
	cluster.offset_right = 150
	cluster.offset_top = 0
	cluster.offset_bottom = 108
	_root.add_child(cluster)

	var cluster_box := VBoxContainer.new()
	cluster_box.alignment = BoxContainer.ALIGNMENT_CENTER
	cluster.add_child(cluster_box)

	_speed_label = Label.new()
	_speed_label.text = "0"
	_speed_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_speed_label.add_theme_font_size_override("font_size", 58)
	_speed_label.add_theme_color_override("font_color", Color(1, 1, 1))
	cluster_box.add_child(_speed_label)

	var sub_row := HBoxContainer.new()
	sub_row.alignment = BoxContainer.ALIGNMENT_CENTER
	sub_row.add_theme_constant_override("separation", 16)
	cluster_box.add_child(sub_row)

	_gear_label = Label.new()
	_gear_label.text = "N"
	_gear_label.add_theme_font_size_override("font_size", 22)
	_gear_label.add_theme_color_override("font_color", Color(0.95, 0.97, 1.0))
	sub_row.add_child(_gear_label)

	_surface_label = Label.new()
	_surface_label.text = "СНЕГ"
	_surface_label.add_theme_font_size_override("font_size", 18)
	_surface_label.add_theme_color_override("font_color", Color(0.85, 0.92, 1.0, 0.85))
	sub_row.add_child(_surface_label)

	# ---- steering wheel, bottom left ---------------------------------------
	var wheel := SteeringWheel.new()
	wheel.name = "SteeringWheel"
	wheel.hud = self
	wheel.set_anchors_preset(Control.PRESET_BOTTOM_LEFT)
	wheel.anchor_left = 0.0
	wheel.anchor_top = 1.0
	wheel.anchor_right = 0.0
	wheel.anchor_bottom = 1.0
	_root.add_child(wheel)

	# ---- pedals, bottom right ----------------------------------------------
	_throttle_panel = _make_pedal("Throttle", Color(0.16, 0.72, 0.42), 0.0)
	_brake_panel = _make_pedal("Brake", Color(0.86, 0.24, 0.24), 1.0)

	# ---- round buttons: drift + camera -------------------------------------
	_drift_button = _make_round_button("Drift", Color(0.98, 0.72, 0.16))
	_drift_button.pressed.connect(_on_drift_pressed)

	var camera_button := _make_round_button("Camera", Color(0.60, 0.72, 0.95))
	camera_button.pressed.connect(func() -> void: camera_toggled.emit())
	camera_button.name = "CameraButton"

	# ---- rpm strip under the cluster ---------------------------------------
	_rpm_bar = Control.new()
	_rpm_bar.name = "RpmBar"
	_rpm_bar.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_rpm_bar.set_anchors_preset(Control.PRESET_CENTER_TOP)
	_rpm_bar.anchor_left = 0.5
	_rpm_bar.anchor_right = 0.5
	_rpm_bar.offset_left = -150
	_rpm_bar.offset_right = 150
	_rpm_bar.offset_top = 112
	_rpm_bar.offset_bottom = 122
	_rpm_bar.draw.connect(_draw_rpm_bar)
	_root.add_child(_rpm_bar)

	_layout()


func _make_pedal(node_name: String, color: Color, _side: float) -> Control:
	var panel := PedalPanel.new()
	panel.name = node_name
	panel.tint = color
	panel.hud = self
	panel.set_anchors_preset(Control.PRESET_BOTTOM_RIGHT)
	panel.anchor_left = 1.0
	panel.anchor_right = 1.0
	panel.anchor_top = 1.0
	panel.anchor_bottom = 1.0
	_root.add_child(panel)
	return panel


func _make_round_button(node_name: String, color: Color) -> Control:
	var button := RoundTouchButton.new()
	button.name = node_name
	button.tint = color
	button.set_anchors_preset(Control.PRESET_BOTTOM_RIGHT)
	button.anchor_left = 1.0
	button.anchor_right = 1.0
	button.anchor_top = 1.0
	button.anchor_bottom = 1.0
	_root.add_child(button)
	return button


## Positions everything from the current viewport, honouring the safe area.
func _layout() -> void:
	var viewport_size := get_viewport().get_visible_rect().size
	var safe_x := viewport_size.x * SAFE_MARGIN_X
	var safe_y := viewport_size.y * SAFE_MARGIN_Y
	var wheel_radius := minf(viewport_size.x * 0.20, 150.0)
	_wheel_radius_px = wheel_radius
	_wheel_center = Vector2(safe_x + wheel_radius + 12.0,
		viewport_size.y - safe_y - wheel_radius - 12.0)

	var wheel_node := _root.get_node_or_null("SteeringWheel") as Control
	if wheel_node != null:
		wheel_node.position = _wheel_center - Vector2(wheel_radius, wheel_radius)
		wheel_node.size = Vector2(wheel_radius, wheel_radius) * 2.0

	var pedal_w := minf(viewport_size.x * 0.145, 108.0)
	var pedal_h := minf(viewport_size.y * 0.30, 230.0)
	var right_x := viewport_size.x - safe_x
	var bottom_y := viewport_size.y - safe_y

	if _throttle_panel != null:
		_throttle_panel.size = Vector2(pedal_w, pedal_h)
		_throttle_panel.position = Vector2(right_x - pedal_w, bottom_y - pedal_h)
	if _brake_panel != null:
		_brake_panel.size = Vector2(pedal_w, pedal_h * 0.82)
		_brake_panel.position = Vector2(right_x - pedal_w * 2.0 - 14.0, bottom_y - pedal_h * 0.82)

	var round_size := minf(viewport_size.x * 0.135, 86.0)
	if _drift_button != null:
		_drift_button.size = Vector2(round_size, round_size)
		_drift_button.position = Vector2(
			right_x - pedal_w - round_size - 22.0,
			bottom_y - pedal_h - round_size - 16.0)

	var camera_button := _root.get_node_or_null("CameraButton") as Control
	if camera_button != null:
		camera_button.size = Vector2(round_size * 0.82, round_size * 0.82)
		camera_button.position = Vector2(right_x - round_size * 0.82, safe_y)


func _process(delta: float) -> void:
	_redraw_timer += delta
	if _redraw_timer > 0.06:
		_redraw_timer = 0.0
		if _rpm_bar != null:
			_rpm_bar.queue_redraw()
		if _throttle_panel != null:
			_throttle_panel.queue_redraw()
		if _brake_panel != null:
			_brake_panel.queue_redraw()
	# Wheel steering eases back to centre when released, like a real rack.
	if _wheel_touch_id < 0:
		_steer = lerpf(_steer, 0.0, clampf(delta * 7.0, 0.0, 1.0))
		_wheel_angle = lerpf(_wheel_angle, _steer, clampf(delta * 10.0, 0.0, 1.0))
	var wheel_node := _root.get_node_or_null("SteeringWheel")
	if wheel_node != null:
		wheel_node.queue_redraw()


func _draw_rpm_bar() -> void:
	var rect := Rect2(Vector2.ZERO, _rpm_bar.size)
	_rpm_bar.draw_rect(rect, Color(0.05, 0.07, 0.10, 0.40))
	var ratio := clampf(_rpm_ratio, 0.0, 1.0)
	var fill := Rect2(Vector2(2, 2), Vector2((_rpm_bar.size.x - 4) * ratio, _rpm_bar.size.y - 4))
	var color := Color(0.35, 0.85, 0.65)
	if ratio > 0.86:
		color = Color(0.95, 0.30, 0.24)
	elif ratio > 0.70:
		color = Color(0.97, 0.72, 0.20)
	_rpm_bar.draw_rect(fill, color)


# --------------------------------------------------------------------------
# State published to the game layer
# --------------------------------------------------------------------------
var _rpm_ratio := 0.0
var _drift_label_flash := 0.0


func get_input_state() -> Dictionary:
	return {
		"throttle": _throttle,
		"brake": _brake,
		"steer": _steer,
		"handbrake": _handbrake,
		"drift_mode": _drift_mode,
	}


func update_telemetry(state: Dictionary) -> void:
	if _speed_label != null:
		_speed_label.text = "%d" % int(round(float(state.get("speed_kmh", 0.0))))
	if _gear_label != null:
		var gear := int(state.get("gear", 1))
		_gear_label.text = "R" if float(state.get("speed_mps", 0.0)) < -0.6 else str(gear)
	var surface := String(state.get("surface", "snow"))
	if _surface_label != null:
		_surface_label.text = _surface_text(surface)
		_surface_label.add_theme_color_override("font_color", _surface_color(surface))
	var rpm := float(state.get("rpm", 850.0))
	_rpm_ratio = clampf((rpm - 850.0) / (6800.0 - 850.0), 0.0, 1.0)


func _surface_text(surface: String) -> String:
	match surface:
		"asphalt":
			return "АСФАЛЬТ"
		"ice":
			return "ЛЁД"
		"slush":
			return "КАША"
		_:
			return "СНЕГ"


func _surface_color(surface: String) -> Color:
	match surface:
		"ice":
			return Color(0.62, 0.86, 1.0)
		"slush":
			return Color(0.78, 0.72, 0.60)
		"asphalt":
			return Color(0.86, 0.88, 0.92)
		_:
			return Color(0.92, 0.96, 1.0)


# --------------------------------------------------------------------------
# Touch handling
# --------------------------------------------------------------------------
func handle_touch(event: InputEventScreenTouch) -> bool:
	var position := event.position
	if event.pressed:
		# Steering wheel first: it is the biggest target.
		if position.distance_to(_wheel_center) <= _wheel_radius_px * 1.25:
			_wheel_touch_id = event.index
			_wheel_grab_angle = (position - _wheel_center).angle()
			return true
		if _throttle_panel != null and _throttle_panel.get_global_rect().has_point(position):
			_throttle_touch_id = event.index
			_throttle = 1.0
			return true
		if _brake_panel != null and _brake_panel.get_global_rect().has_point(position):
			_brake_touch_id = event.index
			_brake = 1.0
			return true
		return false
	# Release
	if event.index == _wheel_touch_id:
		_wheel_touch_id = -1
		return true
	if event.index == _throttle_touch_id:
		_throttle_touch_id = -1
		_throttle = 0.0
		return true
	if event.index == _brake_touch_id:
		_brake_touch_id = -1
		_brake = 0.0
		return true
	return false


func handle_drag(event: InputEventScreenDrag) -> bool:
	if event.index != _wheel_touch_id:
		return false
	var angle := (event.position - _wheel_center).angle()
	var delta := wrapf(angle - _wheel_grab_angle, -PI, PI)
	_wheel_grab_angle = angle
	# A real wheel turns ~1.5 turns lock to lock; we map that to -1..1.
	_wheel_angle = clampf(_wheel_angle + delta * -1.6, -PI * 1.4, PI * 1.4)
	_steer = clampf(_wheel_angle / (PI * 1.1), -1.0, 1.0)
	return true


func _on_drift_pressed() -> void:
	_drift_mode = not _drift_mode
	drift_toggled.emit(_drift_mode)
	if _drift_button != null:
		_drift_button.set_active(_drift_mode)


func is_drift_enabled() -> bool:
	return _drift_mode


func get_wheel_angle() -> float:
	return _wheel_angle


func set_drift_enabled(enabled: bool) -> void:
	_drift_mode = enabled
	if _drift_button != null:
		_drift_button.set_active(enabled)


# --------------------------------------------------------------------------
# Drawing primitives
# --------------------------------------------------------------------------
class SteeringWheel extends Control:
	var hud: WRS2Hud

	func _draw() -> void:
		var center := size * 0.5
		var radius := minf(size.x, size.y) * 0.5 - 4.0
		# Rim: a thick ring at ~46% opacity so the road stays readable.
		draw_arc(center, radius * 0.92, 0.0, TAU, 64, Color(1, 1, 1, 0.46), radius * 0.16, true)
		draw_arc(center, radius * 0.92, 0.0, TAU, 64, Color(0.05, 0.07, 0.10, 0.30), radius * 0.16 + 2.0, true)
		draw_circle(center, radius * 0.70, Color(0.05, 0.07, 0.10, 0.28))
		var angle: float = hud._wheel_angle if hud != null else 0.0
		# Spokes: three, like a road-car wheel.
		for i in 3:
			var spoke_angle := angle - PI * 0.5 + float(i) * TAU / 3.0
			var inner := center + Vector2(cos(spoke_angle), sin(spoke_angle)) * radius * 0.22
			var outer := center + Vector2(cos(spoke_angle), sin(spoke_angle)) * radius * 0.86
			draw_line(inner, outer, Color(1, 1, 1, 0.42), radius * 0.10, true)
		# Top marker so the driver can see the wheel's centre without looking.
		var top := center + Vector2(0, -radius * 0.92).rotated(angle)
		draw_circle(top, radius * 0.07, Color(0.98, 0.72, 0.16, 0.85))
		draw_circle(center, radius * 0.20, Color(0.10, 0.13, 0.18, 0.55))
		draw_circle(center, radius * 0.17, Color(1, 1, 1, 0.30))


class PedalPanel extends Control:
	var hud: WRS2Hud
	var tint := Color.WHITE

	func _draw() -> void:
		var rect := Rect2(Vector2.ZERO, size)
		var style := StyleBoxFlat.new()
		style.bg_color = Color(tint.r, tint.g, tint.b, 0.44)
		style.set_corner_radius_all(int(size.x * 0.30))
		draw_style_box(style, rect)
		# Depth: a lighter inner face, so it reads as a physical pedal.
		var inset := rect.grow(-size.x * 0.11)
		var face := StyleBoxFlat.new()
		face.bg_color = Color(tint.r, tint.g, tint.b, 0.42).lightened(0.28)
		face.set_corner_radius_all(int(inset.size.x * 0.32))
		draw_style_box(face, inset)
		# Pressed fill grows from the bottom.
		var value := 0.0
		if hud != null:
			value = hud._throttle if tint.g > 0.5 else hud._brake
		if value > 0.01:
			var amount := inset.size.y * value
			var fill := Rect2(Vector2(inset.position.x, inset.end.y - amount),
				Vector2(inset.size.x, amount))
			var fill_style := StyleBoxFlat.new()
			fill_style.bg_color = Color(1, 1, 1, 0.30)
			fill_style.set_corner_radius_all(int(inset.size.x * 0.30))
			draw_style_box(fill_style, fill)
		# Icon: arrow up for throttle, arrow down for brake - no words.
		var center := rect.get_center()
		var icon := Color(1, 1, 1, 0.92)
		var w := size.x * 0.20
		var h := size.y * 0.13
		var up := tint.g > 0.5
		var tip := center + Vector2(0, -h * (1.0 if up else -1.0))
		var base := center + Vector2(0, h * (0.55 if up else -0.55))
		draw_line(tip, base + Vector2(-w, 0), icon, size.x * 0.075, true)
		draw_line(tip, base + Vector2(w, 0), icon, size.x * 0.075, true)


class RoundTouchButton extends Control:
	signal pressed

	var tint := Color.WHITE
	var active := false

	func _draw() -> void:
		var center := size * 0.5
		var radius := minf(size.x, size.y) * 0.5
		var alpha := 0.55 if active else 0.42
		draw_circle(center, radius, Color(tint.r, tint.g, tint.b, alpha))
		draw_circle(center, radius * 0.86, Color(0.08, 0.10, 0.14, 0.30))
		# Drift icon: a skidding car mark - two arcs and a dot.
		var line_color := Color(1, 1, 1, 0.92)
		draw_arc(center + Vector2(-radius * 0.18, 0), radius * 0.34, -PI * 0.75, PI * 0.35,
			24, line_color, radius * 0.10, true)
		draw_arc(center + Vector2(radius * 0.24, radius * 0.10), radius * 0.26, PI * 0.25, PI * 1.45,
			24, Color(1, 1, 1, 0.55), radius * 0.08, true)

	func set_active(value: bool) -> void:
		active = value
		queue_redraw()

	func _gui_input(event: InputEvent) -> void:
		var touch := event as InputEventScreenTouch
		if touch != null and touch.pressed:
			if touch.position.distance_to(size * 0.5) <= minf(size.x, size.y) * 0.55:
				pressed.emit()
				accept_event()
