extends SceneTree
## T2 trial: prints the Quaternius character rig and compares it with the UAL clip rig (bones, rest pose, finger bones, tracks).
const BASE := "res://assets/characters/quaternius/base/Superhero_Male_FullBody.gltf"
const UAL := ["res://assets/anim_src/spike/UAL1_Standard.glb", "res://assets/anim_src/spike/UAL2_Standard.glb"]
const CLIPS := ["Idle_Rail", "Walk_Carry", "Idle_Talking", "ClimbUp_1m"]

func _init() -> void:
	_run.call_deferred()

func _skel(n: Node) -> Skeleton3D:
	return n.find_children("*", "Skeleton3D", true, false)[0]

func _run() -> void:
	var qa := (load(BASE) as PackedScene).instantiate()
	root.add_child(qa)
	var qs := _skel(qa)
	print("[rig] quaternius bones=", qs.get_bone_count(), " skeleton_path=", qa.get_path_to(qs))
	var fingers := 0
	for i in qs.get_bone_count():
		var n := qs.get_bone_name(i)
		if n.begins_with("thumb") or n.begins_with("index") or n.begins_with("middle") or n.begins_with("ring") or n.begins_with("pinky"):
			fingers += 1
	print("[rig] finger bones=", fingers)
	for c in qs.get_children():
		if c is MeshInstance3D:
			print("[rig] mesh ", c.name, " aabb=", c.get_aabb(), " surfaces=", c.mesh.get_surface_count())
	var hips := qs.find_bone("pelvis")
	print("[rig] pelvis rest y=", qs.get_bone_global_rest(hips).origin.y, " head rest y=", qs.get_bone_global_rest(qs.find_bone("Head")).origin.y)
	for p in UAL:
		var ua := (load(p) as PackedScene).instantiate()
		root.add_child(ua)
		var us := _skel(ua)
		var same := us.get_bone_count() == qs.get_bone_count()
		var max_d := 0.0
		var max_a := 0.0
		var missing := []
		for i in us.get_bone_count():
			var j := qs.find_bone(us.get_bone_name(i))
			if j < 0:
				missing.append(us.get_bone_name(i))
				continue
			max_d = maxf(max_d, us.get_bone_rest(i).origin.distance_to(qs.get_bone_rest(j).origin))
			max_a = maxf(max_a, rad_to_deg(us.get_bone_rest(i).basis.get_rotation_quaternion().angle_to(qs.get_bone_rest(j).basis.get_rotation_quaternion())))
			if us.get_bone_parent(i) >= 0 and j >= 0 and qs.get_bone_parent(j) >= 0 and qs.get_bone_name(qs.get_bone_parent(j)) != us.get_bone_name(us.get_bone_parent(i)):
				missing.append("parent:" + us.get_bone_name(i))
		print("[rig] ", p.get_file(), " bones=", us.get_bone_count(), " same_count=", same, " missing_or_reparented=", missing, " max_rest_pos_diff=", max_d, " max_rest_rot_diff_deg=", max_a, " skel_path=", ua.get_path_to(us))
		var ap := ua.find_children("*", "AnimationPlayer", true, false)[0] as AnimationPlayer
		for cn in CLIPS:
			if ap.has_animation(cn):
				var a := ap.get_animation(cn)
				var bad := 0
				var sample := ""
				for t in a.get_track_count():
					var tp := str(a.track_get_path(t))
					sample = tp
					var bn := tp.get_slice(":", 1)
					if qs.find_bone(bn) < 0:
						bad += 1
				print("[rig]   clip ", cn, " len=", a.length, " tracks=", a.get_track_count(), " tracks_without_bone=", bad, " sample=", sample)
	quit()
