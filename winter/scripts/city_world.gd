class_name WRS2CityWorld
extends Node3D

## Geometry and instances extracted from the supplied Three.js map, not its
## vehicle, controls or game modes. Terrain collision is streamed in tiles.
const ROOT := "res://assets/city/"
const GRID := 1280
const SIDE := 1281
const CELL := 6.25
const TILE := 500.0
# Same 6.25 m spacing as the source height field: decimating to 12.5 m can
# lift coarse terrain above a carved mountain road and bury its collider.
const TILE_STEPS := 80
const ACTIVE_RADIUS := 2
var _heights := PackedFloat32Array()
var _road_dirt := PackedByteArray()
var data: Dictionary
var _textures := {}
var _tiles := {}
var _pending: Array[Vector2i] = []
var _last_tile := Vector2i(-100, -100)
var _surface_bins := {}
var _cities: Array = []
var _ground_material: Material
var _tree_bins := {}
var building_probe: Dictionary = {}
var _sun: DirectionalLight3D
var _water: MeshInstance3D

func build() -> bool:
	var hbytes := FileAccess.get_file_as_bytes(ROOT + "heights.bin")
	if hbytes.size() != SIDE * SIDE * 4:
		push_error("City map: missing or invalid height field")
		return false
	_heights = hbytes.to_float32_array()
	_road_dirt = FileAccess.get_file_as_bytes(ROOT + "road_dirt.bin")
	if _road_dirt.size() != SIDE * SIDE:
		push_error("City map: missing or invalid road dirt mask")
		return false
	var text := FileAccess.get_file_as_string(ROOT + "map.json")
	var parsed: Variant = JSON.parse_string(text)
	if not parsed is Dictionary:
		push_error("City map: missing or invalid map.json")
		return false
	data = parsed
	_cities = data.get("cities", [])
	if _cities.is_empty():
		push_error("City map: no cities")
		return false
	_load_textures()
	_environment()
	_index_roads()
	_build_roads()
	_build_city()
	_index_trees()
	_build_nature()
	data.erase("nature")
	data.erase("buildings")
	data.erase("roads")
	var start := spawn_transform().origin
	_ensure_area(start, true)
	return true

func _load_textures() -> void:
	var manifest: Variant = JSON.parse_string(FileAccess.get_file_as_string(ROOT + "textures.json"))
	if not manifest is Dictionary:
		return
	for name in manifest:
		var dims: Array = manifest[name]
		var bytes := FileAccess.get_file_as_bytes(ROOT + String(name) + ".rgba")
		if bytes.size() != int(dims[0]) * int(dims[1]) * 4:
			push_error("City map: missing texture " + String(name))
			continue
		var image := Image.create_from_data(int(dims[0]), int(dims[1]), false, Image.FORMAT_RGBA8, bytes)
		image.generate_mipmaps()
		_textures[name] = ImageTexture.create_from_image(image)

func _material(colour: Color, texture_name: String = "") -> StandardMaterial3D:
	var mat := StandardMaterial3D.new()
	mat.albedo_color = colour
	mat.roughness = 0.94
	mat.cull_mode = BaseMaterial3D.CULL_DISABLED
	if _textures.has(texture_name):
		mat.albedo_texture = _textures[texture_name]
		mat.texture_filter = BaseMaterial3D.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS
	return mat

func _environment() -> void:
	var env := Environment.new()
	env.background_mode = Environment.BG_SKY
	var sky := Sky.new()
	var atmosphere := ProceduralSkyMaterial.new()
	atmosphere.sky_top_color = Color(0.22, 0.46, 0.76)
	atmosphere.sky_horizon_color = Color(0.70, 0.82, 0.90)
	atmosphere.ground_bottom_color = Color(0.25, 0.28, 0.24)
	sky.sky_material = atmosphere
	env.sky = sky
	env.ambient_light_source = Environment.AMBIENT_SOURCE_SKY
	env.ambient_light_energy = 0.8
	env.tonemap_mode = Environment.TONE_MAPPER_FILMIC
	env.fog_enabled = true
	env.fog_density = 0.0006
	env.fog_light_color = Color(0.69, 0.80, 0.88)
	var environment := WorldEnvironment.new()
	environment.environment = env
	add_child(environment)
	_sun = DirectionalLight3D.new()
	_sun.rotation_degrees = Vector3(-47.0, -32.0, 0.0)
	_sun.light_energy = 1.15
	_sun.shadow_enabled = true
	add_child(_sun)
	var plane := PlaneMesh.new()
	plane.size = Vector2(8000.0, 8000.0)
	_water = MeshInstance3D.new()
	_water.mesh = plane
	_water.position.y = 0.0
	var water_mat := _material(Color(0.18, 0.43, 0.53))
	water_mat.roughness = 0.22
	water_mat.metallic = 0.15
	_water.material_override = water_mat
	add_child(_water)

func spawn_transform() -> Transform3D:
	var city: Dictionary = _cities[0]
	var x := float(city["cx"]) - 100.0
	var z := float(city["oz"]) + roundf(float(city["nz"]) / 2.0) * 100.0
	# Face along the city street (+X).
	return Transform3D(Basis.looking_at(Vector3.RIGHT, Vector3.UP), Vector3(x, float(city["y"]) + 0.85, z))

func height_at(x: float, z: float) -> float:
	var gx := clampf((x + 4000.0) / CELL, 0.0, 1279.999)
	var gz := clampf((z + 4000.0) / CELL, 0.0, 1279.999)
	var ix := int(gx)
	var iz := int(gz)
	var fx := gx - ix
	var fz := gz - iz
	var k := iz * SIDE + ix
	return lerpf(lerpf(_heights[k], _heights[k + 1], fx), lerpf(_heights[k + SIDE], _heights[k + SIDE + 1], fx), fz)

func _tile_for(p: Vector3) -> Vector2i:
	return Vector2i(clampi(int(floor((p.x + 4000.0) / TILE)), 0, 15), clampi(int(floor((p.z + 4000.0) / TILE)), 0, 15))

func update_streaming(p: Vector3) -> void:
	_ensure_area(p, false)
	if not _pending.is_empty():
		var next: Vector2i = _pending.pop_front()
		if not _tiles.has(next):
			_build_terrain(next)

func _ensure_area(p: Vector3, immediate: bool) -> void:
	var tile := _tile_for(p)
	if tile != _last_tile or immediate:
		_last_tile = tile
		_pending.clear()
		for key: Vector2i in _tiles.keys():
			if absi(key.x - tile.x) > ACTIVE_RADIUS or absi(key.y - tile.y) > ACTIVE_RADIUS:
				(_tiles[key] as Node).queue_free()
				_tiles.erase(key)
		# Nearest first. Immediate 3x3 collision prevents falling on spawn/reset.
		for ring in range(ACTIVE_RADIUS + 1):
			for dz in range(-ring, ring + 1):
				for dx in range(-ring, ring + 1):
					if maxi(absi(dx), absi(dz)) != ring:
						continue
					var key := tile + Vector2i(dx, dz)
					if key.x < 0 or key.x > 15 or key.y < 0 or key.y > 15 or _tiles.has(key):
						continue
					if immediate and ring <= 1:
						_build_terrain(key)
					else:
						_pending.append(key)

func _terrain_material() -> ShaderMaterial:
	# The source map blends grass, rock, beach and mountain snow by height and
	# slope. Keep that composition instead of painting the whole island green.
	var shader := Shader.new()
	shader.code = """
shader_type spatial;
render_mode cull_disabled;
uniform sampler2D grass_tex : source_color, repeat_enable, filter_linear_mipmap;
uniform sampler2D rock_tex : source_color, repeat_enable, filter_linear_mipmap;
uniform sampler2D sand_tex : source_color, repeat_enable, filter_linear_mipmap;
uniform sampler2D dirt_tex : source_color, repeat_enable, filter_linear_mipmap;
varying float road_dirt;
varying vec3 world_pos;
varying float upness;
void vertex() {
  road_dirt = COLOR.a;
  world_pos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
  upness = normalize(MODEL_NORMAL_MATRIX * NORMAL).y;
}
void fragment() {
  vec3 grass = texture(grass_tex, world_pos.xz / 35.0).rgb;
  vec3 rock = texture(rock_tex, world_pos.xz / 40.0).rgb;
  vec3 sand = texture(sand_tex, world_pos.xz / 28.0).rgb;
  vec3 dirt = texture(dirt_tex, world_pos.xz / 19.0).rgb;
  grass = mix(grass, dirt, road_dirt * 0.55);
  float rock_weight = max(1.0 - smoothstep(0.66, 0.86, upness), smoothstep(250.0, 400.0, world_pos.y) * 0.65);
  float sand_weight = 1.0 - smoothstep(1.6, 4.2, world_pos.y);
  float snow_weight = smoothstep(420.0, 480.0, world_pos.y) * smoothstep(0.55, 0.82, upness);
  ALBEDO = mix(mix(mix(grass, rock, rock_weight), sand, sand_weight), vec3(0.85, 0.89, 0.93), snow_weight);
  ROUGHNESS = 0.96;
}
"""
	var mat := ShaderMaterial.new()
	mat.shader = shader
	mat.set_shader_parameter("grass_tex", _textures.get("grass"))
	mat.set_shader_parameter("rock_tex", _textures.get("rock"))
	mat.set_shader_parameter("sand_tex", _textures.get("sand"))
	mat.set_shader_parameter("dirt_tex", _textures.get("dirt"))
	return mat


func _build_terrain(tile: Vector2i) -> void:
	var root := Node3D.new()
	root.name = "Terrain_%d_%d" % [tile.x, tile.y]
	var vertices := PackedVector3Array()
	var normals := PackedVector3Array()
	var uvs := PackedVector2Array()
	var colours := PackedColorArray()
	var indices := PackedInt32Array()
	var count := TILE_STEPS + 1
	for z in count:
		for x in count:
			var px := -4000.0 + tile.x * TILE + x * (TILE / TILE_STEPS)
			var pz := -4000.0 + tile.y * TILE + z * (TILE / TILE_STEPS)
			var y := height_at(px, pz)
			var nx := height_at(px - CELL, pz) - height_at(px + CELL, pz)
			var nz := height_at(px, pz - CELL) - height_at(px, pz + CELL)
			var n := Vector3(nx, CELL * 2.0, nz).normalized()
			vertices.append(Vector3(px, y, pz))
			normals.append(n)
			uvs.append(Vector2(px / 35.0, pz / 35.0))
			var c := Color(1.0, 1.0, 1.0)
			if y < 4.0:
				c = Color(1.8, 1.5, 1.05)
			elif n.y < 0.78 or y > 260.0:
				c = Color(1.5, 1.45, 1.4)
			c.a = float(_dirt_mask_at(px, pz))
			colours.append(c)
	indices.resize(TILE_STEPS * TILE_STEPS * 6)
	var ii := 0
	for z in TILE_STEPS:
		for x in TILE_STEPS:
			var a := z * count + x
			var b := a + 1
			var c := a + count
			var d := c + 1
			indices[ii] = a
			indices[ii + 1] = c
			indices[ii + 2] = b
			indices[ii + 3] = b
			indices[ii + 4] = c
			indices[ii + 5] = d
			ii += 6
	var arrays: Array = []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = vertices
	arrays[Mesh.ARRAY_NORMAL] = normals
	arrays[Mesh.ARRAY_TEX_UV] = uvs
	arrays[Mesh.ARRAY_COLOR] = colours
	arrays[Mesh.ARRAY_INDEX] = indices
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	if _ground_material == null:
		_ground_material = _terrain_material()
	var visual := MeshInstance3D.new()
	visual.mesh = mesh
	visual.material_override = _ground_material
	root.add_child(visual)
	var faces := PackedVector3Array()
	faces.resize(indices.size())
	for i in indices.size():
		faces[i] = vertices[indices[i]]
	_add_collision(root, faces, "Ground")
	_add_tree_colliders(root, tile)
	add_child(root)
	_tiles[tile] = root

func _add_collision(parent: Node, faces: PackedVector3Array, label: String) -> void:
	if faces.is_empty():
		return
	var body := StaticBody3D.new()
	body.name = label
	body.collision_layer = 1
	body.collision_mask = 0
	var shape := ConcavePolygonShape3D.new()
	shape.set_faces(faces)
	shape.backface_collision = true
	var collision := CollisionShape3D.new()
	collision.shape = shape
	body.add_child(collision)
	parent.add_child(body)

func _geometry(raw: Dictionary) -> ArrayMesh:
	var positions: Array = raw.get("positions", [])
	var source_normals: Array = raw.get("normals", [])
	var source_uv: Array = raw.get("uv", [])
	var source_colours: Array = raw.get("colours", [])
	var source_indices: Array = raw.get("indices", [])
	var vertices := PackedVector3Array()
	var normals := PackedVector3Array()
	var uvs := PackedVector2Array()
	var colours := PackedColorArray()
	var indices := PackedInt32Array()
	for i in range(0, positions.size(), 3):
		vertices.append(Vector3(positions[i], positions[i + 1], positions[i + 2]))
		if source_normals.size() == positions.size():
			normals.append(Vector3(source_normals[i], source_normals[i + 1], source_normals[i + 2]))
		if source_colours.size() == positions.size():
			colours.append(Color(source_colours[i], source_colours[i + 1], source_colours[i + 2]))
	for i in range(0, source_uv.size(), 2):
		uvs.append(Vector2(source_uv[i], source_uv[i + 1]))
	for value in source_indices:
		indices.append(int(value))
	var arrays: Array = []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = vertices
	if normals.size() == vertices.size():
		arrays[Mesh.ARRAY_NORMAL] = normals
	if uvs.size() == vertices.size():
		arrays[Mesh.ARRAY_TEX_UV] = uvs
	if colours.size() == vertices.size():
		arrays[Mesh.ARRAY_COLOR] = colours
	if not indices.is_empty():
		arrays[Mesh.ARRAY_INDEX] = indices
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	return mesh

func _build_roads() -> void:
	for raw: Dictionary in data["roads"]:
		var type := String(raw["type"])
		var mesh := _geometry(raw)
		var visual := MeshInstance3D.new()
		visual.name = "Road_" + type
		visual.mesh = mesh
		var tint := Color.WHITE
		var tex := type
		if type == "crosswalk":
			tint = Color(0.90, 0.90, 0.87)
			tex = ""
		elif type == "park":
			tint = Color(0.75, 0.85, 0.61)
			tex = "grass"
		visual.material_override = _material(tint, tex)
		add_child(visual)
		# Markings do not add a second physical surface.
		if type != "crosswalk":
			_add_collision(self, mesh.get_faces(), "RoadCollider_" + type)

func _roof_mesh() -> ArrayMesh:
	var a := Vector3(-0.5, 0, -0.5)
	var b := Vector3(0.5, 0, -0.5)
	var c := Vector3(0.5, 0, 0.5)
	var d := Vector3(-0.5, 0, 0.5)
	var e := Vector3(-0.5, 1, 0)
	var f := Vector3(0.5, 1, 0)
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	for v in [a, e, f, a, f, b, d, f, e, d, c, f, a, d, e, b, f, c]:
		st.add_vertex(v)
	st.generate_normals()
	return st.commit()

func _instance_transform(values: Array, offset_y: float = 0.0) -> Transform3D:
	var pos := Vector3(values[0], values[1] + offset_y, values[2])
	var scale := Vector3(values[3], values[4], values[5])
	var q := Quaternion(values[6], values[7], values[8], values[9])
	return Transform3D(Basis(q).scaled(scale), pos)

func _multimesh(parent: Node, source: Array, mesh: Mesh, material: Material, offset_box: bool = false) -> void:
	if source.is_empty():
		return
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.use_colors = true
	mm.mesh = mesh
	mm.instance_count = source.size()
	for i in source.size():
		var values: Array = source[i]
		var offset := float(values[4]) * 0.5 if offset_box else 0.0
		mm.set_instance_transform(i, _instance_transform(values, offset))
		mm.set_instance_color(i, Color(values[10], values[11], values[12]))
	var instance := MultiMeshInstance3D.new()
	instance.multimesh = mm
	instance.material_override = material
	parent.add_child(instance)

func _build_city() -> void:
	var box := BoxMesh.new()
	var roof := _roof_mesh()
	var mat := _material(Color.WHITE, "facade")
	mat.vertex_color_use_as_albedo = true
	var roof_mat := _material(Color.WHITE)
	roof_mat.vertex_color_use_as_albedo = true
	var building_faces := PackedVector3Array()
	var box_faces := box.get_faces()
	for group: Dictionary in data["buildings"]:
		var kind := String(group["type"])
		var instances: Array = group["instances"]
		_multimesh(self, instances, roof if kind == "roof" else box, roof_mat if kind == "roof" else mat, kind != "roof")
		if kind != "building":
			continue
		for values: Array in instances:
			if building_probe.is_empty():
				building_probe = {"position": Vector3(values[0], values[1], values[2]), "scale": Vector3(values[3], values[4], values[5])}
			var transform := _instance_transform(values, float(values[4]) * 0.5)
			for v in box_faces:
				building_faces.append(transform * v)
	_add_collision(self, building_faces, "Buildings")

func _index_trees() -> void:
	# Near the car, tree trunks get one batched collider per terrain tile.
	# Visual trees remain instanced; no individual scene node per tree.
	for group: Dictionary in data["nature"]:
		if String(group["type"]) not in ["pine", "broadleaf"]:
			continue
		for values: Array in group["instances"]:
			var p := Vector3(values[0], values[1], values[2])
			var tile := _tile_for(p)
			if not _tree_bins.has(tile):
				_tree_bins[tile] = []
			_tree_bins[tile].append([p, float(values[3]), float(values[4])])

func _add_tree_colliders(root: Node3D, tile: Vector2i) -> void:
	var trees: Array = _tree_bins.get(tile, [])
	if trees.is_empty():
		return
	var box := BoxMesh.new()
	var cube := box.get_faces()
	var faces := PackedVector3Array()
	faces.resize(cube.size() * trees.size())
	var cursor := 0
	for tree: Array in trees:
		var p: Vector3 = tree[0]
		var width := maxf(0.35, float(tree[1]) * 1.05)
		var h := maxf(2.0, float(tree[2]) * 4.0)
		var t := Transform3D(Basis.from_scale(Vector3(width, h, width)), p + Vector3.UP * (h * 0.5))
		for v in cube:
			faces[cursor] = t * v
			cursor += 1
	_add_collision(root, faces, "TreeTrunks")

func _build_nature() -> void:
	var prototype: Dictionary = data["prototypes"]
	var meshes := {"pine": _geometry(prototype["pine"]), "broadleaf": _geometry(prototype["broadleaf"])}
	var rock := SphereMesh.new()
	rock.radius = 1.0
	rock.height = 1.4
	rock.radial_segments = 6
	rock.rings = 3
	var bush := SphereMesh.new()
	bush.radius = 1.0
	bush.height = 1.4
	bush.radial_segments = 6
	bush.rings = 3
	meshes["rock"] = rock
	meshes["bush"] = bush
	var tree_mat := _material(Color.WHITE)
	tree_mat.vertex_color_use_as_albedo = true
	var rock_mat := _material(Color(0.55, 0.54, 0.50))
	rock_mat.vertex_color_use_as_albedo = true
	var bush_mat := _material(Color(0.22, 0.42, 0.15))
	bush_mat.vertex_color_use_as_albedo = true
	for group: Dictionary in data["nature"]:
		var kind := String(group["type"])
		var mat: Material = tree_mat if kind in ["pine", "broadleaf"] else (rock_mat if kind == "rock" else bush_mat)
		# One island-wide MultiMesh is always visible when any part of its
		# bounding box is on screen. Bin instances so frustum culling can
		# reject off-screen scenery without removing any source objects.
		var bins := {}
		for values: Array in group["instances"]:
			var key := _tile_for(Vector3(float(values[0]), 0.0, float(values[2])))
			if not bins.has(key):
				bins[key] = []
			bins[key].append(values)
		for key: Vector2i in bins:
			_multimesh(self, bins[key], meshes[kind], mat)

func _index_roads() -> void:
	for chain: Dictionary in data.get("chains", []):
		var xs: Array = chain["x"]
		var zs: Array = chain["z"]
		for i in range(xs.size() - 1):
			var a := Vector2(xs[i], zs[i])
			var b := Vector2(xs[i + 1], zs[i + 1])
			var entry := [a, b, float(chain["width"]) * 0.5]
			var min_x := int(floor((minf(a.x, b.x) - 16.0) / 100.0))
			var max_x := int(floor((maxf(a.x, b.x) + 16.0) / 100.0))
			var min_z := int(floor((minf(a.y, b.y) - 16.0) / 100.0))
			var max_z := int(floor((maxf(a.y, b.y) + 16.0) / 100.0))
			for z in range(min_z, max_z + 1):
				for x in range(min_x, max_x + 1):
					var key := Vector2i(x, z)
					if not _surface_bins.has(key):
						_surface_bins[key] = []
					_surface_bins[key].append(entry)

# The source generator uses the lower-left sample at its 6.25 m grid spacing.
func _dirt_mask_at(x: float, z: float) -> int:
	var gx := clampi(int(floor((x + 4000.0) / CELL)), 0, GRID - 1)
	var gz := clampi(int(floor((z + 4000.0) / CELL)), 0, GRID - 1)
	return int(_road_dirt[gz * SIDE + gx])

func surface_at(pos: Vector3) -> String:
	for city: Dictionary in _cities:
		var x := pos.x - float(city["ox"])
		var z := pos.z - float(city["oz"])
		if x >= -6 and z >= -6 and x <= int(city["nx"]) * 100 + 6 and z <= int(city["nz"]) * 100 + 6:
			var mx := fposmod(x, 100.0)
			var mz := fposmod(z, 100.0)
			return "asphalt" if mx < 6 or mx > 94 or mz < 6 or mz > 94 else "grass"
	var p := Vector2(pos.x, pos.z)
	var key := Vector2i(int(floor(p.x / 100.0)), int(floor(p.y / 100.0)))
	for entry: Array in _surface_bins.get(key, []):
		var closest := Geometry2D.get_closest_point_to_segment(p, entry[0], entry[1])
		if p.distance_squared_to(closest) <= float(entry[2]) * float(entry[2]):
			return "asphalt"
	# Dirt in the source is road-carve terrain, after road/city, sand and
	# steep/high ground have been excluded. It is not a new road network.
	var h := height_at(pos.x, pos.z)
	if h >= 3.2 and h <= 430.0:
		var dx := height_at(pos.x + 3.125, pos.z) - height_at(pos.x - 3.125, pos.z)
		var dz := height_at(pos.x, pos.z + 3.125) - height_at(pos.x, pos.z - 3.125)
		if Vector2(dx, dz).length() / 6.25 <= 0.75 and _dirt_mask_at(pos.x, pos.z) != 0:
			return "dirt"
	return "grass"
