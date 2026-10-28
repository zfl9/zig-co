# z_fn 形参支持审查：comptime 参数、零位运行期参数与帧槽错位

> **落档（2026-10-28）**：只读审查 + 修法提案。读的是本仓 fork 的 `Sema` / `Zcu.PerThread` /
> `z_lower` / `codegen/llvm` 实现，加 `tests-probe/` 下的 `zfn-param-*` 探针实测；**未改编译器源码
> 或构建配置**，探针已放入 `tests-probe/`。本文只作参考，不作判据；可执行项转正时按 `docs/README.md` 的层级更新
> `docs/open-issues.md`，语义契约以 `docs/z-spec.md` 为准。
>
> **基线**：仓 HEAD `dc2617cc`；stage3 指纹
> `0.15.2+ztask.f4d65b6be1da318af86d20517b2d199d308f54f185ea5d7e598503fd1e07cf3b`。
> 机器 x86-64，探针用 `work/zig-src/build/stage3/bin/zig build-exe` 编译运行。
> 下文按符号名描述；若落地前 HEAD 前进，按符号重新定位。
>
> **性质**：正确性缺陷记录 + 实施建议。本文不修改 spec；是否把某个结论写进 spec 或
> `open-issues.md`，见 §7。

---

## 0. 结论

1. **`comptime` 形参支持良好**，包括 `comptime N: usize`、`comptime T: type`，以及 `anytype`
   推出的 comptime 类型。实例化时冻结，实例的 `FuncType` 里没有它们；帧里没有槽，也没有
   store/load。`T` 本身是 `void`、`struct {}`、`[0]u8` 等零位类型时也正常。**设计正确，
   零运行期成本，接近最优。**
2. **运行期形参、但类型零位/单值**（`void`、`struct {}`、`[0]T`、单变体 `enum`/`union(enum)`，
   以及泛型或 `anytype` 实例化成这些）**当前不支持，而且不是干净拒绝**：
   - `void`、单变体 `enum`/`union`：编译期 ICE；
   - `struct {}`、`[0]u8`、泛型 `T`：静默算错；
   - 零位参数后面跟指针时：运行时空指针崩溃；
   - 站点还会向帧外写（越界 store）。
   这是**正确性缺陷**，不是“帧字节不够省”。
3. **根因是两条参数序列被当成了同一条**：
   - 站点侧（`emitSpawnFrame` / `emitChildCall`）按**声明运行期参数**的完整位置 `1 + arg_pos`
     写/读帧；
   - callee/帧布局侧（`Layout.init` / `splitBodyParams` / `BodyPrologue.rewriteStorage`）按
     **有 `.arg` 的参数**（即过滤掉单值参数后的子序列）`1 + slot_pos` 建槽/加载。
   中间出现一个单值参数，后面的参数整体错位。`assertPrologueSeeded` 只验证“站点写了它自己
   以为该写的槽”，不比较帧字段类型/上界，所以没有兜住。
4. **建议修法**：保持调用实参数组完整（它是 codegen 的 `ParamTypeIterator` 用来定位隐藏三元组的），
   但帧槽按 `typeHasOnePossibleValue` 过滤；站点和 callee 共用同一个谓词，站点用两个游标：
   `arg_pos`（实参位置）与 `slot_pos`（帧槽位置）。不需要改帧布局、不需要零宽占位槽。

**非目标**：本文不讨论普通参数“每个参数一个帧槽、未做首段寄存器/按需落帧”的性能优化；不讨论
全局单一 `Result`/`ResumeArg`；不讨论 `@typeInfo` 暴露隐藏 ABI 参数；不讨论 hook 禁止 comptime
形参。这些都是独立的、已知的设计取舍。

---

## 1. 术语与两条参数序列

### 1.1 声明运行期参数

对 body 分析时的 z_fn 实例：

```text
declared runtime params = FuncType.param_types[0 .. len - 3]
```

末尾三个是 AstGen 追加的隐藏参数（task / frame / result），`Type.actorAbiHiddenStart` 统一
扣掉。对泛型实例，`param_types` 已经由 Sema 过滤过 comptime 参数，所以这份列表只含**运行期**
参数——包括单值参数（如 `void`、`struct {}`）。

这份列表的用途：

- `@spawn` / `z_call` 的 arity 检查和实参 coercion；
- `CallSite.args` 与 `CallSite.param_tys` 的按位置配对；
- `emitSpawnFrame` / `emitChildCall` 读实参类型；
- codegen 的实参数组下标（见 §1.3）。

### 1.2 有槽参数

```text
stored params = declared runtime params where typeHasOnePossibleValue(ty) == null
```

`Zcu/PerThread.zig` 的 `analyzeFnBodyInner` 只给**运行期且不止一个可能值**的参数发 `.arg`；
单值参数直接把 ZIR 参数名绑到 `Air.internedToRef(opv)`。因此：

- body 里的 `.arg` 序列 == `stored params` 序列；
- `splitBodyParams` 按 `.arg` 数切出用户参数；
- `Layout.init` 按 `.arg` 的类型 `appendParam`，帧字段就是这份序列；
- `BodyPrologue.rewriteStorage` 按 `.arg` 顺序生成 `1 + param_idx` 的 `struct_field_ptr + load`。

换句话说：**帧槽列表和 callee 的加载列表都用 `stored params`，这是现状且是对的。**

### 1.3 当前消费者对照

| 消费者 | 使用的序列 | 下标含义 | 现状 |
|---|---|---|---|
| `Sema.analyzeCall` / `Sema.zirZSpawn` | 声明运行期参数 | 实参位置 | 正确 |
| `z_lower.decodeCallSite` | `args` + `param_tys` 完整配对 | 实参位置 | 正确 |
| `SpawnSite.decode` | `user_args` + `arg_tys` 完整列表 | 实参位置 | 正确 |
| `Layout.init` / `splitBodyParams` | `.arg` 序列 | 帧槽位置 | 正确 |
| `BodyPrologue.rewriteStorage` | `.arg` 序列 | 帧槽位置 | 正确 |
| `emitSpawnFrame` | **完整** `user_args`，却用 `1 + cursor` 当帧槽 | 实参位置被当成槽位置 | **错** |
| `emitChildCall` | **完整** `site.args`，却用 `1 + arg_pos` 当帧槽 | 实参位置被当成槽位置 | **错** |
| `assertPrologueSeeded` | 传 `args.len` 当 `param_count` | 要求字段 1..n 都有 store | **错**（参照物错了） |
| `codegen/llvm.zig` `ParamTypeIterator.nextCall` | 完整 call 实参数组 | 参数类型位置 | 正确，且要求数组**不能缩短** |

### 1.4 为什么调用实参数组不能缩短

`ParamTypeIterator` 从 `z_skip = param_types.len - 3` 开始读隐藏参数：

```zig
fn iterateParamTypes(object: *Object, pt: Zcu.PerThread, fn_info: InternPool.Key.FuncType) ParamTypeIterator {
    const z_skip = Type.actorAbiHiddenStart(fn_info.is_z_fn, fn_info.param_types.len);
    return .{ .zig_index = z_skip, ... };
}
```

`nextCall` 用 `args[it.zig_index]` 取值。如果为了过滤单值参数把用户实参从数组里删掉，隐藏三元组
会整体前移，task/frame/result 会被读成用户值。**所以正确修法不是“删实参”，而是“实参保持完整，
只跳过帧 store/load”。**

`appendChildCall` 目前写 `user_arg_refs.len + z_hidden_param_count` 个 ref，正是为了维持这套
位置；这一点不要改。

---

## 2. `comptime` 形参：支持良好

### 2.1 机制

`comptime` 形参没有被 z 方言另造一套表示，而是复用上游泛型实例化：

- `Sema.funcCommon` 计算 `comptime_bits` 与 `is_generic`；`comptime` 形参让函数成为泛型。
- `Sema.analyzeCall` 在实例化时按 `paramIsComptime` / `arg_ty.comptimeOnlySema` 过滤：
  comptime 实参进 `comptime_args`，运行期实参进 `runtime_args`，运行期参数类型进
  `runtime_param_tys`；随后 `getFuncInstance` 用这两份列表建实例。
- 所以**实例的 `FuncType.param_types` 不含 comptime 参数，`comptime_bits == 0`**；
  `z_lower.decodeCallSite` 的 `comptime_bits != 0` 分支在正常实例上不会触发。
- `Zcu.PerThread.analyzeFnBodyInner` 把 `comptime_args` 直接映射成
  `Air.internedToRef(comptime_arg)`；只有运行期参数才可能发 `.arg`。

结论：**z-pass 的帧布局、spawn 站点、z_call 子帧、prologue 参数加载完全看不见 comptime 形参**，
不需要任何特殊分支。

### 2.2 z 特有部分

z 只在实例化边界上加了 ActorRet/UserRet：

- 声明处把机器返回类型改写成 `ActorRet`（`func_return_override`）；
- 泛型实例出生时注册该实例的 UserRet/task 类型（`Sema.zig` 的 `zRecordUserRetTy`、
  `z_fn_user_ret_types` / `z_fn_task_types`）；
- 推断错误集用 analysis-only 影子实例，让上游原生的 IES 解析路径工作，同时运行时实例仍是
  ActorRet。

这部分确实复杂，但理由明确（`ActorRet` 与用户可见 UserRet 分离），且已有
`tests/zfn-inferred-errset-*` 钉子。它不属于本缺陷。

### 2.3 实测与代价

已有钉子覆盖：

- `tests/zfn-comptime-param-cross.zig`：`comptime` 值参数；
- `tests/multi-comptime-param-cross.zig`：type + 值 + 值，spawn 和 z_call 双路；
- `tests/zcall-generic-comptime-cross.zig`：泛型 z_fn 经 z_call；
- `tests/zfn-anytype-two-params-cross.zig`：anytype 多实例；
- `tests/generic-spawn-two-instances.zig`：同一模板两个实例；
- `tests/zfn-generic-*`：泛型返回类型、数组长度、slice 等。

本次补的探针：

- `comptime e: Empty, comptime v: void, comptime T: type` + 运行期 `x`：正常；
- 纯 comptime 参数的帧读数：`frame bytes: pc=1 params=0 ... total=1`。

**评价：**

- 分层正确：泛型实例化归 Sema/InternPool，z_lower 只处理单态实例，不引入第二套 comptime 机制；
- 运行期成本为零：无槽、无 store、无 load；
- 代价是单态化（代码体积）和全局单一 `Result`/`ResumeArg`（spec 决策，不是实现缺陷）；
- `ZTaskContext.init/on_finish` 禁止 `comptime` 形参是合理的：pass 只组装 call，不重读签名，
  必须有 Sema 侧的严格校验。六条 reject 钉子已经覆盖。

所以 **comptime 这一维可以认为“做到了最佳”**，至少没有明显的设计债。

---

## 3. 零位运行期参数：当前行为

### 3.1 最小复现

`Empty = struct {}`，首参零位：

```zig
const Empty = struct {};

z_fn f(e: Empty, x: u32) u32 {
    _ = @yield();
    _ = e;
    return x + 1;
}

// @spawn(f, .{ Empty{}, 10 })  -> done = 1（期望 11；x 读到 0）
```

`void` 首参：

```zig
z_fn f(v: void, x: u32) u32 {
    _ = @yield();
    _ = v;
    return x + 1;
}

// @spawn(f, .{ {}, 10 }) -> 编译期 ICE：
// llvm.zig: lowerValue: .void => unreachable
```

零位参数后跟指针：

```zig
z_fn deref(e: Empty, p: *u32) u32 {
    _ = @yield();
    _ = e;
    return p.*;
}

// @spawn(deref, .{ Empty{}, &value }) -> 运行时段错误，p 读到 null
```

泛型包装（最自然的失败形状）：

```zig
z_fn pack(comptime T: type, v: T, fallback: u32) u32 {
    _ = v;
    _ = @yield();
    return fallback;
}

// @spawn(pack, .{ Empty, Empty{}, 10 }) -> done = 0（期望 10）
// z_call pack(Empty, Empty{}, 10)        -> 0（期望 10）
```

### 3.2 探针读数

探针在 `tests-probe/`（`zfn-param-*`；运行 `./work/run-probe.sh zfn-param`；清单见 §9）。

| 形状 | 结果 |
|---|---|
| `f(v: void, x: u32)`，spawn | ICE `lowerValue(.void) unreachable` |
| `f(e: Empty, x: u32)`，spawn | `done = 1`（期望 11） |
| `f(e: Empty, p: *u32)`，spawn | 运行时段错误（`p == null`） |
| `f(a: u32, e: Empty, b: u32)` | `300`（期望 307；`b` 变 0） |
| `f(a: [0]u8, x: u32)` | `1`（期望 11） |
| `f(a: anytype, x: u32)`，传 `Empty{}` | `1`（期望 11） |
| `pack(comptime T: type, v: T, fallback: u32)`，`T = Empty`，z_call | `0`（期望 10） |
| 同上，spawn | `0`（期望 10） |
| `f(e: enum { only }, x: u32)` | ICE：LLVM `intType` 断言 `bits > 0` |
| `f(e: union(enum) { only: void }, x: u32)` | ICE：`lowerType(.u0_type)` |
| `f(x: u32, e: Empty)` | `11`（**碰巧**正确；零位参数在最后） |
| `f(comptime e: Empty, comptime v: void, comptime T: type, x: u32)` | 正常（comptime 路径无槽） |

### 3.3 IR 证据

`tests-probe/zfn-param-empty-spawn.zig`（`f(e: Empty, x: u32)` spawn）的 LLVM IR 里，帧类型是
`{ i8, [3 x i8], i32 }`：

```llvm
; frame = { i8, [3 x i8], i32 }
%32 = getelementptr ..., ptr %frame, i32 0, i32 2   ; x slot, never stored
%33 = getelementptr ..., ptr %frame, i64 1          ; one whole frame past
store i32 10, ptr %33
...
%9 = getelementptr ..., ptr %frame, i32 0, i32 2
%10 = load i32, ptr %9                              ; reads the never-written slot -> 0
```

解释：

- `%32` 是 `x` 的槽指针，但没有任何 store 写它；
- `%33` 是“声明位置 2”的字段指针，对只有两个字段的帧来说已经越界，`store i32 10` 是整个帧之后
  一个位置；
- callee 从字段 1（`x` 的槽）加载，读到的自然是未写值（DebugAllocator 零填充时为 0）。

### 3.4 严重性

- 合法程序被**静默算错**，不是编译错误；
- 零位参数后面跟指针时是**内存安全**问题（null 解引用/野指针）；
- 站点向帧外写，属于堆越界；
- `void`/单变体 `enum`/`union` 直接 ICE，属于编译器崩溃；
- 没有 Sema 拒绝，也不在 spec 的窄拒绝清单里；`tests/` 没有覆盖。

它违反了 spec 的目标“普通 `fn` 改成 `z_fn`、加 `@yield` 或 `z_call` 即可编译且运行正确”，也违反了
`failure-handling.md` 的“用户可写的形状必须干净拒绝，零静默错”。

**这是正确性缺陷，应优先于性能工作。**

---

## 4. 根因

### 4.1 `Zcu/PerThread.zig` 只给多值参数发 `.arg`

`analyzeFnBodyInner` 的核心逻辑：

```zig
const opt_opv = sema.typeHasOnePossibleValue(param_ty) ...
if (opt_opv) |opv| {
    gop.value_ptr.* = Air.internedToRef(opv.toIntern()); // single value: constant
    continue;                                            // no `.arg`
}
// only here is an `.arg` emitted
```

所以 `f(e: Empty, x: u32)` 的 body 里只有 `x` 的 `.arg`，没有 `e` 的。callee 侧不需要 `e` 的
load，因为 body 对 `e` 的引用已经被绑成 `Empty{}` 常量。

### 4.2 帧布局按 `.arg` 建槽

- `splitBodyParams` 数 `.arg`，切出 `params.user_args`；
- `Layout.init` 对 `user_args.items` 调 `frame.appendParam`；
- `BodyPrologue.rewriteStorage` 对每条 `.arg` 生成 `1 + param_idx` 的字段指针和 load。

这条链是自洽的：`.arg` 序列就是有槽参数序列。

### 4.3 站点按完整实参列表写槽

`emitSpawnFrame`：

```zig
for (site.user_args.items, 0..) |user_arg, cursor| {
    const arg_ty = site.arg_tys.items[cursor];
    const fp_idx = try writer.appendFieldPtr(..., z_frame_field_param_base + cursor);
    const arg_store_idx = try writer.appendStore(fp_idx.toRef(), user_arg);
    ...
}
```

`emitChildCall` 同样：

```zig
for (site.args.items, 0..) |arg_ref, arg_pos| {
    const param_ty = Type.fromInterned(site.param_tys.items[arg_pos]);
    const param_ptr = try writer.appendFieldPtr(..., z_frame_field_param_base + arg_pos);
    const param_store = try writer.appendStore(param_ptr.toRef(), arg_ref);
    ...
}
```

`cursor` / `arg_pos` 是**声明实参位置**，但被当成**帧槽位置**。当中间有单值参数时，二者不再相等：

```text
site field index   = 1 + declared_pos
callee field index = 1 + stored_pos
declared_pos == stored_pos only when no single-value param appears before it
```

### 4.4 `assertPrologueSeeded` 的盲区

spawn 和 child call 都调用：

```zig
assertPrologueSeeded(..., .{ .param_count = site.user_args.items.len }, "spawn", "frame");
assertPrologueSeeded(..., .{ .param_count = site.args.items.len }, "child call", "child frame");
```

`assertPrologueSeeded` 只检查：

- `pc` 字段有 store；
- 字段 `1 .. param_count` 各有一个 `store` / `store_safe` / `set_union_tag`。

它**不检查**：

- 该字段的索引是否在帧类型范围内；
- 该字段的声明类型是否与 store 的值/指针类型一致；
- 单值参数本来就不该有 store。

在 `f(e: Empty, x: u32)` 里，站点确实为字段 1 和字段 2 都生成了 store（字段 1 是零位 store，
字段 2 越界），所以断言通过。它验证的是“站点写了自己以为该写的槽”，而不是“站点写了帧类型真正
声明的槽”。这是参照物错误，不是断言强度不够。

### 4.5 为什么位置依赖

- `void`：无论首/中/末，站点都会 `store` 一个 `void` 值；`airStore` 把它交给
  `lowerValue(.void)`，直接 `unreachable`。
- `struct {}` / `[0]u8`：store/load 是零字节，不会立刻崩；但槽号已经错位，后面的参数读写到
  错误的字段。若后面没有参数，错位的槽落在帧外/body 槽上，零字节写没有可见效果，所以
  **末位碰巧正确**；若后面有 `u32`/`*u32`，就会算错或崩溃。
- 单变体 `enum`/`union`：tag 类型是 `u0`，站点 store 会触发 LLVM `intType(0)` 断言或
  `lowerType(.u0_type)` ICE；它们也是单值类型，本来就不该进帧。

---

## 5. 建议修法

### 5.1 不变量

把两条序列明确分开，并让站点和 callee 共用同一个谓词：

```text
declared runtime params (full)  = instance FuncType.param_types[0 .. len - 3]
stored params (frame slots)     = declared runtime params where typeHasOnePossibleValue(ty) == null
```

- 调用实参数组、`param_tys`、arity/type 检查：用 **declared** 序列，保持完整。
- 帧字段、store/load、prologue 参数加载、`assertPrologueSeeded.param_count`：用 **stored** 序列。
- 站点需要两个游标：
  - `arg_pos`：在 declared 序列中的位置，用于 `site.args[arg_pos]`、`site.param_tys[arg_pos]`、
    call 实参数组；
  - `slot_pos`：在 stored 序列中的位置，只在 `paramNeedsSlot` 为真时递增，用于
    `z_frame_field_param_base + slot_pos`。

### 5.2 代码改动清单

改动面：`work/zig-src/src/z_lower.zig`（站点、断言、helper）。`Zcu/PerThread.zig` 不改，
只作为谓词来源；测试面见 §6。以下按符号名：

1. **新增共享谓词**（`z_lower.zig`）

   ```zig
   fn paramNeedsSlot(sema: *Sema, ty: Type) Zcu.SemaError!bool {
       return (try sema.typeHasOnePossibleValue(ty)) == null;
   }
   ```

   用 `Sema.typeHasOnePossibleValue` 而不是 `abiSize == 0`，与 `PerThread.analyzeFnBodyInner`
   保持同一判据；这样未来出现“单值但非零尺寸”的类型也不会漂移。

2. **`SpawnSite` 增加 `param_tys`**

   目前 `SpawnSite` 只有 `user_args` + `arg_tys`，`arg_tys` 是从实参反推的。建议像 `CallSite`
   一样保存 callee 实例的完整 `param_tys`（`callee_info.param_types[0 .. len - 3]`），让站点有
   权威的声明参数类型，并可与 `arg_tys` 对账。

3. **`emitSpawnFrame`：跳过单值参数**

   - 遍历 `site.param_tys`（或 `site.arg_tys`）；
   - 若 `!try paramNeedsSlot(...)`：不生成 `struct_field_ptr`，不 store；
   - 否则：`field = z_frame_field_param_base + slot_pos`，store `site.user_args[arg_pos]`，
     `slot_pos += 1`；
   - 循环结束后 `slot_pos` 就是帧参数槽数。

4. **`emitChildCall`：store 循环同样处理**

   - 单值参数：不 store；
   - 多值参数：`field = 1 + slot_pos`，store `site.args[arg_pos]`，`slot_pos += 1`。

5. **`emitChildCall`：构造 call 实参时用单值常量**

   - 完整遍历 `site.param_tys`；
   - 单值参数：`call_args.append(Air.internedToRef(opv.toIntern()))`，不 load；
   - 多值参数：从 `1 + slot_pos` load，`call_args.append(load)`，`slot_pos += 1`；
   - `call_args` 长度必须等于 `site.param_tys.len`，`appendChildCall` 的三个隐藏参数位置不变。

6. **`assertPrologueSeeded`：改传槽数**

   - spawn：`.param_count = slot_pos`；
   - child call：`.param_count = slot_pos`；
   - 不再传 `site.user_args.items.len` / `site.args.items.len`。

7. **`Layout.init` / `splitBodyParams` / `BodyPrologue.rewriteStorage`：不改**

   它们已经使用 `.arg` 序列，也就是 stored 序列。`rewriteStorage` 的 `1 + param_idx` 继续正确。
   在 `emitPlan` / `Layout.init` 附近加一条结构检查：

   ```text
   params.user_args.len == count(stored declared params)
   ```

   其中 declared params 从实例 `FuncType.param_types[0 .. len - 3]` 取，用同一个
   `paramNeedsSlot` 过滤。这样 `.arg` 序列和帧槽序列一旦漂移就当场 `ice`，不会静默错位。

8. **`decodeCallSite` / `appendChildCall`：不改**

   `CallSite.args` 与 `param_tys` 仍按完整 declared 序列配对；`appendChildCall` 仍写完整长度。
   这是 codegen 的硬约束，见 §1.4。

### 5.3 站点伪代码

store 侧：

```zig
var slot_pos: u32 = 0;
for (site.param_tys, 0..) |param_ty_ip, arg_pos| {
    const param_ty = Type.fromInterned(param_ty_ip);
    if (!try paramNeedsSlot(sema, param_ty)) continue;

    const field = z_frame_field_param_base + slot_pos;
    const fp_idx = try writer.appendFieldPtr(
        Air.internedToRef((try naturalPtrType(pt, param_ty)).toIntern()),
        frame_typed_idx.toRef(),
        field,
    );
    const arg_store_idx = try writer.appendStore(fp_idx.toRef(), site.args[arg_pos]);
    out.appendSlice(gpa, &.{ fp_idx, arg_store_idx });
    slot_pos += 1;
}
assertPrologueSeeded(..., .{ .param_count = slot_pos }, ...);
```

reload 侧（z_call）：

```zig
var slot_pos: u32 = 0;
for (site.param_tys, 0..) |param_ty_ip, arg_pos| {
    const param_ty = Type.fromInterned(param_ty_ip);
    if (try paramNeedsSlot(sema, param_ty)) {
        const field = z_frame_field_param_base + slot_pos;
        const param_ptr = try writer.appendFieldPtr(
            Air.internedToRef((try naturalPtrType(pt, param_ty)).toIntern()),
            resume_typed.toRef(),
            field,
        );
        const param_load = try writer.appendLoad(
            Air.internedToRef(param_ty.toIntern()),
            param_ptr.toRef(),
        );
        arg_body.appendSlice(gpa, &.{ param_ptr, param_load });
        call_args.append(param_load.toRef());
        slot_pos += 1;
    } else {
        // The call-arg array keeps one position per declared param; codegen skips the
        // user prefix and the value is never emitted, so the single-value constant is
        // enough. Do not shorten the array: ParamTypeIterator locates the hidden
        // triple by param_types.len - 3.
        call_args.append(Air.internedToRef((try sema.typeHasOnePossibleValue(param_ty)).?.toIntern()));
    }
}
```

`emitSpawnFrame` 的 `site.user_args` 仍保持完整；它的首驱 call 不经过这段 reload。

### 5.4 断言加固

除了把 `param_count` 改成槽数，建议给 `assertPrologueSeeded` 加两层检查：

1. **上界**：`field_index < frame_ty.structFieldCount()`；
2. **类型**：字段指针的 child type 必须等于帧字段的声明类型（或 store 的 RHS 类型必须与字段
   类型一致）。

这两条能把“往越界字段/错误类型字段 store”从静默错码变成 `ice`。即使将来又出现参数序列漂移，
也会 fail-fast，而不是写出坏帧。

`PrologueSlots` 可以改成携带 `param_slots: []const struct { field: usize, ty: Type }`，或者
保留 `param_count` 但在调用处传 `frame_ty`。前者更直接。

### 5.5 不采用的替代方案

**（A）给每个声明参数建零宽占位槽，保持 `1 + declared_pos` 恒等映射。**

- 优点：站点不需要 `slot_pos`，字段下标与声明位置一致。
- 缺点：单变体 `enum`/`union` 的 tag 是 `u0`，把这种类型放进帧 tuple 仍可能触发
  `lowerType(.u0_type)` / `intType(0)` 的 ICE；零宽字段还可能抬高帧对齐，引入无意义的 padding。
- 结论：不如“过滤槽位 + 两个游标”小且稳。

**（B）在 Sema 直接拒绝零位运行期形参。**

- 优点：干净报错，不写坏帧。
- 缺点：这是新增语义拒绝，需要用户决策并写进 spec 的窄拒绝清单；而且会破坏
  `comptime T: type, v: T` 这种自然泛型包装（同一个模板对 `u32` 可用、对 `void`/`Empty` 被拒），
  与“普通 fn 改 z_fn 即可工作”的最小惊讶原则冲突。
- 结论：不推荐。若产品上决定拒绝，也必须先拿到用户裁定，再做 clean error + reject 钉子；
  但按当前 spec 的“窄拒绝清单之外一律不得拒”，支持是更一致的方向。

**（C）让 `PerThread` 给单值参数也发 `.arg`，把两条序列强行变成一条。**

- 优点：站点/布局代码不用改。
- 缺点：给零位参数引入不必要的帧槽、store、load；`void` 的 store 仍然非法，单变体 enum/union
  的 u0 类型仍会进帧。方向反了。
- 结论：不采用。

---

## 6. 测试与验收

### 6.1 测试矩阵

建议至少覆盖以下形状；正向用例全部放 `tests/`，如果决定拒绝则放 `tests-reject/` 并同步
`open-issues.md` / spec。

| # | 形状 | 路径 | 期望 |
|---|---|---|---|
| 1 | `f(v: void, x: u32)` | spawn | `x + 1` |
| 2 | `f(v: void, x: u32)` | z_call | `x + 1` |
| 3 | `f(e: Empty, x: u32)` | spawn | `x + 1` |
| 4 | `f(e: Empty, x: u32)` | z_call | `x + 1` |
| 5 | `f(a: u32, e: Empty, b: u32)` | spawn | `a * 100 + b` |
| 6 | `f(x: u32, e: Empty)` | spawn | `x + 1`（末位回归） |
| 7 | `f(e: Empty, p: *u32)` | spawn | `p.*`（内存安全） |
| 8 | `f(a: [0]u8, x: u32)` | spawn | `x + 1` |
| 9 | `f(e: enum { only }, x: u32)` | spawn | `x + 1` |
| 10 | `f(e: union(enum) { only: void }, x: u32)` | spawn | `x + 1` |
| 11 | `f(a: anytype, x: u32)` 传 `Empty{}` | spawn | `x + 1` |
| 12 | `pack(comptime T: type, v: T, fallback: u32)`，`T = Empty` | spawn | `fallback` |
| 13 | 同上 | z_call | `fallback` |
| 14 | `pack` 用 `T = void` / `enum { only }` / `union(enum) { only: void }` | spawn/z_call | `fallback` |
| 15 | `f(comptime e: Empty, comptime v: void, comptime T: type, x: u32)` | spawn | `x + 1`（comptime 回归） |
| 16 | 纯 comptime 参数 | spawn | 帧 `params=0`（debug log 或单测） |

### 6.2 关键用例代码

建议新增 `tests/zfn-zero-bit-param-cross.zig`，可以以这个骨架开始（该文件目前不存在）：

```zig
const std = @import("std");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

const Empty = struct {};
const One = enum { only };
const OneU = union(enum) { only: void };

z_fn headEmpty(e: Empty, x: u32) u32 { _ = @yield(); _ = e; return x + 1; }
z_fn headVoid(v: void, x: u32) u32 { _ = @yield(); _ = v; return x + 1; }
z_fn headEnum(e: One, x: u32) u32 { _ = @yield(); _ = e; return x + 1; }
z_fn headUnion(e: OneU, x: u32) u32 { _ = @yield(); _ = e; return x + 1; }
z_fn headArray(a: [0]u8, x: u32) u32 { _ = @yield(); _ = a; return x + 1; }
z_fn headPtr(e: Empty, p: *u32) u32 { _ = @yield(); _ = e; return p.*; }
z_fn headAny(a: anytype, x: u32) u32 { _ = @yield(); _ = a; return x + 1; }

z_fn pack(comptime T: type, v: T, fallback: u32) u32 {
    _ = v;
    _ = @yield();
    return fallback;
}

z_fn zcalls() u32 {
    var sum: u32 = 0;
    sum += z_call headEmpty(Empty{}, 10);
    sum += z_call headVoid({}, 20);
    sum += z_call headEnum(One.only, 30);
    sum += z_call headUnion(OneU{ .only = {} }, 40);
    sum += z_call headArray([0]u8{}, 50);
    sum += z_call pack(Empty, Empty{}, 60);
    // 11 + 21 + 31 + 41 + 51 + 60 = 215
    return sum;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const a = gpa.allocator();
    var value: u32 = 77;

    // spawn paths
    const t1 = try @spawn(a, headEmpty, .{ Empty{}, 10 });
    while (t1.state == .yielded) @resume(t1, .{});
    if (t1.state.done != 11) return error.EmptyHead;

    const t2 = try @spawn(a, headVoid, .{ {}, 20 });
    while (t2.state == .yielded) @resume(t2, .{});
    if (t2.state.done != 21) return error.VoidHead;

    const t3 = try @spawn(a, headEnum, .{ One.only, 30 });
    while (t3.state == .yielded) @resume(t3, .{});
    if (t3.state.done != 31) return error.EnumHead;

    const t4 = try @spawn(a, headUnion, .{ OneU{ .only = {} }, 40 });
    while (t4.state == .yielded) @resume(t4, .{});
    if (t4.state.done != 41) return error.UnionHead;

    const t5 = try @spawn(a, headArray, .{ [0]u8{}, 50 });
    while (t5.state == .yielded) @resume(t5, .{});
    if (t5.state.done != 51) return error.ArrayHead;

    const t6 = try @spawn(a, headPtr, .{ Empty{}, &value });
    while (t6.state == .yielded) @resume(t6, .{});
    if (t6.state.done != 77) return error.PtrHead;

    const t7 = try @spawn(a, headAny, .{ Empty{}, 70 });
    while (t7.state == .yielded) @resume(t7, .{});
    if (t7.state.done != 71) return error.AnyHead;

    const t8 = try @spawn(a, pack, .{ Empty, Empty{}, 60 });
    while (t8.state == .yielded) @resume(t8, .{});
    if (t8.state.done != 60) return error.PackSpawn;

    // z_call path
    const t9 = try @spawn(a, zcalls, .{});
    while (t9.state == .yielded) @resume(t9, .{});
    if (t9.state.done != 215) return error.ZCalls;
}
```


### 6.3 命令

单测：

```sh
./work/run-tests.sh zero-bit
```

探针矩阵（当前应看到 2 PASS / 7 RUNFAIL / 3 CRASH，修复后应全 PASS）：

```sh
./work/run-probe.sh zfn-param
```

全量：

```sh
./work/run-tests.sh
./work/run-reject.sh
./work/run-probe.sh
```

帧读数：

```sh
./zig build-exe tests/zfn-zero-bit-param-cross.zig \
  --cache-dir .zig-cache --global-cache-dir .zig-global-cache \
  --debug-log z_lower -femit-bin=work/tmp/zfn-zero-bit-param-cross \
  2>&1 | grep "frame bytes"
```

IR 复核（确认没有越界 GEP、没有 void store）：

```sh
./zig build-exe tests/zfn-zero-bit-param-cross.zig \
  --cache-dir .zig-cache --global-cache-dir .zig-global-cache \
  --verbose-llvm-ir -femit-bin=work/tmp/zfn-zero-bit-param-cross \
  2> work/tmp/zfn-zero-bit-param-cross.ir
grep -n "getelementptr.*i64 1\|store .*void\|load .*void" work/tmp/zfn-zero-bit-param-cross.ir
```

### 6.4 验收判据

- 新增正向用例全部 PASS，无 ICE、无静默错码、无越界写；
- `tests/` 全量保持 PASS，`tests-reject/` 保持 REJECT，不新增拒绝；
- 纯 comptime 参数的帧仍为 `params=0`；
- 多值参数的帧字节数与修复前一致（过滤只影响单值参数，不改变现有多值槽）；
- `assertPrologueSeeded` 的槽数来自 stored 参数，且能对越界/类型不符 store 报错；
- `--verbose-llvm-ir` 中不再出现“整个帧之后”的 GEP，也不再出现 void store/load。

---

## 7. 文档 / spec 跟进

1. **修正现有讨论档的结论**

   `docs/discussions/2026-10-28-zfn-user-params-and-frame-abi.md` §3 写：

   > “`void` 之类单值参数根本没有 `.arg`，既不进帧，也没有 store/load；`comptime` 参数同理。”

   前半句（没有 `.arg`）正确；后半句“没有 store/load”在**站点侧**不成立——`emitSpawnFrame` /
   `emitChildCall` 仍然按完整实参列表 store/load。该文 §4.1 的“逐参数 store”与此互相矛盾。
   按 `docs/README.md` 的“历史档不回改、需要澄清加 dated 注记”，建议在 §3 旁加一条
   2026-10-28 的注记，指向本文；不要直接改写原文结论。

2. **spec 补一句**

   `docs/z-spec.md` §5.2 第 2 步“store args → children.params 槽”和 §6.2“参数不可变”目前默认
   所有参数都有槽。建议补一句：

   > 只有 `typeHasOnePossibleValue` 为 null 的运行期参数才占 `params` 槽；单值参数不 store、
   > 不 load，其 body 引用是类型唯一值。

   这是对现有语义的澄清，不改变 ABI。

3. **`open-issues.md`**

   修复落地并验证后，按现有“已关闭问题判词”表的格式追加一行：症状 + 机制 + 回归钉子。
   不新造编号，不写过程史。

4. **`z-guide.md`**

   如果修复后零位运行期形参成为支持形状，可在“会被编译期拒绝的形状”之外补一句示例
   （`z_fn f(v: void)` 合法）。不放宽窄拒绝清单。

---

## 8. 待定问题

1. **`SpawnSite` 是否保存 `param_tys`？** 建议保存，和 `CallSite` 对称；否则站点只能用
   `arg_tys` 反推，类型对账弱一层。
2. **是否把帧的参数槽数发布到 `z_frame_ty_of` 旁边？** 目前该表只存 `Type`。如果要在站点侧
   断言 `slot_pos == 子帧 param_count`，需要一个槽数；或者由站点用同一谓词从 callee
   `param_types` 重算。两者都可行，选一个并在注释里写明单一来源。
3. **`paramNeedsSlot` 用 `Sema.typeHasOnePossibleValue` 还是 `Type.onePossibleValue`？**
   前者会解析字段类型，适合 Sema 侧；站点拿到的 `param_tys` 已经是解析后的类型，后者也可。
   建议统一封装在 `z_lower` 的一个 helper 里，避免两处写法漂移。
4. **是否加编译期单测？** 至少给 `paramNeedsSlot` / 槽数 helper 加一个 `test`，覆盖
   `void`、`struct {}`、`[0]u8`、单变体 enum/union、`u32`，并断言计数。端到端用例不能替代
   这个单测，因为它直接钉谓词本身。
5. **普通参数的首段 liveness 优化是否同期做？** 不做。本文只修正确性；普通参数的帧槽优化是
   另一个问题，别混进同一个改动。

---

## 9. 附录：探针清单与读数

探针已放进 `tests-probe/`（顶层，`zfn-param-` 前缀；不建子目录，因为 `run-probe.sh` 只扫
`tests-probe/*.zig`，子目录里的文件不会被矩阵执行）。用 `./work/run-probe.sh zfn-param` 复跑。

当前读数（2026-10-28，修复前）：

```text
pass=2 reject=0 compiled=0 runfail=7 timeout=0 crash=4 (total=13)
```

| 文件 | 形状 | 修复前 | 修复后期望 |
|---|---|---|---|
| `zfn-param-empty-spawn.zig` | `f(e: Empty, x)` spawn | RUNFAIL（done=1） | PASS（done=11） |
| `zfn-param-empty-zcall.zig` | `f(e: Empty, x)` z_call | RUNFAIL（done=1） | PASS（done=11） |
| `zfn-param-empty-middle.zig` | `f(a, e: Empty, b)` spawn | RUNFAIL（300） | PASS（307） |
| `zfn-param-empty-pointer.zig` | `f(e: Empty, p: *u32)` spawn | RUNFAIL（null 解引用） | PASS（77） |
| `zfn-param-void.zig` | `f(v: void, x)` spawn | CRASH `lowerValue(.void)` | PASS（11） |
| `zfn-param-void-zcall.zig` | `f(v: void, x)` z_call | CRASH `lowerValue(.void)` | PASS（11） |
| `zfn-param-single-value-enum.zig` | 单变体 enum 首参 | CRASH `intType` | PASS（11） |
| `zfn-param-single-value-union.zig` | 单变体 union 首参 | CRASH `lowerType(.u0_type)` | PASS（11） |
| `zfn-param-zero-array.zig` | `f(a: [0]u8, x)` spawn | RUNFAIL（1） | PASS（11） |
| `zfn-param-generic-zero-type.zig` | `pack(comptime T, v, fallback)` T=Empty，spawn+z_call | RUNFAIL（0） | PASS（10/20） |
| `zfn-param-anytype-zero.zig` | `f(a: anytype, x)` 传 `Empty{}` | RUNFAIL（1） | PASS（11） |
| `zfn-param-zero-bit-last.zig` | `f(x, e: Empty)` spawn | PASS（11，碰巧） | PASS（11，回归控制） |
| `zfn-param-comptime-zero.zig` | comptime 零位值/类型 + 运行期 `x` | PASS（42） | PASS（42，回归控制） |

复现模板：

```sh
./work/run-probe.sh zfn-param

# 单文件与 IR 复核
Z=work/zig-src/build/stage3/bin/zig
$Z build-exe tests-probe/zfn-param-empty-spawn.zig \
  --cache-dir .zig-cache --global-cache-dir .zig-global-cache \
  --verbose-llvm-ir -femit-bin=work/tmp/zfn-param-empty-spawn \
  2> work/tmp/zfn-param-empty-spawn.ir
```

修复落地后按 triage 流程处理：正向用例转进 `tests/`（带严格断言），控制用例可保留为探针或一并
转正；不要让这批已知失败探针长期留在 `tests-probe/`。
