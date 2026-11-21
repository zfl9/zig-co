# C/C++ 优化级别映射

日期：2026-10-26。状态：**现行行为**（`src/Compilation.zig` ＋ `src/main.zig`；行为由手工工具
`check-c-opt-flags.sh` 钉住，上游合并后运行）。

范围：本仓的 Zig 0.15.2 fork（内置 Clang/LLD 20.1.8）。代码引用以函数名与代码形状为准；
行号会随源码漂移，不写死在文档里。

关联位置：

- `src/Compilation.zig` 的 `addCCArgs`
- `src/main.zig` 的 `ClangArgIterator` 的 `.optimize` 分支
- `src/link/Lld.zig` 的链接参数生成
- `lib/std/Build/Module.zig` 的 build 参数生成
- `work/tools/gates/check-c-opt-flags.sh`（手工 port 检查）

---

## 1. 现行映射

`zig cc` / `zig c++` 把用户写的 `-O` 原样转发给 Clang；模块模式由 `OptimizeMode` 生成默认
`-O`。Clang 取命令行上最后一个 `-O`，所以显式请求覆盖默认值。

| 输入 | 到达 Clang 编译阶段的 flag |
|---|---|
| `zig cc -O0` | `-O0` |
| `zig cc -O1` | `-O1` |
| `zig cc -O2` | `-O2` |
| `zig cc -O3` | `-O3` |
| `zig cc -O4` | `-O3`（driver 把 `-O4` 视为 `-O3`，并给出 `[-Wdeprecated]` 告警；转发的是原拼写） |
| `zig cc -Ofast` | `-Ofast` |
| `zig cc -Og` | `-Og` |
| `zig cc -Os` | `-Os` |
| `zig cc -Oz` | `-Oz` |
| `zig build-exe -OReleaseFast` 的 C/C++ 文件 | `-O3` |
| `zig build-exe -OReleaseSafe` 的 C/C++ 文件 | `-O2` |
| `zig build-exe -OReleaseSmall` 的 C/C++ 文件 | `-Os` |
| `zig build-exe -ODebug` 的 C/C++ 文件 | `-O0` |

`zig build` 使用 `.ReleaseFast` 的 C/C++ 源文件同样落到 `-O3`：它把 `-OReleaseFast` 传给子编译，
再经 `addCCArgs` 生成默认 flag。

链接阶段不在这张表里：ELF 的 `ReleaseFast` / `ReleaseSafe` 链接 `-O3`，带 LTO 时是 `--lto-O3`；
`ReleaseSmall` 是 `-O2` / `--lto-O2`；`Debug` 不加。链接 `-O` 是另一个旋钮，见 §4。

---

## 2. 为什么这样映射

### 2.1 四级模式装不下 Clang 的级别

`OptimizeMode` 只有四个值，而 Clang 的 `-O` 有更多区分：

```text
zig cc -O1/-O2/-O3/-O4/-Ofast -> ReleaseFast
zig cc -Os/-Oz                -> ReleaseSmall
zig cc -O0/-Og                -> Debug
```

如果只有粗粒度模式到达 `addCCArgs`，它只能生成一个默认 `-O`，`-O1`、`-O2`、`-O3` 不仅
得到同样的编译 flag，连 C 对象缓存键也相同。因此 `ClangArgIterator` 的 `.optimize` 分支在
设置粗粒度模式之外，把用户原始拼写也转发进 `cc_argv`；转发必须覆盖已知级别，只在无法识别的
级别上转发会让已知级别重新被折叠。

### 2.2 默认值与显式请求的先后顺序

`addCCArgs` 先按 `mod.optimize_mode` 生成默认值，再追加全局参数和模块参数：

```zig
// 先按 mod.optimize_mode 追加默认 -O
try argv.appendSlice(comp.global_cc_argv);
try argv.appendSlice(mod.cc_argv);
```

`zig cc` 的原始参数在 `global_cc_argv`（`-M` 模块则在 `mod.cc_argv`）中，两者都排在默认值
之后。最终参数形如 `-O3 ... -O1`，Clang 取最后一个 `-O`，所以 `-O1` 获胜。`zig build` 不走
`ClangArgIterator`，只走 `mod.optimize_mode`，因此直接得到默认映射。

### 2.3 模块模式的四个默认值

| 模式 | flag | 理由 |
|---|---|---|
| `Debug` | `-O0` | Clang 的 `-Og` 目前等价于 `-O1`，且会拖慢编译；`-O0` 更符合调试语义 |
| `ReleaseSafe` | `-O2` | C/C++ 没有可交换的安全检查，保守级别更合理 |
| `ReleaseFast` | `-O3` | 本 fork 让 C/C++ 与 Zig 代码一样以最佳代码为目标；上游选择 `-O2` 的 UB 论证是上游的决定 |
| `ReleaseSmall` | `-Os` | 与模式名一致，优先体积 |

`ReleaseSafe` 的 C/C++ 编译仍是 `-O2`，但它的链接和 LTO 仍与 `ReleaseFast` 同组落在 `-O3`；
这是既有的分组行为，不是本映射的疏漏。

不新增 `c_optimize_level` 之类的模块字段。显式 `zig cc` 请求已经由 `cc_argv` 覆盖默认值，
再加一层字段只会制造第二个真相来源。

### 2.4 `-O4` 原样转发，不做归一化

`-O4` 是 Clang 的 deprecated alias。实现把 `-O4` 原样转发，由 driver 翻译成 `-O3` 并给出
`[-Wdeprecated]` 告警。不要在本仓把它改写成 `-O3`：

1. 告警是用户唯一的换代信号；加 `-Werror` 时它会变成带修法的错误，而不是静默接受。
2. 别名表归 Clang 维护。只改写一个拼写会让下一个人问“为什么单它例外”，也会把这张表抄进 fork。
3. 缓存键记录调用方原话；`-O4` 与 `-O3` 各自留下条目，比合成一条更诚实。

代价是既有项目若使用 `-O4 -Werror`，会在这里失败；这是有意为之：静默按一个未请求的级别编译，
既不遵守请求，也不告知。

---

## 3. 缓存

C 对象缓存键由 `src/Compilation.zig` 的 `obtainCObjectCacheManifest` 组成：

```zig
cache_helpers.addModule(&man.hash, owner_mod);
man.hash.addListOfBytes(comp.global_cc_argv);
man.hash.add(comp.config.link_libcpp);
```

`cache_helpers.addModule` 还包含 `mod.optimize_mode` 和 `mod.cc_argv`；`hashCSource` 会 hash 每个
C 文件的 `extra_flags`。整个编译的缓存键在 `addNonIncrementalStuffToCacheManifest` 里同样加入
`comp.global_cc_argv`。

因此每个 `-O` 拼写都得到不同的缓存键，包括 `-O4` 与 `-O3`：原始拼写在 `global_cc_argv` 或模块的
`cc_argv` 里，不会被折叠。`zig cc -O3` 与 `zig build-exe -OReleaseFast` 最终都是 `-O3`，但缓存键不同，会留下
两份等价条目；这是可接受的重复，正确性优先于去重。

编译器源码变化由版本串隔离：`work/build.sh` 把 stage3 的源码指纹作为版本 metadata 传入，
`Compilation.create` 会 hash `build_options.version`，所以重新构建后的编译器不会复用旧的对象缓存。
如果绕开 `work/build.sh` 用固定版本串构建，则需要手动清缓存或显式 bump 版本/缓存 schema。

手工工具 `check-c-opt-flags.sh` 用一个对照钉住这条性质：在隔离缓存里，`-O3` 与 `-O4` 必须留下两条对象缓存；
同一拼写再编译一次不会新增条目（总数仍是两条），计数方法本身也被这个对照验证。

---

## 4. 链接与 LTO

`src/link/Lld.zig` 对 ELF 的映射保持不变：

| 模式 | 链接 `-O` | LTO |
|---|---|---|
| `Debug` | 不加 | 不加 |
| `ReleaseSmall` | `-O2` | `--lto-O2` |
| `ReleaseFast` / `ReleaseSafe` | `-O3` | `--lto-O3` |

LLD 20 的非 LTO `-O` 主要影响输出尺寸相关的阈值（例如字符串 tail merging），不会重新按 O3
优化机器码；因此没有必要让链接阶段精确跟随数字 `-O`。

以下差异是已知的，不在本映射范围内：

- `zig cc -O1/-O2 -flto` 的 LTO 阶段仍是 `--lto-O3`。要求 LTO 精确跟随数字 `-O`，需要把原始
  C 级别传给 `Lld.zig`，是另一项改动。
- `zig cc -O0/-Og -flto` 没有显式 `--lto-O`，LLD 默认 LTO 级别是 2。
- `zig cc -O1/-O2`（以及其它被折成 `ReleaseFast` 的级别）仍会定义 `-DNDEBUG`；Clang 本身
  不会因 `-O1/-O2` 定义它。这是粗粒度模式的既有副作用。
- `zig cc -O0/-Og` 在 ELF 链接阶段没有 `-O`，LLD 默认是 `-O1`；它影响输出尺寸合并，不影响编译代码。
- `zig build-exe -OReleaseSafe` 的 C 编译是 `-O2`，链接/LTO 仍是 `-O3`；这是现有分组行为。

---

## 5. 验证

手工工具 `check-c-opt-flags.sh` 是这条路径的判别性证据：

```sh
./work/tools/gates/check-c-opt-flags.sh
```

它检查四层：

1. `zig cc` 的九个级别逐一到达 Clang 的同级 `-O`（`-O4` 由 driver 翻成 `-O3`）；
2. `-O3` 与 `-O4` 在隔离缓存里留下两条条目，同一拼写再编译一次不会新增条目；
3. 四条 `build-exe -O<Mode>` 的 C 编译行分别是 `-O3` / `-O2` / `-Os` / `-O0`；
4. `zig cc` 与 `build-exe -OReleaseFast` 两条路都能编译并运行出正确结果。

这条路径必须有独立门：z 语料只编译 `.zig`，走不到 `addCCArgs`；C 文件用错级别仍然能链接、
能运行，`run-tests` / `run-probe` 的绿不构成证据。编译器源码改动该跑的 `run-unit` /
`run-reject` 也不覆盖这条路径。

手工核对时，检查 Clang `-cc1` 行的最后一个 `-O`：

```sh
mkdir -p work/tmp/scratch/copt-doc
printf 'int f(int x){return x*3+1;}\nint main(void){return f(1)==4?0:1;}\n' \
    > work/tmp/scratch/copt-doc/probe.c
for o in O0 O1 O2 O3 O4 Ofast Og Os Oz; do
    printf '%-7s ' "-$o"
    ./zig cc -$o -### -c work/tmp/scratch/copt-doc/probe.c 2>&1 \
        | grep -- '-cc1' \
        | grep -o -- '-O[0-9A-Za-z]*' \
        | tail -1
done
```

预期就是 §1 的编译 flag 列。不要用 `zig cc -v` 的链接器行判断编译级别：链接阶段的 `ld.lld -O3`
是另一个旋钮，会掩盖编译 flag。

---

## 6. 风险与约束

1. **`-O3` 可能暴露 C/C++ 的未定义行为。** 这正是上游选择 `-O2` 的理由。出现由 `-O3` 暴露的
   UB 时应按真实缺陷处理，不要为了通过测试把 `-O3` 改回 `-O2`。
2. **`ReleaseSafe` 的 C 编译仍是 `-O2`，链接/LTO 仍是 `-O3`。** 这是保留的既有行为，不要顺手
   改成 `-O3`；那属于另一个产品决策。
3. **`-O4 -Werror` 会失败。** 这是原样转发换来的诚实行为：报错文本直接给出修法；静默按未请求的
   级别编译才是既不遵守请求，也不告知。
4. **缓存失效依赖编译器版本串。** 正常流程由 `work/build.sh` 的源码指纹处理；自定义构建必须
   确认版本串变化，或手动清缓存。
