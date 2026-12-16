extends RefCounted
# Mesh files -> MeshItems (LP2 space: cm, Y-up, counter-clockwise triangles, top-left UV origin).
# glTF / GLB / FBX go through Godot's own loaders (metres -> cm), OBJ is read here (units as written; files from
# Blender are in metres, so OBJs under 5 units tall are scaled by 100 too). An OBJ comes in as one mesh, whatever
# its objects and groups (select islands / Split to new mesh to take pieces apart).

const MeshItem := preload("res://meshitem.gd")


static func load_file(path: String, mirror := true) -> Array:
	# mirror: modelling software is right-handed (a character's left is +X there), LP2 left-handed (left is -X), so
	# meshes are mirrored in X on the way in. Off for files already in game space (LP1 rips with an .lp2rig.json).
	var ext := path.get_extension().to_lower()
	var items: Array
	if ext == "obj":
		items = _load_obj(path)
	elif ext in ["gltf", "glb", "fbx"]:
		items = _load_scene(path, ext)
	else:
		return []
	for it in items:
		it.source = path
		if mirror:
			mirror_x(it)
		it.init_tri_data()
	return items


static func mirror_x(it) -> void:
	# x -> -x, with the winding turned so faces stay outward
	for i in it.pos.size():
		it.pos[i].x = -it.pos[i].x
	for i in it.nrm.size():
		it.nrm[i].x = -it.nrm[i].x
	for i in range(0, it.tris.size(), 3):
		var b: int = it.tris[i + 1]
		it.tris[i + 1] = it.tris[i + 2]
		it.tris[i + 2] = b


static func _load_scene(path: String, ext: String) -> Array:
	var doc
	var state
	if ext == "fbx":
		if not ClassDB.class_exists("FBXDocument"):
			return []
		doc = ClassDB.instantiate("FBXDocument")
		state = ClassDB.instantiate("FBXState")
	else:
		doc = GLTFDocument.new()
		state = GLTFState.new()
	if doc.append_from_file(path, state) != OK:
		return []
	var root: Node = doc.generate_scene(state)
	if root == null:
		return []
	var out := []
	_collect(root, Transform3D(), out)
	root.free()
	return out


static func _collect(n: Node, parent: Transform3D, out: Array) -> void:
	var t := parent
	if n is Node3D:
		t = parent * (n as Node3D).transform
	var mesh: Mesh = null
	if n is MeshInstance3D:
		mesh = n.mesh
	elif n is ImporterMeshInstance3D and n.mesh:
		mesh = n.mesh.get_mesh()
	if mesh:
		var it := MeshItem.new()
		it.name = n.name
		var cm := Transform3D(Basis().scaled(Vector3(100, 100, 100)), Vector3()) * t
		var nb := cm.basis.inverse().transposed()
		for s in mesh.get_surface_count():
			if mesh.surface_get_primitive_type(s) != Mesh.PRIMITIVE_TRIANGLES:
				continue
			var a := mesh.surface_get_arrays(s)
			var v: PackedVector3Array = a[Mesh.ARRAY_VERTEX]
			var nn = a[Mesh.ARRAY_NORMAL]
			var uu = a[Mesh.ARRAY_TEX_UV]
			var idx = a[Mesh.ARRAY_INDEX]
			var base := it.pos.size()
			for i in v.size():
				it.pos.append(cm * v[i])
				it.nrm.append((nb * nn[i]).normalized() if nn != null and i < nn.size() else Vector3.UP)
				it.uv.append(uu[i] if uu != null and i < uu.size() else Vector2())
			if idx == null or idx.size() == 0:
				idx = PackedInt32Array(range(v.size()))
			for i in range(0, idx.size() - 2, 3):  # Godot's front faces are clockwise
				it.tris.append_array(PackedInt32Array([base + idx[i], base + idx[i + 2], base + idx[i + 1]]))
		if cm.basis.determinant() < 0:
			for i in range(0, it.tris.size(), 3):
				var b := it.tris[i + 1]
				it.tris[i + 1] = it.tris[i + 2]
				it.tris[i + 2] = b
		if it.tris.size():
			out.append(it)
	for c in n.get_children():
		_collect(c, t, out)


static func _load_obj(path: String) -> Array:
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return []
	var vs := PackedVector3Array()
	var vts := PackedVector2Array()
	var vns := PackedVector3Array()
	var items := []
	var it := MeshItem.new()
	it.name = path.get_file().get_basename()
	var keys := {}
	while not f.eof_reached():
		var line := f.get_line().strip_edges()
		if line.begins_with("v "):
			var p := line.split(" ", false)
			vs.append(Vector3(float(p[1]), float(p[2]), float(p[3])))
		elif line.begins_with("vt "):
			var p := line.split(" ", false)
			vts.append(Vector2(float(p[1]), 1.0 - float(p[2])))
		elif line.begins_with("vn "):
			var p := line.split(" ", false)
			vns.append(Vector3(float(p[1]), float(p[2]), float(p[3])))
		elif line.begins_with("o ") and it.tris.is_empty():
			it.name = line.substr(2).strip_edges()   # objects and groups stay in one mesh: it moves and scales as one
		elif line.begins_with("f "):
			var p := line.split(" ", false)
			var poly := []
			for k in range(1, p.size()):
				var key := p[k]
				if not keys.has(key):
					var c := key.split("/")
					var vi := _obj_index(c[0], vs.size())
					keys[key] = it.pos.size()
					it.pos.append(vs[vi])
					it.obj_v.append(vi)
					var ti := _obj_index(c[1], vts.size()) if c.size() > 1 and c[1] != "" else -1
					it.uv.append(vts[ti] if ti >= 0 else Vector2())
					var ni := _obj_index(c[2], vns.size()) if c.size() > 2 and c[2] != "" else -1
					it.nrm.append(vns[ni] if ni >= 0 else Vector3.ZERO)
				poly.append(keys[key])
			for k in range(1, poly.size() - 1):
				it.tris.append_array(PackedInt32Array([poly[0], poly[k], poly[k + 1]]))
	if it.tris.size():
		items.append(it)
	var lo := INF
	var hi := -INF
	for x in items:
		for v in x.pos:
			lo = min(lo, v.y)
			hi = max(hi, v.y)
	var scale := 100.0 if hi - lo < 5.0 else 1.0
	for x in items:
		var bad := false
		for i in x.pos.size():
			x.pos[i] *= scale
			if x.nrm[i] == Vector3.ZERO:
				bad = true
		if bad:
			x.nrm = PackedVector3Array()  # init_tri_data recalculates
	return items


static func _obj_index(s: String, n: int) -> int:
	var i := int(s)
	return i - 1 if i > 0 else n + i
