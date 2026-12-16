"""Reference data from the player's own game files: the part templates (rModel) out of
nativePC/arcXmlTmpPC/CustomParts/<prefix><series>.arc, then skeleton.json + stock_<slot>[_<series>].json (tools/bake.py)."""
import json
import os
import zlib

from . import libs

SLOTS = [("body", "bd"), ("legs", "lg"), ("head", "hd"), ("back", "bk")]
# charedit's template list (main.gd TEMPLATES)
SERIES_NAMES = {"2900": "Femmes Fatales", "2100": "Snow Pirate Elites", "2000": "Fight Junkies", "2200": "NEVEC",
                "2600": "Rounders", "2300": "Fight Junkies", "2400": "NEVEC", "2500": "Snow Pirate Elites",
                "2700": "Rounders", "2800": "Fight Junkies"}
RMODEL_HASH = (zlib.crc32(b"rModel") ^ 0xFFFFFFFF) & 0x7FFFFFFF


def custom_parts_dir(game):
    return os.path.join(game, "nativePC", "arcXmlTmpPC", "CustomParts")


def game_series(game):
    """template series the game folder has all four parts of"""
    d = custom_parts_dir(game)
    return [s for s in SERIES_NAMES if all(os.path.isfile(os.path.join(d, f"{p}{s}.arc")) for _, p in SLOTS)]


def extract_models(arc_path, out_dir):
    arcx = libs.tools_module("arcx")
    data = open(arc_path, "rb").read()
    n = 0
    root = os.path.abspath(out_dir)
    for name, th, cs, ds, flags, off in arcx.entries(data):
        if th != RMODEL_HASH:
            continue
        raw = data[off:off + cs]
        body = zlib.decompress(raw) if cs != ds or raw[:1] == b"\x78" else raw
        out = os.path.abspath(os.path.join(out_dir, *name.split("\\")) + ".rModel")
        if os.path.commonpath([out, root]) != root:
            raise ValueError(f"bad archive entry name {name!r}")
        os.makedirs(os.path.dirname(out), exist_ok=True)
        with open(out, "wb") as f:
            f.write(body)
        n += 1
    return n


def raw_dir(cache):
    return os.path.join(cache, "raw")


def data_dir(cache):
    return os.path.join(cache, "data")


def have(cache, series="2900"):
    d = data_dir(cache)
    sfx = "" if series == "2900" else f"_{series}"
    return os.path.isfile(os.path.join(d, "skeleton.json")) and all(
        os.path.isfile(os.path.join(d, f"stock_{slot}{sfx}.json")) for slot, _ in SLOTS)


def bake(game, cache, series_list):
    """extract + bake 2900 (always: the skeleton comes from it) and series_list; returns a short report"""
    src = custom_parts_dir(game)
    if not os.path.isdir(src):
        raise FileNotFoundError(f"no nativePC/arcXmlTmpPC/CustomParts in {game}: pick the Lost Planet 2 folder")
    series_list = ["2900"] + [s for s in series_list if s != "2900"]
    for s in series_list:
        for _, p in SLOTS:
            arc = os.path.join(src, f"{p}{s}.arc")
            if not os.path.isfile(arc):
                raise FileNotFoundError(f"{p}{s}.arc missing in {src}")
            if extract_models(arc, os.path.join(raw_dir(cache), f"{p}{s}")) == 0:
                raise ValueError(f"no model in {p}{s}.arc")
    bk = libs.baker()
    bk.RAW = raw_dir(cache)
    out = data_dir(cache)
    os.makedirs(out, exist_ok=True)
    sk = bk.skeleton()
    with open(os.path.join(out, "skeleton.json"), "w") as f:
        json.dump(sk, f)
    for s in series_list:
        sfx = "" if s == "2900" else f"_{s}"
        for slot, p in SLOTS:
            with open(os.path.join(out, f"stock_{slot}{sfx}.json"), "w") as f:
                json.dump(bk.stock_mesh(p, s), f)
    return f"{len(sk)} joints; templates {', '.join(series_list)}"


def load(cache, name):
    with open(os.path.join(data_dir(cache), name)) as f:
        return json.load(f)


def stock(cache, slot, series="2900"):
    return load(cache, f"stock_{slot}.json" if series == "2900" else f"stock_{slot}_{series}.json")
