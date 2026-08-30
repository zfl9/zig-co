#!/bin/bash
# run-all.sh —— z 语言测试矩阵（编译+运行 tests/*.zig + tests-fail/*.zig 期望拒绝组）
# 用法: run-all.sh [--x86_64|--llvm] [-jN] [keyword...]
#   --x86_64 显式选择 x86_64 自研后端（与默认行为相同，写出来更自明）
#   --llvm   stage3 并加 -fllvm（LLVM 后端）
#   （llvmgen 已移除：stage3 功能完全覆盖它，陈旧二进制曾致 20 abort 假回归）
#   -jN      每轮并行个数（默认 $ZIG_CO_JOBS 或 16）
#   keyword  只运行文件名（basename）包含任一关键字的用例
# 并行模型：轮次调度——每轮并行 N 个（编译+运行各自独立进程），wait 本轮
# 全部结束后统一汇总计数，再进下一轮。避免一次全开打满 CPU/OOM，同时
# 利用多核把编译密集型矩阵（每用例一次 stage3 编译 ~1-3s）显著提速。
# 语义对照：默认/--x86_64 与 --llvm 考的是同一个 stage3 的两条代码生成路径
# （自研 x86 后端 = 主产物；LLVM 后端 = 对照），双矩阵都绿才算过。
# 环境变量: ZIG_CO_Z 编译器（默认随模式选择）
#           ZIG_CO_ALLOW_STALE=1 放行陈旧编译器（二进制早于源码时默认报错拒跑——
#             曾因默认模式拿陈旧 llvmgen 跑出 20 abort 假回归浪费整轮排查）
#           ZIG_CO_TMP 输出目录（默认 $PROJ_ROOT/work/run —— 一切产物收敛
#             进项目目录；不再用 /tmp：tmpfs 容量小且与系统共享，写满曾致
#             矩阵大面积静默假失败，跨机器行为也不一致）
#           ZIG_CO_CC_T 编译超时秒（默认 300）；ZIG_CO_RUN_T 运行超时秒（默认 60）
#           ZIG_CO_JOBS 每轮并行数（默认 16）

LLVM_MODE=0
ARGS=()
JOBS="${ZIG_CO_JOBS:-16}"
for a in "$@"; do
    case "$a" in
        --llvm) LLVM_MODE=1 ;;
        --x86_64) LLVM_MODE=0 ;;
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

# ── 日志自治落盘（work/log/ 收纳纪律）：无需调用者手动重定向 ──
# 全程输出留档 work/log/run-all-<backend>-<时间戳>.log，终端实时显示不变；
# pid 文件供后台轮询: while kill -0 $(cat work/log/run-all-<tag>.pid); do sleep 15; done
BACKEND_TAG=x86_64; [ "${LLVM_MODE:-0}" = 1 ] && BACKEND_TAG=llvm
LOG_DIR="$PROJ_ROOT/work/log"; mkdir -p "$LOG_DIR"
LOG_FILE="$LOG_DIR/run-all-$BACKEND_TAG-$(date +%m%d-%H%M%S).log"
PID_FILE="$LOG_DIR/run-all-$BACKEND_TAG.pid"
echo $$ > "$PID_FILE"
ln -sf "$(basename "$LOG_FILE")" "$LOG_DIR/run-all-latest.log"
exec > >(tee "$LOG_FILE") 2>&1
trap 'rm -f "$PID_FILE"; sleep 0.2' EXIT

case "$LLVM_MODE" in
    1)
        Z_BASE="$PROJ_ROOT/work/zig-src/build/stage3/bin/zig"
        EXTRA_FLAGS+=(-fllvm)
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

# ===== 测试缓存隔离（教训：V64 矩阵 128 假失败，详见 docs/progress.md）=====
# ① 本地+全局缓存一律用项目专属目录，绝不落默认 ~/.cache/zig：本 fork 与
#    标准版 zig 同报 "0.15.2"，cache manifest 以版本串为键 → 与系统标准
#    zig 及自家旧版编译器的条目互相撞键；旧条目被新二进制复用后以【语义
#    正确的假编译错】呈现（@spawn arity 错误 / z_fn 内部参数断言），极易
#    误判为代码 bug 白白排查。
# ② 版本戳守卫：编译器二进制重建后（mtime 变化）自动清空测试缓存，
#    杜绝旧缓存毒新二进制。代价是每次重建后首轮矩阵冷启动变慢，可接受。
# ③ 预算制：测试全局缓存超限整体清空（防吃满磁盘；与 build-fast.sh 的
#    .zig-cache 预算制同理）。
# ④ 命名规范（用户定）：本地缓存 .zig-cache、全局缓存 .zig-global-cache，
#    都在项目根；配合根目录占位 build.zig 锚点，即使忘传 --cache-dir，
#    zig 也会自动把本地缓存放到 <锚点目录>/.zig-cache 实现兜底隔离。
TEST_CACHE="$PROJ_ROOT/.zig-cache"
TEST_GCACHE="$PROJ_ROOT/.zig-global-cache"
z_stamp="${Z}-$(stat -c '%Y:%s' "$Z" 2>/dev/null || echo unknown)"
stamp_file="$TEST_GCACHE/.stamp"
old_stamp=$(cat "$stamp_file" 2>/dev/null || echo none)
if [ "$old_stamp" != "$z_stamp" ]; then
    echo "=== 缓存隔离：编译器变化（旧戳 ${old_stamp%%-*-*} → 新戳）清空测试缓存 ==="
    rm -rf "$TEST_CACHE" "$TEST_GCACHE"
fi
mkdir -p "$TEST_CACHE" "$TEST_GCACHE"
printf '%s' "$z_stamp" > "$stamp_file"
ZIG_CO_TEST_GC_BUDGET_M="${ZIG_CO_TEST_GC_BUDGET_M:-8192}"
gc_size=$(du -sm "$TEST_GCACHE" 2>/dev/null | cut -f1)
if [ "${gc_size:-0}" -gt "$ZIG_CO_TEST_GC_BUDGET_M" ]; then
    echo "=== 缓存清理：$TEST_GCACHE ${gc_size}M > ${ZIG_CO_TEST_GC_BUDGET_M}M，清空重建 ==="
    rm -rf "$TEST_GCACHE"; mkdir -p "$TEST_GCACHE"
    printf '%s' "$z_stamp" > "$stamp_file"
fi
CACHE_ARGS=(--cache-dir "$TEST_CACHE" --global-cache-dir "$TEST_GCACHE")

# 链接临时文件同样收敛进项目（理由同上）。
export TMPDIR="$PROJ_ROOT/work/tmp"
mkdir -p "$TMPDIR"
# V82-3d: 链接临时文件 6h 太宽 → 改 2h；探针 qd/ 缓存只留最近 2 对。
find "$TMPDIR" -depth -mindepth 1 -mmin +120 -delete 2>/dev/null || true
if [ -d "$TMPDIR/qd" ]; then
    # 保留最近 3 项（探针调试中的缓存/二进制），其余全删——一次性产物。
    find "$TMPDIR/qd" -maxdepth 1 -mindepth 1 -printf '%T@ %p\n' 2>/dev/null | \
        sort -rn | tail -n +4 | awk '{print $2}' | xargs -r rm -rf
fi

OUT_DIR="${ZIG_CO_TMP:-$PROJ_ROOT/work/run}"
mkdir -p "$OUT_DIR" 2>/dev/null || OUT_DIR="${TMPDIR:-/tmp}"
# V82-3d: zrun_* 清理策略改“保留最近 3 个、其余全删”（原 mtime+3 天：
# 目录 mtime 随每次写入刷新，连续跑矩阵永远新鲜 → 67 目录 61G 膨胀实证）。
# 最近 3 个内的失败日志还能翻查，更旧的判定已由汇总行 + 日志文件双留档。
find "$OUT_DIR" -maxdepth 1 -name 'zrun_*' -type d -printf '%T@ %p\n' 2>/dev/null | \
    sort -rn | tail -n +4 | awk '{print $2}' | xargs -r rm -rf

# 磁盘预检：OUT_DIR 可用空间 < 4G 时拒跑。写满曾致矩阵大面积静默假失败
# （编译产物/链接临时文件无处落盘，判定行丢失）（V64 教训）。
avail_m=$(df -m "$OUT_DIR" 2>/dev/null | awk 'NR==2{print $4}')
if [ "${avail_m:-0}" -lt 4096 ]; then
    echo "错误：$OUT_DIR 仅剩 ${avail_m}M 可用（需 ≥ 4G）。清理后重试，或 ZIG_CO_TMP= 指到大盘目录。" >&2
    exit 3
fi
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
            if timeout "$CC_T" $Z build-exe "$f" "${EXTRA_FLAGS[@]}" "${CACHE_ARGS[@]}" -femit-bin="$RUN_DIR/t_$name" >"$cl" 2>&1; then
                if timeout "$RUN_T" "$RUN_DIR/t_$name" >"$rl" 2>&1; then
                    echo "PASS $name"
                else
                    echo "FAIL $name: 运行失败/超时 rc=$? $(tail -1 "$rl" | tr -d '\r')"
                fi
                # V82-3d: 成功/失败判定后即删二进制（~8M/用例）——运行日志已
                # 留档判定依据，重跑有编译缓存（秒级）；否则每轮矩阵 1.6G
                # 磁盘膨胀（67 个 zrun_ 目录 61G 实证）。
                rm -f "$RUN_DIR/t_$name"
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
            if timeout "$CC_T" $Z build-exe "$f" "${EXTRA_FLAGS[@]}" "${CACHE_ARGS[@]}" -fno-emit-bin >"$cl" 2>&1; then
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
        got=0
        while IFS= read -r line; do
            [ -z "$line" ] && continue
            got=1
            kind=$(classify "$line")
            CNT[$kind]=$((CNT[$kind]+1))
            name=$(echo "$line" | awk '{print $2}')
            name="${name%:}"   # 去掉 verdict 行粘连的冒号（详情直出靠它匹配日志文件名）
            case "$kind" in
                fail) FAILED+=("$name") ;;
                abort) ABORTED+=("$name") ;;
                pass) ;;
            esac
            echo "$line"
        done < "${files[$i]}"
        # 防静默漏计：作业无任何判定行（如 OUT 文件未创建/为空——磁盘满等）
        # 按 FAIL 计，绝不让用例凭空消失。
        if [ "$got" -eq 0 ]; then
            CNT[fail]=$((CNT[fail]+1))
            jname=$(basename "${files[$i]}" .out); jname=${jname#_zjob_}
            FAILED+=("$jname(无判定输出)")
            echo "FAIL $jname: 作业无判定输出（OUT 目录写满或调度异常？）"
        fi
        rm -f "${files[$i]}"
    done
done

echo ""
echo "工作目录(日志): $RUN_DIR"
echo "==== 结果汇总 ===="
echo "pass=${CNT[pass]} fail=${CNT[fail]} tests-fail_abort=${CNT[abort]}"

# 失败用例错误详情直出：编译错→ error: 行；运行失败→ 输出尾部；
# 免去逐个翻 RUN_DIR 日志（日志本体仍全量保留在 RUN_DIR）。
show_detail() {
    local n="$1" base f
    base="${n%(expect-fail)}"; base="${base%(无判定输出)}"
    for f in "$RUN_DIR/t_${base}.c.log" "$RUN_DIR/tf_${base}.log"; do
        [ -f "$f" ] || continue
        if grep -q "error:" "$f" 2>/dev/null; then
            echo "  ▸ $n — 编译错误 (${f#$PROJ_ROOT/}) :"
            grep -m3 "error:" "$f" | sed 's/^/      /'
            return
        fi
    done
    f="$RUN_DIR/t_${base}.r.log"
    if [ -s "$f" ]; then
        echo "  ▸ $n — 运行输出尾部 (${f#$PROJ_ROOT/}) :"
        tail -3 "$f" | sed 's/^/      /'
    else
        echo "  ▸ $n — 详情见 $RUN_DIR/"
    fi
}
if [ ${#FAILED[@]} -gt 0 ] || [ ${#ABORTED[@]} -gt 0 ]; then
    echo "---- 失败详情 ----"
    for n in "${FAILED[@]}"; do show_detail "$n"; done
    for n in "${ABORTED[@]}"; do
        base="${n%(expect-fail)}"
        echo "  ▸ $n — 编译器崩溃栈尾部 (t_${base}.c.log):"
        tail -5 "$RUN_DIR/t_${base}.c.log" 2>/dev/null | sed 's/^/      /'
    done
fi
[ ${#FAILED[@]} -gt 0 ] && echo "failed: ${FAILED[*]}"
[ ${#ABORTED[@]} -gt 0 ] && echo "abort_compiler: ${ABORTED[*]}"
echo "矩阵日志: $LOG_FILE"
# 显式退出码：0=全绿；1=有用例失败/编译器 abort。（此前脚本以末尾 [ ] 表达式
# 的返回值收尾——全绿时恰好为假 → rc=1，曾造成「全绿却 rc!=0」的误读。）
if [ ${#FAILED[@]} -gt 0 ] || [ ${#ABORTED[@]} -gt 0 ]; then
    exit 1
fi
exit 0