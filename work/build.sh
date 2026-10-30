#!/bin/bash
# build.sh -- build the modified compiler (build/stage3/bin/zig).
#
# One entry point, two build depths for the same product:
#
#   full         cmake configure + build. Regenerates zig2.c from zig1.wasm and
#                compiles the C++ bridge. Required when no build tree exists yet,
#                and whenever the bootstrap chain changes (CMakeLists.txt,
#                stage1/zig1.wasm, src/*.cpp) or when new source syntax outgrows
#                the checked-in zig1.wasm. Measured 7-17m.
#   incremental  `build/zig2 build stage3`, the dev loop. Skips the wasm2c + C++ chain
#                and recompiles only changed Zig files, because zig2's .zig-cache
#                keys on file content. Measured ~5m editing a 30k-line file, ~2-3m for
#                a small one, 0.3s when fully up to date, including after a commit that
#                touched no compiler source: stage3's version string is a fingerprint of
#                those sources, so repository metadata alone leaves the cache key alone.
#                It deliberately does NOT go through `cmake --build`: that would also
#                rebuild zig2 (CMake links the two targets, and zig2 derives from every
#                source file), detouring through zig1.wasm and the C toolchain for ~7m.
#                The arguments are not restated here - they are read from the file
#                CMakeLists.txt writes, so there is still one definition.
#
# Usage:
#   build.sh                 auto: incremental when the bootstrap tree is usable,
#                            full otherwise; the decision and reason go to the log.
#   build.sh --full          force the cmake path.
#   build.sh --incremental   force the direct path; fails fast when build/zig2 or
#                            build/config.h is missing.
#   build.sh -h | --help     show this usage.
#
# Self-contained logging (work/log rules): callers never redirect by hand. Output
# is archived to work/log/build-<timestamp>.log, build.log symlinks the newest,
# the terminal stays live through tee, and an error summary prints on exit.
# Background use:
#   nohup ./work/build.sh > /dev/null 2>&1 &
#   while kill -0 $(cat work/log/build.pid); do sleep 15; done
#   (or poll the tail of work/log/build.log)
#
# stage3 is always Debug: a Release compiler turns its own panics into unreachable
# (SIGSEGV, no output) and strips symbols, making crashes unreportable. zig2 stays
# Release because it only drives the build.
#
# No build arguments are passed: they are defined once in CMakeLists.txt,
# which this script drives both ways (see the incremental branch).
# -fincremental is deliberately absent: measured slower (7m38s vs 5m05s), since
# per-function analysis dominates on the large files.

set -e

usage() {
    cat <<'EOF'
Usage: build.sh [--full | --incremental]

  (no argument)    auto: incremental when build/zig2, build/config.h and
                   build/CMakeCache.txt all exist; full otherwise.
  --full           cmake configure + build (zig2.c regen + C++ chain). ~7-17m.
  --incremental    build/zig2 build stage3 only. ~2-5m; needs an existing tree.
  -h, --help       show this help.

Logs land in work/log/build-<timestamp>.log (build.log symlink); poll
work/log/build.pid to wait for a background run.
EOF
}

BUILD_MODE=auto
case "${1:-}" in
    --full) BUILD_MODE=full ;;
    --incremental) BUILD_MODE=incremental ;;
    -h | --help) usage; exit 0 ;;
    '') ;;
    *)
        echo "ERROR: unknown argument '$1'." >&2
        usage >&2
        exit 2
        ;;
esac

PROJ_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# The zig source tree is the repository root: the fork vendors upstream's tree in place, so
# src/, lib/ and CMakeLists.txt sit beside work/. Kept as its own name because everything
# below reads "inside the compiler's tree" rather than "inside the repository".
ZIG_SRC="$PROJ_ROOT"
PREFIX="build/stage3"

# Source fingerprint helpers, shared with run.sh so the two agree on what the compiler is
# built from (see that file for why mtime cannot be used here).
# shellcheck source=tools/lib/source-stamp.sh
source "$PROJ_ROOT/work/tools/lib/source-stamp.sh"
SOURCE_STAMP="$(zig_co_source_stamp_path "$ZIG_SRC")"

# stage3 identifies itself with the sources it was compiled from rather than with the commit:
# git metadata is not content, so keying its cache on the commit made a documentation-only
# commit recompile the whole compiler. zig2 keeps the commit-based string it was configured
# with, which is right - it changes only on --full. The same value is written to the staleness
# stamp below, so the binary's identity and what run.sh compares against cannot disagree.
SOURCE_FP="$(zig_co_source_fingerprint "$ZIG_SRC")"
# A trailing-dot version ("0.15.2+ztask.") is rejected by std.SemanticVersion.parse, which
# src/Builtin.zig runs with `catch unreachable` in every program this compiler builds, so an
# empty fingerprint would produce a compiler that cannot compile anything. Fail loudly here
# instead of emitting it.
if [ -z "$SOURCE_FP" ]; then
    echo "ERROR: the source fingerprint of $ZIG_SRC came back empty; refusing to build." >&2
    exit 2
fi

# Parallelism for the make/gcc half only, i.e. the bootstrap that compiles 11 C/C++
# translation units, two of them ~230-250MB of generated C. Unbounded would risk
# exhausting memory on smaller machines, serial is far too slow, and -j6 keeps neither
# problem. The zig half (stage3) is deliberately given no -j: zig runs its own worker pool
# over its own memory budget, and its default is already every CPU core.
JOBS="${ZIG_CO_BUILD_JOBS:-6}"

# Cache directories live under the vendored source tree, so nothing outside the project is
# touched. Deliberately separate from the test caches at the project root: the build caches go
# stale when the bootstrap compiler changes, the test caches when the compiler it produces
# does, and those are different events. Sharing a directory would let either side clear the
# other's entries, and run.sh clears wholesale on a compiler change. The hazard the isolation
# guards against is a stock zig reporting the same version string, which is a different
# compiler entirely.
ZIG_GLOBAL_CACHE_DIR="$ZIG_SRC/.zig-global-cache"
export ZIG_GLOBAL_CACHE_DIR

# Drop a cache directory wholesale once it exceeds its budget. Never prune individual
# entries: o/ directory names derive from manifest content hashes with no static mapping to
# z/ entries, so removing one can leave dangling references (measured twice: FileNotFound at
# install). A wholesale clear is the only consistent unit. ZIG_CO_CACHE_KEEP=1 skips the
# check in an emergency.
trim_cache() {
    local dir="$1" budget_m="$2" used
    [ -d "$dir" ] || return 0
    [ "${ZIG_CO_CACHE_KEEP:-}" = "1" ] && return 0
    used=$(du -sm "$dir" 2>/dev/null | cut -f1)
    if [ "${used:-0}" -gt "$budget_m" ]; then
        echo "=== cache clear: $dir ${used}M > ${budget_m}M, rebuild wholesale ==="
        rm -rf "$dir"
    fi
}

# Link temp files converge into the project dir: zig and LLD default TMPDIR to /tmp
# (tmpfs), and stage3's large links once filled it. The scripts own one subdirectory and age
# its contents out, leaving the rest of work/tmp to whoever is working there - a TTL over the
# whole tree would silently delete their files.
export TMPDIR="$PROJ_ROOT/work/tmp/transient"
mkdir -p "$TMPDIR"
find "$TMPDIR" -depth -mindepth 1 -mmin +120 -delete 2>/dev/null || true

# -- Mode resolution (before logging, so the reason is captured) --
if [ "$BUILD_MODE" = "auto" ]; then
    missing=()
    [ -x "$ZIG_SRC/build/zig2" ] || missing+=("build/zig2")
    [ -f "$ZIG_SRC/build/config.h" ] || missing+=("build/config.h")
    [ -f "$ZIG_SRC/build/CMakeCache.txt" ] || missing+=("build/CMakeCache.txt")
    if [ "${#missing[@]}" -eq 0 ]; then
        BUILD_MODE=incremental
        MODE_REASON="bootstrap tree present (build/zig2, config.h, CMakeCache.txt)"
    else
        BUILD_MODE=full
        MODE_REASON="bootstrap tree incomplete (missing: ${missing[*]})"
    fi
else
    MODE_REASON="forced by argument"
fi
if [ "$BUILD_MODE" = "incremental" ]; then
    # A forced incremental run on a bare tree would fail deep inside zig2 with an opaque
    # error; report it here instead. stage3.args is produced by the configure step, so it
    # is part of the same precondition.
    for need in build/CMakeCache.txt build/zig2 build/config.h build/stage3.args; do
        if [ ! -e "$ZIG_SRC/$need" ]; then
            echo "ERROR: --incremental needs $need, which does not exist." >&2
            echo "  Run './work/build.sh --full' once to create the bootstrap tree." >&2
            exit 2
        fi
    done
fi

# -- Self-contained logging --
LOG_DIR="$PROJ_ROOT/work/log"; mkdir -p "$LOG_DIR"
LOG_FILE="$LOG_DIR/build-$(date +%m%d-%H%M%S).log"
PID_FILE="$LOG_DIR/build.pid"
LATEST="$LOG_DIR/build.log"

# One build at a time. Concurrent builds collide on far more than the log: they share the
# zig2 cache and the --prefix, so the consequences range from a clobbered log to a half-written
# output tree. Refuse rather than proceed, so the failure is immediate and costs nothing. A
# pid file left behind by a hard kill still names a dead process, so it is simply replaced.
if [ -s "$PID_FILE" ]; then
    holder=$(cat "$PID_FILE" 2>/dev/null)
    if [ -n "$holder" ] && kill -0 "$holder" 2>/dev/null; then
        echo "ERROR: a build is already running (pid $holder)." >&2
        echo "  watch it via work/log/build.log, or remove $PID_FILE if that is a leftover." >&2
        exit 2
    fi
fi

echo $$ > "$PID_FILE"
ln -sf "$(basename "$LOG_FILE")" "$LATEST"
exec > >(tee "$LOG_FILE") 2>&1
on_exit() {
    local rc=$?
    rm -f "$PID_FILE"
    sleep 0.2   # let tee flush to disk
    # Success needs the exit code and BUILD_DONE: "error:" in the log is
    # unreliable, because instrumentation lines ("error: z-tmp ...") trip a
    # grep-based verdict.
    if [ "$rc" -eq 0 ] && grep -q "BUILD_DONE" "$LOG_FILE"; then
        # Record what the new binary was built from, so run.sh can detect a source tree that
        # has moved on. Only on success: a failed build leaves the previous stamp in place,
        # which correctly keeps describing the binary still on disk.
        printf '%s\n' "$SOURCE_FP" > "$SOURCE_STAMP"
        echo "==== BUILD OK - log: $LOG_FILE ===="
    else
        echo ""
        echo "==== BUILD FAILED rc=$rc - error summary ===="
        grep "error:" "$LOG_FILE" 2>/dev/null | grep -v "z-tmp" | head -8 | sed 's/^/  /'
        echo "  full log: $LOG_FILE"
        if [ "$BUILD_MODE" = "incremental" ]; then
            echo "  hint: on a parse error, the checked-in zig1.wasm may not understand the"
            echo "        changed source; rebuild the bootstrap chain with './work/build.sh --full'."
        fi
    fi
}
trap on_exit EXIT

# Self-maintenance: drop older build logs, so work/log does not gain one file per build
# forever. The log being written now is the newest by construction and is excluded by name;
# build.log is a symlink to it and is not matched. ZIG_CO_LOG_KEEP counts entries kept
# including this one, so the default leaves work/log with a single build log.
find "$LOG_DIR" -maxdepth 1 -name 'build-[0-9]*.log' ! -name "$(basename "$LOG_FILE")" \
     -printf '%T@ %p\n' 2>/dev/null | \
    sort -rn | tail -n +"${ZIG_CO_LOG_KEEP:-1}" | awk '{print $2}' | xargs -r rm -f

echo "=== [$(date '+%F %T')] mode=${BUILD_MODE} (${MODE_REASON}) ==="

# LLVM 20 prefix auto-detect. The two supported hosts lay LLVM out differently, which is
# why this is probed and never written down:
#   Arch Linux      /usr/lib/llvm20   (gcc 16 here, so the explicit target below applies)
#   Ubuntu 24.04    /usr/lib/llvm-20  (gcc 13 there, so it builds natively)
# Note also that config.h, generated by cmake, records the same paths; a configure run on
# one host and a build on the other would embed paths that do not exist.
if [ "$BUILD_MODE" = "full" ]; then
    if [ -d /usr/lib/llvm-20 ]; then
        LLVM_PREFIX=/usr/lib/llvm-20
    elif [ -d /usr/lib/llvm20 ]; then
        LLVM_PREFIX=/usr/lib/llvm20
    else
        echo "ERROR: LLVM 20 not found (searched /usr/lib/llvm-20 and /usr/lib/llvm20)" >&2
        echo "       WSL2 Ubuntu 24.04: stock repos lack llvm-20, use apt.llvm.org" >&2
        exit 1
    fi
fi

# The Arch host (gcc 16+, glibc 2.44) needs an explicit target rather than native inference, for a
# reason that is not the one originally recorded here. SFrame (`.sframe`, section type 0x6ffffff4)
# arrived in gcc 15+ crt objects carrying `R_X86_64_PC64` relocations; the stub ELF linker that used
# to do the linking reported "unhandled relocation type R_X86_64_PC64" on them, which is why the
# explicit triple was introduced. That linker is no longer reachable: `llvm_only` compiles out
# `.elf_linker`, and LLD drops `.sframe` (relocations and all) without complaining -- measured, and
# `.eh_frame` survives so unwinding is unaffected. What still argues for the explicit triple is the
# glibc version: zig 0.15.2 bundles up to 2.42 while Arch ships 2.44, so native inference picks the
# system crt objects instead of zig's bundled csu. The explicit target makes that a declaration.
# Arch also has headers that redirect strtol to C23 symbols, which native inference would follow.
# Ubuntu 24.04 (gcc 13, glibc 2.39) builds natively; there an explicit target sends zig looking for
# system libraries (z/zstd/xml2) inside the LLVM directories only, where they are absent. This only
# decides what a fresh configure records; the incremental path reads the values back from the
# generated argument file instead of re-deriving them.
GCC_MAJOR="$(gcc -dumpversion 2>/dev/null | cut -d. -f1)"
if [ -n "$GCC_MAJOR" ] && [ "$GCC_MAJOR" -ge 16 ] 2>/dev/null; then
    CMAKE_TARGET_ARGS="-DZIG_TARGET_TRIPLE=x86_64-linux-gnu.2.39 -DZIG_TARGET_MCPU=x86_64"
    TARGET_DESC="explicit x86_64-linux-gnu.2.39 (gcc ${GCC_MAJOR})"
else
    CMAKE_TARGET_ARGS=""
    TARGET_DESC="native (gcc ${GCC_MAJOR:-?})"
fi

# -- ast pre-check: reject syntax errors before paying for a build --
# ast-check is pure source checking (no type checking or semantic analysis), so it
# only catches syntax and structure mistakes; type errors still surface from the
# build itself. Skipped when stage3 is absent (first build) or when ZIG_CO_NO_AST=1.
AST_ZIG="$ZIG_SRC/build/stage3/bin/zig"
if [ -x "$AST_ZIG" ] && [ "${ZIG_CO_NO_AST:-}" != "1" ]; then
    mapfile -t DIRTY_ZIG < <(git -C "$PROJ_ROOT" status --porcelain=v1 --untracked-files=all 2>/dev/null | awk '{print $2}' | grep -E '^(src|lib/std/zig)/.*\.zig$' || true)
    if [ "${#DIRTY_ZIG[@]}" -gt 0 ]; then
        echo "=== ast pre-check: ${#DIRTY_ZIG[@]} dirty files ==="
        for f in "${DIRTY_ZIG[@]}"; do
            "$AST_ZIG" ast-check "$PROJ_ROOT/$f" || { echo "ast-check failed: $f, stop build" >&2; exit 4; }
        done
        echo "=== ast-check ALL PASS ==="
    fi
fi

cd "$ZIG_SRC"

if [ "$BUILD_MODE" = "full" ]; then
    echo "=== [$(date '+%F %T')] full: ${TARGET_DESC} ==="
    # Mandatory cache drop: cache artifacts misparse after a ZIR layout or syntax change. Both
    # caches are inside the source tree: .zig-cache beside the sources, .zig-global-cache
    # beside it.
    echo "=== [$(date '+%F %T')] clearing caches (ZIR layout safety) ==="
    rm -rf "$ZIG_GLOBAL_CACHE_DIR" "$ZIG_SRC/.zig-cache"

    # Mixed mode: CMAKE_BUILD_TYPE=Release keeps zig2 fast, while
    # ZIG_STAGE3_OPTIMIZE=Debug keeps the compiler we actually run debuggable.
    # ZIG_EXTRA_BUILD_ARGS deliberately carries no -j: it reaches the stage3 zig build, and
    # that is left to zig. Passed explicitly (from an env var, default empty) because it is
    # a CMake cache entry - simply omitting it would leave a stale value from an earlier
    # configure in stage3.args. The version metadata is passed explicitly for the same reason;
    # cmake forwards it to the stage3 target only, never to zig2.
    #
    # LLVM discovery has two paths and they disagree about what an install ships: the default
    # find_package(llvm) resolves one archive per component (libLLVMCore.a, libLLVMX86CodeGen.a,
    # ...) and fails with NOTFOUND where the package ships only the shared dylib, while
    # llvm-config (cmake/Findllvm.cmake) reports whichever form exists. ZIG_SHARED_LLVM steers
    # only the latter, so a shared-only install gets llvm-config explicitly; a static-only one
    # keeps find_package, because llvm-config --link-shared would have nothing to name. Probed
    # rather than written down, for the same reason as LLVM_PREFIX above.
    LLVM_DISCOVERY_ARGS=""
    LLVM_DISCOVERY_DESC="find_package (per-component archives)"
    if [ ! -f "$LLVM_PREFIX/lib/libLLVMCore.a" ]; then
        LLVM_DISCOVERY_ARGS="-DZIG_USE_LLVM_CONFIG=on"
        LLVM_DISCOVERY_DESC="llvm-config (shared dylib)"
    fi
    echo "=== [$(date '+%F %T')] cmake configure (Release zig2 + Debug stage3, shared LLVM, ${LLVM_DISCOVERY_DESC}) ==="
    cmake -B build -DCMAKE_PREFIX_PATH="$LLVM_PREFIX" -DCMAKE_BUILD_TYPE=Release \
        -DZIG_STAGE3_OPTIMIZE=Debug ${CMAKE_TARGET_ARGS} \
        -DZIG_SHARED_LLVM=on ${LLVM_DISCOVERY_ARGS} \
        -DZIG_EXTRA_BUILD_ARGS="${ZIG_CO_EXTRA_BUILD_ARGS:-}" \
        -DZIG_STAGE3_VERSION_METADATA="$SOURCE_FP"

    # The stage3 target runs unconditionally, so nothing forces a rebuild by deleting the
    # binary.
    echo "=== [$(date '+%F %T')] cmake build: zig2 (C++) + stage3 (zig2 build) ==="
    cmake --build build -j"$JOBS"
else
    echo "=== [$(date '+%F %T')] incremental: ${TARGET_DESC} ==="
    # Budgets: past the threshold, rebuild wholesale rather than grow without bound. Both
    # caches grow here, so both are checked. Rebuilding the global one is the costlier event
    # (it holds the shared std artifacts every compilation reads), hence the larger default.
    trim_cache "$ZIG_SRC/.zig-cache" "${ZIG_CO_CACHE_BUDGET_M:-4096}"
    trim_cache "$ZIG_GLOBAL_CACHE_DIR" "${ZIG_CO_GLOBAL_CACHE_BUDGET_M:-8192}"

    # Arguments come from the file the configure step wrote, so this path cannot drift
    # from the cmake path (see the note beside the export in CMakeLists.txt).
    # The version metadata is restated rather than read back: that file holds what a configure
    # froze, and this path builds stage3 without reconfiguring, so its copy would still
    # describe the tree as it was then. No -j is passed: zig owns the concurrency of its own
    # compilation.
    mapfile -t STAGE3_ARGS < build/stage3.args
    STAGE3_ARGS+=("-Dversion-metadata=$SOURCE_FP")
    echo "=== [$(date '+%F %T')] zig2 build ${PREFIX} (args: build/stage3.args) ==="
    time build/zig2 build --prefix "$PREFIX" "${STAGE3_ARGS[@]}"
fi

echo "=== [$(date '+%F %T')] BUILD_DONE ==="
ls -la "$PREFIX/bin/zig"
"$PREFIX/bin/zig" version
