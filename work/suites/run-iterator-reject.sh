#!/bin/bash
# run-iterator-reject.sh -- tests-probe/iterator-reject/ expected-rejection matrix.
#
# Sibling of run-iterator.sh: the iterator protocol's compile-time guards are
# language behavior independent of the z dialect, so they stay out of tests-reject/
# (the z acceptance corpus). The engine checks that each case is refused gracefully;
# the diagnostics each file pins are `// error:` / `// note:` annotations that the annot
# gate checks against this suite's transcript.
#
# Thin suite wrapper over work/run.sh ([-jN] [keyword...]); the nested corpus
# directory makes the engine name the suite after its last component, so logs land
# in work/log/run-iterator-reject-<stamp>/. The `annot` and `dup` gates read that transcript
# beside the main reject one, so each case's `// error:` / `// note:` annotations are checked.

set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"

# Directory contract and project root, from the one implementation every entry point uses.
# shellcheck source=../tools/lib/dir.sh
source "$SCRIPT_DIR/../tools/lib/dir.sh"

export ZIG_CO_SUITE_DIR="tests-probe/iterator-reject"
export ZIG_CO_SUITE_MODE="reverse"
exec "$SCRIPT_DIR/../run.sh" "$@"
