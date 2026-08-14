#!/bin/bash
set -e
cd /home/zfl9/zig-co/work/zig-src

# 清缓存(必须): ZIR 布局/语法层变更后, 旧缓存产物会导致错位解析
# 坑8: ~/.cache/zig(全局 std 缓存) + .zig-cache(项目 build 缓存)
echo "=== [$(date '+%F %T')] clearing caches (ZIR layout safety) ==="
rm -rf ~/.cache/zig .zig-cache

# 开发构建配置(坑13): RelWithDebInfo → zig2 Release + stage3 ReleaseSafe + 不 strip
#   - ReleaseFast + strip 的编译器崩溃时: panic 变 UB(无输出) + 无符号(gdb 全 ???)
#   - ZIG_RELEASE_SAFE=on → stage3 ReleaseSafe: 断言全开, panic 打印消息
#   - RelWithDebInfo → CMakeLists 947 行不追加 -Dstrip: 调试符号保留, gdb 可回溯
#   - zig2 保持 Release(-O2): 它是 stage3 构建的驱动, Debug(-O0) 会让迭代慢 10x+
echo "=== [$(date '+%F %T')] cmake configure (RelWithDebInfo, ReleaseSafe, shared LLVM, -j8) ==="
cmake -B build -DCMAKE_BUILD_TYPE=RelWithDebInfo -DZIG_RELEASE_SAFE=on -DZIG_SHARED_LLVM=on -DZIG_EXTRA_BUILD_ARGS="-j8"

echo "=== [$(date '+%F %T')] cmake build: zig2 (C++) + stage3 (zig2 build) ==="
# stage3 的 custom command 无 DEPENDS(坑1): 手动删产物强制重建
rm -rf build/stage3/bin
cmake --build build -j 8

echo "=== [$(date '+%F %T')] BUILD_DONE ==="
ls -la build/stage3/bin/zig
build/stage3/bin/zig version
