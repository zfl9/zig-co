# `native` target 与系统 libc

适用：本仓 Zig 0.15.2 fork。本文说明 `-target native` 为什么使用宿主头文件和 crt，以及
“Zig 自带 libc”覆盖到什么边界。源码按文件与函数定位，不按行号；下文描述当前源码的行为。

源码锚点：

- `lib/std/Target/Query.zig`：`isNativeCpu` / `isNativeOs` / `isNativeAbi`
- `lib/std/zig/system.zig`：`resolveTargetQuery`、`detectAbiAndDynamicLinker`
- `lib/std/zig/LibCDirs.zig`：系统 libc 与 Zig 自带 libc 的分流
- `lib/std/zig/LibCInstallation.zig`：`findNative`、`cc -E -Wp,-v`、`cc -print-file-name=crt1.o`
- `src/Compilation.zig`：`LibCDirs.detect` 调用、`getCrtPaths`、`load_host_libc` 排队
- `src/main.zig`：`NativePaths` 的触发条件
- `src/Package/Module.zig`：`ResolvedTarget` 保留 `is_native_os` / `is_native_abi`
- `src/Compilation/Config.zig`：链接模式、静态 glibc 与 native ABI 的关系
- `src/libs/glibc.zig`：自带 glibc 的 crt、stub 与 abilists
- `work/build.sh`：stage3 构建时的 target 选择

---

## 1. 结论

用户直觉中的模型是：

```text
-target native
  -> 解析成当前主机的 arch/os/abi
  -> 之后和显式 triple 走完全相同的编译/链接路径
```

Zig 当前的实际模型是：

```text
-target native
  -> 解析成当前主机的 arch/os/abi/version
  -> 同时保留“哪些字段是 native”的原始意图
  -> 该意图参与 libc 来源、系统库搜索、链接模式等策略
```

因此 `-target native` 不是纯粹的“便携符号”。它至少携带三类策略：

1. CPU 是否按本机型号/feature 检测；
2. OS 版本、glibc 版本、动态链接器是否按本机检测；
3. C ABI 是否使用本机 libc 安装（头文件、`crt*.o`、系统 `libc`）。

第三项是核心：**在 OS 段为 native 的前提下，第三段 ABI 是否显式，决定 `isNativeAbi()`
是否为真。** 只要第三段显式写了 `gnu`，即使前两段是 `native`，`isNativeAbi()` 也会变成
false，从而改走 Zig 自带 glibc 的路径。

一句话概括根本问题：

> Zig 把 target query 中的“未指定”（native）同时当成了“缺省值解析”和“使用宿主 C 运行时”
> 的策略信号；解析后的 `Target` 已经丢失这个信号，但策略仍依赖它，于是同一个具体 triple
> 会因写法不同而走不同的 libc 路径。

---

## 2. `native` 在 Zig 中的两层含义

### 2.1 Target.Query、Target 与 ResolvedTarget

Zig 的 target 处理分三层：

```text
命令行 target 字符串
    -> Target.Query           // 保留用户意图：哪些字段为 null（native）
    -> resolveTargetQuery()
         -> Target             // 具体 arch / os / abi / version
         -> is_native_os / is_native_abi   // 原始意图的布尔投影
```

`Target.Query` 的 arch/os/abi 以 `null` 表示 native：

```zig
// lib/std/Target/Query.zig
cpu_arch: ?Target.Cpu.Arch = null,   // null = native
os_tag: ?Target.Os.Tag = null,       // null = native
abi: ?Target.Abi = null,             // null = native C ABI when os_tag is native
```

`resolveTargetQuery()` 会把这些字段填成具体值，例如：

```text
native
  -> x86_64-linux.<宿主内核版本范围>-gnu.<宿主 glibc 版本>
```

但解析后的 `Target` 已经看不出用户当初写的是 `native` 还是显式 triple。因此编译器必须
额外保留原始 Query 的 native 信息：

```zig
// src/Package/Module.zig
pub const ResolvedTarget = struct {
    result: std.Target,
    is_native_os: bool,
    is_native_abi: bool,
    ...
};
```

`std.Build.ResolvedTarget` 则直接保留完整的 `query`：

```zig
pub const ResolvedTarget = struct {
    query: Target.Query,
    result: Target,
};
```

这就是第一层误解的来源：`zig env` 里看到的 `x86_64-linux...` 只是解析结果，不代表原始
Query 的 native 语义已经消失。

### 2.2 三个 native 字段的语义并不对称

- `cpu_arch = null` / `-mcpu native`：检测本机 CPU 型号和 feature。
- `os_tag = null`（且版本/链接器字段为 null）：检测本机 OS 版本、内核版本、glibc 版本、
  动态链接器。
- `abi = null`：当 `os_tag` 也为 null 时，不仅表示“解析成本机 ABI”，还表示**使用本机
  C 运行时的安装**。

`isNativeAbi()` 的定义非常窄：

```zig
// lib/std/Target/Query.zig
pub fn isNativeAbi(self: Query) bool {
    return self.os_tag == null and self.abi == null;
}
```

它要求 **OS 和 ABI 都为 null**。因此：

| target 写法 | is_native_os | is_native_abi | libc 来源 | 系统库搜索 |
|---|---:|---:|---|---|
| `native` | true | true | 系统 libc 安装 | 有 |
| `native-native-gnu` | true | **false** | Zig 自带 glibc | **无** |
| `x86_64-linux-gnu` | false | false | Zig 自带 glibc | **无** |
| `x86_64-linux-gnu.2.39` | false | false | Zig 自带 glibc | **无** |

这解释了为什么 `-target native-native-gnu` 也能避开系统 crt：它前两段是 native，但第三段
`gnu` 是显式的，`isNativeAbi()` 变成 false。

同时也解释了另一处差异：

- `native` / `native-native-gnu`：OS 段仍为 native，会自动检测宿主 glibc 版本；
- `x86_64-linux-gnu`：OS 段显式，glibc 版本使用默认值（x86_64 当前为 2.31），不是宿主版本；
- `x86_64-linux-gnu.2.39`：版本固定为 2.39。

因此“显式 target 就能解决”并不代表两者解析出的 `Target` 完全一样：glibc 版本、动态链接器
和系统库搜索都可能不同。

---

## 3. 系统 libc 是在哪里被选中的

### 3.1 `LibCDirs.detect` 的分流

`lib/std/zig/LibCDirs.zig`：

```zig
// If linking system libraries and targeting the native abi, default to
// using the system libc installation.
if (is_native_abi and !target.isMinGW()) {
    const libc = try arena.create(LibCInstallation);
    libc.* = LibCInstallation.findNative(.{ .allocator = arena, .target = target }) ...;
    return detectFromInstallation(arena, target, libc);
}
```

注意：只有 `link_libc == true` 时才会走到这里。在 Linux 上，不链接 libc 的 Zig 程序不会
因为 native 就自动加载系统 libc；真正触发系统头文件/crt 的是“native ABI + 链接 libc”的组合。
显式 `--libc` 的优先级更高，会在该分支之前直接使用指定的安装。

`findNative()` 在 Linux 上会执行宿主 C 编译器（默认 `cc`，可由 `CC` 覆盖）：

```text
cc -E -Wp,-v -xc /dev/null          // 找系统 include 目录
cc -print-file-name=crt1.o          // 找系统 crt 目录
```

`crt1.o` 是 glibc 包提供的文件，不是 gcc 包提供的；`cc -print-file-name=crt1.o` 只是向
编译器询问 glibc 把它安装在哪里。crt 的 section 形状随发行版和 glibc/gcc 版本变化，
某个文件能否被链接器处理是链接器能力问题，不是 libc 来源策略问题。拿到 `libc_installation`
后，后续会：

- 编译 C 代码时使用系统的 `include_dir` / `sys_include_dir`；
- 链接时从系统 `crt_dir` 按链接模式加载 `crt1.o` / `Scrt1.o`、`crti.o`、`crtn.o` 等；
- 通过 `load_host_libc` 加载系统 libc 及其配套库；
- `Compilation.getCrtPaths()` 使用 `libc_installation.resolveCrtPaths()`，而不是 Zig 自己
  构建的 crt。

如果宿主 C 编译器不可用，`findNative` 的若干错误会回退到 `detectFromBuilding`（前提是
`canBuildLibC(target)`）。因此 `native` 的 libc 来源是“优先系统安装；宿主 C 工具链不可用
且可以自带时回退自带”，不是无条件使用系统安装。

### 3.2 显式 ABI 的 Zig 自带路径

当 `is_native_abi == false` 且 `canBuildLibC(target)` 为真时，会落到：

```zig
if (std.zig.target.canBuildLibC(target)) {
    return detectFromBuilding(arena, zig_lib_dir, target);
}
```

于是使用：

- `lib/libc/include/x86-linux-gnu`
- `lib/libc/include/generic-glibc`
- `lib/libc/include/any-linux-any`
- `src/libs/glibc.zig` 现场构建的 `crt1.o` / `Scrt1.o` / `libc_nonshared.a`
- 基于 abilists 生成的带版本符号的 libc stub

这才是“Zig 自带 libc 路径”。

### 3.3 同一个具体 triple，可以有两套链接输入

以 glibc 2.39 的宿主为例：

```text
-target native
  解析结果：x86_64-linux-gnu.2.39
  策略：系统 libc 头文件 / 系统 crt / 系统库搜索

-target x86_64-linux-gnu.2.39
  解析结果：x86_64-linux-gnu.2.39
  策略：Zig 自带 glibc 头/crt/stub / 不搜索系统库
```

这直接违背了“target 决定目标事实，之后路径一致”的直觉。它不是 target 解析算法的差异，
而是原始 Query 的 native 标记在参与策略。

---

## 4. `is_native_abi` 还管着系统非 libc 库

`src/main.zig` 中的 `NativePaths` 检测：

```zig
if (create_module.sysroot == null and
    resolved_target.is_native_os and resolved_target.is_native_abi and
    create_module.want_native_include_dirs)
{
    var paths = std.zig.system.NativePaths.detect(...);
    ...
}
```

`want_native_include_dirs` 在 `zig cc` 模式或存在未解析的 `-l` 名称时置位。因此：

- `native`：系统 libc + 系统库搜索（`-lz`、`-lzstd`、`-lxml2` 等）；
- `native-native-gnu`：Zig 自带 libc，但**系统库搜索也被关掉**；
- `x86_64-linux-gnu`：同上。

在 Linux 上的行为：

```text
native              -lc -lz 成功
native-native-gnu   -lc -lz 失败：unable to find dynamic system library 'z'
x86_64-linux-gnu    -lc -lz 失败
```

这也是为什么把构建 target 一律改成显式 ABI 不是等价替换：系统非 libc 库的搜索会一起关掉。
需要这些库时，只能额外给 `-L`（或 `zig build` 的 `--search-prefix`）等路径。

另外，`is_native_abi` 还被 `src/Compilation/Config.zig` 用来判断：

- native glibc 默认动态链接；
- 只有 native 才允许某些静态 glibc 组合；
- 显式 glibc target 会报 `libc of the specified target requires dynamic linking`。

所以它不是“libc 来源”一个用途，而是渗到了链接模式、静态链接、系统库搜索多个策略里。

---

## 5. Zig 为什么故意使用系统 libc

因为 Zig 的目标之一是 **drop-in C 工具链**，尤其是 `zig cc`：

- 在宿主机上作为 `cc` 使用时，最好和系统 gcc/clang 行为一致；
- 使用发行版打过补丁的 glibc 头文件；
- 使用系统 `crt1.o`，包括发行版的启动/加固配置；
- 能链接系统预编译库，并和宿主 glibc 版本/符号集匹配；
- 能用系统的静态 `libc.a`；
- 不必假设用户想要 Zig 的 glibc 版本。

所以上游的设计语义是：

```text
-target native
  = “按本机 C 工具链的方式工作”
  而不是
  = “把 host 解析成具体 triple，然后走和交叉编译完全相同的 hermetic 路径”
```

显式 glibc target 才是“我知道目标是什么，按 Zig 自带 libc 构建”的语义。

从“可复现构建”角度看，这个默认值确实反直觉；从“native 兼容宿主”角度看，它是有意为之。
因此这是语义选择，不是简单的 bug；其可复现性边界见 §6.2。

---

## 6. “Zig 自带 libc”的边界

### 6.1 编译期自带，运行期仍用宿主 glibc

Zig 自带的不是一整套可独立运行的用户态 glibc，而是：

- glibc 头文件；
- 启动对象 `crt1.o` / `Scrt1.o` 的源码并现场编译；
- abilists 和版本化符号 stub；
- `libc_nonshared.a`；
- 链接时用这些 stub 生成一个只含符号版本的 `libc.so.6` 占位库。

最终生成的动态可执行文件**运行时仍然加载宿主机的 `libc.so.6` 和动态链接器**。因此
“Zig 自带 libc”准确说是：

> 编译期使用 Zig 的 glibc 头文件、crt 和符号集；运行期仍使用宿主 glibc。

如果目标是真正脱离宿主 libc，需要：

- 用 musl 静态链接，或
- 自己提供静态 glibc/完整 sysroot，或
- 控制动态链接器和所有依赖库。

这不是改一个 target 解析就能完成的。

另外，CMake 里的 `zigcpp`（`src/*.cpp`）仍然由宿主编译器编译，它用的系统 glibc 头文件
和符号不会因为 Zig 换 libc 而改变。所以 stage3 构建也不是完全 hermetic。

### 6.2 版本与可复现性边界

Zig 0.15.2 自带 glibc 的 abilists 最高到 **2.42**。目标版本更高时（例如在 glibc 2.44 的
宿主上使用 `native-native-gnu`，或显式写 `.2.44`），`src/libs/glibc.zig` 生成 stub 时会
警告并回退到 2.42，不会因版本过高直接失败；但 2.43/2.44 新增 API 不可用。

`work/build.sh` 在 gcc 主版本 >= 16 时固定 `.2.39`，比 2.42 更保守；这也意味着宿主 gcc
编译出的 C++ 目标文件若引用更新的符号，仍可能因 stub 缺少对应符号而链接失败。

即使使用 `native-native-gnu`（OS 段 native、libc 用 Zig 自带），仍然存在：

- 宿主 glibc 版本不同 → 自动检测出的 target glibc 版本不同；
- 宿主 gcc 编译的 `zigcpp` 目标文件 → 仍使用宿主头文件和符号；
- 运行期仍加载宿主 `libc.so.6` / 动态链接器；
- 非 libc 系统库仍来自宿主（需要时由 `-L` 等路径提供）。

所以这能解决“构建时混入系统 crt/头文件”的问题，但不能单独实现“跨机器 bit-identical”。
若目标是后者，需要固定 glibc 版本、固定动态链接器、让 C++ 桥也走 Zig/clang，并控制系统库。

---

## 7. 根本问题

一句话：

> Zig 把 Target Query 里的“native”从“缺省值解析”升级成了“使用宿主 C 运行时/系统库”的策略
> 信号，而解析后的 `Target` 已经丢失了这个信号。

具体表现：

1. `is_native_abi` 同时承担“ABI 是否固定”和“是否使用系统 libc 安装”两个职责；
2. `NativePaths` 又复用同一个布尔值，导致“固定 ABI 但仍想搜索宿主非 libc 库”无法表达；
3. `src/Compilation/Config.zig` 还用它决定链接模式和静态 glibc 规则；
4. 同一个具体 triple 可以因写法不同而对应不同的 C 运行时路径。

概念上可以拆成三个独立维度：

```text
1. Target facts
   arch / os / abi / os version / glibc version

2. Libc source
   system installation / Zig bundled / explicit --libc

3. Native library search
   on / off / explicit search prefix
```

当前 Query 把后两者折叠进 native 标记：`is_native_abi` 参与 libc 来源判断，并与
`is_native_os` 一起决定是否搜索系统库；`LibCDirs.detect` 的 native 分支只看这一个布尔值。
用户的直觉——“target 决定目标事实，其他路径应该一致”——在“target facts”层面是对的；
当前设计在“target facts”之外又塞入了“宿主集成策略”。

---

## 8. 静态链接边界

当前行为：

```text
native                -lc -static 成功（宿主提供静态 libc.a 时）
x86_64-linux-gnu.2.39 -lc -static 失败：libc of the specified target requires dynamic linking
```

`native` 的静态链接会使用系统 `libc.a`；显式 glibc target 的静态链接在
`src/Compilation/Config.zig` 中被拒绝。Zig 自带 glibc 不提供 `libc.a`，因此“Zig 自带
glibc”路径无法满足 glibc 静态链接：要么回退系统 libc，要么明确拒绝，不能静默生成一个
不符合 `-static` 语义的二进制。

---

## 9. 现有可用选项

在现有 Zig 语义下：

- **想要 Zig 自带头/crt**：用 `-target native-native-gnu` 或
  `-target x86_64-linux-gnu.<version>`。
  - `native-native-gnu` 会自动检测宿主 glibc 版本，通常比不带版本后缀的 `x86_64-linux-gnu`
    更合适；后者默认 glibc 2.31。
  - 两者都会关掉系统非 libc 库搜索，需要额外 `-L`（或 `zig build` 的 `--search-prefix`）。
- **想要 native 宿主集成**：用 `-target native`，并接受系统 libc 头/crt。
- **想要固定链接期的 glibc 版本**：显式写 `x86_64-linux-gnu.2.39` 之类，并自己管理系统库路径。
- **想要真正不依赖宿主 libc**：考虑 musl 静态目标，而不是只改 glibc target；同时还要处理
  C++ 桥、LLVM 等宿主依赖。
- **想要指定某套 libc 安装**：用 `--libc`，它的优先级高于 native 推断和 Zig 自带路径。

`work/build.sh` 按 gcc 主版本选择 stage3 的 target：

```text
gcc >= 16  -> -DZIG_TARGET_TRIPLE=x86_64-linux-gnu.2.39 -DZIG_TARGET_MCPU=x86_64
否则       -> 不传 target，按 native 推断
```

这是构建脚本层的代理，不是通用语义：

- 它决定 stage3 自身的构建目标；用户代码不传 `-target` 时仍走 native 查询，不会自动
  沿用构建 stage3 时写的 `.2.39`；
- gcc 主版本与 glibc/crt 的实际性质不一一对应；
- 硬编码 `x86_64` 和 `.2.39` 不能跨架构/发行版；
- 在 Ubuntu 上强制显式 target 会丢掉 native 系统库搜索。
