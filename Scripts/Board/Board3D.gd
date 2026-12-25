class_name Board3D
extends Node3D
## The tactile part of the game: a wooden tray of bevelled tiles, one colour per
## territory, with Blender cats and paw-print notes.
##
## The camera fits the tray to the live viewport every time the window changes,
## which is what makes the board fill a phone screen instead of sitting in bars.
## Picking is a single ray against the board plane, so taps stay accurate at any
## resolution.

signal cell_tapped(row: int, col: int)
signal cell_double_tapped(row: int, col: int)
signal drag_started(row: int, col: int)
signal drag_moved(row: int, col: int)
signal drag_ended()

const TILE_MODEL := "res://Assets/Models/tile.glb"
const CAT_MODEL := "res://Assets/Models/cat.glb"
const TRAY_MODEL := "res://Assets/Models/tray.glb"
const YARN_MODEL := "res://Assets/Models/yarn.glb"

const TILE_TOP := 0.12
const GRID_STEP := 1.0

var n := 0
var regions := PackedInt32Array()
var colors: Array = []
var patterns := false
var high_contrast := false
var reduced_motion := false
var particles_enabled := true

var camera: Camera3D
var board_root: Node3D
var tile_root: Node3D
var border_root: Node3D
var cat_root: Node3D
var mark_root: Node3D
var fx_root: Node3D
var decor_root: Node3D

var _tiles: Array = []
var _labels: Array = []
var _cats: Dictionary = {}
var _marks: Dictionary = {}
var _materials: Dictionary = {}
var _highlight: MeshInstance3D
var _hot := Vector2i(-1, -1)
var _showcase := false
var _zoom := 1.0
var _time := 0.0
var _fit_pending := true
var _safe_top := 0.0
var _safe_bottom := 0.0
var _last_engine_pointer_ms := -10000
var _last_tap_ms := -10000
var _last_tap_cell := Vector2i(-1, -1)
var _web_touch_cb: JavaScriptObject
var _engine_down := false
var _web_grab := false
var _press_active := false
var _press_cell := Vector2i(-1, -1)
var _press_point := Vector2.ZERO
var _drag_active := false
var _drag_cell := Vector2i(-1, -1)

const DOUBLE_TAP_MS := 450
const DRAG_SLOP := 10.0


func _ready() -> void:
	_build_tree()
	if not get_viewport().size_changed.is_connected(_on_resize):
		get_viewport().size_changed.connect(_on_resize)
	set_process(true)
	if OS.has_feature("web"):
		_install_web_touch()


## Some mobile browsers hand the canvas touch events without the pointer
## events Godot's web input expects. The shell forwards those taps here so a
## finger always reaches the board; taps the engine already handled are
## ignored by the timestamp guard below.
func _install_web_touch() -> void:
	var window := JavaScriptBridge.get_interface("window")
	if window == null:
		return
	_web_touch_cb = JavaScriptBridge.create_callback(_on_web_touch)
	window.set("__purrfectTouch", _web_touch_cb)


## The shell forwards start/move/end as a 7th argument (1, 2, 3). A gesture the
## engine already sees is ignored end to end, so the two paths never both paint.
func _on_web_touch(args: Array) -> void:
	if _showcase or n <= 0 or args.size() < 6:
		return
	var client := Vector2(float(args[0]), float(args[1]))
	var rect := Rect2(float(args[2]), float(args[3]), float(args[4]), float(args[5]))
	if rect.size.x <= 1.0 or rect.size.y <= 1.0:
		return
	var view := get_viewport().get_visible_rect().size
	var position := (client - rect.position) / rect.size * view
	var kind := 3
	if args.size() > 6:
		kind = int(args[6])
	if kind == 1:
		if _engine_down or Time.get_ticks_msec() - _last_engine_pointer_ms < 250:
			return
		_web_grab = true
		_begin_press(position)
	elif not _web_grab:
		return
	elif kind == 2:
		_move_press(position)
	else:
		_web_grab = false
		_end_press()


func _build_tree() -> void:
	if board_root != null:
		return
	board_root = Node3D.new()
	board_root.name = "Tray"
	add_child(board_root)
	tile_root = Node3D.new()
	tile_root.name = "Tiles"
	board_root.add_child(tile_root)
	border_root = Node3D.new()
	border_root.name = "Grout"
	board_root.add_child(border_root)
	cat_root = Node3D.new()
	cat_root.name = "Cats"
	board_root.add_child(cat_root)
	mark_root = Node3D.new()
	mark_root.name = "Marks"
	board_root.add_child(mark_root)
	fx_root = Node3D.new()
	fx_root.name = "Sparkles"
	board_root.add_child(fx_root)
	decor_root = Node3D.new()
	decor_root.name = "Decor"
	add_child(decor_root)
	camera = Camera3D.new()
	camera.fov = 34.0
	camera.near = 0.1
	camera.far = 200.0
	add_child(camera)
	camera.current = true


func _on_resize() -> void:
	_fit_pending = true


func _process(delta: float) -> void:
	_time += delta
	if _fit_pending:
		_fit_pending = false
		fit_camera()
	if _showcase and board_root != null and not reduced_motion:
		board_root.rotation.y = sin(_time * 0.22) * 0.12


# --------------------------------------------------------------------------
# building
# --------------------------------------------------------------------------

func build(level: Dictionary, options := {}) -> void:
	clear()
	_build_tree()
	n = int(level.get("n", 5))
	regions = LevelFactory.from_array(level.get("regions", []))
	colors = level.get("colors", Chapters.colors_for(int(level.get("id", 1)), n))
	patterns = bool(options.get("patterns", false))
	high_contrast = bool(options.get("high_contrast", false))
	reduced_motion = bool(options.get("reduced_motion", false))
	particles_enabled = bool(options.get("particles", true))
	_showcase = bool(options.get("showcase", false))

	_build_tray()
	_build_tiles()
	_build_grout()
	_build_decor()
	_build_highlight()
	_fit_pending = true
	camera.current = true


func build_showcase() -> void:
	# A small, always-solvable board so the title screen has something alive.
	var n2 := 4
	var solution := [1, 3, 0, 2]
	var regions := PackedInt32Array([1, 0, 0, 2, 1, 1, 2, 2, 1, 1, 2, 2, 1, 1, 3, 2])
	var level := {
		"id": 9001,
		"n": n2,
		"regions": _to_array(regions),
		"solution": solution,
		"colors": Chapters.colors_for(9001, n2),
	}
	build(level, {"showcase": true})
	sync(solution, _blank_marks(n2))


func _to_array(values: PackedInt32Array) -> Array:
	var out: Array = []
	for value in values:
		out.append(int(value))
	return out


func _blank_marks(size: int) -> Array:
	var out: Array = []
	for r in range(size):
		var row: Array = []
		for c in range(size):
			row.append(false)
		out.append(row)
	return out


func clear() -> void:
	for container in [tile_root, border_root, cat_root, mark_root, fx_root, decor_root]:
		if container == null:
			continue
		for child in container.get_children():
			child.queue_free()
	_tiles.clear()
	_labels.clear()
	_cats.clear()
	_marks.clear()
	_materials.clear()
	_highlight = null
	_hot = Vector2i(-1, -1)
	n = 0
	if board_root != null:
		for child in board_root.get_children():
			if child.name.begins_with("TrayModel"):
				child.queue_free()
		board_root.rotation = Vector3.ZERO


func _region_color(reg: int) -> Color:
	var hex := "#f2cf6b"
	if colors.size() > 0:
		hex = String(colors[reg % colors.size()])
	var color := Color(hex)
	# Nudge saturation up: the tray is lit warmly and the tonemapper washes
	# pastels out at phone brightness.
	color.s = minf(1.0, color.s * 1.08)
	color.v = minf(1.0, color.v * 1.02)
	if high_contrast:
		color = color.lightened(0.22)
	return color


func _material_for(reg: int) -> StandardMaterial3D:
	if _materials.has(reg):
		return _materials[reg]
	var mat := StandardMaterial3D.new()
	var color := _region_color(reg)
	mat.albedo_color = color
	mat.roughness = 0.62
	mat.metallic_specular = 0.16
	mat.emission_enabled = true
	mat.emission = color
	mat.emission_energy_multiplier = 0.05
	mat.rim_enabled = true
	mat.rim = 0.3
	mat.rim_tint = 0.7
	_materials[reg] = mat
	return mat


func _instance_model(path: String) -> Node3D:
	if not ResourceLoader.exists(path):
		return null
	var scene: PackedScene = load(path)
	var instance := scene.instantiate()
	if instance is Node3D:
		return instance as Node3D
	instance.queue_free()
	return null


func _build_tray() -> void:
	var tray := _instance_model(TRAY_MODEL)
	if tray == null:
		_build_fallback_tray()
		return
	tray.name = "TrayModel"
	var width := float(n) + 1.3
	tray.scale = Vector3.ONE * (width / 11.4)
	# The Blender tray ships with a light clay material; tint it to the warm
	# walnut of the table so the bright tiles carry the colour.
	var wood := StandardMaterial3D.new()
	wood.albedo_color = Color("#3d2733")
	wood.roughness = 0.72
	wood.metallic_specular = 0.2
	for mesh in _all_meshes(tray):
		mesh.material_override = wood
	board_root.add_child(tray)
	board_root.move_child(tray, 0)


func _all_meshes(node: Node) -> Array:
	var out: Array = []
	if node is MeshInstance3D:
		out.append(node)
	for child in node.get_children():
		out.append_array(_all_meshes(child))
	return out


func _build_fallback_tray() -> void:
	var width := float(n) + 1.2
	var wood := StandardMaterial3D.new()
	wood.albedo_color = Color("#3a2530")
	wood.roughness = 0.55
	var felt := StandardMaterial3D.new()
	felt.albedo_color = Color("#241830")
	felt.roughness = 0.9
	var base := MeshInstance3D.new()
	var slab := BoxMesh.new()
	slab.size = Vector3(width, 0.3, width)
	base.mesh = slab
	base.material_override = wood
	base.position.y = -0.14
	board_root.add_child(base)
	var top := MeshInstance3D.new()
	var lining := BoxMesh.new()
	lining.size = Vector3(width - 0.35, 0.06, width - 0.35)
	top.mesh = lining
	top.material_override = felt
	top.position.y = 0.0
	board_root.add_child(top)
	for side in [-1, 1]:
		for axis in [0, 1]:
			var rail := MeshInstance3D.new()
			var rail_mesh := BoxMesh.new()
			rail_mesh.size = Vector3(width, 0.1, 0.16) if axis == 0 else Vector3(0.16, 0.1, width)
			rail.mesh = rail_mesh
			rail.material_override = wood
			if axis == 0:
				rail.position = Vector3(0, 0.05, side * (width * 0.5 - 0.08))
			else:
				rail.position = Vector3(side * (width * 0.5 - 0.08), 0.05, 0)
			board_root.add_child(rail)


func _build_tiles() -> void:
	var tile_scene: PackedScene = null
	if ResourceLoader.exists(TILE_MODEL):
		tile_scene = load(TILE_MODEL)
	var half := (float(n) - 1.0) * 0.5
	for r in range(n):
		for c in range(n):
			var cell := r * n + c
			var holder := Node3D.new()
			# The tile mesh is 0.12 tall centred on its origin, so lift it half a
			# tile: its top face then lands exactly on TILE_TOP for picking.
			holder.position = Vector3(float(c) - half, 0.06, float(r) - half)
			tile_root.add_child(holder)
			var mesh_node: MeshInstance3D = null
			if tile_scene != null:
				var instance := tile_scene.instantiate()
				mesh_node = _find_mesh(instance)
				if mesh_node != null:
					instance.remove_child(mesh_node)
					mesh_node.position = Vector3.ZERO
				instance.queue_free()
			if mesh_node == null:
				mesh_node = MeshInstance3D.new()
				var box := BoxMesh.new()
				box.size = Vector3(0.94, 0.12, 0.94)
				mesh_node.mesh = box
				mesh_node.position.y = 0.06
			mesh_node.material_override = _material_for(regions[cell])
			holder.add_child(mesh_node)
			_tiles.append(mesh_node)
			if patterns:
				var label := Label3D.new()
				label.text = str(regions[cell] + 1)
				label.font_size = 48
				label.pixel_size = 0.004
				label.modulate = Color(0.12, 0.08, 0.15, 0.55)
				label.position = holder.position + Vector3(-0.34, TILE_TOP + 0.02, 0.34)
				label.rotation_degrees = Vector3(-90, 0, 0)
				label.billboard = BaseMaterial3D.BILLBOARD_DISABLED
				label.no_depth_test = false
				border_root.add_child(label)
				_labels.append(label)


func _find_mesh(node: Node) -> MeshInstance3D:
	if node is MeshInstance3D:
		return node as MeshInstance3D
	for child in node.get_children():
		var found := _find_mesh(child)
		if found != null:
			return found
	return null


func _build_grout() -> void:
	var mat := StandardMaterial3D.new()
	mat.albedo_color = Color("#3a2b44") if not high_contrast else Color("#120c18")
	mat.roughness = 0.8
	var half := (float(n) - 1.0) * 0.5
	for r in range(n):
		for c in range(n):
			var cell := r * n + c
			var here := regions[cell]
			var x := float(c) - half
			var z := float(r) - half
			if c + 1 < n and regions[cell + 1] != here:
				_grout_strip(Vector3(x + 0.5, TILE_TOP + 0.02, z), Vector3(0.05, 0.03, 1.0), mat)
			if r + 1 < n and regions[cell + n] != here:
				_grout_strip(Vector3(x, TILE_TOP + 0.02, z + 0.5), Vector3(1.0, 0.03, 0.05), mat)


func _grout_strip(position: Vector3, size: Vector3, mat: StandardMaterial3D) -> void:
	var mesh := MeshInstance3D.new()
	var box := BoxMesh.new()
	box.size = size
	mesh.mesh = box
	mesh.material_override = mat
	mesh.position = position
	border_root.add_child(mesh)


func _build_decor() -> void:
	var yarn := _instance_model(YARN_MODEL)
	if yarn != null:
		# Rest it on the table in front of the tray's near corner. The camera
		# frames only the tray, so anything beside the back edge is cropped.
		yarn.scale = Vector3.ONE * 1.15
		yarn.position = Vector3(float(n) * 0.5 + 0.26, -0.3, float(n) * 0.5 + 0.62)
		decor_root.add_child(yarn)


func _build_highlight() -> void:
	_highlight = MeshInstance3D.new()
	var box := BoxMesh.new()
	box.size = Vector3(1.02, 0.02, 1.02)
	_highlight.mesh = box
	var mat := StandardMaterial3D.new()
	mat.albedo_color = Color("#fff3d0")
	mat.emission_enabled = true
	mat.emission = Color("#ffe6a8")
	mat.emission_energy_multiplier = 0.9
	mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	mat.albedo_color.a = 0.35
	_highlight.material_override = mat
	_highlight.visible = false
	board_root.add_child(_highlight)


# --------------------------------------------------------------------------
# camera
# --------------------------------------------------------------------------

## The HUD tells the board how many pixels the tray must stay clear of at the
## top and bottom, so the tray uses the whole free band instead of sitting
## behind the controls on a tall phone.
func set_safe_area(top: float, bottom: float) -> void:
	_safe_top = maxf(0.0, top)
	_safe_bottom = maxf(0.0, bottom)
	fit_camera()


func fit_camera() -> void:
	if camera == null or n <= 0:
		return
	var size := get_viewport().get_visible_rect().size
	if size.x <= 1.0 or size.y <= 1.0:
		return
	var top := clampf(_safe_top, 0.0, size.y * 0.4)
	var bottom := clampf(_safe_bottom, 0.0, size.y * 0.4)
	var band := maxf(160.0, size.y - top - bottom)
	var aspect := size.x / size.y
	var span := float(n) + 1.28
	var vfov := deg_to_rad(camera.fov)
	var hfov := 2.0 * atan(tan(vfov * 0.5) * aspect)
	var band_fov := 2.0 * atan(tan(vfov * 0.5) * band / size.y)
	var tilt := deg_to_rad(63.0)
	var by_width := (span * 0.52) / tan(hfov * 0.5)
	var projected_depth := span * sin(tilt) * 0.55 + span * 0.16
	var by_height := projected_depth / tan(band_fov * 0.5)
	var distance := maxf(by_width, by_height) * 1.02 * _zoom
	var target := Vector3(0, 0.05, 0)
	camera.position = target + Vector3(0, sin(tilt), cos(tilt)) * distance
	camera.look_at(target, Vector3.UP)
	# The bands are rarely equal: slide the projection so the tray is centred in
	# the free area rather than in the raw viewport.
	var centre := top + band * 0.5
	var world_per_pixel := 2.0 * distance * tan(vfov * 0.5) / size.y
	camera.v_offset = (centre - size.y * 0.5) * world_per_pixel


# --------------------------------------------------------------------------
# board state
# --------------------------------------------------------------------------

## `wrong` holds the keys (row * n + col) of squares a wrong cat was swept from,
## so those crosses stay red instead of fading into the ordinary pencil mark.
func sync(cats: Array, marks: Array, wrong := {}) -> void:
	if n <= 0:
		return
	var half := (float(n) - 1.0) * 0.5
	for r in range(n):
		var c := int(cats[r]) if r < cats.size() else -1
		var has := _cats.has(r)
		if c >= 0 and not has:
			var view := CatView.new()
			view.reduced_motion = reduced_motion
			view.position = Vector3(float(c) - half, TILE_TOP + 0.01, float(r) - half)
			cat_root.add_child(view)
			view.setup(r * 7 + c)
			view.set_base_y(TILE_TOP + 0.01)
			view.pop()
			_cats[r] = view
		elif c >= 0 and has:
			var view: CatView = _cats[r]
			if view != null and is_instance_valid(view):
				view.position.x = float(c) - half
				view.position.z = float(r) - half
		elif c < 0 and has:
			var view: CatView = _cats[r]
			if view != null and is_instance_valid(view):
				view.queue_free()
			_cats.erase(r)
	for r in range(n):
		for c in range(n):
			var key := r * n + c
			var marked := false
			if r < marks.size() and c < (marks[r] as Array).size():
				marked = bool(marks[r][c])
			var is_wrong := wrong.has(key)
			if marked:
				# Undo can turn a crossed-out mistaken square back into a plain
				# note, so the colour is part of what sync reconciles.
				if _marks.has(key) and bool((_marks[key] as Node).get_meta("wrong", false)) != is_wrong:
					(_marks[key] as Node3D).queue_free()
					_marks.erase(key)
				if not _marks.has(key):
					var cross := _make_cross(is_wrong)
					cross.position = Vector3(float(c) - half, TILE_TOP + 0.02, float(r) - half)
					mark_root.add_child(cross)
					_marks[key] = cross
			elif _marks.has(key):
				(_marks[key] as Node3D).queue_free()
				_marks.erase(key)


## A crisp X on the tile: minesweeper's cheap, reversible "not here" mark, or
## the red one left on a square a wrong cat was taken from.
func _make_cross(wrong := false) -> Node3D:
	var root := Node3D.new()
	var mat := StandardMaterial3D.new()
	if wrong:
		mat.albedo_color = Color("#d23f36")
		mat.roughness = 0.72
		mat.emission_enabled = true
		mat.emission = Color("#ff5b4a")
		mat.emission_energy_multiplier = 0.55
	else:
		mat.albedo_color = Color("#3b2545")
		mat.roughness = 0.86
		mat.emission_enabled = true
		mat.emission = Color("#2a1d33")
		mat.emission_energy_multiplier = 0.12
	root.set_meta("wrong", wrong)
	for angle in [45.0, -45.0]:
		var bar := MeshInstance3D.new()
		var box := BoxMesh.new()
		box.size = Vector3(0.58, 0.045, 0.12)
		bar.mesh = box
		bar.material_override = mat
		bar.rotation_degrees.y = angle
		root.add_child(bar)
	return root


func flash_wrong(row: int, col: int) -> void:
	if n <= 0:
		return
	var index := row * n + col
	if index < 0 or index >= _tiles.size():
		return
	var tile: MeshInstance3D = _tiles[index]
	var original: Material = tile.material_override
	var red := StandardMaterial3D.new()
	red.albedo_color = Color("#b8434f")
	red.emission_enabled = true
	red.emission = Color("#ff6b6b")
	red.emission_energy_multiplier = 0.6
	tile.material_override = red
	var tween := create_tween()
	tween.tween_interval(0.18)
	tween.tween_callback(func() -> void:
		if is_instance_valid(tile):
			tile.material_override = original)


func highlight(row: int, col: int, duration := 1.6) -> void:
	if _highlight == null or n <= 0:
		return
	var half := (float(n) - 1.0) * 0.5
	_highlight.position = Vector3(float(col) - half, TILE_TOP + 0.03, float(row) - half)
	_highlight.visible = true
	_highlight.scale = Vector3(1, 1, 1)
	var tween := create_tween()
	tween.tween_property(_highlight, "scale", Vector3(1.08, 1.0, 1.08), 0.35)
	tween.tween_property(_highlight, "scale", Vector3(1.0, 1.0, 1.0), 0.35)
	tween.tween_interval(maxf(0.4, duration - 0.7))
	tween.tween_callback(func() -> void:
		if is_instance_valid(_highlight):
			_highlight.visible = false)


## A cat that leaves the puzzle unsolvable: a red X stamps down over it, the cat
## is swept off the tile, and `on_done` runs once the tray is clear so the screen
## can record the square as crossed out.
func reject_cat(row: int, col: int, on_done: Callable) -> void:
	if n <= 0 or row < 0 or col < 0 or row >= n or col >= n:
		return
	var half := (float(n) - 1.0) * 0.5
	var cross := _make_cross(true)
	cross.position = Vector3(float(col) - half, TILE_TOP + 0.03, float(row) - half)
	cross.scale = Vector3(0.12, 1.0, 0.12)
	mark_root.add_child(cross)
	var view: CatView = _cats.get(row)
	if view != null and not is_instance_valid(view):
		view = null
	var stamp := create_tween()
	stamp.tween_property(cross, "scale", Vector3.ONE * 1.07, 0.18).set_trans(Tween.TRANS_BACK).set_ease(Tween.EASE_OUT)
	stamp.tween_property(cross, "scale", Vector3.ONE, 0.12)
	if view != null:
		var sweep := create_tween()
		sweep.tween_interval(0.2)
		sweep.tween_property(view, "scale", Vector3(0.02, 0.02, 0.02), 0.26).set_trans(Tween.TRANS_BACK).set_ease(Tween.EASE_IN)
	# Bound to this node, so a board torn down mid-animation cannot fire it.
	var finish := create_tween()
	finish.tween_interval(0.55)
	finish.tween_callback(func() -> void:
		if view != null and is_instance_valid(view):
			view.queue_free()
		_cats.erase(row)
		if is_instance_valid(cross):
			cross.queue_free()
		if on_done.is_valid():
			on_done.call())


## Only GameScreen's successful commit path calls this. Rehydrating a save,
## undoing, or rebuilding the tray must never re-emit old placement effects.
func placement_burst(row: int, col: int) -> CPUParticles3D:
	if n <= 0 or row < 0 or col < 0 or row >= n or col >= n:
		return null
	var half := (float(n) - 1.0) * 0.5
	return _sparkles(Vector3(float(col) - half, TILE_TOP + 0.24, float(row) - half), 10)


func _sparkles(at: Vector3, count: int) -> CPUParticles3D:
	if not particles_enabled or reduced_motion or fx_root == null or not is_inside_tree():
		return null
	if OS.has_feature("web") and bool(JavaScriptBridge.eval(
		"!!(window.matchMedia && window.matchMedia('(prefers-reduced-motion: reduce)').matches)")):
		return null
	# Bounded one-shot CPU particles work with the same GL compatibility renderer
	# as the tray. They are decorative, have no input/collision, and clean up.
	var puff := CPUParticles3D.new()
	puff.amount = count
	puff.lifetime = 0.62
	puff.one_shot = true
	puff.explosiveness = 1.0
	puff.emitting = false
	puff.direction = Vector3.UP
	puff.spread = 78.0
	puff.gravity = Vector3(0, -3.0, 0)
	puff.initial_velocity_min = 0.8
	puff.initial_velocity_max = 2.0
	puff.emission_shape = CPUParticles3D.EMISSION_SHAPE_SPHERE
	puff.emission_sphere_radius = 0.13
	var gem := SphereMesh.new()
	gem.radius = 0.035
	gem.height = 0.07
	gem.radial_segments = 8
	gem.rings = 4
	puff.mesh = gem
	var material := StandardMaterial3D.new()
	material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	material.albedo_color = Color("#ffe2a2")
	puff.material_override = material
	puff.position = at
	fx_root.add_child(puff)
	puff.emitting = true
	get_tree().create_timer(0.9).timeout.connect(func() -> void:
		if is_instance_valid(puff):
			puff.queue_free())
	return puff


func celebrate() -> void:
	var index := 0
	for key in _cats.keys():
		var view: CatView = _cats[key]
		if view != null and is_instance_valid(view):
			view.hop(0.06 * index)
		index += 1
	_sparkles(Vector3(0, TILE_TOP + 0.4, 0), 22)


func shake_cat(row: int) -> void:
	if _cats.has(row):
		var view: CatView = _cats[row]
		if view != null and is_instance_valid(view):
			view.shake()


# --------------------------------------------------------------------------
# input
# --------------------------------------------------------------------------

func _unhandled_input(event: InputEvent) -> void:
	if _showcase or n <= 0:
		return
	if event is InputEventScreenTouch:
		var touch := event as InputEventScreenTouch
		_last_engine_pointer_ms = Time.get_ticks_msec()
		_engine_down = touch.pressed
		_web_grab = false
		if touch.pressed:
			_begin_press(touch.position)
		else:
			_end_press()
		if _press_active or touch.pressed:
			get_viewport().set_input_as_handled()
		return
	if event is InputEventScreenDrag:
		_last_engine_pointer_ms = Time.get_ticks_msec()
		if _engine_down:
			_move_press((event as InputEventScreenDrag).position)
			if _drag_active or _press_active:
				get_viewport().set_input_as_handled()
		return
	if event is InputEventMouseButton:
		var click := event as InputEventMouseButton
		if click.button_index != MOUSE_BUTTON_LEFT:
			return
		_last_engine_pointer_ms = Time.get_ticks_msec()
		_engine_down = click.pressed
		_web_grab = false
		if click.pressed:
			_begin_press(click.position)
		else:
			_end_press()
		if _press_active or click.pressed:
			get_viewport().set_input_as_handled()
		return
	if event is InputEventMouseMotion and _engine_down:
		_last_engine_pointer_ms = Time.get_ticks_msec()
		_move_press((event as InputEventMouseMotion).position)


## A press only becomes a drag once the finger reaches a different square, so a
## tap still means "cross this one out" and a swept finger crosses out a row.
func _begin_press(position: Vector2) -> void:
	var cell := cell_at(position)
	_press_active = cell.x >= 0
	_press_cell = cell
	_press_point = position
	_drag_active = false
	_drag_cell = cell


func _move_press(position: Vector2) -> void:
	if not _press_active:
		return
	var cell := cell_at(position)
	if cell.x < 0:
		return
	if not _drag_active:
		if cell == _press_cell and position.distance_to(_press_point) < DRAG_SLOP:
			return
		_drag_active = true
		_drag_cell = _press_cell
		drag_started.emit(_press_cell.x, _press_cell.y)
	if cell == _drag_cell:
		return
	for step: Vector2i in _cells_between(_drag_cell, cell):
		_drag_cell = step
		drag_moved.emit(step.x, step.y)


## The cells a fast finger skipped over, one orthogonal-ish step at a time.
func _cells_between(from: Vector2i, to: Vector2i) -> Array:
	var out: Array = []
	var at := from
	var guard := 0
	while at != to and guard < 32:
		guard += 1
		at.x += signi(to.x - at.x)
		at.y += signi(to.y - at.y)
		out.append(at)
	return out


func _end_press() -> void:
	if not _press_active:
		return
	var cell := _press_cell
	var was_drag := _drag_active
	_press_active = false
	_drag_active = false
	_drag_cell = Vector2i(-1, -1)
	if was_drag:
		# A drag must never count as the first half of a double tap.
		_last_tap_ms = -10000
		_last_tap_cell = Vector2i(-1, -1)
		drag_ended.emit()
		return
	_handle_tap(cell)


## One tap crosses a square out; a quick second tap on the same square places
## a cat. The cheap, reversible action is the easy gesture, and committing a
## cat takes a deliberate double tap — minesweeper muscle memory.
func _handle_tap(cell: Vector2i) -> void:
	var now := Time.get_ticks_msec()
	if cell == _last_tap_cell and now - _last_tap_ms <= DOUBLE_TAP_MS:
		_last_tap_ms = -10000
		_last_tap_cell = Vector2i(-1, -1)
		cell_double_tapped.emit(cell.x, cell.y)
		return
	_last_tap_ms = now
	_last_tap_cell = cell
	cell_tapped.emit(cell.x, cell.y)


## Maps a screen point to a board cell, or (-1, -1) when the ray misses.
func cell_at(position: Vector2) -> Vector2i:
	if camera == null or n <= 0:
		return Vector2i(-1, -1)
	var origin := camera.project_ray_origin(position)
	var direction := camera.project_ray_normal(position)
	if absf(direction.y) < 0.0001:
		return Vector2i(-1, -1)
	var distance := (TILE_TOP - origin.y) / direction.y
	if distance < 0.0:
		return Vector2i(-1, -1)
	var hit := origin + direction * distance
	var half := (float(n) - 1.0) * 0.5
	var col := int(round(hit.x + half))
	var row := int(round(hit.z + half))
	if row < 0 or col < 0 or row >= n or col >= n:
		return Vector2i(-1, -1)
	return Vector2i(row, col)


func set_zoom(value: float) -> void:
	_zoom = clampf(value, 0.5, 2.5)
	_fit_pending = true


func set_reduced_motion(value: bool) -> void:
	reduced_motion = value
	for key in _cats.keys():
		var view: CatView = _cats[key]
		if view != null and is_instance_valid(view):
			view.reduced_motion = value
