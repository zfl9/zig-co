#!/bin/bash
set -e
cd /home/zfl9/zig-co/work/zig-src

echo "=== [$(date '+%F %T')] cmake configure (Release, shared LLVM, -j8) ==="
cmake -B build -DCMAKE_BUILD_TYPE=Release -DZIG_SHARED_LLVM=on -DZIG_EXTRA_BUILD_ARGS="-j8"

echo "=== [$(date '+%F %T')] cmake build: zig2 (C++) + stage3 (zig2 build) ==="
cmake --build build -j 8

echo "=== [$(date '+%F %T')] BUILD_DONE ==="
ls -la build/stage3/bin/zig
build/stage3/bin/zig version
