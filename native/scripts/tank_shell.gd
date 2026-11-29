class_name TankShell
extends RigidBody3D

## 0.3.34 Tank shell — kinetic penetrator fired from the tank cannon.
## Travels in a straight line at muzzle velocity, applies impact damage
## on hit, then despawns after a short lifetime.

var damage := 600
var lifetime_s := 5.0
var _spawn_time := 0.0

func _ready() -> void:
	_spawn_time = Time.get_ticks_msec() / 1000.0
	mass = 10.0
	physics_interpolation_mode = Node.PHYSICS_INTERPOLATION_MODE_ON
	continuous_cd = true
	contact_monitor = true
	max_contacts_reported = 1
	collision_layer = 4
	collision_mask = 1 | 2
	body_entered.connect(_on_body_entered)
	# Despawn after lifetime.
	var t := Timer.new()
	t.one_shot = true
	t.wait_time = lifetime_s
	t.timeout.connect(func() -> void: queue_free())
	add_child(t)
	t.start()

func _physics_process(delta: float) -> void:
	if (Time.get_ticks_msec() / 1000.0) - _spawn_time > lifetime_s:
		queue_free()

func _on_body_entered(body: Node3D) -> void:
	# Apply damage if the hit body has a take_damage interface.
	if body.has_method("take_damage"):
		body.take_damage(damage)
	# Spawn a small impact flash.
	var flash := Node3D.new()
	flash.global_position = global_position
	var mesh := MeshInstance3D.new()
	mesh.mesh = SphereMesh.new()
	mesh.mesh.size = Vector3(0.6, 0.6, 0.6)
	flash.add_child(mesh)
	var t := Timer.new()
	t.one_shot = true
	t.wait_time = 0.25
	t.timeout.connect(func() -> void: flash.queue_free())
	flash.add_child(t)
	t.start()
	get_tree().get_current_scene().add_child(flash)
	queue_free()
