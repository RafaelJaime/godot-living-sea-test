@tool
extends SceneTree
## T2 trial dev tool: copies a few clips verbatim (UAL bone names, no retarget) out of the git-ignored Quaternius UAL 1/2 Standard GLBs
## (CC0, assets/anim_src/spike/) into a committed AnimationLibrary, so the Quaternius character preview plays them without the source GLBs.
## Usage: godot --headless --path godot -s tools/quaternius_clips_extract.gd
const OUT := "res://assets/characters/quaternius/ual_native_clips.res"
const SOURCES := {
	"res://assets/anim_src/spike/UAL1_Standard.glb": ["Idle_Talking", "Walk"],
	"res://assets/anim_src/spike/UAL2_Standard.glb": ["Idle_Rail", "Walk_Carry", "ClimbUp_1m"],
}
const LOOPS := ["Idle_Talking", "Walk", "Idle_Rail", "Walk_Carry"]

func _initialize() -> void:
	var lib := AnimationLibrary.new()
	for path in SOURCES:
		var inst := (load(path) as PackedScene).instantiate()
		root.add_child(inst)
		var ap := inst.find_children("*", "AnimationPlayer", true, false)[0] as AnimationPlayer
		for n in SOURCES[path]:
			var a := ap.get_animation(n).duplicate() as Animation
			a.loop_mode = Animation.LOOP_LINEAR if n in LOOPS else Animation.LOOP_NONE
			lib.add_animation(n, a)
			print("[extract] ", n, " len=", a.length, " tracks=", a.get_track_count())
		inst.queue_free()
	print("[extract] save ", ResourceSaver.save(lib, OUT))
	quit()
