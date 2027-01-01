# 术语表

> 本表定义 lowering pass 及与其交界的语言、ABI 与运行期术语；每条给出定义和代码或文档锚点。

## 分层词（语言 / 模型 / 原语 / ABI / 用户态）

| 词 | 定义 | 锚点 |
|---|---|---|
| 语言扩展 | Zig 上新增的关键字、builtin 与配套类型／求值规则。 | `docs/z-spec.md` §1；`docs/fork-divergence.md` §2A–§2C；`AstGen.fnDeclInner` / `AstGen.builtinCall` |
| `z coroutine` | 由用户代码驱动、无自有栈的可挂起执行模型；`zfn` 被 lower 为单个机器函数，状态在显式帧中，恢复点由 pc／`switch` 分派。 | `docs/z-spec.md` §3／§4；`lowerFnBody` / `FrameLayout` / `emitEntryDispatch` |
| `z primitive` | 用户可见的协程关键字与 builtin 集合（正文称协程原语）：`zfn`／`zcall`／`zfor`／`@spawn`／`@resume`／`@cancel`／`@yield`／`@task`／`@Task`。 | `docs/z-guide.md` §4；`docs/z-spec.md` §1.1／§1.2 |
| `z coroutine ABI` | z coroutine 的完整 ABI 契约：任务头、`zfn ABI`、`Result`／`ResumeArg` 载荷、`ZContext` 契约。 | `docs/z-spec.md` §1.3／§2／§4.1；`Sema.getZTypes`；`TaskAbi.Head.resolve` |
| `std.co` | 标准库侧承载部分 z coroutine ABI 的命名空间：`Task`／`DefaultContext`／`DriveStatus`／`spawn_alloc`。 | `lib/std/std.zig` `pub const co`；`lib/std/co.zig` |
| `z coroutine runtime` | 用户态职责：发起 drive、持有 `*@Task()`、在终态后释放 task；编译器与 std 不调度、不自动释放。 | `docs/z-spec.md` §2／§5；`Task.free` |
| `z task handle` | 指向任务分配基址的 `*@Task()` 指针；整块释放所需的尺寸与对齐保存在任务头中。 | `docs/z-spec.md` §2；`tests/task-pointer.zig` |
| `Result` / `ResumeArg` | `ZContext` 的两个契约类型名，缺省回退 `void`；分别进入 `.done` 与 `.resuming` 载荷。 | `Sema.getZTypes`；`lib/std/co.zig` |
| `ZContext hooks (init / on_finish)` | `init` 在分配后、首驱前初始化 `ctx`；`on_finish` 在终态 tag 提交后调用一次。 | `docs/z-spec.md` §1.3.1／§5.1；`Sema.getZContract`；`TaskAbi.emitTerminalSequence` |

## 流水线划分（两相 ＋ 两族展开）

| 词 | 定义 | 锚点 |
|---|---|---|
| leaf / compositor | zfn 源码的挂起类协程元素分类：leaf 为 `@yield`，compositor 为 `zcall` 或 `zfor`；分类只在 AstGen 声明检查中使用。 | `AstGen.ZFnScope.has_yield`／`AstGen.ZFnScope.has_call` |
| drive | 一次进入 lowered zfn 的调用：spawn 首驱、zcall callee、`@resume`／`@cancel`。 | `TaskDrive.emitSequence` / `TaskDrive.expand` |
| drive primitive（驱动原语） | `z primitive` 子集：`@spawn`／`@resume`／`@cancel`（AIR tag `z_spawn`／`z_resume`／`z_cancel`）；可出现在任意函数，lowering 将其展开为发起一次 drive 的普通控制流，调用方继续同步执行。 | `expandSpawn` / `expandResume` / `expandCancel` |
| driver | 发起并执行一次 drive 的调用方一侧；`z_spawn`／`z_resume`／`z_cancel` 是 driver 侧的协程指令。 | `TaskDrive.expand` / `TaskDrive.emitSequence` |
| 执行上下文（execution context） | 一次求值所在的线程上下文（TLS 实例、线程标识、栈地址）；跨挂起保存的只是值，恢复后不 replay 线程上下文。 | `runtime_nav_ptr` / `SpillAnalysis`；`docs/z-spec.md` §6 第 9 条 |
| 求值点（evaluation point） | 承载表达式的 AIR 指令执行点；实参与地址表达式在该点求值，跨挂起保存为普通值。 | `appendUserParamStores` / `emitSpawnFrame` |
| spawn | `z_spawn` 展开：测量任务分配尺寸与对齐，写任务头与首帧参数，并用擦除后的 entry 调用替换 carrier `.call`。 | `TaskSpawn.expandSpawn` / `TaskSpawn.emitSpawnFrame` |
| decode | 将协程指令的 packed payload 解包为 typed record；只读当前 body，可能触发 callee 分析。 | `CallSite.decode` / `TaskDrive.decodeDriveInput` / `SpawnSite.decode` |
| flat CFG（平坦 CFG） | lowered zfn 的单层标签控制流图：容器与挂起点改写为 `z_label`／`z_br`／`z_cond_br`／`z_switch_br`，pc dispatch 从 continuation label 恢复。 | `Emitter` / `EmissionOrder`；`docs/discussions/2026-12-17-flat-cfg-emitter.md` |

## 结构概念

| 词 | 定义 | 锚点 |
|---|---|---|
| zfn | 源级可挂起函数关键字；`z coroutine` 的源形态。 | `lib/std/zig/tokenizer.zig` `keyword_zfn`；`AstGen.fnDeclInner` |
| lowered zfn | 一个 zfn 经 lowering 后的单个机器函数，使用 zfn ABI 并返回 `DriveStatus`。 | `lowerFnBody` |
| lowered body | lowered zfn 的函数体；未提交的平坦输出称 `emitted_body`，提交后的 AIR 表称 `lowered_air`。 | `FlatBody.emitted_body` / `AirChecks.checkLoweredAir` |
| task | 一次 `@spawn` 的整块分配：task head 与尾随 root frame；child frame 内联在 caller 帧的 `child` 槽，仍在同一个 task 内。 | `Task` / `TaskAbi.Head.resolve` |
| DriveStatus | 一次 drive 的返回状态：`.yielded` 或 `.done`。 | `DriveStatus` |
| UserRet | zfn 声明的用户返回类型（进入 `.done` 载荷）；与机器返回 `DriveStatus` 不同轴。 | `zfn_user_ret_types` / `zUserRetTypeOf` |
| zfn ABI | lowered zfn 的机器调用约定：隐藏参数 `(task, frame, result, params)` 与 `DriveStatus` 返回。 | `ZFnAbi.hiddenParamType` / `TaskAbi.Head.resolve` |
| hidden regions（三区间） | zfn ABI 四个隐藏参数中，前三个 `task`／`frame`／`result` 各自指向的字节区间；第四个 `params` 指向 caller 栈上的 `StackParams` tuple，不属于隐藏内存区间。后端按区间声明对齐与 extent，`assertHiddenRegionsStayTyped` 校验写入不整块覆盖区间。 | `EmittedBody.assertHiddenRegionsStayTyped` / `docs/z-spec.md` §4.1 |
| ZFnParamFact.PassingMode | 每个声明运行期用户参数的传递模式：`none`、`stack`（经 `params` 传入的 tuple）或 `frame`（帧参数槽）。 | `Zcu.ZFnParamFact.PassingMode` / `zfn_param_facts` |
| StackParams | 一个 callee 实例的 stack 参数 tuple 类型：只含 `PassingMode` 为 `stack` 的声明运行期参数，字段序与类型同声明；无 stack 参数时是规范空元组。 | `CallSite.appendUserParamStores` / `Zcu.ZFnParamFact` |
| root zfn | `@spawn` 的目标 zfn；其 lowered zfn 由 `Task.entry` 指向。 | `Sema.zirZSpawn` / `TaskSpawn.resolveRootRegistration` |
| 扩展指令 tag | 本 fork 新增的 AIR 指令 tag 总称，由 `Air.hasZTag` 判定：协程指令（`z_spawn`／`z_resume`／`z_cancel`／`z_yield`／`z_call`／`z_task`）与平坦 CFG 控制流指令（`z_label`／`z_br`／`z_cond_br`／`z_switch_br`）。 | `Air.hasZTag` / `Air.isZFrontendTag` / `Air.isZInsertedTag` |
| z instruction（z 指令） | 前端为 z primitive 发出的 AIR 指令，即协程指令；tag 集合由 `Air.isZFrontendTag` 判定。 | `Air.isZFrontendTag` / `Air.isZFnOnlyTag` |
| body tree（体树） | 对 Sema 原始体的纯读扫描结果：body 归属与 `z_yield` 表。 | `BodyTree` / `BodyTree.yieldInsts` |
| insert / inserted（平坦 CFG 指令） | lowering 把源 AIR 的嵌套 body 树改写为平坦 CFG 时插入的通用控制流指令，属于扩展指令 tag 的平坦 CFG 子集：`z_label`／`z_br`／`z_cond_br`／`z_switch_br`；`Air.isZInsertedTag` 判定的就是这个集合。它们与上游 `block`／`br`／`cond_br`／`switch_br` 在能力与语义上基本等价，差别只在 AIR 表示层：主 body 内直接以标签表达控制流，遍历无需递归 child body。 | `Air.isZInsertedTag` / `BlockParams` |
| block param / branch arg（块参数 / 分支实参） | `z_label(T)` 定义块参数值；`z_br(label, arg)` 携带与目标 `T` 精确相等的分支实参。 | `Air.ZLabel` / `AirWriter.appendZLabel` / `BlockParams` |
| segment（段） | 发射序 CFG 上不穿任何挂起点的一段执行；读与定义同 segment 指每条 def→read 路径都不穿挂起点。 | `SuspensionGraph.classifySuspendCrossing` / `SuspensionGraph.isSameSegment` |
| body | AIR 控制流容器或指令体；种类由 `BodyKind` 表示，成员关系由 body tree 记录。 | `BodyTree.BodyKind` / `BodyTree.bodyInfos` |
| suspend point | `z_yield`／`z_call` 挂起点；唯一集合为 `TagSets.suspend_point`。 | `TagSets.suspend_point` / `LabelTables.suspend_points` |
| async cancellation cleanup（异步取消清理） | leaf 感知取消后的协作清理阶段：leaf 可继续 `@yield()` 并由 `@resume` 驱动若干次，等待外部操作收尾后正常返回；返回值不被读取且不得携带资源所有权，通常为不持有资源的哨兵值。 | `docs/z-spec.md` §5.5；`docs/z-guide.md` §1 |
| sync cancellation cleanup（同步取消清理） | leaf 返回后同一次 drive 内沿 `zcall` 链逐级执行的强制清理：每级站点的 cancel guard 切断站点之后的 caller 代码并同步执行站点 cleanup（live `defer`／`errdefer`），不可挂起；完成后任务进入 `.canceled`、调用 `on_finish`、drive 结束。 | `emitCancelGuard` / `attachZCallCleanup` / `TaskAbi.emitTerminalSequence`；`docs/z-spec.md` §5.5 |
| cancel cleanup（站点清理体） | 同步取消清理中每个 `zcall` 站点执行的清理体：站点作用域链上 live 的 `defer` 与 `errdefer`，是普通 child body。 | `Air.ZCall` / `attachZCallCleanup` / `TagSets.body_host`；`docs/z-spec.md` §5.5 |
| cancel guard | zcall done 路上读取 `task.canceling` 并切断站点 tail 的分支；纯尾返回站点可省略。 | `emitCancelGuard` / `collectCallTails` |
| cancel arm（取消臂） | cancel guard 的取消目标，落到 cleanup label（无 cleanup 时为 done label）。 | `emitCancelGuard` / `emitChildCall` / `done_label` |
| call tail（调用点尾巴） | `zcall` 站点之后到函数出口之间由 caller 执行的代码；取消时被切断。 | `CallSites.CallTailShape` / `callContinuationIsPureReturn` |
| site inline（站点内联） | Sema 把 callee body 并入 caller 替换 `zcall` 站点，不发射 AIR `z_call`、child frame 或该次调用。 | `Sema.analyzeCall` / `expandZCall` |
| inline candidate（内联候选） | AstGen 写入站点 payload 的源码形状判决，只表示允许 Sema 继续检查。 | `Zir.Inst.ZCall.inline_candidate` / `Zir.Inst.ZFieldCall.inline_candidate` / `AstGen.fnDeclInner` |
| pure-tail shape（纯尾形状） | 当前站点内联准入的源码形状：body 仅有一条挂起类 `zcall`，站点是最终 `ret` 的操作数，站点处无 live `defer`／`errdefer`，且站点到 `ret` 之间无 caller-authored 指令。 | `docs/z-spec.md` §5.2；`AstGen.zTailIntervalIsBookkeeping` |
| caller-authored 指令 | 源码中 caller 自己写的操作所生成的 ZIR 指令；纯尾区间只允许 compiler-generated 指令。 | `AstGen.zTailIntervalIsBookkeeping`；`docs/z-spec.md` §5.2 |
| compiler-generated 指令 | AstGen 为 debug、error trace 与 `validate_const` 生成的记录或指令；纯尾区间由 `isZTailBookkeeping` 枚举。 | `AstGen.isZTailBookkeeping`；`docs/z-spec.md` §5.2 |
| 前端结果位置（frontend result location，RL） | AstGen 为表达式计算的 `ResultInfo.Loc` 标签，决定结果写到哪；由 `AstRlAnnotate` 控制转发。 | `AstGen.ResultInfo.Loc` / `AstRlAnnotate.nodes_need_rl` |
| 结果位置（result location） | 发起者交给 callee 的终态结果写入目标：root 为 `task.state.done` payload，`zcall` 站点为 caller 隐藏结果位置或 `.stack`／`.frame` caller-side 结果槽。 | `Emitter.callResultLocation` / `ValueRequests.RetLocation` / `Emitter.emitRet` |
| call site（调用点） | 识别期 `zcall` 记录：child frame、站点实参元数据与 callee 传递模式；运行期有恢复点和结果投递。 | `CallSite` / `CallSites.call_site_of` / `UserArg` |
| callee / child frame | `zcall` 的目标 zfn 与其内联在 caller 帧 `child` 槽的帧；`@spawn` 的目标创建新 task 并作为 root frame。 | `CallSite` / `FrameLayout` |
| def / use / user | def 产生值；use 是操作数出现；user 是持有该 use 的指令；`UsersIndex` 建 def→user 反向索引。 | `UsersIndex` / `Operands.WritableWalker` |
| reader | 发射体中实际读取定义值的 user（排除 debug record 与把定义作为目标的 `br` 交付）；`EmissionOrder.readersOf` 经 `InstView.isEmittedRead` 过滤得到。 | `SlotLoads.groupReaders` / `EmissionOrder.readersOf` / `InstView.isEmittedRead` |
| load（访存指令） | 读内存并产生 AIR 值的指令；load 自身是 loaded value 的 def、slot pointer 的 use，可服务多个 reader。 | `AirWriter.appendLoad` / `SlotLoads.insertSlotLoads` |
| container（容器）两个含义 | **body container** 拥有子 body 与 join；**cycle container** 是承载读者组 preheader load 的最外层环容器；跨作用域必须用限定名。 | `TagSets.body_container` / `EmissionOrder.cycleContainer` |
| load insertion（load 插入） | 决定 load 在哪个 anchor 发出；anchor 物理落点只有 `.entry` 与 `.inst`。 | `SlotLoads.insertSlotLoads` / `SlotLoads.serveReads` / `LoadAnchor` |
| 投递放置（placement） | 值的存放方式：`direct` 不额外分配存储（直达生产者、payload 或委托结果位置），`stack` 使用栈存储（alloc 的原生栈局部或 call-result 的 entry-zone alloca），`frame` 使用跨挂起帧槽。 | `PlacementAudit.report` / `SuspensionGraph.zInstResultStaysInSegment` |
| place | 能给出可写入／可取址位置的源表达式（局部存储、`p.*`、全局、指针目标）；地址在对应 AIR 指令的发射位置求值，跨挂起时按普通 spill value 保存。 | `docs/discussions/2026-11-28-air-value-and-place.md` §1.1；`SpillAnalysis` |
| value（值） | 一次求值的结果；写入任务存储后后续 drive 读回同一值，不重新求值或采样线程上下文。 | `appendUserParamStores` / `emitSpawnFrame` / `SpillAnalysis` |
| call result 放置（三个来源） | caller_result（`direct`，直接写 caller 隐藏结果位置）、stack（共享 entry-zone alloca）、frame（跨挂起帧槽）。 | `CallSites.isCallResultOnStack` / `CallSites.callResultStackSummary` / `BodyPrologue.serveCallResultReads` |
| 块参数放置（block-param-placement） | 物化块参数标签的放置记账：有运行期位的标签计入分母，`direct` 无槽、`frame` 走 `block_param` 槽。 | `BlockParams` / `PlacementAudit.report` |
| resume_arg（caller/drive 视角） | `ZContext.ResumeArg` 类型及其值通道：drive 将实参写入 `.resuming` 载荷。 | `ResumeArg` / `task.state.resuming` |
| resume_value（callee/leaf 视角） | `@yield()` 返回的值，来自当前 drive 的 `.resuming` 载荷；放置为 `direct` 或 `frame`。 | `ValueRequests.resume_value_requests` / `FrameSlotSource.resume_value` |
| resume_value 放置（两个） | `direct` 不占帧槽，reader 直接读 payload（必要时在 continuation 取 payload 快照）；`frame` 在 continuation save 写入槽并 group reader 读回。 | `emitResumeValueSave` / `BodyPrologue.serveDirectResumeValueReads` |
| site | 识别期静态记录：`CallSite`／`SpawnSite`／`BodyTree.yieldInsts`；运行期挂起位置叫 suspend point。 | `CallSite` / `SpawnSite` / `BodyTree.yieldInsts` |
| yield/done exit pair | lowered body 的两条 native `ret`：分别位于 done 与 yield 标签之后。 | `EmittedBody.check` |
| ZContext | 主模块根源文件中的声明钩子：`Result`／`ResumeArg`、运行时字段与可选 `init`／`on_finish`；本体内联进 `Task.ctx`。 | `Sema.getZContract` |
| 任务头按名寻址 | pass 按字段名解析任务头字段并与 `TaskAbi.Layout.*` 常量比对，不符即 `abortCompilation`。 | `TaskAbi.Head.resolve` |
| 任务头（task head） | 一次分配中位于 root frame 之前的 `Task` 头：内联 `ctx`、`entry`、分配对齐／长度、`state` 与 `canceling`。 | `lib/std/co.zig` `Task` / `TaskAbi.Layout` |
| task-local ctx（任务局部存储） | 任务头内联的用户上下文存储，类型由主模块 `ZContext` 声明决定；生命周期随 task 而非线程，经 `@task().ctx` 访问，是任务头唯一可写字段。 | `Sema.getZContract` / `TaskAbi.Head.resolve`；`docs/z-spec.md` §1.3.1／§2 |
| task state（任务状态） | 任务头 `state` union：`.spawning`／`.resuming` 是同步 drive 内的瞬态；稳定态 `.yielded` 表示挂起，`.done(Result)` 与 `.canceled` 是终态，`.done` 载荷保存最终结果。 | `TaskAbi.StateIndex`；`docs/z-spec.md` §2／§5.6 |
| canceling（取消标志） | 任务头的只读取消请求标志：`@cancel` 置位，leaf 经 `@task().canceling` 读取；drive 收尾据此把正常完成翻译为 `.canceled`。 | `TaskAbi.Head.resolve`；`docs/z-spec.md` §5.5 |
| Session | per-zfn lowering 事务根：持有 snapshot、发布标记及 `plan`／`call_sites`／`value_requests`／`spawn_allocs`／`param_fact`／`frame_layout`／`storage`／`flat_body`；驱动 pipeline 与回滚。 | `Session` |
| Plan | 规划层状态容器：持有 `body_tree`、`label_tables`、`block_params`、`emission_order`、`spill_record`、`graph`、`lowered_try_of`、`missed_refs`。 | `Plan` |
| LabelTables | 标签与 continuation 表：body／join／continuation label、挂起点序号与 pc 类型。 | `LabelTables` |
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
| frame | lowered zfn 帧：槽按 pc、params、locals、child 四组顺序排布；root frame 尾随 head，child frame 内联在 caller 的 `child` 槽。 | `FrameLayout` / `zfn_frame_types` |
| slot | 帧与存储布局中的槽单元；`*_slot` 后缀命名 layout 单元，输出参数使用 `out`。 | `FrameLayout.appendSlot` / `*_slot` |
| locals（帧内局部组） | 帧内局部存储组：按 `FrameSlotSource` 记录 `alloc`／`call_result`／`resume_value`／`block_param`／`register_value`／`ret_slot` 六类帧槽。 | `FrameLayout.appendLocalSlot` / `FrameSlotSource` |
| prologue | 函数体共用材料：entry-zone 存储、frame／result 指针、参数与槽 load、spill store 与调试记录；由 `Session.prologue` 在 body 发射前铺下。 | `Session.prologue` / `BodyPrologue` |
| spill | 一个寄存器值因跨挂起而经 `locals` 槽传递；由 `SpillAnalysis.analyze` 判定、槽号由 `Storage.build` 写入 `SpillRecord`。 | `SpillAnalysis.analyze` / `SpillRecord` / `Storage.build` / `register-value-load:` |
| `PointerFlow`（指针派生闭包） | 判断指针根能否留在当前 segment 的走查与判决：`State`／`UseRole`／`Flow`／`Placement`／`PromotionReason`／`RootKind`。 | `PointerFlow.State` / `UseRole` / `Flow` / `Storage.allocAnchor` |
| 一次 use 的判决 | `PointerFlow.useRole` 返回 `?UseRole`；状态相关的 `null` 由 `Flow.classify` 按 tag 与 tracked 状态决定；call 族的 borrow 仅用于 spawn 首驱站点。 | `PointerFlow.useRole` / `PointerFlow.Flow.classify` |
| promotion（提升 / 帧内提升） | `alloc` 局部因跨挂起访问、派生观察或地址逃逸而把存储放进帧；与值级 spill 分工。 | `ValueRequests.classifyAllocs` / `PointerFlow.PromotionReason` / `alloc-promotion:` |
| 存储建立锚点（establishment anchor） | `.alloc` 根 segment 问句的定义侧：`.alloc` 自身或支配其余非 silent use 的直接初始化 store。 | `PointerFlow.allocEstablishmentAnchor` / `ValueRequests.allocAnchor` / `Storage.allocAnchor` |
| suspend_ordinal | 挂起点在挂起点表中的零基序号；continuation label 逻辑地址 = k+1，entry = 0。 | `LabelTables.suspend_ordinal_of` / `LabelTables.suspend_points` |
| entry | 函数首入口标签：pc=0 经 dispatch 进入的 body 起点。 | `FrameLayout.emitEntryDispatch` / `LabelTables.bodyLabel` |
| continuation（恢复点） | 挂起点之后由续体 label 开始的恢复块入口；pc = `suspend_ordinal + 1` 经 dispatch 进入，跨挂起值由槽 load 或 direct payload 读回。 | `LabelTables.continuationLabel` / `LabelTables.continuation_label_of` / `emitBody` |
| dispatch（派发） | entry 的 pc 分派：`[pc load, z_switch_br]` 将逻辑地址 0..N 映射到 entry／continuation label。 | `FrameLayout.emitEntryDispatch` / `appendZSwitchBr` |
| pc | 帧首槽存 entry 与各 continuation label 的逻辑地址；宽度由 `LabelTables.pc_ty` 按最大地址选择。 | `FrameLayout.pc` / `LabelTables.pc_ty` / `resumePcRef` / `appendZSwitchBr` |
| dispatch 表 | 派发 switch 的目标 label 表：entry label 后接第 1..N 个挂起点的 continuation label；出口 tail 不在表内。 | `Session.emit` / `LabelTables.continuation_label_of` |
| loop-switch head block parameter | 非零宽 `loop_switch_br` 的 dispatch key 由 head `z_label(T)` 块参数承载；零宽不建参数。 | `BlockParams` / `Emitter.emitSwitch` / `Emitter.emitSwitchDispatch` |
| setup 段 | 每个 `zcall` 站点首次进入的代码段：写 child frame 的 pc 与参数、构造 stack tuple，并以显式分支进入 merge 或 continuation。 | `emitChildCall` |
| materialize（块参数物化） | `BlockParams` 为源容器 join、runtime-bit loop-switch head 与 stack 参数 merge 追加 `z_label(T)`，把源容器值读者重指到 label 并刷新 label id；由 `Plan.prepareEmission` 在发射序录制前调用。 | `BlockParams.materialize` / `Plan.prepareEmission` |
| origin mark（发射位置标记） | emitter 写入的 lowering 位置标记，`OriginMarks.resolve` 变为按发射位置索引的归属表，供 `assertGraphEdges` 对边。 | `OriginMarks.Table.at` / `EmittedBody.assertGraphEdges` |

## 出口与汇入点

| 词 | 定义 | 锚点 |
|---|---|---|
| yield | 一次 drive 的挂起出口：lowered zfn 返回 `DriveStatus.yielded`。 | `Emitter.yield_label` |
| done | 一次 drive 的完成出口：lowered zfn 返回 `DriveStatus.done`。 | `Emitter.done_label` |
| join | 容器 join label：body container 的汇入标签；有结果的源容器以物化的 `z_label(T)` 作为块参数，其余非 noreturn 容器使用 void label，noreturn 容器不发射汇入点。 | `LabelTables.joinLabel` / `LabelTables.join_label_of` |

## 机制 / 纪律

| 词 | 定义 | 锚点 |
|---|---|---|
| gate | 形状校验；结构 gate 由 `./work/gates.sh` 声明，数量以 `--list` 为准。 | `./work/gates.sh` |
| 首个失败 | 多个嵌套步骤拒绝时只保留第一个 `Failure`；未展开协程指令只在无首因时作为 fallback。 | `FailureSink.fail` / `FailureSink.first` |
| Failure / FailureSink.first | 失败分 `shape`（用户能改）与 `internal`（编译器自检）；`FailureSink.first` 是 body 边界唯一的 `?Failure` 槽。 | `Failure` / `FailureSink` / `FailureSink.absorb` |
| 拒绝通道 | 步骤返回 `error.ZLoweringFail`，原因经 `sink.fail` 记入 `first`；`OutOfMemory`／`AnalysisFail` 原样传播。 | `FailureChannel` / `FailureSink` / `FailureSink.absorb` |
| assert* / check* / require* | `assert*` 经 `abortCompilation` 报不变量破坏；`check*` 返回判定或经 `sink.fail` 拒绝；`requirePresent` 解包必中的 optional。 | `alwaysAssert` / `requirePresent` / `abortCompilation` |
| arity | 参数个数；只作代码规则名保留，注释与用户报文使用 `argument count`／`parameter count`。 | `checkZCallArity` |
| 快照回滚 | 非成功即 restore 并丢弃已发布事实，孤儿不外泄。 | `AirSnapshot` / `dropPublication` |
| live-fetch | append 会重分配 extra，借用切片不跨 append；按需现取或持有 owned copy。 | `AirView.tagOf` / `InstView.dataAs` |
| deliveness | 含扩展指令 tag 的 body 全量发射，由 LLVM DCE 清理；无扩展指令 tag 的 body 走上游 liveness。 | `Air.hasZTag` |
| InstLoc / splice | 定位 AIR 指令所在 body 并原位改写。 | `locateBody` / `spliceAtLoc` |
| WritableWalker | def→use 引用遍历器（spill 边收集与纯读检查）。 | `Operands.WritableWalker` |
| hidden args | 调用实参表末尾的隐藏实参区 `(task, frame, result, params)`。 | `AirWriter.appendCall` |
