#!/bin/bash
# sweep.sh -- environment shell for the gate-teeth sweep.
#
# The case registry, fixture mechanics and verdict accounting live in sweep/.
# This wrapper stays in shell because scratch, cache trimming and the cache
# export belong to lib/dir.sh: every gate started by a tooth inherits them.
set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=../lib/dir.sh
source "$SCRIPT_DIR/../lib/dir.sh"

SCRATCH="$(zig_co_scratch_dir sweep-gate-teeth)"
zig_co_trim_all || exit 2
zig_co_use_cache gates/runner/local

exec python3 "$SCRIPT_DIR/sweep/main.py" --scratch "$SCRATCH" "$@"
