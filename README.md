# LP2 Character Importer

Imports a mesh as a Lost Planet 2 (Recolonised) custom character part set without Blender: fit it to the stock
skeleton, cut it into the four part slots, weight it, add cloth / chain bones, set textures and specular, preview it
on stock motions, and export `LPC_<id>/` (lpc.json, .rModel, .rChain, .rTexture) for the dll's `Parts\` folder.

Godot 4.7 app (`./run.sh [mesh or .lp2char]`) plus Python tools (need [lp2-tools](https://github.com/FlawedOberron/lp2-tools)
cloned to `~/Projects/lp2-tools` and, for bake, the extracted game files in `~/Projects/lp2-assets`). Loading the
exported parts in game needs the [xlive-steamworks-lp2](https://github.com/FlawedOberron/xlive-steamworks-lp2) dll.

**Status:** early. Exported part sets haven't been tested in game yet; the Blender import is tested on generated rigs only.

## Setup

    python3 tools/bake.py        # data/: stock skeleton, the 2900 parts as reference meshes, preview motions
    ./run.sh

`data/` is derived from the game files: it stays local (gitignored).

## Workflow

1. **Mesh**: Import a Blender file (see below), glTF / GLB / FBX (metres) or OBJ (OBJs under 5 units tall are taken as metres). Move / rotate /
   scale, *Fit stock height*, *Stand on floor*, *Mirror X*, *Apply transform*. Stock parts show for reference
   (per-part toggles, opacity, which stock hand pose; *Reference* in the view bar hides them all). *Export reference…*
   saves the stock parts, each hand pose and the full skeleton as glTF to model against. Top bar: *Recent* projects.
2. **Parts**: Select faces with the brush or *Joined* (click = connected island; Ctrl removes). Assign to
   Body / Head / Back / Legs, or *Guess parts from stock* (nearest stock vertex). Mesh groups, hand poses
   (200-207: replace hands), template material per face. *Split to new mesh*, delete, nudge / inflate / flip.
   *Parts* in the view bar hides finished parts: hidden faces can't be selected, painted or changed.
   **Hands**: *Export hands…* saves the stock hand poses as `LHand_Grip`, `RHand_Grip`, `LHand_Open`, `RHand_Open`,
   `RHand_Fist`, `RHand_Peace`, `RHand_Point`, `RHand_Thumb` (wrist at 0,0,0). Model yours on them, keep the names
   and wrist origin, and *Import hands…*: each goes onto its wrist as that pose, weighted like the stock hand.
3. **Weights**: *Copy from stock* (nearest stock vertex of the same part: best near the body), *Auto from bones*
   (bone distance, includes custom bones under the part's joints), smooth, clear, fill. Paint: pick a bone (list or
   Ctrl+click a joint), LMB add / Ctrl+LMB remove, modes add / subtract / blend.
4. **Bones**: custom bones off any joint: *Add bone*, *Add chain* (N bones down, first one marked as a physics
   chain root), name, parent, head position, chain flag, radius.
4b. **Pose** (Bones tab, for meshes not in the stock pose): Pose mode, click a joint and drag (turns around the view
   direction) or type its turn; Arms down N degrees; mirror a joint or the whole -X side. Stock parts follow. Weight
   (both tools use the posed skeleton), then *Bind to stock pose* moves the mesh into the stock pose by its weights.
   Check: `./run.sh --test-pose MESH [PNG]`.
5. **Character**: set id, name (43 bytes max), faction, description, colour letters; per part: default material,
   template lamps on/off, keep stock hands (body), back weapon offset (joint 100, yellow dot), specular power /
   strength overrides, texture slots BM_A-D / NM / MM, and a preview (lit, MM mask, specular only; MM channel and
   normal map green flip selectable while the in-game meaning is pinned down).
6. **Export** (top bar or Character tab): pick a folder; `tools/export.py` builds `LPC_<id>/` and shows its report.

Bottom bar: preview motions (play / scrub / speed). Editing tools return to the rest pose.

## Notes

- Space: LP2 bind space, cm, Y-up, +Z forward, pelvis at the origin (feet at about y = -113). LP2 is left-handed
  (a character's left is -X), modelling software right-handed (left is +X): every mesh import (Blender, glTF, FBX,
  OBJ) is mirrored in X and every glTF export mirrored back, so models look the same in both and in game. The one
  exception is an OBJ with an `.lp2rig.json` beside it (LP1 rips, already in game space).
- Seam vertices shared between two parts can carry the other part's joints: export moves those weights up the
  skeleton to the nearest joint the part has, and says so.
- Faces with no part are not exported; parts with no faces keep the stock part.
- Custom joint ids are handed out from 127 down per part, as the Blender exporter does.
- No undo yet: save often (Ctrl+S).
- Blender files (`tools/blend_import.py`, run inside Blender, Flatpak or on PATH): visible meshes in the rest pose, with modifiers
  and shape keys applied. Bones map to LP2 joints by LP2's names, then Mixamo / Rigify / Unreal / CC / Bip01 / VRM names, then the
  rig's shape for any core joint left (reported, worth checking). Fingers, toes, twists and spine extras merge into their joint, and
  face bones into the head. Other weighted bones become custom bones under their nearest kept ancestor; unweighted ones go. The rig
  is turned to face +Z and mirrored to LP2's left at -X (unless its left bones already sit at -X). "Fit rig to LP2 pose" then moves the mesh with its bones so joints land on
  the stock skeleton (height, limb lengths, A-pose to T-pose). A dialog reports what went where.
- Blender check: `./run.sh --test-blend FILE.blend OUTDIR [PNG [view mode [motion]]]`. Rigs for it: `tools/test_blend_import.py`.
- Checks: `./run.sh --test MESH OUTDIR` (headless-capable: import, fit, guess parts, weights, chain, save/open,
  export) and `./run.sh --shot MESH PNG [tab] [view] [motion]` (screenshot).

## Project file (.lp2char)

JSON: `meta`, `parts` (per slot settings), `bones` (custom: name, parent joint or name, head cm, chain, radius),
`meshes` (vertices as imported + transform, per triangle part / group / material, per vertex weights).
`tools/export.py` takes a flattened version (transform applied, part names), written to the app's user folder.

## License

MIT (see LICENSE).
