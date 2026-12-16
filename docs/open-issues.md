# z-dialect 待办（open issues）

> 本文件只放两样：**当前 open 的事项**与**当前水线**。
> 已关闭实现的判词写在承载该规则的文档、源码注释与测试里；“不做”的裁定与重开判据在 `closed-issues.md`；
> 语义、窄拒绝与良构条件以 `z-spec.md` 为准；命令、报数口径、取证纪律与测量方法在 `conventions.md`
> （§2 命令，§4 取证）；失败与诊断在 `failure-handling.md`。过程与旧读数用 `git log` 查。

## 1. 当前 open 条目

### `@bitCast` 对元素无布局的数组漏拒，comptime 值触发编译器断言

**优先级：稍低（上游既有 bug，不是本 fork 引入）；修法明确。**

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

**优先级：稍低（上游既有 bug，不是本 pass 引入）；先按上游形状修，不为它改测试期望。**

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

### 内联体的尾 `zcall` 穿过 inline merge 省略 cancel guard

**判据与取消语义见 `z-spec.md` §5.2／§5.5 及 `2026-12-08-zcall-site-inline.md` §5.2；本条只是
lowering 的保守漏省，不改变源码判据。**

**优先级：低（纯 lowering 的漏省；不影响正确性，排在 `frame.params` 与 loop switch 两条候选之后）。**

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

1. 内层站点的结果读者是到 inline merge 的 `br`。按 `collectCallResults` 的单读者规则，它落
   `CallResultTarget.value_container`；`callTailShape` 对 `.value_container` 直接返回 null，所以
   `collectCallTails` 在第一道门就跳过。这里是内联 merge 的值容器，不是普通 block/loop 的容器；
   把 `.value_container` 一律放开会把所有容器尾都变成候选，不能这么做。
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
   `callTailShape` 只在 `value_container` 的容器等于该站点的 owner、且父 continuation 通过下面的
   递归检查时返回它；普通 `.value_container` 仍然 null。这样 `targetAcceptsCalleeResult` 的类型
   检查、`store_filled` 等既有语义不变，只是把“内联 merge 的值容器”从拒绝面里开一个口。
3. **把 continuation 检查改成携带“当前值”的递归**，而不是只扫描一个 body：
   - 从站点之后扫当前 body；允许不落代码的记录；
   - 若遇到终止成员 `br`，且目标是当前 body 的 inline owner，则在父 body 中从 owner 之后
     继续扫，携带 owner 这个值；
   - 父 body 只接受 `ret`/`ret_safe`（操作数正是携带的值），或下一个 inline-merge `br`（继续递归）；
     遇到 store、call、算术、结果读、普通容器、`z_yield`、`z_call`、cleanup 等一律拒绝；
   - `br` 必须是该 body 的终止成员；用 body 嵌套深度/访问集防环（body tree 本身 parent-first，
     深度有上限）。
4. **保留既有 veto**：站点有 cleanup child 时 `collectCallTails` 仍然直接跳过；内层站点自己的
   `callTailShape` 仍必须成立（例如 `store_then_ret_load` 的 store 仍要 `store_filled`）。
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
- 反例必须保留：普通 `.value_container`（loop/block 容器）、父 continuation 有 caller-authored 指令、内层站点
  有 cleanup、`br` 不是终止成员，都不能省 guard。

**取舍：** 收益是每个嵌套尾站点少一次 `canceling` load 与一条条件分支，不减少帧、参数或调用层数；
实现要在 `PlanTables` 里加一条跨 body 的受限递归与一个 `CallTailShape` 变体，复杂度高于一条
`br` 分支。重开判据：真实语料出现“内联 compositor 的尾站点”且 IR/尺寸读数值得，或以后把
`CallTailShape` 扩成跨 body 的尾证书；否则保持保守，guard 不影响正确性。

### loop switch re-dispatch 的直接分发（候选）

**优先级：稍低（低于 `frame.params` 两条候选）。** 收益只在 loop switch 的 `continue` 重派发路径；先保留现有 `store_filled`／零位捷径。

**现状：** zfn 的 loop switch 头部用 `z_switch_br` 做初始分发；`continue` 对应的源
`switch_dispatch` 由 `Emitter.emitSwitchDispatch` 改写成 store 下一个操作数 + `z_br` 到 head，
head 从槽位 load 后重新派发。两条优化已经实现，必须保留：
- `store_filled`：callee 已把结果写进槽位，store 跳过，只发 `z_br` head；
- 零位操作数：无槽位，无 store，也无 head load/比较；只发 `z_br` head，head 只有 fold 的
  `z_br`（或零 case 的 else `z_br`）。

普通函数的 `switch_dispatch` 走 codegen 的 `airSwitchDispatch`/`lowerSwitchDispatch`，已经有 direct
dispatch：comptime 已知目标直接 `br`、jump table、`switch` 到 case blocks；z pass 目前没有用这条路径。

**候选（未实现）：** 把 `switch_dispatch` 的 `store + z_br` 回 head 改成在 dispatch 点直接发
`z_switch_br`：
- 非 `store_filled`：store 下一个操作数到槽位，用操作数（或从槽位 load）做 `z_switch_br` 的 operand；
- `store_filled`：不 store，从槽位 load 出 dispatch 值，做 `z_switch_br`；
- 零位/零 case/folded：保持 `z_br` head（或 folded case 的 `z_br`），不生成 switch，也不 load/比较；
- `switch_dispatch_info` 以 dispatch 点的 `z_switch_br` 为键，复用 `lowerSwitchDispatch`/jump table/权重；
- case 标签直接是 case body 的 `z_label`，去掉 `Case` trampoline；cold 标记落在 case body。

**不做什么：** 非 zfn body 只展开 `@spawn`/`@resume`/`@cancel`，其余 AIR 原地保留；不改普通函数的
`airSwitchDispatch`/`lowerSwitchDispatch`；不把 `switch_dispatch` 从 `Air.Inst.Tag` 删除（普通函数仍
用）；不把 zfn 的 switch 改成 `z_cond_br` 比较链（硬约束）；不移除 `store_filled`/零位操作数的现有
优化。

**验收：** `store_filled`（无 store、有 head load）/零位（无 slot/store/load/比较）路径的现有测试/
门继续绿；direct re-dispatch 的 LLVM IR 是
`switch`/jump table，不是比较链；cold marker 在 case body 的 `z_label`；`run-tests`/`run-reject`/
`run-unit`/`gates` 全绿；帧版式/行为不变。

### source-ast 桥把函数签名里的 `if` 归给函数，客户端校验拒绝整份记录

**优先级：稍低（源码索引桥的边界盲区，不影响编译器产物；但会让按 `src/` 批量索引的工具在
读文件阶段失败）。**

**当前状态：** `work/source-ast/run.sh src/dev.zig` 与 `work/source-ast/run.sh src/link.zig`
都能产出事实，但 `zig_source_ast_client.load_file` 在读取时抛出
`SourceAstError: ...: a conditional names a function whose body does not hold it`。
`src/dev.zig:358`、`:364`、`:373` 的 `check`/`checkAny`/`checkAll` 返回值是
`if (env.supports(...)) ... else noreturn`，`src/link.zig:566` 的 `File.cast` 返回值是
`if (dev.env.supports(...)) ?*tag.Type() else ?noreturn`；这些 `if` 都位于函数签名的返回类型里，
在声明范围内、在函数体 `{...}` 之前。

**触发边界：** `if` 表达式出现在函数签名／类型位置（至少包括返回类型）而不在函数体内。
源码索引桥生成 conditional 事实时，`containingFunction` 按函数的整个 `span`（含参数表、返回类型）
判断包含关系，于是把签名里的 `if` 归到该函数；客户端校验要求 conditional 的 span 落在该函数
`body_span` 内，因而拒绝整份文件。没有该边界的语法正常文件（如 `src/z_lowering/ParamFact.zig`）
可以加载。

**机理：** `work/source-ast/zig_source_ast_index.zig` 的 conditional 构造用
`containingFunction(index.functions.items, span, ...)`（约 `:539-545`），该 helper 比较
`candidate.span`（`:1120-1133`）；`zig_source_ast_client.py` 的 conditional 校验（`:249-255`）
要求 `owner.body_span` 包含它。对 `pub fn check(...) if (...) A else B { ... }`，`if` span
（`src/dev.zig` 的 `check` 为 11139..11184）落在 `FunctionFact.span`（含签名）内但早于
`body_span`（11185..11337）。同样的 `containingFunction(span)` 也服务 switch／loop／return
事实，需在同一修法里确认签名位置的 switch 是否同形，避免下一个类型位边界再次让整份记录不可读。

**候选修法与验收：** 让 conditional 的 owner 判定使用函数 `body_span`（与
`insideFunctionBody`／客户端校验的契约一致），签名／类型位置的 `if` 发布为
`function: null`，不改变它在文件中的 span；或若消费者确实需要“声明级”归属，则在桥与客户端
同时区分声明归属和 body 归属，而不是让一个 `function` 字段同时承担两种语义。补一个
source-ast 单测：`fn f() if (cond) A else B { ... }`（以及签名位置的 `switch` 若同受影响）能被
`load_file` 加载，并断言该 conditional 的 `function` 归属符合选定语义。验收：
`work/source-ast/run.sh` 自测与 `check-source-ast-bridge.sh` 全绿，`load_file` 对
`src/dev.zig`/`src/link.zig` 成功，按 `src/` 全量批量扫描不再因该边界 fail-closed；
`work/gates.sh` 默认全量绿。

## 2. 当前水线（唯一基准）

指纹 `539fe8975b6fa7a1f8441152a4e649fab1b6e5d71eed0959cd6d2bc8fac59f27`（`build/stage3/.source-stamp`，取自二进制 `zig version` 的 `+co.` 之后；`build.zig` 的 `sourceFingerprint` 现算，内容指纹，跨机可比）。
本水线（2026-12-16 隐藏参数角色收敛、空 tuple 元数据与 `params` 属性：`AstGen.ZHiddenParam` 枚举作为隐藏参数顺序/数量的唯一来源，`z_hidden_param_count` 由它派生，AstGen 生成循环、`TaskAbi.Head.resolve` 校验、`BodyPipeline.splitBodyParamInsts` 与 codegen `addZfnHiddenParamAttrs` 全部按角色 `switch`/驱动。`StackParams` tuple 对每个 zfn 都发布，无 `stack` 参数时为规范空元组 `.empty_tuple_type`（size 0、align 1），`ZFnParamFact.hasStackParams()` 判断是否非空；`stackParamsType()` 返回必有的 `Type`，`ZHiddenAbiTypes.stack_params_ty` 与后端角色 `switch` 无可空分支，lowering 的 `orelse abortCompilation` 全部去掉，存储/alloc/merge label 的物理分支保留。`params` 在 tuple 非空时重述 tuple `align` 与 `dereferenceable_or_null(tuple_size)`，零字段 tuple 保持 `align 1` 且不声明 extent，`check-zfn-abi-attrs` 同时钉零字段与非空两例。其上保留 2026-12-16 参数 load 环判定：`SuspensionGraph.inCycle` 改为纯结构 CFG 环查询并移除 `@yield` 切边，`is_yield` 只保留给 `driveRootsAtOrBefore` 的硬 drive 边界；`SlotLoads.readerInCycle` 以结构环开 preheader 候选，参数源在 `preheaderFor` 被拒时走 entry fallback；`zfn-param-yield-tail`、`zfn-param-switch-dispatch-after-yield` 与新增 `zfn-param-yield-condition` 钉 `entry` 锚点。其上保留 2026-12-15 zfn 分支/`try` 覆盖点：`-ffuzz` 下源码 `cond_br` 两臂与 `try` 错误臂的覆盖点随 `ZCondBr` 到目标 `z_label`，在块入口发与普通函数相同的 counter/pc；`z_switch_br` 同上游 `switch_br` 不携带覆盖点；非 `-ffuzz` 构建不创建 fuzz table，不发 counter 或 blockaddress，`-ffuzz` 下 pc 表对非入口块取 `blockaddress`，带覆盖点的 zfn 与普通函数同受 LLVM 永不内联约束。stack 参数传递：zfn 机器签名恒为四参 `(task, frame, result, params)`；每个多值用户参数由 `ParamFact.init` 分为 `stack`／`frame` 并在 `Zcu.zfn_param_facts` 与帧类型同批发布。`frame` 参数继续占 `frame.params` 槽；`stack` 参数打包进 callee 的 `StackParams` tuple 经 `params` 传入，不进任务帧。`zcall` 站点共享一份 entry-zone tuple 存储（最大 `abiSize` 与最大 `abiAlignment` 独立取最大）和一个 `?*const anyopaque` 指针槽，setup 存 tuple 指针、resume 存 null，汇合后只发一条 call；空 tuple 直接传 typed null 且不分配；`@spawn` 每站点自持普通栈 `.alloc`（`SlotLayout.spawn_stack_allocs`）。`stack` 字段 load 走 `SlotLoads.groupReaders` 的无 entry 回退路径，每组在锚点前置片段中派生 `optional_payload`→`bitcast`→`struct_field_ptr`→`load`；`frame` 参数保留 entry 回退与 `param-load` 的 `entry` 锚点。`Delivery` 只把 `frame` 参数当 `.param` 根。调试信息：`frame` 参数保留序言 `dbg_param_ptr`（`arg_no` 按源码参数序），`stack` 参数在每个非 absorbed 组的字段 load 锚点各发 `arg = 0` 的 `dbg_var_val` 值记录，resume 后不可用。机制、取舍与验收钉子见 `docs/discussions/2026-12-15-stack-param-passing.md`、`docs/discussions/2026-12-15-stack-param-passing-implementation.md`、`docs/z-spec.md` 与 `docs/maintenance.md`；覆盖点边界见 `docs/z-spec.md` §4 与门 `zfn-coverage`／`dispatch-shape`）：

- 编译器：`./work/build.sh` **BUILD OK**，stage3 **ReleaseSafe**、`0.15.2+co.539fe897...`（安全检查全开、panic 文本、完整调试符号；`build.sh` 另传 `-DZIG_STAGE3_DEV_DIAGNOSTICS=on`（CMakeLists 翻译成 `-Dlog -Ddebug-extensions`，单独设 optimize 不会隐式带上），`src/main.zig` 的 `log_level` 与分配器把 ReleaseSafe 划到开发档）。
- Debug 全量：`./work/run-tests.sh` **834/834 PASS**（含新增 `zfn-param-yield-condition`）；`./work/run-reject.sh` **150/150 REJECT**；`./work/run-unit.sh` **159/159 PASS**。
- 结构门：`./work/gates.sh` **pass=65 red=0 skip=0**。
- Release 定向：`./work/run-coroutine-cost.sh bench-resume` 的 ReleaseFast z **1,358 ps/resume**（native 1,708）、ReleaseSafe z **1,282 ps/resume**、Debug z 7,297 ps；`zfn-param-yield-*` 三例在 ReleaseFast／ReleaseSafe 各 3/3 PASS；全量 Release 测试未在本指纹重跑。
- 本指纹未重取的面：输出一致性对照、ReleaseFast/ReleaseSmall 全量、全量帧字节与参数普查、`shape-matrix.py metrics`、`run-shape.sh`、`gates/sweep.sh`、`run-bug.sh`、`run-probe.sh`、`run-cross-targets.sh`，以及放置仪器的全量汇总（`slot-load-census.py`）。

适用范围：每条读数在它标注的指纹上测得；未跑的模式不隐含通过。内存与墙钟读数跨机不可比。
