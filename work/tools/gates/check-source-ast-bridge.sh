#!/bin/bash
# check-source-ast-bridge.sh -- the source-index bridge's own tests, as a gate.
#
# The baseline fixture pins the JSON shape the two lockstep gates read, and nothing else notices a
# schema change that stays valid JSON: the client checks the fields it consumes, never the ones a
# change adds, drops or re-spans. The bridge lives one directory over (it is a subsystem: four Zig
# sources, its client and its fixtures), so this file exists to keep gates/ one file per gate.
set -eu
exec "$(CDPATH= cd -- "$(dirname -- "$0")/../source-ast" && pwd)/run.sh" test
