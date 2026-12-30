# `.{}` 与 `T{}`：result location、拷贝与可观察语义

> **适用范围**：当前树（上游 0.15.2 基线，fork 就地增量）的 stage3 编译器。源码路径相对仓库根；
> 行号随上游漂移，复核以函数名和注释为锚点。
> **测量口径**（2026-11-06，stage3 `0.15.2+co.a9cc21fe59bfdf4764b0d7febb58e76f649179b66e032c2d712be411f6a36af6`）：
> 机器码形态来自 `zig build-obj -femit-llvm-ir=...` 的 `-ODebug` / `-OReleaseSafe` / `-OReleaseFast` /
> `-OReleaseSmall` 对比；语义用例在 Debug 下运行。本文的“整块拷贝”指完整聚合值的构造/写入，不把
> 字段级的标量 coercion 算作一次整块拷贝。
> **补充测量口径**（2026-11-17，stage3 `0.15.2+co.5c5ac8934106de0276e97f22dc4c354bece9d6ade89d2266d81d28dfc1d03204`）：
> 控制流转发一节（块 / `if` / `switch` / `for` / `while`）的测量值来自同一个探针的 `--verbose-air` 与
> `-ODebug` / `-OReleaseFast` LLVM IR；取地址／payload 捕获一节另用 `@typeName(@TypeOf(...))` 读指针
> 类型，并看同一套 AIR。探针与列见文末“最小复现”。
> **术语**：本文的 RL 指 frontend 的 `AstGen.ResultInfo.Loc`，由 AstGen 决定、Sema 消费；
> lowering pass 的“结果位置（result location）”指 call result site（`call_result_delegated` /
> `CallSites.collectCallResults`），两者同名不同物，勿混用。

## 结论

- `.{...}` 是匿名初始化器，类型由上下文给出。当上下文给出的是 `.ptr` 目标（赋值、`var x: T`、
  `const x: T`、`return`）时，AstGen 对 struct 的每个字段发 `struct_init_field_ptr`（数组用
  `array_init_elem_ptr`），字段表达式直接以 `&目标字段/元素` 为 result location（下称 RL）求值，
  目标被逐字段/元素就地初始化。`&.{...}` 的 `.ref_coerced_ty` 走 `struct_init_ref`（数组为
  `array_init_ref`），由 Sema 分配对象 + 字段/元素 store，也没有整块临时值。语言规范对匿名 struct
  literal 的措辞是 “directly instantiate the result location, with no copy”。
- `T{...}` 是 typed initializer：它不把 pointer RL 传播给字段表达式。字段先各自求值；在普通 `.ptr`
  目标（`obj = ...`、`p.* = ...`）上，它构造出一个完整的 `T` 值，再由外层把这个值 coercion/store 到
  目标。`obj = T{}` 因此语义上多一个完整聚合值 + 一次整体写入；Debug 下通常表现为 `alloca T` +
  `memcpy`。
- “`T{}` 没有 result location” 是不精确的。准确说法：`T{}` 不把 pointer RL 传播给字段表达式；字段先
  各自求值，然后才由 Sema/AstGen 写入目标（普通 `.ptr` 是值 + store；精确 `.ref` 是 `struct_init_ref`
  的 alloc + 字段 store）。`T{}` 自己仍然可以有一个 RL（例如 `&T{...}` 拿到的指针 RL），但字段表达式
  不会以字段指针为 RL 求值。语言规范表格给 `T{...}` 的 Result Location 列写的是 `ptr`，而 Sub-expression
  Result Locations 列写的是 “typed initializers do not propagate result locations”。
- 控制流表达式（labeled block、`if`、`switch`、`while`、`for`、`orelse`/`catch`）也有 RL，转发给
  “产生值的那条路径”：块里每条 `break :label expr`、`if` 的 then/else、`switch` 的每个 prong、
  循环的每条 `break` 与 `else` 体、`return` 的 `ret_ptr`。`.ptr` 形态下这些路径各自把结果写进目标，
  块/分支里不出现聚合临时值。
- 转发受 gating 控制：`AstRlAnnotate` 预扫描出 `nodes_need_rl`，只有某条路径真的消费结果指针时才把 `.ptr`
  下传；否则降级为 `.ty`（只传类型），整条表达式按 rvalue 求值、在消费端写一次。因此“先求值再
  拷贝”只发生在没有可用 RL 的形态，且永远只有一次拷贝。
- 代价在代码体积：RL 转发把存储序列复制到每条 provider（`switch` 有 N 个 prong 就有 N 段 store），
  换掉的是那次整块临时值。
- `.ref` 是“必须给我一个指针”的标签（`&` 的操作数、赋值 LHS、`*p` 捕获的操作数）。有 place 的
  表达式直接把指针给出来；rvalue（调用结果、字面量、`@as(...)`）由 Sema 物化：`alloc` + store +
  `bitcast(*const T)`。所以 `&f()` 合法，但类型是 `*const T`；`*p` 捕获对 rvalue 同样是 `*const`。
- const 来自 **place 的 const 性**，不来自“rvalue”这个身份：物化出的 place 与 `const` 局部都是
  const，`var` 的 place 才是 `*T`。
- 物化出的槽是**函数帧里的一个 alloc**（每个 `&` 站点一个），不是到语句结束就销毁的临时；同一
  函数内跨语句使用有效，但不能返回。
- 这不是纯优化问题。字段初始化器读取目标、错误/panic 的部分写入、volatile/MMIO、packed struct
  的读-改-写，都会让两种写法产生可观察差异。机器码里的临时值只有在不可观察时才能被优化掉。
- `.{}` 也不是无条件更快。它避免整块临时值，但可能把一次宽 store 拆成 N 次字段 store；
  packed/volatile 下 `T{}` 反而可能更少、更正确。

## 机制

### 语言规范

`doc/langref.html.in` 的 “Anonymous Struct Literals” 明确写：

> Zig allows omitting the struct type of a literal. When the result is coerced, the struct literal
> will directly instantiate the result location, with no copy.

“Result Locations” 表里：

- `.{ .a = x }`：Result Location `ptr`，`x` 的 Result Location 是 `&ptr.a`；
- `T{ .a = x }`：Result Location `ptr`，`x` 是 “no result location (typed initializers do not
  propagate result locations)”。

同一节的 swap 例子（`doc/langref/result_location_interfering_with_swap.zig`）：

```zig
var arr: [2]u32 = .{ 1, 2 };
arr = .{ arr[1], arr[0] };
// Equivalent to arr[0] = arr[1]; arr[1] = arr[0];
// The result is {2, 2}, not a swap.
```

### AstGen：typed init 不走字段 RL

`lib/std/zig/AstGen.zig` 的 `structInitExpr`：

```zig
if (struct_init.ast.type_expr.unwrap()) |type_expr| {
    // Typed inits do not use RLS for language simplicity.
    const ty_inst = try typeExpr(gz, scope, type_expr);
    _ = try gz.addUnNode(.validate_struct_init_ty, ty_inst, node);
    switch (ri.rl) {
        .ref => return structInitExprTyped(gz, scope, node, struct_init, ty_inst, true),
        else => {
            const struct_inst = try structInitExprTyped(gz, scope, node, struct_init, ty_inst, false);
            return rvalue(gz, ri, struct_inst, node);
        },
    }
}
```

除精确的 `.ref` 外，typed init 都先构造值，再交给 `rvalue` 写到目标。字段表达式拿到的是
`.coerced_ty = struct_init_field_type`（数组是 `array_init_elem_type`），不是字段指针。
`arrayInitExprTyped` 对数组做同款处理。

### AstGen：匿名 init 在 `.ptr` RL 上逐字段展开

同一文件的 `structInitExpr`：

```zig
.ptr => |ptr| {
    try structInitExprPtr(gz, scope, node, struct_init, ptr.inst);
    return .void_value;
},
```

`structInitExprPtr` 先对指针做 `opt_eu_base_ptr_init`，再为每个字段发指针，并把字段表达式以该指针为 RL
求值：

```zig
const field_ptr = try gz.addPlNode(.struct_init_field_ptr, field_init, Zir.Inst.Field{
    .lhs = struct_ptr_inst,
    .field_name_start = str_index,
});
_ = try expr(gz, scope, .{ .rl = .{ .ptr = .{ .inst = field_ptr } } }, field_init);
```

整组字段最后用 `validate_ptr_struct_init` 收尾；数组版本是 `arrayInitExprPtr` + `array_init_elem_ptr` +
`validate_ptr_array_init`。字段的初始化表达式直接以字段指针为 RL，所以中途没有聚合临时值可拷。

`.ref_coerced_ty` 的 `&.{...}` 不走这条展开路径：AstGen 取 `elem_type` 后调用
`structInitExprTyped(..., is_ref = true)`，生成 `struct_init_ref`（数组为 `array_init_ref`），由 Sema
分配对象并逐字段/元素 store；同样没有整块临时值。

空 `.{}` 在进入字段展开前就被特判：`.ptr` 目标走 `struct_init_empty_result` + `rvalue`（一次常量
store），`.ref_coerced_ty` 走 `struct_init_empty_ref_result`，`.ty`/`.coerced_ty` 走
`struct_init_empty_result`。空初始化器没有字段可展开。

### AstGen：赋值、return 与 varDecl 的 RL 来源

`assign` 对 RHS 一律给左值指针：

```zig
const lvalue = try lvalExpr(gz, scope, lhs);
_ = try expr(gz, scope, .{ .rl = .{ .ptr = .{
    .inst = lvalue,
    .src_node = infix_node,
} } }, rhs);
```

`ret` 只有在 `AstRlAnnotate` 把 return 节点标记为 `nodes_need_rl` 时才给 `.ptr = ret_ptr`，
否则给 `.coerced_ty = fn_ret_ty`：

```zig
const ri: ResultInfo = if (astgen.nodes_need_rl.contains(node)) .{
    .rl = .{ .ptr = .{ .inst = try gz.addNode(.ret_ptr, node) } },
    .ctx = .@"return",
} else .{
    .rl = .{ .coerced_ty = astgen.fn_ret_ty },
    .ctx = .@"return",
};
```

`lib/std/zig/AstRlAnnotate.zig` 的规则：

- `return` 以 `ResultInfo.typed_ptr`（有类型、有指针）注解操作数；操作数消费指针时把 return 节点记入
  `nodes_need_rl`。
- 带 `type_expr` 的 typed init：注释 “Explicitly typed init does not participate in RLS”，返回
  `false`。
- 无 `type_expr` 的匿名 init：在 `ri.have_type` 时把 `ri` 转发给每个字段，并返回 `ri.have_ptr`。

因此 `return .{...}` 会把 return 节点标记为需要 RL，拿到 `ret_ptr` 并直接写入；`return T{...}` 不会，
typed init 走 `.coerced_ty`，由 Sema 把值写到返回槽。

`varDecl` 的两条路：

- 有显式类型：创建 typed `alloc`/`alloc_mut`，初始化 RL 是 `.ptr`。`var x: T = .{...}` 走这里，所以
  是逐字段直写；`var x: T = T{...}` 也走这里，但 typed init 忽略字段 RL，值 + store。
- 无显式类型：初始化 RL 是 `.inferred_ptr`。匿名 init 的 `.inferred_ptr` 分支自陈无法取得字段指针，
  只能先做匿名初始化再 rvalue store：

```zig
.inferred_ptr => {
    // We can't get field pointers of an untyped inferred alloc, so must perform a
    // standard anonymous initialization followed by an rvalue store.
    // See corresponding logic in arrayInitExpr.
    const struct_inst = try structInitExprAnon(gz, scope, node, struct_init);
    return rvalue(gz, ri, struct_inst, node);
},
```

所以 `var x = .{...}`（无类型标注）不是零拷贝形态；`var x: T = .{...}` 才是。
`var x = T{...}` 也是值 + store，只是类型由 `T` 推断，不是字段指针直写。

`const` 与 `var` 共用同一条 `varDecl` 判定，差别在目标指令：显式类型的 `const` 在匿名 init 消费指针
（`AstRlAnnotate` 把 const 节点记入 `nodes_need_rl`）时创建 typed `alloc` 并给 `.ptr`；typed init 不消费
指针，因此 `const x: T = T{...}` 走 `.ty` 的值绑定。全 comptime 时后者可能直接折叠；runtime 值在
取地址时再物化到 const 的存储。

### AstGen：控制流表达式把 RL 转发给产生值的路径

块、`if`、`switch`、`while`、`for`、`orelse`/`catch` 不“先求值再写入”：AstGen 把 RL 交给产生值的
那条路径，`.ptr` 形态下这些路径各自写目标。六个函数共用同一段 gating 逻辑（`labeledBlockExpr`、`ifExpr`、
`switchExpr`、`whileExpr`、`forExpr`、`orelseCatchExpr`）：

```zig
const need_rl = astgen.nodes_need_rl.contains(node);
const block_ri: ResultInfo = if (need_rl) ri else .{
    .rl = switch (ri.rl) {
        .ptr => .{ .ty = (try ri.rl.resultType(parent_gz, node)).? },
        .inferred_ptr => .none,
        else => ri.rl,
    },
    .ctx = ri.ctx,
};
// We need to call `rvalue` to write through to the pointer only if we had a
// result pointer and aren't forwarding it.
const need_result_rvalue = @as(LocTag, block_ri.rl) != @as(LocTag, ri.rl);
```

`need_rl` 由 `AstRlAnnotate` 给出：if-else 任一分支、labeled block 任一 break、switch 任 prong、
`orelse`/`catch` 的 RHS、`while`/`for` 任一 break、`@as` 第二操作数、`const` 初始化、`return`
表达式消费结果指针时置位。置位则 `ri` 原样下传（含 `.ptr`），各路径直接写目标；未置位则降级
`.ty`，路径产出值，块/分支结束时由 `rvalue` 写一次。gating 存在的理由是 `.ptr` 形态要求每个 provider
各自生成一段写目标的 store（代码体积随路径数增长）；没人消费指针时按值走只留一段。

下传在 `setBreakResultInfo` 里定形——它按 RL 的标签决定 break 携带什么：

```zig
fn setBreakResultInfo(gz: *GenZir, parent_ri: AstGen.ResultInfo) void {
    // Depending on whether the result location is a pointer or value, different
    // ZIR needs to be generated. In the former case we rely on storing to the
    // pointer to communicate the result, and use breakvoid; in the latter case
    // the block break instructions will have the result values.
    switch (parent_ri.rl) {
        .coerced_ty => |ty_inst| {
            // Type coercion needs to happen before breaks.
            gz.break_result_info = .{ .rl = .{ .ty = ty_inst }, .ctx = parent_ri.ctx };
        },
        .discard => {
            // We don't forward the result context here. This prevents
            // "unnecessary discard" errors from being caused by expressions
            // far from the actual discard, such as a `break` from a
            // discarded block.
            gz.break_result_info = .{ .rl = .discard };
        },
        else => {
            gz.break_result_info = parent_ri;
        },
    }
}
```

于是：

- `break :label expr` 的操作数以 `block_gz.break_result_info` 求值；`.ptr` 时它写目标，break 携带
  `void`（`rvalue` 对 `.ptr` 的返回值），目标里已经是结果。
- `if` 的 then/else、`switch` 的 prong、`while`/`for` 的 `else` 体都以
  `block_scope.break_result_info` 求值，同一个 `.ptr` 因此被复制到每条路径。
- 循环体里的普通语句不产生循环的值；`while`/`for` 的值只有 `break :loop expr` 与 `else` 体两条
  来源，两者拿到同一个 `block_ri`。
- `orelse`/`catch` 同构：RHS 以 `block_ri` 求值，`else` 臂共享它。

### 调用表达式与 RL：ABI 透明、LLVM sret 与 zcall

- **普通调用不消费 pointer RL。** `AstGen.callExpr` 的参数都以 `.coerced_ty` 求值；`AstRlAnnotate`
  对 `.call`/`.call_one`/`.call_comma` 等返回 `false`（`// TODO: once function calls are passed
  result locations this will change`）；`callExpr` 结尾是
  `return rvalue(gz, ri, call_inst, node); // TODO function call with result location`，Sema 的
  `analyzeCall` 也没有 ResultInfo/RL 参数，只返回 `Air.Inst.Ref`。因此 `p.* = f()` 在 AIR 中是
  `.call` 结果 ref 加源 `.store p.*, %r`；不取址的 `const x = f()` 绑定同一个 call 结果 ref
  （取址/强制物化时由变量 `alloc`/`store` 照常处理）。RL 不把 `p.*` 传进 `f()` 的函数体。
- **LLVM sret 只属于后端 ABI，对前端透明。** `src/codegen/llvm.zig` 的
  `firstParamSRet(fn_info, zcu, target)` 决定是否把返回降成 `void` + 首参
  `ptr noalias nonnull sret(%T)`（`.auto` 走 `returnTypeByRef`，C/system 约定按目标 ABI 分类）。
  启用时：
  - callee 的 `ret_ptr` 就是首参 sret 指针；`airRet` 写该槽后 `ret void`；源 `ret_ptr` 经
    `airRetPtr` 直接返回这个 sret 指针；
  - caller 的 `airCall` 在调用点建一个对齐的临时 alloca，作为首参 `sret` 传入；AIR 结果 ref 在
    `isByRef(return_type)` 时以该槽指针表示，在 ABI 强制 sret 但类型非 byref 时 load 成 LLVM 值；
    随后的 AIR `.store p.*, %r` 仍把结果写到目的地。
  - 未启用 sret 的小标量直接经寄存器返回，再到 `p.*` 的源 store；不是“多一次 callee 临时拷贝”，
    但仍有一次语义必需的 caller 侧目的地写。
- **LLVM 优化可以折叠 sret 临时槽，但不是前端保证。** 内联/别名分析可证后，LLVM 的 SROA、
  `MemCpyOpt` call-slot 等优化可以把 `%tmp` 的 sret 参数改成 `p.*`，让 callee 直接写目的地并吸收
  caller 拷贝；前提包括无别名冲突、对齐满足 `sret`/nonnull/noalias 承诺、非 volatile、无部分写被
  其他路径观察等。Debug 或存在别名/volatile/packed/低对齐时通常会保留 `%tmp` + `memcpy`；源 AIR
  的 `.store` 始终存在，`p.* = f()` 不能依赖后端消除。
- **`.z_call` 的对照。** `.z_call` 结果在 AIR 同样是 UserRet 值 ref；fork 的 lowering 用显式的
  编译器结果槽承接它：callee 在终态 `.done` 写槽，caller 在读者处 `load`，槽按
  `SuspensionGraph.zInstResultStaysInSegment` 分 `.stack`（entry-zone alloca，每次 drive 新一份）或 `.frame`
  （跨挂起 readers 的 `locals` 槽），源 AIR 的 store/ret/br 形状保留。与普通 sret 的差异：
  - zfn 隐藏 `result` 参数是普通擦除指针，带 align/dereferenceable 但不是 LLVM `sret`/`noalias`，
    函数返回 `DriveStatus` 而非 `void`；`.yielded` 返回路径不写结果，零宽结果传 null；
  - 所有有运行期位的 zcall 结果都走结果槽 store+load，包括小标量（普通标量 call 可纯寄存器返回）；
    无读者站点仍必须分配 `.stack` 槽并传合法指针，只是不发 load；
  - 取消 guard 位于源 AIR store 之前，禁止把 `p.*` 直接作为 callee 结果指针提前写，否则取消会
    改变目的地；无 `sret`/`noalias` 且指针逃逸到 callee 也使 LLVM 通常无法折叠；
  - 唯一能整体去掉 `.z_call` 的是 Sema 的纯尾站点内联（callee body 替换站点），不依赖 LLVM。
  当前树只保留 caller-result 委托（唯一 immediate `.ret`/`.ret_safe`、两侧经同一错误集解析后 UserRet 精确相同、caller 有运行期结果位置；callee 的终态写入由 `PointerFlow` 判定的 `ret_ptr` 结果位置槽/终态复制保证）；其余运行期位站点由 callee 写 caller-side 槽（共享 entry-zone `.stack` 或 `.frame`），caller 读回后在 guard 之后执行源 store/ret/br。实现见 `CallSites.collectCallResults`、`SuspensionGraph.zInstResultStaysInSegment` 与 `docs/z-spec.md` §4。大 `UserRet` 的显式 out 参数写法建议见 `z-spec.md` §5.2。

### Sema：三条终局

`src/Sema.zig` 的 `finishStructInit`（struct 与 tuple 共用）把字段初始化收敛到三条路：

1. 所有字段 comptime 已知 ⇒ `aggregateValue` 组装常量，coerce 到 result type；`is_ref` 时返回该常量的
   地址（`uavRef`）。
2. `is_ref` ⇒ 分配一个 result type 的局部对象，逐字段 `structFieldPtrByIndex` + `storePtr`，最后
   `makePtrConst`。
3. 否则 ⇒ `requireRuntimeBlock` + `addAggregateInit`，再由 `coerce` 写到 result type。

`finishStructInit` 是 typed init 的收口；`zirStructInitAnon`/`structInitAnon` 有一套同形的并行实现
（常量 / `is_ref` 分配对象 + 逐字段 store / `addAggregateInit`），区别是 `zirStructInitAnon` 把
`is_ref` 硬编码为 `false`，而被 generic poison 降级成匿名初始化的 typed init 会把 `is_ref` 原样带进来。
匿名 init 在 `.ptr` 目标上的 in-place 来自 AstGen 的 `structInitExprPtr`；`&.{...}` 的
`.ref_coerced_ty` 则走 `struct_init_ref` + Sema 的 `is_ref` 路径。两者都不是 aggregate + store。
typed init 在 `obj = T{}` / `p.* = T{}` 这类 `.ptr` 位置上拿到的是 `is_ref = false`；若存在 runtime
字段，就走第 3 条。

`union` 的 typed init 走 `zirStructInit` 的 union 分支：runtime、非 `is_ref` 时是 `addUnionInit` +
coerce；精确 `.ref` 时是 alloc + `unionFieldPtr` store + `set_union_tag`（tag 有多种可能时）。它同样不传播
字段 RL，结论对 union 成立，只是 Sema 的 AIR tag 不同。数组 typed init 走 `array_init`（`arrayInitExprTyped`），元素
表达式同样拿 `.coerced_ty`；`zirArrayInit` 的终局与 struct 同构（常量 / alloc + 逐元素 store /
`addAggregateInit` + coerce）。

### Sema：`.ref` 与 rvalue 的物化

`&` 不给操作数 `.ptr`，也不用 `.ty`：它要的是“一个指针”，对应 `.ref`（操作数结果类型已知时用
`.ref_coerced_ty`，因为还要按那个指针类型校验）：

```zig
.address_of => {
    const operand_rl: ResultInfo.Loc = if (try ri.rl.resultType(gz, node)) |res_ty_inst| rl: {
        _ = try gz.addUnTok(.validate_ref_ty, res_ty_inst, tree.firstToken(node));
        break :rl .{ .ref_coerced_ty = res_ty_inst };
    } else .ref;
    const result = try expr(gz, scope, .{ .rl = operand_rl }, tree.nodeData(node).node);
    return rvalue(gz, ri, result, node);
},
```

`*p` 捕获走同一条路：`payload_is_ref` 为真时，被捕获表达式的 RL 变成 `.ref`，捕获指令换成指针版
（`optional_payload_ptr` / `unwrap_errunion_payload_ptr`）。所以“指针捕获”并不要求操作数是 `var`：
它只要求“给我一个指针”，给不出来就物化。

`src/Sema.zig` 的 `zirRef` → `analyzeRef` 是物化的出口：

```zig
if (try sema.resolveValue(operand)) |val| { ... return uavRef(sema, val.toIntern()); }

const ptr_type = try pt.ptrTypeSema(.{ .child = operand_ty.toIntern(), .flags = .{ .is_const = true, ... } });
const mut_ptr_type = try pt.ptrTypeSema(.{ .child = operand_ty.toIntern(), .flags = .{ .address_space = ... } });
const alloc = try block.addTy(.alloc, mut_ptr_type);
if (!block.isComptime()) {
    try sema.storePtr(block, src, alloc, operand);
}
// Cast to the constant pointer type. We do this directly rather than going via `coerce` to
// avoid errors in the `block.isComptime()` case.
return block.addBitCast(ptr_type, alloc);
```

三条出路：comptime-known 的值取常量地址（`uavRef`；`extern` 与函数取声明地址 `analyzeNavRef`，
没有运行时对象）；有 place 的表达式在 `expr(..., .ref)` 里直接产指针（const 性随那个 place）；
rvalue 才走 `alloc` + store + `bitCast(*const T)`。`*const` 不是优化，是这段代码写死的：`ptr_type`
以 `.is_const = true` 建出，只有内部的 `mut_ptr_type` 拿去 store。

另加了一条拒绝：`zirRef` 对 zfn 报 `cannot take address of zfn`（zfn 没有函数指针语义）。

## 上下文矩阵

| 写法 | 结果位置 / 路径 | AIR / 机器码形态 | 额外整块值 |
|---|---|---|---|
| `p.* = .{...}` / `obj = .{...}` | `.ptr`；`structInitExprPtr`/`arrayInitExprPtr` | 每个字段/元素 `field_ptr`/`elem_ptr` + store，直写目标 | 无 |
| `p.* = T{...}` / `obj = T{...}` | `.ptr`，typed init 不传播给字段 | 值构造（`aggregate_init`/`array_init`/`union_init`）+ coerce + store；Debug 常见 `alloca T` + `memcpy` | 一个完整聚合值 |
| `var x: T = .{...}` | typed alloc 的 `.ptr` | 逐字段/元素直写 `x` | 无 |
| `var x: T = T{...}` | typed alloc 的 `.ptr` | 值 + store 到 `x` | 一个完整聚合值 |
| `var x = .{...}`（无类型标注） | `.inferred_ptr` | 匿名值 + `store_to_inferred_ptr` | 一个匿名聚合值；类型是匿名 struct/tuple |
| `var x = T{...}`（无类型标注） | `.inferred_ptr` | T 值 + `store_to_inferred_ptr`；无字段指针 | 一个 T 值 |
| `const x: T = .{...}` | typed alloc 的 `.ptr` | 逐字段/元素直写 const 的存储 | 无 |
| `const x: T = T{...}` | `.ty` | const 绑定值；取地址时物化到 const 存储 | 纯值使用时无；取地址时一个 |
| `return .{...}` | `ret_ptr` 的 `.ptr` | 逐字段/元素写入 sret/返回槽 | 无 |
| `return T{...}` | `.coerced_ty` | 值 + store 到返回槽 | 一个完整聚合值（大结构体尤其明显） |
| `f(.{...})` / `f(T{...})` | `.coerced_ty`（参数类型） | 两者都是值；调用参数不传 pointer RL | 两者相同：参数值本身 |
| `p.* = @as(T, .{...})` | `.ty`；`@as` 截断指针 | 值 + store；与 `T{}` 相同 | 一个完整聚合值 |
| `&.{...}`（有期望指针类型） | `.ref_coerced_ty` | `struct_init_ref`/`array_init_ref`：Sema 分配对象 + 逐字段/元素 store（alloc 就是取址对象，不是临时值） | 无 |
| `&T{...}`（指针类型已知） | `.ref_coerced_ty` | typed init 只认精确 `.ref`，先造值再 `coerce_ptr_elem_ty` + `ref` 物化 | 一个完整聚合值 |
| `&T{...}`（`const p = &T{...}`，无指针类型标注） | 精确 `.ref` | `struct_init_ref` 的 alloc + 逐字段 store | 无 |
| `p.* = blk: { break :blk .{...}; }` | 块把 `.ptr` 转发给每条 break 操作数 | 逐字段/元素直写目标，与 `p.* = .{...}` 同形 | 无 |
| `p.* = blk: { break :blk T{...}; }` | 块转发 `.ptr`，typed init 忽略 | 值 + store | 一个完整聚合值 |
| `p.* = blk: { break :blk v; }`（`v` 是变量/参数） | 无 provider 消费指针，降级 `.ty` | 块产出值 + 一次 store（源对象独立，拷贝必需） | 无额外对象 |
| `p.* = blk: { if (c) break :blk a; break :blk b; }` | 同上，多条 break 合并 | 块合并值 + 一次 store | 一次合并 |
| `p.* = if (c) .{...} else .{...}` | 两臂各自 `.ptr` | 每臂逐字段/元素直写 | 无 |
| `p.* = if (c) T{...} else T{...}` | 两臂产出值 | 值 + 合并 + store | 一个 |
| `p.* = switch (k) { ... => .{...} }` | 每 prong 各自 `.ptr` | 每 prong 逐字段/元素直写 | 无 |
| `p.* = switch (k) { ... => T{...} }` | 每 prong 产出值 | 值 + `br` 合并 + 一次 store | 一个合并值（Debug 下每 prong 的临时值落栈） |
| `p.* = for (...) ... else .{...}` / `while` | break 操作数与 `else` 体共享 `.ptr` | 每条产生值的路径各自直写 | 无 |
| `&f()`（rvalue） | `.ref` → `analyzeRef` | `alloc T` + store + `bitcast(*const T)`，指针指向该槽 | 一个 T 值（物化） |
| `&x`（`var` 局部/字段/元素） | `.ref`，操作数是 place | 直接取该 place 的地址 | 无 |
| `&x`（`const` 局部） | `.ref` | const 局部要地址时被物化，结果 `*const T` | 一个（Debug 下） |
| `&f().field` / `&@as(T, x)` | `.ref` | 先物化整个 rvalue，再取字段/元素指针 | 一个 T |
| `if (f())` 的 `*p` 捕获 / `switch` prong | 操作数按 `.ref`，捕获用指针版 payload 指令 | optional/union 物化一次，`p: *const payload` | 一个 optional/union |
| `if (m)` 的 `*p` 捕获（`m` 是 `var` 或 `*?T` 的 `m.*`） | 同上，操作数是 place | `p` 直指 `m` 的 payload | 无 |

补充说明：

- 表中的 typed init 值构造以至少一个 runtime 字段为前提；全 comptime 字段时 typed init 走 Sema 常量
  路径。匿名 init 在 `.ptr` RL 上仍是逐字段/元素 store，即使字段全是常量（见性能节的 8 个常量字段
  用例）。
- 空 `.{}` 不展开字段，走 `struct_init_empty_result`（或 `struct_init_empty_ref_result`）的常量 store；`T{}` 的零字段
  同样在 Sema 常量路径。两者都没有整块聚合临时值。
- `f(...)` 的参数只有 result type，没有 result pointer；因此 `.{}`/`T{}` 都构造值。`f(&.{...})` 与
  `f(&T{...})` 不同，因为 `&` 会提供指针 RL，见矩阵最后几行。
- 嵌套时逐层看：`p.* = .{ .inner = .{...} }` 的内层也拿到字段指针；
  `p.* = .{ .inner = U{...} }` 的外层直写，但内层 `U{}` 仍是值 + store。反过来，
  `p.* = T{ .inner = .{...} }` 的内层 `.{}` 拿到的是 `.coerced_ty`，同样构造值；RL 只沿匿名 init
  链传播。
- 控制流的转发受 gating 控制：块/分支里没有任何 provider 消费结果指针时，`.ptr` 降级为 `.ty`，整条
  表达式按 rvalue 求值并在消费端写一次。此时拷贝的源通常是独立对象（变量、参数、调用结果），
  拷贝不可省。
- `switch` 的 prong、`if` 的两臂、循环的 break/else 各自是独立 provider：`.ptr` 形态下每条都写
  一遍目标，代码里也就有 N 段 store 序列。

## 语义差异

### 目标与初始化表达式重叠

```zig
const T = struct { a: u32, b: u32 };

fn viaAnon(p: *T) void { p.* = .{ .a = p.b, .b = p.a }; }
fn viaTyped(p: *T) void { p.* = T{ .a = p.b, .b = p.a }; }
```

从 `{1, 2}` 开始：

```text
anon  -> a=2 b=2
typed -> a=2 b=1
```

`.{}` 按源顺序逐字段写，等价于：

```zig
p.a = p.b;
p.b = p.a;
```

`T{}` 先把 `p.b`、`p.a` 两个旧值都求出来，再整体写入。数组/元组/向量同规则；langref 的 array swap
例子就是前者的失败案例。需要“快照后更新”时，用 `T{}`；需要“就地逐字段更新”时，用 `.{}`。

### 控制流里的逐字段写入

`.ptr` 被转发到每条产生值的路径，所以前一节的差异在控制流里逐路径成立：

```zig
const T = struct { a: u32, b: u32 };

fn viaAnonIf(p: *T, cond: bool) void {
    p.* = if (cond) .{ .a = p.b, .b = p.a } else .{ .a = 0, .b = 0 };
}
fn viaTypedIf(p: *T, cond: bool) void {
    p.* = if (cond) T{ .a = p.b, .b = p.a } else T{ .a = 0, .b = 0 };
}
```

`cond` 为真时，`viaAnonIf` 的 then 臂按字段次序就地更新（`a=2 b=2`），`viaTypedIf` 先取快照再整体写
（`a=2 b=1`）。错误/panic 同理：失败的那条 prong 里已经执行过的字段 store 留在目标上，`T{...}` 的
prong 一个字段都不写。循环的 `break` 与 `else` 是两条独立路径，各自遵守同一条规则。

### 错误 / panic 时的部分写入

```zig
fn mayFail() error{Boom}!u32 { return error.Boom; }

fn viaAnon(p: *T) !void { p.* = .{ .a = 111, .b = try mayFail() }; }
fn viaTyped(p: *T) !void { p.* = T{ .a = 111, .b = try mayFail() }; }
```

从 `{1, 2}` 开始，调用后用 `catch {}` 吞掉错误：

```text
anon after error: a=111 b=2
typed after error: a=1 b=2
```

`.{}` 的字段 store 在后续字段求值前已经发生；`T{}` 的初始化写入在错误路径上不会发生（字段表达式
自身的副作用除外）。需要事务式更新或错误后保持目标不变时，用 `T{}`。

### volatile / MMIO

langref 对 packed struct 的 MMIO 注释已经给出规则：对 volatile packed struct 逐字段访问不是原子的，
应该先构造完整值，再整体写。

```zig
const GpioRegister = packed struct(u8) {
    GPIO0: bool,
    GPIO1: bool,
    GPIO2: bool,
    GPIO3: bool,
    reserved: u4 = 0,
};

const gpio: *volatile GpioRegister = @ptrFromInt(0x0123);

gpio.* = .{ .GPIO0 = true, .GPIO1 = false, .GPIO2 = true, .GPIO3 = false };
gpio.* = GpioRegister{ .GPIO0 = true, .GPIO1 = false, .GPIO2 = true, .GPIO3 = false };
```

Debug 下实测：

- `.{...}`：5 次 `load` + 5 次 volatile `store`（含默认的 `reserved`），每个字段一次读-改-写；
- `GpioRegister{...}`：一条 volatile store。

对 MMIO 寄存器，前者不是“慢一点”，而是语义错误。`p.* = .{...}` 在普通 `*volatile T` 上同样是
逐字段 volatile 访问；需要一次整体写时，用 `T{}` 或先赋给一个普通值再整体 store。

### packed struct

普通结构体的 `.{}` 是 N 次字段 store；packed struct 的字段 store 往往是对 backing integer 的
读-改-写。Debug 下实测：

```zig
const P = packed struct { a: u3, b: u5, c: u8, d: u16 };

fn anon(p: *P, x: u8, y: u8) void {
    p.* = .{ .a = @intCast(x & 7), .b = @intCast(y & 31), .c = 7, .d = 1000 };
}

fn typed(p: *P, x: u8, y: u8) void {
    p.* = P{ .a = @intCast(x & 7), .b = @intCast(y & 31), .c = 7, .d = 1000 };
}
```

- `anon`：2 次 backing-integer 读-改-写（`a`/`b` 两个 bitfield）+ 4 次字段 store；
- `typed`：1 次 32-bit store，没有 RMW。

因此 `.{}` 的“零整块临时值”不等于“总是更快”。packed/bitfield 场景优先 `T{}`，除非确实需要
逐字段更新。

### 类型与 coercion

`obj = .{}` 的目标类型就是 `@TypeOf(obj)`，字段直接按目标字段类型 coercion；
`obj = T{}` 先按 `T` 的字段类型构造，再把整个 `T` coercion 到目标类型。两者只在 `T` 就是目标
类型（或 coercion 无差异）时等价；目标类型与 `T` 不同时，可能一个能编译、另一个不能，或者经过
不同的 coercion。

### 取地址：const 与生命周期

`@typeName(@TypeOf(&...))` 实测：

| 表达式 | 结果 |
|---|---|
| `&var local` | `*u32` |
| `&const local` | `*const u32` |
| `&f()` | `*const T` |
| `&f().a` | `*const u32` |
| `&@as(u32, 3)` | `*const u32` |

把它当可变指针用会立刻被拒：

```zig
fn wantsMutPtr(p: *S) void { p.a += 1; }

wantsMutPtr(&optval().?);   // error: expected type '*S', found '*const S'
                            // note: cast discards const qualifier
const q = &optval().?;
q.a = 1;                    // error: cannot assign to constant
if (optval()) |*p| p.a = 5; // error: cannot assign to constant（操作数是 rvalue）
```

`*p` 捕获的三种操作数（AIR 同源）：

| 操作数 | `p` 的类型 | 是否物化 |
|---|---|---|
| `optval()`（rvalue） | `*const S` | 是：`alloc ?S` + store，再 `optional_payload_ptr(*const S)` |
| `var m: ?S` 或 `m: *?S` 的 `m.*` | `*S` | 否：`optional_payload_ptr(*S, m)` 直指原变量 |
| `const cu: ?S` | `*const S` | 是：const 局部要地址时被物化 |

按值捕获与按指针捕获还有一份拷贝的差别：`|p|` 先取 payload 值，再 `&p` 会为这个值**另开一个槽**
（AIR：`optional_payload` → `alloc` → store），是两份对象；`|*p|` 只物化一次，直接指向那份
optional。

生命周期：物化的槽是函数帧里的一个 `alloc`，不是“到分号结束”的临时。实测一个 24 字节的
`return .{...}` 临时，在两个各用 512 字节栈的 `noinline` 调用之后仍读到原值（`1 2 3`）；但它仍是
本帧对象，返回它等于返回指向本帧的指针。

## 性能

### Debug

Debug 下 LLVM 基本不优化，typed init 的临时值会真实落栈。实测一个 32 字节的 `extern struct`：

- `p.* = .{...}`：4 条字段 store，直接写 `p`；
- `p.* = T{...}`：`alloca %T` + 4 条字段 store + `llvm.memcpy` 到 `p`。

甚至 4 字节的 struct，Debug 下也能看到 `alloca` + `memcpy`。`var x: T = T{...}` 会多一个
`alloca`；大结构体在 Debug 下栈占用接近翻倍。`return T{...}` 对大结构体还会同时占用 callee 的
临时槽和 caller 的 sret 缓冲区。

### ReleaseSafe / ReleaseFast / ReleaseSmall

简单、无别名、无 volatile 的情况下，LLVM 通常会把临时值优化掉。实测 `p.* = .{...}` 和
`p.* = T{...}` 在 ReleaseSafe/ReleaseFast/ReleaseSmall 下都变成等价的字段 store，没有 `memcpy`。

但这不是保证：

- 字段初始化表达式读取目标时，临时值是语义必需的，不能被消除；
- volatile / packed / MMIO 下不能合并；
- 临时值地址逃逸、字段取地址等情况下也可能保留；
- Debug 是默认构建模式，所以“开发时多一次拷贝”是常态。

### 全 comptime 字段

所有字段 comptime 已知时，Sema 走常量路径。Debug 下实测 8 个 `u64` 常量字段：

- `p.* = .{...}`：8 条常量 store；
- `p.* = T{...}`：一条 64 字节常量 `memcpy`。

这种情况下 `T{}` 反而可能更好。零字段/零大小类型则两条路都退化为常量/空操作，没有差别。

### 控制流：N 个 provider ⇒ N 段 store

RL 转发不引入中间对象，代价是按 provider 复制存储序列。32 字节 `extern struct`、字段全为运行期值
（探针见文末，`-ODebug` / `-OReleaseFast` 实测）：

| 写法 | Debug | ReleaseFast |
|---|---|---|
| `p.* = .{...}` | 4 条字段 store，无 `alloca %T` | 4 条字段 store |
| `p.* = T{...}` | `alloca %T` + 4 store + `memcpy` | 4 条字段 store（SROA 掉临时值） |
| `p.* = blk: { break :blk .{...}; }` | 与第 1 行相同 | 与第 1 行相同 |
| `p.* = blk: { break :blk T{...}; }` | `alloca %T` + 4 store + `memcpy` | 4 条字段 store |
| `p.* = if (c) .{...} else .{...}` | 每臂 4 条字段 store，无 `alloca %T` | 每臂 4 条字段 store |
| `p.* = switch (k) { ... => .{...} }` | 每 prong 4 条字段 store，无 `alloca %T` | 每 prong 4 条字段 store |
| `p.* = switch (k) { ... => T{...} }` | 每 prong `alloca %T` + `memcpy`（共 2 个临时值） | 仍保留 2 个 `alloca %T` + 一次 `memcpy` |
| `p.* = for/while ... else .{...}` | break 臂与 else 臂各自 4 条字段 store | 同左 |
| `p.* = blk: { break :blk v; }`（`v` 是参数） | 一次 32 字节 `memcpy` | 一次 `memcpy` |

最后一行是“值来自独立对象”的形态：块里没有消费指针的 provider，Sema 按值传递，LLVM 落成一次
`memcpy`；这一次拷贝是语义必需的（源对象还要存活，源与目标不重叠），RL 不承诺消除它。

`switch` + typed prong 在 ReleaseFast 下仍留着两个 `alloca %T` 和一次 `memcpy`（本轮口径的测量值，
属于后端未触发的合并机会，不应当作保证），比 `.{...}` 形态多一次整块拷贝：typed literal 放进
prong 时，那份临时值会被复制到每条路径。

### 取地址

`&rvalue` 在 Debug 下是 `alloc` + 一次整块 store；comptime 已知的操作数走 `uavRef`，连槽都没有。
Release* 下后端通常让 sret 目标直接落在该槽（与 `for (makeIt())` 的槽同形），简单无别名用例里
这次 store 会消失。`*p` 捕获对 place 操作数不物化，比按值捕获后再 `&` 少一份副本。

AIR 形态和语义差异在 AstGen/Sema 就固定；机器码里的临时值和 `memcpy` 在 Release* 下可能被 LLVM
消掉（简单无别名用例实测）。alias、volatile、packed 等情况下不会被消掉，语义差异始终在。

## 实践建议

- 目标位置明确时，默认用 `.{...}`，并给目标显式类型：`p.* = .{...}`、`obj = .{...}`、
  `var x: T = .{...}`、`return .{...}`。
- 需要逐层零中间值时，嵌套也用 `.{}`：`p.* = .{ .inner = .{...} }`。
- 控制流按同一规则写：`p.* = if (c) .{...} else .{...}`、`p.* = switch (k) { ... => .{...} }`、
  `p.* = for (...) ... else .{...}` 的每条路径都直接写目标；在 prong 或 `else` 里写 `T{...}` 会让
  整条表达式退化成“每路径造值 + 合并 + 一次整体写入”。
- 需要独立值、comptime 值、跨类型 coercion 时，用 `T{...}`。
- volatile / MMIO 目标：先构造完整值，再整体写；用 `T{...}` 或先把 `.{}` 赋给普通局部值，
  再写 volatile 目标。
- packed/bitfield：优先 `T{...}` 的一次 backing-integer store；`.{}` 可能产生多次 RMW。
- 需要“错误/panic 后目标不变”或“字段全部按旧值快照”时，用 `T{...}`。
- 想在赋值/初始化中零拷贝，不要写 `@as(T, .{...})`，也不要用无类型标注的 `var x = .{...}`；
  前者截断指针 RL，后者走 `.inferred_ptr`。
- `ZContext.init` 的推荐写法是 `self.* = .{ .a = ..., .b = ... }`；
  `self.* = T{...}` 会多一个临时值 + 拷贝。

## 常见误读

- **`var x: T = .{...}` 不走 `.inferred_ptr`。** 当前 `AstGen.varDecl` 在显式类型时创建 typed
  `alloc`/`alloc_mut` 并给 `.ptr`，匿名 init 直接逐字段写 `x`，零中间值。`.inferred_ptr` 的注释
  适用于 `var x = .{...}`（无类型标注），那种写法才需要“匿名初始化 + rvalue store”。
- **“块/分支表达式先把值算完整，再整体写成目标”**：`.ptr` 转发到位时不成立——`break` 操作数、
  各 prong、`else` 体各自写目标，块在 AIR 里没有聚合临时值。只有 `nodes_need_rl` 未置位（没有
  provider 消费指针）时才按值求值、在消费端写一次。
- **“`if`/`switch` 一定会合并出一个值”**：合并只发生在 provider 产出值时（typed literal、无 RL、
  指针不可用）；RLS 形态下每条路径直接写目标，没有合并。
- **“有 RL 就零拷贝”**：源是变量/参数/调用结果这类独立对象时，一次整体写入不可避免；RL 能省的是
  “为字面量先造一个对象”那一份。
- **“rvalue 没有地址，所以 `&f()` 非法、必须先绑一个 `var`”**：`&` 会为 rvalue 物化，合法；
  非法的是把结果当可变指针用（`*const` → `*T` 报 `cast discards const qualifier`）。
- **“指针捕获只能用在 `var` 上”**：rvalue 与 `const` 局部都能捕获，只是 `p: *const T`；写它触发
  `cannot assign to constant`。
- **“`*const` 表示只读存储”**：它只是“不要通过这个指针写”的契约，对象是普通帧内槽；`@constCast`
  能去掉 qualifier，但改的是那份临时副本（本仓禁止 `@constCast`）。
- **`&T{...}` 不是无条件 in-place。** 当前 `address_of` 在指针结果类型已知时给操作数
  `.ref_coerced_ty`，而 typed init 只对精确 `.ref` 走 `struct_init_ref`；所以
  `return &T{...}` / `const p: *const T = &T{...}` 在 32 字节用例的 Debug IR 中是两个 `alloca` +
  `memcpy`。`&.{...}`（有期望类型）才是直写；`const p = &T{...}`（不标注 `p` 的类型）才会走 `.ref`。

## 对本仓的影响

- `ZContext.init`：用 `self.* = .{...}` 时，`self` 是 `*@This()`，`assign` 把 `.ptr` 给 RHS，
  匿名 init 逐字段直写，零中间值。用 `self.* = T{...}` 则按 typed init 造值再 store，多一个完整
  聚合值的写入。正例见 `tests/spawn-ctx-init-runtime-arguments.zig`，同族还有
  `tests/spawn-ctx-init-self-reference.zig`、`tests/spawn-ctx-init-no-arguments.zig`。
- 无 `init` 路径：`zirZSpawn` 直接调 `sema.structInitEmpty`，`finishStructInit` 的全 comptime
  分支给出常量，pass 的 `emitSpawnCtx` 把它一次 store 进头的 ctx 字段（零尺寸 ctx 跳过 store）。不要为了
  让字段逐个初始化而把这个常量拆成对头字段的逐字段 store：头的 layout 只有 pass 掌握，让 Sema 生成该
  序列会把头布局知识漏进 Sema，而且一次常量块 store 已经足够好。
- `docs/z-guide.md` 的 init 段保留“`self.* = .{}` 零拷贝”的建议；本文是它的源码依据和边界条件。

## 复核锚点与最小复现

上游同步后，用函数名和注释锚点重定位：

```sh
grep -n 'Typed inits do not use RLS' lib/std/zig/AstGen.zig
grep -n 'fn structInitExprPtr' lib/std/zig/AstGen.zig
grep -n 'fn setBreakResultInfo' lib/std/zig/AstGen.zig
grep -n 'fn labeledBlockExpr' lib/std/zig/AstGen.zig
grep -n 'fn ifExpr' lib/std/zig/AstGen.zig
grep -n 'fn forExpr' lib/std/zig/AstGen.zig
grep -n 'fn whileExpr' lib/std/zig/AstGen.zig
grep -n 'fn analyzeRef' src/Sema.zig
grep -n 'Cast to the constant pointer type' src/Sema.zig
grep -n 'payload_is_ref' lib/std/zig/AstGen.zig
grep -n 'nodes_need_rl.contains(node)' lib/std/zig/AstGen.zig
grep -n 'address_of =>' lib/std/zig/AstGen.zig
grep -n 'Explicitly typed init does not participate in RLS' lib/std/zig/AstRlAnnotate.zig
grep -n 'fn finishStructInit' src/Sema.zig
grep -n 'fn structInitEmpty' src/Sema.zig
grep -rn 'fn emitSpawnCtx' src/z_lowering
grep -n 'typed initializers do not propagate result locations' doc/langref.html.in
```

若 `structInitExpr` 的 typed 分支开始接受 `.ref_coerced_ty`，`&T{}` 的两行需要重判。

最小 IR 复现：

```zig
const T = extern struct { a: u64, b: u64, c: u64, d: u64 };

export fn viaAnon(p: *T, x: u64) void {
    p.* = .{ .a = x, .b = x + 1, .c = x + 2, .d = x + 3 };
}

export fn viaTyped(p: *T, x: u64) void {
    p.* = T{ .a = x, .b = x + 1, .c = x + 2, .d = x + 3 };
}

// 控制流转发：两条一组，匿名 init 直写，typed init 造值再写。
export fn viaBlockAnon(p: *T, x: u64) void {
    p.* = blk: {
        break :blk .{ .a = x, .b = x + 1, .c = x + 2, .d = x + 3 };
    };
}
export fn viaBlockTyped(p: *T, x: u64) void {
    p.* = blk: {
        break :blk T{ .a = x, .b = x + 1, .c = x + 2, .d = x + 3 };
    };
}
export fn viaIfAnon(p: *T, x: u64, cond: bool) void {
    p.* = if (cond)
        .{ .a = x, .b = x + 1, .c = x + 2, .d = x + 3 }
    else
        .{ .a = x + 3, .b = x + 2, .c = x + 1, .d = x };
}
export fn viaSwitchAnon(p: *T, x: u64, k: u8) void {
    p.* = switch (k) {
        0 => .{ .a = x, .b = x + 1, .c = x + 2, .d = x + 3 },
        else => .{ .a = x + 3, .b = x + 2, .c = x + 1, .d = x },
    };
}
export fn viaSwitchTyped(p: *T, x: u64, k: u8) void {
    p.* = switch (k) {
        0 => T{ .a = x, .b = x + 1, .c = x + 2, .d = x + 3 },
        else => T{ .a = x + 3, .b = x + 2, .c = x + 1, .d = x },
    };
}
export fn viaForAnon(p: *T, x: u64, items: [*]const u64, len: usize) void {
    p.* = for (items[0..len]) |it| {
        if (it != 0) break .{ .a = it, .b = x + 1, .c = x + 2, .d = x + 3 };
    } else .{ .a = x, .b = x + 1, .c = x + 2, .d = x + 3 };
}
export fn viaWhileAnon(p: *T, x: u64, start: u32) void {
    var n = start;
    p.* = while (n > 0) : (n -= 1) {
        if (n > 1) break .{ .a = n, .b = x + 1, .c = x + 2, .d = x + 3 };
    } else .{ .a = x, .b = x + 1, .c = x + 2, .d = x + 3 };
}
```

把上面的最小复现保存到 `work/tmp/scratch/rl-probe/rl.zig`（目录不存在时先 `mkdir -p`），然后执行：

```sh
build/stage3/bin/zig build-obj -ODebug \
  -femit-llvm-ir="$PWD/work/tmp/scratch/rl-probe/rl.debug.ll" \
  -femit-bin="$PWD/work/tmp/scratch/rl-probe/rl.debug.o" \
  --cache-dir "$PWD/work/cache/local" --global-cache-dir "$PWD/work/cache/global" \
  work/tmp/scratch/rl-probe/rl.zig
```

在 `rl.debug.ll` 中对比 `viaAnon`/`viaTyped`：前者直接字段 store；后者出现 `alloca %T` +
`llvm.memcpy`。`viaBlockAnon`/`viaBlockTyped`、`viaIfAnon`、`viaSwitchAnon`/`viaSwitchTyped`、
`viaForAnon`、`viaWhileAnon` 是控制流转发的对照臂：匿名 init 一路直写，typed init 一路造值再写；
逐臂测量值见“控制流：N 个 provider ⇒ N 段 store”。改用 `-OReleaseSafe` 或 `-OReleaseFast` 再跑一次，
简单无别名用例（含单臂块、`if`、`for`/`while`）两者会合并，`switch` + typed prong 在本轮口径下
仍保留临时值与 `memcpy`；加入字段读取目标的 alias 用例、volatile 目标或 packed struct 后，差异会保留。
