#!/bin/bash
# 快速迭代循环（2026-08-14 实测）：
#   改 src/*.zig 或 lib/std/zig/*.zig 后，用 zig2 直接增量构建 stage3（不走 cmake/wasm2c 链）
#   实测：改 Sema.zig（3 万行巨型文件）≈ 5 分钟；改小文件 ≈ 2-3 分钟；全 up-to-date ≈ 0.7 秒
#   对比：cmake 全流程（zig2.c 重生成 + C 编译）≈ 7-17 分钟
#
# 原理：zig2 = zig1.wasm 编译"当前源码树"的产物（等价官方每日构建），
#       它的 .zig-cache 按文件内容哈希缓存，改一个文件只重编该文件 + 链接。
#       只要源码保持旧语法（坑 4 的 .@"z_yield" 转义），zig2 就能编译新源码，
#       无需重建 zig2 本身。
#
# 注意：
#   - 不带 -fincremental（实测更慢：7m38s vs 5m05s，函数粒度分析在巨型文件上开销大）
#   - 首次构建请用 cmake 全流程（work/build.sh）
#   - 坑 8/8b：ZIR 布局变更后需清缓存：rm -rf ~/.cache/zig .zig-cache
#   - 需要重建 zig2 的场景：zig1.wasm 快照与源码语法不兼容（官方同步）时
set -e
cd "$(dirname "$0")/zig-src"

echo "=== [$(date '+%F %T')] zig2 build stage3 增量 ==="
time build/zig2 build --prefix build/stage3 --zig-lib-dir lib \
    -Dversion-string=0.15.2 -Dtarget=x86_64-linux-gnu.2.39 -Dcpu=x86_64 \
    -Denable-llvm -Dconfig_h=build/config.h -Dno-langref \
    -j6 -Doptimize=Debug
echo "=== [$(date '+%F %T')] BUILD_DONE ==="
ls -la build/stage3/bin/zig
build/stage3/bin/zig version
