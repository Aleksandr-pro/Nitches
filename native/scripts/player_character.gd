class_name NativePlayerCharacter
extends Node3D

## 0.3.28: procedural locomotion for the jointed player avatar.
## 0.3.37: VitruvianGodot photoreal human (CC0, github.com/ibrews/VitruvianGodot).
##
## Two problems had to be solved to make this model actually walk:
##
## 1. The GLB that ships in the upstream repo has *no head*.  `vitruvian_body.glb`
##    stops at the neck (its tallest vertex is y=1.50 m); the face is a separate
##    `vitruvian_head.glb` that the upstream look-dev scene parents to the
##    `mixamorig:Head` bone with a BoneAttachment3D.  We do the same here.
## 2. The GLB materials carry no textures at all — upstream paints the skin at
##    runtime through a MatMADNESS skin shader.  Without that the man is grey
##    clay.  We resolve the staged PBR maps (albedo / normal / roughness) onto
##    each surface here, in code, so the asset stays portable.
##
## Locomotion itself drives the Mixamo clips on the imported AnimationPlayer
## (Idle / Walk / Sway / Turn).  Movement physics lives in main.gd
## (`_step_on_foot`); this node only turns ground speed into a readable gait.
## The legacy 12-joint procedural avatar is kept as a fallback.

const BODY_MODEL := "res://assets/characters/vitruvian_body.glb"
const HEAD_MODEL := "res://assets/characters/vitruvian_head.glb"
const TEX_DIR := "res://assets/characters/textures/"

## Alignment constants, metres.  Both GLBs are authored in the same world
## space (neck stump at y=1.50, head spans y=1.47..1.75), so the head needs no
## scaling — only a small seat offset so the neck seam closes.
const HEAD_LOCAL_OFFSET := Vector3(0.0, 0.0, 0.0)
const HEAD_BONE_NAME := "mixamorig:Head"
const HEAD_BONE_NAME_ALT := "mixamorig_Head"

var _model: Node3D
var _head_rig: Node3D
var _animation_player: AnimationPlayer
var _skeleton: Skeleton3D

var _torso: Node3D
var _head: Node3D
var _thigh_l: Node3D
var _shin_l: Node3D
var _foot_l: Node3D
var _thigh_r: Node3D
var _shin_r: Node3D
var _foot_r: Node3D
var _upper_arm_l: Node3D
var _forearm_l: Node3D
var _upper_arm_r: Node3D
var _forearm_r: Node3D

var _phase := 0.0
var _move_weight := 0.0
var _speed_blend := 0.0
var _idle_timer := 0.0
var _using_anim_player := false
var _anim_speed_scale := 1.0
var _head_attached := false
var _head_bone_idx := -1
var _current_anim := ""


func _find_limb(limb_name: String) -> Node3D:
	if _model == null:
		return null
	var found := _model.find_child(limb_name, true, false)
	return found as Node3D


func bind_model(model: Node3D) -> void:
	_model = model
	add_child(model)
	_animation_player = _find_animation_player(model)
	_skeleton = _find_skeleton(model)
	_attach_head(model)
	_apply_skin_materials(model)
	if _animation_player != null:
		# Looping keeps the Mixamo clips alive; the upstream scene does the
		# same before presenting them.
		for anim_name in _animation_player.get_animation_list():
			var anim := _animation_player.get_animation(anim_name)
			if anim != null:
				anim.loop_mode = Animation.LOOP_LINEAR
		_using_anim_player = _animation_player.get_animation_list().size() > 0
		_play_anim("Idle")
		return
	# Legacy 12-joint hierarchy for procedural posing.
	_torso = _find_limb("Torso")
	_head = _find_limb("Head")
	_thigh_l = _find_limb("ThighL")
	_shin_l = _find_limb("ShinL")
	_foot_l = _find_limb("FootL")
	_thigh_r = _find_limb("ThighR")
	_shin_r = _find_limb("ShinR")
	_foot_r = _find_limb("FootR")
	_upper_arm_l = _find_limb("UpperArmL")
	_forearm_l = _find_limb("ForearmL")
	_upper_arm_r = _find_limb("UpperArmR")
	_forearm_r = _find_limb("ForearmR")


## The body GLB is headless: parent the separate head model to the Head bone.
func _attach_head(body: Node3D) -> void:
	if not ResourceLoader.exists(HEAD_MODEL):
		return
	# Refuse to double-attach if the body ever ships with a built-in head.
	if body.find_child("VitruvianHead", true, false) != null:
		return
	var head_scene := load(HEAD_MODEL) as PackedScene
	if head_scene == null:
		return
	var head := head_scene.instantiate() as Node3D
	if head == null:
		return
	head.name = "VitruvianHead"
	var parent: Node3D = body
	if _skeleton != null:
		var bone_idx := _skeleton.find_bone(HEAD_BONE_NAME)
		if bone_idx < 0:
			bone_idx = _skeleton.find_bone(HEAD_BONE_NAME_ALT)
		if bone_idx >= 0:
			_head_bone_idx = bone_idx
			var attach := BoneAttachment3D.new()
			attach.name = "HeadAttach"
			_skeleton.add_child(attach)
			attach.bone_idx = bone_idx
			var rig := Node3D.new()
			rig.name = "HeadRig"
			rig.position = HEAD_LOCAL_OFFSET
			attach.add_child(rig)
			parent = rig
			_head_rig = rig
	parent.add_child(head)
	# Both GLBs are authored in the SAME space: the head vertices already sit at
	# y≈1.47..1.75, exactly where the body's neck stump ends (y≈1.50), so the
	# head itself needs no offset — only the bone's rest transform has to go.
	#
	# The Head bone's rest origin sits at y=1.534, so a BoneAttachment3D parent
	# adds that offset to geometry that is ALREADY authored at y=1.47..1.75.
	# Putting the rig at identity therefore lifts the face ~1.53 m above the
	# neck (verified against the GLB: the head would span y=3.00..3.28).  We
	# cancel the bone's rest transform instead, which lands the authored head
	# exactly on the authored neck and still follows the bone once animated.
	if _head_rig != null:
		var rest_inverse := Transform3D(Basis(), Vector3.ZERO)
		if _skeleton != null and _head_bone_idx >= 0:
			rest_inverse = _skeleton.get_bone_global_rest(_head_bone_idx).affine_inverse()
		_head_rig.transform = rest_inverse
	_head_attached = true


## The upstream GLB ships untextured grey materials.  Resolve the staged PBR
## maps per surface so the avatar reads as a person, not as clay.
func _apply_skin_materials(root: Node3D) -> void:
	var meshes: Array[MeshInstance3D] = []
	_collect_meshes(root, meshes)
	for mesh_instance in meshes:
		var mesh := mesh_instance.mesh
		if mesh == null:
			continue
		var node_name := mesh_instance.name.to_lower()
		for surface in mesh.get_surface_count():
			var override := _material_for_surface(mesh_instance, mesh, surface, node_name)
			if override != null:
				mesh_instance.set_surface_override_material(surface, override)


func _collect_meshes(node: Node, out: Array[MeshInstance3D]) -> void:
	if node is MeshInstance3D:
		out.append(node as MeshInstance3D)
	for child in node.get_children():
		_collect_meshes(child, out)


func _texture(file_name: String) -> Texture2D:
	var path := TEX_DIR + file_name
	if ResourceLoader.exists(path):
		return load(path) as Texture2D
	return null


func _material_for_surface(mesh_instance: MeshInstance3D, mesh: Mesh, surface: int, node_name: String) -> Material:
	var source := mesh.surface_get_material(surface)
	var mat_name := (source.resource_name if source != null else "").split(".")[0]
	var in_head := node_name.contains("head") or node_name.contains("eye") or node_name.contains("cm_vitruvian.001")
	match mat_name:
		"VitBody":
			return _make_skin("vit_body_bc.jpg", "vit_body_n.jpg", "vit_body_rough.jpg", 0.9, 0.55)
		"VitSkin":
			return _make_skin("vit_face_bc.jpg", "vit_face_n.jpg", "vit_face_rough.jpg", 0.95, 0.5)
		"VitShirt":
			return _make_cloth(Color(0.17, 0.21, 0.29), 0.88, 26.0)
		"VitPants":
			return _make_cloth(Color(0.10, 0.11, 0.15), 0.92, 34.0)
		"VitShoes":
			return _make_flat(Color(0.045, 0.045, 0.052), 0.5)
		"VitSclera":
			return _make_flat(Color(0.86, 0.85, 0.84), 0.22, _texture("vit_sclera.png"))
		"VitIris":
			return _make_flat(Color(0.36, 0.22, 0.10), 0.18, _texture("vit_iris.jpg"))
		"VitMouth":
			return _make_flat(Color(0.58, 0.29, 0.28), 0.55, _texture("vit_mouth.jpg"))
		"VitCornea2":
			var cornea := StandardMaterial3D.new()
			cornea.albedo_color = Color(1, 1, 1, 0.06)
			cornea.roughness = 0.03
			cornea.metallic = 0.0
			cornea.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
			cornea.cull_mode = BaseMaterial3D.CULL_DISABLED
			return cornea
		"VitEyeBack":
			return _make_flat(Color(0.05, 0.02, 0.02), 0.9)
		"VitEyeshadow":
			return _make_flat(Color(0.09, 0.05, 0.045), 0.75)
		"VitTearline":
			var tear := _make_flat(Color(0.55, 0.40, 0.38, 0.45), 0.12)
			tear.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
			return tear
		"VitCaruncle":
			return _make_flat(Color(0.72, 0.42, 0.40), 0.35)
		_:
			if in_head and source is StandardMaterial3D:
				return null
			return null


func _make_skin(albedo_file: String, normal_file: String, rough_file: String, roughness: float, sss: float) -> StandardMaterial3D:
	var mat := StandardMaterial3D.new()
	var albedo := _texture(albedo_file)
	if albedo != null:
		mat.albedo_texture = albedo
	mat.albedo_color = Color(1, 1, 1)
	mat.roughness = roughness
	mat.metallic = 0.0
	var normal := _texture(normal_file)
	if normal != null:
		mat.normal_enabled = true
		mat.normal_texture = normal
		mat.normal_scale = 0.85
	# The staged micro-detail (pores, stubble, skin creases) only survives if the
	# per-pixel roughness map reaches the shader: without it the skin reads as a
	# uniform waxy surface, which is exactly the "clay" look we were told to kill.
	var rough_map := _texture(rough_file)
	if rough_map != null:
		# The staged vit_*_rough maps are plain 8-bit greyscale (verified:
		# R==G==B, mean 142-150), so the red channel carries the value.
		mat.roughness_texture = rough_map
		mat.roughness_texture_channel = BaseMaterial3D.TEXTURE_CHANNEL_RED
	mat.texture_filter = BaseMaterial3D.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS_ANISOTROPIC
	# Godot 4 has no cheap runtime SSS; rim + slight translucency reads closer
	# to skin than a flat Principled surface at gameplay distance.
	mat.rim_enabled = true
	mat.rim = 0.22
	mat.rim_tint = 0.45
	mat.clearcoat_enabled = true
	mat.clearcoat = sss * 0.12
	mat.clearcoat_roughness = 0.62
	mat.cull_mode = BaseMaterial3D.CULL_DISABLED
	return mat


func _make_cloth(color: Color, roughness: float, uv_scale: float) -> StandardMaterial3D:
	var mat := StandardMaterial3D.new()
	mat.albedo_color = color
	mat.roughness = roughness
	mat.metallic = 0.0
	var weave := _texture("vit_fabric_n.png")
	if weave != null:
		mat.normal_enabled = true
		mat.normal_texture = weave
		mat.normal_scale = 0.35
		mat.uv1_triplanar = true
		mat.uv1_scale = Vector3(uv_scale, uv_scale, uv_scale)
	mat.cull_mode = BaseMaterial3D.CULL_DISABLED
	return mat


func _make_flat(color: Color, roughness: float, albedo: Texture2D = null) -> StandardMaterial3D:
	var mat := StandardMaterial3D.new()
	mat.albedo_color = color
	mat.roughness = roughness
	mat.metallic = 0.0
	if albedo != null:
		mat.albedo_texture = albedo
	return mat


func _find_animation_player(node: Node) -> AnimationPlayer:
	if node is AnimationPlayer:
		return node as AnimationPlayer
	for child in node.get_children():
		var found := _find_animation_player(child)
		if found != null:
			return found
	return null


func _find_skeleton(node: Node) -> Skeleton3D:
	if node is Skeleton3D:
		return node as Skeleton3D
	for child in node.get_children():
		var found := _find_skeleton(child)
		if found != null:
			return found
	return null


func _play_anim(anim_name: String) -> void:
	if _animation_player == null:
		return
	if _current_anim == anim_name and _animation_player.is_playing():
		return
	_current_anim = anim_name
	if not _animation_player.has_animation(anim_name):
		return
	_animation_player.play(anim_name, 0.18)


func has_limb_hierarchy() -> bool:
	# The Mixamo rig counts as a valid articulated avatar even though the
	# legacy 12-joint nodes do not exist on it.
	if _using_anim_player and _skeleton != null:
		return _skeleton.get_bone_count() > 0
	return (
		_torso != null
		and _head != null
		and _thigh_l != null
		and _shin_l != null
		and _foot_l != null
		and _thigh_r != null
		and _shin_r != null
		and _foot_r != null
		and _upper_arm_l != null
		and _forearm_l != null
		and _upper_arm_r != null
		and _forearm_r != null
	)


## True when the head mesh actually sits on the neck.  The seat is expressed by
## the head rig cancelling the Head bone's rest transform, so we check the
## resulting world-space head height against the body's authored neck line
## (neck stump y≈1.50, crown y≈1.75).  A head that flies above the neck or sinks
## into the chest fails here, which is what the CI smoke asserts.
func head_seat_state() -> Dictionary:
	var state := {"attached": _head_attached, "height": 0.0, "ok": false}
	if _head_rig == null or not is_instance_valid(_head_rig):
		return state
	var meshes: Array[MeshInstance3D] = []
	_collect_meshes(_head_rig, meshes)
	if meshes.is_empty():
		return state
	var lowest := INF
	var highest := -INF
	for visual in meshes:
		if visual.mesh == null:
			continue
		var box := visual.global_transform * visual.mesh.get_aabb()
		lowest = minf(lowest, box.position.y)
		highest = maxf(highest, box.end.y)
	if lowest == INF:
		return state
	# Express the span relative to the actor root, which is authored at the feet.
	var root_y := global_position.y
	state["low"] = lowest - root_y
	state["height"] = highest - root_y
	state["ok"] = lowest - root_y > 1.20 and highest - root_y < 2.05 and highest > lowest
	return state


func get_locomotion_state() -> Dictionary:
	return {
		"phase": _phase,
		"move_weight": _move_weight,
		"speed_blend": _speed_blend,
		"has_limbs": has_limb_hierarchy(),
		"using_animation": _using_anim_player,
		"animation": _current_anim,
		"has_head": _head_rig != null or _model != null and _model.find_child("VitruvianHead", true, false) != null,
		"head_seat": head_seat_state(),
	}


func _set_limb_x(limb: Node3D, angle: float) -> void:
	if limb != null:
		limb.rotation.x = angle


## Poses the avatar for this frame.  `speed_mps` is the actual
## horizontal ground speed (post-collision), so pushing against a
## wall idles instead of moonwalking.
func set_locomotion(speed_mps: float, grounded: bool, delta: float) -> void:
	if _model == null:
		return
	_idle_timer += maxf(delta, 0.0)
	var target_move := 1.0 if (grounded and speed_mps > 0.12) else 0.0
	_move_weight = lerpf(_move_weight, target_move, clampf(delta * 7.0, 0.0, 1.0))
	_speed_blend = lerpf(_speed_blend, clampf(speed_mps / 5.5, 0.0, 1.0), clampf(delta * 5.0, 0.0, 1.0))

	if _using_anim_player and _animation_player != null:
		var want_walk := grounded and speed_mps > 0.12
		if not grounded:
			_play_anim("Turn")
		elif want_walk:
			_play_anim("Walk")
			# Match footfall rate to ground speed: Mixamo's Walk is authored
			# around 1.4 m/s, so a 5.5 m/s run needs a faster playback.
			var walk_rate := clampf(speed_mps / 1.45, 0.75, 2.6)
			_animation_player.speed_scale = walk_rate
		else:
			_play_anim("Idle")
			_animation_player.speed_scale = 1.0
		return

	# Legacy procedural limb posing.
	if grounded and speed_mps > 0.05:
		_phase = wrapf(_phase + delta * TAU * lerpf(1.8, 2.55, _speed_blend), 0.0, TAU)

	var swing := lerpf(0.52, 0.88, _speed_blend) * _move_weight
	var stride := sin(_phase)
	var thigh_l_angle := swing * stride
	var thigh_r_angle := -swing * stride
	var knee_amp := lerpf(0.55, 1.05, _speed_blend) * _move_weight
	var shin_l_angle := -knee_amp * maxf(0.0, sin(_phase - 0.85)) - 0.04 * _move_weight
	var shin_r_angle := -knee_amp * maxf(0.0, sin(_phase + PI - 0.85)) - 0.04 * _move_weight
	var foot_l_angle := -(thigh_l_angle + shin_l_angle) * 0.6
	var foot_r_angle := -(thigh_r_angle + shin_r_angle) * 0.6
	var arm_swing := swing * 0.72
	var upper_l_angle := -arm_swing * stride
	var upper_r_angle := arm_swing * stride
	var elbow_base := lerpf(0.16, 0.5, _speed_blend) * _move_weight + 0.06
	var forearm_l_angle := elbow_base - arm_swing * 0.35 * stride
	var forearm_r_angle := elbow_base + arm_swing * 0.35 * stride
	var breathe := sin(_idle_timer * 1.7) * 0.014 * (1.0 - _move_weight)
	var torso_pitch := -(0.05 + 0.09 * _speed_blend) * _move_weight + breathe
	var torso_yaw := 0.075 * stride * _move_weight

	if not grounded:
		thigh_l_angle = lerpf(thigh_l_angle, 0.38, 0.75)
		thigh_r_angle = lerpf(thigh_r_angle, -0.3, 0.75)
		shin_l_angle = lerpf(shin_l_angle, -0.55, 0.75)
		shin_r_angle = lerpf(shin_r_angle, -0.4, 0.75)
		foot_l_angle = lerpf(foot_l_angle, 0.25, 0.75)
		foot_r_angle = lerpf(foot_r_angle, 0.25, 0.75)
		upper_l_angle = lerpf(upper_l_angle, 0.5, 0.6)
		upper_r_angle = lerpf(upper_r_angle, 0.5, 0.6)
		forearm_l_angle = lerpf(forearm_l_angle, 0.45, 0.6)
		forearm_r_angle = lerpf(forearm_r_angle, 0.45, 0.6)
		torso_pitch = lerpf(torso_pitch, -0.06, 0.6)

	_set_limb_x(_thigh_l, thigh_l_angle)
	_set_limb_x(_shin_l, shin_l_angle)
	_set_limb_x(_foot_l, foot_l_angle)
	_set_limb_x(_thigh_r, thigh_r_angle)
	_set_limb_x(_shin_r, shin_r_angle)
	_set_limb_x(_foot_r, foot_r_angle)
	_set_limb_x(_upper_arm_l, upper_l_angle)
	_set_limb_x(_forearm_l, forearm_l_angle)
	_set_limb_x(_upper_arm_r, upper_r_angle)
	_set_limb_x(_forearm_r, forearm_r_angle)
	if _torso != null:
		_torso.rotation.x = torso_pitch
		_torso.rotation.y = torso_yaw
	if _head != null:
		_head.rotation.x = -torso_pitch * 0.72
		_head.rotation.y = -torso_yaw * 0.5
	_model.position.y = absf(sin(_phase)) * lerpf(0.035, 0.055, _speed_blend) * _move_weight
