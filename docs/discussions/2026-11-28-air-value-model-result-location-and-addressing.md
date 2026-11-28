# AIR 值引用、结果位置与取址生命周期

> **地位**：讨论档，供查证与教学，不作判据。语义冲突时以 `docs/z-spec.md`、`doc/langref.html.in` 与现行源码为准。
> **测量水线**：2026-11-28，stage3 `0.15.2+ztask.4f97f83ca866943fdfc7ea4a08545b01e8affb767e8b0f85cc29b4a338012886`，Debug；AIR 来自 `--verbose-air`，LLVM IR 来自 `-femit-llvm-ir`。取证函数体时必须实际调用该函数，否则它不进 Sema。
> **术语边界**：AIR 采用“按定义点命名、单一定义”的值引用模型；不把 AIR 称为 SSA，`docs/conventions.md` §8.1 已退役 `ssa` 一词。本文的 result location 指前端 `AstGen.ResultInfo.Loc`，不是 lowering pass 的 `CallResultTarget`。

## 1. 心智模型：三次独立决定

理解本文所有现象，只需把下面三件事分开：

```text
① AstGen 先按上下文选 RL
        ↓
② expr 在该 RL 下求值；Sema 判定结果是 comptime 值还是运行期 Ref
        ↓
③ 若上下文需要 place，再决定 pointee 的存储归属
```

### 1.1 RL 先于求值

“先求值、再决定要不要取址”不是准确模型。`.address_of` 在调用 `expr` 前就给操作数设置 `.ref` / `.ref_coerced_ty`；`.ptr` / `.inferred_ptr` 也在初始化表达式求值前选定。表达式是在该 RL 下被求值的。

因此：

- place 表达式拿到 `.ref` 时直接产出指针，**不先算出值再取址**；
- rvalue 拿到 `.ref` 时，`rvalueInner` 才补一条 `.ref` ZIR 指令；Sema 随后物化或走 `uavRef`；
- 匿名 init 拿到 `.ptr` 时，字段以字段指针为 RL 求值，而不是先构造整个聚合值。

### 1.2 Sema 的结果只有两类表示

| 解析结果 | 表示 | 后续 |
|---|---|---|
| comptime-known | InternPool 值 `Ref` | 可常量折叠；取址走 `uavRef` / `analyzeNavRef` |
| runtime-known | AIR 指令结果 `Ref` | 后端按指令解析；需要 place 时看现有 place 或新建槽 |

后续普通 use 只看到一个 `Air.Inst.Ref`，不区分“来自指令还是常量”。但 Sema 仍会通过 `resolveValue` 区分二者，用于常量折叠、comptime-only 检查和安全诊断；后端也分别走 `lowerValue` 与 `resolveInst`。所以“消费者无区别”只针对**表示形式**，不针对 Sema/后端的全部决策。

### 1.3 需要 place 时的存储归属

| 操作数形态 | 存储归属 |
|---|---|
| comptime 已知值 | InternPool 匿名常量对象（UAV）或声明 nav |
| 已有 place：`p.*`、全局变量、调用方传入的指针目标 | 原对象；不新建槽 |
| 运行期 rvalue | 当前函数帧 `alloc + store + bitcast(*const T)` |
| 容器级 `var` | 静态存储；初始化值本身在 comptime 求值 |

`const` 绑定默认不提供存储；物化只发生在 RL 要求 place、显式 `align(...)`、或后续取址时。

### 1.4 核心判据

1. `p.* = v` 发 `store`，`use(p.*)` 发 `load`；指针来自 `.alloc` 还是外部调用不改变 tag。
2. `const r = x + y` 以及 `const r: T = x + y` 都绑定值引用；类型标注本身不制造存储。
3. `.{}` 消费结果指针时会创建 const 对象的槽；`T{...}` 是值绑定。
4. 编译器不阻止返回运行期物化槽的指针；那是非法行为的责任边界。
5. comptime 常量取址不占栈帧，可安全发布给 caller 或长期 holder；`.rodata` 是后端落点，不是语言承诺。
6. RL 决定写入顺序与落点，不是“为了消灭 phi”。
7. `.alloc` 是栈槽，没有 `.free`；堆 allocator 的 alloc/free 是普通 `.call`。

## 2. 与 C/C++ 的分界

| 问题 | Zig | C / C++ |
|---|---|---|
| `&42` | 合法；需上下文把 pointee 定为具体类型，裸写得到 `*const comptime_int`，只能在 comptime 用 | C/C++ 都拒绝：整数字面量是 prvalue，不是 lvalue |
| `&T{...}` | 合法；comptime 元素走 UAV，运行期元素走当前帧物化 | C++ 拒绝（`T{}` 是 prvalue，unary `&` 要 lvalue）；C 的 compound literal `&(T){...}` 是 lvalue，函数内具自动存储期且可写 |
| 字符串字面量 | `&"abc"` 指向 `*const [4:0]u8` 常量 | C/C++ 也合法，属于数组字面量的 lvalue 例外 |
| `const` 绑定 | 绑定值或 place，不自带存储；只有 RL 要求 place 或被取址时才物化 | `const T x = ...` 总是对象，有存储；编译器可优化但语义上对象存在 |
| 绑定临时给 const 引用/指针 | Zig 不延长临时寿命；`&rvalue` 的运行期槽属于当前函数帧 | C++ `const T& r = foo()` 延长临时寿命到引用作用域；不是指针发布契约 |
| 聚合返回槽 | `return .{...}` 拿 `ret_ptr`，逐字段写 caller 的结果槽 | C++17 有 result object 与强制拷贝消除；C 靠 ABI 的 sret 与实现 |
| 容器级初始化 | 初始化值隐式 comptime；`const` 值 comptime-known，`var` 对象 runtime-known | C/C++ 静态对象由常量初始化器或动态初始化机制处理，规则不归入 unary `&` 的 place 语义 |

Zig 把“值放在哪里、怎么写”暴露成源码层的语义选择（`.{}` vs `T{}`、取址即物化），而不是交给优化器或隐藏的引用绑定规则。

## 3. 第一步：AstGen 如何选择 RL

### 3.1 local const 的快路径与慢路径

`lib/std/zig/AstGen.zig` 的 local const 分支先判断：

```zig
if (align_inst == .none and
    !astgen.nodes_need_rl.contains(node))
```

成立时走**值绑定**：

- 有显式类型：`.rl = .{ .ty = typeExpr(...) }`；
- 无显式类型：`.rl = .none`；
- 结果用 `dbg_var_val` 记录，作用域里保存的是 `Inst.Ref`。

不成立时走**物化路径**：

- 创建 typed `alloc`（或带对齐的 `alloc_extended`）；
- 初始化 RL 是 `.ptr`；
- 结果用 `dbg_var_ptr` 记录，作用域里保存的是指针。

所以“是否写类型”不是物化条件；物化条件是 `align(...)` 或 `nodes_need_rl` 命中。

### 3.2 `nodes_need_rl` 何时命中

`lib/std/zig/AstRlAnnotate.zig` 对 local const 用 `ResultInfo.typed_ptr` 注解有显式类型的初始化表达式；若初始化表达式返回 `true`，const 节点进入 `nodes_need_rl`。

典型命中：匿名 init `.{...}`。在 `struct_init` / `array_init` 分支中：

- typed init `S{...}`：显式类型不参与 RLS，字段按 `type_only` 访问，返回 `false`；
- 匿名 init `.{...}` 且有期望类型：把 RL 转发给每个字段，返回 `ri.have_ptr`；对 `typed_ptr` 就是 `true`；
- 匿名 init 无期望类型：不消费结果指针，返回 `false`。

以 `S = struct { a: u32, b: u32 }`、字段值为运行期参数为例：

```zig
const obj: S = .{ .a = x, .b = y };  // 消费结果指针
const val: S = S{ .a = x, .b = y };  // typed init 不参与 RLS
```

实测 AIR：

```text
// obj
%4 = alloc(*S)
%5 = struct_field_ptr_index_0(*u32, %4)
%6 = store_safe(%5!, %0!)
%7 = struct_field_ptr_index_1(*u32, %4)
%8 = store_safe(%7!, %1!)
%9 = bitcast(*const S, %4!)
%10 = dbg_var_ptr(%9, "obj")

// val
%4 = aggregate_init(S, [%0!, %1!])
%5 = dbg_var_val(%4, "val")
```

`obj` 的 `alloc` 是 const 对象本身的存储，不是“先造临时值再拷贝”；字段直接写进最终对象，后续读字段会发 `load`。`val` 仍是纯值绑定。

边界：

- `const obj = .{...}` 无类型标注走值绑定；匿名 init 无法取得推断槽的字段指针。
- 字段全 comptime 已知时，常量路径把整个对象折成 UAV 指针常量，AIR 里没有运行期 `alloc/store`。
- `align(...)` 无论初始化表达式形状如何都走慢路径。

### 3.3 `.address_of` 先把 `.ref` 传给操作数

```zig
// lib/std/zig/AstGen.zig
.address_of => {
    const operand_rl = if (try ri.rl.resultType(gz, node)) |res_ty_inst|
        .{ .ref_coerced_ty = res_ty_inst }
    else
        .ref;
    const result = try expr(gz, scope, .{ .rl = operand_rl }, tree.nodeData(node).node);
    return rvalue(gz, ri, result, node);
},
```

`rvalueInner` 遇到 `.ref` 且手上是值时发出 `.ref` ZIR 指令；对同一个结果指令重复取址会通过 `ref_table` 复用同一个 `.ref`，保证同一 const 局部得到一致地址。

## 4. 第二步：Sema 的值解析与绑定形状

### 4.1 同类型标注仍是纯值绑定

```zig
fn untyped(x: u32, y: u32) u32 {
    const r = x + y;
    return r;
}

fn typed(x: u32, y: u32) u32 {
    const r: u32 = x + y;
    return r;
}
```

两者 AIR 相同：

```text
%0 = arg(u32, 0)
%1 = arg(u32, 1)
%4 = add_safe(%0!, %1!)
%5 = dbg_var_val(%4, "r")
%7 = ret_safe(%4!)
```

`r` 绑定到 `%4` 的 `Inst.Ref`；没有 `alloc`、没有 `store`。使用点直接引用定义点的结果，不是“用到时才计算”。

`const r = 42` 绑定 InternPool 常量 `Ref`，连 AIR 指令都没有。`const p = &x` 则绑定到 place，const 性来自 place，不来自“rvalue”身份。

### 4.2 目标类型不同：coercion 是值指令

以 `x`、`y` 为 `u32` 运行期参数为例：

```zig
const r: u64 = x + y;              // 隐式扩宽
const s: u16 = @intCast(x + y);    // 手动窄化
```

实测 AIR：

```text
%4 = add_safe(%0!, %1!)
%5 = intcast(u64, %4!)       // r 的 Ref；无 alloc/store
%6 = intcast_safe(u16, %4!)  // s 的 Ref；无 alloc/store，Debug 下有检查
```

直接写 `const s: u16 = x + y` 会被拒绝：

```text
error: expected type 'u16', found 'u32'
note: unsigned 16-bit int cannot represent all possible unsigned 32-bit values
```

类型不同带来的是 coercion 指令或编译错误，不是物化槽。源操作数全 comptime 已知时，coercion 直接在 InternPool 折叠。

### 4.3 容器级 var/const

`doc/langref.html.in`：容器级变量有静态生命周期，初始化值隐式 comptime；容器级 `const` 的值 comptime-known，容器级 `var` 的对象 runtime-known。

Sema 对容器级初始化用 `resolveConstValue(..., .container_var_init)` 求终值；求不出即报 `unable to evaluate comptime expression` 一类错误。函数内通过容器声明的局部变量同样有静态生命周期。

### 4.4 Sema 并非对来源完全无感

后续消费者拿到的是统一 `Ref`，但 Sema 仍保留两类知识：

- `resolveValue(ref)` 成功 ⇒ comptime 值，可折叠、可参与 comptime-only 检查；
- `resolveValue(ref)` 失败 ⇒ 运行期指令结果，交给后端按定义解析。

因此“统一表示”不等于“所有阶段都不区分”。

## 5. 第三步：place 与存储归属

### 5.1 `analyzeRef` 三条路

| 操作数 | 路径 | 产物 | 能否返回/长期持有 |
|---|---|---|---|
| comptime 已知值 | `uavRef` | 指向 InternPool 匿名常量的 `*const T` | 安全 |
| extern / function nav | `analyzeNavRef` | 指向声明 | 安全 |
| 运行期 rvalue | `alloc + store + bitcast(*const T)` | 当前帧槽 | 不安全；编译器不拦 |

`*const` 是物化代码写死的指针类型，不是优化结果；内部可变指针只用于完成 store。

### 5.2 运行期 rvalue：栈槽，返回即悬垂

```zig
pub fn escape(x: u8) *const u8 {
    return &x;
}
```

实测 LLVM：

```llvm
define internal fastcc ptr @escape(ptr nonnull %0, i8 %1) {
Entry:
  %2 = alloca i8, align 1
  %3 = alloca i8, align 1
  store i8 %1, ptr %3, align 1
  store i8 %1, ptr %2, align 1
  ret ptr %2
}
```

编译通过，但 `%2` 属于被调函数栈帧。`doc/langref.html.in` 把 lifetime/ownership 交给 API 与程序员，编译器不做逃逸拦截。

已经是 place 的操作数不新建槽：`&p.*`、`&global`、直接返回 `p` 都跟随原对象生命周期。`comptime var` 取址逃逸到运行期会被拒绝，见 `test/cases/compile_errors/comptime_var_referenced_at_runtime.zig`。

### 5.3 comptime 值：UAV，不占栈帧

```zig
pub fn comptime_escape() *const u32 {
    return &42;
}
```

实测 LLVM：

```llvm
define internal fastcc ptr @comptime_escape(ptr nonnull %0) {
Entry:
  ret ptr @__anon_16314
}
```

`resolveGlobalUav` 生成 `internal unnamed_addr constant`。`test/behavior/decl_literals.zig` 的 `return &.{ .x = 123 }` 与 `test/behavior/slice.zig` 的 `return &.{}` 都依赖这一性质。

语言保证：不可变 comptime 值、`*const`、不占函数帧。不是语言保证：段名 `.rodata`、符号名、地址身份、相同常量是否合并。

### 5.4 零尺寸：`&.{}` 没有真实 pointee

```zig
const s: []const u8 = &.{};
```

链路：

1. AstGen：`.address_of` 给 `.ref_coerced_ty`；空匿名初始化发 `struct_init_empty_ref_result`。
2. Sema：`zirStructInitEmptyResult(is_byref = true)` 把 slice 目标转为 `[0]u8`，`arrayInitEmpty` 造空数组常量，`uavRef` 得到 `*const [0]u8`，再 coerce 成 `{ ptr, len = 0 }`。
3. AIR：const 绑定只有 `dbg_var_val`；`var` 绑定才有 `alloc + store_safe`。
4. LLVM：`[0]u8` 无运行期比特，`lowerPtrToVoid` 给出非 null 的 `0xaa...` 哑指针，不生成全局对象。

实测 AIR：

```text
%2 = alloc(*[]u8)
%3 = store_safe(%2, <[]u8, &.{}[0..0]>)
%6 = dbg_var_val(<[]const u8, &.{}[0..0]>, "constant")
```

实测 LLVM：

```llvm
store { ptr, i64 } { ptr inttoptr (i64 -6148914691236517206 to ptr), i64 0 }, ptr %slot
```

该整数是 64 位 `0xaaaaaaaa_aaaaaaaa`。它不是可解引用对象，不应按地址身份比较。

### 5.5 非空 `&.{ 1, 2, 3 }` 与 mutable slice

全 comptime 元素：`pt.aggregateValue` 在 InternPool 造 `[3]u8{1,2,3}`，`addConstantMaybeRef(..., true)` 调 `uavRef`，得到 `*const [3]u8`。coerce 到 `[]u8` 时 `checkPtrAttributes` 发现源 const、目标 mutable 且 `len0 = false`：

```text
error: expected type '[]u8', found '*const [3]u8'
note: cast discards const qualifier
```

`var m: []u8 = &.{}` 能编译，是因为 `[0]u8` 没有元素可写，`len0` 例外成立。含运行期元素时走当前帧 `alloc + 逐元素 store + makePtrConst`，对外仍是 `*const`，接 mutable slice 同样失败。需要可变数组应从可变 place 起手：

```zig
var buf = [3]u8{ 1, 2, 3 };
var m: []u8 = &buf;
```

## 6. AIR 基础设施

### 6.1 类型层次

| 类型 | 回答的问题 | 要点 |
|---|---|---|
| `Air.Inst` | 这是一条什么指令？ | `tag: Tag` + `data: Data` |
| `Inst.Tag` | 操作码是什么？ | `enum(u8)`；决定 `data` 哪个 union 字段有效 |
| `Inst.Data` | 操作数如何编码？ | 固定 8 字节；大载荷放 `air.extra`，`payload` 存偏移 |
| `Inst.Index` | 哪一条指令？ | 指令表位置，打印 `%N`；高位可编码分支 target（`tN`） |
| `Inst.Ref` | 这个值从哪里来？ | 指令结果或 InternPool 常量/类型；高位区分两类 |

`Ref` 不是“结果”本身：`Index` 才是定义点位置；`Ref` 是操作数对“定义点或常量”的引用。

### 6.2 load / store / store_safe

- `store`：LHS 指针、RHS 值；`load`：从指针读值。两者都用 `Air.Inst.Ref` 作操作数。
- Debug/安全模式选择 `.store_safe`，否则 `.store`。
- 两者唯一语义差异：写入 `undefined` 时，`.store_safe` 用 `0xaa` 填充并通知 Valgrind；`.store` 用真正 `undef`，Debug 下可省略 memset。写普通值时生成相同 LLVM store。

### 6.3 alloc 没有 free

`.alloc` 分配编译期已知大小的栈槽，LLVM 后端落成置于函数入口的 `alloca`。函数返回时整帧回收，没有单条释放指令。堆 allocator 的 alloc/free 在 AIR 里是普通 `.call`。

### 6.4 与 LLVM 的同构与差异

同构：值按定义点命名；`store` 不创建新值，`load` 创建新值；LLVM 后端用 `func_inst_table: Ref → Builder.Value` 解析操作数。

差异：AIR 带 Zig 类型与 comptime 值；函数参数是 `.arg` 指令；没有 `phi` tag；一个 Zig 值可降低成多个 LLVM 值或 by-ref 指针。LLVM 后端在 `airBlock` 中收集 break 携带的值并合成 phi，所以“无 phi”指 AIR 层没有该指令，不指后端不生成。

## 7. result location 的真实作用

### 7.1 门控与两条路径

`AstRlAnnotate.nodes_need_rl` 决定 `.ptr` 是否下传：

```text
有 ptr RL：
  then: store %slot, a; breakvoid
  else: store %slot, b; breakvoid
  merge: %v = load %slot

无 ptr RL：
  then: break %a
  else: break %b
  LLVM merge: %v = phi [a, then], [b, else]
```

### 7.2 语义收益

1. `.{}` 按字段直写目标；字段初始化器读到目标的最新内容。`arr = .{ arr[1], arr[0] }` 的结果不是 swap。
2. `try` 失败时，已执行的字段 store 留在目标上；`T{}` 先构造临时值，目标不变。
3. volatile / packed / MMIO 下，逐字段写与整体写是不同语义，后端不能补回。
4. `return .{...}` 直写 caller 的 `ret_ptr` / sret 槽，避免 callee 临时槽与 caller 返回槽并存。
5. Debug 下后端不做 mem2reg，RL 省掉的临时值与 `memcpy` 是实际收益。

代价：store 序列复制到每条 provider 路径；`nodes_need_rl` 保证无人消费结果指针时不付这份代价。

## 8. 源码锚点

| 主题 | 位置 |
|---|---|
| AIR 指令、tag、data、index、ref | `src/Air.zig` |
| `storePtr2` / `analyzeLoad` / `analyzeRef` / `uavRef` / `zirArrayInit` / `zirStructInitEmptyResult` | `src/Sema.zig` |
| `.alloc` / phi / UAV 全局的 LLVM lowering | `src/codegen/llvm.zig` |
| `ResultInfo.Loc` / `.address_of` / 空初始化分派 / local const 快慢路径 | `lib/std/zig/AstGen.zig` |
| `nodes_need_rl` / 匿名 init 消费结果指针 | `lib/std/zig/AstRlAnnotate.zig` |
| 容器级变量与 `internal unnamed_addr constant` 示例 | `doc/langref.html.in` |
| 运行期物化槽的悬垂用法与 comptime 变量拒绝 | `test/cases/compile_errors/comptime_var_referenced_at_runtime.zig` |
| RL 语义、拷贝与可观察行为的既有取证 | `docs/discussions/2026-10-29-result-location-semantics.md` |
| 术语与退役词约束 | `docs/conventions.md` §8.1、`docs/glossary.md` |
