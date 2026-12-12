class_name WRS2World
extends Node3D

## WRS-2 world builder.
##
## The brief: two wide lanes, ploughed shoulders, a dense conifer forest, a
## mountain backdrop and - where the road climbs - ice and grimy slush instead of
## clean snow.  Everything is procedural so the world can be any length and the
## whole thing still fits in an APK.
##
## Layout: the road runs along +/-Z through a valley.  Its centre line is a sum
## of long sine waves, which gives sweeping curves without a spline asset.  The
## terrain either side is a height field displaced by the same curve so the road
## always sits in the valley floor.
##
## Surface zones (what the vehicle physics samples):
##   asphalt - the cleared, salted lane: near-black tarmac with snow at the edges
##   snow    - packed white snow covering the lane further out
##   slush   - grimy mountain-pass section
##   ice     - polished black-ice section on the climb
##
## Performance: the world is built from a handful of MultiMesh instances and a
## single road ribbon; trees are three LOD shells baked into one MultiMesh each.
## Target is a locked 30 fps on an Adreno 6xx-class phone.

const ROAD_LENGTH := 2400.0
const ROAD_HALF_WIDTH := 5.6          # two 5.6 m lanes = 11.2 m of blacktop
const SHOULDER_WIDTH := 3.4           # wide ploughed snow either side
const ROAD_SEGMENTS := 220
const ROAD_POINTS_PER_SEGMENT := 6

const TERRAIN_SIZE := 2600.0
const TERRAIN_RES := 160

## Zone boundaries along Z (metres), so the player always meets something new.
const ZONE_CLEARED_END := 380.0       # salted tarmac
const ZONE_SNOW_END := 980.0          # packed snow, best grip for fun slides
const ZONE_SLUSH_END := 1560.0        # grimy pass
const ZONE_ICE_END := 1980.0          # black ice climb
## Everything past ZONE_ICE_END is cleared tarmac again on the way down.

var _road_surface: ArrayMesh
var _road_body: StaticBody3D
var _terrain_body: StaticBody3D
var _surface_fn: Callable


func build() -> void:
	# Each phase is timed: a slow phase is a real hazard on a phone first launch
	# and these numbers are the only way to catch a regression.
	var t0 := Time.get_ticks_msec()
	_build_environment()
	_build_terrain()
	var t1 := Time.get_ticks_msec()
	_build_road()
	_build_road_markings()
	_build_roadside_furniture()
	var t2 := Time.get_ticks_msec()
	_build_forest()
	_build_backdrop()
	_build_snowfall()
	var t3 := Time.get_ticks_msec()
	print("[wrs2] world build: terrain=%d ms road=%d ms forest=%d ms total=%d ms"
		% [t1 - t0, t2 - t1, t3 - t2, t3 - t0])


# --------------------------------------------------------------------------
# Road geometry helpers - shared by the mesh, the physics and the game layer
# --------------------------------------------------------------------------
## Lateral offset of the road centre at a given Z.  Deterministic, so the
## physics probe, the surface painter and the visual mesh all agree.
static func road_center_x(z: float) -> float:
	return sin(z * 0.0021) * 46.0 + sin(z * 0.0063 + 1.7) * 15.0 + sin(z * 0.0131 + 0.4) * 4.5


static func road_center_dx(z: float) -> float:
	# Analytic derivative: used for the ribbon normal.
	return (0.0021 * 46.0 * cos(z * 0.0021)
		+ 0.0063 * 15.0 * cos(z * 0.0063 + 1.7)
		+ 0.0131 * 4.5 * cos(z * 0.0131 + 0.4))


## Road elevation: a gentle climb through the pass, flat at both ends.
static func road_height(z: float) -> float:
	var climb := smoothstep(400.0, 1500.0, z) * 34.0
	var roll := sin(z * 0.0036) * 2.4 + sin(z * 0.0091 + 2.0) * 0.9
	return climb + roll


static func road_bank(z: float) -> float:
	# Banking follows the curve so fast corners feel planted.
	return clampf(road_center_dx(z) * 0.06, -0.10, 0.10) * tan(z * 0.0007)


## Which surface is at a point?  Called per axle by the vehicle.
func surface_at(world_position: Vector3) -> String:
	var z := world_position.z
	var abs_z := absf(z)
	var offset := absf(world_position.x - road_center_x(z))
	if offset > ROAD_HALF_WIDTH:
		# Off the blacktop: deep ploughed snow.
		return "snow"
	if abs_z < ZONE_CLEARED_END:
		# Cleared and salted: the lane centre is bare tarmac, the edges hold snow.
		return "asphalt" if offset < ROAD_HALF_WIDTH * 0.62 else "snow"
	if abs_z < ZONE_SNOW_END:
		return "snow"
	if abs_z < ZONE_SLUSH_END:
		# Grime sits in the wheel tracks, clean snow between them.
		var track := absf(offset - 2.9)
		return "slush" if track < 1.5 else ("snow" if offset > 4.4 else "slush")
	if abs_z < ZONE_ICE_END:
		return "ice"
	return "asphalt"


# --------------------------------------------------------------------------
# Environment: cold sun, blue snow bounce, distance fog, a bright sky
# --------------------------------------------------------------------------
func _build_environment() -> void:
	var env := Environment.new()
	env.background_mode = Environment.BG_SKY
	var sky := Sky.new()
	var sky_mat := ProceduralSkyMaterial.new()
	# Winter sky: pale at the horizon, deep cold blue overhead.
	sky_mat.sky_top_color = Color(0.24, 0.44, 0.72)
	sky_mat.sky_horizon_color = Color(0.76, 0.84, 0.92)
	sky_mat.ground_bottom_color = Color(0.86, 0.90, 0.95)
	sky_mat.ground_horizon_color = Color(0.80, 0.86, 0.93)
	sky_mat.sun_angle_max = 24.0
	sky_mat.sun_curve = 0.12
	sky_mat.sky_energy_multiplier = 1.05
	sky_mat.ground_energy_multiplier = 1.0
	sky.sky_material = sky_mat
	env.sky = sky

	# Low winter sun from the south-east: long shadows, warm light on white snow.
	var sun := DirectionalLight3D.new()
	sun.name = "Sun"
	sun.rotation_degrees = Vector3(-17.0, 128.0, 0.0)
	sun.light_color = Color(1.0, 0.96, 0.90)
	sun.light_energy = 2.35
	sun.light_angular_distance = 0.9
	sun.shadow_enabled = true
	sun.directional_shadow_mode = DirectionalLight3D.SHADOW_PARALLEL_2_SPLITS
	sun.directional_shadow_max_distance = 190.0
	sun.shadow_bias = 0.045
	sun.shadow_normal_bias = 1.6
	add_child(sun)

	# Snow bounces a lot of light back up: without this the shadowed sides of
	# trees go flat black and the whole scene looks like a render.
	env.ambient_light_source = Environment.AMBIENT_SOURCE_SKY
	env.ambient_light_sky_contribution = 1.0
	env.ambient_light_energy = 0.85
	env.reflected_light_source = Environment.REFLECTION_SOURCE_SKY
	env.ssao_enabled = true
	env.ssao_radius = 1.4
	env.ssao_intensity = 1.5
	env.ssao_power = 1.3
	env.glow_enabled = true
	env.glow_intensity = 0.22
	env.glow_bloom = 0.04
	env.glow_hdr_threshold = 1.15
	# Frost haze: strong blue distance fade is what sells winter depth.
	env.fog_enabled = true
	env.fog_light_color = Color(0.74, 0.82, 0.92)
	env.fog_light_energy = 0.95
	env.fog_density = 0.0032
	env.fog_sky_affect = 0.55
	env.fog_aerial_perspective = 0.35
	env.tonemap_mode = Environment.TONE_MAPPER_ACES
	env.tonemap_white = 6.0
	env.adjustment_enabled = true
	# Slight contrast and warmth lift: raw ACES on white snow reads as grey.
	env.adjustment_contrast = 1.06
	env.adjustment_saturation = 1.10
	env.adjustment_brightness = 1.02

	var world_env := WorldEnvironment.new()
	world_env.name = "WorldEnvironment"
	world_env.environment = env
	add_child(world_env)


# --------------------------------------------------------------------------
# Materials
# --------------------------------------------------------------------------
const TEX_DIR := "res://assets/textures/"


func _tex(name: String) -> Texture2D:
	var path := TEX_DIR + name
	if ResourceLoader.exists(path):
		return load(path) as Texture2D
	return null


func _pbr(albedo_name: String, normal_name: String, rough_name: String,
		uv_scale: float, tint: Color = Color.WHITE) -> StandardMaterial3D:
	var mat := StandardMaterial3D.new()
	var albedo := _tex(albedo_name)
	if albedo != null:
		mat.albedo_texture = albedo
	mat.albedo_color = tint
	mat.roughness = 1.0
	if rough_name != "":
		var rough := _tex(rough_name)
		if rough != null:
			mat.roughness_texture = rough
			mat.roughness_texture_channel = BaseMaterial3D.TEXTURE_CHANNEL_RED
	var normal := _tex(normal_name)
	if normal != null:
		mat.normal_enabled = true
		mat.normal_texture = normal
		mat.normal_scale = 1.0
	mat.uv1_scale = Vector3(uv_scale, uv_scale, uv_scale)
	mat.texture_filter = BaseMaterial3D.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS_ANISOTROPIC
	mat.texture_repeat = true
	return mat


# --------------------------------------------------------------------------
# Terrain: a valley whose floor the road follows
# --------------------------------------------------------------------------
func _build_terrain() -> void:
	var plane := PlaneMesh.new()
	plane.size = Vector2(TERRAIN_SIZE, TERRAIN_SIZE)
	plane.subdivide_width = TERRAIN_RES
	plane.subdivide_depth = TERRAIN_RES
	plane.orientation = PlaneMesh.FACE_Y

	# get_mesh_arrays() returns Array where every element is Variant.
	var arrays := plane.get_mesh_arrays()
	var verts: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
	for i in verts.size():
		var v: Vector3 = verts[i]
		var z := -v.z  # PlaneMesh is built in XZ with +Z toward the viewer.
		v.y = _terrain_height(v.x, z)
		verts[i] = v
	arrays[Mesh.ARRAY_VERTEX] = verts

	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)

	var inst := MeshInstance3D.new()
	inst.name = "Terrain"
	inst.mesh = mesh
	inst.material_override = _pbr("snow_albedo.png", "snow_normal.png", "snow_rough.png", 0.035)
	# The terrain is huge; shadows from it only matter near the car.
	inst.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON
	add_child(inst)

	# Collision for the terrain is generated from a DECIMATED copy.  A trimesh
	# built straight from the 260x260 render mesh is ~135k triangles, which costs
	# tens of seconds to build and nothing to simulate: the car only ever drives
	# the valley floor.  A 1/4-resolution hull is ~9k triangles, builds instantly
	# and still catches every slope the player can reach.
	_terrain_body = StaticBody3D.new()
	_terrain_body.name = "TerrainBody"
	var collision_shape := CollisionShape3D.new()
	collision_shape.shape = _build_terrain_collision()
	_terrain_body.add_child(collision_shape)
	_terrain_body.collision_layer = 1
	_terrain_body.collision_mask = 0
	add_child(_terrain_body)


## Coarse height-field collider for the terrain.
func _build_terrain_collision() -> HeightMapShape3D:
	# 257 nodes over 2600 m = ~10 m per cell.  A coarser map (65 nodes, 40 m per
	# cell) linearly interpolates straight through the road's camber and crown,
	# so the terrain hull stuck up through the tarmac and the car wedged on it:
	# the smoke test measured 8 km/h with the engine at 3250 rpm.
	const COLLISION_RES := 257
	var shape := HeightMapShape3D.new()
	shape.map_width = COLLISION_RES
	shape.map_depth = COLLISION_RES
	var step := TERRAIN_SIZE / float(COLLISION_RES - 1)
	var heights := PackedFloat32Array()
	heights.resize(COLLISION_RES * COLLISION_RES)
	var index := 0
	for iz in COLLISION_RES:
		var z := -TERRAIN_SIZE * 0.5 + float(iz) * step
		for ix in COLLISION_RES:
			var x := -TERRAIN_SIZE * 0.5 + float(ix) * step
			var height := _terrain_height(x, z)
			# Under the carriageway the terrain is sunk well below the road
			# ribbon. The ribbon has its own trimesh collider, so the car is
			# always supported by the painted surface and never by the ground
			# pushing up through it.
			var offset := absf(x - road_center_x(z))
			if offset < ROAD_HALF_WIDTH + SHOULDER_WIDTH + 6.0:
				height = minf(height, road_height(z) - 1.1)
			heights[index] = height
			index += 1
	shape.map_data = heights
	return shape


## Valley profile: flat where the road is, rising steeply to the sides, plus
## large-scale mountains and fine bumps.
func _terrain_height(x: float, z: float) -> float:
	var road_x := road_center_x(z)
	var distance := absf(x - road_x)
	# Road corridor stays flat for the full road width plus shoulder.
	var floor_height := road_height(z)
	var shoulder_end := ROAD_HALF_WIDTH + SHOULDER_WIDTH + 2.0
	var rise := smoothstep(shoulder_end, shoulder_end + 70.0, distance)
	var bank := rise * (26.0 + sin(z * 0.0041 + 1.1) * 9.0 + sin(x * 0.0033) * 6.0)
	# Far away the valley walls climb into mountains.
	var mountains := smoothstep(300.0, 1150.0, distance) * (210.0 + sin(x * 0.0016 + 2.3) * 70.0
		+ sin(z * 0.0019 + 0.7) * 55.0)
	# Micro relief, suppressed near the road so the shoulder stays ploughed-flat.
	var detail := (sin(x * 0.11) * cos(z * 0.09) * 0.35 + sin(x * 0.31 + 1.7) * cos(z * 0.27) * 0.12)
	detail *= smoothstep(shoulder_end * 0.5, shoulder_end + 12.0, distance)
	return floor_height + bank + mountains + detail


# --------------------------------------------------------------------------
# Road ribbon with painted surface zones and ploughed shoulders
# --------------------------------------------------------------------------
func _build_road() -> void:
	var surfaces: Array[Dictionary] = [
		{
			"albedo": "asphalt_albedo.png", "normal": "asphalt_normal.png",
			"rough": "asphalt_rough.png", "uv": 0.14,
		},
		{
			"albedo": "snow_albedo.png", "normal": "snow_normal.png",
			"rough": "snow_rough.png", "uv": 0.10,
		},
		{
			"albedo": "slush_albedo.png", "normal": "slush_normal.png",
			"rough": "slush_rough.png", "uv": 0.16,
		},
		{
			"albedo": "ice_albedo.png", "normal": "ice_normal.png",
			"rough": "ice_rough.png", "uv": 0.12,
		},
		{
			"albedo": "shoulder_albedo.png", "normal": "shoulder_normal.png",
			"rough": "shoulder_rough.png", "uv": 0.10,
		},
	]

	# One SurfaceTool PER material.  SurfaceTool starts a new surface every time
	# set_material() changes the active material, and the road alternates
	# materials on almost every quad - doing that in a single tool produced
	# thousands of surfaces and took minutes to build.  Five tools give exactly
	# five surfaces and five draw calls.
	var tools: Array[SurfaceTool] = []
	for i in surfaces.size():
		var tool := SurfaceTool.new()
		tool.begin(Mesh.PRIMITIVE_TRIANGLES)
		tools.append(tool)

	var rows := ROAD_SEGMENTS * ROAD_POINTS_PER_SEGMENT
	var z_step := ROAD_LENGTH / float(rows)
	var z_start := -ROAD_LENGTH * 0.5
	var half_lane := ROAD_HALF_WIDTH

	# Lateral stations: -shoulder .. +shoulder, with the lane edges doubled so a
	# crisp material change happens exactly at the blacktop edge.
	var stations: Array[float] = [
		-half_lane - SHOULDER_WIDTH,
		-half_lane,
		-half_lane * 0.62,
		-half_lane * 0.18,
		half_lane * 0.18,
		half_lane * 0.62,
		half_lane,
		half_lane + SHOULDER_WIDTH,
	]

	var previous_row: Array = []
	for row in rows + 1:
		var z := z_start + float(row) * z_step
		var cx := road_center_x(z)
		var h := road_height(z)
		var dx := road_center_dx(z)
		# Perpendicular to the road direction in the XZ plane.
		var normal := Vector2(1.0, -dx).normalized()
		var bank := road_bank(z)
		var current: Array = []
		for station in stations:
			var offset: float = station
			var point := Vector3(cx + normal.x * offset, 0.0, z + normal.y * offset)
			# Camber: the road is crowned in the middle so water runs off.
			var crown := -0.030 * absf(offset)
			var shoulder_lift := 0.0
			if absf(offset) > half_lane:
				# Ploughed bank rises above the blacktop.
				shoulder_lift = 0.34 + (absf(offset) - half_lane) * 0.16
			point.y = h + crown + shoulder_lift + offset * bank
			current.append(point)
		if not previous_row.is_empty():
			for i in stations.size() - 1:
				var a: Vector3 = previous_row[i]
				var b: Vector3 = previous_row[i + 1]
				var c: Vector3 = current[i]
				var d: Vector3 = current[i + 1]
				var station_center: float = (stations[i] + stations[i + 1]) * 0.5
				var surf_index := _surface_index_for(z, station_center)
				var uv_scale: float = surfaces[surf_index]["uv"]
				var tool: SurfaceTool = tools[surf_index]
				var v0 := float(row - 1) * z_step * uv_scale
				var v1 := float(row) * z_step * uv_scale
				var u0 := (stations[i] as float) * uv_scale
				var u1 := (stations[i + 1] as float) * uv_scale
				tool.set_uv(Vector2(u0, v0))
				tool.add_vertex(a)
				tool.set_uv(Vector2(u1, v0))
				tool.add_vertex(b)
				tool.set_uv(Vector2(u0, v1))
				tool.add_vertex(c)
				tool.set_uv(Vector2(u1, v0))
				tool.add_vertex(b)
				tool.set_uv(Vector2(u1, v1))
				tool.add_vertex(d)
				tool.set_uv(Vector2(u0, v1))
				tool.add_vertex(c)
		previous_row = current

	_road_surface = ArrayMesh.new()
	for i in tools.size():
		var tool: SurfaceTool = tools[i]
		tool.generate_normals()
		tool.commit(_road_surface)
		_road_surface.surface_set_material(_road_surface.get_surface_count() - 1,
			_road_material(surfaces, i))

	var inst := MeshInstance3D.new()
	inst.name = "Road"
	inst.mesh = _road_surface
	add_child(inst)

	_road_body = StaticBody3D.new()
	_road_body.name = "RoadBody"
	var shape := CollisionShape3D.new()
	# The collision hull is the visual ribbon; it is only ~18k triangles, which
	# Jolt handles comfortably and keeps the car exactly on the painted surface.
	shape.shape = _road_surface.create_trimesh_shape()
	_road_body.add_child(shape)
	_road_body.collision_layer = 1
	_road_body.collision_mask = 0
	add_child(_road_body)


## Which painted strip applies to this lateral position at this Z?
func _surface_index_for(z: float, offset: float) -> int:
	var abs_z := absf(z)
	var abs_offset := absf(offset)
	if abs_offset > ROAD_HALF_WIDTH:
		return 4  # shoulder
	if abs_z < ZONE_CLEARED_END:
		return 0 if abs_offset < ROAD_HALF_WIDTH * 0.62 else 1
	if abs_z < ZONE_SNOW_END:
		return 1
	if abs_z < ZONE_SLUSH_END:
		return 2
	if abs_z < ZONE_ICE_END:
		return 3
	return 0


var _material_cache: Dictionary = {}


func _road_material(surfaces: Array, index: int) -> Material:
	if _material_cache.has(index):
		return _material_cache[index]
	var spec: Dictionary = surfaces[index]
	var mat := _pbr(String(spec["albedo"]), String(spec["normal"]), String(spec["rough"]), 1.0)
	# The UVs already carry the scale, so keep the material at 1:1.
	mat.uv1_scale = Vector3.ONE
	_material_cache[index] = mat
	return mat


# --------------------------------------------------------------------------
# Forest: conifers as low-poly trunks + tiered branch cones, instanced
# --------------------------------------------------------------------------
func _build_forest() -> void:
	var rng := RandomNumberGenerator.new()
	rng.seed = 90210

	var trunk_mesh := CylinderMesh.new()
	trunk_mesh.top_radius = 0.16
	trunk_mesh.bottom_radius = 0.34
	trunk_mesh.height = 14.0
	trunk_mesh.radial_segments = 7
	trunk_mesh.rings = 1
	trunk_mesh.cap_top = false
	trunk_mesh.cap_bottom = false

	var canopy_mesh := _make_conifer_canopy()

	var trunk_count := 2200
	var canopy_count := trunk_count * 3
	var trunks := MultiMesh.new()
	trunks.transform_format = MultiMesh.TRANSFORM_3D
	trunks.mesh = trunk_mesh
	trunks.instance_count = trunk_count
	trunks.use_colors = true

	var canopy := MultiMesh.new()
	canopy.transform_format = MultiMesh.TRANSFORM_3D
	canopy.mesh = canopy_mesh
	canopy.instance_count = canopy_count
	canopy.use_colors = true

	var placed := 0
	var canopy_index := 0
	var guard := 0
	while placed < trunk_count and guard < trunk_count * 40:
		guard += 1
		var z := rng.randf_range(-ROAD_LENGTH * 0.5, ROAD_LENGTH * 0.5)
		var side := -1.0 if rng.randf() < 0.5 else 1.0
		# Keep the road corridor clear: forest starts past the ploughed bank.
		var min_offset := ROAD_HALF_WIDTH + SHOULDER_WIDTH + rng.randf_range(2.0, 26.0)
		var offset := min_offset + pow(rng.randf(), 1.7) * 330.0
		var x := road_center_x(z) + side * offset
		var ground := _terrain_height(x, z)
		# No trees on the steepest valley walls - they look glued on.
		var slope_sample := absf(_terrain_height(x + 3.0, z) - ground) / 3.0
		if slope_sample > 0.85:
			continue

		var scale_factor := rng.randf_range(0.45, 1.35)
		var height_scale := scale_factor * rng.randf_range(0.9, 1.15)
		var yaw := rng.randf() * TAU
		var trunk_basis := Basis().rotated(Vector3.UP, yaw).scaled(
			Vector3(scale_factor, height_scale, scale_factor))
		var trunk_origin := Vector3(x, ground + 7.0 * height_scale, z)
		trunks.set_instance_transform(placed, Transform3D(trunk_basis, trunk_origin))
		# Snow-load tint varies per tree so the forest is not one flat green wall.
		var tint := Color(
			rng.randf_range(0.82, 1.0),
			rng.randf_range(0.82, 1.0),
			rng.randf_range(0.82, 1.0))
		trunks.set_instance_color(placed, tint)

		# Three stacked canopy shells, narrowing toward the top.
		for tier in 3:
			if canopy_index >= canopy_count:
				break
			var tier_scale := scale_factor * (1.0 - tier * 0.24)
			var tier_y := ground + height_scale * (4.6 + tier * 3.6)
			var tier_basis := Basis().rotated(Vector3.UP, yaw + tier * 0.7).scaled(
				Vector3(tier_scale, tier_scale * height_scale, tier_scale))
			canopy.set_instance_transform(canopy_index,
				Transform3D(tier_basis, Vector3(x, tier_y, z)))
			canopy.set_instance_color(canopy_index, tint)
			canopy_index += 1
		placed += 1

	trunks.instance_count = placed
	canopy.instance_count = canopy_index

	var trunk_instance := MultiMeshInstance3D.new()
	trunk_instance.name = "ForestTrunks"
	trunk_instance.multimesh = trunks
	trunk_instance.material_override = _pbr("bark_albedo.png", "bark_normal.png",
		"bark_rough.png", 0.55)
	add_child(trunk_instance)

	var canopy_instance := MultiMeshInstance3D.new()
	canopy_instance.name = "ForestCanopy"
	canopy_instance.multimesh = canopy
	var canopy_mat := _pbr("needles_albedo.png", "needles_normal.png",
		"needles_rough.png", 0.28)
	# MultiMesh instance colours multiply the vertex colours, so the per-tree
	# snow tint survives and the white shells stay white.
	canopy_mat.vertex_color_use_as_albedo = true
	canopy_instance.material_override = canopy_mat
	add_child(canopy_instance)

	# One collision body per tree would be 3400 bodies; the corridor is what the
	# player can reach, so only trees near the road get a capsule.
	_build_near_road_collision(trunks)


## A stylised but readable conifer: three stacked cones with drooping edges.
## ~120 triangles per shell, so 3 tiers x 3400 trees still fits in one draw call
## per material thanks to MultiMesh.
func _make_conifer_canopy() -> Mesh:
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	const RADIAL := 9
	var tiers: Array[Dictionary] = [
		{"y": 0.0, "radius": 2.55, "height": 5.6},
		{"y": 2.9, "radius": 1.95, "height": 4.6},
		{"y": 5.4, "radius": 1.25, "height": 3.6},
	]
	for tier in tiers:
		var base_y: float = tier["y"]
		var radius: float = tier["radius"]
		var height: float = tier["height"]
		for i in RADIAL:
			var a0 := float(i) / RADIAL * TAU
			var a1 := float(i + 1) / RADIAL * TAU
			# Drooping skirt: the rim hangs lower than the attachment point.
			var droop := -0.55
			var p0 := Vector3(cos(a0) * radius, base_y + droop, sin(a0) * radius)
			var p1 := Vector3(cos(a1) * radius, base_y + droop, sin(a1) * radius)
			var apex := Vector3(0.0, base_y + height, 0.0)
			var inner := Vector3(0.0, base_y, 0.0)
			# Snow load: the upper part of each shell is white, the drooping
			# skirt shows green. Vertex colours do this for free - a second
			# material would double the draw calls for the whole forest.
			var green := Color(0.13, 0.24, 0.16)
			var snow_tint := Color(0.90, 0.93, 0.97)
			st.set_color(snow_tint)
			st.set_normal((p0 - inner).normalized().lerp(Vector3.UP, 0.35))
			st.add_vertex(p0)
			st.set_color(snow_tint)
			st.set_normal((p1 - inner).normalized().lerp(Vector3.UP, 0.35))
			st.add_vertex(p1)
			st.set_color(snow_tint)
			st.set_normal(Vector3.UP)
			st.add_vertex(apex)
			# Underside shows needles, not snow: this is what the player sees
			# when driving under the canopy.
			st.set_color(green)
			st.set_normal(Vector3.DOWN)
			st.add_vertex(p0)
			st.set_color(green)
			st.set_normal(Vector3.DOWN)
			st.add_vertex(inner)
			st.set_color(green)
			st.set_normal(Vector3.DOWN)
			st.add_vertex(p1)
	return st.commit()


func _build_near_road_collision(trunks: MultiMesh) -> void:
	var body := StaticBody3D.new()
	body.name = "ForestCollision"
	body.collision_layer = 1
	body.collision_mask = 0
	for i in trunks.instance_count:
		var xform: Transform3D = trunks.get_instance_transform(i)
		var distance := absf(xform.origin.x - road_center_x(xform.origin.z))
		if distance > ROAD_HALF_WIDTH + SHOULDER_WIDTH + 9.0:
			continue
		var shape := CollisionShape3D.new()
		# Trunks scale with the instance, so a fat tree gets a fat collider.
		var trunk_scale := maxf(xform.basis.get_scale().x, 0.3)
		var capsule := CylinderShape3D.new()
		capsule.radius = 0.42 * trunk_scale
		capsule.height = 9.0
		shape.shape = capsule
		shape.position = xform.origin + Vector3.UP * 4.5
		body.add_child(shape)
	add_child(body)


# --------------------------------------------------------------------------
# Lane markings
# --------------------------------------------------------------------------
## A road with no paint does not read as a road, no matter how good the snow is.
## These are real ribbons laid 2 cm above the tarmac: a dashed centre line and
## two solid edge lines, following the same analytic centre curve as the mesh so
## they never drift off the blacktop.
##
## They live in their own node with casts_shadow off and a small unshaded-ish
## material: paint is the brightest thing on a winter road and it must not pick
## up the blue ambient bounce or it turns grey.
func _build_road_markings() -> void:
	var root := Node3D.new()
	root.name = "RoadMarkings"
	add_child(root)

	var paint := StandardMaterial3D.new()
	paint.albedo_color = Color(0.93, 0.93, 0.90)
	paint.roughness = 0.62
	paint.metallic = 0.0
	# Paint is flat on the road and thin: no shadowing, no z-fighting help needed
	# beyond the 2 cm lift.
	paint.cull_mode = BaseMaterial3D.CULL_DISABLED

	# --- centre line: 4 m dash, 6 m gap --------------------------------
	var dash := _make_marking_strip(0.0, 0.14, 4.0, 6.0)
	if dash != null:
		var inst := MeshInstance3D.new()
		inst.name = "CentreLine"
		inst.mesh = dash
		inst.material_override = paint
		inst.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		root.add_child(inst)

	# --- solid edge lines at the lane boundary --------------------------
	var sides: Array[float] = [-1.0, 1.0]
	for side in sides:
		var edge := _make_marking_strip(side * (ROAD_HALF_WIDTH - 0.22), 0.12, 0.0, 0.0)
		if edge != null:
			var inst := MeshInstance3D.new()
			inst.name = "EdgeLine" + ("L" if side < 0.0 else "R")
			inst.mesh = edge
			inst.material_override = paint
			inst.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			root.add_child(inst)


## Builds a painted ribbon at `offset` from the centre line.  With dash/gap > 0
## it is dashed along Z; with both 0 it is continuous.
func _make_marking_strip(offset: float, width: float, dash: float, gap: float) -> ArrayMesh:
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	var step := 2.0
	var z := -ROAD_LENGTH * 0.5
	var drawn := 0
	while z < ROAD_LENGTH * 0.5 - step:
		var segment_start := z
		var segment_end := z + step
		if dash > 0.0:
			var period := dash + gap
			var phase := fposmod(segment_start, period)
			if phase > dash:
				z += step
				continue
		var x0 := road_center_x(segment_start)
		var x1 := road_center_x(segment_end)
		var y0 := road_height(segment_start) + 0.022
		var y1 := road_height(segment_end) + 0.022
		var dx0 := road_center_dx(segment_start)
		var dx1 := road_center_dx(segment_end)
		var n0 := Vector2(1.0, -dx0).normalized()
		var n1 := Vector2(1.0, -dx1).normalized()
		var half := width * 0.5
		var a := Vector3(x0 + n0.x * (offset - half), y0, segment_start + n0.y * (offset - half))
		var b := Vector3(x1 + n1.x * (offset - half), y1, segment_end + n1.y * (offset - half))
		var c := Vector3(x0 + n0.x * (offset + half), y0, segment_start + n0.y * (offset + half))
		var d := Vector3(x1 + n1.x * (offset + half), y1, segment_end + n1.y * (offset + half))
		# Wound to face up.
		st.add_vertex(a)
		st.add_vertex(c)
		st.add_vertex(b)
		st.add_vertex(b)
		st.add_vertex(c)
		st.add_vertex(d)
		drawn += 1
		z += step
	if drawn == 0:
		return null
	st.generate_normals()
	return st.commit()


# --------------------------------------------------------------------------
# Roadside furniture: reflector posts, the single strongest "this is a real
# winter road" cue there is.  A MultiMesh of ~140 posts costs one draw call.
# --------------------------------------------------------------------------
func _build_roadside_furniture() -> void:
	var spacing := 34.0
	var count_per_side := int(ROAD_LENGTH / spacing)
	var total := count_per_side * 2
	if total <= 0:
		return

	var post_mesh := BoxMesh.new()
	post_mesh.size = Vector3(0.10, 1.05, 0.10)

	var posts := MultiMesh.new()
	posts.transform_format = MultiMesh.TRANSFORM_3D
	posts.mesh = post_mesh
	posts.instance_count = total

	var index := 0
	var z := -ROAD_LENGTH * 0.5 + spacing * 0.5
	while index < total and z < ROAD_LENGTH * 0.5:
		var x := road_center_x(z)
		var y := road_height(z)
		var dx := road_center_dx(z)
		var normal := Vector2(1.0, -dx).normalized()
		var post_sides: Array[float] = [-1.0, 1.0]
		for side in post_sides:
			if index >= total:
				break
			var offset: float = side * (ROAD_HALF_WIDTH + SHOULDER_WIDTH * 0.55)
			# Posts sit on the ploughed bank, whose lift we already model.
			var bank_lift := 0.34 + (absf(offset) - ROAD_HALF_WIDTH) * 0.16
			var position := Vector3(
				x + normal.x * offset,
				y + bank_lift + 0.42,
				z + normal.y * offset)
			posts.set_instance_transform(index, Transform3D(Basis.IDENTITY, position))
			index += 1
		z += spacing
	posts.instance_count = index

	var inst := MultiMeshInstance3D.new()
	inst.name = "RoadsidePosts"
	var post_mat := StandardMaterial3D.new()
	post_mat.albedo_color = Color(0.86, 0.88, 0.90)
	post_mat.roughness = 0.55
	inst.multimesh = posts
	inst.material_override = post_mat
	inst.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(inst)

	# Red reflectors: tiny boxes at eye height on every post, unshaded so they
	# read as retro-reflective glass instead of grey plastic.
	var reflector_mesh := BoxMesh.new()
	reflector_mesh.size = Vector3(0.11, 0.11, 0.035)
	var reflectors := MultiMesh.new()
	reflectors.transform_format = MultiMesh.TRANSFORM_3D
	reflectors.mesh = reflector_mesh
	reflectors.instance_count = posts.instance_count
	for i in posts.instance_count:
		var xform: Transform3D = posts.get_instance_transform(i)
		reflectors.set_instance_transform(i,
			Transform3D(Basis.IDENTITY, xform.origin + Vector3(0.0, 0.40, 0.0)))
	var reflector_inst := MultiMeshInstance3D.new()
	reflector_inst.name = "RoadsideReflectors"
	var reflector_mat := StandardMaterial3D.new()
	reflector_mat.albedo_color = Color(0.95, 0.20, 0.12)
	reflector_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	reflector_inst.multimesh = reflectors
	reflector_inst.material_override = reflector_mat
	reflector_inst.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(reflector_inst)


# --------------------------------------------------------------------------
# Distant mountains: one ring of large low-poly peaks behind the fog
# --------------------------------------------------------------------------
func _build_backdrop() -> void:
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	var rng := RandomNumberGenerator.new()
	rng.seed = 777
	const PEAKS := 26
	for i in PEAKS:
		var angle := float(i) / PEAKS * TAU
		var radius := rng.randf_range(1250.0, 1900.0)
		var base := Vector3(cos(angle) * radius, 0.0, sin(angle) * radius)
		var height := rng.randf_range(240.0, 520.0)
		var spread := rng.randf_range(180.0, 340.0)
		# Each peak is a 4-sided pyramid: reads as a mountain through the haze.
		var apex := base + Vector3(rng.randf_range(-40, 40), height, rng.randf_range(-40, 40))
		var corners: Array[Vector3] = []
		for c in 4:
			var a := angle + float(c) / 4.0 * TAU * 0.16 + rng.randf_range(-0.05, 0.05)
			corners.append(base + Vector3(cos(a) * spread, rng.randf_range(-10, 30), sin(a) * spread))
		# Snow line: the top third is snow, the base is dark rock. The apex is
		# always snowy, the skirt always rock, so the transition reads even when
		# a peak is only 40 px tall through the fog.
		var rock := Color(0.38, 0.42, 0.50)
		var snow := Color(0.93, 0.95, 0.99)
		var snow_line := height * 0.42
		for c in 4:
			var corner_color := rock if corners[c].y - base.y < snow_line else snow
			st.set_color(corner_color)
			st.set_normal(Vector3.UP)
			st.add_vertex(corners[c])
			st.set_color(corner_color)
			st.set_normal(Vector3.UP)
			st.add_vertex(corners[(c + 1) % 4])
			st.set_color(snow)
			st.set_normal(Vector3.UP)
			st.add_vertex(apex)

	var mesh := st.commit()
	var inst := MeshInstance3D.new()
	inst.name = "DistantPeaks"
	inst.mesh = mesh
	# Vertex colours carry the snow line: rock at the base, snow above it. A
	# single flat colour made the peaks read as cardboard cut-outs; the tonal
	# break is what makes them look like mountains seen through haze.
	var mat := StandardMaterial3D.new()
	mat.vertex_color_use_as_albedo = true
	mat.albedo_color = Color.WHITE
	mat.roughness = 0.95
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_PER_PIXEL
	inst.material_override = mat
	inst.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(inst)


# --------------------------------------------------------------------------
# Snowfall: a particle box that follows the car (handled by the game layer)
# --------------------------------------------------------------------------
var snowfall: GPUParticles3D


func _build_snowfall() -> void:
	snowfall = GPUParticles3D.new()
	snowfall.name = "Snowfall"
	snowfall.amount = 2400
	snowfall.lifetime = 6.0
	snowfall.preprocess = 3.0
	snowfall.emitting = true
	snowfall.local_coords = false
	snowfall.visibility_aabb = AABB(Vector3(-70, -20, -70), Vector3(140, 60, 140))

	var process := ParticleProcessMaterial.new()
	process.emission_shape = ParticleProcessMaterial.EMISSION_SHAPE_BOX
	process.emission_box_extents = Vector3(60.0, 18.0, 60.0)
	process.direction = Vector3(0.22, -1.0, 0.08)
	process.spread = 28.0
	process.initial_velocity_min = 1.8
	process.initial_velocity_max = 4.2
	process.gravity = Vector3(0.35, -1.6, 0.12)
	process.scale_min = 0.6
	process.scale_max = 1.9
	process.turbulence_enabled = true
	process.turbulence_noise_strength = 0.9
	process.turbulence_noise_scale = 5.0
	snowfall.process_material = process

	var flake := QuadMesh.new()
	flake.size = Vector2(0.075, 0.075)
	var flake_mat := StandardMaterial3D.new()
	flake_mat.albedo_color = Color(0.98, 0.99, 1.0, 0.85)
	flake_mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	flake_mat.billboard_mode = BaseMaterial3D.BILLBOARD_ENABLED
	flake_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	flake_mat.disable_receive_shadows = true
	flake.material = flake_mat
	snowfall.draw_pass_1 = flake
	add_child(snowfall)


## Keeps the snowfall box centred on the car so it never runs out of snow.
func follow(target: Vector3) -> void:
	if snowfall != null:
		snowfall.global_position = target + Vector3.UP * 14.0


## A safe spawn transform on the road at a given Z.
func spawn_transform(z: float) -> Transform3D:
	var x := road_center_x(z)
	var y := road_height(z) + 1.0
	var ahead := z + 12.0
	var direction := Vector3(road_center_x(ahead) - x, 0.0, ahead - z).normalized()
	var origin := Vector3(x, y, z)
	return Transform3D(Basis.looking_at(-direction, Vector3.UP), origin)


func get_road_half_width() -> float:
	return ROAD_HALF_WIDTH
