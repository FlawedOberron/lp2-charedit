"""LP2 Character Parts: make Lost Planet 2 custom part sets (LPC_<id>/ with lpc.json) in Blender.

Layout of a set (New Character makes it):
  LPC_<id>            the set (id, display name, faction, template ... in the LP2 sidebar)
    LP2_rig           the stock skeleton; extra bones you add become custom bones (tick Chain for physics)
    body / head / back / legs    part collections: every mesh in one is part of that part
      LHand_Grip ...  hand pose meshes (body): LHand_Grip/Open, RHand_Grip/Open/Fist/Peace/Point/Thumb
    LP2_reference     the stock parts as wireframe, never exported
Blender's usual orientation: the character faces -Y, its left is +X. The export mirrors into LP2's space."""
import os

import bpy
from bpy.props import (BoolProperty, EnumProperty, FloatProperty, FloatVectorProperty, IntProperty, PointerProperty,
                       StringProperty)

from . import core, gamedata

FACTIONS = [("ALL", "Any faction", ""), ("RND", "Rounders", ""), ("FJ", "Fight Junkies", ""),
            ("SPE", "Snow Pirate Elites", ""), ("NEV", "NEVEC Black Ops", ""), ("FF", "Femmes Fatales", "")]
TEMPLATES = [(s, f"{n} ({s})", f"Stock {s} parts: skeleton bind pose, materials, hands") for s, n in gamedata.SERIES_NAMES.items()]
LORE = [("0", "Not lore", ""), ("1", "Lore-adjacent", ""), ("2", "Lore-accurate", "")]
TEX_HELP = {"bm_a": "Colour A (base map)", "bm_b": "Colour B", "bm_c": "Colour C", "bm_d": "Colour D",
            "nm": "Normal map", "mm": "Mask map (specular etc.)"}


def prefs(context):
    return context.preferences.addons[__package__].preferences


class LP2CollectionProps(bpy.types.PropertyGroup):
    role: EnumProperty(items=[("NONE", "None", ""), ("SET", "Set", ""), ("PART", "Part", ""), ("REFERENCE", "Reference", "")])
    # set
    set_id: StringProperty(name="Set id", description="Letters and digits: the folder name LPC_<id>; a new id is a new set")
    display_name: StringProperty(name="Name", description="Shown in the game's menus (up to 43 bytes)")
    faction: EnumProperty(name="Faction", items=FACTIONS)
    description: StringProperty(name="Description")
    template: EnumProperty(name="Template", items=TEMPLATES,
                           description="Stock set the parts are built on (rig and reference come from it when the set is made)")
    colours: StringProperty(name="Colours", description="Colour variants offered (e.g. ABCD); empty: the ones you gave textures for")
    uid: StringProperty()
    uid_for: StringProperty()
    version: IntProperty(min=0)
    export_dir: StringProperty(name="Export to", subtype="DIR_PATH",
                               description="Folder the LPC_<id> set goes in (empty: the game's Parts folder)")
    # part
    slot: EnumProperty(items=[("BODY", "Body", ""), ("HEAD", "Head", ""), ("BACK", "Back", ""), ("LEGS", "Legs", "")])
    mat: IntProperty(name="Material", min=0, description="Template material for meshes whose material has no lp2_mat")
    keep_effects: BoolProperty(name="Keep template lamps / effects")
    lore: EnumProperty(name="Lore", items=LORE)
    use_spec_power: BoolProperty(name="Specular power")
    spec_power: FloatProperty(name="Power", default=30.0, min=1.0, max=2000.0)
    use_spec_colour: BoolProperty(name="Specular level")
    spec_colour: FloatProperty(name="Level", default=1.0, min=0.0, max=4.0)
    keep_stock_hands: BoolProperty(name="Keep stock hands", default=True,
                                   description="Hand poses without a hand mesh of yours use the template's")
    weapon_offset: FloatVectorProperty(name="Weapon offset", size=3, description="Back part: shift of the carried weapon (cm)")
    tex_bm_a: StringProperty(name="BM A", subtype="FILE_PATH", description=TEX_HELP["bm_a"])
    tex_bm_b: StringProperty(name="BM B", subtype="FILE_PATH", description=TEX_HELP["bm_b"])
    tex_bm_c: StringProperty(name="BM C", subtype="FILE_PATH", description=TEX_HELP["bm_c"])
    tex_bm_d: StringProperty(name="BM D", subtype="FILE_PATH", description=TEX_HELP["bm_d"])
    tex_nm: StringProperty(name="NM", subtype="FILE_PATH", description=TEX_HELP["nm"])
    tex_mm: StringProperty(name="MM", subtype="FILE_PATH", description=TEX_HELP["mm"])


class LP2Preferences(bpy.types.AddonPreferences):
    bl_idname = __package__
    game_dir: StringProperty(name="Lost Planet 2 folder", subtype="DIR_PATH",
                             description="The game's install folder (has nativePC in it)")

    def draw(self, context):
        col = self.layout.column()
        col.prop(self, "game_dir")
        cache = core.cache_dir()
        col.label(text="Game data: " + ("ready" if gamedata.have(cache) else "not baked yet"))
        col.operator("lp2.bake", icon="IMPORT")


def game_dir(context):
    return bpy.path.abspath(prefs(context).game_dir).rstrip("/\\")


class LP2_OT_bake(bpy.types.Operator):
    bl_idname = "lp2.bake"
    bl_label = "Bake game data"
    bl_description = "Read the stock skeleton, parts and hands from your game's CustomParts archives"

    def execute(self, context):
        g = game_dir(context)
        if not g:
            self.report({"ERROR"}, "Set the Lost Planet 2 folder first")
            return {"CANCELLED"}
        try:
            txt = gamedata.bake(g, core.cache_dir(), gamedata.game_series(g))
        except Exception as e:
            self.report({"ERROR"}, str(e))
            return {"CANCELLED"}
        self.report({"INFO"}, "Game data baked: " + txt)
        return {"FINISHED"}


class LP2_OT_new_set(bpy.types.Operator):
    bl_idname = "lp2.new_set"
    bl_label = "New Character"
    bl_description = "A new part set: LP2 rig, body/head/back/legs collections, stock hands and reference"
    bl_options = {"REGISTER", "UNDO"}
    set_id: StringProperty(name="Set id", default="mychar")
    display_name: StringProperty(name="Name", default="My Character")
    faction: EnumProperty(name="Faction", items=FACTIONS)
    template: EnumProperty(name="Template", items=TEMPLATES)
    hands: BoolProperty(name="Stock hand meshes", default=True, description="Start from the template's hands (named and weighted)")
    reference: BoolProperty(name="Stock reference", default=True, description="The template's parts as wireframe to build around")

    def invoke(self, context, event):
        return context.window_manager.invoke_props_dialog(self)

    def execute(self, context):
        if not self.set_id.isalnum():
            self.report({"ERROR"}, "Set id: letters and digits only")
            return {"CANCELLED"}
        if bpy.context.mode != "OBJECT":
            bpy.ops.object.mode_set(mode="OBJECT")
        try:
            core.new_set(context, self.set_id, self.display_name, self.faction, self.template, self.hands, self.reference)
        except Exception as e:
            self.report({"ERROR"}, str(e))
            return {"CANCELLED"}
        return {"FINISHED"}


def _set_or_report(op, context):
    s = core.active_set(context)
    if s is None:
        op.report({"ERROR"}, "No LP2 set in the scene (New Character)")
    return s


class LP2_OT_add_hands(bpy.types.Operator):
    bl_idname = "lp2.add_hands"
    bl_label = "Add Stock Hands"
    bl_description = "The template's hand pose meshes, named and weighted, for the poses the set has no mesh for yet"
    bl_options = {"REGISTER", "UNDO"}

    def execute(self, context):
        s = _set_or_report(self, context)
        if s is None:
            return {"CANCELLED"}
        have = {core.base_name(o.name).lower() for o in s.all_objects}
        made = core.add_stock_hands(s, core.rig_of(s), core.cache_dir(), s.lp2.template)
        for ob in made:
            if core.base_name(ob.name).lower() != ob.name.lower() or ob.name.lower() in have:
                bpy.data.objects.remove(ob)  # a hand of that pose exists already
        return {"FINISHED"}


class LP2_OT_add_reference(bpy.types.Operator):
    bl_idname = "lp2.add_reference"
    bl_label = "Add Stock Reference"
    bl_description = "The template's parts as wireframe (never exported)"
    bl_options = {"REGISTER", "UNDO"}

    def execute(self, context):
        s = _set_or_report(self, context)
        if s is None:
            return {"CANCELLED"}
        if any(c.lp2.role == "REFERENCE" for c in s.children_recursive):
            self.report({"INFO"}, "The set has a reference already")
            return {"CANCELLED"}
        core.add_reference(s, core.rig_of(s), core.cache_dir(), s.lp2.template, with_hands=False)
        return {"FINISHED"}


def _show_report(context, title, text):
    t = bpy.data.texts.get("LP2 report") or bpy.data.texts.new("LP2 report")
    t.clear()
    t.write(text + "\n")

    def draw(self, _ctx):
        for line in text.splitlines()[:40]:
            self.layout.label(text=line)
    if not bpy.app.background and context.window is not None:
        context.window_manager.popup_menu(draw, title=title)


class LP2_OT_check(bpy.types.Operator):
    bl_idname = "lp2.check"
    bl_label = "Check"
    bl_description = "Look for problems the export would hit (weights, bones, names) without writing anything"

    def execute(self, context):
        s = _set_or_report(self, context)
        if s is None:
            return {"CANCELLED"}
        notes = []
        try:
            proj = core.build_project(context, s, notes)
        except core.SceneError as e:
            self.report({"ERROR"}, str(e))
            return {"CANCELLED"}
        lines = [f"{len(proj['meshes'])} meshes, {sum(len(m['tris']) for m in proj['meshes'])} triangles, "
                 f"{len(proj['bones'])} custom bones"]
        for slot in core.PARTS:
            ms = [m for m in proj["meshes"] if m["tri_part"] and m["tri_part"][0] == slot]
            lines.append(f"  {slot}: " + (", ".join(m["name"] for m in ms) if ms else "stock part kept"))
        if not s.lp2.set_id.isalnum():
            notes.append("set id: letters and digits only")
        if not s.lp2.display_name or len(s.lp2.display_name.encode()) > 43:
            notes.append("name: 1-43 bytes")
        lines += ["  NOTE: " + n for n in notes]
        _show_report(context, "LP2 check: " + ("notes below" if notes else "OK"), "\n".join(lines))
        return {"FINISHED"}


class LP2_OT_export(bpy.types.Operator):
    bl_idname = "lp2.export"
    bl_label = "Export Set"
    bl_description = "Write the LPC_<id> set (lpc.json, models, chains, textures)"

    def execute(self, context):
        s = _set_or_report(self, context)
        if s is None:
            return {"CANCELLED"}
        out = bpy.path.abspath(s.lp2.export_dir) if s.lp2.export_dir else ""
        if not out:
            g = game_dir(context)
            if not g:
                self.report({"ERROR"}, "Set 'Export to', or the game folder in the add-on preferences")
                return {"CANCELLED"}
            out = os.path.join(g, "Parts")
        os.makedirs(out, exist_ok=True)
        try:
            text = core.export_set(context, s, out)
        except Exception as e:
            self.report({"ERROR"}, f"Export failed: {e}")
            return {"CANCELLED"}
        _show_report(context, "LP2 export done", text)
        self.report({"INFO"}, f"Exported to {out}")
        return {"FINISHED"}


class LP2_PT_main(bpy.types.Panel):
    bl_space_type, bl_region_type, bl_category = "VIEW_3D", "UI", "LP2"
    bl_label = "LP2 Character"

    def draw(self, context):
        lay = self.layout
        if not gamedata.have(core.cache_dir()):
            lay.label(text="Set the game folder and bake", icon="ERROR")
            lay.label(text="(Preferences > Add-ons > LP2)")
            lay.operator("lp2.bake", icon="IMPORT")
            return
        s = core.active_set(context)
        lay.operator("lp2.new_set", icon="ARMATURE_DATA")
        if s is None:
            return
        p = s.lp2
        box = lay.box()
        box.label(text=s.name, icon="OUTLINER_COLLECTION")
        for k in ("set_id", "display_name", "faction", "description", "colours"):
            box.prop(p, k)
        box.label(text=f"Template: {p.template} (fixed when the set was made)")
        row = lay.row(align=True)
        row.operator("lp2.add_hands", icon="VIEW_PAN")
        row.operator("lp2.add_reference", icon="MOD_WIREFRAME")


class LP2_PT_part(bpy.types.Panel):
    bl_space_type, bl_region_type, bl_category = "VIEW_3D", "UI", "LP2"
    bl_label = "Part"
    bl_parent_id = "LP2_PT_main"

    @classmethod
    def poll(cls, context):
        return core.active_set(context) is not None

    def draw(self, context):
        s = core.active_set(context)
        lay = self.layout
        lay.prop(context.scene, "lp2_part", expand=True)
        pc = core.part_collection(s, context.scene.lp2_part.lower())
        if pc is None:
            lay.label(text="No collection for this part", icon="ERROR")
            return
        q = pc.lp2
        lay.prop(q, "mat")
        lay.prop(q, "lore")
        lay.prop(q, "keep_effects")
        if q.slot == "BODY":
            lay.prop(q, "keep_stock_hands")
        if q.slot == "BACK":
            lay.prop(q, "weapon_offset")
        row = lay.row(align=True)
        row.prop(q, "use_spec_power", text="")
        sub = row.row()
        sub.enabled = q.use_spec_power
        sub.prop(q, "spec_power")
        row = lay.row(align=True)
        row.prop(q, "use_spec_colour", text="")
        sub = row.row()
        sub.enabled = q.use_spec_colour
        sub.prop(q, "spec_colour")
        col = lay.column(align=True)
        col.label(text="Textures (PNG etc.)")
        for k in TEX_HELP:
            col.prop(q, "tex_" + k)


class LP2_PT_bone(bpy.types.Panel):
    bl_space_type, bl_region_type, bl_category = "VIEW_3D", "UI", "LP2"
    bl_label = "Bone"
    bl_parent_id = "LP2_PT_main"

    @classmethod
    def poll(cls, context):
        ob = context.active_object
        return ob is not None and ob.type == "ARMATURE" and ob.get("lp2_rig") and context.active_bone is not None

    def draw(self, context):
        b = context.active_bone
        lay = self.layout
        if "lp2_joint" in b:
            lay.label(text=f"Stock joint {int(b['lp2_joint'])}: {b.name}")
            return
        lay.label(text="Custom bone")
        lay.prop(b, "lp2_chain")
        lay.prop(b, "lp2_radius")


class LP2_PT_export(bpy.types.Panel):
    bl_space_type, bl_region_type, bl_category = "VIEW_3D", "UI", "LP2"
    bl_label = "Export"
    bl_parent_id = "LP2_PT_main"

    @classmethod
    def poll(cls, context):
        return core.active_set(context) is not None

    def draw(self, context):
        s = core.active_set(context)
        lay = self.layout
        lay.prop(s.lp2, "export_dir")
        row = lay.row(align=True)
        row.operator("lp2.check", icon="CHECKMARK")
        row.operator("lp2.export", icon="EXPORT")
        if s.lp2.uid:
            lay.label(text=f"Version {s.lp2.version}")


CLASSES = [LP2CollectionProps, LP2Preferences, LP2_OT_bake, LP2_OT_new_set, LP2_OT_add_hands, LP2_OT_add_reference,
           LP2_OT_check, LP2_OT_export, LP2_PT_main, LP2_PT_part, LP2_PT_bone, LP2_PT_export]
BONE_PROPS = {
    "lp2_chain": lambda: BoolProperty(name="Physics chain", description="This bone and the custom bones below it swing (capes, hair, straps)"),
    "lp2_radius": lambda: FloatProperty(name="Collision radius", min=0.0, description="cm; 0 = none"),
}


def register():
    for c in CLASSES:
        bpy.utils.register_class(c)
    bpy.types.Collection.lp2 = PointerProperty(type=LP2CollectionProps)
    bpy.types.Scene.lp2_part = EnumProperty(items=[("BODY", "Body", ""), ("HEAD", "Head", ""), ("BACK", "Back", ""),
                                                   ("LEGS", "Legs", "")])
    for k, f in BONE_PROPS.items():
        setattr(bpy.types.Bone, k, f())
        setattr(bpy.types.EditBone, k, f())


def unregister():
    for k in BONE_PROPS:
        delattr(bpy.types.Bone, k)
        delattr(bpy.types.EditBone, k)
    del bpy.types.Scene.lp2_part
    del bpy.types.Collection.lp2
    for c in reversed(CLASSES):
        bpy.utils.unregister_class(c)
