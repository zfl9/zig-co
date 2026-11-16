#!/bin/bash
# run-for-iterator.sh -- tests-probe/for-iterator/ iterator protocol matrix.
#
# The `for` iterator protocol is a language feature independent of the z dialect, so its
# corpus is not part of tests/: that directory is the z acceptance corpus, its batch roots
# key on ZTaskContext, and mixing the two would make every run pay for unrelated cases.
# The corpus sits under tests-probe/ like every other side-suite corpus, and in a
# subdirectory because run-probe.sh only scans tests-probe/*.zig.
#
# Thin suite wrapper over work/run.sh ([-jN] [keyword...]); see that file for the verdict
# vocabulary and scheduling. The nested corpus directory makes the engine name the suite
# after its last component, so logs land in work/log/run-for-iterator-<stamp>/.

set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"

# Directory contract and project root, from the one implementation every entry point uses.
# shellcheck source=../tools/lib/dir.sh
source "$SCRIPT_DIR/../tools/lib/dir.sh"

export ZIG_CO_SUITE_DIR="tests-probe/for-iterator"
export ZIG_CO_SUITE_MODE="forward"
exec "$SCRIPT_DIR/../run.sh" "$@"
