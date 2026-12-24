# zfn 用户参数与 ABI

> 用户参数不进机器签名；多值参数按 `ZFnParamFact.PassingMode` 分两档：`frame` 参数经 `frame.params` 传递，
> `stack` 参数打包进 callee 的 `StackParams` tuple 经第四隐藏参数 `params` 传入；单值参数不占槽。
> codegen 的 `undef` 只是 callee 侧的兜底。
>
> **基线（2026-11-05，源码 HEAD `1d1e1341`；机制按 2026-12-15 现行实现同步）**：读当前
> AstGen / z_lowering / codegen；引用符号名而非行号。本文只作参考，不作判据：语义与帧版式以
> `docs/z-spec.md` 为准（传递三档见 §3.1，隐藏参数与 `params` 的存储契约见 §4.1）；形参 load
> 的放置规则见 `docs/maintenance.md` 的形参 load 条目；设计档见
> `docs/discussions/2026-12-15-stack-param-passing.md`。§9 的 2026-11-07 读数是测量水线，保留不动。

**术语（本文内）**：

- **zfn ABI**：lowered zfn 的隐藏参数尾 `(task, frame, result, params)` 与 `DriveStatus` 返回约定；
  本文只展开与用户参数有关的部分。
- **用户参数**：实例 `FuncType.param_types` 去掉末尾四个隐藏参数后的运行期参数表。
  `comptime` 形参由 `comptime_args` 承担，不在实例表里。
- **多值参数**：`paramNeedsSlot` 为 true 的用户参数，即 `typeHasOnePossibleValue` 为 null；
  再按 `ParamFact.init` 分为 `frame`（存在跨挂起 reader）与 `stack`（所有 reader 都在首驱
  第一个挂起点前）。
- **单值参数**：`void`、`struct {}`、`[0]T`、单变体 enum/union 等只有一个可能值的类型；
  它们不是 comptime-only 类型，只是没有可区分的值；`ZFnParamFact.PassingMode` 为 `none`，没有 `.arg`。

## 1. 结论

1. **用户参数不在机器签名里**：zfn ABI 的隐藏参数尾恒为 `(task, frame, result, params)` 四个擦除指针
   （`*anyopaque`、`*anyopaque`、`?*anyopaque`、`?*const anyopaque`；Debug 默认开启 error tracing，
   会在前面再加一个 trace 指针，见 §6）。不存在“先给用户参数留寄存器/栈位置、再填掉”的影子槽，
   也没有运行时参数计数或开关。
2. **边界只有一处定义**：`Type.zAbiHiddenStart` 从某个参数列表的末尾减去
   `AstGen.z_hidden_param_count`（恒 4）。但两个列表对单值参数的处理不同，所以
   “声明参数个数”和“AIR `.arg` 条数”不能互相替代（见 §2）。
3. **值走内存，两档落地**：`ParamFact.init` 用 `SuspensionGraph.crossesSuspend` 把每个多值
   参数判为 `frame` 或 `stack`（`unknown` 计入 crossing，fail-closed 进 `frame`）。`frame` 参数由
   站点 `store` 进子帧/新任务的 `frame.params[i]`，callee 从帧槽 `load`；`stack` 参数由站点按
   callee 的 `StackParams` tuple 打包进共享存储（`@spawn` 为 per-site 栈 `.alloc`），callee 从
   `params` 指向的 tuple 字段 `load`。两者都由 reader 锚点决定 load 位置。
4. **单值参数不占槽**：`ZFnParamFact.PassingMode` 为 `none`；callee 的 body 直接把参数名绑定到该类型的唯一值；
   站点和 callee 用同一个判据 `paramNeedsSlot`，所以两档的字段／槽号一致。
5. **`undef` 只出现在 codegen 的 callee 侧兜底**（`airArg`）：它是 LLVM IR 常量，不产指令、
   不占寄存器、不占栈。正常路径上 user `.arg` 没有读者。
6. **前端检查不变**：arity 在声明类型上按同一减 4 规则检查；类型、实参 coercion、body 分析
   在实例化类型上照常进行。`@typeInfo` / `@TypeOf` 看到的是“用户参数 + 四个无名隐藏参数”的
   源码签名；error tracing 的前导 trace 指针是 `auto` 调用约定按构建配置补的机器参数，不在反射面里（§6）。
7. **成本靠 `ZFnParamFact.PassingMode` 分流**：只有 `frame` 参数占 `frame.params` 槽、站点一条 `store`；
   `stack` 参数不占帧槽，站点写 tuple 字段进共享入口区存储（zcall）或 per-site 栈槽（spawn），
   其 load 只在首驱 reader 锚点出现。`frame` 参数 load 仍按 reader 分档（无环 reader 在 reader 前
   各一条；有环 reader 在容器 preheader 或序言一条）；无 reader 不发。两类参数都不跨挂起 spill。
8. **不是运行时机制**：隐藏参数边界与三档分类都是编译期换路；不存在“先传进去再删掉”的阶段。

## 2. 隐藏参数的边界

```zig
pub fn zAbiHiddenStart(is_zfn: bool, count: u32) u32 {
    if (!is_zfn) return 0;
    std.debug.assert(count >= std.zig.AstGen.z_hidden_param_count);
    return count - std.zig.AstGen.z_hidden_param_count;   // 恒 4
}
```

`AstGen.z_hidden_param_count` 是隐藏参数尾的数量来源（`lib/std/zig/AstGen.zig`）。
被减的 `count` 来自两类列表：它们的末尾都是同一组隐藏参数，所以各自减 4 都得到自己的
隐藏参数起点；差别只在前缀的成员，长度不一定相同。

| 列表 | 内容 | 末尾 | `- 4` 得到的边界 |
|---|---|---|---|
| `FuncType.param_types`（实例） | 运行期用户参数（**含单值参数**） | task/frame/result/params | 声明的运行期用户参数个数 |
| body 的 AIR `.arg` 序列 | 多值用户参数（单值参数没有 `.arg`；`frame` 与 `stack` 都有 `.arg`） | task/frame/result/params | 多值用户参数个数 |

单值运行期参数仍留在 `param_types` 里（Sema 要按声明做 arity/类型检查），
但 `Zcu/PerThread.zig` 在 `typeHasOnePossibleValue` 非 null 时直接把它绑定成常量，
不产生 `.arg`。因此 `param_types.len - 4` 与 `z_total_args - 4` 不同：
前者是“声明了几个用户参数”，后者是“有几个多值（占槽或占 tuple 字段）用户参数”。
每个消费者只应减自己索引的那个列表的 4；把两个计数混用会静默错位。

| 消费者 | 用哪个计数 | 结果 |
|---|---|---|
| `Sema.checkZCallArity` | `param_types.len`（声明类型，generic 模板可含 comptime 形参） | 期望实参数 = 声明参数数减 4 |
| `iterateParamTypes`（`lowerTypeFn` / extern 类型） | `param_types.len` | LLVM 原型从隐藏四元组起步 |
| `lowerDebugType` 的 `.@"fn"` 分支 | `param_types.len` | DWARF 子程序类型只列隐藏四元组 |
| `airArg`（callee 侧取值） | `z_total_args`（AIR `.arg` 条数） | user 前缀的 `.arg` 返回 `undef` |

**调用点不在这张表里**。`emitChildCall` / spawn 展开先把 callee 擦成 `Task.entry` 的四参类型，
再由 `AirWriter.appendCall` / `emitDriveCall` 发 call；`airCall` 看到的 `fn_info` 是普通函数，
`zAbiHiddenStart` 返回 0，参数列表自然就是四个隐藏指针。
换句话说：原型侧靠 `iterateParamTypes` 跳过用户前缀，调用侧靠“callee 已被擦成 entry 类型”
得到同一结果，两条路不会在同一个列表上重复减 4。

## 3. 前端：类型、反射与 `.arg`

- 实例的 `FuncType.param_types` 保存**运行期用户参数**并在末尾接隐藏四元组；
  `comptime` 形参已由 `comptime_args` 承担，不在实例表里。
- `AstGen` 在 zfn 末尾追加四个**无名**参数，类型写死为
  `*anyopaque` / `*anyopaque` / `?*anyopaque` / `?*const anyopaque`（与布局无关；Sema 按位置解释，pass 填真实值）。
- zfn 禁止 variadic；不允许没有 body（`extern zfn` 因此被拒）；不允许 `inline` / `export`；
  必须使用 `auto` calling convention。于是“末尾恒 4”是结构性前提，
  `zAbiHiddenStart` 的断言无条件成立。
- `@spawn` / `zcall` 的实参按声明的参数类型做常规 coercion；arity、类型不匹配都是普通编译错。
  `Sema.checkZCallArity` 也用 `zAbiHiddenStart` 计算 `zcall` 的期望值，所以前端 arity 与 ABI 不会漂移。
- 反射面看到的是机器签名：`@typeInfo(@TypeOf(f)).@"fn".params` 是用户参数后接四个无名隐藏参数，
  `calling_convention` 仍是 `auto`。普通调用、`@call` 与函数指针 coercion 对 zfn 一律拒绝
  （`function is a zfn; call it with 'zcall'`），所以反射只能看见、不能误用。
  按参数个数生成代码的 `comptime` 助手要把这四个位置算进去。
- 调试信息是 ABI 抹除的连带影响：`lowerDebugType` 的 `.@"fn"` 从 `hidden_start` 开始收集，
  所以 DWARF 子程序类型只列隐藏四元组；`airArg` 对 user arg 在 `debugParameter` 之前返回，
  所以 user 参数没有 `DILocalVariable`。这不是运行时差异。用户参数的调试记录由 lowering 合成：
  `frame` 参数是 formal `dbg_param_ptr`（源码序 `arg_no`），`stack` 参数是首驱 `dbg_var_val`
  值记录（见 `docs/discussions/2026-12-05-zfn-debug-info.md`）。
- `.arg` 的产生由 `Zcu/PerThread.zig` 决定：只有运行期且 `typeHasOnePossibleValue` 为 null 的
  参数才发 `.arg`；单值参数直接绑常量，`comptime` 参数由 `comptime_args` 绑定。
  `paramNeedsSlot` 刻意复用同一个 `typeHasOnePossibleValue` 问题，而不是 `hasRuntimeBits`：
  后者对 comptime-only 类型会给出不同答案，而站点必须和 callee 的 `.arg` 判据逐项一致。

## 4. 值路径：站点写、callee 读、正文改指

### 4.1 站点：写 `frame.params`

`@spawn` 的新任务帧由 `emitSpawnFrame` 写入：先写 `pc = 0`，然后按 `site.user_args` 逐个处理。
**只有 `frame` 档实参才写槽**；槽号由独立的 `slot_pos` 计数：

```zig
field = FrameLayout.param_base + slot_pos   // base = 1，pc 占 0
store(field_ptr(frame, field), arg_ref)
slot_pos += 1
```

单值参数（`none`）在中间时，`slot_pos` 不前进，所以它后面的参数不会整体错位。
`stack` 档实参不写 `frame.params`：`emitSpawnParams` 为每个非空站点建一个普通栈 `.alloc`
装 callee 的 `StackParams` tuple，把字段写完后的指针作为第四实参传给首驱；该站点登记在
`SpawnAllocs`，由 `FrameSignature` 通过 `Storage.isOutsideFrame` 检查同段。
`CallArg` 把实参 ref、callee 的**声明参数类型**与 `passing_mode` 放在一起；`paramNeedsSlot` 问的是
声明类型（与 callee body 的 `.arg` 同源），不是实参表达式自身的类型。
返回的 `param_slot_count` 交给 `assertPrologueSlotsWritten` 逐槽检查：
`pc` 必须写过，每个 `frame` 参数槽必须写过，且写入值的类型必须等于帧字段声明的类型。

`zcall` 的子帧在 `emitChildCall` 里做同一件事（写进父帧的 `child` 槽），
并用同一个 `assertPrologueSlotsWritten` 检查；`pc` 只在首次进入子帧时写 0。
`frame` 参数 `store` 在 continuation label **之前**完成；有 `stack` 参数的站点把所有非空
站点共享的 entry-zone tuple 存储（`CallSites.build` 汇总的 `stack_params_summary` 对非空站点 tuple 的 max
`abiSize` 与 max `abiAlignment` 分别取最大，`BodyPrologue.emitEntryStorage` 落 alloca 并存入 `FlatBody`）铺在
entry zone。setup 路径以 `z_br(merge, tuple_opt)`、resume 续体
路径以 `z_br(merge, null)` 进入 merge `z_label(?*const anyopaque)`，块参数值直接作为唯一一条
call 的第四参（`CallSite.appendUserParamStores` 的 `.stack` 区段写 tuple 字段）；没有 `params`
指针槽。没有非空 tuple 的站点直接传 typed null。

label 之后重新从父帧派生 child 指针并 bitcast 到 callee 帧型，是因为 resume 边从 label
进入，label 之前 `setup_child_ptr` 的定义不支配它。但**参数不再 reload**：
`AirWriter.appendCall` 发出的 call 只带隐藏四元组，`frame` 参数已在前面的 store 里，
`stack` 参数在 `params` 指向的 tuple 里。`tests/zcall-param-frame-transfer.zig`
与门 `zcall-frame-transfer` 同时钉住两半：callee 从自己的帧读参数，caller 不通过交给 call 的
child frame 指针重新 load。

### 4.2 callee：入口读槽与改指

`Storage.build` 的 `Builder.build` 只做帧布局并由 `appendPcSlot` 建 `pc`（共享 entry-zone 存储由 `BodyPrologue.emitEntryStorage` 建），并由 `appendFrameParamSlots` 对 `ZFnParamFact.PassingMode`
标为 `frame` 的 `.arg` 逐个 `appendParamSlot`（`stack` 参数不占帧槽）。
在这之前，`ParamFact.assertArgSequence` 已经证明了一件事：body 的 user `.arg` 序列恰好是
声明的运行期参数列表去掉单值参数后的结果，顺序和类型都一致。这条不变量把
“站点按 `slot_pos` ／ tuple 字段写”和“callee 按 `.arg` 序号读”绑在一起；破坏它只会表现为
静默的错槽，所以它是内部不变量（违反即编译期 abort）。

入口取值由 `BodyPrologue.rewriteStorage`／`rewriteStackParamReaders` 完成：按 body 的 `.arg`
顺序走。`frame` 参数的 `emitParamFieldPtr` 生成 `%p = struct_field_ptr(frame, k)` 并从帧槽
`load`；`stack` 参数由 `SlotLoads.groupReaders` 在其 reader 锚点前登记有序前置片段
`[optional_payload, bitcast(*const StackParams), struct_field_ptr, load]`（没有 entry 回退，
`Entry` 内派生即 ICE），再 `redirectUses` 改指所有 reader。`frame` 参数的 load 按 reader 的
执行位置发（prologue、reader 旁或容器 preheader；cleanup body 的 reader 走同一套规则，
cancel edge 在 `SuspensionGraph` 上回答跨站点的 reader）。

序言回退时 `redirectUses` 对 `0..inst_count` 的全部 AIR 指令做 `WritableWalker` 替换（包含 `z_call`
的 inner `.call` 实参表；`CallSite` 不缓存实参 ref，发射站点时从 live AIR 读取）。defer / errdefer / cancel-cleanup 的指令都在这个范围内，
所以它们的引用也一起被改指。此后 user `.arg` 没有任何用户；`lowerFnBody` 仍把所有 `.arg`
放在 body 开头（定义先于 frame access），发射时它们只是死值。

**形参不跨挂起 spill**。无环 reader 的 `load` 放在 reader 前；有环 reader 先由
`SuspensionGraph.driveRootsAtOrBefore` 判定每个能到达容器的 drive 入口都在容器之前，并且
`anchorReachesInSegment(container, reader)` 对每个 reader 成立：两问都成立时在容器 preheader 发
一条共享 load（`loads_before[container]`，dispatch 或回边跳过它）；任一为假、cleanup 域或
图/属主缺失时退回入口 dispatch 前的序言一条。每次 drive 都从函数入口重入，
所以序言 load 支配所有 continuation label；preheader load 支配该容器覆盖的 reader。per-reader 的
形参 load 也走 `loads_before` 作为发射钩子，但它不是 spill 槽；spill 槽服务于其它跨挂起值
（容器结果、调用结果、yield 值、普通寄存器值）。规则、两问判据与回退条件见
`docs/maintenance.md` 的形参 load 条目，计数见 `docs/perf-baseline.md` §2.44。

## 5. `undef` 兜底与 call 的实参

`airArg` 因为 `mustLower(.arg) == true` 必须为每条 `.arg` 产一个值；对 user `.arg`，
它不索引 `self.args`（那里只有隐藏实参），而是构造一个 `undef`：

- 类型按该参数在 ABI 里的形态给：`isByRef` 时给“指向它的指针”的 `undef`，其余给值类型的 `undef`；
- 它是 LLVM 常量，不是指令：不参与寄存器分配、不占栈、不产生代码；
- 正常路径上没有任何读者，所以 LLVM 会把它当死值删除。

用户实参在 pass 里还有两处记录，都不是最终 call 的实参数组：

1. **Sema 的 inner `.call`**：`args_len = 用户实参 + z_hidden_param_count`
   （`CallArgsInfo.trailing_undefs`），末尾四个 ref 是 typed
   `.undef` 占位，用户实参在前缀。`zcall` 的 inner call 被 Sema 从 block flow 剪掉；
   `@spawn` 的 carrier call 留在 block flow，但 spawn 展开会用 `erased_call_inst` 顶替它的位置。
   两条路都不会把它原样发射。
2. **pass 的站点记录**：`decode` / `SpawnSite.decode` 只从 inner call 的前缀读用户实参，
   配对 callee 的 `param_types[0 .. len - 4]`；末尾四个占位直接忽略。`CallSite` 另从
   `Zcu.zfn_param_facts` 复制 `passing_modes` 与 `stack_params_ty`。

真正发射的 call 由 `AirWriter.appendCall` / `emitDriveCall` 生成，`args_len = 4`，
内容就是 `(task, frame, result, params)`。`ParamTypeIterator.nextCall` 看到的 callee 也已经是
擦除后的 entry 类型。因此不存在“参数寄存器槽位浪费”，也没有“先物化再删除”的阶段。

## 6. 机器层：签名、结果与属性

- `-OReleaseFast` 的 x86-64 SysV 原型：四个普通指针参数，返回 `DriveStatus` 的 `i1`
  表示（`al`）；没有 `sret`。Debug 构建默认启用 error tracing，`auto` cc 会在最前面多一个
  trace 指针，隐藏四元组依次后移；门 `zfn-abi-attrs` 把“四或五个擦除指针”两种形状都算进去。
- `result` 指针：有位结果指向 `state.done` 的载荷或 caller 的结果槽；**没有运行期位的结果
  传 typed null**（`emitSpawnResultOperand`、`emitDriveCalleeOperands`、`callResultLocation` 使用同一个
  `hasRuntimeBits` 判据），callee 的 `ResultPointer` 为 null，`ret` 不 store。
- `params` 指针：指向本次首驱的 `StackParams` tuple（`hasStackParams()` 为非空时）或 typed null。它不指向任务内存，
  不属于三区间；resume/cancel 路径恒传 null，因为 tuple 不跨挂起存活。
- 四个参数都是普通指针（无 sentinel/addrspace），隐藏参数没有 `byval` 属性，返回也没有 `sret`；
  不会拆成 slice 双寄存器或 i128 对。类型擦除留下的 `align 1` 由后端用 `addZfnHiddenParamAttrs`
  按 `ZHiddenParam` 角色重新声明：前三区间用已登记的头/帧/结果类型给出 `align` 与
  `dereferenceable`；`params` 在 callee 的 `StackParams` tuple 非空时给出 tuple 的 `align` 与
  `dereferenceable_or_null`，零字段 tuple（无 stack 参数时为 `.empty_tuple_type`）保持 `align 1` 不声明 extent，不声明 `nonnull`／
  绝对 `dereferenceable`／`noalias`。不声明 `noalias` 的原因仍是三个区间只是访问级不相交（契约见
  `z-spec.md` §4.1）。
- 三条调用路径同一形状：`@spawn` 首次驱动直调 `head.entry_val_inst`；`@resume` / `@cancel`
  经 `task.entry` 字段间接调用；`zcall` 子调用把 callee bitcast 到 entry 类型后直调。
  `TaskAbi.Head.resolve` 按名解析 `entry` 字段，并证明其参数恰好是
  `(*anyopaque, *anyopaque, ?*anyopaque, ?*const anyopaque)`；返回类型与已发布的 `DriveStatus` 比对。
  spawn 用 bitcast 写入该字段，所以“任意函数指针都能塞进去”不会破坏这个形状。
- `Task.entry` 的源码类型恒为四参，反射面也只看见四参；开启 error tracing 时机器原型在最前面
  多一个 trace 指针，门 `zfn-abi-attrs` 把“四或五个擦除指针”两种形状都算进去。`entry` 只供
  pass/drive 内部使用：用户可读（观察函数指针），但经 `t.entry(...)` 调用绕过 drive 状态机、
  resume 协议与取消门卫，属 UB；这不是 ABI 错位，而是不支持的用户调用通道。

## 7. 成本

| 项 | 代价 |
|---|---|
| 边界计算 | 编译期减法；0 条指令、0 分支、0 元数据 |
| 站点 | 每个 `frame` 参数 1 条槽 `store`；每个非空 `stack` 站点写 tuple 字段（zcall 以 merge 块参数传 tuple 指针或 null，spawn 建 per-site 栈 tuple）；单值参数 0 条 |
| callee 形参 load | `frame` 参数：无环 reader 在 reader 前各 1 条；有环 reader 单根容器 preheader 1 条，多根/cleanup 序言 1 条；无 reader 不发。`stack` 参数：首驱 reader 锚点派生一条（字段指针＋load），无 entry 回退 |
| 帧 | 只有 `frame` 参数占 `frame.params` 槽；`stack` 参数走 `params` tuple，不进帧；`frame` 槽未使用也建 |
| 跨挂起 | 两类形参都不 spill、不按 segment reload；`stack` 参数没有跨挂起 reader 是分类前提，resume 无需读 tuple |
| result | 有位结果一个指针（caller 槽或 `state.done`）；零位结果 typed null，callee 不 store |
| 可优化 | 同 module 内联后 `store`→`load` 可能被转发；跨 resume 的真实内存读保留；形参 `load` 的放置（无环 reader 就近、单根环 reader 容器 preheader、多根/cleanup 回退序言）与 LLVM 能否代提，见 §9 |

`frame` 槽的存在只由**类型与 crossing**决定，不由使用决定：callee 的 `ParamFact.init`
在编译期分析本函数 reader 并发布给所有调用点，站点和 callee 必须对字段／槽号达成一致；
`paramNeedsSlot` 与 `.arg` 判据同源，`ParamFact.assertArgSequence` 把这条契约变成可检查的不变量。
未使用的 `frame` 参数仍有槽、站点仍发 `store`（callee 侧无 emitted reader 不发 load）；
`stack` 参数不占帧槽，只在首驱 reader 锚点读 tuple 字段。`docs/maintenance.md` 的形参 load
条目记的是 load 放置这一半。

所以准确说法是“**参数从寄存器传参换成帧内存传参**”，这是“参数必须能跨挂起存活”的设计交换；
不是“参数占了一个本该给别人的寄存器/栈槽”。

## 8. 复现与核对

读代码的位置（按符号名检索）：

| 关注点 | 符号 |
|---|---|
| 边界定义 | `Type.zAbiHiddenStart`；`std.zig.AstGen.z_hidden_param_count` |
| 隐藏参数的类型 | `AstGen` 的 `is_zfn` 追加段（`*anyopaque` / `?*anyopaque` / `?*const anyopaque`） |
| 传递分类与 tuple 类型 | `ParamFact.init`；`Zcu.zfn_param_facts`；`Zcu.ZFnParamFact` |
| 前端 arity | `Sema.checkZCallArity` |
| `.arg` 的产生 | `Zcu/PerThread.zig` 的 `analyzeFnBodyInner`（`typeHasOnePossibleValue`） |
| 原型 / 调试类型 | `iterateParamTypes`；`lowerDebugType` 的 `.@"fn"`（跳过 comptime） |
| callee 侧 `undef` | `airArg` |
| 站点写槽 / tuple | `emitSpawnFrame`、`emitSpawnParams`、`emitChildCall`、`appendUserParamStores`（`.frame`／`.stack`）、`BodyPrologue.emitEntryStorage` |
| 发射的 call | `AirWriter.appendCall`、`emitDriveCall` |
| callee 读槽 / tuple 字段与改写 | `BodyPrologue.rewriteStorage`、`rewriteStackParamReaders`、`emitParamFieldPtr`、`SlotLoads.groupReaders`、`installStackParamLoads`、`redirectUses` |
| 版式 / 序列断言 | `initParamInsts`、`ParamFact.assertArgSequence`、`assertPrologueSlotsWritten`、`FrameLayout.appendParamSlot`、`FrameLayout.assertLayout` |
| entry 类型 | `TaskAbi.Head.resolve` |
| 隐藏参数属性 | `addZfnHiddenParamAttrs`（按 `ZHiddenParam` 角色：前三区间与总存在的 `StackParams` tuple，无 stack 参数时为空 tuple） |

IR 形状核对（`-OReleaseFast` 默认没有 error trace；Debug 会多一个前导 trace 指针）：

```sh
# 手跑 cache 对，见 docs/conventions.md §1.1
./zig build-obj -OReleaseFast tests/zcall-param-frame-transfer.zig \
    --cache-dir work/cache/local --global-cache-dir work/cache/global \
    --verbose-llvm-ir -femit-bin=work/tmp/zcall-param.o 2> work/tmp/zcall-param.ir
grep -n '^define.*zcall-param-frame-transfer' work/tmp/zcall-param.ir
# 每个 lowered zfn 的形参应只有四个 ptr（Debug 为五个：trace + 四个隐藏指针）
grep -n 'store i32\|load i32' work/tmp/zcall-param.ir
# 站点 store 进 child/params；callee 从自己的 frame 读回
```

这两条形状由专项门钉住：

```sh
./work/gates.sh --only zcall-frame-transfer,zfn-abi-attrs
```

- `zcall-frame-transfer`：callee 必须从自己的帧 load 参数（正控），caller 不得通过交给 call 的
  child frame 指针重新 load 用户实参。
- `zfn-abi-attrs`：前三个隐藏区间各自带 `align`；头、帧和有位结果另带 `dereferenceable`，
  零位结果不声明 extent；第四参 `params` 在 `StackParams` tuple 非空时带 tuple `align` 与
  `dereferenceable_or_null`，零字段 tuple 时保持 `align 1` 且不声明 extent；允许 error tracing 前导 trace 指针。

帧字节的仪表：`--debug-log z_lowering` 打印 `frame-bytes:` 与 `frame-padding:` 两行
（按 `pc` / `params` / `locals` / `spills` / `child` 分组，padding 另含 `tail`）。
用它核对 `params` 组：只要有一个占槽参数，组里就至少有一个槽；全为单值参数（或无参数）时
`params=0`。注意编译器必须启用 logging（`work/build.sh` 的 stage3 默认 Debug 即启用；显式重建时可用
`-Dlog=true`）。一条现成的全量读数路径：

```sh
ZIG_CO_ZFLAGS="--debug-log z_lowering" ./work/run-tests.sh
python3 work/instruments/frame-bytes.py
```

回归钉（除上面的门之外）：

- `tests/zfn-param-empty-first-spawn.zig`：单值参数在首位，后面的 `u32` 落在第一个参数槽；`@spawn` 路径。
- `tests/zfn-param-empty-first-zcall.zig`：同一形状走 `zcall` 子帧。
- `tests/zfn-param-zero-bit-last-spawn.zig`：单值参数在末位，不得凭空多占一个槽。
- `tests/zfn-param-generic-zero-type.zig`：泛型实例化后 `T` 是单值类型，槽规则按实例类型走。
- `tests/zcall-param-frame-transfer.zig`：四参 call + 子帧传参 + 跨挂起读回。

## 9. 形参 `load` 的放置 vs LLVM 的环优化（2026-11-07 读数，指纹 `9c1dcbeb`）

> **状态（2026-11-09）**：当时的 `has_loop_reader`／`readerInLoop`／`bodyIsInLoop` 已被
> `SuspensionGraph.inCycle` ＋ `driveRootsAtOrBefore` 取代；本节“若将来要再动”的方向已落地为
> 容器 preheader。现行规则见 `maintenance.md` 的形参 load 条目，读数见 `perf-baseline.md` §2.23；下面的读数是
> 当时的水线，保留不动。

**问题**：有环 reader 走“序言一条 `load`”这一档（`BodyPrologue.rewriteStorage` 的 `has_loop_reader`
分支，判据 `readerInLoop`／`bodyIsInLoop`，均已删除）。删掉它、一律按 reader 放置，逻辑少约 80 行
（`readerBodyId`／`bodyIsInLoop`／`readerInLoop` 与其结果类型），代价只剩
“LLVM 能不能自己把那条 `load` 提出环”。下面两组读数回答这个问题；做法都是手改 pre-IR 的副本再重跑
系统 `opt`（`opt-20`，不是编译路径），即 `docs/conventions.md` §4 的隔离实验。

**A. 带挂起的环：LLVM 提不出来**

用例 `tests/zfn-param-sparse-read.zig` 的 `worker`（`k` 在带 `@yield` 的环里读）。

- `opt-20 -passes='print<loops>'` 对该 worker **不报任何环**。机理与 `closed-issues.md` 的
  “含挂起点的 zfn 循环改单入口”同一条：回边是 `ZLabel12 → ZLabel3`，而 resume 路径
  `Entry → ZLabel1 → ZLabel11 → OverflowOk → ZLabel12` 不经 header，header 因此不支配 latch
  ⇒ 不是 natural loop（该 SCC 有 2 个入口：preheader 与 resume）。
- 把序言那条 `load i32, ptr %8` 手工下沉到 reader 所在块（`ZLabel5`，并改它唯一的 use）后跑
  `opt-20 -passes='default<O3>'`：该 `load` **仍留在环体内**。
- 所以这个形状里按 reader 放置 = **每轮一条 `load`**，序言放置 = **每 drive 一条**；
  `sparse-read` 本身是 8 轮 / 3 次 drive。

**B. 无挂起的环：LLVM 会提**

用例 `tests-probe/param-load-natural-loop.zig` 的 `worker(n, k)`（两个形参都在无挂起的环里读，
行程是运行期值，环不会被整体展开）。

- `print<loops>` 报 natural loop（header 与 latch 成对）。
- 同样把两条形参 `load` 下沉到各自 reader 后跑 O3：两条都被提到环的 preheader。
- 所以这个形状里按 reader 放置不比序言差，而且**更好**——只有进入环的 drive 才付这条 `load`。

**判词**：保留这一档。

| 形状 | 现状（有环 reader ⇒ 序言 `load`） | 一律按 reader 放置 |
|---|---|---|
| 无环 reader | 每 reader 一条 | 同（已实测，见门 `param-load`） |
| natural loop reader | 每 drive 一条（含不进环的 drive） | 每进环一次一条（LICM 提到 preheader）⇒ 略好 |
| 带挂起的环 reader | 每 drive 一条 | 每轮一条（LICM 不作用）⇒ 差 |

- 差异落在“一次 drive 跑多轮、偶尔挂起”的协程主形状上，而这正是这一档存在的理由：带挂起的环里
  **没有**比序言更晚、又能覆盖 reader 全部执行的位置（header 仍支配 reader，但它每轮都跑）。
- 同类代价本仓已经付过账：
  `docs/discussions/2026-10-28-coroutine-memory-layout-and-runtime-cost.md` §5.8 对“每次 resume
  少一条 `load`”测得约 45–55 ps（约 1.4 ns/resume 的 3%）。删掉这一档等于把同类一条 `load`
  从每 drive 退回每轮。
- 删掉还会连带删掉钉住它的用例（`work/gates/check-param-load.py` 的两个“序言 `load`”
  形状），回归随之不可见 —— 与本仓“把测量做成门”的纪律相反。

**若将来要再动**：方向不是“全下沉”，而是把规则升级成“放在支配该 reader 全部执行的最晚块”：
natural loop 用 header/preheader，环内没有这样的块时退回序言。收益是“不进环的 drive 少一条
`load`”，成本是在扁平 body 上算支配关系。**重开判据**：真实负载上出现“不进环的 drive 占多数且序言
`load` 可测”，并给出同机配对读数；或语料里多轮 / 多 drive 挂起环的占比明显变化。

**复现**（手跑 cache 对见 `docs/conventions.md` §1.1）：

```sh
# A：带挂起的环
./zig build-exe -fllvm --verbose-llvm-ir=work/tmp/scratch/a.ll \
    -femit-bin=work/tmp/scratch/a --cache-dir work/cache/local \
    --global-cache-dir work/cache/global tests/zfn-param-sparse-read.zig
opt-20 -passes='print<loops>' -disable-output work/tmp/scratch/a.ll 2>&1 | grep -A2 'sparse-read.worker'
# 把 worker Entry 的 `load i32, ptr %8` 移到 `ZLabel5:` 之后（并改它唯一的 use），再：
opt-20 -passes='default<O3>' -S work/tmp/scratch/a.ll -o work/tmp/scratch/a-opt.ll
# B：同一套步骤换成 tests-probe/param-load-natural-loop.zig
```

