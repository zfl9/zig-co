#!/bin/bash
# 快速测试循环(z 原语开发用):
#   test.sh <file.zig> [--run] [--release]
#   默认: 编译验证(跳过链接, 最快); --run 运行; --release 用 ReleaseFast
#   语法快速检查: test.sh --ast <file.zig>
set -e
Z=/home/zfl9/zig-co/work/zig-src/build/stage3-llvmgen/bin/zig
cd /tmp

AST=0; RUN=0; REL=""
for a in "$@"; do
    case "$a" in
        --ast) AST=1;;
        --run) RUN=1;;
        --release) REL="-O ReleaseFast -fstrip";;
        *.zig) FILE="$a";;
    esac
done
[ -n "$FILE" ] || { echo "usage: test.sh <file.zig> [--ast|--run|--release]"; exit 1; }

if [ "$AST" = 1 ]; then
    echo "== ast-check(语法) =="; time $Z ast-check "$FILE" && echo "SYNTAX OK"
    exit 0
fi

OUT="${FILE%.zig}"
echo "== 编译(${REL:-Debug}) =="
if [ "$RUN" = 1 ]; then
    # 不 rm -rf ~/.cache/zig: 编译器哈希变化自动失效, 保留缓存命中更快(~6s)
    time $Z build-exe "$FILE" $REL -femit-bin="$OUT"
    echo "== 运行 =="; time ./"$OUT"
else
    # 编译验证(不产出/不链接): 快速发现 Sema/AIR/codegen 错误
    time $Z build-exe "$FILE" $REL -fno-emit-bin
    echo "COMPILE OK"
fi
