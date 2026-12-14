#!/bin/bash
# run-cross-targets.sh -- cross-compile capability matrix for the fork's LLVM-only builds.
#
# Builds and runs the small probes in tests-probe/cross-targets/ against every target the
# fork claims to support. Linux (10 architectures x gnu/musl) executables are run under
# qemu-static; WASI modules are run with Node's node:wasi; macOS and Windows are build-only
# because this host has neither runtime.
#
# The matrix is deliberately assertion-carrying: the probes return non-zero when the expected
# values do not match. A build that links but computes the wrong result is a failure here.
#
# BPF is exercised with build-obj only. build-exe for BPF is a known upstream LLD limitation
# (no eBPF linker), not a fork capability, so it is documented but not counted as a case.
# BPF always uses ReleaseFast/ReleaseSmall, independent of --modes.
#
# Usage:
#   ./work/run-cross-targets.sh [options]
#
# Options:
#   --zig PATH              compiler under test (default: repo ./zig, or $ZIG_CO_ZIG)
#   --modes LIST            comma-separated Debug,ReleaseSafe,ReleaseFast,ReleaseSmall
#   --quick                 ReleaseSafe only (a fast gate after a small change; BPF still uses
#                           its supported ReleaseFast/ReleaseSmall)
#   --suite LIST            comma-separated linux,wasm,windows,macos,bpf (default: all)
#   --filter SUBSTR         run only case ids containing SUBSTR
#   -j N, -jN               parallel build/run slots (default: 4)
#   --keep-binaries         keep successful binaries in this run's work/tmp/cross-targets-<stamp>/
#   --allow-stale           do not require stage3 to match the current source fingerprint
#   --allow-missing-runner  turn a missing qemu/node into SKIP instead of FAIL
#   --strict                treat SKIP as failure (for a fully populated machine)
#   --list                  print the selected cases and exit
#   -h, --help              show this help
#
# Environment:
#   ZIG_CO_ZIG              default compiler path (same meaning as --zig)
#   ZIG_CO_ALLOW_STALE=1    same as --allow-stale
#   ZIG_CO_CROSS_COMPILE_TIMEOUT  compile timeout, seconds (default: 120)
#   ZIG_CO_CROSS_RUN_TIMEOUT      run timeout, seconds (default: 15)
#   ZIG_CO_LOG_KEEP         number of run-cross-targets-* directories to keep (default: 2)
#   ZIG_CO_CROSS_ARTIFACT_KEEP  number of per-run scratch directories kept (default: 2)
#
# Exit codes: 0 all green; 1 any FAIL/CRASH/TIMEOUT (or SKIP with --strict);
#             2 usage/environment/stale compiler/insufficient disk.
#
# Every selected case must be green. The macos_x86_64 Debug/ReleaseSafe ordinary/zprobe and
# GOT-load cases pin the MachO x86_64 TLV/GOT relaxation paths; a failure there is a real
# regression, not a known one. See
# docs/discussions/2026-10-27-cross-compile-probe-and-macho-x86_64.md.

set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/dir.sh
source "$SCRIPT_DIR/lib/dir.sh"
DEFAULT_ZIG="$(zig_co_zig)"
PROBE_DIR="$PROJ_ROOT/tests-probe/cross-targets"
# Its own cache pair rather than the shared stage3 global: these compiles target six foreign
# triples, so their compiler_rt is content nobody else asks for, and this suite clears on its own
# compiler-hash stamp -- a wholesale clear it must not aim at a directory another suite is compiling
# out of.
zig_co_cache_lock cross
CACHE_DIR="$(zig_co_cache cross/local)"
GCACHE_DIR="$(zig_co_cache cross/global)"
# Exported as well as passed as flags to every compile below: the staleness check asks the compiler
# to evaluate `build.zig -Dprint-source-stamp`, which compiles the build runner before any of those
# flag-bearing compiles start. Unset, that one entry would land in `./.zig-cache` and
# `~/.cache/zig` -- outside this group's budget, trims and clear event -- and this tree would not own
# it. An export covers every compiler this script starts, including one it does not spell out.
ZIG_LOCAL_CACHE_DIR="$CACHE_DIR"
ZIG_GLOBAL_CACHE_DIR="$GCACHE_DIR"
export ZIG_LOCAL_CACHE_DIR ZIG_GLOBAL_CACHE_DIR
CACHE_STAMP_FILE="$LOG_ROOT/.cross-target-cache-stamp"

ZIG="${ZIG_CO_ZIG:-$DEFAULT_ZIG}"
MODES=(Debug ReleaseSafe ReleaseFast ReleaseSmall)
JOBS=4
FILTER=""
SUITE_FILTER="all"
KEEP_BINARIES=0
ALLOW_STALE=0
ALLOW_MISSING_RUNNER=0
STRICT=0
LIST=0
COMPILE_TIMEOUT="${ZIG_CO_CROSS_COMPILE_TIMEOUT:-120}"
RUN_TIMEOUT="${ZIG_CO_CROSS_RUN_TIMEOUT:-15}"

usage() {
    awk 'NR > 1 { if ($0 == "set -u") exit; sub(/^# ?/, ""); print }' "${BASH_SOURCE[0]}"
}

die() {
    echo "ERROR: $*" >&2
    exit 2
}

parse_modes() {
    local list="$1" mode
    local -a parsed=()
    local -a parts=()
    IFS=',' read -ra parts <<< "$list"
    for mode in "${parts[@]}"; do
        case "$mode" in
            Debug|ReleaseSafe|ReleaseFast|ReleaseSmall) parsed+=("$mode") ;;
            *) die "unknown mode '$mode' (use Debug,ReleaseSafe,ReleaseFast,ReleaseSmall)" ;;
        esac
    done
    [ "${#parsed[@]}" -gt 0 ] || die "empty --modes list"
    MODES=("${parsed[@]}")
}

while [ $# -gt 0 ]; do
    case "$1" in
        --zig)
            [ $# -ge 2 ] || die "--zig needs a path"
            ZIG="$2"; shift 2 ;;
        --zig=*) ZIG="${1#*=}"; shift ;;
        --modes)
            [ $# -ge 2 ] || die "--modes needs a list"
            parse_modes "$2"; shift 2 ;;
        --modes=*) parse_modes "${1#*=}"; shift ;;
        --quick) MODES=(ReleaseSafe); shift ;;
        --suite)
            [ $# -ge 2 ] || die "--suite needs a list"
            SUITE_FILTER="$2"; shift 2 ;;
        --suite=*) SUITE_FILTER="${1#*=}"; shift ;;
        --filter)
            [ $# -ge 2 ] || die "--filter needs a substring"
            FILTER="$2"; shift 2 ;;
        --filter=*) FILTER="${1#*=}"; shift ;;
        -j)
            [ $# -ge 2 ] || die "-j needs a number"
            JOBS="$2"; shift 2 ;;
        -j[0-9]*) JOBS="${1#-j}"; shift ;;
        --keep-binaries) KEEP_BINARIES=1; shift ;;
        --allow-stale) ALLOW_STALE=1; shift ;;
        --allow-missing-runner) ALLOW_MISSING_RUNNER=1; shift ;;
        --strict) STRICT=1; shift ;;
        --list) LIST=1; shift ;;
        -h|--help) usage; exit 0 ;;
        *) die "unknown argument '$1' (try --help)" ;;
    esac
done

case "$JOBS" in
    ''|*[!0-9]*) die "-j expects a positive integer, got '$JOBS'" ;;
esac
[ "$JOBS" -gt 0 ] || die "-j expects a positive integer, got '$JOBS'"

if [ "$SUITE_FILTER" = "all" ]; then
    SUITES=(linux wasm windows macos bpf)
else
    IFS=',' read -ra SUITES <<< "$SUITE_FILTER"
    for suite in "${SUITES[@]}"; do
        case "$suite" in
            linux|wasm|windows|macos|bpf) ;;
            *) die "unknown suite '$suite' (use linux,wasm,windows,macos,bpf)" ;;
        esac
    done
fi

want_suite() {
    local wanted="$1" suite
    for suite in "${SUITES[@]}"; do
        [ "$suite" = "$wanted" ] && return 0
    done
    return 1
}

for probe in ordinary.zig zprobe.zig zprobe_bpf.zig macho_got.zig macho_got.c run-wasi.js; do
    [ -f "$PROBE_DIR/$probe" ] || die "probe fixture missing: $PROBE_DIR/$probe"
done

if command -v realpath >/dev/null 2>&1; then
    ZIG="$(realpath -m "$ZIG")"
fi
[ -x "$ZIG" ] || die "compiler is not executable: $ZIG"

# ===== case generation =====
CASES=()

add_case() {
    local id="$1" target="$2" mode="$3" probe="$4" action="$5" runner="$6" inspect="$7"
    if [ -n "$FILTER" ] && [[ "$id" != *"$FILTER"* ]]; then
        return 0
    fi
    CASES+=("$id|$target|$mode|$probe|$action|$runner|$inspect")
}

if want_suite linux; then
    linux_targets=(
        "x86_64-linux-musl:qemu-x86_64-static:x86_64-musl"
        "x86_64-linux-gnu:qemu-x86_64-static:x86_64-gnu"
        "x86-linux-musl:qemu-i386-static:x86-musl"
        "x86-linux-gnu:qemu-i386-static:x86-gnu"
        "arm-linux-musleabihf:qemu-arm-static:arm-musl"
        "arm-linux-gnueabihf:qemu-arm-static:arm-gnu"
        "aarch64-linux-musl:qemu-aarch64-static:aarch64-musl"
        "aarch64-linux-gnu:qemu-aarch64-static:aarch64-gnu"
        "mips-linux-musl:qemu-mips-static:mips-be-musl"
        "mips-linux-gnu:qemu-mips-static:mips-be-gnu"
        "mipsel-linux-musl:qemu-mipsel-static:mips-le-musl"
        "mipsel-linux-gnu:qemu-mipsel-static:mips-le-gnu"
        "mips64-linux-musl:qemu-mips64-static:mips64-be-musl"
        "mips64-linux-gnuabi64:qemu-mips64-static:mips64-be-gnu"
        "mips64el-linux-musl:qemu-mips64el-static:mips64-le-musl"
        "mips64el-linux-gnuabi64:qemu-mips64el-static:mips64-le-gnu"
        "loongarch64-linux-musl:qemu-loongarch64-static:loongarch64-musl"
        "loongarch64-linux-gnu:qemu-loongarch64-static:loongarch64-gnu"
        "riscv64-linux-musl:qemu-riscv64-static:riscv64-musl"
        "riscv64-linux-gnu:qemu-riscv64-static:riscv64-gnu"
    )
    for entry in "${linux_targets[@]}"; do
        IFS=':' read -r target qemu label <<< "$entry"
        for mode in "${MODES[@]}"; do
            add_case "linux_${label}_${mode}_zprobe" "$target" "$mode" zprobe run "$qemu" elf
        done
    done
fi

if want_suite wasm; then
    for mode in "${MODES[@]}"; do
        add_case "wasm_wasi_${mode}_ordinary" wasm32-wasi "$mode" ordinary run node wasm
        add_case "wasm_wasi_${mode}_zprobe" wasm32-wasi "$mode" zprobe run node wasm
        add_case "wasm_freestanding_${mode}_ordinary" wasm32-freestanding "$mode" ordinary build "" wasm
        add_case "wasm_freestanding_${mode}_zprobe" wasm32-freestanding "$mode" zprobe build "" wasm
    done
fi

if want_suite windows; then
    for entry in "x86_64:x86-64" "x86:i386" "aarch64:ARM64"; do
        IFS=':' read -r arch file_arch <<< "$entry"
        target="${arch}-windows-gnu"
        for mode in "${MODES[@]}"; do
            add_case "windows_${arch}_${mode}_zprobe" "$target" "$mode" zprobe build "" "pe:${file_arch}"
        done
        for mode in "${MODES[@]}"; do
            [ "$mode" = ReleaseSafe ] && add_case "windows_${arch}_ReleaseSafe_ordinary" "$target" ReleaseSafe ordinary build "" "pe:${file_arch}"
        done
    done
fi

if want_suite macos; then
    for arch in aarch64 x86_64; do
        target="${arch}-macos"
        case "$arch" in
            aarch64) file_arch=arm64 ;;
            x86_64) file_arch=x86_64 ;;
        esac
        for mode in "${MODES[@]}"; do
            add_case "macos_${arch}_${mode}_zprobe" "$target" "$mode" zprobe build "" "macho:${file_arch}"
        done
        for mode in "${MODES[@]}"; do
            case "$arch:$mode" in
                x86_64:Debug|x86_64:ReleaseSafe|aarch64:ReleaseSafe)
                    add_case "macos_${arch}_${mode}_ordinary" "$target" "$mode" ordinary build "" "macho:${file_arch}"
                    ;;
            esac
        done
        if [ "$arch" = x86_64 ]; then
            for mode in "${MODES[@]}"; do
                case "$mode" in
                    Debug|ReleaseSafe)
                        add_case "macos_${arch}_${mode}_got_load" "$target" "$mode" macho_got got "" "macho:${file_arch}"
                        ;;
                esac
            done
        fi
    done
fi

if want_suite bpf; then
    # BPF supports object emission only; ReleaseFast/Small avoid the BPF backend's
    # aggregate-return limitation in std's allocator code.
    for endian in bpfel bpfeb; do
        target="${endian}-freestanding"
        for mode in ReleaseFast ReleaseSmall; do
            add_case "bpf_${endian}_${mode}_zprobe" "$target" "$mode" zprobe_bpf obj "" bpf
            add_case "bpf_${endian}_${mode}_ordinary" "$target" "$mode" ordinary obj "" bpf
        done
    done
fi

if [ "${#CASES[@]}" -eq 0 ]; then
    die "no cases matched (suite=$SUITE_FILTER filter='${FILTER:-<none>}')"
fi

if [ "$LIST" = 1 ]; then
    printf '%-44s %-24s %-12s %-12s %s\n' "case" "target" "mode" "probe" "action"
    for spec in "${CASES[@]}"; do
        IFS='|' read -r id target mode probe action _ _ <<< "$spec"
        printf '%-44s %-24s %-12s %-12s %s\n' "$id" "$target" "$mode" "$probe" "$action"
    done
    exit 0
fi

for required in file timeout sha256sum flock awk find sort tail xargs df date realpath; do
    command -v "$required" >/dev/null 2>&1 || die "required command not found: $required"
done

# ===== compiler provenance =====
compiler_version="$("$ZIG" version 2>/dev/null)" || die "failed to run '$ZIG version'"
compiler_hash="$(sha256sum "$ZIG" | cut -d' ' -f1)"
default_zig_real="$DEFAULT_ZIG"
command -v realpath >/dev/null 2>&1 && default_zig_real="$(realpath -m "$DEFAULT_ZIG")"

if [ "$ZIG" = "$default_zig_real" ] && [ "$ALLOW_STALE" != 1 ] && [ "${ZIG_CO_ALLOW_STALE:-0}" != 1 ]; then
    # shellcheck source=lib/source-stamp.sh
    source "$SCRIPT_DIR/lib/source-stamp.sh"
    stamp_path="$(zig_co_source_stamp_path "$PROJ_ROOT")"
    recorded="$(cat "$stamp_path" 2>/dev/null || echo none)"
    current="$(zig_co_source_fingerprint "$PROJ_ROOT" "$ZIG")"
    if [ "$recorded" != "$current" ]; then
        die "compiler $ZIG does not match the current sources; rebuild first (./work/build.sh) or pass --allow-stale"
    fi
fi

# ===== logging, run lock, caches =====
mkdir -p "$LOG_ROOT"
PID_FILE="$LOG_ROOT/run-cross-targets.pid"
zig_co_lock "$PID_FILE" cross-target matrix
trap 'rm -f "$PID_FILE"; sleep 0.2' EXIT

# The per-run directory, the newest-run symlink and the keep-newest rule come from the shared
# implementation; this suite asks for two kept runs rather than one, because a cross-target matrix
# is expensive to repeat and its evidence is worth comparing against the previous one.
zig_co_run_dir cross-targets "$LOG_ROOT"
CASE_DIR="$RUN_DIR/cases"
VERDICT_DIR="$RUN_DIR/verdicts"
mkdir -p "$CASE_DIR" "$VERDICT_DIR"
zig_co_run_prune cross-targets "$LOG_ROOT" 2

avail_m=$(df -m "$PROJ_ROOT" 2>/dev/null | awk 'NR==2 {print $4}')
if [ "${avail_m:-0}" -lt "${ZIG_CO_CROSS_MIN_FREE_MB:-2048}" ]; then
    die "$PROJ_ROOT has only ${avail_m:-unknown}M free (need >= ${ZIG_CO_CROSS_MIN_FREE_MB:-2048}M)"
fi

zig_co_tmpdir

CACHE_KEY="$ZIG|$compiler_hash"
old_cache_key="$(cat "$CACHE_STAMP_FILE" 2>/dev/null || echo none)"
if [ "$old_cache_key" != "$CACHE_KEY" ]; then
    rm -rf "$CACHE_DIR" "$GCACHE_DIR"
    mkdir -p "$CACHE_DIR" "$GCACHE_DIR"
fi
printf '%s' "$CACHE_KEY" > "$CACHE_STAMP_FILE"

# Artifacts are this run's output, so they live in this run's scratch directory and share its
# retention: the default keeps the previous run's set too, because a cross-target matrix is expensive
# to repeat and its binaries are worth comparing against when the next one disagrees.
SCRATCH="$(zig_co_scratch_dir cross-targets "${ZIG_CO_CROSS_ARTIFACT_KEEP:-2}")"
ARTIFACT_DIR="$SCRATCH/binaries"
mkdir -p "$ARTIFACT_DIR"

exec > >(tee "$RUN_DIR/matrix.log") 2>&1

echo "=== cross-target matrix ==="
echo "compiler: $ZIG"
echo "version:  $compiler_version"
echo "sha256:   $compiler_hash"
echo "modes:    ${MODES[*]}"
echo "suites:   ${SUITES[*]}"
echo "cases:    ${#CASES[@]}"
echo "jobs:     $JOBS"
echo "run dir:  $RUN_DIR"
if [ "$ZIG" != "$default_zig_real" ]; then
    echo "note:     custom compiler, source-stamp check skipped"
fi
if want_suite bpf; then
    echo "note:     BPF cases use build-obj only; build-exe has no eBPF linker in upstream LLD"
fi
echo ""

# ===== per-case runner =====
crash_hint() {
    grep -qiE 'panicked|internal compiler error|llvm error|segmentation fault|reached unreachable' "$1" 2>/dev/null
}

crash_line() {
    grep -m1 -iE 'panicked|internal compiler error|llvm error|segmentation fault|reached unreachable' "$1" 2>/dev/null \
        | tr -d '\r' | cut -c1-200
}

first_error_line() {
    grep -m1 -E '^[^[:space:]%#].*error:' "$1" 2>/dev/null | tr -d '\r' | cut -c1-200
}

last_nonempty_line() {
    grep -v '^[[:space:]]*$' "$1" 2>/dev/null | tail -1 | tr -d '\r' | cut -c1-200
}

sanitize_detail() {
    printf '%s' "$1" | tr '\t\n' '  ' | cut -c1-240
}

inspect_macho() {
    local bin="$1" arch="$2" log="$3" headers
    command -v llvm-objdump >/dev/null 2>&1 || {
        echo "# llvm-objdump not found; LC_MAIN check skipped" >> "$log"
        return 0
    }
    headers="$(llvm-objdump --macho --private-headers "$bin" 2>/dev/null || true)"
    if ! printf '%s\n' "$headers" | grep -q 'cmd LC_MAIN'; then
        echo "# missing LC_MAIN" >> "$log"
        return 1
    fi
    if [ "$arch" = "arm64" ] && ! printf '%s\n' "$headers" | grep -q 'cmd LC_CODE_SIGNATURE'; then
        echo "# arm64 Mach-O is missing LC_CODE_SIGNATURE" >> "$log"
        return 1
    fi
    return 0
}

inspect_artifact() {
    local spec="$1" bin="$2" log="$3"
    local kind expected desc
    kind="${spec%%:*}"
    expected=""
    [ "$spec" != "$kind" ] && expected="${spec#*:}"

    if [ ! -f "$bin" ]; then
        echo "# artifact missing: $bin" >> "$log"
        return 1
    fi
    desc="$(file -b "$bin" 2>/dev/null || true)"
    printf '# file: %s\n' "$desc" >> "$log"

    case "$kind" in
        elf) [[ "$desc" == *ELF* ]] ;;
        wasm) [[ "$desc" == *WebAssembly* ]] ;;
        pe) [[ "$desc" == *PE32* && "$desc" == *"$expected"* ]] ;;
        macho) [[ "$desc" == *Mach-O* && "$desc" == *"$expected"* ]] && inspect_macho "$bin" "$expected" "$log" ;;
        bpf)
            [[ "$desc" == *eBPF* ]] || return 1
            if command -v llvm-readelf >/dev/null 2>&1; then
                llvm-readelf -h "$bin" 2>/dev/null | grep -q 'EM_BPF' || return 1
            fi
            return 0
            ;;
        *) return 0 ;;
    esac
}

finish_case() {
    local verdict="$1" id="$2" detail="$3" start_ns="$4" verdict_file="$5" log="$6"
    local end_ns elapsed
    end_ns="$(date +%s%N)"
    elapsed="$(awk -v s="$start_ns" -v e="$end_ns" 'BEGIN { printf "%.1f", (e - s) / 1000000000 }')"
    detail="$(sanitize_detail "$detail")"
    printf '%s\t%s\t%s\t%s\t%s\n' "$verdict" "$id" "$detail" "$elapsed" "$log" > "$verdict_file"
    if [ -n "$detail" ]; then
        printf '%-7s %-46s %6ss  %s\n' "$verdict" "$id" "$elapsed" "$detail"
    else
        printf '%-7s %-46s %6ss\n' "$verdict" "$id" "$elapsed"
    fi
}

run_case() {
    local spec="$1"
    local id target mode probe action runner inspect
    local log verdict_file bin start_ns rc verdict detail
    IFS='|' read -r id target mode probe action runner inspect <<< "$spec"
    log="$CASE_DIR/$id.log"
    verdict_file="$VERDICT_DIR/$id.verdict"
    bin="$ARTIFACT_DIR/$id"
    [ "$action" = obj ] && bin="$bin.o"
    start_ns="$(date +%s%N)"

    {
        printf '# case: %s\n' "$id"
        printf '# target: %s  mode: %s  probe: %s  action: %s\n' "$target" "$mode" "$probe" "$action"
        printf '# compiler: %s (%s)\n' "$ZIG" "$compiler_version"
    } > "$log"

    local -a cmd
    if [ "$action" = obj ]; then
        cmd=(timeout "$COMPILE_TIMEOUT" "$ZIG" build-obj "$PROBE_DIR/$probe.zig"
            -target "$target" -O "$mode"
            --cache-dir "$CACHE_DIR" --global-cache-dir "$GCACHE_DIR"
            -femit-bin="$bin")
    elif [ "$action" = got ]; then
        # Link a C object that reads a Zig-defined global through the GOT. This
        # exercises the MachO x86_64 GOT_LOAD relaxation independently of the
        # TLV path that std.debug.panic_stage drives in Debug/ReleaseSafe.
        cmd=(timeout "$COMPILE_TIMEOUT" "$ZIG" build-exe "$PROBE_DIR/$probe.zig" "$PROBE_DIR/$probe.c"
            -target "$target" -O "$mode"
            --cache-dir "$CACHE_DIR" --global-cache-dir "$GCACHE_DIR"
            -femit-bin="$bin")
    else
        cmd=(timeout "$COMPILE_TIMEOUT" "$ZIG" build-exe "$PROBE_DIR/$probe.zig"
            -target "$target" -O "$mode"
            --cache-dir "$CACHE_DIR" --global-cache-dir "$GCACHE_DIR"
            -femit-bin="$bin")
    fi
    printf '# compile: ' >> "$log"
    printf '%q ' "${cmd[@]}" >> "$log"
    printf '\n' >> "$log"
    "${cmd[@]}" >> "$log" 2>&1
    rc=$?

    if [ "$rc" -ne 0 ]; then
        if [ "$rc" -eq 124 ]; then
            verdict=TIMEOUT
            detail="compile timeout (>${COMPILE_TIMEOUT}s)"
        elif [ "$rc" -ge 128 ] || crash_hint "$log"; then
            verdict=CRASH
            detail="compiler crash rc=$rc $(crash_line "$log")"
        else
            verdict=FAIL
            detail="compile failed rc=$rc $(first_error_line "$log")"
            [ -z "$detail" ] && detail="compile failed rc=$rc $(last_nonempty_line "$log")"
        fi
        finish_case "$verdict" "$id" "$detail" "$start_ns" "$verdict_file" "$log"
        return 0
    fi

    if ! inspect_artifact "$inspect" "$bin" "$log"; then
        verdict=FAIL
        detail="artifact check failed: $(file -b "$bin" 2>/dev/null || echo missing)"
        finish_case "$verdict" "$id" "$detail" "$start_ns" "$verdict_file" "$log"
        return 0
    fi

    if [ "$action" = run ]; then
        local -a run_cmd
        if [ "$runner" = "node" ]; then
            if ! command -v node >/dev/null 2>&1; then
                if [ "$ALLOW_MISSING_RUNNER" = 1 ]; then
                    finish_case SKIP "$id" "node not found" "$start_ns" "$verdict_file" "$log"
                else
                    finish_case FAIL "$id" "node not found (use --allow-missing-runner to skip)" "$start_ns" "$verdict_file" "$log"
                fi
                return 0
            fi
            run_cmd=(node "$PROBE_DIR/run-wasi.js" "$bin")
        else
            if ! command -v "$runner" >/dev/null 2>&1; then
                if [ "$ALLOW_MISSING_RUNNER" = 1 ]; then
                    finish_case SKIP "$id" "runner not found: $runner" "$start_ns" "$verdict_file" "$log"
                else
                    finish_case FAIL "$id" "runner not found: $runner (use --allow-missing-runner to skip)" "$start_ns" "$verdict_file" "$log"
                fi
                return 0
            fi
            run_cmd=("$runner" "$bin")
        fi
        printf '# run: ' >> "$log"
        printf '%q ' "${run_cmd[@]}" >> "$log"
        printf '\n' >> "$log"
        timeout "$RUN_TIMEOUT" "${run_cmd[@]}" >> "$log" 2>&1
        rc=$?
        if [ "$rc" -eq 0 ]; then
            verdict=PASS
            detail=""
        elif [ "$rc" -eq 124 ]; then
            verdict=TIMEOUT
            detail="run timeout (>${RUN_TIMEOUT}s)"
        else
            verdict=FAIL
            detail="run failed rc=$rc $(last_nonempty_line "$log")"
        fi
        finish_case "$verdict" "$id" "$detail" "$start_ns" "$verdict_file" "$log"
        return 0
    fi

    finish_case PASS "$id" "" "$start_ns" "$verdict_file" "$log"
    return 0
}

# ===== job pool =====
index=0
running=0
total="${#CASES[@]}"
while [ "$index" -lt "$total" ] || [ "$running" -gt 0 ]; do
    while [ "$index" -lt "$total" ] && [ "$running" -lt "$JOBS" ]; do
        ( run_case "${CASES[$index]}" ) 2>>"$RUN_DIR/workers.log" &
        index=$((index + 1))
        running=$((running + 1))
    done
    if [ "$running" -gt 0 ]; then
        wait -n || true
        running=$((running - 1))
    fi
done

# ===== summary =====
pass=0
fail=0
crash=0
timeout_count=0
skip=0
other=0
REDS=()
SKIPS=()

for spec in "${CASES[@]}"; do
    IFS='|' read -r id _ _ _ _ _ _ <<< "$spec"
    verdict_file="$VERDICT_DIR/$id.verdict"
    if [ ! -s "$verdict_file" ]; then
        printf 'FAIL\t%s\t%s\t0.0\t%s\n' "$id" "no verdict produced (worker died?)" "$CASE_DIR/$id.log" > "$verdict_file"
    fi
    IFS=$'\t' read -r verdict cid detail elapsed log_path < "$verdict_file"
    case "$verdict" in
        PASS) pass=$((pass + 1)) ;;
        FAIL) fail=$((fail + 1)); REDS+=("FAIL $cid: $detail [log: $log_path]") ;;
        CRASH) crash=$((crash + 1)); REDS+=("CRASH $cid: $detail [log: $log_path]") ;;
        TIMEOUT) timeout_count=$((timeout_count + 1)); REDS+=("TIMEOUT $cid: $detail [log: $log_path]") ;;
        SKIP) skip=$((skip + 1)); SKIPS+=("$cid: $detail") ;;
        *) other=$((other + 1)); REDS+=("OTHER $cid: $detail [log: $log_path]") ;;
    esac
done

red_total=$((fail + crash + timeout_count + other))
echo ""
echo "==== cross-target summary ===="
echo "pass=$pass fail=$fail crash=$crash timeout=$timeout_count skip=$skip (total=$total)"
if [ "${#SKIPS[@]}" -gt 0 ]; then
    echo "---- skipped ----"
    printf '%s\n' "${SKIPS[@]}"
fi
if [ "${#REDS[@]}" -gt 0 ]; then
    echo "---- failures ----"
    printf '%s\n' "${REDS[@]}"
fi
echo "matrix log: $RUN_DIR/matrix.log"

if [ "$red_total" -eq 0 ] && [ "$KEEP_BINARIES" != 1 ]; then
    rm -rf "$ARTIFACT_DIR"
    echo "artifacts: removed (use --keep-binaries to keep them)"
else
    echo "artifacts: $ARTIFACT_DIR"
fi

if [ "$red_total" -gt 0 ]; then
    exit 1
fi
if [ "$skip" -gt 0 ] && [ "$STRICT" = 1 ]; then
    echo "ERROR: --strict treats SKIP as failure"
    exit 1
fi
exit 0
