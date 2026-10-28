# Zig 安装树、交叉编译与静态发布构建

> **记录日期：2026-10-28**。性质：只读调研 + 构建方案记录；除新增本文外，没有修改源码、
> 测试或构建配置。本文只作参考，不作判据。
>
> **基线**：本仓 Zig 0.15.2 fork。交叉编译路径与上游一致；本 fork 的差异集中在 z 原语，
> 没有改过 `lib/zig` 的查找、libc 选择或 LLVM/LLD 链接逻辑。文中路径、尺寸、包状态是
> 2026-10-28 的时点读数，会随工具链更新漂移；定位时优先看符号名与命令输出。
>
> **机器**：Arch Linux / x86_64，12 threads，11 GiB RAM，根分区约 42 GiB 可用。
> 另有一台 i7-12700H / 32 GiB / 1 TiB SSD 的笔记本用于对比可行性。
>
> 本文回答五个问题：
>
> 1. `./zig` 看起来只有一个 ELF，为什么能交叉编译？
> 2. `lib/zig` 里到底有什么，glibc/musl 目标分别怎么工作？
> 3. 当前系统有没有可静态链接的 LLVM/Clang/LLD？
> 4. `zig-bootstrap` 是不是发布了预编译的 `.a`？能不能直接用？
> 5. 本地构建 LLVM 需要多少资源，GitHub Actions 是否可行？
>
> **阅读路径**：§1 结论；§2–§4 安装树与 ELF；§5–§6 `lib/zig` 与交叉编译；
> §7 系统静态库现状；§8 静态发布构建；§9–§10 资源与 CI；§11–§12 清单与锚点。

---

## 1. 结论先行

1. **`./zig` 不是单文件编译器。** 它是符号链接，指向
   `work/zig-src/build/stage3/bin/zig`；同一安装前缀下有 `work/zig-src/build/stage3/lib/zig`
   （约 215 MiB）。ELF 里没有 std/libc 源码。
2. **官方 release 同样是“可执行文件 + lib 目录”。** `/opt/zig-x86_64-linux-0.15.2/` 是
   `zig`（约 165 MiB，静态链接、stripped）+ `lib/`（约 215 MiB）；`zig env` 的
   `lib_dir` 指向 `<prefix>/lib`。本仓 stage3 采用非 flat 布局，`lib_dir` 指向
   `<prefix>/lib/zig`。
3. **定位逻辑在 `src/introspect.zig`。** `findZigLibDirFromSelfExe` 从 self-exe 路径逐级
   向上找 `lib/zig/std/std.zig`，再回退到 `lib/std/std.zig`；`ZIG_LIB_DIR` 可覆盖。
   单独复制 ELF 到安装树之外，会报 `unable to find zig installation directory`。
4. **交叉编译依赖 `lib/zig` 里的源码和头文件，不依赖目标机。** std 是 Zig 源码，
   compiler_rt 按目标现场编译，musl 从源码编译，glibc 用自带头文件 + abilists + csu
   生成链接期 stub；生成的中间产物缓存在 `~/.cache/zig`。
5. **当前 Arch 系统没有完整的 LLVM/Clang/LLD 静态库。** `llvm20` 只提供少量 `.a`；
   `clang20`/`lld20` 只有 `.so`；`libc++.a`/`libc++abi.a`/`libunwind.a`/`libz.a`/`libzstd.a`
   也缺失。当前 stage3 是动态链接系统 LLVM 20 的，不能直接作为独立 release 发布。
6. **`zig-bootstrap` 不是预编译 `.a` 的 GitHub release 仓库。** 它是源码构建脚本。
   官方 CI 使用的预构建前缀放在 `ziglang.org/deps/`，不是 GitHub Releases；本仓 CI 脚本
   里引用的旧 URL 目前已 404。对 0.15.2，应 checkout `zig-bootstrap` 的 `0.15.2` tag
   现场构建（LLVM/Clang/LLD 20.1.2）。
7. **静态链接只解决编译器的 `.so` 依赖，不会把 `lib/zig` 打进 ELF。** 发布物仍然是
   `bin/zig` + `lib/zig`；只是 `bin/zig` 不再依赖系统的 `libLLVM*.so` / `libclang*.so` /
   `liblld*.so`。
8. **i7-12700H / 32 GiB / 1 TiB 笔记本可以本地构建，一晚足够。** 经验上约 2–4 小时，
   散热差或 WSL 可能 4–6 小时；建议 `CMAKE_BUILD_PARALLEL_LEVEL=12`，不要 `-j20`。

---

## 2. 背景：两个容易混淆的“Zig 安装”

### 2.1 官方 release 的布局

从 ziglang.org/download 下载的 tar.xz，解压后不是单文件，而是：

```text
/opt/zig-x86_64-linux-0.15.2/
├── zig                      # 约 165 MiB，statically linked，stripped
└── lib/                     # 约 215 MiB
    ├── std/                 # Zig 标准库源码
    ├── compiler_rt/         # compiler-rt 源码
    ├── include/             # Zig 自带的 C 头文件
    ├── libc/                # glibc/musl/mingw/wasi 等
    ├── libcxx/ libcxxabi/ libunwind/ libtsan/
    └── ...
```

这是 **flat** 布局：`lib_dir = <prefix>/lib`。

### 2.2 本仓 stage3 的布局

```text
./zig -> work/zig-src/build/stage3/bin/zig
work/zig-src/build/stage3/
├── bin/zig                  # 约 69 MiB，动态链接系统 LLVM，未 stripped
└── lib/zig/                 # 约 215 MiB
    ├── std/
    ├── compiler_rt/
    ├── include/
    └── libc/
```

这是 **非 flat** 布局：`lib_dir = <prefix>/lib/zig`。

`build.zig` 的 `installDirectory` 决定把源码树的 `lib/` 安装到 `lib/zig`；官方 release
使用 flat 安装，所以直接落到 `lib/`。两种布局都被运行时查找逻辑支持。

### 2.3 为什么本地 ELF 比官方小

本地 stage3 的 69 MiB 不是“功能少”，而是链接方式不同：

```text
本地：动态链接系统 LLVM/Clang/LLD
官方：静态链接 LLVM/Clang/LLD，并 strip
```

`ldd work/zig-src/build/stage3/bin/zig` 可以看到：

```text
libclang-cpp.so.20.1
liblldELF.so.20.1
liblldCOFF.so.20.1
liblldWasm.so.20.1
liblldCommon.so.20.1
libLLVM.so.20.1
libstdc++.so.6
libz.so.1
libzstd.so.1
...
```

官方 ELF 之所以大，是把这些库的代码装进了自己；不是因为把 `lib/zig` 装进了 ELF。

---

## 3. 运行时如何找到 `lib/zig`

### 3.1 查找算法

`src/introspect.zig`：

- `testZigInstallPrefix(base_dir)` 依次尝试：
  1. `<base>/lib/zig/std/std.zig`（本仓 stage3 布局）
  2. `<base>/lib/std/std.zig`（官方 flat 布局）

  两者同时存在时，`lib/zig` 优先。
- `findZigLibDirFromSelfExe(allocator, cwd_path, self_exe_path)`：
  - 从 self-exe 的目录开始；
  - 每次向上一级，尝试 `testZigInstallPrefix`；
  - 找到后返回打开的目录句柄和路径；
  - 全部失败返回 `error.FileNotFound`。

在 Linux 上，self-exe 路径来自 `/proc/self/exe`，会解析到真实的可执行文件。因此：

```text
<prefix>/bin/zig
  -> 向上找 <prefix>/lib/zig/std/std.zig
  -> 或 <prefix>/lib/std/std.zig
```

### 3.2 覆盖方式

- 环境变量 `ZIG_LIB_DIR` 可以直接指定 lib 目录；`src/main.zig` 多处读取。
- `zig build` 内部也会把解析出的 lib 路径通过 `--zig-lib-dir` 传给子进程。
- 因此只复制 ELF 仍可能工作，但必须显式提供 `ZIG_LIB_DIR` 或保持安装树布局。

### 3.3 实测

```text
$ ./zig env
.{
    .zig_exe = "/root/zig-co/work/zig-src/build/stage3/bin/zig",
    .lib_dir = "work/zig-src/build/stage3/lib/zig",
    .std_dir = "work/zig-src/build/stage3/lib/zig/std",
    ...
}

$ /opt/zig-x86_64-linux-0.15.2/zig env
.{
    .zig_exe = "/opt/zig-x86_64-linux-0.15.2/zig",
    .lib_dir = "/opt/zig-x86_64-linux-0.15.2/lib",
    .std_dir = "/opt/zig-x86_64-linux-0.15.2/lib/std",
    ...
}
```

把 stage3 ELF 单独复制到安装树之外运行：

```text
error: unable to find zig installation directory '/path/to/solo/zig': FileNotFound
```

这条错误是 `findZigLibDirFromSelfExe` 返回 `error.FileNotFound` 后的上层报文，直接证明
ELF 不是自包含的。

---

## 4. ELF 里到底有什么

`readelf -S work/zig-src/build/stage3/bin/zig` 的主要 section：

| section | 大小（约） | 内容 |
|---|---:|---|
| `.text` | 32 MiB | Zig 前端、LLVM/Clang 后端、LLD、编译器逻辑 |
| `.rodata` | 1.7 MiB | 字符串、目标描述、常量 |
| `.debug_*` | 25 MiB | 调试信息；可能包含源码路径字符串，但不含源码内容 |
| `.symtab` | 1.6 MiB | 符号表 |
| 其他 | 剩余 | `.eh_frame`、`.data.rel.ro`、动态链接元数据等 |

ELF 总大小约 69 MiB，远小于 `lib/zig` 的 215 MiB。`strings` 能看到路径名，但看不到
`std.zig` 的源码文本；源码是运行时从 `lib/zig` 读取的。

---

## 5. `lib/zig` 里有什么

2026-10-28 时点，stage3 的 `lib/zig` 约 215 MiB：

| 子目录 | 大小（约） | 作用 |
|---|---:|---|
| `libc/` | 164 MiB | 各 libc 的头文件、源码、abilists |
| `std/` | 16 MiB | Zig 标准库源码 |
| `include/` | 13 MiB | Zig 自带的通用 C 头文件（`stddef.h`、`stdarg.h`、intrinsics 等） |
| `libcxx/` | 12 MiB | libc++ 源码 |
| `libcxxabi/` | 632 KiB | libc++abi 源码 |
| `libunwind/` | 800 KiB | libunwind 源码 |
| `libtsan/` | 3.6 MiB | TSan 运行库源码 |
| `compiler_rt/` | 1.4 MiB | compiler-rt 源码 |
| `compiler/` | 4.2 MiB | 编译器辅助源码（aro、resinator、test runner 等） |

`libc/` 内部再分层：

```text
lib/zig/libc/
├── include/          # 按 target 分目录的预生成头文件，约 129 MiB
│   ├── aarch64-linux-gnu/
│   ├── generic-glibc/
│   ├── any-linux-any/
│   ├── generic-musl/
│   └── ...
├── glibc/            # glibc 头文件、csu 启动源码、abilists，约 2.7 MiB
├── musl/             # musl 完整源码，约 12 MiB
├── mingw/            # mingw-w64 源码/头文件，约 19 MiB
├── wasi/             # wasi-libc，约 2 MiB
├── darwin/ freebsd/ netbsd/
```

关键点：

- **std 不是预编译库。** 它是 `.zig` 源码；用户程序编译时，只把用到的部分一起编译。
- **compiler_rt 不是预编译库。** 它按目标架构现场编译成 `libcompiler_rt.a`。
- **libcxx/libunwind 也不是预编译库。** 它们是源码，`zig c++` 按需构建。
- **`libc/include` 不是“某个系统的 /usr/include”。** 它是 Zig 随包携带、按 target
  组织的头文件集合，交叉编译时直接选用，不依赖目标机。

---

## 6. 交叉编译时实际发生什么

### 6.1 一个 glibc 目标的实测

用 `./zig cc -target aarch64-linux-gnu` 编译一个最小 C 程序，`strace -f -e trace=openat`
记录到约 **2508** 次对 `stage3/lib/zig` 下文件的读取（计数随版本/环境变化，仅作示意）：

```text
libc/include/aarch64-linux-gnu/...
libc/include/generic-glibc/...
libc/include/any-linux-any/...
libc/glibc/csu/abi-note.S
libc/glibc/csu/init.c
libc/glibc/debug/stack_chk_fail_local.c
include/stdarg.h
include/stddef.h
...
```

最终产物是 aarch64 ELF：

```text
ELF 64-bit LSB executable, ARM aarch64, dynamically linked,
interpreter /lib/ld-linux-aarch64.so.1, for GNU/Linux 2.0.0
```

这说明交叉编译的头文件、启动代码、libc 链接材料都来自 `lib/zig`，不是 ELF 内嵌，
也不是宿主 `/usr/include`。

### 6.2 glibc：不编译 glibc 本体

glibc 目标的路径是：

1. 用 `lib/zig/libc/include/<target>` + `lib/zig/libc/glibc` 里的头文件做 C 编译；
2. 从 `lib/zig/libc/glibc/abilists` 读取符号版本数据库；
3. 编译少量启动/兼容源文件（例如 `sysdeps/<arch>/start.S` 或 `start-2.33.S`、
   `csu/abi-note.S`、`csu/init.c`、`debug/stack_chk_fail_local.c`）；
4. 生成链接期 stub `.so`（如 `libc.so.6`、`libm.so.6` 等）和 `libc_nonshared.a`；
5. 最终程序在运行时依赖目标机已有的 glibc。

因此交叉编译 glibc 程序**不需要目标机的 glibc 本体**，但产物**不是**自带 glibc 的
静态程序；它在目标机上仍然动态链接 glibc。

### 6.3 musl：真正编译 libc 源码

musl 目标会从 `lib/zig/libc/musl/src` 编译 libc，构建 `libc.a` / `libc.so`，以及
`crt1.o` / `Scrt1.o` / `rcrt1.o` 等启动对象。第一次交叉编译 musl 目标较慢，因为要
编译整个 libc；结果按 target + 源码哈希缓存，后续复用。

### 6.4 缓存位置

全局缓存默认是 `~/.cache/zig`，可用 `ZIG_GLOBAL_CACHE_DIR` 覆盖。典型产物：

```text
~/.cache/zig/o/<hash>/
├── libcompiler_rt.a
├── libc_nonshared.a
├── libc.so.6          # glibc 链接期 stub
├── c.o
└── ...
```

本地 `.zig-cache` 则保存项目构建缓存。两者都不是 release 包的一部分。

### 6.5 为什么不做成“全塞进 ELF”

- std/libc/compiler_rt 与编译器版本强绑定，放在磁盘上可以按 target 现场组合；
- 避免 ELF 膨胀到几百 MiB；
- 修改 std 或 libc 数据时不需要重新链接编译器；
- 允许 `ZIG_LIB_DIR` 指向另一份安装树，便于测试和打包。

静态链接 LLVM 只改变编译器自身的依赖，不改变“运行时需要 `lib/zig`”这件事。

---

## 7. 当前系统的静态库现状

### 7.1 Arch 的 LLVM 20 包

2026-10-28 的 Arch 环境同时装有：

```text
llvm 22.1.8
llvm20 20.1.8
clang 22.1.8
clang20 20.1.8
lld 22.1.8
lld20 20.1.8
```

但静态库不完整。`/usr/lib/llvm20/lib/` 里只有少量 `.a`：

```text
libLLVMDebuginfod.a
libLLVMDemangle.a
libLLVMSupport.a
libLLVMTableGen.a
libLLVMTestingAnnotations.a
libLLVMTestingSupport.a
libllvm_gtest.a
libllvm_gtest_main.a
```

缺少：

```text
libLLVMCore.a
libLLVMTargetParser.a
libLLVMBinaryFormat.a
libLLVMBitstreamReader.a
libLLVMRemarks.a
...
libclang*.a
liblld*.a
libc++.a
libc++abi.a
libunwind.a
libz.a
libzstd.a
```

实测：

```text
$ /usr/lib/llvm20/bin/llvm-config --link-static --libs
llvm-config: error: missing: .../libLLVMTargetParser.a
llvm-config: error: missing: .../libLLVMBinaryFormat.a
llvm-config: error: missing: .../libLLVMBitstreamReader.a
...
# 约 189 行 missing 报错
```

`clang20` / `lld20` 只有共享库：

```text
libclang-cpp.so.20.1
libclang.so.20.1
liblldELF.so.20.1
liblldCOFF.so.20.1
liblldCommon.so.20.1
...
```

`/usr/lib/llvm20/lib/clang/20/lib/linux/*.a` 里的那些是 compiler-rt sanitizer 运行时，
不是 LLVM/Clang/LLD 本体，不能拿来链接 Zig。

### 7.2 版本约束

本仓 `cmake/Findllvm.cmake` 只接受 **LLVM 20.x**：

```text
expected LLVM 20.x but found 22.1.8
```

所以不能直接用系统默认的 `/usr/bin/llvm-config`（22.1.8）。要么用
`/usr/lib/llvm20` 的共享库，要么准备 LLVM 20.x 的静态前缀。

### 7.3 当前 stage3 是动态的

`work/build.sh` 显式按共享 LLVM 配置：

```bash
cmake -B build -DCMAKE_PREFIX_PATH="$LLVM_PREFIX" \
    -DCMAKE_BUILD_TYPE=Release \
    -DZIG_SHARED_LLVM=on ...
```

因此当前 `./zig` 不能直接作为独立 release 分发；它依赖系统的：

```text
libclang-cpp.so.20.1
liblld*.so.20.1
libLLVM.so.20.1
libstdc++.so.6
libz.so.1
libzstd.so.1
libffi.so.8
libedit.so.0
libxml2.so.16
libncursesw.so.6
libicuuc.so.78
libicudata.so.78
```

---

## 8. 静态发布构建

### 8.1 `zig-bootstrap` 是什么

`zig-bootstrap` 是 `ziglang/zig-bootstrap` 仓库里的源码构建脚本，不是预编译库发布渠道。
它的 GitHub Releases 是空的；当前 `master` 构建的是 LLVM 21.1.0 + Zig 0.16.0-dev，
**不适用于本仓 0.15.2**。

对 0.15.2，使用它的 `0.15.2` tag：

```text
LLVM / LLD / Clang 20.1.2
zlib 1.3.1
zstd 1.5.2
zig 0.15.2
```

这与本仓要求的 LLVM 20.x 匹配。

### 8.2 官方 CI 的预构建 deps

官方 CI 使用：

```text
https://ziglang.org/deps/zig+llvm+lld+clang-<target>-<version>.tar.xz
```

这不是 GitHub Releases，而是构建缓存/发布前缀。里面通常包含：

```text
bin/zig                  # bootstrap 编译器
lib/libLLVM*.a
lib/libclang*.a
lib/liblld*.a
lib/libz.a
lib/libzstd.a
include/...
```

但它是版本绑定、按目标构建的，不保证长期保留。本仓 CI 脚本里 0.15.2 使用的旧 URL
（`0.15.0-dev.233+7c85dc460`）在 2026-10-28 实测返回 **404**。所以不要把它当成稳定
下载接口；能拿到匹配的包可以直接用，拿不到就现场构建。

能拿到 deps 包时，解压后可以直接作为 `CMAKE_PREFIX_PATH`；其中的 `bin/zig` 可作为
bootstrap 编译器（`CC`/`CXX` 的来源），但它不一定是最终 0.15.2 release 版本，只用于
构建，不随发布物分发。解压后先跑 `bin/llvm-config --version` 确认是 20.x，再看
`bin/zig version`；两者都只是构建依赖。

还要注意：**Zig release 包不是 deps 包**。release 的 `lib/` 只有运行时资源，没有
`libLLVM*.a` / `libclang*.a` / `liblld*.a`；不要把 release 解压目录当作静态前缀。

### 8.3 用 `zig-bootstrap` 生成静态前缀

```bash
git clone https://github.com/ziglang/zig-bootstrap
cd zig-bootstrap
git checkout 0.15.2

CMAKE_GENERATOR=Ninja \
CMAKE_BUILD_PARALLEL_LEVEL=12 \
./build x86_64-linux-musl baseline 2>&1 | tee build.log
```

前置依赖：CMake、Ninja、Python 3、可用的 C/C++ 编译器，以及至少 50 GiB 空闲磁盘。

构建完成后：

```text
out/x86_64-linux-musl-baseline/       # ← 静态 LLVM/Clang/LLD + zlib/zstd 前缀
out/zig-x86_64-linux-musl-baseline/   # 上游 0.15.2 Zig（不含 z 原语，只作 bootstrap/对照）
out/host/                             # host 工具链
```

**注意：**

- 不要拿 `out/zig-.../` 当前缀；那里是最终 Zig 安装树，没有 `libLLVM*.a`。
- `out/x86_64-linux-musl-baseline/` 才是 `CMAKE_PREFIX_PATH` / `--search-prefix` 的目标。
- 前缀是按 target 构建的；`x86_64-linux-musl` 前缀用于生成 musl 静态 Zig。要 glibc 版
  Zig，就用对应 gnu target 的前缀，不能混用。
- `zig-bootstrap` 通常**不生成 `libc++.a`**。它构建 LLVM/Clang/LLD、zlib、zstd 和 Zig；
  C++ 运行库走 Zig 自带的 libc++ 源码。不要按“系统静态 LLVM”的习惯去前缀里找
  `libc++.a`。
- 如果只想拿静态前缀，可以在 target LLVM 安装完成后停掉最后的 Zig 构建；但既然挂一晚，
  让它跑完也可以，多出的上游 Zig 可用于后续 bootstrap/对照。

### 8.4 用静态前缀构建本仓

```bash
export BOOT=/path/to/zig-bootstrap/out/host/bin/zig
export CC="$BOOT cc -target x86_64-linux-musl -mcpu=baseline"
export CXX="$BOOT c++ -target x86_64-linux-musl -mcpu=baseline"

cmake -B build-static \
  -DCMAKE_PREFIX_PATH=/path/to/zig-bootstrap/out/x86_64-linux-musl-baseline \
  -DCMAKE_BUILD_TYPE=Release \
  -DZIG_STATIC=ON \
  -DZIG_TARGET_TRIPLE=x86_64-linux-musl \
  -DZIG_NO_LIB=ON \
  -GNinja

cmake --build build-static
```

说明：

- `ZIG_STATIC=ON` 会启用 `ZIG_STATIC_LLVM`、`ZIG_STATIC_ZLIB`、`ZIG_STATIC_ZSTD`，并给
  stage3 加上 `-Duse-zig-libcxx`。
- `ZIG_TARGET_TRIPLE=x86_64-linux-musl` 让 CMake 走 `find_library` 的静态组件列表，而不是
  运行 `llvm-config` 的共享模式。
- `ZIG_NO_LIB=ON` 只影响安装阶段是否复制 `lib/`；发布包仍然需要另外打包 `lib/zig`。
- `-DZIG_STATIC` 的注释明确写了 “not compatible with glibc”；要完全静态、可移植，
  目标用 musl。

stage3 自举路径对应：

```bash
./zig build \
  -Dstatic-llvm \
  -Duse-zig-libcxx \
  -Dtarget=x86_64-linux-musl \
  -Doptimize=ReleaseFast \
  -Dstrip \
  --search-prefix /path/to/zig-bootstrap/out/x86_64-linux-musl-baseline
```

`-Dstatic-llvm` 会按 `build.zig` 里硬编码的 `llvm_libs`、`clang_libs`、`lld_libs`
组件列表去找 `.a`；前缀的组件命名必须与 LLVM 20 一致。

### 8.5 验证

```bash
file build-static/stage3/bin/zig
# 期望：statically linked

ldd build-static/stage3/bin/zig
# 期望：not a dynamic executable

ls /path/to/zig-bootstrap/out/x86_64-linux-musl-baseline/lib/libLLVM*.a | wc -l
ls /path/to/zig-bootstrap/out/x86_64-linux-musl-baseline/lib/libclang*.a | wc -l
ls /path/to/zig-bootstrap/out/x86_64-linux-musl-baseline/lib/liblld*.a | wc -l
```

再确认发布物：

```text
<release>/
├── bin/zig          # 静态链接 LLVM/Clang/LLD
└── lib/zig/         # 仍然必须存在，供交叉编译读取 std/libc/compiler_rt
```

**静态 Zig 仍然不是单文件发布物。** 它只是不再依赖系统的 LLVM 动态库。

---

## 9. 资源需求

以下是经验估算，不是本机实测；实际取决于 CPU 代数、散热、编译器和 LLVM 配置。

不能为了省资源只编 x86_64 target：`cmake/Findllvm.cmake` 会检查 Zig 要求的全部默认
target（AArch64、AMDGPU、ARM、AVR、BPF、Hexagon、Lanai、Mips、MSP430、NVPTX、PowerPC、
RISCV、Sparc、SystemZ、VE、WebAssembly、X86、XCore 等）。少一个就会拒绝这个 LLVM。

### 9.1 LLVM + Clang + LLD 单次构建

| 资源 | 最低 | 推荐 |
|---|---:|---:|
| CPU | 4 核 | 8–16 核 |
| RAM | 8 GiB（`-j2`） | 16–32 GiB |
| 磁盘 | 15–20 GiB | 25 GiB+ |
| 时间（4 核） | — | 约 2–4 小时 |
| 时间（16 核） | — | 约 1–2 小时 |

### 9.2 `zig-bootstrap` 全流程

它通常构建：

```text
host LLVM/Clang/LLD
  -> host Zig
    -> target LLVM/Clang/LLD（用 Zig 交叉编译）
      -> target Zig
```

| 资源 | 估算 |
|---|---:|
| 峰值磁盘（不清理中间目录） | 40–60 GiB |
| 峰值磁盘（每阶段删 build dir） | 25–35 GiB |
| RAM | 16 GiB 可用；32 GiB 舒适 |
| 时间（4 核） | 4–6 小时或更久 |
| 时间（16 核） | 1–2 小时量级 |

最小化磁盘的做法：

```bash
# host LLVM 安装完成后删除 out/build-llvm-host
# target LLVM 安装完成后删除 out/build-llvm-<target>-<cpu>
# 保留 out/host、out/<target>-<cpu>、out/zig-<target>-<cpu>
```

`zig-bootstrap` 是一条线性脚本；如果要在中途删目录，需要复制脚本并加清理步骤，或者
手工分阶段执行。1 TiB 盘不需要这么抠，直接保留即可。

### 9.3 本机与笔记本

当前机器：

```text
12 threads, 11 GiB RAM, 42 GiB free
```

- CPU 够；
- 11 GiB 无 swap，建议 `CMAKE_BUILD_PARALLEL_LEVEL=4`，不要 `-j12`；
- 42 GiB 对完整 bootstrap 偏紧，需要清理中间目录或外接磁盘；
- 更适合只做前缀复用后的最终 Zig 构建，而不是完整 LLVM bootstrap。

笔记本：

```text
i7-12700H (14C/20T), 32 GiB RAM, 1 TiB SSD
```

- 完全可以本地构建；
- 建议 `CMAKE_BUILD_PARALLEL_LEVEL=12`；
- 32 GiB 下不要 `-j20`，避免链接阶段内存峰值过高；
- 插电、性能模式、散热正常时约 2–4 小时；一晚 8–10 小时非常充裕；
- 1 TiB SSD 放 50–80 GiB 中间产物没有压力。

### 9.4 挂机注意事项

```bash
tmux new -s zigbuild

systemd-inhibit --what=sleep:idle:handle-lid-switch \
  --why="LLVM build" \
  env CMAKE_GENERATOR=Ninja \
      CMAKE_BUILD_PARALLEL_LEVEL=12 \
  ./build x86_64-linux-musl baseline 2>&1 | tee build.log
```

- 插电，关闭睡眠/休眠；合盖设为不睡眠。
- Windows 原生构建用 `build.bat`，需要 Visual Studio 的 C++ CMake tools；更推荐 WSL2。
- 不要放在 OneDrive / Dropbox / `/mnt/c` 下构建；WSL2 用 ext4 家目录。
- WSL2 里的 `systemd-inhibit` 管不到 Windows 宿主睡眠；电源/合盖设置要在 Windows 侧改。
- WSL2 默认内存可能只有一半；可在 `.wslconfig` 设 `memory=24GB`、`processors=12`。
- 如果系统 GCC 太新导致 LLVM 20 编译报错，可改用 Clang：
  `CC=clang CXX=clang++`。
- 若 OOM，降低并发；检查 `dmesg` / `journalctl -k` 是否有 OOM kill。

---

## 10. GitHub Actions 可行性

### 10.1 标准 runner 的硬限制

GitHub 标准 Linux runner（2026-10-28 文档）：

| 项目 | 公开仓库 | 私有仓库 Free |
|---|---:|---:|
| CPU | 4 vCPU | 2 vCPU |
| RAM | 16 GiB | 8 GiB |
| SSD | 14 GiB | 14 GiB |
| 单 job 超时 | 6 小时 | 6 小时 |

标准 runner 用于完整 `zig-bootstrap` 的问题是：

1. **14 GiB 磁盘不够跑双 LLVM 构建 + Zig**；
   - 可以删除预装 Android SDK、.NET、GHC、CodeQL 等，腾出 20–30 GiB；
   - 但仍然紧张。
2. **6 小时超时**；4 核跑完整 bootstrap 很可能接近或超过上限。
3. **artifact 配额**：Free 计划 artifact 存储按表为 500 MiB；压缩后的静态前缀可能
   几百 MiB 到 1 GiB+，容易超限。Release asset 单文件上限 2 GiB，更适合放前缀。
4. **cache**：每仓库 10 GiB，且 7 天不用会清理；不适合作为长期发布依赖。

结论：**标准 runner 不适合从零重复构建 LLVM。** 可以作为“构建一次、上传前缀”的尝试，
但不够稳。公开仓库的标准 runner 分钟数免费；私有仓库消耗分钟配额。

### 10.2 larger runner / self-hosted

- GitHub larger runners 提供更多 CPU/RAM/磁盘（例如 16 核 / 64 GiB / 150 GiB 量级），
  但只对 GitHub Team / Enterprise 组织开放，并且计费。
- 更实际的是 self-hosted runner 或临时云主机：
  - 16–32 核、64 GiB、200 GiB SSD；
  - 跑一次 `zig-bootstrap`；
  - 把 `out/x86_64-linux-musl-baseline/` 压缩保存。
  - self-hosted runner 不受 GitHub-hosted 的 6 小时上限，适合这种长构建。
- 在这台 12 核 / 11 GiB 机器上也可以跑，但要限并发并准备外接盘；笔记本更合适。

### 10.3 推荐流水线

```text
一次性：
  zig-bootstrap 0.15.2 -> out/x86_64-linux-musl-baseline/
  -> tar -cJf 或 zstd -19
  -> Release asset / 对象存储

每次发版：
  下载静态前缀
  -> cmake -DZIG_STATIC=ON ...
  -> cmake --build
  -> 打包 bin/zig + lib/zig
```

不要每次发版都重新编 LLVM。LLVM 构建是“一次性基础设施”，不是 Zig 增量构建的一部分。

---

## 11. 检查清单

- [ ] `git checkout 0.15.2`（`zig-bootstrap`，不是 master）
- [ ] `./build x86_64-linux-musl baseline`
- [ ] 确认 `out/x86_64-linux-musl-baseline/lib/libLLVM*.a`、`libclang*.a`、`liblld*.a`
      齐全
- [ ] 确认 `libz.a`、`libzstd.a` 存在
- [ ] 不要求前缀里有 `libc++.a`；使用 `-Duse-zig-libcxx`
- [ ] `cmake -DZIG_STATIC=ON -DZIG_TARGET_TRIPLE=x86_64-linux-musl ...`
- [ ] `file` 显示 statically linked，`ldd` 显示 not a dynamic executable
- [ ] 打包时同时带 `bin/zig` 与 `lib/zig`
- [ ] 把静态前缀存档，后续发版复用

---

## 12. 参考锚点

源码：

- `work/zig-src/src/introspect.zig`
  - `testZigInstallPrefix`
  - `findZigLibDirFromSelfExe`
  - `resolvePath`
- `work/zig-src/src/main.zig`
  - `ZIG_LIB_DIR` 读取
- `work/zig-src/build.zig`
  - `installDirectory`（`lib` → `lib/zig` 或 flat `lib`）
  - `addStaticLlvmOptionsToModule`
  - `llvm_libs` / `clang_libs` / `lld_libs`
- `work/zig-src/CMakeLists.txt`
  - `ZIG_STATIC`、`ZIG_SHARED_LLVM`、`ZIG_STATIC_LLVM`
  - `ZIG_STATIC` 时追加 `-Duse-zig-libcxx`
- `work/zig-src/cmake/Findllvm.cmake`
  - 仅接受 LLVM 20.x
  - 静态模式使用 `find_library` 组件列表
- `work/zig-src/src/libs/glibc.zig`
  - `abilists_path`
  - `buildCrtFile` / `buildSharedObjects`
- `work/zig-src/src/libs/musl.zig`
  - `libc/musl/src` 编译路径
- `work/zig-src/ci/x86_64-linux-release.sh`
  - 官方发布流程的 musl + 静态前缀用法

命令：

```bash
./zig env
readelf -S work/zig-src/build/stage3/bin/zig
ldd work/zig-src/build/stage3/bin/zig
/usr/lib/llvm20/bin/llvm-config --link-static --libs
find /usr/lib/llvm20/lib -maxdepth 1 -name '*.a'
```

上游：

- `https://github.com/ziglang/zig-bootstrap`，tag `0.15.2`
- `https://ziglang.org/deps/`（预构建前缀，非稳定接口）
- `https://ziglang.org/download/`（Zig release，只有运行时 `lib/`，没有 LLVM `.a`）
