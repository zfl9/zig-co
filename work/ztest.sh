#!/bin/bash
# ztest.sh —— z 语言测试循环（编译/运行用户测试代码）
#   ztest.sh <file.zig> [--ast|--run|--release]
#     默认:   编译验证(跳过链接, 最快)
#     --ast   语法快速检查 (zig ast-check)
#     --run   完整编译 + 运行
#     --release  ReleaseFast 构建
#
# 路径自适应（WSL2/Arch 双环境通用）: 项目根由脚本位置推导,
# 亦可用环境变量覆盖:
#   ZIG_CO_Z    编译器路径（默认 <项目>/work/zig-src/build/stage3/bin/zig）
#   ZIG_CO_TMP  输出目录（默认 ${TMPDIR:-/tmp/zig-co}）
set -e

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJ_ROOT="$(dirname "$SCRIPT_DIR")"
Z="${ZIG_CO_Z:-$PROJ_ROOT/work/zig-src/build/stage3/bin/zig}"
OUT_DIR="${ZIG_CO_TMP:-${TMPDIR:-/tmp/zig-co}}"
mkdir -p "$OUT_DIR" 2>/dev/null || OUT_DIR=/tmp/zig-co

AST=0; RUN=0; REL=""
for a in "$@"; do
    case "$a" in
        --ast) AST=1;;
        --run) RUN=1;;
        --release) REL="-O ReleaseFast -fstrip";;
        *.zig) FILE="$a";;
    esac
done
[ -n "$FILE" ] || { echo "usage: ztest.sh <file.zig> [--ast|--run|--release]"; exit 1; }

if [ "$AST" = 1 ]; then
    echo "== ast-check(语法) =="; time $Z ast-check "$FILE" && echo "SYNTAX OK"
    exit 0
fi

OUT="$OUT_DIR/$(basename "${FILE%.zig}")"
echo "== 编译(${REL:-Debug}) =="
if [ "$RUN" = 1 ]; then
    # 不 rm -rf ~/.cache/zig: 编译器哈希变化自动失效, 保留缓存命中更快
    time $Z build-exe "$FILE" $REL -femit-bin="$OUT"
    echo "== 运行 =="; time "$OUT"
else
    # 编译验证(不产出/不链接): 快速发现 Sema/AIR/codegen 错误
    time $Z build-exe "$FILE" $REL -fno-emit-bin
    echo "COMPILE OK"
fi
