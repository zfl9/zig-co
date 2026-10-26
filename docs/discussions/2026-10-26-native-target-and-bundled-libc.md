# `native` target 与系统 libc：为什么 `-target native` 会使用宿主头文件和 crt

日期：2026-10-26。状态：**调研记录，未决**。本文只沉淀当前源码与实测结论，不改源码、
不改 `work/build.sh`，也不把任何方案定为实施项。后续是否处理由维护者决定。

调研对象：本仓 `work/zig-src`（Zig 0.15.2 fork）。行号是当前工作树的时点读数，会随源码漂移；
定位时优先看函数名与代码形状。

关联锚点：

- `lib/std/Target/Query.zig`：`isNativeCpu` / `isNativeOs` / `isNativeAbi`
- `lib/std/zig/system.zig`：`resolveTargetQuery`、`detectAbiAndDynamicLinker`
- `lib/std/zig/LibCDirs.zig`：系统 libc 与 Zig 自带 libc 的分流
- `lib/std/zig/LibCInstallation.zig`：`findNative`、`cc -E -Wp,-v`、`cc -print-file-name=crt1.o`
- `src/Compilation.zig`：`LibCDirs.detect` 调用、glibc crt 与共享库 stub 的排队、`getCrtPaths`
- `src/main.zig`：`NativePaths` 的触发条件
- `src/Compilation/Config.zig`：LLD 选择、链接模式与 native ABI 的关系
- `src/link/Elf/Atom.zig`：自研 ELF 链接器的 `unhandled relocation type` 报文
- `work/build.sh`：当前按 gcc 主版本选择 target 的构建入口

---

## 1. 结论先行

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

第三项是本文的核心：**第三段 ABI 不是单纯的 ABI 名字，而是“ABI 是否由用户固定”的开关。**
只要第三段显式写了 `gnu`，即使前两段是 `native`，`isNativeAbi()` 也会变成 false，从而改走
Zig 自带 glibc 的路径。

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

`Target.Query` 的字段以 `null` 表示 native：

```zig
// lib/std/Target/Query.zig
cpu_arch: ?Target.Cpu.Arch = null,   // null = native
os_tag: ?Target.Os.Tag = null,       // null = native
abi: ?Target.Abi = null,             // null = native ABI
```

`resolveTargetQuery()` 会把这些字段填成具体值，例如：

```text
native
  -> x86_64-linux.5.10...6.16-gnu.2.39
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
- `os_tag = null`：检测本机 OS 版本、内核版本、glibc 版本、动态链接器。
- `abi = null`：不仅表示“解析成本机 ABI”，还表示**使用本机 C 运行时的安装**。

`isNativeAbi()` 的定义非常窄：

```zig
// lib/std/Target/Query.zig:381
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

- `native` / `native-native-gnu`：OS 段仍为 native，会自动检测宿主 glibc 版本（例如 2.39）；
- `x86_64-linux-gnu`：OS 段显式，glibc 版本使用默认值（x86_64 当前为 2.31），不是宿主版本；
- `x86_64-linux-gnu.2.39`：版本固定为 2.39。

因此“显式 target 就能解决”并不代表两者解析出的 `Target` 完全一样：glibc 版本、动态链接器
和系统库搜索都可能不同。

---

## 3. 系统 libc 是在哪里被选中的

### 3.1 `LibCDirs.detect` 的分流

`lib/std/zig/LibCDirs.zig:37`：

```zig
// If linking system libraries and targeting the native abi, default to
// using the system libc installation.
if (is_native_abi and !target.isMinGW()) {
    const libc = try arena.create(LibCInstallation);
    libc.* = LibCInstallation.findNative(.{ .allocator = arena, .target = target }) ...;
    return detectFromInstallation(arena, target, libc);
}
```

注意：只有 `link_libc == true` 时才会走到这里。没有 `-lc` 的 Zig 程序不会因为 native 就
自动加载系统 libc；真正触发系统头文件/crt 的是“native ABI + 链接 libc”的组合。

`findNative()` 在 Linux 上会执行宿主编译器：

```text
cc -E -Wp,-v -xc /dev/null          // 找系统 include 目录
cc -print-file-name=crt1.o          // 找系统 crt 目录
```

相关位置：`LibCInstallation.zig:167`、`:230`、`:443`、`:585`。

拿到 `libc_installation` 后，后续会：

- 编译 C 代码时使用系统的 `include_dir` / `sys_include_dir`；
- 链接时从系统 `crt_dir` 加载 `crt1.o`、`crti.o`、`crtn.o`；
- 通过 `load_host_libc` 链接系统 libc；
- `Compilation.getCrtPaths()` 使用 `libc_installation.resolveCrtPaths()`，而不是 Zig 自己
  构建的 crt。

### 3.2 显式 ABI 的 Zig 自带路径

当 `is_native_abi == false` 时，会落到：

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

`src/main.zig:3941`：

```zig
if (create_module.sysroot == null and
    resolved_target.is_native_os and resolved_target.is_native_abi and
    create_module.want_native_include_dirs)
{
    var paths = std.zig.system.NativePaths.detect(...);
    ...
}
```

因此：

- `native`：系统 libc + 系统库搜索（`-lz`、`-lzstd`、`-lxml2` 等）；
- `native-native-gnu`：Zig 自带 libc，但**系统库搜索也被关掉**；
- `x86_64-linux-gnu`：同上。

当前工作树上的实测结果：

```text
native              -lz 成功
native-native-gnu   -lz 失败：unable to find dynamic system library 'z'
x86_64-linux-gnu    -lz 失败
```

这解释了为什么不能简单地把 `work/build.sh` 里的 target 全部改成显式 ABI：Arch 上 LLVM
库路径由 CMake 显式传入，问题被掩盖了；Ubuntu 上 `z/zstd/xml2` 会找不到。

另外，`is_native_abi` 还被 `Compilation/Config.zig` 用来判断：

- native glibc 默认动态链接；
- 只有 native 才允许某些静态 glibc 组合；
- 显式 glibc target 会报 `libc of the specified target requires dynamic linking`。

所以它不是“libc 来源”一个用途，而是渗到了链接模式、静态链接、系统库搜索多个策略里。

---

## 5. `crt1.o` / `.sframe` 的事实核对

历史构建指南里记录过 Arch + gcc 16 的 `crt1.o` 链接失败。核对后需要区分几件事：

1. **`crt1.o` 是 glibc 包提供的，不是 gcc 包提供的。**
   `gcc -print-file-name=crt1.o` 只是告诉你 glibc 把它安装在哪里；用 gcc 主版本判断 crt
   是否带 `.sframe` 并不可靠。

2. **Arch glibc 2.44 的 `crt1.o` 确实带特殊 section。**
   从 Arch 官方 glibc 2.44 包抽出的 `/usr/lib/crt1.o`：

   ```text
   .sframe          LOOS+0xffffff4
   .rela.sframe     3 个 R_X86_64_PC64，目标都是 .text
   ```

   这是 SFrame 栈回溯用的 section，不是普通 `.eh_frame`。

3. **历史错误文本更像自研 ELF 链接器，而不是 LLD。**
   `fatal linker error: unhandled relocation type R_X86_64_PC64` 与
   `src/link/Elf/Atom.zig:522` 的格式完全一致。

4. **当前 fork 已强制 LLVM 后端使用 LLD。**
   `src/Compilation/Config.zig:439`：

   ```zig
   if (use_llvm) break :b true;
   ```

   用 Arch glibc 2.44 的 `crt1.o` 单独跑当前 `./zig ld.lld`（LLD 20.1.8）做最小链接，
   可以成功。因此如果当前仍看到该错误，需要先确认跑的是不是当前 stage3，而不是旧
   stage3 / 旧 zig2 / 自研链接器构建。

   这条结论只覆盖一次最小链接验证，不等于“LLD 对所有 SFrame 形状都完全正确”；要下最终
   结论，仍应在真实 Arch 环境跑完整 stage3 构建并检查产物。

无论 LLD 是否能容忍，系统 crt 仍然不应成为可复现构建的默认输入。这里的事实核对是为了
避免把“链接器能力”与“libc 来源策略”混为一谈。

---

## 6. Zig 为什么故意使用系统 libc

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

显式 target 才是“我知道目标是什么，按 Zig 自带 libc 做可复现构建”的语义。

从“可复现构建”角度看，这个默认值确实反直觉；从“native 兼容宿主”角度看，它是有意为之。
因此这是语义选择，不是简单的 bug。

---

## 7. “Zig 自带 libc”也不是完全的“不用系统 libc”

需要澄清边界。Zig 自带的不是一整套可独立运行的用户态 glibc，而是：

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

另外，CMake 里的 `zigcpp`（`src/*.cpp`）仍然是宿主编译器编译的，它用的系统 glibc 头文件
和符号不会因为 Zig 换 libc 而改变。所以 stage3 构建也不是完全 hermetic。

Zig 0.15.2 自带 glibc 的 abilists 最高到 **2.42**。宿主是 2.44 时，glibc 共享库生成会
警告并用 2.42 stub，不会失败；但 2.43/2.44 新 API 不可用。当前构建脚本固定 `.2.39` 更保守，
但也意味着宿主 gcc 编译出的 C++ 目标文件若引用更新符号，仍可能缺符号。

---

## 8. 根本问题

一句话：

> Zig 把 Target Query 里的“native”从“缺省值解析”升级成了“使用宿主 C 运行时/系统库”的策略
> 信号，而解析后的 `Target` 已经丢失了这个信号。

具体表现：

1. `is_native_abi` 同时承担“ABI 是否固定”和“是否使用系统 libc 安装”两个职责；
2. `NativePaths` 又复用同一个布尔值，导致“固定 ABI 但仍想搜索宿主非 libc 库”无法表达；
3. `Compilation/Config.zig` 还用它决定链接模式和静态 glibc 规则；
4. 同一个具体 triple 可以因写法不同而对应不同的 C 运行时路径。

你的直觉——“target 决定目标事实，其他路径应该一致”——在“target facts”层面是对的；
当前设计在“target facts”之外又塞入了“宿主集成策略”。

---

## 9. 要符合直觉，正确的设计方向

### 9.1 拆成三个独立维度

```text
1. Target facts
   arch / os / abi / os version / glibc version

2. Libc source
   system installation / Zig bundled / explicit --libc

3. Native library search
   on / off / explicit --search-prefix
```

理想的语义：

```text
-target native
  -> 只负责解析 host 的 arch/os/abi/版本
  -> 不再隐含“必须使用系统 libc”

libc 来源由独立选项决定：
  --libc=...            显式指定，最高优先级
  -fbundled-libc        使用 Zig 自带 glibc
  -fsystem-libc         使用系统 libc 安装
```

或者更贴近上游兼容性的设计：

```text
-target native 默认仍可保持 system libc（为了 zig cc 的 drop-in 兼容）
但提供独立的 -fbundled-libc / --libc-source=bundled，
让用户显式选择“native 目标 + Zig libc”
```

这样：

- `-target native -fbundled-libc`：本机 arch/os/版本 + Zig 头/crt；
- `-target native-native-gnu`：现有写法，但不再因为第三段而顺带关掉系统库搜索；
- `-target x86_64-linux-gnu.2.39`：完全固定的交叉目标；
- `-target native`：保持上游的 host 集成语义。

### 9.2 需要动的策略点（未实施）

如果将来决定处理，建议按策略层而不是 target 解析层改：

1. `LibCDirs.detect` 接受 `libc_source` 策略，而不是只看 `is_native_abi`；
2. `Compilation` 单独传这个策略；
3. `NativePaths` 的条件从 `is_native_os && is_native_abi` 改为独立的
   `native_library_paths` 策略；
4. 静态链接显式回退系统 libc，或明确拒绝，因为 Zig 自带 glibc 没有 `libc.a`；
5. `--libc` 保持最高优先级；
6. 全量重建一次 zig2，因为 stage3 自己是由 zig2 链接的，`zig2` 内部的 `LibCDirs` 也必须
   更新；只增量构建 stage3 不会改变 zig2 找 libc 的行为。

### 9.3 静态链接边界

当前行为：

```text
native                -lc -static 成功
x86_64-linux-gnu.2.39 -lc -static 失败：libc of the specified target requires dynamic linking
```

如果“永远使用 Zig 自带 libc”成为默认策略，必须明确：

- 静态链接回退系统 libc；或
- 明确拒绝 native glibc 静态链接，并说明 Zig 0.15.2 不带静态 glibc。

不能静默生成一个不符合 `-static` 语义的二进制。

### 9.4 可复现性边界

即使改成“native + Zig 自带 glibc”，仍然存在：

- 宿主 glibc 版本不同 → 自动检测出的 target glibc 版本不同；
- 宿主 gcc 编译的 `zigcpp` 目标文件 → 仍使用宿主头文件和符号；
- 运行期仍加载宿主 `libc.so.6` / 动态链接器；
- 非 libc 系统库仍来自宿主。

所以这能解决“构建时混入系统 crt/头文件”的问题，但不能单独实现“跨机器 bit-identical”。
若目标是后者，还需要固定 glibc 版本、固定动态链接器、让 C++ 桥也走 Zig/clang，并控制系统库。

---

## 10. 现有可用选项

在现有 Zig 语义下：

- **想要 Zig 自带头/crt**：用 `-target native-native-gnu` 或 `-target x86_64-linux-gnu.<version>`。
  - `native-native-gnu` 会自动检测宿主 glibc 版本，比不带版本后缀的 `x86_64-linux-gnu` 更好；
    后者默认 glibc 2.31。
  - 两者都会关掉系统非 libc 库搜索，需要额外 `-L` / `--search-prefix`。
- **想要 native 宿主集成**：用 `-target native`，并接受系统 libc 头/crt。
- **想要固定可复现的 glibc 版本**：显式写 `x86_64-linux-gnu.2.39` 之类，并自己管理系统库路径。
- **想要真正不依赖宿主 libc**：考虑 musl 静态目标，而不是只改 glibc target；同时还要处理
  C++ 桥、LLVM 等宿主依赖。

`work/build.sh` 当前按 gcc 主版本选择 target 的做法只是构建脚本层的代理，不是通用语义：

- 它只影响 stage3 自己怎么被链接，不影响 stage3 之后编译用户代码时的 native 行为；
- gcc 主版本与 glibc/crt 的实际性质不一一对应；
- 硬编码 `x86_64` 和 `.2.39` 不能跨架构/发行版；
- 在 Ubuntu 上强制显式 target 会丢掉系统库搜索。

---

## 11. 调研期间的验证记录

环境：Ubuntu 24.04 / gcc 14 / glibc 2.39；Arch 数据来自官方 glibc 2.44 包中抽出的
`crt1.o`。

已观察到的现象：

1. `-target native` 的链接行使用
   `/usr/lib/gcc/x86_64-linux-gnu/14/../../../x86_64-linux-gnu/crt1.o`；
2. `-target x86_64-linux-gnu` / `native-native-gnu` 使用 Zig cache 中的 `crt1.o`；
3. `native-native-gnu` 与 `x86_64-linux-gnu` 下 `-lz` 找不到系统库；
4. 调研期间用临时探针让 native GNU 走 Zig 自带 libc 后：
   - 链接行改用 Zig cache 的 `crt1.o`；
   - `-lz` 仍能解析到 `/usr/lib/x86_64-linux-gnu/libz.so`；
   - `zig cc -###` 显示 bundled glibc include 在 `/usr/include` 之前；
   - 程序能正常编译运行；
5. Arch glibc 2.44 `crt1.o` 的 LLD 最小链接成功；旧错误文本与自研链接器报文格式一致。

临时探针与产物已回退/清理，没有把验证性改动留在源码树中。上述第 4 条说明“拆开 libc
来源与系统库搜索”在技术上可行，但不等于已经决定实施。

---

## 12. 待决问题

后续若要处理，需要先回答：

1. `-target native` 的默认语义要不要从“宿主 C 集成”改为“Zig 自带 libc”？
2. 如果默认不改，是否增加显式的 `-fbundled-libc` / `--libc-source=bundled`？
3. 固定 ABI 时（例如 `native-native-gnu`）是否仍应搜索宿主非 libc 库？
4. `-static` 是回退系统 libc，还是明确拒绝 native glibc 静态链接？
5. 是否把“native 链接输入不含系统 `crt1.o`”做成构建/测试门？
6. 是否需要在真实 Arch 上跑完整 stage3 构建，以确认 SFrame 在当前 LLD 路径下的最终行为？
7. 是否接受“编译期自带 libc、运行期仍用宿主 glibc”这一边界，还是要把 musl/静态链接
   作为真正的 hermetic 方案？

在这些问题有结论前，保持现状是合理的：当前默认行为是上游 native 语义，显式 target 仍可
作为用户侧的规避手段。
