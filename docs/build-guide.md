# 编译器构建指南（zig 0.15.2）

> 产物：`build/stage3/bin/zig`。日常构建运行 `./work/build.sh`。
> 本档只记录环境与构建配置。

## 1. 环境要求

| 依赖 | 版本 | 用途 |
|---|---|---|
| cmake | ≥ 3.15（实测 3.28.3、4.4.2） | 构建驱动 |
| gcc / g++ | 13.x、14.x、16.x | 编译 wasm2c 生成的 C、`zig2.c` 与 `zig_llvm.cpp` 等 C++ 桥接 |
| llvm-20-dev | 20.1.x | zig 与 LLVM major 20 绑定 |
| clang-20 + libclang-20-dev | 20.1.x | clang 运行时与头文件 |
| lld-20 + liblld-20-dev | 20.1.x | lld 运行时与头文件 |

构建不依赖系统 `zig`：自举链从仓库内的 `stage1/zig1.wasm` 开始，由主机 C/C++ 工具链完成编译。

Ubuntu 24.04 官方仓库只有 llvm-18，llvm-20 需 apt.llvm.org：

```bash
# 安装构建依赖
sudo apt install cmake make gcc g++

# 安装 LLVM 20
wget https://apt.llvm.org/llvm.sh
chmod +x llvm.sh
sudo ./llvm.sh 20
rm llvm.sh
/usr/lib/llvm-20/bin/llvm-config --version
```

Arch 使用 extra 仓库：`sudo pacman -S gcc cmake make llvm20 clang20 lld20`。

LLVM 前缀不同：Ubuntu 是 `/usr/lib/llvm-20`，Arch 是 `/usr/lib/llvm20`。

## 2. 构建选项与机制

环境就绪后在仓库根目录运行 `./work/build.sh` 即可；以下内容说明构建选项、自举机制与平台差异，按需查阅。

### 构建选项

| 选项 | 作用 |
|---|---|
| `-DZIG_STAGE3_OPTIMIZE=ReleaseSafe` | stage3 优化档；与 zig2 的 `CMAKE_BUILD_TYPE=Release` 解耦，设置后不追加 `-Dstrip` |
| `-DZIG_STAGE3_DEV_DIAGNOSTICS=on` | 为 stage3 打开 `-Dlog`（`--debug-log` scope 过滤）与 `-Ddebug-extensions`（崩溃报告与调试命令）；两者默认只跟 Debug 模式走 |
| `-DCMAKE_BUILD_TYPE=Release` | zig2 的优化档（驱动进程，保持构建快） |
| `-DZIG_SHARED_LLVM=on` | 动态链接系统 `libLLVM-20.so`，只对 llvm-config 发现路径生效 |
| `-DZIG_USE_LLVM_CONFIG=on` | 用 `llvm-config` 发现 LLVM；共享库安装必须开启 |
| `-DZIG_TARGET_TRIPLE=x86_64-linux-gnu.2.39` | 显式 glibc 符号集与 csu；gcc 16+ 主机必选 |
| `-DZIG_TARGET_MCPU=x86_64` | 显式 CPU 目标 |
| `-DZIG_EXTRA_BUILD_ARGS` | 透传额外 zig build 参数；不要用它传 `-j`（分号会被 cmake 拆坏） |

stage3 固定用 **ReleaseSafe**：保留安全检查、panic 文本、调试符号与 file:line 栈，同时比 Debug
快一个数量级。zig2 只是构建驱动，保持 Release。`src/main.zig` 的 `log_level` 与分配器选择也把
ReleaseSafe 划入开发档；这些开关只影响编译器进程，不改变被编译程序的语义。

并行度：cmake/make 层控制 C/C++ 编译并发（如 `-j6`）；传给 zig2 的构建不传 `-j`，由 zig 自管线程池。

### 增量与 bootstrap 机制

源码树使用两级自举：`stage1/zig1.wasm` 经 wasm2c 转成 C 并编译为 `zig1`，由 `zig1` 生成 `zig2.c`，再与 C++ 桥接一起编译链接为 `build/zig2`；最后用 `zig2` 编译当前源码得到 `build/stage3/bin/zig`。
`work/build.sh` 默认用 `zig2 build` 直接构建 stage3（跳过 CMake 对 zig2.c 的依赖重生成）；只有
bootstrap 链变化时才需要 `--full` 走完整 CMake。构建成功后根目录 `zig` 符号链接指向
`build/stage3/bin/zig`。

### Arch / glibc 特有问题

- Arch（gcc 16 + glibc 2.44）需显式 `-DZIG_TARGET_TRIPLE=x86_64-linux-gnu.2.39`：zig 使用自带
  csu（无 `.sframe`），并采用含 `__isoc23_strtol` 的较新 glibc 符号集，避免 C23 符号未定义；
  构建链在 LLVM 后端下使用 LLD，不经过 stub ELF linker。
- LLVM major 必须为 20；20.1.8 与官方 20.1.2 同系列 ABI 兼容，无需自编 LLVM。
- 只有运行时包、缺少 `libclang-20-dev`／`liblld-20-dev` 时，CMake 会报 `CLANG_INCLUDE_DIRS` 或
  `LLD_LIBRARIES` 的 NOTFOUND。

### 开发与发布档位

| 用途 | `CMAKE_BUILD_TYPE` | `ZIG_STAGE3_OPTIMIZE` | 说明 |
|---|---|---|---|
| 日常开发（默认） | `Release` | `ReleaseSafe` | 构建快；stage3 保留检查与符号 |
| 追编译器缺陷 | `Release` | `Debug` | 可逐行单步；产物体积与编译时间更大 |
| 发布/性能 | `Release` | `ReleaseFast` | strip 且关闭安全检查；崩溃定位能力下降 |

## 3. 资源预算

> 2026-12-14 本机测量值，20 核 / `-j8`。

| 项 | 数值 |
|---|---|
| 源码树 + build 目录 | 327MB + 约 4–8GB（ReleaseSafe） |
| 内存峰值 | 约 6–8GB（8 线程）；LLD 链接 zig2 单进程 2–4GB |
| 全量构建 | `build.sh --full` 约 13 分 18 秒（其中 stage3 自举约 9 分钟） |
| 增量构建 | 改 TagSets 一行注释后约 9 分 15 秒；无改动缓存命中约 17 秒 |

## 4. 构建产物

| 产物 | 说明 |
|---|---|
| `build/zig1.c` / `zig2.c` | wasm2c 中间产物，自动生成，勿手改 |
| `build/zig2` | bootstrap 编译器（C++ 桥 + wasm2c 转换的 zig1） |
| `build/stage3/bin/zig` | 最终编译器（zig2 编译当前源码得到） |
| `zig` | 指向 `build/stage3/bin/zig` 的符号链接 |

## 5. 版本策略

**核心目标**：跟随上游 zig 版本，保持与现有 zig 代码库及项目兼容；本 fork 以最小侵入方式增加 z 语言扩展。

**版本格式**采用 semver build metadata（`+` 之后不参与优先级比较）：

```
release：0.15.2+co
  zig2（bootstrap）：0.15.2+co.<commit_hash>
  stage3（测试对象）：0.15.2+co.<source_fingerprint>
```

- **patch 跟随上游**：不修改上游版本号，使程序检查 `patch == 2`、`zig_version.order(上游) == .eq` 等继续通过。
- **`+co` 标识 fork**：官方 dev 使用 `-dev.N+hash`（pre-release，排序低于上游，可能被版本检查拒绝）；本仓使用 `+co.<metadata>`（build metadata，与上游排序相等），避免 pre-release 语义差异。
- **metadata 随产物内容变化**：`+` 后内容参与缓存键，跟随该二进制自身的内容，使缓存键与该二进制一致。zig2 只在 `--full` 时改变，使用 commit hash；stage3 在每次编辑编译器源码后改变，使用源码指纹（`build.zig` 的 `sourceFingerprint`，与陈旧检查共用同一实现）。
- **缓存隔离**：cache manifest 以版本串为键，`+co` 后缀区分上游版本与本仓版本，避免复用错误缓存条目。缓存分组与清理规则见 `docs/workspace.md` §2。

**实施位置**：stage3 的版本串与指纹在 `build.zig` 一处拼接与计算；`zig2` 的版本与 commit hash 由 `CMakeLists.txt` 的 `ZIG_VERSION_*` 块在 configure 时确定。`build.zig` 的 `version-string`／`version-metadata` 选项与 `CMakeLists.txt` 的 `ZIG_VERSION` cache 变量提供覆盖入口。`work/build.sh` 不硬编码版本串；其他位置不重新实现指纹（脚本只查询 `zig build -Dprint-source-stamp`），以免出现第二个构造点。
