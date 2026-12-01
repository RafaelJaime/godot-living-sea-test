extends Node3D
## T2 trial preview (not part of the game): 4 Quaternius CC0 dressed sailors next to the 4 current Meshy crew, each playing a UAL clip
## directly (Quaternius rig = UAL rig, no retarget; Meshy crew use the existing baked clips). Focus-free capture:
##   ~/.claude/bin/godotsem -- 'open -g -n -W -a /Applications/Godot.app --args --path godot --log-file <log> -- --out=<abs dir>'
## Without --out it just runs the scene (interactive look).
const MESHY := [
	{"glb": "res://assets/characters/papi_fuego.glb", "h": 1.85},
	{"glb": "res://assets/characters/papi_diagnostica.glb", "h": 2.0},
	{"glb": "res://assets/characters/el_salchipapa.glb", "h": 1.8},
	{"glb": "res://assets/characters/don_omar.glb", "h": 1.8},
]
const MESHY_CLIPS := &"res://assets/anim/crew_clips.res"
const CLIP_PAIRS := [ ## [Quaternius UAL clip, Meshy baked clip]
	["Idle_Rail", &"idle_rail"], ["Walk_Carry", &"walk_carry"], ["Idle_Talking", &"idle_talking"], ["ClimbUp_1m", &"climb_up_1m"]]
const SPACING := 1.45
const GAP := 0.9

var meshy_nodes: Array[Node3D] = []
var q_nodes: Array[Node3D] = []
var meshy_ap: Array[AnimationPlayer] = []
var q_ap: Array[AnimationPlayer] = []
var cam: Camera3D
var out_dir := ""

func _ready() -> void:
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--out="):
			out_dir = a.get_slice("=", 1)
	DisplayServer.window_set_flag(DisplayServer.WINDOW_FLAG_NO_FOCUS, true) # never steal keyboard focus
	get_window().content_scale_mode = Window.CONTENT_SCALE_MODE_DISABLED
	get_window().size = Vector2i(2400, 760)
	_environment()
	var looks := QuaterniusLooks.all()
	for i in 4:
		var m := _meshy(MESHY[i], i)
		meshy_nodes.append(m)
	for i in 4:
		var q := QuaterniusSailor.build(looks[i])
		add_child(q)
		q.position = Vector3(_x(4 + i), 0, 0)
		q_nodes.append(q)
		q_ap.append(QuaterniusSailor.add_clips(q))
	cam = Camera3D.new()
	cam.fov = 38
	add_child(cam)
	cam.current = true
	_place_front()
	for i in 4: # interactive: each plays a different clip
		q_ap[i].play(CLIP_PAIRS[i][0])
		meshy_ap[i].play("m/" + String(CLIP_PAIRS[i][1]))
	if out_dir != "":
		_capture.call_deferred()

func _x(slot: int) -> float:
	return (slot - 3.5) * SPACING + (GAP if slot >= 4 else -GAP) * 0.5

func _environment() -> void:
	var env := Environment.new()
	env.background_mode = Environment.BG_COLOR
	env.background_color = Color(0.52, 0.64, 0.78)
	env.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	env.ambient_light_color = Color(0.62, 0.68, 0.78)
	env.ambient_light_energy = 0.8
	env.tonemap_mode = Environment.TONE_MAPPER_FILMIC
	var we := WorldEnvironment.new()
	we.environment = env
	add_child(we)
	var sun := DirectionalLight3D.new() ## low warm afternoon sun like the deck
	sun.rotation_degrees = Vector3(-38, -28, 0)
	sun.light_color = Color(1.0, 0.92, 0.78)
	sun.light_energy = 1.7
	sun.shadow_enabled = true
	add_child(sun)
	var fill := DirectionalLight3D.new()
	fill.rotation_degrees = Vector3(-15, 150, 0)
	fill.light_color = Color(0.7, 0.8, 1.0)
	fill.light_energy = 0.35
	add_child(fill)
	var deck := MeshInstance3D.new() ## planks
	var pm := PlaneMesh.new()
	pm.size = Vector2(26, 5)
	deck.mesh = pm
	var dm := StandardMaterial3D.new()
	dm.albedo_color = Color(0.40, 0.29, 0.19)
	dm.roughness = 0.85
	deck.material_override = dm
	add_child(deck)
	for k in range(-12, 13):
		var plank := MeshInstance3D.new()
		var bm := BoxMesh.new()
		bm.size = Vector3(0.025, 0.004, 5)
		plank.mesh = bm
		plank.position = Vector3(k * 0.5, 0.002, 0)
		var pmat := StandardMaterial3D.new()
		pmat.albedo_color = Color(0.18, 0.12, 0.08)
		plank.material_override = pmat
		add_child(plank)

func _meshy(cfg: Dictionary, i: int) -> Node3D:
	var n := (load(cfg["glb"]) as PackedScene).instantiate() as Node3D
	add_child(n)
	var sk := n.find_children("*", "Skeleton3D", true, false)[0] as Skeleton3D
	var ap := n.find_children("*", "AnimationPlayer", true, false)[0] as AnimationPlayer
	# height normalisation as the ship's crew slots do (target_height): measure the skinned meshes at rest
	var top := -INF
	var bottom := INF
	for b in sk.get_bone_count():
		var y := (sk.global_transform * sk.get_bone_global_rest(b).origin).y
		top = maxf(top, y)
		bottom = minf(bottom, y)
	top += 0.11 * (top - bottom) # head bone sits below the crown
	print("[preview] meshy bone span ", top - bottom)
	var s := float(cfg["h"]) / maxf(top - bottom, 0.001)
	n.scale = Vector3.ONE * s
	n.position = Vector3(_x(i), -bottom * s, 0)
	var src := load(String(MESHY_CLIPS)) as AnimationLibrary
	var ratio := sk.get_bone_global_rest(sk.find_bone("Hips")).origin.y / float(src.get_meta("source_hips_y", 95.36))
	var lib := AnimationLibrary.new()
	for pair in CLIP_PAIRS:
		var a := src.get_animation(pair[1]).duplicate() as Animation
		for t in a.get_track_count():
			if a.track_get_type(t) == Animation.TYPE_POSITION_3D and String(a.track_get_path(t)).ends_with(":Hips"):
				for k in a.track_get_key_count(t):
					a.track_set_key_value(t, k, (a.track_get_key_value(t, k) as Vector3) * ratio)
		a.loop_mode = Animation.LOOP_LINEAR
		lib.add_animation(pair[1], a)
	ap.add_animation_library("m", lib)
	meshy_ap.append(ap)
	print("[preview] meshy ", n.name, " scale ", s, " bones ", sk.get_bone_count())
	return n

func _place_front() -> void:
	cam.position = Vector3(0, 1.25, 8.6)
	cam.look_at(Vector3(0, 0.95, 0))

func _place_three() -> void:
	cam.position = Vector3(6.3, 1.7, 6.4)
	cam.look_at(Vector3(0.4, 0.95, 0))

func _frames(n: int = 3) -> void:
	for _i in n:
		await get_tree().process_frame

func _pose_all(pair_idx: int, t_frac: float) -> void:
	for i in 4:
		q_ap[i].play(CLIP_PAIRS[pair_idx][0])
		q_ap[i].seek(t_frac * q_ap[i].current_animation_length, true)
		q_ap[i].pause()
		meshy_ap[i].play("m/" + String(CLIP_PAIRS[pair_idx][1]))
		meshy_ap[i].seek(t_frac * meshy_ap[i].current_animation_length, true)
		meshy_ap[i].pause()

func _shot(name: String) -> void:
	await _frames(4)
	var img := get_viewport().get_texture().get_image()
	var err := img.save_png(out_dir.path_join(name + ".png"))
	print("[preview] shot ", name, " err=", err)

func _hand_cam(node: Node3D, bone: String, side: float) -> void:
	var sk := node.find_children("*", "Skeleton3D", true, false)[0] as Skeleton3D
	var p := sk.global_transform * sk.get_bone_global_pose(sk.find_bone(bone)).origin
	cam.fov = 24
	cam.position = p + Vector3(side * 0.15, 0.1, 0.62)
	cam.look_at(p)

func _capture() -> void:
	DirAccess.make_dir_recursive_absolute(out_dir)
	await _frames(8)
	for pi in 4:
		_pose_all(pi, 0.35)
		await _shot("front_%s" % String(CLIP_PAIRS[pi][1]))
	_pose_all(2, 0.35)
	_place_three()
	await _shot("three_quarter_idle_talking")
	_pose_all(0, 0.35)
	await _shot("three_quarter_idle_rail")
	# hands close-ups: the talking idle shows open hands; one sailor per shot (left: current Meshy mitten, right: Quaternius fingers)
	_pose_all(2, 0.5)
	cam.fov = 24
	for i in 4:
		_hand_cam(q_nodes[i], "hand_r", 0.0)
		await _shot("hands_quaternius_%d" % (i + 1))
	_hand_cam(meshy_nodes[0], "RightHand", 0.0)
	await _shot("hands_meshy_papi_fuego")
	print("[preview] done")
	get_tree().quit()
