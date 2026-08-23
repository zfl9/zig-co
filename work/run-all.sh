#!/bin/bash
# run-all.sh —— z 语言测试矩阵（编译+运行 tests/*.zig，排除 plain-zig.zig）
# 用法: run-all.sh [--llvm] [keyword...]
#   --llvm   使用带 LLVM 的 stage3（构建: build-fast.sh llvm）并加 -fllvm 跑全后端
#   --llvm2  使用带 LLVM 的 stage3 但不加 -fllvm（x86_64 自研后端+LLVM 构建，调试用）
#   带参数：只运行文件名（basename）包含任一关键字的 tests/tests-fail 用例
#           （如 run-all.sh loop 只跑含 loop 的；run-all.sh control switch 跑两类）
#   无参数：全矩阵
# 路径自适应（WSL2/Arch 双环境通用），可用环境变量覆盖:
#   ZIG_CO_Z    编译器路径（默认 stage3-llvmgen；--llvm 模式默认 stage3）
#   ZIG_CO_TMP  输出目录（默认 ${TMPDIR:-/tmp}）
#   ZIG_CO_CC_T 编译超时秒（默认 300）；ZIG_CO_RUN_T 运行超时秒（默认 60）
LLVM_MODE=0
ARGS=()
for a in "$@"; do
    case "$a" in
        --llvm)   LLVM_MODE=1 ;;
        --llvm2)  LLVM_MODE=2 ;;
        *) ARGS+=("$a") ;;
    esac
done
FILTER_ARGS=("${ARGS[@]}")
EXTRA_FLAGS=()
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
case "$LLVM_MODE" in
    1)
        Z_BASE="$PROJ_ROOT/work/zig-src/build/stage3/bin/zig"
        EXTRA_FLAGS+=(-fllvm)
        ;;
    2)
        Z_BASE="$PROJ_ROOT/work/zig-src/build/stage3/bin/zig"
        ;;
    *)
        Z_BASE="$PROJ_ROOT/work/zig-src/build/stage3-llvmgen/bin/zig"
        ;;
esac
Z="${ZIG_CO_Z:-$Z_BASE}"
OUT_DIR="${ZIG_CO_TMP:-${TMPDIR:-/tmp}}"
CC_T="${ZIG_CO_CC_T:-300}"
RUN_T="${ZIG_CO_RUN_T:-60}"

pass=0; fail=0; abort_cc=0; abort_run=0
failed=""; abort_list=""
summary_tmp="$OUT_DIR/_zrun_summary.tmp"
: > "$summary_tmp"

for f in "$PROJ_ROOT"/tests/*.zig; do
    name=$(basename "$f" .zig)
    match_name "$name" || continue
    cl="$OUT_DIR/t_${name}.c.log"; rl="$OUT_DIR/t_${name}.r.log"
    if timeout "$CC_T" $Z build-exe "$f" "${EXTRA_FLAGS[@]}" -femit-bin="$OUT_DIR/t_$name" >"$cl" 2>&1; then
        if timeout "$RUN_T" "$OUT_DIR/t_$name" >"$rl" 2>&1; then
            pass=$((pass+1))
        else
            fail=$((fail+1)); failed="$failed $name"
            echo "FAIL   $name run: 运行失败/超时 rc=$? $(tail -1 "$rl" | tr -d '\r')" | tee -a "$summary_tmp"
        fi
    else
        cc=$?
        if [ $cc -eq 124 ]; then
            fail=$((fail+1)); failed="$failed $name"
            echo "FAIL   $name cc: 编译超时(>${CC_T}s)" | tee -a "$summary_tmp"
        elif [ $cc -eq 134 ] || [ $cc -eq 139 ]; then
            abort_cc=$((abort_cc+1)); abort_list="$abort_list $name"
            echo "ABORT  $name cc: 编译器崩溃(SIGABRT/SIGSEGV) $(grep -m1 -E 'Aborted|Segmentation' "$cl" | tr -d '\r')" | tee -a "$summary_tmp"
        else
            fail=$((fail+1)); failed="$failed $name"
            echo "FAIL   $name cc: 编译失败 rc=$cc $(grep -m1 'error:' "$cl" | tr -d '\r')" | tee -a "$summary_tmp"
        fi
    fi
done
# 期望编译失败组: tests-fail/*.zig —— 编译成功 = FAIL；Abort 也算 FAIL（非优雅）
for f in "$PROJ_ROOT"/tests-fail/*.zig; do
    [ -e "$f" ] || continue
    name=$(basename "$f" .zig)
    [ ${#FILTER_ARGS[@]} -ne 0 ] && { match_name "$name" || continue; }
    cl="$OUT_DIR/tf_${name}.log"
    if timeout "$CC_T" $Z build-exe "$f" "${EXTRA_FLAGS[@]}" -fno-emit-bin >"$cl" 2>&1; then
        fail=$((fail+1)); failed="$failed $name(expect-fail)"
        echo "FAIL   $name (expect-fail): 本应拒绝却编译成功" | tee -a "$summary_tmp"
    else
        cc=$?
        if [ $cc -eq 124 ]; then
            fail=$((fail+1)); failed="$failed $name(expect-fail)"
            echo "FAIL   $name (expect-fail): 编译超时" | tee -a "$summary_tmp"
        elif [ $cc -eq 134 ] || [ $cc -eq 139 ]; then
            abort_cc=$((abort_cc+1)); abort_list="$abort_list $name"
            echo "ABORT  $name (expect-fail): 编译器崩溃(应优雅拒绝) $(grep -m1 -E 'Aborted|Segmentation' "$cl" | tr -d '\r')" | tee -a "$summary_tmp"
        else
            pass=$((pass+1))
        fi
    fi
done
echo ""
echo "==== 结果汇总 ===="
cat "$summary_tmp"
rm -f "$summary_tmp"
echo "==== 统计 ===="
echo "pass=$pass fail=$fail tests-fail_abort=$abort_cc"
[ -n "$failed" ] && echo "failed:$failed"
[ -n "$abort_list" ] && echo "abort_compiler:$abort_list"