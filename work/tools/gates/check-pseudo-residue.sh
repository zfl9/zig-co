#!/bin/bash
# check-pseudo-residue.sh -- verify the z lowering pass never hands a residual pseudo-instruction to the backend.
#
# `zPseudoResidue` (src/codegen/llvm.zig) prints "... was not lowered by the z lowering pass" when a
# `z_*` pseudo-instruction survives lowering and reaches codegen. That arm exists only to stop a
# miscompile, so the message appearing in a case log means a body whose AIR was still
# incomplete reached the backend: the pass must have reported the residue at the function
# source instead (a fresh error on a clean compilation, a transitive failure when an earlier
# error already owns the failure). Any hit is a pass bug.
#
# Why this needs its own gate: the annotation check (check-reject-annotations.sh) tolerates
# error lines no annotation covers, because error recovery can legitimately cascade after the
# first failure. The backstop cascade used to be the motivating example of that tolerance --
# before the pass failed residue-bearing bodies, 21 reject cases reached codegen and printed
# a bogus backstop error, which the annotation check counted as `uncovered` without failing.
# This gate pins the invariant the tolerance hid.
#
# The fragment it greps for belongs to another file, so an empty scan is only meaningful while that
# fragment still exists: the gate re-reads the message site first and fails when the wording moved,
# because a reworded diagnostic would otherwise leave this check green forever.
#
# Usage: ./work/gates.sh invokes this against the reject transcript. Manual use:
#   ./work/tools/gates/check-pseudo-residue.sh [log-dir]
#   log-dir defaults to work/log/run-reject (the symlink the matrix keeps pointing at its
#   newest run).
set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=../lib/dir.sh
source "$SCRIPT_DIR/../lib/dir.sh"
LOG_DIR="${1:-$PROJ_ROOT/work/log/run-reject}"
if [ ! -d "$LOG_DIR" ]; then
    echo "no log directory at $LOG_DIR; run ./work/run-reject.sh first" >&2
    exit 2
fi
# Anchor on the stable part of the wording so a note appended to the message does not hide it.
pattern='was not lowered by the z lowering pass'
backstop_src="$PROJ_ROOT/src/codegen/llvm.zig"
if ! grep -qF -- "$pattern" "$backstop_src" 2>/dev/null; then
    echo "pseudo residue check: FAIL -- the backstop message is gone from ${backstop_src#"$PROJ_ROOT"/}" >&2
    echo "  the gate greps logs for it and would pass silently; update the pattern here and in llvm.zig" >&2
    exit 1
fi
hits="$(grep -rl -- "$pattern" "$LOG_DIR"/*.log 2>/dev/null)"
if [ -n "$hits" ]; then
    echo "backend pseudo-instruction backstop fired (a residue-bearing body reached codegen):"
    printf '%s\n' "$hits"
    exit 1
fi
echo "pseudo residue check: OK (no backend backstop fired)"
