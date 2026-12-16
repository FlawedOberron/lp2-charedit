#!/usr/bin/env python3
"""A .blend file -> what the app needs: meshes in LP2 space with weights on LP2 joints, plus custom bones. Runs inside Blender:

  flatpak run org.blender.Blender -b FILE.blend --python tools/blend_import.py -- OUT.json SKELETON.json LP2_TOOLS [--no-fit]

Steps:
  1. Meshes as Blender shows them (modifiers and shape keys applied), every armature in its rest pose.
  2. Bones -> LP2 joints: the LP2 names first (lp2bones.py), then common rigs' names (Mixamo, Rigify, VRM, CC, Bip01, UE, Unity...),
     then the rig's shape for whatever core joint is still missing (feet are the low ends, hands the far sides, head the top).
     LP2 has one finger joint and no twist or toe bones, so those merge into the joint they belong to. Face bones merge into the head:
     nothing would move them, as the game's motions only drive its own joints.
  3. Extra bones that carry weights become custom bones, under their nearest kept ancestor. Unweighted bones (controls, IK, ends) go.
  4. Facing and side: characters face +Z and their left is -X in LP2. A rig's feet and left / right names say what to turn or mirror.
  5. Fit: the game poses a part from the stock bind pose, so the mesh has to be in that pose or motions distort it. Each joint's
     vertices are moved, rotated and stretched so the rig's joints land on LP2's (scale to the stock height, limbs to the stock
     lengths, an A-pose to LP2's T-pose). --no-fit keeps the shape and only converts the space.
"""
import json
import math
import os
import re
import sys

import bpy
import numpy as np

CUSTOM_MAX = 100  # lp2model.MAX_CUSTOM_BONES
INFLUENCE_MAX = 8

# joint -> the joint its bone points at, for the fit (first one the rig has)
AIM = {8: (9, 10, 11), 9: (10, 11), 10: (11,), 12: (13,), 13: (14,), 14: (15,), 2: (3,), 3: (4,), 5: (6,), 6: (7,), 16: (17,), 17: (18,), 18: (19,)}
# no aim of their own: rotate with this joint, None = stay upright
FOLLOW = {15: 14, 19: 18, 20: 15, 21: 19, 4: None, 7: None, 11: None, 1: None, 0: None}
SIDED = {"thigh": (2, 5), "shin": (3, 6), "foot": (4, 7), "shoulder": (12, 16), "upperarm": (13, 17), "forearm": (14, 18), "hand": (15, 19), "fingers": (20, 21)}
FACE = re.compile(r"(^|[^a-z])(eye|eyes|eyelid|lid|jaw|tongue|teeth|tooth|lip|lips|brow|eyebrow|cheek|nose|nostril|mouth|chin|ear|forehead|temple|upperteeth|lowerteeth)([^a-z]|$)", re.I)
RIGIFY_SPINE = re.compile(r"^((DEF|ORG)[-_.])?spine(\.(\d+))?$")
SKIP = re.compile(r"^(mch|ctrl|ctl|wgt|vis|ik|fk|pole|tgt|target)[-_.]|[-_.](ik|pole|target)([-_.]|$)", re.I)


def log(lines, text):
    lines.append(text)
    print("lp2: " + text)


def to_lp2(v, scale):
    return np.array((v[0], v[2], -v[1])) * 100.0 * scale


# ---------------------------------------------------------------- names

def side_of(name):
    left = bool(re.search(r"(?:^|[._\-\s:])[lL](?:$|[._\-\s\d])|[lL]eft|LEFT|(?<=[a-z])L$", name))
    right = bool(re.search(r"(?:^|[._\-\s:])[rR](?:$|[._\-\s\d])|[rR]ight|RIGHT|(?<=[a-z])R$", name))
    if left != right:
        return "l" if left else "r"
    return None


def strip_name(name):
    s = name.split(":")[-1]
    s = re.sub(r"^(DEF|ORG|CC_Base|CC3|Bip0*1|Bip|ValveBiped\.Bip0*1|J_Bip_[CLR]|J_Sec|mixamorig\d*|Armature|Character\d*|Rig|Bone)[-_. ]", "", s, flags=re.I)
    s = re.sub(r"(left|right)", "", s, flags=re.I)
    s = re.sub(r"(^|[._\-\s])[lLrR](?=$|[._\-\s\d])", "", s)
    s = re.sub(r"[._\-\s]\d+$", "", s)
    return re.sub(r"[._\-\s]", "", s).lower()


def name_rule(raw):
    """(kind, merged): kind is a joint family; merged means it folds into that joint without being its main bone"""
    s = strip_name(raw)
    plain = re.sub(r"\d+$", "", s)
    merged = False
    t = re.sub(r"(twist|roll|bendy|bend|helper|adjust|share)\d*", "", plain)
    if t != plain and t:
        plain, merged = t, True
    if re.match(r"^(hand|l?f?)?(thumb|index|middle|ring|pinky|pinkie|little|finger|fingers)", plain):
        return "fingers", True
    if re.fullmatch(r"(toe|toes|toebase|ball|toe\w*)", plain):
        return "foot", True
    if plain in ("foot", "ankle", "feet"):
        return "foot", merged
    if plain in ("thigh", "upleg", "upperleg", "uleg", "hipjoint"):
        return "thigh", merged
    if plain in ("shin", "calf", "lowerleg", "lleg", "knee", "leg", "lowleg"):
        return "shin", merged
    if plain in ("shoulder", "clavicle", "collar", "collarbone", "scapula"):
        return "shoulder", merged
    if plain in ("upperarm", "uparm", "uarm", "arm", "bicep", "biceps"):
        return "upperarm", merged
    if plain in ("forearm", "lowerarm", "larm", "elbow", "lowarm"):
        return "forearm", merged
    if plain in ("hand", "wrist", "palm"):
        return "hand", merged
    if plain in ("hips", "hip", "pelvis", "cog"):
        return "pelvis", merged
    if plain in ("spine", "abdomen", "waist", "torso", "stomach", "belly", "abdomen2", "lowerback"):
        return "spine", merged
    if plain in ("chest", "upperchest", "ribcage", "thorax", "upperspine", "chestupper"):
        return "chest", merged
    if plain == "neck":
        return "neck", merged
    if plain == "head":
        return "head", merged
    return None, False


class Rig:
    def __init__(self, bones):
        self.bones = bones  # name -> dict(name, parent, head, tail, used)
        self.joint = {}     # bone -> LP2 joint
        self.main = {}      # joint -> its main (shallowest) bone
        self.how = {}       # bone -> "name" / "lp2" / "shape"

    def path(self, name):
        out = []
        while name:
            out.append(name)
            name = self.bones[name]["parent"]
        return out[::-1]

    def depth(self, name):
        return len(self.path(name))

    def above(self, a, b):
        return a in self.path(b) and a != b

    def set(self, bone, joint, how):
        self.joint[bone] = joint
        self.how[bone] = how
        cur = self.main.get(joint)
        if cur is None or self.depth(bone) < self.depth(cur):
            self.main[joint] = bone


def map_names(rig, B, lines):
    used = [n for n, b in rig.bones.items() if b["used"]]
    pool = set()
    for n in used:  # an unweighted neck or hip between weighted bones still says where that joint is
        pool.update(rig.path(n))
    pool = [n for n in rig.bones if n in pool] or [n for n, b in rig.bones.items() if b["deform"]] or list(rig.bones)
    rigify = [n for n in pool if RIGIFY_SPINE.match(n)]
    rigify = rigify if len({RIGIFY_SPINE.match(n).group(4) for n in rigify}) >= 4 else []
    pool_names = [n for n in pool if n not in rigify]
    # 1: LP2's own. Names that are also ordinary words ("head", "spine") count here too: same meaning.
    pending = []
    for n in pool_names:
        if SKIP.search(n):
            continue
        j = B.joint_of(n)
        if j is None:
            j = B.joint_of(re.sub(r"^(DEF|ORG)[-_.]", "", n))
        if j is not None and j in B.JOINTS:
            rig.set(n, j, "lp2")
        else:
            pending.append(n)
    # 2: other rigs' names
    spines, sided_unknown = [], []
    for n in pending:
        if SKIP.search(n):
            continue
        kind, merged = name_rule(n)
        if kind is None:
            continue
        if kind in SIDED:
            side = side_of(n)
            if side is None:
                sided_unknown.append((n, kind))
                continue
            rig.set(n, SIDED[kind][0 if side == "l" else 1], "name")
        elif kind in ("spine", "chest"):
            spines.append((n, kind))
        elif kind == "pelvis":
            rig.set(n, 1, "name")
        elif kind == "neck":
            rig.set(n, 10, "name")
        elif kind == "head":
            rig.set(n, 11, "name")
    # a side from the position, for names without one (Blender's own convention: +X is the character's left)
    for n, kind in sided_unknown:
        rig.set(n, SIDED[kind][0 if rig.bones[n]["head"][0] > 0 else 1], "name")
    if rigify:
        rigify_spine(rig, rigify)
    resolve_spine(rig, spines)
    return pool


def rigify_spine(rig, names):
    """Rigify numbers one chain from hips to head: spine = hips, the numbers up to where the shoulders hang = spine and chest, then neck and head"""
    number = lambda n: int(RIGIFY_SPINE.match(n).group(4) or 0)
    top = 3
    arm = next((rig.main[j] for j in (12, 16, 13, 17) if j in rig.main), None)
    if arm:
        on = [number(n) for n in rig.path(arm) if n in names]
        top = max(on) if on else top
    last = max(number(n) for n in names)
    for n in names:
        i = number(n)
        rig.set(n, 1 if i == 0 else 8 if i < top else 9 if i == top else 11 if i == last else 10, "name")


def resolve_spine(rig, spines):
    """Spine, Spine1, Spine2, Chest... -> LP2's spine and chest: the last one before the shoulders is the chest, the rest the spine"""
    if not spines:
        return
    spines.sort(key=lambda s: rig.depth(s[0]))
    arm = next((rig.main[j] for j in (12, 13, 16, 17) if j in rig.main), None)
    k = len(spines) - 1
    if arm:
        below = [i for i, (n, _) in enumerate(spines) if rig.above(n, arm)]
        k = below[-1] if below else k
    chest_free = 9 not in rig.main
    for i, (n, _) in enumerate(spines):
        if i == k and chest_free:
            rig.set(n, 9, "name")
        elif i <= k:
            rig.set(n, 8, "name")
        else:  # above the shoulders with a spine's name: a neck or head without its own
            rig.set(n, 11 if i == len(spines) - 1 and 11 not in rig.main else 10, "name")


def map_shape(rig, pool, B, lines):
    """Whatever core joint names didn't find, from the rig's shape. Heads and tails are in Blender's facing, before any mirror."""
    core = (1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 14, 15, 17, 18, 19)
    tree = [n for n in pool if not SKIP.search(n)]
    if len(tree) < 8 or all(j in rig.main for j in core):
        return
    bones = rig.bones
    mid_x = np.mean([bones[n]["head"][0] for n in tree])
    ends = {}
    for n in sorted(tree, key=lambda n: bones[n]["tail"][1]):
        side = 1 if bones[n]["tail"][0] > mid_x else -1
        if abs(bones[n]["tail"][0] - mid_x) > 1e-3 and side not in ends:
            ends[side] = n
        if len(ends) == 2:
            break
    if len(ends) < 2:
        return
    pl, pr = rig.path(ends[1]), rig.path(ends[-1])
    common = [a for a, b in zip(pl, pr) if a == b]
    if not common:
        return
    pelvis = common[-1]
    floor = min(bones[ends[1]]["tail"][1], bones[ends[-1]]["tail"][1])
    height = max(bones[n]["tail"][1] for n in tree) - floor
    if height < 1e-3:
        return
    filled, by_shape = [], set()

    def give(bone, joint):
        if bone in rig.joint or (joint in rig.main and joint not in by_shape):
            return
        rig.set(bone, joint, "shape")
        if joint not in by_shape:
            filled.append(f"{bone}={B.name_of(joint)}")
        by_shape.add(joint)

    def below(bone, joint):  # toes under a foot, fingers under a hand
        for n in tree:
            if rig.above(bone, n):
                give(n, joint)

    def chain(path, end, upper, lower, last):
        """path from the limb's start: its end joint is path[end], the middle joint the bone nearest halfway there"""
        goal = (bones[path[0]]["head"] + bones[path[end]]["head"]) / 2.0
        mid = min(range(1, max(end, 2)), key=lambda i: np.linalg.norm(bones[path[i]]["head"] - goal))
        for i, n in enumerate(path[:end]):
            give(n, upper if i < mid else lower)
        give(path[end], last)

    # facing: a foot points forward. Forward and up make +X the character's left on a rig facing +Z here, -X on one facing away.
    legs = {}
    facing = 0.0
    for side, tip in ends.items():
        p = rig.path(tip)
        p = p[p.index(pelvis) + 1:]
        if len(p) >= 2:
            ankle = next((i for i, n in enumerate(p) if i and bones[n]["head"][1] < floor + height * 0.12), len(p) - 1)
            legs[side] = (p, ankle)
            facing += bones[tip]["tail"][2] - bones[p[ankle]]["head"][2]
    is_left = lambda side: (side == 1) == (facing >= 0)
    give(pelvis, 1)
    for side, (p, ankle) in legs.items():
        joints = (2, 3, 4) if is_left(side) else (5, 6, 7)
        chain(p, ankle, *joints)
        below(p[ankle], joints[2])
    # hands: the far sides, off the legs and above the knees
    leg_set = set(pl) | set(pr)
    hands = {}
    for side in (1, -1):
        far = [n for n in tree if n not in leg_set and (bones[n]["tail"][0] - mid_x) * side > height * 0.1 and bones[n]["tail"][1] > floor + height * 0.3]
        if far:
            hands[side] = max(far, key=lambda n: (bones[n]["tail"][0] - mid_x) * side)
    chest = None
    if len(hands) == 2:
        same = [x for x, y in zip(rig.path(hands[1]), rig.path(hands[-1])) if x == y]
        chest = same[-1] if same else None
    if chest:
        kids = {}
        for n in tree:
            kids.setdefault(bones[n]["parent"], []).append(n)
        for side, tip in hands.items():
            p = rig.path(tip)
            p = p[p.index(chest) + 1:]
            if len(p) < 3:
                continue
            left = is_left(side)
            size = [np.linalg.norm(bones[n]["tail"] - bones[n]["head"]) for n in p]
            if len(p) >= 4 and size[0] < sum(size) * 0.25:
                give(p[0], 12 if left else 16)
                p, size = p[1:], size[1:]
            # the wrist: where the fingers branch, else most of the way along
            wrist = next((i for i in range(len(p) - 2, 0, -1) if len(kids.get(p[i], ())) >= 2), None)
            if wrist is None:
                at, wrist = 0.0, len(p) - 1
                for i, ln in enumerate(size):
                    if i >= 2 and at / sum(size) >= 0.72:
                        wrist = i
                        break
                    at += ln
            joints = (13, 14, 15) if left else (17, 18, 19)
            chain(p, wrist, *joints)
            below(p[wrist], 20 if left else 21)
        give(chest, 9)
        p = rig.path(chest)
        for n in p[p.index(pelvis) + 1:-1] if pelvis in p else []:
            give(n, 8)
        # up from the chest: the highest branch off the arms is the neck and head
        arms = set(rig.path(hands[1])) | set(rig.path(hands[-1]))
        tops = [n for n in tree if rig.above(chest, n) and n not in arms and not any(rig.above(a, n) for a in arms if a != chest and a in rig.path(hands[1]) + rig.path(hands[-1]) and rig.above(chest, a))]
        if tops:
            top = max(tops, key=lambda n: bones[n]["tail"][1])
            p = rig.path(top)
            p = p[p.index(chest) + 1:]
            neck_head = next((n for n in p if bones[n]["head"][1] > floor + height * 0.86), p[-1])
            k = p.index(neck_head)
            for n in p[:k]:
                give(n, 10)
            give(neck_head, 11)
    if filled:
        log(lines, "Mapped by the rig's shape, worth checking: " + ", ".join(filled))


# ---------------------------------------------------------------- reading the file

def rest_poses():
    for ob in bpy.data.objects:
        if ob.type == "ARMATURE":
            ob.data.pose_position = "REST"
    bpy.context.view_layer.update()


def read_mesh(ob, depsgraph, scale):
    ev = ob.evaluated_get(depsgraph)
    me = ev.to_mesh()
    me.calc_loop_triangles()
    uvl = me.uv_layers.active
    groups = {g.index: g.name for g in ob.vertex_groups}
    mw = ob.matrix_world
    flip = mw.to_3x3().determinant() < 0
    nm = mw.to_3x3().inverted_safe().transposed()
    try:
        corner = me.corner_normals
    except AttributeError:
        corner = None
    keys, pos, nrm, uv, wts, tris = {}, [], [], [], [], []
    vert_w = [None] * len(me.vertices)
    for tri in me.loop_triangles:
        corners = list(tri.loops)
        out = []
        for li in corners:
            v = me.loops[li].vertex_index
            n = corner[li].vector if corner is not None else me.vertices[v].normal
            u = uvl.data[li].uv if uvl else (0.0, 0.0)
            k = (v, round(n[0], 3), round(n[1], 3), round(n[2], 3), round(u[0], 5), round(u[1], 5))
            i = keys.get(k)
            if i is None:
                i = keys[k] = len(pos)
                pos.append(to_lp2(mw @ me.vertices[v].co, scale))
                nw = (nm @ n).normalized()
                nrm.append(np.array((nw[0], nw[2], -nw[1])))
                uv.append((u[0], 1.0 - u[1]))
                if vert_w[v] is None:
                    vert_w[v] = {groups[g.group]: g.weight for g in me.vertices[v].groups if g.group in groups and g.weight > 1e-4}
                wts.append(vert_w[v])
            out.append(i)
        tris.extend((out[0], out[2], out[1]) if flip else out)
    ev.to_mesh_clear()
    return dict(name=ob.name, pos=np.array(pos).reshape(-1, 3), nrm=np.array(nrm).reshape(-1, 3), uv=uv, tris=tris, weights=wts)


def read_scene(lines):
    rest_poses()
    scale = bpy.context.scene.unit_settings.scale_length or 1.0
    depsgraph = bpy.context.evaluated_depsgraph_get()
    meshes, bound = [], {}
    for ob in bpy.context.scene.objects:
        if ob.type != "MESH" or not ob.visible_get() or ob.name.upper().startswith(("WGT-", "WGT_", "CS_", "CS.")):
            continue
        m = read_mesh(ob, depsgraph, scale)
        if not m["tris"]:
            continue
        arm = None
        for mod in ob.modifiers:
            if mod.type == "ARMATURE" and mod.object:
                arm = mod.object
        if ob.parent and ob.parent.type == "ARMATURE":
            arm = arm or ob.parent
            if ob.parent_type == "BONE" and ob.parent_bone:  # rigid on one bone
                m["weights"] = [{ob.parent_bone: 1.0} for _ in m["weights"]]
        if arm:
            bound[arm.name] = arm
        meshes.append(m)
    if not bound:
        arms = [o for o in bpy.context.scene.objects if o.type == "ARMATURE"]
        if arms and meshes and any(w for m in meshes for w in m["weights"]):
            bound = {a.name: a for a in arms}
    used = set()
    for m in meshes:
        for w in m["weights"]:
            used.update(w)
    bones = {}
    for arm in bound.values():
        mw = arm.matrix_world
        for b in arm.data.bones:
            if b.name in bones:
                continue
            bones[b.name] = dict(name=b.name, parent=b.parent.name if b.parent else None, head=to_lp2(mw @ b.head_local, scale),
                                 tail=to_lp2(mw @ b.tail_local, scale), deform=b.use_deform, used=b.name in used)
    if len(bound) > 1:
        log(lines, "Armatures merged by bone name: " + ", ".join(bound))
    return meshes, bones


# ---------------------------------------------------------------- fit

def rotation_between(a, b):
    a, b = a / np.linalg.norm(a), b / np.linalg.norm(b)
    v, c = np.cross(a, b), float(np.dot(a, b))
    if c < -0.9999:
        axis = np.cross(a, (1, 0, 0) if abs(a[0]) < 0.9 else (0, 1, 0))
        axis /= np.linalg.norm(axis)
        return 2.0 * np.outer(axis, axis) - np.eye(3)
    k = np.array(((0, -v[2], v[1]), (v[2], 0, -v[0]), (-v[1], v[0], 0)))
    return np.eye(3) + k + k @ k / (1.0 + c)


def build_fit(rig, target):
    """joint -> (S, T, R, along, s, across): x' = T + R (s (x - S) + (stretch - s) along along)"""
    src = {j: rig.bones[b]["head"] for j, b in rig.main.items()}
    lo = min((src[j][1] for j in (4, 7) if j in src), default=None)
    hi = src[11][1] if 11 in src else None
    if lo is None or hi is None or hi - lo < 1e-3:
        ys = [b["head"][1] for b in rig.bones.values()] + [b["tail"][1] for b in rig.bones.values()]
        s = (target[11][1] - target[4][1]) / max(max(ys) - min(ys), 1e-3) * 1.1
    else:
        s = (target[11][1] - target[4][1]) / (hi - lo)
    fit = {}
    for j in src:
        aim = next((c for c in AIM.get(j, ()) if c in src), None)
        if aim is not None and np.linalg.norm(src[aim] - src[j]) > 1e-3 and np.linalg.norm(target[aim] - target[j]) > 1e-3:
            a, b = src[aim] - src[j], target[aim] - target[j]
            fit[j] = dict(S=src[j], T=target[j], R=rotation_between(a, b), along=a / np.linalg.norm(a),
                          stretch=float(np.clip(np.linalg.norm(b) / np.linalg.norm(a), s * 0.4, s * 2.5)), s=s)
        else:
            fit[j] = dict(S=src[j], T=target[j], R=None, along=None, stretch=s, s=s)
    # Hips sit at the thighs on most rigs and 19 above them on LP2's: keep the hips with the thighs, or the crotch stretches.
    thighs = [j for j in (2, 5) if j in src]
    if thighs:
        S = np.mean([src[j] for j in thighs], axis=0)
        T = np.mean([target[j] for j in thighs], axis=0)
        for j in (0, 1):
            if j in fit:
                fit[j] = dict(S=S, T=T, R=np.eye(3), along=None, stretch=s, s=s)
    for j, f in fit.items():
        if f["R"] is None:
            k = FOLLOW.get(j)
            while k is not None and k in FOLLOW and (k not in fit or fit[k]["R"] is None):
                k = FOLLOW[k]
            f["R"] = fit[k]["R"] if k in fit and fit[k]["R"] is not None else np.eye(3)
    return fit, s


def fit_point(f, x):
    d = x - f["S"]
    p = f["s"] * d
    if f["along"] is not None:
        p = p + (f["stretch"] - f["s"]) * np.dot(d, f["along"]) * f["along"]
    return f["T"] + f["R"] @ p


# ---------------------------------------------------------------- main

def clean_name(name, taken):
    s = re.sub(r"[^A-Za-z0-9_.\-]", "_", name)[:40] or "bone"
    base, k = s, 1
    while s in taken:
        k += 1
        s = f"{base}_{k}"
    taken.add(s)
    return s


def run(out_path, skeleton_path, tools, fit_on):
    sys.path.insert(0, tools)
    import lp2bones as B

    lines = []
    meshes, bones = read_scene(lines)
    if not meshes:
        raise SystemExit("no visible meshes in this file")
    target = {}
    for d in json.load(open(skeleton_path)):
        w = d["world"]
        target[int(d["joint"])] = np.array(w[12:15])

    rig = Rig(bones)
    mirror = turn = False
    if bones:
        pool = map_names(rig, B, lines)
        map_shape(rig, pool, B, lines)
        # facing: feet point forward; LP2's forward is +Z
        votes = []
        for j in (4, 7):
            if j in rig.main:
                b = rig.bones[rig.main[j]]
                votes.append(float(b["tail"][2] - b["head"][2]))
        kids = [n for n, x in rig.bones.items() if rig.joint.get(n) in (4, 7) and n not in rig.main.values()]
        for n in kids:
            b = rig.bones[n]
            votes.append(float(b["tail"][2] - rig.bones[rig.main[rig.joint[n]]]["head"][2]))
        turn = bool(votes) and sum(votes) < -1e-3
        if turn:
            log(lines, "The rig faces away from LP2's forward: turned 180 degrees.")
    sx, sz = (-1.0 if turn else 1.0), (-1.0 if turn else 1.0)
    # Blender is right-handed (a character's left is +X), LP2 left-handed (left is -X): mirror, unless the rig's left /
    # right bones say the model is already in LP2's handedness (left on -X), e.g. a file made from raw game data
    mirror = True
    if bones:
        lx = [bones[rig.main[j]]["head"][0] * sx for j in (13, 15, 2, 4) if j in rig.main]
        rx = [bones[rig.main[j]]["head"][0] * sx for j in (17, 19, 5, 7) if j in rig.main]
        if lx and rx and np.mean(lx) < np.mean(rx):
            mirror = False
            log(lines, "Not mirrored: the rig's left is already at -X (LP2's left-handed space).")
    if mirror:
        sx = -sx
        log(lines, "Mirrored in X: LP2's left is -X (left-handed space), so the character's left stays its left in game.")
    flip = np.array((sx, 1.0, sz))
    for b in bones.values():
        b["head"] = b["head"] * flip
        b["tail"] = b["tail"] * flip
    for m in meshes:
        m["pos"] = m["pos"] * flip
        m["nrm"] = m["nrm"] * flip
        if mirror:
            t = m["tris"]
            for i in range(0, len(t), 3):
                t[i + 1], t[i + 2] = t[i + 2], t[i + 1]

    # What each weighted bone becomes: a joint, or an extra under its nearest kept ancestor
    weight_total = {}
    for m in meshes:
        for w in m["weights"]:
            for k, v in w.items():
                if k in bones:
                    weight_total[k] = weight_total.get(k, 0.0) + v
    orphan = {k for m in meshes for w in m["weights"] for k in w if k not in bones}
    if orphan and bones:
        log(lines, f"{len(orphan)} vertex group(s) have no bone, their weights are dropped: " + ", ".join(sorted(orphan)[:12]))
    extra_of, merged = {}, {}

    def nearest_joint(n):
        p = bones[n]["parent"]
        while p:
            if p in rig.joint:
                return rig.joint[p]
            p = bones[p]["parent"]
        return None

    extras = [n for n in weight_total if n not in rig.joint]
    for n in list(extras):
        j = nearest_joint(n)
        name_kind, _ = name_rule(n)
        # a finger, toe or twist the first pass left: only under the right joint
        if FACE.search(strip_name(n)) or FACE.search(n):
            if j == 11 or 11 in rig.main:
                merged[n] = 11
                extras.remove(n)
                continue
        if name_kind == "fingers" and j in (15, 19, 20, 21):
            merged[n] = 20 if j in (15, 20) else 21
            extras.remove(n)
    if len(extras) > CUSTOM_MAX:
        extras.sort(key=lambda n: -weight_total[n])
        dropped = extras[CUSTOM_MAX:]
        extras = extras[:CUSTOM_MAX]
        keep = set(extras)
        for n in dropped:
            p = bones[n]["parent"]
            while p and p not in keep and p not in rig.joint:
                p = bones[p]["parent"]
            merged[n] = p if p else 9
        log(lines, f"{len(dropped)} extra bone(s) over the game's cap of {CUSTOM_MAX} merged into their parents.")
    keep = set(extras)
    taken = {d[0] for d in B.JOINTS.values()}
    out_name = {}
    for n in sorted(extras, key=rig.depth):
        out_name[n] = clean_name(n, taken)

    def resolve(n):
        """a bone -> joint id or custom bone name"""
        seen = set()
        while n in merged and n not in seen:
            seen.add(n)
            n = merged[n]
        if isinstance(n, int):
            return n
        if n in rig.joint:
            return rig.joint[n]
        if n in out_name:
            return out_name[n]
        p = bones[n]["parent"] if n in bones else None
        while p:
            if p in rig.joint:
                return rig.joint[p]
            if p in out_name:
                return out_name[p]
            p = bones[p]["parent"]
        return 9

    # Anchor: the joint an extra moves with in the fit
    def anchor(n):
        p = n
        while p:
            if p in rig.joint:
                return rig.joint[p]
            p = bones[p]["parent"]
        best, joint = None, 9
        for j, b in rig.main.items():
            d = np.linalg.norm(bones[b]["head"] - bones[n]["head"])
            if best is None or d < best:
                best, joint = d, j
        return joint

    fit, s = ({}, 1.0)
    fit_ok = fit_on and all(j in rig.main for j in (9, 11)) and any(j in rig.main for j in (4, 7))
    if fit_ok:
        fit, s = build_fit(rig, target)
        log(lines, f"Fitted to the LP2 pose: scale x{s:.3f}, {len(fit)} joints placed.")
    elif fit_on and bones:
        log(lines, "Not fitted: the rig has no recognisable chest, head and feet. Use Fit stock height, and check motions in the preview.")
    elif not bones:
        log(lines, "No armature: weights are empty. Use Fit stock height, then Weights.")

    def fit_of_key(k):
        return fit.get(k) if isinstance(k, int) else fit.get(anchor_of_name[k])

    anchor_of_name = {}
    custom = []
    for n in sorted(extras, key=rig.depth):
        a = anchor(n)
        anchor_of_name[out_name[n]] = a
        p = bones[n]["parent"]
        par = None
        while p:
            if p in keep:
                par = out_name[p]
                break
            if p in rig.joint:
                par = rig.joint[p]
                break
            p = bones[p]["parent"]
        if par is None:
            par = a
        head = bones[n]["head"]
        if fit_ok and a in fit:
            head = fit_point(fit[a], head)
        custom.append(dict(name=out_name[n], parent=par, head=[float(x) for x in head], chain=False, radius=0.0))

    # meshes
    def part_of(j):
        if isinstance(j, str):
            j = anchor_of_name.get(j, 9)
        if j in (11, 32, 33, 34, 35, 36, 37, 38, 39):
            return 2
        if j in (1, 2, 3, 4, 5, 6, 7):
            return 4
        if j in (40, 41, 100):
            return 3
        return 1

    out_meshes = []
    unweighted = 0
    for m in meshes:
        pos, nrm = m["pos"], m["nrm"]
        n = len(pos)
        keyed = []
        for w in m["weights"]:
            acc = {}
            for k, v in w.items():
                if k in bones:
                    r = resolve(k)
                    acc[r] = acc.get(r, 0.0) + v
            top = sorted(acc.items(), key=lambda kv: -kv[1])[:INFLUENCE_MAX]
            total = sum(v for _, v in top)
            keyed.append({k: v / total for k, v in top} if total > 0 else {})
        if fit_ok:
            new_p, new_n = pos.copy(), nrm.copy()
            base = fit.get(1) or fit.get(9)
            for i in range(n):
                w = keyed[i]
                if not w:
                    unweighted += 1
                    new_p[i] = fit_point(base, pos[i])
                    continue
                p = np.zeros(3)
                nn = np.zeros(3)
                tot = 0.0
                for k, v in w.items():
                    f = fit_of_key(k)
                    if f is None:
                        continue
                    p += fit_point(f, pos[i]) * v
                    nn += f["R"] @ nrm[i] * v
                    tot += v
                if tot > 0:
                    new_p[i] = p / tot
                    ln = np.linalg.norm(nn)
                    new_n[i] = nn / ln if ln > 1e-6 else nrm[i]
            pos, nrm = new_p, new_n
        tri_part = []
        t = m["tris"]
        for i in range(0, len(t), 3):
            score = {}
            for vi in t[i:i + 3]:
                for k, v in keyed[vi].items():
                    p = part_of(k)
                    score[p] = score.get(p, 0.0) + v
            tri_part.append(max(score, key=score.get) if score else 0)
        out_meshes.append({
            "name": m["name"], "source": bpy.data.filepath, "visible": True, "xform": [1, 0, 0, 0, 1, 0, 0, 0, 1, 0, 0, 0],
            "pos": [round(float(x), 4) for x in pos.reshape(-1)], "nrm": [round(float(x), 4) for x in nrm.reshape(-1)],
            "uv": [round(float(x), 5) for u in m["uv"] for x in u], "tris": t, "tri_part": tri_part, "tri_group": [0] * len(tri_part),
            "tri_mat": [-1] * len(tri_part), "weights": [[[k, round(v, 4)] for k, v in w.items()] for w in keyed]})

    # the report
    names = {j: B.name_of(j) for j in B.JOINTS}
    if bones:
        total_core = [j for j in (1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 14, 15, 17, 18, 19)]
        missing = [names[j] for j in total_core if j not in rig.main]
        log(lines, f"Bones: {len(bones)} in the rig, {sum(1 for b in bones.values() if b['used'])} carrying weights.")
        log(lines, f"Mapped to {len(rig.main)} LP2 joints: " + ", ".join(f"{rig.main[j]}={names[j]}" for j in sorted(rig.main)))
        folded = {}
        for b, j in rig.joint.items():
            if rig.main.get(j) != b and b in weight_total:
                folded.setdefault(names[j], []).append(b)
        for b, j in merged.items():
            folded.setdefault(names.get(j, str(j)), []).append(b)
        if folded:
            log(lines, "Merged in: " + "; ".join(f"{k} <- {len(v)} ({', '.join(v[:4])}{'...' if len(v) > 4 else ''})" for k, v in sorted(folded.items())))
        if custom:
            log(lines, f"Added {len(custom)} custom bone(s): " + ", ".join(f"{c['name']} (under {names.get(c['parent'], c['parent'])})" for c in custom[:20]) + ("..." if len(custom) > 20 else ""))
        if missing:
            log(lines, "No bone for: " + ", ".join(missing))
    if unweighted:
        log(lines, f"{unweighted} vertices carry no weights: fill them in Weights.")
    with open(out_path, "w") as f:
        json.dump(dict(format="lp2blend", meshes=out_meshes, bones=custom, report=lines, mirrored=mirror, turned=turn), f)
    print(f"lp2: wrote {out_path}")


def main():
    a = sys.argv[sys.argv.index("--") + 1:]
    fit_on = "--no-fit" not in a
    a = [x for x in a if not x.startswith("--")]
    run(a[0], a[1], a[2], fit_on)


main()
