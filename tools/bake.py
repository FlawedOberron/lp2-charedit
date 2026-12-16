#!/usr/bin/env python3
"""Bakes the LP2 Character Importer's reference data from the extracted game files (lp2-assets).

  bake.py [OUT_DIR] [--series 2100,2000,...]     default: ../data; --series also bakes other templates' reference parts

skeleton.json  the stock humanoid skeleton: the 2900 template parts' bones merged (first part to define a joint
               wins: body, legs, head, back), each {joint, parent, name, local[16], world[16]} in LP2 space
               (cm, Y-up, row vectors: translation at 12-14).
stock_<slot>.json  the template parts' meshes for reference (positions, triangles, weights, per-triangle mesh
               group and material) and the part's joints.
emotes.json, emotes/<id>.json  the 120 stock emotes (lp2-tools/emote_table.json) sampled like motions.json, with
               their per-frame flags (hand poses, weapon hidden): `bake.py --emotes` bakes only these.
motions.json   preview motions from hmf8 banks, sampled per frame: per joint a rotation quaternion (xyzw, row-vector
               convention as lp2pose.quat_mat) and, for joint 0, a position; root rotation / position separate.
"""
import json, os, struct, sys

TOOLS = os.path.expanduser("~/Projects/lp2-tools")
if not os.path.exists(os.path.join(os.path.dirname(os.path.abspath(__file__)), "mod2obj.py")):  # the Blender add-on ships them alongside
    sys.path.insert(0, TOOLS)
import mod2obj  # noqa: E402
import lp2pose  # noqa: E402
import lp2bones as B  # noqa: E402
import lp2emotes  # noqa: E402

RAW = os.path.expanduser("~/Projects/lp2-assets/raw/CustomParts")
MOTIONS = os.path.expanduser("~/Projects/lp2-assets/weapons/wp00/motions")
SLOTS = [("body", "bd"), ("legs", "lg"), ("head", "hd"), ("back", "bk")]
BANKS = ["hmf8_0000", "hmf8_1000"]
MAX_PER_BANK = 14
EMOTE_TABLE = os.path.join(TOOLS, "emote_table.json")  # lp2emotes.py table


def template(prefix, series="2900"):
    return f"{RAW}/{prefix}{series}/model/hm/hm{series[:2]}/{prefix}{series}/{prefix}{series}.rModel"


def skeleton():
    joints = {}
    for slot, prefix in SLOTS:
        bones, _ = mod2obj.read_bones(open(template(prefix), "rb").read())
        _, world = lp2pose.bind_worlds(bones)
        for i, bn in enumerate(bones):
            j = bn["joint"]
            if j in joints:
                continue
            parent = None if bn["parent"] == 255 else bones[bn["parent"]]["joint"]
            joints[j] = dict(joint=j, parent=parent, name=B.name_of(j), slot=slot, local=[float(x) for x in bn["local"]],
                             world=[float(x) for x in world[i].reshape(16)])
    out = []
    while len(out) < len(joints):  # parents first
        for j in sorted(joints):
            d = joints[j]
            if d in out:
                continue
            if d["parent"] is None or any(o["joint"] == d["parent"] for o in out):
                out.append(d)
    return out


def stock_mesh(prefix, series="2900"):
    b = open(template(prefix, series), "rb").read()
    bones, _ = mod2obj.read_bones(b)
    M = mod2obj.read_model(b)
    pos, nrm, uvs, tris, wts, groups, mats = [], [], [], [], [], [], []
    for m in M["meshes"]:
        if m["lodmask"] & 1 == 0 or m["fmt"] not in mod2obj.SKIN:
            continue
        g = mod2obj.mesh_geometry(b, m, M)
        if not g:
            continue
        verts, vuv, faces = g
        base = M["vb"] + m["voff"]
        remap = {}
        for i, p in verts.items():
            o = base + (m["vbase"] + i) * m["stride"]
            sk = mod2obj.vertex_skin(b[o:o + m["stride"]], mod2obj.SKIN[m["fmt"]])
            remap[i] = len(pos)
            pos.append([round(c, 3) for c in p[:3]])
            uvs.append([round(c, 5) for c in vuv.get(i, (0.0, 0.0))])
            wts.append([[bones[k]["joint"] if k < len(bones) else 0, round(w, 4)] for k, w in sk if w > 0])
        for t in faces:
            if all(k in remap for k in t):
                tris.append([remap[k] for k in t])
                groups.append(m["group"])
                mats.append(m["mat"])
    joints = sorted(bn["joint"] for bn in bones)
    return dict(positions=pos, uvs=uvs, triangles=tris, weights=wts, groups=groups, mats=mats, joints=joints,
                nmats=len(M["mats"]))


def sample_motion(b, o):
    """motion at offset o -> per-frame samples (see motions.json), or None if under 2 frames"""
    nf, tracks = lp2pose.tracks_keys(b, o)
    if nf < 2:
        return None
    by = {}
    for usage, joint, keys in tracks:
        by.setdefault(joint, {})[usage] = keys
    frames = []
    for f in range(nf):
        fr = {}
        for joint, t in by.items():
            if joint == 0xFF:
                if 3 in t:
                    fr["root_r"] = [round(x, 5) for x in lp2pose.sample(t[3], f, True)]
                if 4 in t:
                    fr["root_p"] = [round(x, 3) for x in lp2pose.sample(t[4], f, False)[:3]]
                continue
            e = {}
            if 0 in t:
                e["r"] = [round(x, 5) for x in lp2pose.sample(t[0], f, True)]
            if 1 in t:
                e["p"] = [round(x, 3) for x in lp2pose.sample(t[1], f, False)[:3]]
            if e:
                fr[str(joint)] = e
        frames.append(fr)
    return frames


def motions():
    out = []
    for bank in BANKS:
        start = len(out)
        path = f"{MOTIONS}/{bank}.lmt"
        if not os.path.exists(path):
            continue
        b = open(path, "rb").read()
        n = struct.unpack_from("<H", b, 6)[0]
        offs = struct.unpack_from(f"<{n}I", b, 8)
        for k, o in enumerate(offs):
            if not o or len(out) - start >= MAX_PER_BANK:
                continue
            frames = sample_motion(b, o)
            if frames and len(frames) >= 10:
                out.append(dict(name=f"{bank}_{k:03d}", frames=frames))
    return out


def emotes(out):
    """emotes.json (the stock catalogue: categories, emotes with name / category / loop / frame count) and
    emotes/<id>.json per emote: frames as motions.json plus "flags" = per-frame block 0 bits (lp2emotes.py)."""
    table = json.load(open(EMOTE_TABLE))
    os.makedirs(os.path.join(out, "emotes"), exist_ok=True)
    banks = {}
    for e in table["emotes"]:
        b = banks.setdefault(e["bank"], open(f"{MOTIONS}/{e['bank']}.lmt", "rb").read())
        o = struct.unpack_from("<I", b, 8 + 4 * e["slot"])[0]
        frames = sample_motion(b, o)
        flags = lp2emotes.per_frame(lp2emotes.flag_runs(b, o), len(frames))
        e["frames"] = len(frames)
        json.dump(dict(id=e["id"], frames=frames, flags=flags), open(os.path.join(out, "emotes", f"{e['id']}.json"), "w"))
    json.dump(table, open(os.path.join(out, "emotes.json"), "w"), ensure_ascii=False, indent=0)
    return table


def main():
    args = sys.argv[1:]
    series = []
    if "--series" in args:
        i = args.index("--series")
        series = [s for s in args[i + 1].split(",") if s and s != "2900"]
        args = args[:i] + args[i + 2:]
    only_emotes = "--emotes" in args
    args = [x for x in args if x != "--emotes"]
    out = args[0] if args else os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "data")
    os.makedirs(out, exist_ok=True)
    if only_emotes:
        t = emotes(out)
        print(f"{len(t['emotes'])} emotes -> {out}")
        return
    for s in series:  # other templates: their reference parts only (one skeleton for all)
        for slot, prefix in SLOTS:
            json.dump(stock_mesh(prefix, s), open(os.path.join(out, f"stock_{slot}_{s}.json"), "w"))
        print(f"template {s}: reference parts -> {out}")
    if series:  # only those
        return
    sk = skeleton()
    json.dump(sk, open(os.path.join(out, "skeleton.json"), "w"))
    for slot, prefix in SLOTS:
        json.dump(stock_mesh(prefix), open(os.path.join(out, f"stock_{slot}.json"), "w"))
    ms = motions()
    json.dump(ms, open(os.path.join(out, "motions.json"), "w"))
    t = emotes(out)
    print(f"{len(sk)} joints, {len(ms)} motions, {len(t['emotes'])} emotes -> {out}")


if __name__ == "__main__":
    main()
