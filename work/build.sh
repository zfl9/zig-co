#!/bin/bash
set -e
cd /home/zfl9/zig-co/work/zig-src

# 清缓存(必须): ZIR 布局/语法层变更后, 旧缓存产物会导致错位解析
# 坑8: ~/.cache/zig(全局 std 缓存) + .zig-cache(项目 build 缓存)
echo "=== [$(date '+%F %T')] clearing caches (ZIR layout safety) ==="
rm -rf ~/.cache/zig .zig-cache

echo "=== [$(date '+%F %T')] cmake configure (Release, shared LLVM, -j8) ==="
cmake -B build -DCMAKE_BUILD_TYPE=Release -DZIG_SHARED_LLVM=on -DZIG_EXTRA_BUILD_ARGS="-j8"

echo "=== [$(date '+%F %T')] cmake build: zig2 (C++) + stage3 (zig2 build) ==="
# stage3 的 custom command 无 DEPENDS(坑1): 手动删产物强制重建
rm -rf build/stage3/bin
cmake --build build -j 8

echo "=== [$(date '+%F %T')] BUILD_DONE ==="
ls -la build/stage3/bin/zig
build/stage3/bin/zig version
