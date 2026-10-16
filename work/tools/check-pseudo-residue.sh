#!/bin/bash
# check-pseudo-residue.sh -- verify the z pass never hands a residual pseudo-instruction to the backend.
#
# `zPseudoResidue` (src/codegen/llvm.zig) prints "... was not lowered by the z pass" when a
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
# Usage: ./work/run-reject.sh invokes this against its transcript. Manual use:
#   ./work/tools/check-pseudo-residue.sh [log-dir]
#   log-dir defaults to work/log/run-reject (the symlink the matrix keeps pointing at its
#   newest run).
set -o pipefail
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/../.." && pwd)"
LOG_DIR="${1:-$ROOT_DIR/work/log/run-reject}"
if [ ! -d "$LOG_DIR" ]; then
    echo "no log directory at $LOG_DIR; run ./work/run-reject.sh first" >&2
    exit 2
fi
# Anchor on the stable part of the wording so a note appended to the message does not hide it.
pattern='was not lowered by the z pass'
hits="$(grep -rl -- "$pattern" "$LOG_DIR"/*.log 2>/dev/null)"
if [ -n "$hits" ]; then
    echo "backend pseudo-instruction backstop fired (a residue-bearing body reached codegen):"
    printf '%s\n' "$hits"
    exit 1
fi
echo "pseudo residue check: OK (no backend backstop fired)"
