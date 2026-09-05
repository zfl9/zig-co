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
# 用法: build-fast.sh
#   日志自治: 全程输出留档 work/log/build-fast-<时间戳>.log（latest 符号
#   链接指向最新），退出时自动展示错误摘要；无需手动重定向。后台运行:
#     nohup ./work/build-fast.sh > /dev/null 2>&1 &
#   等待: while kill -0 $(cat work/log/build-fast.pid); do sleep 15; done
#   （或直接轮询 work/log/build-fast-latest.log 尾部看进度）
#   llvm (唯一)  : -Denable-llvm → 输出 build/stage3（LLVM 用户后端）。
#       【瘦身】stage3 = dev=llvm_only：自研后端（x86_64/aarch64/wasm/c/…）
#       经 dev.zig 编译期排除 resident 代码；zigBackend/use_llvm 恒走 LLVM
#       （-fno-llvm 静默忽略）。zig2 保持 full（bootstrap 安全）。
#       日常迭代唯一主力。
#       （原 llvmgen 模式已移除：stage3 功能完全覆盖它，增量更快 ~4m vs ~6m）
#
# 注意：
#   - 不带 -fincremental（实测更慢：7m38s vs 5m05s，函数粒度分析在巨型文件上开销大）
#   - 首次构建请用 cmake 全流程（work/build.sh）
#   - 坑 8/8b：ZIR 布局变更后需清缓存：rm -rf ~/.cache/zig .zig-cache
#   - 需要重建 zig2 的场景：zig1.wasm 快照与源码语法不兼容（官方同步）时
#   - target：坑 14/15（gcc16+/glibc2.44）环境需显式 target；其他环境（gcc13/14）
#     用 native——显式 target 时 zig 只搜 LLVM 目录找系统库（z/zstd/xml2 在
#     /usr/lib/x86_64-linux-gnu 会找不到）
set -e
PROJ_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# 链接临时文件收敛进项目目录：zig/LLD 默认用 TMPDIR(常为 /tmp=tmpfs)，
# stage3 大二进制链接曾参与写满 tmpfs；统一落 work/tmp 并定期清理。
export TMPDIR="$PROJ_ROOT/work/tmp"
mkdir -p "$TMPDIR"
# V82-3d: 链接临时文件 6h 太宽（连续迭代时永远新鲜）→ 改 2h。
find "$TMPDIR" -depth -mindepth 1 -mmin +120 -delete 2>/dev/null || true
# 探针缓存目录（qd/pNN+gpNN 对）——一次性调试产物，只保留最近 2 对。
if [ -d "$TMPDIR/qd" ]; then
    # 保留最近 3 项（探针调试中的缓存/二进制），其余全删——一次性产物。
    find "$TMPDIR/qd" -maxdepth 1 -mindepth 1 -printf '%T@ %p\n' 2>/dev/null | \
        sort -rn | tail -n +4 | awk '{print $2}' | xargs -r rm -rf
fi
cd "$(dirname "$0")/zig-src"

MODE="llvm"
PREFIX=build/stage3
# z-pass 瘦身：stage3 只含 LLVM 后端（dev=llvm_only，自研后端编译期排除；
# -fno-llvm 被静默忽略，见 src/Compilation/Config.zig）。
EXTRA="-Denable-llvm -Ddev=llvm_only"

# ── 日志自治落盘（work/log/ 收纳纪律）：无需调用者手动重定向 ──
# 终端实时输出照旧（tee 双写），同时全文留档；退出时自动展示错误摘要。
# pid 文件供后台轮询: while kill -0 $(cat work/log/build-fast-$MODE.pid); do sleep 15; done
LOG_DIR="$PROJ_ROOT/work/log"; mkdir -p "$LOG_DIR"
LOG_FILE="$LOG_DIR/build-fast-$MODE-$(date +%m%d-%H%M%S).log"
PID_FILE="$LOG_DIR/build-fast-$MODE.pid"
LATEST="$LOG_DIR/build-fast-latest.log"
echo $$ > "$PID_FILE"
ln -sf "$(basename "$LOG_FILE")" "$LATEST"
exec > >(tee "$LOG_FILE") 2>&1
on_exit() {
    local rc=$?
    rm -f "$PID_FILE"
    sleep 0.2   # 等 tee 刷盘
    # 成功判定：以退出码＋BUILD_DONE 为准（日志里的 "error:" 不可靠：
    # z-tmp instrument 行（"error: z-tmp codegen ..."）会误触发失败分支）。
    if [ "$rc" -eq 0 ] && grep -q BUILD_DONE "$LOG_FILE"; then
        echo "==== 构建成功 · 日志: $LOG_FILE ===="
    else
        echo ""
        echo "==== 构建失败/异常 rc=$rc · 错误摘要 ===="
        grep "error:" "$LOG_FILE" 2>/dev/null | grep -v "z-tmp" | head -8 | sed 's/^/  /'
        echo "  完整日志: $LOG_FILE"
    fi
}
trap on_exit EXIT
# 并行度统一 -j6（实测 -j6/-j16 无差异，瓶颈是单文件重分析+链接；
# -j6 对 8-16G 内存机器更友好）

GCC_MAJOR="$(gcc -dumpversion 2>/dev/null | cut -d. -f1)"
if [ -n "$GCC_MAJOR" ] && [ "$GCC_MAJOR" -ge 16 ] 2>/dev/null; then
    TARGET_ARGS="-Dtarget=x86_64-linux-gnu.2.39 -Dcpu=x86_64"
    echo "=== [$(date '+%F %T')] gcc ${GCC_MAJOR}: explicit target (坑14/15) ==="
else
    TARGET_ARGS=""
    echo "=== [$(date '+%F %T')] gcc ${GCC_MAJOR:-?}: native target ==="
fi

# ── 缓存预算：.zig-cache 超阈值则整体重建（防无限膨胀，免维护）──
# ⚠ 不能按快照计数部分删除：o/ 目录名由 manifest 内容哈希派生，z/ 与 o/
# 无可静态映射的对应关系，删任一旧快照都可能留下悬空引用（2026-08-25
# 两次实测：install 阶段 FileNotFound）。整体清空是唯一一致的安全删除单元。
# 成本：全量重建实测 5m48s——阈值默认 4G（约 10 次全量构建体量），
# 日常迭代几乎不触发；应急可用 ZIG_CO_CACHE_KEEP=1 跳过。
# ── ast 前置检查（2026-09-06）：git worktree 脏 .zig 先 ast-check，不过即停，
# 省一次无效 build（增量 ~2-5m）。stage3 二进制缺失（首次构建）则跳过。
# ZIG_CO_NO_AST=1 可显式跳过。注意：ast-check 是纯源码检查（无类型检查），
# 只能拦语法/结构低级错——类型错仍靠 build 本体暴露；且 upstream Zig 的
# ast-check 不接受 --cache-dir 等 codegen flags（源码级诊断直接调 ./zig）。
AST_ZIG="$PROJ_ROOT/work/zig-src/build/stage3/bin/zig"
if [ -x "$AST_ZIG" ] && [ "${ZIG_CO_NO_AST:-}" != "1" ]; then
    mapfile -t DIRTY_ZIG < <(git -C "$PROJ_ROOT" status --porcelain=v1 --untracked-files=all 2>/dev/null | awk '{print $2}' | grep -E '^work/zig-src/(src|lib/std/zig)/.*\.zig$' || true)
    if [ "${#DIRTY_ZIG[@]}" -gt 0 ]; then
        echo "=== ast 前置检查：${#DIRTY_ZIG[@]} 个脏文件 ==="
        for f in "${DIRTY_ZIG[@]}"; do
            "$AST_ZIG" ast-check "$PROJ_ROOT/$f" || { echo "ast-check 失败：$f，停 build" >&2; exit 4; }
        done
        echo "=== ast-check 全过 ==="
    fi
fi
CACHE_DIR=".zig-cache"
CACHE_BUDGET_M="${ZIG_CO_CACHE_BUDGET_M:-4096}"
if [ -d "$CACHE_DIR" ] && [ "${ZIG_CO_CACHE_KEEP:-}" != "1" ]; then
    used=$(du -sm "$CACHE_DIR" 2>/dev/null | cut -f1)
    if [ "${used:-0}" -gt "$CACHE_BUDGET_M" ]; then
        echo "=== 缓存清理：.zig-cache ${used}M > ${CACHE_BUDGET_M}M，清空重建（本次将全量编译 ~6m）==="
        rm -rf "$CACHE_DIR"
    fi
fi

echo "=== [$(date '+%F %T')] zig2 build ${PREFIX} 增量 (mode=${MODE}) ==="
time build/zig2 build --prefix "$PREFIX" --zig-lib-dir lib \
    ${TARGET_ARGS} \
    -Dconfig_h=build/config.h -Dno-langref \
    -j6 -Doptimize=Debug $EXTRA
echo "=== [$(date '+%F %T')] BUILD_DONE ==="
ls -la "$PREFIX/bin/zig"
"$PREFIX/bin/zig" version
