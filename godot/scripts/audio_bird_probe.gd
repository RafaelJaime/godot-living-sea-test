extends Node
## Test aid (`--audio-bird-probe`): at 6 s asks Gulls.audio_bird_node() for a few nodes and logs whether they follow their bird.
var _t := 0.0
var _done := false

func _process(delta: float) -> void:
	_t += delta
	if _t < 6.0 or _done:
		return
	_done = true
	var g := get_tree().root.get_node_or_null("Main/Gulls")
	if g == null:
		print("[audio-bird] no Gulls node")
		return
	var a: Node3D = g.audio_bird_node()
	var b: Node3D = g.audio_bird_node(0)
	print("[audio-bird] random node=", a.name if a != null else "null", " bird0 node=", b.name if b != null else "null", " pos0=", b.global_position if b != null else Vector3.ZERO)
	await get_tree().create_timer(1.0).timeout
	print("[audio-bird] 1 s later pos0=", b.global_position if b != null else Vector3.ZERO, " (moved: the node follows its bird)")
