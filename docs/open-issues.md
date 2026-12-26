# z-dialect 待办（open issues）

> 本文件只放两样：**当前 open 的事项**与**当前水线**。
> 已关闭实现的判词写在承载该规则的文档、源码注释与测试里；“不做”的裁定与重开判据在 `closed-issues.md`；
> 语义、窄拒绝与良构条件以 `z-spec.md` 为准；命令、报数口径、取证纪律与测量方法在 `conventions.md`
> （§2 命令，§4 取证）；失败与诊断在 `failure-handling.md`。过程与旧读数用 `git log` 查。

## 1. 当前 open 条目

### owner 字段封装与访问 API 收口（待实施）

**优先级：中（结构/封装整理，不改 lowering 语义、日志、帧版式；按 `docs/conventions.md` §7「owner 对象的字段访问与 API 边界」执行）。**

**规则依据：** 字段级判定 + 使用方视角：可公开的最终数据字段/子对象引用直接访问；owner 内部容器、阶段状态、跨阶段槽/句柄和带不变量字段经 owner API；对象图字段导航最多两层；不写只做 `return self.x`／`self.x = v` 的形式化 getter/setter；API 归叶子 owner；只有跨文件需要的方法才 `pub`，同文件 helper 保持普通 `fn`；短访问器可用 `pub inline fn`，不批量把现有普通 getter 改成 `inline`。

**已拍板（实施时按此执行）：**

1. **`FlatBody.base_refs` / `frame_access` / `result_ptr`：** 作为公开数据字段直接读写，不加 getter/setter。三者是 prologue 一次性产出的最终数据记录，字段即数据契约；发射动作由 `FrameLayout.emitFrameAccess`／`emitResultPointer` 完成，写回 `FlatBody` 只是记录最终结果。
2. **`FlatBody.loads_before` / `store_by_def` / `writer`：** 保留直接字段访问，不新增 `FlatBody` accessor。它们是带自己的 API 的子对象/helper（`LoadsBefore`、`StoreByDef`、`AirWriter`），外部只取引用或拷贝后调用该对象的方法，属于对象图导航（同 `plan.body_tree`／`plan.spill_record`）；不得直接操作这些对象的内部容器（如 `entries`）。
3. **`LabelTables` 内部一致性检查：** 把标签表自身不变量（内部 map/count/ordinal 与 `label_count` 的关系）收进 `LabelTables` 的审计方法；`Plan.checkPlan` 只保留跨 owner 检查，使用现有公开查询（`bodyLabelCount`、`suspendPoints`、`continuationLabel`、`suspendOrdinal`、`joinLabel`、`loopBody`）和 BodyTree API；不暴露内部 map，也不新增 `continuationLabelCount`／`suspendOrdinalCount`／`joinLabelCount` 等计数 getter。`LabelTables.pc_ty` 是最终数据字段，直接读，不加 `pcType()`；`suspend_points` 是内部容器，继续走已有的 `suspendPoints()`。
4. **`EmissionOrder.pos_of`：** 不加 `positionTable()` accessor；保留“只读索引表作为整表分析参数”的现有例外（图/加载分析函数接收 `*const InstTable` 时仍可整表传入）。直接按键查询 `pos_of.get`／`contains` 的调用点改用已有的 `nodeOf`／`hasNode`；`order.items[node]` 改用 `instAt(node)`；`next_in_body.get` 改用新增的 `nextInBody(inst)` 查询。不把图/加载接口全部改为接收 `*const EmissionOrder`，除非以后单独评估该重构。
5. **`BodyTree.complete` / `reason` / `audit`：** 不暴露字段，不拆 `isComplete`／`hasAuditFailure`／`auditToken`／`exceededNestingLimit` 等零散 getter；在 `BodyTree` 上增加一个语义化降级结果查询（建议 union：`complete`／`nesting_limit`／`audit: []const u8`），内部完成映射并处理“不完整但没有 reason/audit”的 `abortCompilation`；`Plan.build` 对结果做穷尽 `switch`，`Reason`／`Audit` 保持私有。

**按新规则无需改动：**

- `ParamFact.entries` 是 §7 第 1 条所述的公开数据切片字段，直接读取，不新增 `parameterEntries()`；`Entry` 是纯数据记录，字段直接读（`parameterEntries() { return self.entries; }` 属于形式化 getter）。
- `Storage` 调用口规则：调用方已经持有目标 owner（如 `BodyPrologue` 的 `value_requests`/`call_sites`、`Emitter` 的 `call_sites`、`Session` 的 `frame_layout`）时直接用该 owner；不持有该 owner 或需要跨 owner 合成时才走 `Storage` 的最终存储事实查询（`BodyPrologue` 的 spill/`allocEmission`、`Emitter` 的 value-requests 查询、`EmittedBody`/`FrameSignature` 的全部存储查询）。同一文件不混用两种入口。
- `BodyPrologue`／`Emitter`／`SlotLoads` 是调用期 worker，不建立公开字段 API；只为移除对 `FlatBody` 内部容器的重复转发指针/操作服务。
- `ValueRequests`／`CallSites`／`SpawnAllocs`／`FrameLayout`／`Storage`：现有 owner API 已覆盖跨文件访问，本轮无需新增。
- 纯数据记录和上下文句柄（`CallSite` 数据字段、`FrameAccess`、`ResultPointer`、`BaseRefs`、`ParamInsts`、`ZFnParamFact`、`FrameRequest`、`pt`／`sema`／`gpa` 等）按规则直接读字段。

**待实施的具体收口：**

- `FlatBody` 内部容器：`emitted_body`、`member_marks`、`alloc_forwarded_loads`、`debug_dropped`、`resume_value_save_readers` 目前在 owner 外直接 `.append`／`.items`／`.put`／`.contains`／`getPtr`／`ensureUnusedCapacity`／`putAssumeCapacityNoClobber`；由 `FlatBody` 提供语义 API（追加发射项/标记、标记或查询转发 load/debug drop、登记与查询 resume save readers；保留 `resume_value_save_readers` 现有容量预留与所有权转移语义）。
- `SpillRecord`：`SpillAnalysis` 直接写 `ty_of`／`defs`／`register_defs`／`block_param_defs` 与四个计数/字节字段；由 `SpillRecord` 提供 `addDefinition` 及两个 totals setter。
- `BodyTree`：跨文件直接读 `bodies.items.len`、`bodies.items[id]` 的 owner/body_kind、`body_of`、`yield_sites`；分别用 `bodyCount`、已有 `bodyKind()`／`ownerOf()`、`bodyIdOf`、明确的 yield 只读迭代入口，不公开 `BodyInfo`；`complete/reason/audit` 按上面的 verdict 查询收口。跨 owner 的测试夹具同样只走各 owner 的公开 API 构造与查询，不保留白盒构造例外。
- `LabelTables`：跨文件 `pc_ty` 直接字段可留；`suspend_points.items` 改用 `suspendPoints()`；`Plan.checkPlan` 的内部 map/count 访问按第 3 条收回 owner。
- `EmissionOrder`：`pos_of` 只保留整表分析参数例外；点查询改 `nodeOf`／`hasNode`，`next_in_body` 改 `nextInBody`，`order.items` 改 `instAt`。
- `SuspensionGraph`：`EmittedBody.EdgeCheck` 直接读 `graph.offsets`／`graph.succ`；把现有私有 `successors(node)` 作为公开 owner 查询供外部使用。

### 内联体的尾 `zcall` 穿过 inline merge 省略 cancel guard

**判据与取消语义见 `z-spec.md` §5.2／§5.5 及 `2026-12-08-zcall-site-inline.md` §5.2；本条只是
lowering 的保守漏省，不改变源码判据。**

**优先级：低（纯 lowering 的漏省；块参数落地后按新形状重评）。**

**当前状态：** 外层站点内联一个 callee 后，callee body 里若还留下一个未内联的尾 `zcall`，这个内层
站点的 cancel guard 仍然是保守保留的。临时 probe（指纹 `55c6184e`）用
`outer -> zcall mid -> zcall noinline leaf`：`mid` 是纯尾体、`leaf` 是 `noinline zfn`，所以
`mid` 被 `outer` 内联、`leaf` 的内层站点留在 inline body 里。`--verbose-air` 下：

- Debug 与 `-OReleaseFast`（未 strip）：`outer` 的内层站点后面有 `load(bool)`（`task.canceling`）
  + `z_cond_br`；guard 保留。
- `-OReleaseFast -fstrip`：inline block 被摊平，`outer` 的内层站点直接汇入外层 `ret`；guard 消失。

语义上这条 guard 的取消切断是空的：内层站点的 done 路只到 inline merge，随后是外层的纯返回；没有
caller-authored 指令、结果读或 cleanup。所以这是漏省，不是正确性缺口。**当前没有 pin**，因为改前 IR 是反例。

**机理：两道门叠在一起。**

1. 内层站点的结果读者是到 inline merge 的 `br`。当前 `collectCallResults` 只把唯一 immediate
   `.ret`/`.ret_safe` 委托给 caller-result 位置，其余站点（包括这个 `br` 读者）进入 caller-side
   槽；`callTailShape` 对未委托站点返回 null，所以 `collectCallTails` 在第一道门就跳过。这里是
   内联 merge 的块参数 join，不是普通 block/loop 容器的值汇合；把 `br` 块参数尾一律放开会把
   所有容器尾都变成候选，不能这么做。
2. 即使把第一道门放开，`callContinuationIsPureReturn` 仍在**站点所属的 body**里扫 continuation：
   它只接受 `ret`/`ret_safe`/`ret_load` 以及不落代码的记录，遇到指向 inline merge 的 `br` 仍然
   返回 false。inline block 被摊平时没有这条 `br`，所以第二道门不触发；物化时它一直在。

**候选实现（推荐：受限的 inline-merge continuation，而不是无条件看穿 `br`）：**

1. **BodyTree 暴露 inline merge 关系。** 给 `BodyTree` 加只读访问器，返回一个 body 的 owner
   （inline body 的 owner 是 `dbg_inline_block`/`block` 的 AIR 指令）和父 body；或在现有
   `bodyKind` 旁边加 `inlineOwner(body_id)`。只允许沿着 inline body 的 owner 向上走，不能把任意
   block/loop 的 `br` 当 inline merge。这里有一个实现前必须确认的点：`resolveAnalyzedBlock` 在
   `need_debug_scope == false` 且多返回值时可能把 inline block 物化成普通 `.block`，而
   `BodyTree` 按 owner tag 会把它记成 `.block_body`，与源码 block 无法区分；要么给内联块保留一个
   独立标记（AIR payload 或 BodyTree 的 inline 归属表），要么先只支持 `.dbg_inline_block`
   （`.inline_body`），不要把普通 `.block_body` 放进来。
2. **给 `CallTailShape` 增加一种受限形状**，例如 `inline_merge_then_pure_exit`，携带 inline owner。
   `callTailShape` 只在结果经 inline merge 且父 continuation 通过下面的递归检查时返回它；普通
   容器尾仍然 null。这样既有委托/槽语义不变，只是把“内联 merge 的纯尾”从拒绝面里开一个口。
3. **把 continuation 检查改成携带“当前值”的递归**，而不是只扫描一个 body：
   - 从站点之后扫当前 body；允许不落代码的记录；
   - 若遇到终止成员 `br`，且目标是当前 body 的 inline owner，则在父 body 中从 owner 之后
     继续扫，携带 owner 这个值；
   - 父 body 只接受 `ret`/`ret_safe`（操作数正是携带的值），或下一个 inline-merge `br`（继续递归）；
     遇到 store、call、算术、结果读、普通容器、`z_yield`、`z_call`、cleanup 等一律拒绝；
   - `br` 必须是该 body 的终止成员；用 body 嵌套深度/访问集防环（body tree 本身 parent-first，
     深度有上限）。
4. **保留既有 veto**：站点 cleanup child 含运行期指令时 `collectCallTails` 仍然直接跳过；
   只含无运行期记录的 cleanup 不 veto。内层站点自己的
   `callTailShape` 仍必须成立（当前只有委托或零宽直接返回命中）。
5. **不要选“把 inline block 提前摊平”**：那会丢 `.dbg_inline_block` 的 debug scope，等于为了
   lowering 的省列改 Sema 的调试信息；也不要把内层站点的结果改写成外层结果指针，那会动 inline
   merge 的投递、coercion 与 safety 归属，收益不值得。

**验收：**

- 新 pin：上面的 `outer -> zcall mid -> zcall noinline leaf` 形状，在物化 inline block 的 Debug
  IR 里，内层站点**没有** `task.canceling` load；另加一个控制形状，让 inline merge 之后的父
  continuation 有 caller-authored 指令（例如内联内容之后再计算/读结果），控制形状必须保留 guard。可以扩展现有
  `check-zcall-tail-cancel.py` 的 `EXPECT`，或另开一个只读 IR 的门；门必须能区分“内层站点没有
  guard”和“别的 cancel 读”。
- 运行期取消用例：取消落在内层站点，任务终态 `.canceled`，内层站点之后的 caller-authored 指令不执行；与未
  内联对照的 `frame-bytes` 读数一致（本条只删 `load(bool)` + `z_cond_br`，不改帧字节）。
- 全量 `run-tests`/`run-reject`/`run-unit`/`gates`，以及 `zcall-inline`、`zcall-tail-cancel`、
  `zcall-frame-transfer`、`zcall-pc-store`；ReleaseFast/Small 的定向用例。
- 反例必须保留：普通块参数 merge（loop/block 容器）、父 continuation 有 caller-authored 指令、内层站点
  有 cleanup、`br` 不是终止成员，都不能省 guard。

**取舍：** 收益是每个嵌套尾站点少一次 `canceling` load 与一条条件分支，不减少帧、参数或调用层数；
实现要在 `CallSites` 里加一条跨 body 的受限递归与一个 `CallTailShape` 变体，复杂度高于一条
`br` 分支。重开判据：真实语料出现“内联 compositor 的尾站点”且 IR/尺寸读数值得，或以后把
`CallTailShape` 扩成跨 body 的尾证书；否则保持保守，guard 不影响正确性。

### loop switch re-dispatch 的直接分发（候选）

**优先级：低（候选；loop-switch head 参数化已落地，基于块参数形状重评/重设计）。** 收益只在 loop switch 的 `continue` 重派发路径；当前非零宽路径以 head 块参数 phi 重新派发，零位/折叠路径保留无参数捷径。

**现状：** zfn 的 loop switch 头部用带块参数的 head `z_label(T)` 与 `z_switch_br` 做初始分发；
`continue` 对应的源 `switch_dispatch` 由 `Emitter.emitSwitchDispatch` 改写成带下一个操作数的
`z_br` 回边到 head，head 的块参数 phi 汇合后重新派发。call-result 结果若作 dispatch operand，
先经自己的 call-result 槽 load（或来自普通值）再直接作为 `z_br(head, value)` 的分支实参；
零位/折叠 switch 不建块参数、不建槽、无分支实参，只发 `z_br` head（或 folded case 的 `z_br`）。

普通函数的 `switch_dispatch` 走 codegen 的 `airSwitchDispatch`/`lowerSwitchDispatch`，已经有 direct
dispatch：comptime 已知目标直接 `br`、jump table、`switch` 到 case blocks；z pass 目前没有用这条路径。

**候选（未实现）：** 把 `switch_dispatch` 的 `store + z_br` 回 head 改成在 dispatch 点直接发
`z_switch_br`：
- 非零位：在 dispatch 点直接以 `z_switch_br(next_operand, ...)` 派发到 case body，不再回 head phi；
- 零位/零 case/folded：保持 `z_br` head（或 folded case 的 `z_br`），不生成 switch，也不做比较；
- `switch_dispatch_info` 以 dispatch 点的 `z_switch_br` 为键，复用 `lowerSwitchDispatch`/jump table/权重；
- case 标签直接是 case body 的 `z_label`，去掉 `Case` trampoline；cold 标记落在 case body。

**不做什么：** 非 zfn body 只展开 `@spawn`/`@resume`/`@cancel`，其余 AIR 原地保留；不改普通函数的
`airSwitchDispatch`/`lowerSwitchDispatch`；不把 `switch_dispatch` 从 `Air.Inst.Tag` 删除（普通函数仍
用）；不把 zfn 的 switch 改成 `z_cond_br` 比较链（硬约束）；不移除零位操作数的现有优化。

**验收：** 非零位（head 块参数 phi）与零位（无参数/比较）路径的现有测试/门继续绿；direct re-dispatch 的 LLVM IR 是
`switch`/jump table，不是比较链；cold marker 在 case body 的 `z_label`；`run-tests`/`run-reject`/
`run-unit`/`gates` 全绿；帧版式/行为不变。

### 参考基线：frame.locals 最终四类 slot source（多数已实现）

**优先级：参考条目（无新增正确性缺口；多数机制已存在）。**

参考基线把 `frame.locals` 的 slot source 归为四类（当前实现另有 `block_param` 与 `ret_slot` 两类，见 `FrameSlotSource`）：

1. **`alloc`**：`PointerFlow` 判定跨挂起访问/地址观察或地址逃逸时进帧。已实现：源 `.alloc` 不发射，所有 uses 改写为 `frame.locals[i]` 字段指针；留在原生栈上的 `.alloc` 仍发射原指令（`BodyPrologue.rewriteStorage`、`Emitter` 的 `.alloc` 分支）。
2. **`register_value`**：有运行期位的值定义，至少一个 emitted reader 与 def crossing 时进帧。已实现（`SpillAnalysis`/`BodyPrologue.emitSpills`）：def 点 store 到槽；仅 crossing reader 进入 `groupReaders`，每个 crossing group 一条 slot load；非 crossing reader 保持原 def ref，不改写、不发 load；无 reader 或只有 debug record 不开槽、不改写。覆盖普通值定义：`load`、`struct_field_val`、`array_elem_val`/`slice_elem_val`/`ptr_elem_val` 等字段/元素访问、算术/转换与普通 `.call` 结果；`isRegisterValue` 是排除 body container 与 `non_register` 的保守补集判定，`alloc`/`arg`/`ret_ptr`/z 原语由各自 source 处理；不产生值的副作用 tag（`store`/原子写/`prefetch` 等）虽落入该集合，但无 reader ⇒ 无 crossing、无槽、无 def store、无 slot load、无 AIR 改写，属于无害的保守分类。
3. **`call_result`**：来源为 `.caller_result` 委托、共享 `.stack` 槽、`.frame` 槽。委托仅用于唯一 immediate `.ret`/`.ret_safe`、两侧经 `resolveInferredErrorSetUnion` 解析后 UserRet 精确相同且 caller 有运行期结果位置；callee 自己的 `ret_ptr` 结果位置由 `PointerFlow` 判定为 direct 或 frame 槽 + 终态复制，保证隐藏结果位置只由终态写入。委托写 caller 隐藏结果位置，无槽无 load/store，不是独立挡位。其余站点由 callee 写结果槽，caller 所有 reader 从槽读回并按 `SlotLoads` 分组：无 crossing 的入口区 `.stack` 槽共享一个 entry-zone alloca（大小/对齐取各站点最大值，每站点按自身类型取 bitcast 指针）；任一 crossing 用 `.frame` 槽。无 reader 站点仍建 `.stack` 槽并传合法对齐结果指针（ABI 契约），只是不装 load。取消 guard 仅对委托纯 ret 与零宽纯 ret 省略。
4. **`resume_value`**：保持独立 source，不并入 `register_value`；三档行为见 `参考基线：resume value 保持独立放置（无 reader / 全非 crossing / 任一 crossing 三档）`。`.direct` 与 `.frame` 的 materialize/分组/save-reader 复用已在 `serveResumeValueReads`/`serveDirectResumeValueReads`/`serveGroupedResumeValueReads` 与 `Emitter.emitResumeValueSave`/`redirectSaveReaders` 中实现；无 reader 不发 state access、payload／slot 指针与 load（`serveResumeValueReads` 先收 emitted reader，全部无 reader 时不调用 `payloadStatePointer`），由 `tests/zfn-resume-value-no-reader.zig`／`tests/zfn-resume-value-void.zig` 与 `resume-value-load` 门钉住。

**边界与现状：**

- `frame.params` 与 `frame.child` 是其他组，不算 `locals` 的 source；隐藏参数/形参走 `FrameLayout` 参数组与 `ParamFact`。
- `FrameSlotSource` 有 `alloc`/`call_result`/`resume_value`/`block_param`/`register_value`/`ret_slot` 六个来源；call-result 只剩 `.caller_result` 委托不占 `FrameSlotSource`，`.stack` 与 `.frame` 是仅有的非委托结果槽来源。
- `resume_value` 的 `.none` 是行为分档名，不是当前 placement 枚举成员；无 reader 在今天 `resume-value-placement` 里计入 `direct`（无 load/store）。若未来要独立 `.none` 档名，需同批改日志 schema/audit/门，否则保持按行为规则记录。
- `FrameSlotSource` 的每个成员都由 `FrameLayout.local_sources` 记录并进入 `PlacementAudit` 的 `locals-placement` 分区断言；新增 source 必须同步放置事件、`maintenance.md` 与 placement 门。

**已实现、无需改动：** `alloc` 的栈/帧放置与 uses 改写；`register_value` 的 crossing 过滤与 group load 共享；`resume_value` 的 direct 分组 load 与 frame 的 `%v` 复用/跨段 slot load；`call_result` 的 caller-result 委托、共享 `.stack`/`.frame` 槽与槽内 load 分组。

**优化候选（不改变四类 source）：**

- 多个 framed yield 共用一个 `task -> state` 指针派生：当前 `Emitter.emitResumeValueSave` 每个 framed yield 各发一次 `TaskAbi.emitStateAccess`；`payloadStatePointer` 只在 body 级为有 reader 的 direct yield 发一次。共享一份 state 指针可减少 Debug 下重复的 `bitcast`/状态字段指针（Release 下 LLVM 通常可 CSE；属低优先级候选，不改变帧字节与语义）。

**命名保持：** 保留 `register_value` / `isRegisterValue` / `register-value-placement` / `register-value-load` 等现有名字，不改 `air_value` / `ssa_value` / `virtual_register`：四类 source 都产生 AIR value，`air_value` 会抹掉“普通 SSA/虚拟寄存器式值 vs ABI/地址/suspend 来源”的区分；`isRegisterValue` 是保守 tag 补集而非“能产值”谓词；AIR 整体也不是正式 SSA。若担心“寄存器”被误读为物理寄存器，只补 `glossary.md` 的说明，不做跨日志/门/测试的大改名。

### 参考基线：resume value 保持独立放置（无 reader / 全非 crossing / 任一 crossing 三档）

**优先级：参考基线（设计固化；无 reader 行为已实现并由门钉住）。**

**结论：** `resume_value` 保持为独立的放置路径与 `FrameSlotSource.resume_value`（仅 frame 档
占槽），不并入通用 `register_value` spill；两者只共享 `SlotLoads` 的分组/合并/preheader/
branch/delivery 引擎与 `FrameLayout` 的槽分配机械。理由是 `@yield` 结果不是 caller 侧 SSA def：
其存储来自 task `.resuming` payload，无 crossing 时应把 load 推迟到 reader 分组处，无 reader 时
完全不 materialize；通用 register-value 的“continuation 处先 materialize load 成 def，再按
crossing spill”会强制无 crossing/无 reader 也发提前 load，失去这两档的惰性收益。

**三档模型（按 emitted reader）：**

**AIR 形状：** `_ = @yield()` 仍产生 `.z_yield` 指令及其 `ResumeArg` 结果 ref，只是没有 emitted reader；`ResumeArg = void` 的 `@yield()` 仍产生 `.z_yield`，结果零宽进入 `resume_value_zero_width`，无任何 payload 材料。

1. **无 reader**：continuation 不发 `load %task.payload`；无 store/load/ref 改写；也不发只为
   materialize 服务的 state/payload 指针材料。`serveResumeValueReads` 先收集 emitted reader，0 reader 的
   yield 直接跳过：不建 payload 指针、不建 frame slot；全部 yield 都无 reader 时连 `payloadStatePointer`
   的 task/state access 也不发。`ResumeArg = void` 仍走 `resume_value_zero_width`，同样无 payload 材料。
   钉子：`tests/zfn-resume-value-no-reader.zig` 与 `tests/zfn-resume-value-void.zig`；
   `resume-value-load` 门读 pre-opt IR 断言无 task-field／payload 指针，`.direct` 对前者仍由
   `resume-value-placement` 记 `total=1 direct=1 frame=0 direct_bytes=4 frame_bytes=0`（后者不进该事件）。
2. **有 reader 且全部非 crossing**：`.direct`；不在 continuation 发 load。每个
   `SlotLoads.groupReaders` 组从 `.resuming` payload 发自己的 load（现有 `serveDirectResumeValueReads`
   → `groupReaders`/`installGroupedLoads`），循环/分支/preheader 共享规则不变。
3. **任一 reader crossing**：分配 `frame.locals` 槽（`FrameSlotSource.resume_value`）；
   continuation 立即 `%v = load %task.payload; store %frame.locals[i], %v`（同 register-value
   def-store：不能推迟到下一 segment，每次 drive 重新进入函数，SSA/寄存器 ref 不跨 drive 存活）。
   然后走通用 `SlotLoads` 引擎：从 continuation 起同 segment 的 reader 组直接改写为 `%v`
   （不再发 payload load）；只有 crossing 组的各 group 从 `frame.locals[i]` 发 load。当前由
   `serveGroupedResumeValueReads` 分 `resume_value_save_readers`（经 `redirectSaveReaders` 指向 `%v`）与
   `slot_readers`（分组 slot load），`emitResumeValueSave` 发 `%v` 与 store。

同 segment 判定必须与 placement 的 crossing 判据同源（`SuspensionGraph.zInstResultStaysInSegment` 的 `.z_value`
查询与 `resumeSaveReachesReader` 的 continuation 起点语义对齐），避免分派与槽决策漂移；
`resume-value-load` 日志与 `resume-value-placement` 的 `direct`/`frame` 计数继续分别记录读者 load
数与放置，frame 槽计入 `locals-placement`。

**不做：** 不把 yield 并入 `SpillAnalysis` 的 `register_value`；不把 `.z_yield` 塞进
`isRegisterValue`；不在无 reader/全非 crossing 时提前 load；不改 `zcall_result`（其跨函数结果槽
与 `resume_value` 是不同来源，仅共享 `SlotLoads` 分组）。

**验收：**

- 新增/补充无 reader 的有运行期位 `_ = @yield()` 用例：`resume-value-placement` 记 `direct`、无
  `resume-value-load` 行、IR 无 payload load/state-payload 指针材料（或至少无 load/store）、无帧
  槽、帧字节不变；`ResumeArg = void` 的 `@yield()` 仍走 `resume_value_zero_width`，无任何 payload
  材料。
- 全非 crossing 多组（分支/循环/preheader）用例保持每组 load 从 payload、continuation 无提前
  load；`resume-value-load` 的 `direct` pin 不变。
- crossing 用例保持 continuation `%v` + frame store；同段 reader 直接引用 `%v`，仅 crossing 组
  发 frame slot load；`resume-value-placement` `frame` 计数、`FrameSlotSource.resume_value`、
  `locals-placement`、`frame-bytes`、`placement-reach`/`resume-value-load` 门与 pin 同步；现有
  `tests/zfn-resume-value-load-*`、`tests/resume-value-placement.zig` 保持覆盖。
- 文档同步：`docs/maintenance.md`（`serveResumeValueReads` 三档、无 reader 规则）、`docs/glossary.md`
  （resume value 行）、`docs/discussions/2026-11-04-placement-family.md` 与结果位置讨论档；全量
  `run-tests`/`run-reject`/`run-unit`/`gates` 绿，移除本条目时写明实现位置与读数。

### `@bitCast` 对元素无布局的数组漏拒，comptime 值触发编译器断言

**优先级：最低（上游既有 bug，不是本 fork 引入；修法明确，排在所有 open 条目之后）。**

**当前状态：** 在指纹 `4cabff5ea9a99ba2c8b3923efec6380efae6423f1b479527f4cf132973e162ab` 上，
`tests-bug/bug-bitcast-array-auto-struct-layout-crash.zig`、`...-optional-layout-crash.zig`、
`...-error-set-layout-crash.zig` 三份 exhibit 稳定复现编译器中止：auto-layout struct、非
ptr-like optional、`anyerror` 作数组元素时，`[1]T → [1]u16` 的 `@bitCast` 都是 `rc=134`
（SIGABRT）；第一份在 `-OReleaseFast` 下同样中止。`./zig ast-check` 返回 0，必须走到 Sema
才现形。同一 auto-struct 数组改成运行期未知值反而编译通过，comptime 与 runtime 两条路径
判决不一致。本条只登记，未改 `src/`。

**机理：** `zirBitcast` 的拒绝分支覆盖顶层的 `.error_set`、`.optional`、auto layout 的
`.struct`／`.union`（`src/Sema.zig:12403`、`:12467`、`:12450`、`:12513`），但 `.array`／`.vector`
在两个 switch 里都是无条件放行分支（`:12455-12459`、`:12518-12522`），没有检查元素布局。`resolveLayout` 对数组只递归解析元素
布局、不拒绝（`src/Type.zig:3644`），而 `Type.hasWellDefinedLayout` 对数组恰恰按元素判定
（`:698`），对 auto struct、非 ptr-like optional、error set 都是 false。comptime 值进入
`sema.bitCastVal`（`src/Sema.zig:33222`），撞上 `src/Sema/bitcast.zig:85` 的
`assert(val_ty.hasWellDefinedLayout(zcu))`，把非法输入变成 SIGABRT。

**边界：** 上游 0.15.2 基线有同一断言（`git --git-dir=.git-upstream` 的
`src/Sema/bitcast.zig:85`），不是本 fork 引入；但本仓 `tests-reject/` 的契约是“优雅拒绝，
不得崩溃”。本条只管布局漏拒，与 error set／enum 的 note 缺口、float↔int 的数值转换语义是
三件事，后两者另行决策。

**候选修法与验收：** 在 `zirBitcast` 对 `.array`／`.vector` 的 dest 与 operand 各查一次元素
类型的 `hasWellDefinedLayout`，沿用现有 “does not have a guaranteed in-memory layout” 诊断
优雅拒绝；不要把 `bitCastInner` 的断言改成兜底返回错误，那会让前端继续放行非法类型。修后
三份 exhibit 转成 `tests-reject/rej-bitcast-array-<variant>-no-layout.zig`，用 `// error:`
钉住诊断，`run-reject.sh` 全绿、`annot` 门 mismatch=0，`run-bug.sh` 空池（rc=2），
`gates.sh` 默认全量绿；comptime 与 runtime 两条路径都不得再接受该形状。

### 普通函数的零位 switch 操作数在后端 jump table 规划处崩溃

**优先级：最低（上游既有 bug，不是本 pass 引入；先按上游形状修，不为它改测试期望，排在所有 open 条目之后）。**

**当前状态：** `tests-bug/void-switch-ordinary.zig` 从 `tests-probe/` 移入；在 stage3 构建指纹
`4cabff5ea9a99ba2c8b3923efec6380efae6423f1b479527f4cf132973e162ab` 上 `CRASH rc=134`，栈首是
`src/codegen/llvm.zig:6818 airSwitchBr` 的 tag 白名单 `else => unreachable`（移动前
`run-probe.sh void-switch-ordinary` 的 1/1 读数见 `work/log/run-probe-1207-145810`）。
`tests/zst-loop-switch-*` 钉的是 z pass 内已折叠的同形状，两者仍可对照。

**机理：** 带 `continue :sw` 的 switch 使操作数留在运行期；0.15.2 Sema 只拦 comptime-only 类型，
零位运行期类型（`void`、`u0`、单变体 enum）照样发 `loop_switch_br`。后端 `airSwitchBr` 的 jump
table 规划假定操作数有运行位且 case 列表非空：tag 白名单落到 `unreachable`，`lowerValue` 走到
`Builder.intType(0)`，`switchCaseItemRange` 解包 null。上游自 0.16.0 起在 Sema 按
`onePossibleValue` 折叠成 `loop`/`block`（`continue` 发 `repeat`），并让 `switchCaseItemRange` 返回
`?[2]Value`（`docs/port-checklist.md` §9）。

**边界：** z pass 的零位 loop switch 折叠（`singleValueRef`）本来就覆盖 zfn 体内这类操作数；
本条是后端／上游形状，不是 pass 引入，不靠改测试期望消掉。`tests/zst-loop-switch-*` 继续作为
pass 内正例。

**候选修法与验收：** 把上游两处形状拉进来，或在本仓后端做等价折叠；不要把 `unreachable` 改成
吞掉错误的兜底。修后该文件的 `machine()` 应返回 1（自带 `@panic` 断言），转正到
`tests/void-switch-ordinary.zig` 并从 `tests-bug/` 删除；`run-bug.sh` 不再包含该 exhibit，
`gates.sh` 默认全量绿，且按 `port-checklist.md` §9 复核 pass 的折叠是否已冗余。

## 2. 当前水线（唯一基准）

指纹 `769f46aef86672fe5b935135c0678bfa34b1f0cbd331ac8e5241e042e2cf1adf`（`build/stage3/.source-stamp`，取自二进制 `zig version` 的 `+co.` 之后；`build.zig` 的 `sourceFingerprint` 现算，内容指纹，跨机可比；下方构建、矩阵与门读数属于该指纹的最近一次完整水线）。
当前源码形态（2026-12-26，机制描述对应工作树）：`zcall`/`zfor` 的 cancel cleanup 克隆站点作用域链上 live 的 plain `defer` 与 `errdefer`（错误退出 cleanup 集合，内层先、同层逆声明序）；`errdefer |err|` 在 cleanup 展开绑定合成常量 `error.ZTaskCanceled`（单元素错误集 `error{ZTaskCanceled}`），由 AstGen 的 `.error_value("ZTaskCanceled")` 与 Sema 既有 `zirErrorValue` 展开，不进入任何 UserRet/返回错误集，也不新增 ZIR/AIR tag；`inline_site_clean = cleanup.len == 0 and !defer_counts.have_err` 与 guard 保留/空体省略判据保持不变。扁平 zfn CFG 的块参数由 `z_label(T)` 定义、`z_br(label, arg)` 携带分支实参，`BlockParams` 统一登记源容器 join、runtime-bit loop-switch head 与 stack 参数 merge，放置/load 账目为 `block-param-placement`/`block-param-load`；`Session`/`Plan`/`CallSites`/`ValueRequests`/`SpawnAllocs`/`FrameLayout`/`Storage`/`FlatBody` 组织 lowering 状态与阶段（`Session.expandSpawn`、`Plan.prepareEmission` 收纳块参数物化、`PlacementAudit.report` 在 prologue 之后读取 `FlatBody` 实际发射的 entry-zone alloca 与 AIR 形状），settle 相位由值族 owner 的单一入口自行判决（`ValueRequests.settle`，`CallSites.settle`），`Storage.build` 只做纯帧槽布局并返回借用各 owner 的只读视图（`Storage.isOutsideFrame` 合并 alloc/spawn/direct-resume/stack-call 查询，`FrameSignature` 只问该视图），返回位置由 `ValueRequests.RetLocation` + `ValueRequests.ret_frame_slot`/`FlatBody.ret_frame_slot_ptr` 表达（`ValueRequests.RetLocation.decide`/`Storage.build` 的 ret-slot 步骤）；`CallSites.collectCallResults` 直接填充事务私有 call-result 策略表（失败由 `Session.deinit` 释放），`BodyPrologue.emitEntryStorage` 发射共享 entry-zone 栈材料并存入 `FlatBody`；ABI 尺寸与对齐查询统一走 Sema 路径（`abiSizeSema`/`abiAlignmentSema`）；`TagSets` 以 `emits_nothing`/`no_op_debug_arm` 钉住 `dbg_arg_inline` 丢弃，`check-borrow-lifetimes.py` 以 source-ast 按所属容器/文件根作用域证明 `slice_return` 的 owned 容器 getter（source-ast schema 17 同时为匿名返回容器发布独立字段窗口，容器顺序检查覆盖成员、直接方法与嵌套容器）；`BodyPrologue.emitSpills` 消费 `SpillRecord` 记录的 `DefSource` 而不重读 AIR tag，持有目标 owner 的调用方直接用 owner 接口、否则走 `Storage` 最终存储事实查询；reader 资格统一经 `EmissionOrder.readersOf`（`InstView.isEmittedRead`），call-result/resume-value 同段判据统一为 `SuspensionGraph.zInstResultStaysInSegment`；接口归口与链式访问见 `conventions.md` §7，`AirView` 以私有 `airOf` 和公开薄包装收口 AIR 读取；各 lowering owner 的字段访问经 owner API 收口（`BodyTree`/`BlockParams`/`Plan`/`FlatBody`/`EmissionOrder`/`LoweredTry`/`SuspensionGraph`/`ZFnAbi`/`InstView` 等提供只读切片或语义查询，跨 owner 测试夹具同样只走公开 API）；逐函数日志统一带 `func=`；机制与取舍见 `docs/discussions/2026-12-18-block-params.md`、`docs/discussions/2026-12-22-session-state-ownership.md`、`docs/z-spec.md` 与 `docs/maintenance.md`。

- 编译器：`./work/build.sh` **BUILD OK**，stage3 **ReleaseSafe**、`0.15.2+co.769f46ae...`（安全检查全开、panic 文本、完整调试符号；`build.sh` 另传 `-DZIG_STAGE3_DEV_DIAGNOSTICS=on`（CMakeLists 翻译成 `-Dlog -Ddebug-extensions`，单独设 optimize 不会隐式带上），`src/main.zig` 的 `log_level` 与分配器把 ReleaseSafe 划到开发档）。
- Debug 全量：`./work/run-tests.sh` **882/882 PASS**；`./work/run-reject.sh` **152/152 REJECT**；`./work/run-unit.sh` **162/162 PASS**（删除 OOM 暂存原子性单测后为 162）。
- 结构门：`./work/gates.sh` **pass=65 red=0 skip=0**；全量 `./work/gates/sweep.sh` **pass=210 fail=0 skip=0**（本轮已重跑）。
- Release 定向：`-OReleaseFast` 与 `-OReleaseSmall` 各跑 5 个定向用例（`cancel-cleanup-errdefer`、`cancel-cleanup-errdefer-erru`、`zcall-tail-cancel-cleanup`、`zcall-tail-cleanup-noop`、`zfn-inline-cancel`）均 PASS；完整 Release 矩阵、`run-coroutine-cost.sh bench-resume`、`run-bug.sh`、输出一致性对照、全量帧字节与参数普查、`shape-matrix.py metrics`、`run-shape.sh`、全量 `run-probe.sh`、`run-cross-targets.sh`、`slot-load-census.py` 未重跑。
- 在账 bug：`tests-bug/` 保留三份 `bug-bitcast-array-*-layout-crash` 与 `void-switch-ordinary`（`run-bug.sh` 本轮未重跑，既有 crash=4/4 记录）。

适用范围：每条读数在它标注的指纹上测得；未跑的模式不隐含通过。内存与墙钟读数跨机不可比。
