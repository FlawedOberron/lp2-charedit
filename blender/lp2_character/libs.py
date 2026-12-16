"""The exporter, bake and lp2-tools modules. A built add-on (blender/build.py) carries them in lib/; run from the
lp2-charedit checkout it uses ../../tools and ~/Projects/lp2-tools instead."""
import importlib.util
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
LIB = os.path.join(HERE, "lib")
REPO_TOOLS = os.path.normpath(os.path.join(HERE, "..", "..", "tools"))
LP2_TOOLS = os.path.expanduser("~/Projects/lp2-tools")


def _paths():
    if os.path.isdir(LIB):
        return LIB, LIB
    return REPO_TOOLS, LP2_TOOLS


def _load(alias, filename):
    if alias in sys.modules:
        return sys.modules[alias]
    own, tools = _paths()
    if tools not in sys.path:
        sys.path.insert(0, tools)
    path = os.path.join(own, filename)
    spec = importlib.util.spec_from_file_location(alias, path)
    mod = importlib.util.module_from_spec(spec)
    sys.modules[alias] = mod
    spec.loader.exec_module(mod)
    return mod


def exporter():
    return _load("lp2c_export", "lp2c_export.py" if os.path.isdir(LIB) else "export.py")


def baker():
    return _load("lp2c_bake", "lp2c_bake.py" if os.path.isdir(LIB) else "bake.py")


def tools_module(name):
    own, tools = _paths()
    if tools not in sys.path:
        sys.path.insert(0, tools)
    return importlib.import_module(name)
