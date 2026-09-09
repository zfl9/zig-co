#!/bin/bash
set -e
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJ_ROOT="$(dirname "$SCRIPT_DIR")"

# Self-contained logging (same convention as build-fast.sh, see workflow doc rules)
LOG_DIR="$PROJ_ROOT/work/log"; mkdir -p "$LOG_DIR"
LOG_FILE="$LOG_DIR/build-cmake-$(date +%m%d-%H%M%S).log"
echo $$ > "$LOG_DIR/build-cmake.pid"
exec > >(tee "$LOG_FILE") 2>&1
on_exit() {
    local rc=$?
    rm -f "$LOG_DIR/build-cmake.pid"
    sleep 0.2
    # Success decided by exit code ("error:" in logs unreliable: z-tmp instrument lines
    # trip the failure branch, fixed the same way in build-fast.sh).
    if [ "$rc" -eq 0 ]; then
        echo "==== log: $LOG_FILE ===="
    else
        echo "==== BUILD FAILED rc=$rc - error summary ===="
        grep "error:" "$LOG_FILE" 2>/dev/null | grep -v "z-tmp" | head -8 | sed 's/^/  /'
        echo "  full log: $LOG_FILE"
    fi
}
trap on_exit EXIT

cd "$(dirname "$0")/zig-src"

# LLVM 20 prefix auto-detect (Arch: /usr/lib/llvm20; Ubuntu/WSL2: /usr/lib/llvm-20)
if [ -d /usr/lib/llvm-20 ]; then
    LLVM_PREFIX=/usr/lib/llvm-20
elif [ -d /usr/lib/llvm20 ]; then
    LLVM_PREFIX=/usr/lib/llvm20
else
    echo "ERROR: LLVM 20 not found (searched /usr/lib/llvm-20 and /usr/lib/llvm20)"
    echo "       WSL2 Ubuntu 24.04: stock repos lack llvm-20, use apt.llvm.org (see docs/build-guide.md section 1.1)"
    exit 1
fi

# Drop caches (mandatory): stale cache artifacts misparse after ZIR layout/syntax changes
# pitfall 8: ~/.cache/zig (global std cache) + .zig-cache (project build cache)
echo "=== [$(date '+%F %T')] clearing caches (ZIR layout safety) ==="
rm -rf ~/.cache/zig .zig-cache

# pitfalls 14/15: gcc16+/glibc2.44 environments ship crt1.o with .sframe (ld.lld cannot
#   handle) and headers redirect strtol to C23 symbols - must pass explicit
#   target(x86_64-linux-gnu.2.39) to use zig's bundled glibc csu
# other environments (gcc13/14, e.g. Ubuntu 24.04): native is better -
#   ZIG_USE_LLVM_CONFIG=ON, zig links LLVM dynamically via llvm-config (the pitfalls
#   14/15 explicit target goes find_library static LLVM, 244 .a files missing -lz and
#   other system libs, link reports undefined crc32/compress2)
GCC_MAJOR="$(gcc -dumpversion 2>/dev/null | cut -d. -f1)"
if [ -n "$GCC_MAJOR" ] && [ "$GCC_MAJOR" -ge 16 ] 2>/dev/null; then
    TARGET_ARGS="-DZIG_TARGET_TRIPLE=x86_64-linux-gnu.2.39 -DZIG_TARGET_MCPU=x86_64"
    echo "=== [$(date '+%F %T')] gcc ${GCC_MAJOR}: explicit target (pitfalls 14/15) ==="
else
    TARGET_ARGS=""
    echo "=== [$(date '+%F %T')] gcc ${GCC_MAJOR:-?}: native target (llvm-config shared) ==="
fi

# dev build config (pitfalls 13+14, best plan 2026-08-14): mixed mode = zig2 Release +
# stage3 Debug
#   - CMAKE_BUILD_TYPE=Release -> zig2 Release (drives the stage3 build, must be fast)
#   - ZIG_STAGE3_OPTIMIZE=Debug -> stage3 Debug (fork's CMakeLists new switch):
#     assertions on + panic messages + debug symbols, best pitfall-12 debugging
#     experience
#   - official CI uses full Debug (x86_64-linux-debug.sh), but zig2 -O0 slows iteration
#   - release builds: drop ZIG_STAGE3_OPTIMIZE (defaults follow CMAKE_BUILD_TYPE)
echo "=== [$(date '+%F %T')] cmake configure (Release zig2 + Debug stage3, shared LLVM, -j6) ==="
cmake -B build -DCMAKE_PREFIX_PATH=$LLVM_PREFIX -DCMAKE_BUILD_TYPE=Release -DZIG_STAGE3_OPTIMIZE=Debug ${TARGET_ARGS} -DZIG_SHARED_LLVM=on -DZIG_EXTRA_BUILD_ARGS="-j6"

echo "=== [$(date '+%F %T')] cmake build: zig2 (C++) + stage3 (zig2 build) ==="
# stage3 custom commands lack DEPENDS (pitfall 1): delete products manually to force a
# rebuild
rm -rf build/stage3/bin
cmake --build build -j6

echo "=== [$(date '+%F %T')] BUILD_DONE ==="
ls -la build/stage3/bin/zig
build/stage3/bin/zig version
