#!/bin/bash
set -e
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJ_ROOT="$(dirname "$SCRIPT_DIR")"

# 日志自治落盘（同 build-fast.sh 约定，见 workflow 文档收纳纪律）
LOG_DIR="$PROJ_ROOT/work/log"; mkdir -p "$LOG_DIR"
LOG_FILE="$LOG_DIR/build-cmake-$(date +%m%d-%H%M%S).log"
echo $$ > "$LOG_DIR/build-cmake.pid"
exec > >(tee "$LOG_FILE") 2>&1
on_exit() {
    local rc=$?
    rm -f "$LOG_DIR/build-cmake.pid"
    sleep 0.2
    # 成功判定：以退出码为准（日志里的 "error:" 不可靠：
    # z-tmp instrument 行会误触发失败分支，见 build-fast.sh 同修）。
    if [ "$rc" -eq 0 ]; then
        echo "==== 日志: $LOG_FILE ===="
    else
        echo "==== 构建失败/异常 rc=$rc · 错误摘要 ===="
        grep "error:" "$LOG_FILE" 2>/dev/null | grep -v "z-tmp" | head -8 | sed 's/^/  /'
        echo "  完整日志: $LOG_FILE"
    fi
}
trap on_exit EXIT

cd "$(dirname "$0")/zig-src"

# LLVM 20 前缀自动检测（Arch: /usr/lib/llvm20；Ubuntu/WSL2: /usr/lib/llvm-20）
if [ -d /usr/lib/llvm-20 ]; then
    LLVM_PREFIX=/usr/lib/llvm-20
elif [ -d /usr/lib/llvm20 ]; then
    LLVM_PREFIX=/usr/lib/llvm20
else
    echo "ERROR: 未找到 LLVM 20（找过 /usr/lib/llvm-20 和 /usr/lib/llvm20）"
    echo "       WSL2 Ubuntu 24.04: 官方仓库没有 llvm-20，需 apt.llvm.org（见 docs/build-guide.md §1.1）"
    exit 1
fi

# 清缓存(必须): ZIR 布局/语法层变更后, 旧缓存产物会导致错位解析
# 坑8: ~/.cache/zig(全局 std 缓存) + .zig-cache(项目 build 缓存)
echo "=== [$(date '+%F %T')] clearing caches (ZIR layout safety) ==="
rm -rf ~/.cache/zig .zig-cache

# 坑14/15: gcc16+/glibc2.44 环境的 crt1.o 带 .sframe(ld.lld 无法处理)且头文件把
#   strtol 重定向为 C23 符号——必须显式 target(x86_64-linux-gnu.2.39)用 zig 自带 glibc csu
# 其他环境(gcc13/14, 如 Ubuntu 24.04): native 更优——ZIG_USE_LLVM_CONFIG=ON,
#   zig 走 llvm-config 动态链接(坑14/15 显式 target 会走 find_library 静态 LLVM,
#   244 个 .a 且缺 -lz 等系统库, 链接报 undefined crc32/compress2)
GCC_MAJOR="$(gcc -dumpversion 2>/dev/null | cut -d. -f1)"
if [ -n "$GCC_MAJOR" ] && [ "$GCC_MAJOR" -ge 16 ] 2>/dev/null; then
    TARGET_ARGS="-DZIG_TARGET_TRIPLE=x86_64-linux-gnu.2.39 -DZIG_TARGET_MCPU=x86_64"
    echo "=== [$(date '+%F %T')] gcc ${GCC_MAJOR}: explicit target (坑14/15) ==="
else
    TARGET_ARGS=""
    echo "=== [$(date '+%F %T')] gcc ${GCC_MAJOR:-?}: native target (llvm-config shared) ==="
fi

# 开发构建配置(坑13+坑14 + 最优方案 2026-08-14): 混合模式 = zig2 Release + stage3 Debug
#   - CMAKE_BUILD_TYPE=Release → zig2 Release(驱动 stage3 构建, 必须快)
#   - ZIG_STAGE3_OPTIMIZE=Debug → stage3 Debug(fork 的 CMakeLists 新增开关):
#     断言全开 + panic 消息 + 调试符号, 坑12 排查最佳体验
#   - 官方 CI 用全 Debug(x86_64-linux-debug.sh), 但 zig2 -O0 会拖慢迭代
#   - 发布构建: 去掉 ZIG_STAGE3_OPTIMIZE 即可(默认跟随 CMAKE_BUILD_TYPE)
echo "=== [$(date '+%F %T')] cmake configure (Release zig2 + Debug stage3, shared LLVM, -j6) ==="
cmake -B build -DCMAKE_PREFIX_PATH=$LLVM_PREFIX -DCMAKE_BUILD_TYPE=Release -DZIG_STAGE3_OPTIMIZE=Debug ${TARGET_ARGS} -DZIG_SHARED_LLVM=on -DZIG_EXTRA_BUILD_ARGS="-j6"

echo "=== [$(date '+%F %T')] cmake build: zig2 (C++) + stage3 (zig2 build) ==="
# stage3 的 custom command 无 DEPENDS(坑1): 手动删产物强制重建
rm -rf build/stage3/bin
cmake --build build -j6

echo "=== [$(date '+%F %T')] BUILD_DONE ==="
ls -la build/stage3/bin/zig
build/stage3/bin/zig version
