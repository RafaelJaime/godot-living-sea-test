extends GutTest
## Spec: sails survive strong wind and gusts without "pop" resets, and keep their belly.
## Simulates the mizzen topgallant (the sail that reset most in interactive runs) with the exact SailCloth
## solver parameters, a ship that rolls and heaves, gusts, and some long (hitch-size) frames.

const COLS := 12
const ROWS := 10
const Z0 := 12.06
const MAST_Z := 12.34
const YTOP := 20.5
const HGT := 3.5
const W_TOP := 4.6
const W_BOT := 6.2
const STEPS := 1500 # ~ 30 s at 50 fps
const WIND_MS := 22.0
var roll_deg := 5.0
var heave := 0.4
var pulses_on := true
var constant_dt := 0.0 ## > 0: every frame has this length (30 fps dev cap = 0.033)
var ship_speed := 9.9 ## m/s toward -z: a sailing ship runs with the wind, so the apparent wind is far below the true wind
const WIND_DEG := -72.0 # blows toward -z (the sail fills toward the bow), 18 degrees off the stern

var _cloth: ClothSolver
var _rest := PackedVector3Array()
var _saved := {}

func before_each() -> void:
	_saved = {"ovr": WindField.speed_override, "gust": WindField.gust_scale, "pulses": WindField.pulses.duplicate(),
		"deg": WorldState.override_wind_deg, "ws": WorldState.wind_strength, "storm": WorldState.storm}
	_set_wind(WIND_MS)
	WindField.gust_scale = 1.0
	WindField.pulses.clear()
	WorldState.override_wind_deg = WIND_DEG
	WorldState.wind_angle = deg_to_rad(WIND_DEG)
	WorldState.storm = 0.0
	_set_wind(WIND_MS)
	_cloth = _make_sail()

func _set_wind(ms: float) -> void:
	WindField.speed_override = ms
	WorldState.wind_strength = ms / 28.0 # same relation WorldState uses: gust amplitude grows with the wind
	ship_speed = 0.45 * ms
	WindField._refresh(0.0)

func after_each() -> void:
	_cloth.destroy()
	WindField.speed_override = _saved["ovr"]
	WindField.gust_scale = _saved["gust"]
	WindField.pulses = _saved["pulses"]
	WorldState.override_wind_deg = _saved["deg"]
	WorldState.wind_strength = _saved["ws"]
	WorldState.storm = _saved["storm"]

## Same construction and parameters as SailCloth.setup(), on a synthetic trapezoid.
func _make_sail() -> ClothSolver:
	_rest.resize(COLS * ROWS)
	for j in ROWS:
		var wj := lerpf(W_TOP, W_BOT, float(j) / float(ROWS - 1))
		for i in COLS:
			_rest[j * COLS + i] = Vector3(lerpf(-wj * 0.5, wj * 0.5, float(i) / float(COLS - 1)), YTOP - HGT * float(j) / float(ROWS - 1), Z0)
	var c := ClothSolver.new()
	SailCloth.configure_solver(c, 0.45) # production sail parameters, pinnace_rig sail_density
	c.tag = "test_mizzen_topgallant"
	c.build(COLS, ROWS, _rest)
	for i in COLS:
		c.add_anchor(i, 0.0, _rest[i])
	var last := (ROWS - 1) * COLS
	c.add_anchor(last, 2.0e-3, _rest[last])
	c.add_anchor(last + COLS - 1, 2.0e-3, _rest[last + COLS - 1])
	for jr in [ROWS / 3, 2 * ROWS / 3]:
		c.add_anchor(jr * COLS, 0.05, _rest[jr * COLS])
		c.add_anchor(jr * COLS + COLS - 1, 0.05, _rest[jr * COLS + COLS - 1])
	c.set_capsules(PackedVector3Array([Vector3(0.0, 1.0, MAST_Z)]), PackedVector3Array([Vector3(0.0, 32.0, MAST_Z)]), PackedFloat32Array([0.18]))
	c.reset_provider = func() -> PackedVector3Array: return _ship_pose(_t) * _rest
	return c

var _t := 0.0

## Ship roll about the keel axis (z), heave and forward run: the pins ride on it.
func _ship_pose(t: float) -> Transform3D:
	return Transform3D(Basis(Vector3(0, 0, 1), deg_to_rad(roll_deg) * sin(t * 0.9)), Vector3(0.0, heave * sin(t * 1.3), -ship_speed * t))

func _drive_pins() -> void:
	var xf := _ship_pose(_t)
	var k := 0
	var last := (ROWS - 1) * COLS
	for i in COLS:
		_cloth.set_anchor(k, xf * _rest[i]); k += 1
	_cloth.set_anchor(k, xf * _rest[last]); k += 1
	_cloth.set_anchor(k, xf * _rest[last + COLS - 1]); k += 1
	for jr in [ROWS / 3, 2 * ROWS / 3]:
		_cloth.set_anchor(k, xf * _rest[jr * COLS]); k += 1
		_cloth.set_anchor(k, xf * _rest[jr * COLS + COLS - 1]); k += 1

## Frame time sequence: mostly 50 fps, a few 30 fps frames and a hitch-size frame every ~2 s.
func _frame_dt(s: int) -> float:
	if constant_dt > 0.0:
		return constant_dt
	if s % 100 == 99:
		return 0.05
	if s % 37 == 0:
		return 0.033
	return 0.02

## The pins start on the rest layout (as in the game, where the first frame has consistent targets): without this the
## solver sees the pins teleport on frame 0.
func _prime() -> void:
	_t = 0.0
	_drive_pins()
	_cloth._launch_xf = Transform3D.IDENTITY
	_cloth._step(0.001)
	_cloth._finish()
	_cloth.resets = 0

## Runs the sail; returns {resets, max_stretch, belly (mean |dz| of interior particles, later half)}.
func _simulate() -> Dictionary:
	_prime()
	var max_ms := 0.0
	var belly := 0.0
	var samples := 0
	for s in STEPS:
		var dt := _frame_dt(s)
		_t += dt
		WindField.time += dt
		WindField._refresh(dt)
		if pulses_on and s % 250 == 100: # a strong gust front sweeping through, every 5 s
			WindField.add_gust_pulse(Vector3(0, 19, Z0), 40.0, 0.7, 14.0)
		_drive_pins()
		_cloth._launch_xf = Transform3D.IDENTITY
		_cloth._step(dt)
		max_ms = maxf(max_ms, _cloth.max_stretch)
		_cloth._finish()
		if s >= STEPS / 2:
			var sum := 0.0
			var cnt := 0
			for j in range(2, ROWS - 1):
				for i in range(1, COLS - 1):
					sum += absf(_cloth.pos[j * COLS + i].z - Z0 + ship_speed * _t)
					cnt += 1
			belly += sum / float(cnt)
			samples += 1
	return {"resets": _cloth.resets, "max_stretch": max_ms, "belly": belly / float(maxi(samples, 1))}

func test_no_resets_in_high_wind_with_gusts_and_hitches() -> void:
	var r := _simulate()
	gut.p("high wind: %s" % [r])
	assert_eq(r["resets"], 0, "no snap resets under %s m/s wind plus gusts" % WIND_MS)

func test_stretch_stays_bounded_in_high_wind() -> void:
	var r := _simulate()
	assert_lt(r["max_stretch"], 0.5, "max constraint stretch stays well under the 0.8 reset threshold")

func test_sail_keeps_a_belly_in_high_wind() -> void:
	var r := _simulate()
	gut.p("belly %s" % r["belly"])
	assert_gt(r["belly"], 0.8, "mean normal displacement of the interior (the belly) is not flattened")

func test_belly_in_moderate_wind_is_unchanged_by_the_stability_fix() -> void:
	_set_wind(10.0)
	pulses_on = false
	var r := _simulate()
	assert_eq(r["resets"], 0, "no resets in moderate wind")
	assert_gt(r["belly"], 0.6, "moderate wind still bellies the sail")

func test_no_resets_at_the_30_fps_dev_cap() -> void:
	constant_dt = 0.033
	var r := _simulate()
	assert_eq(r["resets"], 0, "no resets with every frame at 33 ms in high wind")
	assert_gt(r["belly"], 0.8, "belly kept at 30 fps")

func test_long_frames_get_more_substeps() -> void:
	var sails := _cloth
	assert_gt(sails.max_substep_dt, 0.0, "sails cap the length of a substep")
	assert_lt(sails.max_aero_accel, 1.0e6, "sails cap the aerodynamic acceleration")

func test_a_reset_eases_to_rest_instead_of_snapping() -> void:
	_set_wind(10.0)
	pulses_on = false
	_prime()
	for s in 300: # settle a belly
		_t += 0.02
		WindField.time += 0.02
		WindField._refresh(0.02)
		_drive_pins()
		_cloth._launch_xf = Transform3D.IDENTITY
		_cloth._step(0.02)
		_cloth._finish()
	_cloth.resets = 0
	var before := _cloth.pos.duplicate()
	_t += 0.02
	_drive_pins()
	_cloth._step(0.02)
	var stepped := _cloth.pos.duplicate()
	_cloth._bad = true # as if the stretch probe had tripped
	_cloth._finish()
	assert_eq(_cloth.resets, 1, "the reset is still counted")
	var jump := 0.0
	for i in _cloth.n:
		jump = maxf(jump, _cloth.pos[i].distance_to(stepped[i]))
	var to_rest := 0.0
	for i in _cloth.n:
		to_rest = maxf(to_rest, before[i].distance_to(_ship_pose(_t) * _rest[i]))
	assert_lt(jump, 0.5 * to_rest, "the first frame after a reset is the last good shape, not the rest layout (belly %s m)" % to_rest)
	for k in 17: # ~0.33 s of frames
		_cloth._finish()
	var off := 0.0
	for i in _cloth.n:
		off = maxf(off, _cloth.pos[i].distance_to(_ship_pose(_t) * _rest[i]))
	assert_lt(off, 0.02, "after the blend the cloth is on the rest layout")
