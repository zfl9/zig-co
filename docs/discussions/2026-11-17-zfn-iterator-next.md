# 可挂起的 `next`：`zfor` 设计与实现方案

> 记录日期 2026-11-17。本文是**提案与实现指南，不作判据**：现行行为以源码为准。
> 用户裁定 2026-11-17：采用 `zfor` 作为可挂起迭代器的循环形式；普通 `for` 的语义不变；
> `deinit` 不进入迭代器协议。
> 基线：`iter` 分支的迭代器 v1。`zfor` 是 z 方言特性；普通 `for` 的迭代器协议仍与 z 无关。
>
> **操作数规则修订（2026-11-17）**：只分 **value operand（值操作数）** 与
> **pointer operand（指针操作数）**。值操作数复制进 `iterator_slot`；指针操作数借用 pointee。
> 旧的“值类型 place 拒绝 / `ForOperandForm` / `operand_is_place`”规则已删除。

## 0. 结论

1. 新增 z 关键字 `zfor`。它只驱动“`next` 是 `zfn`”的迭代器；每次条件求值发一条 `zcall`。
   普通 `for` 继续只驱动普通 `next`，不隐式发 zcall。
2. `z_lowering.zig` 不需要改。`zfor` 复用现有 `.z_call` 的站点锚点、孩子帧、结果位置与
   cancel cleanup；2026-11-17 的两个探针已证实“循环体内/条件内的 zcall 站点可跨迭代复用”：
   `tests-probe/zcall-loop-reuse.zig`、`tests-probe/zcall-while-condition.zig`，均 PASS。
3. 消费者（含 `zfor` 的函数）必须是 **compositor**，不能含 `@yield`；`next` 本身可以是
   leaf（`@yield`）或 compositor（用 zcall 等 I/O leaf）。需要“每处理一条消息让出一次”时，
   在循环体里 `zcall` 一个 leaf。
4. `zfor` 是词法可见的 z 元素：AstGen 见到它就置 `has_call`，因此
   **不需要**“非 range for 操作数按潜在挂起点计入”的分类放松，也不需要 Sema 侧的
   `saw_call`/`saw_yield`/`z_in_defer` 状态。
5. `deinit` 不在协议内：资源拥有迭代器用显式块作用域 + `defer`；
   `zfor` 站点的 cancel cleanup 会执行这条 `defer`，取消路径不额外发明析构。

## 阅读入口（交接）

本文是 v1 的**增量方案**，不重复 v1 的语义与实现细节。新会话的最小阅读集：

1. `AGENTS.md` 与 `docs/conventions.md`（强制纪律）。
2. 本文。
3. v1 提案 `docs/discussions/2026-11-16-iterator-protocol.md` 的 §3.1–§3.5、§4.4–§4.5、§5.2、§6、
   §9.2–§9.3：`next` 协议、所有权/接收者、`for_state`/`for_cond`/`for_capture` 流程、
   `for_loop_states` 与 `sema.code` 换栈、语料与现状。其余章节是 v1 的调研/决策记录，
   不必通读。
4. 代码：`src/Sema.zig` 的 `zirForState`/`analyzeForIteratorNext`/`zirForCond`/
   `zirForCapture`/`zirForLen`、`expandZCall`/`zirZDeferCleanup`；`AstGen.zig` 的 `forExpr`/
   `zCallExpr`/`emitZDeferCleanup`；`Zir.zig` 的 `ForState`/`ForCapture`；`Parse.zig`/
   `tokenizer.zig`/`Ast/Render.zig`；`z_lowering.zig` 的 `emitChildCall`/`emitZCall`（只读，
   确认零改动）。
5. `docs/open-issues.md` 的 `for`/`zfor` 条目；基础探针
   `tests-probe/zcall-loop-reuse.zig`、`zcall-while-condition.zig`。

## 1. 动因：控制反转

回调式 I/O 把控制权交给 I/O 层：`on_readable` 收到一段字节后，解析器必须保存“TLV 帧解析到
一半”的状态并返回事件循环；要产出一条完整消息，只能把解析器写成显式状态机。`zfor` 的
`next` 是协程调用，解析循环的中间状态留在 `next` 自己的帧里，循环在**消息粒度**驱动：

```zig
const MsgIter = struct {
    conn: *Conn,
    buf: [4096]u8 = undefined,
    end: usize = 0,

    // compositor：读不够一个 TLV 帧就 zcall 读 I/O（leaf 在那里 @yield）。
    zfn next(self: *MsgIter) ?Msg {
        var start: usize = 0;
        while (true) {
            if (parseOne(self.buf[start..self.end])) |msg| {
                self.end -= msg.len;
                // ... 搬移剩余字节 ...
                return msg;
            }
            const n = zcall read(self.conn, self.buf[self.end..]);
            if (n == 0) return null;
            self.end += n;
        }
    }
};

zfn session(ctx: *Ctx) Result {
    {
        var it = MsgIter{ .conn = ctx.conn };
        // 若 MsgIter 拥有资源，这里 defer it.deinit()；zfor 的 cancel cleanup 会执行它。
        zfor (&it) |msg| {
            _ = zcall handle(ctx, msg); // handle 可以是 leaf，在需要让出时 @yield
        }
    }
}
```

这正是“回调无法生效”的补集：协程把 `next` 内部的等待变成一次可恢复的挂起，调用方仍然保持
顺序代码的形状。`zfor` 关键字把“这里会发生 zcall/可能挂起”写给读者和编译器看。

### 1.1 为什么 `while` 足够表达，`for`/`zfor` 仍有意义

`while` 在能力边界上可以驱动任何迭代器；但判断一个语言特性是否值得存在，不是看它能否被
降糖，而是看四件事：常见形状是否更短、编译器能否多检查、库与泛型代码能否共享一个协议、
迭代器作为值能否被组合。`for`/`zfor` 的价值在这四项上，不在图灵完备性。

**`while` 是控制流，iterator 是值级协议。** `while` 驱动的是一个具体的迭代器，不能表达
“任何可迭代对象”：同一段泛型代码用 `for (x)` 可以接收数组、slice、range、`split`、
自定义 iterator，`while` 版本必须知道操作数是 `.len`/索引还是 `.next()`，要写两套代码。
库可以返回 iterator 值、泛型代码可以消费它；`while` 循环本身不是值，不能被传递、包装或组合。
这也是 `std.mem.splitScalar`、`std.fs.Dir.Iterator` 这类 API 的意义所在。

**编译器能检查 `while` 检查不了的东西。** `for`/`zfor` 把一整套不变量变成语言规则：
`next` 每轮恰好调用一次、`null` 不进入 body、`break` 后不再调用；payload 槽类型安全、
`|x|` 一定是非空值；值操作数复制进 `iterator_slot`、指针操作数借用 pointee；接收者形式与
const 指针；indexable 的 `|*x|`、多操作数等长检查、`else` 语义；
`inline for` 的 comptime 展开；`zfor` 的 zcall 站点、cancel cleanup、compositor 分类。
`while` 版本这些契约全部要手写，每一处都可能漏掉 `|_|` 也要调用 `next`、`break` 后不再调用、
payload 只 unwrap 一次之类的小规则。

**同步与异步的价值不同。** 同步 `for` 的价值直接：上游已有 `for`，`std` 里全是手写 iterator，
让它们统一被 `for` 消费是自然扩展；数组/slice/range/自定义 iterator 共享同一张脸，还带
`|*x|`、`else`、index、`inline for`。`zfor` 的价值取决于异步迭代器是否成为可复用的库级类型：
若只是一次性的 socket 循环，`while (zcall it.next()) |msg| { ... }` 完全够用；若 `MsgIter`、
流式解析器、stdin、网络帧读取、生成器这些类型会被库反复暴露，`zfor` 就是消费者侧的标准接口，
消费者不必知道 zcall/cleanup/payload 的细节，且编译器得到“这个循环是 z 元素、可能挂起”
的词法标记。`while (zcall ...)` 仍然正确，但异步迭代器停留在“约定”，不是“协议”。

**`while` 仍然更好的地方。** 非标准终止（有条件地调用 `next`、多状态机、预取、批处理）、
需要在两次 `next` 之间直接检查或修改迭代器状态、一次性的性能敏感循环，或者根本不需要
“可迭代”抽象时，`while` 是更合适的工具。`for`/`zfor` 只覆盖标准 pull 循环；两者并存，
不是替代关系。

**成本边界。** `for` 是上游已有的循环，边际成本低；`zfor` 是新关键字，成本有界但不为零。
协议应保持最小：只有 `next`，`deinit` 显式，不支持 zip/多迭代器/`!?T`。协议越小，
`while` 与 `for` 的边界越清楚，语言面的成本越可控。

结论：`for` 是必要的标准化；`zfor` 是**有条件的高价值标准化**——条件是异步迭代器真的成为
库级类型。`MsgIter` 是那个条件成立的证据。两者都不取代 `while`。

## 2. 现有基础

### 2.1 v1 的边界

v1 的普通 `for` 在 `src/Sema.zig` 的 `zirForState` 里按循环形式/callee 形式配对，拒绝 `next`
为 `zfn`（`'for' requires next to be declared 'fn'; use 'zfor'`），`zirForCond` 走
`analyzeCall(..., .call)`。
`zfor` 不改变普通 `for`：后者继续拒绝 zfn `next`，并提示改用 `zfor`。

### 2.2 `.z_call` 已具备的机制

- `expandZCall` 分析内层 `.call`（`operation = .z_call`，隐藏参数补 undef），把它从 block 流里剪掉，
  留下外层 `.z_call` z 指令；外层类型是 callee 的 UserRet。
- `emitChildCall` 每次进入站点：写孩子帧 `pc = 0`、写全部用户形参；`continuation_label` 是恢复点；
  callee 完成后走 cancel guard，再回到 continuation。孩子帧按站点分配在 caller 帧里。
- 结果位置由 `CallResultTarget` 决定；cancel cleanup 由 `Air.ZCall.cleanup_{off,len}` 指向
  `air_extra` 中的成员范围，lowering 已经会把它拼到站点的 cancel 臂上。
- 同一站点跨迭代复用：上一轮 callee 已完成，下一轮 setup 重写 `pc` 和参数。探针已验证。

### 2.3 探针读数

2026-11-17，本树 stage3，Debug：

| 探针 | 形状 | 读数 |
|---|---|---|
| `zcall-loop-reuse.zig` | `while` 体内每轮 `zcall` 一个 `@yield` 一次的孩子 | PASS，3 次调用，值 6 |
| `zcall-while-condition.zig` | `while (zcall step())`，站点在条件体里 | PASS，3 次调用，2 轮 body |

两者是 `zfor` 条件站点的直接类比：条件体的 zcall 恢复后继续走到 `condbr`/`is_non_null`，
和 `while` 条件一样。

## 3. 语义

### 3.1 语法与协议

```zig
zfor (operand) |capture| { ... }
zfor (operand, 0..) |capture, index| { ... }
label: zfor (operand) |capture| { ... }
```

- `operand` 必须是值操作数或指针操作数；值操作数的类型（或指针操作数的 pointee）有 `next`，
  且 `next` 是 `zfn`、返回 optional。
- 接收者仍是 `Self`、`*Self`、`*const Self`；接收者分类用**用户形参**，隐藏的 task/frame/result
  三个参数不算。操作数规则与 v1 §3.2 相同（2026-11-17 修订）：值操作数复制进
  `iterator_slot`；指针操作数借用 pointee。没有值类型 place 拒绝。`Self` 只从 `iterator_ptr`
  load copy；`*Self`/`*const Self` 传 `iterator_ptr`；`*const` 指针操作数配 `*Self` 报 mutable
  receiver（不复制 pointee），值操作数复制进 mutable 槽，源 const 性不进入接收者。
- `next` 必须非泛型、返回 optional；`!?T` 仍拒绝；`pub` 规则不变。
- `next` 的 UserRet（`?T`）不是机器返回类型：`FuncType.return_type` 是 `DriveStatus`，
  `zfor` 侧经 `zUserRetTypeOfCallee` 取用户返回类型，payload 槽从它取 `optionalChild`。
- `next` zfn 的声明类型含 3 个隐藏参数；用户形参数是
  `Type.zAbiHiddenStart(true, param_types.len)`。

### 3.2 配对与上下文

- 普通 `for` + zfn `next`：编译错误，note 指向 `zfor`。
- `zfor` + 普通 `next`：编译错误，note 指向 `for`。
- `zfor` 的 indexable 操作数（数组、slice、指针到数组等）：拒绝；indexable 仍用 `for`。
- `zfor` 的纯 range 操作数（没有任何非 range 输入）：AstGen 拒绝。
- `zfor` 只能与无界 range 组合（`0..`）；与有界 range/其他 indexable 混用按 v1 的多操作数规则拒绝。
- `zfor` 在普通 `fn` 内：拒绝（同 `zcall`，`zfor is not allowed outside a zfn`）。
- `zfor` 在 `defer`/`errdefer` 体内：拒绝（同 `zcall`）。
- `zfor` 在 `comptime` 上下文：AstGen 拒绝（`zfor is not allowed in a comptime block`），
  Sema 对 comptime 帧再检一次（同 `zcall`），诊断相同。
- `inline zfor`：拒绝；`zfor` 是挂起循环，不按索引展开。
- `zfor` 与 `@yield` 同体：`zfor` 置 `has_call`，AstGen 的既有混用检查拒绝 leaf 里的 `zfor`；
  若 `@yield` 在 `zfor` 之前，`noteZFor` 在 `zfor` 处直接报错，诊断更近。

### 3.3 所有权与帧

目标语义与 v1 §3.2 相同：值操作数复制进 `iterator_slot`；指针操作数借用 pointee。没有值类型
place 拒绝。`Self` 只从 `iterator_ptr` load copy，`*Self`/`*const Self` 传 `iterator_ptr`。

操作数没有 result location：AstGen 对非 range 输入用 `.rl = .none`，值操作数先求值，Sema 再
复制进 `iterator_slot`；槽不是 RL，不能类比 `p.* = expr` 的左侧目标传播。`zfor` 与 `for` 共用
`forExpr`，同样如此。

新路径的存储后果：

- `zfor (&it)` 的 `it` 地址经 zcall 参数进入孩子帧；跨挂起后 callee 仍会通过该指针读写，
  所以 `it` 必须提升进 caller 帧（`LocalAddress.useRole(.z_call) = .escape` 的既有判据）。
- `iterator_slot` 与 payload 槽跨条件站点的挂起；局部提升/`spill` 按既有跨挂起判据处理。
- payload 槽写于 zcall 的 continuation、读于 body；若 body 里还有 zcall，按普通跨挂起值处理。

### 3.4 取消

取消发生在 `next` 的内部时，callee 在 `canceling` 下清理并返回；`.z_call` 的 done 路径先查
`TaskHead.canceling`，命中就跳 cleanup/done，**不执行 continuation**。因此 `zfor` 站点不会：

- 把没投递的 `?T` 写进 payload 槽；
- 进入循环体或执行 `zfor ... else`；
- 再次调用 `next`。

站点自己的 cancel cleanup 是“`zfor` 条件处仍然存活的 plain defer”。`errdefer` 不跑，
与显式 zcall 一致。

### 3.5 调用次数与驱动次数

- `next` 的逻辑调用次数仍是 N+1（N 个元素 + 终止的 null），`break` 不再调用。
- 一次逻辑调用可能经历多次 drive（`next` 内部挂起/恢复）；用户可见的是调用次数，不是 drive 次数。
- `continue` 回到条件，下一次迭代重新进入站点；孩子帧复用，`pc`/参数由 setup 重写。

### 3.6 分类

`zfor` 是 compositor 元素，与 `zcall` 同级：AstGen 的 `ZFnScope.has_call` 由
`zcall` 与 `zfor` 共同置位。分类规则保持：

```text
compositor: has_call（zcall 或 zfor），无 @yield
leaf:       has_yield，无 has_call
两者皆无:   编译错
```

因此**不需要**放宽“zfn 必须含 zcall 或 @yield”的规则；只含 `zfor` 的 zfn 天然是 compositor。
`docs/z-spec.md` §1.1 的分类行在 implementation commit 里补上 `zfor`。

### 3.7 `deinit` 与资源清理

`deinit` **不在协议内**。理由：值操作数与指针操作数没有唯一的析构答案；隐式析构与 Zig 的
显式生命周期模型相悖；按名字静默感知会把 double-free/泄漏风险藏进编译器。用户裁定
2026-11-17：保持显式。

资源拥有迭代器用显式块作用域：

```zig
{
    var it = try ResourceIterator.open(...);
    defer it.deinit();
    zfor (&it) |msg| { ... }
}
```

块把 `it` 的名字限制在循环附近；`defer` 在该块的任何退出路径执行。`zfor` 站点的 cancel
cleanup 克隆的正是这条 `defer`，取消时它照样执行。若迭代器不需要清理、也不需要在循环后观察
状态，直接写值操作数即可，循环把它复制进 `iterator_slot`、没有名字泄露：

```zig
zfor (makeIterator()) |msg| { ... }
```

把 `for`/`zfor` 降糖成 `block { var it = expr; defer it.deinit(); ... }` 看似能消除 borrow
写法，但那是隐式析构：同一个降糖对值操作数、指针操作数两种形态不成立，且“何时该调 `deinit`”
不是编译器能判断的事实。名字泄露用显式块解决，不新增隐式 `defer`。

自动借用（`for (it)` 对 `var it` 自动取 `&it`）只省掉 `&`，不省名字，且与 `for (arr)` 的
值语义冲突；它不是名字泄露的解法（v1 §3.3.4 已拒绝）。`std_options` 类静默 decl 约定是
只读配置钩子，缺失有安全默认值；`deinit` 是破坏性生命周期操作，不能类比。

### 3.8 与 v1 相同的边界

多操作数限制、`|*x|` 拒绝、`for (it, 0..)` 计数、`else`/`break`/标签、comptime-only 检查都不变。
`next` 返回 `?*T` 时 `|x|` 已是指针；`?E!T` 的 payload 仍由 body 处理。

## 4. 实现设计

### 4.1 词法、语法与 AstGen

- `lib/std/zig/tokenizer.zig`：新增 `keyword_zfor`（关键字表、Tag、名称表）。
- `lib/std/zig/Parse.zig`：所有接受 `keyword_for` 的入口同时接受 `keyword_zfor`；
  `for_full.ast.for_token` 保留实际关键字。`for`/`zfor` 共用 `for_full` 节点，不新增 AST tag。
- `lib/std/zig/Ast/Render.zig`：`renderFor` 按 `for_token` 的 token 文本输出，`zfor` 自动正确；
  parser_test 加 `zig fmt` 往返。
- `AstGen.forExpr`：
  - `is_zfor = tree.tokenTag(for_full.ast.for_token) == .keyword_zfor`。
  - `noteZFor`：要求 `zFnScopeTop().is_zfn`；拒绝 `z_defer_depth > 0`；若 `top.has_yield`
    立即在该节点报错；置 `top.has_call = true`。
  - `inline zfor`、纯 range 输入、`zfor` 的 comptime 块在 AstGen 拒绝；Sema 对 comptime 帧
    再检一次（同其他 z 原语）。
  - `ForState.Flags` 增加 `is_zfor`；只有 `zfor` 在构造 `for_cond` 前调用
    `cloneZDefers`，把 live plain defers 的范围放进 `ForCond.cleanup`。普通 `for` 的范围为 0。
- `cloneZDefers`：从 `emitZDeferCleanup` 拆出的纯体生成函数，返回 `{index, len}`；
  显式 zcall 仍用 `.z_defer_cleanup` 指令。

### 4.2 ZIR

```zig
pub const ForCond = struct {
    operands_len: u32,
    cleanup_index: u32,
    cleanup_len: u32,
};
```

- `Zir.Inst.Tag.for_cond` 仍映射到 `pl_node`，不新增 `Data`/`FieldEnum` 成员（锁步表不变）。
- `ForState.Flags.is_zfor` 用 `u32` 位域（bit 1，紧接 `is_inline` 的 bit 0；值/指针分类不占位）；
  `ForState`/`ForCond` 都是 extra 结构。
- refs 紧跟在 `ForCond` 之后，`sema.code.refSlice(extra.end, operands_len)`。
- `print_zir.zig` 的 `writePlNodeForState` 打印 `zfor` flag，`writePlNodeForCond` 打印 refs 与 cleanup 体。

### 4.3 Sema

`analyzeForIteratorNext` 增加 zfn 分支：

- 先拒 comptime，再拒泛型（UserRet 尚未注册，不能安全取）。
- 用户形参数 = `Type.zAbiHiddenStart(true, param_types.len)`；必须为 1。
- 接收者仍是 `param_types[0]`。
- `ret_ty = sema.zUserRetTypeOfCallee(block, decl_src, decl.value)`；optional / payload /
  `!?T` note 与普通 fn 相同。
- `ForIterator` 保存 `next_fn`、`next_fn_ty`（含隐藏参数的声明类型）、payload 槽、接收者与
  `is_zfor`。状态表沿用 v1 的 `for_loop_states`（key = `for_state` 的 ZIR index）与
  `sema.code` 换栈规则；`zfor` 不新建表。

`zirForState` 的帧与配对检查（配对在分类前完成；AstGen 拒绝词法 comptime 块，Sema 仍对帧再检
一次，与 `zcall`/`@spawn`/`@resume`/`@cancel` 同形——该守卫用户可改，所以是诊断而不是断言）：

```zig
const is_zfor = extra.flags & Zir.Inst.ForState.Flags.is_zfor != 0;
if (is_zfor) try sema.failIfComptime(block, src, "zfor is not allowed in a comptime block");
// indexable: zfor 拒绝；for 走既有值语义。
// next 存在时：
if (is_zfor and !next_decl.fn_ty.isZFn(zcu)) fail "'zfor' requires next to be declared 'zfn'; use 'for'";
if (!is_zfor and next_decl.fn_ty.isZFn(zcu)) fail "'for' requires next to be declared 'fn'; use 'zfor'";
```

`zirForCond` 的迭代器分支：

```zig
if (it.is_zfor) {
    // 1) 组 args：receiver + 3 个隐藏参数的 typed undef。
    // 2) checkCallArgumentCount(..., 1 + z_hidden_param_count, false)。
    // 3) expandZCall(.resolved, args_len = 1, ensure_result_used = false, dbg = null)。
    // 4) 若 ForCond.cleanup_len != 0：attachZCallCleanup(z_inst, body)。
    next_val = z_inst;
} else {
    next_val = try sema.analyzeCall(..., .call);
}
storePtr2(payload_slot, next_val, .store);
return analyzeIsNull(block, next_val, true);
```

隐藏参数的 undef：

```zig
var args: [1 + z_hidden_param_count]Air.Inst.Ref = undefined;
args[0] = receiver;
for (1..args.len) |i| {
    const hidden_ty: Type = .fromInterned(func_ty_info.param_types.get(ip)[i]);
    args[i] = Air.internedToRef((try pt.undefValue(hidden_ty)).toIntern());
}
```

`expandZCall` 的小重构：

- `ZCallSite.inst` 只用于 `site.inst - 1` 找 dbg stmt；改成 `call_dbg_node: ?Zir.Inst.Index`，
  显式 caller 传 `inst - 1`，`zfor` 传 `null`。
- `Air.ZCall.args_len` 仍由 `expandZCall` 加上隐藏参数；`zfor` 的 `args_len` 是 1。
- `recordZCallEdge`、`zUserRetTypeOfInnerCall` 原样复用。
- `zfor` 的 cleanup 直接写进站点 payload，不依赖 `z_last_zcall` 锚点；显式 zcall 的
  `.z_defer_cleanup` 机制保持不变。

cleanup：

```zig
fn attachZCallCleanup(
    sema: *Sema,
    block: *Block,
    z_inst: Air.Inst.Ref,
    cleanup_body: []const Zir.Inst.Index,
) CompileError!void
```

把 `zirZDeferCleanup` 现有的“侧 sub-block 分析 + 成员追加 `air_extra` +
`Air.setZCallCleanupRange`”抽出来；显式路径从 `z_defer_cleanup` 取 body，`zfor` 从
`ForCond` 取 body。

### 4.4 lowering（零改动）

`.z_call` 已经是 lowerer 的输入契约：`collectSites` 从 payload 读调用站点与 cleanup 范围，
`emitChildCall` 建子帧、写参数、恢复点与 cancel guard。`zfor` 站点与显式站点同形；
探针已确认循环内/条件内的站点可复用。需要复核的是 frame 布局：`next` 的孩子帧进入 caller 帧，
`zfor` 的迭代器槽/payload 槽按跨挂起提升。

### 4.5 文档与门

- `docs/z-spec.md` §1.1：compositor 元素补 `zfor`；原语表补 `zfor` 一行。
- `docs/z-guide.md`：用户向语法、限制、清理模式。普通 `for` 的迭代器协议仍不登记。
- `docs/fork-divergence.md` §2A：tokenizer/Parse/AstGen/Sema 的触碰面；不新增 AIR tag。
- `docs/port-checklist.md`：新增关键字与 handler 的钉子。
- `docs/discussions/2026-11-16-iterator-protocol.md`：§1.2/§3.1 说明普通 `for` 仍拒绝 zfn next，
  可挂起形式是 `zfor` 并指向本文。
- `docs/open-issues.md`：`zfor` 条目记录设计与已落地状态；普通 `for` 的迭代器协议仍不登记
  `docs/z-guide.md`/`docs/z-spec.md`。
- **命名**：与 v1 §4.4 的命名表一致（`value_operand`/`pointer_operand`/`iterator_slot`/
  `iterator_ptr`/`mutable_receiver`）；`for` 与 `zfor` 共享同一 Sema 路径，不引入第二套命名。

## 5. 诊断

| 场景 | 主错误 | note |
|---|---|---|
| 普通 `for` + zfn next | `'for' requires next to be declared 'fn'; use 'zfor'` | `a for loop emits an ordinary call` |
| `zfor` + 普通 next | `'zfor' requires next to be declared 'zfn'; use 'for'` | `a zfor condition emits a zcall` |
| `zfor` + indexable | `'zfor' requires an iterator, found indexable type 'X'; use 'for'` | — |
| `zfor` + 纯 range | `'zfor' requires an iterator operand` | — |
| `zfor` 的操作数没有 `next` | `'zfor' operand has no 'next' method` | `zfor requires next as 'zfn (Self) ?T', 'zfn (*Self) ?T' or 'zfn (*const Self) ?T'` |
| 普通 fn 里的 `zfor` | `zfor is not allowed outside a zfn` | — |
| `defer`/`errdefer` 里的 `zfor` | `zfor is not allowed in a defer or errdefer` | — |
| comptime 里的 `zfor` | `zfor is not allowed in a comptime block`（AstGen；Sema 帧检查，同 `zcall`） | — |
| `inline zfor` | `inline zfor is not supported` | `zfor is a suspendable loop; it is not unrolled` |
| leaf + `zfor` | `zfn cannot mix zcall/zfor and @yield` | 指向另一处构造 |
| 泛型 zfn next | `iterator 'next' must have a concrete signature` | 既有 note |
| 非 optional / `!?T` | 既有消息 | 既有 note |
| 接收者形状 | 既有签名消息 | `declared here` |

`zfor` 的错误位置指向 `zfor`/具体 input；`zfor` 在普通 fn/defer 的诊断由 AstGen 在关键字处给出。

普通 `for` + zfn next 若所在 zfn 没有其他 z 元素，AstGen 的 empty-zfn 错误会先于 Sema 的
“use zfor”触发。因此把 `zfn must contain zcall or @yield` 改为
`zfn must contain zcall, zfor or @yield`，把混用消息改为 `zfn cannot mix zcall/zfor and @yield`，
并同步 `tests-reject/rej-zfn-empty.zig`、`rej-zcall-in-ordinary-fn.zig`、`rej-mix-yield-zcall.zig`，
以及 `rej-zfn-recursive{,-indirect}.zig` 的注释。

## 6. 测试计划

基础探针（已 PASS）：`zcall-loop-reuse.zig`、`zcall-while-condition.zig`；实现时建议转正到
`tests/`（z 语料；`tests/iterator-zfn-suspend.zig` 已有同类先例），探针目录可留作证据。

正例（建议落点 `tests/`，z 语料；`zfor` 是 z 关键字）：

- leaf `next`（`@yield`）的 `zfor (&it)`：N+1 次调用、值/顺序、`break` 后第二次循环继续。
- compositor `next`（内部 zcall I/O leaf）：MsgIter/分帧形状；等待后返回完整 payload。
- `zfor (值操作数 zfn 迭代器)`：值操作数复制进 `iterator_slot` 跨挂起；原变量不可见。
- `zfor (it)` 且 `next(*Self)`：验证值操作数复制，原 `it` 不前进；`zfor (&it)` 是对照借用。
- `zfor (&it, 0..)`：索引跨挂起；`zfor ... else` 两种路径。
- 空循环体 `|_| {}`：仍调用 next。
- payload 跨循环体内的第二个 zcall：payload 槽提升。
- 两个/嵌套的 zfn 迭代器循环：站点/子帧互不串。
- 泛型消费者的不同实例：每个实例自己的站点与状态。
- `Self`/`*const Self` 的 zfn next；`zfor (p)` 指针操作数；`zfor (it)` 值操作数；
  `zfor (&place)` + `Self`/`*const Self`。
- 取消：`@cancel` 在 next 挂起时，外层 live plain defer 各跑一次；body/else 不跑；任务 `.canceled`。
- 资源拥有迭代器：块作用域 + `defer`，在正常耗尽/`break`/`return` 各一次。
- `next() ?E!T` 的 body `catch`/`try` 两条路径。

反例（建议落点 `tests-reject/`，z 语料；由 annot/dup 门读注解）：

- 普通 `for` + zfn next（提示 zfor）。
- `zfor` + 普通 next（提示 for）。
- `zfor` + indexable/纯 range/有界 range 混用。
- `zfor` 在普通 fn、`defer`/`errdefer`、comptime 上下文。
- `inline zfor`。
- leaf zfn（`@yield` 在前或在后）里的 `zfor`：混用。
- 泛型 zfn next、非 optional、`!?T`、错误接收者、跨文件非 pub（既有例的 zfn 变体）。
- `zfor` + `|*x|` 捕获。

三档：Debug 日常；ReleaseSafe/ReleaseFast 在里程碑跑；取消与帧提升属于“Release* 才现形”的危险类，
落地时至少补一次 ReleaseFast。

## 7. 实施顺序

1. **地基**（已完成）：两个 zcall 循环站点探针。
2. **词法/语法/AstGen**：`keyword_zfor`、Parse/Render/parser_test、`noteZFor`、`is_zfor`、
   `has_call`、纯 range/inline 拒绝、`ForCond.cleanup` 与 `cloneZDefers`。
3. **Sema**：配对检查、zfn UserRet/隐藏参数、`zirForCond` zcall 路径、`expandZCall` 的
   `?dbg_node` 重构、`attachZCallCleanup`。
4. **语料与文档**：正反例、诊断、z-spec/z-guide、proposal、差异账本、port-checklist、open-issues。
5. **收口**：Debug 侧套件；z 相关 keyword（`zcall`/`cancel`/`iterator-zfn-suspend`）；
   编译器单测与结构门（Sema/AstGen/tokenizer/parser 改动）；三档复跑。

## 8. 决策、成本与风险

### 8.1 已确认（用户裁定 2026-11-17）

| 事项 | 决策 |
|---|---|
| 可挂起迭代器的循环形式 | `zfor`，不用隐式 `for`，不用 `zcall for` |
| 普通 `for` | 语义不变；zfn next 报错并提示 `zfor` |
| `zfor` 的 z 归属 | z 方言关键字/原语；普通 `for` 的迭代器协议仍非 z |
| 分类规则 | 不放宽；`zfor` 与 `zcall` 共同置 `has_call` |
| `deinit` | 不进入协议；显式块作用域 + `defer`；取消由站点 cleanup 执行 |
| `zfor` 与 `@yield` | 同一 zfn 内互斥（既有混用规则） |
| 操作数分类（2026-11-17 修订） | 只分 value operand / pointer operand：值操作数复制进 `iterator_slot`；指针操作数借用 pointee。旧的语法 place/rvalue 分类与值类型 place 拒绝作废。`Self` load copy；`*Self`/`*const Self` 传 `iterator_ptr`；`*const` 指针操作数配 `*Self` 报 mutable receiver，值操作数复制进 mutable 槽 |
| 操作数形态判定 | 只看 `typeOf(operand)`：非指针 -> value；指向迭代器的指针 -> pointer。不做 AST place 判定、不追踪来源。 |

`z*` 关键字是显式的成本标记：读者看到 `zfor` 就知道这里有 zcall/可能挂起，AstGen 也能在
分类时看见它；普通 `fn`/`call`/`for` 不承担这种成本。

### 8.2 成本

- 新增保留字 `zfor`；已有代码里叫 `zfor` 的标识符失效（与 `zfn`/`zcall` 同类风险）。
- tokenizer/Parse/Ast/Render/parser_test 的改动；`tests-reject` 里
  `zfn must contain zcall or @yield`/`zfn cannot mix zcall and @yield` 的措辞要带上 zfor
  （`rej-zfn-empty.zig`、`rej-zcall-in-ordinary-fn.zig`、`rej-mix-yield-zcall.zig`
  与 `rej-zfn-recursive{,-indirect}.zig` 的注释）。
- 普通 `for` 的源码形态不变；zfor 只增加 z 方言面。

### 8.3 风险

- **帧提升**：`&it` 逃逸进孩子帧、payload 槽跨挂起是正确性关键；先写探针钉住提升读数。
- **取消清理**：`ForCond.cleanup` 的 live defer 集合必须与显式 zcall 的 clone 同源；
  取消测试覆盖“正常/取消/break/return”四条路径。
- **`Self` by-value zfn next**：每次调用复制；大对象成本由类型作者承担（与 v1 一致）。
- **操作数分类共用一条判定**：`for` 与 `zfor` 共享 `zirForState`；值/指针分类、
  `iterator_slot`/`iterator_ptr` 与 `*const Self` 可变性检查只在这一处判定，避免两种循环语义分叉。
- **cleanup 体成本**：只有 zfor 在存在 live plain defer 时多一份 ZIR clone；无 defer 时为零。
- **结果投递**：payload 槽是 store 目的地；若 placement 选择 direct 投递，需确认 cancel guard
  下不读取未投递值（既有 `.z_call` 已保证 done 路径先过 guard）。
- **关键字污染**：`zfor` 作为新保留字会破坏同名标识符；fork 已接受 zfn/zcall 的同类成本。
- **自举**：`zfor` 是新关键字；`stage1/zig1.wasm`（stock 0.15.2）不能解析它，
  `lib/std` 与编译器源码在 zig1 重建前不能使用；测试由 stage3 编译，不受影响。

### 8.4 不采用的设计

| 设计 | 不采用的理由 |
|---|---|
| 隐式 `for` + zfn next | zcall 不可见；需要 `has_for_operand` 分类放松与 Sema 侧 `saw_*` 状态；同一条 `for` 的挂起语义随操作数类型变化 |
| `zcall for (...)` | zcall 的对象是每轮的 `next`，不是循环头或操作数表达式；`zcall for (&it)` 读起来像对 `&it` 发 zcall |
| 自动借用 `var` 局部 | 只省 `&`，不省名字；与 `for (arr)` 的值语义冲突；v1 §3.3.4 已拒绝 |
| 隐式 `deinit` / 按名字探测 | 所有权矩阵无唯一答案；隐藏析构；`std_options` 是只读配置，不是生命周期 |
| 操作数 inferred RL（0 拷贝） | 操作数没有声明类型，只能给 `.inferred_ptr`；匿名 init、显式 `T{...}` 初始化、call、`@as` 都不直写，只移动 store；`Self` 仍每次 copy。入口零拷贝用 typed local + `zfor (&it)`；详见 v1 §3.3.1 |

### 8.5 实现前的默认（建议，用户可改）

- **语料落点**：`zfor` 正例进 `tests/`，反例进 `tests-reject/`（z 语料）。理由是 `zfor` 是
  z 关键字，`tests/iterator-zfn-suspend.zig` 已是同类先例；`tests-probe/iterator{,-reject}/`
  保留普通 `for`。
- **文档登记**：`zfor` 进 `docs/z-spec.md` §1.1（compositor 元素 + 原语行）与 `docs/z-guide.md`；
  普通 `for` 的迭代器协议仍不登记。
- **诊断措辞**：§5 是提案；实现时按测试实际输出微调，不另开用户确认。

## 9. 实施状态

`zfor` 已落地：词法/语法/AstGen、`ForCond` 载荷、Sema 的配对与 zcall 条件、诊断、语料与
`docs/z-spec.md`/`docs/z-guide.md` 登记同批。操作数规则修订（2026-11-17）同批落地：
value operand（复制进 `iterator_slot`）/ pointer operand（借用 pointee），旧的
“值类型 place 拒绝”规则已删除。`z_lowering.zig` 零改动（§4.4 成立）。

### 9.1 落地形状与本文的差异

- 取消清理的分析抽成 `attachZCallCleanup(sema, block, z_inst, cleanup_body)`，显式 `zcall`
  与 `zfor` 条件共用；`.none` 站点仍先分析后丢弃（保持原有降级语义：clone 里的诊断与入队分析
  照常发生）。
- 泛型 `next` 的拒绝抽成 `failWithGenericForIteratorNext`。`zfor` 在读 UserRet **之前**判泛型：
  z 表没有 template 的注册（`recordZUserRetType` 跳过 poison）,否则会报“尚未注册”而不是真原因。
- `zfor` 的纯 range 判定排在 AstGen 的 `unbounded for loop` 之前，所以 `zfor (0..)` 也报
  `'zfor' requires an iterator operand`。
- 操作数规则只有 value/pointer 两分类：`ForOperandForm`/`operand_is_place` 与值类型 place
  诊断删除；旧规则下的三个值类型 place 反例已转为 `tests/zfor-operand-forms.zig` 的正例。
- `inline zfor` 的错误指向 `zfor` 节点、note 在 `inline` token；leaf 混用错误指向 `zfor`、note
  指向本体的第一个 `@yield`（`ZFnScope.first_yield_node`）。
- `zfor` 的操作数没有 `next` 时用 `'zfor' operand has no 'next' method` 这一档诊断，不再复用普通
  `for` 的 not-indexable 报文。

### 9.2 语料

- 正例 `tests/zfor-*.zig` 14 例：leaf `next`、compositor `next`、值操作数/`iterator_slot` 快照与
  指针借用、返回指针的 call 跨挂起、`&place` + `Self`/`*const Self`、`0..` 索引与 `else`、空循环体与
  `break`、payload 跨体内 zcall、嵌套与顺序两个站点、泛型消费者的两个实例、`Self`/`*const Self`
  接收者、取消清理、资源 `defer`（耗尽/break/return）、`?E!T` payload 的 `if`/`try` 两条路径。
  值操作数复制与 `zfor (&it)` 借用跨挂起由 `zfor-operand-forms.zig` 钉住；返回指针的 call 的指针
  借用跨挂起由 `zfor-pointer-operand-cross-suspend.zig` 钉住（frame 放置，`placement-reach` 的
  exact pin）。
- 反例 `tests-reject/rej-zfor-*.zig` 17 例与 `rej-for-next-zfn.zig`（普通 `for` 配 zfn `next`）。
  旧规则下的值类型 place `zfor (it)` 三例已转为 `zfor-operand-forms.zig` 的正例（`*Self`、
  `*const` 来源与 `Self` 三个接收者）。跨文件非 `pub` 的 zfn `next` 由
  `tests-reject/rej-zfor-not-pub.zig` 钉住：共享
  `failWithPrivateForIteratorNext`，并在 zfor pairing/签名检查之前；helper 在
  `tests-reject/lib/nonpub-zfn.zig`（引擎只扫顶层 `*.zig`）。
