# Zig 安装树、交叉编译与静态发布构建

> **性质**：知识库条目（调研记录，不作判据）。内容只描述 Zig 0.15.2 的安装树形状、
> `lib/zig` 查找、交叉编译的材料来源，以及自包含（静态链接 LLVM）发布构建的可行路径与约束。
> 语言语义见 `docs/z-spec.md`，日常构建见 `docs/build-guide.md`，本文不重复其中的规程。
>
> **基线**：上游 0.15.2 的安装与链接行为。本 fork 的差异集中在 z 原语，不改 `lib/zig` 查找、
> libc 选择与 LLVM/LLD 链接逻辑，因此本文结论对两者同样成立。旧路径 `work/zig-src/**` 与
> 当前树根的对应关系见 `docs/README.md` 的换算表。
>
> **读数**：2026-10-28 采集，2026-11-05 按当前树复核。路径、尺寸、包版本随工具链漂移，
> 复现时以命令输出与符号名为准，数字只作量级参考。

## 1 结论

1. **`zig` 不是单文件编译器。** 安装前缀由可执行文件与一份约 215 MiB 的 `lib/zig` 组成；
   ELF 内不含 std 与 libc 源码。
2. **布局有两种，运行时都认。** 官方 release 是 flat 布局（`lib_dir = <prefix>/lib`）；
   `zig build` 的安装（前缀由 `--prefix` 指定）是非 flat 布局（`<prefix>/lib/zig`），两者
   同时存在时 `lib/zig` 优先。
3. **查找逻辑在 `src/introspect.zig`。** `findZigLibDirFromSelfExe` 从可执行文件所在目录
   逐级向上探测 `<base>/lib/zig/std/std.zig` 与 `<base>/lib/std/std.zig`；
   `ZIG_LIB_DIR` 或 `--zig-lib-dir` 可覆盖。
4. **交叉编译的材料全部来自 `lib/zig`。** std 是源码、compiler_rt 按目标现场编译、musl 从
   源码编译、glibc 用自带头文件加 abilists 生成链接期 stub；宿主的 `/usr/include` 不参与。
5. **静态发布只改变编译器自身的依赖面。** `bin/zig` 不再需要系统的 `libLLVM.so` /
   `libclang-cpp.so` / `liblld*.so`，但“运行时需要 `lib/zig`”这条不变；发布物仍是
   `bin/zig` 加 `lib/zig`。
6. **静态前缀的可靠来源是 `zig-bootstrap` 的源码构建。** `ziglang.org/deps/` 是按版本命名的
   构建缓存，不是稳定接口：`ci/x86_64-linux-release.sh` 中 0.15.2 使用的
   `0.15.0-dev.233+7c85dc460` 前缀在 2026-11-05 实测返回 404。
7. **发行版自带的 LLVM 静态库要现场探测，且不等于可发布前缀。** 组件 `.a` 齐全不代表能产出
   可移植发布物，见 §7。

## 2 两种安装布局

### 2.1 官方 release（flat）

从 ziglang.org/download 取得的 tar.xz 解压后不是单文件：

```text
/opt/zig-x86_64-linux-0.15.2/
├── zig                    # 约 165 MiB，statically linked、stripped
├── doc/
└── lib/                   # 约 215 MiB
    ├── std/               # Zig 标准库源码
    ├── compiler_rt/       # compiler-rt 源码
    ├── include/           # Zig 自带的通用 C 头文件
    ├── libc/              # glibc / musl / mingw / wasi 等
    ├── libcxx/ libcxxabi/ libunwind/ libtsan/
    └── ...
```

`lib_dir = <prefix>/lib`，即 flat 布局：`lib/` 直接位于前缀之下。

### 2.2 `zig build --prefix build/stage3` 的安装（非 flat）

```text
<repo>/zig -> build/stage3/bin/zig        # 源树根部符号链接，由 work/build.sh 重建
build/stage3/
├── bin/zig                               # 约 70 MiB，动态链接系统 LLVM，含调试信息
└── lib/zig/                              # 约 215 MiB
    ├── std/ compiler_rt/ include/ libc/ ...
```

`lib_dir = <prefix>/lib/zig`。差异来自 `build.zig` 的 `flat` 选项（默认 false）：

```zig
.install_dir  = if (flat) .prefix else .lib,
.install_subdir = if (flat) "lib" else "zig",
```

源树根的 `lib/` 就是这份安装的来源（上游树布局），因此仓库内任何位置执行该 ELF 都能沿
祖先目录找到它，见 §3.3。

### 2.3 ELF 大小差异的来源

本地 stage3 约 70 MiB、官方约 165 MiB，差别在链接方式而不在功能：

```text
本地：动态链接系统 LLVM / clang-cpp，LLD 视安装形态而定
官方：静态链接 LLVM / Clang / LLD，并 strip
```

复核环境的 `ldd` 首层依赖（其余是 LLVM 自身的传递依赖，如 `libffi`、`libedit`、`libxml2`、
`libicu*`）：

```text
libclang-cpp.so.20.1 => /usr/lib/llvm-20/lib/libclang-cpp.so.20.1
libLLVM.so.20.1      => /usr/lib/llvm-20/lib/libLLVM.so.20.1
libz.so.1            => /lib/x86_64-linux-gnu/libz.so.1
libzstd.so.1         => /lib/x86_64-linux-gnu/libzstd.so.1
libstdc++.so.6, libc.so.6
```

注意 LLD 不在列表里：该安装只提供 `liblld*.a`，`cmake/Findlld.cmake` 在找不到整库 `.so`
时改用组件静态列表。也就是说，编译器依赖面由**安装实际提供的形态**决定，不由单一开关决定
（见 §7.3）。

## 3 `lib/zig` 的查找

### 3.1 算法

`src/introspect.zig`：

- `testZigInstallPrefix(base_dir)` 依次尝试两个相对路径：
  1. `lib/zig/std/std.zig`（非 flat 布局）
  2. `lib/std/std.zig`（flat 布局）

  先命中者胜，因此两种布局并存时取 `lib/zig`。
- `findZigLibDirFromSelfExe(allocator, cwd_path, self_exe_path)`：
  - 以 self-exe 路径为起点；
  - 每轮取 `dirname` 作为 `base_dir`，调用 `testZigInstallPrefix`；
  - 命中后把 `<base>/<sub_path>` 交给 `resolvePath`，返回目录句柄与路径；
  - 走到根仍未命中则返回 `error.FileNotFound`。
- Linux 上 self-exe 来自 `/proc/self/exe`，解析的是真实可执行文件路径。

`resolvePath` 把结果转成 cwd 相对路径；只有不在 cwd 之下时才返回绝对路径。这解释了 §3.3 中
`zig_exe` 是绝对路径而 `lib_dir` 是相对路径的现象。

### 3.2 覆盖方式

- 环境变量 `ZIG_LIB_DIR`：`src/main.zig` 在三处读取——`buildOutputType`（`build-exe`、`build-lib`、
  `build-obj`、`test`、`run`、`cc`/`c++` 共用这条路径）、`cmdBuild`（`zig build`）、`jitCmd`
  （`zig rc`/`libc`/`std`/`objcopy` 等用 lib 内源码即时编译的子命令）。命中时直接使用，
  不再执行 §3.1 的查找（相对路径按 cwd 解释）。
- 命令行 `--zig-lib-dir`：`src/main.zig` 在编译与 build 两套参数解析里都接受；
  `ci/x86_64-linux-release.sh` 用它指向源码树的 `lib/`。
- **`zig build` 一轮只解析一次，再把结果显式下发。** `cmdBuild` 自己完成查找（或取覆盖值），
  把它作为定位参数传给 build runner 子进程（`lib/compiler/build_runner.zig` 读作
  `zig_lib_directory`）；构建图里每个 `Compile` 步骤再把
  `--zig-lib-dir <graph.zig_lib_directory>` 加进子编译器的命令行
  （`lib/std/Build/Step/Compile.zig`）。因此在 `zig build` 内部，父进程找到哪份 `lib`，
  全部子编译步骤就用哪份，不会各自重查。
- 反过来，`zig cc` / `zig build-exe` 每启动一个进程就各自执行 §3.1；跨进程不隐式继承，
  只有环境变量与命令行显式值能传递。

因此“只复制 ELF”能否工作取决于落点：显式提供 `ZIG_LIB_DIR`，或保持可执行文件的祖先目录里
存在一份 `lib` 树。

### 3.3 判读

```text
$ ./zig env | head -4
.{
    .zig_exe = "<repo>/build/stage3/bin/zig",
    .lib_dir = "build/stage3/lib/zig",
    .std_dir = "build/stage3/lib/zig/std",

$ /opt/zig-x86_64-linux-0.15.2/zig env | head -4
.{
    .zig_exe = "/opt/zig-x86_64-linux-0.15.2/zig",
    .lib_dir = "/opt/zig-x86_64-linux-0.15.2/lib",
    .std_dir = "/opt/zig-x86_64-linux-0.15.2/lib/std",
```

**边界条件**：查找沿“可执行文件所在目录”逐级向上，而不是只看同级目录。把 stage3 的 ELF
复制到仓库内任意位置（例如 `work/tmp/`），它仍会沿祖先目录命中仓库根的 `lib/`，并报
`lib_dir = "lib"`——仓库根就是一份 flat 安装树。只有当所有祖先目录都不含
`lib/std/std.zig` 或 `lib/zig/std/std.zig` 时，才得到：

```text
error: unable to find zig installation directory '<path>': FileNotFound
```

该报文由 `src/main.zig` / `src/Compilation.zig` 在捕获 `error.FileNotFound` 后打印。它证明的是
ELF 不自包含，而不是“复制必然失败”：能否运行由落点决定。

## 4 ELF 里的内容

`readelf -S build/stage3/bin/zig` 的主要 section（总量约 70 MiB）：

| section | 大小（约） | 内容 |
|---|---:|---|
| `.text` | 32 MiB | Zig 前端、LLVM / Clang 后端、LLD、编译逻辑 |
| `.rodata` | 1.8 MiB | 字符串、目标描述、常量 |
| `.debug_*` | 26 MiB | 调试信息：含源码路径字符串，不含源码正文 |
| `.symtab` / `.strtab` | 1.8 MiB / 3.7 MiB | 符号表与符号名 |
| 其他 | 剩余 | `.eh_frame`、`.data.rel.ro`、动态链接元数据 |

`strings` 能看到路径名，但读不到 `std.zig` 的正文：源码是运行时从 `lib/zig` 打开的。

## 5 `lib/zig` 的内容

| 子目录 | 大小（约） | 作用 |
|---|---:|---|
| `libc/` | 164 MiB | 各 libc 的头文件、源码、abilists |
| `std/` | 16 MiB | Zig 标准库源码 |
| `include/` | 13 MiB | 通用 C 头文件（`stddef.h`、`stdarg.h`、intrinsics 等） |
| `libcxx/` | 12 MiB | libc++ 源码 |
| `compiler/` | 4.2 MiB | 编译器辅助源码（aro、resinator、test runner 等） |
| `libtsan/` | 3.6 MiB | TSan 运行库源码 |
| `compiler_rt/` | 1.4 MiB | compiler-rt 源码 |
| `libunwind/` | 800 KiB | libunwind 源码 |
| `libcxxabi/` | 632 KiB | libc++abi 源码 |

`libc/` 内部按“目标三元组 + 通用层”分层：

```text
lib/zig/libc/
├── include/          # 按 target 组织的预生成头文件，约 129 MiB
│   ├── aarch64-linux-gnu/     generic-glibc/
│   ├── any-linux-any/         generic-musl/
│   └── ...
├── glibc/            # 头文件、csu 启动源码、abilists，约 2.7 MiB
├── musl/             # musl 完整源码，约 12 MiB
├── mingw/            # mingw-w64 源码与头文件，约 19 MiB
├── wasi/             # wasi-libc，约 2 MiB
└── darwin/ freebsd/ netbsd/
```

关键点：

- **std 不是预编译库**，而是 `.zig` 源码；用户程序编译时只编入被引用的部分。
- **compiler_rt 不是预编译库**，按目标架构现场编成 `libcompiler_rt.a`。
- **libcxx / libunwind 不是预编译库**，是源码，`zig c++` 按需构建。
- **`libc/include` 不是宿主的 `/usr/include`**，而是随包携带、按 target 组织的头文件集合，
  交叉编译时直接选用。

## 6 交叉编译时发生什么

### 6.1 观测方法

`zig cc -v` 会打印底层 clang 的完整调用，其中 `-isystem` 的顺序就是头文件的查找层次：

```text
$ ./zig cc -v -target aarch64-linux-gnu -c t.c -o t.o
-isystem build/stage3/lib/zig/include
-isystem build/stage3/lib/zig/libc/include/aarch64-linux-gnu
-isystem build/stage3/lib/zig/libc/include/generic-glibc
-isystem build/stage3/lib/zig/libc/include/aarch64-linux-any
-isystem build/stage3/lib/zig/libc/include/any-linux-any
```

五层全部位于 `lib/zig` 之内：先通用头文件，再目标 ABI 专用层（`<arch>-linux-gnu`），然后
libc 家族通用层（`generic-glibc`），最后 OS 通用层（`<arch>-linux-any`、`any-linux-any`）。
宿主的 `/usr/include` 不出现。

去掉 `-c` 的同一命令链接出的产物与目标一致：

```text
t: ELF 64-bit LSB executable, ARM aarch64, dynamically linked,
   interpreter /lib/ld-linux-aarch64.so.1, for GNU/Linux 2.0.0
```

### 6.2 glibc：不编译 glibc 本体

glibc 目标的路径是：

1. 用 `lib/zig/libc/include/<target>` 与 `lib/zig/libc/glibc` 中的头文件完成 C 编译；
2. 从 `lib/zig/libc/glibc/abilists` 读取符号版本数据库（`abilists_path`）；
3. 编译少量启动与兼容源文件：`csu/start.S`（旧 ABI 用 `start-2.33.S`）、`csu/abi-note.S`、
   `csu/init.c`、`debug/stack_chk_fail_local.c`；
4. 生成链接期 stub（`libc.so.6`、`libm.so.6` 等）与 `libc_nonshared.a`；
5. 产物在运行时使用目标机已有的 glibc。

因此交叉编译 glibc 程序不需要目标机的 glibc 本体，但产物也不是自带 libc 的静态程序。

### 6.3 musl：真正编译 libc 源码

musl 目标从 `lib/zig/libc/musl/src` 编译整个 libc，产出 `libc.a`、按需产出 `libc.so`，以及
`crt1.o` / `Scrt1.o` / `rcrt1.o`。冷缓存下一次 `-target <arch>-linux-musl` 编译约 13 秒
（20 核；随后按 target 与源码内容哈希命中缓存）。不加 `-dynamic` 时产物是静态可执行文件：

```text
t: ELF 64-bit LSB executable, ARM aarch64, statically linked
```

### 6.4 缓存位置

全局缓存默认 `~/.cache/zig`，可用 `ZIG_GLOBAL_CACHE_DIR` 覆盖；本仓的构建与测试一律改用
`work/cache/` 下的分组目录（`docs/conventions.md` §1.1），不写系统路径。典型产物：

```text
<global-cache>/o/<hash>/
├── libcompiler_rt.a
├── libc_nonshared.a
├── libc.so.6          # glibc 链接期 stub
└── ...
```

本地 `.zig-cache`（或 `ZIG_LOCAL_CACHE_DIR`）保存项目级条目。两者都不是 release 包的一部分。

### 6.5 为什么不把 `lib/zig` 内联进 ELF

- std、libc 数据、compiler_rt 与编译器版本强绑定，放在磁盘上才能按 target 现场组合；
- 避免 ELF 膨胀数百 MiB；
- 修改 std 或 libc 数据时无需重新链接编译器；
- `ZIG_LIB_DIR` 可以指向另一份安装树，便于测试与打包。

静态链接 LLVM 只改变编译器自身的依赖，不改变“运行时需要 `lib/zig`”。

## 7 静态链接的依赖面

### 7.1 探测方法

下列命令即可判定一个 LLVM 安装能否用于静态链接：

```bash
llvm-config-20 --link-static --libs > /dev/null && echo ok
ls "$PREFIX"/lib/libLLVM*.a   | wc -l    # 目标语言后端组件
ls "$PREFIX"/lib/libclang*.a  | wc -l
ls "$PREFIX"/lib/liblld*.a    | wc -l
ls "$PREFIX"/lib/libz.a "$PREFIX"/lib/libzstd.a
```

复核环境读数（Ubuntu 24.04，llvm-20 20.1.8 来自 apt.llvm.org）：`lib/` 下有 319 个 `.a`，
覆盖 `libLLVMCore.a` 等全部组件、`libclang*.a` 与 `liblld*.a`；`libz.a` / `libzstd.a` 位于
系统库目录；`libc++.a` / `libc++abi.a` / `libunwind.a` 不在该安装中。

结论应当分开看：

- **LLVM 20.x 的组件 `.a` 是否齐全** 取决于发行版打包策略，必须现场探测，不能假定；
- **缺 `libc++.a` 不阻塞**：链接 `c++` 时 Zig 用 `lib/zig/libcxx*` 源码为目标构建；
  CMake 集成路径通过 `-Duse-zig-libcxx` 表达同一选择。
- **`libLLVM*.a` 与 `liblld*.a` 齐全仍不等于可发布前缀**，原因见 §7.2。

### 7.2 发行版 `.a` 与发布前缀的差别

发行版静态库由**宿主编译器为宿主 C 库**构建：目标文件按宿主 ABI、宿主头文件与宿主默认
配置生成（TLS 模型、符号重定向如 C23 的 `__isoc23_*` 都随宿主 glibc 定）。用
`ZIG_STATIC=ON` 加 `-Dtarget=<arch>-linux-musl` 混链它们，等于把两套不同的 C 库假设放进
同一个链接单元：能否链上取决于两边的符号集恰好重合，即使链上也不保证运行期行为。
`CMakeLists.txt` 对该开关的说明 `Attempt to build a static zig executable (not compatible
with glibc)` 划的就是这条边界：完全静态的 glibc 程序不受支持，所以自包含发布物的目标
必须是 musl。

官方发布用的前缀由 `zig-bootstrap` 用 Zig 自己的 C/C++ 驱动**为目标 triple 现场构建**
（§8.3），LLVM、Clang、LLD、zlib、zstd 与最终编译器共享同一套编译配置，内部一致。
因此：发行版 `.a` 适合宿主本地的开发构建，不适合作为分发前缀。

### 7.3 版本与形态的约束

`cmake/Findllvm.cmake` 只接受 **LLVM 20.x**，命中其它 major 时报错形如
`expected LLVM 20.x but found <version> using <llvm-config>`。同一台机器装多个 major 时，
必须点名二进制（`llvm-config-20`）或隔离前缀（`/usr/lib/llvm-20`、`/usr/lib/llvm20`）。

发现路径有两条，形态由开关决定：

| 开关 | 行为 |
|---|---|
| `ZIG_USE_LLVM_CONFIG=ON` | 用 `llvm-config` 发现；`ZIG_SHARED_LLVM` / `ZIG_STATIC_LLVM` 决定 `--link-shared` / `--link-static` |
| `ZIG_USE_LLVM_CONFIG=OFF` | 走 `Findllvm.cmake` 里硬编码的组件列表（仅静态） |

`ZIG_TARGET_TRIPLE` 非 `native` 时 `CMakeLists.txt` 自动把 `ZIG_USE_LLVM_CONFIG` 置为 OFF，
因为交叉编译无法运行目标的 `llvm-config`。

`Findclang.cmake` 在共享模式下取整库（`libclang-cpp.so*`），否则退化为组件库；
`Findlld.cmake` 先找整库（`lld-20.0`、`lld200`、`lld`），找不到才逐个找 `lldMinGW`、
`lldELF`、`lldCOFF`、`lldWasm`、`lldMachO`、`lldCommon`。这解释了 §2.3 中“LLD 静态、
LLVM 共享”的混合形态。

当前开发构建（`work/build.sh`）显式传 `-DZIG_SHARED_LLVM=on`，因此 stage3 链接系统共享库，
不能直接作为独立发布物分发。

## 8 静态发布构建

### 8.1 `zig-bootstrap`

`ziglang/zig-bootstrap` 是源码构建脚本集合，不发布预编译 `.a`：其 GitHub Releases 为空。
版本钉在 tag 与内联源码里，可用以下文件核对：

- `cmake/Modules/LLVMVersion.cmake` → LLVM / Clang / LLD 版本；
- `zlib/zlib.h`、`zstd/lib/zstd.h` → 压缩库版本；
- `build` 脚本头部 → `ZIG_VERSION`。

`0.15.2` tag 钉的是 LLVM / Clang / LLD **20.1.2**、zlib 1.3.1、zstd 1.5.2、Zig 0.15.2，与
本仓要求的 LLVM 20.x 匹配。`master` 已跨到 LLVM 21 与 0.16.0-dev，**不能**用于 0.15.2。

```bash
git clone https://github.com/ziglang/zig-bootstrap
cd zig-bootstrap
git checkout 0.15.2

CMAKE_GENERATOR=Ninja \
CMAKE_BUILD_PARALLEL_LEVEL=8 \
./build x86_64-linux-musl baseline 2>&1 | tee build.log
```

前置依赖：CMake、Ninja、Python 3、可用的 C/C++ 编译器、至少 50 GiB 空闲磁盘。产物：

```text
out/x86_64-linux-musl-baseline/       # 静态 LLVM / Clang / LLD + zlib / zstd 前缀
out/zig-x86_64-linux-musl-baseline/   # 上游 0.15.2 Zig（不含 z 原语，可作 bootstrap 与对照）
out/host/                             # host 工具链
```

注意事项：

- `out/zig-.../` 是最终 Zig 安装树，没有 `libLLVM*.a`，不能当前缀；
  `out/<target>-<cpu>/` 才是 `CMAKE_PREFIX_PATH` 与 `--search-prefix` 的目标。
- 前缀按 target 构建，musl 前缀不能用于生成 glibc 版 Zig，反之亦然。
- `zig-bootstrap` 通常不生成 `libc++.a`；C++ 运行库由 Zig 用自带 libc++ 源码构建
  （CMake 路径下由 `-Duse-zig-libcxx` 选到），不要按系统静态 LLVM 的习惯去前缀里找它。
- 只需要前缀时，可在目标 LLVM 安装完成后停止；跑完整条链则额外得到一个上游 Zig。

### 8.2 `ziglang.org/deps/` 预构建前缀

官方 CI 从

```text
https://ziglang.org/deps/zig+llvm+lld+clang-<target>-<version>.tar.xz
```

取预构建前缀，解压后形如：

```text
bin/zig                  # bootstrap 编译器
lib/libLLVM*.a clang*.a lld*.a libz.a libzstd.a
include/...
```

它可以整体作为 `CMAKE_PREFIX_PATH`，其中 `bin/zig` 可作为 `CC` / `CXX` 的来源（只用于构建，
不随发布物分发）。两条纪律：

- 这是**按版本命名的构建缓存**，不是稳定下载接口；使用前先 `curl -I` 确认仍在。文件名里的
  `<version>` 是 bootstrap Zig 的版本串，不是 LLVM 版本；解压后用 `bin/llvm-config
  --version` 核对 LLVM 是 20.x，用 `bin/zig version` 核对 bootstrap 编译器。
- **Zig release 包不是 deps 包**：release 的 `lib/` 只有运行时资源，没有 LLVM / Clang / LLD 的
  `.a`。

### 8.3 用静态前缀构建本仓

```bash
export PREFIX=/path/to/zig-bootstrap/out/x86_64-linux-musl-baseline
export BOOT=/path/to/zig-bootstrap/out/host/bin/zig
export CC="$BOOT cc -target x86_64-linux-musl -mcpu=baseline"
export CXX="$BOOT c++ -target x86_64-linux-musl -mcpu=baseline"

cmake -B build-static \
  -DCMAKE_PREFIX_PATH="$PREFIX" \
  -DCMAKE_BUILD_TYPE=Release \
  -DZIG_STATIC=ON \
  -DZIG_TARGET_TRIPLE=x86_64-linux-musl \
  -DZIG_NO_LIB=ON \
  -GNinja

cmake --build build-static
```

各选项的作用：

- `ZIG_STATIC=ON` 打开 `ZIG_STATIC_LLVM`、`ZIG_STATIC_ZLIB`、`ZIG_STATIC_ZSTD`，并给 stage3
  追加 `-Duse-zig-libcxx`（该开关只在 CMake 集成路径被读取，见下文）；目标必须是 musl
  （§7.2）。
- `ZIG_TARGET_TRIPLE=x86_64-linux-musl` 是非 `native` 目标，`CMakeLists.txt` 据此把
  `ZIG_USE_LLVM_CONFIG` 置 OFF，于是走 `find_library` 的组件静态列表，而不是 `llvm-config`
  的共享模式。
- `ZIG_NO_LIB=ON` 只影响安装阶段是否复制 `lib/`；发布包仍要另外打包 `lib/zig`。
- 发布构建不覆盖 `ZIG_STAGE3_OPTIMIZE`，此时 stage3 随 `CMAKE_BUILD_TYPE=Release` 取
  `ReleaseFast` 并追加 `-Dstrip`。开发构建必须保持 `-DZIG_STAGE3_OPTIMIZE=Debug`
  （原因见 `docs/build-guide.md`），两者不要混用。

等价的自举路径（用已有的 stage3 直接重编）：

```bash
./zig build \
  -Dstatic-llvm \
  -Duse-zig-libcxx \
  -Dtarget=x86_64-linux-musl \
  -Doptimize=ReleaseFast \
  -Dstrip \
  --search-prefix "$PREFIX" \
  --prefix build-static/stage3
```

`-Dstatic-llvm` 按 `build.zig` 中硬编码的 `llvm_libs`、`clang_libs`、`lld_libs` 组件列表查找
`.a`，因此前缀的组件命名必须与 LLVM 20 一致。这条路径不读 CMake 生成的 `config.h`，而是走
`addStaticLlvmOptionsToModule`：它固定链接 `z`、`zstd` 与 `c++`，其中 `c++` 由 Zig 用
`lib/zig/libcxx*` 源码为目标构建。因此 `-Duse-zig-libcxx` 在这条路径上没有作用（它只服务于
`addCmakeCfgOptionsToExe`）；保留它只是为了与官方 CI 命令一致。

### 8.4 验证

```bash
file build-static/stage3/bin/zig     # 期望 statically linked
ldd  build-static/stage3/bin/zig     # 期望 not a dynamic executable
ls "$PREFIX"/lib/libLLVM*.a  | wc -l
ls "$PREFIX"/lib/liblld*.a   | wc -l
ls "$PREFIX"/lib/libz.a "$PREFIX"/lib/libzstd.a
```

发布物形状：

```text
<release>/
├── bin/zig          # 静态链接 LLVM / Clang / LLD
└── lib/zig/         # 仍然必须存在：std / libc / compiler_rt 的来源
```

**静态 Zig 仍不是单文件发布物**，它只是不再依赖系统的 LLVM 动态库。

## 9 资源需求

**不能只编 x86_64 target**：`cmake/Findllvm.cmake` 检查 Zig 需要的全部默认 target
（AArch64、AMDGPU、ARM、AVR、BPF、Hexagon、Lanai、Mips、MSP430、NVPTX、PowerPC、RISCV、
Sparc、SystemZ、VE、WebAssembly、X86、XCore），少一个就拒绝该 LLVM。

并行度按内存定，不按核数定。经验值：每个并发编译任务约 1.5–2 GiB 峰值；LLD 链接单个进程
可达 2–4 GiB。即 `jobs ≈ min(cores, RAM_GiB / 2)`，无 swap 时再降一档。下表时间是经验
估算，随 CPU 代数、内存带宽与散热条件变化。

| 资源 | 单次 LLVM + Clang + LLD 构建 | `zig-bootstrap` 全流程 |
|---|---:|---:|
| 峰值磁盘 | 15–25 GiB | 40–60 GiB（不清理中间目录）/ 25–35 GiB（分阶段清理） |
| 内存 | 8 GiB 起（并发 2–4） | 16 GiB 可用，32 GiB 舒适 |
| 时间（16 核） | 1–2 小时 | 1–2 小时量级 |
| 时间（4 核） | 2–4 小时 | 4–6 小时或更久 |

`zig-bootstrap` 是线性脚本，构建顺序为 host LLVM/Clang/LLD → host Zig → 目标
LLVM/Clang/LLD → 目标 Zig。要压缩磁盘占用，需在阶段之间手工删除 `out/build-llvm-host`、
`out/build-llvm-<target>-<cpu>`（脚本本身不清理），保留 `out/host`、
`out/<target>-<cpu>`、`out/zig-<target>-<cpu>`。

无人值守构建：

```bash
tmux new -s zigbuild
systemd-inhibit --what=sleep:idle:handle-lid-switch --why="LLVM build" \
  env CMAKE_GENERATOR=Ninja CMAKE_BUILD_PARALLEL_LEVEL=8 \
  ./build x86_64-linux-musl baseline 2>&1 | tee build.log
```

- WSL2 的 `systemd-inhibit` 管不到 Windows 宿主睡眠，电源与合盖设置要在宿主侧修改；可用
  `.wslconfig` 的 `memory=` / `processors=` 限制资源。
- 不要在 `/mnt/c`、网络挂载或同步盘目录里构建：9p/NFS 的锁与权限语义会制造难以归因的失败。
- 发生 OOM 时先降并发，再用 `dmesg` / `journalctl -k` 确认是否被 OOM killer 终止。
- 系统 GCC 过新导致 LLVM 20 编译报错时，改用 `CC=clang CXX=clang++`。

## 10 CI 承载能力

### 10.1 GitHub 标准 runner 的限制

| 项目 | 公开仓库 | 私有仓库 Free |
|---|---:|---:|
| CPU | 4 vCPU | 2 vCPU |
| RAM | 16 GiB | 8 GiB |
| SSD | 14 GiB | 14 GiB |
| 单 job 超时 | 6 小时 | 6 小时 |

（平台文档读数，采集于 2026-10-28。）这些限制使“每次发版从零构建 LLVM”不可行：

1. 14 GiB 磁盘不足以容纳两次 LLVM 构建加 Zig；删除预装 SDK 可腾出 20–30 GiB，仍然紧张；
2. 4 核跑完整 bootstrap 很可能触及 6 小时上限；
3. artifact 存储与 cache（每仓 10 GiB、闲置清理）都不适合承载几百 MiB 到 1 GiB 的前缀；
   Release asset 单文件上限 2 GiB，更适合放前缀。

### 10.2 larger runner 与 self-hosted

- larger runner 提供 16 核 / 64 GiB / 150 GiB 量级，但仅对 Team / Enterprise 组织开放且计费。
- self-hosted runner 或临时云主机（16–32 核、64 GiB、200 GiB SSD）不受 hosted 的 6 小时限制，
  是长构建的现实选择。

### 10.3 一次性前缀 + 增量发版

```text
一次性：
  zig-bootstrap 0.15.2 -> out/<target>-<cpu>/
  -> tar -cJf 或 zstd -19
  -> Release asset / 对象存储

每次发版：
  下载静态前缀
  -> cmake -DZIG_STATIC=ON ...
  -> cmake --build
  -> 打包 bin/zig 与 lib/zig
```

LLVM 构建是一次性基础设施，不属于 Zig 的增量构建循环；每次发版重编 LLVM 只会把发版周期
绑到最慢的那一步。

## 11 检查清单

> 这是执行静态发布时的 runbook 清单，不是当前待办；当前没有登记静态发布 issue。若开始发布，
> 先把对应步骤登记到 `docs/open-issues.md`，清单本身只给执行顺序，不承担状态。

- [ ] `zig-bootstrap` 检出 `0.15.2` tag（不是 master），核对 `cmake/Modules/LLVMVersion.cmake`
      为 20.1.x
- [ ] 前缀内有 `libLLVM*.a`、`libclang*.a`、`liblld*.a`、`libz.a`、`libzstd.a`
- [ ] 不要求前缀里有 `libc++.a`；C++ 运行库由 Zig 用自带 libc++ 源码构建
      （CMake 路径下由 `-Duse-zig-libcxx` 选到）
- [ ] `cmake -DZIG_STATIC=ON -DZIG_TARGET_TRIPLE=<arch>-linux-musl ...`
- [ ] `file` 显示 statically linked，`ldd` 显示 not a dynamic executable
- [ ] 发布包同时包含 `bin/zig` 与 `lib/zig`
- [ ] 静态前缀存档保留，供后续发版复用
- [ ] 开发构建仍用 `-DZIG_STAGE3_OPTIMIZE=Debug`，不用发布参数

## 12 锚点

源码（当前树布局）：

- `src/introspect.zig`：`testZigInstallPrefix`、`findZigLibDirFromSelfExe`、`resolvePath`
- `src/main.zig`：`ZIG_LIB_DIR` 读取、`--zig-lib-dir` 解析
- `src/Compilation.zig`：`unable to find zig installation directory` 报文
- `build.zig`：`flat` 选项、`installDirectory`、`static-llvm`、`use-zig-libcxx`、
  `addStaticLlvmOptionsToModule`、`llvm_libs` / `clang_libs` / `lld_libs`
- `CMakeLists.txt`：`ZIG_STATIC`（含 “not compatible with glibc”）、`ZIG_STATIC_LLVM`、
  `ZIG_SHARED_LLVM`、`ZIG_TARGET_TRIPLE`、`ZIG_NO_LIB`、`ZIG_STAGE3_DEV_ENV`、`ZIG_STAGE3_OPTIMIZE`、`ZIG_STAGE3_DEV_DIAGNOSTICS`
- `cmake/Findllvm.cmake`：20.x 版本判定、共享/静态形态、必需 target 列表
- `cmake/Findlld.cmake`：整库优先，退化为组件 `.a` 列表
- `src/libs/glibc.zig`：`abilists_path`、`buildCrtFile`、`buildSharedObjects`
- `src/libs/musl.zig`：`crt1_o` / `scrt1_o` / `rcrt1_o` / `libc_a` / `libc_so`
- `ci/x86_64-linux-release.sh`：官方发布流程中的前缀用法与 `--zig-lib-dir`

命令：

```bash
./zig env
readelf -S build/stage3/bin/zig
ldd build/stage3/bin/zig
./zig cc -v -target aarch64-linux-gnu -c t.c -o t.o
llvm-config-20 --link-static --libs
```

上游：

- `https://github.com/ziglang/zig-bootstrap`，tag `0.15.2`
- `https://ziglang.org/deps/`（按版本命名的构建缓存，非稳定接口）
- `https://ziglang.org/download/`（Zig release：只有运行时 `lib/`，没有 LLVM `.a`）
