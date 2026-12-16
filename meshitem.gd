extends RefCounted
# One imported mesh: its vertices in LP2 space (cm, Y-up) as imported, its own transform on top, and what the app
# adds per triangle (part, mesh group, material, selection) and per vertex (bone weights).
# Triangles are counter-clockwise (glTF / LP2); the display flips them for Godot.

const PARTS := ["", "body", "head", "back", "legs"]

var name := ""
var source := ""
var pos := PackedVector3Array()
var nrm := PackedVector3Array()
var uv := PackedVector2Array()  # top-left origin (glTF)
var tris := PackedInt32Array()
var xform := Transform3D()
var tri_part := PackedByteArray()  # index into PARTS
var tri_group := PackedInt32Array()
var tri_mat := PackedInt32Array()  # template material, -1 = the part's default
var sel := PackedByteArray()
var weights: Array = []  # per vertex {joint (int) or custom bone name (String): weight}
var weld := PackedInt32Array()  # vertices at one position share an id
var obj_v := PackedInt32Array()  # OBJ import: each vertex's position index in the file (rig files); not saved
var visible := true
var node: MeshInstance3D
var _wp := PackedVector3Array()
var _wp_ok := false


func tri_count() -> int:
	return tris.size() / 3


func init_tri_data() -> void:
	var n := tri_count()
	tri_part.resize(n)
	tri_part.fill(0)
	tri_group.resize(n)
	tri_group.fill(0)
	tri_mat.resize(n)
	tri_mat.fill(-1)
	sel.resize(n)
	sel.fill(0)
	weights = []
	for i in pos.size():
		weights.append({})
	if nrm.size() != pos.size():
		recalc_normals()
	if uv.size() != pos.size():
		uv.resize(pos.size())
	build_weld()


func build_weld() -> void:
	var ids := {}
	weld.resize(pos.size())
	for i in pos.size():
		var k := Vector3i((pos[i] * 100.0).round())
		if not ids.has(k):
			ids[k] = ids.size()
		weld[i] = ids[k]
	_wp_ok = false


func recalc_normals() -> void:
	nrm.resize(pos.size())
	var acc := {}
	for t in tri_count():
		var a := tris[t * 3]
		var b := tris[t * 3 + 1]
		var c := tris[t * 3 + 2]
		var n := (pos[b] - pos[a]).cross(pos[c] - pos[a])
		for i in [a, b, c]:
			var k := Vector3i((pos[i] * 100.0).round())
			acc[k] = acc.get(k, Vector3()) + n
	for i in pos.size():
		var v: Vector3 = acc.get(Vector3i((pos[i] * 100.0).round()), Vector3.UP)
		nrm[i] = v.normalized() if v.length() > 1e-9 else Vector3.UP


func invalidate() -> void:
	_wp_ok = false


func world_pos() -> PackedVector3Array:
	if not _wp_ok:
		_wp.resize(pos.size())
		for i in pos.size():
			_wp[i] = xform * pos[i]
		_wp_ok = true
	return _wp


func world_nrm() -> PackedVector3Array:
	var b := xform.basis.inverse().transposed()
	var out := PackedVector3Array()
	out.resize(nrm.size())
	for i in nrm.size():
		out[i] = (b * nrm[i]).normalized()
	return out


func selected_count() -> int:
	return sel.count(1)


func selected_verts() -> Dictionary:
	var out := {}
	for t in tri_count():
		if sel[t]:
			for k in 3:
				out[tris[t * 3 + k]] = true
	return out


func neighbours() -> Dictionary:
	# weld id -> {weld id: true} over triangle edges
	var out := {}
	for t in tri_count():
		for k in 3:
			var a := weld[tris[t * 3 + k]]
			var b := weld[tris[t * 3 + (k + 1) % 3]]
			if not out.has(a):
				out[a] = {}
			if not out.has(b):
				out[b] = {}
			out[a][b] = true
			out[b][a] = true
	return out


func set_tri_selected(t: int, value: int) -> bool:
	# one triangle; true when it changed
	if sel[t] == value:
		return false
	sel[t] = value
	return true


func select_island(seed_tri: int, value: int, hidden: Array = []) -> void:
	# every triangle joined to seed_tri through shared positions (not crossing parts flagged in hidden)
	var by_weld := {}
	for t in tri_count():
		if hidden.size() and hidden[tri_part[t]]:
			continue
		for k in 3:
			var w := weld[tris[t * 3 + k]]
			if not by_weld.has(w):
				by_weld[w] = []
			by_weld[w].append(t)
	var seen := {seed_tri: true}
	var stack := [seed_tri]
	while stack.size():
		var t: int = stack.pop_back()
		sel[t] = value
		for k in 3:
			for o in by_weld[weld[tris[t * 3 + k]]]:
				if not seen.has(o):
					seen[o] = true
					stack.append(o)


func grow_selection(hidden: Array = []) -> void:
	var ws := {}
	for t in tri_count():
		if sel[t]:
			for k in 3:
				ws[weld[tris[t * 3 + k]]] = true
	for t in tri_count():
		if hidden.size() and hidden[tri_part[t]]:
			continue
		for k in 3:
			if ws.has(weld[tris[t * 3 + k]]):
				sel[t] = 1
				break


func split_selected() -> RefCounted:
	# moves the selected triangles into a new item (same transform)
	var out = get_script().new()
	out.name = name + "_split"
	out.source = source
	out.xform = xform
	var remap := {}
	var keep := PackedInt32Array()
	var keep_t := []
	var moved_t := []
	for t in tri_count():
		(moved_t if sel[t] else keep_t).append(t)
	if moved_t.is_empty() or keep_t.is_empty():
		return null
	for t in moved_t:
		for k in 3:
			var i := tris[t * 3 + k]
			if not remap.has(i):
				remap[i] = out.pos.size()
				out.pos.append(pos[i])
				out.nrm.append(nrm[i])
				out.uv.append(uv[i])
				out.weights.append(weights[i].duplicate())
			out.tris.append(remap[i])
		out.tri_part.append(tri_part[t])
		out.tri_group.append(tri_group[t])
		out.tri_mat.append(tri_mat[t])
		out.sel.append(0)
	_keep_tris(keep_t)
	out.build_weld()
	return out


func delete_selected() -> void:
	var keep_t := []
	for t in tri_count():
		if not sel[t]:
			keep_t.append(t)
	_keep_tris(keep_t)


func _keep_tris(keep_t: Array) -> void:
	var remap := {}
	var np := PackedVector3Array()
	var nn := PackedVector3Array()
	var nu := PackedVector2Array()
	var nw := []
	var nt := PackedInt32Array()
	var p2 := PackedByteArray()
	var g2 := PackedInt32Array()
	var m2 := PackedInt32Array()
	for t in keep_t:
		for k in 3:
			var i := tris[t * 3 + k]
			if not remap.has(i):
				remap[i] = np.size()
				np.append(pos[i])
				nn.append(nrm[i])
				nu.append(uv[i])
				nw.append(weights[i])
			nt.append(remap[i])
		p2.append(tri_part[t])
		g2.append(tri_group[t])
		m2.append(tri_mat[t])
	pos = np
	nrm = nn
	uv = nu
	weights = nw
	tris = nt
	tri_part = p2
	tri_group = g2
	tri_mat = m2
	sel = PackedByteArray()
	sel.resize(tri_count())
	sel.fill(0)
	build_weld()


func apply_transform() -> void:
	# bakes xform into the vertices
	var nb := xform.basis.inverse().transposed()
	for i in pos.size():
		pos[i] = xform * pos[i]
		nrm[i] = (nb * nrm[i]).normalized()
	if xform.basis.determinant() < 0:
		for t in tri_count():
			var b := tris[t * 3 + 1]
			tris[t * 3 + 1] = tris[t * 3 + 2]
			tris[t * 3 + 2] = b
	xform = Transform3D()
	build_weld()


# ---------------------------------------------------------------- files

static func _key_out(k) -> Variant:
	return k


static func _key_in(k) -> Variant:
	return k if k is String else int(k)


func to_dict() -> Dictionary:
	var w := []
	for d in weights:
		var e := []
		for k in d:
			e.append([_key_out(k), snappedf(d[k], 0.0001)])
		w.append(e)
	var b := xform.basis
	return {"name": name, "source": source, "visible": visible,
		"xform": [b.x.x, b.x.y, b.x.z, b.y.x, b.y.y, b.y.z, b.z.x, b.z.y, b.z.z, xform.origin.x, xform.origin.y, xform.origin.z],
		"pos": _flat3(pos), "nrm": _flat3(nrm), "uv": _flat2(uv), "tris": Array(tris),
		"tri_part": Array(tri_part), "tri_group": Array(tri_group), "tri_mat": Array(tri_mat), "weights": w}


func from_dict(d: Dictionary) -> void:
	name = d.get("name", "mesh")
	source = d.get("source", "")
	visible = d.get("visible", true)
	var x: Array = d["xform"]
	xform = Transform3D(Basis(Vector3(x[0], x[1], x[2]), Vector3(x[3], x[4], x[5]), Vector3(x[6], x[7], x[8])), Vector3(x[9], x[10], x[11]))
	pos = _unflat3(d["pos"])
	nrm = _unflat3(d["nrm"])
	uv = PackedVector2Array()
	var u: Array = d["uv"]
	for i in range(0, u.size(), 2):
		uv.append(Vector2(u[i], u[i + 1]))
	tris = PackedInt32Array(d["tris"])
	init_tri_data()
	tri_part = PackedByteArray(d["tri_part"])
	tri_group = PackedInt32Array(d["tri_group"])
	tri_mat = PackedInt32Array(d["tri_mat"])
	weights = []
	for e in d["weights"]:
		var w := {}
		for kw in e:
			w[_key_in(kw[0])] = float(kw[1])
		weights.append(w)


func export_dict() -> Dictionary:
	# what tools/export.py reads: transform applied, part names, weights as [[joint or name, w]]
	var wp := world_pos()
	var wn := world_nrm()
	var flip := xform.basis.determinant() < 0
	var t := []
	for i in tri_count():
		var a := tris[i * 3]
		var b := tris[i * 3 + 1]
		var c := tris[i * 3 + 2]
		t.append([a, c, b] if flip else [a, b, c])
	var w := []
	for d in weights:
		var e := []
		for k in d:
			if d[k] > 0.0:
				e.append([k, d[k]])
		w.append(e)
	var parts := []
	for p in tri_part:
		parts.append(PARTS[p])
	var p3 := []
	var n3 := []
	var u2 := []
	for i in wp.size():
		p3.append([wp[i].x, wp[i].y, wp[i].z])
		n3.append([wn[i].x, wn[i].y, wn[i].z])
		u2.append([uv[i].x, uv[i].y])
	return {"name": name, "positions": p3, "normals": n3, "uvs": u2, "tris": t, "tri_part": parts,
		"tri_group": Array(tri_group), "tri_mat": Array(tri_mat), "weights": w}


static func _flat3(a: PackedVector3Array) -> Array:
	var out := []
	for v in a:
		out.append_array([snappedf(v.x, 0.0001), snappedf(v.y, 0.0001), snappedf(v.z, 0.0001)])
	return out


static func _flat2(a: PackedVector2Array) -> Array:
	var out := []
	for v in a:
		out.append_array([snappedf(v.x, 0.00001), snappedf(v.y, 0.00001)])
	return out


static func _unflat3(a: Array) -> PackedVector3Array:
	var out := PackedVector3Array()
	for i in range(0, a.size(), 3):
		out.append(Vector3(a[i], a[i + 1], a[i + 2]))
	return out
