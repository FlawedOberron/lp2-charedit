#!/usr/bin/env python3
"""Builds the Blender add-on zip (an extension: Blender 4.2+, Edit > Preferences > Get Extensions > Install from Disk).

  blender/build.py [OUT_DIR]      default: blender/dist

Copies the add-on, tools/export.py + bake.py (as lp2c_export / lp2c_bake) and the lp2-tools modules they need into
lib/. Nothing game-derived goes in: the add-on bakes that from the player's own game folder."""
import os
import shutil
import sys
import tempfile
import zipfile
import tomllib

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.dirname(HERE)
ADDON = os.path.join(HERE, "lp2_character")
TOOLS = os.path.expanduser("~/Projects/lp2-tools")
LP2_TOOLS_MODULES = ["lp2model", "lp2tex", "rchain", "lp2bones", "mod2obj", "lp2pose", "lp2emotes", "arcx"]


def main():
    out = sys.argv[1] if len(sys.argv) > 1 else os.path.join(HERE, "dist")
    ver = tomllib.load(open(os.path.join(ADDON, "blender_manifest.toml"), "rb"))["version"]
    os.makedirs(out, exist_ok=True)
    zpath = os.path.join(out, f"lp2_character-{ver}.zip")
    with tempfile.TemporaryDirectory() as tmp:
        dst = os.path.join(tmp, "lp2_character")
        shutil.copytree(ADDON, dst, ignore=shutil.ignore_patterns("__pycache__", "*.pyc", "lib"))
        lib = os.path.join(dst, "lib")
        os.makedirs(lib)
        shutil.copy(os.path.join(REPO, "tools", "export.py"), os.path.join(lib, "lp2c_export.py"))
        shutil.copy(os.path.join(REPO, "tools", "bake.py"), os.path.join(lib, "lp2c_bake.py"))
        for m in LP2_TOOLS_MODULES:
            shutil.copy(os.path.join(TOOLS, m + ".py"), lib)
        shutil.copy(os.path.join(REPO, "LICENSE"), dst)
        shutil.copy(os.path.join(HERE, "README.md"), dst)
        with zipfile.ZipFile(zpath, "w", zipfile.ZIP_DEFLATED) as z:
            for root, _, files in os.walk(dst):
                for f in sorted(files):
                    p = os.path.join(root, f)
                    z.write(p, os.path.relpath(p, dst))
    print(zpath)


if __name__ == "__main__":
    main()
