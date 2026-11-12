# Zig 的 per-module 编译选项：落点分层、继承语义与使用边界

> 记录日期 2026-11-12。对象是 `-M` 的 per-module 选项（`-O`、`-target`、`-mcpu` 及其余 ABI 级旋钮）
> 从命令行进入 `Package.Module` 之后，究竟在编译管线的哪一层生效。**本文是取证与结论记录，不作判据**：
> 现行行为以源码为准，语义权威是 `docs/z-spec.md`，纪律与命名是 `docs/conventions.md`。
>
> 基线：本树 stage3 `0.15.2+ztask.…`，上游 `.git-upstream` 的 `Release 0.15.2`（`e4cbd752`）。
> 行为结论按源码复核，两棵树的相关代码一致；6.1、6.4、6.5、6.6 的失败形态另在上游二进制上复跑过
> （差异处已在正文点名）。因此本文描述的是 Zig 0.15.2 族的设计，不是本 fork 的差异；本 fork 的
> backend/linker 裁剪不改变任何一条落点归属。
>
> 检索用符号名，不用行号。

## 1. 结论摘要

1. 一个 `Compilation` 只有**一个** Zig 编译单元（`Zcu`），LLVM 后端下就是**一个** `llvm.Module`。
   多 module 只是同一个 `Zcu` 内的函数集合差异，不是多个编译单元。
2. per-module 选项确实存在、确实被解析进 `Package.Module`，但只有**一部分**真正按 module 生效。
   判定标准不是“选项写在哪”，而是**它有没有编译单元级、且只有一个槽位的落点**。
3. 有单槽落点的选项（`-target` 的 triple/datalayout、module 级 LLVM pass pipeline、`-mcmodel`、
   `-fPIC` 的 `RelocMode`、`-O` 派生的 strip/debug_format/error_tracing 默认值、编译器自带库的 `-O`）
   **一律取 `comp.root_mod`**，非 root module 上的同名选项在此层被覆盖。
4. 没有单槽落点、最终写成 LLVM 函数属性的选项（`minsize`/`optsize`、`target-cpu`/`target-features`、
   `frame-pointer`、`noredzone`、`sspstrong`、`probe-stack`、`uwtable`、`syncscope`、
   `no-builtins`、`optforfuzzing`、`sanitize_thread`、`dbg.declare` 形态）**按函数所属 module 生效**。
5. Sema/AIR 层的运行时安全检查**不**按 module 生效：它读 `Zcu.optimizeMode()`，而该函数返回
   `root_mod.optimize_mode`，源码注释自标 deprecated。因此“给依赖模块加 `-ODebug` 以恢复安全检查”
   是无效的。
6. `-target` 在非 root module 上不是“被忽略”，而是**制造自相矛盾的 IR**：签名按祖先模块的
   `std.Target` 求值，triple/datalayout 却是 root 的。同 arch 不同 OS 可静默通过，跨指针宽度会在
   LLVM codegen 处报 `LLVM ERROR: 64-bit code requested on a subtarget that doesn't support it!`。
7. `-mcpu` 在非 root module 上**形式上生效**（函数属性带自己的 `target-cpu`），但会分裂 ABI：
   签名判定混用 `zcu.getTarget()`（root）与 `owner_mod`，机器码按每个函数自己的 `target-features` 降低。
   两侧对向量寄存器宽度或 `evex512` 的认知不同时，结果是编译器 panic、模块校验失败或非法指令。

## 2. 编译单元的唯一性

LLVM 后端的对象在 `Compilation` 创建期建一次：

- `src/Compilation.zig` 的 `create` 分支 `zcu.llvm_object = try LlvmObject.create(arena, comp)`；
- `src/codegen/llvm.zig` 的 `Object.create(arena, comp)` 建一个 `Builder`，其 triple 与 datalayout
  各写一次。

此后所有 module 的函数都进同一个 `Builder`，`Object.nav_map` 记录 `InternPool.Nav.Index → 全局符号` 的
映射以区分来源。`Compilation.flush` 只对该对象调一次 `Object.emit`。

推论：**module 是语义边界（`@import`、可见性、选项继承），不是物理边界**。要得到物理边界，只有
分成多个 artifact（第 7 节）。

## 3. 选项如何进入 Module（声明期语义）

### 3.1 CLI 的快照与重置

`src/main.zig` 的 help 标题是 `Per-Module Compile Options:`，列出 `-target`、`-O`、`-mcpu`、
`-mcmodel`、`-fPIC`、`-fsingle-threaded`、`-fstrip`、`-ferror-tracing` 等。它们的解析分两步：

```zig
var mod_opts: Package.Module.CreateOptions.Inherited = .{};   // 累积中
```

1. 普通选项写进 `mod_opts` / `target_arch_os_abi` / `target_mcpu` / `deps`；
2. 遇到 `-M<name>[=<src>]` 时，`handleModArg` 把当前累积值**整体快照**进 `CliModule`，随即清空：

```zig
mod_opts.* = .{};
target_arch_os_abi.* = null;
target_mcpu.* = null;
```

`--dep` 同理：它只作用于**紧随其后的那一个** `-M`。help 里的 "After a -M argument, per-module
settings are reset" 就是这条。

**位置参数形式的 root 是例外**：`implicit_root_mod` 块在所有 `-M` 收完之后，用**整条命令行**的
`mod_opts` 建 root，所以 `zig build-exe root.zig -OReleaseFast` 生效；而
`zig build-exe -Mroot=root.zig -OReleaseFast` 里那个 `-O` 没有被任何 `-M` 消费，被**静默丢弃**，
root 落回默认 `.Debug`（`Compilation.Config.resolve`：`options.root_optimize_mode orelse .Debug`）。

同样容易误判的是 `-target` 写错位置：意图给 root 的 flag 若写在 `-Mroot` 之后，会被**下一个** `-M`
吃掉。

```text
-Mroot=root.zig -target x86-linux-gnu -Md=dep.zig   → root 仍为 native，x86 给了 dep
-target x86-linux-gnu -Mroot=root.zig -Md=dep.zig   → root 与 dep 都是 x86
```

build system 走同一条 CLI：`std.Build.Step.Compile` 对每个 module 先
`mod.appendZigProcessFlags(&zig_args, step)`，再补 `--dep`，再发 `-M<name>=<src>`。
`std.Build.Module.appendZigProcessFlags` 只在字段**非 null / 非默认**时发对应 flag，
所以“没写”与“写了默认值”在 CLI 上不可区分。

### 3.2 继承链

`src/Package/Module.zig` 的 `create` 统一按三段式求值：

```zig
const resolved_target = options.inherited.resolved_target orelse options.parent.?.resolved_target;

const optimize_mode = options.inherited.optimize_mode orelse
    if (options.parent) |p| p.optimize_mode else options.global.root_optimize_mode;
```

即 **`inherited`（本 `-M` 自己的 flag）→ `parent` → `global.root_*`**。`strip`、`single_threaded`、
`error_tracing`、`pic`、`red_zone`、`omit_frame_pointer`、`unwind_tables`、`stack_check`、
`stack_protector`、`valgrind`、`fuzz`、`sanitize_thread`、`sanitize_c`、`code_model`、`no_builtin`
全部同一形状。

`strip` 的第三段是 `options.global.root_strip`，而 `root_strip` 由 `Config.resolve` 从
**root 的 `-O`** 派生（`ReleaseSmall` ⇒ strip）。同理 `root_error_tracing` 默认由 root 的 `-O` 派生
（`Debug` ⇒ true，其余三档 ⇒ false）。所以 root 的 `-O` 会决定所有未显式指定对应 flag 的 module
的初始值——这是 `-O` 覆盖面最宽的地方。

### 3.3 “父” = 依赖图上第一个到达的 importer

`parent` 不存储在 `Module` 里，只在 `create` 期用于求值（结构体无 `parent` 字段）。它来自
`src/main.zig` 的递归建图：

```zig
const main_mod = try createModule(gpa, arena, &create_module, 0, null, color);   // 第一个 -M，parent = null

// 递归内部：
for (cli_mod.deps) |dep| {
    const dep_mod = try createModule(gpa, arena, create_module, dep_index, mod, color);
    try mod.deps.put(arena, dep.key, dep_mod);
}
```

入口是 `StringArrayHashMap` 的首元素（插入序 = 第一个 `-M`）。函数开头有
`if (cli_mod.resolved) |m| return m;`：**第一个到达的路径获胜**，后续路径复用同一实例。

因此父关系是**依赖图上的先到先得**，不是词法嵌套，也不一定是 root。菱形依赖下它会随 `--dep`
书写顺序变化：

```text
--dep a --dep b -Mroot=… -OReleaseSmall --dep b -Ma=a.zig -Mb=b.zig   → b 的 parent 是 a
--dep b --dep a -Mroot=… -OReleaseSmall --dep b -Ma=a.zig -Mb=b.zig   → b 的 parent 是 root
```

两种写法得到不同的 `builtin.mode`。`std.Build.Module.getGraph` 用 BFS 命名 module，
`Step.Compile` 按该图序发 `--dep`/`-M`，所以 build.zig 里 `addImport` 的调用顺序决定了同一件事——
菱形依赖下，同一份 `dep.zig` 会因 `addImport` 顺序拿到不同的 `builtin.mode`。

## 4. 落点层次

### 4.1 Sema / AIR 层：读 root

`Sema.Block.wantSafety` / `wantSafeTypes` 决定运行时安全检查是否发出（`mul_safe` 还是 `mul`、
是否插 panic 路径）：

```zig
return block.want_safety orelse wantSafetyByMode(block.sema.pt.zcu.optimizeMode());
```

`Zcu.optimizeMode()` 的实现是 `return zcu.root_mod.optimize_mode;`，其 doc comment 明写
"There is no global optimization mode for a Zig Compilation Unit"，并标注 Deprecated。
同一个 `Block` 上另有正确的 `Block.ownerModule()`（从 `namespace.fileScope.mod` 取），但 safety
判据没走它。

结论：**AIR 形态只跟 root 的 `-O`**。同理 `z_lowering` 的 drive-guard 判据也调这个函数。

### 4.2 LLVM 函数属性层：读 owner module

`src/codegen/llvm.zig` 的 `addCommonFnAttributes` 与 `updateFunc` / `airAlloca` 等站点按
`owner_mod`（`zcu.navFileScope(nav).mod.?` 或 `zcu.fileByIndex(file_scope).mod.?`）取值：

| 字段 | 落点 |
|---|---|
| `optimize_mode == .ReleaseSmall` | 函数属性 `minsize` + `optsize` |
| `optimize_mode != .Debug` | `DISubprogram.spFlags.DISPFlagOptimized` |
| `optimize_mode == .Debug` | 形参/局部变量走 `alloca` + `store` + `dbg.declare`（否则直接 `dbg.value`） |
| `resolved_target` | 属性 `target-cpu`、`target-features`；`abi.float() == .soft` 还写 `use-soft-float` + `noimplicitfloat` |
| `omit_frame_pointer` | 属性 `frame-pointer` = `none`/`all` |
| `red_zone` | 属性 `noredzone` |
| `unwind_tables` | 属性 `uwtable` = `sync`/`async` |
| `stack_protector` | 属性 `sspstrong` + `stack-protector-buffer-size` |
| `stack_check` | 属性 `probe-stack` |
| `single_threaded` | 原子操作 `syncscope("singlethread")` |
| `no_builtin` | 属性 `no-builtins` |
| `fuzz` | 属性 `optforfuzzing` + sancov 全局 |
| `sanitize_thread` | 属性 `sanitize_thread` |
| `valgrind` | 指令内联（`valgrindMarkUndef` 等） |
| `strip` | `Builder.WipFunction.init(.{ .strip = owner_mod.strip })` 决定该函数是否带 debug info |

注意 `code_model` 不在上表：LLVM 后端里它的三个使用点（module flag、`TargetMachine.create`）
全部读 `comp.root_mod`，非 root module 的值在那里没有消费者。

### 4.3 编译单元级：读 root

| 决策 | 取值来源 | 落点 |
|---|---|---|
| LLVM pass pipeline | `comp.root_mod.optimize_mode` → `EmitOptions.is_debug` / `is_small` | `zig_llvm.cpp` 的 `buildO0DefaultPipeline` / `buildPerModuleDefaultPipeline(O3)` / `Oz`；`PipelineTuningOptions` 的循环/向量化开关 |
| `CodeGenOptLevel` | 同上 | `TargetMachine.create` 的 `CodeGenOptLevel` |
| triple / datalayout | `comp.root_mod.resolved_target` | `Builder.init` 的 `triple`、`Builder.data_layout` |
| CPU / 特性（模块级默认） | `comp.root_mod.resolved_target` | `TargetMachine.create` 的 `CPU` / `Features` |
| `RelocMode` | `comp.root_mod.pic` | `TargetMachine.create`；另有 `"PIC Level"` / `"PIE Level"` module flag |
| `CodeModel` | `comp.root_mod.code_model` | `TargetMachine.create` + `"Code Model"` module flag |
| debug compile unit | `comp.root_mod.optimize_mode != .Debug` 写入 `isOptimized` | `!llvm.dbg.cu` |
| 编译器自带库的 `-O` | `Compilation.compilerRtOptMode()`（`root_mod.optimize_mode`） | compiler_rt、musl、libcxx、libunwind、tsan 等 |
| 链接期 gc-sections | `comp.root_mod.optimize_mode` | `src/link/Elf.zig`、`MachO.zig`、`Coff.zig`、`Lld.zig` |
| 后端选择 | `root_optimize_mode != .Debug` 时倾向 LLVM | `Config.resolve` 的 `use_llvm` |

C/C++ 源文件是这张表里唯一的例外，单列在 4.4。

### 4.4 C/C++ 源文件：按归属 module

C 源文件与 `-cflags` 归属给**它前面最近的那个 `-M`**，记为 `CSourceFile.owner`。
`Compilation.addCCArgs` 生成 Clang 参数时完全按该 module 取值：`mod.optimize_mode`、`mod.pic`、
`mod.code_model`、`mod.stack_protector`、`mod.unwind_tables`、`mod.sanitize_c`、`mod.sanitize_thread`、
`mod.fuzz`。这是整套选项里 per-module 语义**最完整**的一处，因为每个 C 文件本来就是独立翻译单元，
有独立的 Clang 调用与独立的缓存键。

实测（同一份 `c_two.c` 归 dep，只改两边 `-O`）：

```text
root=-ODebug        dep=-OReleaseSmall  →  clang … -Os
root=-OReleaseSmall dep=-ODebug         →  clang … -O0
root=-fno-PIC       dep=-fPIC           →  clang … -fPIC
```

Zig 源文件没有这个待遇：它们在 Sema/AIR 阶段已合进同一个 Zcu，只剩 4.1 与 4.2 两层可选。

### 4.5 Config 层的并集

`Compilation.Config.resolve` 里有一组跨 module 的**并集**，它们与 per-module 语义冲突，必须单独记：

| 全局字段 | 组成 |
|---|---|
| `any_error_tracing` | `root_error_tracing or options.any_error_tracing`（`main.zig` 只在某 `-M` 写了 `-ferror-tracing` 时置位） |
| `any_non_stripped` | 任一 `-M` 写了 `-fno-strip` 即成立 |
| `any_sanitize_thread` / `any_fuzz` / `any_unwind_tables` / `any_non_single_threaded` / `any_sanitize_c` | 同理，逐 module 置位后求并 |

`any_non_stripped` 只用于阻止 `debug_format` 被整单元判成 `.strip`；逐函数 strip 仍按
`owner_mod.strip` 走，所以“root strip、dep 保留”是可达的。

**`-ferror-tracing` 的特殊之处：它是唯一同时落在两个层次上的选项，而两个层次读的不是同一份数据。**

- **函数签名**（是否多一个隐藏的 `*StackTrace` 参数）看全局并集
  `zcu.comp.config.any_error_tracing`——`codegen/llvm.zig` 的 `lowerTypeFn` 与调用点
  `airCall` 都这么读，所以这是**整单元统一**的。
- **函数是否真的建立/维护轨迹**（`save_err_return_trace_index` 是否发出、`@errorReturnTrace()`
  是否有值）看 `block.ownerModule().error_tracing`——`Sema.analyzeSaveErrRetIndex`、
  `zirGetErrorReturnTrace`、`zirPopErrorReturnTrace` 都是 per-module 的。

两个来源只要有 module 设了 `-ferror-tracing` 就会分叉：并集让**所有** `.auto` 函数都带隐藏参数，
但只有那些 owner module 也开了的才往里写。混合配置下，root 的函数被要求接收一个自己从不填写的
轨迹指针，或者反过来——见 6.6，这不是理论风险，是可复现的崩溃。

## 5. 逐选项归属表

| 选项 | AIR/Sema | 函数属性 | 单元级（root） |
|---|---|---|---|
| `-O` | root | **per-module**（`minsize`/`optsize`/dbg 形态/DISPFlag） | **root**（pipeline、`CodeGenOptLevel`、strip/debug 默认、compiler-rt、链接） |
| `-target` / `-mcpu` | root（类型求值读 `zcu.getTarget()`） | **仅 CPU 半区 per-module**（`target-cpu`、`target-features`）；arch/os/abi 半区在函数属性里无消费者 | **root**（triple、datalayout、TargetMachine） |
| `-mcmodel` | root | — | **root**（LLVM 后端）；C/C++ 源文件例外，走 `mod.code_model` |
| `-fPIC` | per-module（仅动态库依赖检查） | — | **root**（`RelocMode`、module flag）；C/C++ 源文件例外，走 `mod.pic` |
| `-fstrip` | — | **per-module**（逐函数 debug info） | root（`root_strip` 派生默认值；`any_non_stripped` 只阻止整单元 `.strip`） |
| `-ferror-tracing` | **签名看并集，填写看 owner module** | — | 并集（4.5） |
| `-fsingle-threaded` | — | **per-module**（`syncscope`） | — |
| `-fomit-frame-pointer` | — | **per-module** | — |
| `-mred-zone` | — | **per-module** | — |
| `-fstack-check` / `-fstack-protector` | — | **per-module** | 仅在 `link_libc` 时可用（全局开关，非 per-module） |
| `-funwind-tables` | — | **per-module**（`uwtable`） | 并集（`any_unwind_tables` 影响链接） |
| `-fvalgrind` / `-ffuzz` / `-fsanitize-thread` | — | **per-module** | 并集（运行时库、链接） |
| `-fsanitize-c` | — | — | C 侧 per-module；ubsan 运行时是并集 |
| `-fno-builtin` | — | **per-module** | — |

## 6. 取证

以下读数在同一棵树上可复现，命令见第 10 节。观察点固定为
`--verbose-llvm-ir=PATH`（optimization 之前）与 `-femit-llvm-ir=PATH`（optimization 之后）。

**6.1 AIR 层只跟 root。** root 与 dep 各设相反 `-O`，`--verbose-air` 里两个函数同形：

```text
root=ReleaseFast, dep=Debug  →  root.own: mul(      dep.over: mul(
root=Debug, dep=ReleaseFast  →  root.own: mul_safe  dep.over: mul_safe
```

`mul_safe` 才带 `llvm.umul.with.overflow` + panic 路径。给依赖模块 `-ODebug` 不会恢复它的检查。

**6.2 函数属性跟 module。** `-OReleaseSmall` 只给 dep 时，pre-IR 里只有 dep 的函数带
`minsize optsize`；`-OReleaseSmall` 给 root 时只 root 的带。`-ODebug` 与 `-OReleaseFast` 交错时，
`DISubprogram` 的 `DISPFlagOptimized` 分别出现/不出现。

**6.3 pipeline 跟 root。** root=ReleaseFast、dep=Debug 时，dep 的 `sum` 虽然保留 AIR 的安全检查，
仍被 O3 pipeline 折叠成常量（post-IR 里只剩 `ret i32 1498500`）；反向（root=Debug）则循环完整保留
（`alloca` + `br label` 仍在）。这是“pipeline 只看 root”最直接的可见后果。

**6.4 `-target` 只有 root 的 triple。** root 为 64 位、dep 指定 32 位时，pre-IR 里 `dep.add` 的签名是
`i64`（按 root 的 `usize`），attribute set 却是 `"target-cpu"="pentium4" "target-features"="+32bit-mode,-64bit"`，
而 `target triple` 仍是 root 的。跨指针宽度反过来会直接失败：

```text
LLVM ERROR: 64-bit code requested on a subtarget that doesn't support it!
```

同 arch 不同 OS（如 root linux、dep windows）静默通过，triple 只有 root 的一个。

**6.5 `-mcpu` 会分裂 ABI。** IR 签名由 `zcu.getTarget()`（root）判定，机器码按每个函数自己的
`target-features` 降低。两侧对向量寄存器宽度的认知不同时，三种失败形态都能造出来。

按值传 `@Vector(8, f32)`，root `-mcpu=baseline`（SSE2）、dep `-mcpu=x86_64_v3`（AVX2）：

```text
root=baseline dep=x86_64_v3 →  expect 28 got 6      （两侧同 -mcpu 时得到 28）
```

调用点按 caller 的 `target-features` 用 `xmm0/xmm1` 传两个 16 字节，被调方按自己的
`target-features` 用 `vmovaps ymm0` 收一个 32 字节，高半部分读到垃圾。**IR 合法、代码错。**

签名判定本身也会分叉，且比向量传递更难察觉。`returnTypeByRef` 与 `ParamTypeIterator.nextInner`
各有一条特例：x86 上若没有 `evex512` 且向量宽度 ≥ 512 位，就走 sret/内存。声明侧 `lowerTypeFn` 用
`zcu.getTarget()`、函数建立侧 `resolveLlvmFunction` 与函数体侧 `updateFunc` 用 `owner_mod`。
两侧 `-mcpu` 对 `evex512` 的判断不一致时，三者对同一个函数给出不同的参数个数列表：

```text
@Vector(16, f32) 作返回值
  A: root=x86_64_v4（有 evex512）/ dep=baseline  →  编译器 panic（wip.arg 越界）
  B: root=baseline（无）/ dep=x86_64_v4          →  error: Cannot load/store from pointer（模块校验失败）
@Vector(16, f32) 作参数（按值）
  root=x86_64_v4 / dep=baseline                  →  非法指令（exit=132，跑到 AVX-512 路径）
  root=baseline / dep=x86_64_v4                  →  正常
```

上游 0.15.2 在返回值方向 A 上的表现不同但同样错：它不 panic，而是让 LLVM 在 verifier 处拒绝
（`Invalid struct return type!` / `Function return type does not match operand type of return inst!`）。
参数方向上上游与本树一致，都是非法指令。

**6.6 `-ferror-tracing` 混合配置会崩。** 并集让签名统一，owner module 让填写分叉，两者错配时运行期失败。
探针（root 与 dep 各有一个 `!u32` 函数，都走 `return deep()`，main 里用 `catch` 吞掉错误）：

```text
A: root -fno-error-tracing / dep -ferror-tracing  →  运行期 SIGSEGV（exit=139，三次均复现）
B: root -ferror-tracing / dep -fno-error-tracing  →  exit=0
C: 两侧 -ferror-tracing                            →  exit=0
D: 两侧 -fno-error-tracing                        →  exit=0
```

AIR 层可以确认分叉点：A 配置下 `dep.mid` 的 AIR 有 `save_err_return_trace_index`，`root.deep` 没有；
IR 里两者的签名却都是 `(ptr sret(…), ptr nonnull %trace)`。

**机理只确认到分层错误，不断言具体故障链。** A 的 `gdb` 栈落在 std 的写路径
（`Io.Writer.write`）而非用户函数，说明出错的是一次错误报告路径上的轨迹使用；root 侧的
`start.posixCallMainAndExit` 确实分配并传了一个内容看起来完整的 `%builtin.StackTrace`（`index = 0`
与 `instruction_addresses` 都有 store），所以不是空指针。准确链条需要另一个专项取证，
本文只记录“这两层读不同数据源”这一结构事实与它可复现的后果。

上游 0.15.2 在同一输入上同样段错（只有地址不同：`0x0` vs `0x18`）。因此这是 Zig 0.15.2 族的
行为，不是本 fork 的回归。

另一个必须知道的联动：`root_error_tracing` 的**默认值由 root 的 `-O` 派生**（`Debug` ⇒ true）。
所以“不给任何 `-ferror-tracing`”在 root 为 `Debug` 时已经等于“全开”，只在 `-OReleaseFast` /
`-OReleaseSmall` 时才等于“全关”。

**6.7 strip 的两级裁决。** root `-fstrip` 且 dep `-fno-strip`：`!llvm.dbg.cu` 存在（因为
`any_non_stripped` 阻止了整单元 strip），root 的函数不带 `!dbg`，dep 的带。root `-fstrip` 而 dep
不给 flag：dep 继承 `root_strip`，两者都不带 `!dbg`。

## 7. 最佳实践

### 7.1 主规则：一套选项给 root，其余 module 留空

```zig
const target = b.standardTargetOptions(.{});
const optimize = b.standardOptimizeOption(.{});

const root = b.createModule(.{
    .root_source_file = b.path("src/main.zig"),
    .target = target,        // 唯一一处
    .optimize = optimize,    // 唯一一处
});
const dep = b.createModule(.{
    .root_source_file = b.path("src/dep.zig"),
    // 不写 .target / .optimize / .pic / .code_model
});
root.addImport("dep", dep);
```

CLI 侧同一形状：把所有 per-module flag 写在第一个 `-M` 之前，后续 `-M` 不再带 flag：

```sh
zig build-exe -target aarch64-linux-gnu -mcpu=baseline -OReleaseFast \
  --dep dep -Mroot=src/main.zig -Mdep=src/dep.zig
```

理由：这些选项的**单元级落点只有一个**，而它只读 root；给非 root module 写同名选项，最好的情况是
被覆盖（多一份误导性输入），最坏的情况是分裂 ABI 或制造矛盾 IR。

**`-ferror-tracing` 必须全开或全关。** 它不属于上面两类中的任何一类（4.5、6.6）：签名看并集，
填写看 owner module。混合配置能编译、能链接，然后在运行期段错。

默认值也会参与这件事：`root_error_tracing` 在 root 为 `Debug` 时默认为 true，在
`ReleaseFast`/`ReleaseSmall` 时默认为 false。不给任何显式 flag 时，各 module 的 `error_tracing`
都继承同一个根值，与并集一致，所以是安全的；危险的是**显式**把 flag 只给某一个 module。

### 7.2 允许的例外

- **`-fstrip` 按 module**：它是逐函数属性，语义明确，且是“依赖模块保留调试信息、其余剥离”的
  正当手段（注意 `any_non_stripped` 会让整单元保留 `!llvm.dbg.cu`）。
- **`-fomit-frame-pointer` / `-mred-zone` / `-fstack-check` / `-fstack-protector` /
  `-fsingle-threaded` / `-fno-builtin` / `-fvalgrind` / `-ffuzz`**：纯函数级，可安全 per-module。
- **`-O` 用在依赖模块上**：只有当你**明确只要** `minsize`/`optsize` 或 Debug 的 `dbg.declare`
  形态时才成立；不要指望它改变 AIR 的安全检查或 pipeline。
- **C/C++ 源文件上的全套选项**（`-O`、`-fPIC`、`-mcmodel`、`-fstack-protector`、`-fsanitize-c` 等）：
  它们按 `CSourceFile.owner` 走完整的 per-module 语义（4.4），因为每个 C 文件本来就是独立翻译单元。
  但注意 `Compilation.Config` 的 `any_*` 并集仍按整体计算（ubsan 运行时、eh_frame_hdr、sanitizer
  运行库），所以“C 文件层面 per-module”不等于“运行时库也 per-module”。

### 7.3 要真正分离编译参数：分成 artifact

```zig
const dep_obj = b.addObject(.{
    .name = "dep",
    .root_module = b.createModule(.{
        .root_source_file = b.path("src/dep.zig"),
        .target = different_target,   // 独立单元，合法
        .optimize = .ReleaseSmall,
    }),
});
exe.addObject(dep_obj);
```

`zig build-obj` 产出的对象带自己的 triple、自己的 pipeline、自己的 `minsize optsize`。
这是唯一有稳定语义的“per-module 编译参数”，也是跨 arch/跨 CPU 混编的唯一正确途径。

### 7.4 每个 `createModule` 都显式写 `.optimize`

省略会走第 3.3 节的“先到先得”继承，菱形依赖下同一份 `b.zig` 会因 `addImport` 顺序得到
不同的 `builtin.mode`。显式写值消除这个不确定性——代价是与 7.1 的“只写一处”表述冲突时，
**以显式为准**：显式值不是“给非 root 设不同参数”，而是“固定继承结果”。

### 7.5 检查清单

- [ ] 所有 `-target` / `-mcpu` / `-mcmodel` / `-fPIC` 只出现一次，且在 root 的 `-M` 之前。
- [ ] 所有 per-module flag 都在它要作用的那个 `-M` **之前**（`-M` 会消费并清空）。
- [ ] 位置参数形式的 root，尾部 `-O` 会被丢弃；flag 写在源文件之前。
- [ ] 需要“依赖模块关安全检查”时用 `@setRuntimeSafety(false)`，不要用 `-O`。
- [ ] 需要“依赖模块不同目标/更强优化”时拆 artifact，不要用 `-M` 上的 flag。

## 8. 注意事项

1. **per-module 选项的声明期契约稳定，语义保证不存在。** CLI help 承诺“每个 `-M` 可带一套”，
   只覆盖解析进 `Package.Module`；哪些字段最终被 root 覆盖是实现细节。
2. **已有源码注释宣告这是过渡态。** `Zcu.getTarget()` / `Zcu.optimizeMode()` 的 doc comment 写
   "There is no global target/optimization mode for a Zig Compilation Unit" 并标 Deprecated，
   函数体却返回 root——这是**计划内**的违约。它被改成真正的 per-module 语义时，依赖“非 root 选项被忽略”
   的构建会改变产出。`zcu.getTarget()` 有近两百处调用点，改动面说明这是结构性重构而非
   顺手修补，但方向明确。
3. **`-mcpu` 比 `-target` 更危险，而不是更安全。** `-target` 至少会在编译期停住（triple 与签名不符，LLVM
   报错）；`-mcpu` 分叉的签名判定会让编译器 panic、让模块校验失败，或者两者都通过然后产出非法指令
   （6.5）。它看起来能用，只是因为在同 arch 的低风险形状下确实能用。
4. **`-O` 的四个值里，`ReleaseSmall` 的影响面最大**：它同时决定函数属性（`minsize`/`optsize`）、
   strip 默认值（`root_strip`）、`omit_frame_pointer` 默认值、`sanitize_c` 默认值、链接 gc-sections
   与 compiler-rt 的 `-O`。其中只有函数属性是 per-module 的。
5. **`-ferror-tracing` 是唯一会因混合配置而崩溃的选项**：签名看并集，填写看 owner module。
   只把它开在一个 module 上，产品能编译、能链接，然后在运行期段错（6.6）。
6. **`Compilation.Config` 的根快照在 `createModule` 的第一层就固定**：`root_optimize_mode`、
   `root_strip`、`root_error_tracing` 取自第一个 `-M`。后续 module 的 flag 只影响
   `Package.Module` 字段与 `any_*` 并集，不改这些根快照。
7. **不要用本 fork 的裁剪状态推断选项语义。** backend/linker 裁剪只降低可选后端集合，
   `Config.resolve` 里 `use_llvm`、`use_lld` 的强制分支不影响第 4 节的任何一条归属。

## 9. 为什么这是实现细节而非契约

- **落点唯一性是被迫的**：一个 `llvm.Module` 只有一个 `triple`、一个 `datalayout`、一个
  `TargetMachine`、一条 pass pipeline。任何“按 module 分裂”的语义在这些位置都无法表达，
  于是只能取一个值；取 root 是当前选择，不是唯一可能的选择。
- **AIR 层的违约是已知债**：`Zcu.optimizeMode()` 的存在本身就是“暂时只能全局”的标记。
  一旦 `Block` 侧改用 `ownerModule()`，`-Mdep -ODebug` 的含义会从“改函数属性”变成“改安全检查”。
- **继承的“父”取决于图遍历顺序**：`cli_mod.resolved` 的先到先得 + `StringArrayHashMap` 插入序，
  都是实现选择。换成确定性规则会让现有 `build.zig` 的产出变化。
- **`std.Build.Module.CreateOptions` 的注释是过时的**：它说 unspecified options "will be inherited
  from parent `Module` when inserted into an import table"，但 `appendZigProcessFlags` 只是
  “字段为空就不发 flag”，继承完全由编译器前端 `Package.Module.create` 完成，build system 不参与。

## 10. 复现命令

以 `R` / `D` 表示 root 与依赖模块的 `-O`，探针只需两个文件：

```zig
// root
const dep = @import("dep");
pub fn main() void { _ = own(1, 2); _ = dep.over(1, 2); }
pub noinline fn own(a: u32, b: u32) u32 { return a * b; }

// dep
pub noinline fn over(a: u32, b: u32) u32 { return a * b; }
```

```sh
# AIR 形态（安全检查跟谁）
./zig build-exe -O$R --verbose-air --dep dep -Mroot=root.zig -O$D -Mdep=dep.zig 2>air.log
grep -A14 'Begin Function AIR: root.own' air.log | grep -E 'mul_safe|%[0-9]+ = mul'
grep -A14 'Begin Function AIR: dep.over' air.log | grep -E 'mul_safe|%[0-9]+ = mul'

# pipeline 形态（post-IR 是否被折叠）
./zig build-exe -O$R --dep dep -Mroot=root.zig -O$D -Mdep=dep.zig -femit-llvm-ir=post.ll

# 函数属性（minsize/optsize）
./zig build-exe -O$R --verbose-llvm-ir=pre.ll --dep dep -Mroot=root.zig -O$D -Mdep=dep.zig

# 目标分裂
./zig build-exe --dep dep -Mroot=root.zig -target x86-linux-gnu -Mdep=dep.zig -femit-llvm-ir=t.ll
grep -E '^target triple' t.ll
```

`--verbose-llvm-ir` 是 optimization **之前**的模块，`-femit-llvm-ir` 是**之后**的模块；
两者对照即可分离“属性层”与“pipeline 层”。`--verbose-air` 是 AIR 层唯一入口。

ABI 分裂（6.5）的探针需要跨 module 按值传 `@Vector(8, f32)`：

```zig
// dep
pub noinline fn sum8(v: @Vector(8, f32)) f32 {
    var s: f32 = 0.0; var i: usize = 0;
    while (i < 8) : (i += 1) s += v[i];
    return s;
}
```

```sh
./zig build-exe -OReleaseFast -mcpu=baseline --dep dep -Mroot=r.zig -mcpu=x86_64_v3 -Mdep=d.zig -femit-bin=a
./a     # 期望 28，得到 6；两侧同 -mcpu 时得到 28
```

签名分叉（6.5 后半）用 `@Vector(16, f32)`（512 位）把 `evex512` 特例拉进来：

```zig
// dep.zig：返回值方向
pub noinline fn wide() @Vector(16, f32) { … }
// dep.zig：参数方向
pub noinline fn wide_arg(v: @Vector(16, f32)) f32 { return v[0]; }
```

```sh
# 返回值方向：一侧 v4（有 evex512）一侧 baseline
./zig build-exe -OReleaseFast -mcpu=x86_64_v4 --dep dep -Mroot=r.zig -mcpu=baseline -Mdep=d.zig -femit-bin=x  # 编译器 panic
./zig build-exe -OReleaseFast -mcpu=baseline   --dep dep -Mroot=r.zig -mcpu=x86_64_v4 -Mdep=d.zig -femit-bin=z  # 模块校验失败

# 参数方向：root v4 / dep baseline
./zig build-exe -OReleaseFast -mcpu=x86_64_v4 --dep dep -Mroot=r.zig -mcpu=baseline -Mdep=d.zig -femit-bin=w && ./w  # SIGILL
```

`-ferror-tracing` 混合配置（6.6）的探针需要两侧各有一个 `!u32` 包装函数，
**两侧用同名结构**以免差异被误归因于别的因素：

```zig
// dep.zig
fn deep() !u32 { return error.Deep; }
pub fn mid() !u32 { return deep(); }

// root.zig
const d = @import("dep");
fn deep() !u32 { return error.Deep; }
fn own() !u32 { return deep(); }
pub fn main() void {
    const a = d.mid() catch @as(u32, 7);
    const b = own() catch @as(u32, 9);
    if (a + b != 16) @panic("wrong");
}
```

```sh
./zig build-exe -fno-error-tracing --dep dep -Mroot=root.zig -ferror-tracing -Mdep=dep.zig -femit-bin=crash
./crash; echo $?    # 139（SIGSEGV）
```

约束口径：所有探针落在 `work/tmp/scratch/` 下，cache 走 `work/cache/`（`docs/conventions.md` §1）。
