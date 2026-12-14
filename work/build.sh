#!/bin/bash
# build.sh -- build the modified compiler (build/stage3/bin/zig).
#
# One entry point, two build depths for the same product:
#
#   full         cmake configure + build. Regenerates zig2.c from zig1.wasm and
#                compiles the C++ bridge. Required when no build tree exists yet,
#                and whenever that chain changes (stage1/zig1.wasm, src/*.cpp) or when
#                new source syntax outgrows the checked-in zig1.wasm. Measured 7-17m.
#   incremental  `build/zig2 build stage3`, the dev loop. Skips the wasm2c + C++ chain
#                and recompiles only changed Zig files, because zig2's .zig-cache
#                keys on file content. Measured ~5m editing a 30k-line file, ~2-3m for
#                a small one, 0.3s when fully up to date, including after a commit that
#                touched no compiler source: stage3's version string is a fingerprint of
#                those sources, so repository metadata alone leaves the cache key alone.
#                It deliberately does NOT go through `cmake --build`: that would also
#                rebuild zig2 (CMake links the two targets, and zig2 derives from every
#                source file), detouring through zig1.wasm and the C toolchain for ~7m.
#                It does run the configure first (~0.5s when nothing changed), because the
#                arguments are cmake's projection of facts this path would otherwise have
#                to copy: one owner, and no way for a tree configured before an option
#                change to keep building the old profile.
#
# Usage:
#   build.sh                 auto: incremental when the bootstrap tree is usable,
#                            full otherwise; the decision and reason go to the log.
#   build.sh --full          force the cmake path.
#   build.sh --incremental   force the direct path; fails fast when build/zig2 or the
#                            cmake cache is missing.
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
# stage3 is ReleaseSafe: the safe mode keeps every safety check, the panic text and the debug
# info, so a crash is still a message with a stack trace, while the compiler runs its corpus
# several times faster than a Debug one. ReleaseFast/ReleaseSmall stay out of reach exactly
# because they turn the compiler's own panics into anonymous SIGSEGVs and drop the symbols.
# The two diagnostics options that do not follow the mode (-Dlog for `--debug-log`, whose scope
# filter the count-line instruments read, and -Ddebug-extensions for the crash report and segfault
# handler) are requested here, at the layer that decides the profile, as
# -DZIG_STAGE3_DEV_DIAGNOSTICS=on; CMakeLists.txt only carries the request into the build args.
# zig2 stays Release because it only drives the build.
#
# No build arguments are passed: they are defined once in CMakeLists.txt,
# which this script drives both ways (see the incremental branch).
# -fincremental is deliberately absent: measured slower (7m38s vs 5m05s), since
# per-function analysis dominates on the large files.

set -eu

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"

usage() {
    cat <<'EOF'
Usage: build.sh [--full | --incremental] [--no-preflight]

  (no argument)    auto: incremental when build/zig2, build/config.h and
                   build/CMakeCache.txt all exist; full otherwise.
  --full           cmake configure + build (zig2.c regen + C++ chain). ~7-17m.
  --incremental    build/zig2 build stage3 only. ~2-5m; needs an existing tree.
  --no-preflight   skip the source-check profile before compiling
                   (ZIG_CO_NO_PREFLIGHT=1 does the same).
  -h, --help       show this help.

Before compiling, build.sh runs `gates.sh --preflight` when a compiler exists that this tree's
source tools accept. A red preflight gate stops the build. Two cases skip it instead, because the
preflight cannot answer for a compiler that is not this tree's current fork build: a first build
(no stage3), and a stage3 left over from an older fork revision (its version carries a different
`+<marker>`, so every source-shape gate would red on the version guard, and refusing the build
there would refuse the one command that produces a usable compiler). The gates run in full after
the build either way.

Logs land in work/log/build-<timestamp>.log (build.log symlink); poll
work/log/build.pid to wait for a background run.
EOF
}

BUILD_MODE=auto
NO_PREFLIGHT="${ZIG_CO_NO_PREFLIGHT:-0}"
while [ "$#" -gt 0 ]; do
    case "$1" in
        --full)
            [ "$BUILD_MODE" = auto ] || { echo "ERROR: build mode already set." >&2; exit 2; }
            BUILD_MODE=full
            ;;
        --incremental)
            [ "$BUILD_MODE" = auto ] || { echo "ERROR: build mode already set." >&2; exit 2; }
            BUILD_MODE=incremental
            ;;
        --no-preflight) NO_PREFLIGHT=1 ;;
        -h | --help) usage; exit 0 ;;
        *)
            echo "ERROR: unknown argument '$1'." >&2
            usage >&2
            exit 2
            ;;
    esac
    shift
done

# Every directory and every budget comes from lib/dir.sh, shared with run.sh, run-unit.sh and the
# gates, so the build cache can never drift into a second definition (docs/conventions.md section 1).
# shellcheck source=lib/dir.sh
source "$SCRIPT_DIR/lib/dir.sh"
# The zig source tree is the repository root: the fork vendors upstream's tree in place, so
# src/, lib/ and CMakeLists.txt sit beside work/. Kept as its own name because everything
# below reads "inside the compiler's tree" rather than "inside the repository".
ZIG_SRC="$PROJ_ROOT"
PREFIX="build/stage3"
STAGE3_ZIG="$ZIG_SRC/$PREFIX/bin/zig"

# Source fingerprint helpers, shared with run.sh so the two agree on what the compiler is
# built from (see that file for why mtime cannot be used here).
# shellcheck source=lib/source-stamp.sh
source "$PROJ_ROOT/work/lib/source-stamp.sh"
SOURCE_STAMP="$(zig_co_source_stamp_path "$ZIG_SRC")"

# stage3 identifies itself with the sources it was compiled from rather than with the commit: git
# metadata is not content, so keying its cache on the commit made a documentation-only commit
# recompile the whole compiler. Nothing here computes that value -- `build.zig` derives it from the
# tree on every build, so the cmake target, `cmake --install` and the incremental path below all
# get the same metadata without being told. The successful build's own `zig version` fills the
# staleness stamp below, which keeps the recorded value and the binary's identity identical; the
# value is then checked against this tree's own fingerprint, because a pinned `-Dversion-string`
# carrying metadata makes the binary's tail something other than the fingerprint, and a stamp
# run.sh could never match is worse than no stamp at all.

# Parallelism for the make/gcc half only, i.e. the bootstrap that compiles 11 C/C++
# translation units, two of them ~230-250MB of generated C. Unbounded would risk
# exhausting memory on smaller machines, serial is far too slow, and -j6 keeps neither
# problem. The zig half (stage3) is deliberately given no -j: zig runs its own worker pool
# over its own memory budget, and its default is already every CPU core.
JOBS="${ZIG_CO_BUILD_JOBS:-6}"

# -- Mode resolution (before logging, so the reason is captured) --
if [ "$BUILD_MODE" = "auto" ]; then
    missing=()
    [ -x "$ZIG_SRC/build/zig2" ] || missing+=("build/zig2")
    [ -f "$ZIG_SRC/build/CMakeCache.txt" ] || missing+=("build/CMakeCache.txt")
    if [ "${#missing[@]}" -eq 0 ]; then
        BUILD_MODE=incremental
        MODE_REASON="bootstrap tree present (build/zig2, CMakeCache.txt)"
    else
        BUILD_MODE=full
        MODE_REASON="bootstrap tree incomplete (missing: ${missing[*]})"
    fi
else
    MODE_REASON="forced by argument"
fi
if [ "$BUILD_MODE" = "incremental" ]; then
    # A forced incremental run on a bare tree would fail deep inside zig2 with an opaque
    # error; report it here instead. The two configure projections (`config.h`, `stage3.args`)
    # are deliberately not listed: this path re-runs the configure below, which rewrites both
    # before anything reads them.
    for need in build/CMakeCache.txt build/zig2; do
        if [ ! -e "$ZIG_SRC/$need" ]; then
            echo "ERROR: --incremental needs $need, which does not exist." >&2
            echo "  Run './work/build.sh --full' once to create the bootstrap tree." >&2
            exit 2
        fi
    done
fi

# -- Self-contained logging --
mkdir -p "$LOG_ROOT"
LOG_DIR="$LOG_ROOT"
LOG_FILE="$LOG_DIR/build-$(date +%m%d-%H%M%S).log"
PID_FILE="$LOG_DIR/build.pid"
LATEST="$LOG_DIR/build.log"

# One build at a time. Concurrent builds collide on far more than the log: they share the zig2 cache
# and the --prefix, so the consequences range from a clobbered log to a half-written output tree.
zig_co_lock "$PID_FILE" build
ln -sf "$(basename "$LOG_FILE")" "$LATEST"
exec > >(tee "$LOG_FILE") 2>&1
on_exit() {
    local rc=$?
    rm -f "$PID_FILE"
    sleep 0.2   # let tee flush to disk
    # Success needs the exit code and BUILD_DONE: "error:" in the log is
    # unreliable, because instrumentation lines ("error: z-tmp ...") trip a
    # grep-based verdict.
    if [ "${PREFLIGHT_FAILED:-0}" -eq 1 ]; then
        echo ""
        echo "==== PREFLIGHT FAILED rc=$rc - build did not start ===="
        echo "  gate summary and per-gate logs are in work/log/run-gates-*"
    elif [ "$rc" -eq 0 ] && grep -q "BUILD_DONE" "$LOG_FILE"; then
        # Record what the new binary was built from, so run.sh can detect a source tree that
        # has moved on. Only on success: a failed build leaves the previous stamp in place,
        # which correctly keeps describing the binary still on disk. The value is read back from
        # the binary (`0.15.2+co.<fingerprint>`) rather than assumed, so the stamp states what the
        # compiler is, and a change to how the fingerprint is computed cannot desync the two.
        #
        # Read back, then verified: a pinned `-Dversion-string` that carries its own metadata spells
        # `<pinned>.<fingerprint>`, so the binary's tail is not the fingerprint and every matrix run
        # would refuse a stamp it can never match. Saying so and recording nothing is the honest
        # outcome; `BUILD OK` is withheld because an unidentifiable compiler is not a finished
        # build, and that line is the only verdict this script gives.
        stamp_state="ok"
        if [ -x "$STAGE3_ZIG" ]; then
            built_version="$("$STAGE3_ZIG" version 2>/dev/null)" || built_version=""
            current_fp="$(zig_co_source_fingerprint "$ZIG_SRC" "$STAGE3_ZIG")"
            if [ -n "$current_fp" ] && [ "${built_version#*+co.}" = "$current_fp" ]; then
                printf '%s\n' "$current_fp" > "$SOURCE_STAMP"
            else
                stamp_state="mismatch"
            fi
        fi
        if [ "$stamp_state" = "ok" ]; then
            echo "==== BUILD OK - log: $LOG_FILE ===="
        else
            echo ""
            echo "==== STAMP MISMATCH - compiled, not recorded as this tree's compiler ===="
            echo "  the binary reports '${built_version:-no version}', this tree's fingerprint is"
            echo "  '${current_fp:-none}'. A pinned -Dversion-string / -Dversion-metadata puts other"
            echo "  metadata after '+co.', and run.sh compares the stamp against the fingerprint."
            echo "  drop the pin and rebuild, or run matrices with ZIG_CO_ALLOW_STALE=1."
            echo "  log: $LOG_FILE"
        fi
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

# -- Source preflight: cheap gates before paying for the build --
# The profile lives in gates.sh; this is only a call site and a verdict. It must run before the
# build cache is locked: gates.sh trims every cache group as one owner, and a nested owner may
# only reuse groups its parent already holds. Skipping on a first build is not a green verdict --
# the gates still run in full after the compiler exists.
if [ "$NO_PREFLIGHT" = 1 ]; then
    echo "=== preflight skipped (--no-preflight) ==="
elif [ ! -x "$STAGE3_ZIG" ]; then
    echo "=== preflight skipped: no stage3 compiler yet; run ./work/gates.sh after the build ==="
elif ! ZIG_CO_ZIG="$STAGE3_ZIG" "$SCRIPT_DIR/source-ast/run.sh" --check-compiler >/dev/null 2>&1; then
    # The installed stage3 is a compiler this build is about to replace (a different `+<marker>`),
    # and the source-shape gates cannot read the source with it. The guard that says so lives in
    # the bridge, so this call site holds no second copy of the marker.
    echo "=== preflight skipped: stage3 ($("$STAGE3_ZIG" version)) is an older fork build; the gates run after it is rebuilt ==="
else
    echo "=== preflight: gates.sh --preflight ==="
    preflight_rc=0
    ZIG_CO_ZIG="$STAGE3_ZIG" "$SCRIPT_DIR/gates.sh" --preflight || preflight_rc=$?
    if [ "$preflight_rc" -ne 0 ]; then
        PREFLIGHT_FAILED=1
        exit "$preflight_rc"
    fi
fi

# Both caches of the build chain, exported rather than passed as flags: the chain is cmake starting
# zig1, zig2 and stage3, and an export is what reaches a compiler nobody spelled out. Its own
# generation, not stage3's: the two report the same version string and cache manifests key on it, so
# a shared global would be served to the wrong compiler. run.sh clears the stage3 side wholesale on a
# compiler change; nothing outside build.sh clears this one, and a full build clears it on purpose.
zig_co_use_cache build/local build/global
# Link temp files converge into the project (see zig_co_tmpdir): zig and LLD default TMPDIR to /tmp,
# a tmpfs, and stage3's large links once filled it.
zig_co_tmpdir

# LLVM 20 prefix auto-detect. The two supported hosts lay LLVM out differently, which is
# why this is probed and never written down:
#   Arch Linux      /usr/lib/llvm20   (gcc 16 here, so the explicit target below applies)
#   Ubuntu 24.04    /usr/lib/llvm-20  (gcc 13 there, so it builds natively)
# Note also that config.h, generated by cmake, records the same paths; a configure run on
# one host and a build on the other would embed paths that do not exist. The probe therefore
# runs on both paths, since both now configure.
if [ -d /usr/lib/llvm-20 ]; then
    LLVM_PREFIX=/usr/lib/llvm-20
elif [ -d /usr/lib/llvm20 ]; then
    LLVM_PREFIX=/usr/lib/llvm20
else
    echo "ERROR: LLVM 20 not found (searched /usr/lib/llvm-20 and /usr/lib/llvm20)" >&2
    echo "       WSL2 Ubuntu 24.04: stock repos lack llvm-20, use apt.llvm.org" >&2
    exit 1
fi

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
# system libraries (z/zstd/xml2) inside the LLVM directories only, where they are absent. This is a
# configure input on both paths, so both derive it here rather than inheriting whatever an earlier
# configure froze.
GCC_MAJOR="$(gcc -dumpversion 2>/dev/null | cut -d. -f1)"
if [ -n "$GCC_MAJOR" ] && [ "$GCC_MAJOR" -ge 16 ] 2>/dev/null; then
    CMAKE_TARGET_ARGS="-DZIG_TARGET_TRIPLE=x86_64-linux-gnu.2.39 -DZIG_TARGET_MCPU=x86_64"
    TARGET_DESC="explicit x86_64-linux-gnu.2.39 (gcc ${GCC_MAJOR})"
else
    CMAKE_TARGET_ARGS=""
    TARGET_DESC="native (gcc ${GCC_MAJOR:-?})"
fi

cd "$ZIG_SRC"

# -- One configure, both paths --
#
# `build/stage3.args` and `build/config.h` are cmake's *projection* of the facts that decide this
# tree's compiler: the profile (`-Doptimize`, `-Ddev`, `-Dlog`, `-Ddebug-extensions`), the target,
# and whatever `stage1/config.h.in` substitutes. The incremental path does not run cmake, so it used
# to read a projection frozen at the last configure: a tree configured before an option changed kept
# building the old profile, silently, because the stale arguments still parse and the build still
# ends in BUILD OK (only `build-config` noticed, and only in the full gate set).
#
# Asking cmake again is cheaper than keeping a ledger of its inputs. A no-op reconfigure of an
# existing tree costs ~0.5s (the first one, which has to discover LLVM, ~4s), it rewrites
# `config.h` only when the substituted text differs, and while it does rewrite `stage3.args` the
# bytes are identical. Neither file is an input to zig2's cache key, so nothing recompiles because
# of it. Sharing this one command is also what keeps the two paths from disagreeing about the
# profile: they cannot, because there is one argv.
cmake_configure() {
    echo "=== [$(date '+%F %T')] cmake configure (Release zig2 + ReleaseSafe stage3, ${TARGET_DESC}, ${LLVM_DISCOVERY_DESC}) ==="
    cmake -B build -DCMAKE_PREFIX_PATH="$LLVM_PREFIX" -DCMAKE_BUILD_TYPE=Release \
        -DZIG_STAGE3_OPTIMIZE=ReleaseSafe \
        -DZIG_STAGE3_DEV_DIAGNOSTICS=on ${CMAKE_TARGET_ARGS} \
        -DZIG_SHARED_LLVM=on ${LLVM_DISCOVERY_ARGS} \
        -DZIG_EXTRA_BUILD_ARGS="${ZIG_CO_EXTRA_BUILD_ARGS:-}"
}

if [ "$BUILD_MODE" = "full" ]; then
    echo "=== [$(date '+%F %T')] full: ${TARGET_DESC} ==="
    # Mandatory cache drop: cache artifacts misparse after a ZIR layout or syntax change. The build
    # group holds both caches of the bootstrap chain (work/cache/build/{local,global}).
    echo "=== [$(date '+%F %T')] clearing caches (ZIR layout safety) ==="
    rm -rf "$CACHE_ROOT/build"
    mkdir -p "$CACHE_ROOT/build"

    # Mixed mode: CMAKE_BUILD_TYPE=Release keeps zig2 fast, while
    # ZIG_STAGE3_OPTIMIZE=ReleaseSafe keeps the compiler we actually run checked and reportable;
    # DEV_DIAGNOSTICS is the profile's other half (see the header). Both are requested by the shared
    # `cmake_configure` above, so a build of any other optimize mode through this file gets exactly
    # the options named there and nothing implicit. ZIG_EXTRA_BUILD_ARGS deliberately carries no -j:
    # it reaches the stage3 zig build, and that is left to zig. It is passed explicitly (from an env
    # var, default empty) because it is a CMake cache entry - simply omitting it would leave a stale
    # value from an earlier configure in stage3.args.
    cmake_configure

    # The stage3 target runs unconditionally, so nothing forces a rebuild by deleting the
    # binary.
    echo "=== [$(date '+%F %T')] cmake build: zig2 (C++) + stage3 (zig2 build) ==="
    cmake --build build -j"$JOBS"
else
    echo "=== [$(date '+%F %T')] incremental: ${TARGET_DESC} ==="
    # Past the budget, rebuild wholesale rather than grow without bound. One check for the whole
    # group, because the two halves are cleared together anyway on a full build.
    zig_co_trim_cache "$CACHE_ROOT/build" "$(zig_co_cache_budget build)"

    # The projection is taken fresh (see `cmake_configure`); only then is it read.
    cmake_configure

    # Arguments come from the file the configure step wrote, so this path cannot drift
    # from the cmake path (see the note beside the export in CMakeLists.txt).
    # Nothing about the version is restated here: stage3's metadata is derived from the tree by
    # build.zig on every build, which is also why this path cannot drift from the cmake one. No -j
    # is passed: zig owns the concurrency of its own compilation.
    mapfile -t STAGE3_ARGS < build/stage3.args
    echo "=== [$(date '+%F %T')] zig2 build ${PREFIX} (args: build/stage3.args) ==="
    time build/zig2 build --prefix "$PREFIX" "${STAGE3_ARGS[@]}"
fi

# The tree root belongs to upstream, and .zig-cache is the one cache name a compile can leave
# there: an empty tmp/ shell is a hand-run `./zig fmt`/`ast-check` visitor (and the upstream ignore
# lines must stay because of it). An editor-driven compile (ZLS build-on-save, default local cache,
# cwd at the tree root) writes the same entries, so presence there is not evidence about this
# script's exports; the cache-role check in the work-tree gate covers the script side.

# The root `./zig` is the fork's front door: the docs, the gates and every hand command name it, and
# upstream's ignore rules own that path (a plain build drops its product there), so a fresh clone has
# no record of it. A successful build is the moment it becomes valid, so it is repointed here instead
# of left to a hand step that nothing would repeat.
ln -sfn "$PREFIX/bin/zig" "$ZIG_SRC/zig"

echo "=== [$(date '+%F %T')] BUILD_DONE ==="
ls -la "$PREFIX/bin/zig"
"$PREFIX/bin/zig" version
