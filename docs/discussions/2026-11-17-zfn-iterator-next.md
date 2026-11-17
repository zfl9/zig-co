# 可挂起的 `next`：`zfn` 迭代器设计与实现方案

> 记录日期 2026-11-17。本文是**提案与实现指南，不作判据**：现行行为以源码为准。
> 主题是 iter 分支的迭代器协议，不并入 z 语料；与 z ABI 的接触面按 `docs/fork-divergence.md` §2A 登记。
> 基线：`iter` 分支的迭代器 v1；本文不改变 v1 语义，只定义 `next` 为 `zfn` 时的扩展。

## 0. 结论

1. `for` 支持 `next` 为 `zfn`：`for_cond` 不再发普通 `.call`，而是复用现有的 `.z_call` z 指令，
   站点锚点、子帧、结果位置与 cancel cleanup 全部由既有 lowering 提供。
2. **`z_lowering.zig` 不需要改**：它已经能处理“循环体内/条件内的 zcall 站点”，每个站点一个
   孩子帧、跨迭代复用。2026-11-17 的两个探针已证实这个基础形状：
   `tests-probe/zcall-loop-reuse.zig` 与 `tests-probe/zcall-while-condition.zig`，均 PASS。
3. 消费者（包含 `for` 的那个函数）必须是 **compositor**（不含 `@yield`）；`next` 本身可以是
   leaf（`@yield`）或 compositor（用 zcall 等 I/O leaf）。需要“每处理一条消息让出一次”的写法时，
   在循环体里 `zcall` 一个 leaf，而不是在消费者里直接 `@yield`。
4. 需要一次**分类规则的小扩展**（待用户确认）：`for` 的非 range 操作数按“潜在挂起点”计入
   zfn 分类，否则只含隐式 `next` zcall 的 zfn 会被 AstGen 的“必须含 zcall 或 @yield”挡下。
   具体见 §3.6 与 §8。

## 1. 动因：控制反转

回调式 I/O 把控制权交给 I/O 层：`on_readable` 收到一段字节，解析器必须保存“TLV 帧解析到一半”
的全部状态并返回事件循环；要产出一条完整消息，只能把解析器写成显式状态机。`for` 的
`next` 是协程调用，解析循环的中间状态留在 `next` 自己的帧里，`for` 在**消息粒度**驱动：

```zig
const MsgIter = struct {
    conn: *Conn,
    buf: [4096]u8 = undefined,
    end: usize = 0,

    // next 是 compositor：读不够一个 TLV 帧就 zcall 读 I/O（leaf 在那里 @yield）。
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
```

消费者只看见完整的 `Msg`：

```zig
zfn session(ctx: *Ctx) Result {
    var it = MsgIter{ .conn = ctx.conn };
    for (&it) |msg| {
        _ = zcall handle(ctx, msg); // handle 可以是 leaf，在需要让出时 @yield
    }
}
```

这正是“回调无法生效”的补集：协程把 `next` 内部的等待变成一次可恢复的挂起，调用方仍然保持
顺序代码的形状。

## 2. 现有基础

### 2.1 v1 的拒绝点

`src/Sema.zig` 的 `analyzeForIteratorNext` 在 `fn_ty.isZFn(zcu)` 时直接报
`iterator 'next' cannot be a zfn`；`zirForCond` 走 `analyzeCall(..., .call)`。除此之外，
v1 已经把 `next` 的签名、接收者、payload 槽和所有权都放在 `ForIterator` 状态里，扩展点是局部的。

### 2.2 `.z_call` 已经具备的机制

- `expandZCall` 分析内层 `.call`（`operation = .z_call`，隐藏参数补 undef），把它从 block 流里剪掉，
  留下外层 `.z_call` z 指令；外层类型是 callee 的 UserRet。
- `emitChildCall` 每次进入站点：写孩子帧 `pc = 0`、写全部用户形参；`continuation_label` 是恢复点；
  callee 完成后走 cancel guard，再回到 continuation。孩子帧按站点分配在 caller 帧里。
- 结果位置由 `CallResultTarget` 决定；cancel cleanup 由 `Air.ZCall.cleanup_{off,len}` 指向
  `air_extra` 中的成员范围，lowering 已经会把它拼到站点的 cancel 臂上。
- 因此“同一站点跨迭代复用”不需要新机制：上一轮 callee 已完成，下一轮 setup 重写 `pc` 和参数。

### 2.3 探针读数

2026-11-17，本树 stage3，Debug：

| 探针 | 形状 | 读数 |
|---|---|---|
| `zcall-loop-reuse.zig` | `while` 体内每轮 `zcall` 一个 `@yield` 一次的孩子 | PASS，3 次调用，值 6 |
| `zcall-while-condition.zig` | `while (zcall step())`，站点在条件体里 | PASS，3 次调用，2 轮 body |

两者是 `for_cond` 的直接类比：条件体的 zcall 恢复后继续走到 `condbr`/`is_non_null`，
和 `while` 条件一样。

## 3. 语义

### 3.1 协议与签名

`next` 为 `zfn` 时，其余规则与 v1 相同：

- 接收者仍是 `Self`、`*Self`、`*const Self`；接收者分类用**用户形参**，隐藏的 task/frame/result
  三个参数不算。
- `next` 必须是非泛型、非 `pub` 规则不变、返回 optional；`!?T` 仍拒绝；`Self` 复制诊断不变。
- `next` 的 UserRet（`?T`）不是机器返回类型：`FuncType.return_type` 是 `DriveStatus`，
  for 侧必须经 `zUserRetTypeOfCallee` 取用户返回类型，payload 槽类型从它取 `optionalChild`。
- `next` zfn 的声明类型包含 3 个隐藏参数；`params.len` 是 4，用户形参数是
  `Type.zAbiHiddenStart(true, params.len)`。

### 3.2 消费者必须是 compositor

隐式 `next` 调用是一条 `zcall`，而 zfn 的 `zcall`/`@yield` 互斥是词法分类。因此：

- `for (zfn 迭代器)` 所在函数必须是 zfn，且不能含 `@yield`（compositor）。
- 普通 `fn` 里出现这种循环：拒绝。普通函数不能调用 zfn，且没有任务/帧 ABI。
- leaf zfn（含 `@yield`）里出现这种循环：拒绝“zfn cannot mix zcall and @yield”。
- `next` 在 `comptime` 上下文、`defer`/`errdefer` 体内：拒绝，与显式 `zcall` 的规则一致。
- 普通迭代器（`next` 是普通 fn）在任何上下文里的行为完全不变；leaf zfn 里的普通 `next`
  仍有 `tests/iterator-zfn-suspend.zig` 覆盖。

需要“循环体让出”的消费者：把让出放进循环体里的 leaf，用 `zcall` 调用它：

```zig
zfn session() Result {
    var it = ...;
    for (&it) |msg| {
        const n = zcall handle_msg(msg); // handle_msg 是 leaf，可 @yield
        _ = n;
    }
}
```

### 3.3 取消

取消发生在 `next` 的内部时，callee 在 `canceling` 下清理并返回；`.z_call` 的 done 路径先查
`TaskHead.canceling`，命中就跳 cleanup/done，**不执行 continuation**。因此隐式站点不会：

- 把没投递的 `?T` 写进 payload 槽；
- 进入循环体或执行 `for ... else`；
- 再次调用 `next`。

站点自己的 cancel cleanup 必须是“`for` 条件处仍然存活的 plain defer”。这正是 §4.1 的
`ForCond.cleanup` 范围；`errdefer` 不跑，与显式 zcall 一致。

### 3.4 调用次数与驱动次数

- `next` 的逻辑调用次数仍是 N+1（N 个元素 + 终止的 null），`break` 不再调用。
- 一次逻辑调用可能经历多次 drive（`next` 内部挂起/恢复）；用户可见的是调用次数，不是 drive 次数。
- `continue` 回到条件，下一次迭代重新进入站点；孩子帧复用，`pc`/参数由 setup 重写。

### 3.5 所有权与帧提升

不变：临时值由循环拥有（mutable temp），`&it`/指针是借用，可变局部 + `*Self` 仍拒绝复制。
新路径的存储后果：

- `for (&it)` 的 `it` 地址经 zcall 参数进入孩子帧；跨挂起后 callee 仍会通过该指针读写，
  所以 `it` 必须提升进 caller 帧（`LocalAddress.useRole(.z_call) = .escape` 的既有判据）。
- 循环拥有的迭代器临时槽与 payload 槽跨条件站点的挂起；局部提升/`spill` 按既有跨挂起判据处理。
- payload 槽写于 zcall 的 continuation、读于 body；若 body 里还有 zcall，按普通跨挂起值处理。

### 3.6 分类：`for` 操作数按潜在挂起点计入

现状（`docs/z-spec.md` §1.1）：zfn 必须含 `zcall` 或 `@yield`；两者都无 → 编译错。
隐式 `next` zcall 在 AstGen 里不可见（它不知道操作数类型），所以一个只有
`for (&it) |msg| ...` 的 compositor 会被误判为空 zfn。

提案（待用户确认）：`for` 的**非 range 操作数**是潜在迭代器，AstGen 在 zfn 内遇到它时置
`ZFnScope.has_for_operand`，并把“无 z 元素”的拒绝条件改为：

```text
!has_yield && !has_call && !has_for_operand
```

后果：

- 只含 `for (zfn 迭代器)` 的 zfn 合法；Sema 在 `zirForCond` 发出真正的 zcall。
- 只含 `for (普通迭代器)` 的 zfn 也合法，它会在首驱同步完成（没有挂起点）。这是对“无 z 元素
  无意义”规则的**窄放松**，换来自然的生成器写法；若要保留严格规则，替代方案是要求用户额外写一条
  显式 zcall（本文不推荐）。
- leaf 分类不变：含 `@yield` 的 zfn 仍是 leaf；若它同时含隐式 next zcall，Sema 在 `zirForCond`
  或后续 `zirZYield` 处报混用。
- 普通 `fn` 不受影响；`for` 的 range 操作数也不置位。

### 3.7 与 v1 相同的边界

多操作数限制、`|*x|` 拒绝、`inline for` 拒绝、`for (it, 0..)` 计数、`else`/`break`/标签、
comptime-only 检查都不变。`next` 返回 `?*T` 时 `|x|` 已是指针；`?E!T` 的 payload 仍由 body 处理。

## 4. 实现设计

### 4.1 ZIR 与 AstGen

`for_cond` 目前用 `Zir.Inst.MultiOp`（只有 `operands_len`）。新增专用 extra 结构：

```zig
pub const ForCond = struct {
    operands_len: u32,
    cleanup_index: u32,
    cleanup_len: u32,
};
```

- refs 仍紧跟在结构体之后，`sema.code.refSlice(extra.end, operands_len)`。
- `Zir.Inst.Tag.for_cond` 仍映射到 `pl_node`，不新增 `Data`/`FieldEnum` 成员（锁步表不变）。
- `print_zir.zig` 增加 `writePlNodeForCond`，打印 refs 与 cleanup body。

AstGen：

- 把 `emitZDeferCleanup` 拆成 `cloneZDefers(gz, scope) !?BodyRange` 与
  `emitZDeferCleanup`（后者保留 `.z_defer_cleanup` 指令）。`cloneZDefers` 只生成 body 并写
  `astgen.extra`，返回 `{index, len}`。
- `forExpr` 在构造 `for_cond` 前，若当前 zfn（`zFnScopeTop().is_zfn`）且尚未出现过
  `@yield`，调用 `cloneZDefers(cond_scope, scope)`，把范围放进 `ForCond`。没有 live plain defer
  时范围为 0，不产生 ZIR 体。
- 同处对非 range 操作数置 `has_for_operand = true`；函数尾部“必须含 zcall 或 @yield”的检查
  按 §3.6 放宽。
- 保留 `.z_defer_cleanup` 指令给显式 zcall；隐式站点不再需要它，也不会把锚点写乱。

### 4.2 Sema

`analyzeForIteratorNext` 增加 zfn 分支：

- 先拒 comptime（`block.isComptime()`）、再拒泛型（UserRet 尚未注册，不能安全取）。
- 用户形参数 = `Type.zAbiHiddenStart(true, param_types.len)`；必须为 1。
- 接收者仍是 `param_types[0]`。
- `ret_ty = sema.zUserRetTypeOfCallee(block, decl_src, decl.value)`；后续 optional / payload /
  `!?T` note 与普通 fn 相同。
- `ForIterator` 保存 `next_fn`、`next_fn_ty`（含隐藏参数的声明类型）、payload 槽与接收者；
  不需要新的 AIR 信息。

`zirForCond` 的迭代器分支：

```zig
if (it.next_fn_ty.isZFn(zcu)) {
    // 1) 消费者资格：func_index 的函数类型 isZFn；否则报“需要在 zfn 内”。
    // 2) block.isComptime() -> 拒。
    // 3) z_in_defer -> 拒。
    // 4) saw_z_yield -> 报混用（note 指向 @yield）。
    // 5) 组 args：receiver + 3 个隐藏参数的 typed undef。
    // 6) checkCallArgumentCount(..., 1 + z_hidden_param_count, false)。
    // 7) expandZCall(.resolved, args_len = 1, ensure_result_used = false, dbg = null)。
    // 8) 若 ForCond.cleanup_len != 0：attachZCallCleanup(z_inst, body)。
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
  显式 caller 传 `inst - 1`，隐式传 `null`。
- `z_last_zcall` 的赋值从 `expandZCall` 移到两个显式 caller（`zirZCall`、
  `zirZCallFromField`）；隐式站点不参与 `.z_defer_cleanup` 锚定。
- `args_len` 仍是用户参数数（1）；`Air.ZCall.args_len` 由 `expandZCall` 加上隐藏参数。
- `recordZCallEdge`、`zUserRetTypeOfInnerCall` 原样复用。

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
`Air.setZCallCleanupRange`”抽出来；显式路径从 `z_defer_cleanup` 取 body，隐式路径从
`ForCond` 取 body。分析 cleanup 时置 `z_in_defer`，保证其中的 for 不会再生出 zcall。

混用/上下文的 Sema 状态：

- `z_saw_call: bool`、`z_call_src: LazySrcLoc`：`expandZCall` 成功后置第一条。
- `z_saw_yield: bool`、`z_yield_src`：`zirZYield` 置。
- `z_in_defer: bool`：`.@"defer"` / `.defer_err_code` 分析体时置，`attachZCallCleanup` 也置。
- 对称检查：`zirForCond` 见 `z_saw_yield` 报混用；`zirZYield` 见 `z_saw_call` 报混用。
  显式 zcall 的混用已由 AstGen 拒绝，这两条只补隐式路径。

消费者资格用 `sema.func_index`（当前 ZIR 体所属函数），不是 `sema.owner`：
内联的普通函数体里出现 zfn 迭代器必须拒绝，不能因为外层是 zfn 就放行。

### 4.3 lowering（零改动）

`.z_call` 已经是 lowerer 的输入契约：`collectSites` 从 payload 读调用站点与 cleanup 范围，
`emitChildCall` 建子帧、写参数、恢复点与 cancel guard。隐式站点与显式站点同形；探针已确认
循环内/条件内的站点可复用。唯一需要复核的是 frame 布局：`next` 的孩子帧进入 caller 帧，
`for` 的迭代器槽/payload 槽按跨挂起提升。

### 4.4 文档与门

- `docs/z-spec.md` §1.1：§3.6 的分类窄放松（用户确认后）。
- `docs/discussions/2026-11-16-iterator-protocol.md`：§3.1 的“`next` 不能是 zfn”改为现状；
  §6 增加 zfn 例；§9.3 删除 zfn next 遗留项；§4.5 增加诊断。
- `docs/fork-divergence.md` §2A：Sema/AstGen 触碰面与 `.z_call` 复用（不新增 AIR tag）。
- `docs/port-checklist.md`：新增 handler 与钉子。
- `docs/open-issues.md`：zfn next 条目关闭或改写为剩余限制。

## 5. 诊断

| 场景 | 主错误 | note |
|---|---|---|
| 普通 fn 里的 zfn next | `for loop over a zfn iterator requires a zfn` | `a plain fn cannot call a zfn; move the loop into a zfn compositor` |
| leaf zfn + zfn next | `zfn cannot mix zcall and @yield` | `the for loop over a zfn iterator emits a zcall here`（或反向指向 @yield） |
| comptime | `for loop over a zfn iterator cannot run at comptime` | `zcall is not allowed in a comptime block` |
| defer/errdefer | `for loop over a zfn iterator is not allowed in a defer or errdefer` | `zcall is not allowed in a defer or errdefer` |
| 泛型 zfn next | `iterator 'next' must have a concrete signature` | 既有 note |
| 非 optional / `!?T` | 既有消息 | 既有 note |
| 接收者形状 | 既有签名消息 | `declared here` |

用户可见的 `for`/`next` 名称沿用 v1；错误位置指向具体 `for` input。

## 6. 测试计划

基础探针（已 PASS）：`zcall-loop-reuse.zig`、`zcall-while-condition.zig`；实现后可转正到
`tests/` 作为 z 语料，或留作 `tests-probe/` 证据。

正例（`tests-probe/iterator/`）：

- leaf `next`（`@yield`）的 `for (&it)`：N+1 次调用、值/顺序、`break` 后第二次循环继续。
- compositor `next`（内部 zcall I/O leaf）：MsgIter/分帧形状；等待后返回完整 payload。
- `for (临时迭代器)`：owned temp 跨挂起；原变量不可见。
- `for (it, 0..)`：索引跨挂起；`for ... else` 两种路径。
- 空循环体 `|_| {}`：仍调用 next。
- payload 跨循环体内的第二个 zcall：payload 槽提升。
- 两个/嵌套的 zfn 迭代器循环：站点/子帧互不串。
- 泛型消费者的不同实例：每个实例自己的站点与状态。
- `Self`/`*const Self` 的 zfn next；`for (p)` 指针操作数。
- 取消：`@cancel` 在 next 挂起时，外层 live plain defer 各跑一次；body/else 不跑；任务 `.canceled`。
- 资源拥有迭代器：命名借用 + 作用域 `defer`，在正常耗尽/`break`/`return` 各一次。
- `next() !?T` 仍拒绝；`next() ?E!T` 的 body `catch`/`try` 两条路径。

反例（`tests-probe/iterator-reject/`）：

- 普通 `fn` 里的 zfn next。
- leaf zfn（`@yield` 在前或在后）里的 zfn next：混用。
- `comptime` 块里的 zfn next。
- `defer`/`errdefer` 体里的 zfn next。
- 泛型 zfn next、非 optional、`!?T`、错误接收者、跨文件非 pub（既有例的 zfn 变体）。
- `inline for` 的 zfn 迭代器（inline-for 拒绝优先）。
- 只有普通迭代器循环的 zfn：当前按 §3.6 合法；若用户选择严格规则，则改为“must contain zcall or @yield”反例。

三档：Debug 日常；ReleaseSafe/ReleaseFast 在里程碑跑；取消与帧提升属于“Release* 才现形”的危险类，
落地时至少补一次 ReleaseFast。

## 7. 实施顺序

1. **地基**（已完成）：两个 zcall 循环站点探针。
2. **ZIR/AstGen**：`ForCond` extra + `cloneZDefers` + `has_for_operand` + 分类放宽 + printer。
3. **Sema**：zfn 签名/UserRet；`zirForCond` zcall 路径；`expandZCall` 重构；cleanup 附件；
   上下文/混用检查。
4. **语料与文档**：正反例、诊断、spec/台账/差异账本。
5. **收口**：Debug 全侧套件；z 相关 keyword（`zcall`/`cancel`/`iterator-zfn-suspend`）；
   编译器单测与结构门（Sema/AstGen 改动）；三档复跑。

## 8. 待确认与风险

- **分类窄放松**（§3.6）需要用户确认；它允许“只含 for 的 zfn”，包括 next 是普通 fn 的同步形状。
  不确认则退化为“必须显式写一条 zcall”，实现更小但使用别扭。
- **消费者不能直接 @yield**：compositor 限制来自 z 方言的 zcall/@yield 互斥。循环体用 leaf
  `zcall` 可间接让出；若要求消费者本身是 leaf，需要另开 z 方言议题（混合 zcall/@yield），不在本文。
- **帧提升**：`&it` 逃逸进孩子帧、payload 槽跨挂起是正确性关键；先写探针钉住提升读数。
- **取消清理**：`ForCond.cleanup` 的 live defer 集合必须与显式 zcall 的 clone 同源；取消测试
  覆盖“正常/取消/break/return”四条路径。
- **`Self` by-value zfn next**：每次调用复制；大对象成本由类型作者承担（与 v1 一致）。
- **cleanup 体成本**：每个“zfn 内、尚无 @yield”的 for 在存在 live plain defer 时多一份 ZIR
  clone；无 defer 时为零。若体量成为问题，可按 `has_call || has_for_operand` 进一步收窄，
  但不能漏掉“隐式 zcall 是唯一挂起点”的函数。
- **结果投递**：payload 槽是 store 目的地；若 placement 选择 direct 投递，需确认 cancel guard
  下不读取未投递值（既有 `.z_call` 已保证 done 路径先过 guard）。
