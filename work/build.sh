#!/bin/bash
set -e
cd /home/zfl9/zig-co/work/zig-src

# 清缓存(必须): ZIR 布局/语法层变更后, 旧缓存产物会导致错位解析
# 坑8: ~/.cache/zig(全局 std 缓存) + .zig-cache(项目 build 缓存)
echo "=== [$(date '+%F %T')] clearing caches (ZIR layout safety) ==="
rm -rf ~/.cache/zig .zig-cache

# 开发构建配置(坑13+坑14 + 最优方案 2026-08-14): 混合模式 = zig2 Release + stage3 Debug
#   - CMAKE_BUILD_TYPE=Release → zig2 Release(驱动 stage3 构建, 必须快)
#   - ZIG_STAGE3_OPTIMIZE=Debug → stage3 Debug(fork 的 CMakeLists 新增开关):
#     断言全开 + panic 消息 + 调试符号, 坑12 排查最佳体验
#   - 官方 CI 用全 Debug(x86_64-linux-debug.sh), 但 zig2 -O0 会拖慢迭代
#   - 坑14: 必须显式 target(x86_64-linux-gnu)而非 native——gcc16 的 crt1.o 带
#     .sframe, zig 0.15.2 的 lld20 处理不了(R_X86_64_PC64); 显式 target 用自带
#     glibc csu 绕过; cpu 用 x86_64 基线(稳定, 与 gdb 兼容)
#   - 发布构建: 去掉 ZIG_STAGE3_OPTIMIZE 即可(默认跟随 CMAKE_BUILD_TYPE)
echo "=== [$(date '+%F %T')] cmake configure (Release zig2 + Debug stage3, shared LLVM, -j6) ==="
cmake -B build -DCMAKE_PREFIX_PATH=/usr/lib/llvm20 -DCMAKE_BUILD_TYPE=Release -DZIG_STAGE3_OPTIMIZE=Debug -DZIG_TARGET_TRIPLE=x86_64-linux-gnu -DZIG_TARGET_MCPU=x86_64 -DZIG_SHARED_LLVM=on -DZIG_EXTRA_BUILD_ARGS="-j6"

echo "=== [$(date '+%F %T')] cmake build: zig2 (C++) + stage3 (zig2 build) ==="
# stage3 的 custom command 无 DEPENDS(坑1): 手动删产物强制重建
rm -rf build/stage3/bin
cmake --build build -j 8

echo "=== [$(date '+%F %T')] BUILD_DONE ==="
ls -la build/stage3/bin/zig
build/stage3/bin/zig version
