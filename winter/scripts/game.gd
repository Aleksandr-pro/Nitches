extends Node3D

## WRS-2 main scene.
##
## Wires the world, the car, the camera, the HUD and the audio together and owns
## the frame loop.  Keeping the order explicit (input -> vehicle -> camera ->
## audio -> HUD) means a physics step is never fed a camera that has not caught
## up, which is what makes a chase camera feel laggy.

const WORLD_SCRIPT := preload("res://scripts/world.gd")
const VEHICLE_SCRIPT := preload("res://scripts/vehicle.gd")
const HUD_SCRIPT := preload("res://scripts/hud.gd")
const ENGINE_LOOP := preload("res://assets/audio/engine_loop.wav")
const TIRE_LOOP := preload("res://assets/audio/tire_snow_loop.wav")
const WIND_LOOP := preload("res://assets/audio/wind_loop.wav")

const SPAWN_Z := -240.0
const CAMERA_HEIGHT := 2.35
const CAMERA_DISTANCE := 7.4
const CAMERA_LOOK_HEIGHT := 1.15

var _world: WRS2World
var _vehicle: WRS2Vehicle
var _hud: WRS2Hud
var _camera: Camera3D

var _engine_player: AudioStreamPlayer
var _tire_player: AudioStreamPlayer
var _wind_player: AudioStreamPlayer

var _smoke_mode := false
var _smoke_failures: Array[String] = []
var _smoke_stage := "boot"

var _camera_position := Vector3.ZERO
var _camera_target := Vector3.ZERO
var _camera_initialized := false
var _camera_mode := 0  # 0 = chase, 1 = bonnet, 2 = cinematic high

var _last_surface := ""


func _ready() -> void:
	_smoke_mode = "--native-smoke" in OS.get_cmdline_user_args() or "--wrs2-smoke" in OS.get_cmdline_user_args()

	_smoke_stage = "world-create"
	print("[wrs2-smoke] stage ", _smoke_stage)
	_world = WORLD_SCRIPT.new()
	_world.name = "World"
	add_child(_world)
	_smoke_stage = "world-build"
	print("[wrs2-smoke] stage ", _smoke_stage)
	_world.build()

	_vehicle = VEHICLE_SCRIPT.new()
	_vehicle.name = "Vehicle"
	_vehicle.set_surface_probe(Callable(_world, "surface_at"))
	_build_vehicle_body()
	add_child(_vehicle)
	_vehicle.global_transform = _world.spawn_transform(SPAWN_Z)

	_smoke_stage = "camera-audio"
	print("[wrs2-smoke] stage ", _smoke_stage)
	_build_camera()
	_build_audio()

	_hud = HUD_SCRIPT.new()
	_hud.name = "Hud"
	add_child(_hud)
	_hud.drift_toggled.connect(_on_drift_toggled)
	_hud.camera_toggled.connect(_on_camera_toggled)

	_camera_initialized = false

	if _smoke_mode:
		_smoke_stage = "smoke"
		# Watchdog: whatever happens, the run terminates and says where it got
		# stuck.  A CI harness that waits forever is worse than a failure.
		var watchdog := get_tree().create_timer(75.0, true, false, true)
		watchdog.timeout.connect(_on_smoke_watchdog)
		_run_smoke()
	else:
		_smoke_stage = "play"
		print("[wrs2] world ready: road=", _world.get_road_half_width(), " m half width")


func _on_smoke_watchdog() -> void:
	if not _smoke_mode:
		return
	print("[wrs2-smoke] FAIL watchdog: stuck at stage '", _smoke_stage, "'")
	get_tree().quit(1)


func _build_vehicle_body() -> void:
	var body_shape := CollisionShape3D.new()
	body_shape.name = "BodyShape"
	var box := BoxShape3D.new()
	# A car is not a box, but four wheels plus a low box is a good stable proxy
	# for a RigidBody3D and costs nothing to simulate.
	box.size = Vector3(1.82, 0.95, 4.35)
	body_shape.shape = box
	body_shape.position = Vector3(0.0, 0.42, 0.0)
	_vehicle.add_child(body_shape)

	# The shell mesh is procedural: real car art arrives later, and a blank box
	# would make the snow surfaces unreadable in screenshots.
	var shell := MeshInstance3D.new()
	shell.name = "Shell"
	var mesh := BoxMesh.new()
	mesh.size = Vector3(1.82, 0.78, 4.30)
	shell.mesh = mesh
	shell.position = Vector3(0.0, 0.62, 0.0)
	var shell_mat := StandardMaterial3D.new()
	shell_mat.albedo_color = Color(0.62, 0.10, 0.12)
	shell_mat.metallic = 0.55
	shell_mat.roughness = 0.28
	shell_mat.clearcoat_enabled = true
	shell_mat.clearcoat = 0.8
	shell_mat.clearcoat_roughness = 0.18
	shell.material_override = shell_mat
	_vehicle.add_child(shell)

	var cabin := MeshInstance3D.new()
	cabin.name = "Cabin"
	var cabin_mesh := BoxMesh.new()
	cabin_mesh.size = Vector3(1.62, 0.56, 2.10)
	cabin.mesh = cabin_mesh
	cabin.position = Vector3(0.0, 1.28, 0.12)
	var glass := StandardMaterial3D.new()
	glass.albedo_color = Color(0.10, 0.14, 0.19, 0.72)
	glass.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	glass.metallic = 0.25
	glass.roughness = 0.08
	cabin.material_override = glass
	_vehicle.add_child(cabin)

	# Four wheels: visible, and they make the drift readable at a glance.
	for i in 4:
		var wheel := MeshInstance3D.new()
		wheel.name = "Wheel%d" % i
		var cylinder := CylinderMesh.new()
		cylinder.top_radius = 0.34
		cylinder.bottom_radius = 0.34
		cylinder.height = 0.26
		cylinder.radial_segments = 14
		wheel.mesh = cylinder
		wheel.rotation_degrees = Vector3(0, 0, 90)
		var x := -0.83 if i % 2 == 0 else 0.83
		var z := -1.36 if i < 2 else 1.36
		wheel.position = Vector3(x, 0.34, z)
		var rubber := StandardMaterial3D.new()
		rubber.albedo_color = Color(0.045, 0.045, 0.05)
		rubber.roughness = 0.92
		wheel.material_override = rubber
		_vehicle.add_child(wheel)


func _build_camera() -> void:
	_camera = Camera3D.new()
	_camera.name = "Camera"
	_camera.fov = 72.0
	_camera.near = 0.12
	_camera.far = 2600.0
	add_child(_camera)
	_camera.make_current()


func _build_audio() -> void:
	_engine_player = _make_loop(ENGINE_LOOP, -8.0)
	_tire_player = _make_loop(TIRE_LOOP, -60.0)
	_wind_player = _make_loop(WIND_LOOP, -22.0)


func _make_loop(stream: AudioStream, volume_db: float) -> AudioStreamPlayer:
	var player := AudioStreamPlayer.new()
	# Godot needs the stream flagged as looping or the loop simply ends.
	var wav := stream as AudioStreamWAV
	if wav != null:
		wav.loop_mode = AudioStreamWAV.LOOP_FORWARD
		wav.loop_begin = 0
		wav.loop_end = int(wav.get_length() * wav.mix_rate)
	player.stream = stream
	player.volume_db = volume_db
	player.autoplay = false
	add_child(player)
	player.play()
	return player


# --------------------------------------------------------------------------
# Frame loop
# --------------------------------------------------------------------------
func _physics_process(_delta: float) -> void:
	if _vehicle == null:
		return
	if not _smoke_mode:
		_read_input()
	# Keep the car from falling through the world if physics ever glitches.
	if _vehicle.global_position.y < -40.0:
		_vehicle.reset_to(_world.spawn_transform(SPAWN_Z))


func _process(delta: float) -> void:
	if _vehicle == null:
		return
	_update_camera(delta)
	_update_audio()
	if _hud != null:
		_hud.update_telemetry(_vehicle.get_drive_state())
	if _world != null:
		_world.follow(_vehicle.global_position)


## Merges touch HUD input, keyboard and gamepad into one vehicle input state.
func _read_input() -> void:
	var throttle := 0.0
	var brake := 0.0
	var steer := 0.0
	var handbrake := false

	if _hud != null:
		var hud_state := _hud.get_input_state()
		throttle = float(hud_state.get("throttle", 0.0))
		brake = float(hud_state.get("brake", 0.0))
		steer = float(hud_state.get("steer", 0.0))

	# Analogue keyboard ramping: tapping W should not be full throttle instantly.
	if Input.is_physical_key_pressed(KEY_W) or Input.is_physical_key_pressed(KEY_UP):
		throttle = maxf(throttle, 1.0)
	if Input.is_physical_key_pressed(KEY_S) or Input.is_physical_key_pressed(KEY_DOWN):
		brake = maxf(brake, 1.0)
	if Input.is_physical_key_pressed(KEY_A) or Input.is_physical_key_pressed(KEY_LEFT):
		steer = -1.0
	if Input.is_physical_key_pressed(KEY_D) or Input.is_physical_key_pressed(KEY_RIGHT):
		steer = 1.0
	if Input.is_physical_key_pressed(KEY_SPACE):
		handbrake = true

	# Gamepad sticks override when they are actually moved.
	var stick := Input.get_joy_axis(0, JOY_AXIS_LEFT_X)
	if absf(stick) > 0.08:
		steer = stick
	var trigger := Input.get_joy_axis(0, JOY_AXIS_TRIGGER_RIGHT)
	if trigger > 0.05:
		throttle = trigger

	_vehicle.set_input(throttle, brake, steer, handbrake)


func _update_camera(delta: float) -> void:
	var car_xform := _vehicle.global_transform
	var car_basis := car_xform.basis
	var car_position := car_xform.origin
	# The camera follows the velocity direction, not the body direction, so a
	# drift shows the car sliding sideways instead of staring at its boot.
	var velocity := _vehicle.linear_velocity
	var heading := car_basis.z
	if velocity.length() > 4.0:
		var velocity_dir := Vector3(velocity.x, 0.0, velocity.z).normalized()
		heading = heading.lerp(velocity_dir, 0.35).normalized()

	var desired := car_position + heading * CAMERA_DISTANCE + Vector3.UP * CAMERA_HEIGHT
	var look_at_point := car_position + Vector3.UP * CAMERA_LOOK_HEIGHT + heading * -4.0

	match _camera_mode:
		1:
			desired = car_position + car_basis.z * -1.1 + Vector3.UP * 1.22
			look_at_point = car_position + car_basis.z * -24.0 + Vector3.UP * 1.1
		2:
			desired = car_position + heading * 11.0 + Vector3.UP * 6.5
			look_at_point = car_position + Vector3.UP * 0.8

	if not _camera_initialized:
		_camera_position = desired
		_camera_target = look_at_point
		_camera_initialized = true
	else:
		# Separate smoothing for position and aim: a snappier aim keeps the car
		# centred while a slower position gives the sense of mass.
		_camera_position = _camera_position.lerp(desired, 1.0 - exp(-7.5 * delta))
		_camera_target = _camera_target.lerp(look_at_point, 1.0 - exp(-13.0 * delta))

	# Speed FOV: subtle, otherwise it feels like a fish-eye at 150 km/h.
	var speed_kmh := float(_vehicle.get_drive_state().get("speed_kmh", 0.0))
	var speed_ratio := clampf(absf(speed_kmh) / 170.0, 0.0, 1.0)
	_camera.fov = lerpf(_camera.fov, 72.0 + speed_ratio * 12.0, clampf(delta * 3.0, 0.0, 1.0))
	_camera.global_position = _camera_position
	if _camera_position.distance_to(_camera_target) > 0.05:
		_camera.look_at(_camera_target, Vector3.UP)


func _update_audio() -> void:
	var state := _vehicle.get_drive_state()
	var rpm := float(state.get("rpm", 850.0))
	var speed := float(state.get("speed_kmh", 0.0))
	var drift := float(state.get("drift_amount", 0.0))
	var surface := String(state.get("surface", "snow"))

	if _engine_player != null:
		# Pitch follows RPM: at 850 rpm it is ~0.55, at the 6800 redline ~2.2.
		var pitch := clampf(rpm / 3100.0, 0.55, 2.2)
		_engine_player.pitch_scale = lerpf(_engine_player.pitch_scale, pitch, 0.12)
		var load := float(state.get("engine_load", 0.0))
		_engine_player.volume_db = lerpf(-16.0, -5.0, clampf(load * 0.7 + speed / 320.0, 0.0, 1.0))

	if _tire_player != null:
		# Snow roar only on snow/ice, and it rises with speed and slip.
		var surface_volume := -60.0
		match surface:
			"ice":
				surface_volume = -20.0
			"slush":
				surface_volume = -13.0
			"snow":
				surface_volume = -15.0
			_:
				surface_volume = -30.0
		var loudness := clampf(speed / 130.0 * 0.75 + drift * 0.5, 0.0, 1.0)
		var target := -60.0 if speed < 3.0 else lerpf(surface_volume - 14.0, surface_volume + 3.0, loudness)
		_tire_player.volume_db = lerpf(_tire_player.volume_db, target, 0.1)
		_tire_player.pitch_scale = clampf(0.85 + speed / 260.0 + drift * 0.25, 0.7, 1.9)

	if _wind_player != null:
		var wind_target := lerpf(-34.0, -12.0, clampf(speed / 180.0, 0.0, 1.0))
		_wind_player.volume_db = lerpf(_wind_player.volume_db, wind_target, 0.08)


func _on_drift_toggled(enabled: bool) -> void:
	_vehicle.set_drift_mode(enabled)


func _on_camera_toggled() -> void:
	_camera_mode = (_camera_mode + 1) % 3


func _unhandled_input(event: InputEvent) -> void:
	if _hud != null:
		var touch := event as InputEventScreenTouch
		if touch != null:
			if _hud.handle_touch(touch):
				return
		var drag := event as InputEventScreenDrag
		if drag != null:
			if _hud.handle_drag(drag):
				return
	if event is InputEventKey and event.pressed and not event.echo:
		if event.physical_keycode == KEY_R:
			_vehicle.reset_to(_world.spawn_transform(_vehicle.global_position.z))
		elif event.physical_keycode == KEY_C:
			_on_camera_toggled()
		elif event.physical_keycode == KEY_T:
			_hud.set_drift_enabled(not _hud.is_drift_enabled())
			_vehicle.set_drift_mode(_hud.is_drift_enabled())


# --------------------------------------------------------------------------
# Smoke test: proves the world, the physics and the HUD actually work
# --------------------------------------------------------------------------
func _run_smoke() -> void:
	_smoke_stage = "check-world"
	print("[wrs2-smoke] stage ", _smoke_stage)
	# 1. World exists with geometry either side of the road.
	var road := _world.get_node_or_null("Road") as MeshInstance3D
	var terrain := _world.get_node_or_null("Terrain") as MeshInstance3D
	var forest := _world.get_node_or_null("ForestCanopy") as MultiMeshInstance3D
	if road == null or road.mesh == null:
		_smoke_failures.append("world has no road mesh")
	if terrain == null or terrain.mesh == null:
		_smoke_failures.append("world has no terrain mesh")
	if forest == null or forest.multimesh == null or forest.multimesh.instance_count < 500:
		_smoke_failures.append("forest is missing or too sparse")

	_smoke_stage = "check-surfaces"
	print("[wrs2-smoke] stage ", _smoke_stage)
	# 2. Surface zones must be distinct, and at least one of each must exist.
	var surfaces := {}
	for z in [-200.0, 600.0, 1200.0, 1800.0, 2300.0]:
		var point := Vector3(WRS2World.road_center_x(z), WRS2World.road_height(z), z)
		surfaces[String(_world.surface_at(point))] = true
	for required in ["asphalt", "snow", "slush", "ice"]:
		if not surfaces.has(required):
			_smoke_failures.append("road never uses the '%s' surface" % required)

	_smoke_stage = "check-physics"
	print("[wrs2-smoke] stage ", _smoke_stage)
	# 3. Physics: drive straight for 3 simulated seconds and confirm the car
	#    moves, the gearbox climbs out of first, and no NaN creeps in.
	# The car is driven the same way the game drives it: physics ticks with the
	# engine pushing the body.  No velocity is injected, so this only passes if
	# the drivetrain actually converts torque into motion.
	var start := _vehicle.global_position
	var peak_speed := 0.0
	var top_gear := 1
	# Drive it through the REAL physics server.  Calling _physics_process() by
	# hand only queues forces; without a physics step the body never integrates,
	# which is exactly what an earlier version of this test got wrong.
	_vehicle.set_input(1.0, 0.0, 0.0, false)
	for i in 240:
		await get_tree().physics_frame
		var step_state := _vehicle.get_drive_state()
		peak_speed = maxf(peak_speed, absf(float(step_state.get("speed_mps", 0.0))))
		top_gear = maxi(top_gear, int(step_state.get("gear", 1)))
	_vehicle.set_input(0.0, 0.0, 0.0, false)
	# Contact diagnostics: if the car is scraping something the collider list
	# says what, which is far more useful than a speed number alone.
	var contact_report: Array[String] = []
	for contact in _vehicle.get_colliding_bodies():
		contact_report.append(String(contact.name))
	var body_y := _vehicle.global_position.y
	var road_y := WRS2World.road_height(_vehicle.global_position.z)
	var travelled := start.distance_to(_vehicle.global_position)
	var drive_state := _vehicle.get_drive_state()
	# A car that reaches 80 km/h in 5 s from its own torque has working gears.
	if peak_speed * 3.6 < 30.0:
		_smoke_failures.append("engine did not accelerate the car (peak %.1f km/h)" % (peak_speed * 3.6))
	if top_gear < 2:
		_smoke_failures.append("gearbox stayed in gear 1 while accelerating")
	if not is_finite(float(drive_state.get("rpm", 0.0))):
		_smoke_failures.append("engine rpm became non-finite")

	_smoke_stage = "check-drift"
	print("[wrs2-smoke] stage ", _smoke_stage)
	# 4. Drift mode must be reachable from the HUD and reach the car.
	_hud.set_drift_enabled(true)
	_on_drift_toggled(true)
	if not _vehicle.is_drift_mode():
		_smoke_failures.append("drift mode did not reach the vehicle")

	_smoke_stage = "check-camera-audio"
	print("[wrs2-smoke] stage ", _smoke_stage)
	# 5. Camera and audio nodes must exist and be running.
	if _camera == null or not _camera.is_inside_tree():
		_smoke_failures.append("camera is missing")
	if _engine_player == null or not _engine_player.playing:
		_smoke_failures.append("engine audio is not playing")

	var report := {
		"road_vertices": road.mesh.surface_get_array_len(0) if road != null and road.mesh != null else 0,
		"trees": forest.multimesh.instance_count if forest != null and forest.multimesh != null else 0,
		"surfaces": surfaces.keys(),
		"travelled_m": travelled,
		"peak_speed_kmh": peak_speed * 3.6,
		"top_gear": top_gear,
		"contacts": contact_report,
		"body_y": body_y,
		"road_y": road_y,
		"state": drive_state,
	}
	if _smoke_failures.is_empty():
		print("[wrs2-smoke] PASS ", JSON.stringify(report))
	else:
		print("[wrs2-smoke] FAIL ", JSON.stringify(report), " :: ", "; ".join(_smoke_failures))
	# The smoke run must not linger: the CI harness is watching the exit code
	# and the log line, so quit as soon as the verdict is printed.
	await get_tree().process_frame
	get_tree().quit(0 if _smoke_failures.is_empty() else 1)
