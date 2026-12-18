class_name WRS2Vehicle
extends RigidBody3D

## WRS-2 vehicle: a raycast wheel model, not a sliding box.
##
## The first version of this file pushed the chassis around with forces applied
## at the centre of mass and damped sideways velocity with a "lateral grip"
## force.  That is why the car felt weightless and read as a box: the body had
## exactly one contact patch, no suspension travel, no weight transfer and no
## wheel that could spin or lock.  Every force was synthetic.
##
## This version does what a racing game does:
##
##   1. Four wheels, each with its own spring/damper raycast against the world.
##      The springs carry the mass, so pitch under braking, squat under power
##      and body roll in a corner all fall out of the simulation instead of
##      being animated.
##   2. Each wheel has a real angular velocity.  Engine torque spins it up,
##      brake torque and tyre reaction slow it down, and the difference between
##      the wheel's surface speed and the ground speed IS the slip ratio.
##   3. Longitudinal and lateral tyre forces come from a simplified Pacejka
##      curve (sin(1.9 atan(9 slip))) scaled by that wheel's actual normal
##      force.  A lightly loaded wheel has less grip - that single fact is what
##      makes weight transfer matter.
##   4. A friction circle limits the combined force to mu*Fz, so a wheel that is
##      spinning cannot also corner, and vice versa.  Wheelspin, lockup,
##      understeer and power oversteer all come out of this, not out of special
##      cases.
##   5. Forces are applied at the contact patches, so yaw is a consequence of
##      the tyres, never a scripted torque.

signal gear_changed(gear: int, rpm: float)
signal surface_changed(surface: String)

# ------------------------------------------------------------------- chassis
## Kerb weight of an R8 V10 plus driver.  Mass is carried by the four springs.
const MASS_KG := 1660.0
const WHEELBASE := 2.64
const TRACK := 1.62
## How much lateral grip a rut adds, at full depth: 45% more than the surface
## alone. Enough that a car left alone settles into the groove and stays there,
## small enough that the steering still wins.
const RUT_LATERAL_GAIN := 0.45
## Spring pulling a wheel towards the middle of its rut, as a fraction of the
## wheel load per metre off centre. At 4 cm off centre this is 0.9% of the load:
## a nudge, not a rail.
const RUT_CENTRING := 0.22
## Centre of mass height above the ground when the car is at rest.
const CG_HEIGHT := 0.47

# ------------------------------------------------------------------ wheels
const WHEEL_RADIUS := 0.335
const WHEEL_INERTIA := 1.45            # kg m^2, tyre + rim + hub
## Free length of the spring, in metres, and the static compression that
## carries the car.  Stiffness is derived so a wheel at rest settles by
## REST_COMPRESSION, which keeps the ride height correct for any mass tweak.
##
## These three numbers took a build to get right, so they are documented:
## the ray length is REST + WHEEL_RADIUS + TRAVEL, and a ray that is too short
## does not "fail loudly" - it just never finds the ground, the springs produce
## no force, and the car sinks straight through the road while every other
## system reports healthy. With REST 0.24 the reach was 1.135 m from the hub
## while a car spawned 1.2 m up needs 1.535 m. The car now rides at 0.615 m
## above the road, which is right for an R8 (1.25 m tall, ~12 cm of clearance).
const SUSPENSION_REST := 0.36
## Static compression of 0.16 m, not 0.08. The spring is a stiff formula and a
## small offset, so a modest compression error turns into a huge force: with 0.08
## one wheel reached 16 kN, which is the weight of the entire car on a single
## corner. A softer spring means the same height error is a much smaller force.
const REST_COMPRESSION := 0.16
const SPRING_STIFFNESS := MASS_KG * 9.81 / 4.0 / REST_COMPRESSION
## Damping ratio 0.9 of critical. With 0.55 the body settled into a slow bounce
## on its springs, and the normal force stayed at several times the static load
## long after the car had touched down - which on ice reads as "no traction",
## because the tyres spend the whole time at the wrong load.
const DAMPING_RATIO := 0.9
const SUSPENSION_DAMPING := DAMPING_RATIO * 2.0 * sqrt(SPRING_STIFFNESS * MASS_KG / 4.0)
## How far the wheel can droop below the static position before it leaves the
## ground entirely.  Without this the raycast length is the only limit and the
## car floats a few centimetres above crests.
const SUSPENSION_TRAVEL := 0.20

# ---------------------------------------------------------------- drivetrain
const GEAR_COUNT := 7
const GEAR_RATIOS: PackedFloat32Array = [3.60, 2.19, 1.60, 1.24, 1.00, 0.82, 0.68]
const FINAL_DRIVE := 3.94
## Crank torque of the 5.2 V10, in Nm.
const PEAK_TORQUE := 540.0
const IDLE_RPM := 850.0
const REDLINE_RPM := 8700.0
const SHIFT_UP_RPM := 8100.0
const SHIFT_DOWN_RPM := 2600.0
const DRIVETRAIN_EFFICIENCY := 0.88
## Torque split when all four wheels are driven (rear biased, like the real
## quattro). Drift mode is rear biased but keeps the front axle driven.
const AWD_FRONT_SHARE := 0.45

# ------------------------------------------------------------------- brakes
# Usable service brake demand per wheel. The old 3100 Nm exceeded the
# tyre's reaction torque by over 2x at the 60 Hz wheel step, forcing the
# tyre into a long locked-wheel slide before ABS could recover.
const MAX_BRAKE_TORQUE := 1500.0        # per wheel, Nm
const HANDBRAKE_TORQUE := 4200.0

# --------------------------------------------------------------------- tyres
## Tuned game grip: distinct surfaces, with extra forgiveness for touch input.
## These are handling parameters, not measured tyre coefficients.
const MU_ASPHALT := 1.12
const MU_SNOW := 0.80
const MU_SLUSH := 0.60
const MU_ICE := 0.32
const MU_SHOULDER := 0.65
const MU_GRASS := 0.70
# Game calibration for compacted roadside dirt, not a measured coefficient.
const MU_DIRT := 0.65
## Lateral grip as a fraction of longitudinal: tyres always corner a little
## worse than they brake.
const LATERAL_MU_SCALE := 0.98
## Drift mode: the rear axle is deliberately given less lateral grip so the
## throttle can rotate the car, and more longitudinal grip so it still drives.
const DRIFT_REAR_LATERAL := 0.94

# --------------------------------------------------------------- aerodynamics
## Cd * A for an R8: 0.34 * 2.1 m^2.
const DRAG_AREA := 0.72
const AIR_DENSITY := 1.225
const DOWNFORCE_AREA := 0.55
const ROLLING_RESISTANCE := 0.014

var _throttle := 0.0
var _brake := 0.0
var _steer := 0.0
## How much steering the car needed, accumulated, while it was being left alone
## in a rut. Read by the smoke test, reset by it: measuring "the car tracks the
## ruts" from outside the car would mean a second copy of the physics.
var tracking_steer := 0.0
var tracking_samples := 0
var _handbrake := false
var _drift_mode := false
var _input_enabled := true

var _gear := 1
var _rpm := IDLE_RPM
var _speed_mps := 0.0
var _shift_cooldown := 0.0
var _engine_load := 0.0
var _steer_angle := 0.0
var _drift_amount := 0.0
var _airborne := false

var _surface := "snow"
var _surface_front := "snow"
var _surface_rear := "snow"

## Body extents measured from the loaded GLB, used to size the collider.
var body_length := 4.43
var body_width := 1.97
var body_height := 1.25


## One wheel: where it hangs, what it is touching and how fast it is spinning.
class Wheel:
	var mount: Vector3 = Vector3.ZERO
	var front := false
	var left := false
	var grounded := false
	var contact_point := Vector3.ZERO
	var contact_normal := Vector3.UP
	var suspension_length := 0.0
	var compression := 0.0
	var angular_velocity := 0.0
	var spin_angle := 0.0
	var steer := 0.0
	var slip_ratio := 0.0
	var slip_angle := 0.0
	var normal_force := 0.0
	var longitudinal_force := 0.0
	var lateral_force := 0.0
	var surface := "snow"
	## Metres from the centre of the rut this wheel is running in, if any.
	## 0 means the tyre is exactly in the groove the cars before it left.
	var rut_offset := 0.0
	## How much of the rut this wheel is in, 0..1: set by the road profile.
	var rut_grip := 0.0
	## 0..1, how far past the grip limit this tyre is.  Drives the skid sound.
	var skid := 0.0


var _wheels: Array[Wheel] = []

## The chassis contact material is frictionless on purpose: all grip is produced
## by the tyre model, and letting Havok/Jolt add contact friction as well would
## apply a second, unmodelled drag to the body.
const _SLICK := preload("res://scripts/slick_material.gd")

var _car_model: WRS2CarModel
## Set to 6 at startup: prints the first few wheel rays, then stays silent.
var _diagnostic_frames := 2
## Prints every wheel's mount, ray and contact for the first few frames: "two of
## four wheels find ground" is not enough detail to tell a short ray from a
## misplaced mount.
var _diagnostic_wheels := 8
## Prints the first few frames of tyre force on one wheel: needed to tell
## "the engine is not pushing" from "the tyre is not accepting the push".
var _diagnostic_drive := 6
var _diagnostic_aero := 6
var _telemetry_clock := 0.0
## Track width measured from the real model; survives the _ready() rebuild.
var _measured_track := TRACK


func _ready() -> void:
	# Grouped so probes and diagnostics can exclude the car by RID instead of
	# guessing which ray hit is the player.
	add_to_group("vehicle")
	if _diagnostic_wheels > 0:
		var body_shape := get_node_or_null("BodyShape") as CollisionShape3D
		if body_shape == null:
			print("[wrs2-diag] body: NO BodyShape node")
		else:
			print("[wrs2-diag] body: shape=%s pos=%s" % [
				str(body_shape.shape.get_class()), str(body_shape.position)] )
	mass = MASS_KG
	physics_material_override = _SLICK.build()
	linear_damp_mode = RigidBody3D.DAMP_MODE_REPLACE
	linear_damp = 0.0
	angular_damp_mode = RigidBody3D.DAMP_MODE_REPLACE
	# Almost none: the tyres and springs must be the only things stopping the
	# body from rotating, otherwise a slide cannot be caught.
	angular_damp = 0.12
	can_sleep = false
	continuous_cd = true
	# The chassis itself is never meant to touch the road - the wheels hold it
	# up - so contact reporting is only needed for scenery collisions.
	contact_monitor = false
	center_of_mass_mode = RigidBody3D.CENTER_OF_MASS_MODE_CUSTOM
	center_of_mass = Vector3(0.0, -0.08, 0.02)
	_build_wheels()


## Wheel positions come from the real car: 2.64 m wheelbase, 1.62 m track,
## hubs at hub height.  The mount is where the strut attaches to the body.
func _build_wheels() -> void:
	_wheels.clear()
	var half_track := _measured_track * 0.5
	var half_base := WHEELBASE * 0.5
	for front_side in 2:
		var is_front := front_side == 0
		for lateral in 2:
			var is_left := lateral == 0
			var wheel := Wheel.new()
			wheel.front = is_front
			wheel.left = is_left
			# Front is -Z in Godot; left is -X when facing -Z.
			wheel.mount = Vector3(
				-half_track if is_left else half_track,
				0.0,
				-half_base if is_front else half_base)
			_wheels.append(wheel)


## Turns the wheel-ray diagnostic on for a few frames of smoke runs.
func enable_ray_diagnostics(enabled: bool) -> void:
	_diagnostic_frames = 2 if enabled else 0
	_diagnostic_wheels = 8 if enabled else 0


func set_input(throttle: float, brake: float, steer: float, handbrake: bool) -> void:
	if not _input_enabled:
		return
	_throttle = clampf(throttle, 0.0, 1.0)
	_brake = clampf(brake, 0.0, 1.0)
	_steer = clampf(steer, -1.0, 1.0)
	_handbrake = handbrake
	tracking_steer += absf(_steer)
	tracking_samples += 1


func set_drift_mode(enabled: bool) -> void:
	_drift_mode = enabled


func is_drift_mode() -> bool:
	return _drift_mode


## How many wheels were in a rut on their last ground contact, and how deep on
## average. Recorded in the wheel loop, not recomputed here: a report that
## re-probes the world can disagree with what the physics actually used.
var _rut_wheels := 0
var _rut_depth_sum := 0.0
## How many wheels were in a rut at any one instant since the last reset.
##
## The car's four wheels sit at four different points of the road, so a single
## frame's count on a corner can legitimately be two of four. The question the
## test asks is "did the whole car run in the grooves", and that is the best
## frame, not the last one.
var _rut_best := 0


## Called once per physics frame, after the wheels have been probed.
func _note_rut_contact() -> void:
	_rut_wheels = 0
	var depth_sum := 0.0
	for wheel in _wheels:
		if wheel.grounded and wheel.rut_grip > 0.5:
			_rut_wheels += 1
			depth_sum += wheel.rut_grip
	_rut_depth_sum = depth_sum
	_rut_best = maxi(_rut_best, _rut_wheels)


func rut_worst_case() -> Dictionary:
	return {"in_rut": _rut_best, "avg": _rut_depth_sum / maxf(float(_rut_wheels), 1.0)}


func rut_report() -> Dictionary:
	return {
		"in_rut": _rut_wheels,
		"avg": _rut_depth_sum / maxf(float(_rut_wheels), 1.0),
	}


func reset_tracking_stats() -> void:
	tracking_steer = 0.0
	tracking_samples = 0
	_rut_best = 0


## Share of the steering authority the driver was using on average, 0..1, and
## how many samples it is made of.
func tracking_stats() -> Dictionary:
	if tracking_samples == 0:
		return {"steer": 0.0, "samples": 0}
	return {"steer": tracking_steer / float(tracking_samples),
		"samples": tracking_samples}


## Called after a teleport: the camera rig snaps instead of sweeping through
## the car from the old position.
func snap_camera_hint() -> void:
	pass


func set_visual_steer(angle: float) -> void:
	_steer_angle = angle


## Attaches the real car body and sizes the collider to it.
func attach_model(model: WRS2CarModel) -> void:
	_car_model = model
	if _car_model == null or _car_model.root == null:
		return
	add_child(_car_model.root)
	_car_model.align_to_ride_height(SUSPENSION_REST - REST_COMPRESSION + WHEEL_RADIUS)
	var size := _car_model.measure()
	body_width = maxf(size.x, 1.4)
	body_height = maxf(size.y, 0.9)
	body_length = maxf(size.z, 3.4)
	var shape := get_node_or_null("BodyShape") as CollisionShape3D
	if shape != null and shape.shape is BoxShape3D:
		var box := shape.shape as BoxShape3D
		# The hull is inset from the paint and lifted clear of the ground: the
		# wheels hold the car up, the box only stops it driving through scenery.
		# A hull that reaches the road would scrape on every bump and fight the
		# suspension.
		box.size = Vector3(body_width * 0.90, body_height * 0.58, body_length * 0.94)
		shape.position = Vector3(0.0, body_height * 0.10, 0.0)
	# Keep the wheels under the real arches instead of the hardcoded track.
	_measured_track = clampf(body_width * 0.82, 1.45, 1.80)
	_build_wheels()


# --------------------------------------------------------------------------
# Surface sampling
# --------------------------------------------------------------------------
var _surface_probe: Callable = Callable()
## Returns the road's rut data at a world position: {"rut": 0..1, "across": metres}.
## Empty when there is no road under the point, which is also the honest answer
## for a car in a field.
var _rut_probe: Callable = Callable()


func set_surface_probe(probe: Callable) -> void:
	_surface_probe = probe


func set_rut_probe(probe: Callable) -> void:
	_rut_probe = probe


func _probe_surface(world_position: Vector3) -> String:
	if not _surface_probe.is_valid():
		return "snow"
	var result: Variant = _surface_probe.call(world_position)
	return String(result) if result != null else "snow"


func _probe_rut(world_position: Vector3) -> Dictionary:
	if not _rut_probe.is_valid():
		return {}
	var result: Variant = _rut_probe.call(world_position)
	if result is Dictionary:
		return result
	return {}


static func friction_for_surface(surface: String) -> float:
	match surface:
		"asphalt":
			return MU_ASPHALT
		"ice":
			return MU_ICE
		"slush":
			return MU_SLUSH
		"shoulder":
			return MU_SHOULDER
		"grass":
			return MU_GRASS
		"dirt":
			return MU_DIRT
		_:
			return MU_SNOW


## Drift must loosen traction control on *all* surfaces; the old surface
## branches silently overwrote the drift setting on ice and slush.
static func traction_slip_limit(mu: float, drift: bool) -> float:
	var normal_limit := 0.42 if mu < 0.35 else (0.30 if mu < 0.60 else 0.22)
	return maxf(normal_limit, 0.55) if drift else normal_limit


## Kept for callers that still want the old vector form.
static func grip_for_surface(surface: String) -> Vector2:
	var mu := friction_for_surface(surface)
	return Vector2(mu, mu * LATERAL_MU_SCALE)


# --------------------------------------------------------------------------
# Main physics step
# --------------------------------------------------------------------------
var _reverse_drive := false

func _physics_process(delta: float) -> void:
	# Down/brake stops forward motion first, then becomes reverse throttle. Once
	# engaged it stays engaged at any reverse speed until the button is released.
	var signed_speed := linear_velocity.dot(-global_transform.basis.z)
	if _brake < 0.05 or _throttle > 0.05:
		_reverse_drive = false
	elif signed_speed < 0.8:
		_reverse_drive = true
	_update_drivetrain(delta)

	var basis := global_transform.basis
	var forward := -basis.z
	var up := basis.y
	var velocity := linear_velocity
	_speed_mps = velocity.dot(forward)

	# Steering lock shrinks sharply with speed: full lock while parking, a few
	# degrees at 150 km/h.  This alone is most of what separates a car from an
	# arcade sprite.
	var speed_kmh := absf(_speed_mps) * 3.6
	# Touch arrows are digital: old lock was still 24 degrees at 50 km/h,
	# demanding more grip than snow tyres can give from a single button press.
	var lock := maxf(0.075, 0.58 / (1.0 + speed_kmh / 22.0))
	# Extra parking lock fades smoothly to zero at 45 km/h. This leaves the
	# original high-speed steering response untouched while reducing the
	# low-speed circle; tune against the full-circle benchmark, not a chord.
	var parking_blend := clampf(1.0 - speed_kmh / 45.0, 0.0, 1.0)
	lock += 0.14 * parking_blend * parking_blend
	# Digital buttons otherwise demand several g at speed with one press.
	# Limit the steering request using a conservative lateral-acceleration
	# budget, while leaving the tyre model and its friction circle in charge.
	# Do not alter parking lock, drift mode, handbrake or airborne controls.
	if not _drift_mode and not _handbrake and _count_grounded() >= 2 and speed_kmh > 20.0:
		var grip_sum := 0.0
		var contacts := 0
		for wheel in _wheels:
			if wheel.grounded:
				grip_sum += friction_for_surface(wheel.surface)
				contacts += 1
		var lateral_accel := 9.8 * minf(grip_sum / float(contacts), 1.0) * 0.75
		var grip_lock := atan(lateral_accel * WHEELBASE / maxf(_speed_mps * _speed_mps, 1.0))
		lock = minf(lock, grip_lock)
	var target_angle := _steer * lock
	# Drift assist steers gently into the actual lateral slide. It only works
	# while travelling forwards and on the ground, and never applies yaw torque:
	# the player's steering and individual tyre forces remain in control.
	if not _handbrake and _count_grounded() >= 2 and _speed_mps > 4.0:
		var sideways := velocity.dot(basis.x)
		var slide := atan2(sideways, maxf(_speed_mps, 1.0))
		var assist := clampf(slide * (0.35 if _drift_mode else 0.28), -0.12, 0.12)
		target_angle = clampf(target_angle + assist, -lock, lock)
	# Rate limit: a road car cannot move the rack infinitely fast.
	_steer_angle = move_toward(_steer_angle, target_angle, delta * 3.4)
	for wheel in _wheels:
		wheel.steer = _steer_angle if wheel.front else 0.0

	_step_suspension(up)
	_note_rut_contact()
	_apply_tyre_forces(delta, forward, up, velocity)
	_apply_stability_control(up)
	_apply_aero(forward, up, velocity.length())
	_update_airborne(up)
	_update_telemetry(delta)

	if _car_model != null:
		var spin := 0.0
		for wheel in _wheels:
			spin += wheel.angular_velocity
		spin /= maxf(float(_wheels.size()), 1.0)
		_car_model.update_wheels(delta, spin * WHEEL_RADIUS,
			clampf(_steer_angle / 0.58, -1.0, 1.0))
		for wheel in _wheels:
			var name := "Wheel_" + ("F" if wheel.front else "R") + ("L" if wheel.left else "R")
			var length := wheel.suspension_length if wheel.grounded else SUSPENSION_REST + SUSPENSION_TRAVEL
			_car_model.set_wheel_suspension(name, length, SUSPENSION_REST - REST_COMPRESSION)


## Measure actual rendered tyre bottoms against the wheel raycast contacts.
## Only grounded wheels are meaningful; INF indicates a missing named visual.
func visual_wheel_contact_errors() -> Array[float]:
	var result: Array[float] = []
	if _car_model == null:
		return result
	var up := global_transform.basis.y.normalized()
	for wheel in _wheels:
		if not wheel.grounded:
			continue
		var name := "Wheel_" + ("F" if wheel.front else "R") + ("L" if wheel.left else "R")
		var bottom := _car_model.wheel_bottom(name, up)
		result.append(INF if bottom == Vector3.INF else (bottom - wheel.contact_point).dot(up))
	return result


## Raycasts every wheel and turns spring compression into a normal force.
## This is what carries the car's weight, so it is also what produces pitch
## under braking and roll in a corner.
func _step_suspension(up: Vector3) -> void:
	var space := get_world_3d().direct_space_state
	var body_origin := global_position
	var ray_length := SUSPENSION_REST + WHEEL_RADIUS + SUSPENSION_TRAVEL
	var exclude: Array[RID] = [get_rid()]

	for wheel in _wheels:
		# Snapshot last frame's suspension state before clearing it: the print
		# below happens before the ray, and reading the cleared fields would
		# always report zero.
		if _diagnostic_wheels > 0 and not wheel.front:
			_diagnostic_wheels -= 1
			var label := "rearL" if wheel.left else "rearR"
			print("[wrs2-diag] wheel %s body_y=%.2f mount=%s last_contact=%s susp=%.3f comp=%.3f force=%.0f grounded=%s"
				% [label, body_origin.y, str(global_transform * wheel.mount),
					str(wheel.contact_point), wheel.suspension_length,
					wheel.compression, wheel.normal_force,
					"yes" if wheel.grounded else "no"])
		wheel.grounded = false
		wheel.normal_force = 0.0
		wheel.compression = 0.0

		var origin := global_transform * wheel.mount
		var query := PhysicsRayQueryParameters3D.create(
			origin, origin - up * ray_length, 1, exclude)
		query.hit_from_inside = false
		var hit: Dictionary = space.intersect_ray(query)
		if _diagnostic_frames > 0 and wheel.front and wheel.left:
			# Same ray, three ways: as issued, without the exclusion list, and
			# very long. This separates "bad parameters" from "no geometry".
			var plain := PhysicsRayQueryParameters3D.create(
				origin, origin - up * 12.0, 1)
			var plain_hit := space.intersect_ray(plain)
			var no_mask := PhysicsRayQueryParameters3D.create(
				origin, origin - up * 12.0, 0xFFFFFFFF)
			var no_mask_hit := space.intersect_ray(no_mask)
			print("[wrs2-diag] ray from=%s to=%s len=%.3f | hit=%s | plain=%s | anymask=%s"
				% [str(origin), str(origin - up * ray_length), ray_length,
					"yes" if not hit.is_empty() else "no",
					"yes@%.2f" % float(plain_hit["position"].y) if not plain_hit.is_empty() else "no",
					"yes@%.2f" % float(no_mask_hit["position"].y) if not no_mask_hit.is_empty() else "no"])
			_diagnostic_frames -= 1
		if hit.is_empty():
			continue

		var hit_point: Vector3 = hit["position"]
		wheel.contact_point = hit_point
		wheel.contact_normal = hit.get("normal", Vector3.UP)
		var distance := origin.distance_to(hit_point)
		# Distance along the strut, so a wheel on a slope still measures travel.
		var along := (origin - hit_point).dot(up)
		var suspension_length := along - WHEEL_RADIUS
		wheel.suspension_length = suspension_length
		wheel.grounded = true
		wheel.surface = _probe_surface(hit_point)
		var rut := _probe_rut(hit_point)
		if rut.is_empty():
			wheel.rut_grip = 0.0
			wheel.rut_offset = 0.0
		else:
			wheel.rut_grip = float(rut["rut"])
			wheel.rut_offset = float(rut["across"])
		if distance >= ray_length:
			continue

		var compression := SUSPENSION_REST - suspension_length
		wheel.compression = compression
		if compression <= 0.0:
			# Wheel is hanging in the air below its free length.
			wheel.grounded = false
			continue

		# Damper: the mount's velocity along the strut.  Using the mount rather
		# than the body origin is what makes the damper see body roll.
		var mount_velocity := linear_velocity + angular_velocity.cross(origin - body_origin)
		var compression_rate := -mount_velocity.dot(up)
		var spring_force := SPRING_STIFFNESS * compression + SUSPENSION_DAMPING * compression_rate
		# Never pull the car down: a spring can only push.
		spring_force = maxf(spring_force, 0.0)
		# A raycast model cannot exceed what a real tyre can take before the rim
		# bottoms out; clamping here also keeps the integrator from exploding on
		# a hard landing.
		spring_force = minf(spring_force, MASS_KG * 9.81 * 2.2)
		wheel.normal_force = spring_force
		apply_force(up * spring_force, origin - body_origin)


## Tyre forces, per wheel, at the contact patch.
func _apply_tyre_forces(delta: float, forward: Vector3, up: Vector3,
		velocity: Vector3) -> void:
	var body_origin := global_position
	var drive_split := _drive_split()

	for index in _wheels.size():
		var wheel: Wheel = _wheels[index]

		# Unloaded wheel: still spins (it is in the air), produces no force.
		if not wheel.grounded or wheel.normal_force <= 1.0:
			var free_spin := wheel.angular_velocity
			free_spin -= free_spin * clampf(delta * 1.5, 0.0, 1.0)
			wheel.angular_velocity = free_spin
			wheel.longitudinal_force = 0.0
			wheel.lateral_force = 0.0
			wheel.skid = 0.0
			continue

		var contact_offset := wheel.contact_point - body_origin
		# Velocity of the contact patch: linear plus the rotation about the body.
		var patch_velocity := velocity + angular_velocity.cross(contact_offset)

		# Wheel heading after steering, flattened onto the contact plane.
		var wheel_forward := forward.rotated(up, -wheel.steer).normalized()
		var wheel_right := wheel_forward.cross(up).normalized()

		var v_long := patch_velocity.dot(wheel_forward)
		var v_lat := patch_velocity.dot(wheel_right)

		# --- slip ratio ------------------------------------------------------
		# Ground speed is clamped so a standstill does not divide by zero; the
		# clamp also gives the tyre a soft, believable bite when pulling away.
		var reference := maxf(absf(v_long), 2.2)
		var surface_speed := wheel.angular_velocity * WHEEL_RADIUS
		var slip := (surface_speed - v_long) / reference
		slip = clampf(slip, -3.0, 3.0)
		wheel.slip_ratio = slip

		# --- slip angle ------------------------------------------------------
		var slip_angle := atan2(v_lat, maxf(absf(v_long), 1.2))
		wheel.slip_angle = slip_angle

		# --- friction budget -------------------------------------------------
		var mu := friction_for_surface(wheel.surface)
		var lateral_mu := mu * LATERAL_MU_SCALE
		if _drift_mode and not wheel.front:
			lateral_mu *= DRIFT_REAR_LATERAL
		if _handbrake and not wheel.front:
			lateral_mu *= 0.35
		var max_force := mu * wheel.normal_force

		# --- longitudinal force ---------------------------------------------
		# Simplified Pacejka, F = sin(C atan(B slip)).
		# The first constants (C 1.9, B 9.0) made the force collapse to 23% of
		# peak at 300% slip, so a spinning rear wheel produced almost nothing
		# and the car crawled. Real tyres lose about a third of their grip at
		# full slip, not three quarters: C 1.65 / B 10 keeps 56% there, which is
		# what lets a wheelspin still push the car.
		var long_curve := sin(1.65 * atan(10.0 * slip))
		var fx := long_curve * max_force
		# Explicit wheel integration at 60 Hz can reverse the slip in one
		# reaction impulse, causing tyre force to alternate violently even on a
		# flat road. Bound reaction to the angular momentum needed to reach
		# rolling speed during this step; engine/brake torque still acts below.
		var stable_force := absf(surface_speed - v_long) * WHEEL_INERTIA / (WHEEL_RADIUS * WHEEL_RADIUS * maxf(delta, 0.001))
		fx = clampf(fx, -stable_force, stable_force)

		# --- lateral force ---------------------------------------------------
		var lat_curve := -sin(1.50 * atan(9.0 * slip_angle))
		var fy := lat_curve * lateral_mu * wheel.normal_force

		# --- ruts ------------------------------------------------------------
		# A wheel running in a groove is held by the sides of it. Modelling the
		# sidewalls as an actual constraint is a heap of contact maths for
		# something the player only feels as "the car tracks the ruts"; instead
		# the tyre gets extra lateral grip proportional to how deep in the rut
		# it is, and a spring towards the centre of the groove.
		#
		# Both are scaled by rut_grip, which the road profile sets to zero on
		# the asphalt, so a cleared village road is not magically sticky.
		if wheel.rut_grip > 0.001:
			var extra := fy * RUT_LATERAL_GAIN * wheel.rut_grip
			fy += extra
			fy -= RUT_CENTRING * wheel.rut_offset * wheel.rut_grip * wheel.normal_force

		# --- friction circle -------------------------------------------------
		# The pair cannot exceed what the tyre can transmit in total.
		var magnitude := sqrt(fx * fx + fy * fy)
		if magnitude > max_force and magnitude > 0.001:
			var scale := max_force / magnitude
			fx *= scale
			fy *= scale
			magnitude = max_force
		wheel.longitudinal_force = fx
		wheel.lateral_force = fy
		# How far the tyre is past its peak: 0 gripping, 1 sliding freely.
		wheel.skid = clampf((magnitude / maxf(max_force, 1.0) - 0.82) / 0.18, 0.0, 1.0)

		var total := wheel_forward * fx + wheel_right * fy
		apply_force(total, contact_offset)
		if _diagnostic_drive > 0 and index == 0:
			_diagnostic_drive -= 1
			print("[wrs2-diag] drive force: normal=%.0f N mu=%.2f slip=%.2f fx=%.0f N wheel_omega=%.1f v_long=%.2f surf=%s"
				% [wheel.normal_force, mu, slip, fx, wheel.angular_velocity, v_long, wheel.surface])

		# --- wheel spin ------------------------------------------------------
		var drive_torque := 0.0
		if drive_split[index] > 0.001:
			drive_torque = _wheel_drive_torque() * drive_split[index]
			# Traction control. Without it the rear wheels sat at 300% slip:
			# the engine makes 6.7 kNm at the wheels in first, which is more
			# than the tyres can ever transmit, so the car spun up and barely
			# moved (29 km/h after 4 s of full throttle). A real car has this
			# too; it is not a gameplay crutch, it is what makes the launch
			# work. Drift mode loosens it so the rear can still break away.
			# Ice and snow need a looser target: a wheel that is perfectly still
			# on ice transmits nothing, and cutting torque to zero the instant it
			# spins leaves the car unable to move at all.
			var tc_limit := traction_slip_limit(mu, _drift_mode)
			var driven_slip := -slip if _reverse_drive else slip
			if driven_slip > tc_limit:
				var over := clampf((driven_slip - tc_limit) / 0.85, 0.0, 1.0)
				drive_torque *= 1.0 - over * 0.94
		var brake_torque := (0.0 if _reverse_drive else _brake) * MAX_BRAKE_TORQUE
		# ABS: a locked wheel produces almost no lateral grip, so the car goes
		# straight on. Release some brake torque when the wheel stops turning.
		if absf(v_long) > 2.0 and slip * signf(v_long) < -0.55:
			var lockup := clampf((-slip * signf(v_long) - 0.55) / 1.2, 0.0, 1.0)
			brake_torque *= 1.0 - lockup * 0.85
		if _handbrake and not wheel.front:
			brake_torque += HANDBRAKE_TORQUE
		# Tyre reaction: the force the tyre makes resists the wheel's rotation.
		var tyre_reaction := fx * WHEEL_RADIUS
		var net_torque := drive_torque - tyre_reaction
		# Apply drive and road reaction first; the brake impulse must only remove
		# angular momentum. A signed Euler torque can overshoot zero at 60 Hz and
		# spin a braking wheel backwards on the next frame.
		if _brake > 0.01 and not _reverse_drive and not _handbrake and _throttle < 0.05 and absf(v_long) > 2.0:
			# A 60 Hz chassis step is too coarse for a light wheel under braking:
			# force is computed from an entire tick of stale slip and the wheel
			# alternates between lock and recovery. Integrate wheel inertia and
			# the same tyre curve in short substeps; average forces on the body.
			# The combined force still fits inside this wheel's friction circle.
			var sub_dt := delta / 8.0
			var omega := wheel.angular_velocity
			var fx_sum := 0.0
			var lateral_budget := sqrt(maxf(max_force * max_force - fy * fy, 0.0))
			for substep in 8:
				var sub_surface := omega * WHEEL_RADIUS
				var sub_slip := clampf((sub_surface - v_long) / reference, -3.0, 3.0)
				var sub_fx := sin(1.65 * atan(10.0 * sub_slip)) * max_force
				var sub_stable := absf(sub_surface - v_long) * WHEEL_INERTIA / (WHEEL_RADIUS * WHEEL_RADIUS * maxf(sub_dt, 0.00001))
				sub_fx = clampf(sub_fx, -minf(sub_stable, lateral_budget), minf(sub_stable, lateral_budget))
				var sub_brake := _brake * MAX_BRAKE_TORQUE
				if sub_slip * signf(v_long) < -0.55:
					var locked := clampf((-sub_slip * signf(v_long) - 0.55) / 1.2, 0.0, 1.0)
					sub_brake *= 1.0 - locked * 0.85
				omega = integrate_braked_wheel(omega, drive_torque - sub_fx * WHEEL_RADIUS, sub_brake, sub_dt)
				fx_sum += sub_fx
			var averaged_fx := fx_sum / 8.0
			apply_force(wheel_forward * (averaged_fx - fx), contact_offset)
			wheel.longitudinal_force = averaged_fx
			wheel.angular_velocity = omega
		else:
			wheel.angular_velocity = integrate_braked_wheel(
				wheel.angular_velocity, net_torque, brake_torque, delta)
		wheel.spin_angle = wrapf(wheel.spin_angle - wheel.angular_velocity * delta, -TAU, TAU)


## Semi-implicit wheel step: clamp the braking impulse at zero in either
## direction. Other torque can still spin a locked wheel when brakes release.
static func integrate_braked_wheel(omega: float, net_torque: float,
		brake_torque: float, delta: float) -> float:
	var next_omega := omega + net_torque / WHEEL_INERTIA * maxf(delta, 0.0)
	return move_toward(next_omega, 0.0, maxf(brake_torque, 0.0) / WHEEL_INERTIA * maxf(delta, 0.0))


## Electronic stability assist: resist excessive yaw only, never pull towards
## a road or supply extra cornering when the player asks for a turn. Its torque
## is capped by grounded wheel load and surface friction and disabled in drift,
## on the handbrake, in reverse and in the air.
func _apply_stability_control(up: Vector3) -> void:
	if _drift_mode or _handbrake or _speed_mps < 3.0 or _count_grounded() < 2:
		return
	var grip_load := 0.0
	for wheel in _wheels:
		if wheel.grounded:
			grip_load += wheel.normal_force * friction_for_surface(wheel.surface)
	var yaw := angular_velocity.dot(up)
	var requested := -tan(_steer_angle) * _speed_mps / WHEELBASE
	var grip_yaw := grip_load / MASS_KG / maxf(_speed_mps, 3.0)
	requested = clampf(requested, -grip_yaw, grip_yaw)
	var excess := yaw - requested
	if yaw * requested > 0.0 and absf(yaw) <= absf(requested):
		return
	# Never accelerate rotation or reverse its sign in one physics tick.
	if excess * yaw <= 0.0:
		return
	var torque := clampf(-excess * 5200.0, -grip_load * 0.14, grip_load * 0.14)
	apply_torque(up * torque)


## How the engine torque is divided between the wheels this frame.
##
## The nominal split is 30% front / 70% rear, but a fixed split is wrong the
## moment grip differs between the axles: on snow the rear can only take
## mu * rear_load, and pushing more than that into it just spins the wheels
## while the front axle - which still has spare grip - does nothing. A real AWD
## controller reads wheel slip and moves torque to the axle that can use it.
func _drive_split() -> PackedFloat32Array:
	var split := PackedFloat32Array()
	split.resize(_wheels.size())
	split.fill(0.0)
	# Even in drift, keep some torque at the front axle. Full rear-wheel
	# drive on snow made a small steering input spin the car around.
	var front_share := 0.25 if _drift_mode else AWD_FRONT_SHARE
	var front_load := 0.0
	var rear_load := 0.0
	var front_mu := 0.0
	var rear_mu := 0.0
	var front_count := 0
	var rear_count := 0
	for wheel in _wheels:
		if not wheel.grounded:
			continue
		if wheel.front:
			front_load += wheel.normal_force
			front_mu += friction_for_surface(wheel.surface)
			front_count += 1
		else:
			rear_load += wheel.normal_force
			rear_mu += friction_for_surface(wheel.surface)
			rear_count += 1
	if front_count > 0:
		front_mu /= float(front_count)
	if rear_count > 0:
		rear_mu /= float(rear_count)

	# Spare capacity of each axle at the requested split. If one axle is over
	# its limit, hand the excess to the other and clamp it there: asking a tyre
	# for more than it can give only wastes the engine.
	var demand := 0.0
	for wheel in _wheels:
		if wheel.grounded:
			demand += 1.0
	if demand > 0.0:
		demand = _wheel_drive_torque() / maxf(WHEEL_RADIUS, 0.01)
	if demand > 1.0:
		var rear_capacity := rear_mu * rear_load
		var front_capacity := front_mu * front_load
		var rear_ask := demand * (1.0 - front_share)
		var front_ask := demand * front_share
		if rear_ask > rear_capacity and front_capacity > front_ask:
			var shift := minf(rear_ask - rear_capacity, front_capacity - front_ask)
			front_ask += shift
			rear_ask -= shift
		elif front_ask > front_capacity and rear_capacity > rear_ask:
			var shift := minf(front_ask - front_capacity, rear_capacity - rear_ask)
			front_ask += shift
			rear_ask -= shift
		front_share = clampf(front_ask / maxf(front_ask + rear_ask, 1.0), 0.0, 1.0)

	for i in _wheels.size():
		if _wheels[i].front and front_count > 0:
			split[i] = front_share / float(front_count)
		elif rear_count > 0:
			split[i] = (1.0 - front_share) / float(rear_count)
	return split


## Crank torque after the gearbox, at the wheels.
func _wheel_drive_torque() -> float:
	var pedal := _brake if _reverse_drive else _throttle
	if pedal <= 0.001:
		return 0.0
	var ratio: float = GEAR_RATIOS[0] if _reverse_drive else GEAR_RATIOS[_gear - 1]
	var direction := -1.0 if _reverse_drive else 1.0
	# DRIVETRAIN_EFFICIENCY is a multiplier on TORQUE, and the tyre's reaction
	# is subtracted from the same wheel. Any efficiency below 1 therefore shows
	# up as a wheel that can never hold the demanded slip: the wheel spins, the
	# tyre gives peak force, and the car crawls. Real driveline loss belongs in
	# the engine's output, not in a permanent torque mismatch.
	var torque := _engine_torque() * pedal * ratio * FINAL_DRIVE
	return torque * direction


# --------------------------------------------------------------------------
# Drivetrain, gearchange and the engine's own rev state
# --------------------------------------------------------------------------
func _update_drivetrain(delta: float) -> void:
	var rear_speed := 0.0
	var rear_count := 0
	for wheel in _wheels:
		if not wheel.front:
			rear_speed += wheel.angular_velocity * WHEEL_RADIUS
			rear_count += 1
	var wheel_speed := rear_speed / maxf(float(rear_count), 1.0)
	_speed_mps = linear_velocity.dot(-global_transform.basis.z)

	var ratio: float = GEAR_RATIOS[_gear - 1]
	# Engine speed follows the driven wheels through the gearbox, but a
	# wheelspin must not be allowed to spin the gearbox up on its own: that
	# threw the box into 7th at 29 km/h. Cap the wheel speed used for shifting
	# by what the car is actually doing, plus a little slip.
	var ground_speed := absf(_speed_mps)
	var shift_speed := minf(absf(wheel_speed), ground_speed * 1.8 + 0.6)
	var from_wheels := shift_speed / (TAU * WHEEL_RADIUS) * 60.0 * FINAL_DRIVE * ratio
	var target_rpm := clampf(from_wheels, IDLE_RPM, REDLINE_RPM)
	# Clutch slip off the line: the engine flares while the car is still slow.
	if absf(linear_velocity.length()) < 2.4:
		target_rpm = maxf(target_rpm, IDLE_RPM + _throttle * 2600.0)
	_engine_load = lerpf(_engine_load, _throttle, clampf(delta * 9.0, 0.0, 1.0))
	# Gearbox health once a second. A "stuck in first" symptom has three very
	# different causes - rpm never rises, the shift logic never runs, or shifts
	# are rejected - and a single number per second tells them apart.
	_telemetry_clock += delta
	if _telemetry_clock >= 1.0:
		_telemetry_clock = 0.0
		var total_load := 0.0
		var grounded := 0
		for wheel in _wheels:
			total_load += wheel.normal_force
			if wheel.grounded:
				grounded += 1
		print("[wrs2-diag] box: gear=%d rpm=%.0f speed=%.1f km/h load=%.0fN grounded=%d throttle=%.2f slip=%.2f"
			% [_gear, _rpm, absf(_speed_mps) * 3.6, total_load, grounded, _throttle,
				_wheels[0].slip_ratio])
	_rpm = lerpf(_rpm, target_rpm, clampf(delta * 12.0, 0.0, 1.0))

	_shift_cooldown = maxf(_shift_cooldown - delta, 0.0)
	if _shift_cooldown <= 0.0:
		_auto_shift(shift_speed)


func _auto_shift(wheel_speed: float) -> void:
	if absf(wheel_speed) < 0.5:
		return
	var ratio: float = GEAR_RATIOS[_gear - 1]
	var gear_rpm := absf(wheel_speed) / (TAU * WHEEL_RADIUS) * 60.0 * FINAL_DRIVE * ratio
	if gear_rpm >= SHIFT_UP_RPM and _gear < GEAR_COUNT:
		_set_gear(_gear + 1)
	elif gear_rpm <= SHIFT_DOWN_RPM and _gear > 1:
		_set_gear(_gear - 1)


func _set_gear(next: int) -> void:
	_gear = clampi(next, 1, GEAR_COUNT)
	# Short shift pause: torque is cut while the box is open.
	_shift_cooldown = 0.16
	gear_changed.emit(_gear, _rpm)


## V10 torque curve: pulls hard from 4000 to 8000, soft at both ends.
func _engine_torque() -> float:
	var x := clampf((_rpm - IDLE_RPM) / (REDLINE_RPM - IDLE_RPM), 0.0, 1.0)
	var curve := 1.0 - pow((x - 0.68) / 0.72, 2.0)
	return clampf(curve, 0.30, 1.0) * PEAK_TORQUE


# --------------------------------------------------------------------------
# Aero and body state
# --------------------------------------------------------------------------
func _apply_aero(forward: Vector3, up: Vector3, speed: float) -> void:
	if _diagnostic_aero > 0:
		_diagnostic_aero -= 1
		print("[wrs2-diag] aero/balance: speed=%.1f m/s drag=%.0f N downforce=%.0f N up_y=%+.3f grounded=%d mass=%d"
			% [speed, 0.5 * AIR_DENSITY * DRAG_AREA * speed * speed,
				DOWNFORCE_AREA * 0.5 * AIR_DENSITY * speed * speed, up.y,
				_count_grounded(), int(mass)])
	if speed > 0.1:
		var drag := 0.5 * AIR_DENSITY * DRAG_AREA * speed * speed
		# Drag opposes travel, including reverse and sideways slides.
		apply_central_force(-linear_velocity.normalized() * drag)
	# Downforce is what keeps a fast car planted instead of skating.
	apply_central_force(-up * DOWNFORCE_AREA * 0.5 * AIR_DENSITY * speed * speed)


func _count_grounded() -> int:
	var count := 0
	for wheel in _wheels:
		if wheel.grounded:
			count += 1
	return count


func _update_airborne(up: Vector3) -> void:
	var grounded := 0
	for wheel in _wheels:
		if wheel.grounded:
			grounded += 1
	_airborne = grounded == 0 or up.dot(Vector3.UP) < 0.62


func _update_telemetry(delta: float) -> void:
	# Worst surface under an axle, so the HUD warns the player about ice.
	var front := ""
	var rear := ""
	for wheel in _wheels:
		if not wheel.grounded:
			continue
		if wheel.front:
			front = wheel.surface
		else:
			rear = wheel.surface
	if front != "":
		_surface_front = front
	if rear != "":
		_surface_rear = rear
	var worst := _surface_front
	if friction_for_surface(_surface_rear) < friction_for_surface(_surface_front):
		worst = _surface_rear
	if worst != _surface:
		_surface = worst
		surface_changed.emit(_surface)

	# Drift amount: how much of the car's motion is sideways.
	var sideways := 0.0
	for wheel in _wheels:
		if wheel.grounded:
			sideways = maxf(sideways, absf(wheel.slip_angle))
	_drift_amount = lerpf(_drift_amount,
		clampf((sideways - 0.12) / 0.55, 0.0, 1.0), clampf(delta * 6.0, 0.0, 1.0))


# --------------------------------------------------------------------------
# Read-only state for the HUD, the audio and the smoke test
# --------------------------------------------------------------------------
func get_drive_state() -> Dictionary:
	var skid := 0.0
	var wheel_info: Array[Dictionary] = []
	for wheel in _wheels:
		skid = maxf(skid, wheel.skid)
		wheel_info.append({
			"front": wheel.front,
			"left": wheel.left,
			"grounded": wheel.grounded,
			"compression": wheel.compression,
			"normal_force": wheel.normal_force,
			"slip_ratio": wheel.slip_ratio,
			"slip_angle": wheel.slip_angle,
			"skid": wheel.skid,
			"surface": wheel.surface,
		})
	return {
		"speed_mps": _speed_mps,
		"speed_kmh": absf(_speed_mps) * 3.6,
		"rpm": _rpm,
		"gear": _gear,
		"throttle": _throttle,
		"brake": _brake,
		"steer": _steer,
		"steer_angle": _steer_angle,
		"surface": _surface,
		"surface_front": _surface_front,
		"surface_rear": _surface_rear,
		"drift_mode": _drift_mode,
		"drift_amount": _drift_amount,
		"slip_ratio": _wheels[2].slip_ratio if _wheels.size() > 2 else 0.0,
		"airborne": _airborne,
		"engine_load": _engine_load,
		"skid": skid,
		"wheels": wheel_info,
	}


func get_wheel_telemetry() -> Array[Dictionary]:
	var result: Array[Dictionary] = []
	for wheel in _wheels:
		result.append({
			"grounded": wheel.grounded,
			"compression": wheel.compression,
			"normal_force": wheel.normal_force,
			"slip_ratio": wheel.slip_ratio,
			"skid": wheel.skid,
			"surface": wheel.surface,
		})
	return result


## Read-only contact data for visual tyre marks. A mark is never emitted when
## the rear wheel is airborne; physics remains entirely independent of marks.
func get_track_contacts() -> Array[Dictionary]:
	var result: Array[Dictionary] = []
	for wheel in _wheels:
		if not wheel.front:
			result.append({"grounded": wheel.grounded, "position": wheel.contact_point,
				"normal": wheel.contact_normal, "surface": wheel.surface})
	return result


func get_grounded_wheel_count() -> int:
	var count := 0
	for wheel in _wheels:
		if wheel.grounded:
			count += 1
	return count


func reset_to(transform_in: Transform3D) -> void:
	global_transform = transform_in
	reset_physics_interpolation()
	linear_velocity = Vector3.ZERO
	angular_velocity = Vector3.ZERO
	_gear = 1
	_rpm = IDLE_RPM
	_steer_angle = 0.0
	_drift_amount = 0.0
	_airborne = false
	for wheel in _wheels:
		wheel.angular_velocity = 0.0
		wheel.grounded = false
		wheel.compression = 0.0
		wheel.normal_force = 0.0
		wheel.skid = 0.0
