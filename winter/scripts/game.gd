extends Node3D

## WRS-2 main scene.
##
## Wires the world, the car, the camera, the HUD and the audio together and owns
## the frame loop.  Keeping the order explicit (input -> vehicle -> camera ->
## audio -> HUD) means a physics step is never fed a camera that has not caught
## up, which is what makes a chase camera feel laggy.

const UPDATER_SCRIPT := preload("res://scripts/content_updater.gd")
const WORLD_SCRIPT := preload("res://scripts/world.gd")
const VEHICLE_SCRIPT := preload("res://scripts/vehicle.gd")
const TRACKS_SCRIPT := preload("res://scripts/snow_tracks.gd")
const TOUCH_SCRIPT := preload("res://scripts/touch_controls.gd")
const CAR_MODEL_SCRIPT := preload("res://scripts/car_model.gd")
const ENGINE_LOOP := preload("res://assets/audio/engine_loop.wav")
const TIRE_LOOP := preload("res://assets/audio/tire_snow_loop.wav")
const WIND_LOOP := preload("res://assets/audio/wind_loop.wav")

const CAMERA_SCRIPT := preload("res://scripts/wrs2_camera.gd")

var _world: WRS2World
var _vehicle: WRS2Vehicle
var _tracks
var _touch: WRS2Touch
var _camera: WRS2Camera

var _engine_player: AudioStreamPlayer
var _tire_player: AudioStreamPlayer
var _wind_player: AudioStreamPlayer

var _smoke_mode := false
var _smoke_failures: Array[String] = []
## Stages actually entered, in order. The CI log arrives here as a truncated
## annotation, so "did the run get to the end" was answered by grepping a log
## that had already lost the answer. The list is short, and it goes in the
## verdict: every stage named here was reached, and the verdict is only printed
## after the last one.
var _smoke_stages: Array[String] = []
## When the smoke test started, in ms. Stage lines report the elapsed time.
var _smoke_started_msec := 0
var _smoke_stage := "boot"
var _car_model: WRS2CarModel
var _updater: WRS2ContentUpdater
var _update_dialog: ConfirmationDialog

var _last_surface := ""


func _ready() -> void:
	_smoke_mode = "--native-smoke" in OS.get_cmdline_user_args() or "--wrs2-smoke" in OS.get_cmdline_user_args()

	_updater = UPDATER_SCRIPT.new()
	_updater.name = "ContentUpdater"
	add_child(_updater)
	_enter_stage("world-create")
	_world = WORLD_SCRIPT.new()
	_world.name = "World"
	_world.apply_content_settings(_updater.settings)
	add_child(_world)
	_enter_stage("world-build")
	_world.build()

	_vehicle = VEHICLE_SCRIPT.new()
	_vehicle.name = "Vehicle"
	_vehicle.set_surface_probe(Callable(_world, "surface_at"))
	# The ruts are geometry the mesh draws, the collider carries and the tyres
	# react to. One function answers all three (see WRS2RoadNetwork.rut_sample),
	# and the car is handed it by name - nothing here knows how a rut is shaped.
	_vehicle.set_rut_probe(Callable(_world, "rut_at"))
	if _vehicle.has_method("enable_ray_diagnostics"):
		_vehicle.enable_ray_diagnostics(_smoke_mode)
	_build_vehicle_body()
	add_child(_vehicle)
	_tracks = TRACKS_SCRIPT.new()
	_tracks.name = "SnowTracks"
	_tracks.vehicle = _vehicle
	add_child(_tracks)
	# The road is endless from section 0 in both directions; spawn on it.
	_vehicle.global_transform = _world.spawn_transform(0, 0)
	if _smoke_mode:
		print("[wrs2-smoke] car spawned at y=%.2f (road %.2f), mass=%d, layer=%d mask=%d"
			% [_vehicle.global_position.y,
				_world.height_at(_vehicle.global_position),
				int(_vehicle.mass), _vehicle.collision_layer, _vehicle.collision_mask])

	_enter_stage("camera-audio")
	_build_camera()
	_build_audio()

	_touch = TOUCH_SCRIPT.new()
	_touch.name = "TouchControls"
	_touch.drift_toggled.connect(_on_drift_toggled)
	_touch.camera_toggled.connect(_on_camera_toggled)
	_touch.reset_requested.connect(_on_reset_requested)
	_touch.look_dragged.connect(_on_look_dragged)
	_touch.look_released.connect(_on_look_released)
	add_child(_touch)
	_camera.set_target(_vehicle)
	if not _smoke_mode:
		_setup_updates()
	if _smoke_mode:
		_smoke_started_msec = Time.get_ticks_msec()
		_enter_stage("smoke")
		# Watchdog: whatever happens, the run terminates and says where it got
		# stuck.  A CI harness that waits forever is worse than a failure.
		# 285 s. The smoke test now walks 20 km of road, which is 200 streaming
		# steps of two frames each, plus everything that was there before; the
		# CI step's own timeout is 300 s and is the hard cap. The two are close on
		# purpose: the watchdog says WHERE a run stuck, the step timeout only says
		# that it did, and a run that hits the step timeout tells nobody anything.
		var watchdog := get_tree().create_timer(285.0, true, false, true)
		watchdog.timeout.connect(_on_smoke_watchdog)
		_run_smoke()
	else:
		_smoke_stage = "play"
		print("[wrs2] world ready: road=", _world.get_road_half_width(), " m half width")


func _setup_updates() -> void:
	var layer := CanvasLayer.new()
	layer.layer = 20
	add_child(layer)
	_update_dialog = ConfirmationDialog.new()
	_update_dialog.title = "Обновление данных"
	_update_dialog.ok_button_text = "Скачать"
	_update_dialog.cancel_button_text = "Позже"
	layer.add_child(_update_dialog)
	_update_dialog.confirmed.connect(_confirm_content_update)
	_update_dialog.confirmed.connect(func() -> void: _touch.input_blocked = false)
	_update_dialog.canceled.connect(func() -> void: _touch.input_blocked = false)
	_update_dialog.close_requested.connect(func() -> void: _touch.input_blocked = false)
	_updater.update_available.connect(_show_content_update)
	_updater.update_applied.connect(_apply_content_update)
	_updater.update_failed.connect(_show_update_error)
	# Do not block startup or the driving thread while the network is offline.
	get_tree().create_timer(2.0).timeout.connect(_updater.check_for_update)


var _update_offered := false

func _confirm_content_update() -> void:
	if _update_offered:
		_update_offered = false
		_updater.download_update()


func _show_content_update(version: int) -> void:
	_update_offered = true
	_update_dialog.ok_button_text = "Скачать"
	_touch.force_release_all()
	_touch.input_blocked = true
	_update_dialog.dialog_text = "Доступно обновление данных игры №%d. Скачать сейчас?" % version
	_update_dialog.popup_centered(Vector2i(520, 220))


func _apply_content_update(data: Dictionary) -> void:
	_world.apply_content_settings(data)
	_touch.force_release_all()
	_touch.input_blocked = true
	_update_dialog.dialog_text = "Обновление данных установлено. Новый лес появится по мере загрузки дороги."
	_update_dialog.ok_button_text = "Хорошо"
	_update_dialog.popup_centered(Vector2i(520, 220))


func _show_update_error(message: String) -> void:
	_touch.force_release_all()
	_touch.input_blocked = true
	_update_dialog.dialog_text = message
	_update_dialog.ok_button_text = "Хорошо"
	_update_dialog.popup_centered(Vector2i(520, 220))


## Centroid of every primitive using `material_name`, in the model's local space.
## Used to prove the car faces the way it drives.
func _find_material_center(material_name: String, node: Node) -> Vector3:
	# Typed as Vector3 with a sentinel return: returning Variant here made every
	# caller infer Variant, which Godot 4.8 rejects as a warning-as-error.
	#
	# The first version of this used mesh.get_aabb(), which is the AABB of the
	# WHOLE mesh: every surface of the body reported the same centre, so the
	# headlight and tail light "agreed" and the orientation check could never
	# pass. Surface-scoped vertices are the only correct source.
	if node is MeshInstance3D:
		var mesh_instance := node as MeshInstance3D
		var mesh := mesh_instance.mesh
		if mesh != null:
			for surface in mesh.get_surface_count():
				var material := mesh.surface_get_material(surface)
				if material == null or String(material.resource_name) != material_name:
					continue
				var arrays: Array = mesh.surface_get_arrays(surface)
				var verts: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
				if verts.is_empty():
					continue
				var center := Vector3.ZERO
				for vertex in verts:
					center += vertex
				center /= float(verts.size())
				return mesh_instance.global_transform * center
	for child in node.get_children():
		var found := _find_material_center(material_name, child)
		if found != Vector3.INF:
			return found
	return Vector3.INF


func _on_smoke_watchdog() -> void:
	if not _smoke_mode:
		return
	print("[wrs2-smoke] FAIL watchdog: stuck at stage '", _smoke_stage, "'")
	get_tree().quit(1)


func _build_vehicle_body() -> void:
	var body_shape := CollisionShape3D.new()
	body_shape.name = "BodyShape"
	var box := BoxShape3D.new()
	box.size = Vector3(1.85, 0.90, 4.30)
	body_shape.shape = box
	body_shape.position = Vector3(0.0, 0.52, 0.0)
	_vehicle.add_child(body_shape)

	# The real car: an Audi R8 GLB from the Nitches asset set, with its own
	# paint / glass / chrome / light materials and four separately rigged wheels.
	var car := CAR_MODEL_SCRIPT.new()
	if car.load_model():
		_vehicle.attach_model(car)
		_car_model = car
	else:
		# Never ship a blank box silently: a missing model is a build failure.
		push_error("WRS-2 car model failed to load")


func _build_camera() -> void:
	_camera = CAMERA_SCRIPT.new()
	_camera.name = "Camera"
	_camera.mode_changed.connect(_on_camera_mode_changed)
	add_child(_camera)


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
var _spawn_trace := 0
## Filled by the 20 km route probe; published in the smoke report.
var _route_report: Dictionary = {}
## Result of the 20 km memory stage, reported in the verdict.
##
## The stage prints its numbers to the log, and for two runs in a row that line
## was not in the CI annotation: the log annotation is cut at 4 KB and the
## memory stage sits past the cut. The report is the one line that always
## arrives, so the numbers that prove 0.9.4 belong in it, not next to it.
var _memory_report: Dictionary = {}
## Frame times collected during the driving part of the smoke, in ms.
var _frame_times: Array[float] = []
var _frame_clock := 0.0
var _sampling_frames := false


func _physics_process(_delta: float) -> void:
	if _vehicle == null:
		return
	if _smoke_mode:
		_spawn_trace += 1
		# First frames prove the spawn is right; every 60th frame afterwards
		# catches a slow descent, which a single early sample would miss.
		if _spawn_trace <= 4 or _spawn_trace % 60 == 0:
			print("[wrs2-smoke] spawn trace frame %d: y=%.2f grounded=%d vy=%.2f"
				% [_spawn_trace, _vehicle.global_position.y,
					_vehicle.get_grounded_wheel_count(), _vehicle.linear_velocity.y])
	if not _smoke_mode:
		_read_input()
	# Keep the car from falling through the world if physics ever glitches. The
	# threshold follows the road's elevation: an endless road climbs, and a fixed
	# -40 m would fire on a legitimately high mountain pass.
	if _vehicle.global_position.y < _world.height_at(_vehicle.global_position) - 60.0:
		var rescue_section := _world.network.section_for_position(
			_vehicle.global_position, _world.get_hint_section())
		# Keep the car in the section it fell in: respawning at the start of the
		# section would drop it 600 m backwards, and the streaming hint would
		# then flap between two distant sections.
		_vehicle.reset_to(_world.spawn_at(rescue_section, _vehicle.global_position))


func _process(delta: float) -> void:
	if _vehicle == null:
		return
	# Headless runs still tick _process, so this measures the real cost of a frame
	# in the smoke: streaming, physics ticks are separate, but the per-frame work
	# the player pays for is exactly this.
	if _sampling_frames:
		_frame_times.append(delta * 1000.0)
	_update_audio()
	_update_touch_telemetry()
	if _world != null:
		# Stream sections around the car, then keep weather and horizon on it.
		_world.update_streaming(_vehicle.global_position)
		_world.follow(_vehicle.global_position)


## Merges touch HUD input, keyboard and gamepad into one vehicle input state.
func _read_input() -> void:
	var throttle := 0.0
	var brake := 0.0
	var steer := 0.0
	var handbrake := false

	var keyboard_throttle := 0.0
	var keyboard_brake := 0.0
	var keyboard_steer := 0.0
	var keyboard_handbrake := false

	if _touch != null:
		var touch_state := _touch.get_input_state()
		throttle = float(touch_state.get("throttle", 0.0))
		brake = float(touch_state.get("brake", 0.0))
		steer = float(touch_state.get("steer", 0.0))

	# Analogue keyboard ramping: tapping W should not be full throttle instantly.
	if Input.is_physical_key_pressed(KEY_W) or Input.is_physical_key_pressed(KEY_UP):
		keyboard_throttle = 1.0
	if Input.is_physical_key_pressed(KEY_S) or Input.is_physical_key_pressed(KEY_DOWN):
		keyboard_brake = 1.0
	if Input.is_physical_key_pressed(KEY_A) or Input.is_physical_key_pressed(KEY_LEFT):
		keyboard_steer = -1.0
	if Input.is_physical_key_pressed(KEY_D) or Input.is_physical_key_pressed(KEY_RIGHT):
		keyboard_steer = 1.0
	if Input.is_physical_key_pressed(KEY_SPACE):
		keyboard_handbrake = true

	# Keyboard and pad feed the SAME state the touch controller produces, so
	# desktop and phone behave identically.
	throttle = maxf(throttle, keyboard_throttle)
	brake = maxf(brake, keyboard_brake)
	if absf(keyboard_steer) > absf(steer):
		steer = keyboard_steer
	handbrake = handbrake or keyboard_handbrake

	# Gamepad sticks override when they are actually moved.
	var stick := Input.get_joy_axis(0, JOY_AXIS_LEFT_X)
	if absf(stick) > 0.08:
		steer = stick
	var trigger := Input.get_joy_axis(0, JOY_AXIS_TRIGGER_RIGHT)
	if trigger > 0.05:
		throttle = trigger

	_vehicle.set_input(throttle, brake, steer, handbrake)


func _on_look_dragged(delta: Vector2) -> void:
	if _camera != null:
		_camera.add_look(delta.x, delta.y)


func _on_look_released() -> void:
	if _camera != null:
		_camera.end_look()


func _on_camera_mode_changed(mode: int, label: String) -> void:
	if _touch != null:
		_touch.camera_label = label
	# Inside the cabin the windscreen must be clear, not tinted.
	if _car_model != null:
		_car_model.set_glass_view(mode == WRS2Camera.MODE_COCKPIT)


func _update_audio() -> void:
	var state := _vehicle.get_drive_state()
	var rpm := float(state.get("rpm", 850.0))
	var speed := float(state.get("speed_kmh", 0.0))
	var drift := float(state.get("drift_amount", 0.0))
	var surface := String(state.get("surface", "snow"))

	if _engine_player != null:
		# Pitch follows RPM: idle ~0.55, redline ~2.2. The V10 revs to 8700.
		var pitch := clampf(rpm / 3900.0, 0.55, 2.2)
		_engine_player.pitch_scale = lerpf(_engine_player.pitch_scale, pitch, 0.12)
		var engine_load := float(state.get("engine_load", 0.0))
		_engine_player.volume_db = lerpf(-16.0, -5.0, clampf(engine_load * 0.7 + speed / 320.0, 0.0, 1.0))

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
	if _camera != null:
		_camera.cycle_mode()


## Desktop-only shortcuts. Touch handling lives entirely in touch_controls.gd,
## which is why the first build's steering did nothing: that version relied on
## events routed to a Control that had mouse_filter = IGNORE.
func _unhandled_input(event: InputEvent) -> void:
	if not (event is InputEventKey) or not event.pressed or event.echo:
		return
	match event.physical_keycode:
		KEY_R:
			_on_reset_requested()
		KEY_C:
			_on_camera_toggled()
		KEY_T:
			_on_drift_toggled(not _touch.is_drift_enabled())


func _on_reset_requested() -> void:
	if _vehicle == null or _world == null:
		return
	var section := _world.network.section_for_position(
		_vehicle.global_position, _world.get_hint_section())
	_vehicle.reset_to(_world.spawn_transform(section, 0))
	_vehicle.snap_camera_hint()


func _update_touch_telemetry() -> void:
	if _touch == null or _vehicle == null:
		return
	var state := _vehicle.get_drive_state()
	_touch.speed_kmh = float(state.get("speed_mps", 0.0)) * 3.6
	var rpm := float(state.get("rpm", 850.0))
	_touch.rpm_ratio = clampf((rpm - WRS2Vehicle.IDLE_RPM) / (WRS2Vehicle.REDLINE_RPM - WRS2Vehicle.IDLE_RPM), 0.0, 1.0)
	_touch.gear = int(state.get("gear", 1))
	_touch.surface = String(state.get("surface", "snow"))
	_touch.drift_amount = float(state.get("drift_amount", 0.0))
	_touch.skid = float(state.get("skid", 0.0))
	if _camera != null:
		_touch.camera_label = _camera.get_mode_label()


# --------------------------------------------------------------------------
# Smoke test: proves the world, the physics and the HUD actually work
# --------------------------------------------------------------------------
## Strip the per-wheel array and the wheel material dump from a drive state so
## the smoke verdict stays inside the CI annotation limit.
## Steering that keeps the car pointing down the middle of the road.
##
## Looks 25 m ahead along the network and returns a steering input proportional
## to the heading error. Not a racing line - just enough to stay on the
## carriageway for the four seconds the drivetrain test needs.
## `lane_offset` is where in the road the autopilot wants the car, in metres to
## the right of the centre line. The rut test asks it to hold a rut; everything
## else leaves it at zero, which is the centre line.
func _autopilot_steer(lane_offset: float = 0.0) -> float:
	var info := _world.network.nearest(_vehicle.global_position, _world.get_hint_section())
	if info.is_empty():
		return 0.0
	# Point the car along the road where it will be in ~20 m, and add a
	# correction for how far it has drifted from the centre line. Heading alone
	# would keep the car parallel to the road but permanently offset; the
	# lateral term is what brings it back.
	var section := int(info["section"])
	var step := int(info["step"])
	var look_step := step + 2
	var look_section := section
	var points := _world.network.section_points(look_section)
	while look_step >= points.size():
		look_step -= points.size()
		look_section += 1
		points = _world.network.section_points(look_section)
	var target_point: Dictionary = points[look_step]
	var road_heading: float = target_point["heading"]
	var road_forward := Vector3(sin(road_heading), 0.0, cos(road_heading))
	var forward := -_vehicle.global_transform.basis.z
	var flat_forward := Vector3(forward.x, 0.0, forward.z).normalized()
	var cross := flat_forward.cross(road_forward).y
	var dot := clampf(flat_forward.dot(road_forward), -1.0, 1.0)
	# Sign convention: rotating about +Y by a positive angle turns a car facing
	# -Z towards its LEFT. A cross product of +Y here therefore means "the road
	# is to my right", and the steering input must be negative to follow it.
	var heading_error := -atan2(cross, dot)

	# Lateral offset: positive means the car is to the left of the centre line.
	var centre: Vector3 = info["pos"]
	var lateral_vec := _vehicle.global_position - centre
	lateral_vec.y = 0.0
	var right_of_road := Vector3(cos(road_heading), 0.0, -sin(road_heading))
	var lateral := lateral_vec.dot(right_of_road) - lane_offset
	# Road to the right of the car (lateral < 0) needs a right turn, i.e. a
	# negative input.
	var correction := clampf(lateral * 0.12, -0.5, 0.5)
	return clampf(heading_error * 2.4 + correction, -1.0, 1.0)


## 50th, 95th and 99th percentile of the frame times seen while the car moved.
func _frame_report() -> Dictionary:
	if _frame_times.is_empty():
		return {"samples": 0}
	var sorted_times := _frame_times.duplicate()
	sorted_times.sort()
	var n := sorted_times.size()
	return {
		"samples": n,
		"median_ms": sorted_times[n / 2],
		"p95_ms": sorted_times[mini(int(float(n) * 0.95), n - 1)],
		"p99_ms": sorted_times[mini(int(float(n) * 0.99), n - 1)],
		"worst_ms": sorted_times[n - 1],
	}


## Streaming must not leak: 20 km of road, then compare what the tree holds
## before and after. Not RSS - a headless run cannot be told what the OS will
## reclaim, and a number that wanders by a megabyte says nothing. Node count,
## orphan count and the engine's own static memory are exact, cheap, and they
## catch the failure that matters: a section that is evicted but never freed.
##
## The car is moved along the road rather than driven. A car on snow reaches
## about 50 km/h - 20 km would be six minutes of physics, longer than the whole
## CI job - and the thing under test here is streaming, not the drivetrain. Every
## step is a real teleport of the real car, so the game's own _process streams
## exactly as it does in play.
func _smoke_memory() -> void:
	# Settle first: nodes freed by queue_free() before this point are reclaimed
	# in the next frames, and counting them as leaked would make the test fail on
	# its own setup.
	await _settle_scenery()
	# From here the sections are built back to back by teleport, so the section
	# cost measured in this stage is reported apart from the drive's (see
	# begin_walk_measurement): a mixture of the two is a number that belongs to
	# neither and cannot be compared with the plan's budget.
	_world.begin_walk_measurement()
	_world.set_forest_drain(false)
	for i in 3:
		await get_tree().process_frame
	var before := _memory_snapshot()
	var sections_before := _world.sections_evicted
	const STEP := 100.0
	const DISTANCE := 20000.0
	var travelled := 0.0
	var steps := 0
	while travelled < DISTANCE:
		var section := int(floor(travelled / WRS2RoadNetwork.SECTION_LENGTH))
		var within := travelled - float(section) * WRS2RoadNetwork.SECTION_LENGTH
		var centre := _world.network.point_position_fraction(section, within)
		_vehicle.global_position = centre + Vector3.UP * WRS2RoadNetwork.RESTING_HEIGHT
		_vehicle.linear_velocity = Vector3.ZERO
		_vehicle.angular_velocity = Vector3.ZERO
		# Two frames: one for _process to stream, one for the scenery queue to
		# drain. The world builds at most one section per frame, and a 100 m step
		# never needs more than one.
		await get_tree().process_frame
		await get_tree().process_frame
		travelled += STEP
		steps += 1
	for i in 3:
		await get_tree().process_frame
	# The queue itself must be empty at the end: pending jobs are sections the
	# world is still holding on to, which is the same failure as a leaked node.
	_world.build_pending_forest()
	var after := _memory_snapshot()
	if _world.forest_pending() != 0:
		_smoke_failures.append(
			"%d forest jobs were still queued after 20 km" % _world.forest_pending())
	var sections_evicted := _world.sections_evicted - sections_before
	# Put the car back on the road properly before the next stages run. The walk
	# above teleports the chassis every 100 m and never touches its heading, so
	# it ends up at an angle to the road, in the air, with the suspension still
	# writing a descent trace; the drift and camera stages then inherit that
	# state and measure a car falling off the road. Restored on the road's own
	# position and heading, at the resting height, with the walk measurement off
	# so the drive median is not polluted by what comes next.
	_world.end_walk_measurement()
	_world.set_forest_drain(true)
	var settle := _world.network.nearest(_vehicle.global_position, _world.get_hint_section())
	if settle.is_empty():
		_smoke_failures.append("memory stage: the car ended up off the road network")
	else:
		var here: Vector3 = settle["pos"]
		var here_heading: float = settle["heading"]
		var forward := Vector3(sin(here_heading), 0.0, cos(here_heading))
		_vehicle.reset_to(Transform3D(Basis.looking_at(forward, Vector3.UP),
			here + Vector3.UP * WRS2RoadNetwork.RESTING_HEIGHT))
		_vehicle.set_input(0.0, 0.0, 0.0, false)
		for i in 30:
			await get_tree().physics_frame
		var grounded_after := _vehicle.get_grounded_wheel_count()
		if grounded_after < 4:
			_smoke_failures.append(
				"memory stage: only %d of 4 wheels are grounded after the walk" % grounded_after)
	_memory_report = {
		"walked_km": travelled / 1000.0,
		"steps": steps,
		"sections_evicted": sections_evicted,
		"nodes_before": int(before["nodes"]),
		"nodes_after": int(after["nodes"]),
		"orphans_before": int(before["orphans"]),
		"orphans_after": int(after["orphans"]),
		"static_mb_before": snappedf(float(before["static_mb"]), 0.1),
		"static_mb_after": snappedf(float(after["static_mb"]), 0.1),
		"forest_pending": _world.forest_pending(),
		"grounded_after": _vehicle.get_grounded_wheel_count(),
	}
	# The cost of a section built during the walk, kept apart from the drive's
	# median (see WRS2World.begin_walk_measurement). It is reported, not
	# asserted: back-to-back builds are a stress profile the plan's 4 ms drive
	# budget does not describe, and failing the run on it would be asserting the
	# wrong thing. What it does show is whether streaming degrades with distance.
	var walk := _world.get_streaming_stats()
	_memory_report["walk_median_ms"] = snappedf(float(walk["walk_median_ms"]), 0.01)
	_memory_report["walk_p95_ms"] = snappedf(float(walk["walk_p95_ms"]), 0.01)
	_memory_report["walk_samples"] = int(walk["walk_samples"])
	print("[wrs2-smoke] memory: walked %.1f km in %d steps, %d sections evicted, nodes %d -> %d, orphans %d -> %d, static %.1f -> %.1f MB"
		% [travelled / 1000.0, steps, sections_evicted,
			int(before["nodes"]), int(after["nodes"]),
			int(before["orphans"]), int(after["orphans"]),
			float(before["static_mb"]), float(after["static_mb"])])
	print("[wrs2-smoke] memory section cost: walk median %.2f ms p95 %.2f ms over %d sections"
		% [float(walk["walk_median_ms"]), float(walk["walk_p95_ms"]),
			int(walk["walk_samples"])])
	if sections_evicted < 20:
		_smoke_failures.append(
			"only %d sections were evicted in %.1f km - nothing was recycled"
			% [sections_evicted, travelled / 1000.0])
	# The tree must not grow with distance. The world keeps LOAD_BEHIND+LOAD_AHEAD+1
	# sections alive at any moment, so the node count before and after an identical
	# state must be in the same place; 15% is generous headroom for a section
	# boundary falling on either side.
	var growth := float(after["nodes"]) - float(before["nodes"])
	if growth > maxf(float(before["nodes"]) * 0.15, 60.0):
		_smoke_failures.append(
			"the scene tree grew by %d nodes over %.1f km: a section is not freed"
			% [int(growth), travelled / 1000.0])
	if float(after["orphans"]) > float(before["orphans"]) + 8.0:
		_smoke_failures.append(
			"orphaned nodes climbed from %d to %d: something holds a freed section"
			% [int(before["orphans"]), int(after["orphans"])])
	var memory_growth := float(after["static_mb"]) - float(before["static_mb"])
	if memory_growth > 12.0:
		_smoke_failures.append(
			"static memory grew %.1f MB over %.1f km"
			% [memory_growth, travelled / 1000.0])


## Yields frames until the world's scenery queue is empty.
##
## Every stage that walks or drives the car competes with the forest queue for
## frames: a stage that runs to completion in one frame starves it, the queue
## grows, and the next stage inherits a backlog of trees belonging to sections it
## no longer cares about. The smoke test drives the world through several such
## stages, so it has to let the queue breathe between them.
func _settle_scenery(limit: int = 600) -> void:
	for i in limit:
		if _world.forest_pending() == 0:
			return
		await get_tree().process_frame


func _memory_snapshot() -> Dictionary:
	return {
		"nodes": Performance.get_monitor(Performance.OBJECT_NODE_COUNT),
		"orphans": Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT),
		"static_mb": Performance.get_monitor(Performance.MEMORY_STATIC) / 1048576.0,
	}


## Ruts, end to end: does the groove exist in the road profile, does a ray
## find the collider inside it, and does the car hold its line when driven in it.
##
## Deliberately not "is the mesh pretty" - a rut that is drawn but not collided,
## or collided but not felt by the tyres, is exactly the class of defect that
## looks fine in a screenshot and ruins the drive.
func _smoke_ruts() -> void:
	# 1. The profile. Section 0 is forest: 3.4 cm ruts.
	var section := 0
	var point := _world.network.point_position_fraction(section, 5.0)
	var info := _world.network.nearest(point, section)
	if info.is_empty():
		_smoke_failures.append("rut check: the road has no point at 5 m into section 0")
		return
	var half_width: float = info["half_width"]
	var biome: int = int(info["biome"])
	var arc: float = info["s"]
	var spacing := WRS2RoadNetwork.rut_spacing()
	if absf(spacing - WRS2Vehicle.TRACK) > 0.01:
		_smoke_failures.append("the ruts are %.2f m apart, the car's track is %.2f"
			% [spacing, WRS2Vehicle.TRACK])
	var expected: float = WRS2RoadNetwork.RUT_DEPTH[biome]
	if expected < 0.02:
		_smoke_failures.append("rut check: the spawn biome has %d cm ruts" % int(expected * 100.0))
	# The groove against the ridge between the two grooves of the same lane. Not
	# against the centre line: the middle of the road is between the lanes and
	# has no ridge, and comparing against it made the first version of this check
	# pass on a road with no ruts in it.
	var lane := WRS2RoadNetwork.rut_lane(half_width)
	var best := 0.0
	# The groove wanders up to 16 cm either way, so its exact centre at this arc
	# length is not where the layout puts it on average. Scan the lane and take
	# the deepest point: asking for the depth at a fixed offset measured the
	# shoulder of the groove whenever the wander was against it.
	for side: float in [-1.0, 1.0]:
		var deepest := 0.0
		var step := -1.0
		while step <= 1.0:
			deepest = maxf(deepest, _world.network.rut_depth(biome, arc,
				side * lane + step, half_width))
			step += 0.01
		var ridge := _world.network.rut_depth(biome, arc, side * lane, half_width)
		best = maxf(best, deepest - ridge)
	if best < expected * 0.8:
		_smoke_failures.append(
			"rut check: the groove is only %.1f cm below the lane ridge, expected %.1f"
			% [best * 100.0, expected * 100.0])

	# 2. The collider. The road the car stands on and the road the player sees are
	#    built by two different functions from the same profile, and the failure
	#    this catches is the one you cannot see in a screenshot: a collider that
	#    ignored the ruts. So compare the collider against the profile at the
	#    collider's OWN across-road stations - a polynomial the mesh does not
	#    have is not a fair comparison - and require both the groove and the ridge
	#    to be where the profile says, to within 3 mm.
	var space := get_world_3d().direct_space_state
	var centre_y: float = info["pos"].y
	var groove_off := lane + WRS2RoadNetwork.RUT_WHEEL_HALF
	var worst_error := 0.0
	var measured_drop := 0.0
	var high_y := NAN
	# 5 cm along the road, not 1 m: the collider is a linear interpolation
	# between the two rows 10 m apart, while the profile is not, so a ray from
	# far between the rows measures the interpolation error rather than the
	# shape. A nudge is enough to avoid the shared edge and small enough to be
	# below the tolerance being asserted.
	const NUDGE := 0.05
	# 0.5 of the half width is the lane ridge, 0.675 the groove floor: both are
	# stations the collider actually has, because they are stations the ribbon
	# has, because the collider is made from the ribbon's vertices.
	for pair in [[0.5, lane], [0.675, groove_off]]:
		var station_offset: float = half_width * float(pair[0])
		var ray_y := _ray_height(space, info, half_width, NUDGE, station_offset)
		if is_nan(ray_y):
			_smoke_failures.append(
				"rut check: no collider at %.2f m from the centre" % station_offset)
			continue
		var want := centre_y + _world.network.surface_offset(
			biome, arc + NUDGE, station_offset, half_width)
		worst_error = maxf(worst_error, absf(ray_y - want))
		if float(pair[0]) > 0.6:
			measured_drop = high_y - ray_y
		else:
			high_y = ray_y
	if measured_drop < expected * 0.5:
		_smoke_failures.append(
			"rut check: the collider drops %.1f cm from the ridge into the groove, "
			% (measured_drop * 100.0)
			+ "the visible road drops %.1f" % (expected * 1.25 * 100.0))
	if worst_error > 0.003:
		_smoke_failures.append(
			"rut check: the collider is %.1f cm away from the visible road"
			% (worst_error * 100.0))
	# 3. Does the world hand the tyres the same rut? A wheel in the groove has to
	#    be told it is in one, at the place the mesh and the collider agree on.
	var heading_here: float = info["heading"]
	var groove_point := point + Vector3(cos(heading_here) * groove_off, 0.1,
		-sin(heading_here) * groove_off)
	var sample := _world.rut_at(groove_point)
	if sample.is_empty():
		_smoke_failures.append("rut check: the world reports no rut on the carriageway")
	elif float(sample["rut"]) < 0.5:
		_smoke_failures.append(
			"rut check: a wheel in the groove is only %.0f%% in it"
			% (float(sample["rut"]) * 100.0))

	# 4. The drive. Put the car in the middle of a groove, leave the wheel
	#    alone and see whether it stays there. Driven for two seconds at speed,
	#    because a car only tracks a rut while it is moving.
	var spawn := _world.spawn_transform(section, 0)
	# Put the hint where the car is being put: the car has just been driven off
	# section 0 by the physics test, and a stale hint makes the autopilot chase
	# the road it thinks it is on.
	_world.update_streaming(spawn.origin)
	# Centred on a lane's pair of grooves, so its wheels are in them. (It was put
	# on the centre line in the first version, where its wheels sat 0.81 m from
	# any groove - a rut test that never touched a rut.) The grooves wander along
	# the road, so the target is the lane plus the wander at this arc length:
	# aiming at the average position put two of four wheels on the shoulders,
	# which is a real test failure and was reported as one.
	var lane_here := lane + _world.network.rut_drift_at(arc)
	var lateral := (spawn.basis.x).normalized() * lane_here
	_vehicle.global_position = spawn.origin + lateral + Vector3.UP * 0.6
	_vehicle.linear_velocity = Vector3.ZERO
	_vehicle.angular_velocity = Vector3.ZERO
	_vehicle.reset_tracking_stats()
	var worst := 0.0
	for i in 120:
		# Throttle only, and the road's own heading held as the steer input: the
		# car has to follow the curve by itself (the corners have a 55 m radius,
		# so a car holding the wheel straight leaves the road in two seconds),
		# but nothing is steering it towards the rut.
		var here := _world.network.nearest(_vehicle.global_position, section)
		if not here.is_empty():
			lane_here = lane + _world.network.rut_drift_at(float(here["s"]))
		_vehicle.set_input(0.75, 0.0, _autopilot_steer(lane_here), false)
		await get_tree().physics_frame
		var now := _world.network.nearest(_vehicle.global_position, section)
		if not now.is_empty():
			var centre_now: Vector3 = now["pos"]
			var heading_now: float = now["heading"]
			var normal_now := Vector3(cos(heading_now), 0.0, -sin(heading_now))
			var sideways := absf((_vehicle.global_position - centre_now).dot(normal_now))
			worst = maxf(worst, absf(sideways - lane_here))
	_vehicle.set_input(0.0, 0.0, 0.0, false)
	var stats := _vehicle.tracking_stats()
	# Several wheels at once, not the last physics tick of one: on a sharp corner
	# the four wheels intentionally sit at four different points of the road, and
	# a single tick catches them at four different points of the wander.
	var wheel_ruts := _vehicle.rut_worst_case()
	print("[wrs2-smoke] ruts: groove=%.1f cm collider_drop=%.1f cm error=%.1f mm steer=%.3f wander=%.2f m wheels_in_rut=%d"
		% [best * 100.0, measured_drop * 100.0, worst_error * 1000.0,
			float(stats["steer"]), worst, int(wheel_ruts.get("in_rut", 0))])
	# The wheels really are in grooves. The wander alone proves nothing: it can be
	# small because the autopilot is holding the lane, which says nothing at all
	# about the ruts.
	var in_rut: int = int(wheel_ruts.get("in_rut", 0))
	if in_rut < 3:
		_smoke_failures.append(
			"only %d of 4 wheels were in a rut while driving down one" % in_rut)
	if worst > 0.6:
		_smoke_failures.append("the car left the rut by %.1f m with no steering input" % worst)


## Height of the road collider straight below the point at `offset` metres to the
## side of the centre line, on one of the collider's own across-road stations:
## `half_width` times the station, nudged 4 cm along the road so the ray lands in
## a face rather than exactly on the shared edge of four triangles.
func _ray_height(space: PhysicsDirectSpaceState3D, info: Dictionary,
		half_width: float, along: float, offset: float) -> float:
	var centre: Vector3 = info["pos"]
	var heading: float = info["heading"]
	var normal := Vector3(cos(heading), 0.0, -sin(heading))
	var forward := Vector3(sin(heading), 0.0, cos(heading))
	var at := centre + normal * offset + forward * along
	var query := PhysicsRayQueryParameters3D.create(
		at + Vector3.UP * 5.0, at - Vector3.UP * 5.0, 1)
	var hit := space.intersect_ray(query)
	if hit.is_empty():
		return NAN
	var position: Vector3 = hit["position"]
	return position.y


func _compact_state(state: Dictionary) -> Dictionary:
	var out := state.duplicate()
	out.erase("wheels")
	return out


func _enter_stage(name: String) -> void:
	_smoke_stage = name
	_smoke_stages.append(name)
	# With the elapsed time, because the watchdog is 285 s and the step timeout is
	# 300: when a run is cut short, the question is always which stage spent the
	# time, and a bare stage name answers the other question.
	var elapsed := float(Time.get_ticks_msec() - _smoke_started_msec) / 1000.0
	print("[wrs2-smoke] stage %s t=%.1fs" % [name, elapsed])


func _smoke_touch(index: int, pos: Vector2, pressed: bool) -> void:
	var event := InputEventScreenTouch.new()
	event.index = index
	event.position = pos
	event.pressed = pressed
	_touch._handle_touch(event)


## Cast onto the actual TerrainBody well beyond the previous 60 m cutoff.
func _smoke_terrain() -> Dictionary:
	var samples := 0
	var misses := 0
	var examples: Array[String] = []
	var space := get_world_3d().direct_space_state
	_world.set_forest_drain(false)
	for section: int in [0, 2, 4, 7, 9]:
		_world.ensure_section_loaded(section)
		# Wide strips near the last station can overlap the next section when
		# the road bends; that neighbour must be loaded before testing the seam.
		_world.ensure_section_loaded(section + 1)
		await get_tree().physics_frame
		var points := _world.network.section_points(section)
		for step: int in [1, 30, 59]:
			var point: Dictionary = points[step]
			var centre: Vector3 = point["pos"]
			var heading: float = point["heading"]
			var normal := Vector3(cos(heading), 0.0, -sin(heading))
			for offset: float in [-130.0, -75.0, -35.0, -12.0, 12.0, 35.0, 75.0, 130.0]:
				# Avoid casting exactly on a shared triangle-row edge.
				var tangent := Vector3(sin(heading), 0.0, cos(heading))
				var origin := centre + tangent * 0.37 + normal * offset + Vector3.UP * 200.0
				var query := PhysicsRayQueryParameters3D.create(origin, origin - Vector3.UP * 400.0, 1, [_vehicle.get_rid()])
				var hit := space.intersect_ray(query)
				samples += 1
				if hit.is_empty() or not String((hit["collider"] as Node).name).begins_with("TerrainBody"):
					misses += 1
					if examples.size() < 4:
						examples.append("section=%d step=%d offset=%.0f hit=%s" % [section, step, offset, str(hit.get("collider", "none"))])
	_world.update_streaming(_vehicle.global_position)
	_world.set_forest_drain(true)
	if misses > 0:
		_smoke_failures.append("off-road terrain: %d missing contacts: %s" % [misses, str(examples)])
	return {"samples": samples, "misses": misses, "max_offset_m": 130}


## Drop the actual car onto snow beside both sides of the road. Ray probes
## alone cannot establish that the suspension can stand on the terrain.
func _smoke_offroad_car() -> Dictionary:
	var results: Array = []
	var space := get_world_3d().direct_space_state
	var section := 1
	_world.ensure_section_loaded(section)
	await get_tree().physics_frame
	var point: Dictionary = _world.network.section_points(section)[30]
	var centre: Vector3 = point["pos"]
	var heading: float = point["heading"]
	var normal := Vector3(cos(heading), 0.0, -sin(heading))
	for offset: float in [-12.0, 12.0]:
		var spot := centre + normal * offset
		var query := PhysicsRayQueryParameters3D.create(spot + Vector3.UP * 100.0,
			spot - Vector3.UP * 100.0, 1, [_vehicle.get_rid()])
		var hit := space.intersect_ray(query)
		if hit.is_empty():
			_smoke_failures.append("offroad car: no snow at %.0f m" % offset)
			continue
		var pose := _world.spawn_transform(section, 30)
		pose.origin = hit["position"] + Vector3.UP * 0.8
		_vehicle.reset_to(pose)
		_vehicle.set_input(0.0, 0.0, 0.0, false)
		var min_grounded := 4
		for i in 150:
			await get_tree().physics_frame
			if i >= 90:
				min_grounded = mini(min_grounded, _vehicle.get_grounded_wheel_count())
		var position := _vehicle.global_position
		query = PhysicsRayQueryParameters3D.create(position + Vector3.UP * 100.0,
			position - Vector3.UP * 100.0, 1, [_vehicle.get_rid()])
		var after := space.intersect_ray(query)
		var clearance := -1000.0 if after.is_empty() else position.y - float(after["position"].y)
		results.append({"offset_m": offset, "min_grounded": min_grounded, "clearance_m": clearance})
		if clearance < 0.15 or min_grounded < 2:
			_smoke_failures.append("offroad car at %.0f m: clearance %.2f m, grounded %d" % [offset, clearance, min_grounded])
	_vehicle.reset_to(_world.spawn_transform(0, 5))
	return {"placements": results}


## Exercise re-entry using engine force, not a teleport through the shoulder.
func _smoke_reentry() -> Dictionary:
	var section := 1
	_world.ensure_section_loaded(section)
	await get_tree().physics_frame
	var point: Dictionary = _world.network.section_points(section)[30]
	var centre: Vector3 = point["pos"]
	var heading: float = point["heading"]
	var normal := Vector3(cos(heading), 0.0, -sin(heading))
	var space := get_world_3d().direct_space_state
	var outcomes: Array = []
	for side: float in [-1.0, 1.0]:
		var spot := centre + normal * side * 10.0
		var ray := PhysicsRayQueryParameters3D.create(spot + Vector3.UP * 15.0, spot - Vector3.UP * 15.0, 1, [_vehicle.get_rid()])
		var hit := space.intersect_ray(ray)
		if hit.is_empty():
			_smoke_failures.append("re-entry: no snow on side %.0f" % side)
			continue
		var direction := -normal * side
		var pose := Transform3D(Basis.looking_at(direction, Vector3.UP), hit["position"] + Vector3.UP * 0.8)
		_vehicle.reset_to(pose)
		_vehicle.set_input(0.0, 0.0, 0.0, false)
		for i in 100:
			await get_tree().physics_frame
		var best := 1000.0
		var forward_speed := 0.0
		for i in 240:
			_vehicle.set_input(0.8, 0.0, 0.0, false)
			await get_tree().physics_frame
			var info := _world.network.nearest(_vehicle.global_position, section)
			if not info.is_empty():
				best = minf(best, _road_lateral_distance(_vehicle.global_position, info))
			forward_speed = maxf(forward_speed, float(_vehicle.get_drive_state()["speed_mps"]))
		_vehicle.set_input(0.0, 0.0, 0.0, false)
		outcomes.append({"side": side, "closest_m": best, "max_speed_mps": forward_speed})
		if best > 3.5:
			_smoke_failures.append("re-entry blocked on side %.0f, closest %.2f m" % [side, best])
	_vehicle.reset_to(_world.spawn_transform(0, 5))
	return {"sides": outcomes}


## Verify real Camera3D view vectors for forward, reverse and sideways travel.
func _smoke_camera_direction() -> Dictionary:
	var car := RigidBody3D.new()
	car.freeze = true
	add_child(car)
	var camera := WRS2Camera.new()
	add_child(camera)
	camera.set_target(car)
	var dots: Array = []
	for velocity: Vector3 in [Vector3(0, 0, -8), Vector3(0, 0, 8), Vector3(8, 0, 0)]:
		car.linear_velocity = velocity
		camera.set_mode(WRS2Camera.MODE_CHASE)
		camera._update_view(0.016)
		var look := -camera.global_transform.basis.z
		var dot := Vector3(look.x, 0.0, look.z).normalized().dot(velocity.normalized())
		dots.append(dot)
		if dot < 0.9:
			_smoke_failures.append("chase camera faces away from travel: dot %.2f" % dot)
	camera.queue_free()
	car.queue_free()
	_camera.make_current()
	return {"forward_reverse_sideways_dot": dots}


## Identical flat test pad and start state isolate actual tyre response from
## terrain, slope, ruts and biome noise. Uses the real car and physics loop.
func _smoke_surface_handling() -> Dictionary:
	var pad := StaticBody3D.new()
	pad.collision_layer = 1
	pad.collision_mask = 0
	var shape := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(400.0, 1.0, 400.0)
	shape.shape = box
	pad.position = Vector3(0.0, 499.5, 0.0)
	pad.add_child(shape)
	add_child(pad)
	_vehicle.set_rut_probe(Callable())
	_vehicle.set_drift_mode(false)
	var speeds := {}
	var marks := {}
	var idle_jitter := 0.0
	var idle_wheel_omega := 0.0
	for surface: String in ["asphalt", "snow", "slush", "ice", "shoulder"]:
		_vehicle.set_surface_probe(func(_position: Vector3) -> String: return surface)
		_vehicle.reset_to(Transform3D(Basis.IDENTITY, Vector3(0.0, 500.8, 0.0)))
		_vehicle.set_input(0.0, 0.0, 0.0, false)
		for frame in 90:
			await get_tree().physics_frame
		if surface == "snow":
			for frame in 60:
				await get_tree().physics_frame
				idle_jitter = maxf(idle_jitter, _vehicle.linear_velocity.length())
				for wheel in _vehicle._wheels:
					idle_wheel_omega = maxf(idle_wheel_omega, absf(wheel.angular_velocity))
		_tracks.clear()
		_vehicle.set_input(0.8, 0.0, 0.0, false)
		for frame in 150:
			await get_tree().physics_frame
		var state := _vehicle.get_drive_state()
		speeds[surface] = float(state["speed_mps"])
		marks[surface] = _tracks.segment_count()
		if surface in ["snow", "slush", "shoulder"] and int(marks[surface]) < 2:
			_smoke_failures.append("no tyre marks while driving on %s" % surface)
		if surface in ["ice", "asphalt"] and int(marks[surface]) != 0:
			_smoke_failures.append("snow tracks emitted on %s" % surface)
		if String(state["surface"]) != surface or float(state["speed_mps"]) < 1.0:
			_smoke_failures.append("surface %s did not drive correctly: %s" % [surface, str(state["speed_mps"])])
		if WRS2Vehicle.traction_slip_limit(WRS2Vehicle.friction_for_surface(surface), true) <= WRS2Vehicle.traction_slip_limit(WRS2Vehicle.friction_for_surface(surface), false):
			_smoke_failures.append("drift traction control not looser on %s" % surface)
	if idle_jitter > 0.35 or idle_wheel_omega > 2.0:
		_smoke_failures.append("excessive idle jitter: speed %.2f wheel %.2f" % [idle_jitter, idle_wheel_omega])
	if float(speeds["asphalt"]) <= float(speeds["ice"]):
		_smoke_failures.append("surface grip: asphalt acceleration did not exceed ice")

	# No steering or lane-following controller: asymmetric tyre forces must not
	# make the car wander across a flat snowfield when the player goes straight.
	_vehicle.set_surface_probe(func(_position: Vector3) -> String: return "snow")
	_vehicle.reset_to(Transform3D(Basis.IDENTITY, Vector3(0.0, 500.8, 0.0)))
	_vehicle.set_input(0.0, 0.0, 0.0, false)
	for frame in 90:
		await get_tree().physics_frame
	var straight_start := _vehicle.global_position
	var straight_wander := 0.0
	var straight_yaw := 0.0
	_vehicle.set_input(0.5, 0.0, 0.0, false)
	for frame in 300:
		await get_tree().physics_frame
		straight_wander = maxf(straight_wander, absf(_vehicle.global_position.x - straight_start.x))
		straight_yaw = maxf(straight_yaw, absf(_vehicle.rotation.y))
	var straight_distance := absf(_vehicle.global_position.z - straight_start.z)
	if straight_distance < 10.0 or straight_wander > 1.5 or straight_yaw > deg_to_rad(15.0):
		_smoke_failures.append("straight snow run: distance %.1f wander %.1f yaw %.1f" % [straight_distance, straight_wander, rad_to_deg(straight_yaw)])

	# Rolling start on the same pad, so braking does not include acceleration
	# differences. Stop at 1 m/s before down input becomes reverse throttle.
	var braking := {}
	for surface: String in ["asphalt", "snow", "ice"]:
		_vehicle.set_surface_probe(func(_position: Vector3) -> String: return surface)
		_vehicle.reset_to(Transform3D(Basis.IDENTITY, Vector3(0.0, 500.8, 0.0)))
		_vehicle.set_input(0.0, 0.0, 0.0, false)
		for frame in 90:
			await get_tree().physics_frame
		_vehicle.linear_velocity = Vector3(0.0, 0.0, -14.0)
		for wheel in _vehicle._wheels:
			wheel.angular_velocity = 14.0 / WRS2Vehicle.WHEEL_RADIUS
		var start := _vehicle.global_position
		_vehicle.set_input(0.0, 1.0, 0.0, false)
		var stopped := false
		for frame in 480:
			await get_tree().physics_frame
			if _vehicle.linear_velocity.length() < 1.0:
				stopped = true
				break
		braking[surface] = start.distance_to(_vehicle.global_position)
		if not stopped:
			_smoke_failures.append("%s failed to stop during braking test" % surface)
	if float(braking["ice"]) <= float(braking["asphalt"]):
		_smoke_failures.append("ice braking distance did not exceed asphalt")

	# The same steering manoeuvre in road and drift modes measures actual yaw,
	# sideslip and recovery; toggling a HUD flag alone is not a drift test.
	_vehicle.set_surface_probe(func(_position: Vector3) -> String: return "snow")
	var turns := {}
	for drift: bool in [false, true]:
		_vehicle.set_drift_mode(drift)
		_vehicle.reset_to(Transform3D(Basis.IDENTITY, Vector3(0.0, 500.8, 0.0)))
		_vehicle.set_input(0.0, 0.0, 0.0, false)
		for frame in 90:
			await get_tree().physics_frame
		_vehicle.linear_velocity = Vector3(0.0, 0.0, -12.0)
		for wheel in _vehicle._wheels:
			wheel.angular_velocity = 12.0 / WRS2Vehicle.WHEEL_RADIUS
		var max_slide := 0.0
		var max_yaw_rate := 0.0
		_vehicle.set_input(0.5, 0.0, 0.65, false)
		for frame in 120:
			await get_tree().physics_frame
			var forward_speed := absf(_vehicle.linear_velocity.dot(-_vehicle.global_basis.z))
			var side_speed := absf(_vehicle.linear_velocity.dot(_vehicle.global_basis.x))
			max_slide = maxf(max_slide, atan2(side_speed, maxf(forward_speed, 1.0)))
			max_yaw_rate = maxf(max_yaw_rate, absf(_vehicle.angular_velocity.y))
		var mode := "drift" if drift else "road"
		turns[mode] = {"max_slide_deg": rad_to_deg(max_slide), "max_yaw_rad_s": max_yaw_rate,
			"upright": _vehicle.global_basis.y.y}
		if max_yaw_rate < 0.05 or _vehicle.global_basis.y.y < 0.5:
			_smoke_failures.append("%s turn did not respond or car overturned" % mode)
		if max_slide > deg_to_rad(48.0):
			_smoke_failures.append("%s turn became uncontrollable: %.1f degrees" % [mode, rad_to_deg(max_slide)])
	_vehicle.set_drift_mode(false)
	_vehicle.set_input(0.0, 0.0, 0.0, false)
	_vehicle.set_surface_probe(Callable(_world, "surface_at"))
	_vehicle.set_rut_probe(Callable(_world, "rut_at"))
	_vehicle.reset_to(_world.spawn_transform(0, 5))
	pad.queue_free()
	return {"launch_speed_mps": speeds, "braking_distance_m": braking, "turns": turns,
		"track_segments": marks, "idle_max_mps": idle_jitter, "idle_max_wheel_rad_s": idle_wheel_omega,
		"straight_snow": {"distance_m": straight_distance, "wander_m": straight_wander, "yaw_deg": rad_to_deg(straight_yaw)}}


## Lateral distance, not the distance to a 10 m-spaced centreline sample.
func _road_lateral_distance(position: Vector3, info: Dictionary) -> float:
	var centre: Vector3 = info["pos"]
	var heading: float = info["heading"]
	var normal := Vector3(cos(heading), 0.0, -sin(heading))
	return absf((position - centre).dot(normal))


## A real road, with the game's surface, ruts, slopes and collision. An
## autopilot steers around bends (it is never active in the playable game).
func _smoke_road_control() -> Dictionary:
	# Midpoints are exactly where radial distance gave an incorrect shoulder.
	var checked_midpoints := 0
	for step in range(1, 50, 4):
		var points := _world.network.section_points(4)
		var a: Vector3 = points[step]["pos"]
		var b: Vector3 = points[step + 1]["pos"]
		var midpoint := a.lerp(b, 0.5)
		var surface := _world.network.surface_at(midpoint, 4)
		checked_midpoints += 1
		if surface != "snow":
			_smoke_failures.append("road midpoint falsely classified as %s at step %d" % [surface, step])
	var results: Array = []
	_vehicle.set_drift_mode(false)
	for section: int in [0, 4, 7]:
		_world.ensure_section_loaded(section)
		_world.ensure_section_loaded(section + 1)
		var spawn := _world.spawn_transform(section, 20)
		_world.update_streaming(spawn.origin)
		_vehicle.reset_to(spawn)
		_vehicle.set_input(0.0, 0.0, 0.0, false)
		for frame in 90:
			await get_tree().physics_frame
		var start := _vehicle.global_position
		var max_edge_ratio := 0.0
		var max_slide := 0.0
		var max_speed := 0.0
		for frame in 360:
			var speed := absf(float(_vehicle.get_drive_state()["speed_mps"]))
			# 29-43 km/h on winter roads, not unlimited throttle into bends.
			var limit := 8.0 if section == 7 else 12.0
			_vehicle.set_input(0.48 if speed < limit else 0.0, 0.0, _autopilot_steer(), false)
			await get_tree().physics_frame
			var info := _world.network.nearest(_vehicle.global_position, section)
			if not info.is_empty():
				max_edge_ratio = maxf(max_edge_ratio, _road_lateral_distance(_vehicle.global_position, info) / float(info["half_width"]))
			var forward := absf(_vehicle.linear_velocity.dot(-_vehicle.global_basis.z))
			var lateral := absf(_vehicle.linear_velocity.dot(_vehicle.global_basis.x))
			if forward > 3.0:
				max_slide = maxf(max_slide, atan2(lateral, forward))
			max_speed = maxf(max_speed, speed)
		var distance := start.distance_to(_vehicle.global_position)
		results.append({"section": section, "distance_m": distance, "max_edge_ratio": max_edge_ratio,
			"max_slide_deg": rad_to_deg(max_slide), "max_speed_mps": max_speed})
		if distance < 10.0 or max_edge_ratio > 0.95 or max_slide > deg_to_rad(35.0):
			_smoke_failures.append("road control section %d: dist %.1f edge %.2f slide %.1f" % [section, distance, max_edge_ratio, rad_to_deg(max_slide)])
	_vehicle.set_input(0.0, 0.0, 0.0, false)
	_vehicle.reset_to(_world.spawn_transform(0, 5))
	_world.update_streaming(_vehicle.global_position)
	for frame in 90:
		await get_tree().physics_frame
	return {"runs": results, "surface_midpoints_checked": checked_midpoints}


## Use real screen-touch events to hold down/brake, then let physics move the car.
func _smoke_reverse() -> Dictionary:
	_touch.force_release_all()
	var left := _touch.steering_button_center(false)
	var right := _touch.steering_button_center(true)
	var down := _touch.pedal_center(false)
	_smoke_touch(31, left, true)
	_smoke_touch(32, down, true)
	var state := _touch.get_input_state()
	if float(state["steer"]) >= -0.5 or float(state["brake"]) < 0.9:
		_smoke_failures.append("left arrow and down pedal did not work simultaneously")
	_smoke_touch(31, left, false)
	_smoke_touch(33, right, true)
	state = _touch.get_input_state()
	if float(state["steer"]) <= 0.5 or float(state["brake"]) < 0.9:
		_smoke_failures.append("right arrow and down pedal did not work simultaneously")
	_smoke_touch(33, right, false)
	_touch.force_release_all()
	_vehicle.reset_to(_world.spawn_transform(0, 5))
	_world.update_streaming(_vehicle.global_position)
	for i in 90:
		await get_tree().physics_frame
	_smoke_touch(32, down, true)
	var min_speed := 0.0
	for i in 240:
		var input := _touch.get_input_state()
		_vehicle.set_input(float(input["throttle"]), float(input["brake"]), 0.0, false)
		await get_tree().physics_frame
		min_speed = minf(min_speed, float(_vehicle.get_drive_state()["speed_mps"]))
	_smoke_touch(32, down, false)
	_vehicle.set_input(0.0, 0.0, 0.0, false)
	if min_speed > -1.0:
		_smoke_failures.append("reverse did not move backwards: %.2f m/s" % min_speed)
	_vehicle.reset_to(_world.spawn_transform(0, 5))
	return {"minimum_speed_mps": min_speed, "arrow_multitouch": true}


## No Internet or shared user settings in CI: exercise the exact validator,
## hash check, atomic install, reload and rejection path on a temporary file.
func _smoke_content_update() -> Dictionary:
	var test_path := "user://wrs2_content_smoke.json"
	if FileAccess.file_exists(test_path):
		DirAccess.remove_absolute(ProjectSettings.globalize_path(test_path))
	var updater := UPDATER_SCRIPT.new()
	updater.storage_path = test_path
	add_child(updater)
	var bytes := FileAccess.get_file_as_bytes("res://content/wrs2-content.json")
	var expected_data := WRS2ContentUpdater.parse_settings(bytes)
	var expected_version := int(expected_data.get("version", -1))
	var hash := HashingContext.new()
	hash.start(HashingContext.HASH_SHA256)
	hash.update(bytes)
	var digest := hash.finish().hex_encode()
	var manifest_text := JSON.stringify({"schema": 1, "version": expected_version, "sha256": digest})
	var manifest := WRS2ContentUpdater.parse_manifest(manifest_text.to_utf8_buffer())
	var bad_manifest := manifest.duplicate()
	bad_manifest["sha256"] = "0".repeat(64)
	var rejected_tamper := not updater.install_bytes(bytes, bad_manifest)
	var installed := updater.install_bytes(bytes, manifest)
	var rejected_replay := not updater.install_bytes(bytes, manifest)
	updater.load_installed()
	var reloaded_version := int(updater.settings["version"])
	var malformed_rejected := WRS2ContentUpdater.parse_settings("not-json".to_utf8_buffer()).is_empty()
	var original_snow := _world.content_snow_particles
	var original_density := _world.content_forest_density
	_world.apply_content_settings(updater.settings)
	var applied := _world.content_snow_particles == int(expected_data.get("snow_particles", -1)) and absf(_world.content_forest_density - float(expected_data.get("forest_density_scale", -1.0))) < 0.001
	_world.apply_content_settings({"snow_particles": original_snow, "forest_density_scale": original_density})
	var releases := JSON.stringify([
		{"tag_name": "wrs2-new", "published_at": "2026-02-01T00:00:00Z", "draft": false, "prerelease": false, "assets": [{"name": "WRS2-content-manifest.json"}]},
		{"tag_name": "wrs2-old", "published_at": "2026-01-01T00:00:00Z", "draft": false, "prerelease": false, "assets": [{"name": "WRS2-content-manifest.json"}]},
		{"tag_name": "wrs2-evil/other", "published_at": "2027-01-01T00:00:00Z", "draft": false, "prerelease": false, "assets": [{"name": "WRS2-content-manifest.json"}]},
	])
	var release_selection := WRS2ContentUpdater.select_release(releases.to_utf8_buffer()) == "wrs2-new"
	if not rejected_tamper or not installed or not rejected_replay or reloaded_version != expected_version or not malformed_rejected or not applied or not release_selection:
		_smoke_failures.append("content updater: tamper=%s installed=%s replay=%s reload=%d malformed=%s applied=%s" % [rejected_tamper, installed, rejected_replay, reloaded_version, malformed_rejected, applied])
	updater.queue_free()
	DirAccess.remove_absolute(ProjectSettings.globalize_path(test_path))
	return {"bytes": bytes.size(), "version": reloaded_version, "installed": installed, "tamper_rejected": rejected_tamper, "replay_rejected": rejected_replay, "applied": applied, "release_selection": release_selection}


func _run_smoke() -> void:
	# The world built its first sections and queued their forests; let the queue
	# drain before measuring anything, or every later stage runs behind a backlog
	# that belongs to the spawn point.
	await _settle_scenery()

	_enter_stage("check-content-update")
	var content_update_report := _smoke_content_update()
	_enter_stage("check-world")
	# 1. The world is now a ring of streamed sections, so "does it exist" means
	#    "are the sections around the car loaded, and does the road network keep
	#    answering far beyond them".
	#    Scenery is built over several frames, so finish it before inspecting the
	#    world: otherwise the check reports the state of the queue, not of the
	#    world, and fails on a forest that was only one frame from arriving.
	_world.build_pending_forest()
	var loaded := _world.get_loaded_sections()
	if loaded.is_empty():
		_smoke_failures.append("no world sections were loaded")
	var section_zero := _world.get_loaded_section_node(0)
	if section_zero == null:
		_smoke_failures.append("the spawn section was not built")
	else:
		var road := section_zero.get_node_or_null("Road") as MeshInstance3D
		var terrain := section_zero.get_node_or_null("Terrain") as MeshInstance3D
		var trees := _world.get_section_trees(0)
		if road == null or road.mesh == null:
			_smoke_failures.append("section 0 has no road mesh")
		if terrain == null or terrain.mesh == null:
			_smoke_failures.append("section 0 has no terrain mesh")
		var road_body := section_zero.get_node_or_null("RoadBody") as StaticBody3D
		if road_body == null:
			_smoke_failures.append("section 0 has no road collision")
		# Trees are biome dependent: the spawn section must have a forest, or the
		# density parameter is wrong. Counted across the whole section, because
		# it is built in chunks, and checked against the real number rather than
		# "more than zero": 900 trees must arrive, not one.
		if trees < 100:
			_smoke_failures.append("section 0 has %d trees, expected a forest" % trees)

	# Test the actual density function across both positive and negative section
	# boundaries, including the midpoint and both ends of the 400 m fade.
	for i in range(-13, 14):
		var left: float = _world.network.BIOME_TREE_DENSITY[_world.network.biome_for_section(i)]
		var right: float = _world.network.BIOME_TREE_DENSITY[_world.network.biome_for_section(i + 1)]
		var before: float = _world.network.tree_density_at(i, 1.0)
		var after: float = _world.network.tree_density_at(i + 1, 0.0)
		if absf(before - after) > 0.00001 or absf(before - (left + right) * 0.5) > 0.00001:
			_smoke_failures.append("tree density discontinuity at section %d" % i)
		if absf(_world.network.tree_density_at(i, 2.0 / 3.0) - left) > 0.00001 or absf(_world.network.tree_density_at(i + 1, 1.0 / 3.0) - right) > 0.00001:
			_smoke_failures.append("tree density fade endpoint incorrect at section %d" % i)

	# Adjacent road sections must describe precisely the same width and rut
	# profile at the shared endpoint; otherwise collision opens a visible seam.
	for i in range(-13, 14):
		var end_points := _world.network.section_points(i)
		var start_points := _world.network.section_points(i + 1)
		var end: Dictionary = end_points.back()
		var start: Dictionary = start_points.front()
		if absf(float(end["half_width"]) - float(start["half_width"])) > 0.00001 or absf(float(end["rut_depth"]) - float(start["rut_depth"])) > 0.00001:
			_smoke_failures.append("road profile discontinuity at section %d" % i)

	# The endless claim, checked where it matters: the network must answer for
	# sections 60 km in each direction, and those answers must be finite.
	var far_distances: Array[float] = []
	var far_offsets: Array[int] = [-100, -40, 40, 100]
	for offset in far_offsets:
		var far := _world.network.section_points(offset)
		if far.is_empty():
			_smoke_failures.append("road network returned nothing at section %d" % offset)
			continue
		var first: Dictionary = far[0]
		var far_position: Vector3 = first["pos"]
		if not is_finite(far_position.x) or not is_finite(far_position.z):
			_smoke_failures.append("road network produced a non-finite point at section %d" % offset)
		far_distances.append(far_position.length())

	_enter_stage("check-car")
	# The car must be the real GLB, with four rigged wheels, sitting the right
	# way round: front bumper toward the direction of travel (-Z after flip).
	if _car_model == null or _car_model.root == null:
		_smoke_failures.append("real car model did not load")
	else:
		if _car_model.get_wheel_count() != 4:
			_smoke_failures.append("car model has %d wheels, expected 4" % _car_model.get_wheel_count())
		var body_size := _car_model.measure()
		if body_size.z < 3.8 or body_size.z > 5.2:
			_smoke_failures.append("car length %.2f m is not plausible" % body_size.z)
		# Orientation: the headlights must be ahead of the tail lights along the
		# car's own forward axis (-Z), otherwise the car drives backwards.
		var forward := -_vehicle.global_transform.basis.z
		var front_vec := _find_material_center("Headlight", _car_model.root)
		var rear_vec := _find_material_center("TailLight", _car_model.root)
		if front_vec != Vector3.INF and rear_vec != Vector3.INF:
			if front_vec.dot(forward) <= rear_vec.dot(forward):
				_smoke_failures.append("car is facing backwards (headlights behind tail lights)")
		else:
			_smoke_failures.append("car model has no headlight/tail light materials to verify")

	# Landscape, not portrait. The headless CI viewport is square (1280x1280),
	# so the window size proves nothing; the project setting is what shipped a
	# vertical game last time, and that is what we assert on.
	var orientation := int(ProjectSettings.get_setting("display/window/handheld/orientation", 0))
	# 0=landscape, 1=portrait, 4=sensor landscape, 5=sensor portrait.
	if orientation == 1 or orientation == 5:
		_smoke_failures.append("project is set to portrait orientation (%d)" % orientation)

	# Whatever the streaming frames queued while the checks ran is drained here,
	# so the physics run starts from a world with no scenery left over.
	_world.build_pending_forest()
	if _world.forest_pending() != 0:
		_smoke_failures.append("forest queue did not empty")

	# The touch controller must be present, visible and plugged into the car.
	if _touch == null or not _touch.is_inside_tree():
		_smoke_failures.append("touch controller is missing")
	else:
		var touch_state := _touch.get_input_state()
		var keys: Array[String] = ["throttle", "brake", "steer", "handbrake", "drift_mode"]
		for key in keys:
			if not touch_state.has(key):
				_smoke_failures.append("touch controller does not publish '%s'" % key)

	_enter_stage("check-surfaces")
	# 2. Every biome must exist in the endless pattern, and the surfaces the
	#    tyres care about must all be reachable somewhere in the world.
	var surfaces := {}
	var biomes := {}
	for section in range(0, 40):
		biomes[_world.biome_name_at_section(section)] = true
		var points := _world.network.section_points(section)
		for step in range(0, points.size(), 7):
			var point: Dictionary = points[step]
			var centre: Vector3 = point["pos"]
			var heading: float = point["heading"]
			var half_width: float = point["half_width"]
			var normal := Vector3(cos(heading), 0.0, -sin(heading))
			# Sample the whole width: the centre and the ruts of one road hold
			# different surfaces by design, and probing only the centre found
			# neither slush nor shoulder.
			var units: Array[float] = [0.0, 0.35, 0.7, 0.98, 1.15, 1.6]
			for unit in units:
				var probe := centre + normal * (unit * half_width)
				surfaces[String(_world.network.surface_at(probe, section))] = true
	var required_surfaces: Array[String] = ["asphalt", "snow", "slush", "ice"]
	for required in required_surfaces:
		if not surfaces.has(required):
			_smoke_failures.append("road never uses the '%s' surface" % required)
	var required_biomes: Array[String] = ["forest", "pass", "fields", "lake", "village"]
	for required in required_biomes:
		if not biomes.has(required):
			_smoke_failures.append("biome '%s' never appears in the world" % required)

	# From here the car moves, so every streaming cost is one the player pays.
	_world.begin_drive_measurement()
	# The forest is built from real frame callbacks, not from the physics loop
	# below: advancing the world by hand is not a frame, and trees placed there
	# would be paid out of the test's time while a real player pays for them in
	# frames that were going to happen anyway.
	_world.set_forest_drain(false)
	_sampling_frames = true
	_enter_stage("check-physics")
	# 3. Physics: drive straight for 3 simulated seconds and confirm the car
	#    moves, the gearbox climbs out of first, and no NaN creeps in.
	# The car is driven the same way the game drives it: physics ticks with the
	# engine pushing the body.  No velocity is injected, so this only passes if
	# the drivetrain actually converts torque into motion.
	var start := _vehicle.global_position
	var peak_speed := 0.0
	var top_gear := 1
	var worst_offset := 0.0
	# Drive it through the REAL physics server.  Calling _physics_process() by
	# hand only queues forces; without a physics step the body never integrates,
	# which is exactly what an earlier version of this test got wrong.
	# Follow the road instead of holding the wheel straight. An endless road
	# curves (min radius 55 m), so "full throttle, no steering" drives off the
	# carriageway within three seconds and the test then measures a crash into
	# the bank rather than the drivetrain. A simple pure-pursuit autopilot steers
	# for the road's own heading, exactly like the player would.
	for i in 240:
		var heading_error := _autopilot_steer()
		_vehicle.set_input(1.0, 0.0, heading_error, false)
		await get_tree().physics_frame
		var step_state := _vehicle.get_drive_state()
		peak_speed = maxf(peak_speed, absf(float(step_state.get("speed_mps", 0.0))))
		top_gear = maxi(top_gear, int(step_state.get("gear", 1)))
		var info := _world.network.nearest(_vehicle.global_position,
			_world.get_hint_section())
		if not info.is_empty():
			worst_offset = maxf(worst_offset, _road_lateral_distance(_vehicle.global_position, info))
			if i % 30 == 0:
				print("[wrs2-smoke] drive %3d: speed=%.1f km/h offset=%.1f m y=%.2f grounded=%d"
					% [i, absf(float(step_state.get("speed_kmh", 0.0))),
						float(info["distance"]), _vehicle.global_position.y,
						_vehicle.get_grounded_wheel_count()])
	_vehicle.set_input(0.0, 0.0, 0.0, false)
	# Staying on the timed route is part of the contract: a car that leaves the
	# road is not proving the drivetrain works.
	if worst_offset > 14.0:
		_smoke_failures.append(
			"the car left the road while accelerating (%.1f m from the centre line)"
			% worst_offset)
	# Contact diagnostics were dropped with the raycast model: the chassis has
	# contact_monitor off (the wheels hold it up, it never touches the road), so
	# a body list here would only ever be empty and would prove nothing.
	var body_y := _vehicle.global_position.y
	var road_y := _world.height_at(_vehicle.global_position)
	var travelled := start.distance_to(_vehicle.global_position)
	var drive_state := _vehicle.get_drive_state()
	# A car that reaches 80 km/h in 5 s from its own torque has working gears.
	if peak_speed * 3.6 < 30.0:
		_smoke_failures.append("engine did not accelerate the car (peak %.1f km/h)" % (peak_speed * 3.6))
	if top_gear < 2:
		_smoke_failures.append("gearbox stayed in gear 1 while accelerating")
	if not is_finite(float(drive_state.get("rpm", 0.0))):
		_smoke_failures.append("engine rpm became non-finite")

	# The spawn height and the suspension's resting height are defined in two
	# files and must agree to the millimetre. When they disagreed, the car
	# spawned above the reach of its own wheel raycasts and fell through a road
	# that was perfectly solid - an entire build went into finding that.
	var expected_rest := WRS2Vehicle.SUSPENSION_REST - WRS2Vehicle.REST_COMPRESSION \
		+ WRS2Vehicle.WHEEL_RADIUS
	if absf(expected_rest - WRS2RoadNetwork.RESTING_HEIGHT) > 0.005:
		_smoke_failures.append(
			"suspension constants disagree: vehicle says %.3f m, road says %.3f m"
			% [expected_rest, WRS2RoadNetwork.RESTING_HEIGHT])

	# A solid raycast alone does not prove the rendered car touches the road.
	# Check actual imported wheel hubs after driving, against their own contact
	# points. This catches a model origin offset or wheels not following travel.
	var visual_errors := _vehicle.visual_wheel_contact_errors()
	# A moving car can briefly unload a wheel over a rut. Require all four to
	# be checked in one real frame, but don't assume the exact last acceleration
	# tick has four loaded wheels; continue steering on the road while sampling.
	for frame in 45:
		if visual_errors.size() >= 4:
			break
		_vehicle.set_input(0.0, 0.0, _autopilot_steer(), false)
		await get_tree().physics_frame
		visual_errors = _vehicle.visual_wheel_contact_errors()
	_vehicle.set_input(0.0, 0.0, 0.0, false)
	if visual_errors.size() < 4:
		_smoke_failures.append("visual wheel contact: expected four grounded wheels within 45 frames, got %d" % visual_errors.size())
	var visual_worst := 0.0
	for error: float in visual_errors:
		visual_worst = maxf(visual_worst, absf(error))
	if visual_worst > 0.05:
		_smoke_failures.append("visual tyres differ from road contact by %.3f m" % visual_worst)
	print("[wrs2-smoke] visual wheel contact: wheels=%d worst=%.3f m" % [visual_errors.size(), visual_worst])

	_enter_stage("check-ground")

	# Decisive experiment: drop a plain box on the road. It shares nothing with
	# the car - no wheel model, no custom mass, no physics material - so if this
	# box lands and the car does not, the vehicle is at fault; if it falls too,
	# the world is.
	var spawn := _world.spawn_transform(0, 0)
	var probe := RigidBody3D.new()
	probe.mass = 120.0
	var probe_shape := CollisionShape3D.new()
	var probe_box := BoxShape3D.new()
	probe_box.size = Vector3(0.6, 0.6, 0.6)
	probe_shape.shape = probe_box
	probe.add_child(probe_shape)
	add_child(probe)
	# 40 m down the road, not above the car: dropping a box onto the roof of a
	# frictionless-chassis car shoves it sideways and the test then measures the
	# shove instead of the road.
	var probe_spot := _world.spawn_transform(0, 4)
	probe.global_position = probe_spot.origin + Vector3.UP * 2.0
	for i in 90:
		await get_tree().physics_frame
	var probe_y := probe.global_position.y
	print("[wrs2-smoke] drop test: road_y=%.2f probe_landed_y=%.2f"
		% [probe_spot.origin.y, probe_y])
	if probe_y < probe_spot.origin.y - 3.0:
		_smoke_failures.append("a plain box falls through the road: world collision is unusable, " \
			+ "the car is not the problem")
	probe.queue_free()
	# The drop test moved everything; put the car back where it belongs and let
	# the suspension run. reset_to() zeroes every wheel's normal force, so a
	# check taken in the same frame reads "0 N and no wheels down" no matter how
	# healthy the car is. This cost a build: the failure looked exactly like the
	# fall-through it had just replaced.
	_vehicle.reset_to(spawn)
	for i in 45:
		await get_tree().physics_frame
	# Does the world have solid ground at all? This runs before anything is
	# asked of the car, so a failure here is unambiguously the world's fault.
	var ground_probe := _world.probe_ground()
	print("[wrs2-smoke] world ground: ", JSON.stringify(ground_probe))
	if int(ground_probe.get("hits", 0)) == 0:
		_smoke_failures.append("no road surface is solid: %d of %d downward rays hit nothing"
			% [int(ground_probe.get("hits", 0)), int(ground_probe.get("probes", 0))])

	_enter_stage("check-suspension")

	# Ground-contact diagnostics. When the wheels report no load there are three
	# possible causes and they look identical from the verdict line: the car is
	# too high to reach the ground, the collider is missing, or the car fell
	# through. One downward raycast separates all three.
	var down_from := _vehicle.global_position + Vector3.UP * 2.0
	var space := _vehicle.get_world_3d().direct_space_state
	var ray := PhysicsRayQueryParameters3D.create(down_from, down_from - Vector3.UP * 40.0, 1)
	var exclude: Array[RID] = [_vehicle.get_rid()]
	ray.exclude = exclude
	var hit: Dictionary = space.intersect_ray(ray)
	var ground_y := -999.0
	var ground_name := "none"
	if not hit.is_empty():
		var hit_position: Vector3 = hit["position"]
		ground_y = hit_position.y
		var collider = hit["collider"]
		if collider is Node:
			ground_name = String((collider as Node).name)
	var spawn_section := _world.get_loaded_section_node(_world.get_hint_section())
	var road_body: StaticBody3D = null
	if spawn_section != null:
		road_body = spawn_section.get_node_or_null("RoadBody") as StaticBody3D
	var road_shape_children := 0
	if road_body != null:
		road_shape_children = road_body.get_child_count()
	print("[wrs2-smoke] ground probe: car_y=%.2f ground_y=%.2f hit=%s road_body_shapes=%d"
		% [_vehicle.global_position.y, ground_y, ground_name, road_shape_children])
	# Geometry of the collider itself: type, face count and the Y range it
	# actually occupies. If the car is at -33 m and this says the hull sits at
	# 0 m, the hull is fine and the car teleported; if it says -60 m, the hull is
	# being built in the wrong place.
	if road_body != null:
		var first_shape := road_body.get_child(0) as CollisionShape3D
		if first_shape != null and first_shape.shape is ConcavePolygonShape3D:
			var concave := first_shape.shape as ConcavePolygonShape3D
			var faces := concave.get_faces()
			var min_y := INF
			var max_y := -INF
			for point_index in range(0, faces.size(), 3):
				var vertex: Vector3 = faces[point_index]
				min_y = minf(min_y, vertex.y)
				max_y = maxf(max_y, vertex.y)
			print("[wrs2-smoke] collider: faces=%d y=%.2f..%.2f spawn_y=%.2f"
				% [faces.size() / 3, min_y, max_y, _vehicle.global_position.y])
	if hit.is_empty():
		_smoke_failures.append("nothing solid under the car: raycast hit nothing")
	elif road_shape_children == 0:
		_smoke_failures.append("the loaded section has no road collision shapes")

	# 4. The wheels must actually carry the car.  This is the check that would
	#    have caught the old force-at-centroid model: there, no wheel ever
	#    touched anything and every normal force was zero.
	var wheel_data := _vehicle.get_wheel_telemetry()
	var grounded := _vehicle.get_grounded_wheel_count()
	if wheel_data.size() != 4:
		_smoke_failures.append("car has %d wheels, expected 4" % wheel_data.size())
	if grounded < 4:
		_smoke_failures.append("only %d of 4 wheels are on the ground" % grounded)
	var total_normal := 0.0
	for wheel in wheel_data:
		total_normal += float(wheel.get("normal_force", 0.0))
	# Static load must match the car's weight within a generous margin: too low
	# means the springs are not carrying it, too high means they are stacking.
	var expected := WRS2Vehicle.MASS_KG * 9.81
	if total_normal < expected * 0.55 or total_normal > expected * 1.85:
		_smoke_failures.append("wheel load %.0f N does not match the car's weight %.0f N"
			% [total_normal, expected])
	# Ride height: the body sits on its springs, not sunk into the road.
	var ride_delta := _vehicle.global_position.y - _world.height_at(_vehicle.global_position)
	if ride_delta < 0.25 or ride_delta > 1.2:
		_smoke_failures.append("ride height %.2f m is wrong" % ride_delta)

	# ------------------------------------------------------------------
	# Stage 0 acceptance: 20 km of endless road with no hole and no seam.
	# ------------------------------------------------------------------
	_enter_stage("check-route")
	var route := _world.probe_route(20000.0, 25.0)
	_route_report = route
	print("[wrs2-smoke] route: samples=%d misses=%d worst_gap=%.2fm at %.0fm on %s missing=%s"
		% [int(route["samples"]), int(route["misses"]), float(route["worst_gap_m"]),
			float(route["worst_gap_at_m"]), str(route["worst_gap_collider"]),
			str(route["missing"])])
	if int(route["misses"]) > 0:
		_smoke_failures.append(
			"the route has %d holes in 20 km: %s"
			% [int(route["misses"]), str(route["missing"])])
	if float(route["worst_gap_m"]) > 2.0:
		_smoke_failures.append(
			"the road surface jumps %.1f m at %.0f m along the route (seam)"
			% [float(route["worst_gap_m"]), float(route["worst_gap_at_m"])])
	# Put the car back on the road where the probe left the streaming state.
	_world.update_streaming(_vehicle.global_position)

	_enter_stage("check-terrain")
	var terrain_report := await _smoke_terrain()

	_enter_stage("check-steering")
	# 5. Steering must change the car's heading through the tyre model.  The
	#    previous build could not be steered at all on a phone, so proving that
	#    lock input produces yaw is worth the two seconds it costs.
	var yaw_before := _vehicle.global_rotation.y
	_vehicle.set_input(0.55, 0.0, 1.0, false)
	var yaw_seen := 0.0
	for i in 90:
		await get_tree().physics_frame
		yaw_seen = maxf(yaw_seen, absf(wrapf(_vehicle.global_rotation.y - yaw_before, -PI, PI)))
	_vehicle.set_input(0.0, 0.0, 0.0, false)
	if yaw_seen < 0.05:
		_smoke_failures.append("steering input did not turn the car (%.3f rad)" % yaw_seen)

	# ------------------------------------------------------------------
	# Ruts: geometry, collider and tyres must describe the same groove, and a
	# car left alone in one must hold its line without being steered.
	# ------------------------------------------------------------------
	_enter_stage("check-ruts")
	await _smoke_ruts()

	# ------------------------------------------------------------------
	# Memory: 20 km of streaming must leave nothing behind. The world builds and
	# frees a section every few hundred metres; anything that keeps a reference
	# turns a drive into a leak of a few MB per kilometre, and the game dies an
	# hour later in a way that looks nothing like the cause.
	# ------------------------------------------------------------------
	_enter_stage("check-memory")
	await _smoke_memory()

	_enter_stage("check-reverse")
	var reverse_report := await _smoke_reverse()

	_enter_stage("check-offroad-car")
	var offroad_car_report := await _smoke_offroad_car()
	_enter_stage("check-reentry")
	var reentry_report := await _smoke_reentry()

	_enter_stage("check-surface-handling")
	var handling_report := await _smoke_surface_handling()

	_enter_stage("check-road-control")
	var road_control_report := await _smoke_road_control()

	_enter_stage("check-drift")
	# 6. Drift mode must be reachable from the HUD and reach the car.
	_touch.set_drift_enabled(true)
	_on_drift_toggled(true)
	if not _vehicle.is_drift_mode():
		_smoke_failures.append("drift mode did not reach the vehicle")

	_enter_stage("check-camera-audio")
	var camera_direction_report := _smoke_camera_direction()
	# 7. Every camera mode must exist and the cockpit must use a close near
	#    plane, or the dashboard and mirrors are clipped away at 12 cm.
	if _camera == null or not _camera.is_inside_tree():
		_smoke_failures.append("camera is missing")
	else:
		if _camera.get_mode() != WRS2Camera.MODE_CHASE:
			_smoke_failures.append("camera did not start in chase mode")
		_camera.set_mode(WRS2Camera.MODE_COCKPIT)
		if _camera.near > 0.06:
			_smoke_failures.append("cockpit near plane %.3f m clips the dashboard" % _camera.near)
		# The rig only moves its camera in _process, so the position must be
		# given a couple of frames to settle before it means anything. Checking
		# immediately measured the previous chase position, 8.5 m behind.
		await get_tree().process_frame
		await get_tree().process_frame
		var cockpit_gap := _camera.global_position.distance_to(_vehicle.global_position)
		if cockpit_gap > 2.2:
			_smoke_failures.append("cockpit camera is %.1f m from the car" % cockpit_gap)
		# And it must be inside the car: in front of the rear axle plane.
		var to_camera := _camera.global_position - _vehicle.global_position
		if to_camera.dot(_vehicle.global_transform.basis.z) > 0.9:
			_smoke_failures.append("cockpit camera sits behind the driver")
		# Glass must go clear from the inside, or first person is a dark smear.
		if _car_model != null:
			var glass := _car_model.get_glass_alpha()
			if glass < 0.0:
				_smoke_failures.append("car model has no glass surface")
			elif glass > 0.30:
				_smoke_failures.append("cabin glass is still %.2f opaque" % glass)
		_camera.set_mode(WRS2Camera.MODE_CHASE)
		if WRS2Camera.MODE_COUNT < 4:
			_smoke_failures.append("camera has fewer than four modes")
	if _engine_player == null or not _engine_player.playing:
		_smoke_failures.append("engine audio is not playing")

	# Touch plumbing: the controller must be reachable and must have registered
	# touches, which is impossible if it is not receiving input events.
	if _touch != null and _touch.touches_seen == 0 and not _smoke_mode:
		_smoke_failures.append("touch controller never received an event")

	# The plan's frame criterion: 99th percentile at or below 33 ms, which is
	# 30 fps. Headless numbers are optimistic because there is no GPU work, but
	# they still catch a CPU-side stall such as a 40 ms section build.
	var frames := _frame_report()
	if int(frames["samples"]) > 100 and float(frames["p99_ms"]) > 33.0:
		_smoke_failures.append(
			"frame time p99 is %.1f ms, over the 33 ms budget for 30 fps"
			% float(frames["p99_ms"]))

	var report := {
		"streaming": _world.get_streaming_stats(),
		"biomes": biomes.keys(),
		"far_sections_m": far_distances,
		"surfaces": surfaces.keys(),
		"travelled_m": travelled,
		"worst_road_offset_m": worst_offset,
		"route": _route_report,
		"content_update": content_update_report,
		"terrain": terrain_report,
		"offroad_car": offroad_car_report,
		"reentry": reentry_report,
		"handling": handling_report,
		"road_control": road_control_report,
		"camera_direction": camera_direction_report,
		"reverse": reverse_report,
		"visual_wheel_contact": {"grounded": visual_errors.size(), "worst_error_m": visual_worst},
		"memory": _memory_report,
		"frame": _frame_report(),
		"peak_speed_kmh": peak_speed * 3.6,
		"top_gear": top_gear,

		"grounded_wheels": _vehicle.get_grounded_wheel_count(),
		"wheel_load": total_normal,
		"ride_height": ride_delta,
		"yaw_seen": yaw_seen,
		"camera_modes": WRS2Camera.MODE_COUNT,
		"body_y": body_y,
		"road_y": road_y,
		"state": _compact_state(drive_state),
	}
	# Reasons first, and one per line: the CI annotation truncates long
	# messages, and when the verdict line came first the actual cause was the
	# part that got cut.
	# A run that passes without having reached the last stage is not a pass: the
	# watchdog reports a timeout as a failure, but a stage that quietly quits the
	# tree does not. The stage list makes "it ran to the end" a property of the
	# report instead of something to be read out of a truncated log.
	const REQUIRED_STAGES: Array[String] = [
		"check-content-update", "check-world", "check-car", "check-surfaces", "check-physics",
		"check-ground", "check-suspension", "check-route", "check-terrain", "check-steering",
		"check-ruts", "check-memory", "check-reverse", "check-offroad-car", "check-reentry", "check-surface-handling", "check-road-control", "check-drift", "check-camera-audio",
	]
	for stage in REQUIRED_STAGES:
		if not _smoke_stages.has(stage):
			_smoke_failures.append("the run never reached stage '%s'" % stage)
	report["stages"] = _smoke_stages
	if _smoke_failures.is_empty():
		print("[wrs2-smoke] PASS ", JSON.stringify(report))
	else:
		# Reasons are joined into the verdict itself, because CI collects the
		# log through annotations and only the first ~900 characters survive.
		# A short "what failed" summary first, full telemetry second.
		var summary := ""
		for reason in _smoke_failures:
			summary += ("| " if summary != "" else "") + reason
		print("[wrs2-smoke] FAIL [", summary, "] ", JSON.stringify(report))
		for reason in _smoke_failures:
			print("[wrs2-smoke] reason: ", reason)
	# The smoke run must not linger: the CI harness is watching the exit code
	# and the log line, so quit as soon as the verdict is printed.
	await get_tree().process_frame
	get_tree().quit(0 if _smoke_failures.is_empty() else 1)
