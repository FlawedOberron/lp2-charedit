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
const HAND_POSES := [["Grip, -X hand", 200], ["Grip, +X hand", 201], ["Open, -X hand", 202], ["Open, +X hand", 203],
	["Fist, +X hand", 204], ["Peace, +X hand", 205], ["Point, +X hand", 206], ["Thumb, +X hand", 207]]
const STOCK_HAND_SHOW := [["Grip", 200, 201], ["Open", 202, 203], ["Fist", 200, 204], ["Peace", 200, 205],
	["Point", 200, 206], ["Thumb", 200, 207], ["Hidden", -1, -1]]
const TEX_ROLES := ["BM_A", "BM_B", "BM_C", "BM_D", "NM", "MM"]
const FACTIONS := ["ALL", "RND", "FJ", "SPE", "NEV", "FF"]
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
var pose_mode := false  # the skeleton shows the pose and the meshes are taken as posed (bound to it)
var pose_skin: Skin  # binds at the posed skeleton: the meshes render where they are
var pose_drag := Vector2()
var items: Array = []
var cur_item := -1
var cur_bone: Variant = 9
var meta := {"id": "", "name": "", "faction": "ALL", "description": "", "colours": ""}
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
var tool := 0  # 0 brush, 1 joined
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

# animation
var playing := false
var motion_idx := -1
var frame := 0.0
var anim_speed := 1.0

# ui
var ui := {}
var status: Label
var overlay: Control
var dialogs := {}


func _ready() -> void:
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
	elif args.size() >= 3 and args[0] == "--test-blend":
		_test_blend(args[1], args[2], args.slice(3))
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
	for s in SLOTS.slice(1):
		var d = _load_json("res://data/stock_%s.json" % s)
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
	var m = _load_json("res://data/motions.json")
	motions = m if m else []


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
	if motion_idx >= 0:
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
		var d: Dictionary = stock[s]
		var hp: Array = STOCK_HAND_SHOW[stock_hand_pose]
		var p: Array = d["positions"]
		var verts := PackedVector3Array()
		var bones := PackedInt32Array()
		var wts := PackedFloat32Array()
		for i in p.size():
			verts.append(_v3(p[i]))
			var ws: Array = d["weights"][i]
			for k in 4:
				if k < ws.size():
					bones.append(max(0, _bone_index(int(ws[k][0]))))
					wts.append(ws[k][1])
				else:
					bones.append(0)
					wts.append(0.0)
		var idx := PackedInt32Array()
		var tris: Array = d["triangles"]
		var groups: Array = d["groups"]
		for t in tris.size():
			var g := int(groups[t])
			if g >= 200 and g <= 207 and g != hp[1] and g != hp[2]:
				continue
			idx.append_array(PackedInt32Array([tris[t][0], tris[t][2], tris[t][1]]))
		var nrm := PackedVector3Array()
		nrm.resize(verts.size())
		for t in range(0, idx.size(), 3):
			var n := (verts[idx[t + 2]] - verts[idx[t]]).cross(verts[idx[t + 1]] - verts[idx[t]])
			for k in 3:
				nrm[idx[t + k]] += n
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
		am.surface_set_material(0, stock_mat)
		stock_nodes[s].mesh = am
		stock_nodes[s].skin = skin
		stock_nodes[s].visible = stock_visible[s]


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
		buckets[it.tri_part[t]].append(t)
	var order := [0, 1, 2] if it.xform.basis.determinant() < 0 else [0, 2, 1]
	var am := ArrayMesh.new()
	for s in 5:
		if buckets[s].is_empty():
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
	if playing and motion_idx >= 0:
		var n: int = motions[motion_idx]["frames"].size()
		frame = fmod(frame + delta * 30.0 * anim_speed, n)
		_apply_frame()
		updating = true
		ui.frame.value = frame
		updating = false
	_draw_bones()
	overlay.queue_redraw()


func _apply_frame() -> void:
	if motion_idx < 0:
		return
	var frames: Array = motions[motion_idx]["frames"]
	var f: Dictionary = frames[clampi(int(frame), 0, frames.size() - 1)]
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


func _toggle_play() -> void:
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
	_row(v, "", [_btn("Fit stock height", _fit_height, "Scale so the mesh is as tall as the stock character"),
		_btn("Stand on floor", _stand, "Centre on X/Z and put the lowest point level with the stock feet"),
		_btn("Mirror X", func(): _set_xf(2, 0, -ui.t_scl[0].value))])
	_head(v, "Stock reference")
	var h := HBoxContainer.new()
	for s in SLOTS.slice(1):
		var ss: String = s
		h.add_child(_check(s.capitalize(), true, func(val):
			stock_visible[ss] = val
			if stock_nodes.has(ss):
				stock_nodes[ss].visible = val))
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
	_note(v, "The stock 2900 parts (Femmes Fatales) on the game skeleton. Characters face +Z (the blue line on the floor).")


func _apply_xf() -> void:
	if _item():
		_item().apply_transform()
		dirty[_item()] = true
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
	it.xform = Transform3D(Basis.from_euler(r * (PI / 180.0)) * Basis.from_scale(s), p)
	it.invalidate()
	dirty[it] = true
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
	var wp: PackedVector3Array = it.world_pos()
	var bb := AABB(wp[0], Vector3())
	for p in wp:
		bb = bb.expand(p)
	return bb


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
	var got := Importer.load_file(path)
	if got.is_empty():
		_status("Nothing imported from %s (glb, gltf, fbx or obj with triangles)" % path)
		return
	for it in got:
		items.append(it)
		dirty[it] = true
	cur_item = items.size() - got.size()
	_refresh_items()
	_refresh_item_ui()
	var n := 0
	for it in got:
		n += it.tri_count()
	_status("Imported %d mesh(es), %d triangles from %s. Next: fit it (Mesh), cut it into parts (Parts)." % [got.size(), n, path.get_file()])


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
	_row(v, "Tool", [_option(["Brush", "Joined (click)"], func(i): tool = i)])
	_row(v, "Brush size", [_slider(4, 200, 1, brush_radius, func(val): brush_radius = val)])
	_note(v, "LMB selects, Ctrl+LMB deselects. Joined: every face connected to the clicked one.")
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
	_note(v, "Replacing hands: select your hand faces, set them to the pose they are modelled in. Poses you don't author keep the stock hands (Character > Body > keep stock hands). Grip and Open need both hands; the others are the +X hand only.")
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
			it.sel[t] = (1 - it.sel[t]) if val < 0 else val)


func _grow() -> void:
	_for_items(func(it): it.grow_selection())


func _select_part(p: int) -> void:
	_for_items(func(it):
		for t in it.tri_count():
			if it.tri_part[t] == p:
				it.sel[t] = 1)


func _sel_tris(it) -> Array:
	# the selected triangles, or all when nothing anywhere is selected
	var all := not _any_selected()
	var out := []
	for t in it.tri_count():
		if all or it.sel[t]:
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
		for k in 3:
			ui.pose_rot[k].value = snappedf(rad_to_deg(e[k]), 0.1)
			ui.pose_rot[k].editable = pose_mode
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
			if it.sel[t] == val:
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
		var changed := false
		for i in wp.size():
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
		elif first:
			var h := _pick_tri(p)
			if h[0] != null:
				h[0].select_island(h[1], 0 if ctrl else 1)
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
	pose_mode = false
	cur_item = -1
	cur_bone = 9
	project_path = ""
	meta = {"id": "", "name": "", "faction": "ALL", "description": "", "colours": ""}
	_ready_parts()
	_rebuild_skeleton()
	_refresh_all_ui()


func _ready_parts() -> void:
	for s in SLOTS.slice(1):
		parts_cfg[s] = {"mat": 0, "effects": "none", "spec_power": null, "spec_colour": null, "mm_channel": 0,
			"flip_green": false, "textures": {}, "keep_stock_hands": true, "weapon_offset": [0.0, 0.0, 0.0], "preview_letter": "A"}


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
	var d := {"format": "lp2char", "version": 1, "meta": meta, "parts": parts_cfg, "bones": _bones_out(), "meshes": m,
		"export_dir": export_dir, "pose": po, "pose_mode": pose_mode}
	var f := FileAccess.open(path, FileAccess.WRITE)
	if f == null:
		_status("Can't write %s" % path)
		return
	f.store_string(JSON.stringify(d))
	project_path = path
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
	pose_mode = d.get("pose_mode", false)
	cur_item = 0 if items.size() else -1
	_rebuild_skeleton()
	_refresh_all_ui()
	_status("Opened %s" % path)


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
		"colours": meta["colours"], "parts": parts_cfg, "bones": _bones_out(), "meshes": m}


func _export(dir: String) -> String:
	export_dir = dir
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
	_status("Pose mode on: click a joint and drag to turn it." if on else "Pose mode off: the skeleton is back at rest (the pose is kept).")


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
	else:
		pose.erase(cur_bone)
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
	if pose.is_empty():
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
