class_name WRS2Camera
extends Camera3D

## WRS-2 camera rig: chase, cockpit (first person) and a free orbit.
##
## The first version of the camera was four lines of look_at in game.gd with a
## 7.4 m boom and no way to aim it.  You could not look around, you could not
## see the car from the front, and there was no interior view at all.
##
## This rig keeps an independent yaw/pitch that the player drives by dragging
## anywhere in the upper half of the screen, plus a slow auto-centre behind the
## car.  Modes:
##
##   CHASE    - behind and above, auto-aligns to the car's heading.  Drag to
##              orbit, the view eases back when the finger lifts.
##   COCKPIT  - driver's eye line inside the real model, dash in frame.  This is
##              the first-person view; the camera does NOT auto-rotate, so it
##              stays locked to the body and the car pitches under braking.
##   HOOD     - bonnet cam, low and just ahead of the screen, no bonnet in shot.
##   CINEMATIC- high wide angle for replays and screenshots.
##
## In COCKPIT the near plane is dropped to 4 cm: at 12 cm the dashboard and the
## mirror clip out of existence the moment you steer.

signal mode_changed(mode: int, label: String)

const MODE_CHASE := 0
const MODE_COCKPIT := 1
const MODE_HOOD := 2
const MODE_CINEMATIC := 3
const MODE_COUNT := 4

const MODE_LABELS: Array[String] = ["Сзади", "Салон", "Капот", "Обзор"]

## Chase boom. A shorter boom than the first build (7.4 m): at that distance the
## car was a stamp at the bottom of the screen and the road ahead was tiny.
const CHASE_DISTANCE := 5.6
const CHASE_HEIGHT := 1.95
const CHASE_LOOK_AHEAD := 6.0
const CHASE_LOOK_HEIGHT := 1.05

## Cockpit offset in car space: up and forward of the body origin, at the height
## of a driver's eyes. R8: 1.72 m wide cabin, eyes about 1.02 m off the ground.
const COCKPIT_OFFSET := Vector3(0.34, 0.99, 0.10)
const HOOD_OFFSET := Vector3(0.0, 0.85, -1.35)

## Free look limits.
const MAX_PITCH := deg_to_rad(72.0)

var target: Node3D

var _mode := MODE_CHASE
var _yaw := 0.0
var _pitch := -0.06
var _look_active := false
var _auto_centre_timer := 0.0
var _position := Vector3.ZERO
var _look := Vector3.ZERO
var _initialized := false
var _shake := 0.0


func _ready() -> void:
	fov = 68.0
	near = 0.12
	far = 3600.0
	make_current()


func set_target(node: Node3D) -> void:
	target = node
	_initialized = false


func get_mode() -> int:
	return _mode


func get_mode_label() -> String:
	return MODE_LABELS[_mode]


func cycle_mode() -> void:
	set_mode((_mode + 1) % MODE_COUNT)


func set_mode(mode: int) -> void:
	_mode = clampi(mode, 0, MODE_COUNT - 1)
	# The cockpit needs a much shorter near plane or the dash vanishes.
	near = 0.04 if _mode == MODE_COCKPIT else 0.12
	# Cockpit and bonnet are rigidly attached, so snap instead of sweeping
	# through the bodywork.
	_initialized = false
	_yaw = 0.0
	_pitch = -0.03 if _mode == MODE_COCKPIT else -0.06
	mode_changed.emit(_mode, MODE_LABELS[_mode])


## Called by the touch controller: a drag with one finger in the look zone.
func add_look(delta_x: float, delta_y: float) -> void:
	_look_active = true
	_auto_centre_timer = 0.0
	_yaw -= delta_x * 0.006
	_pitch = clampf(_pitch - delta_y * 0.006, -MAX_PITCH, MAX_PITCH)


func end_look() -> void:
	_look_active = false


func _process(delta: float) -> void:
	if target == null:
		return
	_update_view(delta)


func _update_view(delta: float) -> void:
	var car := target.global_transform
	var car_basis := car.basis
	var car_position := car.origin
	var velocity := Vector3.ZERO
	if target is RigidBody3D:
		velocity = (target as RigidBody3D).linear_velocity
	var speed := velocity.length()

	# Auto-centre behind the car: only in chase, only when the player is not
	# dragging, and only once the car is actually moving.
	if _mode == MODE_CHASE and not _look_active:
		_auto_centre_timer += delta
		if _auto_centre_timer > 0.55:
			var settle := clampf(delta * 2.6, 0.0, 1.0)
			_yaw = lerp_angle(_yaw, 0.0, settle)
			if speed > 3.0:
				_pitch = lerpf(_pitch, -0.05, settle)

	var camera_position := Vector3.ZERO
	var look_points: Array[Vector3] = []
	var fov_target := 68.0

	match _mode:
		MODE_CHASE:
			# Heading follows the velocity a little so a drift shows the car
			# side-on instead of staring at its boot.
			# Camera sits behind the direction of travel, not behind the body's
			# orientation. The old code mixed the rear-facing basis with a forward
			# velocity, putting the camera on the wrong side during a slide/reverse.
			var heading := Vector3(car_basis.z.x, 0.0, car_basis.z.z).normalized()
			var horizontal := Vector3(velocity.x, 0.0, velocity.z)
			if horizontal.length() > 2.0:
				heading = -horizontal.normalized()
			var basis_yaw := Basis(Vector3.UP, _yaw)
			var pitch_basis := Basis(Vector3.RIGHT, _pitch)
			var boom := (basis_yaw * pitch_basis) * heading
			camera_position = car_position + boom * CHASE_DISTANCE \
				+ Vector3.UP * CHASE_HEIGHT
			look_points.append(car_position + Vector3.UP * CHASE_LOOK_HEIGHT
				- boom * CHASE_LOOK_AHEAD)
			fov_target = 66.0 + clampf(speed / 62.0, 0.0, 1.0) * 14.0
		MODE_COCKPIT:
			camera_position = car * COCKPIT_OFFSET
			var look_basis := Basis(Vector3.UP, _yaw) * Basis(Vector3.RIGHT, _pitch)
			look_points.append(camera_position - look_basis * car_basis.z * 30.0)
			fov_target = 72.0
		MODE_HOOD:
			camera_position = car * HOOD_OFFSET
			var hood_basis := Basis(Vector3.UP, _yaw) * Basis(Vector3.RIGHT, _pitch)
			look_points.append(camera_position - hood_basis * car_basis.z * 30.0)
			fov_target = 70.0
		MODE_CINEMATIC:
			var angle := _yaw + 0.9
			var radius := 13.0
			camera_position = car_position \
				+ Vector3(cos(angle) * radius, 6.2 + sin(_pitch) * 3.0, sin(angle) * radius)
			look_points.append(car_position + Vector3.UP * 0.8)
			fov_target = 58.0

	# Camera shake on impacts and landings: small, high frequency, decays fast.
	if _shake > 0.001:
		_shake = maxf(_shake - delta * 2.4, 0.0)
		var jitter := Vector3(
			sin(Time.get_ticks_msec() * 0.093),
			cos(Time.get_ticks_msec() * 0.071),
			sin(Time.get_ticks_msec() * 0.043)) * _shake * 0.16
		camera_position += jitter

	if not _initialized:
		_position = camera_position
		if not look_points.is_empty():
			_look = look_points[0]
		_initialized = true
	else:
		# Chase gets smoothing because it is a springy follow camera; the rigid
		# modes must track the body exactly or the interior swims.
		if _mode == MODE_CHASE or _mode == MODE_CINEMATIC:
			_position = _position.lerp(camera_position, 1.0 - exp(-9.0 * delta))
			if not look_points.is_empty():
				_look = _look.lerp(look_points[0], 1.0 - exp(-14.0 * delta))
		else:
			_position = camera_position
			if not look_points.is_empty():
				_look = look_points[0]

	global_position = _position
	if _position.distance_to(_look) > 0.02:
		look_at(_look, Vector3.UP)
	fov = lerpf(fov, fov_target, clampf(delta * 4.0, 0.0, 1.0))


func add_shake(amount: float) -> void:
	_shake = clampf(maxf(_shake, amount), 0.0, 1.0)
