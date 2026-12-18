extends Node3D

## Existing WRS-2 car/controls on the imported map. No code for the source
## archive's flying mode, scoring, missions, HUD or vehicle is used here.
const WORLD := preload("res://scripts/city_world.gd")
const VEHICLE := preload("res://scripts/vehicle.gd")
const CAR := preload("res://scripts/car_model.gd")
const CAMERA := preload("res://scripts/wrs2_camera.gd")
const TOUCH := preload("res://scripts/touch_controls.gd")
const ENGINE := preload("res://assets/audio/engine_loop.wav")
const WIND := preload("res://assets/audio/wind_loop.wav")

var _world: WRS2CityWorld
var _vehicle: WRS2Vehicle
var _camera: WRS2Camera
var _touch: WRS2Touch
var _car: WRS2CarModel
var _engine: AudioStreamPlayer
var _wind: AudioStreamPlayer
var _smoke := false
var _ready_ok := false
var _benchmark := false
var _benchmark_surface_name := "asphalt"

func _ready() -> void:
	_smoke = "--wrs2-smoke" in OS.get_cmdline_user_args() or "--native-smoke" in OS.get_cmdline_user_args()
	_world = WORLD.new()
	_world.name = "ImportedCityMap"
	add_child(_world)
	if not _world.build():
		push_error("City map failed to load")
		if _smoke:
			print("[wrs2-smoke] FAIL city map could not load")
			get_tree().quit(1)
		return
	_vehicle = VEHICLE.new()
	_vehicle.name = "Vehicle"
	_vehicle.enable_ray_diagnostics(_smoke)
	_vehicle.set_surface_probe(Callable(_world, "surface_at"))
	var body := CollisionShape3D.new()
	body.name = "BodyShape"
	var box := BoxShape3D.new()
	box.size = Vector3(1.85, 0.90, 4.30)
	body.shape = box
	body.position = Vector3(0.0, 0.52, 0.0)
	_vehicle.add_child(body)
	_car = CAR.new()
	if not _car.load_model():
		push_error("City map: existing car model failed to load")
		if _smoke:
			print("[wrs2-smoke] FAIL missing car model")
			get_tree().quit(1)
		return
	_vehicle.attach_model(_car)
	add_child(_vehicle)
	_vehicle.reset_to(_world.spawn_transform())
	_camera = CAMERA.new()
	_camera.name = "Camera"
	_camera.mode_changed.connect(_camera_changed)
	add_child(_camera)
	_camera.set_target(_vehicle)
	_touch = TOUCH.new()
	_touch.name = "TouchControls"
	_touch.drift_toggled.connect(_vehicle.set_drift_mode)
	_touch.camera_toggled.connect(_camera.cycle_mode)
	_touch.reset_requested.connect(_reset_car)
	_touch.look_dragged.connect(_look_dragged)
	_touch.look_released.connect(_camera.end_look)
	add_child(_touch)
	_engine = _loop(ENGINE, -10.0)
	_wind = _loop(WIND, -34.0)
	_ready_ok = true
	if _smoke:
		_smoke_test()

func _loop(stream: AudioStream, volume: float) -> AudioStreamPlayer:
	var player := AudioStreamPlayer.new()
	var wav := stream as AudioStreamWAV
	if wav != null:
		wav.loop_mode = AudioStreamWAV.LOOP_FORWARD
		wav.loop_end = int(wav.get_length() * wav.mix_rate)
	player.stream = stream
	player.volume_db = volume
	add_child(player)
	player.play()
	return player

func _physics_process(_delta: float) -> void:
	if not _ready_ok:
		return
	if not _smoke:
		var state := _touch.get_input_state()
		var throttle := float(state.get("throttle", 0.0))
		var brake := float(state.get("brake", 0.0))
		var steer := float(state.get("steer", 0.0))
		if Input.is_physical_key_pressed(KEY_W) or Input.is_physical_key_pressed(KEY_UP):
			throttle = 1.0
		if Input.is_physical_key_pressed(KEY_S) or Input.is_physical_key_pressed(KEY_DOWN):
			brake = 1.0
		if Input.is_physical_key_pressed(KEY_A) or Input.is_physical_key_pressed(KEY_LEFT):
			steer = -1.0
		if Input.is_physical_key_pressed(KEY_D) or Input.is_physical_key_pressed(KEY_RIGHT):
			steer = 1.0
		_vehicle.set_input(throttle, brake, steer, Input.is_physical_key_pressed(KEY_SPACE))
	if _vehicle.global_position.y < _world.height_at(_vehicle.global_position.x, _vehicle.global_position.z) - 80.0:
		_reset_car()

func _process(_delta: float) -> void:
	if not _ready_ok:
		return
	if not _benchmark:
		_world.update_streaming(_vehicle.global_position)
	var state := _vehicle.get_drive_state()
	var rpm := float(state["rpm"])
	var speed := float(state["speed_mps"])
	_touch.speed_kmh = speed * 3.6
	_touch.rpm_ratio = clampf((rpm - WRS2Vehicle.IDLE_RPM) / (WRS2Vehicle.REDLINE_RPM - WRS2Vehicle.IDLE_RPM), 0.0, 1.0)
	_touch.gear = int(state["gear"])
	_touch.surface = String(state["surface"])
	_touch.drift_amount = float(state["drift_amount"])
	_touch.skid = float(state["skid"])
	_touch.camera_label = _camera.get_mode_label()
	_engine.pitch_scale = lerpf(_engine.pitch_scale, clampf(rpm / 3900.0, 0.55, 2.2), 0.12)
	_engine.volume_db = lerpf(-16.0, -5.0, clampf(float(state["engine_load"]) * 0.7 + absf(speed) / 90.0, 0.0, 1.0))
	_wind.volume_db = lerpf(-34.0, -12.0, clampf(absf(speed) / 50.0, 0.0, 1.0))

func _camera_changed(mode: int, label: String) -> void:
	if _car != null:
		_car.set_glass_view(mode == WRS2Camera.MODE_COCKPIT)
	if _touch != null:
		_touch.camera_label = label

func _look_dragged(delta: Vector2) -> void:
	_camera.add_look(delta.x, delta.y)

func _reset_car() -> void:
	_world._ensure_area(_world.spawn_transform().origin, true)
	_vehicle.reset_to(_world.spawn_transform())
	_vehicle.set_input(0.0, 0.0, 0.0, false)

func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventKey and event.pressed and not event.echo:
		if event.physical_keycode == KEY_R:
			_reset_car()
		elif event.physical_keycode == KEY_C:
			_camera.cycle_mode()

## Physics and packed-export smoke: real input, wheel rays and collision.
func _smoke_test() -> void:
	var failures: Array[String] = []
	# A full braking step must not turn a slow wheel backwards (or forwards
	# when reversing). Also confirm drive is not suppressed without brakes.
	if WRS2Vehicle.integrate_braked_wheel(1.0, 0.0, 3100.0, 1.0 / 60.0) != 0.0:
		failures.append("brake impulse reversed forward wheel")
	if WRS2Vehicle.integrate_braked_wheel(-1.0, 0.0, 3100.0, 1.0 / 60.0) != 0.0:
		failures.append("brake impulse reversed rearward wheel")
	if WRS2Vehicle.integrate_braked_wheel(0.0, 145.0, 0.0, 0.01) <= 0.0:
		failures.append("drive torque failed to spin free wheel")
	var city: Dictionary = _world.data["cities"][0]
	var spawn := _world.spawn_transform()
	var space := get_world_3d().direct_space_state
	for i in 120:
		await get_tree().physics_frame
	if _vehicle.get_grounded_wheel_count() < 4:
		failures.append("spawn wheels are not grounded")
	var start := _vehicle.global_position
	var peak_speed := 0.0
	_vehicle.set_input(0.55, 0.0, 0.0, false)
	for i in 240:
		await get_tree().physics_frame
		peak_speed = maxf(peak_speed, absf(float(_vehicle.get_drive_state()["speed_mps"])))
	_vehicle.set_input(0.0, 0.0, 0.0, false)
	var travel := start.distance_to(_vehicle.global_position)
	if travel < 8.0 or peak_speed < 3.0:
		failures.append("car did not drive from city spawn")
	if _world.surface_at(spawn.origin) != "asphalt":
		failures.append("city street is not asphalt")
	var block := Vector3(float(city["ox"]) + 50.0, float(city["y"]) + 4.0, float(city["oz"]) + 50.0)
	if _world.surface_at(block) != "grass":
		failures.append("city block is not distinct from street")
	# Horizontal ray through a known imported building, not merely a node test.
	var sample: Dictionary = _world.building_probe
	if sample.is_empty():
		failures.append("no imported building sample")
	else:
		var centre: Vector3 = sample["position"]
		var extent: Vector3 = sample["scale"]
		var mid := centre + Vector3.UP * minf(extent.y * 0.5, 8.0)
		var query := PhysicsRayQueryParameters3D.create(mid + Vector3.LEFT * (extent.x * 0.5 + 3.0), mid, 1, [_vehicle.get_rid()])
		var building_hit := space.intersect_ray(query)
		if building_hit.is_empty() or String((building_hit["collider"] as Node).name) != "Buildings":
			failures.append("imported building did not block ray")
	# Test real suspension and motion on streets of two other towns. Teleports
	# select test starts; these short runs do not claim an end-to-end map drive.
	var town_runs: Array = []
	for index: int in [1, 2]:
		var town: Dictionary = _world.data["cities"][index]
		var start_pos := Vector3(float(town["cx"]) - 100.0, float(town["y"]) + 0.85,
			float(town["oz"]) + roundf(float(town["nz"]) / 2.0) * 100.0)
		_world._ensure_area(start_pos, true)
		_vehicle.reset_to(Transform3D(Basis.looking_at(Vector3.RIGHT, Vector3.UP), start_pos))
		_vehicle.set_input(0.0, 0.0, 0.0, false)
		for frame in 105:
			await get_tree().physics_frame
		var grounded := _vehicle.get_grounded_wheel_count()
		var town_start := _vehicle.global_position
		_vehicle.set_input(0.55, 0.0, 0.0, false)
		var asphalt_samples := 0
		for frame in 120:
			await get_tree().physics_frame
			asphalt_samples += _surface_contact_count("asphalt")
		var before_turn := _vehicle.global_rotation.y
		_vehicle.set_input(0.25, 0.0, 0.25, false)
		for frame in 60:
			await get_tree().physics_frame
			asphalt_samples += _surface_contact_count("asphalt")
		var turn_deg := rad_to_deg(angle_difference(before_turn, _vehicle.global_rotation.y))
		var speed_at_brake := _vehicle.linear_velocity.length()
		_vehicle.set_input(0.0, 1.0, 0.0, false)
		for frame in 60:
			await get_tree().physics_frame
			asphalt_samples += _surface_contact_count("asphalt")
		var speed_after_brake := _vehicle.linear_velocity.length()
		_vehicle.set_input(0.0, 0.0, 0.0, false)
		var town_travel := town_start.distance_to(_vehicle.global_position)
		town_runs.append({"name": town["name"], "grounded": grounded, "travel_m": town_travel,
			"asphalt_contact_fraction": float(asphalt_samples) / 960.0, "turn_deg": turn_deg,
			"brake_start_mps": speed_at_brake, "brake_end_mps": speed_after_brake})
		if asphalt_samples < 720 or absf(turn_deg) < 0.25 or speed_after_brake >= speed_at_brake:
			failures.append("town %d surface, steering or braking check failed" % index)
		if grounded < 4 or town_travel < 2.0:
			failures.append("town %d lacks drivable street" % index)
	# The archive also contains intercity road ribbons over carved terrain. Check
	# actual contact height and drive along one country road and one highway.
	var road_runs: Array = []
	for chain_index: int in [0, 1]:
		var chain: Dictionary = _world.data["chains"][chain_index]
		var xs: Array = chain["x"]
		var ys: Array = chain["y"]
		var zs: Array = chain["z"]
		var i := int(xs.size() / 2)
		var road_point := Vector3(xs[i], ys[i], zs[i])
		var direction := Vector3(float(xs[i + 1]) - float(xs[i - 1]), 0.0, float(zs[i + 1]) - float(zs[i - 1])).normalized()
		_world._ensure_area(road_point, true)
		await get_tree().physics_frame
		var query := PhysicsRayQueryParameters3D.create(road_point + Vector3.UP * 20.0, road_point - Vector3.UP * 20.0, 1, [_vehicle.get_rid()])
		var hit := space.intersect_ray(query)
		var error := INF
		if not hit.is_empty():
			var hit_position: Vector3 = hit["position"]
			error = hit_position.y - road_point.y
		if hit.is_empty() or absf(error) > 1.5:
			failures.append("intercity road %d contact height %.2f" % [chain_index, error])
		_vehicle.reset_to(Transform3D(Basis.looking_at(direction, Vector3.UP), road_point + Vector3.UP * 0.9))
		_vehicle.set_input(0.0, 0.0, 0.0, false)
		for frame in 105:
			await get_tree().physics_frame
		var grounded := _vehicle.get_grounded_wheel_count()
		var road_start := _vehicle.global_position
		_vehicle.set_input(0.55, 0.0, 0.0, false)
		var asphalt_samples := 0
		for frame in 120:
			await get_tree().physics_frame
			asphalt_samples += _surface_contact_count("asphalt")
		var before_turn := _vehicle.global_rotation.y
		_vehicle.set_input(0.25, 0.0, 0.25, false)
		for frame in 60:
			await get_tree().physics_frame
			asphalt_samples += _surface_contact_count("asphalt")
		var turn_deg := rad_to_deg(angle_difference(before_turn, _vehicle.global_rotation.y))
		var speed_at_brake := _vehicle.linear_velocity.length()
		_vehicle.set_input(0.0, 1.0, 0.0, false)
		for frame in 60:
			await get_tree().physics_frame
			asphalt_samples += _surface_contact_count("asphalt")
		var speed_after_brake := _vehicle.linear_velocity.length()
		_vehicle.set_input(0.0, 0.0, 0.0, false)
		var road_travel := road_start.distance_to(_vehicle.global_position)
		road_runs.append({"kind": chain["kind"], "grounded": grounded, "travel_m": road_travel, "contact_error_m": error,
			"asphalt_contact_fraction": float(asphalt_samples) / 960.0, "turn_deg": turn_deg,
			"brake_start_mps": speed_at_brake, "brake_end_mps": speed_after_brake})
		if asphalt_samples < 600 or absf(turn_deg) < 0.25 or speed_after_brake >= speed_at_brake:
			failures.append("intercity road %d surface, steering or braking check failed" % chain_index)
		if grounded < 3 or road_travel < 2.0:
			failures.append("intercity road %d not drivable" % chain_index)
	# Find a source-derived roadside dirt patch and run on real streamed
	# collision. This is a short manoeuvre after a teleport, not a full route.
	var dirt_sample := Vector3.ZERO
	var dirt_direction := Vector3.ZERO
	var found_dirt := false
	for chain: Dictionary in _world.data["chains"]:
		var xs: Array = chain["x"]
		var zs: Array = chain["z"]
		for i in range(2, xs.size() - 2, 4):
			var tangent := Vector3(float(xs[i + 1]) - float(xs[i - 1]), 0.0, float(zs[i + 1]) - float(zs[i - 1])).normalized()
			if tangent.length() < 0.5:
				continue
			var side := Vector3(-tangent.z, 0.0, tangent.x)
			for offset: float in [14.0, -14.0, 20.0, -20.0, 26.0, -26.0]:
				var candidate := Vector3(float(xs[i]), 0.0, float(zs[i])) + side * offset
				if _world.surface_at(candidate) == "dirt" and _world.surface_at(candidate + tangent * 8.0) == "dirt":
					candidate.y = _world.height_at(candidate.x, candidate.z) + 0.9
					dirt_sample = candidate
					dirt_direction = tangent
					found_dirt = true
					break
			if found_dirt:
				break
		if found_dirt:
			break
	var dirt_run := {"found": found_dirt}
	if not found_dirt:
		failures.append("no usable source dirt verge found")
	else:
		_world._ensure_area(dirt_sample, true)
		_vehicle.reset_to(Transform3D(Basis.looking_at(dirt_direction, Vector3.UP), dirt_sample))
		_vehicle.set_input(0.0, 0.0, 0.0, false)
		for frame in 120:
			await get_tree().physics_frame
		var dirt_contacts := 0
		for wheel in _vehicle._wheels:
			if wheel.grounded and wheel.surface == "dirt":
				dirt_contacts += 1
		var dirt_start := _vehicle.global_position
		_vehicle.set_input(0.55, 0.0, 0.0, false)
		var dirt_samples := 0
		for frame in 120:
			await get_tree().physics_frame
			dirt_samples += _surface_contact_count("dirt")
		var speed_before := _vehicle.linear_velocity.length()
		var before_turn := _vehicle.global_rotation.y
		_vehicle.set_input(0.25, 0.0, 0.25, false)
		for frame in 60:
			await get_tree().physics_frame
			dirt_samples += _surface_contact_count("dirt")
		var turn_deg := rad_to_deg(angle_difference(before_turn, _vehicle.global_rotation.y))
		var speed_at_brake := _vehicle.linear_velocity.length()
		_vehicle.set_input(0.0, 1.0, 0.0, false)
		for frame in 60:
			await get_tree().physics_frame
			dirt_samples += _surface_contact_count("dirt")
		var speed_after := _vehicle.linear_velocity.length()
		var dirt_travel := dirt_start.distance_to(_vehicle.global_position)
		dirt_run = {"found": true, "start": str(dirt_sample), "dirt_contacts": dirt_contacts,
			"travel_m": dirt_travel, "speed_before_turn_mps": speed_before,
			"speed_at_brake_mps": speed_at_brake, "speed_after_brake_mps": speed_after,
			"dirt_contact_fraction": float(dirt_samples) / 960.0, "turn_deg": turn_deg}
		if dirt_contacts < 3 or dirt_travel < 2.0 or speed_at_brake < 1.0:
			failures.append("source dirt verge did not support a short drive")
		if speed_after >= speed_at_brake or absf(turn_deg) < 0.25 or dirt_samples < 480:
			failures.append("source dirt verge steering, contact or braking failed")
	var handling: Dictionary = await _handling_benchmark()
	if not bool(handling["braking_stopped"]) or absf(float(handling["steer_heading_deg"])) < 5.0:
		failures.append("handling benchmark failed to stop or turn")
	# Regression limit, NOT a claim of meeting the real car's 46.6 m result.
	if float(handling["braking_distance_m"]) > 66.0:
		failures.append("dry asphalt braking regression")
	var circle: Dictionary = handling["low_speed_circle"]
	var step: Dictionary = handling["high_speed_step"]
	# Broad sanity checks, not real-world performance targets.
	if not bool(circle["complete"]) or float(circle["mean_speed_kmh"]) > 18.0:
		failures.append("low-speed circle did not complete at low speed")
	if float(step["min_up_dot"]) < 0.8 or int(step["min_grounded_wheels"]) < 2:
		failures.append("high-speed step lost basic stability")
	var opposite_circle: Dictionary = handling["opposite_circle"]
	var opposite_step: Dictionary = handling["opposite_step"]
	var grass: Dictionary = handling["grass_braking"]
	if not bool(opposite_circle["complete"]) or float(opposite_circle["mean_speed_kmh"]) > 18.0:
		failures.append("opposite low-speed circle did not complete at low speed")
	if float(circle["heading_change_deg"]) * float(opposite_circle["heading_change_deg"]) >= 0.0:
		failures.append("steering directions did not turn oppositely")
	if float(opposite_step["min_up_dot"]) < 0.8 or int(opposite_step["min_grounded_wheels"]) < 2:
		failures.append("opposite high-speed step lost basic stability")
	var asphalt_50: Dictionary = handling["asphalt_50_braking"]
	if not bool(grass["stopped"]) or int(grass["surface_wheels"]) < 4:
		failures.append("grass braking test failed or had wrong surface")
	if not bool(asphalt_50["stopped"]) or int(asphalt_50["surface_wheels"]) < 4:
		failures.append("asphalt 50 km/h test failed or had wrong surface")
	var stats := {"handling": handling, "cities": _world.data["cities"].size(), "road_bins": _world._surface_bins.size(),
		"spawn": str(spawn.origin), "travel_m": travel, "peak_speed_mps": peak_speed,
		"grounded": _vehicle.get_grounded_wheel_count(), "tiles": _world._tiles.size(), "town_runs": town_runs, "road_runs": road_runs, "dirt_run": dirt_run}
	if int(stats["cities"]) != 6 or int(stats["road_bins"]) < 20:
		failures.append("imported map incomplete")
	if failures.is_empty():
		print("[wrs2-smoke] PASS ", JSON.stringify(stats))
	else:
		print("[wrs2-smoke] FAIL ", str(failures), " ", JSON.stringify(stats))
	await get_tree().process_frame
	get_tree().quit(0 if failures.is_empty() else 1)


# Count actual grounded tyre contacts, rather than the body-centre surface.
func _surface_contact_count(surface: String) -> int:
	var count := 0
	for wheel in _vehicle._wheels:
		if wheel.grounded and wheel.surface == surface:
			count += 1
	return count

func _benchmark_surface(_position: Vector3) -> String:
	return _benchmark_surface_name

# Controlled, level dry asphalt, separate from map geometry. Entry speed is
# seeded (not a 0-70 acceleration test) and braking ends at 1 m/s to avoid
# triggering the game's automatic reverse selection at a standstill.
func _handling_benchmark() -> Dictionary:
	_benchmark = true
	var floor_body := StaticBody3D.new()
	var shape_node := CollisionShape3D.new()
	var shape := BoxShape3D.new()
	shape.size = Vector3(500.0, 1.0, 500.0)
	shape_node.shape = shape
	floor_body.add_child(shape_node)
	floor_body.position = Vector3(10000.0, -0.5, 10000.0)
	add_child(floor_body)
	_vehicle.set_surface_probe(Callable(self, "_benchmark_surface"))
	var pose := Transform3D(Basis.IDENTITY, Vector3(10000.0, 0.85, 10080.0))
	_vehicle.set_input(0.0, 0.0, 0.0, false)
	_vehicle.reset_to(pose)
	for frame in 120:
		await get_tree().physics_frame
	var initial_speed := 70.0 * 0.44704
	_vehicle.linear_velocity = Vector3(0.0, 0.0, -initial_speed)
	for wheel in _vehicle._wheels:
		wheel.angular_velocity = initial_speed / WRS2Vehicle.WHEEL_RADIUS
	var brake_start := _vehicle.global_position
	_vehicle.set_input(0.0, 1.0, 0.0, false)
	var stopped := false
	var brake_frames := 0
	for frame in 600:
		await get_tree().physics_frame
		brake_frames += 1
		if absf(float(_vehicle.get_drive_state()["speed_mps"])) < 1.0:
			stopped = true
			break
	var brake_end := _vehicle.global_position
	var brake_end_speed := absf(float(_vehicle.get_drive_state()["speed_mps"]))
	_vehicle.set_input(0.0, 0.0, 0.0, false)
	_vehicle.reset_to(pose)
	for frame in 120:
		await get_tree().physics_frame
	var steer_speed := 8.0
	_vehicle.linear_velocity = Vector3(0.0, 0.0, -steer_speed)
	for wheel in _vehicle._wheels:
		wheel.angular_velocity = steer_speed / WRS2Vehicle.WHEEL_RADIUS
	var turn_start := _vehicle.global_position
	_vehicle.set_input(0.20, 0.0, 1.0, false)
	for frame in 180:
		await get_tree().physics_frame
	var forward := -_vehicle.global_transform.basis.z
	var heading := rad_to_deg(atan2(forward.x, -forward.z))
	var turn_end := _vehicle.global_position
	var chord := Vector2(turn_end.x - turn_start.x, turn_end.z - turn_start.z).length()
	var denominator := 2.0 * absf(sin(deg_to_rad(heading) * 0.5))
	var approx_radius := chord / maxf(denominator, 0.001)
	var low_speed_turn: Dictionary = await _benchmark_turn_circle(pose, 1.0)
	var opposite_turn: Dictionary = await _benchmark_turn_circle(pose, -1.0)
	var high_speed_turn: Dictionary = await _benchmark_high_speed(pose, 0.25)
	var opposite_step: Dictionary = await _benchmark_high_speed(pose, -0.25)
	var full_50: Dictionary = await _benchmark_high_speed(pose, 1.0, 50.0)
	var full_90: Dictionary = await _benchmark_high_speed(pose, 1.0, 90.0)
	var full_90_left: Dictionary = await _benchmark_high_speed(pose, -1.0, 90.0)
	var asphalt_50: Dictionary = await _benchmark_surface_braking(pose, "asphalt")
	var grass_braking: Dictionary = await _benchmark_surface_braking(pose, "grass")
	_vehicle.set_input(0.0, 0.0, 0.0, false)
	return {"low_speed_circle": low_speed_turn, "opposite_circle": opposite_turn,
		"high_speed_step": high_speed_turn, "opposite_step": opposite_step,
		"full_50": full_50, "full_90": full_90, "full_90_left": full_90_left,
		"grass_braking": grass_braking, "asphalt_50_braking": asphalt_50,
		"braking_start_kmh": initial_speed * 3.6,
		"braking_end_mps": brake_end_speed,
		"braking_stopped": stopped, "braking_distance_m": brake_start.distance_to(brake_end),
		"braking_time_s": float(brake_frames) / 60.0, "steer_heading_deg": heading,
		"steer_chord_m": chord, "steer_approx_radius_m": approx_radius}


# Full-lock, low-speed circle. Ignore the initial half turn (steering ramp and
# transient); then measure the centre-of-body path over a complete revolution.
# This is NOT the manufacturer's kerb-to-kerb outer-wheel turning diameter.
func _benchmark_turn_circle(pose: Transform3D, direction: float) -> Dictionary:
	_vehicle.set_input(0.0, 0.0, 0.0, false)
	_vehicle.reset_to(pose)
	for frame in 120:
		await get_tree().physics_frame
	var start_speed := 2.0
	_vehicle.linear_velocity = Vector3(0.0, 0.0, -start_speed)
	for wheel in _vehicle._wheels:
		wheel.angular_velocity = start_speed / WRS2Vehicle.WHEEL_RADIUS
	var previous_yaw := _vehicle.global_rotation.y
	var total_yaw := 0.0
	var measuring := false
	var measurement_yaw := 0.0
	var low := Vector2.ZERO
	var high := Vector2.ZERO
	var speed_sum := 0.0
	var samples := 0
	var complete := false
	for frame in 3600:
		var speed := _vehicle.linear_velocity.length()
		# Proportional speed hold, using only throttle, never reset velocity.
		_vehicle.set_input(clampf(0.12 + (start_speed - speed) * 0.12, 0.0, 0.5), 0.0, direction, false)
		await get_tree().physics_frame
		var yaw := _vehicle.global_rotation.y
		total_yaw += angle_difference(previous_yaw, yaw)
		previous_yaw = yaw
		var point := Vector2(_vehicle.global_position.x, _vehicle.global_position.z)
		if not measuring and absf(total_yaw) >= PI:
			measuring = true
			measurement_yaw = total_yaw
			low = point
			high = point
		if measuring:
			low = Vector2(minf(low.x, point.x), minf(low.y, point.y))
			high = Vector2(maxf(high.x, point.x), maxf(high.y, point.y))
			speed_sum += _vehicle.linear_velocity.length()
			samples += 1
			if absf(total_yaw - measurement_yaw) >= TAU:
				complete = true
				break
	return {"complete": complete, "steer": direction, "heading_change_deg": rad_to_deg(total_yaw),
		"body_path_extent_x_m": high.x - low.x if complete else null,
		"body_path_extent_z_m": high.y - low.y if complete else null,
		"mean_speed_kmh": speed_sum / maxf(float(samples), 1.0) * 3.6,
		"samples": samples, "target_speed_kmh": start_speed * 3.6}


# A repeatable 90 km/h steering step followed by release; no claim that the
# step is a standard manoeuvre or proves subjective safety/stability.
func _benchmark_high_speed(pose: Transform3D, steer: float, speed_kmh: float = 90.0) -> Dictionary:
	_vehicle.set_input(0.0, 0.0, 0.0, false)
	_vehicle.reset_to(pose)
	for frame in 120:
		await get_tree().physics_frame
	var speed := speed_kmh / 3.6
	_vehicle.linear_velocity = Vector3(0.0, 0.0, -speed)
	for wheel in _vehicle._wheels:
		wheel.angular_velocity = speed / WRS2Vehicle.WHEEL_RADIUS
	var max_slip_deg := 0.0
	var min_up := 1.0
	var min_grounded := 4
	for frame in 240:
		_vehicle.set_input(0.0, 0.0, steer if frame < 120 else 0.0, false)
		await get_tree().physics_frame
		var velocity := _vehicle.linear_velocity
		var forward := -_vehicle.global_transform.basis.z
		var horizontal_velocity := Vector2(velocity.x, velocity.z)
		var horizontal_forward := Vector2(forward.x, forward.z)
		if horizontal_velocity.length() > 2.0:
			max_slip_deg = maxf(max_slip_deg, absf(rad_to_deg(horizontal_forward.angle_to(horizontal_velocity))))
		min_up = minf(min_up, _vehicle.global_transform.basis.y.normalized().y)
		min_grounded = mini(min_grounded, _vehicle.get_grounded_wheel_count())
	return {"initial_speed_kmh": speed * 3.6, "steer": steer, "steer_s": 2.0,
		"release_s": 2.0, "max_body_velocity_angle_deg": max_slip_deg,
		"min_up_dot": min_up, "min_grounded_wheels": min_grounded,
		"end_speed_kmh": _vehicle.linear_velocity.length() * 3.6}


# Same 50 km/h test on level synthetic surfaces, not a map drive. The game
# maps off-road terrain to grass; it does not currently report dirt.
func _benchmark_surface_braking(pose: Transform3D, surface: String) -> Dictionary:
	_benchmark_surface_name = surface
	_vehicle.set_input(0.0, 0.0, 0.0, false)
	_vehicle.reset_to(pose)
	for frame in 120:
		await get_tree().physics_frame
	var surface_wheels := 0
	for wheel in _vehicle._wheels:
		if wheel.grounded and wheel.surface == surface:
			surface_wheels += 1
	var speed := 50.0 / 3.6
	_vehicle.linear_velocity = Vector3(0.0, 0.0, -speed)
	for wheel in _vehicle._wheels:
		wheel.angular_velocity = speed / WRS2Vehicle.WHEEL_RADIUS
	var start := _vehicle.global_position
	_vehicle.set_input(0.0, 1.0, 0.0, false)
	var stopped := false
	var frames := 0
	for frame in 600:
		await get_tree().physics_frame
		frames += 1
		if absf(float(_vehicle.get_drive_state()["speed_mps"])) < 1.0:
			stopped = true
			break
	var distance := start.distance_to(_vehicle.global_position)
	var end_speed := absf(float(_vehicle.get_drive_state()["speed_mps"]))
	_vehicle.set_input(0.0, 0.0, 0.0, false)
	_benchmark_surface_name = "asphalt"
	return {"surface": surface, "surface_wheels": surface_wheels, "start_kmh": 50.0,
		"stopped": stopped, "end_mps": end_speed, "distance_m": distance,
		"time_s": float(frames) / 60.0}
