# `.{}` 与 `T{}` 的拷贝差别：上游 result location 语义考据

> **落档（2026-09-25）**：为 `ztask_traits.init` 钩子（roadmap §17.37）做的上游源码调研。
> 结论对用户写 z 代码有长期指导意义，故独立成文而非埋进会话记录。
>
> **锚点口径**：行号对应本仓 `work/zig-src`（Zig 0.15.2 fork，树指纹 `1d3cb448…`）的**时点读数**，会随上游漂移。
> 每条证据同时给出**函数名锚点**（`grep -n 'fn finishStructInit' src/Sema.zig` 可重定位），行号仅供快速跳转。

## 1. 结论先行

| 写法 | AIR 形态 | 额外整块拷贝 |
|---|---|---|
| `x.* = .{ .a = v }` | 逐 `field_ptr` + `store`，直写目标 | **零** |
| `x.* = T{ .a = v }` | `aggregate_init` 造临时值，再 `store` | 一次 |
| `var x: T = .{ .a = v }` | 同上（`inferred_ptr` 分支自陈"followed by an rvalue store"） | 一次 |
| `var x: T = T{ .a = v }` | 同上 | 一次 |
| `&T{ .a = v }` | in-place（rl 为 `.ref` ⇒ `is_ref=true`） | **零** |

三条要点：

1. **差别在 AST/AIR 形态，与优化级别无关**。`.{}` 的 in-place 展开发生在 **AstGen 阶段**，Debug 与 ReleaseSmall 生成的
   AIR 完全相同。不存在"RLS 优化器会帮你省掉拷贝"这回事——省不省在语义层已经定了。
2. **`T{...}` 是被上游刻意排除在 RLS 之外的**，不是疏漏。源码有明文注释（见 §2.1）。
3. **`.{}` 也不是无条件零拷贝**：`var x: T = .{...}` 这类 inferred 目标同样只拿到"造值 + 拷入"（见 §2.3）。

## 2. 证据链

### 2.1 AstGen：typed init 走不到 result location（`AstGen.zig`，`structInitExpr` @ 1702）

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

带 `type_expr` 的初始化**先于 result location 分发**被截住：除 `.ref` 外一律 `rvalue(...)` 造值。
数组侧有同款注释（`AstGen.zig:1513`，`arrayInitExpr` 家族），可见这是**语言层面的统一取舍**而非 struct 专有。

### 2.2 AstGen：`.{}` 遇 pointer 目标时逐字段展开（`structInitExprPtr` @ 1962）

```zig
const field_ptr = try gz.addPlNode(.struct_init_field_ptr, field_init, Zir.Inst.Field{
    .lhs = struct_ptr_inst,
    .field_name_start = str_index,
});
_ = try expr(gz, scope, .{ .rl = .{ .ptr = .{ .inst = field_ptr } } }, field_init);
```

每个字段的值**直接以该字段的指针为 result location 求值** ⇒ Sema 只需产出 `field_ptr + store`。
**中途不存在聚合临时值**，因此没有东西可拷。

### 2.3 AstGen：inferred 目标拿不到字段指针（`structInitExpr` 的 `.inferred_ptr` 分支 @ 1876）

```zig
.inferred_ptr => {
    // We can't get field pointers of an untyped inferred alloc, so must perform a
    // standard anonymous initialization followed by an rvalue store.
    // See corresponding logic in arrayInitExpr.
    const struct_inst = try structInitExprAnon(gz, scope, node, struct_init);
    return rvalue(gz, ri, struct_inst, node);
},
```

`var x: T = .{...}` 走这里，注释自己承认有一次 rvalue store。

### 2.4 assign：所有赋值的 RHS 一律以 lvalue 指针为 rl（`assign` @ 3479）

```zig
const lvalue = try lvalExpr(gz, scope, lhs);
_ = try expr(gz, scope, .{ .rl = .{ .ptr = .{
    .inst = lvalue,
    .src_node = infix_node,
} } }, rhs);
```

这是 §2.2 的前提：`self.* = .{...}` 的 RHS 确实拿到 `.ptr`（`self.*` 的 lvalue）。

### 2.5 Sema：三条终局（`finishStructInit` @ `Sema.zig:20823`，`T{...}` 与 `struct_init_empty` 共用）

```zig
// (a) 全字段 comptime 已知 → 编译期常量，没有 aggregate 构造
const struct_val = try pt.aggregateValue(struct_ty, elems);        // :20922
return sema.addConstantMaybeRef(final_val.toIntern(), is_ref);      // :20925

// (b) is_ref → alloc + 逐字段 store（in-place）
const alloc = try block.addTy(.alloc, alloc_ty);                    // :20949
    try sema.storePtr(block, dest_src, field_ptr, field_init);     // :20954

// (c) 否则 → aggregate 值，由消费方拷
const struct_val = try block.addAggregateInit(struct_ty, field_inits); // :20965
```

`zirStructInit` @ 20657 与 `structInitAnon` @ 20980 各自也有同构的 (b)/(c) 两岔；差别只在
`zirStructInitAnon` 把 `is_ref` **硬编码为 `false`**（匿名 init 自身的 in-place 能力来自 §2.2 的 AstGen 展开，
不来自 Sema 这层）。

## 3. 对本仓的影响

### 3.1 无 `init` 路径：一次整块 store 已是最优

链路：`zirZSpawn` 用 `struct_init_empty` 造默认值 ⇒ `structInitEmpty` @ `Sema.zig:20556` ⇒
`finishStructInit` 的 (a) 岔（全字段默认值都是编译期常量）⇒ **AIR 里是一个常量** ⇒ pass 一次整块
`store`（`src/z_lower.zig:3639`，`appendStore(userdata_ptr, userdata_ref)`）。

**不要**改成让 Sema 生成"对 userdata 指针的逐字段 store"：
① 一次块拷比 N 次字段 store 快（ReleaseSmall 不做循环展开，memcpy 仍是一条调用/宽 store）；
② userdata 槽的地址只有 pass 掌握，让 Sema 生成该序列等于把**头布局知识漏进 Sema**，破坏既有分工，
且换来的代码更差。现状是分工与性能同时占优。

### 3.2 `init` 路径：推荐写法已在测试里钉住

`init` 是普通函数，用户写 `self.* = .{ .a = x }` 时按 §2.4 + §2.2 走 in-place，**零拷贝**；
写 `self.* = T{ .a = x }` 则按 §2.1 多一次 aggregate + 拷贝。`docs/z-guide.md` 的 init 段已写此提示，
正例见 `tests/spawn-userdata-init-runtime-args.zig`（该测试的 `self.* = .{ .total = …, .label_len = … }`
正是零拷贝形态）。

## 4. 复核方法

上游同步后若结论有疑，按下列锚点重定位（不依赖本文行号）：

```sh
grep -n 'Typed inits do not use RLS' lib/std/zig/AstGen.zig        # §2.1 注释仍在 ⇒ 结论未变
grep -n 'fn structInitExprPtr' lib/std/zig/AstGen.zig             # §2.2
grep -n 'untyped inferred alloc' lib/std/zig/AstGen.zig           # §2.3 注释
grep -n 'fn finishStructInit' src/Sema.zig                        # §2.5
```

若上述任一锚点消失或语义变化，本文的矩阵需重判——尤其是 `finishStructInit` 是否新增了
"typed init 也接受 pointer result location" 的岔路（那会让 §1 矩阵右列全部归零）。
