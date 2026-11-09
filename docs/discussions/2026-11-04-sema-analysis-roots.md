# Sema 分析的“根”：ZIR 执行从哪里开始，什么只是被按需拉起

> **测量口径**：2026-11-04，stage3 编译器
> `0.15.2+ztask.c8d50d47912c698f9258f4541109456dffa9f40261ea64cc5e966493272a5e90`。
> 行号会随代码漂移，复核以函数名和注释为锚点。本文是讨论记录，不作判据；当前行为以源码为准。

## 0. 先记住三句话

1. **AstGen 是“按文件”的，Sema 是“按 AnalUnit”的。** AstGen 会把一个文件完整降成 ZIR，包括函数体、容器、甚至死代码里的语法和名字；Sema 不会顺着文件从头扫到尾，它只执行被“根”或“引用”拉到的 ZIR body。
2. **“import 了”不等于“分析了”。** `@import` 只有在所在表达式被 Sema 求值时才会创建目标文件的根类型；仅仅在源码里出现一个未使用的 `const a = @import("a.zig");`，不会让 a.zig 进入 Sema。
3. **进入一个 namespace 后，也不是所有 decl 都会分析。** namespace 扫描只强制三类东西：顶层 `comptime` 块、`export` 链接的命名 decl、test 声明（且 test 还有模块和过滤器条件）。普通 `const`/`var`/`pub fn` 仍然只登记，不分析。

把这三点合起来，才能回答“Sema 的根有哪些”：根不是单指 `main` 文件，而是一组**驱动层种子 + 命名空间自动项 + 引用需求 + 编译器隐式需求**。

## 1. 背景：Sema 在编译管线里的位置

### 1.1 管线

```text
源文件
  └─ AstGen（逐文件）──> ZIR（声明 + 各 body + import 表）
        └─ Sema（按 AnalUnit，惰性）──> AIR
              └─ codegen（LLVM / 自托管后端）──> 目标文件
                    └─ link
```

- **AstGen** 负责词法、语法、作用域、名字解析，生成 ZIR。它不是只做 parse：还能报“use of undeclared identifier”这类错误，所以死代码里的名字错误也可能在这里暴露。
- **Sema** 才做类型检查、comptime 求值、泛型实例化、生成 AIR。它按需执行，未使用的 decl 可以一直没有类型错误，直到某条路径真的需要它。
- **codegen/link** 消费已经分析好的 AIR、Nav 和类型。它们不会自己发现一个新的源码 decl 再回头要求 Sema 分析；source 发现发生在 Sema 之前或 Sema 的引用边里。

AstGen 的“按文件”还有一个容易忽略的后果：**import 的发现是 eager 的**。AstGen 会把 `@import("...")` 字面量记进每文件的 import 表（`lib/std/zig/AstGen.zig:248`、`:9388`），`Compilation` 在 AstGen 阶段会更新 import_table 里的文件（`src/Compilation.zig:4843`），并为新发现的路径 import 继续派发 AstGen（`src/Compilation.zig:5555`）。所以：

- 未使用的路径 import 仍会被解析和 AstGen，语法错误会报；
- 但该文件的 `comptime` 块、类型错误、`@compileError` 不会执行，因为它们属于 Sema。

模块（`@import("some_module")`）的根文件也会在模块表建立时进入 import_table，因此同样会被 AstGen；但 Sema 是否进入它，要看 import 表达式是否真的被求值。后文的“边界表”会展开这些情况。

### 1.2 ZIR 和 `Zir.Decl`

一个 Zig 文件降成一份 ZIR，里面有一个 `main_struct_inst` 代表**文件根 struct**，以及一组 `Zir.Decl`。每个 `Zir.Decl` 对应源码里的一个声明，带：

- `kind`：`@"comptime"`、`@"const"`、`@"var"`、`@"test"`、`decltest`、`unnamed_test`；
- `linkage`：`normal`、`@"extern"`、`@"export"`；
- `type_body` / `value_body` / `align_body` / `linksection_body` / `addrspace_body` 等 ZIR body。

定义见 `lib/std/zig/Zir.zig:2775`。几个关键映射：

- **文件本身是一个 struct**，所有顶层声明都属于它的 namespace。
- **顶层 `comptime { ... }` 不是普通命名 decl**：AstGen 把它降成一个无名、`kind = .@"comptime"` 的声明（`lib/std/zig/AstGen.zig:4790`，最终 `setDeclaration(... .kind = .@"comptime")`）。
- **`export` 不是可见性**，而是 `linkage = .@"export"`；`pub` 只影响可见性，不产生链接根。
- **`test` 声明**也会变成命名/无名的 decl，其值是一个函数。

### 1.3 Sema 的执行单位：`AnalUnit`

把 Sema 理解成一个“按需执行的 ZIR 虚拟机”是合适的：`Sema` 是解释器，ZIR body 是指令流，`InternPool` 是堆/全局状态。但它不是“一个文件一个 VM 从头跑到尾”，而是以 `InternPool.AnalUnit` 为键做记忆化。`src/InternPool.zig:393` 定义了六种单元：

| `AnalUnit` | 含义 | 典型来源 |
|---|---|---|
| `.@"comptime"` | 执行一个顶层 `comptime` 声明的 body | namespace 扫描 |
| `.nav_val` | 解析一个命名 decl 的**值** | decl 被引用、export、test |
| `.nav_ty` | 解析一个命名 decl 的**类型** | 只取类型、类型布局、nav_val 的隐式配对 |
| `.type` | 解析一个 struct/union/enum 的类型、字段、布局 | 类型被引用、`resolve_type_fully` |
| `.func` | 分析一个具体运行时函数的 body | 调用、取函数地址、export、test、panic |
| `.memoized_state` | 解析编译器内置状态（panic、VaList、assembly） | `@TypeOf`/panic 等隐式查找 |

每个单元执行时创建一个 `Sema` 实例，`Sema.analyzeBodyInner` 是解释 ZIR 的主循环（`src/Sema.zig:1126`）；`resolveInlineBody` 用于 comptime / inline 求值（`:1096`），`analyzeFnBody` 用于函数体（`:1047`）。分析结果写回 `InternPool`：Nav 的状态、类型布局、函数实例的分析状态等；函数 AIR 则交给后续的 `codegen_func` job，comptime 副作用记录在 `Zcu` 的单元状态里。

一个重要的细节：**`.nav_val` 和 `.nav_ty` 是隐式互相引用的**。为了省内存，编译器不为这对关系存显式 reference 表项，而是在 `src/Zcu.zig` 的 `resolveReferencesInner` 里成对入队（`nav_val`／`nav_ty` 分支）。所以“解析 decl 的类型”和“解析 decl 的值”在可达性上通常一起出现，但实际执行仍分先后，且函数 body 是第三个单元（`.func`）。

### 1.4 namespace、`Nav` 和容器

每个文件根 struct、每个命名 struct/union/enum/opaque 都有自己的 namespace。namespace 里分四类：

- `pub_decls` / `priv_decls`：命名 decl，对应 `InternPool.Nav`；
- `comptime_decls`：顶层 `comptime` 块，对应 `InternPool.ComptimeUnit`；
- `test_decls`：test 声明，仍然以 `Nav` 形式存在。

namespace 的创建和扫描由 `Zcu.PerThread.scanNamespace` 完成（`src/Zcu/PerThread.zig:2555`）。它做的是：

1. 遍历该容器声明里的全部 decl；
2. 为普通命名 decl 建 `Nav`，但**不分析其值/类型**；
3. 为 `.@"comptime"` 建 `ComptimeUnit`；
4. 登记 test decl；
5. 按条件把需要自动分析的单位加入工作队列。

扫描完成后，普通 decl 处于“已登记、未解析”的状态；只有后续引用才把 `.nav_ty` / `.nav_val` 拉起来。这个“扫描但不分析”的区分，是理解整个按需模型的关键。

### 1.5 需求怎样传播

Sema 中的需求有两种形态：

- **同步 `ensure*`**：当前正在执行的单元马上需要某个结果，例如 `ensureNavValUpToDate`、`ensureNavTypeUpToDate`、`ensureTypeUpToDate`、`ensureFuncBodyUpToDate`、`ensureMemoizedStateUpToDate`。调用者会阻塞等待（或在同一线程递归分析）。
- **队列 job**：可以独立、稍后做的分析，例如 `analyze_comptime_unit`、`analyze_func`、`resolve_type_fully`、`codegen_func`、`link_nav`、`link_type`。`Compilation.performAllTheWork` 的工作循环从工作队列取出 job（`src/Compilation.zig:5015`）。

`Zcu.resolveReferences` 则是另一套**可达性镜像**：它从 analysis root 的根类型出发，沿着 reference 表、类型引用表、namespace 自动项走一遍，返回“哪些单元能从根到达”。返回值里 `null` 表示该单元是根（`src/Zcu.zig:4162` 的注释）。这套逻辑主要服务增量编译和引用追踪；它必须与首次分析时的入队逻辑锁步，源码里明确写了 “Keep in sync with analysis queueing logic in `Zcu.PerThread.ScanDeclIter.scanDecl`”（`src/Zcu.zig:4232`）。

## 2. Sema 的根清单

下面按“从外到内”分层。每一层都能单独把某个单元拉进 Sema。

| 层 | 根/入口 | 谁触发 |
|---|---|---|
| 驱动层 | `analysisRoots` 的模块根文件 | `Compilation` 初始 queue |
| namespace 层 | 顶层 comptime、export、test | `scanNamespace` / `scanDecl` |
| 引用层 | decl、类型、函数调用、函数指针、import | 已分析单元的需求边 |
| 编译器内部 | panic body、`memoized_state`、builtin | Sema 内部 `ensure*` |
| codegen/link | `resolve_type_fully`、`link_*`、`codegen_func` | job 队列，消费已解析结果 |
| 增量 | `outdated` 集合 | `findOutdatedToAnalyze` |

一句话判别：**一个单元会被分析，当且仅当它由上述某一层直接入队，或被一个已经执行的单元引用；增量下再叠加“过期单元重新分析”。**

### 2.1 驱动层：模块 analysis roots

`Zcu.analysis_roots_buffer` 保存编译器初始要分析的模块（`src/Zcu.zig:337`）。在 `Compilation` 准备阶段，它被填成：

| 根 | 条件 | 代码 |
|---|---|---|
| `std` | 总是 | `src/Compilation.zig:3065` |
| `main_mod` | `zig test` 且与 `std` 不同 | `:3071` |
| `compiler_rt` | 链接了 compiler_rt | `:3076` |
| `ubsan_rt` | 链接了 ubsan runtime | `:3081` |

然后 `performAllTheWork` 为每个根模块排一个 `.analyze_mod` job（`src/Compilation.zig:4977`）。`semaMod`（`src/Zcu/PerThread.zig:1754`）只做一件事：如果该模块的根文件还没有根类型，就调用 `semaFile` 创建根 struct、扫描 namespace（`:1871`、`:1763`）。**它不会分析该模块的所有 decl**，只是建立 namespace 并触发自动项。

这里要区分两个表：

- `module_roots`：所有已声明模块到根文件的映射，用于 import 解析和 AstGen。它包含大量**不会**被 Sema 分析的模块。
- `analysisRoots`：上述 1–4 个模块，是 Sema 的初始种子。

普通可执行文件的根源文件并不在 `analysisRoots` 里，但通常会通过下面的链到达：

```text
std（analysis root）
  └─ std/std.zig 的顶层 comptime { _ = start; }（lib/std/std.zig:180）
       └─ start.zig 的 const root = @import("root");（lib/std/start.zig:3）
            └─ root 文件的根 struct 被创建、namespace 被扫描
                 └─ start.zig 的 callMain / root.main() 引用 main，排入 .func
```

所以 `main` 不是一个编译器硬编码的特殊根；它是 start 代码引用 `root.main` 后，由普通的 `.func` 引用边拉起来的。`std` 自己之所以总是被分析，是因为它是 driver root；它顶层的 `comptime` 块又刚好负责把 start 和 root 串起来。这也解释了一个常见现象：**根文件自己的顶层 `comptime` 块总会执行**，即使 `main` 什么都没引用。

### 2.2 命名空间扫描层：自动根

当文件根类型或任意容器类型被创建时，`scanNamespace` 会扫描整个 namespace。`ScanDeclIter.scanDecl`（`src/Zcu/PerThread.zig:2654`）按 decl 种类决定是否立即排队：

| decl 种类 | 是否自动分析 | 说明 |
|---|---|---|
| `.@"comptime"` | **是** | 每个顶层 comptime 块建 `ComptimeUnit`，加入 `namespace.comptime_decls`，并在首次扫描时排 `analyze_comptime_unit`（`:2708`、`:2777`） |
| `const` / `var`（`linkage == .@"export"`） | **是** | 命名 decl 的 `nav_val` 入队；变量走 `link_nav`，函数还会进一步排 body |
| `const` / `var`（普通 / `extern`） | 否 | 只登记 `Nav`，等引用 |
| `test` / `decltest` / `unnamed_test` | 条件性“是” | 仅 `is_test`、`file.mod == main_mod`，且命名 test 匹配 `test_filters`；无名 test 不看过滤器 |

普通 `fn` 在 ZIR 里也是 `const` 声明，因此上表的 `const` 行已经覆盖它：`pub fn` 不会因为可见性而分析 body，除非被调用/取地址/export/test/panic 等。

test 的函数 body 还有一步：`scanDecl` 只把 test 的 `nav_val` 入队；`Compilation.processOneJob` 在 `.analyze_comptime_unit` 完成后再检查 `test_functions`，并调用 `ensureFuncBodyAnalysisQueued` 排 `.func`（`src/Compilation.zig:5172`、`:5188`）。export 的函数 body 则在 `analyzeNavVal` 里通过 `sema.analyzeExport` → `maybeQueueFuncBodyAnalysis` 排入（`src/Sema.zig:6273`、`:33102`）。

**这套自动根是递归的**：不只文件根，任何 struct/union/enum/opaque 类型被 Sema 创建时都会 `scanNamespace`（例如 `src/Sema.zig:2958` 的 `zirStructDecl` 在 `:3060` 调用它）。因此：

- 一个嵌套容器 `const S = struct { comptime { ... } };` 的块，只有在 `S` 这个类型被解析时才执行；
- 一旦 `S` 被解析，`S` 的 namespace 里的所有顶层 comptime 块、export、test 都会按同一规则成为根；
- `comptime` 块和 export 的“自动”不是全局的，而是**以 namespace 被激活为前提**。

`pub` 在这里没有任何特殊作用。`pub` 只是跨文件可见性；`export` 才是“即使没人引用也要生成符号”的链接根。二者不要混用。

### 2.3 引用层：按需拉起的单元

自动根之外，绝大多数单元靠引用边进入。常见入口如下：

| 源码/操作 | 被拉起的单元 | 代码锚点 |
|---|---|---|
| `@import("a.zig")` 被求值 | a.zig 文件根类型、namespace 扫描，进而 comptime/export/test 自动根 | `src/Sema.zig:15489` → `src/Zcu/PerThread.zig:600` |
| `a.foo` / `a.SomeType` | `a` 的值（通常是 import），然后 `foo`/`S` 的 `nav_ty`/`nav_val` | `src/Sema.zig:6553`、`:6576`、`:6606` |
| 取 decl 地址 `&a.foo` | `nav_ty`，必要时 `nav_val`，最终 `.func` body | `src/Sema.zig:33029`、`:33102` |
| 运行时调用 `a.foo()` | callee 的 `.func` body | `src/Sema.zig:9252` 的 `ref_func` 分支 |
| 函数指针被传递/存储 | `.func` body | `src/Sema.zig:4407` |
| 泛型函数实例化 | 具体 `.func` 实例的 body | 调用路径创建实例后排队 |
| 类型出现在字段/参数/返回类型 | `.type` 解析，字段类型递归；容器的 namespace 自动根 | `src/Type.zig:3768`、`src/Sema.zig:2958` |
| `@cImport(...)` | cimport.zig 文件根、其 namespace | `src/Sema.zig:5729` |
| `@export(&f, ...)` 在已分析代码里 | `analyzeExport` → 可能的 `.func` body | `src/Sema.zig:6273` |
| `@hasDecl(a, "x")` / `@typeInfo` 反射 | 先解析 `a` 的 namespace，因此也触发文件/容器自动根 | `lookupInNamespace` / 类型解析 |

这里最容易混淆的是**“decl 值”和“函数 body”不是同一个单元**：

```zig
const t = @import("target.zig");

pub fn main() void {
    _ = t.bodyError;   // 只求值 t 的 nav_val；不排 body
    _ = &t.bodyError;  // 取地址，函数指针有运行期表示；排 body
    t.bodyError();     // 调用；排 body
}
```

如果 `target.zig` 的 `bodyError` 函数体里有 `@compileError`，前一种写法不会触发，后两种会。这是实测结果，也是 `.nav_val` 与 `.func` 分离的直接后果。

另外，**import 表达式本身也是按需的**：

```zig
const a = @import("a.zig"); // 只是登记了一个 const decl
pub fn main() void {}       // 不引用 a：Sema 不会求值 import
```

而一旦 `main` 里出现 `_ = a;`、`a.foo()`、`a.S` 等，`a` 的 `nav_val` 被求值，`zirImport` 才创建 a.zig 的根类型，随后整个 a.zig 顶层 namespace 被扫描，所有顶层 comptime 块一起入队——即使它们和 `foo` 毫无关系。

### 2.4 编译器隐式根

有些单元不是源码直接写的，而是 Sema 在分析过程中为了满足语言/后端需求而拉起的：

- **panic handler**：安全检查和运行时错误需要 panic 函数时，`preparePanicId` 会排 panic 函数的 `.func` body（`src/Sema.zig:28102`、`:28112`）。所以即使源码没有显式调用 panic，一段带边界检查/除法/溢出的代码也可能把 panic 侧的分析拉进来。
- **`memoized_state`**：`std.builtin.Panic`、`VaList`、`assembly` 等由目标/用户配置决定的内置值，按阶段解析（`src/InternPool.zig:455`、`src/Sema.zig:32956`）。它们不是源码 decl，而是编译器维护的全局状态。
- **`builtin` 模块**：由编译器生成；通常由 `@import("builtin")` 或 `std.builtin` 的类型查找触发，才创建根类型；`builtin.test_functions` 在 test 模式下由 `populateTestFunctions` 填充（`src/Zcu/PerThread.zig:3283`）。
- **test 函数表**：test 声明在其 namespace 被扫描时是自动根；`builtin.test_functions` 只是把这些 test 的指针收集成数组，供 test runner 使用。它不决定 test 是否被分析，决定权在 `scanDecl` 的条件。
- **compiler_rt / ubsan_rt 的导出符号**：这两个模块是 driver root；其根 namespace 被扫描后，`export` 链接的 decl 自动入队。这是运行时函数库不需要被用户源码引用也能生成的原因。

### 2.5 codegen / link 层

严格说，codegen 和 link **不是 Sema 的新根**，它们消费已经分析好的结果；但它们会排两类“需要类型/值先就绪”的 job：

| job | 作用 | 是否反向触发 Sema |
|---|---|---|
| `resolve_type_fully` | 完成 struct/union/enum 的字段、布局、对齐 | 是，`Type.resolveFully` 会解析字段类型（`src/Type.zig:3768`） |
| `link_type` | 为目标文件生成类型/调试信息 | 否，要求类型已 resolved |
| `link_nav` | 输出一个已解析 Nav 的常量/全局，或为函数建立目标符号 | 否，Nav 已 fully resolved |
| `codegen_func` | 消费 `.func` 的 AIR 生成机器码 | 否，body 已分析 |

文件根类型在 `createFileRootStruct` 里会排 `resolve_type_fully`，并在非 strip 时排 `link_type`（`src/Zcu/PerThread.zig:1824` 附近）。容器类型创建时也会排 `resolve_type_fully`（以及条件性的 `link_type`，例如 `src/Sema.zig:3062`）。这些 job 让类型布局先于 codegen 完成，但它们不会凭空发现一个未被引用的普通 decl。

### 2.6 增量层

增量编译不会改变“根”的定义，但会改变“这次是否重新执行”：

- `analysisRoots` 仍是种子集合；`updateFileNamespace` 会重新扫描受影响的 namespace（`src/Zcu/PerThread.zig:1841` 附近）。
- `outdated` / `potentially_outdated` / `outdated_ready` 记录需要重新分析的单位；主循环在没有 job 时用 `findOutdatedToAnalyze` 取下一个（`src/Zcu.zig:3281`）。
- `resolveReferences` 从根类型出发计算可达集合；没有被引用的单元不在其中，不会因为这次遍历被重新拉起（增量重分析仍由 `outdated` 集合驱动）。
- 未过期的单元直接复用上次结果，**不重新执行**。所以“首次分析一定执行”与“每次重建都执行”不是一回事；可观察的副作用是否会重放，取决于该副作用自己的缓存/重放机制。
- 只要本轮 AstGen 有失败，`skip_analysis_this_update` 会置位（`src/Compilation.zig:4960`），整轮 Sema 被跳过。因此一个未被 Sema 使用的文件如果有语法错误，仍可能阻止所有 comptime 执行；这不是惰性失效，而是流水线在 Sema 之前就停了。

## 3. 典型传播链

### 3.1 一个 hello world 的可执行文件

```text
analysis root: std
  └─ std/std.zig 根 namespace 被扫描
       └─ 顶层 comptime { _ = start; } 入队并执行
            └─ start.zig 根 namespace 被扫描
                 └─ start.zig 的 comptime 逻辑 @export 入口包装
                      └─ callMain / root.main 引用 main
                           └─ root 文件根 namespace 被扫描
                                └─ root 的顶层 comptime 块执行
                                     └─ main 的 .func body 入队
```

`main` 的 body 不是“因为叫 main”被特殊分析的；它是 start 代码引用它的结果。根文件的顶层 comptime 块则是在 root 文件根类型创建、namespace 扫描时自动入队的。

### 3.2 `a.zig` 的顶层 comptime 与 `a.foo()`

```zig
// a.zig
comptime { @compileError("a.zig top-level comptime ran"); }
pub fn foo() void {}
```

```zig
// main.zig
const a = @import("a.zig");
pub fn main() void {
    a.foo();
}
```

路径：

1. `a.foo` 需要先求值 `a` 的 `nav_val`；
2. `a` 的初始化是 `@import("a.zig")`，`zirImport` 调 `ensureFileAnalyzed`；
3. `semaFile` 创建 a.zig 的根 struct；
4. `scanNamespace` 扫描 a.zig 全部顶层 decl；
5. `.@"comptime"` 建 `ComptimeUnit` 并入队；
6. 队列执行 `analyzeComptimeUnit`，`@compileError` 触发；
7. 同时 `foo` 的调用路径继续走 `ref_func`，排 `foo` 的 `.func`。

所以 a.zig 的顶层块会执行，即使它写在 `foo` 后面、即使 `foo` 完全不引用它。

### 3.3 嵌套容器

```zig
pub const S = struct {
    comptime { @compileError("S comptime ran"); }
};
```

- `a.foo()` 只激活 a.zig 的文件根 namespace，**不会**创建 `S` 的类型，因此 S 的块不执行。
- `_ = a.S;` 会解析 `S` 的 `nav_ty`，创建 struct 类型，调用 `scanNamespace`，此时 S 的块才入队。
- 只要 S 被用作字段类型、参数类型、返回类型或 `@TypeOf`，都会走到同一路径。

### 3.4 test

- test 声明在 namespace 扫描时登记；满足 `is_test`、`file.mod == main_mod`、过滤器条件时，其 `nav_val` 入队。
- test 的 `.func` body 在 `Compilation.processOneJob` 里补排。
- 被 import 的主模块文件里的 test 会运行；依赖模块里的 test 不会运行（`file.mod != main_mod`）。
- 嵌套容器里的 test 需要该容器类型被解析，才会随 namespace 扫描登记；只写在未被引用的 struct 里不会运行。这个行为已用 `zig test` 实测。

## 4. 边界表

| 写法/场景 | AstGen | Sema | 结论 |
|---|---|---|---|
| 未引用的 `const a = @import("a.zig");` | 解析 a.zig，报语法/名字错误 | 不求值 import | a.zig 的 comptime 块、类型错误、`@compileError` 不触发 |
| `if (false) { _ = @import("a.zig"); }` | 仍记录 import 并 AstGen a.zig | 死分支不求值 | a.zig 的 Sema 不执行 |
| `_ = a;` / `_ = a.foo;` | 无额外 | 求值 a 的 `nav_val`，扫描 a.zig namespace | 顶层 comptime/export/test 自动根生效；`foo` body 不排 |
| `_ = &a.foo;` | 无额外 | 取函数地址，函数指针有运行期表示 | 排 `foo` 的 `.func` body |
| `a.foo();` | 无额外 | 调用 | 排 `foo` 的 `.func` body |
| `pub fn unused()` | 完整解析函数体 | 不分析 | body 里的 `@compileError`/类型错误不触发 |
| `export fn unused()` 在已激活 namespace | 解析 | namespace 扫描时 `nav_val` 入队，`analyzeExport` 再排 body | 会生成符号；即使 Zig 代码没人引用 |
| 同上，但文件/容器从未被 Sema 激活 | 可能已 AstGen | 不扫描 namespace | 不会生成符号 |
| 嵌套 `const S = struct { comptime {...} }` | 解析 | 只有 S 类型被解析才扫描 S 的 namespace | `a.foo()` 不触发 S，`_ = a.S` 触发 |
| 嵌套 struct 里的 `test` | 解析 | 只有 S 类型被解析才登记 test | 未被引用的嵌套 test 不运行 |
| 主模块、已 import 的文件里的 test | 解析 | namespace 扫描登记，按过滤器入队 | 会运行 |
| 依赖模块里的 test | 解析 | `file.mod != main_mod` | 不运行 |
| 根文件的顶层 comptime | 解析 | 根文件根类型创建时扫描 | 正常 exe/obj/test 下总执行 |
| `std` 的顶层 comptime | 解析 | `std` 是 driver root | 总执行（例如 `_ = start`） |
| 未使用的模块根文件 | AstGen 会更新 | 不作为 analysis root；若没有被 Sema 求值的 import 指向它，就不扫描 namespace | 其 comptime/export 不执行；语法错误仍可能在 AstGen 暴露 |
| `@compileError` 在未实例化泛型函数里 | 解析 | 不实例化 | 不触发 |
| `@compileError` 在已调用的 comptime 函数里 | 解析 | 作为调用者 comptime 求值的一部分执行 | 触发 |
| 语法错误在未使用的 import 文件里 | AstGen 报错 | 本轮 Sema 被整体跳过 | 构建失败；不代表该文件被 Sema 分析 |
| `zig ast-check` | 只跑 AstGen | 不跑 Sema | 只能发现 AstGen 层问题 |

## 5. 怎么观察和验证

- **看引用链**：`-freference-trace=...` 会把错误从根到现场的引用路径打出来。顶层 comptime 的错误通常会显示 `a: main.zig:1:19`，说明是 import 的 `nav_val` 把它拉起来的。
- **看 Sema 日志**：带 logging 的构建可用 `--debug-log sema`、`--debug-log sema_zir`。前者能看到 `scanDecl queue ...`、`ensure...`、`handle unit` 等；后者能看 ZIR 逐条执行。
- **看 AIR**：`--verbose-air` 只对真正分析了 body 的函数打印 AIR；没打印的函数通常就是 body 没被排。
- **隔离 AstGen**：`./zig ast-check file.zig` 只跑 AstGen；用它区分“语法/名字错误”与“Sema 惰性”。
- **隔离 codegen**：`build-exe -fno-emit-bin` 仍会跑 Sema，但不会产出二进制；适合观察 comptime/类型错误。
- **看导出符号**：`-femit-bin` 后用 `nm`/`llvm-nm` 检查 `export` 是否真的生成；比读源码更直接。
- **看 test**：`zig test` 加 `--test-filter`；嵌套 test 是否运行可以直接用 `std.debug.print` 观察。
- **临时探针**：在疑似的 comptime 块/函数体里放 `@compileError` 或 `@compileLog`，看它是否触发；注意这会改变编译结果，只用于定位。

## 6. 代码地图

> 下表行号是 2026-11-04 的测量水线；`Sema.zig`／`Zcu.zig` 在 2026-11-06 后又有改动，行号已整体漂移。
> 复核时按函数名检索，不要按行号跳转。

| 位置 | 作用 |
|---|---|
| `lib/std/zig/AstGen.zig:4790` | 顶层 comptime 降成无名 `.@"comptime"` decl |
| `lib/std/zig/AstGen.zig:9388` | `@import` 生成 ZIR 并登记 import 表 |
| `src/Compilation.zig:3063` | 填充 `analysisRoots` |
| `src/Compilation.zig:4843` | AstGen 阶段更新 import_table 中的所有文件 |
| `src/Compilation.zig:4977` | 为 analysis roots 排 `.analyze_mod` |
| `src/Compilation.zig:4960` | AstGen 失败时 `skip_analysis_this_update` |
| `src/Compilation.zig:5172` | test 的 `.func` body 补排 |
| `src/Zcu/PerThread.zig:600` | `ensureFileAnalyzed`：创建/更新文件根 |
| `src/Zcu/PerThread.zig:1754` | `semaMod`：analysis root 的入口 |
| `src/Zcu/PerThread.zig:1871` | `semaFile`：创建文件根 struct |
| `src/Zcu/PerThread.zig:2555` | `scanNamespace`：扫描 namespace |
| `src/Zcu/PerThread.zig:2654` | `ScanDeclIter.scanDecl`：自动根的判定 |
| `src/Zcu/PerThread.zig:2777` | 自动根的入队条件 |
| `src/Zcu/PerThread.zig:854` | `analyzeComptimeUnit`：执行 comptime body |
| `src/InternPool.zig:393` | `AnalUnit` 六种单元 |
| `src/Zcu.zig:4162` | `resolveReferences`：可达性镜像 |
| `src/Zcu.zig:4232` | 与 `scanDecl` 锁步的注释 |
| `src/Zcu.zig:3281` | `findOutdatedToAnalyze`：增量重分析 |
| `src/Zcu.zig:3565` | `ensureFuncBodyAnalysisQueued` |
| `src/Zcu.zig:3588` | `ensureNavValAnalysisQueued` |
| `src/Sema.zig:1126` | `analyzeBodyInner`：Sema 的 ZIR 主循环 |
| `src/Sema.zig:15489` | `zirImport`：Sema 侧的 import 入口 |
| `src/Sema.zig:6553` | `zirDeclRef` / `decl_val` 引用路径 |
| `src/Sema.zig:6606` | `lookupInNamespace` |
| `src/Sema.zig:32969` | `ensureNavResolved` |
| `src/Sema.zig:33102` | `maybeQueueFuncBodyAnalysis` |
| `src/Sema.zig:6273` | `analyzeExport` |
| `src/Sema.zig:28102` | `preparePanicId`：隐式 panic body |
| `src/Type.zig:3768` | `Type.resolveFully`：类型布局的递归解析 |
| `lib/std/std.zig:180` | `comptime { _ = start; }`，串起 start 和 root |
| `lib/std/start.zig:3` | `const root = @import("root");` |

## 7. 对写代码和改编译器的启示

### 7.1 写 Zig 代码

- **不要用“文件里有没有 comptime 块”来推断它会不会执行。** 要看该文件的 namespace 是否被激活：被 Sema 求值的 `@import`、被解析的类型、被引用的 decl，都会激活它。
- **顶层 comptime 块适合做“模块级断言/注册”**，因为它随 namespace 激活执行；不适合做“只有用某个函数才初始化”的逻辑。后者应放进函数、comptime 函数，或由该函数引用的 lazy decl。
- **`pub` 不是链接根。** 需要“即使没人调用也生成”的符号用 `export`；但 `export` 也要求所在 namespace 被 Sema 激活。
- **未使用的代码不会被类型检查。** 这是惰性分析的设计结果，不是 bug；不要依赖“编译通过”证明所有死代码都合法。
- **语法错误例外。** AstGen 仍会读所有已登记的模块根和路径 import，所以未使用文件的语法/名字错误可能让整个构建失败。
- **test 的可见性由模块和 namespace 激活共同决定。** 依赖模块的 test 不会因为被 import 就运行；嵌套容器的 test 需要容器类型被解析。

### 7.2 改编译器

- 如果要新增一种“namespace 扫描时自动分析”的 decl 种类，必须同时改两处：
  1. `Zcu.PerThread.ScanDeclIter.scanDecl` 的首次入队逻辑（`src/Zcu/PerThread.zig:2777`）；
  2. `Zcu.resolveReferencesInner` 的增量可达性逻辑（`src/Zcu.zig:4232` 起，注释明确要求锁步）。
  只改一处会让首次编译与增量编译对“哪些声明是根”产生分歧。
- 新增容器种类/容器成员时，确认 `scanNamespace` 是否在该类型的分析路径上被调用；否则它的 comptime/export/test 永远不会成为根。
- 新增 driver root 时，除了 `analysis_roots_buffer`，还要考虑 `resolveReferencesInner` 用同一组根类型做可达性种子；数组当前固定为 4（`src/Zcu.zig:338`），扩容要一起改。
- 不要把 `link_nav` / `link_type` 当成 Sema 的发现机制：它们只消费已解析结果。真正的 source 发现只在 AstGen 的 import 表、Sema 的 import 表达式和引用边里。

## 8. 实测记录

以下形状在 2026-11-04 的 stage3 上用 `build-exe -fno-emit-bin`、`build-exe -femit-bin`、`zig test` 验证；只列观察，不把临时探针留进仓库。

| 形状 | 观察 |
|---|---|
| `const a = @import("a.zig"); pub fn main() void {}`，a.zig 顶层 `comptime { @compileError(...) }` | 编译通过，块不执行 |
| 同上，`main` 里 `_ = a;` 或 `a.foo();` | 触发 a.zig 顶层块错误 |
| a.zig 的块放在 `foo` 之后，`main` 调 `a.foo()` | 仍触发；块与 foo 的相对位置无关 |
| `_ = a.foo;` vs `_ = &a.foo;` vs `a.foo()`，foo 体里 `@compileError` | 只有后两者触发 body |
| a.zig 里 `S` 的 comptime 块，`main` 调 `a.foo()` | 不触发 S |
| 同上，`main` 里 `_ = a.S;` | 触发 S |
| `if (false) { _ = @import("a.zig"); }` | 不触发 a.zig 的 Sema |
| 未使用 import 的 a.zig 里有语法错误 | AstGen 报错，构建失败 |
| 未使用 import 的 a.zig 里有 `export fn` | `nm` 看不到该符号 |
| 同上，但 `main` 里 `_ = a;` | `nm` 能看到该符号 |
| 模块 a 的根文件有顶层 `comptime { @compileError(...) }`，根文件只在不被引用的 const 里 `@import("a")` | 编译通过，模块块不执行 |
| 主模块中被 import 的文件里的 test | 随 `zig test` 运行 |
| 依赖模块（`-Mb=...`）里的 test | 不运行 |
| 嵌套 struct 里的 test，struct 未被引用 | 不运行 |
| 同上，test 里 `_ = S;` | 运行 |

这些读数与“namespace 激活 + 自动根 + 引用边”的模型一致；如果后续代码改动让其中某一条变化，优先检查 `scanDecl` / `resolveReferencesInner` 的锁步关系。
