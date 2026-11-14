#!/usr/bin/env python3
"""Test rigs for blend_import.py, made in Blender: a capsule figure on each naming style, in a T or A pose, plus extra bones.

  flatpak run --filesystem=/tmp org.blender.Blender -b --python tools/test_blend_import.py -- OUT_DIR
"""
import math
import os
import sys

import bpy
from mathutils import Vector

# bone: (parent, head, tail) in metres, Blender's usual facing (-Y forward, +X the character's left); A = arms down 45 degrees below.
BODY = {
    "hips": (None, (0, 0, .95), (0, 0, 1.05)),
    "spine": ("hips", (0, 0, 1.05), (0, 0, 1.2)),
    "spine2": ("spine", (0, 0, 1.2), (0, 0, 1.3)),
    "chest": ("spine2", (0, 0, 1.3), (0, 0, 1.45)),
    "neck": ("chest", (0, 0, 1.45), (0, 0, 1.55)),
    "head": ("neck", (0, 0, 1.55), (0, 0, 1.75)),
}
for side, x in (("l", 1), ("r", -1)):
    BODY.update({
        f"thigh_{side}": ("hips", (x * .1, 0, .95), (x * .1, 0, .52)),
        f"shin_{side}": (f"thigh_{side}", (x * .1, 0, .52), (x * .1, 0, .1)),
        f"foot_{side}": (f"shin_{side}", (x * .1, 0, .1), (x * .1, -.12, .03)),
        f"toe_{side}": (f"foot_{side}", (x * .1, -.12, .03), (x * .1, -.2, .03)),
        f"clav_{side}": ("chest", (x * .03, 0, 1.42), (x * .18, 0, 1.42)),
        f"upper_{side}": (f"clav_{side}", (x * .18, 0, 1.42), (x * .46, 0, 1.42)),
        f"fore_{side}": (f"upper_{side}", (x * .46, 0, 1.42), (x * .72, 0, 1.42)),
        f"hand_{side}": (f"fore_{side}", (x * .72, 0, 1.42), (x * .8, 0, 1.42)),
        f"index_{side}": (f"hand_{side}", (x * .8, 0, 1.42), (x * .88, 0, 1.42)),
    })

STYLES = {
    "mixamo": {"hips": "mixamorig:Hips", "spine": "mixamorig:Spine", "spine2": "mixamorig:Spine1", "chest": "mixamorig:Spine2", "neck": "mixamorig:Neck", "head": "mixamorig:Head",
               **{f"{k}_{s}": f"mixamorig:{S}{v}" for s, S in (("l", "Left"), ("r", "Right")) for k, v in
                  (("thigh", "UpLeg"), ("shin", "Leg"), ("foot", "Foot"), ("toe", "ToeBase"), ("clav", "Shoulder"), ("upper", "Arm"), ("fore", "ForeArm"), ("hand", "Hand"), ("index", "HandIndex1"))}},
    "rigify": {"hips": "DEF-spine", "spine": "DEF-spine.001", "spine2": "DEF-spine.002", "chest": "DEF-spine.003", "neck": "DEF-spine.004", "head": "DEF-spine.006",
               **{f"{k}_{s}": f"DEF-{v}.{S}" for s, S in (("l", "L"), ("r", "R")) for k, v in
                  (("thigh", "thigh"), ("shin", "shin"), ("foot", "foot"), ("toe", "toe"), ("clav", "shoulder"), ("upper", "upper_arm"), ("fore", "forearm"), ("hand", "hand"), ("index", "f_index.01"))}},
    "unreal": {"hips": "pelvis", "spine": "spine_01", "spine2": "spine_02", "chest": "spine_03", "neck": "neck_01", "head": "head",
               **{f"{k}_{s}": f"{v}_{s}" for s in "lr" for k, v in
                  (("thigh", "thigh"), ("shin", "calf"), ("foot", "foot"), ("toe", "ball"), ("clav", "clavicle"), ("upper", "upperarm"), ("fore", "lowerarm"), ("hand", "hand"), ("index", "index_01"))}},
    "lp2": {"hips": "pelvis", "spine": "spine", "spine2": "spine2_extra", "chest": "chest", "neck": "neck", "head": "head",
            **{f"{k}_{s}": f"{s}_{v}" for s in "lr" for k, v in
               (("thigh", "thigh"), ("shin", "shin"), ("foot", "foot"), ("toe", "toe_extra"), ("clav", "shoulder"), ("upper", "upperarm"), ("fore", "forearm"), ("hand", "hand"), ("index", "fingers"))}},
}
EXTRAS = {"Hair_Back": ("head", (0, .08, 1.7), (0, .12, 1.45)), "Hair_Back2": ("Hair_Back", (0, .12, 1.45), (0, .14, 1.25)),
          "Skirt_F": ("hips", (0, -.1, .95), (0, -.12, .7)), "Jaw": ("head", (0, -.03, 1.6), (0, -.1, 1.56))}


RADIUS = (("hips", .13), ("spine", .13), ("chest", .15), ("neck", .05), ("head", .1), ("thigh", .08), ("shin", .06), ("foot", .05), ("toe", .04), ("clav", .05), ("upper", .05), ("fore", .04), ("hand", .04), ("index", .015), ("Hair", .03), ("Skirt", .06), ("Jaw", .02))


def make(style, out, pose="T", facing=1):
    bpy.ops.wm.read_factory_settings(use_empty=True)
    names = STYLES[style] if style != "plain" else {k: f"Bone.{i:03d}" for i, k in enumerate(BODY)}
    rename = lambda k: names.get(k, k)
    arm = bpy.data.objects.new("Rig", bpy.data.armatures.new("Rig"))
    bpy.context.scene.collection.objects.link(arm)
    bpy.context.view_layer.objects.active = arm
    bpy.ops.object.mode_set(mode="EDIT")
    a = math.radians(45) if pose == "A" else 0.0

    def posed(k, p):
        x, y, z = p
        if pose == "A" and any(k.startswith(n) for n in ("upper", "fore", "hand", "index")):
            sign = 1 if x > 0 else -1
            dx, dz = abs(x) - .18, z - 1.42
            return (sign * (.18 + dx * math.cos(a)), y, 1.42 - dx * math.sin(a) + dz)
        return p

    all_bones = dict(BODY)
    all_bones.update(EXTRAS)
    made = {}
    for k, (par, h, t) in all_bones.items():
        b = arm.data.edit_bones.new(rename(k))
        b.head, b.tail = posed(k, h), posed(k, t)
        made[k] = b
    for k, (par, _, _) in all_bones.items():
        if par:
            made[k].parent = made[par]
    ctrl = arm.data.edit_bones.new("IK_hand_L")  # an unweighted control: must go
    ctrl.head, ctrl.tail = (1, 0, 1), (1, 0, 1.1)
    bpy.ops.object.mode_set(mode="OBJECT")
    # a mesh: a capped tube round each bone, each ring on its bone
    verts, faces, groups = [], [], []
    for k, (_, h, t) in all_bones.items():
        hh, tt = Vector(posed(k, h)), Vector(posed(k, t))
        axis = (tt - hh).normalized()
        u = axis.cross(Vector((0, 1, 0)) if abs(axis.y) < .9 else Vector((1, 0, 0))).normalized()
        v = axis.cross(u)
        r = next((rad for pre, rad in RADIUS if k.startswith(pre)), .05)
        i = len(verts)
        for c in (hh, tt):
            for a8 in range(8):
                verts.append(c + (u * math.cos(a8 * math.pi / 4) + v * math.sin(a8 * math.pi / 4)) * r)
                groups.append(rename(k))
        for a8 in range(8):
            b8 = (a8 + 1) % 8
            faces.append((i + a8, i + b8, i + 8 + b8, i + 8 + a8))
        faces.append(tuple(i + a8 for a8 in range(7, -1, -1)))
        faces.append(tuple(i + 8 + a8 for a8 in range(8)))
    me = bpy.data.meshes.new("Body")
    me.from_pydata(verts, [], faces)
    me.update()
    me.uv_layers.new(name="UV")
    ob = bpy.data.objects.new("Body", me)
    bpy.context.scene.collection.objects.link(ob)
    for vi, g in enumerate(groups):
        vg = ob.vertex_groups.get(g) or ob.vertex_groups.new(name=g)
        vg.add([vi], 1.0, "REPLACE")
    ob.modifiers.new("Arm", "ARMATURE").object = arm
    ob.parent = arm
    if facing < 0:
        arm.rotation_euler = (0, 0, math.pi)
    bpy.ops.wm.save_as_mainfile(filepath=os.path.abspath(out))


d = sys.argv[sys.argv.index("--") + 1]
os.makedirs(d, exist_ok=True)
make("mixamo", d + "/mixamo_T.blend")
make("mixamo", d + "/mixamo_A.blend", pose="A")
make("rigify", d + "/rigify_T.blend")
make("unreal", d + "/unreal_T_back.blend", facing=-1)
make("lp2", d + "/lp2names_T.blend")
make("plain", d + "/plain_T.blend")
