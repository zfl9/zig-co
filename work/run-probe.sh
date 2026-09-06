#!/bin/bash
# run-probe.sh —— tests-probe/ 探针矩阵（分拣阶段专用）
# 用法: run-probe.sh [-jN] [keyword...]
#   -jN      每轮并行个数（默认 $ZIG_CO_JOBS 或 16，与 run-all.sh 对齐）
#   keyword  只运行文件名（basename）包含任一关键字的探针
# 判定四态（探针暂存区专用，比 run-all 多 REJECT/CRASH 细分）：
#   PASS    编译+运行成功（断言在探针文件内部：错值即 rc!=0）
#   REJECT  编译期优雅拒绝 —— 属「守卫过严」嫌疑：合格探针应正常跑通；
#           若语义上确应拒绝，人工分拣转 tests-fail/（带 // error: 注解）
#   CRASH   编译器崩溃（SIGABRT/SIGSEGV/panic）—— 新 bug 铁证，转 tests-bug/
#   RUNFAIL 编译成功但运行失败/超时/断言失败 —— 错值或运行期崩溃嫌疑，
#           人工判定：错值→tests-bug/；环境问题→修正探针
# 分拣纪律见 docs/conventions.md §3：探针四态分拣，正式通过才转正 tests/。
# 环境变量: 同 run-all.sh（ZIG_CO_Z / ZIG_CO_ALLOW_STALE / ZIG_CO_TMP /
#           ZIG_CO_CC_T / ZIG_CO_RUN_T / ZIG_CO_JOBS），共享同一缓存隔离体系。

ARGS=()
JOBS="${ZIG_CO_JOBS:-16}"
for a in "$@"; do
    case "$a" in
        -j[0-9]*) JOBS="${a#-j}" ;;
        *) ARGS+=("$a") ;;
    esac
done
FILTER_ARGS=("${ARGS[@]}")
match_name() {
    local name="$1" kw
    [ ${#FILTER_ARGS[@]} -eq 0 ] && return 0
    for kw in "${FILTER_ARGS[@]}"; do
        case "$name" in
            *"$kw"*) return 0 ;;
        esac
    done
    return 1
}
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJ_ROOT="$(dirname "$SCRIPT_DIR")"

# ── 日志自治落盘（同 run-all.sh）：终端实时 + work/log/ 留档 ──
LOG_DIR="$PROJ_ROOT/work/log"; mkdir -p "$LOG_DIR"
LOG_FILE="$LOG_DIR/run-probe-$(date +%m%d-%H%M%S).log"
PID_FILE="$LOG_DIR/run-probe.pid"
echo $$ > "$PID_FILE"
ln -sf "$(basename "$LOG_FILE")" "$LOG_DIR/run-probe-latest.log"
exec > >(tee "$LOG_FILE") 2>&1
trap 'rm -f "$PID_FILE"; sleep 0.2' EXIT

Z_BASE="$PROJ_ROOT/work/zig-src/build/stage3/bin/zig"
# 陈旧检测（同 run-all：探针吃的是编译器行为，陈旧二进制=假分拣）
if [ -z "${ZIG_CO_Z:-}" ] && [ "${ZIG_CO_ALLOW_STALE:-}" != "1" ] && [ -x "$Z_BASE" ]; then
    stale=$(find "$PROJ_ROOT/work/zig-src/src" \
                 "$PROJ_ROOT/work/zig-src/lib/std/zig" \
                 -name '*.zig' -newer "$Z_BASE" -print -quit 2>/dev/null)
    if [ -n "$stale" ]; then
        echo "错误：编译器 $Z_BASE 早于最新源码（如 ${stale#$PROJ_ROOT/}），探针结果不可信。" >&2
        echo "  先重建：./work/build-fast.sh ；或 ZIG_CO_ALLOW_STALE=1 显式放行。" >&2
        exit 2
    fi
fi
Z="${ZIG_CO_Z:-$Z_BASE}"

# ── 缓存隔离（与 run-all.sh 同体系：版本戳守卫自动清空，绝不落 ~/.cache）──
# 2026-09-06：戳从 mtime:size 加固为 sha256（同 content 不同 mtime 必命中；
# 同 mtime 不同 content（如 git 操作/时钟回拨）必清空——mtime:size 有假命中漏清空）。
TEST_CACHE="$PROJ_ROOT/.zig-cache"
TEST_GCACHE="$PROJ_ROOT/.zig-global-cache"
z_stamp="${Z}-$(sha256sum "$Z" 2>/dev/null | cut -d' ' -f1 || echo unknown)"
stamp_file="$TEST_GCACHE/.stamp"
old_stamp=$(cat "$stamp_file" 2>/dev/null || echo none)
if [ "$old_stamp" != "$z_stamp" ]; then
    echo "=== 缓存隔离：编译器变化，清空测试缓存 ==="
    rm -rf "$TEST_CACHE" "$TEST_GCACHE"
fi
mkdir -p "$TEST_CACHE" "$TEST_GCACHE"
printf '%s' "$z_stamp" > "$stamp_file"
# ZIG_CO_ZFLAGS：透传额外 zig 编译 flags（如 --verbose-llvm-ir），走同一
# 缓存隔离/超时/日志体系。注意：--verbose-air/--debug-log 需
# enable_debug_extensions，在 stage3（dev=llvm_only 瘦身）上静默无输出——
# AIR 取证改走 ZIG_CO_ZFLAGS="--debug-log z_lower"（log.debug 恒可用）。
# shellcheck disable=SC2206
ZFLAGS=(${ZIG_CO_ZFLAGS:-})
CACHE_ARGS=(--cache-dir "$TEST_CACHE" --global-cache-dir "$TEST_GCACHE")

export TMPDIR="$PROJ_ROOT/work/tmp"
mkdir -p "$TMPDIR"

OUT_DIR="${ZIG_CO_TMP:-$PROJ_ROOT/work/run/probe}"
mkdir -p "$OUT_DIR" || OUT_DIR="${TMPDIR:-$PROJ_ROOT/work/tmp}"
# V82-3d: zprobe_* 清理——保留最近 3 个，其余全删（同 run-all 策略）。
find "$OUT_DIR" -maxdepth 1 -name 'zprobe_*' -type d -printf '%T@ %p\n' 2>/dev/null | \
    sort -rn | tail -n +4 | awk '{print $2}' | xargs -r rm -rf
RUN_DIR="$OUT_DIR/zprobe_$$"
mkdir -p "$RUN_DIR" 2>/dev/null || RUN_DIR="$OUT_DIR"
CC_T="${ZIG_CO_CC_T:-300}"
RUN_T="${ZIG_CO_RUN_T:-60}"

collect_cases() {
    local f name
    for f in "$PROJ_ROOT"/tests-probe/*.zig; do
        [ -e "$f" ] || continue
        name=$(basename "$f" .zig)
        match_name "$name" || continue
        echo "$name $f"
    done
}

# CRASH 误报防护（2026-09-06）：--verbose-air 时 .c.log 内含全量 AIR dump，
# 其中的错误集名 OperationAborted／panic 字符串／unreach 指令会误触发裸关键字 grep。
# 判定前先滤掉 AIR dump 行（段标记＋%数字开头指令行），再在诊断语境里匹配。
# 真错误行锚定行首 file:line:col（正常 zig 诊断恒此形，AIR dump 里无此形）。
crash_hint() {
    local f="$1"
    grep -vE 'Begin Function AIR|End Function AIR|^[[:space:]]*%[0-9]+' "$f" 2>/dev/null | grep -qiE 'panicked|internal compiler error|llvm error|segmentation fault|reached unreachable'
}
crash_hint_line() {
    local f="$1"
    grep -vE 'Begin Function AIR|End Function AIR|^[[:space:]]*%[0-9]+' "$f" 2>/dev/null | grep -m1 -iE 'panicked|internal compiler error|llvm error|segmentation fault|reached unreachable' | tr -d '\r'
}
first_error_line() {
    local f="$1"
    grep -m1 -E '^[^[:space:]%#].*error:' "$f" 2>/dev/null | tr -d '\r'
}

# 单探针判定四态
run_one() {
    local name="$1" f="$2" cl rl cc
    cl="$RUN_DIR/x_${name}.c.log"; rl="$RUN_DIR/x_${name}.r.log"
    if timeout "$CC_T" $Z build-exe "$f" "${CACHE_ARGS[@]}" "${ZFLAGS[@]}" -femit-bin="$RUN_DIR/x_$name" >"$cl" 2>&1; then
        if timeout "$RUN_T" "$RUN_DIR/x_$name" >"$rl" 2>&1; then
            echo "PASS $name"
        else
            rc=$?
            if [ $rc -eq 124 ]; then
                echo "RUNFAIL $name: 运行超时(>${RUN_T}s)"
            else
                echo "RUNFAIL $name: 运行失败 rc=$rc $(tail -1 "$rl" | tr -d '\r')"
            fi
        fi
        # V82-3d: 判定后即删二进制（探针产物一次性，日志留档判定依据）。
        rm -f "$RUN_DIR/x_$name"
    else
        cc=$?
        if [ $cc -eq 124 ]; then
            echo "TIMEOUT $name: 编译超时(>${CC_T}s)"
        elif [ $cc -eq 134 ] || [ $cc -eq 139 ] || crash_hint "$cl"; then
            echo "CRASH $name: 编译器崩溃 rc=$cc $(crash_hint_line "$cl")"
        else
            echo "REJECT $name: 编译期拒绝 $(first_error_line "$cl")"
        fi
    fi
}

classify() {
    case "$1" in
        PASS*) echo pass ;;
        REJECT*) echo reject ;;
        CRASH*) echo crash ;;
        RUNFAIL*|TIMEOUT*) echo runfail ;;
        *) echo other ;;
    esac
}

mapfile -t CASES < <(collect_cases)
total=${#CASES[@]}
[ "$total" -eq 0 ] && { echo "no cases matched (tests-probe/ 为空?)"; exit 0; }
echo "=== 探针矩阵开始: $total 用例, 每轮并行 $JOBS ==="

declare -A CNT=([pass]=0 [reject]=0 [crash]=0 [runfail]=0)
declare -a REJECTED=() CRASHED=() RUNFAILED=()
round=0; idx=0
while [ "$idx" -lt "$total" ]; do
    round=$((round+1))
    pids=(); files=()
    n=0
    while [ "$idx" -lt "$total" ] && [ "$n" -lt "$JOBS" ]; do
        item=(${CASES[$idx]})
        out="$RUN_DIR/_zjob_r${round}_${n}.out"
        (run_one "${item[0]}" "${item[1]}" > "$out" 2>&1) &
        pids+=("$!"); files+=("$out")
        idx=$((idx+1)); n=$((n+1))
    done
    wait "${pids[@]}"
    for i in $(seq 0 $((n-1))); do
        got=0
        while IFS= read -r line; do
            [ -z "$line" ] && continue
            got=1
            kind=$(classify "$line")
            CNT[$kind]=$((CNT[$kind]+1))
            name=$(echo "$line" | awk '{print $2}')
            name="${name%:}"
            case "$kind" in
                reject) REJECTED+=("$name") ;;
                crash) CRASHED+=("$name") ;;
                runfail) RUNFAILED+=("$name") ;;
            esac
            echo "$line"
        done < "${files[$i]}"
        if [ "$got" -eq 0 ]; then
            CNT[runfail]=$((CNT[runfail]+1))
            jname=$(basename "${files[$i]}" .out); jname=${jname#_zjob_}
            RUNFAILED+=("$jname(无判定输出)")
            echo "RUNFAIL $jname: 作业无判定输出"
        fi
        rm -f "${files[$i]}"
    done
done

echo ""
echo "==== 探针汇总 ===="
echo "pass=${CNT[pass]} reject=${CNT[reject]} crash=${CNT[crash]} runfail=${CNT[runfail]} (total=$total)"

show_detail() {
    local n="$1" base="$1" f
    f="$RUN_DIR/x_${base}.c.log"
    if first_error_line "$f" | grep -q .; then
        echo "  ▸ $n — 编译错误行:"
        grep -E '^[^[:space:]%#].*error:' "$f" 2>/dev/null | head -3 | sed 's/^/      /'
        return
    fi
    if crash_hint "$f"; then
        echo "  ▸ $n — 编译器崩溃栈尾部:"
        tail -6 "$f" | sed 's/^/      /'
        return
    fi
    f="$RUN_DIR/x_${base}.r.log"
    if [ -s "$f" ]; then
        echo "  ▸ $n — 运行输出尾部:"
        tail -3 "$f" | sed 's/^/      /'
    else
        echo "  ▸ $n — 详情见 $RUN_DIR/"
    fi
}
if [ ${#REJECTED[@]} -gt 0 ] || [ ${#CRASHED[@]} -gt 0 ] || [ ${#RUNFAILED[@]} -gt 0 ]; then
    echo "---- 非 PASS 详情 ----"
    for n in "${REJECTED[@]}"; do show_detail "$n"; done
    for n in "${CRASHED[@]}"; do show_detail "$n"; done
    for n in "${RUNFAILED[@]}"; do show_detail "$n"; done
    echo "reject: ${REJECTED[*]}"
    echo "crash: ${CRASHED[*]}"
    echo "runfail: ${RUNFAILED[*]}"
fi
echo "探针日志: $LOG_FILE"
if [ ${#CRASHED[@]} -gt 0 ] || [ ${#RUNFAILED[@]} -gt 0 ]; then
    exit 1
fi
exit 0