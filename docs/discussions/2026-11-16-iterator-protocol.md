# `for` 迭代器协议：提案与实现指南

> 记录日期 2026-11-16。本文是**提案与实现指南，不作判据**：现行行为以源码为准。本特性与 z 方言
> 无关，用户可见规则、语料索引与实施状态写进本文与 `docs/fork-divergence.md` §2A，不登记到
> `docs/z-guide.md`/`docs/z-spec.md`（用户裁定 2026-11-16）。纪律与命名见 `docs/conventions.md`。
> 基线为本树 stage3 `0.15.2+ztask.…` 与上游 0.15.2（`e4cbd752`）。
> 调研读数按 2026-11-16 的 stage3 实测记录，不随实现改变；§2 是改造前的基线，现状与遗留见 §9。

## 0. 结论

1. 本树 0.15.2 的 `for` 没有迭代器协议（改造前基线；现状见 §9）：操作数必须是 indexable、range，或可 `inline for` 的
   聚合值；多对象 `for` 要求有界操作数等长，不是 zip。自定义迭代器在改造前直接报
   “not indexable and not a range”。
2. 推荐在 ZIR 增加 `for_state`、`for_cond`、`for_capture` 三个指令，由 Sema 按类型分派；
   AstGen 仍然只生成一次循环体，不复制 body ZIR，不新增 AIR tag。
3. 操作数形式与接收者形式正交：值表达式物化进 `iterator_slot`；一级指针/`&place` 借用；
   值类型 place 对所有接收者都拒绝，要求 `&`。`Self` 从 `iterator_ptr` load copy；
   `*Self`/`*const Self` 直接传 `iterator_ptr`。
4. `inline for (iterator)` 拒绝；comptime 上下文中的普通 `for` 支持。接收者 `Self` 每次复制，
   `*Self`/`*const Self` 都传地址；`*const Self` 也遵守“指针接收者不复制操作数”的规则，
   不再有“只读所以允许值复制”的例外。
5. 实施先从“骨架重构”开始：新 ZIR 先只实现 indexable/range 的等价行为，跑全量回归，再叠加
   迭代器语义。实施顺序见 §7；落地状态见 §9。

## 1. 目标与边界

### 1.1 目标

让以下写法成立，并且不引入用户可见的迭代器临时变量：

```zig
for (container.iterator()) |item| {
    ...
}
```

`container.iterator()` 返回一个值；该值拥有 `next` 方法。`for` 在每次迭代调用一次 `next`，
`null` 表示迭代结束，非空时把 payload 绑定到 `item`。

同时支持：

- `for (container.iterator(), 0..) |item, index|`：迭代器负责终止，索引只做计数。
- `for (&iter) |item|`：显式借用已有的迭代器状态；能否推进原对象由接收者形式决定。
- `comptime` 上下文中的普通 `for`：只要迭代器和 `next` 可被 comptime 求值。
- 三种接收者：`next(Self)`、`next(*Self)`、`next(*const Self)`。

### 1.2 非目标

- 不支持 `next() !?T` 这类可失败迭代器。`for` 没有错误传播通道；用户继续使用
  `while (try it.next())`，或把返回类型写成 `?E!T`（optional 在外层）。
- 不支持 `inline for (iterator)`。它与 comptime 上下文中的普通 `for` 是两件事，见 §3.5。
- 不支持多个迭代器在同一个 `for` 里 zip，也不支持迭代器与有界数组/range 混用。见 §3.6。
- 不引入 `Iterator` 接口类型、虚表或显式 marker。协议是结构化的：有可访问的 `next` 即可。
- 不改变 indexable/range 操作数的既有值语义。
- 在 `stage1/zig1.wasm` 更新之前，不在编译器自身源码和 `lib/std` 中使用该语法。见 §5.3。

### 1.3 术语

| 术语 | 含义 |
|---|---|
| 迭代器 | 一个值或指针，其类型（或一级指针目标）有可访问的 `next` 方法，返回 optional |
| 拥有（owned） | 操作数是值表达式；循环把它物化进 `iterator_slot` |
| 借用（borrowed） | 操作数是一级指针或 `&place`；循环使用指针目标/place 的存储 |
| 迭代器槽（iterator_slot） | 编译器为值类型 rvalue 生成的临时局部；仅 rvalue 分支存在 |
| 值表达式（rvalue） | 没有用户可观察存储位置的值表达式：call、字面量、`if`/`switch`/block 值、`@as` 等 |
| 存储位置表达式（place） | 有存储位置的表达式：标识符、字段、元素、`p.*`、`it.?`、`@field` 等；值类型 place 不是迭代器操作数，必须 `&`/绑定；指针 place 是借用 |

## 2. 现状调研

以下结论用本树 `build/stage3/bin/zig` 在 2026-11-16 实测。

### 2.1 `for` 接受的操作数

| 操作数 | 支持情况 | 说明 |
|---|---|---|
| `[N]T` 数组 | 支持 | 取 `.len` |
| `[]T` / `[:0]T` slice | 支持 | 取 `.len` |
| `*[N]T` / `*const [N]T` | 支持 | 指针到数组 |
| `*[]T`（指针到 slice） | 不支持 | 不是 indexable |
| `[*]T` many-pointer | 有条件 | 没有 `.len`，必须配合另一个有界操作数，例如 `for (many, 0..n)` |
| `start..end` / `start..` | 支持 | `0..n` 是 range，不是整数序列语法；`0..` 单独使用报 `unbounded for loop` |
| tuple | 有条件 | 运行时索引要求 comptime；实际只能 `inline for` |
| vector | 本树不支持 | `isIndexable` 认 vector，但 `for` 取 `.len` 时命中 “does not support field access” |
| 任意带 `next` 的自定义类型 | 不支持 | 报 `type 'X' is not indexable and not a range` |

`start..end` 的长度是 `end - start`，要求 `start <= end`；反向 range 在 comptime 会报整数溢出。

### 2.2 多对象与长度检查

`for (a, b) |x, y|` 的语义是**长度必须相等**，不是 zip：

- 长度在 comptime 可知且不等：编译错误 `non-matching for loop lengths`。
- 长度运行时才知道且不等：Debug/ReleaseSafe 插入 safety check，panic
  `for loop over objects with non-equal lengths`。
- ReleaseFast/ReleaseSmall 不插入检查。此时循环按某一个操作数的长度推进，长度不一致属于
  safety-checked illegal behavior；不能依赖其行为。
- `0..` 是无界索引，自身不提供长度，必须由另一个有界操作数驱动。
- `for ... else` 的 `else` 在**正常走完循环**时执行（包括空集合）；`break` 不触发 else。

### 2.3 没有迭代器协议

当前 `for` 的 lowering 是结构化的，没有“调用 `next`”这个入口：

```text
AstGen forExpr:
  计算 indexable / range
  for_len：计算公共长度，做 runtime 长度检查
  loop:
    cmp_lt(index, len)
    capture = elem_val / elem_ptr / (range start + index)
    body
    index += 1
```

`for_len` 只认 `isIndexable`；capture 只会 `elem_val`/`elem_ptr`。自定义类型无法进入这个流程。
因此 `for (splitIterator)` 在 Sema 处直接报 “not indexable and not a range”。

### 2.4 临时接收者的 const 问题

```zig
fn make() It { return .{}; }

while (make().next()) |v| { ... }
// error: expected type '*It', found '*const It'
// note: cast discards const qualifier
```

`next(*Self)` 需要一个可变左值，而函数返回的值表达式是 const。这也说明编译器必须把
`for (container.iterator())` 的操作数物化成一个**`iterator_slot`**；不能把 lowering 简化成
`while (operand.next())`。`next(Self)` 不要求左值，值表达式可以直接按值调用；这是 §3.4
允许值接收者的一个原因。

本树的 comptime 探针表明，`var it` + `&it` + `next(*Self)` 在 comptime 上下文中可以正常求值：

```zig
comptime {
    var it = It{};
    const p = &it;
    while (p.next()) |v| { ... }
}
```

这说明普通 `for` 在 comptime 上下文的实现路径是存在的；§3.5 把它与 `inline for` 区分开。

### 2.5 结论

- `for` 的扩展点不在 parser，而在 AstGen 的 `forExpr` 与 Sema 的 `for_len`/capture。
- 操作数形式与接收者形式正交：值表达式 -> `iterator_slot`；一级指针/`&place` -> 借用；
  值类型 place -> 对所有接收者都拒绝，要求 `&`。`Self` 只决定 load copy，指针接收者只决定传地址。
- 迭代器没有 `.len`，不能套用多对象的等长检查。

## 3. 语义提案

### 3.1 协议

一个值可以作为 `for` 的迭代器操作数，当且仅当它（或它的一级指针目标）有可访问的声明：

```zig
pub fn next(self: Self) ?T
// 或
pub fn next(self: *Self) ?T
// 或
pub fn next(self: *const Self) ?T
```

要求：

- `next` 的接收者可以是 `Self`、`*Self` 或 `*const Self`。`Self` 每次接收一份副本，不能推进
  迭代器对象自身字段；`*Self` 可以；`*const Self` 只读。三种形式都允许通过字段指针、全局
  状态或副作用推进外部状态。接收者形式只决定调用方式：`Self` 从 `iterator_ptr` load 一份值；
  `*Self`/`*const Self` 传 `iterator_ptr`。操作数形式单独决定 slot/borrow/拒绝；见 §3.2。
- 返回类型必须是 optional。`T` 本身可以是 error union、tuple、指针、optional 等。
- `next` 不能是泛型函数。`for_state` 阶段需要提前确定 payload 类型并分配槽位；未实例化的返回类型
  不满足这个要求。
- `next` 不能是 `zfn`（普通 `for`）。可挂起 `next` 用 `zfor`，见
  `2026-11-17-zfn-iterator-next.md`；普通 `for` 不发 zcall。
- `next` 必须可访问：同文件内可以是非 `pub`，跨文件必须是 `pub`。
- 可失败迭代器推荐返回 `?E!T`：optional 负责终止，error union 作为 payload；`!?T` 不在 v1 的
  `for` 支持范围，见 §3.7.1。

协议不要求 marker、接口类型或注册表。任何带合法 `next` 的类型都可以被 `for` 使用。
可挂起 `next`（`next` 是 `zfn`）不属于普通 `for`：它用 z 方言的 `zfor`，设计见
`2026-11-17-zfn-iterator-next.md`。

### 3.2 操作数形式与所有权

> 用户裁定 2026-11-17：操作数形式与接收者形式正交。本节是现行语义；语料读数见 §9.1。

对每个非 range 操作数，先求值一次，再按**操作数形式**分类：

| 操作数 | 循环做什么 | `next(Self)` | `next(*Self)` / `next(*const Self)` |
|---|---|---|---|
| 值表达式（rvalue，非指针）：call、字面量、`if`/`switch`/block 值、`@as` 等 | 物化进 `iterator_slot`；`iterator_ptr = &slot` | 允许；每次 `load *iterator_ptr` 一份 copy | 允许；传 `iterator_ptr` |
| 一级指针表达式：`p: *It`/`*const It`、`&place`、返回指针的 call | 借用；`iterator_ptr = operand`，不建 slot | 允许；每次 load 一份 copy | 允许；传 `iterator_ptr`；`*Self` 要求目标可变 |
| 值类型 place（非指针）：局部、参数、capture、字段、元素、全局、`p.*`、`it.?`、`@field` | **拒绝** | **拒绝** | **拒绝** |

只有一种错误：**值类型 place 不是迭代器操作数**；它对所有接收者都一样，要求写 `&place` 或先绑定
局部。指针 place（例如 `p: *It` 的 `p`、字段里存的一级指针）是指针操作数，按借用处理，不是这条
错误。

“值类型 place”按语法判定：裸标识符、字段访问、数组下标、解引用、optional unwrap、`@field`，
包括括号；字段/下标即使基址是值表达式也按 place 处理。这是有意的保守规则，不做递归的存储身份/
可变性分析。调用结果、字面量、`if`/`switch`/block 值、`@as` 等是值表达式。

关键点：

- **操作数形式决定存储**：值表达式 -> `iterator_slot`；一级指针/`&place` -> 借用；值类型 place
  -> 错误。循环不会把有存储的对象复制进隐藏槽。
- **接收者形式决定调用**：`Self` 从 `iterator_ptr` load 一份 copy；`*Self`/`*const Self` 传
  `iterator_ptr`。`Self` 的复制发生在调用边界，不是操作数绑定。
- **`for (&it)` + `Self` 不是快照**：它借的是 `it` 这个 place，每次调用读取当前值；如果 body
  修改了 `it`，后续调用会看到。要入口快照，显式绑定 `const snapshot = it; for (&snapshot)`。
- **`*Self` 的 mutability**：借用得到 `*const` 时（`&const_local`、`*const` 指针、const
  参数/capture 的 `&`），`*Self` 报 mutable receiver；改用 `*const Self`，或把值复制到可变局部后
  `for (&copy)`。
- **不追踪来源**：`fn f(it: It)` 和 `|it|` 是局部值绑定；`for (&it)` 借的是这个局部绑定，不是
  调用方的原对象。`p: *It` / `|*p|` 才是指向目标存储的显式指针。循环只保证自己这一层的
  值/借用语义，`iter` 从哪来由用户负责。

### 3.3 `for (iter)` 与 `for (&iter)`

#### 3.3.1 值表达式由循环物化

```zig
for (container.iterator()) |item| { ... }
// 概念上：
// var __iter = container.iterator();
// while (__iter.next()) |item| { ... }
```

`container.iterator()` 在 header 求值一次；循环把结果物化进编译器生成的 `iterator_slot`。用户可以连续写多个
这样的循环，每个循环各自求值一次、各自拥有一份迭代器值；状态是否真正独立，取决于迭代器内部是否
持有共享指针：

```zig
for (container.iterator()) |item| { ... }
for (container.iterator()) |item| { ... } // 新的迭代器值
```

这也是 `next(*Self)` 能作用于函数返回值的原因：编译器提供了可变左值，绕开了 §2.4 的 const 限制。

**成本（2026-11-17，本树 stage3 实测）**：一个“值经 store 进入 `iterator_slot`”该花的代价就是它花的全部，
没有第二次构造。AIR 形状与手写局部完全相同——`call`（操作数）+ `alloc`（槽）+ `store`：

```
%8  = call(<fn () It, makeIt>)
%9  = alloc(*It)
%10!= store_safe(%9, %8!)
```

Debug 的未优化 LLVM IR 里两种写法都多一次 `sret` 临时 + `sizeof(It)` 的 `memcpy`
（12 B 与 68 B 的迭代器各测一次；`var it = makeIt(); for (&it)` 逐字同形），这是“聚合返回值先落
调用者给的 sret 槽、再按 AIR 的 store 写进目的地”这一通用形状，不是循环加的；`-OReleaseFast`
下 callee 直接写进 `iterator_slot`（`call makeIt(ptr %slot, ...)`），临时与 `memcpy` 都消失。开销在**循环
入口一次**，与迭代次数无关；每次迭代 `by_pointer` 只把槽地址交给 `next`，不产生复制
（`by_value` 的 `Self` 每次调用复制一份，那是接收者语义，`for` 与 `zfor` 相同）。操作数是
indexable 时根本不建槽（§3.2），没有这条成本。

**操作数没有结果位置（result location）语义**：AstGen 对非 range 输入用 `.rl = .none` 求值；
range 的起止用 `.ty = usize`，不是指针 RL。`for (expr)` 没有类似 `p.* = expr` 的左侧目标
可供传播，`iterator_slot` 是 Sema 后来 `alloc + store` 的目的地，不是 AstGen 的 RL。因此操作数必须是
一个自身类型完整的表达式；`zfor` 走同一个 `forExpr`，同样没有 RL。上面的 Debug sret/memcpy
与 ReleaseFast 消除，正是“先作为值产生、再 store 进槽”这条路径的读数。

**不改成推断 RL（`inferred_ptr`）**：`for`/`zfor` 的操作数没有声明类型，AstGen 无法构造
有类型的 `.ptr`，只能用 `.inferred_ptr`；它仍走 `store_to_inferred_ptr`
（`lib/std/zig/AstGen.zig:11721`、`src/Sema.zig:5962`），不是直写。常见 rvalue 也不消费它：
匿名 struct/array 初始化在 `.inferred_ptr` 下回退为“整体构造 + store”
（`lib/std/zig/AstGen.zig:1577`、`:1879`）；显式 `T{...}` 初始化不走 RLS
（`:1517`、`:1841`）；call 还没有 result location（`:10515` 的 TODO；
`lib/std/zig/AstRlAnnotate.zig:348` 返回 false）；`@as` 也不转发（`:9176`）。`if`/`switch`
只把 RL 转给分支，分支落到这些形式仍然复制。因此新增 inferred slot 只移动 store，不消除它；
`Self` 每次 `next` 仍按协议 load copy。需要入口零拷贝时，用有类型的局部
（`const it: It = if ... .{...} else .{...}; for (&it)`），或先实现 call 的 result location
与 typed 操作数；ReleaseFast 已能把 call 直接写进 `iterator_slot`，Debug 的一次 store 是
通用聚合返回值形状。

#### 3.3.2 有存储的迭代器必须显式借用

值类型 place 不是迭代器操作数，无论接收者是 `Self` 还是指针：

```zig
var it = Counter{ ... };
for (it) |item| { ... }   // 拒绝：值类型 place；Self 和 *Self 都一样
for (&it) |item| { ... }  // 正确：借用；Self 每次 load copy，*Self 推进 it

for (makeCounter()) |item| { ... } // 允许：值表达式物化进 iterator_slot
```

`const` 局部/参数/capture 也一样：先写 `&` 才是借用。`for (&it)` 对 `*const Self` 可以；
对 `*Self`，`&it` 若是 `*const`，仍报 mutable receiver，需复制到可变局部或改签名。

```zig
const it = Counter{ ... };
for (&it) |item| { ... }        // next(*const Self) 合法；next(*Self) 报 mutable receiver
var copy = it;
for (&copy) |item| { ... }      // next(*Self) 合法：推进的是 copy
```

`for (&it)` + `Self` 借的是 `it` 这个 place，每次调用读取当前值，不是入口快照。如果 body 修改了
`it`，后续调用会看到；要快照，显式绑定 `const snapshot = it; for (&snapshot)`。

字段、数组元素、全局变量、`p.*`、`it.?`、`@field` 都是 place；裸写 `for (place)` 对所有接收者
都拒绝，要求 `&place`。字段/下标的基址是值表达式时也按 place 处理；需要时先绑定到局部。
`for (p)`（`p` 是一级指针）和 `for (&it)` 是显式借用，不走这条拒绝。

`&param`/`&capture` 借的是函数/capture 的局部绑定，不是调用方的原对象；循环不追踪来源。
如果该绑定是 const，`*Self` 仍会因 `*const` 报 mutable receiver；改用 `*const Self`，或先
复制到可变局部。

诊断（对 `for`/`zfor` 同一形状，按循环形式打印关键字；与接收者无关）：

```text
error: for loop operand has a storage location
note: use 'for (&it)' to borrow the existing storage
note: if the place is not directly addressable, bind it to a local first
```

`p.*` 的 note 改为“直接写 `p`，或 `&p.*`”。具体措辞在实现时按循环形式打印。

#### 3.3.3 多次借用与 `break` 后续

显式借用允许共享同一个对象：

```zig
var it = container.iterator(); // next(*Self)
for (&it) |item| {
    if (should_stop(item)) break; // it 没有耗尽
}
for (&it) |item| { ... } // next(*Self) 时从上次停下的位置继续
```

这是有意支持的能力，但“继续”需要接收者能推进状态。每个 `for (container.iterator())` 都
求值出一份新的迭代器值；只有 `for (&it)` 或 `for (ptr)` 明确共享同一份存储。若迭代器类型
内部持有共享指针，多次 `container.iterator()` 是否共享由该 API 决定。`break` 不会额外调用
`next`；在 `next(*Self)` 下，第二个 `for (&it)` 从下一个元素继续；`next(Self)`/
`next(*const Self)` 只共享存储，不保证推进。

共享状态能否真正推进，取决于 `next` 是否能修改它：

- `next(*Self)` 可以修改迭代器对象自身字段；`for (&it)` 因此能推进 `it` 本身；
- `next(Self)` 每次拿一份副本，不能推进对象自身字段；`for (&it)`/`for (p)` 只改变值的读取
  位置，不保证 `it` 前进；
- `next(*const Self)` 不能通过 `self` 修改对象自身字段；同样只有状态在外部（字段指针、全局、
  内部可变）时才会推进。

不要把“借用了同一个对象”误当成“下一次一定拿到新元素”。借用只保证同一份存储被反复读取；
能否前进由接收者形式和外部状态决定。

#### 3.3.4 为什么不做自动借用

另一种设计是：`for (it)` 在操作数是可变局部时自动借用，在值表达式时物化进 `iterator_slot`。这样用户不需要写 `&`，
但会带来两个问题：

- 与 Zig 的既有值语义不一致：`for (arr)` 是值语义，`for (it)` 却按左值性改变所有权；
- 实现上要求 AstGen 根据语法选择 `.rl = .ref` 或 `.rl = .none`，并把“自动借用的 indexable
  再 load 回值”的路径做对，否则 `|*x|` 和数组元素地址语义会被改变。

显式 `&` 与 Zig 的 `for (&arr)` 一致，也把所有权写在源码里。v1 对所有有存储的迭代器
（无论 `Self` 还是 `*Self`/`*const Self`）都要求显式借用；只有值表达式可以物化进
`iterator_slot`。自动借用会让 `for (it)` 的含义随接收者形式变化，正是本规则要消除的歧义。

#### 3.3.5 资源所有权与清理

`for (obj.iter())` 的迭代器归循环所有，用户拿不到编译器生成的槽，因此**无法为它注册
`defer`**。如果迭代器持有需要释放的资源（文件句柄、walker 缓冲区、分配器资源等），值表达式
形态会在循环结束时留下一个未清理的副本。

`for ... else` 不是清理钩子：`else` 只在循环正常耗尽时执行；`break`、`return`、body 中
传播的错误都不会执行它。即使循环正常耗尽，值表达式形态也没有可供 `deinit` 的名字。

持有资源的迭代器应采用命名借用 + 作用域清理，并用块把名字限制在循环附近：

```zig
{
    var it = try ResourceIterator.open(...);
    defer it.deinit(); // 注册在块作用域，不要放进循环体
    for (&it) |item| {
        if (should_stop(item)) break;
    }
}
```

`deinit` **不在协议内**：编译器不按名字探测、也不隐式调用它（用户裁定 2026-11-17：
显式优于隐式；所有权矩阵没有唯一的自动清理答案）。`zfor` 站点的 cancel cleanup 会执行
这条显式 `defer`，取消路径同样不需要隐式析构。

这里假定 `next(*Self)`；若 `next` 是 `Self`/`*const Self`，`for (&it)` 不会推进对象自身字段，
资源拥有迭代器通常应写 `*Self`。

`defer` 在该作用域的任何退出路径执行：正常耗尽、`break`、`return`、错误传播。不要用
`errdefer`（只覆盖错误路径），也不要把 `defer` 放进循环体（每轮都会执行，且在迭代器仍被
使用时提前清理）。

注意：v1 的 `for` 只接受 `next() ?T`。`std.fs.Walker`、`std.fs.Dir.Iterator` 等返回
`!?T` 的迭代器仍应使用 `while (try it.next())`；资源清理同样是作用域 `defer`，不是
`for ... else`。`Dir.Iterator` 的 fd 通常属于被遍历的 `Dir`，不是 iterator 自己；真正
拥有资源、需要 `deinit` 的迭代器（例如 `Walker`）更能说明这个区别。

### 3.4 接收者形式

允许三种接收者。它们只约束“迭代器对象自身的字段是否可变”，不约束外部状态：

| 接收者 | 每次调用 | 能推进对象自身字段 | 典型用途 |
|---|---|---|---|
| `self: Self` | 复制值 | 否 | repeat、无状态、小对象外部游标视图 |
| `self: *Self` | 传指针 | 是 | 内部游标、常规有状态迭代器 |
| `self: *const Self` | 传指针 | 否（通过 `self`） | 大对象零拷贝只读视图、const 借用、外部状态 |

三种形式都可以通过字段里的指针、全局状态或副作用推进外部状态。接收者形式是类型作者的契约，
也是调用点的方式声明：`Self` 从 `iterator_ptr` load 一份值，`*Self`/`*const Self` 传
`iterator_ptr`。操作数形式单独决定 slot/borrow/拒绝（§3.2）。

- 依赖自身字段作为游标的迭代器应写 `*Self`；写 `Self` 时那个游标不会前进，属于类型作者的
  语义错误。编译器无法可靠检测“是否有状态”，也不应尝试用字段名或大小去猜。
- 无状态/重复型/小对象外部游标适合 `Self`；它不需要左值，值表达式可以直接调用，语义上明确表示
  “这次调用不修改迭代器对象自身字段”。
- 大对象只读视图、`const` 借用适合 `*const Self`；它避免每次调用复制整个值。`Self` 不是
  `*const Self` 的替代品：前者复制，后者零拷贝。`*const Self` 是“指针/不复制”的声明，
  不是“只读的 `Self` 复制”；有名字的值用它时必须写 `for (&it)`/`for (p)`。
- 三种形式都允许 `for (&it)` 和 `for (p)` 的操作数形式；但 `Self`/`*const Self` 不会因为
  借用而推进对象自身字段，只有外部状态可能推进。`Self` 不会让值类型 place 变成合法操作数；
  有存储的迭代器仍必须写 `&`/指针。const 指针配 `*Self` 仍按 §4.5 报可变接收者错误。

`Self` 的复制成本由类型作者承担：小对象无所谓；大对象应改用 `*const Self`。这是文档建议，不是
编译错误。无限 `for (repeat)` 需要显式 `break`；`else` 永远不会触发；comptime 下的无限迭代会
撞 eval branch quota。

按值接收者不再被拒绝。在接收者维度上，编译器只拒绝无法匹配这三种形式的签名，例如
`**Self`、`[]Self`、`?*Self`。

### 3.5 comptime 与 `inline for`

#### 3.5.1 comptime 上下文中的普通 `for`

普通 `for` 在 comptime 上下文（`comptime {}`、`comptime f(...)`、comptime 参数触发的函数求值）
应当工作。Sema 在 comptime block 中把 `.loop` 当作 comptime 控制流执行，等价于 comptime 的
`while`；不需要语法展开。

实现要求：

- `block.isComptime()` 时，状态槽和 payload 槽走 `analyzeComptimeAlloc`；
- `for_cond` 在 `next` 的结果是 comptime 值时折叠 `is_non_null`，让 `condbr_inline` 得到
  comptime bool；
- `for_capture` 在 payload 是 comptime 值时直接返回 payload，不要求 runtime block；
- `next` 必须能被 comptime 求值；否则按 Zig 既有规则报 “unable to resolve comptime value”。

示例（普通函数、命名可变局部用显式借用）：

```zig
fn countParts(text: []const u8) usize {
    var it = std.mem.splitScalar(u8, text, ',');
    var n: usize = 0;
    for (&it) |_| n += 1;
    return n;
}

comptime {
    _ = countParts("a,b,c"); // 3；函数体在 comptime 求值
}

// 同一个函数用运行时参数调用时走 runtime 路径，源码不变：
// _ = countParts(runtime_text);
```

直接写值表达式时不需要 `&`：

```zig
comptime {
    for (std.mem.splitScalar(u8, "a,b,c", ',')) |part| {
        // part 是 comptime 已知的 []const u8
    }
}
```

一个普通的 runtime fn 在 comptime 被调用时，函数体按 comptime 规则求值；只要其中的 `for` 操作数
和 `next` 都是 comptime 可求值的，就走同一条路径。函数的参数不需要声明成 `comptime` 形参；
调用点传入 comptime 已知值时，普通参数也会在 comptime 求值。命名局部仍遵守 §3.2：有存储的
迭代器一律 `for (&it)`/指针；值表达式直接 `for`，与接收者形式无关。

#### 3.5.2 拒绝 `inline for (iterator)`

`inline for` 是**显式展开**：它要求操作数的长度、索引和元素访问在 comptime 可解析，Sema 把每个
索引绑定到一份展开后的 body，逐个分析。对迭代器来说：

- 迭代器没有 `.len`，终止条件是每次调用 `next` 的返回值；
- `next` 是方法调用，可能携带可变/外部状态，不是对聚合值的索引；
- 即使迭代器值本身 comptime 已知，也要处理 `next` 的调用、外部状态与逐步终止，不能套用
  按索引展开的模型。

因此 v1 直接拒绝：

```text
error: inline for cannot iterate an iterator
note: use a normal for; a comptime block executes it at comptime without unrolling
```

这与“comptime 上下文中的普通 `for`”不冲突：后者由 Sema 执行 comptime 控制流，不承诺把循环体
按元素展开成独立的 IR。

### 3.6 多操作数限制

v1 的规则：

- 最多一个迭代器操作数；
- 迭代器可以与无界 range 组合：`for (it, 0..) |item, i|`；
- 迭代器不能与 indexable 或有界 range 组合。

拒绝理由：

- indexable/range 的多对象规则是“所有有界操作数长度相等”，并带 comptime/runtime 检查；
- 迭代器没有 `.len`，无法验证“长度一样”；
- 把它定义成 zip（短者停）会改变既有规则，并且在 ReleaseFast 下与“长度不一致是 UB”的
  既有行为冲突；
- 需要“最多 n 次”时，写成 `for (it, 0..) |item, i| { if (i == n) break; ... }`。

诊断：

```text
error: cannot combine an iterator with an indexable or bounded-range for operand
note: the iterator has no length, so the equal-length rule cannot be checked
note: use an unbounded index range '0..' if an index is needed
```

多个迭代器：

```text
error: a for loop supports at most one iterator operand
```

zip 语义、多迭代器、迭代器与数组的混合都不在 v1。将来若要支持，需要单独定义终止规则并实现
短路条件，不能静默套用现有等长规则。

### 3.7 捕获、`else` 与错误

- `next` 在**条件**中调用，每次迭代恰好一次。不能把调用懒放到 capture 里：
  - body 可能在 `item` 第一次使用之前有副作用；
  - `|_|` 丢弃捕获时也必须调用 `next`（推进序列；不一定是对象自身字段）；
  - `defer`/`continue` 会让调用次数错乱。
- payload 以 `?T` 存进编译器槽；条件判断非空；body 只在非空时执行；`for_capture` 在 body 内
  unwrap。这样不需要在条件里构造额外的 null 分支。
- `|*x|` 对迭代器元素拒绝。迭代器 yield 的是值，没有稳定的原存储可指；如果 `next` 返回 `?*T`，
  用 `|x|` 直接得到 `*T`，通过它修改目标。
- `for ... else` 保持既有语义：正常耗尽时执行 else；`break` 跳过 else。
- `break`/`continue`/标签沿用现有循环骨架。`continue` 回到条件，下一次迭代调用 `next`；
  `break` 立即退出，不再调用 `next`。
- 有限迭代器总共调用 `next` N+1 次（N 个元素 + 最后的 null），除非中途 `break`；无限迭代器
  依赖 `break` 终止。

#### 3.7.1 可失败迭代器：optional 在外层

推荐 `fn next(self: *Self) ?E!T`：外层 optional 是终止信号，内层 error union 是 payload。
`for` 只判断 optional，不传播错误；body 自己决定继续、跳过还是中止：

```zig
for (&it) |item_or_err| {
    const item = item_or_err catch |err| {
        log(err);
        continue; // 也可以 break / return err
    };
    use(item);
}
```

如果错误应当中止整轮迭代，直接 `try item_or_err`（所在函数返回对应错误集）；作用域 `defer`
仍会清理。

`fn next(self: *Self) E!?T` 不推荐用于 `for`：错误在外层，`for` 没有传播通道，只能退回
`while (try it.next())`。`std.fs.Walker`/`Dir.Iterator` 就是这种形状；新写的迭代器如果希望
直接支持 `for`，把 optional 放外层。

即使错误表示“迭代器损坏、循环必须终止”，也可以用 `?E!T`：出错时返回 error payload，并把
内部状态标记为 exhausted，后续 `next` 返回 null。这样 body 的 `try` 会立即退出；`catch`
则在下一轮看到 null 结束。`!?T` 不是表达能力上的必需，它的价值是**强制调用方在每次
`next` 处 `try`**；代价是 `for` 无法直接使用。把 `!?T` 适配成 `?E!T` 的 terminal-error
形状：

```zig
pub fn next(self: *Adapter) ?Error!Item {
    if (self.failed) return null;
    const maybe = self.inner.next() catch |err| {
        self.failed = true;
        return err; // 作为 error payload 返回；下一次 next 走 null
    };
    if (maybe) |item| return item;
    return null;
}
```

这里必须显式 `if`：`?Item` 不能隐式转成 `?E!Item`。`Item -> E!Item` 和
`Item -> ?E!Item` 都合法，但 `?Item -> ?E!Item` 不合法。更准确地说，两者的内存表示不同
（error union 多了 error tag，optional 又多了 null tag），而 Zig 的 optional-to-optional
隐式转换只走内存兼容的 payload 路径（例如 `?*T -> ?*const T`、`?[]T -> ?[]const T`），
不会为 payload 生成 unwrap + error-union wrap 的分支。`?u8 -> ?u16` 同样不合法，可见这不是
error union 特有的；区别在于 `if` 显式展开了 null 分支，让 `Item` 先在结果位置转成
`E!Item`。需要转换时写：

```zig
return if (maybe) |item| item else null;
```

这种形状也意味着 body 可以选择 `catch` 或忽略错误；`!?T` + `while (try ...)` 的强制处理
更强。选择取决于 API 想把错误当作“流元素”还是“每次迭代都必须处理的失败”。

### 3.8 用户 API 命名

- `.items()` / `.keys()` / `.values()`：能返回 slice 就返回 slice。slice 已经可以被 `for`
  直接迭代，并保留 `.len`、索引和 `|*x|` 的能力；不要为了新语法把它降级成迭代器。
- `.iterator()` / `.iter()`：返回有状态的迭代器类型，实现 `next`。用于无法用连续 slice 表达的
  遍历（split、filter、chunk、map entry 等）。
- 迭代器类型内部的接收者有状态写 `*Self`；无状态/重复型/小对象外部游标可以写 `Self`；
  大对象只读视图用 `*const Self`。
- 对可失败遍历，优先返回 `?E!T`（optional 在外层），让 body 用 `try`/`catch` 处理每个元素；
  致命错误也用它（返回 error payload 后把迭代器标记为 exhausted）。`!?T` 只用于兼容现有
  std，或用于强制调用方在每次 `next` 处 `try` 的 API。

### 3.9 讨论补充与取舍

讨论中确认或提出以下约束，本文的语义按此收敛：

- **`inline for (iterator)` 拒绝。** 理由不只是“长度必须 comptime 已知”：`inline for` 是显式
  展开模型，要求整个迭代在 comptime 可解析；迭代器没有 `.len`，`next` 是带可变状态的方法调用。
  comptime 上下文中的普通 `for` 是另一条路径，支持；两者不能混为一谈。
- **comptime 上下文中的普通 `for` 支持。** `comptime {}` 中的循环、`comptime f(...)` 触发的
  普通函数求值都走 Sema 的 comptime 控制流，和 comptime 的 `while` 同类。命名局部遵守 §3.2：
  有存储的迭代器用 `for (&it)`/指针；值表达式直接 `for`；与接收者形式无关。
- **显式取出的迭代器对象。** `var`/`const` 局部、函数参数、capture、字段、数组元素、全局、
  `p.*`、`it.?` 都是值类型 place。不论 `Self` 还是 `*Self`/`*const Self`，裸 `for (it)` 都拒绝；
  必须 `for (&it)`/`for (p)`，或先绑定到局部再借用。`*const Self` 不再有“只读所以允许 copy”
  的例外。
- **三种接收者都允许。** `Self` 适合 repeat/无状态/小对象外部游标；`*Self` 是常规有状态形式；
  `*const Self` 适合大对象零拷贝只读视图和 const 借用。接收者形式只决定调用方式：`Self` 每次从
  `iterator_ptr` load copy；两个指针形式直接传 `iterator_ptr`。操作数形式独立：有存储的迭代器
  一律 `&`/指针，只有值表达式可物化进 `iterator_slot`。
- **`for (&it)` 可以共享存储。** 多个 `for (&it)` 使用同一个存储位置；在 `next(*Self)` 下，
  第一个循环条件 `break` 后，第二个循环从停下的位置继续。`next(Self)`/`next(*const Self)`
  只共享存储，不保证推进。这是显式借用的有意能力，不是副产品；`for (container.iterator())`
  每次都是新的迭代器值。
- **资源拥有迭代器必须用命名借用。** `for (obj.iter())` 的 `iterator_slot` 没有名字，无法 `defer`
  清理；`for ... else` 只在正常耗尽时执行，不是清理钩子。持有资源的迭代器应写
  `var it = ...; defer it.deinit(); for (&it) ...`；`!?T` 迭代器在 v1 用
  `while (try it.next())` + `defer`。
- **可失败形状推荐 `?E!T`。** optional 在外层给 `for` 终止信号，error union 在内层交给 body
  的 `try`/`catch`；致命错误也用它（返回 error payload 后标记 exhausted，后续 `next` 返回
  null）。`!?T` 只用于兼容现有 std，或需要强制每次 `next` 都 `try` 的 API。

## 4. 实现指南

### 4.1 总体路线

改动集中在：

- `lib/std/zig/AstGen.zig` 的 `forExpr`；
- `lib/std/zig/Zir.zig` 的 tag 与 payload 表；
- `src/Sema.zig` 的类型分派与槽位分配；
- `src/print_zir.zig` 的打印。

不改 parser、AST、AIR、codegen，也不改 `z_lowering.zig`：Sema 只发出既有的 `.call`、`.load`、
`.store`、`.alloc`、`.is_non_null`、`.optional_payload`、`.cmp_lt` 与 `elemVal`/`elemPtr`。
这使改动对 z-dialect 的 lowering 面为零。

### 4.2 ZIR 契约

新增三个 ZIR tag，全部映射到已有的 `pl_node` 载荷字段，不新增 `Zir.Inst.Data` 成员：

| tag | 载荷 | 作用 |
|---|---|---|
| `for_state` | `pl_node` + `ForState { operand, input_index, flags }` | 对一个非 range 输入做类型分派；indexable 原样返回，iterator 建立状态槽 |
| `for_cond` | `pl_node` + `MultiOp(index, len, state...)` | 产生 bool：有 iterator 时调用 `next` 并判空；否则 `index < len` |
| `for_capture` | `pl_node` + `ForCapture { state, index, flags }` | indexable 走既有 elem 路径；iterator 读 payload 槽并 unwrap |

`ForState.flags` 使用 `u32` 位域而不是 packed struct，因为 `extraData` 只接受它列出的标量类型：

- bit 0：`is_inline`；
- bit 1：`operand_is_place`，操作数是语法 place（裸标识符、字段、下标、解引用、optional unwrap、`@field`）；
- bit 2：`operand_is_deref`，place 的最外层是解引用 `expr.*`，只用于选择诊断 note。

`ForCapture.flags`：

- bit 0：`is_ptr`（`|*x|` 捕获）。

`for_len` 的 pair 继续使用 `Zir.Inst.MultiOp`。非 range 输入的 pair 是 `{ state, .none }`；
unbounded range 是 `{ .none, .none }`；有界 range 是 `{ start, end }`。`for_state` 的 ZIR ref
是这个输入独有的，作为 Sema 状态表的 key。

当整个循环只有迭代器和无界 range 时，`for_len` 返回一个 dummy `usize`（例如
`Air.Inst.Ref.zero_usize`），因为 `for_cond` 在该模式下不使用 `len`。这一点必须在
`for_len` 与 `for_cond` 的源码注释中写明，避免后来人把它当成真实长度。

### 4.3 AstGen

在 `forExpr` 中：

1. 计算 `is_inline`，供 `for_state` 使用。
2. 对每个非 range 输入，在求值后发出 `for_state`：

   ```zig
   const operand = try expr(parent_gz, scope, .{ .rl = .none }, input);
   const state = try parent_gz.addPlNode(.for_state, node, Zir.Inst.ForState{
       .operand = operand,
       .input_index = input_index,
       .flags = flags,
   });
   indexable_ref.* = state;
   len_refs.* = .{ state, .none };
   ```

   flags 由纯语法检查得到，不重新求值操作数。

3. 条件从 `cmp_lt(index, len)` 改为 `for_cond(index, len, states...)`。
4. 捕获：
   - range 继续用 `.add(start, index)`；
   - 非 range 用 `for_capture(state, index, is_ptr)`。

操作数形式的判定是纯 AST 的，不调用 `expr`、也不查 scope：

```zig
fn forOperandForm(astgen: *AstGen, node: Ast.Node.Index) ForOperandForm {
    // .grouped_expression 递归；
    // .deref                                  -> .deref
    // identifier / field_access / array_access /
    // unwrap_optional / @field                -> .place
    // call / 字面量 / if / switch / block / @as -> .value_expression
}
```

裸标识符一律 `.place`：AstGen 不区分 `var` 与 `const`，也不解析它绑定的是局部、参数还是 capture；
字段/下标即使基址是值表达式（`makeS().it`、`getArray()[i]`）也保守按 `.place`，不递归追踪来源。
`@field(base, "name")` 与 `.name` 同为字段投影。值类型 place 的接收者无关拒绝在 Sema 判定，
因为“是不是指针”要等操作数类型求出来才知道。

### 4.4 Sema

#### `zirForState`

```text
operand = resolveInst
ty = typeOf(operand)

if ty.isIndexable:
    record .indexable
    return operand

if ty 是一级指针且 pointee 有 next:
    iterator_ty = pointee
    iterator_ptr = operand          // 借用；iterator_ptr 就是该指针
    needs_iterator_slot = false
else if ty 自身有 next:
    iterator_ty = ty
    needs_iterator_slot = true
else:
    既有错误：type is not indexable and not a range

if is_inline: 报 inline for 拒绝

next = namespaceLookupVal(iterator_ty 的 namespace, "next")
校验：函数、非 zfn、非泛型、返回 optional

param0 = next_fn_ty 的第一个参数类型
if param0 == iterator_ty:
    receiver_kind = .by_value
else if param0 是一级指针且 child == iterator_ty:
    receiver_kind = .by_pointer
    receiver_is_const = param0.isConstPtr
else:
    报“'next' must take Self, *Self or *const Self”

if needs_iterator_slot and operand_is_place:
    报“operand has a storage location; use &”

if needs_iterator_slot:
    iterator_ptr = allocLocal(iterator_ty)   // iterator_slot
    store(iterator_ptr, operand)             // materialize

if !needs_iterator_slot and receiver_kind == .by_pointer and !receiver_is_const
   and iterator_ptr 是 const:
    报“next requires a mutable receiver”

payload_slot = allocLocal(?payload_ty)
record .iterator{ iterator_ptr, next_fn, next_fn_ty, payload_slot, receiver_kind }
return iterator_ptr
```

注意：

- 必须先判 `isIndexable`。`*[N]T` 是数组，不是迭代器；`*It` 才是借用迭代器。
- `allocLocal` 从 `zirAlloc` 抽出，保留 `maybe_comptime_allocs` 与 `base_allocs` 的登记。
  不要直接 `block.addTy(.alloc, ...)`。
- `block.isComptime()` 走 `analyzeComptimeAlloc`；`is_inline` 且非 comptime 时，迭代器直接
  报拒绝，indexable 的 inline for 保持既有行为。
- comptime-only 的迭代器类型（或 payload 类型）在 runtime block 中拒绝：报既有的
  `value with comptime-only type '{f}' depends on runtime control flow`，要求把整个循环放进 comptime
  上下文。理由是运行期循环需要把迭代器状态放进运行期槽，而 comptime 值没有这样的存储。
- `receiver_kind` 是 Sema 状态表的一部分，不放进 ZIR flags；`Self` 的复制语义由 `for_cond`
  的 load 实现。`receiver_is_const` 只在 `for_state` 分类时用于显式指针/`&place` 的 `*Self`
  可变性检查，不进状态表。
- 值类型 place 的拒绝与接收者无关：`Self` 和 `*Self`/`*const Self` 都报同一条；检查发生在
  `needs_iterator_slot` 的物化之前，不分配槽。`needs_iterator_slot` 只在值类型 rvalue 时为真；
  指针操作数借用，不建槽。
- `receiver_is_const` 只用于“一级指针/`&place` 的 `*Self` 可变性”检查，不再决定值类型
  place 的复制例外。
- `operand_is_place` 来自 AstGen 的语法 place 判定：裸标识符、字段访问、数组下标、解引用、
  optional unwrap、`@field` 为 true；call/字面量/`if`/`switch`/block/`@as` 等值表达式为 false。
  不递归判断字段/下标的基址，也不追踪值从哪来。
- `|*x|` 对迭代器在 `for_capture` 报错，不在 `for_state`。

#### 命名与正名（实现时同批处理）

术语按“表达式 / 存储 / 动作”分层，避免用“临时值”同时指操作数和循环拥有的存储：

| 概念 | 规范名 | 说明 |
|---|---|---|
| 操作数表达式 | `value_expression`（值表达式 / rvalue） | call、字面量、`if`/`switch`/block 值、`@as` 等；没有用户可见 place |
| 有存储位置的表达式 | `place`（存储位置表达式 / place expression） | 裸标识符、字段、下标、解引用、optional unwrap、`@field`；`deref` 是用于诊断的子类 |
| 迭代器槽 | `iterator_slot`（迭代器槽） | 编译器为值类型 rvalue 生成的临时局部；仅 rvalue 分支存在 |
| 迭代器指针 | `iterator_ptr` | 指向 `iterator_slot`，或就是借用的指针；不区分来源 |
| 动作 | `materialize`（物化） | value expression → `iterator_slot`；不要叫 result location |
| 存储/调用 | 分开决定 | 操作数形式决定 slot/borrow；接收者形式决定 `Self` load vs 指针传递 |

代码正名（旧名 → 新名）：

| 旧名/概念 | 新名 | 说明 |
|---|---|---|
| `ForOperandOwnership` | `ForOperandForm` | 操作数形式不是所有权 |
| `.none` | `.value_expression` | 无 place 的值表达式 |
| `.mutable_local` | `.place` | 裸标识符一律 place；不再区分 `var`/`const` |
| `.deref` | `.deref` | 保留为 place 中单独的分类，用于 `p.*` 的诊断 note |
| `forOperandOwnership` | `forOperandForm` | 不再接收 `scope` 参数；裸标识符直接 place |
| `ownership` / `ownership_hint` | `operand_form` | 不再叫 ownership |
| `ForState.Flags.operand_is_mutable_local` | `operand_is_place` | 复用 bit 1；`place` 与 `deref` 都置位 |
| `ForState.Flags.operand_is_deref` | `operand_is_deref` | 保留，仅用于 note 选择 |
| `print_zir` 的 `mutable-local` | `place` | `for_state` 的 flag 输出 |
| `need_temp` / `needs_loop_slot` | `needs_iterator_slot` | 仅在值类型 rvalue 时为真 |
| `loop_slot` | `iterator_slot` | 迭代器对象的存储槽；不叫 loop slot |
| `advances_object` | `mutable_receiver` | 只用于指针操作数/`&place` 的 `*Self` 可变性检查 |
| `object_ptr` | `iterator_ptr` | 指向 `iterator_slot` 或借用指针 |
| `object_ty` | `iterator_ty` | 迭代器对象类型（不是指针） |
| `ForIterator.object_ptr` | `ForIterator.iterator_ptr` | 状态表字段 |
| `allocLocal` + `storePtr` | `materialize`（注释/辅助函数） | 不强制新增函数；注释统一写 iterator slot |

测试名称同步：

- `tests/zfor-owned-temporary.zig` → `tests/zfor-operand-forms.zig`（value expression + pointer）。
- `tests-probe/iterator/stored-copies.zig` → `tests-probe/iterator/stored-borrows.zig`（改写为显式借用）。
- `tests-probe/iterator/borrow-and-copies.zig` → `tests-probe/iterator/operand-forms.zig`（rvalue/pointer/place 对照）。
- `tests-probe/iterator-reject/rej-iterator-mutable-local-copy.zig` → `rej-iterator-stored-operand.zig`。
- `tests-probe/iterator-reject/rej-iterator-deref-copy.zig` → `rej-iterator-deref-place.zig`。
- `tests-reject/rej-zfor-mutable-local-copy.zig` → `rej-zfor-stored-operand.zig`。

标识符重命名走 `work/tools/rename-identifiers.py`；文件移动用 `git mv`，并同步 README/套件与文档引用。

#### `zirForLen`

按 pair 处理：

- `{ .none, .none }`：unbounded range，跳过。
- `{ state, .none }`：查状态表：
  - `.indexable`：走既有 `.len` 计算、comptime 比较和 runtime safety check；
  - `.iterator`：`iterator_count += 1`，不产生长度。
- `{ start, end }`：有界 range，既有逻辑。

第一遍结束后：

- `iterator_count > 1`：报“最多一个 iterator 操作数”。
- `iterator_count > 0` 且有界操作数 > 0：报混用错误。
- `len == .none` 且 `iterator_count == 0`：既有 `unbounded for loop`。
- `len == .none` 且 `iterator_count > 0`：返回 dummy `usize`。

#### `zirForCond`

```text
states = 解析 index/len/state refs
if 没有 iterator:
    return sema.analyzeCmp(block, src, index, len, .lt, src, src, false)

assert 恰好一个 iterator
receiver = switch (receiver_kind) {
    .by_value   => analyzeLoad(block, src, iterator_ptr, src),
    .by_pointer => iterator_ptr,
}
next_val = analyzeCall(block, next_fn, next_fn_ty,
                       .resolved args = [receiver], .auto, .call)
storePtr2(payload_slot, next_val, .store)
return sema.analyzeIsNull(block, next_val, true)
```

- `next` 在条件里调用，保证 body 的副作用之前已经推进。
- `by_value` 每次都 load `iterator_ptr` 再传值；`by_pointer` 直接传 `iterator_ptr`。`*const Self`
  属于 `by_pointer` + const，正常 coercion。
- 存 `?T` 而不是 `T`：body 只在非空时执行，`for_capture` 里 unwrap 是安全的。
- `analyzeCmp` 与 `analyzeIsNull` 是既有 helper，保留 coercion、comptime 折叠和诊断行为；
  不要直接用 `block.addBinOp(.cmp_lt, ...)` 或手写 `is_non_null`，否则 `inline for`/comptime
  路径会拿不到 comptime bool。
- 空迭代器仍然调用一次 `next` 得到 null，然后走 `else`。

#### `zirForCapture`

```text
switch 状态表[state_ref]:
  .indexable:
      if is_ptr: 复用 zirElemPtr 的逻辑（含 for_capture_from_input 错误）
      else:      sema.elemVal(block, src, state, index, src, false)
  .iterator:
      if is_ptr: 报“不能对 iterator 元素做 |*x| 捕获”
      opt = analyzeLoad(payload_slot)
      return optionalPayloadValue(block, src, opt, safety=false)
```

`optionalPayloadValue` 从现有 `zirOptionalPayload` 抽出；indexable 的 `elemVal`/`elemPtr` 保持
`oob_safety=false`，因为 for 的索引由公共长度保证在界内。

#### 状态表与辅助函数

在 `Sema` 增加：

```zig
for_loop_states: std.AutoHashMapUnmanaged(Zir.Inst.Index, ForLoopState) = .empty,
```

- key 是 `for_state` 的 ZIR index；每个 for 输入的 `for_state` 是独立 ref，嵌套循环不会撞。
  ZIR index 是**每文件**的，所以凡 `sema.code` 被换掉的地方（内联/ comptime 调用体、泛型参数与
  返回类型求值），`for_loop_states` 必须同批换栈：保存外层表、置 `.empty`、退出时 deinit 内层表
  并恢复。否则跨文件或同函数递归分析会用同一 key 覆盖仍在使用的状态。
- `deinit` 里释放当前表。
- 值包含 `iterator_ptr`、`next_fn`、`next_fn_ty`、`payload_slot`、`receiver`；indexable 只需一个 tag。
  `receiver_is_const` 只在 `for_state` 分类时用于显式指针/`&place` 的 `*Self` 可变性检查，
  不再决定复制语义，也不被 `for_cond`/`for_capture` 读取，因此不进表。
- `allocLocal` 负责 runtime/comptime alloc 与 `Naked` 函数检查。
- `optionalPayloadValue` 负责 comptime 折叠与 runtime `.optional_payload`。

### 4.5 诊断

建议的错误与 note：

| 场景 | 主错误 | note |
|---|---|---|
| 不是 indexable、不是 range、没有 `next` | `type 'X' is not indexable and not a range` | `for loop operand must be an indexable value, a range, or an iterator`；`an iterator declares next as 'fn (Self) ?T', 'fn (*Self) ?T' or 'fn (*const Self) ?T'` |
| 跨文件非 `pub` 的 `next` | `'next' of type 'X' is not marked 'pub'` | `declared here`（指向声明）；主错误带迭代器类型名 |
| `next` 不是函数/签名错误 | `'next' cannot drive a for loop: expected 'fn (X) ?T', 'fn (*X) ?T' or 'fn (*const X) ?T'` | 指向声明位置 |
| 非 optional 返回 | `iterator 'next' must return an optional type, found '...'` | `'for' stops when 'next' returns null` |
| 可失败迭代器 | 同上，展示 `!?T` | `for cannot propagate errors; use 'while (try it.next())' or declare next as '?E!T'` |
| 泛型 `next` | `iterator 'next' must have a concrete signature` | `the payload type must be known when the for loop starts` |
| `zfn` 作为普通 `for` 的 `next` | `'for' requires next to be declared 'fn'; use 'zfor'` | `a for loop emits an ordinary call`；可挂起形式是 `zfor`，见 `2026-11-17-zfn-iterator-next.md` |
| const 指针 + `*Self` 接收者 | `iterator 'next' requires a mutable receiver` | `the iterator operand points to a const value; use a mutable pointer, or declare next as '*const Self'` |
| 值类型 place 裸写（任何接收者） | `for loop operand has a storage location` | `use 'for (&it)' to borrow the existing storage`；`p.*`：`use the pointer directly, or 'for (&p.*)'`；不可寻址的投影：`bind it to a local first` |
| `\|*x\|` 捕获迭代器 | `cannot capture a reference to an iterator element` | `capture the value; if 'next' returns '?*T', the value is already a pointer` |
| 混用 | `cannot combine an iterator with an indexable or bounded-range for operand` | `iterator here`、`indexable operand here` 或 `bounded range here`（指向具体输入）；`the iterator has no length, so the equal-length rule cannot be checked`；`use an unbounded index range '0..' if an index is needed` |
| 多迭代器 | `a for loop supports at most one iterator operand` | — |
| inline for | `inline for cannot iterate an iterator` | `use a normal for; a comptime block executes it at comptime without unrolling` |
| comptime-only 迭代器或 payload（runtime block） | `value with comptime-only type 'X' depends on runtime control flow` | 无 note；把整个循环放进 comptime 上下文 |

`next(Self)` 不改变操作数规则：值类型 place 仍要求 `&`；`Self` 只是从 `iterator_ptr` load
一份 copy，不能推进迭代器对象自身字段。编译器不诊断“有状态但按值”的类型，签名就是契约；
需要推进对象自身字段时由类型作者改用 `*Self`。`*const Self` 是指针接收者，有名字的值同样
要求 `&`；不要把它当成“只读的按值复制”。`inline for` 的拒绝先于
`next` 的可访问性检查：该循环形式不会发出调用，所以私有 `next` 也先报 inline for。如果操作数是
error union，
保留既有 note：`consider using 'try', 'catch', or 'if'`。所有诊断的
source location 应指向 `for` 的对应输入或 capture，沿用 `for_input` /
`for_capture_from_input` 的 `LazySrcLoc`。

### 4.6 不采用的设计

| 设计 | 不采用的理由 |
|---|---|
| AstGen 双分支展开 | 每个 `for` 都要生成两份 body ZIR；`\|*x\|`、comptime、inline for 都要维护两份；ZIR 体积和 AstGen 时间翻倍 |
| 在 capture 里懒调用 `next` | body 的副作用会早于 `next`；`\|_\|` 不会调用 `next`，序列不前进；调用次数错乱 |
| 统一 `var it = operand` | 对 indexable 会复制整个数组，破坏 `\|*x\|` 的别名语义 |
| 扩展 `isIndexable` 支持 `len` + `get` | 不是用户要的 `next` 协议；会改变用户可见的 `a[i]` 语义；每元素方法调用 |
| 自动借用可变局部 | 与 Zig 值语义不一致；需要按语法选择 `.rl = .ref`，并保持 indexable 的 `\|*x\|` 语义不变，改动面大 |
| 只允许指针接收者 | 排除 repeat/无状态/小对象外部游标的 `Self` 形式；`*const Self` 不是 `Self` 的替代品 |
| 禁止 `*const Self` | 排除大对象零拷贝只读视图；const 借用失去合法形式 |
| 支持 `inline for` 迭代器 | 需要为 `next` 调用、外部状态与逐步终止建立独立的展开模型；与普通 comptime 循环语义重叠 |
| 支持 `!?T` | `for` 没有错误传播通道；会让循环 body 隐式 `try`，语义不清 |

### 4.7 文件清单

| 文件 | 改动 |
|---|---|
| `lib/std/zig/AstGen.zig` | `forExpr`；`forOperandForm`；`addEnsureResult` 的 value 组；`for_state` flags |
| `lib/std/zig/Zir.zig` | 新增 `for_state`/`for_cond`/`for_capture`；`ForState`/`ForCapture`；`data_tags`、`isNoReturn`、`isAlwaysVoid`、`findTrackableInner` |
| `src/Sema.zig` | 三个 handler；操作数形式判定（物化进 `iterator_slot`／借用指针／值类型 place 拒绝）；`for_loop_states` 状态表（`sema.code` 每次切换时换栈）；`allocLocal`；`optionalPayloadValue`；`zirForLen` 调整 |
| `src/print_zir.zig` | 三个 tag 的打印 |
| `test/cases/compile_errors/for.zig`、`for_loop_error_union.zig` | not-indexable note 的 iterator 措辞与 receiver 说明 |
| `tests-probe/iterator/`、`tests-probe/iterator-reject/` | 正例 19 例、反例 30 例 |
| `work/suites/run-iterator{,-reject}.sh`、`work/run.sh`、`work/tools/gates/check-work-tree-hygiene.sh` | 嵌套语料目录的 suite 名推导与入口 |
| `work/tools/lib/dir.sh` | run 目录裁剪锚定 stamp，避免前缀 suite 互相删除 |
| `docs/fork-divergence.md` §2A、`docs/port-checklist.md` | 非 z 语言面差异与上游合并口径 |

不需要改：`lib/std/zig/Parse.zig`、`Ast.zig`、`src/Air.zig`、`src/codegen/**`、
`src/z_lowering/`。

## 5. 失败模式与边界

### 5.1 语义

1. **复制 vs 借用**
   `for (container.iterator())` 拥有值表达式并物化进 `iterator_slot`；`for (&it)`/`for (p)` 借用；
   值类型 place 裸写 `for (it)` 对所有接收者都拒绝。`Self` 从 `iterator_ptr` load copy；
   `*Self`/`*const Self` 传 `iterator_ptr`。循环不追踪值的来源。

2. **`next` 的调用时机**
   必须在条件里调用，不能等到 capture。body 的副作用、`|_|` 捕获、`continue` 都依赖这一点。

3. **payload 槽存 `?T`**
   条件里无条件 store，body 里 unwrap。存 `T` 需要额外的 null 分支，得不偿失。

4. **不能复制 indexable**
   `for (arr)` 的既有值语义和 `|*x|` 的指针捕获不能被统一物化破坏。`for_state` 对 indexable
   必须原样返回操作数。

5. **多对象长度契约**
   迭代器没有 `.len`；不要把它和数组/有界 range 混用。ReleaseFast 下既有 mismatch 是 UB，不是 zip。

6. **`|*x|`**
   迭代器元素是值；没有稳定原存储。`next` 返回 `?*T` 时用 `|x|` 拿指针。

7. **可失败迭代器**
   推荐 `?E!T`（optional 在外层）；`std.fs.Dir.Iterator`/`Walker` 这类 `!?T` 在 v1 用
   `while (try ...)`，不要为了 `for` 去改 std。致命错误也可以用 `?E!T`：返回 error payload
   后标记 exhausted，后续 `next` 返回 null；`!?T` 的优势是强制 `try`，不是表达能力。

8. **`for ... else`**
   else 在正常耗尽时执行，不是只在空集合时执行；`break` 跳过。测试要覆盖两种路径。

9. **多次借用与接收者**
   `for (&it)` 共享同一份存储；第二个循环读取的是同一个对象，但只有 `next(*Self)` 才会推进
   `it` 自身字段。`next(Self)`/`next(*const Self)` 的借用只影响读取位置；可推进性由接收者
   和外部状态决定。这个差异要写进用户指南。

10. **容器生命周期与析构**
    迭代器只保存容器指针时，容器必须活得比循环长。Zig 没有析构器，`for` 不会调用
    `it.deinit()`（协议不含 `deinit`，见 §3.3.5），也不会清理循环拥有的副本；持有资源的
    迭代器用块作用域 + `defer` 清理，`zfor` 的 cancel cleanup 执行同一条 defer。
    `for ... else` 不是清理钩子；`break`/`return`/错误都不会执行 else。

11. **大 payload**
    `item` 是 payload 的按值拷贝；需要避免拷贝时让 `next` 返回 `?*T`。

### 5.2 编译器实现

1. **状态表 key**
   必须用 `for_state` 的 ZIR ref，不能用原始 operand 的 Air ref。否则嵌套
   `for (self.it)` / 两个 `for (ptr)` 会互相覆盖 payload 槽。

2. **`allocLocal` 的登记**
   复制 `zirAlloc` 的 `maybe_comptime_allocs` / `base_allocs` 登记；漏掉会让 comptime alloc
   跟踪与 `checkKnownAllocPtr` 失效。

3. **comptime 下的 `is_non_null`**
   `for_cond` 必须折叠 comptime optional；否则 `condbr_inline` 会报 “unable to resolve
   comptime value”。

4. **`for_len` 的 dummy 值**
   只在 iterator-only 模式下返回，且 `for_cond` 不使用 `len`。注释清楚，防止误用。

5. **`inline for` 的区分**
   `is_inline` 只用于拒绝迭代器；不能把它当作 comptime 的判据。普通 `for` 在 comptime block
   中由 `block.isComptime()` 决定 alloc/fold。

6. **`zfn` 检测顺序**
   在参数数量检查之前检测 `next` 的 `.isZFn`，否则隐藏参数会让错误变成参数个数不匹配。

7. **上游 fixture**
   `test/cases/compile_errors/for.zig` 与 `for_loop_error_union.zig` 固定了旧 note。若更新
   note 加入 iterator，必须同步这两处，并在 `port-checklist.md` 记录这是有意的语言行为差异。

8. **接收者分类**
   `Self` 走 `analyzeLoad(iterator_ptr)`，`*Self`/`*const Self` 直接传 `iterator_ptr`。值类型
   place 在接收者分类之前就拒绝（`Self` 也一样）；值表达式物化进 `iterator_slot`；一级指针/
   `&place` 借用。`receiver_is_const` 只用于显式指针/`&place` 的 `*Self` 可变性检查。不要把
   `Self` 误判成“会推进副本”，否则 repeat/外部游标形式会被错误拒绝。

### 5.3 构建与自举

`stage1/zig1.wasm` 是 stock 0.15.2。`work/build.sh --full` 会用它编译本树源码；如果编译器
自身源码或 `lib/std` 里出现 `for (iterator)`，会在 zig1.wasm 处 parse error。因此：

- 实现本身用旧语法写；
- 新语法只出现在 `tests/` / `tests-reject/` 的用户代码里；
- 增量构建的 zig2 也是由旧编译器构建的，同样不能编译新语法；
- 等 stage3 稳定后，用新 stage3 重建 `zig1.wasm`，再让 std/编译器自己使用该语法。这是独立的
  bootstrap 步骤，不在本次改动内。

## 6. 测试计划

> 落地语料索引：§6.1 对应 `tests-probe/iterator/`，§6.2 对应
> `tests-probe/iterator-reject/`；当前计数与入口以 `work/suites/README.md` 为准，每个文件的
> 头部写明覆盖点。

### 6.1 正例

- `std.mem.splitScalar` 值表达式直接 `for`。
- 自定义 `Counter`，`next(*Self) ?u32`。
- `for (makeCounter())`：值表达式物化进 `iterator_slot`，验证 `next(*Self)` 的槽地址路径。
- `for (makeCounter())` 且 `next(Self)`：验证槽上的每次 load copy。
- `for (&it)` 且 `next(*Self)`：验证原变量被推进；`break` 后第二个 `for (&it)` 继续。
- `for (&it)` 且 `next(Self)`：验证借用 + 每次 load copy；body 修改 `it` 后后续调用可见。
- `for (&const_it)` 且 `next(Self)`/`next(*const Self)`：验证 const 借用；`next(*Self)` 的反例见 §6.2。
- `@as`/`if`/`switch`/block 值表达式 + `Self`/`*Self`/`*const Self`：验证 `iterator_slot` 物化路径。
- 字段/数组元素/全局显式 `&` 借用 + `Self`/`*Self`/`*const Self`：验证原存储被推进/读取；裸 `for (place)` 的反例见 §6.2。
- indexable place（`for (arr)`、`for (slice)`、`for (ptr_to_array)`）：先按既有 indexable 值语义处理，
  不被误判成值类型 place；`|*x|` 的别名语义不变。
- 指针操作数 `for (p)` + `Self`/`*Self`/`*const Self`：验证借用指针；`*Self` 的 const 检查见 §6.2。
- `next` 调用次数恰好 N+1；body 有副作用时验证顺序。
- `break` / `continue` / 标签 / `else`。
- `for (it, 0..) |item, i|`。
- `next` 返回 `?*T` 时通过 `|x|` 修改目标。
- 嵌套 `for` 使用同一个变量，验证状态表不串。
- 空迭代器 + `else`。
- comptime：值表达式直接 `for`；普通 fn 在 comptime 调用，内部 `var it` + `for (&it)`。
- comptime-only 的迭代器对象（值表达式与 `for (&it)` 命名局部）、`?comptime_int` payload、
  `?type` payload、`Self`/`*const Self` 接收者；runtime block 仍拒绝同样的声明。
- 同一泛型函数体的 `u8`/`u64` 实例分别拥有独立循环状态；一个实例在 comptime 求值。
- `??u32` 的 inner null 是 payload 而非终止；`?noreturn` 只能以 null 终止。
- `Self` 接收者的 repeat/无限迭代器：`for (Repeat{...})` + `break`，验证 `next` 调用次数。
- `Self` 接收者的外部游标：`struct { cursor: *usize }`，`next(Self)` 推进外部状态并最终返回 null。
- `Self` 接收者 + `for (&var_it)`：借用 + 每次 load copy，不推进自身字段；body 修改可见。
- `Self` 接收者 + 指针操作数 `for (p)`：每次 load `p.*`，不推进 `p.*` 自身字段。
- 资源拥有迭代器：`var it = ...; defer it.deinit(); for (&it)`；分别在正常耗尽、`break`、
  `return` 路径验证 `deinit` 被调用一次。
- fallible 迭代器：`next() !?T` 不能用 `for`；验证 `while (try it.next())` + `defer it.deinit()`
  的清理路径。
- `next() ?E!T` 迭代器：`for (&it) |item_or_err|`，分别验证 `catch continue`（跳过坏元素）和
  `try`（中止并清理）两条路径。
- `?E!T` 的 terminal error：出错时返回 error payload 并把迭代器标记为 exhausted；验证下一次
  `next` 返回 null，`catch continue` 的循环正常结束，`try` 的循环立即中止并清理。

### 6.2 反例

- `for (var it)` 且 `next(Self)`/`next(*Self)`/`next(*const Self)`：值类型 place，所有接收者都拒绝。
- `for (const_it)` 且 `next(Self)`/`next(*Self)`/`next(*const Self)`：const 局部同样是值类型 place。
- 函数参数、capture 裸写 `for (it)`：所有接收者都拒绝。
- 字段/数组元素/全局裸写 `for (place)`：所有接收者都拒绝；`for (&place)` 是正例。
- `for (ptr.*)` 且任意接收者：解引用 place，要求 `p`/`&p.*`。
- `for (it.?)`、`for (@field(...))` 且任意接收者：place projection，要求 `&`/绑定。
- `for (makeS().it)`、`for (getArray()[i])` 且任意接收者：保守按 place 处理，要求绑定局部或 `&`。
- `for (p)` 其中 `p: *It` 被误写成 `for (&p)`（`**It`）。
- `next` 的接收者不是 `Self`、`*Self`、`*const Self`（例如 `**Self`、`[]Self`）。
- `next` 返回非 optional。
- `next` 返回 `!?T`。
- `next` 是泛型函数（runtime 与 comptime block 各一例）。
- `next` 是 `zfn`（普通 `for` 拒绝并提示 `zfor`；`zfor` 的正反例见
  `2026-11-17-zfn-iterator-next.md` §6）。
- 跨文件非 `pub` 的 `next`。
- `for (p)` 其中 `p: *const It` 且 `next(*Self)`：指针操作数的 mutable receiver 诊断（注意
  这不是值类型 place 错误；note 描述被指对象，不假定操作数写作 `&it`）。
- `for (&const_it)` 且 `next(*Self)`（指针操作数的 const 错误）。
- 迭代器 + 数组 / 有界 range。
- 两个迭代器。
- `|*x|` 捕获迭代器元素。
- `inline for (iterator)`。
- `inline for` + 私有 `next`：inline-for 拒绝先于 `next` 的可访问性检查。

### 6.3 模式与门禁

- Debug、ReleaseSafe、ReleaseFast 三档跑新增用例；ReleaseFast 下确认没有依赖 safety check
  的终止行为。正例的值断言统一走 `tests-probe/iterator/lib/assert.zig` 的
  `std.debug.panic`（带 `@src()`）：`std.debug.assert` 在 ReleaseFast 下是 `unreachable`，
  会被优化掉，不能用来证明三档读数一致。
- 语料与入口（用户裁定 2026-11-16：本特性与 z 方言无关，不并入 z 语料）：

  ```sh
  ./work/build.sh
  ./work/suites/run-iterator.sh        # 正例：tests-probe/iterator/
  ./work/suites/run-iterator-reject.sh # 反例：tests-probe/iterator-reject/
  ```

- 两个套件复用 `work/run.sh` 引擎，语料是 `tests-probe/` 的子目录（引擎只扫 `*.zig` 顶层，
  批量子目录天然不混入）；反例套件是 reverse 模式，绿集是 `REJECT`。
- `./work/gates.sh --only zir-lockstep`：新增 tag 全部映射到既有 `pl_node`，不新增 `Data` 字段。
  `annot`/`dup` 只读 `work/log/run-reject`，归 z 语料所有；for 迭代器反例的诊断写在文件头，
  由套件 transcript 留证，不作为门输入。
- 上游 `test/cases/compile_errors/for.zig` 与 `for_loop_error_union.zig` 的 note fixture 已同批更新。

## 7. 实施顺序

> 以下顺序描述实施路径；当前状态、与提案的差异与遗留事项见 §9。

### 7.1 骨架重构

新增 `for_state`/`for_cond`/`for_capture`，但只实现 indexable/range 的等价行为：

- `for_state` 对 indexable 原样返回；非 indexable 仍走旧诊断文本，暂不提 iterator；
- `for_cond` 只做 `analyzeCmp(.lt)`；
- `for_capture` 只走 `elemVal`/`elemPtr`。

跑全量回归，证明新的 ZIR 骨架与旧 lowering 语义等价。这一步风险最高，必须先过。旧诊断文本
在这一步保持不变，避免把上游 note fixture 和本步的等价性验证混在一起。

### 7.2 迭代器语义

- `for_state` 识别 `next`、分配状态槽和 payload 槽；
- `for_cond` 调用 `next`、写 payload；
- `for_capture` 读 payload；
- 更新 not-indexable note，加入 iterator；同步上游 note fixture；
- 值类型 place 的诊断（任何接收者都拒绝，要求 `&`/绑定）、`inline for` 拒绝、混用限制；
  值表达式物化进 `iterator_slot`，一级指针/`&place` 借用。

### 7.3 comptime 与借用

- `block.isComptime()` 的 alloc 与折叠；
- 值表达式 + `iterator_slot`、`for (&it)`、指针操作数、`Self`/`*const Self`；
- 普通 fn 在 comptime 调用的用例；
- `inline for` 拒绝的边界。

### 7.4 文档与诊断收尾

- `docs/fork-divergence.md` §2A：记为非 z 的语言面差异，列出触碰文件与 AIR 契约（不新增 AIR tag）。
- `docs/port-checklist.md`：登记上游 for fixture 的 note 差异与合并口径，以及两个 side suite 的入口。
- 不登记到 `docs/z-guide.md`/`docs/z-spec.md`：本特性与 z 方言无关（用户裁定 2026-11-16）。
- 清理一次性探针，转正 `tests-probe/iterator/` 与 `tests-probe/iterator-reject/`。

## 8. 决策与待确认

### 8.1 已确认

| 事项 | 决策 |
|---|---|
| `Self` 值接收者 | 允许；从 `iterator_ptr` load 一份 copy；不能推进迭代器对象自身字段；不改变操作数规则，值类型 place 仍要求 `&` |
| `*const Self` | 保留。指针接收者：传 `iterator_ptr`；有名字的存储值同样要求 `for (&place)`/`for (p)`；不是“只读的 `Self` 复制” |
| `for (&it)` / `for (p)` 配 `Self` | 允许。借用 + 每次 load copy；不保证推进；body 修改 place 时后续调用可见 |
| 操作数形式与接收者形式正交 | 用户裁定 2026-11-17。值表达式 -> `iterator_slot`；一级指针/`&place` -> 借用；值类型 place 对所有接收者都拒绝 |
| 存储值判定 | 语法 place：identifier/field/index/deref/optional unwrap/`@field`；值表达式：call/字面量/`if`/`switch`/block/`@as`；不递归、不追踪来源 |
| 值类型 place 诊断 | 任何接收者都拒绝；要求 `&place` 或先绑定局部 |
| `const` 局部/函数参数/capture | 与 `var` 一样是值类型 place；必须 `for (&it)`/`for (p)` |
| comptime 普通 `for` | 支持；有存储的迭代器用 `for (&it)`/指针；值表达式直接 `for`；与接收者形式无关 |
| `inline for (iterator)` | 拒绝；与 comptime 普通循环区分 |
| 资源拥有迭代器 | 用命名借用 + 作用域 `defer` 清理；值表达式形态不负责清理 |
| 语料落点 | `tests-probe/iterator{,-reject}/` + `work/suites/run-iterator{,-reject}.sh`；不并入 z 语料（用户裁定 2026-11-16） |
| comptime-only 迭代器/payload | runtime block 拒绝，要求把整个循环放进 comptime 上下文；具体签名在该上下文中可调用 |

### 8.2 v1 默认（已随 v1 落地；重开需新证据）

| 事项 | 建议 | 说明 |
|---|---|---|
| 迭代器 + 有界操作数 | 拒绝 | zip 语义不在 v1 |
| 多迭代器 | 拒绝 | 最多一个 |
| 可失败 `!?T` | 不支持 | 用 `while (try ...)`；新迭代器推荐 `?E!T`，致命错误用 error payload + exhausted |
| 上游 note fixture | 更新 | 旧 note 不再覆盖 iterator |
| 显式 marker | 不加 | 保持“有 `next` 即可”的结构化协议 |
| `Self` 大对象复制 | 文档建议，不报错 | 大对象只读视图建议 `*const Self`；编译器不按大小拒绝 |
| 有状态但 `Self` 接收者 | 不诊断 | 类型作者的语义错误；签名即契约，文档说明用 `*Self` 才能推进对象字段 |
| 操作数 inferred RL（0 拷贝） | 不采用 | 操作数没有声明类型，只能给 `.inferred_ptr`；匿名 init、显式 `T{...}` 初始化、call、`@as` 都不直写，只移动 store。入口零拷贝用 typed local + `for (&it)`，或先实现 call result location。详见 §3.3.1 |

## 9. 实施状态与遗留事项

状态：编译器实现、语料与文档已同批落地；Debug / ReleaseSafe / ReleaseFast 三档的侧套件读数
一致。本节记录当前状态与仍待处理的事项，不记录改动过程。

### 9.1 已验证

| 项 | 读数（2026-11-17，最终 stage3） |
|---|---|
| 源指纹 | `2e3b67e813f2300d51d863e59f8f4e2685c0c804aff6f826224c0ae251f711d7` |
| ZIR 锁步 | `zir-lockstep` 门通过：三个新 tag 均映射到既有 `pl_node`，不新增 `Data` 成员 |
| 正例语料 | `tests-probe/iterator/` 19 例；Debug / ReleaseSafe / ReleaseFast 三档 PASS |
| 侧套件断言 | `tests-probe/iterator/lib/assert.zig` 的 panic 断言；ReleaseFast 下值检查仍然生效 |
| 反例语料 | `tests-probe/iterator-reject/` 30 例；三档 REJECT |
| z 语料定向 | `tests/zfor-*.zig` 13 例 PASS（Debug）；`tests-reject/rej-zfor-*.zig` 18 例 REJECT（Debug） |
| z 反例 | 119/119 REJECT（Debug） |
| 全量 z 正例 | 714/714 PASS（Debug） |
| 编译器单测 | 91/91 |
| 结构门 | pass=44 red=0 skip=0 (total=44) |

### 9.2 与提案的差异（现状）

- `for_loop_states` 在 `sema.code` 每次切换时换栈（内联/comptime 调用体、泛型参数与返回类型
  求值），不只是“嵌套循环 key 不撞”：ZIR 索引是每文件的，跨文件索引会撞键。
  `tests-probe/iterator/recursive-comptime.zig` 钉住同函数递归分析。
- 状态表值只存 `iterator_ptr`、`next_fn`、`next_fn_ty`、`payload_slot`、`receiver` 与
  `is_zfor`；`receiver_is_const` 只在 `for_state` 分类时用于显式指针的 `*Self` 检查，
  不进表。
- comptime-only 的迭代器类型或 payload 在 runtime block 中拒绝，沿用既有的
  `value with comptime-only type '{f}' depends on runtime control flow`。注意
  `func_ty_info.is_generic` 对“返回类型 comptime-only”的函数为真，因此该检查排在泛型签名检查
  之前，否则 `?type` 会被误报成“泛型”。在 comptime block 中，泛型检查只把 `generic_poison`
  的参数/返回类型视为未解析；具体 comptime-only 签名可调用，由 `comptime-only.zig` 覆盖。
- 普通 `for` 的语料放在 `tests-probe/iterator{,-reject}/`，入口
  `work/suites/run-iterator{,-reject}.sh`；普通 `for` 的迭代器协议不登记
  `docs/z-guide.md`/`docs/z-spec.md`（用户裁定 2026-11-16：与 z 方言无关）。
  `zfor` 是 z 方言循环，已登记 `docs/z-spec.md` §1.1/§1.2 与 `docs/z-guide.md` §4.1，
  语料在 `tests/zfor-*.zig` 与 `tests-reject/rej-zfor-*.zig`。
- zfn 内的普通 `next`（含循环体 `@yield` 的跨挂起）已在 Debug / ReleaseSafe / ReleaseFast
  验证：`tests/iterator-zfn-suspend.zig`。`next` 本身是 zfn 的普通 `for` 仍按 §6.2 拒绝；
  可挂起形式 `zfor` 已落地，设计与判据见 `2026-11-17-zfn-iterator-next.md`。

### 9.3 遗留事项

> 台账入口：`docs/open-issues.md` 的 `for` 迭代器协议条目；本节保留判据、重开条件与细节。

- **自举**：`stage1/zig1.wasm` 仍是 stock 0.15.2，`lib/std` 与编译器源码不能使用
  `for (iterator)`。等 stage3 稳定后用它重建 zig1.wasm，再让 std/编译器自身使用该语法；
  这是独立的自举步骤，不在本次改动内。
- **存储值判定边界**：按语法 place 判定（裸标识符、字段、下标、解引用、optional unwrap、
  `@field`）；值类型 place 对所有接收者都拒绝，要求 `&`/绑定。`makeS().it`/`getArray()[i]`
  保守按 place。`@as`/`if`/`switch`/block 是值表达式。完整递归基址追踪/来源追踪不在范围内。
- **反例注解门禁**：`annot`/`dup` 只读 `work/log/run-reject`，不覆盖
  `tests-probe/iterator-reject/`。当前诊断写在每个文件头部，由套件 transcript 留证；要把
  它们纳入机器对账，需要让注解门读取第二个 transcript。
- **zfor（可挂起 `next`）**：普通 `for` 不支持 zfn `next`（提示 `zfor`）。用户裁定 2026-11-17
  采用 `zfor` 作为 z 方言的循环形式，已随设计与判据（`2026-11-17-zfn-iterator-next.md`）
  落地；zfn 内的普通 `next` 由 `tests/iterator-zfn-suspend.zig` 覆盖，不涉及这条路径。
- **open-issues 水线**：本合并改 Sema，`docs/open-issues.md` §2 的指纹与 700/700 读数早于
  该合并；§9.1 记录 2026-11-17 的新读数，但 §2 水线与 z-lowering 专用放置/帧读数尚未同批
  重取。更新前不要把 §2 当现行基准。
- **§8.2 的未确认项**（zip、多迭代器、`!?T` 支持）仍不在 v1；它记录的是重开条件，不是待办实现。
