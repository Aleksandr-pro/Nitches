class_name WRS2Vehicle
extends RigidBody3D

## WRS-2 vehicle controller.
##
## Tuned for a snowy road at speed with a real drift mode.  The feel target is
## "Forza Horizon on snow": the car has mass and takes a set, the rear steps out
## when you ask for it, and a correct throttle lift brings it back.  That means
## no arcade auto-alignment - the player rotates the car with the wheel and the
## tyres do the rest.
##
## Surface handling: the road is baked into three zones (packed snow, black ice,
## cleared tarmac) and the controller samples which one is under each axle.  Grip
## is a per-axle blend, so the car can be on ice with the fronts and snow with
## the rears, which is where the interesting slides come from.
##
## Controls are fed from outside (HUD touch OR keyboard/physical pad) through
## `set_input`, so the same physics runs on phone and desktop.

signal gear_changed(gear: int, rpm: float)
signal surface_changed(surface: String)

# ---------------------------------------------------------------- drivetrain
const GEAR_COUNT := 6
## Reverse ratio; engaged by holding the brake at a standstill.
const REVERSE_RATIO := -3.10
## Forward gears, indexed 1..6.  Reverse is a separate flag, not a slot: with
## reverse in slot 0 every gear index was off by one, so gear 1 read the neutral
## ratio of 0.0 and the engine produced no force at all.
const GEAR_RATIOS: PackedFloat32Array = [3.72, 2.28, 1.61, 1.24, 1.00, 0.83]
const FINAL_DRIVE := 3.42
const WHEEL_RADIUS := 0.34
const IDLE_RPM := 850.0
const REDLINE_RPM := 6800.0
const SHIFT_UP_RPM := 6450.0
## Fraction of the upshift point that actually triggers a shift; the box shifts
## a little before the redline so the engine is never bounced off the limiter.
const SHIFT_UP_FRACTION := 0.92
const SHIFT_DOWN_RPM := 2100.0
const ENGINE_INERTIA := 0.18

# ------------------------------------------------------------------ chassis
const MASS_KG := 1560.0
## Body extents are measured from the loaded GLB at runtime; these are the
## fallback for the Audi R8 (4.43 x 1.25 x 1.97 m).
var body_length := 4.43
var body_width := 1.97
var body_height := 1.25
const WHEELBASE := 2.72
const TRACK := 1.58
## Height of the centre of mass above the contact patch.
const CG_HEIGHT := 0.52

# ------------------------------------------------------------------- grip
## Friction coefficient per surface: (longitudinal, lateral).
const GRIP_SNOW := Vector2(0.82, 0.62)
const GRIP_ICE := Vector2(0.32, 0.24)
const GRIP_ASPHALT := Vector2(1.28, 1.12)
const GRIP_SLUSH := Vector2(0.62, 0.48)

## Drift mode lowers rear lateral grip and lets the throttle rotate the car.
const DRIFT_REAR_GRIP_SCALE := 0.62
const DRIFT_TORQUE_BIAS := 1.35

# --------------------------------------------------------------- aerodynamics
const DRAG_COEFFICIENT := 0.42
const DOWNFORCE := 0.028

var _throttle := 0.0
var _brake := 0.0
var _steer := 0.0
var _handbrake := false
var _drift_mode := false
var _input_enabled := true

var _gear := 1
var _rpm := IDLE_RPM
var _speed_mps := 0.0
var _wheel_spin := 0.0
var _shift_cooldown := 0.0

var _surface := "snow"
var _surface_front := "snow"
var _surface_rear := "snow"
var _front_grip := GRIP_SNOW
var _rear_grip := GRIP_SNOW

var _slip_ratio := 0.0
var _steer_angle := 0.0
var _drift_amount := 0.0
var _engine_load := 0.0
var _airborne := false

@onready var _visual: Node3D = get_node_or_null("Visual")

var _car_model: WRS2CarModel

## The chassis is a box dragged along the road, so engine contact friction would
## fight the drivetrain directly: normal force is 14.5 kN and Godot's default
## friction 1.0 gives 14.5 kN of resistance against the ~9 kN the engine makes -
## the car simply would not move (measured: 8 km/h at 3250 rpm).
## All grip in this game comes from the tyre model below, so the contact
## material is made frictionless and the physics engine only stops penetration.
const _SLICK := preload("res://scripts/slick_material.gd")


func _ready() -> void:
	mass = MASS_KG
	physics_material_override = _SLICK.build()
	# Godot's default damping is far too high for a car: it would eat the slide.
	linear_damp_mode = RigidBody3D.DAMP_MODE_REPLACE
	linear_damp = 0.0
	angular_damp_mode = RigidBody3D.DAMP_MODE_REPLACE
	angular_damp = 0.35
	can_sleep = false
	# The car is driven entirely by forces computed here, so it must keep
	# integrating while the player is not touching anything.
	continuous_cd = true
	contact_monitor = true
	max_contacts_reported = 4
	center_of_mass_mode = RigidBody3D.CENTER_OF_MASS_MODE_CUSTOM
	center_of_mass = Vector3(0.0, -CG_HEIGHT * 0.35, 0.05)


## Called every physics frame by the HUD/game layer.
func set_input(throttle: float, brake: float, steer: float, handbrake: bool) -> void:
	if not _input_enabled:
		return
	_throttle = clampf(throttle, 0.0, 1.0)
	_brake = clampf(brake, 0.0, 1.0)
	_steer = clampf(steer, -1.0, 1.0)
	_handbrake = handbrake


func set_drift_mode(enabled: bool) -> void:
	_drift_mode = enabled


func is_drift_mode() -> bool:
	return _drift_mode


func set_visual_steer(angle: float) -> void:
	_steer_angle = angle


## Attaches the real car body and sizes the collider to it.
func attach_model(model: WRS2CarModel) -> void:
	_car_model = model
	if _car_model == null or _car_model.root == null:
		return
	add_child(_car_model.root)
	var size := _car_model.measure()
	# measure() returns the rotated bounds: x = width, y = height, z = length.
	body_width = maxf(size.x, 1.4)
	body_height = maxf(size.y, 0.9)
	body_length = maxf(size.z, 3.4)
	var shape := get_node_or_null("BodyShape") as CollisionShape3D
	if shape != null and shape.shape is BoxShape3D:
		var box := shape.shape as BoxShape3D
		# Slightly inset from the visual shell so the paint never clips scenery.
		box.size = Vector3(body_width * 0.94, body_height * 0.72, body_length * 0.97)
		shape.position = Vector3(0.0, body_height * 0.42, 0.0)


# --------------------------------------------------------------------------
# Surface sampling
# --------------------------------------------------------------------------
## The world paints grip zones into a small lookup texture; the game layer hands
## us the zone under a world position.  Keeping the queries here means physics
## stays independent of how the world is authored.
var _surface_probe: Callable = Callable()


func set_surface_probe(probe: Callable) -> void:
	_surface_probe = probe


func _probe_surface(world_position: Vector3) -> String:
	if not _surface_probe.is_valid():
		return "snow"
	var result = _surface_probe.call(world_position)
	return String(result) if result != null else "snow"


static func grip_for_surface(surface: String) -> Vector2:
	match surface:
		"ice":
			return GRIP_ICE
		"asphalt":
			return GRIP_ASPHALT
		"slush":
			return GRIP_SLUSH
		_:
			return GRIP_SNOW


# --------------------------------------------------------------------------
# Physics
# --------------------------------------------------------------------------
func _physics_process(delta: float) -> void:
	_update_surfaces()
	_update_drivetrain(delta)

	var car_basis := global_transform.basis
	var forward := -car_basis.z
	var right := car_basis.x
	var velocity := linear_velocity
	var speed := velocity.length()
	_speed_mps = velocity.dot(forward)

	_apply_engine_force(delta, forward)
	_apply_steering_and_grip(delta, forward, right, velocity)
	_apply_aero(delta, forward, speed)
	_apply_ground_effects(delta)

	if _car_model != null:
		# Wheels roll with ground speed and the fronts turn with the input.
		_car_model.update_wheels(delta, _speed_mps, clampf(_steer_angle / 0.52, -1.0, 1.0))


func _update_surfaces() -> void:
	var car_basis := global_transform.basis
	var half := WHEELBASE * 0.5
	var front_point := global_position - car_basis.z * half
	var rear_point := global_position + car_basis.z * half
	var was := _surface
	_surface_front = _probe_surface(front_point)
	_surface_rear = _probe_surface(rear_point)
	_front_grip = grip_for_surface(_surface_front)
	_rear_grip = grip_for_surface(_surface_rear)
	# Report the worse of the two so the HUD tells the player about the ice.
	if _front_grip.x + _front_grip.y < _rear_grip.x + _rear_grip.y:
		_surface = _surface_front
	else:
		_surface = _surface_rear
	if _surface != was:
		surface_changed.emit(_surface)


func _update_drivetrain(delta: float) -> void:
	var abs_speed := absf(_speed_mps)
	var gear_ratio: float = GEAR_RATIOS[_gear - 1]
	var engine_rpm_from_wheels := (abs_speed / (TAU * WHEEL_RADIUS)) * 60.0 * FINAL_DRIVE * absf(gear_ratio)
	# The box only sees a usable rev range once the car is rolling; below that
	# the clutch slippage branch below takes over.
	if engine_rpm_from_wheels > REDLINE_RPM:
		engine_rpm_from_wheels = REDLINE_RPM
	var target_rpm := maxf(engine_rpm_from_wheels, IDLE_RPM)
	# Clutch slip: below ~8 km/h the engine sits above the wheel speed.
	if abs_speed < 2.2:
		target_rpm = maxf(target_rpm, IDLE_RPM + _throttle * 2400.0)
	_engine_load = lerpf(_engine_load, _throttle, clampf(delta * 9.0, 0.0, 1.0))
	_rpm = lerpf(_rpm, target_rpm, clampf(delta * 11.0, 0.0, 1.0))
	_wheel_spin = lerpf(_wheel_spin, absf(_speed_mps) / (TAU * WHEEL_RADIUS), clampf(delta * 2.0, 0.0, 1.0))

	_shift_cooldown = maxf(_shift_cooldown - delta, 0.0)
	if _shift_cooldown <= 0.0:
		_auto_shift()


func _auto_shift() -> void:
	# Shift on the engine speed the WHEELS are asking for, not on the smoothed
	# `_rpm` display value: the smoothing lags by a few frames and, in the first
	# gear, left the box stuck at "1" all the way to 80 km/h.
	var wheel_rpm := (absf(_speed_mps) / (TAU * WHEEL_RADIUS)) * 60.0 * FINAL_DRIVE
	var ratio: float = GEAR_RATIOS[_gear - 1]
	var gear_rpm := wheel_rpm * absf(ratio)
	if absf(_speed_mps) < 0.4:
		return
	if gear_rpm >= SHIFT_UP_RPM * SHIFT_UP_FRACTION and _gear < GEAR_COUNT:
		_set_gear(_gear + 1)
	elif gear_rpm <= SHIFT_DOWN_RPM * 1.25 and _gear > 1:
		_set_gear(_gear - 1)


func _set_gear(next: int) -> void:
	_gear = clampi(next, 1, GEAR_COUNT)
	_shift_cooldown = 0.28
	gear_changed.emit(_gear, _rpm)


## Simple torque curve: strong mid-range, falls off at the redline.
func _engine_torque() -> float:
	var x := clampf((_rpm - IDLE_RPM) / (REDLINE_RPM - IDLE_RPM), 0.0, 1.0)
	# Peak torque around 62% of the rev range.
	var curve := 1.0 - pow((x - 0.62) / 0.62, 2.0)
	return clampf(curve, 0.25, 1.0) * 420.0


func _apply_engine_force(_delta: float, forward: Vector3) -> void:
	if _brake > 0.05 and _speed_mps > 0.5:
		return
	var ratio: float = GEAR_RATIOS[_gear - 1]
	if absf(ratio) < 0.01:
		return
	var wheel_torque := _engine_torque() * _throttle * absf(ratio) * FINAL_DRIVE * 0.72
	var force := wheel_torque / WHEEL_RADIUS
	# Reverse: when stationary with the brake held, the box engages reverse.
	if _speed_mps > -0.6 and _brake > 0.55 and _throttle < 0.05:
		force = -5200.0 * _brake
	# Wheelspin on ice: the force is capped by the available grip.
	var cap := _rear_grip.x * MASS_KG * 9.81 * 0.55
	force = clampf(force, -cap, cap)
	_slip_ratio = clampf(absf(force) / maxf(cap, 1.0) - 0.55, 0.0, 1.0)
	apply_central_force(forward * force)


func _apply_steering_and_grip(delta: float, forward: Vector3, right: Vector3,
		velocity: Vector3) -> void:
	var speed := velocity.length()
	var speed_kmh := speed * 3.6

	# Steering lock shrinks with speed: full lock at parking speed, a few degrees
	# at 150 km/h.  That alone kills most of the arcade feel.
	var lock := lerpf(0.62, 0.075, clampf(speed_kmh / 150.0, 0.0, 1.0))
	var target_angle := _steer * lock
	_steer_angle = _steer_angle + (target_angle - _steer_angle) * clampf(delta * 12.0, 0.0, 1.0)

	var local_vel := Vector3(velocity.dot(right), velocity.dot(Vector3.UP), velocity.dot(forward))
	var forward_speed := local_vel.z
	var lateral_speed := local_vel.x

	var rear_grip := _rear_grip.y
	var front_grip := _front_grip.y
	if _drift_mode:
		rear_grip *= DRIFT_REAR_GRIP_SCALE
	if _handbrake:
		rear_grip *= 0.42
	# Cold tyre warm-up: the first seconds on snow are always greasy.
	rear_grip *= lerpf(0.90, 1.0, clampf(speed / 18.0, 0.0, 1.0))

	# --- yaw from steering geometry (bicycle model) -------------------------
	var yaw_rate := 0.0
	if speed > 0.4:
		yaw_rate = (forward_speed * tan(_steer_angle)) / WHEELBASE
	# Kill the yaw demand the tyres cannot physically deliver.
	var drift_bonus := 1.55 if _drift_mode else 1.0
	var max_yaw := (0.55 + _throttle * 0.25) * drift_bonus
	yaw_rate = clampf(yaw_rate, -max_yaw * 3.0, max_yaw * 3.0)
	apply_torque(Vector3.UP * (yaw_rate - angular_velocity.y) * 1650.0 * clampf(speed, 1.0, 40.0) / 40.0)

	# --- lateral grip: damping of sideways sliding ---------------------------
	# Crucial detail: the correction is a FORCE, not a velocity rewrite, so a
	# slide has inertia and the car can be caught rather than snapped straight.
	# Lateral force from the tyres.  Because the chassis contact itself is
	# frictionless (see slick_material.gd) this is the ONLY thing holding the car
	# on line, so the gain is much higher than a wheel-based model would need:
	# it has to cancel sideways velocity within a couple of frames.
	var lateral_correction := -lateral_speed * rear_grip * 5800.0
	# Cap at what the tyres can actually transmit: mu * m * g, split over the
	# axles.  This is what makes ice slide instead of gluing.
	var tyre_capacity := rear_grip * MASS_KG * 9.81
	lateral_correction = clampf(lateral_correction, -tyre_capacity, tyre_capacity)
	apply_central_force(right * lateral_correction)

	# Longitudinal rolling resistance: without contact friction nothing slows the
	# car when the throttle is released on flat ground.
	var coast := -forward_speed * MASS_KG * 0.055
	apply_central_force(forward * coast)

	# Front axle resists rotation into the slide: this is what makes a drift
	# holdable.  Less front grip at high slip = understeer out of the corner.
	if absf(forward_speed) > 2.0:
		var counter := -angular_velocity.y * front_grip * 620.0
		apply_torque(Vector3.UP * counter)

	# --- drift bookkeeping --------------------------------------------------
	_drift_amount = lerpf(_drift_amount, clampf(absf(lateral_speed) / 6.5, 0.0, 1.0),
		clampf(delta * 6.0, 0.0, 1.0))

	# --- braking ------------------------------------------------------------
	if _brake > 0.05 and forward_speed > 0.3:
		var brake_force := forward_speed * MASS_KG * 1.9
		apply_central_force(forward * -brake_force)
	if _handbrake:
		apply_central_force(forward * -forward_speed * MASS_KG * 0.9)

	# Drift mode lets throttle rotate the car: rear axle loses grip as you open
	# the taps, which is the "kick" a handbrake turn would give but progressive.
	if _drift_mode and _throttle > 0.25 and speed > 6.0:
		var kick := _throttle * DRIFT_TORQUE_BIAS * signf(_steer_angle) * clampf(speed / 25.0, 0.2, 1.0)
		apply_torque(Vector3.UP * kick * 900.0)


func _apply_aero(delta: float, forward: Vector3, speed: float) -> void:
	# Quadratic drag: the car stops accelerating at a plausible top speed.
	var drag := -0.5 * 1.2 * DRAG_COEFFICIENT * 2.1 * speed * speed
	apply_central_force(forward * drag)
	# Downforce keeps the car planted at speed, which is most of why fast driving
	# reads as stable in arcade racers.
	var downforce := -DOWNFORCE * speed * speed
	apply_central_force(Vector3.UP * downforce)


func _apply_ground_effects(_delta: float) -> void:
	var up_axis := global_transform.basis.y
	_airborne = up_axis.dot(Vector3.UP) < 0.72
	# Anti-roll: resist lean so the body does not wobble like a jelly on snow.
	var lean := global_transform.basis.z.dot(Vector3.UP)
	if not _airborne:
		apply_torque(global_transform.basis.z * lean * 5200.0)


# --------------------------------------------------------------------------
# Read-only state for the HUD, audio and smoke test
# --------------------------------------------------------------------------
func get_drive_state() -> Dictionary:
	return {
		"speed_mps": _speed_mps,
		"speed_kmh": absf(_speed_mps) * 3.6,
		"rpm": _rpm,
		"gear": _gear,
		"throttle": _throttle,
		"brake": _brake,
		"steer": _steer,
		"surface": _surface,
		"surface_front": _surface_front,
		"surface_rear": _surface_rear,
		"drift_mode": _drift_mode,
		"drift_amount": _drift_amount,
		"slip_ratio": _slip_ratio,
		"airborne": _airborne,
		"engine_load": _engine_load,
	}


func reset_to(transform_in: Transform3D) -> void:
	global_transform = transform_in
	linear_velocity = Vector3.ZERO
	angular_velocity = Vector3.ZERO
	_gear = 1
	_rpm = IDLE_RPM
	_steer_angle = 0.0
	_drift_amount = 0.0
