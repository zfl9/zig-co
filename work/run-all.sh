#!/bin/bash
# run-all.sh —— z 语言全测试矩阵（编译+运行 tests/*.zig，排除 plain-zig.zig）
# 路径自适应（WSL2/Arch 双环境通用），可用环境变量覆盖:
#   ZIG_CO_Z    编译器路径（默认 <项目>/work/zig-src/build/stage3-llvmgen/bin/zig）
#   ZIG_CO_TMP  输出目录（默认 ${TMPDIR:-/tmp}）
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJ_ROOT="$(dirname "$SCRIPT_DIR")"
Z="${ZIG_CO_Z:-$PROJ_ROOT/work/zig-src/build/stage3-llvmgen/bin/zig}"
OUT_DIR="${ZIG_CO_TMP:-${TMPDIR:-/tmp}}"

pass=0; fail=0; failed=""
for f in "$PROJ_ROOT"/tests/*.zig; do
    name=$(basename "$f" .zig)
    [ "$name" = "plain-zig" ] && continue
    if $Z build-exe "$f" -femit-bin="$OUT_DIR/t_$name" >"$OUT_DIR/tc.log" 2>&1 && "$OUT_DIR/t_$name" >"$OUT_DIR/tr.log" 2>&1; then
        pass=$((pass+1))
    else
        fail=$((fail+1)); failed="$failed $name"
        echo "FAIL $name: $(tail -1 "$OUT_DIR/tc.log" 2>/dev/null || tail -1 "$OUT_DIR/tr.log")"
    fi
done
# 期望编译失败组: tests-fail/*.zig —— 编译成功 = FAIL
for f in "$PROJ_ROOT"/tests-fail/*.zig; do
    [ -e "$f" ] || continue
    name=$(basename "$f" .zig)
    if $Z build-exe "$f" -fno-emit-bin >"$OUT_DIR/tcf.log" 2>&1; then
        fail=$((fail+1)); failed="$failed $name(expect-fail)"
        echo "FAIL(expect-fail) $name: compiled but should not"
    else
        pass=$((pass+1))
    fi
done
echo "== pass=$pass fail=$fail =="
[ -n "$failed" ] && echo "failed:$failed"
