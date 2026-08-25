#!/bin/bash
# run-all.sh —— z 语言测试矩阵（编译+运行 tests/*.zig + tests-fail/*.zig 期望拒绝组）
# 用法: run-all.sh [--x86_64|--llvm|--llvmgen] [-jN] [keyword...]
#   --x86_64 显式选择 x86_64 自研后端（与默认行为相同，写出来更自明）
#   --llvm   stage3 并加 -fllvm（LLVM 后端）
#   --llvmgen build/stage3-llvmgen（旧默认；由 ./work/build-fast.sh llvmgen 重建，
#            仅在明确需要对照时显式使用）
#   -jN      每轮并行个数（默认 $ZIG_CO_JOBS 或 6）
#   keyword  只运行文件名（basename）包含任一关键字的用例
# 并行模型：轮次调度——每轮并行 N 个（编译+运行各自独立进程），wait 本轮
# 全部结束后统一汇总计数，再进下一轮。避免一次全开打满 CPU/OOM，同时
# 利用多核把编译密集型矩阵（每用例一次 stage3 编译 ~1-3s）显著提速。
# 语义对照：默认/--x86_64 与 --llvm 考的是同一个 stage3 的两条代码生成路径
# （自研 x86 后端 = 主产物；LLVM 后端 = 对照），双矩阵都绿才算过。
# 环境变量: ZIG_CO_Z 编译器（默认随模式选择）
#           ZIG_CO_ALLOW_STALE=1 放行陈旧编译器（二进制早于源码时默认报错拒跑——
#             曾因默认模式拿陈旧 llvmgen 跑出 20 abort 假回归浪费整轮排查）
#           ZIG_CO_TMP 输出目录（默认 ${TMPDIR:-/tmp}）
#           ZIG_CO_CC_T 编译超时秒（默认 300）；ZIG_CO_RUN_T 运行超时秒（默认 60）
#           ZIG_CO_JOBS 每轮并行数（默认 6）

LLVM_MODE=0
ARGS=()
JOBS="${ZIG_CO_JOBS:-6}"
for a in "$@"; do
    case "$a" in
        --llvm)   LLVM_MODE=1 ;;
        --x86_64) LLVM_MODE=0 ;;
        --llvmgen) LLVM_MODE=3 ;;
        -j[0-9]*) JOBS="${a#-j}" ;;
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
    3)
        Z_BASE="$PROJ_ROOT/work/zig-src/build/stage3-llvmgen/bin/zig"
        ;;
    *)
        # 默认 = stage3 自研后端（build-fast.sh 只重建它，永远是最新的）
        Z_BASE="$PROJ_ROOT/work/zig-src/build/stage3/bin/zig"
        LLVM_MODE=0
        ;;
esac

# 陈旧检测：编译器二进制早于最新源码 → 结果不可信，报错拒跑。
# 覆盖 src/ 与 lib/std/（AstGen/Sema 等都在后者）。ZIG_CO_ALLOW_STALE=1 可放行。
if [ -z "${ZIG_CO_Z:-}" ] && [ "${ZIG_CO_ALLOW_STALE:-}" != "1" ] && [ -x "$Z_BASE" ]; then
    stale=$(find "$PROJ_ROOT/work/zig-src/src" \
                 "$PROJ_ROOT/work/zig-src/lib/std/zig" \
                 -name '*.zig' -newer "$Z_BASE" -print -quit 2>/dev/null)
    if [ -n "$stale" ]; then
        echo "错误：编译器 $Z_BASE 早于最新源码（如 ${stale#$PROJ_ROOT/}），结果会是假回归。" >&2
        echo "  先重建：./work/build-fast.sh ；或 ZIG_CO_ALLOW_STALE=1 显式放行。" >&2
        exit 2
    fi
fi
Z="${ZIG_CO_Z:-$Z_BASE}"
OUT_DIR="${ZIG_CO_TMP:-${TMPDIR:-/tmp}}"
# 每实例独立工作目录（PID 隔离）：并发跑多个矩阵（如默认与 --llvm
# 同时开）时，轮次输出/二进制/日志互不覆盖、互不误删（曾因共享同名
# _zjob 文件互相删除导致判定行丢失 5 个用例）。
RUN_DIR="$OUT_DIR/zrun_$$"
mkdir -p "$RUN_DIR" 2>/dev/null || RUN_DIR="$OUT_DIR"
CC_T="${ZIG_CO_CC_T:-300}"
RUN_T="${ZIG_CO_RUN_T:-60}"

# 收集用例: "kind name file"
collect_cases() {
    local f name
    for f in "$PROJ_ROOT"/tests/*.zig; do
        name=$(basename "$f" .zig)
        match_name "$name" || continue
        echo "tests $name $f"
    done
    for f in "$PROJ_ROOT"/tests-fail/*.zig; do
        [ -e "$f" ] || continue
        name=$(basename "$f" .zig)
        match_name "$name" || continue
        echo "tests-fail $name $f"
    done
}

# 单用例判定（判定逻辑与原串行版完全一致）
# 输出: "VERDICT  name[: 详细]" 到 stdout
run_one() {
    local kind="$1" name="$2" f="$3" cl rl cc
    case "$kind" in
        tests)
            cl="$RUN_DIR/t_${name}.c.log"; rl="$RUN_DIR/t_${name}.r.log"
            if timeout "$CC_T" $Z build-exe "$f" "${EXTRA_FLAGS[@]}" -femit-bin="$RUN_DIR/t_$name" >"$cl" 2>&1; then
                if timeout "$RUN_T" "$RUN_DIR/t_$name" >"$rl" 2>&1; then
                    echo "PASS $name"
                else
                    echo "FAIL $name: 运行失败/超时 rc=$? $(tail -1 "$rl" | tr -d '\r')"
                fi
            else
                cc=$?
                if [ $cc -eq 124 ]; then
                    echo "FAIL $name: 编译超时(>${CC_T}s)"
                elif [ $cc -eq 134 ] || [ $cc -eq 139 ]; then
                    echo "ABORT $name: 编译器崩溃(SIGABRT/SIGSEGV) $(grep -m1 -E 'Aborted|Segmentation' "$cl" | tr -d '\r')"
                else
                    echo "FAIL $name: 编译失败 rc=$cc $(grep -m1 'error:' "$cl" | tr -d '\r')"
                fi
            fi
            ;;
        tests-fail)
            cl="$RUN_DIR/tf_${name}.log"
            if timeout "$CC_T" $Z build-exe "$f" "${EXTRA_FLAGS[@]}" -fno-emit-bin >"$cl" 2>&1; then
                echo "FAIL $name(expect-fail): 本应拒绝却编译成功"
            else
                cc=$?
                if [ $cc -eq 124 ]; then
                    echo "FAIL $name(expect-fail): 编译超时"
                elif [ $cc -eq 134 ] || [ $cc -eq 139 ]; then
                    echo "ABORT $name(expect-fail): 编译器崩溃(应优雅拒绝) $(grep -m1 -E 'Aborted|Segmentation' "$cl" | tr -d '\r')"
                else
                    echo "PASS $name(expect-fail)"
                fi
            fi
            ;;
    esac
}

# 判定行 -> 计分类别
classify() {
    case "$1" in
        PASS*) echo pass ;;
        FAIL*) echo fail ;;
        ABORT*) echo abort ;;
        *) echo other ;;
    esac
}

mapfile -t CASES < <(collect_cases)
total=${#CASES[@]}
[ "$total" -eq 0 ] && { echo "no cases matched"; exit 0; }
echo "=== 矩阵开始: $total 用例, 每轮并行 $JOBS ==="

declare -A CNT=([pass]=0 [fail]=0 [abort]=0)
declare -a FAILED=()
declare -a ABORTED=()
round=0; idx=0
while [ "$idx" -lt "$total" ]; do
    round=$((round+1))
    pids=(); files=()
    n=0
    while [ "$idx" -lt "$total" ] && [ "$n" -lt "$JOBS" ]; do
        item=(${CASES[$idx]})
        out="$RUN_DIR/_zjob_r${round}_${n}.out"
        (run_one "${item[0]}" "${item[1]}" "${item[2]}" > "$out" 2>&1) &
        pids+=("$!"); files+=("$out")
        idx=$((idx+1)); n=$((n+1))
    done
    wait "${pids[@]}"
    for i in $(seq 0 $((n-1))); do
        while IFS= read -r line; do
            [ -z "$line" ] && continue
            kind=$(classify "$line")
            CNT[$kind]=$((CNT[$kind]+1))
            name=$(echo "$line" | awk '{print $2}')
            case "$kind" in
                fail) FAILED+=("$name") ;;
                abort) ABORTED+=("$name") ;;
                pass) ;;
            esac
            echo "$line"
        done < "${files[$i]}"
        rm -f "${files[$i]}"
    done
done

echo ""
echo "工作目录(日志): $RUN_DIR"
echo "==== 结果汇总 ===="
echo "pass=${CNT[pass]} fail=${CNT[fail]} tests-fail_abort=${CNT[abort]}"
[ ${#FAILED[@]} -gt 0 ] && echo "failed: ${FAILED[*]}"
[ ${#ABORTED[@]} -gt 0 ] && echo "abort_compiler: ${ABORTED[*]}"