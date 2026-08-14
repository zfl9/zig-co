# 编译器构建指南（zig 0.15.2）

> 日期：2026-08-13，本机（WSL2 / Ubuntu 24.04）实测验证。
> 产物：`work/zig-src/build/stage3/bin/zig`（改过的编译器），用于开发与测试。

## 1. 环境要求（已验证全套就位）

| 依赖 | 版本 | 用途 |
|---|---|---|
| zig | 0.15.2 | 引导编译器（自举链的起点） |
| cmake | ≥ 3.15（实测 3.28.3） | 构建驱动 |
| gcc / g++ | 14.x | 编译 zig2 的 C++ 桥接（zig_llvm.cpp 等） |
| llvm-20-dev | 20.1.8 | zig 与 LLVM **major 20 绑定**（`find_package(llvm 20)`） |
| clang-20 + **libclang-20-dev** | 20.1.8 | clang 运行时 + 头文件（缺 dev 包会 NOTFOUND） |
| lld-20 + **liblld-20-dev** | 20.1.8 | lld 运行时 + 头文件（缺 dev 包会 NOTFOUND） |

安装（需 sudo）：

```bash
sudo apt install cmake llvm-20-dev clang-20 libclang-20-dev lld-20 liblld-20-dev
```

## 2. 构建步骤

```bash
cd work/zig-src
cmake -B build -DCMAKE_BUILD_TYPE=Release -DZIG_SHARED_LLVM=on -DZIG_EXTRA_BUILD_ARGS="-j8"
cmake --build build -j 8
# 产物：build/stage3/bin/zig
```

### 选项说明

| 选项 | 作用 | 备注 |
|---|---|---|
| `-DZIG_SHARED_LLVM=on` | 动态链接系统 `libLLVM-20.so` | 本地开发推荐：链接快、二进制小、峰值内存低。静态链接是官方 release 的打包选择，开发不需要 |
| `-DZIG_EXTRA_BUILD_ARGS="-j8"` | zig build 层并行度 | **必须粘连写 `-j8`**（zig build runner 只认 `-j<N>`；cmake 传 `"-j;8"` 会被分号拆坏，报 `unable to parse jobs count ''`） |
| `cmake --build -j 8` | cmake 层并行度（编译 zig2 的 C/C++） | 与 zig 层分开控制，两层都限 8 |
| `-DCMAKE_BUILD_TYPE=Release` | zig2 为 Release；stage3 默认 ReleaseFast | 调试编译器可加 `-DZIG_RELEASE_SAFE=on`（ReleaseSafe 带断言，编译时间相近） |

## 2.6 快速迭代循环（2026-08-14 实测，比 cmake 全流程快 2–3 倍）

改 `src/*.zig` / `lib/std/zig/*.zig` 后**不要跑 cmake 全流程**（zig2.c 重生成 + C 编译
= 7–17 分钟），直接用 zig2 增量构建 stage3（work/build-fast.sh）：

```bash
work/build-fast.sh   # = build/zig2 build ... -Doptimize=Debug
```

**实测闭环时长**：

| 场景 | 时长 |
|---|---|
| 改 Sema.zig（3 万行巨型文件） | **~5 分钟**（重编 + Debug 链接） |
| 改小文件（tokenizer/Ast 等） | ~2–3 分钟 |
| 全 up-to-date | 0.7 秒 |
| cmake 全流程（对比） | 7–17 分钟 |
| 改用户代码（examples） | 秒级 |

**原理**：zig2 = zig1.wasm 编译当前源码树的产物（等价官方每日构建），其 .zig-cache
按文件内容哈希缓存；只要源码保持旧语法（坑 4 的 `.@"z_yield"` 转义），zig2 就能编译
新源码，无需重建 zig2。

**实测排除**：`-fincremental` flag **更慢**（7m38s vs 5m05s）——zig 的 incremental 是
函数粒度依赖分析，巨型文件上开销大于收益；文件粒度缓存已是最优。

**需要 cmake 全流程（重建 zig2）的场景**：zig1.wasm 快照与源码语法不兼容（官方同步）时。

## 2.5 开发构建 vs 发布构建（坑 13 教训 + 最优方案，2026-08-14 定案）

| 用途 | `-DCMAKE_BUILD_TYPE` | `-DZIG_STAGE3_OPTIMIZE` | 效果 |
|---|---|---|---|
| **日常开发 ★（混合）** | `Release` | `Debug` | zig2 Release（快）+ stage3 **Debug**（断言全开、panic 消息、调试符号） |
| 官方 CI 同款 | `Debug` | （默认） | 全 Debug，测试用；zig2 -O0 拖慢迭代 |
| 发布/性能 | `Release` | （默认） | stage3 ReleaseFast + strip |

**混合模式原理**：zig2 只是 stage3 构建的驱动进程，必须快（Release）；stage3 是调试对象，
需要 Debug 的断言/栈回溯。官方 CMakeLists 把两者绑在 `CMAKE_BUILD_TYPE` 上，
本项目 fork 新增 `ZIG_STAGE3_OPTIMIZE` cache 变量解耦（CMakeLists.txt，约 924 行）。
设置后自动不追加 `-Dstrip`。

**Arch Linux 本地构建（2026-08-14 实测打通）**：

```bash
# LLVM 20 全家桶（官方 extra 仓库，与 llvm22 共存：/usr/lib/llvm20 隔离目录，Conflicts: None）
sudo pacman -S llvm20 clang20 lld20
# zig 构建接入（坑 14：必须显式 target，否则 gcc 16 的 .sframe 链接失败）：
cmake -B build -DCMAKE_PREFIX_PATH=/usr/lib/llvm20 \
      -DCMAKE_BUILD_TYPE=Release -DZIG_STAGE3_OPTIMIZE=Debug \
      -DZIG_TARGET_TRIPLE=x86_64-linux-gnu -DZIG_TARGET_MCPU=x86_64 \
      -DZIG_SHARED_LLVM=on -DZIG_EXTRA_BUILD_ARGS="-j6"
```

**坑 14（Arch + gcc 16 专属）**：`-DZIG_TARGET_TRIPLE=native`（默认）时 stage3 链接报
`unhandled relocation type R_X86_64_PC64`（crt1.o 的 .sframe section）——gcc 15+
的 crt1.o 带 .sframe，zig 0.15.2 的 lld 20 处理不了。显式
`-DZIG_TARGET_TRIPLE=x86_64-linux-gnu` 后 zig 用自带 glibc csu（无 .sframe）绕过。

**坑 15（2026-08-14，glibc 版本符号集）**：显式 `x86_64-linux-gnu`（不带 glibc 版本）时
stage3 链接报 `undefined symbol: __isoc23_strtol / __libc_single_threaded`
（来自 zig_llvm.cpp.o，gcc 16 + glibc 2.44 头文件把 strtol 重定向为 C23 符号）。
**根因**：不带版本后缀时 zig 用低版本 glibc 符号集（缺 isoc23）。
**解法**：`-DZIG_TARGET_TRIPLE=x86_64-linux-gnu.2.39`（带版本后缀；.2.39 符号集含
__isoc23_strtol（2.38 引入），运行时要求系统 glibc >= 2.39）。
最小复现：g++ 编译 `#include <stdlib.h>` + strtol 调用的 .o，`zig build-exe .o -lc`
默认 gnu 报 undefined，`-target x86_64-linux-gnu.2.39` 成功。

**为什么 Release+strip 是坑（坑 13）**：编译器自身 panic 在 ReleaseFast 下被优化成 unreachable（UB，
直接 SIGSEGV 无输出），`-Dstrip` 再删掉调试符号（gdb 全 ???）——崩溃时零信息，排查全靠猜。
CMakeLists.txt 的 `-Dstrip` 只在 Debug/RelWithDebInfo 两种配置下不追加。

## 3. 资源预算（实测，20 核 / -j8）

| 项 | 数据 |
|---|---|
| 磁盘：源码树 + build 目录 | 327MB + 约 4–8GB（Release）；Debug 翻倍 |
| 内存峰值 | 约 6–8GB（8 线程）；LLD 链接 zig2 时单进程 2–4GB |
| 全量时间 | zig2（C++ 桥）约 8 分钟；stage3（zig2 build 全量自举）**实测 12 分钟**（21:27:45→21:39:36）；**合计约 20 分钟** |
| 增量时间 | 改 `src/*.zig` / `lib/std/zig/*.zig` 后重跑 `cmake --build build -j 8`，**约 1–3 分钟** |

## 4. 构建产物

| 产物 | 说明 |
|---|---|
| `build/zig2` | bootstrap 编译器（C++ 桥 + wasm2c 转换的 zig1） |
| `build/stage3/bin/zig` | **最终编译器**（自举：zig2 用 zig 源码全量编译出） |
| `build/zig1.c` / `zig2.c` | wasm2c 中间产物（自动生成，勿改） |

## 5. 踩坑记录（2026-08-13）

1. **缺 cmake**：pip 用户级安装被 PEP 668 拒绝（externally-managed）；最终系统 apt 安装。
2. **缺 `libclang-20-dev` / `liblld-20-dev`**：运行时包在但头文件包缺，cmake `find_package(clang 20)` / `find_package(lld 20)` 报 NOTFOUND（`CLANG_INCLUDE_DIRS` / `LLD_LIBRARIES`）。
3. **`ZIG_EXTRA_BUILD_ARGS` 传 `-j`**：`"-j;8"` 被 cmake 分号拆成两个参数、`8` 丢失，zig build 报 `unable to parse jobs count ''`；改粘连 `-j8` 解决（build_runner 帮助原文 `-j<N>`）。
4. **LLVM 版本**：0.15.2 绑 major 20；本机 20.1.8 与官方 release 的 20.1.2 同系列、ABI 兼容，无需自编 LLVM。

## 6. 后台构建（本项目脚本）

```bash
work/build.sh     # 完整构建脚本（configure + build + 验证）
work/build.log    # 日志（完成标记 BUILD_DONE）
work/build.pid    # 后台 PID
# 观察：tail -5 work/build.log；判断完成：grep BUILD_DONE work/build.log
```
