class_name NativeDashboardGauge
extends Control

## Circular speedometer/tachometer for the 0.2.33 HUD.
## The large centre number is speed, the outer arc is engine RPM with
## a permanent red zone, and gear is a separate bold readout.  The R
## readout flashes, while the small lower arc mirrors nitro charge.

var _speed_kmh := 0.0
var _rpm_ratio := 0.08
var _nitro_ratio := 0.72
var _gear := "N"
var _drift_angle_deg := 0.0
var _manual_transmission := false
var _handling_preset := "arcade"
var _launch_control_armed := false
var _launch_control_active := false
var _tank_mode := false
var _tank_ammo := 0
var _tank_reloading := false
var _tank_reload_timer := 0.0
var _speed_label: Label
var _unit_label: Label
var _gear_label: Label
var _nitro_label: Label
var _abs_label: Label
var _drift_label: Label
var _mode_label: Label
var _ammo_label: Label


func _ready() -> void:
    name = "DashboardGauge"
    mouse_filter = Control.MOUSE_FILTER_IGNORE
    clip_contents = false
    _speed_label = _make_label("0", 48, Color.WHITE)
    _unit_label = _make_label("км/ч", 14, Color(0.72, 0.86, 1.0))
    _gear_label = _make_label("N", 30, Color(1.0, 0.68, 0.18))
    _nitro_label = _make_label("N₂O 72%", 11, Color(0.45, 0.86, 1.0))
    _abs_label = _make_label("ABS", 10, Color(0.55, 0.95, 0.68, 0.9))
    _drift_label = _make_label("DRIFT 0°", 12, Color(1.0, 0.55, 0.08, 0.0))
    _drift_label.visible = false
    _mode_label = _make_label("ARC", 11, Color(0.45, 0.86, 1.0))
    _mode_label.visible = false
    _ammo_label = _make_label("AMMO 0", 11, Color(0.86, 0.45, 1.0))
    _ammo_label.visible = false
    _layout_labels()


func _make_label(text: String, font_size: int, color: Color) -> Label:
    var label := Label.new()
    label.text = text
    label.mouse_filter = Control.MOUSE_FILTER_IGNORE
    label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
    label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
    label.add_theme_font_size_override("font_size", font_size)
    label.add_theme_color_override("font_color", color)
    label.add_theme_color_override("font_shadow_color", Color(0.0, 0.0, 0.0, 0.78))
    label.add_theme_constant_override("shadow_offset_x", 1)
    label.add_theme_constant_override("shadow_offset_y", 1)
    add_child(label)
    return label


func set_values(speed_kmh: float, gear: String, rpm_ratio: float, nitro_ratio: float, manual_transmission: bool = false, handling_preset: String = "arcade", launch_control_armed: bool = false, launch_control_active: bool = false, tank_mode: bool = false, tank_ammo: int = 0, tank_reloading: bool = false, tank_reload_timer: float = 0.0) -> void:
    _speed_kmh = maxf(speed_kmh, 0.0)
    _gear = gear
    _rpm_ratio = clampf(rpm_ratio, 0.0, 1.0)
    _nitro_ratio = clampf(nitro_ratio, 0.0, 1.0)
    _manual_transmission = manual_transmission
    _handling_preset = handling_preset
    _launch_control_armed = launch_control_armed
    _launch_control_active = launch_control_active
    _tank_mode = tank_mode
    _tank_ammo = tank_ammo
    _tank_reloading = tank_reloading
    _tank_reload_timer = maxf(tank_reload_timer, 0.0)
    if _speed_label != null:
        _speed_label.text = str(int(round(_speed_kmh)))
    if _gear_label != null:
        _gear_label.text = _gear
        _gear_label.add_theme_color_override("font_color", Color(1.0, 0.22, 0.12) if _gear == "R" else Color(1.0, 0.68, 0.18))
        _gear_label.modulate.a = 1.0
    if _nitro_label != null:
        _nitro_label.text = "N₂O %d%%" % int(round(_nitro_ratio * 100.0))
        _nitro_label.add_theme_color_override("font_color", Color(0.45, 0.86, 1.0) if _nitro_ratio > 0.03 else Color(0.62, 0.66, 0.70))
    if _mode_label != null:
        var mode_text := "ARC"
        var mode_color := Color(0.45, 0.86, 1.0)
        if _handling_preset == "simulation":
            mode_text = "SIM"
            mode_color = Color(1.0, 0.78, 0.22)
        if _manual_transmission:
            mode_text = mode_text + " M"
            mode_color = Color(0.86, 0.45, 1.0)
        if _launch_control_active:
            mode_text = "LC " + mode_text
            mode_color = Color(1.0, 0.22, 0.12)
        elif _launch_control_armed:
            mode_text = "LC?" + mode_text
            mode_color = Color(1.0, 0.68, 0.18)
        _mode_label.text = mode_text
        _mode_label.add_theme_color_override("font_color", mode_color)
        _mode_label.visible = _manual_transmission or _handling_preset == "simulation" or _launch_control_armed or _launch_control_active or _tank_mode
        if _tank_mode:
            _mode_label.text = "TANK"
            _mode_label.add_theme_color_override("font_color", Color(0.86, 0.45, 1.0))
        if _ammo_label != null:
            if _tank_mode:
                var ammo_text := "AMMO %d" % _tank_ammo
                if _tank_reloading:
                    ammo_text = "RELOAD %d" % int(round(_tank_reload_timer))
                _ammo_label.text = ammo_text
                _ammo_label.visible = true
                _ammo_label.add_theme_color_override("font_color", Color(0.86, 0.45, 1.0) if not _tank_reloading else Color(1.0, 0.22, 0.12))
            else:
                _ammo_label.visible = false
    queue_redraw()

## Показать текущий угол дрифта (градусы). Лебедка зажигается только
## при активном занозе, цвет уходит в красный у крутых углов.
func set_drift_angle(angle_deg: float) -> void:
    _drift_angle_deg = clampf(angle_deg, 0.0, 90.0)
    if _drift_label == null:
        return
    var active := _drift_angle_deg >= 5.0
    _drift_label.visible = active
    if not active:
        return
    _drift_label.text = "DRIFT %d°" % int(round(_drift_angle_deg))
    var strength := clampf(_drift_angle_deg / 45.0, 0.0, 1.0)
    _drift_label.add_theme_color_override(
        "font_color",
        Color(1.0, 0.55 + 0.45 * (1.0 - strength), 0.08, 0.95),
    )
    queue_redraw()


func get_speed_text() -> String:
    return _speed_label.text if _speed_label != null else ""


func get_gear_text() -> String:
    return _gear


func get_smoke_state() -> Dictionary:
    return {
        "circular_gauge_0233": true,
        "speed_text": get_speed_text(),
        "gear": _gear,
        "rpm_ratio": _rpm_ratio,
        "nitro_ratio": _nitro_ratio,
        "drift_angle_deg": _drift_angle_deg,
        "drift_label_visible": _drift_label != null and _drift_label.visible,
        "rect": get_global_rect(),
    }


func _notification(what: int) -> void:
    if what == NOTIFICATION_RESIZED:
        _layout_labels()
        queue_redraw()


func _layout_labels() -> void:
    if _speed_label == null or size.x < 20.0 or size.y < 20.0:
        return
    var centre := size * 0.5
    var speed_font := int(clampf(size.x * 0.28, 28.0, 64.0))
    var gear_font := int(clampf(size.x * 0.18, 20.0, 42.0))
    _speed_label.add_theme_font_size_override("font_size", speed_font)
    _gear_label.add_theme_font_size_override("font_size", gear_font)
    _unit_label.add_theme_font_size_override("font_size", int(clampf(size.x * 0.085, 10.0, 17.0)))
    _nitro_label.add_theme_font_size_override("font_size", int(clampf(size.x * 0.07, 9.0, 14.0)))
    _abs_label.add_theme_font_size_override("font_size", int(clampf(size.x * 0.062, 8.0, 12.0)))

    _speed_label.position = centre + Vector2(-size.x * 0.36, -size.y * 0.27)
    _speed_label.size = Vector2(size.x * 0.58, size.y * 0.34)
    _gear_label.position = centre + Vector2(size.x * 0.20, -size.y * 0.25)
    _gear_label.size = Vector2(size.x * 0.20, size.y * 0.30)
    _unit_label.position = centre + Vector2(-size.x * 0.27, size.y * 0.035)
    _unit_label.size = Vector2(size.x * 0.40, size.y * 0.14)
    _nitro_label.position = centre + Vector2(-size.x * 0.28, size.y * 0.20)
    _nitro_label.size = Vector2(size.x * 0.56, size.y * 0.13)
    _abs_label.position = centre + Vector2(-size.x * 0.36, size.y * 0.20)
    _abs_label.size = Vector2(size.x * 0.18, size.y * 0.13)
    _drift_label.position = centre + Vector2(size.x * 0.14, size.y * 0.18)
    _drift_label.size = Vector2(size.x * 0.32, size.y * 0.13)
    _mode_label.position = centre + Vector2(size.x * 0.14, size.y * -0.28)
    _mode_label.size = Vector2(size.x * 0.32, size.y * 0.12)
    _ammo_label.position = centre + Vector2(size.x * 0.14, size.y * -0.40)
    _ammo_label.size = Vector2(size.x * 0.32, size.y * 0.12)


func _process(_delta: float) -> void:
    if _gear_label == null:
        return
    if _gear == "R":
        _gear_label.modulate.a = 1.0 if int(Time.get_ticks_msec() / 260) % 2 == 0 else 0.22
    elif _gear_label.modulate.a != 1.0:
        _gear_label.modulate.a = 1.0


func _direction(angle: float) -> Vector2:
    return Vector2(cos(angle), sin(angle))


func _draw() -> void:
    if size.x < 20.0 or size.y < 20.0:
        return
    var centre := size * 0.5
    var radius := minf(size.x, size.y) * 0.485
    var start := PI * 0.75
    var sweep := PI * 1.5
    var end := start + sweep

    draw_circle(centre, radius, Color(0.006, 0.014, 0.028, 0.52))
    draw_arc(centre, radius, 0.0, TAU, 96, Color(1.0, 0.64, 0.16, 0.72), 1.6, true)
    draw_arc(centre, radius * 0.91, start, end, 96, Color(0.72, 0.80, 0.88, 0.34), maxf(radius * 0.09, 5.0), true)
    draw_arc(centre, radius * 0.91, start + sweep * 0.82, end, 32, Color(1.0, 0.10, 0.08, 0.88), maxf(radius * 0.095, 5.0), true)

    for i in 11:
        var t := float(i) / 10.0
        var angle := start + sweep * t
        var outer := centre + _direction(angle) * radius * 0.98
        var inner := centre + _direction(angle) * radius * (0.84 if i % 5 == 0 else 0.88)
        draw_line(inner, outer, Color(1.0, 0.18, 0.10, 0.95) if t >= 0.82 else Color(0.88, 0.94, 1.0, 0.72), 1.5, true)

    if _rpm_ratio > 0.001:
        var rpm_color := Color(1.0, 0.58, 0.10, 0.96)
        if _rpm_ratio >= 0.82:
            rpm_color = Color(1.0, 0.12, 0.08, 0.98)
        draw_arc(centre, radius * 0.91, start, start + sweep * _rpm_ratio, 96, rpm_color, maxf(radius * 0.095, 5.0), true)

    var nitro_start := PI * 0.18
    var nitro_sweep := PI * 0.64
    draw_arc(centre, radius * 0.68, nitro_start, nitro_start + nitro_sweep, 48, Color(0.42, 0.58, 0.68, 0.30), 3.0, true)
    if _nitro_ratio > 0.001:
        draw_arc(centre, radius * 0.68, nitro_start, nitro_start + nitro_sweep * _nitro_ratio, 48, Color(0.12, 0.78, 1.0, 0.95), 3.2, true)
