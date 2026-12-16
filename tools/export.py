#!/usr/bin/env python3
"""LP2 Character Importer project -> custom part set (LPC_<id>/ with lpc.json, .rModel, .rChain, .rTexture).

  export.py PROJECT.json OUT_DIR

The app writes PROJECT.json (see README.md); this does what lp2_blender_export.py does for a Blender scene, without
Blender: one model per part slot built on the 2900 template, custom bones (ids from 127 down), bone chains,
textures and material settings. Prints a report; exit code 1 on an error.
"""
import json, math, os, struct, sys, time

HERE = os.path.dirname(os.path.abspath(__file__))
TOOLS = os.path.expanduser("~/Projects/lp2-tools")
if not os.path.exists(os.path.join(HERE, "lp2model.py")):  # the Blender add-on ships the lp2-tools modules next to this file
    sys.path.insert(0, TOOLS)
import lp2model as L  # noqa: E402
import lp2tex  # noqa: E402
import rchain  # noqa: E402
import lp2bones as B  # noqa: E402
import mod2obj  # noqa: E402

RAW = os.path.expanduser("~/Projects/lp2-assets/raw/CustomParts")   # extracted CustomParts/<prefix><series>.arc
DATA = os.path.join(HERE, "..", "data")                              # tools/bake.py output (skeleton.json)
PREFIX = {"body": "bd", "head": "hd", "back": "bk", "legs": "lg"}
FACTIONS = {"RND": 0, "FJ": 1, "SPE": 2, "NEV": 3, "FF": 4, "ALL": None}
NAME_MAX_BYTES = 43
CORE_JOINT_MAX = 19
JOINT_MAX = 127
HAND_GROUPS = range(200, 208)
# the full stock skeleton (tools/bake.py): joint -> parent joint, read on first use (configure() can move DATA first)
PARENTS = {}
# load_rgba(path, pow2) -> (orig_w, orig_h, uint8 array h x w x 4) scaled to pow2(w, h); None = Pillow (the Blender add-on sets its own)
IMAGE_LOADER = None


def configure(raw=None, data=None, image_loader=None):
    """for callers other than the app (the Blender add-on): where the templates and skeleton.json are, how to read images"""
    global RAW, DATA, IMAGE_LOADER
    if raw:
        RAW = raw
    if data:
        DATA = data
    if image_loader:
        IMAGE_LOADER = image_loader
    PARENTS.clear()


def parents():
    if not PARENTS:
        PARENTS.update({d["joint"]: d["parent"] for d in json.load(open(os.path.join(DATA, "skeleton.json")))
                        if d["parent"] is not None})
    return PARENTS
TEX_ROLES = ["BM_A", "BM_B", "BM_C", "BM_D", "NM", "MM"]


def template(prefix, series="2900"):
    """the stock part a slot is built on: the project's template series (2900 Femmes Fatales by default)"""
    return f"{RAW}/{prefix}{series}/model/hm/hm{series[:2]}/{prefix}{series}/{prefix}{series}.rModel"


def norm(v):
    n = math.sqrt(v[0] * v[0] + v[1] * v[1] + v[2] * v[2])
    return (v[0] / n, v[1] / n, v[2] / n) if n > 1e-12 else (0.0, 1.0, 0.0)


def cross(a, b):
    return (a[1] * b[2] - a[2] * b[1], a[2] * b[0] - a[0] * b[2], a[0] * b[1] - a[1] * b[0])


def dot(a, b):
    return a[0] * b[0] + a[1] * b[1] + a[2] * b[2]


def tangents(pos, nrm, uv, tris):
    """per-vertex (x, y, z, sign) from the UVs (Blender convention, v up)."""
    tan = [[0.0, 0.0, 0.0] for _ in pos]
    bit = [[0.0, 0.0, 0.0] for _ in pos]
    for a, b, c in tris:
        e1 = [pos[b][k] - pos[a][k] for k in range(3)]
        e2 = [pos[c][k] - pos[a][k] for k in range(3)]
        du1, dv1 = uv[b][0] - uv[a][0], uv[b][1] - uv[a][1]
        du2, dv2 = uv[c][0] - uv[a][0], uv[c][1] - uv[a][1]
        d = du1 * dv2 - du2 * dv1
        if abs(d) < 1e-12:
            continue
        r = 1.0 / d
        t = [(e1[k] * dv2 - e2[k] * dv1) * r for k in range(3)]
        s = [(e2[k] * du1 - e1[k] * du2) * r for k in range(3)]
        for i in (a, b, c):
            for k in range(3):
                tan[i][k] += t[k]
                bit[i][k] += s[k]
    out = []
    for i, n in enumerate(nrm):
        t = tan[i]
        t = [t[k] - n[k] * dot(n, t) for k in range(3)]
        if dot(t, t) < 1e-12:
            t = list(cross(n, (0.0, 1.0, 0.0)) if abs(n[1]) < 0.9 else cross(n, (1.0, 0.0, 0.0)))
        t = norm(t)
        sign = -1.0 if dot(cross(n, t), bit[i]) < 0 else 1.0
        out.append(t + (sign,))
    return out


def smooth_normals(pos, tris):
    acc = [[0.0, 0.0, 0.0] for _ in pos]
    for a, b, c in tris:
        n = cross([pos[b][k] - pos[a][k] for k in range(3)], [pos[c][k] - pos[a][k] for k in range(3)])
        for i in (a, b, c):
            for k in range(3):
                acc[i][k] += n[k]
    return [norm(n) for n in acc]


def subset(n, tris):
    remap, order = {}, []
    for t in tris:
        for i in t:
            if i not in remap:
                remap[i] = len(order)
                order.append(i)
    return order, [tuple(remap[i] for i in t) for t in tris]


def split_pieces(verts, tris, limit=L.MAX_RUN_VERTS):
    if len(verts) <= limit:
        return [(verts, tris)]
    pieces, cur_v, cur_map, cur_t = [], [], {}, []
    for t in tris:
        new = [i for i in t if i not in cur_map]
        if len(cur_v) + len(new) > limit:
            pieces.append((cur_v, cur_t))
            cur_v, cur_map, cur_t = [], {}, []
        for i in t:
            if i not in cur_map:
                cur_map[i] = len(cur_v)
                cur_v.append(verts[i])
        cur_t.append(tuple(cur_map[i] for i in t))
    if cur_t:
        pieces.append((cur_v, cur_t))
    return pieces


def stock_hands(tpl_bytes, skip_groups, cell=None):
    """the template's own hand pose meshes (groups 200-207, top detail level) as build_model meshes. cell: the part's
    textures hold the template's hand texture in one atlas cell [col, row from the bottom, cols, rows] (lp1rip.py):
    the hands' UVs go into it."""
    bones, _ = mod2obj.read_bones(tpl_bytes)
    M = mod2obj.read_model(tpl_bytes)
    out = []
    for m in M["meshes"]:
        if m["lodmask"] & 1 == 0 or m["fmt"] not in mod2obj.SKIN or m["group"] not in HAND_GROUPS or m["group"] in skip_groups:
            continue
        g = mod2obj.mesh_geometry(tpl_bytes, m, M)
        if not g:
            continue
        vmap, uvs, faces = g
        keys = sorted(vmap)
        idx = {k: i for i, k in enumerate(keys)}
        pos = [tuple(vmap[k][:3]) for k in keys]
        uv = [tuple(uvs.get(k, (0.0, 0.0))) for k in keys]
        if cell:
            c, r, cols, rows = cell
            uv = [((c + u) / cols, (r + v) / rows) for u, v in uv]
        tris = [tuple(idx[k] for k in t) for t in faces if all(k in idx for k in t)]
        nrm = smooth_normals(pos, tris)
        tan = tangents(pos, nrm, uv, tris)
        base = M["vb"] + m["voff"]
        verts = []
        for i, k in enumerate(keys):
            o = base + (m["vbase"] + k) * m["stride"]
            sk = mod2obj.vertex_skin(tpl_bytes[o:o + m["stride"]], mod2obj.SKIN[m["fmt"]])
            ws = [(bones[b]["joint"], w) for b, w in sk if w > 0 and b < len(bones)]
            verts.append(dict(pos=pos[i], normal=nrm[i], tangent=tan[i], uv=uv[i], weights=ws))
        for pv, pt in split_pieces(verts, tris):
            out.append(dict(group=m["group"], mat=m["mat"], lodmask=L.LOD_ALL, verts=pv, tris=pt))
    return out


def part_meshes(proj, slot, std, warnings):
    """-> build_model meshes of one slot (custom joints still as names), set of hand groups authored."""
    pc = proj["parts"].get(slot, {})
    mat_default = int(pc.get("mat", 0))
    meshes, groups, stray = [], set(), set()
    cb = {b["name"]: b["parent"] for b in proj.get("bones", [])}
    root = {}
    for n in cb:
        r = n
        while isinstance(r, str) and r in cb:
            r = cb[r]
        root[n] = r
    for src in proj["meshes"]:
        tri_part, tris_all = src["tri_part"], src["tris"]
        mine = [i for i, p in enumerate(tri_part) if p == slot]
        if not mine:
            continue
        pos, nrm = src["positions"], src["normals"]
        uv = [(u, 1.0 - v) for u, v in src.get("uvs") or [(0.0, 0.0)] * len(pos)]
        wts = src["weights"]
        tri_group = src.get("tri_group") or [0] * len(tris_all)
        tri_mat = src.get("tri_mat") or [-1] * len(tris_all)
        by = {}
        for i in mine:
            g = int(tri_group[i])
            m = int(tri_mat[i]) if int(tri_mat[i]) >= 0 else mat_default
            by.setdefault((g, m), []).append(tris_all[i])
        for (g, m), tris in sorted(by.items()):
            order, lt = subset(len(pos), tris)
            lp = [tuple(pos[i]) for i in order]
            ln = [norm(nrm[i]) for i in order]
            lu = [uv[i] for i in order]
            lt_tan = tangents(lp, ln, lu, lt)
            verts = []
            for k, i in enumerate(order):
                ws = [(j if isinstance(j, str) else int(j), float(w)) for j, w in wts[i] if float(w) > L.MIN_WEIGHT]
                if not ws:
                    raise L.ExportError(f"{src['name']}: vertex {i} ({slot}) has no weights; auto-weight or paint it")
                bad = {j for j, _ in ws if isinstance(j, int) and j not in std}
                bad |= {j for j, _ in ws if isinstance(j, str) and root.get(j) not in std}
                if bad:  # e.g. a vertex on the seam with the next part, weighted for that part: nearest joint up the tree
                    stray.update(bad)
                    acc = {}
                    for j, w in ws:
                        if isinstance(j, str) and root.get(j) not in std:
                            j = root.get(j, 9)
                        while isinstance(j, int) and j not in std and j in parents():
                            j = parents()[j]
                        if isinstance(j, str) or j in std:
                            acc[j] = acc.get(j, 0.0) + w
                    if not acc:
                        raise L.ExportError(f"{src['name']}: {slot} vertex weighted only to {', '.join(map(str, bad))}, "
                                            f"which the {slot} part doesn't have")
                    tot = sum(acc.values())
                    ws = [(j, w / tot) for j, w in acc.items()]
                verts.append(dict(pos=lp[k], normal=ln[k], tangent=lt_tan[k], uv=lu[k], weights=ws))
            if g in HAND_GROUPS:
                groups.add(g)
            for pv, pt in split_pieces(verts, lt):
                meshes.append(dict(group=g, mat=m, lodmask=L.LOD_ALL, verts=pv, tris=pt, name=src["name"]))
    if stray:
        warnings.append(f"weights on {', '.join(B.name_of(j) if isinstance(j, int) else j for j in sorted(stray, key=str))} moved to their parent joints (not in the {slot} part)")
    return meshes, groups


def custom_bones(proj, tpl, used, warnings):
    """bones this part needs (weighted ones, the links up to the skeleton, whole chains) -> (list, {name: joint})."""
    std = {b["joint"] for b in tpl["bones"]}
    bones = {b["name"]: b for b in proj.get("bones", [])}
    kids = {}
    for b in bones.values():
        kids.setdefault(b["parent"], []).append(b["name"])

    def below(n):
        out = [n]
        for k in kids.get(n, []):
            out += below(k)
        return out

    need = set()
    used = set(used)
    for b in bones.values():
        if b.get("chain") and any(x in used for x in below(b["name"])):
            used |= set(below(b["name"]))
    for n in used:
        while isinstance(n, str):
            if n not in bones:
                raise L.ExportError(f"weights on unknown bone {n}")
            need.add(n)
            n = bones[n]["parent"]
        if n not in std:
            raise L.ExportError(f"custom bones hang off {B.name_of(n)}, which this part does not have")

    def depth(n):
        d = 0
        while isinstance(n, str):
            n, d = bones[n]["parent"], d + 1
        return d

    taken = set(std)
    out, ids = [], {}
    for n in sorted(need, key=lambda n: (depth(n), n)):
        j = next((i for i in range(JOINT_MAX, CORE_JOINT_MAX, -1) if i not in taken), None)
        if j is None:
            raise L.ExportError("no free joint ids left")
        taken.add(j)
        ids[n] = j
    for n in sorted(need, key=lambda n: (depth(n), n)):
        b = bones[n]
        p = b["parent"]
        out.append(dict(name=n, joint=ids[n], parent=ids[p] if isinstance(p, str) else int(p),
                        world=tuple(float(x) for x in b["head"]), radius=float(b.get("radius", 0) or 0)))
    chains = []
    for n in sorted(need):
        if not bones[n].get("chain"):
            continue
        chain, cur = [ids[n]], n
        while True:
            k = [c for c in kids.get(cur, []) if c in ids]
            if len(k) != 1:
                break
            cur = k[0]
            chain.append(ids[cur])
        if len(chain) < 2:
            warnings.append(f"chain bone {n}: needs a custom bone below it, chain skipped")
            continue
        chains.append(chain)
    return out, ids, chains


def material_settings(tpl, mats, pc):
    block = bytearray(tpl["mat_block"])
    for idx in mats:
        o = idx * 160
        if block[o] != 0x43:
            continue
        if pc.get("spec_power") is not None:
            struct.pack_into("<f", block, o + 18 * 4, float(pc["spec_power"]))
        if pc.get("spec_colour") is not None:
            for w in (20, 21, 22):
                struct.pack_into("<f", block, o + w * 4, float(pc["spec_colour"]))
    tpl["mat_block"] = bytes(block)


def pow2(w, h):
    return 1 << max(2, (w - 1).bit_length()), 1 << max(2, (h - 1).bit_length())


def pil_rgba(path, size):
    from PIL import Image
    import numpy as np
    img = Image.open(path).convert("RGBA")
    w, h = img.size
    nw, nh = size(w, h)
    if (nw, nh) != (w, h):
        img = img.resize((nw, nh), Image.LANCZOS)
    return w, h, np.asarray(img, dtype=np.uint8)


def encode_textures(pc, slot, setdir, warnings):
    out = {}
    for role, path in sorted((pc.get("textures") or {}).items()):
        if not path:
            continue
        if role not in TEX_ROLES:
            warnings.append(f"{slot}: unknown texture slot {role}, skipped")
            continue
        if not os.path.exists(path):
            warnings.append(f"{slot}: {role} {path} not found, skipped")
            continue
        ow, oh, rgba = (IMAGE_LOADER or pil_rgba)(path, pow2)
        h, w = rgba.shape[:2]
        if (w, h) != (ow, oh):
            warnings.append(f"{slot}: {os.path.basename(path)} is {ow}x{oh}, scaled to {w}x{h}")
        kind = "nm" if role == "NM" else "mm" if role == "MM" else "bm"
        name = f"{slot}_{role}.rTexture"
        with open(os.path.join(setdir, name), "wb") as f:
            f.write(lp2tex.encode(rgba, kind, mips=min(5, max(1, min(w, h).bit_length() - 2))))
        out[role] = name
    return out


def export(proj, outdir):
    sid = str(proj.get("id", "")).strip()
    if not sid or not sid.isalnum():
        raise L.ExportError("set id: letters and digits only")
    name = str(proj.get("name", "")).strip()
    if not name or len(name.encode("utf-8")) > NAME_MAX_BYTES or not name.isprintable():
        raise L.ExportError(f"display name must be 1-{NAME_MAX_BYTES} bytes, printable")
    fac = str(proj.get("faction", "ALL")).upper()
    if fac not in FACTIONS:
        raise L.ExportError(f"unknown faction {fac}")
    setdir = os.path.join(outdir, f"LPC_{sid}")
    os.makedirs(setdir, exist_ok=True)
    meta = dict(id=sid, name=name, faction=fac, faction_index=FACTIONS[fac], parts={})
    if proj.get("uid"):   # the set's identity across exports (Recent Items in the game matches on it)
        meta.update(uid=str(proj["uid"]), version=int(proj.get("version", 0)), packed=int(time.time()))
    if proj.get("description"):
        meta["description"] = proj["description"]
    series = str(proj.get("template") or "2900")
    lines = [f"== {sid}: \"{name}\" ({fac}, template {series})"]
    for slot, prefix in PREFIX.items():
        pc = proj["parts"].get(slot, {})
        if not any(p == slot for m in proj["meshes"] for p in m["tri_part"]):
            lines.append(f"  {slot}: no faces, stock part kept")
            continue
        warnings = []
        tpath = template(prefix, series)
        tb = open(tpath, "rb").read()
        tpl = L.read_template(tb)
        std = {b["joint"] for b in tpl["bones"]}
        meshes, groups = part_meshes(proj, slot, std, warnings)
        if slot == "body" and pc.get("keep_stock_hands", True):
            hands = stock_hands(tb, groups, pc.get("hand_cell"))
            if hands:
                meshes += hands
                warnings.append(f"stock hands kept for groups {sorted({m['group'] for m in hands})}")
        used = {j for m in meshes for v in m["verts"] for j, w in v["weights"] if isinstance(j, str)}
        customs, ids, chains = custom_bones(proj, tpl, used, warnings)
        for m in meshes:
            for v in m["verts"]:
                v["weights"] = [(ids[j] if isinstance(j, str) else j, w) for j, w in v["weights"]]
        material_settings(tpl, {m["mat"] for m in meshes}, pc)
        data, rep = L.build_model(tpl, customs, meshes, shadow=True)
        fname = f"{slot}.rModel"
        with open(os.path.join(setdir, fname), "wb") as f:
            f.write(data)
        part = dict(file=fname, template=os.path.basename(tpath), custom_joints={c["name"]: c["joint"] for c in customs})
        if str(pc.get("effects", "none")) != "template":
            part["effects"] = "none"
        if int(pc.get("lore", 0)) > 0:
            part["lore"] = min(int(pc["lore"]), 2)
        if chains:
            cname = f"{slot}.rChain"
            with open(os.path.join(setdir, cname), "wb") as f:
                f.write(rchain.build(chains))
            part["chain"] = cname
        tex = encode_textures(pc, slot, setdir, warnings)
        if tex:
            part["textures"] = tex
        if slot == "back" and pc.get("weapon_offset") and any(abs(float(x)) > 1e-4 for x in pc["weapon_offset"]):
            part["weapon_offset"] = [round(float(x), 3) for x in pc["weapon_offset"]]
        meta["parts"][slot] = part
        lines.append(f"  {slot}: {rep['vertices']} verts, {rep['triangles']} tris, {rep['meshes']} pieces, "
                     f"{rep['bones']} bones ({rep['custom_bones']} custom), {rep['bytes'] // 1024} KB")
        if customs:
            lines.append("    custom joints: " + ", ".join(f"{c['name']}={c['joint']}" for c in customs))
        if chains:
            lines.append("    chains: " + "; ".join(",".join(map(str, c)) for c in chains))
        if tex:
            lines.append("    textures: " + ", ".join(f"{r}={f}" for r, f in tex.items()))
        for w in warnings + rep["warnings"]:
            lines.append("    WARNING: " + w)
    if not meta["parts"]:
        raise L.ExportError("no faces assigned to any part")
    letters = str(proj.get("colours", "")).upper()
    if not letters:
        own = {r[3] for p in meta["parts"].values() for r in p.get("textures", {}) if r.startswith("BM_")}
        letters = "".join(sorted(own | {"A"}))
    meta["colours"] = "".join(c for i, c in enumerate(letters) if c in "ABCD" and c not in letters[:i]) or "A"
    with open(os.path.join(setdir, "lpc.json"), "w") as f:
        json.dump(meta, f, indent=1, ensure_ascii=False)
    lines.append(f"  colours: {meta['colours']}  -> {setdir}")
    return "\n".join(lines)


if __name__ == "__main__":
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    try:
        print(export(json.load(open(sys.argv[1])), sys.argv[2]))
        print("LP2 export done")
    except (L.ExportError, OSError, ValueError) as e:
        print("LP2 EXPORT ERROR:", e)
        sys.exit(1)
