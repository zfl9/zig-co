# optimize-mode.sh -- shared helper: the optimize mode a matrix compiles with, and the per-unit
# compile budget that mode earns. Sourced by run.sh (the budget and the provenance line).
#
# Why parse the flags instead of asking the compiler: the engine fixes a timeout before any unit
# is compiled, and the answer has to describe the binary the same flags produce. The scan
# therefore mirrors the compiler's own argv handling (src/main.zig): `-O` consumes the next word,
# `-O<mode>` carries the mode in the same word, `-ObjC` is a Darwin linker flag rather than a
# mode, and the last assignment wins. A flag order the compiler resolves one way cannot be
# budgeted the other way.

# Print the optimize mode named by the argv words in "$@" (the words of ZIG_CO_ZFLAGS). Prints
# Debug when no -O flag is present, which is the compiler's default.
zig_co_optimize_mode() {
    local mode="Debug" arg
    while [ "$#" -gt 0 ]; do
        arg="$1"
        shift
        case "$arg" in
            -ObjC) ;;
            -O)
                # The compiler consumes the next word whatever it looks like, so this scan does
                # too: a missing mode is reported here instead of becoming a silently different
                # budget. `-O -fstrip` is therefore also the compiler's error, not ours.
                if [ "$#" -eq 0 ]; then
                    echo "optimize-mode: '-O' requires a mode (Debug|ReleaseSafe|ReleaseFast|ReleaseSmall)" >&2
                    return 2
                fi
                mode="$1"
                shift
                ;;
            -O*) mode="${arg#-O}" ;;
        esac
    done
    case "$mode" in
        Debug | ReleaseSafe | ReleaseFast | ReleaseSmall) printf '%s\n' "$mode" ;;
        *)
            echo "optimize-mode: unrecognized optimization mode '$mode' (expected Debug, ReleaseSafe, ReleaseFast or ReleaseSmall)" >&2
            return 2
            ;;
    esac
}

# Print the per-unit compile budget in seconds for an optimize mode. Debug compiles the module
# with LLVM's codegen opt level at None; every release mode runs the aggressive pipeline, because
# src/codegen/llvm.zig derives the opt level from `optimize_mode == .Debug` alone. The three
# release modes therefore share one compile-cost class and one larger hang bound.
#
# The number is a hang detector, not a performance target: a unit that exceeds it is reported as
# TIMEOUT with the budget it exceeded, and one run can raise ZIG_CO_RUN_COMPILE_TIMEOUT without
# editing the scripts. A budget tight enough to red a legitimate unit is a tooling bug, and a
# budget loose enough to hide a hang is worse: it turns a wedged compiler into a slow green.
zig_co_default_compile_budget() {
    case "$1" in
        Debug) printf '60\n' ;;
        ReleaseSafe | ReleaseFast | ReleaseSmall) printf '120\n' ;;
        *) return 2 ;;
    esac
}
