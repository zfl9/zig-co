# `for` 迭代器协议与 `zfor`

> 本文是**语言提案**，不是判据：现行行为以源码与 `docs/z-spec.md` 为准。
> 普通 `for` 的迭代器协议与 z 方言无关，不登记 `docs/z-guide.md`／`docs/z-spec.md`；`zfor` 是 z 方言
> 关键字，登记在 `docs/z-spec.md` §1.1／§1.2 与 `docs/z-guide.md` §4.1。上游触碰面见
> `docs/fork-divergence.md` §2A，合并口径见 `docs/port-checklist.md`。
>
> 决策归属（用户裁定）：`zfor` 作为可挂起迭代的循环形式、普通 `for` 语义不变、`deinit` 不进协议、
> 操作数按值/指针二分类，均为 2026-11-17；普通 `for` 的迭代器验收语料不并入 z 语料为 2026-11-16。

---

## 0. 摘要

`for` 的迭代器协议把「有 `next` 方法的对象」变成一种**结构化可迭代类型**，不需要接口、虚表或注册表：

- 操作数按**类型**分两类：非指针的值操作数由循环复制进一块可变槽（*value operand*），指向迭代器的
  指针操作数直接借用被指存储（*pointer operand*）。值操作数支持 `*Self` 接收者，指针操作数保持
  借用语义。这是 `for (it)`（快照）与 `for (&it)`（借用）的分界。
- 条件里恰好调用一次 `next`，返回 `?T`；`null` 终止循环，载荷写进循环自己的槽，`for_capture` 在
  体内解包。indexable/range 操作数完全走既有值语义，不被物化。
- `z 方言`另给一个循环形式 `zfor`，用于 `next` 声明为 `zfn` 的迭代器：每次条件求值是一条 `zcall`，
  可能挂起。普通 `for` 遇到 `zfn` 的 `next` 报错并指向 `zfor`，反向亦然。
- 两处实现都不新增 AIR tag，`src/z_lowering/` 不感知：`for` 只发出既有 `.call`／`.load`／`.store`／
  `.alloc`／`.is_non_null`／`.optional_payload`／`.cmp_lt`／`elem_val`／`elem_ptr`；`zfor` 复用既有的
  `.z_call` 站点。

## 1. 术语

| 术语 | 含义 |
|---|---|
| 迭代器 | 一个对象，或指向对象的指针，其类型（指针则为目标类型）有可访问的 `next` 方法，返回 optional |
| 值操作数（value operand） | 非指针的迭代器操作数；循环求值一次后复制进 `iterator_slot` |
| 指针操作数（pointer operand） | 指向迭代器对象的一级指针（`*It`／`*const It`）；循环直接借用 pointee，不建槽 |
| `iterator_slot` | 循环为值操作数分配的 mutable 局部；`iterator_ptr` 指向它 |
| `iterator_ptr` | 「`next` 被调用时作用的那块存储」的地址：`iterator_slot` 的地址，或指针操作数本身 |
| 接收者形式 | `next` 第一个用户形参的形状：`Self`（值）、`*Self`、`*const Self` |
| 载荷槽（payload slot） | 条件里存 `next` 返回值的那块 `?T` 存储；`for_capture` 从这里解包 |
| 迭代器槽 vs 载荷槽 | 前者存**迭代器对象**（一份副本），后者存**本轮结果**；两者互不替代 |

## 2. 协议

### 2.1 `next` 的形状

一个对象可以作为 `for` 的迭代器操作数，当且仅当它的类型（或指针操作数的目标类型）有可访问声明：

```zig
fn next(self: Self) ?T          // 或 pub fn
fn next(self: *Self) ?T         // 或 pub fn
fn next(self: *const Self) ?T   // 或 pub fn
```

约束逐条：

- **返回 optional。** `T` 本身可以任意：error union、指针、optional、零位类型、聚合。终止信号永远
  是外层 optional 的 `null`。
- **不传播错误。** `!?T` 被拒：`for` 没有错误通道，外层 `!` 会让 body 隐式 `try`，语义不清。可失败
  迭代器把 optional 放外层写成 `?E!T`，由 body 显式 `try`／`catch`。
- **非泛型。** 循环在条件位置就要定下载荷类型并分配槽；未实例化的返回类型不满足这个要求。
- **可访问。** 同文件可以是非 `pub`；跨文件必须 `pub`。
- **与循环形式匹配。** 普通 `for` 只接受 `fn`；`zfor` 只接受 `zfn`（见 §3.5）。

协议不要求 marker、接口类型或注册表：任何带合法 `next` 的类型都可以被 `for` 使用。查找是普通的
命名空间查找 + 普通调用，跨文件可见性规则与任何其他声明相同。

### 2.2 值操作数与指针操作数

操作数**只按类型分类**，不看产生它的语法：

| 操作数形状 | 循环做什么 | `next(Self)` | `next(*Self)` / `next(*const Self)` |
|---|---|---|---|
| 非指针的迭代器对象：`for (it)`、`for (make())`、`for (make().it)`、`for (getArray()[0])`、`for (p.*)`、`for (@field(...))`、参数与捕获 | 复制进 `iterator_slot`；`iterator_ptr = &slot`；槽是 mutable 局部 | 允许，每次从 `iterator_ptr` load 一份 | 允许，传 `iterator_ptr`；副本的 mutable 性不受源 const 影响 |
| 一级指针：`for (&place)`、`for (p)`、返回指针的 call | 借用；`iterator_ptr = operand`，不建槽 | 允许，每次 load 一份 | 允许，传 `iterator_ptr`；`*Self` 要求 pointee 可变 |

indexable 操作数（数组、slice、指向数组的指针、tuple）在分类之前就被既有路径接走，绝不进入这里的
物化路径：`for (arr)` 的值语义与 `|*x|` 的别名语义保持不变。

三条推论，都直接来自「只看类型」这一条规则：

- **值操作数统一是快照。** `for (it)` 复制 `it`；字段、数组元素、全局、`p.*`、`it.?`、`@field`
  裸写时同样复制。要推进原对象就写 `for (&it)` 或传指针。
- **指针操作数统一借用。** 循环不复制 pointee；`for (&it)` 借用的是 `it` 的存储，body 在两次调用
  之间修改 `it`，下一次 `next` 读到的就是新值。
- **不追踪来源。** `fn f(it: It)` 与 `|it|` 都是值操作数；`p: *It`、`|*p|` 才是指针操作数。分类只
  发生在循环这一层，不做别名分析。

`*Self` 的可变性检查落在指针操作数上：pointee 为 `const` 时报

```
error: iterator 'next' requires a mutable receiver
note: the iterator operand points to a const value; use a mutable pointer, or declare next as '*const Self'
```

值操作数不会触发这条诊断——它复制进 mutable 槽，源 const 性不进入接收者。

### 2.3 接收者形式

三种接收者只约束「迭代器对象自身的字段是否可变」，不约束外部状态：

| 接收者 | 每次调用 | 可推进对象自身字段 | 适用 |
|---|---|---|---|
| `self: Self` | 复制一份值 | 否 | 重复型、无状态、小对象 + 外部游标 |
| `self: *Self` | 传 `iterator_ptr` | 是 | 常规有状态迭代器 |
| `self: *const Self` | 传 `iterator_ptr` | 否 | 大对象零拷贝只读视图、const 借用 |

三者都可以通过字段指针、全局或副作用推进**外部**状态。接收者形式是类型作者的契约，编译器不诊断
「有状态却按值」：签名就是契约，需要推进对象自身字段就得写 `*Self`。

`Self` 的复制成本由作者承担——大对象改 `*const Self`，这不是编译错误。`Self` 与 `*const Self` 不是
「只读的按值复制」的同义词：前者复制，后者零拷贝。

### 2.4 捕获、`else` 与错误

- **`next` 在条件里调用，每次迭代恰好一次。** 不能在 capture 里懒调用：body 可能在首次使用
  `item` 之前就有副作用，`|_|` 也必须推进序列，`defer`／`continue` 会让调用次数错乱。
- **载荷槽存 `?T`。** 条件里无条件 store，条件判断非空，`for_capture` 在 body 内解包。这样不需要在
  条件里构造额外分支。
- **`|*x|` 对迭代器元素拒绝。** 迭代器产出的是值，没有稳定原存储可指；`next` 返回 `?*T` 时用
  `|x|` 直接得到指针。
- **`else` 保持既有语义。** 正常耗尽（含空迭代器）执行 else；`break` 跳过。
- **`break`／`continue`／标签沿用既有循环骨架。** `continue` 回到条件，下一轮重新调用 `next`；
  `break` 立即退出，不再调用。
- **调用次数是 `N+1`。** N 个元素加末尾的 `null`，除非中途 `break`；无限迭代器依赖显式 `break`。

可失败迭代器推荐 `?E!T`：外层 optional 是终止信号，内层 error union 是载荷，body 自己决定继续、
跳过还是中止：

```zig
for (&it) |item_or_err| {
    const item = item_or_err catch |err| {
        log(err);
        continue;
    };
    use(item);
}
```

`suspend 错误 = 流结束` 也可以用 `?E!T`：出错时返回 error 载荷并把内部状态标为 exhausted，后续
`next` 返回 `null`，`catch continue` 的循环正常结束。`!?T` 的优势只是**强制**调用方在每次 `next`
处 `try`，代价是 `for` 无法直接使用——`std.fs.Walker`、`std.fs.Dir.Iterator` 属于这一类，继续用
`while (try it.next())`。

## 3. 语义边界

### 3.1 快照、借用与 `break` 之后

```zig
var it = Counter{ ... };
for (it) |item| { ... }   // 值操作数：复制 it，原对象不前进
for (&it) |item| { ... }  // 指针操作数：借用，next(*Self) 推进 it
```

显式借用允许共享存储，这是有意支持的能力：

```zig
var it = container.iterator();      // next(*Self)
for (&it) |item| { if (stop(item)) break; }
for (&it) |item| { ... }            // 从上次停下的元素之后继续
```

但「借用同一份存储」不等于「下一次一定拿到新元素」：能否前进由接收者形式与外部状态决定。
`for (container.iterator())` 每次求值都是一份新的迭代器对象；状态是否共享由该 API 的内部指针决定。

### 3.2 资源所有权与清理

值操作数归循环所有，`iterator_slot` 是编译器生成的、用户拿不到名字，因此**无法为它注册 `defer`**。
`for ... else` 不是清理钩子：它只在正常耗尽时执行，`break`、`return`、body 中传播的错误都不执行它。

持有资源的迭代器因此采用**命名借用 + 作用域清理**：

```zig
{
    var it = try ResourceIterator.open(...);
    defer it.deinit();          // 注册在块作用域，不进循环体
    for (&it) |item| {
        if (should_stop(item)) break;
    }
}
```

`defer` 覆盖该块的每一条退出路径：正常耗尽、`break`、`return`、错误传播与 `zfor` 站点取消。不要用
`errdefer`：它只覆盖错误路径（以及 `zfor` 站点取消 cleanup 的合成错误退出），不覆盖正常耗尽/`break`/
`return`。也不要把 `defer` 放进循环体（每轮都执行，且在迭代器仍被使用时提前清理）。

`deinit` **不在协议内**：编译器不按名字探测、不隐式调用。把 `for` 降糖成
`{ var it = expr; defer it.deinit(); ... }` 看似能消掉 `&`，但那对值操作数与指针操作数不成立，且
「该不该 `deinit`」不是编译器能判断的事实。所有权矩阵没有唯一答案时，显式写法就是答案。
`zfor` 站点的取消清理会执行循环头作用域链上 live 的 plain `defer` 与 `errdefer`（§3.5），取消路径不需要隐式析构。

### 3.3 推断结果位置（不采用）

操作数没有声明类型，AstGen 只能用 `.inferred_ptr`：匿名 struct/array 初始化在 `.inferred_ptr` 下
回退为「整体构造 + store」；显式 `T{...}` 初始化、call、`@as` 都不直写。因此新增 inferred 槽只
**移动** store，不消除它，`Self` 仍每次 load copy。

**读数（2026-11-17，本树 stage3）**：AIR 形状与手写局部逐字同形——`call`（操作数）+`alloc`（槽）+
`store`。Debug 的未优化 IR 里两种写法都多一次 `sret` 临时 + `sizeof(It)` 的 `memcpy`（12 B 与 68 B
各测一次），那是「聚合返回值先落 sret 槽、再按 AIR 的 store 写进目的地」的通用形状，不是循环加的；
`-OReleaseFast` 下 callee 直接写进 `iterator_slot`，临时与 `memcpy` 都消失。开销在循环**入口一次**，
与迭代次数无关。

要入口零拷贝，写有类型的局部再借用（`const it: It = ...; for (&it)`），或另行实现 call 的 result
location 与有类型操作数。

### 3.4 多操作数

- 最多一个迭代器操作数。
- 迭代器可以与**无界** range 组合：`for (it, 0..) |item, i|`；`0..` 只贡献计数器，顺序任意，起点
  任意（`1..` 从 1 数起），不参与长度。
- 迭代器不能与 indexable 或**有界** range 组合。

理由是既有规则本身：多对象 `for` 的语义是「所有有界操作数长度相等」并带 comptime／运行期检查，
而迭代器没有 `.len`，等长规则无从检查。把它定义成 zip（短者停）会改变既有规则，并与 ReleaseFast 下
「长度不一致属于 safety-checked illegal behavior」冲突。需要「最多 n 次」时写
`for (it, 0..) |item, i| { if (i == n) break; }`。

### 3.5 可挂起的迭代：`zfor`

z 方言另给一个循环形式，用于「`next` 是 `zfn`」的迭代器：

```zig
zfor (operand) |capture| { ... }
zfor (operand, 0..) |capture, index| { ... }
label: zfor (operand) |capture| { ... }
```

**为什么需要一个新的关键字。** 普通 `for` 驱动的是普通调用；`zfn` 的 ABI 不接受普通调用，而
`zfor` 的条件求值是一条 `zcall`，可能挂起。把这件事写成词法可见的，读者看到 `zfor` 就知道这里有
挂起点与取消清理，AstGen 也能在分类阶段直接看见它——这与 `zfn`／`zcall` 同类成本。
隐式放宽（`for` 按操作数类型决定是否发 zcall）会让同一条 `for` 的挂起语义随类型变化，并且需要
分类阶段的额外状态，不采用。

**语义。** 操作数规则、接收者形式、载荷槽、`else`／`break`／`continue`、多操作数限制与 §2–§3.4
逐条相同；差别只有条件处的那条调用：

| 方面 | `for` | `zfor` |
|---|---|---|
| `next` 的声明形式 | `fn` | `zfn` |
| 条件处的调用 | 普通调用 | `zcall`，可能挂起 |
| 用户形参数 | 声明的全部形参 | 声明的形参去掉隐藏的 task/frame/result/params 四参；必须恰好 1 个 |
| 返回值类型 | `fn` 的返回类型 | 声明的**用户返回类型**（z 侧登记，机器返回类型是 `DriveStatus`） |
| 取消清理 | 无（没有挂起点） | 站点携带循环头处仍然存活的 plain `defer` 与 `errdefer`（错误退出 cleanup 集合） |
| 所在函数 | 任意 | compositor（`zfor` 与 `zcall` 一样置 `has_call`） |

**配对。** 两个方向都报错，措辞以「用户要改的那一侧」为主语：

| 场景 | 主错误 | note |
|---|---|---|
| 普通 `for` + `zfn` next | `'for' requires next to be declared 'fn'; use 'zfor'` | `a for condition emits an ordinary call` |
| `zfor` + 普通 next | `'zfor' requires next to be declared 'zfn'; use 'for'` | `a zfor condition emits a zcall` |

**位置限制**与 `zcall` 相同：`zfor` 不能在普通 `fn`、`defer`／`errdefer` 体内、comptime 上下文里；
`inline zfor` 拒绝（挂起循环不按索引展开）；leaf（含 `@yield`）与 `zfor` 互斥。这些检查在 AstGen
（词法与 `z_defer_depth` 是它独有的事实），comptime 帧另由 Sema 在 `zirForState` 再检一次，与
`@spawn`／`@resume`／`@cancel`／`zcall` 同形。

**取消。** `next` 内部被取消时，callee 在 `canceling` 下清理并返回；`.z_call` 的 done 路先查
`TaskAbi.Layout.canceling`，命中就跳 cleanup／done，**不执行续点**。因此 `zfor` 站点不会把未投递的 `?T`
写进载荷槽、不进入循环体、不执行 `else`、不再调用 `next`；站点自己的取消清理（循环头处仍存活的
plain `defer` 与 `errdefer`）各跑一次，终态是 `.canceled`；`errdefer |err|` 在 cleanup 展开绑定
`error.ZTaskCanceled`（单元素集 `error{ZTaskCanceled}`），与显式 `zcall` 一致。leaf 的 `@yield`
取消驱动本身仍不触发 errdefer。

**调用次数与驱动次数。** 逻辑调用次数仍是 `N+1`；一次逻辑调用可以经历多次 drive（`next` 内部挂起
再恢复）。用户可见的是调用次数，不是 drive 次数。

**帧后果。** `zfor (&it)` 的 `it` 地址经 `zcall` 实参进入孩子帧，callee 跨挂起仍会通过它读写，因此
`it` 必须提升进 caller 帧（`.z_call` 的既有 `escape` 判据）。`iterator_slot` 与载荷槽跨条件站点的
挂起，按既有跨挂起判据提升或 spill。

### 3.6 `inline for` 与 comptime 上下文

两者是不同的事，不能混为一谈：

- **comptime 上下文里的普通 `for` 支持。** `comptime {}`、`comptime f(...)`、comptime 参数触发的
  函数求值都走 Sema 的 comptime 控制流，与 comptime 的 `while` 同类。要求 `next` 可 comptime 求值，
  否则报既有的「unable to resolve comptime value」。命名局部仍遵守 §2.2：值操作数复制，借用写 `&`。
- **`inline for (iterator)` 拒绝。** `inline for` 是显式展开模型：要求长度、索引、元素访问在
  comptime 可解析，body 按元素展开。迭代器没有 `.len`，终止条件是方法调用的返回值，而且可能携带
  可变或外部状态，套不进「按索引展开」的模型。
- **comptime-only 的迭代器或载荷在 runtime block 中拒绝**：报
  `value with comptime-only type 'X' depends on runtime control flow`。运行期循环需要把迭代器状态放进
  运行期槽，而 comptime-only 值没有这样的存储；正确写法是把整个循环放进 comptime 上下文。注意
  `FuncType.is_generic` 对「返回类型 comptime-only」的函数也为真，所以这条检查必须排在泛型签名检查
  之前，否则 `?type` 会被误报成「泛型」。

`zfor` 在 comptime 帧里同样拒绝（§3.5），与 `for` 的 comptime 支持不冲突：前者是挂起原语，后者是
普通控制流。

## 4. 实现

### 4.1 总体路线

改动集中在 `lib/std/zig/AstGen.zig` 的 `forExpr`、`lib/std/zig/Zir.zig` 的 tag 与载荷、
`src/Sema.zig` 的类型分派与槽位分配、`src/print_zir.zig` 的打印；`zfor` 另加
`lib/std/zig/tokenizer.zig`、`lib/std/zig/Parse.zig`、`lib/std/zig/Ast/Render.zig` 与
`lib/std/zig/parser_test.zig`。不改 parser 的 AST 形状、AIR、codegen，也不改 `src/z_lowering/`。

`for` 与 `zfor` 共用 `forExpr` 与 `zirForState`，只由 `ForState.Flags.is_zfor` 选路——两套循环语义
只有一处判定，不制造分叉。

### 4.2 ZIR 契约

`for` 的三个新 tag 全部映射到既有的 `pl_node` 载荷字段，不新增 `Zir.Inst.Data` 成员：

| tag | 载荷 | 作用 |
|---|---|---|
| `for_state` | `pl_node` + `ForState { operand, input_index, flags }` | 对一个非 range 输入做类型分派：indexable 原样返回，迭代器建立状态 |
| `for_cond` | `pl_node` + `ForCond` + 尾随 refs | 产生 `bool`：有迭代器时调用 `next` 并判空，否则 `cmp_lt(index, len)` |
| `for_capture` | `pl_node` + `ForCapture { state, index, flags }` | indexable 走既有 elem 路径；迭代器读载荷槽并解包 |

标志位：

- `ForState.Flags` 是 `u32` 位域（`extraData` 只接受标量），bit 0 `is_inline`，bit 1 `is_zfor`。
  **不含操作数形态**：值/指针的判定完全在 Sema 按 `typeOf(operand)` 完成。
- `ForCapture.Flags` bit 0 是 `is_ptr`（`|*x|`）。

`for_cond` 的尾随 refs 顺序是 `index`、`len`，随后每个非 range 输入一个 `for_state` ref：
`operands_len` 是这三段的总数，`sema.code.refSlice(extra.end, operands_len)` 一次取完。
`cleanup_{index, len}` 是 `zfor` 在循环头克隆的取消清理体范围，普通 `for` 恒为 `(0, 0)`。把清理范围
放行内而不是另设标量指令，是因为它与站点是同一条 AIR 的生命周期；显式 `zcall` 现在也把范围写进
站点自己的 payload（direct `.z_call` 的 `Zir.Inst.ZCall`、field `.z_field_call` 的
`Zir.Inst.ZFieldCall`），三条入口共用 `zCallCleanupBody` → `expandZCall` 的读取路径（§4.4）。

`for_len` 继续用 `MultiOp`，每个非 range 输入的 pair 是 `{ state, .none }`；只有迭代器与无界 range
时它返回 dummy `usize`，因为 `for_cond` 在该模式下不读 `len`。这一点必须在 `for_len` 与 `for_cond`
的源码注释里写明，否则后来人会把它当成真实长度。

### 4.3 AstGen

`forExpr` 的改动：

1. 求 `is_inline` 与 `is_zfor`（`for_token` 的 token tag）供 `for_state` 使用。
2. 对每个非 range 输入求值后发 `for_state`：操作数以 `.rl = .none` 求值——循环没有可传播的左侧
   目标，`iterator_slot` 是 Sema 后来 `alloc + store` 的目的地，不是 AstGen 的 RL。
3. 条件从 `cmp_lt(index, len)` 改为 `for_cond(index, len, states...)`。
4. 捕获：range 继续 `add(start, index)`，非 range 走 `for_capture(state, index, is_ptr)`。
5. `zfor` 另需：`noteZFor`（zfn 归属、`z_defer_depth`、leaf 混用——报在循环处而不是声明处）、
   纯 range 拒绝（排在既有的 `unbounded for loop` 之前，否则 `zfor (0..)` 会报成「无界循环」）、
   `inline`／comptime 拒绝、以及在循环头 `cloneZDefers` 取一次取消清理范围。

`cloneZDefers` 是纯体生成函数（显式 `zcall` 与 `zfor` 条件共用）：按错误退出 cleanup 集合遍历作用域、
追加 live plain defer 与 errdefer 体（带 `|err|` 捕获的 errdefer 先发 `.error_value("ZTaskCanceled")`
并用 `.defer_err_code` 绑定，无捕获条目直接 `addDefer`），补上分析器要求的尾随 `break_inline`
（没有显式 defer 体的 body 会走到范围之外），最后把成员写进 `astgen.extra` 的范围记录并返回 `{index, len}`。
空的范围返回 `(0, 0)`，站点因此不写 range、不产生表项、不产生 splice——三层对「无 live defer/errdefer ⇒ 无事可做」的约定一致。

### 4.4 Sema

#### `zirForState`

```
operand = resolveInst
ty      = typeOf(operand)

if is_zfor and block.isComptime(): 拒（同其它 z 原语，走 failIfComptime）
if ty.isIndexable():  zfor 拒绝；for 记 .indexable 并原样返回
if ty 是一级指针且目标有 next:  指针操作数，iterator_ty = 目标，iterator_ptr = operand
else if ty 自身有 next:          值操作数，iterator_ty = ty
else: zfor 报「无 next 方法」，for 报「not indexable and not a range」
if is_inline: 拒绝
if next 跨文件不可访问: 拒绝
读 next 的声明类型，按循环形式选路（见下）
配对检查（for ↔ fn，zfor ↔ zfn）
comptime-only 的 iterator 类型在 runtime block 拒绝
分析 next 的签名 → { receiver, receiver_is_const, payload_ty }
指针操作数 × `*const` × `*Self`: 报 mutable receiver
if 值操作数: iterator_ptr = allocLocal(iterator_ty); store(iterator_ptr, operand)
payload_slot = allocLocal(?payload_ty)
记 .iterator{ iterator_ptr, next_fn, next_fn_ty, payload_slot, receiver, is_zfor }
返回 iterator_ptr
```

顺序不是随意的，四处顺序本身就是判据：

- **先判 indexable。** `*[N]T` 是数组不是迭代器；`*It` 才是借用迭代器。
- **配对检查排在复制与接收者诊断之前。** 循环形式与 callee 形式是整个循环的属性，先如实报告它，
  否则用户会拿到一条关于「复制/接收者」的诊断，而真正要改的是关键字。
- **`inline` 拒绝排在可访问性检查之前。** 该形式永远不会发出调用，私有的 `next` 不该掩盖它。
- **泛型检查排在读用户返回类型之前**（`zfor`）：z 侧的表按实例登记，泛型 zfn 还没有登记项，先读
  会报成「尚未注册」而不是真原因。

`zfor` 读签名时，用户形参数是 `Type.zAbiHiddenStart(true, param_types.len)`（去掉隐藏的
task/frame/result/params 四参），必须恰好 1 个；返回类型是 `zUserRetTypeOfCallee` 取到的**用户**返回类型，
不是 `FuncType.return_type`（后者是 `DriveStatus`）。

`allocLocal` 从 `zirAlloc` 抽出，保留 `maybe_comptime_allocs` 与 `base_allocs` 的登记：漏掉会让
comptime alloc 跟踪与 `checkKnownAllocPtr` 失效。`block.isComptime()` 走 `analyzeComptimeAlloc`。

#### 状态表

```zig
for_loop_states: std.AutoHashMapUnmanaged(Zir.Inst.Index, ForLoopState) = .empty,
```

key 是 `for_state` 的 ZIR index，不是操作数的 AIR ref——否则嵌套的 `for (self.it)` 与两个
`for (ptr)` 会互相覆盖载荷槽。

ZIR index 是**每文件**的，所以凡 `sema.code` 被换掉的地方都必须同批换栈：保存外层表、置 `.empty`、
退出时 deinit 内层表并恢复。四个切换点是 `analyzeCall` 里的调用体分析、泛型参数类型求值、泛型返回
类型求值，以及 `evalZFnUserRetType`。漏一个，跨文件或同函数递归分析就会用同一 key 覆盖仍在使用的
状态。

表值只存 `iterator_ptr`、`next_fn`、`next_fn_ty`、`payload_slot`、`receiver` 与 `is_zfor`。
`receiver_is_const` 只在分类时用于 `*Self` 的可变性检查，不被 `for_cond`／`for_capture` 读取，不进表。

#### `zirForCond`

```
if 没有 iterator: return analyzeCmp(index, len, .lt)

receiver = switch (receiver_kind) {
    .by_value   => analyzeLoad(iterator_ptr),
    .by_pointer => iterator_ptr,
}
if is_zfor:
    args[0] = receiver；args[1..] = 隐藏参数的 typed undef（pass 回填）
    checkCallArgumentCount(args.len)
    next_val = expandZCall(.resolved, args_len = 1, ensure_result_used = false, call_dbg_node = null,
                           cleanup_body = zCallCleanupBody(extra.data.cleanup_index, extra.data.cleanup_len))
else:
    next_val = analyzeCall(next_fn, .resolved [receiver], .call)
store(payload_slot, next_val)
return analyzeIsNull(next_val)
```

`analyzeCmp` 与 `analyzeIsNull` 是既有 helper，必须复用：它们带着 coercion、comptime 折叠与诊断
行为，直接 `addBinOp(.cmp_lt, ...)` 或手写 `is_non_null` 会让 comptime 路径拿不到 comptime `bool`。

有两个独立理由把 `next` 的调用放在条件里：body 的副作用必须在推进之后，以及 `|_|` 也必须推进序列。

`zfor` 的 `call_dbg_node` 是 `null`：条件没有自己的 `dbg_stmt` 可指向，循环节点就是站点。

取消清理**属于站点，不属于某一次迭代**：每次 drive 重新进入同一条臂，克隆在循环头只取一次。
三条入路由 `zCallCleanupBody` 解码：显式 direct `zcall` 的 `ZCall`、field 形式 `.z_field_call` 的
`ZFieldCall`、`zfor` 条件的 `ForCond`；`expandZCall` 在站点建好后调 `attachZCallCleanup`，把清理
体当普通 body 分析（尾随 `break_inline` 由 `error.ComptimeBreak` 收下），成员追加进 `air_extra`，并把
`{off, len}` 写进**站点自己的** `Air.ZCall` 载荷——关系是 AIR-to-AIR，因此随指令一同回滚。
merged site 的 payload 不可能带 range（tail 判据要求站点处没有 live plain defer 与 live errdefer），所以不存在
“没有站点的 clone”这一档；`expandZCall` 在该矛盾出现时直接 panic。

#### `zirForCapture`

```
switch 状态表[state_ref]:
  .indexable: is_ptr -> 复用 elem_ptr 逻辑（含 for_capture_from_input 的错误位置）；否则 elem_val
  .iterator:  is_ptr -> 报「不能对迭代器元素做 |*x| 捕获」
              else   -> analyzeLoad(payload_slot) -> optionalPayloadValue
```

indexable 的 `elem_val`／`elem_ptr` 保持 `oob_safety = false`：索引由公共长度保证在界内。

#### `zirForLen`

按 pair 逐项归约：`{ .none, .none }` 是无界 range，跳过；`{ state, .none }` 查状态表——
`.indexable` 走既有的 `.len` 计算、comptime 比较与运行期长度检查，`.iterator` 只累加计数、不产生
长度；`{ start, end }` 走有界 range 的既有逻辑。收尾先报「最多一个迭代器」，再报「与有界操作数
混用」，最后才轮到既有的 `unbounded for loop`——顺序即优先级，诊断要报用户真正写错的那一件事。

### 4.5 lowering

**零改动。** `zfor` 的条件站与显式 `zcall` 站点同形：`collectSites` 从载荷读站点与清理范围，
`emitChildCall` 建孩子帧、写实参、标定恢复点、挂 cancel guard。循环体内与条件内的站点跨迭代复用
（上一轮 callee 已 `.done`，下一轮 setup 重写 `pc` 与实参），由
`tests-probe/zcall-loop-reuse.zig` 与 `zcall-while-condition.zig` 钉住形状。

需要复核的只有帧布局：`next` 的孩子帧进 caller 帧，`zfor` 的迭代器槽与载荷槽按跨挂起判据提升。

## 5. 诊断

主错误按「用户要改的那一侧」命名主语，note 说明原因并指向声明处。`for` 与 `zfor` 共用一条路径，
措辞里的循环关键字与函数关键字由 `is_zfor` 选出，不维护第二套报文。

| 场景 | 主错误 | note |
|---|---|---|
| 不是 indexable、不是 range、没有 `next` | `type 'X' is not indexable and not a range` | `for loop operand must be an indexable value, a range, or an iterator`；`an iterator declares next as 'fn (Self) ?T', 'fn (*Self) ?T' or 'fn (*const Self) ?T'`；操作数是 error union 时另有 `consider using 'try', 'catch', or 'if'` |
| 签名形状不符 | `'next' cannot drive a for loop / zfor loop: expected 'fn (X) ?T', 'fn (*X) ?T' or 'fn (*const X) ?T'` | `declared here` |
| 返回非 optional | `iterator 'next' must return an optional type, found 'X'` | `'for' stops when 'next' returns null`；`!?T` 时改为 `for cannot propagate errors; use 'while (try it.next())' or declare next as '?E!T'`；`declared here` |
| 泛型 `next` | `iterator 'next' must have a concrete signature` | `the payload type must be known when the loop starts`；`declared here` |
| 跨文件非 `pub` | `'next' of type 'X' is not marked 'pub'` | `declared here` |
| `const` pointee + `*Self` | `iterator 'next' requires a mutable receiver` | `the iterator operand points to a const value; use a mutable pointer, or declare next as '*const Self'` |
| `\|*x\|` 捕获 | `cannot capture a reference to an iterator element` | `capture the value; if 'next' returns '?*T', the value is already a pointer` |
| 与 indexable / 有界 range 混用 | `cannot combine an iterator with an indexable or bounded-range operand` | 每个参与输入一条 `iterator here`／`indexable operand here`／`bounded range here`；`the iterator has no length, so the equal-length rule cannot be checked`；`use an unbounded index range '0..' if an index is needed` |
| 两个迭代器 | `a loop supports at most one iterator operand` | 每个迭代器输入一条 `iterator here` |
| `inline for` 迭代器 | `inline for cannot iterate an iterator` | `use 'for'; a comptime block executes it at comptime without unrolling` |
| comptime-only 的迭代器或载荷（runtime block） | `value with comptime-only type 'X' depends on runtime control flow` | 无 note |
| `for` + `zfn` next | `'for' requires next to be declared 'fn'; use 'zfor'` | `a for condition emits an ordinary call`；`declared here` |
| `zfor` + 普通 next | `'zfor' requires next to be declared 'zfn'; use 'for'` | `a zfor condition emits a zcall`；`declared here` |
| `zfor` + indexable | `'zfor' requires an iterator, found indexable type 'X'; use 'for'` | — |
| `zfor` + 纯 range | `'zfor' requires an iterator operand` | — |
| `zfor` 的操作数没有 `next` | `'zfor' operand has no 'next' method` | `zfor requires next as 'zfn (Self) ?T', 'zfn (*Self) ?T' or 'zfn (*const Self) ?T'` |
| `zfor` 在普通 `fn` 里 | `zfor is not allowed outside a zfn` | — |
| `zfor` 在 `defer`／`errdefer` 里 | `zfor is not allowed in a defer or errdefer` | — |
| `zfor` 在 comptime 上下文 | `zfor is not allowed in a comptime block`（AstGen 词法检查；Sema 帧检查同 `zcall`） | — |
| `inline zfor` | `inline zfor is not supported` | `zfor is a suspendable loop; it is not unrolled`（note 落在 `inline` token） |
| leaf 里的 `zfor` | `zfn cannot mix zcall/zfor and @yield` | 指向本体的第一个 `@yield` |

所有位置都指向 `for` 的对应输入或 capture（沿用 `for_input`／`for_capture_from_input` 的
`LazySrcLoc`）；`zfor` 的普通 fn／defer 诊断由 AstGen 在关键字处给出。

`zfor` 作为词法元素进入了另两条既有报文：`zfn must contain zcall, zfor or @yield`，以及
`zfn cannot mix zcall/zfor and @yield`。它们是分类规则的直接结果——只含 `zfor` 的 zfn 天然是
compositor，不需要放宽任何分类门。

## 6. 语料与门

两批语料都在产线，按文件名分域，共用两个入口：

| 语料 | 内容 | 入口 | 绿集 |
|---|---|---|---|
| `tests/iterator-*.zig`、`tests-reject/rej-for-*.zig` | 普通 `for` 的 `next` 协议与编译期拒绝 | `./work/run-tests.sh`、`./work/run-reject.sh` | PASS / REJECT |
| `tests/zfor-*.zig`、`tests-reject/rej-zfor-*.zig` | `zfor` 与普通 `for` 的 z 侧交互 | `./work/run-tests.sh`、`./work/run-reject.sh` | PASS / REJECT |

普通 `for` 的用例不依赖 z 方言，但测的是本 fork 的语言面，因此按与 z 语料相同的规则转正：正例
必须带严格断言，反例必须优雅拒绝。批量根按 `ZContext` 契约分单元；没有 `ZContext` 的普通循环
用例共享默认单元，而每例仍在自己的进程里运行，语义不变（域规则见 `docs/conventions.md` §3）。

**断言风格。** `tests/iterator-*.zig` 的值断言用 `tests/lib/assert.zig` 的 panic 断言（带
`@src()`）：`std.debug.assert` 在 ReleaseFast 下是 `unreachable`，会被优化掉，不能用来证明
三档读数一致。

**门。** `annot`／`dup` 读 `work/log/run-reject` 的 transcript，其中也包含普通 `for` 的反例，
`// error:`／`// note:` 注解由它对账，报文漂移是红门。`zir-lockstep` 覆盖三个
新 tag 落在既有 `pl_node` 上、不新增 `Data` 成员这一事实。`placement-reach` 用
`tests/zfor-pointer-operand-cross-suspend.zig` 钉住「`zfor` 的指针操作数是跨挂起的 register 值，
必须进帧」这一读数。

**上游 fixture 是有意差异。** `test/cases/compile_errors/for.zig` 与 `for_loop_error_union.zig` 的
not-indexable note 加入了 iterator 措辞与 receiver 形状说明；上游若在这两个文件上改动，按本仓措辞
合并，不要静默退回旧 note（见 `docs/port-checklist.md`）。

**梳理门槛。** Debug 是日常档；ReleaseSafe／ReleaseFast 在里程碑跑。取消与帧提升属于「只在
Release* 才现形」的危险类，改动它们时随改动补一次 ReleaseFast。

## 7. 决策记录

### 7.1 不采用的设计

| 设计 | 不采用的理由 |
|---|---|
| AstGen 双分支展开（每个 `for` 生成两份 body ZIR） | ZIR 体积与 AstGen 时间翻倍，`\|*x\|`／comptime／inline 各要维护两份 |
| 在 capture 里懒调用 `next` | body 的副作用会早于推进，`\|_\|` 不推进序列，调用次数错乱 |
| 统一 `var it = operand` | 对 indexable 会复制整个数组，破坏 `\|*x\|` 的别名语义 |
| 扩展 `isIndexable` 支持 `len` + `get` | 不是用户要的 `next` 协议，会改变用户可见的 `a[i]` 语义 |
| `for (it)` 对可变局部自动借用 | 只省 `&` 不省名字，与 `for (arr)` 的值语义冲突，且要按语法选 RL |
| 只允许指针接收者，或禁止 `*const Self` | 前者排除重复型/无状态迭代器，后者排除大对象零拷贝视图；`*const Self` 不是「只读的 `Self`」 |
| 支持 `inline for (iterator)` | 需要为方法调用、外部状态与逐步终止另立展开模型，与 comptime 普通循环语义重叠 |
| 支持 `!?T` | `for` 没有错误通道，会让 body 隐式 `try` |
| 隐式 `for` + `zfn` next | zcall 不可见，且同一条 `for` 的挂起语义随操作数类型变化 |
| `zcall for (...)` | zcall 的对象是每轮的 `next`，不是循环头或操作数表达式 |
| 隐式 `deinit`／按名字探测 | 所有权矩阵无唯一答案；隐藏析构；`std_options` 是只读配置，不是生命周期 |
| 操作数推断结果位置（0 拷贝） | 见 §3.3：只移动 store 不消除，`Self` 仍每次 copy |
| 把 `for`／`zfor` 降糖成 `block { var it = ...; defer it.deinit(); ... }` | 对值操作数与指针操作数两种形态不成立，且「该不该 deinit」不是编译器能判断的事实 |

### 7.2 未纳入本协议的方向

以下方向**不是待办**：每一条都需要单独定义语义并举证。列在这里是为了让「重开」有判据。

| 方向 | 现状 | 重开条件 |
|---|---|---|
| zip 语义（短者停） | 拒绝：会改变既有「长度必须相等」规则，并与 ReleaseFast 下「长度不一致是 unchecked UB」冲突 | 先定义 zip 的终止规则与短路条件，并取得用户裁定改写既有等长规则 |
| 多个迭代器 | 拒绝 | 同上：需要先定义多源终止规则 |
| `!?T` 迭代器 | 拒绝 | 需要 `for` 具备错误传播通道（目前窄拒绝清单不含这一条，只能新增语言面） |
| 完整存储位置判据（把「是不是 place」变成操作数分类） | 不做：分类只看 `typeOf`，不追踪来源 | 需要举证一个只有来源追踪才能表达、而值/指针二分类表达不了的语义 |
| 操作数的推断结果位置（入口零拷贝） | 不做（§3.3） | 先实现 call 的 result location 与有类型操作数；或上游前端停止「整体构造 + store」的回退 |

## 8. 与其它 z 原语共有的约束

- **`lib/std` 与 `src/` 不使用这两个语法面。** `stage1/zig1.wasm` 是 stock 0.15.2，构建链的第一步
  由它完成；`for (iterator)` 与 `zfor` 都是它不认识的语法，和 `zfn`／`zcall` 一样，出现即 parse
  error。这条约束与本 fork 的其它 z 面同源、同一条规则：**新语法只出现在 `tests/` 与
  `tests-reject/` 的用户代码里**，编译器自身与标准库用旧语法写。让它们能用新语法需要重建
  `zig1.wasm`，那不是本协议的验收项，也不改变协议本身。
- **语料分域。** 普通 `for` 属于「普通循环形式」，`zfor` 属于「z 方言循环」；两者的用例命名、套件
  入口与门禁都按这个域划分（`docs/conventions.md` §3）。
- **命名。** `value_operand`／`pointer_operand`／`iterator_slot`／`iterator_ptr`／`payload_slot`／
  `receiver` 是本协议的词表，`for` 与 `zfor` 共用，不引入第二套。
