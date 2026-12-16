# LP2 Character Parts (Blender add-on)

Make Lost Planet 2 custom part sets in Blender 4.2 or newer. It writes the same `LPC_<id>` sets as the Character Importer.

## Install
1. Blender: Edit > Preferences > Get Extensions > ⌄ > **Install from Disk…**, pick `lp2_character-<version>.zip`.
2. In the add-on's preferences set **Lost Planet 2 folder** (the one with `nativePC` in it) and press **Bake game data**.
   This reads the stock skeleton, parts and hands from your own game files; nothing from the game ships with the add-on.

## Use (3D view sidebar, **LP2** tab)
- **New Character**: set id, name, faction, template. Makes:
  - `LPC_<id>`: the set
  - `LP2_rig`: the stock skeleton. Parent your meshes to it (Ctrl+P > With Automatic Weights, or paint).
  - `body` / `head` / `back` / `legs`: every mesh in one of these is that part. A part with no meshes stays stock.
  - hand meshes in `body`: `LHand_Grip`, `RHand_Grip`, `LHand_Open`, `RHand_Open`, `RHand_Fist`, `RHand_Peace`,
    `RHand_Point`, `RHand_Thumb` (the game's hand poses; only Grip and Open have a left hand). Edit them or replace
    them with your own mesh of the same name. Delete a pose to keep the template's hand for it.
    The hands export with the body part, so a set without a body mesh of yours keeps the stock body and hands.
  - `LP2_reference`: the stock parts as wireframe, never exported.
- The character faces **-Y** and its left is **+X**, the usual Blender way. The export converts to the game's space.
- **Custom bones**: add bones to `LP2_rig` under a stock bone (edit mode) and weight to them. In the Bone panel,
  tick **Physics chain** on the first bone of a cape / hair / strap chain (it needs at least one custom bone below it).
- **Part** panel: template material, lore flag, lamps/effects, specular overrides, textures (BM A-D colour variants,
  NM normal map, MM mask). Per material: a custom property `lp2_mat` (integer) picks the template material.
  Other mesh groups: custom property `lp2_group` on the object, or a name ending `_g<NN>`.
- **Check** lists what would be exported and anything that needs fixing. **Export Set** writes `LPC_<id>` to
  *Export to* (empty: the game's `Parts` folder). Each export bumps the set's version, so the game's Recent Items can tell
  a newer copy from an older one.
- Meshes with the camera (render) icon off are not exported. Modifiers are applied; the rig is read in its rest pose.

## Build (developers)
`blender/build.py [OUT_DIR]` → `lp2_character-<version>.zip`. It needs `~/Projects/lp2-tools` for the shared modules.
