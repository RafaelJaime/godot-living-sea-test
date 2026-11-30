class_name ClothSolver
extends RefCounted
## XPBD cloth on a regular grid (flags and sails share it). World space, own integrator (not SoftBody3D).
##  - constraints: structural (stretch, near-inextensible), shear (diagonals), light bending (skip-one), all XPBD
##    distance constraints with per-type compliance; hard pins (inverse mass 0, follow the owner's target every substep,
##    linearly interpolated across the frame) and soft pins (compliant point constraints: sheets, bowlines);
##  - forces: real gravity + TWO-SIDED per-triangle aerodynamics from the apparent wind (WindField true wind at the
##    particle minus the particle velocity):  F = 1/2 rho A |v| ( cN (v.n) n + cT (v - (v.n) n) ),
##    i.e. pressure drag + lift through the normal term and skin drag through the tangential term; A is the triangle area,
##    the force is split between the 3 vertices;
##  - 1-2 % velocity damping per substep, 2-4 substeps x 8-10 Gauss-Seidel iterations, velocity clamp, capsule
##    colliders (masts / staff);
##  - all registered cloths are stepped in parallel on the WorkerThreadPool by ClothSolver.tick(), called once a frame
##    by the WindField autoload AFTER the owners wrote this frame's pin targets (launch) and joined at the START of the next
##    frame (sync), so the cloth math overlaps rendering; `post_step` is then called on the main thread and the owner updates
##    meshes / textures. Results are one frame old, so owners express them in the SHIP frame (`_launch_xf`) and re-apply the
##    current ship transform: rigid ship motion never lags, only the cloth's own dynamics do.
## Outputs per frame: aero_force (N, world, frame average), aero_point (centre of effort), area, constraint_force (N,
## reaction on the pins = tension), pressure (Pa).

const RHO := 1.225
const MAX_SPEED := 55.0

static var _all: Array[ClothSolver] = []
static var disabled := OS.get_cmdline_user_args().has("--no-cloth") ## profiling aid
static var step_ms := 0.0 ## wall time of the last parallel step of everything (ms)

var cols := 0
var rows := 0
var n := 0
var enabled := true
var built := false
var density := 0.25 ## kg/m2
var cN := 1.25
var cT := 0.06
var gravity := Vector3(0, -9.81, 0)
var flutter := 0.0 ## small-scale gust jitter per particle (0..1) on top of the lattice wind; makes flags snap and sails luff
var damping := 0.012 ## velocity loss per substep
var substeps := 3
static var _qlogged := false
var iterations := 9
var use_shared := false ## test the shared colliders above (sails: yes; flags have their own staff capsule)
var skip_shared := PackedInt32Array() ## shared capsules this cloth must ignore (its own mast and yard: it is pinned to them)
var pen_last := 0 ## particles inside a shared collider (or below the deck / through the bulwark) at the end of the last step
var pen_max := 0
var friction := 0.3 ## tangential velocity removed per contact (0 = ice, 1 = glue)
var min_quality := 0.0 ## floor for Quality.cloth_scale: sails need the full solve or they limit-cycle (visible as jumps) at 30 fps
var max_extra_substeps := 2 ## strong wind adds up to this many substeps (> 14 and > 22 m/s)
var max_substep_dt := 0.0 ## > 0: long frames get more substeps so each stays at most this long (s); the stiff XPBD solve blows up on 30-50 ms steps
var sor := 1.0 ## successive over-relaxation factor of the Gauss-Seidel sweeps (faster tension propagation along the grid)
var max_aero_accel := 1.0e9 ## cap on the aerodynamic acceleration of a particle (m/s2): keeps light flags numerically sane in storms
var boost_iters := 0 ## extra iterations per wind step (> 14 m/s and > 22 m/s); the small, strongly loaded flags use it
var alpha_stretch := 1.0e-7
var alpha_shear := 2.0e-5
var alpha_bend := 2.0e-3
var use_bending := true ## skip-one distance constraints (flags); sails are stiff enough from stretch+shear and 1/3 cheaper without

var pos := PackedVector3Array()
var prev := PackedVector3Array() ## position at the start of the last substep
var vel := PackedVector3Array()
var inv_mass := PackedFloat32Array()
var mass := PackedFloat32Array()
var wind := PackedVector3Array()
var lat_idx := PackedInt32Array() ## particles that sample the wind
var wi := PackedInt32Array() ## 4 lattice indices per particle
var ww := PackedFloat32Array() ## their 4 bilinear weights
var force := PackedVector3Array()
var tris := PackedInt32Array()

var ca := PackedInt32Array()
var cb := PackedInt32Array()
var crest := PackedFloat32Array()
var calpha := PackedFloat32Array()
var lam := PackedFloat32Array()

var anchor_idx := PackedInt32Array()
var anchor_alpha := PackedFloat32Array() ## 0 = hard pin
var anchor_t := PackedVector3Array() ## world targets, written by the owner each frame
var anchor_prev := PackedVector3Array()
var anchor_lam := PackedFloat32Array()
var _anchor_primed := false

var cap_a := PackedVector3Array()
var cap_b := PackedVector3Array()
var cap_r := PackedFloat32Array()

var post_step := Callable()
var reset_provider := Callable() ## () -> PackedVector3Array: rest layout in world space, used to self-heal after a blow-up
var resets := 0
var tag := ""
var _bad := false
var _last_good := PackedVector3Array() ## shape at the end of the last healthy step (what a reset falls back to)
var _blend_left := 0.0 ## s left of the post-reset ease toward the rest layout
var _prev_xf := Transform3D.IDENTITY
var _xf_primed := false
var max_stretch_last := 0.0
var pivot_inv := Transform3D.IDENTITY ## world -> owner frame at the time of the pin targets (owner writes it every frame)
var _launch_xf := Transform3D.IDENTITY ## the transform the finished step was computed with

# outputs
var area := 0.0
var aero_force := Vector3.ZERO
var aero_point := Vector3.ZERO
var constraint_force := Vector3.ZERO
var pressure := 0.0
var gust_seen := 1.0 ## mean gust factor over the cloth (from WindField)
var max_stretch := 0.0
var _frame_dt := 0.016

static func register(c: ClothSolver) -> void:
	if not _all.has(c):
		_all.append(c)

static func unregister(c: ClothSolver) -> void:
	_all.erase(c)

## --- Shared colliders (masts, the yards of the OTHER sails, the hull box), world space, rewritten every frame by the rig before the
## cloth step is launched (same discipline as the pin targets: nobody writes them while the workers run). Capsules a-b, radius r.
static var sh_a := PackedVector3Array()
static var sh_b := PackedVector3Array()
static var sh_r := PackedFloat32Array()
static var hull_on := false
static var hull_fwd := Transform3D.IDENTITY ## ship space -> world
static var hull_inv := Transform3D.IDENTITY ## world -> ship space
static var hull_box := Vector4(4.0, 5.0, -14.0, 11.0) ## half-beam, deck top (y), z min, z max (ship space)
static var hull_rail := 6.0 ## highest bulwark top (ship-space y), for the broad phase
static var wall_data := PackedFloat32Array() ## shroud sheets (ship space), 7 floats each: x0, y0, x1, y1, zlo, zhi, side
static var hull_z0 := 0.0 ## per-z profile of the deck: z of bin 0, bin length, deck top y and half-beam of each bin (ship space)
static var hull_dz := 1.0
static var hull_deck := PackedFloat32Array()
static var hull_hw := PackedFloat32Array()
static var count_pen := false ## --collide-log: count penetrations after every step (costs a pass)
static var collide_push := true ## false = only count penetrations (--collide-log with --no-cloth-push)
static var collide_margin := 0.04 ## m: particles are pushed out of a collider to radius + margin
static var _group := -1
static var _live: Array[ClothSolver] = []
static var stall_ms := 0.0 ## main-thread time spent waiting for the cloth workers (0 = fully hidden behind the frame)

## Late in the frame (owners already wrote their pin targets): starts all cloths on the worker threads and returns at once.
## The previous step was joined by sync() at the start of the frame, so nothing else touches the cloth data meanwhile.
static func launch(delta: float) -> void:
	if disabled or _group != -1:
		return
	_live.clear()
	for c in _all:
		if c.enabled and c.built:
			c._launch_xf = c.pivot_inv
			_live.append(c)
	if _live.is_empty():
		return
	var d := clampf(delta, 0.001, 1.0)
	_t_launch = Time.get_ticks_usec()
	_group = WorkerThreadPool.add_group_task(_run.bind(_live, d), _live.size(), -1, true, "cloth")

## First thing in the next frame: joins the workers and lets every owner consume the fresh results (post_step).
## `finish = false` only joins the workers and drops their results: used at exit, when the owners (flags, sails) have already left
## the tree and their post_step callbacks would touch nodes that are no longer inside it.
static func sync(finish := true) -> void:
	if _group == -1:
		return
	var t0 := Time.get_ticks_usec()
	WorkerThreadPool.wait_for_group_task_completion(_group)
	_group = -1
	var t1 := Time.get_ticks_usec()
	stall_ms = lerpf(stall_ms, (t1 - t0) / 1000.0, 0.05)
	step_ms = lerpf(step_ms, (t1 - _t_launch) / 1000.0, 0.05)
	if not finish:
		return
	for c in _live:
		c._finish()

static var _t_launch := 0

static func _run(i: int, live: Array[ClothSolver], d: float) -> void:
	live[i]._step(d)

## Builds the grid from REST positions (world space, row-major, cols x rows). Rest lengths come from them, so any
## planar layout (rectangle, trapezoid) works. Particle mass = density x (1/3 of the adjacent triangle areas).
func build(p_cols: int, p_rows: int, rest: PackedVector3Array) -> void:
	cols = p_cols
	rows = p_rows
	n = cols * rows
	pos = rest.duplicate()
	prev = rest.duplicate()
	vel.resize(n)
	vel.fill(Vector3.ZERO)
	wind.resize(n)
	wind.fill(Vector3.ZERO)
	force.resize(n)
	mass.resize(n)
	mass.fill(0.0)
	inv_mass.resize(n)
	tris.clear()
	area = 0.0
	for r in rows - 1:
		for c in cols - 1:
			var a := r * cols + c
			var b := a + 1
			var d := a + cols
			var e := d + 1
			tris.append_array([a, b, d, b, e, d])
	for t in range(0, tris.size(), 3):
		var a := tris[t]
		var b := tris[t + 1]
		var c := tris[t + 2]
		var ar := 0.5 * (rest[b] - rest[a]).cross(rest[c] - rest[a]).length()
		area += ar
		for k in [a, b, c]:
			mass[k] += density * ar / 3.0
	for i in n:
		inv_mass[i] = 1.0 / maxf(mass[i], 1.0e-4)
	ca.clear(); cb.clear(); crest.clear(); calpha.clear()
	for r in rows:
		for c in cols:
			var i := r * cols + c
			if c < cols - 1: _add(i, i + 1, alpha_stretch)
			if r < rows - 1: _add(i, i + cols, alpha_stretch)
			if c < cols - 1 and r < rows - 1:
				_add(i, i + cols + 1, alpha_shear)
				_add(i + 1, i + cols, alpha_shear)
			if use_bending and c < cols - 2: _add(i, i + 2, alpha_bend)
			if use_bending and r < rows - 2: _add(i, i + 2 * cols, alpha_bend)
	lam.resize(ca.size())
	_build_lattice()
	built = true
	register(self)

func _build_lattice() -> void:
	var lc := mini(cols, 4)
	var lr := mini(rows, 3)
	lat_idx.clear()
	for j in lr:
		for i in lc:
			var r := roundi(float(j) * float(rows - 1) / float(maxi(lr - 1, 1)))
			var c := roundi(float(i) * float(cols - 1) / float(maxi(lc - 1, 1)))
			lat_idx.append(r * cols + c)
	wi.resize(n * 4)
	ww.resize(n * 4)
	for r in rows:
		for c in cols:
			var fx := float(c) / float(cols - 1) * float(lc - 1)
			var fy := float(r) / float(rows - 1) * float(lr - 1)
			var ix := mini(int(fx), maxi(lc - 2, 0))
			var iy := mini(int(fy), maxi(lr - 2, 0))
			var tx := clampf(fx - float(ix), 0.0, 1.0) if lc > 1 else 0.0
			var ty := clampf(fy - float(iy), 0.0, 1.0) if lr > 1 else 0.0
			var ix1 := mini(ix + 1, lc - 1)
			var iy1 := mini(iy + 1, lr - 1)
			var o := (r * cols + c) * 4
			wi[o] = iy * lc + ix; ww[o] = (1.0 - tx) * (1.0 - ty)
			wi[o + 1] = iy * lc + ix1; ww[o + 1] = tx * (1.0 - ty)
			wi[o + 2] = iy1 * lc + ix; ww[o + 2] = (1.0 - tx) * ty
			wi[o + 3] = iy1 * lc + ix1; ww[o + 3] = tx * ty

func _add(a: int, b: int, alpha: float) -> void:
	ca.append(a); cb.append(b)
	crest.append(pos[a].distance_to(pos[b]))
	calpha.append(alpha)

## Adds an anchor on particle `idx`; alpha 0 = hard pin (the particle becomes infinitely heavy), otherwise a compliant
## point constraint (m/N; ~1e-4 firm, ~1e-2 elastic). Returns the anchor id for set_anchor().
func add_anchor(idx: int, alpha: float, world_pos: Vector3) -> int:
	anchor_idx.append(idx)
	anchor_alpha.append(alpha)
	anchor_t.append(world_pos)
	anchor_prev.append(world_pos)
	anchor_lam.append(0.0)
	if alpha <= 0.0:
		inv_mass[idx] = 0.0
		pos[idx] = world_pos
		prev[idx] = world_pos
	return anchor_idx.size() - 1

func set_anchor(k: int, world_pos: Vector3) -> void:
	anchor_t[k] = world_pos

func set_capsules(a: PackedVector3Array, b: PackedVector3Array, r: PackedFloat32Array) -> void:
	cap_a = a; cap_b = b; cap_r = r

## Never integrate more than this per frame, and treat anything longer as a real hitch (see _step). 30 fps (dev cap) is NOT a hitch.
const HITCH_DT := 0.05
const RESET_BLEND_S := 0.3 ## a reset eases to the rest layout over this long instead of snapping

func rebase(shift: Vector3) -> void:
	sync() # never mutate while the workers run
	# Keep the world->ship frame of the last step consistent with the shifted particles, or the next read is `shift` metres off.
	var t := Transform3D(Basis(), shift)
	_launch_xf = _launch_xf * t
	_prev_xf = _prev_xf * t
	for i in n:
		pos[i] -= shift
		prev[i] -= shift
	for k in anchor_t.size():
		anchor_t[k] -= shift
		anchor_prev[k] -= shift

func destroy() -> void:
	unregister(self)
	built = false

func particle(r: int, c: int) -> Vector3:
	return pos[r * cols + c]

func _finish() -> void:
	if _bad and reset_provider.is_valid():
		var rest: PackedVector3Array = reset_provider.call()
		if rest.size() == n:
			# Safety net, not a snap: fall back to the last good shape (the blown-up state is never shown) and ease it to the rest layout.
			var snap := _last_good.size() != n
			pos = rest.duplicate() if snap else _last_good.duplicate()
			for k in anchor_idx.size():
				if anchor_alpha[k] <= 0.0: # hard pins stay glued to this frame's targets, not last frame's
					pos[anchor_idx[k]] = anchor_t[k]
			prev = pos.duplicate()
			vel.fill(Vector3.ZERO)
			resets += 1
			_blend_left = 0.0 if snap else RESET_BLEND_S
			print("[cloth] RESET ", tag, " #", resets, " t=", snappedf(WindField.time, 0.1), " stretch=", snappedf(max_stretch_last, 0.01), " |F|=", snappedf(aero_force.length(), 1.0), " gust=", snappedf(gust_seen, 0.01))
			max_stretch = 0.0
		_bad = false
	elif _blend_left > 0.0 and reset_provider.is_valid():
		var rest: PackedVector3Array = reset_provider.call()
		if rest.size() == n:
			var w := 1.0 if _blend_left <= _frame_dt else _frame_dt / _blend_left
			for i in n:
				if inv_mass[i] > 0.0:
					pos[i] = pos[i].lerp(rest[i], w)
					prev[i] = pos[i]
					vel[i] = Vector3.ZERO
		_blend_left = maxf(_blend_left - _frame_dt, 0.0)
		_last_good = PackedVector3Array() # the blend is not a trustworthy shape to fall back to
	else:
		_last_good = pos.duplicate()
	anchor_prev = anchor_t.duplicate()
	_anchor_primed = true
	if post_step.is_valid():
		post_step.call()

## One frame: wind sample, then `substeps` XPBD substeps. Runs on a worker thread; touches only this object's arrays
## (plus read-only WindField state). Hot loops work on local copies of the packed arrays (member access is slow in GDScript);
## they are written back at the end.
func _step(delta_raw: float) -> void:
	var delta := minf(delta_raw, HITCH_DT) # never integrate a huge step...
	_frame_dt = delta
	if not _xf_primed:
		_prev_xf = _launch_xf
		_xf_primed = true
	if not _anchor_primed:
		anchor_prev = anchor_t.duplicate()
		_anchor_primed = true
	if delta_raw > HITCH_DT + 1.0e-4:
		# ...but after a hitch the ship has moved a lot in that time: carry the whole cloth rigidly with the ship frame
		# (instead of letting the pins yank it) and restart the pin interpolation from the new targets.
		var carry := _launch_xf.affine_inverse() * _prev_xf
		for i in n:
			pos[i] = carry * pos[i]
			prev[i] = carry * prev[i]
		anchor_prev = anchor_t.duplicate()
	_prev_xf = _launch_xf
	# --- wind: sampled on a coarse lattice, bilinear to every particle (gusts/eddies are much larger than the cells)
	var lat := PackedVector3Array()
	var gs := 0.0
	for k in lat_idx.size():
		var p := pos[lat_idx[k]]
		lat.append(WindField.sample(p))
		gs += WindField.gust_factor(p)
	gust_seen = gs / float(maxi(lat_idx.size(), 1))
	var W := wind
	var P0 := pos
	for i in n:
		W[i] = lat[wi[i * 4]] * ww[i * 4] + lat[wi[i * 4 + 1]] * ww[i * 4 + 1] + lat[wi[i * 4 + 2]] * ww[i * 4 + 2] + lat[wi[i * 4 + 3]] * ww[i * 4 + 3]
	if flutter > 0.0:
		var tt := WindField.time
		var amp := flutter * 0.30 * lat[0].length()
		for i in n:
			var p := P0[i]
			W[i] += Vector3(sin(p.x * 2.1 + p.z * 1.3 + tt * 9.0 + float(i)), 0.6 * sin(p.y * 2.7 + p.x * 1.1 + tt * 12.0 - float(i) * 0.7), sin(p.z * 1.9 - p.y * 1.5 + tt * 10.0 + float(i) * 1.3)) * amp
	wind = W
	var P := pos
	var Q := prev
	var V := vel
	var F := force
	var IM := inv_mass
	var M := mass
	var TR := tris
	var CA := ca
	var CB := cb
	var CR := crest
	var CAL := calpha
	var LAM := lam
	# strong wind -> stiffer problem: more substeps (cost only when it blows)
	var ws := WindField.mean_speed()
	var nsub := maxi(1, roundi(float(substeps + mini((1 if ws > 14.0 else 0) + (1 if ws > 22.0 else 0), max_extra_substeps)) * maxf(Quality.cloth_scale, min_quality)))
	var niter := maxi(3, roundi(float(iterations + boost_iters * ((1 if ws > 14.0 else 0) + (1 if ws > 22.0 else 0))) * maxf(Quality.cloth_scale, min_quality)))
	if max_substep_dt > 0.0:
		nsub = maxi(nsub, ceili(delta / max_substep_dt - 1.0e-4))
	var h := delta / float(nsub)
	var inv_h := 1.0 / h
	var inv_h2 := inv_h * inv_h
	var f_acc := Vector3.ZERO
	var cf_acc := Vector3.ZERO
	var pt_acc := Vector3.ZERO
	var w_acc := 0.0
	var nc := CA.size()
	var damp := 1.0 - damping
	var na := anchor_idx.size()
	var ncap := cap_r.size()
	var ntri := TR.size()
	var g := gravity
	var kn := 0.25 * RHO
	var amax2 := max_aero_accel * max_aero_accel
	# broad phase ONCE per frame: which shared capsules / the hull box can touch this cloth (it moves < 1 m per frame)
	var sh_near := PackedInt32Array()
	var hull_hit := false
	var wall_idx := PackedInt32Array()
	if use_shared and n > 0:
		var lo := P[0]
		var hi := P[0]
		for i in n:
			lo = lo.min(P[i])
			hi = hi.max(P[i])
		lo -= Vector3.ONE * 1.0
		hi += Vector3.ONE * 1.0
		for q in sh_r.size():
			if skip_shared.has(q):
				continue
			var ra := Vector3.ONE * (sh_r[q] + collide_margin)
			var mn := sh_a[q].min(sh_b[q]) - ra
			var mx := sh_a[q].max(sh_b[q]) + ra
			if mx.x < lo.x or mn.x > hi.x or mx.y < lo.y or mn.y > hi.y or mx.z < lo.z or mn.z > hi.z:
				continue
			sh_near.append(q)
		if hull_on and not wall_data.is_empty():
			var cw := hull_inv * ((lo + hi) * 0.5)
			var rw := (hi - lo).length() * 0.5
			for w in range(0, wall_data.size(), 7):
				var wx := maxf(wall_data[w], wall_data[w + 2])
				if cw.z + rw > wall_data[w + 4] - 0.3 and cw.z - rw < wall_data[w + 5] + 0.3 and cw.y + rw > wall_data[w + 1] and cw.y - rw < wall_data[w + 3] and absf(cw.x) < wx + rw + 0.3 and absf(cw.x) > 0.0 - rw:
					wall_idx.append(w)
		if hull_on:
			var cl := hull_inv * ((lo + hi) * 0.5)
			var rad_c := (hi - lo).length() * 0.5
			hull_hit = cl.y - rad_c < hull_rail + 0.5 and absf(cl.x) < hull_box.x + rad_c + 0.5 and cl.z > hull_box.z - rad_c and cl.z < hull_box.w + rad_c
	for s in nsub:
		var u := float(s + 1) / float(nsub)
		# --- external forces: aero per triangle -----------------------------------------------------------------
		F.fill(Vector3.ZERO)
		for t in range(0, ntri, 3):
			var ia := TR[t]
			var ib := TR[t + 1]
			var ic := TR[t + 2]
			var pa := P[ia]
			var pb := P[ib]
			var pc := P[ic]
			var cr := (pb - pa).cross(pc - pa)
			var a2 := cr.length()
			if a2 < 1.0e-9:
				continue
			var nrm := cr / a2
			var vrel := (W[ia] + W[ib] + W[ic] - V[ia] - V[ib] - V[ic]) * (1.0 / 3.0)
			var vn := vrel.dot(nrm)
			var f := (kn * a2 * vrel.length()) * (nrm * (cN * vn) + (vrel - nrm * vn) * cT)
			var third := f * (1.0 / 3.0)
			F[ia] += third
			F[ib] += third
			F[ic] += third
			f_acc += f
			var wgt := f.length()
			pt_acc += (pa + pb + pc) * (wgt / 3.0)
			w_acc += wgt
		# --- integrate --------------------------------------------------------------------------------------------
		for i in n:
			var p := P[i]
			Q[i] = p
			var w := IM[i]
			if w == 0.0:
				continue
			var acc := F[i] * w
			var al2 := acc.length_squared()
			if al2 > amax2:
				acc *= max_aero_accel / sqrt(al2)
			var v := (V[i] + (g + acc) * h) * damp
			var sp2 := v.length_squared()
			if sp2 > MAX_SPEED * MAX_SPEED:
				v *= MAX_SPEED / sqrt(sp2)
			V[i] = v
			P[i] = p + v * h
		# hard pins follow their (interpolated) targets
		for k in na:
			if anchor_alpha[k] <= 0.0:
				var tgt := anchor_prev[k].lerp(anchor_t[k], u)
				var i := anchor_idx[k]
				V[i] = (tgt - Q[i]) * inv_h
				P[i] = tgt
		# --- constraints ------------------------------------------------------------------------------------------
		LAM.fill(0.0)
		anchor_lam.fill(0.0)
		# colliders act as inequality constraints INSIDE the solver loop (a post-pass fights the stretch constraints and
		# makes the cloth over-stretch where it presses on a mast); only particles near a capsule are tested
		var near: Array[PackedInt32Array] = []
		for q in ncap:
			var qa0 := cap_a[q]
			var ab0 := cap_b[q] - qa0
			var ab20 := maxf(ab0.length_squared(), 1.0e-9)
			var lim := cap_r[q] + 1.2
			var lst := PackedInt32Array()
			for i in n:
				if IM[i] == 0.0:
					continue
				var p0 := P[i]
				var cp0 := qa0 + ab0 * clampf((p0 - qa0).dot(ab0) / ab20, 0.0, 1.0)
				if p0.distance_squared_to(cp0) < lim * lim:
					lst.append(i)
			near.append(lst)
		for _it in niter:
			var rev := (_it & 1) == 1 # symmetric Gauss-Seidel: alternate sweep direction so tension propagates both ways
			for kk in nc:
				var k := (nc - 1 - kk) if rev else kk
				var a := CA[k]
				var b := CB[k]
				var wa := IM[a]
				var wb := IM[b]
				var wsum := wa + wb
				if wsum == 0.0:
					continue
				var pa := P[a]
				var pb := P[b]
				var d := pa - pb
				var l := d.length()
				if l < 1.0e-7:
					continue
				var at := CAL[k] * inv_h2
				var dl := (-(l - CR[k]) - at * LAM[k]) / (wsum + at)
				LAM[k] += dl
				var corr := d * (dl * sor / l)
				P[a] = pa + corr * wa
				P[b] = pb - corr * wb
			for k in na:
				var al := anchor_alpha[k]
				if al > 0.0:
					var i := anchor_idx[k]
					var tgt := anchor_prev[k].lerp(anchor_t[k], u)
					var d := P[i] - tgt
					var l := d.length()
					if l > 1.0e-7:
						var w := IM[i]
						var at := al * inv_h2
						var dl := (-l - at * anchor_lam[k]) / (w + at)
						anchor_lam[k] += dl
						P[i] += d * (w * dl / l)
			for q in ncap:
				var qa := cap_a[q]
				var ab := cap_b[q] - qa
				var ab2 := maxf(ab.length_squared(), 1.0e-9)
				var rad := cap_r[q]
				var rad2 := rad * rad
				for i in near[q]:
					var p := P[i]
					var cp := qa + ab * clampf((p - qa).dot(ab) / ab2, 0.0, 1.0)
					var dd := p - cp
					var dl2 := dd.length_squared()
					if dl2 < rad2:
						var dlen := sqrt(dl2)
						P[i] = cp + (dd / dlen if dlen > 1.0e-6 else Vector3(1, 0, 0)) * rad
			var col_pass := (_it % 3 == 2) or _it == niter - 1 # shared colliders only every 3rd sweep and the last one: they are rarely touched
			for q in (sh_near if col_pass else PackedInt32Array()):
				var sa := sh_a[q]
				var sab := sh_b[q] - sa
				var sab2 := maxf(sab.length_squared(), 1.0e-9)
				var srad := sh_r[q] + collide_margin
				var srad2 := srad * srad
				for i in n:
					if IM[i] == 0.0:
						continue
					var p := P[i]
					var cp := sa + sab * clampf((p - sa).dot(sab) / sab2, 0.0, 1.0)
					var dd := p - cp
					var dl2 := dd.length_squared()
					if dl2 < srad2 and collide_push:
						var dlen := sqrt(dl2)
						var nrm := dd / dlen if dlen > 1.0e-6 else Vector3(1, 0, 0)
						P[i] = cp + nrm * srad
						# friction: remove part of the sliding motion of this substep along the surface
						var mv := P[i] - Q[i]
						P[i] -= (mv - nrm * mv.dot(nrm)) * friction
			if hull_hit and col_pass:
				var nb := hull_deck.size()
				for i in n:
					if IM[i] == 0.0:
						continue
					var pl := hull_inv * P[i]
					var bi := clampi(int((pl.z - hull_z0) / hull_dz), 0, nb - 1)
					if pl.z < hull_box.z or pl.z > hull_box.w or pl.y > hull_deck[bi] + 1.0:
						continue
					var hw := hull_hw[bi]
					var dy := hull_deck[bi]
					var m := collide_margin
					var moved := false
					if absf(pl.x) < hw - 0.15 and pl.y < dy + m:
						pl.y = dy + m # the deck is a floor
						moved = true
					elif absf(pl.x) >= hw - 0.15 and absf(pl.x) <= hw + 0.15 and pl.y < dy + 1.0:
						# bulwark: a thin wall, the particle is left on the side it came from
						var came_x := (hull_inv * Q[i]).x
						var side := signf(came_x if absf(came_x) > 1.0e-4 else pl.x)
						pl.x = side * (hw - 0.15 - m) if absf(came_x) < hw else side * (hw + 0.15 + m)
						moved = true
					if moved and collide_push:
						var pw := hull_fwd * pl
						var mv2 := pw - Q[i]
						P[i] = pw
						P[i] -= (mv2 - Vector3.UP * mv2.dot(Vector3.UP)) * friction * 0.5
			for w in (wall_idx if col_pass else PackedInt32Array()):
				var wy0 := wall_data[w + 1]
				var wy1 := wall_data[w + 3]
				var slope := (wall_data[w + 2] - wall_data[w]) / (wy1 - wy0)
				var side := wall_data[w + 6]
				var tm := 0.06 + collide_margin
				for i in n:
					if IM[i] == 0.0:
						continue
					var ps := hull_inv * P[i]
					if ps.y < wy0 or ps.y > wy1 or ps.z < wall_data[w + 4] or ps.z > wall_data[w + 5]:
						continue
					var xl := wall_data[w] + slope * (ps.y - wy0)
					var d := side * ps.x - xl
					if absf(d) < tm and collide_push:
						var qs := hull_inv * Q[i]
						var came := side * qs.x - (wall_data[w] + slope * (qs.y - wy0))
						var sgn := signf(came if absf(came) > 0.06 else d)
						if sgn == 0.0:
							sgn = 1.0
						ps.x = side * (xl + sgn * tm)
						P[i] = hull_fwd * ps
		# --- velocities + constraint (reaction) force --------------------------------------------------------------
		var cf := Vector3.ZERO
		for i in n:
			var w := IM[i]
			if w == 0.0:
				continue
			var vnew := (P[i] - Q[i]) * inv_h
			# m dv/dt - (external) = constraint force on the particle
			cf += (vnew - V[i]) * (M[i] * inv_h)
			V[i] = vnew
		cf_acc += cf
	if count_pen and use_shared and (not sh_near.is_empty() or hull_hit or not wall_idx.is_empty()):
		var pen := 0
		for q in sh_near:
			var sa2 := sh_a[q]
			var sab_ := sh_b[q] - sa2
			var sab2_ := maxf(sab_.length_squared(), 1.0e-9)
			var r2 := sh_r[q] * sh_r[q]
			for i in n:
				var pp := P[i]
				if pp.distance_squared_to(sa2 + sab_ * clampf((pp - sa2).dot(sab_) / sab2_, 0.0, 1.0)) < r2:
					pen += 1
		for w in wall_idx:
			var wy0c := wall_data[w + 1]
			var slc := (wall_data[w + 2] - wall_data[w]) / (wall_data[w + 3] - wy0c)
			for i in n:
				var pc := hull_inv * P[i]
				if pc.y >= wy0c and pc.y <= wall_data[w + 3] and pc.z >= wall_data[w + 4] and pc.z <= wall_data[w + 5] and absf(wall_data[w + 6] * pc.x - (wall_data[w] + slc * (pc.y - wy0c))) < 0.06:
					pen += 1
		if hull_hit:
			var nb2 := hull_deck.size()
			for i in n:
				var pl2 := hull_inv * P[i]
				var bi2 := clampi(int((pl2.z - hull_z0) / hull_dz), 0, nb2 - 1)
				if pl2.z >= hull_box.z and pl2.z <= hull_box.w and absf(pl2.x) < hull_hw[bi2] - 0.15 and pl2.y < hull_deck[bi2]:
					pen += 1
		pen_last = pen
		pen_max = maxi(pen_max, pen)
	else:
		pen_last = 0
	pos = P
	prev = Q
	vel = V
	force = F
	lam = LAM
	aero_force = f_acc / float(nsub)
	constraint_force = cf_acc / float(nsub)
	aero_point = (pt_acc / w_acc) if w_acc > 1.0e-6 else pos[n / 2]
	pressure = aero_force.length() / maxf(area, 0.01)
	# stretch diagnostics on the constraints (every 4th)
	var ms := 0.0
	for k in range(0, nc, 4):
		var l2 := pos[ca[k]].distance_to(pos[cb[k]])
		ms = maxf(ms, l2 / maxf(crest[k], 1.0e-4) - 1.0)
	max_stretch = ms
	# self-heal: numerical blow-up (NaN / absurd stretch) -> reset to the rest layout on the main thread (see _finish)
	var probe := pos[n / 2]
	if ms > 0.8 or is_nan(probe.x) or is_nan(probe.y) or is_nan(probe.z) or probe.length_squared() > 1.0e10:
		_bad = true
		max_stretch_last = ms
