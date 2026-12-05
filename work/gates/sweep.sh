#!/bin/bash
# sweep.sh -- environment shell for the gate-teeth sweep.
#
# The case registry, fixture mechanics and verdict accounting live in sweep/.
# This wrapper stays in shell because scratch, cache trimming, the cache export
# and the run directory belong to lib/dir.sh: every gate started by a tooth
# inherits them, and the transcript survives a narrow tail of this command.
set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=../lib/dir.sh
source "$SCRIPT_DIR/../lib/dir.sh"

RUN_ROOT="${ZIG_CO_RUN_ROOT:-$LOG_ROOT}"
PID_FILE="$RUN_ROOT/run-sweep.pid"
zig_co_lock "$PID_FILE" "sweep run"
trap 'rm -f "$PID_FILE"' EXIT

# Trim before creating this run's directory: cache locks can wait for minutes,
# and a pointer aimed at an empty directory would hide the previous evidence.
zig_co_trim_all || exit 2
zig_co_use_cache gates/runner/local
zig_co_run_dir sweep "$LOG_ROOT"
zig_co_run_prune sweep "$LOG_ROOT"
LOG_FILE="$RUN_DIR/sweep.log"
SCRATCH="$(zig_co_scratch_dir sweep-gate-teeth)"

rc=0
python3 "$SCRIPT_DIR/sweep/main.py" --scratch "$SCRATCH" --log-dir "$RUN_DIR" "$@" 2>&1 | tee "$LOG_FILE"
rc=${PIPESTATUS[0]}

echo "sweep log: $LOG_FILE"
exit "$rc"
