class_name WRS2RoadNetwork
extends RefCounted

## Deterministic endless road.
##
## The previous world was a fixed sine ribbon 2400 m long: drive to the end and
## the road simply stopped, with the terrain ending a moment later. This class
## replaces it with an endless sequence of sections that continues in both
## directions from the spawn point, so the world has no edge at all.
##
## A section is 600 m of road. Each section starts exactly where the previous
## one ended (same position, same heading) and bends according to a noise field,
## so the road is smooth and continuous but never repeats. Everything is a pure
## function of the section index and a fixed seed, so a section that streams
## back in looks identical to when it was unloaded.
##
## Two details make the whole thing work:
##
##  * Height is a pure function of arc length, not an integrated value. An
##    integrated height drifts: drive 40 km and the road is at +2 km or -1 km.
##    Sampling noise over arc length keeps the road inside a fixed elevation
##    band forever, and makes height trivially reversible.
##  * Curvature is sampled at the MIDPOINT of each 10 m step, which makes the
##    forward and backward integration exact inverses. That is what lets the
##    player reverse for ten kilometres and find the same road behind them.

enum Biome { FOREST = 0, PASS = 1, FIELDS = 2, LAKE = 3, VILLAGE = 4 }

const SECTION_LENGTH := 600.0
const POINT_SPACING := 10.0
const INTERVALS := 60
const POINTS_PER_SECTION := INTERVALS + 1

## Tightest corner in the world. A car with a 2.64 m wheelbase and a 55 m radius
## holds the inside line at ~90 km/h; anything tighter is a hairpin the player
## fights instead of enjoys.
const MIN_RADIUS := 55.0

## How many sections of each biome in a row. Two to four sections is 1.2-2.4 km,
## which is long enough to feel like a place and short enough that the player
## meets a new one every couple of minutes.
## Biomes along the endless road. The spawn section must be the friendly one:
## starting a player - or the smoke test's own car - on ice means the very first
## thing the game does is fail to find grip, and every launch measurement is
## taken on the worst surface in the world.
##
## Pattern: forest, forest, pass, pass, fields, fields, forest, LAKE, pass,
## village, village, fields, lake. Index 0 is the spawn section and index 6 the
## first section ahead, so both are forest.
const BIOME_PATTERN: Array[int] = [0, 0, 1, 1, 2, 2, 0, 3, 1, 4, 4, 2, 3]
const SPAWN_BIOME_INDEX := 0

## Height of the body origin above the road when the car rests on its springs.
## Must match the suspension constants in vehicle.gd (REST - REST_COMPRESSION +
## WHEEL_RADIUS = 0.36 - 0.16 + 0.335). The smoke test compares the two, so a
## change in one file that is not mirrored here fails the build immediately.
const RESTING_HEIGHT := 0.535

const BIOME_NAMES: Array[String] = ["forest", "pass", "fields", "lake", "village"]
## Half width of the driving surface per biome, in metres. A pass is narrower
## because it is cut into a cliff; fields are wide because they are a highway.
const BIOME_HALF_WIDTH: Array[float] = [4.6, 4.2, 5.6, 5.6, 5.0]
## Trees per 100 m^2 relative to the forest biome.
const BIOME_TREE_DENSITY: Array[float] = [1.0, 0.16, 0.04, 0.03, 0.30]

var _seed := 20260124
var _noise_curve: FastNoiseLite
var _noise_height_a: FastNoiseLite
var _noise_height_b: FastNoiseLite
var _noise_surface: FastNoiseLite

## Boundary states: index -> {"pos": Vector3 (y = height), "heading": float}.
## Index i is the start of section i, so section i runs from state i to i+1.
var _states: Dictionary = {}
var _max_state := 0
var _min_state := 0

## Generated points, index -> Array[Dictionary]. Kept because rebuilding a
## section every frame for surface probes would be wasteful.
var _points: Dictionary = {}
## One-shot print of how a surface query resolved; used to catch a probe that
## reports ice on a snow road.
var _surface_debug := true
var _point_cache_limit := 80


func _init(seed_value: int = 20260124) -> void:
	_seed = seed_value
	_noise_curve = _make_noise(_seed + 11, 0.055)
	# Elevation frequencies are deliberately low. Gradient is amplitude times
	# frequency, so the first version (0.00022 at 38 m + 0.00071 at 9 m) produced
	# a 14.7% slope - steeper than any ploughed winter road, and the car would
	# stall or slide back. Measured with tools/validate_road.py; these numbers
	# keep the worst case under 10%.
	_noise_height_a = _make_noise(_seed + 22, 0.00014, 2)
	_noise_height_b = _make_noise(_seed + 33, 0.00045, 2)
	_noise_surface = _make_noise(_seed + 44, 0.004)
	_states[0] = {"pos": Vector3.ZERO, "heading": 0.0}
	_max_state = 0
	_min_state = 0


func _make_noise(seed_value: int, frequency: float, octaves: int = 3) -> FastNoiseLite:
	var noise := FastNoiseLite.new()
	noise.seed = seed_value
	noise.noise_type = FastNoiseLite.TYPE_SIMPLEX_SMOOTH
	noise.frequency = frequency
	noise.fractal_octaves = octaves
	noise.fractal_gain = 0.45
	# Every section must generate identically across runs and platforms, so the
	# noise must not depend on any global state.
	noise.domain_warp_enabled = false
	return noise


# --------------------------------------------------------------------------
# Shape
# --------------------------------------------------------------------------
## Curvature at arc length `s`, in 1/m. Bounded by MIN_RADIUS, so no corner is
## tighter than the tightest corner the world is allowed to have.
func _curvature_at(s: float) -> float:
	return _noise_curve.get_noise_1d(s) / MIN_RADIUS


## Road elevation at arc length `s`, in metres.
##
## Two octaves: a long 4.5 km swell for mountain passes and a shorter 1.4 km one
## for rolling hills. Amplitudes are chosen so the worst-case gradient stays
## under about 10%, which is what a ploughed winter road can actually be.
func height_at_s(s: float) -> float:
	return _noise_height_a.get_noise_1d(s) * 42.0 + _noise_height_b.get_noise_1d(s) * 11.0


## How deep the ruts are where a wheel actually runs, in metres, by biome.
##
## Ice and the packed pass keep their ruts: nothing ploughs them out, so they are
## the ones that steer the car. Fresh snow on the fields is ploughed flat and the
## village road is cleared to the asphalt.
const RUT_DEPTH: Array[float] = [0.034, 0.052, 0.006, 0.030, 0.004]

## Half the distance between the two wheel tracks of one car, in metres: the
## same 1.62 m track as WRS2Vehicle.TRACK. A rut is only a rut if the wheels fit
## in it, so this number and the car's are the same number.
const RUT_WHEEL_HALF := 0.81
## Half width of a groove, in metres: ruts are about 70 cm across at the top.
const RUT_WIDTH := 0.34
## How far the ruts wander either way along the road, in metres.
const RUT_DRIFT := 0.16


## How far the grooves have wandered sideways at arc length `s`, in metres.
## Public because the tests need the same number the profile used: a groove
## measured where the layout puts it on average is a groove measured 16 cm away.
func rut_drift_at(s: float) -> float:
	# 250 m period: ruts wander in and out over a section instead of running
	# dead straight for 600 m, which is the one thing that looks fake.
	return RUT_DRIFT * _noise_surface.get_noise_1d(s)


## Distance between the two grooves one car runs in.
static func rut_spacing() -> float:
	return RUT_WHEEL_HALF * 2.0


## Where the middle of a lane is, in metres from the centre line. The grooves are
## either side of THIS, not either side of the centre line - the mistake the
## first version of the rut test made, and it made the test pass on a road with
## no ruts in it.
static func rut_lane(half_width: float) -> float:
	return half_width * 0.5


## The four groove centres across the road, in metres from the centre line:
## lane, wheel, lane, wheel - plus however far the ruts have wandered here.
##
## Packed, and computed once per row of the road mesh: the profile is evaluated
## ten times per row and three times per station (shape and normal), and doing
## the wander lookup and this layout arithmetic inside that loop cost more than
## the geometry did. Measured: the road phase went 1.2 -> 3.4 ms of a 4 ms
## budget, and the median for a whole section 4 -> 8.
static func rut_grooves(half_width: float, drift: float = 0.0) -> PackedFloat32Array:
	var lane := rut_lane(half_width)
	var result := PackedFloat32Array()
	result.resize(4)
	result[0] = -lane - RUT_WHEEL_HALF + drift
	result[1] = -lane + RUT_WHEEL_HALF + drift
	result[2] = lane - RUT_WHEEL_HALF + drift
	result[3] = lane + RUT_WHEEL_HALF + drift
	return result


## The rut depth against a layout that is already known. The hot path.
func rut_depth_grooved(biome: int, offset: float, half_width: float,
		grooves: PackedFloat32Array, depth_override: float = -1.0) -> float:
	var depth: float = RUT_DEPTH[biome] if depth_override < 0.0 else depth_override
	if depth <= 0.0:
		return 0.0
	# Four explicit distances, not a loop with an INF accumulator. This is called
	# 1200 times per section (10 stations x 3 evaluations x 60 rows, plus the
	# collider) and an INF-seeded minf loop was the most expensive thing in the
	# whole road build: 3.4 ms of a 4 ms budget with the array reused.
	var across := absf(offset - grooves[0])
	across = minf(across, absf(offset - grooves[1]))
	across = minf(across, absf(offset - grooves[2]))
	across = minf(across, absf(offset - grooves[3]))
	var in_rut := 1.0 - smoothstep(0.0, RUT_WIDTH, across)
	# Raised above the camber line: snow displaced by the tyres, not snow
	# removed. That sign is what makes a groove read as a groove.
	var lane := half_width * 0.5
	var ridge := 0.25 * depth * (1.0 - smoothstep(0.0, 0.30, absf(absf(offset) - lane)))
	return depth * in_rut - ridge


## How much lower the surface is than the road's camber line at a lateral
## distance `offset` from the centre, at arc length `s`.
##
## A car drives in its lane, not down the middle of the road, so there are two
## wheel tracks per lane - four grooves across the carriageway - and a low ridge
## at each lane centre where the tyres push the snow aside. The depth is
## continuous in `s`, so the ruts wander along the road the way real ones do, but
## it never steps: a ridge the tyres could trip on would throw the car sideways
## for no reason the player can see.
func rut_depth(biome: int, s: float, offset: float, half_width: float) -> float:
	return rut_depth_grooved(biome, offset, half_width,
		rut_grooves(half_width, rut_drift_at(s)))


## Distance from `offset` to the nearest groove centre, across both lanes.
##
## Written as a loop over two lane centres and two sides rather than four
## hand-placed constants: the four grooves are not evenly spaced (1.49, 3.11 m
## from the centre on a 4.6 m road), and hardcoding them would put them in the
## wrong place the first time a biome's width changed.
func _distance_to_rut(offset: float, half_width: float, drift: float) -> float:
	var across := INF
	var lane := half_width * 0.5
	# Typed loop variables: an element of an untyped array literal is a Variant
	# in Godot 4.8, and "var groove := Variant" is a parse error - which the
	# parse gate caught before the six-minute build, which is the point of it.
	for lane_side: float in [-1.0, 1.0]:
		var lane_centre: float = lane_side * lane
		for wheel_side: float in [-1.0, 1.0]:
			var groove := lane_centre + wheel_side * RUT_WHEEL_HALF + drift
			across = minf(across, absf(offset - groove))
	return across


## The road surface, in metres, relative to the centre line. One function for the
## mesh, the collider and the tyres: if they ever disagree, the car drives on
## something the player cannot see.
func surface_offset(biome: int, s: float, offset: float, half_width: float) -> float:
	return surface_offset_grooved(biome, offset, half_width,
		rut_grooves(half_width, rut_drift_at(s)))


## The same against a layout the caller already has. The road mesh asks for sixty
## rows of ten stations and evaluates the shape three times per station; building
## the groove array inside that loop cost more than the geometry it shapes.
func surface_offset_grooved(biome: int, offset: float, half_width: float,
		grooves: PackedFloat32Array, depth_override: float = -1.0) -> float:
	var lift := -0.028 * absf(offset)
	return lift - rut_depth_grooved(biome, offset, half_width, grooves, depth_override)


## A point on the carriageway, as a rut: {"rut": 0..1, "across": metres from the
## middle of the groove}. Empty off the carriageway or where nothing has cut
## ruts, so the tyres get no rut grip where there is no rut.
func rut_sample(biome: int, s: float, offset: float, half_width: float) -> Dictionary:
	if RUT_DEPTH[biome] <= 0.0:
		return {}
	if absf(offset) > half_width:
		return {}
	var drift := rut_drift_at(s)
	var across := _distance_to_rut(offset, half_width, drift)
	if across > RUT_WIDTH:
		return {}
	# Which side of the groove the wheel is on, signed: the tyres need a
	# direction to be pulled in, not just a distance.
	var nearest := 0.0
	var lane := half_width * 0.5
	for lane_side: float in [-1.0, 1.0]:
		for wheel_side: float in [-1.0, 1.0]:
			var groove: float = lane_side * lane + wheel_side * RUT_WHEEL_HALF + drift
			if absf(offset - groove) <= across + 0.0001:
				nearest = offset - groove
				across = absf(nearest)
	return {
		"rut": 1.0 - smoothstep(0.0, RUT_WIDTH, across),
		"across": nearest,
		"drift": drift,
	}


func biome_for_section(index: int) -> int:
	var slot := posmod(index, BIOME_PATTERN.size())
	return BIOME_PATTERN[slot]


## Tree density fades over 400 m centered on each section boundary. Unlike the
## surface/road width, this is purely scenery and cannot change wheel physics.
## Fraction is the distance through this section in [0, 1].
func tree_density_at(index: int, fraction: float) -> float:
	var current: float = BIOME_TREE_DENSITY[biome_for_section(index)]
	var t := clampf(fraction, 0.0, 1.0)
	var transition := 200.0 / SECTION_LENGTH
	if t < transition:
		var previous: float = BIOME_TREE_DENSITY[biome_for_section(index - 1)]
		return lerpf(previous, current, smoothstep(0.0, 1.0, 0.5 + t / (2.0 * transition)))
	if t > 1.0 - transition:
		var following: float = BIOME_TREE_DENSITY[biome_for_section(index + 1)]
		return lerpf(current, following, smoothstep(0.0, 1.0, (t - (1.0 - transition)) / (2.0 * transition)))
	return current


## Continuous geometry parameters shared by both sections at each boundary.
## The 400 m smoothstep spans the final/first 200 m, including negative indices.
func _blend_biome_value(values: Array[float], index: int, fraction: float) -> float:
	var current: float = values[biome_for_section(index)]
	var t := clampf(fraction, 0.0, 1.0)
	var edge := 200.0 / SECTION_LENGTH
	if t < edge:
		var previous: float = values[biome_for_section(index - 1)]
		return lerpf(previous, current, smoothstep(0.0, 1.0, 0.5 + t / (2.0 * edge)))
	if t > 1.0 - edge:
		var following: float = values[biome_for_section(index + 1)]
		return lerpf(current, following, smoothstep(0.0, 1.0, (t - (1.0 - edge)) / (2.0 * edge)))
	return current


func road_width_at(index: int, fraction: float) -> float:
	return _blend_biome_value(BIOME_HALF_WIDTH, index, fraction)


func rut_depth_at(index: int, fraction: float) -> float:
	return _blend_biome_value(RUT_DEPTH, index, fraction)


func half_width_for_section(index: int) -> float:
	return BIOME_HALF_WIDTH[biome_for_section(index)]


# --------------------------------------------------------------------------
# State and points
# --------------------------------------------------------------------------
func _state_at(index: int) -> Dictionary:
	if _states.has(index):
		return _states[index]
	if index > _max_state:
		while _max_state < index:
			_states[_max_state + 1] = _advance_state(_states[_max_state], _max_state)
			_max_state += 1
	else:
		while _min_state > index:
			_states[_min_state - 1] = _retreat_state(_states[_min_state], _min_state - 1)
			_min_state -= 1
	return _states[index]


## Integrates one section forward, 10 m at a time, sampling curvature at the
## midpoint of every step.
func _advance_state(state: Dictionary, index: int) -> Dictionary:
	var pos: Vector3 = state["pos"]
	var heading: float = state["heading"]
	var s0 := float(index) * SECTION_LENGTH
	for step in INTERVALS:
		var mid_s := s0 + (float(step) + 0.5) * POINT_SPACING
		heading += _curvature_at(mid_s) * POINT_SPACING
		var forward := Vector3(sin(heading), 0.0, cos(heading))
		pos += forward * POINT_SPACING
	var end_s := s0 + SECTION_LENGTH
	return {"pos": Vector3(pos.x, height_at_s(end_s), pos.z), "heading": heading}


## Exact inverse of _advance_state: same midpoints, same order reversed.
func _retreat_state(state: Dictionary, index: int) -> Dictionary:
	var pos: Vector3 = state["pos"]
	var heading: float = state["heading"]
	var s0 := float(index) * SECTION_LENGTH
	for step in range(INTERVALS - 1, -1, -1):
		var mid_s := s0 + (float(step) + 0.5) * POINT_SPACING
		var forward := Vector3(sin(heading), 0.0, cos(heading))
		pos -= forward * POINT_SPACING
		heading -= _curvature_at(mid_s) * POINT_SPACING
	return {"pos": Vector3(pos.x, height_at_s(s0), pos.z), "heading": heading}


## Every point of one section: position, heading (for the road's normal), the
## biome and the half width. The last point is deliberately excluded: it is the
## first point of the next section, and duplicating it would double-place posts
## on every boundary.
func section_points(index: int) -> Array[Dictionary]:
	if _points.has(index):
		return _points[index]
	var state := _state_at(index)
	var pos: Vector3 = state["pos"]
	var heading: float = state["heading"]
	var biome := biome_for_section(index)
	var s0 := float(index) * SECTION_LENGTH
	var points: Array[Dictionary] = []
	# INTERVALS + 1 points: 60 intervals of 10 m need 61 stations. With only 60
	# the last 10 m of every section had no mesh and no collider, so the car
	# dropped through a seam once per section - and the seams were invisible in
	# every diagnostic, because each section looked complete on its own.
	for step in INTERVALS + 1:
		if step == INTERVALS:
			# The last station IS the next section's first station, so take it
			# from the state that section starts with instead of integrating 60
			# more steps to the same place. Two integration paths put the two
			# ends a few centimetres apart and leave a crack at every seam -
			# exactly what the 20 km probe found at 1800 m.
			# Types spelled out: a Dictionary lookup returns Variant in Godot 4.8,
			# and putting an untyped value into an Array[Dictionary] is a parse
			# error at load time, which takes the whole world with it.
			var end_state: Dictionary = _state_at(index + 1)
			var end_pos: Vector3 = end_state["pos"]
			var end_heading: float = end_state["heading"]
			points.append({
				"pos": end_pos,
				"heading": end_heading,
				"biome": biome,
				"half_width": road_width_at(index, 1.0),
				"rut_depth": rut_depth_at(index, 1.0),
				"s": s0 + SECTION_LENGTH,
			})
			break
		var s := s0 + float(step) * POINT_SPACING
		points.append({
			"pos": Vector3(pos.x, height_at_s(s), pos.z),
			"heading": heading,
			"biome": biome,
			"half_width": road_width_at(index, float(step) / float(INTERVALS)),
			"rut_depth": rut_depth_at(index, float(step) / float(INTERVALS)),
			"s": s,
		})
		var mid_s := s0 + (float(step) + 0.5) * POINT_SPACING
		heading += _curvature_at(mid_s) * POINT_SPACING
		pos += Vector3(sin(heading), 0.0, cos(heading)) * POINT_SPACING
	_points[index] = points
	if _points.size() > _point_cache_limit:
		_prune_points()
	return points


func _prune_points() -> void:
	# Drop the oldest half of the cache. Sections are cheap to regenerate
	# (60 noise samples) and the cache only exists to keep surface probes fast.
	var keys: Array = _points.keys()
	keys.sort()
	for i in keys.size() / 2:
		_points.erase(keys[i])


# --------------------------------------------------------------------------
# Queries used by physics, terrain and props
# --------------------------------------------------------------------------
func point_count_in_section() -> int:
	return INTERVALS


## World position of the road centre of the section, at step `step` (0..59).
func point_position(index: int, step: int) -> Vector3:
	var points := section_points(index)
	var clamped := clampi(step, 0, points.size() - 1)
	var point: Dictionary = points[clamped]
	var position: Vector3 = point["pos"]
	return position


## Road centre exactly `within` metres into a section, without snapping to the
## 10 m point grid. Used by the route probe, which samples at 25 m spacing.
func point_position_fraction(index: int, within: float) -> Vector3:
	var points := section_points(index)
	var clamped := clampf(within, 0.0, SECTION_LENGTH)
	var unit := clamped / POINT_SPACING
	var low := clampi(int(floor(unit)), 0, points.size() - 1)
	var high := clampi(low + 1, 0, points.size() - 1)
	var a: Dictionary = points[low]
	var b: Dictionary = points[high]
	var t := clampf(unit - float(low), 0.0, 1.0)
	var pa: Vector3 = a["pos"]
	var pb: Vector3 = b["pos"]
	return pa.lerp(pb, t)


## Nearest point on the road to a world position, searching a window of
## sections around `hint_section`. Returns {"pos", "distance", "biome",
## "half_width", "section", "step", "heading"}.
##
## The window matters: this is called several times per frame (four wheels for
## surface, terrain for props) and a global search would be a disaster.
func nearest(world_position: Vector3, hint_section: int = 0) -> Dictionary:
	var best_distance := INF
	var best: Dictionary = {}
	# Search order matters at a section seam. The last point of section k and the
	# first point of section k+1 are the SAME position, so a point sitting on a
	# seam is at distance zero from two sections. Searching -2..+2 made the older
	# section win every tie, which put the car's own spawn point on section -1 -
	# a lake, mu 0.24 - instead of the forest it stands in, and the tyres spent
	# the launch on ice that was not there. Order the search by distance from the
	# hint and break exact ties towards the section that STARTS at the point.
	var offsets: Array[int] = [0, 1, -1, 2, -2]
	for offset in offsets:
		var index := hint_section + offset
		var points := section_points(index)
		var count := points.size()
		for step in count:
			var point: Dictionary = points[step]
			var position: Vector3 = point["pos"]
			var dx := world_position.x - position.x
			var dz := world_position.z - position.z
			var distance := sqrt(dx * dx + dz * dz)
			var better := distance < best_distance - 0.0001
			if not better and absf(distance - best_distance) <= 0.0001 and not best.is_empty():
				# Equal distance: prefer the section that begins here (step 0) over
				# the one that ends here (last step), and prefer the nearer hint.
				var best_step := int(best["step"])
				var best_section := int(best["section"])
				var best_count := section_points(best_section).size()
				var candidate_owns := step == 0
				var best_owns := best_step == 0
				if candidate_owns and not best_owns:
					better = true
				elif candidate_owns == best_owns and absi(offset) < absi(best_section - hint_section):
					better = true
				elif candidate_owns == best_owns and index > best_section \
						and best_step == best_count - 1 and step == 0:
					better = true
			if better:
				best_distance = distance
				best = {
					"pos": position,
					"distance": distance,
					"biome": int(point["biome"]),
					"half_width": float(point["half_width"]),
					"section": index,
					"step": step,
					"heading": float(point["heading"]),
					"s": float(point["s"]),
				}
	return best


## Cheap integer key for a surface, for the mesh painter's hot loop. String
## comparison in the inner loop of 2440 triangles per section showed up in the
## build time; an int does not.
func surface_key_for_lateral(biome: int, lateral: float, world_position: Vector3) -> int:
	match biome:
		Biome.PASS:
			if _noise_surface.get_noise_2d(world_position.x, world_position.z) < -0.15:
				return 3
			return 2 if lateral > 0.35 else 3
		Biome.LAKE:
			return 3
		Biome.VILLAGE:
			return 0 if lateral < 0.62 else 1
		Biome.FIELDS:
			return 1
		_:
			return 1 if lateral < 0.55 else 2


## Surface for a known biome at a known lateral position, 0..1 across the road.
##
## Separate from surface_at() because the road painter calls this 413 times per
## section: going through nearest() there meant 124 000 distance checks for one
## section and a 50 ms build. The painter knows both numbers already.
func surface_for_lateral(biome: int, lateral: float, world_position: Vector3,
		off_road: bool) -> String:
	if off_road:
		return "shoulder"
	match biome:
		Biome.PASS:
			var shade := _noise_surface.get_noise_2d(world_position.x, world_position.z)
			if shade < -0.15:
				return "ice"
			return "slush" if lateral > 0.35 else "ice"
		Biome.LAKE:
			return "ice"
		Biome.VILLAGE:
			return "asphalt" if lateral < 0.62 else "snow"
		Biome.FIELDS:
			return "snow"
		_:
			return "snow" if lateral < 0.55 else "slush"


## Which surface is under a point, using the same biome rules the mesh painter
## uses, so physics and visuals can never disagree.
func surface_at(world_position: Vector3, hint_section: int = 0) -> String:
	if _surface_debug:
		var debug_info := nearest(world_position, hint_section)
		if not debug_info.is_empty():
			print("[wrs2-diag] surface: pos=%s nearest=%s section=%d biome=%d half_width=%.1f dist=%.2f"
				% [str(world_position.round()), str(debug_info["pos"].round()),
					int(debug_info["section"]), int(debug_info["biome"]),
					float(debug_info["half_width"]), float(debug_info["distance"])])
			_surface_debug = false
	var info := nearest(world_position, hint_section)
	if info.is_empty():
		return "snow"
	# nearest() finds a sampled centreline point, not the nearest point on a
	# segment. Its radial distance includes up to 5 m of ALONG-road distance,
	# falsely classifying the middle of a 9 m wide road as shoulder every
	# 10 m. Only the cross-road component determines the surface under a wheel.
	var centre: Vector3 = info["pos"]
	var heading: float = info["heading"]
	var road_normal := Vector3(cos(heading), 0.0, -sin(heading))
	var distance := absf((world_position - centre).dot(road_normal))
	var half_width: float = info["half_width"]
	if distance > half_width:
		# Off the driving surface: ploughed snow either side.
		if distance > half_width + 6.0:
			return "snow"
		return "shoulder"
	var biome: int = info["biome"]
	# Wheel tracks are where the interesting grip is, so the centre and the
	# edges of the same road can differ.
	var lateral := clampf(distance / maxf(half_width, 0.1), 0.0, 1.0)
	match biome:
		Biome.PASS:
			# Ice in the shaded inside of a corner, slush in the sun.
			var shade := _noise_surface.get_noise_2d(world_position.x, world_position.z)
			if shade < -0.15:
				return "ice"
			return "slush" if lateral > 0.35 else "ice"
		Biome.LAKE:
			return "ice"
		Biome.VILLAGE:
			# Ploughed and salted in the middle, packed snow at the kerb.
			return "asphalt" if lateral < 0.62 else "snow"
		Biome.FIELDS:
			return "snow"
		_:
			# Forest: packed snow, polished in the ruts.
			return "snow" if lateral < 0.55 else "slush"


## Road elevation directly under a world position. Used for spawns and for the
## smoke test's ride-height check.
func height_at(world_position: Vector3, hint_section: int = 0) -> float:
	var info := nearest(world_position, hint_section)
	if info.is_empty():
		return 0.0
	var position: Vector3 = info["pos"]
	return position.y


## Section index that contains a world Z-ish position. The road is not aligned
## to Z, so this projects onto the nearest centre point instead of dividing.
func section_for_position(world_position: Vector3, hint_section: int = 0) -> int:
	var info := nearest(world_position, hint_section)
	if info.is_empty():
		return hint_section
	return int(info["section"])


## Transform for spawning a car: on the road, facing along it.
func spawn_transform(section: int = 0, step: int = 0) -> Transform3D:
	var points := section_points(section)
	var clamped := clampi(step, 0, points.size() - 1)
	var point: Dictionary = points[clamped]
	var position: Vector3 = point["pos"]
	var heading: float = point["heading"]
	var forward := Vector3(sin(heading), 0.0, cos(heading))
	# Godot cars face -Z, so the basis must look along the road direction.
	var basis := Basis.looking_at(forward, Vector3.UP)
	# Exactly the resting height of the suspension, so the car starts on its
	# wheels instead of dropping onto them: a 1.2 m drop put the car above the
	# reach of its own raycasts for the first frames, which is how a whole build
	# was spent watching it fall through a perfectly good road.
	return Transform3D(basis, position + Vector3.UP * RESTING_HEIGHT)


func biome_name(index: int) -> String:
	return BIOME_NAMES[biome_for_section(index)]
