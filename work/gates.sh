#!/bin/bash
# gates.sh -- run structural gates and report one pass/red/skip summary.
#
# Usage: ./work/gates.sh [-jN] [--only NAME[,NAME...] | --quick | --preflight] [logdir]
#        ./work/gates.sh --list [--quick | --preflight]
#
#   -jN          parallel gates (default: a quarter of the cores, 2..4)
#   --only NAME  run only the named gates
#   --quick      cheap source-shape feedback profile
#   --preflight  build-time feedback profile derived from --quick
#   --list       print gate names (or the selected profile's members)
#   logdir       reject transcript directory (default: work/log/run-reject)
#
# Exit codes: 0 all green; 1 at least one red; 2 no red but skipped gates or pool setup failure.
# Three gates read the reject transcript; without it they are skipped and the exit is 2.
# A gate is one `gate <name> <command...>` line; --list and the accounting check derive from those lines.

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
# Directories, budgets and environment exports come from lib/dir.sh (PYTHONDONTWRITEBYTECODE
# keeps gate runs from leaving bytecode beside tool sources).
# shellcheck source=lib/dir.sh
source "$SCRIPT_DIR/lib/dir.sh"
G="$SCRIPT_DIR/gates"    # one directory per gate: the file name is the gate
run_link="$LOG_ROOT/run-reject"

# Declared gates, in order: one source of truth for --list, --only and the accounting check.
declared_names="$(grep -oE '^[[:space:]]*gate [A-Za-z0-9_-]+' "${BASH_SOURCE[0]}" | awk '{print $2}')"
declared_count="$(printf '%s\n' "$declared_names" | wc -l)"

# Quick profile: cheap source-shape and lockstep gates for iteration. The full default remains the
# acceptance verdict; every name here must be a declared gate and appear once.
quick_names=(
    format ast annot dup z-unlowered guard zon layout work-tree case-batches cache-lock ir-verifier
    build-config build-summary unused-decls source-layout test-registration test-scope
    source-set-rebase borrows view-liveness unwrap zir-lockstep spec-refs source-doc-refs import-boundaries
    pub-visibility log-schema failure-origins air-data walk body-containers
    suspension-graph-arms role-coverage tag-placement terminator-arms source-ast source-parsing
)
for name in "${quick_names[@]}"; do
    if ! printf '%s\n' "$declared_names" | grep -qx -- "$name"; then
        echo "ERROR: quick profile names undeclared gate '$name'" >&2
        exit 2
    fi
done
if [ "$(printf '%s\n' "${quick_names[@]}" | sort -u | wc -l)" -ne "${#quick_names[@]}" ]; then
    echo "ERROR: quick profile repeats a gate name" >&2
    exit 2
fi

# Preflight is build feedback: only gates a source change can redden before a build and whose fix
# needs a rebuild. The excluded gates still run in the full default.
preflight_exclude=(
    annot dup z-unlowered
    guard
    source-parsing source-set-rebase source-ast enum-casts
    zon layout case-batches cache-lock build-config build-summary work-tree
)
preflight_names=()
for name in "${quick_names[@]}"; do
    skip_it=0
    for pick in "${preflight_exclude[@]}"; do
        [ "$pick" = "$name" ] && skip_it=1
    done
    [ "$skip_it" -eq 0 ] && preflight_names+=("$name")
done
for name in "${preflight_names[@]}"; do
    if ! printf '%s\n' "$declared_names" | grep -qx -- "$name"; then
        echo "ERROR: preflight profile names undeclared gate '$name'" >&2
        exit 2
    fi
done
if [ "$(printf '%s\n' "${preflight_names[@]}" | sort -u | wc -l)" -ne "${#preflight_names[@]}" ]; then
    echo "ERROR: preflight profile repeats a gate name" >&2
    exit 2
fi

# Keep the pool small: corpus-pin gates already parallelize internally, and oversubscription loses
# wall time and can starve verdicts.
JOBS=$(( $(nproc 2>/dev/null || echo 4) / 4 ))
[ "$JOBS" -lt 2 ] && JOBS=2
[ "$JOBS" -gt 4 ] && JOBS=4
ONLY=()
QUICK=0
PREFLIGHT=0
VERBOSE=""
LIST=""
while [ "$#" -gt 0 ]; do
    case "$1" in
        -h | --help)
            awk 'NR > 1 { if ($0 == "set -uo pipefail") exit; sub(/^# ?/, ""); print }' "$0"
            exit 0
            ;;
        --list)
            LIST=1
            ;;
        --quick)
            QUICK=1
            ;;
        --preflight)
            PREFLIGHT=1
            ;;
        --only)
            shift
            [ "$#" -gt 0 ] || { echo "ERROR: --only needs a gate name" >&2; exit 2; }
            IFS=, read -ra more <<< "$1"
            ONLY+=("${more[@]}")
            ;;
        --only=*)
            IFS=, read -ra more <<< "${1#--only=}"
            ONLY+=("${more[@]}")
            ;;
        -j)
            shift
            JOBS="${1:-}"
            ;;
        -j*)
            JOBS="${1#-j}"
            ;;
        -v | --verbose)
            VERBOSE=1
            ;;
        -*)
            echo "ERROR: unknown option $1 (see --help)" >&2
            exit 2
            ;;
        *)
            run_link="$1"
            if [ ! -d "$run_link" ]; then
                echo "ERROR: no transcript directory at $run_link" >&2
                echo "  run ./work/run-reject.sh first, or pass the run directory to check." >&2
                exit 2
            fi
            ;;
    esac
    shift
done
case "${JOBS:-}" in
    '' | *[!0-9]*)
        echo "ERROR: -j takes a number, got '${JOBS:-}'" >&2
        exit 2
        ;;
esac
[ "$JOBS" -lt 1 ] && JOBS=1
[ -d "$run_link" ] || run_link=""

if [ "$QUICK" -eq 1 ] && [ "${#ONLY[@]}" -gt 0 ]; then
    echo "ERROR: --quick and --only cannot be combined (see --help)" >&2
    exit 2
fi
if [ "$PREFLIGHT" -eq 1 ] && [ "${#ONLY[@]}" -gt 0 ]; then
    echo "ERROR: --preflight and --only cannot be combined (see --help)" >&2
    exit 2
fi
if [ "$QUICK" -eq 1 ] && [ "$PREFLIGHT" -eq 1 ]; then
    echo "ERROR: --quick and --preflight cannot be combined (see --help)" >&2
    exit 2
fi
if [ -n "$LIST" ]; then
    if [ "$QUICK" -eq 1 ]; then
        printf '%s\n' "${quick_names[@]}"
    elif [ "$PREFLIGHT" -eq 1 ]; then
        printf '%s\n' "${preflight_names[@]}"
    else
        printf '%s\n' "$declared_names"
    fi
    exit 0
fi

# --only names must exist: a typo would otherwise quietly run nothing and report green.
for name in ${ONLY[@]+"${ONLY[@]}"}; do
    if ! printf '%s\n' "$declared_names" | grep -qx -- "$name"; then
        echo "ERROR: no gate named '$name' (see ./work/gates.sh --list)" >&2
        exit 2
    fi
done
selected() {
    local name="$1" pick
    if [ "$PREFLIGHT" -eq 1 ]; then
        for pick in "${preflight_names[@]}"; do
            [ "$pick" = "$name" ] && return 0
        done
        return 1
    fi
    if [ "$QUICK" -eq 1 ]; then
        for pick in "${quick_names[@]}"; do
            [ "$pick" = "$name" ] && return 0
        done
        return 1
    fi
    [ "${#ONLY[@]}" -eq 0 ] && return 0
    for pick in "${ONLY[@]}"; do
        [ "$pick" = "$name" ] && return 0
    done
    return 1
}

# Each gate gets its own log and meta file under the run directory; the summary prints one line per
# gate and the full log of red gates. Only one pool may own the run series: a second pool would
# prune the directory the first is still writing. The lock lives in the run root so a nested pool
# under a private ZIG_CO_RUN_ROOT gets its own lock. Stop a pool as a process group; a lone pid kill
# leaves gate children writing into directories the next pool will prune.
RUN_ROOT="${ZIG_CO_RUN_ROOT:-$LOG_ROOT}"
PID_FILE="$RUN_ROOT/run-gates.pid"
zig_co_lock "$PID_FILE" "gates run"
trap 'rm -f "$PID_FILE"' EXIT

# Trim all cache groups once, before creating this run's directory: a second trim could delete a
# sibling's live cache, and waiting after creating the directory can leave an empty run behind if
# interrupted. A lock or flock failure is an environment error (exit 2), not a red gate.
zig_co_trim_all || exit 2

zig_co_run_dir gates "$LOG_ROOT"
zig_co_run_prune gates "$LOG_ROOT"

# Inheritance floor: gates that compile without declaring a cache still stay inside the project.
zig_co_use_cache gates/runner/local

ran=0
filt=0
declare -a skips=()
declare -A launched=()
declare -A red_flag=()
gate() {
    local name="$1" log t0 t1 rc
    shift
    if ! selected "$name"; then
        filt=$((filt + 1))
        return 0
    fi
    ran=$((ran + 1))
    launched[$name]=1
    log="$RUN_DIR/gate-$name.log"
    # Per-gate wall time in microseconds, using bash 5's EPOCHREALTIME without the dot.
    if [ "$JOBS" -le 1 ]; then
        t0=${EPOCHREALTIME/./}
        rc=0
        "$@" 2>&1 | tee "$log" || rc=${PIPESTATUS[0]}
        [ "$rc" -ne 0 ] && red_flag[$name]=1
        t1=${EPOCHREALTIME/./}
        printf '%s %s\n' "$rc" "$(( (t1 - t0) / 1000 ))" >"$RUN_DIR/gate-$name.meta"
    else
        while [ "$(jobs -rp | wc -l)" -ge "$JOBS" ]; do
            wait -n
        done
        (
            s=${EPOCHREALTIME/./}
            "$@" >"$log" 2>&1
            rc=$?
            e=${EPOCHREALTIME/./}
            printf '%s %s\n' "$rc" "$(( (e - s) / 1000 ))" >"$RUN_DIR/gate-$name.meta"
        ) &
    fi
}
skip() {
    # Count only selected gates as skipped; otherwise the accounting check fails on a filtered run
    # with no reject transcript.
    local name
    for name in "$@"; do
        selected "$name" && skips+=("$name")
    done
}

if [ -n "$run_link" ]; then
    gate annot python3 "$G/check-reject-annotations.py" "$run_link"
    gate dup python3 "$G/check-duplicate-diagnostics.py" "$run_link"
    gate z-unlowered "$G/check-z-unlowered.sh" "$run_link"
else
    echo "SKIP annot dup z-unlowered: no reject transcript at $SCRIPT_DIR/log/run-reject" >&2
    echo "  run ./work/run-reject.sh first; these three read its per-case logs." >&2
    skip annot dup z-unlowered
fi

gate guard python3 "$G/check-guard-coverage.py"
gate zon "$G/check-zon-z-keywords.sh"
gate layout python3 "$G/check-repo-layout.py"
gate work-tree "$G/check-work-tree-hygiene.sh"
gate case-batches python3 "$G/check-case-batches.py"
gate cache-isolation "$G/check-cache-isolation.sh"
gate cache-lock "$G/check-cache-lock.sh"
gate ir-verifier python3 "$G/check-ir-verifier.py"
gate build-config "$G/check-build-config.sh"
gate build-summary "$G/check-build-summary-default.sh"
gate c-opt "$G/check-c-opt-flags.sh"
gate main-module-context "$G/check-main-module-context.sh"
gate format "$G/check-format.sh"
gate ast "$G/check-ast.sh"
gate unused-decls python3 "$G/../zig-tidy.py" --unused-decls
gate literal-types python3 "$G/../zig-tidy.py" --literal-check
gate source-layout python3 "$G/../zig-tidy.py" --check
gate test-registration python3 "$G/check-test-registration.py"
gate test-scope python3 "$G/check-test-scopes.py"
gate source-set-rebase python3 "$G/check-source-set-rebase.py"
gate borrows python3 "$G/check-borrow-lifetimes.py" "$PROJ_ROOT/src/z_lowering.zig"
gate view-liveness python3 "$G/check-air-view-liveness.py"
gate unwrap python3 "$G/check-optional-unwraps.py"
gate zir-lockstep python3 "$G/check-zir-data-lockstep.py" "$PROJ_ROOT/lib/std/zig/Zir.zig"
gate glossary python3 "$G/check-glossary-anchors.py"
gate spec-refs python3 "$G/check-spec-refs.py"
gate source-doc-refs python3 "$G/check-source-doc-refs.py"
gate import-boundaries python3 "$G/check-import-boundaries.py"
gate pub-visibility python3 "$G/check-pub-visibility.py"
gate placement-reach python3 "$G/check-placement-reach.py"
gate alloc-placement-reach python3 "$G/check-alloc-placement-reach.py"
gate alloc-load python3 "$G/check-alloc-load.py"
gate dispatch-shape python3 "$G/check-dispatch-shape.py"
gate release-lowering "$G/check-release-lowering.sh"
gate mode-scope python3 "$G/check-mode-scope.py"
gate zcall-frame-transfer python3 "$G/check-zcall-frame-transfer.py"
gate zcall-pc-store python3 "$G/check-zcall-pc-store.py"
gate zcall-tail-cancel python3 "$G/check-zcall-tail-cancel.py"
gate zcall-inline python3 "$G/check-zcall-inline.py"
gate param-crossing python3 "$G/check-param-crossing.py"
gate param-stack python3 "$G/check-param-stack.py"
gate param-load python3 "$G/check-param-load.py"
gate block-param-load python3 "$G/check-block-param-load.py"
gate register-value-load python3 "$G/check-register-value-load.py"
gate resume-value-load python3 "$G/check-resume-value-load.py"
gate call-result-load python3 "$G/check-call-result-load.py"
gate zfn-abi-attrs python3 "$G/check-zfn-abi-attrs.py"
gate branch-hints python3 "$G/check-branch-hint.py"
gate zfn-coverage python3 "$G/check-zfn-coverage.py"
gate zfn-debug-info python3 "$G/check-zfn-debug-info.py"
gate zfn-debug-info-strip python3 "$G/check-zfn-debug-info-strip.py"
gate live-across-suspend-reach python3 "$G/check-live-across-suspend-reach.py"
gate air-data python3 "$G/check-air-data-lockstep.py"
gate walk python3 "$G/check-walk-lockstep.py"
gate body-containers python3 "$G/check-body-container-lockstep.py"
gate suspension-graph-arms python3 "$G/check-suspension-graph-arms.py"
gate role-coverage python3 "$G/check-role-coverage.py"
gate tag-placement python3 "$G/check-tag-placement.py"
gate terminator-arms python3 "$G/check-terminator-arms.py"
gate log-schema python3 "$G/check-log-schema.py"
gate failure-origins python3 "$G/check-failure-origins.py"
gate source-ast "$G/check-source-ast-bridge.sh"
gate source-parsing python3 "$G/check-source-parsing.py"
gate enum-casts python3 "$G/check-enum-casts.py"
wait

reds=()
passed=0
times=()
skip=0
for name in $declared_names; do
    if [ -n "${launched[$name]:-}" ]; then
        read -r rc ms <"$RUN_DIR/gate-$name.meta"
        times+=("${ms}ms $name")
        if [ "$rc" -eq 0 ]; then
            passed=$((passed + 1))
            [ -n "$VERBOSE" ] && printf '  pass %-16s %6sms\n' "$name" "$ms"
        else
            reds+=("$name")
            printf '  red  %-16s %6sms\n' "$name" "$ms"
            sed 's/^/    /' "$RUN_DIR/gate-$name.log"
        fi
    fi
done
for name in ${skips[@]+"${skips[@]}"}; do
    skip=$((skip + 1))
done
# Every declared gate must run or be skipped, narrowed to the selected profile. A mismatch means a
# gate line is unreachable or a selector matched nothing.
expected="$declared_count"
if [ "${#ONLY[@]}" -gt 0 ]; then
    expected="${#ONLY[@]}"
elif [ "$PREFLIGHT" -eq 1 ]; then
    expected="${#preflight_names[@]}"
elif [ "$QUICK" -eq 1 ]; then
    expected="${#quick_names[@]}"
fi
if [ "$((ran + skip))" -ne "$expected" ]; then
    echo "GATES-ACCOUNTING-ERROR: $((ran + skip)) gate(s) accounted for," \
         "$expected expected of $declared_count declared in $0"
    exit 1
fi

red=${#reds[@]}
[ "$red" -gt 0 ] && echo "red: ${reds[*]}"
echo "==== gates summary ===="
[ "$QUICK" -eq 1 ] && echo "profile: quick"
[ "$PREFLIGHT" -eq 1 ] && echo "profile: preflight"
if [ "$filt" -gt 0 ]; then
    echo "pass=${passed} red=${red} skip=${skip} filtered=${filt} (total=${declared_count})"
else
    echo "pass=${passed} red=${red} skip=${skip} (total=${declared_count})"
fi
if [ "${#times[@]}" -gt 0 ]; then
    if [ -n "${ZIG_CO_GATES_TIMING:-}" ]; then
        printf '%s\n' "${times[@]}" | sort -rn
    else
        echo "slowest: $(printf '%s\n' "${times[@]}" | sort -rn | head -4 | paste -sd' ' -)"
    fi
fi
echo "logs: $RUN_DIR"
if [ "$red" -gt 0 ]; then
    exit 1
fi
if [ "$skip" -gt 0 ]; then
    echo "incomplete: ${skips[*]} could not run; see the SKIP line above"
    exit 2
fi
exit 0
