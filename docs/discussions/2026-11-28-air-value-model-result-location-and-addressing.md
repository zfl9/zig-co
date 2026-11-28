# AIR 值引用、结果位置与取址生命周期

> **地位**：讨论档，供查证与教学，不作判据。语义冲突时以 `docs/z-spec.md`、`doc/langref.html.in` 与现行源码为准。
> **测量水线**：2026-11-28，stage3 `0.15.2+ztask.4f97f83ca866943fdfc7ea4a08545b01e8affb767e8b0f85cc29b4a338012886`，Debug；AIR 来自 `--verbose-air`，LLVM IR 来自 `-femit-llvm-ir`。取证函数体时必须实际调用该函数，否则它不进 Sema。
> **术语边界**：AIR 采用“按定义点命名、单一定义”的值引用模型；不把 AIR 称为 SSA，`docs/conventions.md` §8.1 已退役 `ssa` 一词。本文的 result location 指前端 `AstGen.ResultInfo.Loc`，不是 lowering pass 的 `CallResultTarget`。

## 1. 核心判据

1. `p.* = v` 发 `store`，`use(p.*)` 发 `load`；指针来自 `.alloc` 还是外部调用不改变 tag。
2. `const r = x + y` 中的 `r` 绑定到值引用，不自带存储；comptime 值连 AIR 指令都没有。
3. 对 rvalue 取地址时，Zig 物化 `*const T`：运行期值落当前栈帧，comptime 值走 InternPool 匿名常量对象。
4. 编译器不阻止返回运行期物化槽的指针；那是非法行为的责任边界，不是编译期保证。
5. comptime 常量取址不占栈帧，可以安全发布给 caller 或长期 holder；`.rodata` 是后端落点，不是语言承诺。
6. RL 决定**写入顺序与落点**，不是“为了消灭 phi”。跨分支值是否出现 phi 是 LLVM 后端结果。
7. `.alloc` 是栈槽，没有 `.free`；堆 allocator 的 alloc/free 是普通 `.call`。

## 2. 与 C/C++ 的分界

| 问题 | Zig | C / C++ |
|---|---|---|
| `&42` | 合法（需上下文把 pointee 定为具体类型；裸写得到 `*const comptime_int`，只能在 comptime 用） | C/C++ 都拒绝：整数字面量是 prvalue，不是 lvalue |
| `&T{...}` | 合法；comptime 元素走 UAV，运行期元素走当前帧物化 | C++ 拒绝（`T{}` 是 prvalue，unary `&` 要 lvalue）；C 的 compound literal `&(T){...}` 是 lvalue，函数内具自动存储期且可写 |
| 字符串字面量 | `&"abc"` 指向 `*const [4:0]u8` 常量 | C/C++ 也合法，属于数组字面量的 lvalue 例外 |
| `const` 绑定 | 绑定值或 place，不自带存储；只有被取址或 RL 要求 place 时才物化 | `const T x = ...` 总是对象，有存储；编译器可优化但语义上对象存在 |
| 绑定临时给 const 引用/指针 | Zig 不延长临时寿命；`&rvalue` 的运行期槽属于当前函数帧 | C++ `const T& r = foo()` 延长临时寿命到引用作用域；不是指针发布契约 |
| 聚合返回槽 | `return .{...}` 拿 `ret_ptr`，逐字段写 caller 的结果槽 | C++17 有 result object 与强制拷贝消除；C 靠 ABI 的 sret 与实现 |

结论：Zig 把“值放在哪里、怎么写”暴露成源码层的语义选择（`.{}` vs `T{}`、取址即物化），而不是交给优化器或隐藏的引用绑定规则。

## 3. Zig const 绑定如何解析

### 3.1 普通 rvalue 绑定

```zig
const r = x + y;
use(r);
```

AIR：

```text
%2 = add %0, %1
%3 = call use(%2)
```

- `r` 绑定到 `%2` 的 `Inst.Ref`；无 `alloc`、无 `store`。
- 使用点直接引用 `%2`；不是“用到时才计算”，定义在定义点执行。
- `const r = 42` 绑定 InternPool 常量 `Ref`，连 AIR 指令都没有。

例外：`const p = &x`、`const s = some_place` 绑定到的是 place；const 性来自 place，而不是“rvalue”身份。

### 3.2 何时才物化

`AstGen` 通过 `ResultInfo.Loc` 下传需求：

- 普通值使用：`.ty` / `.coerced_ty`，不物化。
- 需要 place：`.ref` / `.ref_coerced_ty`，如赋值 LHS、`&`。
- 需要就地写目标：`.ptr` / `.inferred_ptr`，结果指令被忽略。

`const res = foo(); _ = &res;` 在取址点物化；声明点不物化。C/C++ 不存在“const 绑定默认无存储”的对应关系。

### 3.3 目标类型不同：coercion 是值指令，不是存储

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

类型不同带来的是 coercion 指令或编译错误，不是物化槽。源操作数全 comptime 已知时，coercion 直接在 InternPool 折叠，连指令都没有。

### 3.4 匿名初始化消费结果指针

“初始化表达式消费结果指针”指表达式接受 `.ptr` RL 并用它发射写入，而不是先产出独立值。`AstRlAnnotate` 对 local const 用 `ResultInfo.typed_ptr` 注解有显式类型的初始化表达式；匿名 init `.{...}` 在有期望类型时把该 RL 转发给每个字段并返回 `ri.have_ptr = true`，于是 const 节点进入 `nodes_need_rl`。`AstGen` 的 local const 快路径要求节点不在该集合里；命中后走慢路径，创建 typed `alloc` 并给 `.ptr` RL。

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

`obj` 的 `alloc` 是 const 对象本身的存储，不是待拷贝的临时值；后续读字段会发 `load`。`val` 仍是纯值绑定。

边界：

- 匿名 init 必须**有期望类型**才消费指针；`const obj = .{...}` 无类型标注走值绑定。
- typed init `S{...}` 的源码注释是 “Explicitly typed init does not participate in RLS”，不进入 `nodes_need_rl`。
- 字段全 comptime 已知时，`zirStructInitEmptyResult` / 常量路径把整个对象折成 UAV 指针常量，AIR 里没有运行期 `alloc`/`store`。
- `align(...)` 无论初始化表达式形状如何都走慢路径。

## 4. AIR 值与内存指令

### 4.1 类型层次

| 类型 | 回答的问题 | 要点 |
|---|---|---|
| `Air.Inst` | 这是一条什么指令？ | `tag: Tag` + `data: Data` |
| `Inst.Tag` | 操作码是什么？ | `enum(u8)`；决定 `data` 哪个 union 字段有效 |
| `Inst.Data` | 操作数如何编码？ | 固定 8 字节；大载荷放 `air.extra`，`payload` 存偏移 |
| `Inst.Index` | 哪一条指令？ | 指令表位置，打印 `%N`；高位可编码分支 target（`tN`） |
| `Inst.Ref` | 这个值从哪里来？ | 指令结果或 InternPool 常量/类型；高位区分两类 |

`Ref` 不是“结果”本身：`Index` 才是定义点位置；`Ref` 是操作数对“定义点或常量”的引用。

### 4.2 load / store / store_safe

- `store`：LHS 指针、RHS 值；`load`：从指针读值。两者都用 `Air.Inst.Ref` 作操作数。
- Debug/安全模式选择 `.store_safe`，否则 `.store`。
- 两者唯一语义差异：写入 `undefined` 时，`.store_safe` 用 `0xaa` 填充并通知 Valgrind；`.store` 用真正 `undef`，Debug 下可省略 memset。写普通值时生成相同 LLVM store。

### 4.3 alloc 没有 free

`.alloc` 分配编译期已知大小的栈槽，LLVM 后端落成置于函数入口的 `alloca`。函数返回时整帧回收，没有单条释放指令。堆 allocator 的 alloc/free 在 AIR 里是普通 `.call`。

### 4.4 与 LLVM 的同构与差异

同构：值按定义点命名；`store` 不创建新值，`load` 创建新值；LLVM 后端用 `func_inst_table: Ref → Builder.Value` 解析操作数。

差异：AIR 带 Zig 类型与 comptime 值；函数参数是 `.arg` 指令；没有 `phi` tag；一个 Zig 值可降低成多个 LLVM 值或 by-ref 指针。LLVM 后端在 `airBlock` 中收集 break 携带的值并合成 phi，所以“无 phi”指 AIR 层没有该指令，不指后端不生成。

## 5. result location 的真实作用

### 5.1 门控与两条路径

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

### 5.2 语义收益

1. `.{}` 按字段直写目标；字段初始化器读到目标的最新内容。`arr = .{ arr[1], arr[0] }` 的结果不是 swap。
2. `try` 失败时，已执行的字段 store 留在目标上；`T{}` 先构造临时值，目标不变。
3. volatile / packed / MMIO 下，逐字段写与整体写是不同语义，后端不能补回。
4. `return .{...}` 直写 caller 的 `ret_ptr` / sret 槽，避免 callee 临时槽与 caller 返回槽并存。
5. Debug 下后端不做 mem2reg，RL 省掉的临时值与 `memcpy` 是实际收益。

代价：store 序列复制到每条 provider 路径；`nodes_need_rl` 保证无人消费结果指针时不付这份代价。

## 6. 取址路径与生命周期

### 6.1 `analyzeRef` 三条路

| 操作数 | 路径 | 产物 | 能否返回/长期持有 |
|---|---|---|---|
| comptime 已知值 | `uavRef` | 指向 InternPool 匿名常量的 `*const T` | 安全 |
| extern / function nav | `analyzeNavRef` | 指向声明 | 安全 |
| 运行期 rvalue | `alloc + store + bitcast(*const T)` | 当前帧槽 | 不安全；编译器不拦 |

`*const` 是物化代码写死的指针类型，不是优化结果；内部可变指针只用于完成 store。

### 6.2 运行期 rvalue：栈槽，返回即悬垂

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

### 6.3 comptime 值：UAV，不占栈帧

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

### 6.4 零尺寸：`&.{}` 没有真实 pointee

```zig
const s: []const u8 = &.{};
```

链路：

1. AstGen：`.address_of` 给 `.ref_coerced_ty`；空匿名初始化发 `struct_init_empty_ref_result`。
2. Sema：`zirStructInitEmptyResult(is_byref = true)` 把 slice 目标转为 `[0]u8`，`arrayInitEmpty` 造空数组常量，`uavRef` 得到 `*const [0]u8`，再 coerce 成 `{ ptr, len = 0 }`。
3. AIR：const 绑定只有 `dbg_var_val`；`var` 绑定才有 `alloc` + `store_safe`。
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

### 6.5 非空 `&.{ 1, 2, 3 }` 与 mutable slice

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

## 7. 源码锚点

| 主题 | 位置 |
|---|---|
| AIR 指令、tag、data、index、ref | `src/Air.zig` |
| `storePtr2` / `analyzeLoad` / `analyzeRef` / `uavRef` / `zirArrayInit` / `zirStructInitEmptyResult` | `src/Sema.zig` |
| `.alloc` / phi / UAV 全局的 LLVM lowering | `src/codegen/llvm.zig` |
| `ResultInfo.Loc` / `.address_of` / 空初始化分派 | `lib/std/zig/AstGen.zig` |
| 容器级 comptime 常量与 `internal unnamed_addr constant` 示例 | `doc/langref.html.in` |
| 运行期物化槽的悬垂用法与 comptime 变量拒绝 | `test/cases/compile_errors/comptime_var_referenced_at_runtime.zig` |
| RL 语义、拷贝与可观察行为的既有取证 | `docs/discussions/2026-10-29-result-location-semantics.md` |
| 术语与退役词约束 | `docs/conventions.md` §8.1、`docs/glossary.md` |
