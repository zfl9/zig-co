# 术语表

> 本表定义 lowering pass 及与其交界的语言、ABI 与运行期术语；每条给出定义和代码或文档锚点。

## 分层词（语言 / 模型 / 原语 / ABI / 用户态）

| 词 | 定义 | 锚点 |
|---|---|---|
| 语言扩展 | Zig 上新增的关键字、builtin 与配套类型／求值规则。 | `docs/z-spec.md` §1；`lib/std/zig/AstGen.zig` z token 分派 |
| `z coroutine` | 由用户代码驱动、无自有栈的可挂起执行模型；`zfn` 被 lower 为单个机器函数，状态在显式帧中，恢复点由 pc／`switch` 分派。 | `docs/z-spec.md` §3／§4；`lowered zfn`／`frame`／`dispatch` 行 |
| `z primitive` | 模型对用户暴露的关键字与 builtin 集合（正文称协程原语）；前端据此发协程指令。 | `docs/z-guide.md` §4；`Air.isZFrontendTag` |
| `z coroutine ABI` | z coroutine 的完整 ABI 契约：任务头、`zfn ABI`、`Result`／`ResumeArg` 载荷、`ZContext` 契约。 | `docs/z-spec.md` §1.3／§2／§4.1；`Sema.getZTypes`；`TaskAbi.Head.resolve` |
| `std.co` | 标准库侧承载部分 z coroutine ABI 的命名空间：`Task`／`DefaultContext`／`DriveStatus`／`spawn_alloc`。 | `lib/std/std.zig` `pub const co`；`lib/std/co.zig` |
| `z coroutine runtime` | 用户态职责：发起 drive、持有 `*@Task()`、在终态后释放 task；编译器与 std 不调度、不自动释放。 | `docs/z-spec.md` §2／§5；`Task.free` |
| `z task handle` | 指向任务分配基址的 `*@Task()` 指针；整块释放所需的尺寸与对齐保存在任务头中。 | `docs/z-spec.md` §2；`tests/task-pointer.zig` |
| `Result` / `ResumeArg` | `ZContext` 的两个契约类型名，缺省回退 `void`；分别进入 `.done` 与 `.resuming` 载荷。 | `Sema.getZTypes`；`lib/std/co.zig` |
| `ZContext hooks (init / on_finish)` | `init` 在分配后、首驱前初始化 `ctx`；`on_finish` 在终态 tag 提交后调用一次。 | `docs/z-spec.md` §1.3.1／§5.1；`Sema.getZContract`；`TaskAbi.emitTerminalSequence` |

## 流水线划分（两相 ＋ 两族展开）

| 词 | 定义 | 锚点 |
|---|---|---|
| leaf / compositor | zfn 源码的两种形状：leaf 只含 `@yield`，compositor 含 `zcall` 或 `zfor`；分类只在 AstGen 声明检查中使用。 | `FnLoweringRecord.is_zfn_lowered` |
| drive | 一次进入 lowered zfn 的调用：spawn 首驱、zcall callee、`@resume`／`@cancel`。 | `TaskDrive.emitSequence` / `TaskDrive.expand` |
| drive primitive（驱动原语） | `z primitive` 子集：`z_spawn`／`z_resume`／`z_cancel`；在 caller 的同一次 segment 内执行，不产生挂起点。 | `expandSpawn` / `expandResume` / `expandCancel` |
| driver | 执行一次 drive 的一侧；`z_spawn`／`z_resume`／`z_cancel` 是 driver 侧的协程指令。 | `lowerFnBody` / `lowerZFnBody` |
| 执行上下文（execution context） | 一次求值所在的线程上下文（TLS 实例、线程标识、栈地址）；跨挂起保存的只是值，恢复后不 replay 线程上下文。 | `runtime_nav_ptr` / `SpillAnalysis`；`docs/z-spec.md` §6 第 9 条 |
| 求值点（evaluation point） | 承载表达式的 AIR 指令执行点；实参与地址表达式在该点求值，跨挂起保存为普通值。 | `appendUserParamStores` / `emitSpawnFrame` |
| spawn | z_spawn 展开子阶段：计算 alloc size、写 entry store 并启动首驱。 | `expandSpawn` |
| decode | 将协程指令的 packed payload 解包为 typed record；只读当前 body，可能触发 callee 分析。 | `decode` / `TaskDrive.decodeDriveInput` / `SpawnSite.decode` |

## 结构概念

| 词 | 定义 | 锚点 |
|---|---|---|
| zfn | 源级可挂起函数关键字；`z coroutine` 的源形态。 | `zirZTask` |
| lowered zfn | 一个 zfn 经 lowering 后的单个机器函数，使用 zfn ABI 并返回 `DriveStatus`。 | `lowerFnBody` |
| lowered body | lowered zfn 的函数体；未提交的平坦输出称 `emitted_body`，提交后的 AIR 表称 `lowered_air`。 | `lowerFnBody` / `lowered_air` |
| task | 一次 `@spawn` 的整块分配：task head 与尾随 root frame；child frame 内联在 caller 帧的 `child` 槽，仍在同一个 task 内。 | `Task` / `TaskAbi.Head.resolve` |
| DriveStatus | 一次 drive 的返回状态：`.yielded` 或 `.done`。 | `DriveStatus` |
| UserRet | zfn 声明的用户返回类型（进入 `.done` 载荷）；与机器返回 `DriveStatus` 不同轴。 | `zfn_user_ret_types` / `zUserRetTypeOf` |
| zfn ABI | lowered zfn 的机器调用约定：隐藏参数 `(task, frame, result, params)` 与 `DriveStatus` 返回。 | `z_hidden_param_count` |
| hidden regions（三区间） | task／frame／result 三个隐藏参数各自指向的字节区间；区间属性与 `noalias` 约束按区间定义。 | `assertHiddenRegionsStayTyped` |
| ZFnParamFact.PassingMode | 每个声明运行期用户参数的传递模式：`none`、`stack`（经 `params` 传入的 tuple）或 `frame`（帧参数槽）。 | `Zcu.ZFnParamFact.PassingMode` / `zfn_param_facts` |
| StackParams | 一个 callee 实例的 stack 参数 tuple 类型；字段序与类型同声明，无参数时为空元组。 | `CallSite.appendUserParamStores` / `Zcu.ZFnParamFact` |
| root zfn | `@spawn` 的目标 zfn；其 lowered zfn 由 `Task.entry` 指向。 | `zirZSpawn` |
| 扩展指令 tag | 本 fork 新增的 AIR 指令 tag 总称，由 `Air.hasZTag` 判定：协程指令（`z_spawn`／`z_resume`／`z_cancel`／`z_yield`／`z_call`／`z_task`）与平坦 CFG 控制流指令（`z_label`／`z_br`／`z_cond_br`／`z_switch_br`）。 | `Air.hasZTag` / `Air.isZFrontendTag` / `Air.isZInsertedTag` |
| z instruction（z 指令） | 前端为 z primitive 发出的 AIR 指令，即协程指令；tag 集合由 `Air.isZFrontendTag` 判定。 | `needsExpansionTag` / `Air.isZFrontendTag` |
| body tree（体树） | 对 Sema 原始体的纯读扫描结果：body 归属与挂起点表。 | `BodyTree` |
| insert / inserted（平坦 CFG 指令） | lowering 把源 AIR 的嵌套 body 树改写为平坦 CFG 时插入的通用控制流指令，属于扩展指令 tag 的平坦 CFG 子集：`z_label`／`z_br`／`z_cond_br`／`z_switch_br`；`Air.isZInsertedTag` 判定的就是这个集合。它们与上游 `block`／`br`／`cond_br`／`switch_br` 在能力与语义上基本等价，差别只在 AIR 表示层：主 body 内直接以标签表达控制流，遍历无需递归 child body。 | `Air.isZInsertedTag` / `BlockParams` |
| block param / branch arg（块参数 / 分支实参） | `z_label(T)` 定义块参数值；`z_br(label, arg)` 携带与目标 `T` 精确相等的分支实参。 | `Air.ZLabel` / `AirWriter.appendZLabel` / `BlockParams` |
| segment（段） | 发射序 CFG 上不穿任何挂起点的一段执行；读与定义同 segment 指每条 def→read 路径都不穿挂起点。 | `SuspensionGraph.classifyCrossing` / `SuspendCrossing.none` |
| body | AIR 控制流容器或指令体；种类由 `BodyKind` 表示，成员关系由 body tree 记录。 | `BodyTree.BodyInfo` / `BodyKind` |
| suspend point | `z_yield`／`z_call` 挂起点；唯一集合为 `TagSets.suspend_point`。 | `TagSets.suspend_point` / `LabelTables.suspend_points` |
| cancel cleanup（取消清理） | `@cancel` 时执行的站点清理体：站点作用域链上 live 的 plain `defer` 与 `errdefer`，是普通 child body。 | `Air.ZCall` / `attachZCallCleanup` / `TagSets.body_host` |
| cancel guard | zcall done 路上读取 `task.canceling` 并切断站点 tail 的分支；纯尾返回站点可省略。 | `emitCancelGuard` / `collectCallTails` |
| cancel arm（取消臂） | cancel guard 的取消目标，落到 cleanup label（无 cleanup 时为 done label）。 | `emitCancelGuard` / `emitChildCall` / `done_label` |
| call tail（调用点尾巴） | `zcall` 站点之后到函数出口之间由 caller 执行的代码；取消时被切断。 | `CallSites.CallTailShape` / `callContinuationIsPureReturn` |
| site inline（站点内联） | Sema 把 callee body 并入 caller 替换 `zcall` 站点，不发射 AIR `z_call`、child frame 或该次调用。 | `Sema.analyzeCall` / `expandZCall` |
| inline candidate（内联候选） | AstGen 写入站点 payload 的源码形状判决，只表示允许 Sema 继续检查。 | `Zir.Inst.ZCall.inline_candidate` / `AstGen.fnDeclInner` |
| pure-tail shape（纯尾形状） | 当前站点内联准入的源码形状：body 仅一条挂起类 `zcall` 且站点直接作为最终 `ret` 操作数。 | `docs/z-spec.md` §5.2；`AstGen.zTailIntervalIsBookkeeping` |
| caller-authored 指令 | 源码中 caller 自己写的操作所生成的 ZIR/AIR 指令；纯尾区间除 compiler-generated 指令外不得出现它。 | `AstGen.ret`；`docs/z-spec.md` §5.2 |
| compiler-generated 指令 | AstGen/Sema 为 debug、error trace、`validate_const` 等生成的记录或指令。 | `AstGen.ret`；`docs/z-spec.md` §5.2 |
| 前端结果位置（frontend result location，RL） | AstGen 为表达式计算的 `ResultInfo.Loc` 标签，决定结果写到哪；由 `AstRlAnnotate` 控制转发。 | `AstGen.ResultInfo.Loc` / `AstRlAnnotate.nodes_need_rl` |
| 结果位置（result location） | 一个 callee 的终态投递目标：caller 隐藏结果位置或站点自己的 `.stack`／`.frame` caller-side 结果槽。 | `Storage.isCallResultOnStack` / `ValueRequests.RetLocation` / `Emitter.emitRet` |
| call site（调用点） | 识别期 `zcall` 记录：child frame、站点实参元数据与 callee 传递模式；运行期有恢复点和结果投递。 | `CallSite` / `call_site_of` / `UserArg` |
| callee / child frame | `zcall` 的目标 zfn 与其内联在 caller 帧 `child` 槽的帧；`@spawn` 目标创建新 task，不叫 child frame。 | `CallSite` / `FrameLayout` |
| def / use / user | def 产生值；use 是操作数出现；user 是持有该 use 的指令；`UsersIndex` 建 def→user 反向索引。 | `UsersIndex` / `Operands.WritableWalker` |
| reader | 读位置上的 user：消费槽值的指令；`EmissionOrder.readersOf` 经 `InstView.isEmittedRead` 过滤得到。 | `SlotLoads.groupReaders` / `EmissionOrder.readersOf` / `InstView.isEmittedRead` |
| load（访存指令） | 读内存并产生 AIR 值的指令；load 自身是 loaded value 的 def、slot pointer 的 use，可服务多个 reader。 | `AirWriter.appendLoad` / `SlotLoads.insertSlotLoads` |
| container（容器）两个含义 | **body container** 拥有子 body 与 join；**cycle container** 是 preheader load 的最外层环容器；跨作用域必须用限定名。 | `TagSets.body_container` / `TagSets.block_param_container` / `EmissionOrder.cycleContainer` |
| load insertion（load 插入） | 决定 load 在哪个 anchor 发出；anchor 物理落点只有 `.entry` 与 `.inst`。 | `SlotLoads.insertSlotLoads` / `SlotLoads.serveReads` |
| 投递放置（placement） | 值在生产者与消费者之间的存储位置；按 live range 与 segment 边界选择 `direct`／`stack`／`frame`。 | `PlacementAudit.report` / `SuspensionGraph.zInstResultStaysInSegment` |
| place | 地址表达式，在其 AIR 指令的发射位置求值；跨挂起时按普通 spill value 保存。 | `SpillAnalysis` / `CallSites.collectCallResults` |
| value（值） | 一次求值的结果；写入任务存储后后续 drive 读回同一值，不重新求值或采样线程上下文。 | `appendUserParamStores` / `emitSpawnFrame` / `SpillAnalysis` |
| call result 放置（三个来源） | caller_result（`direct`，直接写 caller 隐藏结果位置）、stack（共享 entry-zone alloca）、frame（跨挂起帧槽）。 | `CallSites.isCallResultOnStack` / `CallSites.callResultStackSummary` / `BodyPrologue.serveCallResultReads` |
| 块参数放置（block-param-placement） | 物化块参数标签的放置记账：有运行期位的标签计入分母，`direct` 无槽、`frame` 走 `block_param` 槽。 | `BlockParams` / `PlacementAudit.Placements.PlacementCounts.blockParam` |
| resume_arg（caller/drive 视角） | `ZContext.ResumeArg` 类型及其值通道：drive 将实参写入 `.resuming` 载荷。 | `ResumeArg` / `task.state.resuming` |
| resume_value（callee/leaf 视角） | `@yield()` 返回的值，来自当前 drive 的 `.resuming` 载荷；放置为 `direct` 或 `frame`。 | `ValueRequests.resume_value_requests` / `FrameSlotSource.resume_value` |
| resume_value 放置（两个） | `direct` 不占槽直接读 payload；`frame` 在 continuation save 写入槽并 group reader 读回。 | `emitResumeValueSave` / `BodyPrologue.serveDirectResumeValueReads` |
| site | 识别期静态记录：`CallSite`／`SpawnSite`／`BodyTree.yieldInsts`；运行期挂起位置叫 suspend point。 | `CallSite` 族 |
| yield/done exit pair | lowered body 的两条 native `ret`：分别位于 done 与 yield 标签之后。 | `EmittedBody.check` |
| ZContext | 主模块根源文件中的声明钩子：`Result`／`ResumeArg`、运行时字段与可选 `init`／`on_finish`；本体内联进 `Task.ctx`。 | `Sema.getZContract` |
| 任务头按名寻址 | pass 按字段名解析任务头字段并与 `TaskAbi.Layout.*` 常量比对，不符即明确拒绝。 | `TaskAbi.Head.resolve` |
| 任务头（task head） | 一次分配中位于帧之前的任务头（TCB + 内联 `ctx`）。 | `lib/std/co.zig` `Task` |
| Session | per-zfn lowering 事务根：持有 snapshot、发布标记及 `plan`／`call_sites`／`value_requests`／`spawn_allocs`／`param_fact`／`frame_layout`／`storage`／`flat_body`；驱动 pipeline 与回滚。 | `Session` |
| Plan | 规划层状态容器：持有 `body_tree`、`label_tables`、`block_params`、`emission_order`、`spill_record`、`graph`、`lowered_try_of`、`missed_refs`。 | `Plan` |
| LabelTables | 标签与 continuation 表：挂起点序号、continuation label、pc 类型。 | `LabelTables` |
| Storage | 存储查询视图与布局构造：`Storage.build` 分配帧槽，对外只提供最终存储／帧形状查询。 | `Storage` |
| CallSites | 跨阶段 call 策略 owner：解码站点、stack merge、call-result 放置与取消／零宽策略。 | `CallSites` |
| ValueRequests | body 派生的放置请求与判决 owner：alloc／ret_ptr／resume value 的放置与槽表。 | `ValueRequests` |
| SpawnAllocs | spawn 展开追加的 per-site `StackParams` 栈 `.alloc` 集合。 | `SpawnAllocs` |
| FlatBody | 发射态：writer、`emitted_body`、marks、splices、frame access、prologue→emitter 映射与帧槽字段指针。 | `FlatBody` |
| EmissionOrder | 发射序及其坐标表：`order`、`pos_of`、成员链、`body_of_node`、`users`、`branches_of`。 | `EmissionOrder` |
| FrameSlotSource | 帧槽的唯一判决来源：`alloc`／`call_result`／`resume_value`／`block_param`／`register_value`／`ret_slot`；组内槽数等于六者之和。 | `FrameSlotSource` / `FrameLayout` |

## 帧 / 值流

| 词 | 定义 | 锚点 |
|---|---|---|
| frame | lowered zfn 帧：字段扁平为 pc、params、locals、child；root frame 尾随 head，child frame 内联在 caller 的 `child` 槽。 | `FrameLayout` / `zfn_frame_types` |
| slot | 帧／栈／任务载荷中的存储单元；AIR 操作数字段、实参元素与输出参数不叫 slot。 | `FrameLayout.appendSlot` / `*_slot` |
| locals（帧内局部组） | 帧内需要跨挂起保持身份的局部存储：promotion 的 alloc、编译器生成局部与被 spill 的寄存器值。 | `appendLocalSlot` / `FrameSlotSource` / `locals` |
| prologue | 帧头派生：frame_ptr、pc_ptr、base、result 及按 reader 插入的形参字段指针与 load。 | zfn 体装配头 |
| spill | 一个寄存器值因跨挂起而经 `locals` 槽传递；由 `SpillAnalysis.analyze` 判定、槽号由 `Storage.build` 写入 `SpillRecord`。 | `SpillAnalysis.analyze` / `SpillRecord` / `Storage.build` / `register-value-load:` |
| `PointerFlow`（指针派生闭包） | 判断指针根能否留在当前 segment 的走查与判决：`State`／`UseRole`／`Flow`／`Placement`／`PromotionReason`／`RootKind`。 | `PointerFlow.State` / `UseRole` / `Flow` / `Storage.allocAnchor` |
| 一次 use 的判决 | `PointerFlow.useRole` 返回 `?UseRole`；状态相关的 `null` 由 `Flow.classify` 按 tag 决定；call 族的 borrow 属于 spawn 首驱站点。 | `PointerFlow.useRole` / `PointerFlow.Flow.classify` |
| promotion（提升 / 帧内提升） | `alloc` 局部因跨挂起访问、派生观察或地址逃逸而把存储放进帧；与值级 spill 分工。 | `ValueRequests.classifyAllocs` / `PointerFlow.PromotionReason` / `alloc-promotion:` |
| 存储建立锚点（establishment anchor） | `.alloc` 根 segment 问句的定义侧：`.alloc` 自身或支配其余非 silent use 的直接初始化 store。 | `PointerFlow.allocEstablishmentAnchor` / `ValueRequests.allocAnchor` / `Storage.allocAnchor` |
| suspend_ordinal | 挂起点在挂起点表中的零基序号；continuation label 逻辑地址 = k+1，entry = 0。 | `LabelTables.suspend_ordinal_of` / `LabelTables.suspend_points` |
| entry | 首入口：pc=0 经 dispatch 直达的第一个恢复点。 | `emitEntryDispatch` |
| resume 1..N | 挂起点恢复点；resume block = continuation label 加恢复帧内可读态，随后执行 call／yield 继续。 | `emitBody` |
| resume block | 恢复点的代码段视角；与规划视角的 materialize 是同一张 `resume_value_frame_slots` 表的两个视角。 | `emitChildCall` / `emitResumeValueSave` |
| dispatch（派发） | entry 的 pc 分派：`[pc load, z_switch_br]` 将逻辑地址 0..N 映射到 entry／continuation label；不用 blockaddress／indirectbr。 | `FrameLayout.emitEntryDispatch` / `appendZSwitchBr` |
| pc | 帧首槽存 entry 与各 continuation label 的逻辑地址；宽度由 `LabelTables.pc_ty` 按最大地址选择。 | `FrameLayout.pc` / `LabelTables.pc_ty` / `resumePcRef` / `appendZSwitchBr` |
| dispatch 表 | 派发 switch 的目标 label 表：entry label 后接第 1..N 个挂起点的 continuation label；出口 tail 不在表内。 | `Session.emit` / `LabelTables.continuation_label_of` |
| loop-switch head block parameter | 非零宽 `loop_switch_br` 的 dispatch key 由 head `z_label(T)` 块参数承载；零宽不建参数。 | `BlockParams` / `Emitter.emitSwitch` / `Emitter.emitSwitchDispatch` |
| setup 段 | 每个调用点首次进入段。 | `emitChildCall` |
| materialize（物化） | 跨挂起值从值到帧槽再到 resume 点 load 的映射（规划视角）。 | `ValueRequests.resume_value_frame_slots` |
| origin mark（发射位置标记） | emitter 写入的 lowering 位置标记，`OriginMarks.resolve` 变为按发射位置索引的归属表，供 `assertGraphEdges` 对边。 | `OriginMarks.Table.at` / `EmittedBody.assertGraphEdges` |

## 形状词汇

| 词 | 定义 | 锚点 |
|---|---|---|
| plain-arm | 双臂、无主干挂起点的形状：每臂独立尾。 | 装配 gate 注释 |
| sink shape | 双臂汇入单一收尾恢复点的形状。 | `plan.label_tables.join_label_of` |
| join shape | 双臂加尾部恢复点：双臂汇入尾 tail。 | `plan.label_tables.join_label_of` |
| straight（直线） | 无臂、无 cond 的直线形状。 | `BodyTree` / `LabelTables.build` |
| flat | 主干挂起点平铺（外层右嵌套重排）。 | flat 装配注释 |

## 出口与汇入点

| 词 | 定义 | 锚点 |
|---|---|---|
| yield | 一次 drive 的挂起出口：lowered zfn 返回 `DriveStatus.yielded`。 | `Emitter.yield_label` |
| done | 一次 drive 的完成出口：lowered zfn 返回 `DriveStatus.done`。 | `Emitter.done_label` |
| join | 双臂到尾部恢复点的汇入点（pc 永不取）。 | `plan.label_tables.join_label_of` |
| sink | sink shape 的唯一恢复汇入点（pc 永不取）。 | `plan.label_tables.join_label_of` |
| 条件臂 / 臂恢复点 | loop／switch 体内的恢复点。 | `emitBody` |
| cont | continuation：cond 展开的 continuation 游标／switch 臂尾跳回点／段流展开指针。 | `plan.label_tables.continuation_label_of` |

## 机制 / 纪律

| 词 | 定义 | 锚点 |
|---|---|---|
| gate | 形状校验；结构 gate 由 `./work/gates.sh` 声明，数量以 `--list` 为准。 | `./work/gates.sh` |
| 首个失败 | 多个嵌套步骤拒绝时只保留第一个 `Failure`；未展开协程指令只在无首因时作为 fallback。 | `FailureSink` / `fail` |
| Failure / FailureSink.first | 失败分 `shape`（用户能改）与 `internal`（编译器自检）；`FailureSink.first` 是 body 边界唯一的 `?Failure` 槽。 | `Failure` / `FailureSink` / `absorb` |
| 拒绝通道 | 步骤返回 `error.ZLoweringFail`，原因经 `sink.fail` 记入 `first`；`OutOfMemory`／`AnalysisFail` 原样传播。 | `FailureChannel` / `FailureSink` / `absorb` |
| assert* / check* / require* | `assert*` 经 `abortCompilation` 报不变量破坏；`check*` 返回判定或经 `sink.fail` 拒绝；`requirePresent` 解包必中的 optional。 | `alwaysAssert` / `requirePresent` / `abortCompilation` |
| arity | 参数个数；只作代码规则名保留，注释、测试与报错用 `argument count`。 | `checkZCallArity` |
| 快照回滚 | 非成功即 restore 并丢弃已发布事实，孤儿不外泄。 | `AirSnapshot` / `dropPublication` |
| live-fetch | append 会重分配 extra，借用切片不跨 append；按需现取或持有 owned copy。 | `tagOf` / `InstView.dataAs` |
| deliveness | 含扩展指令 tag 的 body 全量发射，由 LLVM DCE 清理；无扩展指令 tag 的 body 走上游 liveness。 | `Air.hasZTag` |
| InstLoc / splice | 定位 AIR 指令所在 body 并原位改写。 | `locateBody` / `spliceAtLoc` |
| WritableWalker | def→use 引用遍历器（spill 边收集与纯读检查）。 | `WritableWalker` |
| hidden args | 调用实参表末尾的隐藏实参区 `(task, frame, result, params)`。 | `AirWriter.appendCall` |
