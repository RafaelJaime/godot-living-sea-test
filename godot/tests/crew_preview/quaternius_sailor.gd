class_name QuaterniusSailor
extends RefCounted
## T2 trial: dresses the Quaternius CC0 base character (Universal Base Characters, Standard) with modular outfit parts
## (Modular Character Outfits - Fantasy, Standard) and rigged hair. Every piece shares the same 65-bone skeleton and is re-parented under
## the base skeleton, so one AnimationPlayer drives the whole sailor. Nothing here touches the running crew.

const ROOT := "res://assets/characters/quaternius/"
const BASE := ROOT + "base/Superhero_Male_FullBody.gltf"
const OUTFIT_FMT := ROOT + "outfits/%s.gltf"
const HAIR_FMT := ROOT + "hair/%s.gltf"
const CLIPS := ROOT + "ual_native_clips.res"
const HEAD_BONES: Array[StringName] = [&"Head", &"neck_01"]
const SKIN_MATS: Array[String] = ["MI_Superhero_Male", "MI_Regular_Male"]
const CLOTH_MATS: Array[String] = ["MI_Peasant", "MI_Ranger"]

## look: {id, parts: Array[String] (outfit gltf names), hair: Array[String], cloth_tint: Dictionary part->Color (optional), cloth: Color, skin: Color, hair_tint: Color, scale: float}
static func build(look: Dictionary) -> Node3D:
	var base := (load(BASE) as PackedScene).instantiate() as Node3D
	base.name = String(look.get("id", "sailor"))
	var sk := base.find_children("*", "Skeleton3D", true, false)[0] as Skeleton3D
	for c in sk.get_children():
		if c is MeshInstance3D and c.name == "SuperHero_Male":
			_keep_head_only(c as MeshInstance3D, sk, look)
	for p in look.get("parts", []):
		_attach(sk, OUTFIT_FMT % p, look, false)
	for h in look.get("hair", []):
		_attach(sk, HAIR_FMT % h, look, true)
	var s := float(look.get("scale", 1.0))
	base.scale = Vector3.ONE * s
	return base

static func _attach(sk: Skeleton3D, path: String, look: Dictionary, is_hair: bool) -> void:
	var inst := (load(path) as PackedScene).instantiate()
	var src_sk := inst.find_children("*", "Skeleton3D", true, false)[0] as Skeleton3D
	for c in src_sk.get_children():
		if c is MeshInstance3D:
			var mi := c as MeshInstance3D
			src_sk.remove_child(mi)
			mi.owner = null
			sk.add_child(mi)
			mi.skeleton = NodePath("..")
			_tint(mi, look, is_hair)
	inst.free()

static func _tint(mi: MeshInstance3D, look: Dictionary, is_hair: bool) -> void:
	for s in mi.mesh.get_surface_count():
		var m := mi.mesh.surface_get_material(s) as BaseMaterial3D
		if m == null:
			continue
		var mn := m.resource_name
		var col := Color.WHITE
		if is_hair:
			col = look.get("hair_tint", Color.WHITE)
		elif mn in SKIN_MATS:
			col = look.get("skin", Color.WHITE)
		elif mn in CLOTH_MATS:
			var per: Dictionary = look.get("part_tint", {})
			col = per.get(mi.name, look.get("cloth", Color.WHITE))
		if col != Color.WHITE:
			var d := m.duplicate() as BaseMaterial3D
			d.albedo_color = col
			mi.set_surface_override_material(s, d)

## The base mesh is one skinned surface (head + body): keep only the triangles whose vertices all belong to the head/neck bones, the outfit covers the rest.
static func _keep_head_only(mi: MeshInstance3D, sk: Skeleton3D, look: Dictionary) -> void:
	var am := mi.mesh as ArrayMesh
	var arrays := am.surface_get_arrays(0)
	var bones: PackedInt32Array = arrays[Mesh.ARRAY_BONES]
	var weights: PackedFloat32Array = arrays[Mesh.ARRAY_WEIGHTS]
	var idx: PackedInt32Array = arrays[Mesh.ARRAY_INDEX]
	var per := bones.size() / (arrays[Mesh.ARRAY_VERTEX] as PackedVector3Array).size()
	var vcount := (arrays[Mesh.ARRAY_VERTEX] as PackedVector3Array).size()
	var is_head := PackedByteArray()
	is_head.resize(vcount)
	for v in vcount:
		var best := -1
		var bw := -1.0
		for k in per:
			if weights[v * per + k] > bw:
				bw = weights[v * per + k]
				best = bones[v * per + k]
		var bname := _bind_name(mi, sk, best)
		is_head[v] = 1 if StringName(bname) in HEAD_BONES else 0
	var kept := PackedInt32Array()
	for t in range(0, idx.size(), 3):
		if is_head[idx[t]] == 1 and is_head[idx[t + 1]] == 1 and is_head[idx[t + 2]] == 1:
			kept.append(idx[t]); kept.append(idx[t + 1]); kept.append(idx[t + 2])
	arrays[Mesh.ARRAY_INDEX] = kept
	var out := ArrayMesh.new()
	out.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	var mat := am.surface_get_material(0)
	var skin_col: Color = look.get("skin", Color.WHITE)
	if mat is BaseMaterial3D and skin_col != Color.WHITE:
		mat = mat.duplicate()
		(mat as BaseMaterial3D).albedo_color = skin_col
	out.surface_set_material(0, mat)
	mi.mesh = out
	print("[sailor] ", look.get("id"), " head triangles kept ", kept.size() / 3, " of ", idx.size() / 3)

static func _bind_name(mi: MeshInstance3D, sk: Skeleton3D, bone_idx: int) -> String:
	if mi.skin != null and bone_idx >= 0 and bone_idx < mi.skin.get_bind_count():
		var n := mi.skin.get_bind_name(bone_idx)
		if n != &"":
			return String(n)
		return sk.get_bone_name(mi.skin.get_bind_bone(bone_idx))
	return sk.get_bone_name(bone_idx) if bone_idx >= 0 else ""

## Adds an AnimationPlayer playing the UAL clips verbatim (same bone names and skeleton path as the UAL source).
static func add_clips(sailor: Node3D) -> AnimationPlayer:
	var ap := AnimationPlayer.new()
	sailor.add_child(ap)
	ap.root_node = ap.get_path_to(sailor)
	ap.add_animation_library("", load(CLIPS) as AnimationLibrary)
	return ap
