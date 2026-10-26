# C/C++ 优化级别映射修正提案

日期：2026-10-26。状态：**已实施**（`src/Compilation.zig` ＋ `src/main.zig` ＋ 新门
`work/tools/check-c-opt-flags.sh`；落地决定见文末「实施记录」）。

调研对象：本仓 `work/zig-src`（Zig 0.15.2 fork，内置 Clang/LLD 20.1.8）。
行号是当前工作树的时点读数，会随源码漂移；实现时以函数名和代码形状为准。

关联结论：
- `src/Compilation.zig` 的 `addCCArgs`
- `src/main.zig` 的 `ClangArgIterator` 的 `.optimize` 分支
- `src/link/Lld.zig` 的链接参数生成
- `lib/std/Build/Module.zig` 的 build 参数生成

---

## 1. 结论先行

本提案只改两处编译器源码，不改链接器：

1. `src/Compilation.zig`：`ReleaseFast` 的 C/C++ 编译从 `-O2` 改为 `-O3`。
2. `src/main.zig`：`zig cc` / `zig c++` 把用户原始的 `-O...` 继续转发给 Clang，避免
   `-O1/-O2/-Ofast/-Og/-Oz` 被粗粒度 `OptimizeMode` 升级或降级。

修改后的行为：

| 输入 | C/C++ 编译最终 flag |
|---|---|
| `zig cc -O1` | `-O1` |
| `zig cc -O2` | `-O2` |
| `zig cc -O3` | `-O3` |
| `zig cc -Ofast` | `-Ofast` |
| `zig cc -Og` | `-Og` |
| `zig cc -Os` | `-Os` |
| `zig cc -Oz` | `-Oz` |
| `zig cc -O4` | `-O3`（见 §4.2 的归一化说明） |
| `zig build-exe -OReleaseFast` 的 C/C++ 文件 | `-O3` |
| `zig build-exe -OReleaseSafe` 的 C/C++ 文件 | `-O2`（保持现状） |
| `zig build-exe -OReleaseSmall` 的 C/C++ 文件 | `-Os`（保持现状） |
| `zig build-exe -ODebug` 的 C/C++ 文件 | `-O0`（保持现状） |

链接阶段保持原样：ELF `ReleaseFast` 已经是 `-O3`，带 LTO 时已经是 `--lto-O3`。本提案不扩大为“链接/LTO 精确跟随数字 `-O`”。

---

## 2. 现状与证据

### 2.1 `zig cc -O3` 先被折叠成 `ReleaseFast`

`src/main.zig` 的 `.optimize` 分支（约 2190-2210 行）：

```zig
.optimize => {
    // Alright, what release mode do they want?
    const level = if (it.only_arg.len >= 1 and it.only_arg[0] == 'O') it.only_arg[1..] else it.only_arg;
    if (mem.eql(u8, level, "s") or
        mem.eql(u8, level, "z"))
    {
        mod_opts.optimize_mode = .ReleaseSmall;
    } else if (mem.eql(u8, level, "1") or
        mem.eql(u8, level, "2") or
        mem.eql(u8, level, "3") or
        mem.eql(u8, level, "4") or
        mem.eql(u8, level, "fast"))
    {
        mod_opts.optimize_mode = .ReleaseFast;
    } else if (mem.eql(u8, level, "g") or
        mem.eql(u8, level, "0"))
    {
        mod_opts.optimize_mode = .Debug;
    } else {
        try cc_argv.appendSlice(arena, it.other_args);
    }
},
```

关键点：`-O1/-O2/-O3/-O4/-Ofast` 都设置 `ReleaseFast`，但原始参数**不会**进入 `cc_argv`。
因此 `addCCArgs` 只能看到四个粗粒度模式，看不到用户到底要的是 O1、O2 还是 O3。

### 2.2 `ReleaseFast` 被映射成 `-O2`

`src/Compilation.zig` 的 `addCCArgs`（约 7229-7254 行）：

```zig
switch (mod.optimize_mode) {
    .Debug => {
        try argv.append("-O0");
    },
    .ReleaseSafe => {
        try argv.append("-O2");
    },
    .ReleaseFast => {
        // Here we pass -O2 rather than -O3 because ...
        try argv.append("-O2");
    },
    .ReleaseSmall => {
        try argv.append("-Os");
    },
}
```

注释原文明确写了这是**有意选择**，不是漏写：

> Here we pass `-O2` rather than `-O3` because ... Zig has better detection and prevention
> of undefined behavior, so `-O3` is safer for Zig code than it is for C code.

本提案要改变这条产品决策，因此实现时必须同时改写这段注释，不能只改 flag。

### 2.3 build API 也走同一条路

`lib/std/Build/Module.zig`（约 579-585 行）把 build 模式转成：

```zig
.ReleaseFast => zig_args.appendAssumeCapacity("-OReleaseFast"),
```

所以 `zig build` 使用 `.ReleaseFast` 的 C/C++ 源文件，同样会经过 `addCCArgs`，最终落到 `-O2`。

### 2.4 当前实测

当前编译器：

```sh
zig cc -### -c probe.c
```

在不同级别下，Clang `-cc1` 行中的最终优化 flag：

| 输入 | 实际传给 Clang |
|---|---|
| `-O0` | `-O0` |
| `-O1` | `-O2` |
| `-O2` | `-O2` |
| `-O3` | `-O2` |
| `-O4` | `-O2` |
| `-Ofast` | `-O2` |
| `-Og` | `-O0` |
| `-Os` | `-Os` |
| `-Oz` | `-Os` |

对同一份非平凡 C 文件分别用 `-O1/-O2/-O3` 编译，得到的 `.o` SHA-256 完全相同；结合 §4.4 的缓存键组成，可以确认当前不仅 flag 相同，缓存键也相同：

```text
d53fd93c... opt_o1.o
d53fd93c... opt_o2.o
d53fd93c... opt_o3.o
```

`zig build-exe root.zig app.c -OReleaseFast --verbose-cc` 的 C 编译行同样只出现 `-O2`。

### 2.5 链接阶段已经对齐

`src/link/Lld.zig`（约 895-906 行）对 ELF：

```zig
if (comp.config.lto != .none) {
    switch (comp.root_mod.optimize_mode) {
        .Debug => {},
        .ReleaseSmall => try argv.append("--lto-O2"),
        .ReleaseFast, .ReleaseSafe => try argv.append("--lto-O3"),
    }
}
switch (comp.root_mod.optimize_mode) {
    .Debug => {},
    .ReleaseSmall => try argv.append("-O2"),
    .ReleaseFast, .ReleaseSafe => try argv.append("-O3"),
}
```

所以 `ReleaseFast` 的链接阶段已经是 `-O3`（带 LTO 时还有 `--lto-O3`）。本提案不需要修改 `Lld.zig`。
这也意味着修改后的 `ReleaseFast` 在 C/C++ 编译、LTO、链接三个位置都落在 O3。

---

## 3. 目标与非目标

### 3.1 目标

1. `ReleaseFast` 的 C/C++ 编译使用 `-O3`，与 Zig 的“性能优先、关闭安全检查”语义一致。
2. `zig cc/c++ -O1/-O2/-O3/-Ofast/-Og/-Os/-Oz` 保持用户请求的精确级别，不因粗粒度模式被升级。
3. 保持 `ReleaseSafe` 的 C/C++ 编译为 `-O2`；C/C++ 没有 Zig 的运行时安全概念，保守映射合理。
4. 缓存键随不同 `-O` 级别分离，不出现不同级别共用缓存项。
5. 不改变链接阶段和 LTO 阶段的现有粗粒度映射。

### 3.2 非目标

以下差异是已知的，不在本提案范围内：

- `zig cc -O1/-O2 -flto` 的 LTO 阶段仍是 `--lto-O3`；如果要求 LTO 精确跟随数字 `-O`，需要另立提案，把原始 C 优化级别传给 `Lld.zig`。
- `zig cc -O0/-Og -flto` 没有显式 `--lto-O`，LLD 默认 LTO 级别是 2。
- `zig cc -O1/-O2` 仍会因为内部 `ReleaseFast` 而定义 `-DNDEBUG`；Clang 自己不会因 `-O1/-O2` 定义它。这是既有的模式派生行为。
- `zig cc -O0/-Og` 在 ELF 链接阶段没有 `-O`，LLD 默认是 `-O1`；这不是 O0，但链接 `-O` 主要影响输出尺寸合并。
- `zig build-exe -OReleaseSafe` 的 C 编译是 `-O2`，链接/LTO 仍是 O3；这是现有分组行为。
- 不新增 `c_optimize_level` 之类的模块字段；本提案用已有的 `cc_argv` 覆盖机制解决。

---

## 4. 实现

### 4.1 修改 `src/Compilation.zig`

位置：`addCCArgs` 中的 `switch (mod.optimize_mode)`。

只改 `.ReleaseFast` 分支，并同步更新 `.ReleaseSafe` 和 `.ReleaseFast` 的注释：

```zig
.ReleaseSafe => {
    // C and C++ have no safety mode; keep Clang's conservative default.
    try argv.append("-O2");
},
.ReleaseFast => {
    // ReleaseFast promises the best code Zig can produce, so give C/C++ the
    // equivalent Clang level. Explicit -O1/-O2 requests from `zig cc` are
    // forwarded through cc_argv and override this default.
    try argv.append("-O3");
},
```

不要改 `.Debug`、`.ReleaseSmall`，也不要改 `Lld.zig`。

### 4.2 修改 `src/main.zig`

位置：`ClangArgIterator` 消费 `.optimize` 的分支。

目标：

- 已知级别仍设置对应的粗粒度 `mod_opts.optimize_mode`；
- 无论已知还是未知，都把用户原始参数放进 `cc_argv`，让它在 `addCCArgs` 生成的默认值之后生效；
- 单独把 `-O4` 归一化为 `-O3`，因为 Clang 把 `-O4` 当作 deprecated alias，直接转发会给每次 `zig cc -O4` 增加一条警告。

推荐实现：

```zig
.optimize => {
    // Alright, what release mode do they want?
    const level = if (it.only_arg.len >= 1 and it.only_arg[0] == 'O') it.only_arg[1..] else it.only_arg;
    if (mem.eql(u8, level, "s") or
        mem.eql(u8, level, "z"))
    {
        mod_opts.optimize_mode = .ReleaseSmall;
    } else if (mem.eql(u8, level, "1") or
        mem.eql(u8, level, "2") or
        mem.eql(u8, level, "3") or
        mem.eql(u8, level, "4") or
        mem.eql(u8, level, "fast"))
    {
        mod_opts.optimize_mode = .ReleaseFast;
    } else if (mem.eql(u8, level, "g") or
        mem.eql(u8, level, "0"))
    {
        mod_opts.optimize_mode = .Debug;
    }

    if (mem.eql(u8, level, "4")) {
        // Clang treats -O4 as a deprecated spelling of -O3. Forward the
        // supported spelling instead of emitting a warning on every use.
        try cc_argv.append(arena, "-O3");
    } else {
        // OptimizeMode has only four coarse levels. Forward the original
        // Clang spelling so `-O1`/`-O2`/`-Ofast`/`-Oz` are not upgraded to
        // the default flag generated by addCCArgs.
        try cc_argv.appendSlice(arena, it.other_args);
    }
},
```

实现注意：

- 原来的 `else` 分支只转发未知级别；现在改成所有级别都转发，因此不能再保留
  `else { try cc_argv.appendSlice(...); }` 的旧结构，否则已知级别仍然不会进入 `cc_argv`。
- `it.other_args` 对 `.optimize` 是单个 flag，通常是 `-O1` 这种形式。
- 如果实现者认为 `-O4` 归一化超出本次范围，也可以只做
  `try cc_argv.appendSlice(arena, it.other_args);`，但必须接受 `zig cc -O4` 出现 Clang
  deprecated 警告；推荐仍然归一化。
- 注释必须是英文，且解释“为什么需要转发”，不要写“本提案”或日期。

### 4.3 为什么顺序能保证最后一个 `-O` 生效

`addCCArgs` 末尾：

```zig
try argv.appendSlice(comp.global_cc_argv);
try argv.appendSlice(mod.cc_argv);
```

`zig cc` 的原始参数在 `global_cc_argv` 中，且 `addCCArgs` 先生成默认的 `-O3`，所以最终参数形如：

```text
-O3 ... -O1
```

Clang 取最后一个 `-O`。因此：

- `zig cc -O1`：默认 O3，随后 O1，最终 O1；
- `zig cc -O2`：最终 O2；
- `zig cc -O3`：默认 O3，随后 O3，最终 O3；
- `zig cc -Ofast`：默认 O3，随后 Ofast，最终 Ofast；
- `zig cc -Oz`：最终 Oz。

`zig build` 的 `-OReleaseFast` 不走 `ClangArgIterator`，只走 `mod.optimize_mode`，所以直接得到 `-O3`。

### 4.4 缓存

#### C 对象缓存

`src/Compilation.zig` 的 `obtainCObjectCacheManifest` 会 hash：

```zig
cache_helpers.addModule(&man.hash, owner_mod);
man.hash.addListOfBytes(comp.global_cc_argv);
man.hash.add(comp.config.link_libcpp);
```

`cache_helpers.addModule` 还包含：

```zig
hh.add(mod.optimize_mode);
...
hh.addListOfBytes(mod.cc_argv);
```

`hashCSource` 会 hash 每个 C 文件的 `extra_flags`。

修改前：`-O1/-O2/-O3` 都被消费，`global_cc_argv` 为空，`optimize_mode` 都是 `ReleaseFast`，所以缓存键相同，出现不同 opt level 共用缓存项。

修改后：原始 `-O` 进入 `global_cc_argv`，不同级别得到不同缓存键。`-O0/-Og`、`-Os/-Oz`、
`-Ofast` 也各自分离。`-O4` 归一化后与 `-O3` 共用缓存项，这是正确的，因为 Clang 把 O4 当 O3。

#### 整个编译缓存

`src/Compilation.zig` 的 `addNonIncrementalStuffToCacheManifest` 也会 hash：

```zig
man.hash.addListOfBytes(comp.global_cc_argv);
```

所以最终产物的缓存键同样会随 `-O` 级别分离。

#### 编译器源码变化

`src/Compilation.zig` 的 `Compilation.create` 会 hash：

```zig
cache.hash.addBytes(build_options.version);
```

本仓的 `work/build.sh` 给 stage3 传入源码指纹作为 `version-metadata`：

```sh
-Dversion-metadata="$SOURCE_FP"
```

因此修改 `Compilation.zig` / `main.zig` 后重新构建，编译器版本串变化，旧的 O2 缓存不会被新编译器复用。

注意：如果实现者绕开 `work/build.sh`，用固定版本串构建改过映射的编译器，则“O2 改成 O3”
本身不在缓存键里，可能复用旧对象。此时需要清缓存或显式 bump 版本/缓存 schema。
本仓正常流程不需要额外操作。

#### 可接受的重复缓存

`zig cc -O3` 和 `zig build-exe -OReleaseFast` 最终 C 编译都是 O3，但缓存键不同：

- 前者 `global_cc_argv` 含 `-O3`；
- 后者通过 `optimize_mode = ReleaseFast` 得到 O3。

它们产生两份等价缓存，不会混用。正确性优先，不必为此引入归一化字段。

---

## 5. 验证

### 5.1 构建

```sh
./work/build.sh
```

### 5.2 `zig cc` 参数表

准备一个最小 C 文件：

```sh
printf 'int main(void){return 0;}\n' > /tmp/copt_probe.c
```

逐级检查 Clang `-cc1` 行最后一个 `-O`：

```sh
for o in O0 O1 O2 O3 O4 Ofast Og Os Oz; do
    printf '%-7s ' "-$o"
    ./zig cc -$o -### -c /tmp/copt_probe.c 2>&1 \
        | grep -- '-cc1' \
        | grep -o -- '-O[0-9A-Za-z]*' \
        | tail -1
done
```

预期：

```text
-O0     -O0
-O1     -O1
-O2     -O2
-O3     -O3
-O4     -O3
-Ofast  -Ofast
-Og     -Og
-Os     -Os
-Oz     -Oz
```

不要用 `zig cc -v` 的链接器行判断：链接阶段的 `ld.lld -O3` 是另一个旋钮，而且会掩盖编译 flag。

### 5.3 C 对象缓存分离

用独立缓存目录，避免旧缓存干扰。`zig cc` 没有 `--cache-dir` 选项，使用环境变量：

```sh
rm -rf /tmp/copt-cache-local /tmp/copt-cache-global
for o in O1 O2 O3; do
    ZIG_LOCAL_CACHE_DIR=/tmp/copt-cache-local \
    ZIG_GLOBAL_CACHE_DIR=/tmp/copt-cache-global \
        ./zig cc -$o -c /tmp/copt_probe.c -o /tmp/copt_$o.o
done
sha256sum /tmp/copt_O1.o /tmp/copt_O2.o /tmp/copt_O3.o
```

对足够非平凡的 C 文件，三个哈希应不同。若某个简单函数在 O1/O2/O3 下恰好生成相同机器码，应以 §5.2 的参数表为准；哈希只是补充证据。

### 5.4 `zig build-exe` 路径

```sh
./zig build-exe root.zig app.c -OReleaseFast --verbose-cc
./zig build-exe root.zig app.c -OReleaseSafe --verbose-cc
./zig build-exe root.zig app.c -OReleaseSmall --verbose-cc
./zig build-exe root.zig app.c -ODebug --verbose-cc
```

预期 C 编译行分别为 `-O3`、`-O2`、`-Os`、`-O0`。

### 5.5 `zig build` 路径

用一个最小 build.zig，给 C 源文件设置 `optimize = .ReleaseFast`，运行：

```sh
./zig build --verbose-cc
```

预期 C 编译行出现 `-O3`。

### 5.6 仓库回归

至少运行：

```sh
./work/run-tests.sh
./work/run-reject.sh
./work/run-unit.sh
```

如果时间允许，再跑与 C 导入、C ABI 相关的上游测试（这些不在 z 语料里，能覆盖 Clang 参数路径）。

### 5.7 可选回归门

建议新增一个很小的 CLI 级门，例如 `work/tools/check-c-opt-flags.sh`，直接断言 §5.2 的表。
不要把它塞进 `tests/`（`tests/` 是 z 语义语料，不是编译器 CLI flag 测试）。如果新增门，
需在 `work/run-reject.sh` 或其他既有入口挂接，避免成为孤立脚本。

---

## 6. 风险与回滚

1. **O3 可能暴露 C/C++ 的未定义行为。** 这正是原注释选择 O2 的理由。修改后用户代码以及 Zig 自带的
compiler-rt、libc++ 等 C/C++ 源码在对应模式选到 `ReleaseFast` 时都会使用 O3。需要重点跑
C/C++ 相关测试；如果出现由 O3 暴露的 UB，应按真实缺陷处理，不要为了通过测试把 O3 改回 O2。

2. **`ReleaseSafe` 的 C/C++ 仍是 O2，链接/LTO 仍是 O3。** 这是本提案保留的既有行为，不要顺手改成 O3；它属于另一个产品决策。

3. **`-O1/-O2` 仍带 `-DNDEBUG`。** 这是粗粒度模式下 `ReleaseFast` 的既有副作用，本提案不处理。

4. **LTO 精确性不在范围内。** `zig cc -O1/-O2 -flto` 的 LTO 级别仍是 `--lto-O3`。如果实现者顺手改 `Lld.zig`，会扩大行为变化和评审面；本提案明确不改。

5. **缓存失效依赖编译器版本串。** 本仓 `work/build.sh` 已用源码指纹处理；如果使用自定义构建，必须确认版本串变化或手动清缓存。

回滚：只需把 `Compilation.zig` 的 `-O3` 恢复为 `-O2`，并恢复 `main.zig` 的 `.optimize` 分支；链接器无需回滚。

---

## 7. 验收清单

实现完成后逐项确认：

- [x] `git diff` 只涉及 `src/Compilation.zig` 和 `src/main.zig`；没有改 `Lld.zig`。
- [x] `ReleaseFast` 的 C/C++ 编译行为为 `-O3`。
- [x] `ReleaseSafe` 仍为 `-O2`，`ReleaseSmall` 仍为 `-Os`，`Debug` 仍为 `-O0`。
- [x] `zig cc/c++ -O1/-O2/-O3/-Ofast/-Og/-Os/-Oz` 的最终 flag 与请求一致。
- [x] ~~`zig cc -O4` 归一化为 `-O3`，且不产生 deprecated 警告。~~ —— **已由 D164 撤销**：改为原样转发，
      `-O4` 由 driver 视为 `-O3` 并给出 `[-Wdeprecated]` 告警（`-Werror` 下报错并给出修法）。
      "消掉告警"这个验收条件本身就是错的：告警是用户唯一的换代信号。
- [x] ~~不同 `-O` 级别使用不同缓存键；`-O4` 与 `-O3` 可共用。~~ —— **已由 D164 改写**：每个级别各自一条，
      包括 `-O4` 与 `-O3` 也分开（缓存键记录调用方原话）；门用"两拼写两条目 ＋ 同拼写两次仍一条"的
      对照钉住这条性质。
- [x] 判别性腿通过：新门 `check-c-opt-flags.sh`（闸 25）＋ `run-unit` 70/70 ＋ `run-reject` 70/70（闸全绿）。
      `run-tests`/`run-probe` 对这条路径无判别力（只编译 .zig 的用例走不到 `addCCArgs`），
      正例 558/558 仅作旁证 —— 口径见 `docs/zpass-open-issues.md` 水线表。
- [x] 源码注释全部为英文，且没有日期、阶段编号或过程代号。
- [x] 没有为了迎合当前实现修改测试期望（门的期望按实测写，改前旧编译器与 stock 各红一次）。

---

## 8. 证据附录

### 8.1 当前 `zig cc` 的最终 `-O` 实测

```text
-O0     -O0
-O1     -O2
-O2     -O2
-O3     -O2
-O4     -O2
-Ofast  -O2
-Og     -O0
-Os     -Os
-Oz     -Os
```

同一份 C 文件在 O1/O2/O3 下对象哈希相同，说明当前缓存键也相同。

### 8.2 LLD 20 的非 LTO `-O` 语义

ELF `ld.lld` 的帮助文本：

```text
-O <value>     Optimize output file size
--lto-O<opt-level>  Optimization level for LTO
```

LLD 20 ELF 的非 LTO 实现只区分两个阈值：

```cpp
// lld/ELF/InputFiles.cpp
if (ctx.arg.optimize == 0 && !ctx.arg.relocatable)
    return false;

// lld/ELF/OutputSections.cpp
if ((flags & SHF_STRINGS) && ctx.arg.optimize >= 2)
    return make<MergeTailSection>(...);
return make<MergeNoTailSection>(...);
```

因此 `-O3` 在 LLD 20 非 LTO 下与 `-O2` 基本等价，主要是字符串 tail merging 等输出尺寸优化，不是把机器码重新按 O3 优化。这也支持本提案“link 阶段不改”的结论。

### 8.3 `ReleaseFast` 的链接现状

对 ELF：

```text
C/C++ 编译：-O3（修改后）
LTO：      --lto-O3
链接输出：  -O3
```

三者对 `ReleaseFast` 已经对齐，无需额外修改 `Lld.zig`。

---

## 9. 给实施者的简要步骤

1. 修改 `src/Compilation.zig` 的 `.ReleaseSafe` / `.ReleaseFast` 注释与 flag。
2. 修改 `src/main.zig` 的 `.optimize` 分支：所有级别转发原始 flag，`-O4` 归一化为 `-O3`。
3. `./work/build.sh`。
4. 按 §5.2、§5.4、§5.5 检查参数表。
5. 按 §5.3 检查缓存分离。
6. 跑 §5.6 的回归。
7. 提交前 `git diff` 逐 hunk 审阅，确认没有中文注释、阶段标记或无关改动。

---

## 10. 实施记录（2026-10-26）

**改动**（`src/Compilation.zig` +9/−8、`src/main.zig` +9/−0）：

1. `.ReleaseFast` 的 C/C++ 级别 `-O2` → **`-O3`**。旧注释（"Zig 自有 UB 检测，所以 `-O3` 对 C 更危险"）
   改写为事实：本 fork 让两个模式给出同一级别，而 `zig cc -O1/-O2` 仍然拿到它要的那一级。
2. `.ReleaseSafe` 的注释原来写 "See the comment in the BuildModeFastRelease case for why we pass -O2
   rather than -O3 here" —— 被引用的那句已经不存在，改为自足表述（C/C++ 没有安全检查可换，
   ReleaseSafe 承诺的是检查不是最好的代码）。
3. `.optimize` 分支：粗粒度 `optimize_mode` 照旧设置，**所有**级别都把原始拼写转发进 `cc_argv`，
   不做任何改写（初版曾把 `-O4` 归一化为 `-O3`，随后撤销，见本节末尾的追记）。
4. 未改 `.Debug`、`.ReleaseSmall`、`Lld.zig`（与提案一致）。

**副作用一处，需记住**：`addCCArgs` 还有一个调用方 `src/libs/wasi_libc.zig` —— 目标为 wasi 时
wasi-libc 的 C 源也会按模块模式编译，因此在 `ReleaseFast` 下同样变成 `-O3`。本仓测试语料不含
wasi 目标，所以这条路径没有腿能看见。

**验证（按"判别性"选择，不是按惯性全跑）**：改的是 C/C++ 编译路径与 `zig cc` 的参数转发，
z 正例语料 **看不见** 这条路径 —— 只编译 .zig 的用例无论改前改后都走不到 `addCCArgs`，
`run-tests` / `run-probe` 跑绿不构成证据（跑了一次 558/558，只作"没顺手弄坏别处"的旁证）。
真正有判别力的三层：

1. **参数表**：`zig cc` 九个级别逐一落到同级别（`-O4` → `-O3`），`-O4` 无 deprecated 告警；
2. **模块模式**：`build-exe` 四条 `-O<Mode>` 的 C 编译行分别是 `-O3` / `-O2` / `-Os` / `-O0`
   （`zig build` 也走这条，因为它把 `-OReleaseFast` 传给子编译）；
3. **端到端跑起来**：`zig cc -O2` 编出的程序、`build-exe -OReleaseFast` 链接 C 与 Zig 的程序，
   都必须跑出正确结果 —— 转发若把参数列表弄坏，这一层才会红。

**新门** `work/tools/check-c-opt-flags.sh`（`run-reject.sh` 第 **25** 道）把上面三层全部钉住。
**牙口**：改前用同一个门跑旧编译器 ⇒ `FAIL: 'zig cc -O1' reaches Clang as '-O2', expected '-O1'`；
改后 ⇒ OK。另用 `--zig /usr/local/bin/zig`（stock 0.15.2）复现同一条失败，说明门读的是真编译器、
不是常量。

**缓存**：`-O1/-O2/-O3` 在独立缓存目录下各自留下一条 C 对象缓存（三次编译 ⇒ 3 个缓存条目），
这正是改前缺失的分离：旧实现把原始 `-O` 吞掉，三个级别共用同一键。简单探针在 O2/O3 下可能
生成相同机器码，所以哈希不是判据，缓存条目数与参数表才是。

**回归**：`run-unit` **70/70**；`check-source-doc-refs` 干净；四条腿里的 z 语料见上文口径说明。

**追记：`-O4` 的归一化已撤销。** 初版按 §4.2 的建议把 `-O4` 改写成 `-O3`，理由是"避免每次 deprecated
告警"。随后实测并推翻了这个理由：

1. **告警不是噪音，是唯一信号。** 实测（bundled Clang 20）：
   `zig cc -O4 -c` ⇒ `zig: warning: -O4 is equivalent to -O3 [-Wdeprecated]`（退出码 0）；
   加 `-Werror` ⇒ `zig: error: -O4 is equivalent to -O3 [-Werror,-Wdeprecated]`。也就是说用户能看见
   "这个拼写已被弃用、等价于 `-O3`"，并能据此改 flag。归一化等于替用户决定"不必知道"。
2. **改写一个拼写是没人要求的策略。** `zig cc` 的契约是转发；`-Ofast`/`-Os`/`-Oz` 都原样转发，
   只有 `-O4` 被改写会让下一个人问"为什么单它例外"。而且这张别名表归 Clang 维护，写死在 fork 里
   就得跟着上游的选项表同步，正是本仓最不该新增的负担。
3. **`-O4` 落到哪一级本来就由 driver 决定。** cc1 行里两种做法都是 `-O3`，所以归一化唯一可观测的
   差别是"有没有告警"和"缓存键记的是 `-O4` 还是 `-O3`"。后者反而更有价值：键记录调用方原话。
4. **代价说清楚**：既有项目若用 `-O4 -Werror`，改后会失败（改前是静默按 `-O2` 编）。这是"诚实"
   换来的行为变化：报错文本直接给了修法，而旧行为是既不遵守请求、也不告知。

因此现在的实现是**原样转发**，门也改成钉"原样转发"这个性质，而不是钉"没有告警"：`zig cc -O3` 与
`zig cc -O4` 在同一个隔离缓存里必须留下**两条**缓存条目（改写会让它们合成一条），并带一个对照
—— 同一拼写编译两次仍是一条，证明计数方法本身可信。
