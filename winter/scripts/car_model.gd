class_name WRS2CarModel
extends RefCounted

## Loads a car GLB from the Nitches asset set and makes it drivable.
##
## The model is authored in Blender axes: +Z forward, +Y up, ground at y=0, and
## the front bumper at z=+2.31 (verified against the Headlight primitive, which
## spans z 1.80..2.15 while TailLight sits at z -2.01..-0.58).
## Godot's convention is -Z forward, so the model is rotated 180 degrees.
##
## The GLB also has zero embedded images: every material is flat PBR. That is
## fine for paint and rubber, but glass, lights and chrome need proper settings
## or the car reads as a toy, so `_upgrade_material` fixes the important ones by
## name.
##
## Wheel nodes are split: `Wheel_*_Spin` holds the tyre+rim mesh and its parent
## `Wheel_*` carries the suspension position. Spinning the inner node keeps the
## hub centred and lets the front wheels steer without touching the mesh.

const MODEL_PATH := "res://assets/cars/car.glb"

## Metres: the real car is 4.43 m long and 1.97 m wide.
const WHEEL_RADIUS := 0.335
const WHEEL_NODE_NAMES := ["Wheel_FL", "Wheel_FR", "Wheel_RL", "Wheel_RR"]

var root: Node3D
var spin_nodes: Array[Node3D] = []
## Glass materials, kept so the cockpit view can make them see-through.
var _glass_materials: Array[StandardMaterial3D] = []
var _glass_inside := false
var steer_nodes: Array[Node3D] = []
var _wheel_mounts: Dictionary = {}
var _wheel_rest_heights: Dictionary = {}
# Radius of the actual imported rubber mesh, measured from its local AABB.
const VISUAL_WHEEL_RADIUS := 0.313374
var _spin_angle := 0.0
var _steer_angle := 0.0

static var _cached_scene: PackedScene


## Returns a ready-to-drive visual, or null when the asset is missing.
func load_model() -> bool:
	if _cached_scene == null:
		if not ResourceLoader.exists(MODEL_PATH):
			push_error("WRS-2 car model is missing: " + MODEL_PATH)
			return false
		_cached_scene = load(MODEL_PATH) as PackedScene
		if _cached_scene == null:
			push_error("WRS-2 car model did not load as a scene: " + MODEL_PATH)
			return false

	root = _cached_scene.instantiate() as Node3D
	if root == null:
		return false
	root.name = "CarVisual"
	# Blender +Z forward -> Godot -Z forward.
	root.rotation_degrees = Vector3(0.0, 180.0, 0.0)

	_collect_wheels(root)
	_upgrade_materials(root)
	return true


func _collect_wheels(node: Node) -> void:
	var node_name := String(node.name)
	if node_name.begins_with("Wheel_") and node_name.ends_with("_Spin"):
		if node is Node3D:
			spin_nodes.append(node as Node3D)
			var parent := node.get_parent()
			if parent is Node3D:
				# FL/RL are on +X in Blender, which becomes -X after the flip.
				steer_nodes.append(parent as Node3D)
				_wheel_mounts[String(parent.name)] = parent as Node3D
				_wheel_rest_heights[String(parent.name)] = (parent as Node3D).position.y
	for child in node.get_children():
		_collect_wheels(child)


func _upgrade_materials(node: Node) -> void:
	if node is MeshInstance3D:
		var mesh_instance := node as MeshInstance3D
		var mesh := mesh_instance.mesh
		if mesh != null:
			for surface in mesh.get_surface_count():
				var source := mesh.surface_get_material(surface)
				var upgraded := _upgrade_material(source)
				if upgraded != null:
					mesh_instance.set_surface_override_material(surface, upgraded)
	for child in node.get_children():
		_upgrade_materials(child)


## Turns the flat GLB materials into something that reads as a real car.
func _upgrade_material(source: Material) -> Material:
	if source == null:
		return null
	var base := source as BaseMaterial3D
	if base == null:
		return null
	var mat_name := String(source.resource_name)
	var upgraded := StandardMaterial3D.new()
	upgraded.albedo_color = base.albedo_color
	upgraded.roughness = base.roughness
	upgraded.metallic = base.metallic
	upgraded.albedo_texture = base.albedo_texture
	upgraded.normal_enabled = base.normal_enabled
	upgraded.normal_texture = base.normal_texture

	match mat_name:
		"GlassWindow":
			# Real automotive glass: dark, glossy, slightly transparent, and
			# double-sided so you see the interior through it.
			upgraded.albedo_color = Color(0.045, 0.06, 0.085, 0.62)
			upgraded.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
			upgraded.roughness = 0.03
			upgraded.metallic = 0.0
			upgraded.clearcoat_enabled = true
			upgraded.clearcoat = 1.0
			upgraded.cull_mode = BaseMaterial3D.CULL_DISABLED
		"Paint":
			# Car paint is a clearcoat over a metallic base: the second specular
			# lobe is what makes it look wet rather than plastic.
			upgraded.metallic = 0.62
			upgraded.roughness = 0.24
			upgraded.clearcoat_enabled = true
			upgraded.clearcoat = 0.95
			upgraded.clearcoat_roughness = 0.06
			upgraded.rim_enabled = true
			upgraded.rim = 0.18
		"Chrome", "RimMetal":
			upgraded.metallic = 1.0
			upgraded.roughness = 0.14
		"Headlight":
			upgraded.metallic = 0.25
			upgraded.roughness = 0.05
			upgraded.emission_enabled = true
			upgraded.emission = Color(0.86, 0.92, 1.0)
			upgraded.emission_energy_multiplier = 0.35
		"TailLight":
			upgraded.metallic = 0.2
			upgraded.roughness = 0.12
			upgraded.emission_enabled = true
			upgraded.emission = Color(1.0, 0.10, 0.06)
			upgraded.emission_energy_multiplier = 0.55
		"TireRubber":
			upgraded.roughness = 0.95
			upgraded.metallic = 0.0
		"BrakeDisc":
			upgraded.metallic = 0.9
			upgraded.roughness = 0.42
		_:
			pass
	upgraded.resource_name = mat_name
	return upgraded


## Called when the camera enters or leaves the cabin.  Looking out through a
## 62% opaque tint is unusable in first person, so the same material becomes
## almost clear from the inside.  Everything else about the glass is unchanged.
##
## The material list is discovered lazily by walking the imported tree rather
## than registered while materials are upgraded: the upgrade pass names objects
## "GlassWindow", but an imported GLB is free to rename them, and when it did
## the list was simply empty and the check reported fully opaque glass.
func set_glass_view(inside: bool) -> void:
	if inside == _glass_inside:
		return
	_glass_inside = inside
	if _glass_materials.is_empty():
		_collect_glass(root)
	for material in _glass_materials:
		if inside:
			material.albedo_color = Color(0.10, 0.13, 0.17, 0.14)
			material.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
		else:
			material.albedo_color = Color(0.045, 0.06, 0.085, 0.62)
			material.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA


## Finds every glass material in the model, by name and by alpha.
func _collect_glass(node: Node) -> void:
	if node == null:
		return
	if node is MeshInstance3D:
		var mesh_instance := node as MeshInstance3D
		var mesh := mesh_instance.mesh
		if mesh != null:
			for surface in mesh.get_surface_count():
				var material := mesh_instance.get_surface_override_material(surface)
				if material == null:
					material = mesh.surface_get_material(surface)
				var standard := material as StandardMaterial3D
				if standard == null:
					continue
				var name_lower := String(standard.resource_name).to_lower()
				if name_lower.contains("glass") or name_lower.contains("window") \
						or name_lower.contains("windshield"):
					if not _glass_materials.has(standard):
						_glass_materials.append(standard)
	for child in node.get_children():
		_collect_glass(child)


## Alpha of the glass material, for the smoke test.
func get_glass_alpha() -> float:
	if _glass_materials.is_empty():
		_collect_glass(root)
	if _glass_materials.is_empty():
		# No glass surface in the model at all: the check must not fail on
		# something that does not exist, it should say so separately.
		return -1.0
	return _glass_materials[0].albedo_color.a


## World-space length/width of the loaded body, used to size the collider.
func measure() -> Vector3:
	if root == null:
		return Vector3(4.43, 1.25, 1.97)
	var box := _combined_aabb(root, Transform3D.IDENTITY)
	return box.size


func _combined_aabb(node: Node, transform_in: Transform3D) -> AABB:
	var box := AABB()
	var has_box := false
	if node is Node3D:
		var node3d := node as Node3D
		var local := Transform3D(node3d.transform.basis, node3d.transform.origin)
		var node_transform := transform_in * local
		if node3d is MeshInstance3D:
			var mesh_instance := node3d as MeshInstance3D
			if mesh_instance.mesh != null:
				var local_box := node_transform * mesh_instance.mesh.get_aabb()
				box = local_box
				has_box = true
		for child in node3d.get_children():
			var child_box := _combined_aabb(child, node_transform)
			if child_box.size.length_squared() > 0.0:
				box = box.merge(child_box) if has_box else child_box
				has_box = true
	else:
		for child in node.get_children():
			var child_box := _combined_aabb(child, transform_in)
			if child_box.size.length_squared() > 0.0:
				box = box.merge(child_box) if has_box else child_box
				has_box = true
	return box


## The source GLB has its tyres resting on y=0, but the physics body's origin
## is above the ground. Align the body at the suspension's static ride height.
func align_to_ride_height(ride_height: float) -> void:
	if root != null:
		root.position.y = -ride_height


## Each visible hub follows its corresponding physics strut, including droop.
## The GLB is authored with tyre bottoms at y=0, and root is positioned at the
## physics contact height, so static_length - length preserves that alignment.
func set_wheel_suspension(name: String, length: float, static_length: float) -> void:
	if not _wheel_mounts.has(name):
		return
	var node: Node3D = _wheel_mounts[name]
	node.position.y = float(_wheel_rest_heights[name]) + static_length - length


func wheel_bottom(name: String, up: Vector3) -> Vector3:
	if not _wheel_mounts.has(name):
		return Vector3.INF
	var node: Node3D = _wheel_mounts[name]
	return node.global_position - up * VISUAL_WHEEL_RADIUS


## Animates wheels: `spin_mps` is the ground speed along the car's forward axis,
## `steer` is -1..1.  Front wheels turn, all four roll.
func update_wheels(delta: float, spin_mps: float, steer: float) -> void:
	_spin_angle = wrapf(_spin_angle - (spin_mps / WHEEL_RADIUS) * delta, -TAU, TAU)
	_steer_angle = lerpf(_steer_angle, steer * 0.52, clampf(delta * 11.0, 0.0, 1.0))
	for node in spin_nodes:
		var basis := Basis.from_euler(Vector3(_spin_angle, 0.0, 0.0))
		node.transform.basis = basis
	# Front wheels are the first two collected (FL, FR).
	for i in mini(2, steer_nodes.size()):
		var node: Node3D = steer_nodes[i]
		node.rotation.y = -_steer_angle


func get_wheel_count() -> int:
	return spin_nodes.size()
