extends Node3D

## Bounded visual surface marks, not terrain deformation or collision geometry.
## One combined mesh for both rear wheels, rebuilt only after new segments.
const MAX_SEGMENTS := 300
const MIN_STEP := 0.32
const MAX_STEP := 3.0
const HALF_WIDTH := 0.105

var vehicle: WRS2Vehicle
var _last: Array = [null, null]
var _segments: Array = []
var _mesh_instance: MeshInstance3D

func _ready() -> void:
	_mesh_instance = MeshInstance3D.new()
	_mesh_instance.name = "SnowTrackMesh"
	# The vertices are in world space; never parent the marks to the car.
	_mesh_instance.top_level = true
	add_child(_mesh_instance)
	var material := StandardMaterial3D.new()
	material.albedo_color = Color(0.63, 0.70, 0.75)
	material.roughness = 1.0
	material.cull_mode = BaseMaterial3D.CULL_DISABLED
	_mesh_instance.material_override = material

func _physics_process(_delta: float) -> void:
	if not is_instance_valid(vehicle):
		return
	var contacts := vehicle.get_track_contacts()
	var changed := false
	for i in mini(2, contacts.size()):
		var contact: Dictionary = contacts[i]
		var surface := String(contact["surface"])
		if not bool(contact["grounded"]) or surface not in ["snow", "slush", "shoulder"]:
			_last[i] = null
			continue
		var position: Vector3 = contact["position"]
		var normal: Vector3 = contact["normal"]
		if _last[i] == null:
			_last[i] = {"position": position, "normal": normal}
			continue
		var previous: Dictionary = _last[i]
		var start: Vector3 = previous["position"]
		var distance := start.distance_to(position)
		if distance > MAX_STEP:
			_last[i] = {"position": position, "normal": normal}
			continue
		if distance < MIN_STEP:
			continue
		var tangent := (position - start).normalized()
		var sideways := tangent.cross(normal).normalized() * HALF_WIDTH
		if sideways.length_squared() < 0.001:
			continue
		var lift := normal * 0.025
		var prior_lift: Vector3 = (previous["normal"] as Vector3) * 0.025
		_segments.append([start - sideways + prior_lift, start + sideways + prior_lift,
			position - sideways + lift, position + sideways + lift, normal])
		if _segments.size() > MAX_SEGMENTS:
			_segments.pop_front()
		_last[i] = {"position": position, "normal": normal}
		changed = true
	if changed:
		_rebuild()

func _rebuild() -> void:
	var vertices := PackedVector3Array()
	var normals := PackedVector3Array()
	for segment: Array in _segments:
		for index in [0, 2, 1, 1, 2, 3]:
			vertices.append(segment[index])
			normals.append(segment[4])
	var arrays: Array = []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = vertices
	arrays[Mesh.ARRAY_NORMAL] = normals
	var mesh := ArrayMesh.new()
	if not vertices.is_empty():
		mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	_mesh_instance.mesh = mesh

func clear() -> void:
	_segments.clear()
	_last = [null, null]
	if is_instance_valid(_mesh_instance):
		_mesh_instance.mesh = null

func segment_count() -> int:
	return _segments.size()
