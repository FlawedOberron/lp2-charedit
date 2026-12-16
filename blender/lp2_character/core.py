"""Scene <-> LP2. Blender is the normal way round here: metres, Z up, the character faces -Y and its left is +X.
LP2 is cm, Y up, facing +Z, left at -X (left-handed), so the conversion is a mirror and every triangle's winding
is reversed on the way in and out. The rig object's origin is LP2's bind-space origin (the pelvis); it sits at the
stock sole height so the feet stand on the grid."""
import os
import re
import uuid

import bpy
import numpy as np
from mathutils import Matrix, Vector

from . import gamedata, libs

PARTS = ["body", "head", "back", "legs"]
# hand pose meshes: name -> mesh group (export.py HAND_GROUPS; charedit main.gd HAND_POSES). Grip and Open exist for
# both hands, the other poses for the right hand only.
HANDS = [("LHand_Grip", 200), ("RHand_Grip", 201), ("LHand_Open", 202), ("RHand_Open", 203),
         ("RHand_Fist", 204), ("RHand_Peace", 205), ("RHand_Point", 206), ("RHand_Thumb", 207)]
HAND_GROUP = {n.lower(): g for n, g in HANDS}
MAX_INFLUENCES = 4  # lp2model keeps the 4 largest
NO_DEFORM = {100, 101}  # attachment points
RIG_NAME = "LP2_rig"


# ---------------------------------------------------------------- space

def to_bl(p):
    return Vector((-p[0] / 100.0, -p[2] / 100.0, p[1] / 100.0))


def to_lp2(v):
    return (-v[0] * 100.0, v[2] * 100.0, -v[1] * 100.0)


def dir_to_lp2(v):
    return (-v[0], v[2], -v[1])


def base_name(n):
    return re.sub(r"\.\d{3}$", "", n)


# ---------------------------------------------------------------- the set's collections

def set_of(col):
    """the LPC set collection a collection belongs to (itself or a parent), or None"""
    if col is None:
        return None
    if col.lp2.role == "SET":
        return col
    for c in bpy.data.collections:
        if c.lp2.role == "SET" and col.name in c.children_recursive:
            return c
    return None


def active_set(context):
    ob = context.active_object
    if ob is not None:
        for c in ob.users_collection:
            s = set_of(c)
            if s is not None:
                return s
    s = set_of(context.collection)
    if s is not None:
        return s
    for c in context.scene.collection.children_recursive:
        if c.lp2.role == "SET":
            return c
    return None


def part_collection(set_col, slot):
    for c in set_col.children_recursive:
        if c.lp2.role == "PART" and c.lp2.slot == slot.upper():
            return c
    return None


def rig_of(set_col):
    for ob in set_col.all_objects:
        if ob.type == "ARMATURE" and ob.get("lp2_rig"):
            return ob
    return None


def cache_dir():
    try:
        return bpy.utils.extension_path_user(__package__, path="", create=True)
    except (ValueError, AttributeError):  # not installed as an extension (running from the checkout)
        d = os.path.join(bpy.utils.user_resource("DATAFILES"), "lp2_character")
        os.makedirs(d, exist_ok=True)
        return d


# ---------------------------------------------------------------- building

def _tail(j, heads, parent, kids):
    """a bone tail in LP2 cm: the export only reads heads, this is for the view and weight painting"""
    h = np.array(heads[j])
    fixed = {0: (0, 0, 15), 1: (0, -12, 0), 11: (0, 18, 0), 4: (0, -10, 15), 7: (0, -10, 15),
             100: (0, 0, -8), 101: (0, 6, 0)}
    prefer = {8: 9, 9: 10, 10: 11}
    if j in prefer and prefer[j] in heads:
        t = np.array(heads[prefer[j]])
    elif j in fixed:
        t = h + fixed[j]
    else:
        core = [k for k in kids.get(j, []) if k < 100 and np.linalg.norm(np.array(heads[k]) - h) > 1.0]
        if len(core) == 1:
            t = np.array(heads[core[0]])
        else:
            p = parent.get(j)
            d = h - np.array(heads[p]) if p is not None else np.zeros(3)
            n = np.linalg.norm(d)
            t = h + (d / n * 6.0 if n > 1e-3 else np.array([0, 6.0, 0]))
    if np.linalg.norm(t - h) < 0.5:
        t = h + (0, 5.0, 0)
    return t


def sole_height(cache, series):
    """LP2 bind space puts the pelvis at the origin; the stock legs' lowest point is the floor"""
    ys = [p[1] for p in gamedata.stock(cache, "legs", series)["positions"]]
    return -min(ys) / 100.0 if ys else 1.13


def build_rig(context, set_col, cache, series):
    sk = gamedata.load(cache, "skeleton.json")
    heads = {d["joint"]: d["world"][12:15] for d in sk}
    parent = {d["joint"]: d["parent"] for d in sk if d["parent"] is not None}
    kids = {}
    for j, p in parent.items():
        kids.setdefault(p, []).append(j)
    arm = bpy.data.armatures.new(RIG_NAME)
    arm.display_type = "OCTAHEDRAL"
    rig = bpy.data.objects.new(RIG_NAME, arm)
    rig["lp2_rig"] = True
    rig.show_in_front = True
    rig.location = (0.0, 0.0, sole_height(cache, series))
    set_col.objects.link(rig)
    view = context.view_layer
    prev_active = view.objects.active
    view.objects.active = rig
    bpy.ops.object.mode_set(mode="EDIT")
    names = {}
    for d in sk:
        j = d["joint"]
        eb = arm.edit_bones.new(d["name"])
        eb.head = to_bl(heads[j])
        eb.tail = to_bl(_tail(j, heads, parent, kids))
        eb.use_deform = j not in NO_DEFORM
        if d["parent"] is not None:
            eb.parent = arm.edit_bones[names[d["parent"]]]
            eb.use_connect = False
        names[j] = eb.name
    bpy.ops.object.mode_set(mode="OBJECT")
    for d in sk:
        arm.bones[names[d["joint"]]]["lp2_joint"] = d["joint"]
    view.objects.active = prev_active or rig
    return rig


def _mesh_object(name, pos, tris, uvs, weights, rig, col, bone_names):
    """an LP2-space mesh (pos cm, tris, uvs v-up, weights [[joint, w]]) as a Blender object skinned to rig"""
    me = bpy.data.meshes.new(name)
    me.from_pydata([to_bl(p) for p in pos], [], [(a, c, b) for a, b, c in tris])
    if uvs:
        layer = me.uv_layers.new(name="UVMap")
        flat = np.array([uvs[i] for t in me.polygons for i in t.vertices], dtype=np.float32).reshape(-1)
        layer.data.foreach_set("uv", flat)
    me.shade_smooth()
    me.update()
    ob = bpy.data.objects.new(name, me)
    col.objects.link(ob)
    ob.parent = rig
    groups = {}
    for i, ws in enumerate(weights):
        for j, w in ws:
            bn = bone_names.get(int(j))
            if bn is None or w <= 0:
                continue
            g = groups.get(bn) or ob.vertex_groups.new(name=bn)
            groups[bn] = g
            g.add([i], float(w), "REPLACE")
    mod = ob.modifiers.new("Armature", "ARMATURE")
    mod.object = rig
    return ob


def _subset(data, keep):
    """the triangles keep(index) picks, with their own compact vertex list"""
    tris = [t for i, t in enumerate(data["triangles"]) if keep(i)]
    used = sorted({k for t in tris for k in t})
    m = {k: i for i, k in enumerate(used)}
    uvs = data.get("uvs")
    return ([data["positions"][k] for k in used], [tuple(m[k] for k in t) for t in tris],
            [uvs[k] for k in used] if uvs else None, [data["weights"][k] for k in used])


def bone_names_of(rig):
    return {int(b["lp2_joint"]): b.name for b in rig.data.bones if "lp2_joint" in b}


def add_stock_hands(set_col, rig, cache, series):
    body = gamedata.stock(cache, "body", series)
    col = part_collection(set_col, "body")
    names = bone_names_of(rig)
    made = []
    for name, g in HANDS:
        pos, tris, uvs, wts = _subset(body, lambda i: body["groups"][i] == g)
        if not tris:
            continue
        ob = _mesh_object(name, pos, tris, uvs, wts, rig, col, names)
        made.append(ob)
    return made


def add_reference(set_col, rig, cache, series, with_hands):
    col = bpy.data.collections.new("LP2_reference")
    col.lp2.role = "REFERENCE"
    set_col.children.link(col)
    names = bone_names_of(rig)
    for slot in PARTS:
        d = gamedata.stock(cache, slot, series)
        show = {200, 201} if with_hands else set()
        pos, tris, uvs, wts = _subset(d, lambda i: d["groups"][i] < 200 or d["groups"][i] in show)
        if not tris:
            continue
        ob = _mesh_object(f"ref_{slot}", pos, tris, uvs, wts, rig, col, names)
        ob["lp2_reference"] = True
        ob.display_type = "WIRE"
        ob.hide_select = True
    return col


def new_set(context, set_id, name, faction, series, hands=True, reference=True):
    cache = cache_dir()
    if not gamedata.have(cache, series):
        raise RuntimeError("No game data for this template yet: set the game folder in the add-on preferences and press Bake")
    col = bpy.data.collections.new(f"LPC_{set_id}")
    context.scene.collection.children.link(col)
    p = col.lp2
    p.role = "SET"
    p.set_id, p.display_name, p.faction, p.template = set_id, name, faction, series
    for slot in PARTS:
        c = bpy.data.collections.new(slot)
        c.lp2.role = "PART"
        c.lp2.slot = slot.upper()
        col.children.link(c)
    rig = build_rig(context, col, cache, series)
    if hands:
        add_stock_hands(col, rig, cache, series)
    if reference:
        add_reference(col, rig, cache, series, with_hands=not hands)
    return col


# ---------------------------------------------------------------- scene -> charedit project

class SceneError(Exception):
    pass


def _std_joints(rig):
    return {b.name: int(b["lp2_joint"]) for b in rig.data.bones if "lp2_joint" in b}


def _group_target(name, std, customs, B):
    """vertex group name -> stock joint id, custom bone name, or None"""
    if name in std:
        return std[name]
    if name in customs:
        return name
    j = B.joint_of(name)
    return j if j is not None else None


def export_objects(set_col):
    out = []
    for slot in PARTS:
        pc = part_collection(set_col, slot)
        if pc is None:
            continue
        for ob in pc.all_objects:  # render-disabled (camera icon) meshes are left out
            if ob.type == "MESH" and not ob.get("lp2_reference") and not ob.hide_render:
                out.append((slot, ob))
    return out


def mesh_group(ob):
    g = HAND_GROUP.get(base_name(ob.name).lower())
    if g is not None:
        return g
    if "lp2_group" in ob:
        return int(ob["lp2_group"])
    m = re.search(r"_g(\d+)$", base_name(ob.name))
    return int(m.group(1)) if m else 0


def build_project(context, set_col, report=None):
    """the set as a charedit project dict (tools/export.py input). report: list collecting warnings"""
    report = report if report is not None else []
    B = libs.tools_module("lp2bones")
    rig = rig_of(set_col)
    if rig is None:
        raise SceneError(f"{set_col.name}: no LP2 rig (make the set with New Character)")
    std = _std_joints(rig)
    customs = {b.name: b for b in rig.data.bones if "lp2_joint" not in b}
    rig_inv = rig.matrix_world.inverted()
    bones = []
    for n, b in customs.items():
        p = b.parent
        if p is None:
            raise SceneError(f"custom bone {n} has no parent: parent it to a rig bone")
        bones.append(dict(name=n, parent=std[p.name] if p.name in std else p.name, head=to_lp2(b.head_local),
                          chain=bool(getattr(b, "lp2_chain", False)), radius=float(getattr(b, "lp2_radius", 0.0))))
    sp = set_col.lp2
    parts = {}
    for slot in PARTS:
        pc = part_collection(set_col, slot)
        if pc is None:
            continue
        q = pc.lp2
        cfg = dict(mat=q.mat, effects="template" if q.keep_effects else "none", lore=int(q.lore),
                   spec_power=q.spec_power if q.use_spec_power else None,
                   spec_colour=q.spec_colour if q.use_spec_colour else None,
                   keep_stock_hands=q.keep_stock_hands,
                   textures={r: bpy.path.abspath(getattr(q, "tex_" + r.lower())) for r in libs_tex_roles()
                             if getattr(q, "tex_" + r.lower())})
        if slot == "back":
            cfg["weapon_offset"] = [q.weapon_offset[0], q.weapon_offset[1], q.weapon_offset[2]]
        parts[slot] = cfg
    meshes = []
    prev = rig.data.pose_position
    rig.data.pose_position = "REST"
    try:
        context.view_layer.update()
        dg = context.evaluated_depsgraph_get()
        for slot, ob in export_objects(set_col):
            meshes.append(_mesh_dict(ob, slot, dg, rig_inv, std, customs, B, report))
    finally:
        rig.data.pose_position = prev
        context.view_layer.update()
    # export.py replaces a whole part: hands alone would leave a body with no torso, so they need a body mesh too
    body = [m for m in meshes if m["tri_part"][0] == "body"]
    if body and all(m["tri_group"][0] >= 200 for m in body):
        meshes = [m for m in meshes if m["tri_part"][0] != "body"]
        report.append("body: only hand meshes, so the stock body (and hands) are kept; hands export with a body mesh")
    if not meshes:
        raise SceneError("nothing to export: put meshes in the set's body / head / back / legs collections")
    return dict(id=sp.set_id, name=sp.display_name, faction=sp.faction, description=sp.description,
                colours=sp.colours, uid=sp.uid, version=sp.version, template=sp.template,
                parts=parts, bones=bones, meshes=meshes)


def libs_tex_roles():
    return ["BM_A", "BM_B", "BM_C", "BM_D", "NM", "MM"]


def _mesh_dict(ob, slot, dg, rig_inv, std, customs, B, report):
    group = mesh_group(ob)
    if group >= 200 and slot != "body":
        report.append(f"{ob.name}: hand meshes belong to the body part, exported with it")
        slot = "body"
    ev = ob.evaluated_get(dg)
    me = ev.to_mesh()
    try:
        me.calc_loop_triangles()
        m = rig_inv @ ob.matrix_world
        nm = m.to_3x3().inverted_safe().transposed()
        cn = me.corner_normals
        uvl = me.uv_layers.active.data if me.uv_layers.active else None
        # vertex groups -> targets
        tgt = {}
        unknown = set()
        for vg in ob.vertex_groups:
            t = _group_target(vg.name, std, customs, B)
            if t is None:
                unknown.add(vg.name)
            tgt[vg.index] = t
        vweights, unweighted, over, used_unknown = [], 0, 0, set()
        for v in me.vertices:
            acc = {}
            for g in v.groups:
                if g.weight <= 0:
                    continue
                t = tgt.get(g.group)
                if t is None:
                    if g.group < len(ob.vertex_groups):
                        used_unknown.add(ob.vertex_groups[g.group].name)
                    continue
                acc[t] = acc.get(t, 0.0) + g.weight
            if not acc:
                unweighted += 1
            if len(acc) > MAX_INFLUENCES:
                over += 1
            tot = sum(acc.values()) or 1.0
            vweights.append([[k, w / tot] for k, w in acc.items()])
        used_unknown = sorted(used_unknown)
        if used_unknown:
            report.append(f"{ob.name}: weights on {', '.join(used_unknown)} ignored (no such bone in the LP2 rig)")
        if unweighted:
            raise SceneError(f"{ob.name}: {unweighted} vertices have no weights on the LP2 rig; weight them "
                             f"(Ctrl+P > With Automatic Weights, or paint)")
        if over:
            report.append(f"{ob.name}: {over} vertices have more than {MAX_INFLUENCES} weights; the smallest are dropped")
        keys, pos, nrm, uvs, wts, tris = {}, [], [], [], [], []
        for lt in me.loop_triangles:
            idx = []
            for li, vi in zip(lt.loops, lt.vertices):
                n = (nm @ Vector(cn[li].vector)).normalized()
                uv = tuple(uvl[li].uv) if uvl else (0.0, 0.0)
                k = (vi, round(n.x, 4), round(n.y, 4), round(n.z, 4), round(uv[0], 5), round(uv[1], 5))
                i = keys.get(k)
                if i is None:
                    i = keys[k] = len(pos)
                    pos.append(to_lp2(m @ me.vertices[vi].co))
                    nrm.append(dir_to_lp2(n))
                    uvs.append((uv[0], 1.0 - uv[1]))  # project files hold v down (export.py flips it back)
                    wts.append(vweights[vi])
                idx.append(i)
            tris.append([idx[0], idx[2], idx[1]])  # mirrored space: reverse the winding
        mats = []
        for lt in me.loop_triangles:
            mat = ob.material_slots[lt.material_index].material if lt.material_index < len(ob.material_slots) else None
            mats.append(int(mat["lp2_mat"]) if mat is not None and "lp2_mat" in mat else -1)
        n = len(tris)
        return dict(name=base_name(ob.name), positions=pos, normals=nrm, uvs=uvs, weights=wts, tris=tris,
                    tri_part=[slot] * n, tri_group=[group] * n, tri_mat=mats)
    finally:
        ev.to_mesh_clear()


# ---------------------------------------------------------------- export

def blender_rgba(path, size):
    img = bpy.data.images.load(path, check_existing=False)
    try:
        w, h = img.size
        nw, nh = size(w, h)
        if (nw, nh) != (w, h):
            img.scale(nw, nh)
        px = np.empty(nw * nh * 4, dtype=np.float32)
        img.pixels.foreach_get(px)
        rgba = (px.reshape(nh, nw, 4)[::-1] * 255.0 + 0.5).clip(0, 255).astype(np.uint8)
        return w, h, np.ascontiguousarray(rgba)
    finally:
        bpy.data.images.remove(img)


def export_set(context, set_col, outdir):
    """-> report text. Raises SceneError / the exporter's ExportError."""
    cache = cache_dir()
    sp = set_col.lp2
    if not gamedata.have(cache, sp.template):
        raise SceneError(f"no game data for template {sp.template}: bake it in the add-on preferences")
    warnings = []
    # the set's identity: fixed while the id stays, version bumped per export (the game's Recent Items)
    if not sp.uid or sp.uid_for != sp.set_id:
        sp.uid, sp.uid_for, sp.version = uuid.uuid4().hex, sp.set_id, 0
    proj = build_project(context, set_col, warnings)
    proj["version"] = sp.version + 1
    ex = libs.exporter()
    ex.configure(raw=gamedata.raw_dir(cache), data=gamedata.data_dir(cache), image_loader=blender_rgba)
    text = ex.export(proj, outdir)
    sp.version += 1
    if warnings:
        text += "\n" + "\n".join("  NOTE: " + w for w in warnings)
    return text
