extends Control
# LP2 Character Importer: fit a mesh to the stock LP2 skeleton, cut it into the four part slots, weight it, add
# cloth / chain bones, set up textures and specular, preview it on stock motions, and export a custom part set
# (tools/export.py builds the game files). Everything is in LP2 space: cm, Y-up, characters face +Z; the 3D view
# shows it at 1/100 scale (metres).

const MeshItem := preload("res://meshitem.gd")
const Importer := preload("res://importer.gd")
const PreviewShader := preload("res://preview.gdshader")

const SLOTS := ["", "body", "head", "back", "legs"]
const PART_NAMES := ["(none)", "Body", "Head", "Back", "Legs"]
const PART_COLOURS := [Color(0.5, 0.5, 0.5), Color(0.85, 0.35, 0.3), Color(0.35, 0.65, 0.95), Color(0.95, 0.8, 0.3), Color(0.4, 0.8, 0.4)]
const SEL_COLOUR := Color(1.0, 0.55, 0.0)
# LP2 is left-handed: characters face +Z and -X is their left (lp2-tools/lp2bones.py)
const HAND_POSES := [["Grip, left (-X) hand", 200], ["Grip, right (+X) hand", 201], ["Open, left (-X) hand", 202],
	["Open, right (+X) hand", 203], ["Fist, right (+X) hand", 204], ["Peace, right (+X) hand", 205],
	["Point, right (+X) hand", 206], ["Thumb, right (+X) hand", 207]]
const STOCK_HAND_SHOW := [["Grip", 200, 201], ["Open", 202, 203], ["Fist", 200, 204], ["Peace", 200, 205],
	["Point", 200, 206], ["Thumb", 200, 207], ["Hidden", -1, -1]]
const TEX_ROLES := ["BM_A", "BM_B", "BM_C", "BM_D", "NM", "MM"]
const FACTIONS := ["ALL", "RND", "FJ", "SPE", "NEV", "FF"]
const TEMPLATES := [["2900", "Femmes Fatales (2900)"], ["2100", "Snow Pirate Elites (2100)"], ["2000", "Fight Junkies (2000)"],
	["2200", "NEVEC (2200)"], ["2600", "Rounders (2600)"], ["2300", "Fight Junkies (2300)"], ["2400", "NEVEC (2400)"],
	["2500", "Snow Pirate Elites (2500)"], ["2700", "Rounders (2700)"], ["2800", "Fight Junkies (2800)"]]
const FACTION_NAMES := ["All factions", "Rounders", "Fight Junkies", "Snow Pirate Elites", "NEVEC", "Femmes Fatales"]
const NAME_MAX_BYTES := 43
const NO_AUTO := [0, 100, 101]  # joints auto weights leave alone (root, weapon mounts)
const CELL := 6.0  # cm, nearest-vertex grid
const MAX_RING := 5  # cells searched around a point

# data
var skel_data: Array = []
var stock := {}  # slot -> {positions, triangles, weights, groups, mats, joints, nmats}
var motions: Array = []
var bone_keys: Array = []  # skeleton bone index -> joint (int) or custom bone name
var joint_bone := {}
var global_rest: Array = []
var blend_fit := true  # .blend import: bend the mesh into the LP2 pose
var custom_bones: Array = []  # {name, parent (joint or name), head: Vector3, chain, radius}
var pose := {}  # bone key -> Quaternion: the user's pose (Bones tab, Pose), each bone's turn on top of its rest
var pose_move := {}  # bone key -> Vector3: the joint slid off its rest place (cm, in its parent's frame), children follow
var whole_model := true  # Mesh tab: transforms act on every mesh at once
var template := "2900"  # the stock series the set is built on (export template, reference parts, hands)
var pose_mode := false  # the skeleton shows the pose and the meshes are taken as posed (bound to it)
var pose_skin: Skin  # binds at the posed skeleton: the meshes render where they are
var pose_drag := Vector2()
var items: Array = []
var cur_item := -1
var cur_bone: Variant = 9
var meta := {"id": "", "name": "", "faction": "ALL", "description": "", "colours": "", "uid": "", "uid_for": "", "version": 0}
var parts_cfg := {}
var project_path := ""
var export_dir := ""
var floor_y := 0.0  # lowest stock vertex: bind space has the pelvis at the origin
var grid := {}  # cell -> [slot index * 100000 + stock vertex]
var grid_pos := {}

# scene
var world: Node3D
var skel: Skeleton3D
var cam: Camera3D
var lines: ImmediateMesh
var line_mat: StandardMaterial3D
var mount_marker: MeshInstance3D
var stock_nodes := {}
var vcol_mat: StandardMaterial3D
var stock_mat: StandardMaterial3D
var preview_mats := {}  # slot -> ShaderMaterial
var skin: Skin
var cam_target := Vector3(0, 1.0, 0)
var cam_yaw := 0.0
var cam_pitch := -0.1
var cam_dist := 3.2

# tools
var tab := 0  # 0 mesh, 1 parts, 2 weights, 3 bones, 4 character
var tool := 0  # 0 brush, 1 joined, 2 single face
var view_mode := 0  # 0 parts, 1 weights, 2 material preview
var brush_radius := 30.0
var paint_strength := 0.25
var paint_mode := 0  # add, subtract, blend
var xray := false
var show_bones := true
var mouse_pos := Vector2()
var dragging := 0  # 0 none, 1 orbit, 2 pan, 3 tool
var tool_value := 1
var dirty := {}
var updating := false
var stock_hand_pose := 0
var stock_alpha := 0.35
var stock_visible := {"body": true, "head": true, "back": true, "legs": true}
var ref_visible := true  # View bar: the whole stock reference on / off (the Mesh tab picks the slots)
var part_hidden := [false, false, false, false, false]  # View bar: faces of these parts are hidden and left alone by tools
const SETTINGS := "user://settings.cfg"
const RECENT_MAX := 10
var cfg := ConfigFile.new()

# animation
var playing := false
var motion_idx := -1
var anim_override := {}  # Emotes tab: {frames, flags} played instead of motions[motion_idx]
var hand_now := []  # [-X group, +X group] an emote's flags show now; empty: the Mesh tab's choice / every hand
var stock_emotes := {}  # data/emotes.json: {categories, emotes}
var emote := {}  # the custom emote being edited (see _emote_new)
var emote_path := ""
var frame := 0.0
var anim_speed := 1.0

# ui
var ui := {}
var status: Label
var overlay: Control
var dialogs := {}


func _ready() -> void:
	cfg.load(SETTINGS)
	for s in SLOTS.slice(1):
		parts_cfg[s] = {"mat": 0, "effects": "none", "spec_power": null, "spec_colour": null, "mm_channel": 0,
			"flip_green": false, "textures": {}, "keep_stock_hands": true, "weapon_offset": [0.0, 0.0, 0.0], "preview_letter": "A", "lore": 0}
	_load_data()
	_build_scene()
	_build_ui()
	_rebuild_skeleton()
	_build_stock()
	_refresh_all_ui()
	var args := OS.get_cmdline_user_args()
	if args.size() >= 3 and args[0] == "--shot":
		_shot(args[1], args[2], args.slice(3))
	elif args.size() >= 2 and args[0] == "--test-pose":
		_test_pose(args[1], args[2] if args.size() > 2 else "")
	elif args.size() >= 3 and args[0] == "--test":
		_self_test(args[1], args[2])
	elif args.size() >= 3 and args[0] == "--lp1":
		_lp1_pipeline(args[1], args[2])
	elif args.size() >= 2 and args[0] == "--export-ref":
		if args.size() > 2:
			_set_template(args[2])
		var ok := _export_reference(args[1])
		print(status.text)
		get_tree().quit(0 if ok else 1)
	elif args.size() >= 2 and args[0] == "--export-hands":
		if args.size() > 2:
			_set_template(args[2])
		var ok := _export_hands(args[1])
		print(status.text)
		get_tree().quit(0 if ok else 1)
	elif args.size() >= 3 and args[0] == "--emote-roundtrip":
		_emote_roundtrip(int(args[1]), args[2])
	elif args.size() >= 2 and args[0] == "--emote-test":
		_emote_test(args[1])
	elif args.size() >= 3 and args[0] == "--emote-compare":
		_emote_roundtrip(int(args[1]), args[2], false)
	elif args.size() >= 3 and args[0] == "--emote-shot":
		_emote_shot(int(args[1]), args[2], int(args[3]) if args.size() > 3 else 10)
	elif args.size() >= 3 and args[0] == "--test-blend":
		_test_blend(args[1], args[2], args.slice(3))
	elif args.size() >= 1 and args[0].ends_with(".lp2emote"):
		_emote_open(args[0])
	elif args.size() >= 1 and args[0].ends_with(".lp2char"):
		_open_project(args[0])
	elif args.size() >= 1:
		_import(args[0])


# ---------------------------------------------------------------- data

func _load_json(path: String) -> Variant:
	var s := FileAccess.get_file_as_string(path)
	return JSON.parse_string(s) if s != "" else null


func _load_data() -> void:
	var sk = _load_json("res://data/skeleton.json")
	if sk == null:
		push_error("data/ missing: run tools/bake.py")
		return
	skel_data = sk
	var em = _load_json("res://data/emotes.json")
	stock_emotes = em if em else {}
	_load_stock()
	var m = _load_json("res://data/motions.json")
	motions = m if m else []


func _stock_file(slot: String, series: String) -> String:
	# tools/bake.py: the 2900 parts as stock_<slot>.json, other series as stock_<slot>_<series>.json
	return "res://data/stock_%s.json" % slot if series == "2900" else "res://data/stock_%s_%s.json" % [slot, series]


func _templates() -> Array:
	# [series, label] for the series baked into data/
	var out := []
	for t in TEMPLATES:
		if FileAccess.file_exists(_stock_file("body", t[0])):
			out.append(t)
	return out


func _set_template(series: String) -> void:
	if not FileAccess.file_exists(_stock_file("body", series)):
		_status("No reference data for the %s parts: run tools/bake.py --series %s" % [series, series])
		series = "2900"
	if series == template and not stock.is_empty():
		return
	template = series
	_load_stock()
	if skel:
		_build_stock()
	if ui.has("c_tpl"):
		_refresh_meta_ui()


func _load_stock() -> void:
	stock.clear()
	grid.clear()
	grid_pos.clear()
	floor_y = 0.0
	for s in SLOTS.slice(1):
		var d = _load_json(_stock_file(s, template))
		if d:
			stock[s] = d
			var p: Array = d["positions"]
			for i in p.size():
				var v := _v3(p[i])
				var c := Vector3i((v / CELL).floor())
				var e: int = SLOTS.find(s) * 100000 + i
				if not grid.has(c):
					grid[c] = []
				grid[c].append(e)
				grid_pos[e] = v
				floor_y = min(floor_y, v.y)


func _v3(a) -> Vector3:
	return Vector3(a[0], a[1], a[2])


func _mat_xf(m: Array) -> Transform3D:
	# LP2 row-vector 4x4 -> Transform3D (the matrix rows are the basis columns)
	return Transform3D(Basis(Vector3(m[0], m[1], m[2]), Vector3(m[4], m[5], m[6]), Vector3(m[8], m[9], m[10])), Vector3(m[12], m[13], m[14]))


func _nearest_stock(slot: String, p: Vector3) -> int:
	# nearest stock vertex of one part ("" = any part: returns slot index * 100000 + vertex), -1 past MAX_RING cells
	var c := Vector3i((p / CELL).floor())
	var best := -1
	var bd := INF
	var want := SLOTS.find(slot) if slot != "" else -1
	for r in MAX_RING + 1:
		if best >= 0 and (r - 1) * CELL > sqrt(bd):
			break
		for x in range(-r, r + 1):
			for y in range(-r, r + 1):
				var zs := range(-r, r + 1) if (abs(x) == r or abs(y) == r) else [-r, r]
				for z in zs:
					var cell = grid.get(c + Vector3i(x, y, z))
					if cell == null:
						continue
					for e in cell:
						if want >= 0 and e / 100000 != want:
							continue
						var d := p.distance_squared_to(grid_pos[e])
						if d < bd:
							bd = d
							best = e
	if best < 0:
		return -1
	return best if want < 0 else best % 100000


# ---------------------------------------------------------------- scene

func _build_scene() -> void:
	vcol_mat = StandardMaterial3D.new()
	vcol_mat.vertex_color_use_as_albedo = true
	vcol_mat.cull_mode = BaseMaterial3D.CULL_DISABLED
	vcol_mat.roughness = 0.8
	stock_mat = StandardMaterial3D.new()
	stock_mat.albedo_color = Color(0.75, 0.75, 0.78, stock_alpha)
	stock_mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA_DEPTH_PRE_PASS
	stock_mat.roughness = 0.7
	for s in SLOTS.slice(1):
		var m := ShaderMaterial.new()
		m.shader = PreviewShader
		preview_mats[s] = m


func _make_viewport(holder: Control) -> void:
	var svc := SubViewportContainer.new()
	svc.stretch = true
	svc.set_anchors_preset(Control.PRESET_FULL_RECT)
	svc.mouse_filter = Control.MOUSE_FILTER_IGNORE
	holder.add_child(svc)
	var vp := SubViewport.new()
	vp.msaa_3d = Viewport.MSAA_4X
	svc.add_child(vp)
	var env := WorldEnvironment.new()
	var e := Environment.new()
	e.background_mode = Environment.BG_COLOR
	e.background_color = Color(0.16, 0.17, 0.19)
	e.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	e.ambient_light_color = Color(0.45, 0.45, 0.5)
	e.ambient_light_energy = 0.8
	env.environment = e
	vp.add_child(env)
	var sun := DirectionalLight3D.new()
	sun.rotation_degrees = Vector3(-40, 35, 0)
	sun.light_energy = 1.1
	vp.add_child(sun)
	var fill := DirectionalLight3D.new()
	fill.rotation_degrees = Vector3(-20, 200, 0)
	fill.light_energy = 0.35
	vp.add_child(fill)
	cam = Camera3D.new()
	cam.near = 0.02
	cam.fov = 40
	vp.add_child(cam)
	world = Node3D.new()
	world.scale = Vector3(0.01, 0.01, 0.01)
	world.position.y = -floor_y * 0.01  # feet on the floor grid
	vp.add_child(world)
	skel = Skeleton3D.new()
	world.add_child(skel)
	var grid := MeshInstance3D.new()
	var gm := ImmediateMesh.new()
	var gmat := StandardMaterial3D.new()
	gmat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	gmat.vertex_color_use_as_albedo = true
	gm.surface_begin(Mesh.PRIMITIVE_LINES, gmat)
	for i in range(-10, 11):
		var c := Color(0.3, 0.3, 0.33) if i != 0 else Color(0.45, 0.45, 0.5)
		gm.surface_set_color(c)
		gm.surface_add_vertex(Vector3(i * 20, 0, -200))
		gm.surface_add_vertex(Vector3(i * 20, 0, 200))
		gm.surface_add_vertex(Vector3(-200, 0, i * 20))
		gm.surface_add_vertex(Vector3(200, 0, i * 20))
	gm.surface_set_color(Color(0.3, 0.5, 1.0))  # +Z: the way characters face
	gm.surface_add_vertex(Vector3(0, 0.1, 0))
	gm.surface_add_vertex(Vector3(0, 0.1, 40))
	gm.surface_end()
	grid.mesh = gm
	grid.scale = Vector3(0.01, 0.01, 0.01)
	vp.add_child(grid)
	var lm := MeshInstance3D.new()
	lines = ImmediateMesh.new()
	lm.mesh = lines
	lm.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	world.add_child(lm)
	mount_marker = MeshInstance3D.new()
	var sm := SphereMesh.new()
	sm.radius = 2.0
	sm.height = 4.0
	var mm := StandardMaterial3D.new()
	mm.albedo_color = Color(1, 0.85, 0.1)
	mm.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	mm.no_depth_test = true
	sm.material = mm
	mount_marker.mesh = sm
	world.add_child(mount_marker)
	_update_camera()


func _update_camera() -> void:
	var b := Basis(Vector3.UP, cam_yaw) * Basis(Vector3.RIGHT, cam_pitch)
	cam.transform = Transform3D(b, cam_target + b * Vector3(0, 0, cam_dist))


# ---------------------------------------------------------------- skeleton

func _same(a, b) -> bool:
	# bone keys are joints (int) or custom bone names (String); == between the two is an error
	return typeof(a) == typeof(b) and a == b


func _bone_index(key) -> int:
	if key is String:
		return skel.find_bone(key)
	return joint_bone.get(int(key), -1)


func _bone_label(key) -> String:
	if key is String:
		return key
	for d in skel_data:
		if int(d["joint"]) == int(key):
			return "%s (j%03d)" % [d["name"], int(key)]
	return "j%03d" % int(key)


func _custom(name: String) -> Dictionary:
	for b in custom_bones:
		if b["name"] == name:
			return b
	return {}


func _sorted_custom() -> Array:
	var out := []
	var done := {}
	var left := custom_bones.duplicate()
	while left.size():
		var moved := false
		for b in left.duplicate():
			var p = b["parent"]
			if not (p is String) or done.has(p):
				out.append(b)
				done[b["name"]] = true
				left.erase(b)
				moved = true
		if not moved:  # parent missing: hang the rest off the chest
			for b in left:
				b["parent"] = 9
			continue
	return out


func _rebuild_skeleton() -> void:
	skel.clear_bones()
	joint_bone.clear()
	bone_keys.clear()
	global_rest.clear()
	for d in skel_data:
		var i := skel.add_bone(d["name"])
		joint_bone[int(d["joint"])] = i
		bone_keys.append(int(d["joint"]))
		var rest := _mat_xf(d["local"])
		var gr := rest
		if d["parent"] != null:
			var p: int = joint_bone[int(d["parent"])]
			skel.set_bone_parent(i, p)
			gr = global_rest[p] * rest
		skel.set_bone_rest(i, rest)
		global_rest.append(gr)
	for b in _sorted_custom():
		var p := _bone_index(b["parent"])
		if p < 0:
			continue
		var i := skel.add_bone(b["name"])
		bone_keys.append(b["name"])
		skel.set_bone_parent(i, p)
		var gr := Transform3D(Basis(), b["head"])
		var rest: Transform3D = global_rest[p].affine_inverse() * gr
		skel.set_bone_rest(i, rest)
		global_rest.append(gr)
	skel.reset_bone_poses()
	skin = Skin.new()
	for i in skel.get_bone_count():
		skin.add_named_bind(skel.get_bone_name(i), global_rest[i].affine_inverse())
	for n in stock_nodes.values():
		n.skin = skin
	for it in items:
		dirty[it] = true
	_update_pose_skin()
	if _anim_frames().size() > 0:
		_apply_frame()
	elif pose_mode:
		_apply_user_pose()


func _bone_world(i: int) -> Vector3:
	return skel.get_bone_global_pose(i).origin


# ---------------------------------------------------------------- stock reference

func _build_stock() -> void:
	for s in stock:
		if not stock_nodes.has(s):
			var mi := MeshInstance3D.new()
			skel.add_child(mi)
			mi.skeleton = NodePath("..")
			mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			stock_nodes[s] = mi
		stock_nodes[s].mesh = _stock_mesh(s, 1.0, Vector3.ZERO, stock_mat)
		stock_nodes[s].skin = skin
		stock_nodes[s].visible = ref_visible and stock_visible[s]


func _stock_mesh(s: String, k: float, off: Vector3, mat: Material, keep := Callable(), mirror := false) -> ArrayMesh:
	# the stock part as a skinned mesh (bone indices = this app's skeleton order), positions (v + off) * k.
	# mirror: x -> -x for files (modelling software is right-handed, LP2 left-handed; see Importer.load_file)
	# keep(group) picks the faces; default: everything but the hand poses not shown (Mesh tab > Stock hands)
	if not keep.is_valid():
		var hp: Array = STOCK_HAND_SHOW[stock_hand_pose] if hand_now.is_empty() else ["", hand_now[0], hand_now[1]]
		keep = func(g: int) -> bool: return g < 200 or g > 207 or g == hp[1] or g == hp[2]
	var d: Dictionary = stock[s]
	var p: Array = d["positions"]
	var verts := PackedVector3Array()
	var bones := PackedInt32Array()
	var wts := PackedFloat32Array()
	var remap := {}  # stock vertex -> mesh vertex (only the ones the kept faces use)
	var idx := PackedInt32Array()
	var tris: Array = d["triangles"]
	var groups: Array = d["groups"]
	for t in tris.size():
		if not keep.call(int(groups[t])):
			continue
		for c in ([0, 1, 2] if mirror else [0, 2, 1]):
			var i := int(tris[t][c])
			if not remap.has(i):
				remap[i] = verts.size()
				var vp := (_v3(p[i]) + off) * k
				if mirror:
					vp.x = -vp.x
				verts.append(vp)
				var ws: Array = d["weights"][i]
				for j in 4:
					if j < ws.size():
						bones.append(max(0, _bone_index(int(ws[j][0]))))
						wts.append(ws[j][1])
					else:
						bones.append(0)
						wts.append(0.0)
			idx.append(remap[i])
	if idx.is_empty():
		return ArrayMesh.new()
	var nrm := PackedVector3Array()
	nrm.resize(verts.size())
	for t in range(0, idx.size(), 3):
		var n := (verts[idx[t + 2]] - verts[idx[t]]).cross(verts[idx[t + 1]] - verts[idx[t]])
		for j in 3:
			nrm[idx[t + j]] += n
	for i in nrm.size():
		nrm[i] = nrm[i].normalized()
	var a := []
	a.resize(Mesh.ARRAY_MAX)
	a[Mesh.ARRAY_VERTEX] = verts
	a[Mesh.ARRAY_NORMAL] = nrm
	a[Mesh.ARRAY_BONES] = bones
	a[Mesh.ARRAY_WEIGHTS] = wts
	a[Mesh.ARRAY_INDEX] = idx
	var am := ArrayMesh.new()
	am.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, a)
	am.surface_set_material(0, mat)
	am.resource_name = s + "_mesh"
	return am


func _apply_stock_vis() -> void:
	for s in stock_nodes:
		stock_nodes[s].visible = ref_visible and stock_visible[s]


# ---------------------------------------------------------------- item display

func _top4(w: Dictionary) -> Array:
	var e := []
	for k in w:
		if w[k] > 0.0:
			e.append([k, w[k]])
	e.sort_custom(func(a, b): return a[1] > b[1])
	return e.slice(0, 4)


func _heat(w: float) -> Color:
	if w <= 0.0:
		return Color(0.08, 0.08, 0.3)
	return Color.from_hsv((1.0 - w) * 0.66, 0.9, 0.95)


func _build_item(it) -> void:
	if it.node == null:
		it.node = MeshInstance3D.new()
		skel.add_child(it.node)
		it.node.skeleton = NodePath("..")
	it.node.skin = _item_skin()
	it.node.visible = it.visible
	var wp: PackedVector3Array = it.world_pos()
	var wn: PackedVector3Array = it.world_nrm()
	var n: int = wp.size()
	var vb := PackedInt32Array()
	var vw := PackedFloat32Array()
	vb.resize(n * 4)
	vw.resize(n * 4)
	var heat := PackedFloat32Array()
	heat.resize(n)
	for i in n:
		var t4 := _top4(it.weights[i])
		var tot := 0.0
		for k in t4.size():
			tot += t4[k][1]
		for k in 4:
			if k < t4.size():
				vb[i * 4 + k] = max(0, _bone_index(t4[k][0]))
				vw[i * 4 + k] = t4[k][1] / tot
			else:
				vb[i * 4 + k] = 0
				vw[i * 4 + k] = 1.0 if k == 0 and t4.is_empty() else 0.0
		heat[i] = it.weights[i].get(cur_bone, 0.0)
	var buckets := [[], [], [], [], []]
	for t in it.tri_count():
		var g: int = it.tri_group[t]
		if hand_now.is_empty() or g < 200 or g > 207 or g == hand_now[0] or g == hand_now[1]:
			buckets[it.tri_part[t]].append(t)
	var order := [0, 1, 2] if it.xform.basis.determinant() < 0 else [0, 2, 1]
	var am := ArrayMesh.new()
	for s in 5:
		if buckets[s].is_empty() or part_hidden[s]:
			continue
		var V := PackedVector3Array()
		var N := PackedVector3Array()
		var U := PackedVector2Array()
		var C := PackedColorArray()
		var B := PackedInt32Array()
		var W := PackedFloat32Array()
		for t in buckets[s]:
			var sel: bool = it.sel[t] == 1
			for k in order:
				var i: int = it.tris[t * 3 + k]
				V.append(wp[i])
				N.append(wn[i])
				U.append(it.uv[i])
				var c: Color
				if view_mode == 1:
					c = _heat(heat[i])
				elif view_mode == 2:
					c = Color.WHITE
				else:
					c = PART_COLOURS[s]
					if it.tri_group[t] >= 200:
						c = c.darkened(0.3)
				if sel and view_mode != 2:
					c = c.lerp(SEL_COLOUR, 0.6)
				C.append(c)
				for k2 in 4:
					B.append(vb[i * 4 + k2])
					W.append(vw[i * 4 + k2])
		var a := []
		a.resize(Mesh.ARRAY_MAX)
		a[Mesh.ARRAY_VERTEX] = V
		a[Mesh.ARRAY_NORMAL] = N
		a[Mesh.ARRAY_TEX_UV] = U
		a[Mesh.ARRAY_COLOR] = C
		a[Mesh.ARRAY_BONES] = B
		a[Mesh.ARRAY_WEIGHTS] = W
		am.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, a)
		var mat: Material = vcol_mat
		if view_mode == 2 and s > 0:
			mat = preview_mats[SLOTS[s]]
		am.surface_set_material(am.get_surface_count() - 1, mat)
	it.node.mesh = am


func _mark_all() -> void:
	for it in items:
		dirty[it] = true


func _process(delta: float) -> void:
	for it in dirty:
		if is_instance_valid(it.node) or it.node == null:
			_build_item(it)
	if dirty.size():
		dirty.clear()
		_update_info()
	if playing and _anim_frames().size() > 0:
		var n: int = _anim_frames().size()
		frame = fmod(frame + delta * 30.0 * anim_speed, n)
		_apply_frame()
		updating = true
		ui.frame.value = frame
		updating = false
	_draw_bones()
	overlay.queue_redraw()


func _anim_frames() -> Array:
	if not anim_override.is_empty():
		return anim_override["frames"]
	return motions[motion_idx]["frames"] if motion_idx >= 0 and motion_idx < motions.size() else []


func _apply_frame() -> void:
	var frames := _anim_frames()
	if frames.is_empty():
		return
	var fi := clampi(int(frame), 0, frames.size() - 1)
	var f: Dictionary = frames[fi]
	if anim_override.has("flags"):
		_show_hands(_emote_hands(int(anim_override["flags"][min(fi, anim_override["flags"].size() - 1)])))
		if ui.has("e_strip"):
			ui.e_strip.queue_redraw()
	for k in f:
		if not k.is_valid_int():
			continue
		var j := int(k)
		var i: int = joint_bone.get(j, -1)
		if i < 0:
			continue
		var e: Dictionary = f[k]
		if e.has("r"):
			var r: Array = e["r"]
			skel.set_bone_pose_rotation(i, Quaternion(r[0], r[1], r[2], r[3]).normalized())
		if e.has("p"):
			var p := _v3(e["p"])
			var bind := skel.get_bone_rest(i).origin
			# position tracks far from the bone's own offset are IK targets the game solves at run time
			if j == 0 or p.distance_to(bind) <= max(20.0, 0.5 * bind.length()):
				skel.set_bone_pose_position(i, p)
				if j == 0:
					world.position.y = 0.0  # the motion carries the hips height


func _rest_pose() -> void:
	playing = false
	skel.reset_bone_poses()
	if pose_mode:
		_apply_user_pose()
	world.position.y = -floor_y * 0.01
	if ui.has("play"):
		ui.play.text = "Play"


func _draw_bones() -> void:
	lines.clear_surfaces()
	var mount: int = joint_bone.get(100, -1)
	if mount >= 0:
		var off = parts_cfg["back"]["weapon_offset"]
		var p := skel.get_bone_parent(mount)
		var gp := skel.get_bone_global_pose(p) if p >= 0 else Transform3D()
		mount_marker.position = gp * (skel.get_bone_pose_position(mount) + Vector3(off[0], off[1], off[2]))
		mount_marker.visible = tab == 4 or show_bones
	if not show_bones or skel.get_bone_count() == 0:
		return
	if line_mat == null:
		line_mat = StandardMaterial3D.new()
		line_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		line_mat.vertex_color_use_as_albedo = true
		line_mat.no_depth_test = true
		line_mat.render_priority = 10
	lines.surface_begin(Mesh.PRIMITIVE_LINES, line_mat)
	var sel := _bone_index(cur_bone)
	for i in skel.get_bone_count():
		var key = bone_keys[i]
		var c := Color(0.85, 0.85, 0.9)
		if key is String:
			c = Color(1, 0.3, 0.9) if _custom(key).get("chain", false) else Color(0.3, 0.95, 1)
		if i == sel:
			c = Color(1, 1, 0.2)
		var a := _bone_world(i)
		var p := skel.get_bone_parent(i)
		lines.surface_set_color(c)
		if p >= 0:
			lines.surface_add_vertex(_bone_world(p))
			lines.surface_add_vertex(a)
		var s := 1.2 if i != sel else 2.5
		for ax in [Vector3.RIGHT, Vector3.UP, Vector3.BACK]:
			lines.surface_add_vertex(a - ax * s)
			lines.surface_add_vertex(a + ax * s)
	lines.surface_end()


# ---------------------------------------------------------------- UI helpers

func _btn(text: String, cb: Callable, tip := "") -> Button:
	var b := Button.new()
	b.text = text
	b.tooltip_text = tip
	b.pressed.connect(cb)
	return b


func _spin(lo: float, hi: float, step: float, val: float, cb: Callable, open := false) -> SpinBox:
	var s := SpinBox.new()
	s.min_value = lo
	s.max_value = hi
	s.step = step
	s.value = val
	s.allow_greater = open
	s.allow_lesser = open
	s.custom_minimum_size.x = 80
	s.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	s.value_changed.connect(func(v): if not updating: cb.call(v))
	return s


func _slider(lo: float, hi: float, step: float, val: float, cb: Callable) -> HSlider:
	var s := HSlider.new()
	s.min_value = lo
	s.max_value = hi
	s.step = step
	s.value = val
	s.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	s.value_changed.connect(func(v): if not updating: cb.call(v))
	return s


func _option(names: Array, cb: Callable) -> OptionButton:
	var o := OptionButton.new()
	for n in names:
		o.add_item(str(n))
	o.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	o.item_selected.connect(func(i): if not updating: cb.call(i))
	return o


func _check(text: String, val: bool, cb: Callable, tip := "") -> CheckBox:
	var c := CheckBox.new()
	c.text = text
	c.button_pressed = val
	c.tooltip_text = tip
	c.toggled.connect(func(v): if not updating: cb.call(v))
	return c


func _row(parent: Control, label: String, ctrls: Array) -> HBoxContainer:
	var h := HBoxContainer.new()
	if label != "":
		var l := Label.new()
		l.text = label
		l.custom_minimum_size.x = 92
		h.add_child(l)
	for c in ctrls:
		h.add_child(c)
	parent.add_child(h)
	return h


func _head(parent: Control, text: String) -> void:
	var l := Label.new()
	l.text = text
	l.add_theme_color_override("font_color", Color(0.6, 0.8, 1.0))
	parent.add_child(HSeparator.new())
	parent.add_child(l)


func _note(parent: Control, text: String) -> Label:
	var l := Label.new()
	l.text = text
	l.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	l.add_theme_color_override("font_color", Color(0.65, 0.65, 0.7))
	l.add_theme_font_size_override("font_size", 12)
	parent.add_child(l)
	return l


func _xyz(parent: Control, label: String, cb: Callable, step := 0.1) -> Array:
	var s := []
	for k in 3:
		var kk := k
		s.append(_spin(-10000, 10000, step, 0, func(v): cb.call(kk, v), true))
	_row(parent, label, s)
	return s


func _page(tabs: TabContainer, title: String) -> VBoxContainer:
	var sc := ScrollContainer.new()
	sc.name = title
	sc.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	var v := VBoxContainer.new()
	v.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	sc.add_child(v)
	tabs.add_child(sc)
	return v


func _file_dialog(key: String, mode: FileDialog.FileMode, filters: Array, cb: Callable) -> void:
	var d: FileDialog = dialogs.get(key)
	if d == null:
		d = FileDialog.new()
		d.access = FileDialog.ACCESS_FILESYSTEM
		d.file_mode = mode
		d.filters = PackedStringArray(filters)
		d.size = Vector2i(900, 600)
		d.current_dir = OS.get_environment("HOME")
		add_child(d)
		dialogs[key] = d
	for c in d.file_selected.get_connections():
		d.file_selected.disconnect(c.callable)
	for c in d.dir_selected.get_connections():
		d.dir_selected.disconnect(c.callable)
	if mode == FileDialog.FILE_MODE_OPEN_DIR:
		d.dir_selected.connect(cb)
	else:
		d.file_selected.connect(cb)
	d.popup_centered()


func _message(title: String, text: String) -> void:
	var d := AcceptDialog.new()
	d.title = title
	var t := TextEdit.new()
	t.text = text
	t.editable = false
	t.custom_minimum_size = Vector2(760, 380)
	d.add_child(t)
	add_child(d)
	d.popup_centered()
	d.confirmed.connect(d.queue_free)
	d.canceled.connect(d.queue_free)


func _status(t: String) -> void:
	status.text = t
	print(t)


# ---------------------------------------------------------------- UI

func _build_ui() -> void:
	var root := HSplitContainer.new()
	root.set_anchors_preset(Control.PRESET_FULL_RECT)
	add_child(root)
	var left := VBoxContainer.new()
	left.custom_minimum_size.x = 390
	root.add_child(left)
	var bar := HBoxContainer.new()
	left.add_child(bar)
	bar.add_child(_btn("New", _new_project))
	bar.add_child(_btn("Open", func(): _file_dialog("open", FileDialog.FILE_MODE_OPEN_FILE, ["*.lp2char ; Character project"], _open_project)))
	ui.recent = MenuButton.new()
	ui.recent.text = "Recent"
	ui.recent.flat = false
	ui.recent.tooltip_text = "Projects opened or saved lately (newest first)"
	ui.recent.about_to_popup.connect(_fill_recent)
	ui.recent.get_popup().id_pressed.connect(_on_recent)
	bar.add_child(ui.recent)
	bar.add_child(_btn("Save", _save))
	bar.add_child(_btn("Save as", func(): _file_dialog("save", FileDialog.FILE_MODE_SAVE_FILE, ["*.lp2char ; Character project"], _save_project)))
	bar.add_child(_btn("Export", _export_ask, "Build the custom part set (LPC_<id>/) into a folder"))
	var tabs := TabContainer.new()
	tabs.size_flags_vertical = Control.SIZE_EXPAND_FILL
	left.add_child(tabs)
	_ui_mesh(_page(tabs, "Mesh"))
	_ui_parts(_page(tabs, "Parts"))
	_ui_weights(_page(tabs, "Weights"))
	_ui_bones(_page(tabs, "Bones"))
	_ui_character(_page(tabs, "Character"))
	_ui_emotes(_page(tabs, "Emotes"))
	tabs.tab_changed.connect(_on_tab)

	var right := VBoxContainer.new()
	right.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	root.add_child(right)
	var top := HBoxContainer.new()
	right.add_child(top)
	var l := Label.new()
	l.text = "View:"
	top.add_child(l)
	ui.view = _option(["Part colours", "Weights (selected bone)", "Material preview"], func(i):
		view_mode = i
		_mark_all())
	ui.view.size_flags_horizontal = Control.SIZE_FILL
	top.add_child(ui.view)
	top.add_child(_check("Bones", true, func(v): show_bones = v))
	ui.ref_check = _check("Reference", true, func(v):
		ref_visible = v
		_apply_stock_vis(), "Show the stock reference character (the Mesh tab picks which of its parts)")
	top.add_child(ui.ref_check)
	ui.parts_menu = MenuButton.new()
	ui.parts_menu.flat = false
	ui.parts_menu.tooltip_text = "Hide finished parts of your mesh: hidden faces can't be selected, painted or changed"
	var pm: PopupMenu = ui.parts_menu.get_popup()
	pm.hide_on_checkable_item_selection = false
	for i in 5:
		pm.add_check_item(PART_NAMES[i].trim_prefix("(").trim_suffix(")") if i else "Unassigned", i)
		pm.set_item_checked(i, true)
	pm.add_separator()
	pm.add_item("Show all", 100)
	pm.id_pressed.connect(_on_parts_menu)
	top.add_child(ui.parts_menu)
	_update_parts_menu()
	top.add_child(_check("X-ray brush", false, func(v): xray = v, "Brushes also reach faces turned away from the camera"))
	top.add_child(_btn("Front", func(): _view(0.0)))
	top.add_child(_btn("Side", func(): _view(PI / 2)))
	top.add_child(_btn("Back", func(): _view(PI)))
	var help := Label.new()
	help.text = "  RMB orbit · MMB pan · wheel zoom · LMB tool (Ctrl: remove / pick bone)"
	help.add_theme_color_override("font_color", Color(0.6, 0.6, 0.65))
	top.add_child(help)
	var holder := Control.new()
	holder.size_flags_vertical = Control.SIZE_EXPAND_FILL
	holder.clip_contents = true
	right.add_child(holder)
	_make_viewport(holder)
	overlay = Control.new()
	overlay.set_anchors_preset(Control.PRESET_FULL_RECT)
	overlay.mouse_filter = Control.MOUSE_FILTER_STOP
	overlay.focus_mode = Control.FOCUS_CLICK
	overlay.gui_input.connect(_view_input)
	overlay.draw.connect(_draw_overlay)
	holder.add_child(overlay)
	var anim := HBoxContainer.new()
	right.add_child(anim)
	var names := ["(rest pose)"]
	for m in motions:
		names.append("%s (%d f)" % [m["name"], m["frames"].size()])
	ui.motion = _option(names, func(i):
		_rest_pose()
		_set_anim({})
		motion_idx = i - 1
		frame = 0
		ui.frame.max_value = max(1, motions[motion_idx]["frames"].size() - 1) if motion_idx >= 0 else 1
		_apply_frame())
	ui.motion.size_flags_horizontal = Control.SIZE_FILL
	anim.add_child(ui.motion)
	ui.play = _btn("Play", _toggle_play)
	anim.add_child(ui.play)
	ui.frame = _slider(0, 1, 0.01, 0, func(v):
		frame = v
		_apply_frame())
	anim.add_child(ui.frame)
	var sl := Label.new()
	sl.text = "Speed"
	anim.add_child(sl)
	var sp := _spin(0.05, 4, 0.05, 1, func(v): anim_speed = v)
	sp.size_flags_horizontal = Control.SIZE_FILL
	anim.add_child(sp)
	status = Label.new()
	status.text = "Import a mesh (Mesh tab) to start. Stock skeleton and parts are shown for reference."
	right.add_child(status)


func _view(yaw: float) -> void:
	cam_yaw = yaw
	cam_pitch = -0.1
	cam_target = Vector3(0, 1.0, 0)
	cam_dist = 3.2
	_update_camera()


func _on_parts_menu(id: int) -> void:
	if id == 100:
		for i in 5:
			part_hidden[i] = false
	else:
		part_hidden[id] = not part_hidden[id]
	# hidden faces drop out of the selection, so Assign / Move etc. never touch what you can't see
	for it in items:
		for t in it.tri_count():
			if part_hidden[it.tri_part[t]]:
				it.sel[t] = 0
	_update_parts_menu()
	_mark_all()
	_update_info()


func _update_parts_menu() -> void:
	var pm: PopupMenu = ui.parts_menu.get_popup()
	var n := 0
	for i in 5:
		pm.set_item_checked(pm.get_item_index(i), not part_hidden[i])
		n += 1 if part_hidden[i] else 0
	ui.parts_menu.text = "Parts" if n == 0 else "Parts (%d hidden)" % n


func _shown(it, t: int) -> bool:
	return not part_hidden[it.tri_part[t]]


func _toggle_play() -> void:
	if not anim_override.is_empty():
		playing = not playing
		ui.play.text = "Pause" if playing else "Play"
		return
	if motions.is_empty():
		return
	if motion_idx < 0:
		ui.motion.select(1)
		motion_idx = 0
		ui.frame.max_value = max(1, motions[0]["frames"].size() - 1)
	playing = not playing
	ui.play.text = "Pause" if playing else "Play"


func _on_tab(i: int) -> void:
	tab = i
	if i != 5 and not anim_override.is_empty():
		_set_anim({})
		_rest_pose()
	if i == 2 and view_mode == 0:
		ui.view.select(1)
		view_mode = 1
		_mark_all()
	elif i == 1 and view_mode == 1:
		ui.view.select(0)
		view_mode = 0
		_mark_all()
	elif i == 4 and view_mode != 2:
		ui.view.select(2)
		view_mode = 2
		_mark_all()


# -- Mesh tab

func _ui_mesh(v: VBoxContainer) -> void:
	_row(v, "", [_btn("Import mesh…", func(): _file_dialog("import", FileDialog.FILE_MODE_OPEN_FILE,
		["*.blend, *.glb, *.gltf, *.fbx, *.obj ; Meshes"], _import), "Blender file (rig mapped to the LP2 skeleton), glTF / GLB / FBX (metres) or OBJ"),
		_check("Fit rig to LP2 pose", blend_fit, func(val): blend_fit = val,
			"Blender files: move the mesh with its rig so its joints land on LP2's (height, limb lengths, A-pose to T-pose). Off keeps the mesh's shape, but motions may distort it")])
	ui.items = ItemList.new()
	ui.items.custom_minimum_size.y = 110
	ui.items.item_selected.connect(func(i):
		cur_item = i
		_refresh_item_ui())
	v.add_child(ui.items)
	ui.item_name = LineEdit.new()
	ui.item_name.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	ui.item_name.text_submitted.connect(func(t):
		if _item():
			_item().name = t
			_refresh_items())
	_row(v, "Name", [ui.item_name])
	ui.item_vis = _check("Visible", true, func(val):
		if _item():
			_item().visible = val
			dirty[_item()] = true)
	_row(v, "", [ui.item_vis, _btn("Delete", _delete_item),
		_btn("Apply transform", _apply_xf, "Bake position / rotation / scale into the vertices")])
	_head(v, "Transform (cm, degrees)")
	ui.t_pos = _xyz(v, "Position", func(k, val): _set_xf(0, k, val), 0.5)
	ui.t_rot = _xyz(v, "Rotation", func(k, val): _set_xf(1, k, val), 1.0)
	ui.t_scl = _xyz(v, "Scale", func(k, val): _set_xf(2, k, val), 0.01)
	ui.t_uni = _spin(0.001, 1000, 0.01, 1, func(val): _set_uniform(val), true)
	_row(v, "Uniform", [ui.t_uni])
	_row(v, "", [_check("Whole model", whole_model, func(val): whole_model = val,
		"Move / turn / scale every mesh together (one model in several pieces); off: only the selected mesh")])
	_row(v, "", [_btn("Fit stock height", _fit_height, "Scale so the mesh is as tall as the stock character"),
		_btn("Stand on floor", _stand, "Centre on X/Z and put the lowest point level with the stock feet"),
		_btn("Mirror X", func(): _set_xf(2, 0, -ui.t_scl[0].value))])
	_head(v, "Stock reference")
	var h := HBoxContainer.new()
	for s in SLOTS.slice(1):
		var ss: String = s
		h.add_child(_check(s.capitalize(), true, func(val):
			stock_visible[ss] = val
			_apply_stock_vis()))
	v.add_child(h)
	_row(v, "Opacity", [_slider(0, 1, 0.01, stock_alpha, func(val):
		stock_alpha = val
		stock_mat.albedo_color.a = val)])
	var hp := []
	for e in STOCK_HAND_SHOW:
		hp.append(e[0])
	_row(v, "Stock hands", [_option(hp, func(i):
		stock_hand_pose = i
		_build_stock())])
	_row(v, "", [_btn("Export reference…", func():
		_file_dialog("export_ref", FileDialog.FILE_MODE_SAVE_FILE, ["*.glb ; glTF binary", "*.gltf ; glTF"], _export_reference)
		dialogs["export_ref"].current_file = "lp2_reference_%s.glb" % template,
		"Save the template's stock parts (one mesh per part, plus each hand pose as its own mesh) with the full LP2 skeleton as glTF, in metres, feet on the floor, for modelling against in Blender etc.")])
	_note(v, "The template's stock parts (Character tab: Femmes Fatales 2900 by default) on the game skeleton. Characters face +Z (the blue line on the floor).")


func _xf_items() -> Array:
	# the meshes the Transform fields act on: all of them (Whole model) or the selected one
	if whole_model and items.size() > 1:
		return items
	return [_item()] if _item() else []


func _apply_xf() -> void:
	for it in _xf_items():
		it.apply_transform()
		dirty[it] = true
	_refresh_item_ui()


func _item():
	return items[cur_item] if cur_item >= 0 and cur_item < items.size() else null


func _set_xf(kind: int, k: int, val: float) -> void:
	var it = _item()
	if it == null:
		return
	var p := Vector3(ui.t_pos[0].value, ui.t_pos[1].value, ui.t_pos[2].value)
	var r := Vector3(ui.t_rot[0].value, ui.t_rot[1].value, ui.t_rot[2].value)
	var s := Vector3(ui.t_scl[0].value, ui.t_scl[1].value, ui.t_scl[2].value)
	match kind:
		0: p[k] = val
		1: r[k] = val
		2: s[k] = val
	for c in 3:
		if abs(s[c]) < 0.0001:
			s[c] = 0.0001
	for t in _xf_items():
		t.xform = Transform3D(Basis.from_euler(r * (PI / 180.0)) * Basis.from_scale(s), p)
		t.invalidate()
		dirty[t] = true
	if kind == 2 and k == 0:
		_refresh_item_ui()


func _set_uniform(val: float) -> void:
	var it = _item()
	if it == null:
		return
	var s := Vector3(ui.t_scl[0].value, ui.t_scl[1].value, ui.t_scl[2].value)
	var cur: float = max(abs(s.x), max(abs(s.y), abs(s.z)))
	if cur <= 0:
		return
	updating = true
	for k in 3:
		ui.t_scl[k].value = s[k] / cur * val
	updating = false
	_set_xf(2, 1, ui.t_scl[1].value)


func _bounds(it) -> AABB:
	# one mesh, or with Whole model on, all of them
	var list: Array = _xf_items() if whole_model else [it]
	var bb = null
	for m in list:
		for p in m.world_pos():
			bb = AABB(p, Vector3()) if bb == null else bb.expand(p)
	return bb if bb != null else AABB()


func _stock_height() -> float:
	var lo := INF
	var hi := -INF
	for s in stock:
		for p in stock[s]["positions"]:
			lo = min(lo, p[1])
			hi = max(hi, p[1])
	return hi - lo if hi > lo else 180.0


func _fit_height() -> void:
	var it = _item()
	if it == null:
		return
	var bb := _bounds(it)
	if bb.size.y <= 0:
		return
	var f := _stock_height() / bb.size.y
	updating = true
	for k in 3:
		ui.t_scl[k].value *= f
	updating = false
	_set_xf(2, 1, ui.t_scl[1].value)
	_stand()


func _stand() -> void:
	var it = _item()
	if it == null:
		return
	var bb := _bounds(it)
	updating = true
	ui.t_pos[0].value -= bb.get_center().x
	ui.t_pos[1].value -= bb.position.y - floor_y
	ui.t_pos[2].value -= bb.get_center().z
	updating = false
	_set_xf(0, 0, ui.t_pos[0].value)


func _refresh_items() -> void:
	ui.items.clear()
	for it in items:
		ui.items.add_item("%s  (%d tris)%s" % [it.name, it.tri_count(), "" if it.visible else "  [hidden]"])
	if cur_item >= 0 and cur_item < items.size():
		ui.items.select(cur_item)


func _refresh_item_ui() -> void:
	var it = _item()
	updating = true
	if it:
		ui.item_name.text = it.name
		ui.item_vis.button_pressed = it.visible
		var b: Basis = it.xform.basis
		var s := b.get_scale()
		if b.determinant() < 0:
			s.x = -s.x
			b = b * Basis.from_scale(Vector3(-1, 1, 1))
		var r := b.orthonormalized().get_euler() * (180.0 / PI)
		for k in 3:
			ui.t_pos[k].value = it.xform.origin[k]
			ui.t_rot[k].value = snappedf(r[k], 0.001)
			ui.t_scl[k].value = snappedf(s[k], 0.0001)
		ui.t_uni.value = max(abs(s.x), max(abs(s.y), abs(s.z)))
	updating = false
	_update_info()


func _delete_item() -> void:
	var it = _item()
	if it == null:
		return
	if it.node:
		it.node.queue_free()
	items.erase(it)
	dirty.erase(it)
	cur_item = min(cur_item, items.size() - 1)
	_refresh_items()
	_refresh_item_ui()


func _import(path: String) -> void:
	if path.get_extension().to_lower() == "blend":
		_import_blend(path)
		return
	var rig_path := path.get_basename() + ".lp2rig.json"
	var rigged := path.get_extension().to_lower() == "obj" and FileAccess.file_exists(rig_path)  # game space: no mirror
	var got := Importer.load_file(path, not rigged)
	if got.is_empty():
		_status("Nothing imported from %s (glb, gltf, fbx or obj with triangles)" % path)
		return
	for it in got:
		items.append(it)
		dirty[it] = true
	cur_item = items.size() - got.size()
	var n := 0
	for it in got:
		n += it.tri_count()
	if rigged and got.size() == 1:
		_apply_rig(_load_json(rig_path), got[0], rig_path)
		return
	_refresh_items()
	_refresh_item_ui()
	_status("Imported %d mesh(es), %d triangles from %s. Next: fit it (Mesh), cut it into parts (Parts)." % [got.size(), n, path.get_file()])


func _apply_rig(rig, it, rig_path: String) -> void:
	# <mesh>.lp2rig.json (lp2-tools/lp1rip.py: an LP1 character): its weights, parts, materials, textures and the
	# joints to slide onto its own (Pose); Bind to stock pose then moves the mesh onto the game's joints
	if not (rig is Dictionary) or rig.get("format") != "lp2rig":
		_status("Not a rig file: %s" % rig_path)
		return
	var W: Array = rig["weights"]
	for i in it.pos.size():
		var w := {}
		var vi: int = it.obj_v[i] if i < it.obj_v.size() else i
		for e in (W[vi] if vi < W.size() else []):
			w[int(e[0])] = float(e[1])
		it.weights[i] = w
	var TP: Array = rig.get("tri_part", [])
	var TM: Array = rig.get("tri_mat", [])
	for t in it.tri_count():
		if t < TP.size():
			it.tri_part[t] = max(0, SLOTS.find(TP[t]))
		if t < TM.size():
			it.tri_mat[t] = int(TM[t])
	var rm: Dictionary = rig.get("meta", {})
	for k in ["id", "name", "faction"]:
		if rm.has(k):
			meta[k] = rm[k]
	_set_template(str(rig.get("template", "2900")))
	for s in rig.get("parts", {}):
		var pc: Dictionary = rig["parts"][s]
		parts_cfg[s]["textures"] = pc.get("textures", {})
		if pc.has("mat"):
			parts_cfg[s]["mat"] = int(pc["mat"])
		if pc.has("hand_cell"):
			parts_cfg[s]["hand_cell"] = pc["hand_cell"]
			parts_cfg[s]["keep_stock_hands"] = true
	# slide the listed joints onto the rig's places (parents first); the rest keep their place under their parent
	pose.clear()
	pose_move.clear()
	var J: Dictionary = rig.get("joints", {})
	var g := []
	for i in skel.get_bone_count():
		var l := skel.get_bone_rest(i)
		var p := skel.get_bone_parent(i)
		var key = bone_keys[i]
		if key is int and J.has(str(key)):
			var target := _v3(J[str(key)])
			var desired: Vector3 = (g[p].affine_inverse() * target) if p >= 0 else target
			var mv := desired - l.origin
			if mv.length() > 0.001:
				pose_move[key] = mv
				l.origin = desired
		g.append(g[p] * l if p >= 0 else l)
	_build_item(it)
	_refresh_items()
	_set_pose_mode(true)
	_refresh_all_ui()
	_status("%s: one mesh, %d triangles, with its rig: weights, parts, textures; %d joints slid onto its own (Bones tab). Check them, then Bind to stock pose." % [rig_path.get_file().get_basename(), it.tri_count(), pose_move.size()])


func _lp1_pipeline(obj: String, outdir: String) -> void:
	# --lp1 OBJ OUTDIR: a lp1rip.py character straight through: import with its rig, bind, save the project beside it, export
	_import(obj)
	if pose_move.is_empty():
		print("no rig file beside %s" % obj)
		get_tree().quit(1)
		return
	_pose_bind()
	_update_info()
	print(ui.info.text)
	_save_project(obj.get_basename() + ".lp2char")
	for it in items:
		_build_item(it)
	print(_export(outdir))
	get_tree().quit()


# A .blend needs Blender to read it: tools/blend_import.py runs inside it and writes meshes, weights and custom bones as JSON.
func _blender_command(paths: Array) -> Array:
	var out := []
	if OS.execute("sh", ["-c", "command -v blender"], out) == 0 and "".join(out).strip_edges() != "":
		return ["".join(out).strip_edges(), []]
	if OS.execute("flatpak", ["info", "org.blender.Blender"], out) == 0:
		var args := ["run"]
		for p in paths:  # the sandbox can't see the file, this app or the output otherwise
			args.append("--filesystem=" + p)
		args.append("org.blender.Blender")
		return ["flatpak", args]
	return []


func _import_blend(path: String) -> bool:
	path = ProjectSettings.globalize_path(path)
	var tmp := OS.get_user_data_dir().path_join("blend_import.json")
	var script := ProjectSettings.globalize_path("res://tools/blend_import.py")
	var skeleton := ProjectSettings.globalize_path("res://data/skeleton.json")
	var tools := OS.get_environment("HOME").path_join("Projects/lp2-tools")
	var cmd := _blender_command([path.get_base_dir(), script.get_base_dir().get_base_dir(), tmp.get_base_dir(), tools])
	if cmd.is_empty():
		_message("Blender needed", "Reading a .blend takes Blender: install it, or export glTF from it and import that.")
		return false
	_status("Reading %s in Blender..." % path.get_file())
	await get_tree().process_frame
	await get_tree().process_frame
	DirAccess.remove_absolute(tmp)
	var args: Array = cmd[1] + ["-b", path, "--python", script, "--", tmp, skeleton, tools]
	if not blend_fit:
		args.append("--no-fit")
	var out := []
	var code := OS.execute(cmd[0], PackedStringArray(args), out, true)
	var d = _load_json(tmp)
	if code != 0 or not (d is Dictionary) or d.get("format") != "lp2blend":
		var lines := "\n".join("".join(out).split("\n").slice(-12))
		_message("Blender import failed", lines)
		_status("Nothing imported from %s" % path.get_file())
		return false
	var names := {}
	for b in custom_bones:
		names[b["name"]] = true
	var added := 0
	for b in d["bones"]:
		if names.has(b["name"]):  # a second file on the same rig shares its bones
			continue
		var p = b["parent"]
		custom_bones.append({"name": b["name"], "parent": p if p is String else int(p), "head": _v3(b["head"]),
			"chain": b["chain"], "radius": b.get("radius", 0.0)})
		added += 1
	var n := 0
	var first := items.size()
	for md in d["meshes"]:
		var it := MeshItem.new()
		it.from_dict(md)
		items.append(it)
		dirty[it] = true
		n += it.tri_count()
	cur_item = first
	_rebuild_skeleton()
	_refresh_all_ui()
	var report := "\n\n".join(PackedStringArray(d["report"]))
	print(report)
	if DisplayServer.get_name() != "headless":
		_message("Imported " + path.get_file(), report)
	_status("Imported %d mesh(es), %d triangles, %d custom bones from %s. Next: check the parts (Parts) and weights (Weights)." % [d["meshes"].size(), n, added, path.get_file()])
	return true


# -- Parts tab

func _ui_parts(v: VBoxContainer) -> void:
	_row(v, "Tool", [_option(["Brush", "Joined (click)", "Single face"], func(i): tool = i)])
	_row(v, "Brush size", [_slider(4, 200, 1, brush_radius, func(val): brush_radius = val)])
	_note(v, "LMB selects, Ctrl+LMB deselects. Joined: every face connected to the clicked one. Single face: only the face under the cursor (drag to run over several).")
	_row(v, "Select", [_btn("All", func(): _select_all(1)), _btn("None", func(): _select_all(0)),
		_btn("Invert", func(): _select_all(-1)), _btn("Grow", _grow)])
	var sp := []
	for i in 5:
		var ii := i
		sp.append(_btn(PART_NAMES[i].trim_prefix("(").trim_suffix(")"), func(): _select_part(ii)))
	_row(v, "Select part", sp)
	_head(v, "Assign selection")
	var ap := []
	for i in range(1, 5):
		var ii := i
		ap.append(_btn(PART_NAMES[i], func(): _assign_part(ii)))
	ap.append(_btn("None", func(): _assign_part(0)))
	_row(v, "To part", ap)
	_row(v, "", [_btn("Guess parts from stock", _guess_parts, "Each face goes to the part of the nearest stock vertex (selection, or everything when nothing is selected)")])
	ui.group = _spin(0, 4095, 1, 0, func(_v): pass)
	_row(v, "Mesh group", [ui.group, _btn("Set", func(): _assign_group(int(ui.group.value)))])
	_note(v, "Group 0 is always drawn. The stock body uses other groups for pieces the game swaps; 200-207 are hand poses.")
	var hn := []
	for e in HAND_POSES:
		hn.append(e[0])
	ui.hand = _option(hn, func(_i): pass)
	_row(v, "Hand pose", [ui.hand, _btn("Set", func():
		_assign_part(1)
		_assign_group(HAND_POSES[ui.hand.selected][1]))])
	_row(v, "Hand files", [_btn("Export hands…", func():
		_file_dialog("export_hands", FileDialog.FILE_MODE_SAVE_FILE, ["*.glb ; glTF binary", "*.gltf ; glTF"], _export_hands)
		dialogs["export_hands"].current_file = "lp2_hands_%s.glb" % template,
		"Save the template's stock hand poses as RHand_<Pose> / LHand_<Pose> meshes, each with its wrist at 0,0,0 (glTF, metres)"),
		_btn("Import hands…", func(): _file_dialog("import_hands", FileDialog.FILE_MODE_OPEN_FILE,
			["*.glb, *.gltf, *.fbx, *.obj ; Meshes"], _import_hands),
			"Bring back RHand_<Pose> / LHand_<Pose> meshes (wrist at 0,0,0): each goes on its wrist as that hand pose, weighted like the stock hand")])
	_note(v, "Replacing hands: select your hand faces, set them to the pose they are modelled in. Poses you don't author keep the stock hands (Character > Body > keep stock hands). Grip and Open need both hands; the others are the right (+X) hand only.")
	ui.mat = _spin(-1, 15, 1, -1, func(_v): pass)
	_row(v, "Material", [ui.mat, _btn("Set", func(): _assign_mat(int(ui.mat.value)))])
	_note(v, "Template material index, -1 = the part's default (Character tab).")
	_head(v, "Edit")
	_row(v, "", [_btn("Split to new mesh", _split, "Move the selected faces into their own mesh"), _btn("Delete faces", _delete_faces)])
	ui.nudge = _spin(0.05, 50, 0.05, 0.5, func(_v): pass)
	_row(v, "Step (cm)", [ui.nudge])
	var nb := []
	for e in [["X-", Vector3.LEFT], ["X+", Vector3.RIGHT], ["Y-", Vector3.DOWN], ["Y+", Vector3.UP], ["Z-", Vector3.FORWARD], ["Z+", Vector3.BACK]]:
		var d: Vector3 = e[1]
		nb.append(_btn(e[0], func(): _nudge(d * ui.nudge.value)))
	_row(v, "Move", nb)
	_row(v, "", [_btn("Inflate", func(): _inflate(ui.nudge.value)), _btn("Deflate", func(): _inflate(-ui.nudge.value)),
		_btn("Flip faces", _flip_faces), _btn("Recalc normals", _recalc_normals)])
	_note(v, "Move / Inflate tweak the selected faces (or the whole mesh), e.g. to push clothing out of the stock body.")
	ui.info = _note(v, "")


func _for_items(cb: Callable) -> void:
	for it in items:
		if it.visible:
			cb.call(it)
			dirty[it] = true


func _any_selected() -> bool:
	for it in items:
		if it.visible and it.selected_count() > 0:
			return true
	return false


func _select_all(val: int) -> void:
	_for_items(func(it):
		for t in it.tri_count():
			if _shown(it, t):
				it.sel[t] = (1 - it.sel[t]) if val < 0 else val)


func _grow() -> void:
	_for_items(func(it): it.grow_selection(part_hidden))


func _select_part(p: int) -> void:
	if part_hidden[p]:
		_status("%s is hidden (View bar: Parts)" % PART_NAMES[p])
		return
	_for_items(func(it):
		for t in it.tri_count():
			if it.tri_part[t] == p:
				it.sel[t] = 1)


func _sel_tris(it) -> Array:
	# the selected triangles, or all shown ones when nothing anywhere is selected (hidden parts are left alone)
	var all := not _any_selected()
	var out := []
	for t in it.tri_count():
		if (all and _shown(it, t)) or it.sel[t]:
			out.append(t)
	return out


func _assign_part(p: int) -> void:
	if not _any_selected():
		_status("Select faces first.")
		return
	_for_items(func(it):
		for t in it.tri_count():
			if it.sel[t]:
				it.tri_part[t] = p)
	_status("Selection -> %s" % PART_NAMES[p])


func _assign_group(g: int) -> void:
	if not _any_selected():
		_status("Select faces first.")
		return
	_for_items(func(it):
		for t in it.tri_count():
			if it.sel[t]:
				it.tri_group[t] = g)
	_status("Selection -> mesh group %d" % g)


func _assign_mat(m: int) -> void:
	_for_items(func(it):
		for t in it.tri_count():
			if it.sel[t]:
				it.tri_mat[t] = m)


func _guess_parts() -> void:
	var n := [0]
	_for_items(func(it):
		var wp: PackedVector3Array = it.world_pos()
		for t in _sel_tris(it):
			var c: Vector3 = (wp[it.tris[t * 3]] + wp[it.tris[t * 3 + 1]] + wp[it.tris[t * 3 + 2]]) / 3.0
			var e := _nearest_stock("", c)
			var best: int = e / 100000 if e >= 0 else 0
			it.tri_part[t] = best
			n[0] += 1)
	_status("Guessed parts for %d faces from the nearest stock vertices (faces over %d cm from any stay unassigned)." % [n[0], int(CELL * MAX_RING)])


func _split() -> void:
	var made := []
	for it in items.duplicate():
		if it.visible and it.selected_count() > 0:
			var o = it.split_selected()
			if o:
				items.append(o)
				made.append(o)
				dirty[it] = true
				dirty[o] = true
	_refresh_items()
	_status("Split %d new mesh(es)." % made.size())


func _delete_faces() -> void:
	_for_items(func(it):
		if it.selected_count() > 0:
			it.delete_selected())
	_refresh_items()


func _nudge(d: Vector3) -> void:
	_for_items(func(it):
		var inv: Basis = it.xform.basis.inverse()
		var vs := {}
		for t in _sel_tris(it):
			for k in 3:
				vs[it.tris[t * 3 + k]] = true
		for i in vs:
			it.pos[i] += inv * d
		it.build_weld())


func _inflate(amount: float) -> void:
	_for_items(func(it):
		var sc: float = max(0.0001, it.xform.basis.get_scale().x)
		var vs := {}
		for t in _sel_tris(it):
			for k in 3:
				vs[it.tris[t * 3 + k]] = true
		for i in vs:
			it.pos[i] += it.nrm[i] * amount / sc
		it.build_weld())


func _flip_faces() -> void:
	_for_items(func(it):
		for t in _sel_tris(it):
			var b: int = it.tris[t * 3 + 1]
			it.tris[t * 3 + 1] = it.tris[t * 3 + 2]
			it.tris[t * 3 + 2] = b
			for k in 3:
				var i: int = it.tris[t * 3 + k]
				it.nrm[i] = -it.nrm[i])


func _recalc_normals() -> void:
	_for_items(func(it): it.recalc_normals())


func _update_info() -> void:
	if not ui.has("info"):
		return
	var counts := [0, 0, 0, 0, 0]
	var sel := 0
	var unweighted := 0
	var hands := {}
	for it in items:
		for t in it.tri_count():
			counts[it.tri_part[t]] += 1
			sel += it.sel[t]
			if it.tri_group[t] >= 200:
				hands[it.tri_group[t]] = true
		for i in it.pos.size():
			if it.weights[i].is_empty():
				unweighted += 1
	ui.info.text = "Selected %d faces.\nBody %d · Head %d · Back %d · Legs %d · unassigned %d\nHand poses authored: %s\nUnweighted vertices: %d" % [
		sel, counts[1], counts[2], counts[3], counts[4], counts[0], ", ".join(hands.keys()) if hands.size() else "none", unweighted]
	if ui.has("winfo"):
		ui.winfo.text = "Unweighted vertices: %d" % unweighted


# -- Weights tab

func _ui_weights(v: VBoxContainer) -> void:
	_note(v, "Pick a bone (list, or Ctrl+click a joint in the view). LMB paints its weight, Ctrl+LMB removes it.")
	ui.bone_list = ItemList.new()
	ui.bone_list.custom_minimum_size.y = 220
	ui.bone_list.item_selected.connect(func(i):
		cur_bone = ui.bone_list.get_item_metadata(i)
		_mark_all()
		_refresh_bone_ui())
	v.add_child(ui.bone_list)
	_row(v, "Mode", [_option(["Add", "Subtract", "Blend to strength"], func(i): paint_mode = i)])
	_row(v, "Strength", [_slider(0.01, 1, 0.01, paint_strength, func(val): paint_strength = val)])
	_row(v, "Brush size", [_slider(4, 200, 1, brush_radius, func(val): brush_radius = val)])
	_head(v, "Automatic (selected faces, or all)")
	_row(v, "", [_btn("Auto from bones", func(): _auto_weights(false), "Weights from the distance to each bone of the face's part (and its custom bones)"),
		_btn("Copy from stock", func(): _auto_weights(true), "Weights of the nearest stock vertex of the same part (best for anything close to the body)")])
	_row(v, "", [_btn("Smooth", _smooth_weights), _btn("Clear", _clear_weights), _btn("Bone -> 100%", _fill_bone, "Selected faces fully on the selected bone")])
	_note(v, "Faces need a part first (Parts tab): each part only has its own joints (shown in the list). Custom bones get weight from Auto from bones when they hang off one of the part's joints.")
	ui.winfo = _note(v, "")


func _refresh_bone_list() -> void:
	ui.bone_list.clear()
	var parts_of := {}
	for s in stock:
		for j in stock[s]["joints"]:
			if not parts_of.has(int(j)):
				parts_of[int(j)] = []
			parts_of[int(j)].append(s.substr(0, 2))
	for i in skel.get_bone_count():
		var key = bone_keys[i]
		var label := _bone_label(key)
		if key is int:
			label += "   [%s]" % " ".join(parts_of.get(key, []))
		else:
			label += "   [custom%s]" % (", chain" if _custom(key).get("chain", false) else "")
		var depth := 0
		var p := skel.get_bone_parent(i)
		while p >= 0:
			depth += 1
			p = skel.get_bone_parent(p)
		ui.bone_list.add_item("  ".repeat(min(depth, 8)) + label)
		ui.bone_list.set_item_metadata(ui.bone_list.item_count - 1, key)
		if _same(key, cur_bone):
			ui.bone_list.select(ui.bone_list.item_count - 1)


func _segments_for(part: int) -> Array:
	# [[key, a, b]] bone segments (rest pose, cm) auto weights may use for faces of a part
	var slot: String = SLOTS[part]
	var allowed := {}
	for ws in stock[slot]["weights"]:
		for w in ws:
			allowed[int(w[0])] = true
	for j in NO_AUTO:
		allowed.erase(j)
	var part_joints := {}
	for j in stock[slot]["joints"]:
		part_joints[int(j)] = true
	for b in _sorted_custom():
		var root = b["parent"]
		while root is String:
			root = _custom(root).get("parent", 9)
		if part_joints.has(int(root)):
			allowed[b["name"]] = true
	var out := []
	var g := _pose_globals() if pose_mode else global_rest  # the posed skeleton while posing
	for i in skel.get_bone_count():
		var key = bone_keys[i]
		if not allowed.has(key):
			continue
		var a: Vector3 = g[i].origin
		var kids := []
		for c in skel.get_bone_count():
			if skel.get_bone_parent(c) == i and not (bone_keys[c] in NO_AUTO):
				kids.append(g[c].origin)
		if kids.is_empty():
			var p := skel.get_bone_parent(i)
			var dir: Vector3 = (a - g[p].origin) * 0.5 if p >= 0 else Vector3()
			kids.append(a + dir)
		for b in kids:
			out.append([key, a, b])
	return out


func _seg_dist(p: Vector3, a: Vector3, b: Vector3) -> float:
	var ab := b - a
	var l := ab.length_squared()
	var t := 0.0 if l < 1e-6 else clampf((p - a).dot(ab) / l, 0.0, 1.0)
	return p.distance_to(a + ab * t)


func _normalise(w: Dictionary) -> void:
	var e := _top4(w)
	var tot := 0.0
	for x in e:
		tot += x[1]
	w.clear()
	if tot <= 0:
		return
	for x in e:
		if x[1] / tot >= 0.01:
			w[x[0]] = x[1] / tot
	var t2 := 0.0
	for k in w:
		t2 += w[k]
	for k in w:
		w[k] /= t2


func _auto_weights(from_stock: bool) -> void:
	_rest_pose()
	var keep := [grid, grid_pos]
	if from_stock and pose_mode and not pose.is_empty():
		_posed_grid()  # nearest stock vertex as the stock parts stand in the pose
	var segs := {}
	var done := [0, 0]
	_for_items(func(it):
		var wp: PackedVector3Array = it.world_pos()
		var vpart := {}
		for t in _sel_tris(it):
			var p: int = it.tri_part[t]
			if p == 0:
				done[1] += 1
				continue
			for k in 3:
				vpart[it.tris[t * 3 + k]] = p
		for i in vpart:
			var p: int = vpart[i]
			var w := {}
			if from_stock:
				var slot: String = SLOTS[p]
				var si := _nearest_stock(slot, wp[i])
				if si >= 0:
					for e in stock[slot]["weights"][si]:
						w[int(e[0])] = float(e[1])
			if w.is_empty():  # bone distance (also for stock copies with no stock vertex near)
				if not segs.has(p):
					segs[p] = _segments_for(p)
				for s in segs[p]:
					var d: float = max(_seg_dist(wp[i], s[1], s[2]), 0.5)
					var x := 1.0 / pow(d, 4.0)
					w[s[0]] = max(w.get(s[0], 0.0), x)
			_normalise(w)
			it.weights[i] = w
			done[0] += 1)
	grid = keep[0]
	grid_pos = keep[1]
	_status("Weighted %d vertices%s." % [done[0], (" (%d faces skipped: no part yet)" % done[1]) if done[1] else ""])


func _smooth_weights() -> void:
	_for_items(func(it):
		var nb: Dictionary = it.neighbours()
		var by_weld := {}
		for i in it.pos.size():
			if not by_weld.has(it.weld[i]):
				by_weld[it.weld[i]] = []
			by_weld[it.weld[i]].append(i)
		var targets := {}
		for t in _sel_tris(it):
			for k in 3:
				targets[it.weld[it.tris[t * 3 + k]]] = true
		var new := {}
		for wid in targets:
			var acc := {}
			var ring: Array = [wid] + nb.get(wid, {}).keys()
			for o in ring:
				var w: Dictionary = it.weights[by_weld[o][0]]
				for k in w:
					acc[k] = acc.get(k, 0.0) + w[k] * (2.0 if o == wid else 1.0)
			_normalise(acc)
			new[wid] = acc
		for wid in new:
			for i in by_weld[wid]:
				it.weights[i] = new[wid].duplicate())


func _clear_weights() -> void:
	_for_items(func(it):
		for t in _sel_tris(it):
			for k in 3:
				it.weights[it.tris[t * 3 + k]] = {})


func _fill_bone() -> void:
	if not _any_selected():
		_status("Select faces first (Parts tab).")
		return
	_for_items(func(it):
		for t in it.tri_count():
			if it.sel[t]:
				for k in 3:
					it.weights[it.tris[t * 3 + k]] = {cur_bone: 1.0})


func _paint_weight(w: Dictionary, key, value: float) -> void:
	value = clampf(value, 0.0, 1.0)
	var others := 0.0
	for k in w:
		if not _same(k, key):
			others += w[k]
	if others <= 0.0:
		if value > 0.0:
			w.clear()
			w[key] = 1.0
		return
	var keep: float = 1.0 - value
	for k in w.keys():
		if not _same(k, key):
			w[k] = w[k] / others * keep
	w[key] = value
	_normalise(w)


# -- Bones tab

func _ui_bones(v: VBoxContainer) -> void:
	_note(v, "Custom bones hang off a game joint (or another custom bone) of the part they are weighted in. Pick the parent in the Weights list or Ctrl+click it in the view, then add.")
	ui.custom_list = ItemList.new()
	ui.custom_list.custom_minimum_size.y = 120
	ui.custom_list.item_selected.connect(func(i):
		cur_bone = custom_bones[i]["name"]
		_refresh_bone_ui()
		_mark_all())
	v.add_child(ui.custom_list)
	ui.chain_n = _spin(1, 20, 1, 4, func(_v): pass)
	ui.chain_len = _spin(1, 100, 0.5, 10, func(_v): pass, true)
	_row(v, "", [_btn("Add bone", func(): _add_bones(1, false)), _btn("Delete", _delete_bone)])
	_row(v, "Chain", [ui.chain_n, Label.new(), ui.chain_len, _btn("Add chain", func(): _add_bones(int(ui.chain_n.value), true))])
	_note(v, "Add chain: that many bones in a line going down from the selected bone, the first marked as a physics chain (capes, coat tails, straps, hair).")
	_head(v, "Selected bone")
	ui.b_name = LineEdit.new()
	ui.b_name.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	ui.b_name.text_submitted.connect(_rename_bone)
	_row(v, "Name", [ui.b_name])
	ui.b_parent = _option([], _set_bone_parent)
	_row(v, "Parent", [ui.b_parent])
	ui.b_head = _xyz(v, "Head (cm)", _set_bone_head, 0.25)
	ui.b_chain = _check("Physics chain root", false, func(val): _set_bone_prop("chain", val),
		"This bone and the single line of custom bones below it swing (exported as an rChain)")
	ui.b_radius = _spin(0, 100, 0.1, 0, func(val): _set_bone_prop("radius", val))
	_row(v, "", [ui.b_chain])
	_row(v, "Radius", [ui.b_radius])
	ui.b_info = _note(v, "")
	_head(v, "Pose (fit the skeleton to the mesh)")
	_note(v, "For a mesh that isn't in the stock pose (A-pose, bent arms or knees): turn Pose on, click a joint and drag to turn it around the view direction, or type its turn. The stock parts follow: line them up with your mesh. Then weight it (Weights tab: both tools use the posed skeleton) and Bind to stock pose, which moves the mesh into the game's pose by its weights.")
	ui.pose_on = _check("Pose mode", false, _set_pose_mode, "The skeleton shows your pose; the meshes stay where they are (taken as posed)")
	_row(v, "", [ui.pose_on])
	ui.pose_rot = _xyz(v, "Turn (deg)", _set_pose_turn, 1.0)
	_note(v, "Turn: the selected joint's rotation about the world X / Y / Z axes (Euler, Y-X-Z order), children follow.")
	ui.pose_slide = _xyz(v, "Slide (cm)", _set_pose_slide, 0.25)
	_note(v, "Slide: move the joint itself (Shift+drag in the view), e.g. onto a mesh's shoulder or knee when its proportions differ; children follow. Bind then moves the mesh onto the game's joints.")
	_row(v, "", [_btn("Reset joint", func(): _pose_reset(false)), _btn("Reset all", func(): _pose_reset(true))])
	_row(v, "", [_btn("Mirror joint", func(): _pose_mirror(false), "The other side's joint (l_ / r_) gets this one's turn, mirrored"),
		_btn("Mirror -X side to +X", func(): _pose_mirror(true), "Every l_ joint's turn copied to its r_ joint, mirrored")])
	ui.pose_arms = _spin(-90, 90, 1, 45, func(_v): pass)
	_row(v, "Arms down", [ui.pose_arms, _btn("Set", _pose_arms_down, "Both upper arms turned down by this many degrees (A-pose meshes: about 35-50)")])
	_row(v, "", [_btn("Bind to stock pose", _pose_bind, "Moves the weighted mesh from your pose into the stock pose by its weights, then clears the pose")])


func _add_bones(n: int, chain: bool) -> void:
	var p = cur_bone
	var pi := _bone_index(p)
	if pi < 0:
		_status("Pick a parent bone first.")
		return
	var start: Vector3 = global_rest[pi].origin
	var step := Vector3(0, -ui.chain_len.value, -1.0 if chain else 0.0)
	var base := "chain" if chain else "bone"
	var k := 1
	for i in n:
		while _custom("%s%02d" % [base, k]) or skel.find_bone("%s%02d" % [base, k]) >= 0:
			k += 1
		var nm := "%s%02d" % [base, k]
		custom_bones.append({"name": nm, "parent": p, "head": start + step * (i + 1), "chain": chain and i == 0, "radius": 0.0})
		p = nm
	cur_bone = p
	_rebuild_skeleton()
	_refresh_all_ui()
	_status("Added %d bone(s). Move them with Head, weight them in Weights." % n)


func _delete_bone() -> void:
	if not (cur_bone is String):
		_status("Only custom bones can be deleted.")
		return
	var b := _custom(cur_bone)
	var parent = b["parent"]
	for o in custom_bones:
		if _same(o["parent"], cur_bone):
			o["parent"] = parent
	custom_bones.erase(b)
	for it in items:
		for w in it.weights:
			if w.has(cur_bone):
				var x: float = w[cur_bone]
				w.erase(cur_bone)
				w[parent] = w.get(parent, 0.0) + x
	cur_bone = parent
	_rebuild_skeleton()
	_refresh_all_ui()


func _rename_bone(t: String) -> void:
	t = t.strip_edges()
	if not (cur_bone is String) or t == "" or _same(t, cur_bone):
		return
	if _custom(t) or skel.find_bone(t) >= 0 or t.is_valid_int():
		_status("Name %s is taken." % t)
		return
	var old: String = cur_bone
	_custom(old)["name"] = t
	for o in custom_bones:
		if _same(o["parent"], old):
			o["parent"] = t
	for it in items:
		for w in it.weights:
			if w.has(old):
				w[t] = w[old]
				w.erase(old)
	cur_bone = t
	_rebuild_skeleton()
	_refresh_all_ui()


func _set_bone_parent(i: int) -> void:
	if not (cur_bone is String):
		return
	var key = ui.b_parent.get_item_metadata(i)
	var x = key
	while x is String:  # no loops
		if _same(x, cur_bone):
			_status("A bone can't hang off its own child.")
			_refresh_bone_ui()
			return
		x = _custom(x).get("parent", 9)
	_custom(cur_bone)["parent"] = key
	_rebuild_skeleton()
	_refresh_all_ui()


func _set_bone_head(k: int, val: float) -> void:
	if not (cur_bone is String):
		return
	var b := _custom(cur_bone)
	var h: Vector3 = b["head"]
	h[k] = val
	b["head"] = h
	_rebuild_skeleton()


func _set_bone_prop(key: String, val) -> void:
	if cur_bone is String:
		_custom(cur_bone)[key] = val
		_refresh_custom_list()


func _refresh_custom_list() -> void:
	ui.custom_list.clear()
	for b in custom_bones:
		ui.custom_list.add_item("%s  <- %s%s" % [b["name"], _bone_label(b["parent"]), "  [chain]" if b["chain"] else ""])
		if _same(b["name"], cur_bone):
			ui.custom_list.select(ui.custom_list.item_count - 1)


func _refresh_bone_ui() -> void:
	updating = true
	var custom: bool = cur_bone is String
	for c in [ui.b_name, ui.b_parent, ui.b_chain, ui.b_radius] + ui.b_head:
		if c is LineEdit:
			c.editable = custom
		else:
			c.set("disabled", not custom)
			c.set("editable", custom)
	ui.b_parent.clear()
	if custom:
		var b := _custom(cur_bone)
		ui.b_name.text = b["name"]
		for i in skel.get_bone_count():
			var key = bone_keys[i]
			if _same(key, cur_bone):
				continue
			ui.b_parent.add_item(_bone_label(key))
			ui.b_parent.set_item_metadata(ui.b_parent.item_count - 1, key)
			if _same(key, b["parent"]):
				ui.b_parent.select(ui.b_parent.item_count - 1)
		for k in 3:
			ui.b_head[k].value = b["head"][k]
		ui.b_chain.button_pressed = b["chain"]
		ui.b_radius.value = b.get("radius", 0.0)
		ui.b_info.text = ""
	else:
		ui.b_name.text = _bone_label(cur_bone)
		var i := _bone_index(cur_bone)
		if i >= 0:
			for k in 3:
				ui.b_head[k].value = snappedf(global_rest[i].origin[k], 0.01)
		ui.b_info.text = "Game joint: fixed. Select it and Add bone / Add chain to hang custom bones off it."
	if ui.has("pose_rot"):
		var e := _pose_turn(cur_bone).get_euler()
		var mv: Vector3 = pose_move.get(cur_bone, Vector3())
		for k in 3:
			ui.pose_rot[k].value = snappedf(rad_to_deg(e[k]), 0.1)
			ui.pose_rot[k].editable = pose_mode
			ui.pose_slide[k].value = snappedf(mv[k], 0.01)
			ui.pose_slide[k].editable = pose_mode
		ui.pose_on.button_pressed = pose_mode
	updating = false
	if ui.has("bone_list"):
		for i in ui.bone_list.item_count:
			if _same(ui.bone_list.get_item_metadata(i), cur_bone):
				ui.bone_list.select(i)
				ui.bone_list.ensure_current_is_visible()


# -- Character tab

var cur_part := "body"


func _ui_character(v: VBoxContainer) -> void:
	ui.c_id = LineEdit.new()
	ui.c_id.placeholder_text = "letters / digits, e.g. scav01"
	ui.c_id.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	ui.c_id.text_changed.connect(func(t): meta["id"] = t)
	_row(v, "Set id", [ui.c_id])
	ui.c_name = LineEdit.new()
	ui.c_name.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	ui.c_name.text_changed.connect(func(t):
		meta["name"] = t
		_name_count())
	_row(v, "Name", [ui.c_name])
	ui.c_name_n = _note(v, "")
	ui.c_fac = _option(FACTION_NAMES, func(i): meta["faction"] = FACTIONS[i])
	_row(v, "Faction", [ui.c_fac])
	ui.c_tpl = _option([], func(i):
		if not updating:
			_set_template(ui.c_tpl.get_item_metadata(i)))
	_row(v, "Template", [ui.c_tpl])
	_note(v, "The stock parts the set is built on: their materials, hands and hand poses, and the reference shown in the view. All share one skeleton.")
	ui.c_desc = TextEdit.new()
	ui.c_desc.custom_minimum_size.y = 60
	ui.c_desc.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	ui.c_desc.text_changed.connect(func(): meta["description"] = ui.c_desc.text)
	_row(v, "Description", [ui.c_desc])
	ui.c_col = LineEdit.new()
	ui.c_col.placeholder_text = "auto (A + letters with a colour map)"
	ui.c_col.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	ui.c_col.text_changed.connect(func(t): meta["colours"] = t.to_upper())
	_row(v, "Colours", [ui.c_col])
	_note(v, "Colours: the colour variants (A-D) players can pick in the menu.")
	_head(v, "Part")
	ui.c_part = _option(["Body", "Head", "Back", "Legs"], func(i):
		cur_part = SLOTS[i + 1]
		_refresh_part_ui())
	_row(v, "Editing", [ui.c_part])
	ui.p_mat = _spin(0, 15, 1, 0, func(val): parts_cfg[cur_part]["mat"] = int(val))
	_row(v, "Default mat", [ui.p_mat])
	ui.p_fx = _check("Keep template lamps / effects", false, func(val): parts_cfg[cur_part]["effects"] = "template" if val else "none")
	_row(v, "", [ui.p_fx])
	ui.p_lore = _option(["Not lore (0)", "Lore-adjacent (1)", "Lore-accurate (2)"], func(i): parts_cfg[cur_part]["lore"] = i)
	_row(v, "Lore", [ui.p_lore])
	ui.p_hands = _check("Keep stock hands for poses not authored", true, func(val): parts_cfg["body"]["keep_stock_hands"] = val)
	_row(v, "", [ui.p_hands])
	ui.p_wo_row = VBoxContainer.new()
	v.add_child(ui.p_wo_row)
	ui.p_wo = _xyz(ui.p_wo_row, "Weapon offset", func(k, val): parts_cfg["back"]["weapon_offset"][k] = val, 0.25)
	_note(ui.p_wo_row, "Moves the back weapon mount (joint 100, yellow dot) in cm, e.g. to clear a bulky pack.")
	_head(v, "Specular")
	ui.p_sp_on = _check("Override power", false, func(val): _spec("spec_power", val, ui.p_sp.value))
	ui.p_sp = _spin(1, 2000, 0.5, 30, func(val): _spec("spec_power", ui.p_sp_on.button_pressed, val), true)
	_row(v, "", [ui.p_sp_on, ui.p_sp])
	ui.p_sc_on = _check("Override strength", false, func(val): _spec("spec_colour", val, ui.p_sc.value))
	ui.p_sc = _spin(0, 4, 0.01, 0.5, func(val): _spec("spec_colour", ui.p_sc_on.button_pressed, val), true)
	_row(v, "", [ui.p_sc_on, ui.p_sc])
	_note(v, "Power = highlight size (higher: smaller, sharper, glossier). Strength = spec_colour (brightness). They go into the part's lit materials; without an override the template's values stay (preview uses 30 / 0.5).")
	ui.p_mm = _option(["MM red", "MM green", "MM blue", "MM alpha"], func(i):
		parts_cfg[cur_part]["mm_channel"] = i
		_update_preview(cur_part))
	_row(v, "Mask channel", [ui.p_mm])
	ui.p_show = _option(["Lit", "Specular mask", "Specular only"], func(i):
		for s in preview_mats:
			preview_mats[s].set_shader_parameter("show", i))
	_row(v, "Preview", [ui.p_show])
	ui.p_flip = _check("Normal map: flip green (DirectX)", false, func(val):
		parts_cfg[cur_part]["flip_green"] = val
		_update_preview(cur_part))
	_row(v, "", [ui.p_flip])
	_note(v, "Which MM channel drives the highlight in game is still being worked out: flip through them against a stock part's MM to compare.")
	_head(v, "Textures")
	ui.p_letter = _option(["A", "B", "C", "D"], func(i):
		parts_cfg[cur_part]["preview_letter"] = "ABCD"[i]
		_update_preview(cur_part))
	_row(v, "Preview colour", [ui.p_letter])
	ui.p_tex = {}
	for role in TEX_ROLES:
		var r: String = role
		var e := LineEdit.new()
		e.editable = false
		e.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		e.placeholder_text = "template"
		ui.p_tex[r] = e
		_row(v, r, [e, _btn("…", func(): _file_dialog("tex", FileDialog.FILE_MODE_OPEN_FILE,
			["*.png, *.jpg, *.jpeg, *.tga, *.webp, *.bmp, *.dds ; Images"], func(p): _set_tex(r, p))),
			_btn("x", func(): _set_tex(r, ""))])
	_note(v, "BM_A-D: colour maps for the menu's colour variants. NM: normal map. MM: shininess mask. Sizes are rounded up to powers of two on export. Empty = the template's own texture.")
	_head(v, "Export")
	_row(v, "", [_btn("Export set…", _export_ask)])


func _name_count() -> void:
	var n: int = meta["name"].to_utf8_buffer().size()
	ui.c_name_n.text = "%d / %d bytes%s" % [n, NAME_MAX_BYTES, "  TOO LONG" if n > NAME_MAX_BYTES else ""]


func _spec(key: String, on: bool, val: float) -> void:
	parts_cfg[cur_part][key] = val if on else null
	_update_preview(cur_part)


func _set_tex(role: String, path: String) -> void:
	if path == "":
		parts_cfg[cur_part]["textures"].erase(role)
	else:
		parts_cfg[cur_part]["textures"][role] = path
	_refresh_part_ui()
	_update_preview(cur_part)


func _load_tex(path: String) -> Texture2D:
	if path == "" or not FileAccess.file_exists(path):
		return null
	var img := Image.new()
	var err := ERR_FILE_UNRECOGNIZED
	if path.get_extension().to_lower() == "dds" and img.has_method("load_dds_from_buffer"):
		err = img.call("load_dds_from_buffer", FileAccess.get_file_as_bytes(path))
	else:
		err = img.load(path)
	if err != OK:
		return null
	if img.is_compressed():
		img.decompress()
	img.generate_mipmaps()
	return ImageTexture.create_from_image(img)


func _update_preview(slot: String) -> void:
	var c: Dictionary = parts_cfg[slot]
	var m: ShaderMaterial = preview_mats[slot]
	var tex: Dictionary = c["textures"]
	var bm = _load_tex(tex.get("BM_" + c["preview_letter"], tex.get("BM_A", "")))
	var nm = _load_tex(tex.get("NM", ""))
	var mm = _load_tex(tex.get("MM", ""))
	m.set_shader_parameter("bm", bm)
	m.set_shader_parameter("nm", nm)
	m.set_shader_parameter("use_nm", nm != null)
	m.set_shader_parameter("mm", mm)
	m.set_shader_parameter("use_mm", mm != null)
	m.set_shader_parameter("mm_channel", c["mm_channel"])
	m.set_shader_parameter("flip_green", c["flip_green"])
	m.set_shader_parameter("spec_power", c["spec_power"] if c["spec_power"] != null else 30.0)
	m.set_shader_parameter("spec_colour", c["spec_colour"] if c["spec_colour"] != null else 0.5)


func _refresh_part_ui() -> void:
	updating = true
	var c: Dictionary = parts_cfg[cur_part]
	var nm: int = stock.get(cur_part, {}).get("nmats", 16)
	ui.p_mat.max_value = nm - 1
	ui.p_mat.value = c["mat"]
	ui.p_fx.button_pressed = c["effects"] == "template"
	ui.p_lore.selected = int(c.get("lore", 0))
	ui.p_hands.visible = cur_part == "body"
	ui.p_hands.button_pressed = parts_cfg["body"]["keep_stock_hands"]
	ui.p_wo_row.visible = cur_part == "back"
	for k in 3:
		ui.p_wo[k].value = parts_cfg["back"]["weapon_offset"][k]
	ui.p_sp_on.button_pressed = c["spec_power"] != null
	ui.p_sp.value = c["spec_power"] if c["spec_power"] != null else 30.0
	ui.p_sc_on.button_pressed = c["spec_colour"] != null
	ui.p_sc.value = c["spec_colour"] if c["spec_colour"] != null else 0.5
	ui.p_mm.select(c["mm_channel"])
	ui.p_flip.button_pressed = c["flip_green"]
	ui.p_letter.select("ABCD".find(c["preview_letter"]))
	for r in TEX_ROLES:
		ui.p_tex[r].text = c["textures"].get(r, "")
	updating = false


func _refresh_meta_ui() -> void:
	updating = true
	ui.c_id.text = meta["id"]
	ui.c_name.text = meta["name"]
	ui.c_fac.select(max(0, FACTIONS.find(meta["faction"])))
	ui.c_tpl.clear()
	for t in _templates():
		ui.c_tpl.add_item(t[1])
		ui.c_tpl.set_item_metadata(ui.c_tpl.item_count - 1, t[0])
		if t[0] == template:
			ui.c_tpl.select(ui.c_tpl.item_count - 1)
	ui.c_desc.text = meta["description"]
	ui.c_col.text = meta["colours"]
	updating = false
	_name_count()


func _refresh_all_ui() -> void:
	_refresh_items()
	_refresh_item_ui()
	_refresh_bone_list()
	_refresh_custom_list()
	_refresh_bone_ui()
	_refresh_meta_ui()
	_refresh_part_ui()
	for s in preview_mats:
		_update_preview(s)
	_update_info()


# ---------------------------------------------------------------- viewport input

func _ray(p: Vector2) -> Array:
	return [world.to_local(cam.project_ray_origin(p)), cam.project_ray_normal(p)]


func _pick_tri(p: Vector2) -> Array:
	var r := _ray(p)
	var o: Vector3 = r[0]
	var d: Vector3 = r[1]
	var best := [null, -1]
	var bt := INF
	for it in items:
		if not it.visible:
			continue
		var wp: PackedVector3Array = it.world_pos()
		for t in it.tri_count():
			if not _shown(it, t):
				continue
			var a := wp[it.tris[t * 3]]
			var e1 := wp[it.tris[t * 3 + 1]] - a
			var e2 := wp[it.tris[t * 3 + 2]] - a
			var pv := d.cross(e2)
			var det := e1.dot(pv)
			if abs(det) < 1e-9:
				continue
			var inv := 1.0 / det
			var tv := o - a
			var u := tv.dot(pv) * inv
			if u < 0.0 or u > 1.0:
				continue
			var qv := tv.cross(e1)
			var vv := d.dot(qv) * inv
			if vv < 0.0 or u + vv > 1.0:
				continue
			var dist := e2.dot(qv) * inv
			if dist > 0.0 and dist < bt:
				bt = dist
				best = [it, t]
	return best


func _on_screen(c: Vector3) -> Variant:
	var w := world.to_global(c)
	if cam.is_position_behind(w):
		return null
	return cam.unproject_position(w)


func _brush_select(p: Vector2, val: int) -> void:
	var eye := world.to_local(cam.global_position)
	for it in items:
		if not it.visible:
			continue
		var wp: PackedVector3Array = it.world_pos()
		var fs := -1.0 if it.xform.basis.determinant() < 0 else 1.0
		var changed := false
		for t in it.tri_count():
			if it.sel[t] == val or not _shown(it, t):
				continue
			var a := wp[it.tris[t * 3]]
			var b := wp[it.tris[t * 3 + 1]]
			var c := wp[it.tris[t * 3 + 2]]
			var m := (a + b + c) / 3.0
			var sp = _on_screen(m)
			if sp == null or sp.distance_to(p) > brush_radius:
				continue
			if not xray and (b - a).cross(c - a).dot(m - eye) * fs > 0.0:
				continue
			it.sel[t] = val
			changed = true
		if changed:
			dirty[it] = true


func _brush_paint(p: Vector2, remove: bool) -> void:
	var eye := world.to_local(cam.global_position)
	for it in items:
		if not it.visible:
			continue
		var wp: PackedVector3Array = it.world_pos()
		var wn: PackedVector3Array = it.world_nrm()
		var shown := PackedByteArray()  # vertices on at least one shown face
		shown.resize(wp.size())
		for t in it.tri_count():
			if _shown(it, t):
				for k in 3:
					shown[it.tris[t * 3 + k]] = 1
		var changed := false
		for i in wp.size():
			if not shown[i]:
				continue
			var sp = _on_screen(wp[i])
			if sp == null:
				continue
			var d: float = sp.distance_to(p)
			if d > brush_radius:
				continue
			if not xray and wn[i].dot(wp[i] - eye) > 0.0:
				continue
			var f := 1.0 - d / brush_radius
			var w: Dictionary = it.weights[i]
			var cur: float = w.get(cur_bone, 0.0)
			var nv: float
			if remove or paint_mode == 1:
				nv = cur - paint_strength * f * 0.5
			elif paint_mode == 0:
				nv = cur + paint_strength * f * 0.5
			else:
				nv = lerpf(cur, paint_strength, f * 0.5)
			_paint_weight(w, cur_bone, nv)
			changed = true
		if changed:
			dirty[it] = true


func _pick_joint(p: Vector2) -> bool:
	var best := -1
	var bd := 14.0
	for i in skel.get_bone_count():
		var sp = _on_screen(_bone_world(i))
		if sp != null and sp.distance_to(p) < bd:
			bd = sp.distance_to(p)
			best = i
	if best < 0:
		return false
	cur_bone = bone_keys[best]
	_refresh_bone_list()
	_refresh_custom_list()
	_refresh_bone_ui()
	_mark_all()
	_status("Bone: %s" % _bone_label(cur_bone))
	return true


func _tool_at(p: Vector2, first: bool, ctrl: bool) -> void:
	if tab == 1:
		if first:
			_rest_pose()
		if tool == 0:
			_brush_select(p, 0 if ctrl else 1)
		elif tool == 2:
			var h := _pick_tri(p)
			if h[0] != null and h[0].set_tri_selected(h[1], 0 if ctrl else 1):
				dirty[h[0]] = true
		elif first:
			var h := _pick_tri(p)
			if h[0] != null:
				h[0].select_island(h[1], 0 if ctrl else 1, part_hidden)
				dirty[h[0]] = true
	elif tab == 2:
		if first and ctrl:
			_pick_joint(p)
			dragging = 0
			return
		if first:
			_rest_pose()
		_brush_paint(p, ctrl)
	elif tab == 3 and pose_mode:
		if first:
			_pick_joint(p)
			pose_drag = p
		elif Input.is_key_pressed(KEY_SHIFT):
			_pose_slide_to(p)
		else:
			_pose_drag_to(p)
	elif tab == 3 and first:
		_pick_joint(p)


func _view_input(e: InputEvent) -> void:
	if e is InputEventMouseButton:
		mouse_pos = e.position
		if e.pressed:
			overlay.grab_focus()
		match e.button_index:
			MOUSE_BUTTON_WHEEL_UP:
				if e.pressed:
					cam_dist = max(0.2, cam_dist * 0.9)
					_update_camera()
			MOUSE_BUTTON_WHEEL_DOWN:
				if e.pressed:
					cam_dist = min(50.0, cam_dist * 1.1)
					_update_camera()
			MOUSE_BUTTON_RIGHT:
				dragging = 1 if e.pressed else 0
			MOUSE_BUTTON_MIDDLE:
				dragging = (1 if e.alt_pressed else 2) if e.pressed else 0
			MOUSE_BUTTON_LEFT:
				if e.pressed:
					if e.alt_pressed:
						dragging = 1
					else:
						dragging = 3
						_tool_at(e.position, true, e.ctrl_pressed)
				else:
					dragging = 0
	elif e is InputEventMouseMotion:
		mouse_pos = e.position
		if dragging == 1:
			cam_yaw -= e.relative.x * 0.008
			cam_pitch = clampf(cam_pitch - e.relative.y * 0.008, -1.5, 1.5)
			_update_camera()
		elif dragging == 2:
			var s := cam_dist * 0.0015
			cam_target += cam.global_transform.basis * Vector3(-e.relative.x * s, e.relative.y * s, 0)
			_update_camera()
		elif dragging == 3:
			_tool_at(e.position, false, e.ctrl_pressed)


func _draw_overlay() -> void:
	if (tab == 1 and tool == 0) or tab == 2:
		overlay.draw_arc(mouse_pos, brush_radius, 0, TAU, 48, Color(1, 1, 1, 0.6), 1.0)


func _unhandled_input(e: InputEvent) -> void:
	if e is InputEventKey and e.pressed and not e.echo:
		if e.ctrl_pressed and e.keycode == KEY_S:
			_save()
		elif e.keycode == KEY_SPACE and overlay.has_focus():
			_toggle_play()


# ---------------------------------------------------------------- files

func _new_project() -> void:
	for it in items:
		if it.node:
			it.node.queue_free()
	items.clear()
	custom_bones.clear()
	pose.clear()
	pose_move.clear()
	pose_mode = false
	cur_item = -1
	cur_bone = 9
	project_path = ""
	meta = {"id": "", "name": "", "faction": "ALL", "description": "", "colours": "", "uid": "", "uid_for": "", "version": 0}
	_ready_parts()
	_rebuild_skeleton()
	_refresh_all_ui()


func _ready_parts() -> void:
	for s in SLOTS.slice(1):
		parts_cfg[s] = {"mat": 0, "effects": "none", "spec_power": null, "spec_colour": null, "mm_channel": 0,
			"flip_green": false, "textures": {}, "keep_stock_hands": true, "weapon_offset": [0.0, 0.0, 0.0], "preview_letter": "A", "lore": 0}


func _bones_out() -> Array:
	var out := []
	for b in custom_bones:
		out.append({"name": b["name"], "parent": b["parent"], "head": [b["head"].x, b["head"].y, b["head"].z],
			"chain": b["chain"], "radius": b.get("radius", 0.0)})
	return out


func _save() -> void:
	if project_path == "":
		_file_dialog("save", FileDialog.FILE_MODE_SAVE_FILE, ["*.lp2char ; Character project"], _save_project)
	else:
		_save_project(project_path)


func _save_project(path: String) -> void:
	if not path.ends_with(".lp2char"):
		path += ".lp2char"
	var m := []
	for it in items:
		m.append(it.to_dict())
	var po := []
	for k in pose:
		var q: Quaternion = pose[k]
		po.append([k, q.x, q.y, q.z, q.w])
	var pm := []
	for k in pose_move:
		var mv: Vector3 = pose_move[k]
		pm.append([k, mv.x, mv.y, mv.z])
	var d := {"format": "lp2char", "version": 1, "meta": meta, "parts": parts_cfg, "bones": _bones_out(), "meshes": m,
		"export_dir": export_dir, "pose": po, "pose_move": pm, "pose_mode": pose_mode, "template": template}
	var f := FileAccess.open(path, FileAccess.WRITE)
	if f == null:
		_status("Can't write %s" % path)
		return
	f.store_string(JSON.stringify(d))
	project_path = path
	_remember(path)
	_status("Saved %s" % path)


func _open_project(path: String) -> void:
	var d = _load_json(path)
	if not (d is Dictionary) or d.get("format") != "lp2char":
		_status("Not a character project: %s" % path)
		return
	_new_project()
	project_path = path
	for k in d["meta"]:
		meta[k] = d["meta"][k]
	for s in d["parts"]:
		for k in d["parts"][s]:
			var val = d["parts"][s][k]
			if k == "mat" or k == "mm_channel":
				val = int(val)
			parts_cfg[s][k] = val
	custom_bones = []
	for b in d["bones"]:
		var p = b["parent"]
		custom_bones.append({"name": b["name"], "parent": p if p is String else int(p), "head": _v3(b["head"]),
			"chain": b["chain"], "radius": b.get("radius", 0.0)})
	for md in d["meshes"]:
		var it := MeshItem.new()
		it.from_dict(md)
		items.append(it)
	export_dir = d.get("export_dir", "")
	for e in d.get("pose", []):
		pose[e[0] if e[0] is String else int(e[0])] = Quaternion(e[1], e[2], e[3], e[4]).normalized()
	for e in d.get("pose_move", []):
		pose_move[e[0] if e[0] is String else int(e[0])] = Vector3(e[1], e[2], e[3])
	_set_template(str(d.get("template", "2900")))
	pose_mode = d.get("pose_mode", false)
	cur_item = 0 if items.size() else -1
	_rebuild_skeleton()
	_refresh_all_ui()
	_remember(path)
	_status("Opened %s" % path)


func _remember(path: String) -> void:
	path = ProjectSettings.globalize_path(path)
	if path.begins_with(OS.get_user_data_dir()):  # the headless checks' own projects
		return
	var list: Array = cfg.get_value("recent", "list", [])
	list.erase(path)
	list.push_front(path)
	cfg.set_value("recent", "list", list.slice(0, RECENT_MAX))
	cfg.save(SETTINGS)


func _fill_recent() -> void:
	var pop: PopupMenu = ui.recent.get_popup()
	pop.clear()
	var list: Array = cfg.get_value("recent", "list", [])
	for i in list.size():
		var p: String = list[i]
		var here := FileAccess.file_exists(p)
		pop.add_item("%s%s   (%s)" % [p.get_file().get_basename(), "" if here else "  [missing]", p.get_base_dir()], i)
		pop.set_item_disabled(pop.item_count - 1, not here)
		pop.set_item_tooltip(pop.item_count - 1, p)
	if list.is_empty():
		pop.add_item("(nothing yet)", -1)
		pop.set_item_disabled(pop.item_count - 1, true)
	else:
		pop.add_separator()
		pop.add_item("Clear list", 1000)


func _on_recent(id: int) -> void:
	if id == 1000:
		cfg.set_value("recent", "list", [])
		cfg.save(SETTINGS)
		return
	var list: Array = cfg.get_value("recent", "list", [])
	if id >= 0 and id < list.size():
		_open_project(list[id])


func _export_reference(path: String) -> bool:
	# the template's stock parts, one skinned mesh per part, on the stock skeleton: glTF in metres, feet at y = 0,
	# mirrored into right-handed space so it looks right in modelling software (l_hand is the character's left there too)
	if not (path.ends_with(".glb") or path.ends_with(".gltf")):
		path += ".glb"
	var off := Vector3(0, -floor_y, 0)
	var root := Node3D.new()
	root.name = "LP2_reference_%s" % template
	var sk := Skeleton3D.new()
	sk.name = "LP2_skeleton"
	root.add_child(sk)
	var gr := []
	var mb := Basis.from_scale(Vector3(-1, 1, 1))
	for d in skel_data:  # same order as the app's skeleton, so _bone_index works for the weights
		var i := sk.add_bone(d["name"])
		var rest := _mat_xf(d["local"])
		rest.origin *= 0.01
		rest = Transform3D(mb * rest.basis * mb, mb * rest.origin)
		var g := rest
		if d["parent"] != null:
			var pi: int = joint_bone[int(d["parent"])]
			sk.set_bone_parent(i, pi)
			g = gr[pi] * rest
		else:
			rest.origin += off * 0.01
			g = rest
		sk.set_bone_rest(i, rest)
		gr.append(g)
	sk.reset_bone_poses()
	var sn := Skin.new()
	for i in sk.get_bone_count():
		sn.add_named_bind(sk.get_bone_name(i), gr[i].affine_inverse())
	# one mesh per part (the body without its hands), then each stock hand pose as its own mesh, named after
	# the pose, the character's side (-X = left: LP2 is left-handed) and its mesh group
	var parts := []
	for s in SLOTS.slice(1):
		if stock.has(s):
			parts.append(["ref_" + s, s, s, func(g: int) -> bool: return g < 200 or g > 207])  # bare "head" clashes with the head bone
	if stock.has("body"):
		for e in HAND_POSES:
			var g: int = e[1]
			var pose_name: String = e[0].get_slice(",", 0).to_lower()
			var side := "L" if e[0].contains("-X") else "R"
			parts.append(["ref_hand_%s_%s_%d" % [pose_name, side, g], "body", "hand", func(gg: int) -> bool: return gg == g])
	for e in parts:
		var mat := StandardMaterial3D.new()
		mat.resource_name = "mat_" + e[2]
		mat.albedo_color = PART_COLOURS[SLOTS.find(e[1])].lerp(Color(0.75, 0.75, 0.78), 0.5 if e[2] != "hand" else 0.75)
		var am := _stock_mesh(e[1], 0.01, off, mat, e[3], true)
		if am.get_surface_count() == 0 or am.surface_get_array_len(0) == 0:
			continue
		am.resource_name = e[0].trim_prefix("ref_") + "_mesh"
		var mi := MeshInstance3D.new()
		mi.name = e[0]
		sk.add_child(mi)
		mi.mesh = am
		mi.skeleton = NodePath("..")
		mi.skin = sn
	var doc := GLTFDocument.new()
	var st := GLTFState.new()
	var err := doc.append_from_scene(root, st)
	if err == OK:
		err = doc.write_to_filesystem(st, path)
	root.free()
	if err == OK:
		_status("Reference (%s, %d bones, parts + %d hand poses) saved to %s" % [template, gr.size(), HAND_POSES.size(), path])
	else:
		_status("Couldn't write %s (error %d)" % [path, err])
	return err == OK


func _hand_poses() -> Array:
	# [file name, mesh group, wrist joint] per stock hand pose: LHand_Grip ... (-X = the character's left)
	var out := []
	for e in HAND_POSES:
		var left: bool = e[0].contains("-X")
		out.append(["%sHand_%s" % ["L" if left else "R", e[0].get_slice(",", 0)], e[1], 15 if left else 19])
	return out


func _export_hands(path: String) -> bool:
	if not (path.ends_with(".glb") or path.ends_with(".gltf")):
		path += ".glb"
	if not stock.has("body"):
		_status("No stock body loaded")
		return false
	var root := Node3D.new()
	root.name = "LP2_hands_%s" % template
	var mat := StandardMaterial3D.new()
	mat.resource_name = "mat_hand"
	mat.albedo_color = Color(0.8, 0.7, 0.65)
	var n := 0
	for e in _hand_poses():
		var g: int = e[1]
		var wrist: Vector3 = global_rest[_bone_index(e[2])].origin
		var am := _stock_mesh("body", 0.01, -wrist, mat, func(gg: int) -> bool: return gg == g, true)
		if am.get_surface_count() == 0:
			continue
		# a plain mesh: drop the skin data
		var a := am.surface_get_arrays(0)
		a[Mesh.ARRAY_BONES] = null
		a[Mesh.ARRAY_WEIGHTS] = null
		var pm := ArrayMesh.new()
		pm.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, a)
		pm.surface_set_material(0, mat)
		pm.resource_name = e[0] + "_mesh"
		var mi := MeshInstance3D.new()
		mi.name = e[0]
		mi.mesh = pm
		root.add_child(mi)
		n += 1
	var doc := GLTFDocument.new()
	var st := GLTFState.new()
	var err := doc.append_from_scene(root, st)
	if err == OK:
		err = doc.write_to_filesystem(st, path)
	root.free()
	if err == OK:
		_status("%d stock hands (%s) saved to %s, wrists at 0,0,0" % [n, template, path])
	else:
		_status("Couldn't write %s (error %d)" % [path, err])
	return err == OK


func _import_hands(path: String) -> int:
	# meshes named RHand_<Pose> / LHand_<Pose> (wrist at 0,0,0) -> body faces in that pose's group, on the wrist,
	# weighted like the nearest stock vertex of the same pose. A mesh already named so in the project is replaced.
	var got := Importer.load_file(path)
	var poses := _hand_poses()
	var posed := _pose_globals() if pose_mode else global_rest
	var d: Dictionary = stock.get("body", {})
	var done := []
	var skipped := []
	for it in got:
		var e = null
		var nm := String(it.name).to_lower()
		for pe in poses:
			var key: String = pe[0].to_lower()
			var nx := nm.substr(key.length(), 1)  # "RHand_Grip.001" / "_001" still count, "RHand_Gripper" doesn't
			if nm.begins_with(key) and not (nx >= "a" and nx <= "z"):
				e = pe
				break
		if e == null:
			skipped.append(it.name)
			continue
		var g: int = e[1]
		var bi := _bone_index(e[2])
		var rest: Transform3D = global_rest[bi]
		var to_pose: Transform3D = posed[bi] * rest.affine_inverse()
		# the stock hand of this pose, for the weights
		var sv := []
		if not d.is_empty():
			var seen := {}
			for t in d["triangles"].size():
				if int(d["groups"][t]) == g:
					for i in d["triangles"][t]:
						seen[int(i)] = true
			for i in seen:
				sv.append(i)
		var nb := to_pose.basis.inverse().transposed()
		for i in it.pos.size():
			var rp: Vector3 = it.pos[i] + rest.origin
			var best := -1
			var bd := INF
			for j in sv:
				var dd := rp.distance_squared_to(_v3(d["positions"][j]))
				if dd < bd:
					bd = dd
					best = j
			var w := {}
			if best >= 0:
				for jw in d["weights"][best]:
					w[int(jw[0])] = float(jw[1])
			else:
				w[e[2]] = 1.0
			it.weights[i] = w
			it.pos[i] = to_pose * rp
			it.nrm[i] = (nb * it.nrm[i]).normalized()
		it.name = e[0]
		it.tri_part.fill(1)
		it.tri_group.fill(g)
		it.invalidate()
		for k in range(items.size() - 1, -1, -1):
			if items[k].name == e[0]:
				if items[k].node:
					items[k].node.queue_free()
				items.remove_at(k)
		items.append(it)
		dirty[it] = true
		done.append(e[0])
	cur_item = items.size() - 1
	_refresh_items()
	_refresh_item_ui()
	_update_info()
	if done.is_empty():
		_status("No hands in %s: name the meshes RHand_<Pose> / LHand_<Pose> (%s)" % [path.get_file(), ", ".join(poses.map(func(x): return x[0]))])
	else:
		_status("Hands in: %s%s. They replace those stock poses on export (Body part)." % [", ".join(done),
			"" if skipped.is_empty() else "  (not hands, skipped: %s)" % ", ".join(skipped)])
	return done.size()


func _export_ask() -> void:
	_file_dialog("export", FileDialog.FILE_MODE_OPEN_DIR, [], _export)
	if export_dir != "":
		dialogs["export"].current_dir = export_dir


func _export_json() -> Dictionary:
	var m := []
	for it in items:
		if it.visible:
			m.append(it.export_dict())
	return {"id": meta["id"], "name": meta["name"], "faction": meta["faction"], "description": meta["description"],
		"colours": meta["colours"], "uid": meta["uid"], "version": meta["version"], "parts": parts_cfg, "bones": _bones_out(), "meshes": m, "template": template}


func _export(dir: String) -> String:
	export_dir = dir
	# the set's identity: a uid fixed while the set id stays the same (a new id = a new set), and a version bumped
	# on every export (the game's Recent Items compares them to tell an older copy of a set from a newer one)
	if str(meta.get("uid", "")) == "" or str(meta.get("uid_for", "")) != str(meta["id"]):
		meta["uid"] = Crypto.new().generate_random_bytes(16).hex_encode()
		meta["uid_for"] = str(meta["id"])
		meta["version"] = 0
	meta["version"] = int(meta.get("version", 0)) + 1
	if project_path != "":
		_save_project(project_path)   # keep the bumped version
	var tmp := OS.get_user_data_dir().path_join("export_project.json")
	var f := FileAccess.open(tmp, FileAccess.WRITE)
	f.store_string(JSON.stringify(_export_json()))
	f.close()
	var out := []
	var script := ProjectSettings.globalize_path("res://tools/export.py")
	var code := OS.execute("python3", [script, tmp, dir], out, true)
	var text := "".join(out)
	_message("Export " + ("done" if code == 0 else "failed"), text)
	_status("Export %s -> %s" % ["done" if code == 0 else "FAILED", dir])
	return text


# ---------------------------------------------------------------- self test (headless)

func _self_test(mesh: String, outdir: String) -> void:
	_import(mesh)
	_fit_height()
	_guess_parts()
	_auto_weights(true)
	cur_bone = 9
	_add_bones(3, true)
	_select_all(0)
	_auto_weights(false)
	_update_info()
	print(ui.info.text)
	meta["id"] = "selftest"
	meta["name"] = "Self Test"
	_save_project(OS.get_user_data_dir().path_join("selftest.lp2char"))
	_open_project(OS.get_user_data_dir().path_join("selftest.lp2char"))
	motion_idx = 0
	frame = 5
	_apply_frame()
	for it in items:
		_build_item(it)
	print(_export(outdir))
	get_tree().quit()


func _test_blend(mesh: String, outdir: String, opts: Array) -> void:
	# .blend through the whole path, keeping the import's own parts and weights: --test-blend FILE OUTDIR [PNG [view mode [motion]]]
	blend_fit = not opts.has("--no-fit")
	if not await _import_blend(mesh):
		print("blend import failed")
		get_tree().quit(1)
		return
	_update_info()
	print(ui.info.text)
	meta["id"] = "blendtest"
	meta["name"] = "Blend Test"
	_save_project(OS.get_user_data_dir().path_join("blendtest.lp2char"))
	_open_project(OS.get_user_data_dir().path_join("blendtest.lp2char"))
	print("custom bones after reopening: %d" % custom_bones.size())
	if opts.size() > 0 and opts[0].ends_with(".png"):
		if opts.size() > 1:
			view_mode = int(opts[1])
			ui.view.select(view_mode)
			_mark_all()
		if opts.size() > 2:
			motion_idx = int(opts[2])
			frame = 8
			_apply_frame()
		for i in 20:
			await get_tree().process_frame
		get_viewport().get_texture().get_image().save_png(opts[0])
	for it in items:
		_build_item(it)
	print(_export(outdir))
	get_tree().quit()


func _shot(mesh: String, png: String, opts: Array) -> void:
	# screenshot for checking the UI: --shot MESH PNG [tab] [view mode] [motion frame]
	_import(mesh)
	_fit_height()
	_guess_parts()
	_auto_weights(true)
	var tabs: TabContainer = find_children("*", "TabContainer", true, false)[0]
	if opts.size() > 0:
		tabs.current_tab = int(opts[0])
	if opts.size() > 1:
		view_mode = int(opts[1])
		ui.view.select(view_mode)
		_mark_all()
	if opts.size() > 2:
		motion_idx = int(opts[2])
		frame = 8
		_apply_frame()
	for i in 20:
		await get_tree().process_frame
	get_viewport().get_texture().get_image().save_png(png)
	get_tree().quit()


# ---------------------------------------------------------------- pose (fit the skeleton to a mesh, then bind)

func _pose_globals() -> Array:
	# skeleton-space transforms of every bone in the user's pose
	var out := []
	for i in skel.get_bone_count():
		var l := skel.get_bone_rest(i)
		var q = pose.get(bone_keys[i])
		if q != null:
			l.basis = Basis(l.basis.get_rotation_quaternion() * q)
		var mv = pose_move.get(bone_keys[i])
		if mv != null:
			l.origin += mv
		var p := skel.get_bone_parent(i)
		out.append(out[p] * l if p >= 0 else l)
	return out


func _item_skin() -> Skin:
	return pose_skin if pose_mode and pose_skin != null else skin


func _update_pose_skin() -> void:
	if skel.get_bone_count() == 0:
		return
	var g := _pose_globals()
	pose_skin = Skin.new()
	for i in skel.get_bone_count():
		pose_skin.add_named_bind(skel.get_bone_name(i), g[i].affine_inverse())
	for it in items:
		if it.node:
			it.node.skin = _item_skin()


func _apply_user_pose() -> void:
	skel.reset_bone_poses()
	for i in skel.get_bone_count():
		var q = pose.get(bone_keys[i])
		if q != null:
			skel.set_bone_pose_rotation(i, skel.get_bone_rest(i).basis.get_rotation_quaternion() * q)
		var mv = pose_move.get(bone_keys[i])
		if mv != null:
			skel.set_bone_pose_position(i, skel.get_bone_rest(i).origin + mv)


func _pose_frame(i: int, g: Array) -> Quaternion:
	# the bone's world rotation with no turn of its own (its parent posed)
	var p := skel.get_bone_parent(i)
	var r := skel.get_bone_rest(i).basis.get_rotation_quaternion()
	return (g[p].basis.get_rotation_quaternion() * r) if p >= 0 else r


func _pose_turn(key) -> Quaternion:
	# a bone's turn as a world-axis rotation
	var i := _bone_index(key)
	var q = pose.get(key)
	if i < 0 or q == null:
		return Quaternion()
	var f := _pose_frame(i, _pose_globals())
	return f * q * f.inverse()


func _set_turn(key, d: Quaternion) -> void:
	var i := _bone_index(key)
	if i < 0:
		return
	var f := _pose_frame(i, _pose_globals())
	var q := (f.inverse() * d * f).normalized()
	if q.is_equal_approx(Quaternion()):
		pose.erase(key)
	else:
		pose[key] = q


func _pose_changed() -> void:
	_update_pose_skin()
	if not playing:
		_apply_user_pose()
	_refresh_bone_ui()


func _set_pose_mode(on: bool) -> void:
	if updating:
		return
	pose_mode = on
	_rest_pose()
	_update_pose_skin()
	_mark_all()
	_refresh_bone_ui()
	_status("Pose mode on: click a joint and drag to turn it (Shift+drag slides it)." if on else "Pose mode off: the skeleton is back at rest (the pose is kept).")


func _set_pose_slide(k: int, val: float) -> void:
	if updating or not pose_mode:
		return
	var mv: Vector3 = pose_move.get(cur_bone, Vector3())
	mv[k] = val
	if mv.length() < 0.001:
		pose_move.erase(cur_bone)
	else:
		pose_move[cur_bone] = mv
	_pose_changed()


func _pose_slide_to(p: Vector2) -> void:
	# Shift+drag: the joint follows the mouse in the plane facing the camera
	var i := _bone_index(cur_bone)
	if i < 0:
		return
	var jw := world.to_global(_bone_world(i))
	var depth := (jw - cam.global_position).dot(-cam.global_transform.basis.z)
	var a := world.to_local(cam.project_position(pose_drag, depth))
	var b := world.to_local(cam.project_position(p, depth))
	pose_drag = p
	var pi := skel.get_bone_parent(i)
	var pb: Basis = _pose_globals()[pi].basis if pi >= 0 else Basis()
	pose_move[cur_bone] = pose_move.get(cur_bone, Vector3()) + pb.inverse() * (b - a)
	_pose_changed()


func _set_pose_turn(k: int, val: float) -> void:
	if updating or not pose_mode:
		return
	var e := Vector3()
	for a in 3:
		e[a] = deg_to_rad(ui.pose_rot[a].value)
	e[k] = deg_to_rad(val)
	_set_turn(cur_bone, Quaternion.from_euler(e))
	_pose_changed()


func _pose_drag_to(p: Vector2) -> void:
	var i := _bone_index(cur_bone)
	var c = _on_screen(_bone_world(i)) if i >= 0 else null
	if c == null:
		return
	var a: Vector2 = pose_drag - c
	var b: Vector2 = p - c
	pose_drag = p
	if a.length() < 4.0 or b.length() < 4.0:
		return
	var ang := atan2(a.cross(b), a.dot(b))  # screen y is down: + is clockwise on screen
	var fwd := -cam.global_transform.basis.z  # clockwise as seen = + about the view direction
	_set_turn(cur_bone, Quaternion(fwd.normalized(), ang) * _pose_turn(cur_bone))
	_pose_changed()


func _pose_reset(all: bool) -> void:
	if all:
		pose.clear()
		pose_move.clear()
	else:
		pose.erase(cur_bone)
		pose_move.erase(cur_bone)
	_pose_changed()
	_status("Pose cleared." if all else "Joint reset.")


func _other_side(key) -> Variant:
	if key is String:
		return null
	var n: String = skel.get_bone_name(_bone_index(key))
	var o := ""
	if n.begins_with("l_"):
		o = "r_" + n.substr(2)
	elif n.begins_with("r_"):
		o = "l_" + n.substr(2)
	else:
		return null
	var oi := skel.find_bone(o)
	return bone_keys[oi] if oi >= 0 else null


func _mirror_turn(d: Quaternion) -> Quaternion:
	return Quaternion(d.x, -d.y, -d.z, d.w)  # reflected across the X = 0 plane


func _pose_mirror(all: bool) -> void:
	if not pose_mode:
		_status("Turn Pose mode on first.")
		return
	var done := 0
	for i in skel.get_bone_count():  # parents first: each side's frame comes from its posed parent
		var key = bone_keys[i]
		var o = _other_side(key)
		if o == null or (not all and not _same(key, cur_bone)):
			continue
		if all and not skel.get_bone_name(i).begins_with("l_"):
			continue
		_set_turn(o, _mirror_turn(_pose_turn(key)))
		var mv = pose_move.get(key)
		if mv != null:
			pose_move[o] = Vector3(-mv.x, mv.y, mv.z)
		else:
			pose_move.erase(o)
		done += 1
	_pose_changed()
	_status("Mirrored %d joint(s)." % done if done else "No other-side joint for %s." % _bone_label(cur_bone))


func _pose_arms_down() -> void:
	if not pose_mode:
		_set_pose_mode(true)
	var a := deg_to_rad(ui.pose_arms.value)
	# l_ is the -X side: turning its arm down is + about Z
	for side in [["l_upperarm", a], ["r_upperarm", -a]]:
		var i := skel.find_bone(side[0])
		if i >= 0:
			_set_turn(bone_keys[i], Quaternion(Vector3(0, 0, 1), side[1]))
	_pose_changed()
	_status("Upper arms turned down %d degrees." % int(ui.pose_arms.value))


func _posed_grid() -> void:
	# grid / grid_pos with the stock vertices where the pose puts them (restored by the caller)
	var g := _pose_globals()
	var m := []
	for i in skel.get_bone_count():
		m.append(g[i] * global_rest[i].affine_inverse())
	var ng := {}
	var np := {}
	for s in SLOTS.slice(1):
		if not stock.has(s):
			continue
		var P: Array = stock[s]["positions"]
		var W: Array = stock[s]["weights"]
		for i in P.size():
			var v := _v3(P[i])
			var out := Vector3()
			var tot := 0.0
			for e in W[i]:
				var bi: int = joint_bone.get(int(e[0]), -1)
				if bi >= 0:
					out += (m[bi] * v) * float(e[1])
					tot += float(e[1])
			v = out / tot if tot > 0.0 else v
			var e2: int = SLOTS.find(s) * 100000 + i
			var c := Vector3i((v / CELL).floor())
			if not ng.has(c):
				ng[c] = []
			ng[c].append(e2)
			np[e2] = v
	grid = ng
	grid_pos = np


func _pose_bind() -> void:
	if pose.is_empty() and pose_move.is_empty():
		_status("No pose to bind: the mesh is already taken as the stock pose.")
		return
	var g := _pose_globals()
	var m := []
	for i in skel.get_bone_count():
		m.append(g[i] * global_rest[i].affine_inverse())  # rest -> posed, per bone
	var unweighted := 0
	var moved := 0
	for it in items:
		var wp: PackedVector3Array = it.world_pos()
		var wn: PackedVector3Array = it.world_nrm()
		var inv: Transform3D = it.xform.affine_inverse()
		var nb: Basis = it.xform.basis.transposed()
		for i in wp.size():
			var w: Dictionary = it.weights[i]
			var blend := Transform3D(Basis(Vector3.ZERO, Vector3.ZERO, Vector3.ZERO), Vector3.ZERO)
			var tot := 0.0
			for k in w:
				var bi := _bone_index(k)
				if bi < 0:
					continue
				var x: Transform3D = m[bi]
				var f: float = w[k]
				blend.basis.x += x.basis.x * f
				blend.basis.y += x.basis.y * f
				blend.basis.z += x.basis.z * f
				blend.origin += x.origin * f
				tot += f
			if tot <= 0.0:
				unweighted += 1
				continue
			blend.basis.x /= tot
			blend.basis.y /= tot
			blend.basis.z /= tot
			blend.origin /= tot
			if abs(blend.basis.determinant()) < 1e-4:
				unweighted += 1
				continue
			# posed = blend * rest, so rest = blend^-1 * posed; normals by blend's transpose (inverse-transpose of blend^-1)
			it.pos[i] = inv * (blend.affine_inverse() * wp[i])
			if i < wn.size():
				it.nrm[i] = (nb * (blend.basis.transposed() * wn[i])).normalized()
			moved += 1
		it.invalidate()
		dirty[it] = true
	pose.clear()
	pose_move.clear()
	pose_mode = false
	_rest_pose()
	_update_pose_skin()
	_refresh_bone_ui()
	_status("Bound to the stock pose: %d vertices moved%s." % [moved, (", %d unweighted left where they were" % unweighted) if unweighted else ""])


func _test_pose(mesh: String, png := "") -> void:
	# --test-pose MESH: weight the mesh at rest, bend it into a pose by those weights (an "A-pose mesh" with known
	# answers), then (1) bind with the same weights: exact; (2) re-weight from the posed stock + bind: close
	_import(mesh)
	_fit_height()
	_stand()
	_guess_parts()
	_auto_weights(true)
	var it = items[0]
	var rest: PackedVector3Array = it.world_pos().duplicate()
	var w0: Array = it.weights.duplicate(true)
	pose_mode = true
	ui.pose_arms.value = 40
	_pose_arms_down()
	_set_turn(joint_bone.keys()[joint_bone.values().find(skel.find_bone("l_forearm"))], Quaternion(Vector3(0, 1, 0), 0.6))
	_set_turn(13, Quaternion(Vector3(0, 0, 1), 0.7) * _pose_turn(13))
	var g := _pose_globals()
	var inv: Transform3D = it.xform.affine_inverse()
	var moved_most := 0.0
	for i in rest.size():
		var v := Vector3()
		var tot := 0.0
		for k in it.weights[i]:
			var bi := _bone_index(k)
			v += (g[bi] * global_rest[bi].affine_inverse() * rest[i]) * it.weights[i][k]
			tot += it.weights[i][k]
		v = v / tot if tot > 0 else rest[i]
		moved_most = max(moved_most, v.distance_to(rest[i]))
		it.pos[i] = inv * v
	it.invalidate()
	var posed: PackedVector3Array = it.world_pos().duplicate()
	var keep_pose := pose.duplicate()
	print("pose: %d joints turned, mesh bent up to %.1f cm" % [pose.size(), moved_most])
	if png != "":  # the bent mesh in pose mode: it should sit on the posed stock parts and skeleton
		find_children("*", "TabContainer", true, false)[0].current_tab = 3
		_rest_pose()
		_update_pose_skin()
		_mark_all()
		_refresh_bone_ui()
		for f in 20:
			await get_tree().process_frame
		get_viewport().get_texture().get_image().save_png(png)
		get_tree().quit()
		return
	_pose_bind()
	var err := 0.0
	for i in rest.size():
		err = max(err, it.world_pos()[i].distance_to(rest[i]))
	print("bind with the same weights: worst error %.4f cm (%s)" % [err, "PASS" if err < 0.05 else "FAIL"])
	# again from the posed mesh, weighted from the posed stock this time
	for i in rest.size():
		it.pos[i] = inv * posed[i]
		it.weights[i] = {}
	it.invalidate()
	pose = keep_pose
	pose_mode = true
	_update_pose_skin()
	_auto_weights(true)
	var same := 0
	for i in rest.size():
		var a: Dictionary = it.weights[i]
		var b: Dictionary = w0[i]
		var top_a = a.keys()[0] if a.size() else null
		var best := 0.0
		for k in a:
			if a[k] > best:
				best = a[k]
				top_a = k
		var top_b = null
		best = 0.0
		for k in b:
			if b[k] > best:
				best = b[k]
				top_b = k
		same += 1 if _same(top_a, top_b) else 0
	_pose_bind()
	var mean := 0.0
	err = 0.0
	for i in rest.size():
		var d: float = it.world_pos()[i].distance_to(rest[i])
		mean += d
		err = max(err, d)
	mean /= rest.size()
	print("copy weights from the posed stock: %.1f%% same main bone; bind mean error %.2f cm, worst %.1f cm (%s)" % [100.0 * same / rest.size(), mean, err, "PASS" if mean < 1.0 else "FAIL"])
	get_tree().quit()


# ---------------------------------------------------------------- Emotes tab
# A custom emote (.lp2emote, JSON): name, category (a stock one or a new name), lore tag (as parts: 0 / 1 / 2),
# loop, and its motion sampled per frame at 30 fps (frames as data/motions.json) with per-frame flags: the game's
# motion flag bits (lp2-tools/lp2emotes.py): hand poses, weapon hidden, the cancel levels. Hand groups shown here:
# -X hand 200 grip / 202 open (the game's OPEN_RIGHT_HAND); +X hand 201 grip, 203 open, 204 fist, 205 peace,
# 206 point, 207 thumb (its *_LEFT_HAND flags).

const EMOTE_DEFAULT_FLAGS := 0xF0000000  # the cancel levels every stock emote carries
const EMOTE_HAND_BITS := 0x3F00000
const EMOTE_WEAPON_OFF := 0x4000000
const EMOTE_RIGHT := [["Grip", 0], ["Open", 0x100000]]  # -X hand
const EMOTE_LEFT := [["Grip", 0], ["Open", 0x400000], ["Fist", 0x800000], ["Peace", 0x1000000], ["Point", 0x2000000],
	["Thumb", 0x200000]]  # +X hand
const EMOTE_LEFT_GROUPS := {0x200000: 207, 0x400000: 203, 0x800000: 204, 0x1000000: 205, 0x2000000: 206}
const EMOTE_NAME_MAX := 40  # bytes


func _emote_hands(bits: int) -> Array:
	var l := 201
	for b in EMOTE_LEFT_GROUPS:
		if bits & b:
			l = EMOTE_LEFT_GROUPS[b]
			break
	return [202 if bits & 0x100000 else 200, l]


func _show_hands(h: Array) -> void:
	if h == hand_now:
		return
	hand_now = h
	_build_stock()
	for it in items:
		for t in it.tri_count():
			if it.tri_group[t] >= 200 and it.tri_group[t] <= 207:
				dirty[it] = true
				break


func _set_anim(a: Dictionary) -> void:
	anim_override = a
	if a.is_empty():
		_show_hands([])
		if ui.has("e_strip"):
			ui.e_strip.queue_redraw()
		return
	motion_idx = -1
	if ui.has("motion"):
		ui.motion.select(0)
	frame = 0
	ui.frame.max_value = max(1, a["frames"].size() - 1)
	_apply_frame()


func _stock_emote_anim(id: int) -> Dictionary:
	var d = _load_json("res://data/emotes/%d.json" % id)
	return {"frames": d["frames"], "flags": d["flags"]} if d else {}


func _emote_new(frames: Array, flags: Array, source: String) -> Dictionary:
	var fl := []
	for i in frames.size():
		fl.append(int(flags[i]) if i < flags.size() else (int(flags[-1]) if flags.size() else EMOTE_DEFAULT_FLAGS))
	return {"format": 1, "name": "New Emote", "category": 0, "new_category": "", "lore": 0, "loop": false,
		"source": source, "frames": frames, "flags": fl}


func _ui_emotes(v: VBoxContainer) -> void:
	_note(v, "Stock emotes: pick one to preview it on the character. Hands follow its flags.")
	var cats := []
	for c in stock_emotes.get("categories", []):
		cats.append(c["name"])
	ui.e_cat = _option(cats, func(_i): _emote_fill_stock())
	ui.e_stock = _option([], func(i): _emote_preview_stock(i))
	_row(v, "Category", [ui.e_cat])
	_row(v, "Emote", [ui.e_stock])
	_row(v, "", [_btn("Start from this", func():
		var id := _emote_stock_id()
		if id < 0:
			return
		var a := _stock_emote_anim(id)
		emote = _emote_new(a["frames"], a["flags"], "stock:%d" % id)
		emote["name"] = "My " + stock_emotes["emotes"][id]["name"]
		emote["category"] = int(stock_emotes["emotes"][id]["category"])
		emote_path = ""
		_emote_refresh()
		_emote_preview_custom(), "A custom emote that starts as a copy of this one (to edit its hands, or export and change in Blender)")])
	v.add_child(HSeparator.new())
	_note(v, "Custom emote")
	var bar := HBoxContainer.new()
	bar.add_child(_btn("Open…", func(): _file_dialog("e_open", FileDialog.FILE_MODE_OPEN_FILE, ["*.lp2emote ; Custom emote"], _emote_open)))
	bar.add_child(_btn("Save", func():
		if emote_path == "":
			_file_dialog("e_save", FileDialog.FILE_MODE_SAVE_FILE, ["*.lp2emote ; Custom emote"], _emote_save)
		else:
			_emote_save(emote_path)))
	bar.add_child(_btn("Save as…", func(): _file_dialog("e_save", FileDialog.FILE_MODE_SAVE_FILE, ["*.lp2emote ; Custom emote"], _emote_save)))
	v.add_child(bar)
	_row(v, "", [_btn("Import animation…", func(): _file_dialog("e_import", FileDialog.FILE_MODE_OPEN_FILE,
		["*.glb, *.gltf ; glTF animation"], _emote_import_gltf),
		"The first animation of a glTF on the LP2 skeleton (bones named as in Export reference / Export animation), sampled at 30 fps (set Blender's frame rate to 30 before importing / animating, or keys are resampled). Replaces the motion; hand flags are kept where frames remain."),
		_btn("Export animation…", func(): _file_dialog("e_export", FileDialog.FILE_MODE_SAVE_FILE, ["*.glb ; glTF binary"], _emote_export_gltf),
		"The emote's motion as glTF on the LP2 skeleton with the reference parts, for editing in Blender; import it back after.")])
	ui.e_name = LineEdit.new()
	ui.e_name.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	ui.e_name.max_length = EMOTE_NAME_MAX
	ui.e_name.text_changed.connect(func(t):
		if not emote.is_empty():
			emote["name"] = t)
	_row(v, "Name", [ui.e_name])
	var ccats := cats.duplicate()
	ccats.append("New category…")
	ui.e_ccat = _option(ccats, func(i):
		if emote.is_empty():
			return
		emote["category"] = -1 if i >= cats.size() else i
		ui.e_newcat.visible = emote["category"] < 0)
	_row(v, "Category", [ui.e_ccat])
	ui.e_newcat = LineEdit.new()
	ui.e_newcat.placeholder_text = "New category name"
	ui.e_newcat.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	ui.e_newcat.max_length = EMOTE_NAME_MAX
	ui.e_newcat.text_changed.connect(func(t):
		if not emote.is_empty():
			emote["new_category"] = t)
	ui.e_newcat.visible = false
	_row(v, "", [ui.e_newcat])
	ui.e_lore = _option(["Not lore (0)", "Lore-adjacent (1)", "Lore-accurate (2)"], func(i):
		if not emote.is_empty():
			emote["lore"] = i)
	_row(v, "Lore", [ui.e_lore])
	ui.e_loop = _check("Loops until cancelled", false, func(on):
		if not emote.is_empty():
			emote["loop"] = on)
	_row(v, "", [ui.e_loop])
	_row(v, "", [_btn("Preview", _emote_preview_custom)])
	v.add_child(HSeparator.new())
	_note(v, "Hands and weapon per frame (the strip: top -X hand, middle +X hand, bottom weapon hidden; the line is the current frame). Set a range, then Apply.")
	ui.e_strip = Control.new()
	ui.e_strip.custom_minimum_size = Vector2(300, 46)
	ui.e_strip.draw.connect(_emote_draw_strip)
	ui.e_strip.gui_input.connect(func(ev):
		if ev is InputEventMouseButton and ev.pressed or ev is InputEventMouseMotion and ev.button_mask & MOUSE_BUTTON_MASK_LEFT:
			var n := _anim_frames().size()
			if n > 0:
				frame = clampf(ev.position.x / ui.e_strip.size.x * n, 0, n - 1)
				ui.frame.value = frame
				_apply_frame())
	v.add_child(ui.e_strip)
	ui.e_from = _spin(0, 9999, 1, 0, func(_v): pass)
	ui.e_to = _spin(0, 9999, 1, 0, func(_v): pass)
	_row(v, "Frames", [ui.e_from, ui.e_to, _btn("From here", func(): ui.e_from.value = int(frame)), _btn("To here", func(): ui.e_to.value = int(frame))])
	var rn := []
	for e in EMOTE_RIGHT:
		rn.append(e[0])
	var ln := []
	for e in EMOTE_LEFT:
		ln.append(e[0])
	ui.e_rh = _option(rn, func(_i): pass)
	ui.e_lh = _option(ln, func(_i): pass)
	ui.e_wp = _check("Weapon hidden", false, func(_on): pass)
	_row(v, "-X hand", [ui.e_rh])
	_row(v, "+X hand", [ui.e_lh])
	_row(v, "", [ui.e_wp])
	_row(v, "", [_btn("Apply to frames", _emote_apply_hands), _btn("Pick from frame", _emote_pick_hands, "Set the choices above from the current frame")])
	ui.e_info = _note(v, "")
	_emote_fill_stock()
	_emote_refresh()


func _emote_stock_id() -> int:
	if stock_emotes.is_empty() or ui.e_stock.selected < 0:
		return -1
	var c: Dictionary = stock_emotes["categories"][ui.e_cat.selected]
	return int(c["first"]) + ui.e_stock.selected


func _emote_fill_stock() -> void:
	ui.e_stock.clear()
	if stock_emotes.is_empty():
		ui.e_stock.add_item("(run tools/bake.py --emotes)")
		return
	var c: Dictionary = stock_emotes["categories"][max(0, ui.e_cat.selected)]
	for i in int(c["count"]):
		var e: Dictionary = stock_emotes["emotes"][int(c["first"]) + i]
		ui.e_stock.add_item("%s%s (%d f)" % [e["name"], " (loops)" if e["loop"] else "", e["frames"]])
	ui.e_stock.select(0)


func _emote_preview_stock(_i: int) -> void:
	var id := _emote_stock_id()
	if id < 0:
		return
	_rest_pose()
	_set_anim(_stock_emote_anim(id))
	playing = true
	ui.play.text = "Pause"
	var e: Dictionary = stock_emotes["emotes"][id]
	_status("Stock emote %d: %s (motion 0x%x, %d frames)" % [id, e["name"], int(e["motion"]), int(e["frames"])])


func _emote_preview_custom() -> void:
	if emote.is_empty():
		_status("No custom emote: start one from a stock emote or open one.")
		return
	_rest_pose()
	_set_anim({"frames": emote["frames"], "flags": emote["flags"], "custom": true})
	playing = true
	ui.play.text = "Pause"


func _emote_refresh() -> void:
	var on := not emote.is_empty()
	for k in ["e_name", "e_ccat", "e_lore", "e_loop", "e_newcat"]:
		if ui[k] is LineEdit:
			ui[k].editable = on
		elif ui[k] is BaseButton:
			ui[k].disabled = not on
	if not on:
		ui.e_info.text = "No custom emote yet."
		return
	updating = true
	ui.e_name.text = emote["name"]
	var ncat: int = stock_emotes.get("categories", []).size()
	ui.e_ccat.select(ncat if int(emote["category"]) < 0 else int(emote["category"]))
	ui.e_newcat.visible = int(emote["category"]) < 0
	ui.e_newcat.text = emote.get("new_category", "")
	ui.e_lore.select(int(emote["lore"]))
	ui.e_loop.button_pressed = bool(emote["loop"])
	ui.e_to.value = emote["frames"].size() - 1
	updating = false
	ui.e_info.text = "%d frames (%.1f s) from %s%s" % [emote["frames"].size(), emote["frames"].size() / 30.0, emote.get("source", "?"),
		(", saved as " + emote_path.get_file()) if emote_path != "" else ""]


func _emote_flags_target() -> Array:
	# the flags the strip edits: the custom emote when it's playing, else nothing
	return emote["flags"] if anim_override.get("custom", false) and not emote.is_empty() else []


func _emote_apply_hands() -> void:
	var fl := _emote_flags_target()
	if fl.is_empty():
		_status("Preview the custom emote first: the hand settings apply to it.")
		return
	var a := clampi(int(ui.e_from.value), 0, fl.size() - 1)
	var b := clampi(int(ui.e_to.value), 0, fl.size() - 1)
	if b < a:
		var t := a
		a = b
		b = t
	var bits: int = EMOTE_RIGHT[ui.e_rh.selected][1] | EMOTE_LEFT[ui.e_lh.selected][1] | (EMOTE_WEAPON_OFF if ui.e_wp.button_pressed else 0)
	for i in range(a, b + 1):
		fl[i] = (int(fl[i]) & ~(EMOTE_HAND_BITS | EMOTE_WEAPON_OFF)) | bits
	hand_now = [-1, -1]  # redraw
	_apply_frame()
	ui.e_strip.queue_redraw()
	_status("Frames %d-%d: -X hand %s, +X hand %s%s" % [a, b, EMOTE_RIGHT[ui.e_rh.selected][0], EMOTE_LEFT[ui.e_lh.selected][0],
		", weapon hidden" if ui.e_wp.button_pressed else ""])


func _emote_pick_hands() -> void:
	if not anim_override.has("flags"):
		return
	var bits := int(anim_override["flags"][clampi(int(frame), 0, anim_override["flags"].size() - 1)])
	ui.e_rh.select(1 if bits & 0x100000 else 0)
	var li := 0
	for k in EMOTE_LEFT.size():
		if EMOTE_LEFT[k][1] and bits & EMOTE_LEFT[k][1]:
			li = k
			break
	ui.e_lh.select(li)
	ui.e_wp.button_pressed = bits & EMOTE_WEAPON_OFF != 0


func _emote_draw_strip() -> void:
	var c: Control = ui.e_strip
	var w := c.size.x
	c.draw_rect(Rect2(Vector2.ZERO, c.size), Color(0.12, 0.12, 0.14))
	if not anim_override.has("flags"):
		return
	var fl: Array = anim_override["flags"]
	var n := fl.size()
	if n == 0:
		return
	var rc := [Color(0.35, 0.35, 0.4), Color(0.4, 0.75, 0.45)]
	var lc := [Color(0.35, 0.35, 0.4), Color(0.4, 0.75, 0.45), Color(0.85, 0.4, 0.35), Color(0.6, 0.45, 0.9), Color(0.95, 0.75, 0.3), Color(0.35, 0.65, 0.95)]
	for i in n:
		var b := int(fl[i])
		var x0 := w * i / n
		var x1 := w * (i + 1) / n
		var li := 0
		for k in EMOTE_LEFT.size():
			if EMOTE_LEFT[k][1] and b & EMOTE_LEFT[k][1]:
				li = k
				break
		c.draw_rect(Rect2(x0, 2, x1 - x0, 12), rc[1 if b & 0x100000 else 0])
		c.draw_rect(Rect2(x0, 16, x1 - x0, 12), lc[li])
		if b & EMOTE_WEAPON_OFF:
			c.draw_rect(Rect2(x0, 30, x1 - x0, 12), Color(0.8, 0.8, 0.8))
	var fx := w * clampf(frame, 0, n - 1) / n
	c.draw_line(Vector2(fx, 0), Vector2(fx, c.size.y), Color.WHITE, 2)


func _emote_save(path: String) -> bool:
	if emote.is_empty():
		return false
	if not path.ends_with(".lp2emote"):
		path += ".lp2emote"
	var f := FileAccess.open(path, FileAccess.WRITE)
	if f == null:
		_status("Couldn't write " + path)
		return false
	f.store_string(JSON.stringify(emote))
	f.close()
	emote_path = path
	_emote_refresh()
	_status("Emote saved to " + path)
	return true


func _emote_open(path: String) -> bool:
	var d = _load_json(path)
	if not (d is Dictionary) or not d.has("frames") or not d.has("flags"):
		_status("Not a custom emote: " + path)
		return false
	emote = d
	emote_path = path
	_emote_refresh()
	_emote_preview_custom()
	_status("Emote opened: " + path)
	return true


# glTF: the reference scene (skeleton, mirrored into right-handed metres like Export reference) with one animation.
# Rotations: x -> -x mirror gives (x, -y, -z, w); positions mirror x and scale to metres. Only joint 0 (root) moves.

func _mirror_q(q: Quaternion) -> Quaternion:
	return Quaternion(q.x, -q.y, -q.z, q.w)


func _emote_export_gltf(path: String) -> bool:
	if emote.is_empty():
		_status("No custom emote to export.")
		return false
	if not path.ends_with(".glb"):
		path += ".glb"
	var tmp := OS.get_user_data_dir().path_join("emote_ref_tmp.glb")
	if not _export_reference(tmp):
		return false
	var doc := GLTFDocument.new()
	var st := GLTFState.new()
	if doc.append_from_file(tmp, st) != OK:
		_status("Couldn't read the reference back")
		return false
	var root: Node = doc.generate_scene(st)
	var sk: Skeleton3D = root.find_children("*", "Skeleton3D", true, false)[0]
	var anim := Animation.new()
	var frames: Array = emote["frames"]
	anim.length = max(1, frames.size() - 1) / 30.0
	var path_to_sk := String(root.get_path_to(sk))
	for d in skel_data:
		var j := int(d["joint"])
		var bi := sk.find_bone(d["name"])
		if bi < 0:
			continue
		var rt := anim.add_track(Animation.TYPE_ROTATION_3D)
		anim.track_set_path(rt, NodePath("%s:%s" % [path_to_sk, d["name"]]))
		var pt := -1
		if j == 0:
			pt = anim.add_track(Animation.TYPE_POSITION_3D)
			anim.track_set_path(pt, NodePath("%s:%s" % [path_to_sk, d["name"]]))
		for fi in frames.size():
			var e: Dictionary = frames[fi].get(str(j), {})
			var q := sk.get_bone_rest(bi).basis.get_rotation_quaternion()
			if e.has("r"):
				var r: Array = e["r"]
				q = _mirror_q(Quaternion(r[0], r[1], r[2], r[3]).normalized())
			anim.rotation_track_insert_key(rt, fi / 30.0, q)
			if pt >= 0:
				var p := sk.get_bone_rest(bi).origin
				if e.has("p"):
					p = Vector3(-e["p"][0], e["p"][1], e["p"][2]) * 0.01
				anim.position_track_insert_key(pt, fi / 30.0, p)
	var ap := AnimationPlayer.new()
	ap.name = "AnimationPlayer"
	root.add_child(ap)
	ap.owner = root
	var lib := AnimationLibrary.new()
	var aname: String = emote["name"].validate_node_name().replace(" ", "_")
	lib.add_animation(aname if aname != "" else "emote", anim)
	ap.add_animation_library("", lib)
	var doc2 := GLTFDocument.new()
	var st2 := GLTFState.new()
	var err := doc2.append_from_scene(root, st2)
	if err == OK:
		err = doc2.write_to_filesystem(st2, path)
	root.free()
	_status(("Animation (%d frames) exported to %s" % [frames.size(), path]) if err == OK else "Couldn't write %s (error %d)" % [path, err])
	return err == OK


func _emote_import_gltf(path: String) -> bool:
	var doc := GLTFDocument.new()
	var st := GLTFState.new()
	if doc.append_from_file(path, st) != OK:
		_status("Couldn't read " + path)
		return false
	var root: Node = doc.generate_scene(st)
	var sks := root.find_children("*", "Skeleton3D", true, false)
	var aps := root.find_children("*", "AnimationPlayer", true, false)
	if sks.is_empty() or aps.is_empty() or (aps[0] as AnimationPlayer).get_animation_list().is_empty():
		root.free()
		_status("%s has no skeleton with an animation." % path.get_file())
		return false
	var sk: Skeleton3D = sks[0]
	var ap: AnimationPlayer = aps[0]
	var aname: String = ap.get_animation_list()[0]
	var anim := ap.get_animation(aname)
	var map := {}  # skeleton bone -> joint
	for d in skel_data:
		var bi := sk.find_bone(d["name"])
		if bi >= 0:
			map[bi] = int(d["joint"])
	if map.size() < 20:
		root.free()
		_status("%s: only %d of the LP2 bones found by name (export the reference or an animation for the skeleton)." % [path.get_file(), map.size()])
		return false
	add_child(root)
	root.visible = false
	var n := int(round(anim.length * 30.0)) + 1
	var frames := []
	for fi in n:
		ap.play(aname)
		ap.seek(fi / 30.0, true)
		ap.pause()
		var fr := {}
		for bi in map:
			var j: int = map[bi]
			var q := _mirror_q(sk.get_bone_pose_rotation(bi).normalized())
			var e := {"r": [snappedf(q.x, 0.00001), snappedf(q.y, 0.00001), snappedf(q.z, 0.00001), snappedf(q.w, 0.00001)]}
			if j == 0:
				var p := sk.get_bone_pose_position(bi) * 100.0
				e["p"] = [snappedf(-p.x, 0.001), snappedf(p.y, 0.001), snappedf(p.z, 0.001)]
			fr[str(j)] = e
		frames.append(fr)
	remove_child(root)
	root.free()
	var flags: Array = emote["flags"] if not emote.is_empty() else []
	if emote.is_empty():
		emote = _emote_new(frames, [], "gltf:" + path.get_file())
		emote["name"] = path.get_file().get_basename().left(EMOTE_NAME_MAX)
	else:
		var keep := emote.duplicate()
		emote = _emote_new(frames, flags, "gltf:" + path.get_file())
		for k in ["name", "category", "new_category", "lore", "loop"]:
			emote[k] = keep[k]
	_emote_refresh()
	_emote_preview_custom()
	_status("Imported %s: %d frames, %d bones" % [aname, n, map.size()])
	return true


func _emote_roundtrip(id: int, out: String, export := true) -> void:
	# headless check: stock emote -> glTF -> back (export false: only import out, e.g. after Blender), then the largest
	# rotation / root difference
	var a := _stock_emote_anim(id)
	emote = _emote_new(a["frames"], a["flags"], "stock:%d" % id)
	var ok := _emote_export_gltf(out) if export else true
	var before: Array = emote["frames"]
	ok = ok and _emote_import_gltf(out)
	var worst := 0.0
	var worst_p := 0.0
	if ok:
		var after: Array = emote["frames"]
		print("frames %d -> %d" % [before.size(), after.size()])
		for fi in min(before.size(), after.size()):
			for k in before[fi]:
				if not k.is_valid_int() or not after[fi].has(k):
					continue
				var e0: Dictionary = before[fi][k]
				var e1: Dictionary = after[fi][k]
				if e0.has("r"):
					var q0 := Quaternion(e0.r[0], e0.r[1], e0.r[2], e0.r[3]).normalized()
					var q1 := Quaternion(e1.r[0], e1.r[1], e1.r[2], e1.r[3]).normalized()
					worst = max(worst, rad_to_deg(q0.angle_to(q1)))
				if k == "0" and e0.has("p"):
					worst_p = max(worst_p, _v3(e0.p).distance_to(_v3(e1.p)))
	print("roundtrip %s: worst rotation %.4f deg, root %.4f cm" % ["ok" if ok else "FAILED", worst, worst_p])
	get_tree().quit(0 if ok and worst < 0.1 and worst_p < 0.05 else 1)


func _emote_shot(id: int, png: String, at: int) -> void:
	# headless screenshot: the Emotes tab previewing stock emote id at frame at
	var tabs: TabContainer = find_children("*", "TabContainer", true, false)[0]
	tabs.current_tab = 5
	for c in stock_emotes["categories"]:
		if id >= int(c["first"]) and id < int(c["first"]) + int(c["count"]):
			ui.e_cat.select(int(c["id"]))
			_emote_fill_stock()
			ui.e_stock.select(id - int(c["first"]))
	_emote_preview_stock(0)
	playing = false
	frame = at
	_apply_frame()
	for i in 20:
		await get_tree().process_frame
	get_viewport().get_texture().get_image().save_png(png)
	get_tree().quit()


func _emote_test(out: String) -> void:
	# headless check of the Emotes tab: stock preview hands, start from it, apply hands to a range, save / open
	var tabs: TabContainer = find_children("*", "TabContainer", true, false)[0]
	tabs.current_tab = 5
	ui.e_cat.select(2)  # Joy
	_emote_fill_stock()
	ui.e_stock.select(48 - int(stock_emotes["categories"][2]["first"]))  # Bunny Ears
	_emote_preview_stock(0)
	playing = false
	var seen := {}
	for f in _anim_frames().size():
		frame = f
		_apply_frame()
		seen[str(hand_now)] = true
	print("stock 48 hands seen: ", seen.keys())
	var id := _emote_stock_id()
	var a := _stock_emote_anim(id)
	emote = _emote_new(a["frames"], a["flags"], "stock:%d" % id)
	_emote_refresh()
	_emote_preview_custom()
	ui.e_from.value = 0
	ui.e_to.value = 3
	ui.e_rh.select(1)
	ui.e_lh.select(2)
	ui.e_wp.button_pressed = true
	_emote_apply_hands()
	frame = 2
	_apply_frame()
	print("custom frame 2 hands ", hand_now, " flags 0x%x" % int(emote["flags"][2]), " frame 10 flags 0x%x" % int(emote["flags"][10]))
	emote["category"] = -1
	emote["new_category"] = "Test Moves"
	emote["lore"] = 1
	var ok := _emote_save(out)
	emote = {}
	ok = ok and _emote_open(out)
	print("reopened: ", emote["name"], " / ", emote["new_category"], " lore ", emote["lore"], " frames ", emote["frames"].size(), " flag 2 0x%x" % int(emote["flags"][2]))
	get_tree().quit(0 if ok else 1)
