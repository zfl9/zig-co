# 类型查询 builtin 的值操作数

> 本文是**语言提案与设计记录**，不是判据：现行语义以 `doc/langref.html.in`、源码注释与
> `tests/type-query-value-operand.zig` 为准；上游触碰面记在 `docs/fork-divergence.md` 的
> “非 z 的语言面差异：类型查询 builtin 的值操作数”一节。
> 决策归属（用户裁定）：先调研记档为 2026-12-04；随后决定落地，并要求
> `fn f(x: anytype, comptime v: @FieldType(x, "v"))` 与 `fn f(x: anytype) @FieldType(x, "v")`
> 这类签名依赖也能写（2026-12-05）。这不是 z 方言扩展，与 `for` 迭代器协议同域。

## 0. 摘要

十个纯查询 builtin 的第一个操作数可以**是类型，也可以是值**：

| builtin | 类型操作数 | 值操作数 |
|---|---|---|
| `@typeInfo` | `@typeInfo(T)` | `@typeInfo(x)` = `@typeInfo(@TypeOf(x))` |
| `@sizeOf` | `@sizeOf(T)` | `@sizeOf(x)` = `@sizeOf(@TypeOf(x))` |
| `@bitSizeOf` | `@bitSizeOf(T)` | 同上 |
| `@alignOf` | `@alignOf(T)` | 同上 |
| `@typeName` | `@typeName(T)` | 同上 |
| `@FieldType` | `@FieldType(T, "f")` | `@FieldType(x, "f")` = `@FieldType(@TypeOf(x), "f")` |
| `@hasField` | `@hasField(T, "f")` | `@hasField(x, "f")` = `@hasField(@TypeOf(x), "f")` |
| `@hasDecl` | `@hasDecl(T, "d")` | `@hasDecl(x, "d")` = `@hasDecl(@TypeOf(x), "d")` |
| `@offsetOf` | `@offsetOf(T, "f")` | `@offsetOf(x, "f")` = `@offsetOf(@TypeOf(x), "f")` |
| `@bitOffsetOf` | `@bitOffsetOf(T, "f")` | `@bitOffsetOf(x, "f")` = `@bitOffsetOf(@TypeOf(x), "f")` |

判据只有一条：**操作数是 type 值时问它表示的类型；否则问该值的静态类型**，等价于在调用点手写
`@TypeOf(value)`。第二参数（字段名／decl 名）不变。

## 1. 为什么不是简单地在调用者块里求值

直觉方案是把操作数按 `.rl = .none` 求值，Sema 取 `sema.typeOf`。它有两个反例，都来自
“结果只依赖类型、不依赖值”：

```zig
fn array_len(x: anytype) usize {
    const bytes: [@sizeOf(x)]u8 = undefined; // comptime 上下文 + 运行期值
    return bytes.len;
}

fn f(x: anytype) @FieldType(x, "v") {       // 签名依赖：类型表达式在 comptime 上下文求值
    return x.v;
}
```

签名与数组长度都是 comptime 上下文；运行期参数 `x` 在那里不可求值（实测：`fn f(x: u32) [x]u8`
报 “unable to evaluate comptime expression”）。`@TypeOf(x)` 却可以，因为它在 type-only 块里只分析
操作数、丢掉指令。因此值操作数必须走同一条路：**只分析类型，不求值**。

另外，普通求值会执行操作数：`@sizeOf(f())` 会调用 `f`，而 `@sizeOf(@TypeOf(f()))` 不会；等价性
要求前者也不调用。

## 2. 实现

### 2.1 新 ZIR tag `type_query`

`typeof_builtin` 的 payload 形状被复用：`pl_node` + `Zir.Inst.Block{body_len}`，体内是操作数
表达式与一个 `break_inline`。AstGen 的 `typeQueryOperand` 负责包这个块（`typeOnlyOperand` 负责
游标），十个 builtin 都通过它取操作数；`@typeName` 原本就走 `.rl = .none`，现在也换成同一个块。

### 2.2 Sema 的两步

`zirTypeQuery` 在 `is_typeof` 子块里 `resolveInlineBody`，然后：

- `sema.typeOf(operand).isGenericPoison()` → 返回 poison，交给 consumer 报错；
- 静态类型是 `type` → `analyzeAsType(&type_query_block, operand_src, operand)`，得到它表示的类型；
- 否则直接取静态类型。

返回值是 interned 的 type 引用，十个 handler 用 `resolveTypeQueryOperand` 取它；该函数把
`resolveTypeOrPoison` 的 `null` 转成 `operand of @x has an unknown type`，不经过
`resolveType` 的 `.?` unwrap。普通 `comptime T: type` 形参不经过这条路径。

### 2.3 源码游标

type-only 分析可能不在源码顺序上：`var x: [len]u8 align(A)` 的 `align` 先于类型分析，游标已经
到 `A` 之后，而 `len` 里的字段访问在其之前。`AstGen.typeOnlyOperand` 在分析前把游标精确定位到
操作数首 token（`rewindSourceCursor` 反向扫描重算 line/column），分析后 `restoreSourceCursor`
还原；这样操作数内部（包括其中声明的函数体）的行号归属正常，外层继续用原来的游标。

### 2.4 分析不是执行

`@TypeOf` 的 type-only 块只保证“不生成运行期代码”，不保证“不分析被引用的声明”。操作数是
`f()` 时，Sema 必须分析该调用（解析 callee、检查实参、取返回类型），因此 `f` 的 body 会被分析：
body 里的 `@compileError` 在 `@sizeOf(f())` 与 `@sizeOf(@TypeOf(f()))` 下同样触发（baseline
`build/zig2` 对后者也如此），但调用指令不落地、运行期不执行。把这一条写清楚，是因为“未被求值”
容易被读成“body 不被分析”；`@sizeOf(&f)` 连取函数值都会触发 body 分析，这属于 Zig 的函数引用
语义，不是本次新路径。类型操作数是另一回事：它必须 comptime 求值到它表示的类型，
`@sizeOf(getType())` 因此是 4，而 `@sizeOf(@TypeOf(getType()))` 是 `@sizeOf(type)`（当前为 0）。

### 2.5 没有放宽的边界

- 不解引用：指针值问的是指针类型，`@sizeOf(p)` 不是 `@sizeOf(p.*)`。
- 不做 peer type coercion / optional / error union 拆包：`@hasField(?S, "f")` 与
  `@hasField(@TypeOf(optional_value), "f")` 一样失败。
- enum literal 保持 `enum_literal`（`@typeInfo(.a) == .enum_literal`），不按上下文推断成某个 enum。
- 普通 `comptime T: type` 形参仍只收类型：`struct_init_passed_to_type_param.zig` 继续拒绝。
- `@TypeOf` 本身、`@field`、`@as` 等 cast 族不在本次范围。

## 3. 诊断

- 未知类型（generic poison）：`operand of @sizeOf has an unknown type`，位置指第一个实参。
  这道报错替代了 `resolveType` 在 poison 上的 unwrap panic；`tests-reject/rej-type-query-generic-poison.zig`
  钉住该形状的 verdict 是 REJECT 而不是 CRASH。
- 类型不支持查询：沿用各 handler 原有报文（例如 `no size available for type 'fn () void'`），位置
  现在指第一个实参而不是整个调用。

## 4. 验收

`tests/type-query-value-operand.zig` 覆盖：

- 十个值形式与 `@TypeOf` 包裹形式逐项对拍；
- 类型操作数的旧语义：`const T: type = u32; @sizeOf(T) == 4`，不是 `@sizeOf(type)`；
- comptime 计算出的类型操作数：`@sizeOf(getType()) == 4`，而 `@sizeOf(@TypeOf(getType())) == @sizeOf(type)`；
- 指针、enum 值、enum literal 不被转换；
- comptime 容器（tuple）问的是容器类型；
- comptime 上下文里的运行期值（`[ @sizeOf(value) ]u8`）；
- 操作数不被求值（`@sizeOf(touch())` 不增加计数），调用实参也不被求值（`@sizeOf(wrap(touch()))`）；
- 未初始化的值不被读取（`const v: u32 = undefined; @sizeOf(v)`）；
- 两个签名依赖形状：`comptime v: @FieldType(value, "v")` 与返回类型 `@FieldType(value, "v")`。

门：`zir-lockstep`、`air-data`（不动 AIR）、`pub-visibility`、`unused-decls`、`test-scope`、
`test-registration` 保持绿。
