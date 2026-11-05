# 编译器构建指南（zig 0.15.2）

> 产物：`build/stage3/bin/zig`（改过的编译器），用于开发与测试。
> **单一入口 `work/build.sh` 自动适配双环境**：默认按 bootstrap 树（`build/zig2`、`config.h`、
> `CMakeCache.txt`）是否齐备自动选全量/增量，`--full` / `--incremental` 可强制；
> LLVM 前缀自动检测（Ubuntu `/usr/lib/llvm-20` / Arch `/usr/lib/llvm20`）。

## 1. 环境要求（已验证全套就位）

| 依赖 | 版本 | 用途 |
|---|---|---|
| zig | 0.15.2 | 引导编译器（自举链的起点） |
| cmake | ≥ 3.15（实测 3.28.3、4.4.2） | 构建驱动 |
| gcc / g++ | 13.x（Ubuntu 24.04 默认）、14.x 或 16.x（Arch 当前） | 编译 zig2 的 C++ 桥接（zig_llvm.cpp 等） |
| llvm-20-dev | 20.1.x | zig 与 LLVM **major 20 绑定**（`find_package(llvm 20)`） |
| clang-20 + **libclang-20-dev** | 20.1.x | clang 运行时 + 头文件（缺 dev 包会 NOTFOUND） |
| lld-20 + **liblld-20-dev** | 20.1.x | lld 运行时 + 头文件（缺 dev 包会 NOTFOUND） |

### 1.1 安装 LLVM 20（WSL2 Ubuntu 24.04：⚠️ 官方仓库没有 llvm-20，必须 apt.llvm.org）

Ubuntu 24.04 noble 官方仓库只有 llvm-18；**llvm-19/20 需第三方源**：

```bash
# apt.llvm.org 官方脚本（会自动加源并装全套：llvm-20/dev, clang-20, libclang-20-dev,
# lld-20, liblld-20-dev, libllvm20 ...）
wget https://apt.llvm.org/llvm.sh && chmod +x llvm.sh
sudo ./llvm.sh 20
rm llvm.sh
# 验证（隔离目录是 /usr/lib/llvm-20，带横线！Arch 才是 /usr/lib/llvm20）
/usr/lib/llvm-20/bin/llvm-config --version   # 20.1.x

# 其余依赖
sudo apt install cmake gcc g++
```

> Arch Linux 用官方 extra 仓库：`sudo pacman -S llvm20 clang20 lld20`（/usr/lib/llvm20，无横线）。

### 1.2 WSL2 专属注意事项

- **项目必须放 Linux 文件系统**（`~/` 下，如 `~/zig-co`），**不要放 /mnt/c**（9p 性能差 + 锁/权限问题）。
- **内存**：构建峰值约 6–8GB（-j8）。若机器 16GB，建议 `C:\Users\<user>\.wslconfig`：
  ```ini
  [wsl2]
  memory=12GB
  processors=8
  swap=8GB
  ```
  然后 `wsl --shutdown` 重启生效。内存不足时可降 `-j6`/`-j4`。
- **磁盘**：vhdx 动态增长；Debug 构建产物比 Release 翻倍（约 8–16GB），注意剩余空间。
- **网络**：git push 需 SSH 到 GitHub；WSL2 的 NAT 网络一般直通，无需额外配置。

## 2. 构建步骤（⚠️ 必须混合模式：zig2 Release + stage3 Debug）

源码树就是仓库根，下面命令在根目录执行：

```bash
cmake -B build -DCMAKE_PREFIX_PATH=/usr/lib/llvm-20 \
      -DCMAKE_BUILD_TYPE=Release -DZIG_STAGE3_OPTIMIZE=Debug \
      -DZIG_TARGET_TRIPLE=x86_64-linux-gnu.2.39 -DZIG_TARGET_MCPU=x86_64 \
      -DZIG_SHARED_LLVM=on -DZIG_USE_LLVM_CONFIG=on
cmake --build build -j 8
# 产物：build/stage3/bin/zig
```

> 上述手动步骤仅供查参数；**常规一律 `work/build.sh --full`**（它带上 gcc 版本自适应的
> target 选择、缓存清理、ast 预检与自治日志）。

**⚠️ 关键约束**：**不要用纯 Release / ReleaseFast 构建 stage3**——编译器自身
panic 会被优化成 unreachable（SIGSEGV 无输出），`-Dstrip` 再删除调试符号（gdb 无法解析
栈帧），崩溃时不提供可定位的信息。
**必须 `-DZIG_STAGE3_OPTIMIZE=Debug`**（fork 的 CMakeLists 新增开关，自动不 strip），
断言全开 + panic 消息 + 完整调试符号（gdb 可追栈）。

### 选项说明

| 选项 | 作用 | 备注 |
|---|---|---|
| `-DZIG_STAGE3_OPTIMIZE=Debug` | **stage3 Debug（必须）** | fork 新增 cache 变量，解耦 zig2/stage3 优化；设置后自动不 `-Dstrip` |
| `-DCMAKE_BUILD_TYPE=Release` | zig2 Release（快） | zig2 只是 stage3 构建的驱动进程，必须快 |
| `-DZIG_SHARED_LLVM=on` | 动态链接系统 `libLLVM-20.so` | 本地开发推荐：链接快、二进制小、峰值内存低；**只对 llvm-config 发现路径生效** |
| `-DZIG_USE_LLVM_CONFIG=on` | 用 `llvm-config` 发现 LLVM 库（而非 `find_package(llvm)` 的逐组件 `.a`） | 共享库独占的安装（如 Arch 的 LLVM 20 只提供 `libLLVM-20.so`）必须加，否则 configure 报一堆 `LLVM_LLVM*_LIB-NOTFOUND`；`build.sh` 已按是否存在逐组件 `.a` 自动探测 |
| `-DZIG_TARGET_TRIPLE=x86_64-linux-gnu.2.39` | 显式 target（glibc 版本 / C23 符号） | Arch 上必须显式（glibc 2.44/C23）；Ubuntu 上推荐，.2.39 与系统 glibc 2.39 完全匹配；Arch 同时使用自带 csu（无 `.sframe`） |
| `-DZIG_EXTRA_BUILD_ARGS` | 额外 zig build 参数（透传） | **不要**用它传 `-j`（见下）；分号会被 cmake 拆坏 |
| `cmake --build -j N` | cmake/make 层并行度（gcc 编 C/C++） | 与 zig 层分开控制 |

**并行度策略（两个 `-j` 作用不同，勿混）**：

| 路径 | 编译者 | 策略 |
|---|---|---|
| cmake/make bootstrap | **gcc/cc1** 编 11 个 C/C++ 单元（含 229MB `zig1.c` + 249MB `zig2.c`） | **`-j6`**（`cmake --build build -j6`）：不传则完全串行（实测 6 个 2s 任务 = 12.2s vs 2.1s）；不设上限则小内存机器有风险 |
| `zig2 build`（stage3） | **zig 自身** | **不传 `-j`**：zig 自管线程池与内存预算，默认即全部 CPU 核（`build_runner` 帮助原文 “default is to use all CPU cores”）|

### 显式 target 在 Ubuntu 24.04 的说明

`.sframe`（gcc 15+ 的 `crt1.o`）与 C23 符号重定向（glibc 2.44 的 `__isoc23_strtol`）是
**Arch 新工具链带来的两类问题**；前者在当前构建里不再失败：stage3 使用 `.llvm_only`，
stub ELF linker 在编译期被排除，构建链使用 LLD。Ubuntu 24.04（gcc 13 + glibc 2.39）不触发
这两类问题，但**显式 target 依然推荐**：
`x86_64-linux-gnu.2.39` 的 glibc 符号集 = Ubuntu 24.04 系统 glibc（2.39）——完全匹配，
且避免 native 推断的任何意外。

## 2.1 快速迭代循环（单 LLVM 模式，比 cmake 全流程快 2–3 倍）

改 `src/*.zig` / `lib/std/zig/*.zig` 后**不要执行 cmake 全流程**（zig2.c 重生成 + C 编译
= 7–17 分钟），直接用 zig2 增量构建 stage3（`work/build.sh` 默认即采用此路径）：

```bash
work/build.sh              # 自动判定为增量 = build/zig2 build ... -Doptimize=Debug
work/build.sh --full       # 强制 cmake 全量（仅 bootstrap 链变更时需要）
```

**为什么增量路径不直接调用 `cmake --build`**（实测结果）：CMake 从 `COMMAND` 里的
`zig2` 引用推导出**目标级依赖** `stage3 → zig2`，而 `zig2` 依赖全部编译器源文件
（`ZIG_STAGE2_SOURCES`）。于是改任意 `.zig` 都会连带重生成 `zig2.c`（需 zig1.wasm + 系统
`cc1`）→ **7 分钟**。直接调用 `zig2 build` 跳过整条链，只重新编译变化的文件。
**参数不重复声明**：`CMakeLists.txt` configure 期把组装好的参数表写到 `build/stage3.args`，
`build.sh` 读它调用——仍是一处定义。**例外是 stage3 的版本 metadata**：它由 `build.sh` 每次
现算并追加（`--full` 通过 `-DZIG_STAGE3_VERSION_METADATA` 传入，增量通过 `-Dversion-metadata` 传入），
因为写进 `stage3.args` 的值在 configure 期就冻住了，增量路径用它必然陈旧。

**单模式（stage3 只保留 LLVM 后端；其余后端在 `.llvm_only` 下被排除；C 后端仅 bootstrap 使用）**：

| 模式 | stage3 后端 | 输出 prefix | 用途 |
|---|---|---|---|
| `llvm`（唯一） | LLVM（`build.zig` 默认 `enable_llvm=true`，无需显式 flag） | `build/stage3` | **日常唯一主力**：LLVM 用户后端 |

- 根目录 `zig` 符号链接 → `build/stage3/bin/zig`，由 `work/build.sh` 在每次成功构建后重建：git 只能
  忽略这条路径（上游的 ignore 规则占着它，普通 `zig build` 会在那里放产物），所以新 clone 上手前
  没有它；文档、门与手工命令都用 `./zig` 指本仓编译器。
- LLVM 开关的**唯一事实来源是 `build.zig`**：`enable_llvm` 默认 `!only_c`（即开），
  `dev` 默认 `.llvm_only`；两者矛盾（声称 LLVM 后端却不链 LLVM）时 configure 期直接报错退出。
  故 `work/build.sh` 与 `CMakeLists.txt` 均**不再传** `-Denable-llvm`。

**两种开发环境的路径差异（脚本自动探测，切勿手写）**：

| | Arch | Ubuntu 24.04 LTS / WSL2 |
|---|---|---|
| LLVM 前缀 | `/usr/lib/llvm20`（无横线） | `/usr/lib/llvm-20`（**有横线**） |
| gcc | 16 → 显式 target（C23 符号 / 自带 csu） | 13 → native 构建 |
| glibc | 2.44 → 需 zig 自带 csu | 2.39 → 系统 csu 匹配 |

`work/build.sh` 探测 LLVM 前缀并按 gcc 主版本决定 target；**切勿**手抄另一台机器的路径
（配置期会把路径写进 `build/config.h`，错路径在构建时会报 `unable to open prefix directory`）。

**实测闭环时长**：

| 场景 | 时长 |
|---|---|
| 改 Sema.zig（3 万行巨型文件） | **~5 分钟**（重编 + Debug 链接） |
| 改小文件（tokenizer/Ast 等） | ~2–3 分钟 |
| 全 up-to-date | 0.7 秒 |
| 仅提交（编译器源码未变） | 同 up-to-date——版本串是源码指纹，不再随 commit 变 |
| cmake 全流程（对比） | 7–17 分钟 |
| 改用户代码（examples） | 秒级 |

**原理**：zig2 = zig1.wasm 编译当前源码树的产物（等价官方每日构建），其本地缓存
（`work/cache/build/local`）按文件内容哈希缓存；只要源码保持与 zig2 兼容的当前语法
（z tag 直接写 `.z_yield`），zig2 就能编译新源码，无需重建 zig2。

**实测排除**：`-fincremental` flag **更慢**（7m38s vs 5m05s）——zig 的 incremental 是
函数粒度依赖分析，巨型文件上开销大于收益；文件粒度缓存已是最优。

**需要 cmake 全流程（重建 zig2）的场景**：zig1.wasm 快照与源码语法不兼容（官方同步）时。

## 2.2 开发构建 vs 发布构建（最优方案）

| 用途 | `-DCMAKE_BUILD_TYPE` | `-DZIG_STAGE3_OPTIMIZE` | 效果 |
|---|---|---|---|
| **日常开发 ★（混合）** | `Release` | `Debug` | zig2 Release（快）+ stage3 **Debug**（断言全开、panic 消息、调试符号） |
| 官方 CI 同款 | `Debug` | （默认） | 全 Debug，测试用；zig2 -O0 拖慢迭代 |
| 发布/性能 | `Release` | （默认） | stage3 ReleaseFast + strip |

**混合模式原理**：zig2 只是 stage3 构建的驱动进程，必须快（Release）；stage3 是调试对象，
需要 Debug 的断言/栈回溯。官方 CMakeLists 把两者绑在 `CMAKE_BUILD_TYPE` 上，
本项目 fork 新增 `ZIG_STAGE3_OPTIMIZE` cache 变量解耦（见 `CMakeLists.txt`）。设置后自动
不追加 `-Dstrip`。

**Arch Linux 本地构建**：

```bash
# LLVM 20 全家桶（官方 extra 仓库，与 llvm22 共存：/usr/lib/llvm20 隔离目录，Conflicts: None）
sudo pacman -S llvm20 clang20 lld20
# zig 构建接入（显式 target：glibc 2.44 高于 zig 自带的 2.42，并避开 C23 符号）：
cmake -B build -DCMAKE_PREFIX_PATH=/usr/lib/llvm20 \
      -DCMAKE_BUILD_TYPE=Release -DZIG_STAGE3_OPTIMIZE=Debug \
      -DZIG_TARGET_TRIPLE=x86_64-linux-gnu.2.39 -DZIG_TARGET_MCPU=x86_64 \
      -DZIG_SHARED_LLVM=on -DZIG_USE_LLVM_CONFIG=on
cmake --build build -j6
```

**`.sframe` 链接失败（Arch + gcc 15+，现行构建已不再触发）**：不显式指定 target、native
推断选中系统 `crt1.o` 时，gcc 15+ 放入的 `.sframe` 会让旧版 stub ELF linker 报
`unhandled relocation type R_X86_64_PC64`。报错来自 stub ELF linker，不是 LLD：LLD 默认保留
`.sframe`，Release 的 `--gc-sections` 下作为无引用节回收，两种都不报错。现行 stage3 的
`.llvm_only` 在编译期排除 `.elf_linker`，构建链在 LLVM 后端下选 LLD，这条路径不再出现。
完整考据见 `docs/discussions/2026-10-27-sframe-crt-link-failure-attribution.md`。显式
`-DZIG_TARGET_TRIPLE=x86_64-linux-gnu.2.39` 让 zig 使用自带 glibc csu（无 `.sframe`），
同时匹配 glibc 2.39 符号集，避开 C23 符号问题。

**glibc 版本符号集（gcc 16 + glibc 2.44 头文件）**：显式 `x86_64-linux-gnu`（不带 glibc 版本）时
stage3 链接报 `undefined symbol: __isoc23_strtol / __libc_single_threaded`
（来自 zig_llvm.cpp.o，gcc 16 + glibc 2.44 头文件把 strtol 重定向为 C23 符号）。
**根因**：不带版本后缀时 zig 用低版本 glibc 符号集（缺 isoc23）。
**解法**：`-DZIG_TARGET_TRIPLE=x86_64-linux-gnu.2.39`（带版本后缀；.2.39 符号集含
__isoc23_strtol（2.38 引入），运行时要求系统 glibc >= 2.39）。
最小复现：g++ 编译 `#include <stdlib.h>` + strtol 调用的 .o，`zig build-exe .o -lc`
默认 gnu 报 undefined，`-target x86_64-linux-gnu.2.39` 成功。

**为什么 Release+strip 不行**：编译器自身 panic 在 ReleaseFast 下被优化成 unreachable（UB，
直接 SIGSEGV 无输出），`-Dstrip` 再删除调试符号（gdb 无法解析栈帧）——崩溃时不提供可定位
的信息。
CMakeLists.txt 的 `-Dstrip` 只在 Debug/RelWithDebInfo 两种配置下不追加。

## 3. 资源预算（一次实测，20 核 / -j8）

| 项 | 数据 |
|---|---|
| 磁盘：源码树 + build 目录 | 327MB + 约 4–8GB（Release）；Debug 翻倍 |
| 内存峰值 | 约 6–8GB（8 线程）；LLD 链接 zig2 时单进程 2–4GB |
| 全量时间 | zig2（C++ 桥）约 8 分钟；stage3（zig2 build 全量自举）**实测约 12 分钟**；**合计约 20 分钟** |
| 增量时间 | 改 `src/*.zig` / `lib/std/zig/*.zig` 后运行 `work/build.sh`（增量路径），**约 2–5 分钟**（视改动范围） |

## 4. 构建产物

| 产物 | 说明 |
|---|---|
| `build/zig2` | bootstrap 编译器（C++ 桥 + wasm2c 转换的 zig1） |
| `build/stage3/bin/zig` | **最终编译器**（自举：zig2 用 zig 源码全量编译出） |
| `build/zig1.c` / `zig2.c` | wasm2c 中间产物（自动生成，勿改） |

## 5. 常见构建问题

1. **缺 cmake**：pip 用户级安装被 PEP 668 拒绝（externally-managed）；最终系统 apt 安装。
2. **缺 `libclang-20-dev` / `liblld-20-dev`**：运行时包已安装但头文件包缺失，cmake `find_package(clang 20)` / `find_package(lld 20)` 报 NOTFOUND（`CLANG_INCLUDE_DIRS` / `LLD_LIBRARIES`）。
3. **`ZIG_EXTRA_BUILD_ARGS` 传 `-j`**：`"-j;8"` 被 cmake 分号拆成两个参数、`8` 丢失，zig build 报 `unable to parse jobs count ''`；改为不带空格的 `-j8` 解决（build_runner 帮助原文 `-j<N>`）。**不要用它传 `-j`**：stage3 的并行度完全交给 zig（见 §2.1 的策略表），该变量只作透传通道。
4. **LLVM 版本**：0.15.2 绑 major 20；实测 20.1.8 与官方 release 的 20.1.2 同系列、ABI 兼容，无需自编 LLVM。
5. **Ubuntu 24.04 没有 llvm-20 官方包**（只有 llvm-18）——`apt install llvm-20-dev` 直接失败；必须 apt.llvm.org 的 `llvm.sh 20`（见 §1.1）。Ubuntu 隔离目录 `/usr/lib/llvm-20`（带横线）vs Arch `/usr/lib/llvm20`（无横线）——`work/build.sh` 已自动检测。
6. **纯 Release 构建的 stage3**：无调试信息——编译器 panic 时不产生输出，gdb 无法解析符号，无法定位。**混合模式（`-DZIG_STAGE3_OPTIMIZE=Debug`）是唯一正确的开发构建**，见 §2。

## 6. 后台构建（本项目脚本，自治落盘）

```bash
work/build.sh                # 自动判定全量/增量（全量约 7-17m；增量约 2-5m）
work/build.sh --incremental  # 强制增量构建 stage3（~2-5m）
work/log/build-*.log         # 构建日志（只留最新 ZIG_CO_LOG_KEEP 份，默认 1；`build.log` 为其链接；含 mode 行与 BUILD_DONE 标记）
work/log/build.pid           # 后台 PID 句柄
# 观察：tail -20 work/log/build.log；判断完成：grep BUILD_DONE work/log/build.log
```

## 构建/测试循环优化

**现行见 `docs/conventions.md` §2**。

要点速览（单 LLVM 后端模式）：
- `work/build.sh` 单入口（bootstrap 树齐备则增量，否则全量；`--full` / `--incremental` 可强制）
- 编译器陈旧检测：按**内容指纹**（非 mtime）——`build.sh` 构建成功时把编译器全部构建输入的摘要
  （`src/`、`lib/std/`、`lib/compiler/`、`build.zig`、`build.zig.zon`、`CMakeLists.txt`，全部文件类型）
  写入 `build/stage3/.source-stamp`，`run.sh` 运行矩阵前比对，
  不一致即拒绝（`ZIG_CO_ALLOW_STALE=1` 放行）。共用实现见 `work/tools/lib/source-stamp.sh`。
- 测试循环：`zig ast-check`（0.03s）→ `-fno-emit-bin` 编译验证（~3s）→ `build-exe` 运行
- 缓存：全部落项目内，无系统路径，且**按什么使它失效分组**——构建（zig1 → zig2 → stage3）用
  `work/cache/build/{local,global}`，stage3 的消费者共享 `work/cache/global`，矩阵、单测、门、交叉矩阵、
  探针、AST 桥各用自己的一份 local。两个位置变量由 `work/tools/lib/dir.sh` 的 `zig_co_use_cache` 导出
  （`ZIG_LOCAL_CACHE_DIR`/`ZIG_GLOBAL_CACHE_DIR`，每个子命令都读，`zig build` 会转给 build runner）。
  树的完整表、每组预算与裁剪规则见 `conventions.md` §1.1，旋钮全表见 §4.3。
  **构建缓存与测试缓存不同组**：构建缓存的失效点在 **zig2** 变化，矩阵缓存在 **stage3** 变化，
  而 `run.sh` 的版本戳守卫在 stage3 变化时清除自己的组，同组会把增量构建缓存一并删除。
  **一个编译代一个 global**：三者报同一个版本串，manifest 以版本串为键，共享 global 会让一代的条目被另
  一代当成命中。
  禁 `~/.cache/zig`（与系统标准 zig 撞键，且那是 11G 的来源）：`cache-isolation` 门把 HOME/XDG 指到
  草稿目录后断言一次真实编译仍落在 `work/cache`。

## 临时文件规约（见 `docs/conventions.md` §1、§4.2）

- **禁止 /tmp**：临时产物一律落项目内——构建日志与矩阵运行目录在 `work/log/run-<suite>-<stamp>/`
  （transcript 与证据同目录），`TMPDIR` 由 `zig_co_tmpdir` 指到 `work/tmp/transient/`（超 2h 自动删），
  人工/agent 实验进 `work/tmp/scratch/`，工具自己的目录由 `zig_co_scratch_dir`/`zig_co_workdir` 生成。
  `work/tmp` 顶层只允许这五种形状，越界由 `work-tree` 门点名。
