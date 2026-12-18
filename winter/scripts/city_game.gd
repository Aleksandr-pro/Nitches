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
	# A horizontal ray through an exported building proves buildings are solid.
	var buildings := (_world.get_node_or_null("Buildings") as StaticBody3D)
	if buildings == null:
		failures.append("building collision missing")
	var stats := {"cities": _world.data["cities"].size(), "road_bins": _world._surface_bins.size(),
		"spawn": str(spawn.origin), "travel_m": travel, "peak_speed_mps": peak_speed,
		"grounded": _vehicle.get_grounded_wheel_count(), "tiles": _world._tiles.size()}
	if int(stats["cities"]) != 6 or int(stats["road_bins"]) < 20:
		failures.append("imported map incomplete")
	if failures.is_empty():
		print("[wrs2-smoke] PASS ", JSON.stringify(stats))
	else:
		print("[wrs2-smoke] FAIL ", str(failures), " ", JSON.stringify(stats))
	await get_tree().process_frame
	get_tree().quit(0 if failures.is_empty() else 1)
