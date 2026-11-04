#!/bin/sh
# Start the LP2 Character Importer (Godot 4.7 from ~/Applications). Extra arguments go to the app, e.g.
#   ./run.sh ~/somewhere/mychar.lp2char   (or a mesh to import)
GODOT="${GODOT:-$HOME/Applications/Godot_v4.7/Godot_v4.7-stable_linux.x86_64}"
exec "$GODOT" --path "$(dirname "$(readlink -f "$0")")" -- "$@"
