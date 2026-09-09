#!/bin/bash
# Fast iteration loop (measured 2026-08-14):
#   After editing src/*.zig or lib/std/zig/*.zig, incrementally build stage3 directly
#   with zig2 (no cmake/wasm2c chain)
#   Measured: editing Sema.zig (30k-line giant) ~= 5 min; small files ~= 2-3 min;
#   fully up-to-date ~= 0.7s
#   Compare: full cmake flow (zig2.c regen + C compile) ~= 7-17 min
#
# Theory: zig2 = zig1.wasm built from the "current source tree" (equals official daily
# builds); its .zig-cache caches by file content hash, so editing one file rebuilds
# only that file + links. As long as sources keep the old syntax (pitfall 4's
# .@"z_yield" escaping), zig2 compiles new sources with no zig2 rebuild needed.
#
# Usage: build-fast.sh
#   Self-contained logging: full output archived to work/log/build-fast-<timestamp>.log
#   (latest symlink points at newest), error summary auto-shown on exit; no manual
#   redirection needed. Background run:
#     nohup ./work/build-fast.sh > /dev/null 2>&1 &
#   Wait: while kill -0 $(cat work/log/build-fast.pid); do sleep 15; done
#   (or poll the tail of work/log/build-fast-latest.log for progress)
#   llvm (only)  : -Denable-llvm -> outputs build/stage3 (LLVM user backend).
#       [slim] stage3 = dev=llvm_only: home-grown backends (x86_64/aarch64/wasm/c/...)
#       excluded at compile time via dev.zig; zigBackend/use_llvm always take LLVM
#       (-fno-llvm silently ignored). zig2 stays full (bootstrap safety).
#       The daily-iteration workhorse.
#       (old llvmgen mode removed: stage3 functionally covers it fully, incremental is
#       faster ~4m vs ~6m)
#
# Notes:
#   - no -fincremental (measured slower: 7m38s vs 5m05s, per-function analysis costs on
#     giant files)
#   - first build: use the full cmake flow (work/build.sh)
#   - pitfalls 8/8b: clear caches after ZIR layout changes: rm -rf ~/.cache/zig
#     .zig-cache
#   - when zig2 itself needs rebuilding: zig1.wasm snapshot incompatible with source
#     syntax (official sync)
#   - target: pitfalls 14/15 (gcc16+/glibc2.44) environments need explicit target;
#     other environments (gcc13/14) use native - with explicit target zig only
#     searches LLVM dirs for system libs (z/zstd/xml2 under /usr/lib/x86_64-linux-gnu
#     not found)
set -e
PROJ_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# Link temp files converge into the project dir: zig/LLD default TMPDIR (often
# /tmp=tmpfs); stage3 big-binary links once filled tmpfs; unified under work/tmp with
# periodic cleanup.
export TMPDIR="$PROJ_ROOT/work/tmp"
mkdir -p "$TMPDIR"
# V82-3d: link temp file TTL 6h too generous (always fresh under continuous iteration)
# -> 2h.
find "$TMPDIR" -depth -mindepth 1 -mmin +120 -delete 2>/dev/null || true
# Probe cache dirs (qd/pNN+gpNN pairs) - one-shot debug products, keep only the newest
# 2 pairs.
if [ -d "$TMPDIR/qd" ]; then
    # Keep newest 3 entries (in-flight probe caches/binaries), delete the rest -
    # one-shot products.
    find "$TMPDIR/qd" -maxdepth 1 -mindepth 1 -printf '%T@ %p\n' 2>/dev/null | \
        sort -rn | tail -n +4 | awk '{print $2}' | xargs -r rm -rf
fi
cd "$(dirname "$0")/zig-src"

MODE="llvm"
PREFIX=build/stage3
# z-pass slimming: stage3 holds only the LLVM backend (dev=llvm_only, home-grown
# backends excluded at compile time; -fno-llvm silently ignored, see
# src/Compilation/Config.zig).
EXTRA="-Denable-llvm -Ddev=llvm_only"

# -- Self-contained logging (work/log/ rules): callers never redirect manually --
# Terminal stays live (tee dual-write) with full archive; error summary auto-shown on
# exit.
# pid file for background polling: while kill -0 $(cat work/log/build-fast-$MODE.pid);
# do sleep 15; done
LOG_DIR="$PROJ_ROOT/work/log"; mkdir -p "$LOG_DIR"
LOG_FILE="$LOG_DIR/build-fast-$MODE-$(date +%m%d-%H%M%S).log"
PID_FILE="$LOG_DIR/build-fast-$MODE.pid"
LATEST="$LOG_DIR/build-fast-latest.log"
echo $$ > "$PID_FILE"
ln -sf "$(basename "$LOG_FILE")" "$LATEST"
exec > >(tee "$LOG_FILE") 2>&1
on_exit() {
    local rc=$?
    rm -f "$PID_FILE"
    sleep 0.2   # let tee flush to disk
    # Success decided by exit code + BUILD_DONE ("error:" in logs unreliable: z-tmp
    # instrument lines ("error: z-tmp codegen ...") trip the failure branch).
    if [ "$rc" -eq 0 ] && grep -q BUILD_DONE "$LOG_FILE"; then
        echo "==== BUILD OK - log: $LOG_FILE ===="
    else
        echo ""
        echo "==== BUILD FAILED rc=$rc - error summary ===="
        grep "error:" "$LOG_FILE" 2>/dev/null | grep -v "z-tmp" | head -8 | sed 's/^/  /'
        echo "  full log: $LOG_FILE"
    fi
}
trap on_exit EXIT
# Uniform -j6 (measured -j6/-j16 identical, bottleneck is single-file re-analysis +
# link; -j6 friendlier to 8-16G machines)

GCC_MAJOR="$(gcc -dumpversion 2>/dev/null | cut -d. -f1)"
if [ -n "$GCC_MAJOR" ] && [ "$GCC_MAJOR" -ge 16 ] 2>/dev/null; then
    TARGET_ARGS="-Dtarget=x86_64-linux-gnu.2.39 -Dcpu=x86_64"
    echo "=== [$(date '+%F %T')] gcc ${GCC_MAJOR}: explicit target (pitfalls 14/15) ==="
else
    TARGET_ARGS=""
    echo "=== [$(date '+%F %T')] gcc ${GCC_MAJOR:-?}: native target ==="
fi

# -- Cache budget: rebuild wholesale past .zig-cache threshold (no unbounded growth,
# maintenance-free) --
# WARNING: never delete by snapshot count: o/ dir names derive from manifest content
# hashes; z/ and o/ have no statically mappable correspondence; deleting any old
# snapshot may leave dangling references (measured twice 2026-08-25: FileNotFound at
# install). Wholesale clearing is the only consistent safe deletion unit.
# Cost: full rebuild measured 5m48s - budget default 4G (~10 full builds); daily
# iteration almost never triggers; emergencies skip with ZIG_CO_CACHE_KEEP=1.
# -- ast pre-check (2026-09-06): ast-check dirty .zig in git worktree first, stop on
# failure, saving a wasted build (~2-5m incremental). Missing stage3 binary (first
# build) skips. ZIG_CO_NO_AST=1 skips explicitly. Note: ast-check is pure source
# checking (no type checking); it only stops syntax/structure low-level errors - type
# errors still surface via the build itself; and upstream Zig's ast-check rejects
# --cache-dir and other codegen flags (source-level diagnostics call ./zig directly).
AST_ZIG="$PROJ_ROOT/work/zig-src/build/stage3/bin/zig"
if [ -x "$AST_ZIG" ] && [ "${ZIG_CO_NO_AST:-}" != "1" ]; then
    mapfile -t DIRTY_ZIG < <(git -C "$PROJ_ROOT" status --porcelain=v1 --untracked-files=all 2>/dev/null | awk '{print $2}' | grep -E '^work/zig-src/(src|lib/std/zig)/.*\.zig$' || true)
    if [ "${#DIRTY_ZIG[@]}" -gt 0 ]; then
        echo "=== ast pre-check: ${#DIRTY_ZIG[@]} dirty files ==="
        for f in "${DIRTY_ZIG[@]}"; do
            "$AST_ZIG" ast-check "$PROJ_ROOT/$f" || { echo "ast-check failed: $f, stop build" >&2; exit 4; }
        done
        echo "=== ast-check ALL PASS ==="
    fi
fi
CACHE_DIR=".zig-cache"
CACHE_BUDGET_M="${ZIG_CO_CACHE_BUDGET_M:-4096}"
if [ -d "$CACHE_DIR" ] && [ "${ZIG_CO_CACHE_KEEP:-}" != "1" ]; then
    used=$(du -sm "$CACHE_DIR" 2>/dev/null | cut -f1)
    if [ "${used:-0}" -gt "$CACHE_BUDGET_M" ]; then
        echo "=== cache clear: .zig-cache ${used}M > ${CACHE_BUDGET_M}M, rebuild wholesale (full compile ~6m this time) ==="
        rm -rf "$CACHE_DIR"
    fi
fi

echo "=== [$(date '+%F %T')] zig2 build ${PREFIX} incremental (mode=${MODE}) ==="
time build/zig2 build --prefix "$PREFIX" --zig-lib-dir lib \
    ${TARGET_ARGS} \
    -Dconfig_h=build/config.h -Dno-langref \
    -j6 -Doptimize=Debug $EXTRA
echo "=== [$(date '+%F %T')] BUILD_DONE ==="
ls -la "$PREFIX/bin/zig"
"$PREFIX/bin/zig" version
