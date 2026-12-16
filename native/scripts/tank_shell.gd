class_name TankShell
extends RigidBody3D

## 0.3.35 Tank shell — kinetic penetrator with realistic ballistics.
## Travels with muzzle velocity, drops under gravity, leaves a short
## procedural trail, and spawns an impact flash + sparks on hit.

var damage := 600
var lifetime_s := 8.0
var _spawn_time := 0.0

func _ready() -> void:
	_spawn_time = Time.get_ticks_msec() / 1000.0
	mass = 8.0
	physics_interpolation_mode = Node.PHYSICS_INTERPOLATION_MODE_ON
	continuous_cd = true
	contact_monitor = true
	max_contacts_reported = 1
	collision_layer = 4
	collision_mask = 1 | 2
	# RigidBody3D.gravity_scale is a built-in property; the shell keeps the
	# engine default and the ballistic drop comes from the physics engine.
	gravity_scale = 1.0
	linear_damp = 0.02
	angular_damp = 0.0
	body_entered.connect(_on_body_entered)
	# Despawn after lifetime.
	var t := Timer.new()
	t.one_shot = true
	t.wait_time = lifetime_s
	t.timeout.connect(func() -> void: queue_free())
	add_child(t)
	t.start()

func _physics_process(delta: float) -> void:
	# Lifetime.
	if (Time.get_ticks_msec() / 1000.0) - _spawn_time > lifetime_s:
		queue_free()
		return
	# Short procedural trail behind the shell (spawn-and-forget, timer cleans up).
	if (Time.get_ticks_msec() / 1000.0) - _spawn_time > 0.05:
		var trail := Node3D.new()
		trail.global_position = global_position
		var mesh := MeshInstance3D.new()
		mesh.mesh = SphereMesh.new()
		mesh.mesh.size = Vector3(0.05, 0.05, 0.05)
		trail.add_child(mesh)
		var fade_t := Timer.new()
		fade_t.one_shot = true
		fade_t.wait_time = 0.15
		fade_t.timeout.connect(func() -> void: trail.queue_free())
		trail.add_child(fade_t)
		fade_t.start()
		get_tree().get_current_scene().add_child(trail)

func _on_body_entered(body: Node3D) -> void:
	# Apply damage if the hit body has a take_damage interface.
	if body.has_method("take_damage"):
		body.take_damage(damage)
	# Impact flash + sparks (procedural, no heavy assets).
	var pos := global_position
	var flash := Node3D.new()
	flash.global_position = pos
	var mesh := MeshInstance3D.new()
	mesh.mesh = SphereMesh.new()
	mesh.mesh.size = Vector3(0.7, 0.7, 0.7)
	flash.add_child(mesh)
	var fade_t := Timer.new()
	fade_t.one_shot = true
	fade_t.wait_time = 0.25
	fade_t.timeout.connect(func() -> void: flash.queue_free())
	flash.add_child(fade_t)
	fade_t.start()
	get_tree().get_current_scene().add_child(flash)
	# Sparks.
	for i in range(4):
		var spark := Node3D.new()
		spark.global_position = pos + Vector3(randf_range(-0.4, 0.4), randf_range(-0.4, 0.4), randf_range(-0.4, 0.4))
		var s_mesh := MeshInstance3D.new()
		s_mesh.mesh = SphereMesh.new()
		s_mesh.mesh.size = Vector3(0.08, 0.08, 0.08)
		spark.add_child(s_mesh)
		var s_t := Timer.new()
		s_t.one_shot = true
		s_t.wait_time = 0.12
		s_t.timeout.connect(func() -> void: spark.queue_free())
		spark.add_child(s_t)
		s_t.start()
		get_tree().get_current_scene().add_child(spark)
	queue_free()
