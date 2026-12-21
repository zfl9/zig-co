# z-dialect 术语表（Glossary）

> 服务对象：lowering pass（`src/z_lowering.zig` + `src/z_lowering/`）及其与编译器/std/用户面的交界词。跨层词条只收 pass 依赖或与之同名的
> frontend 概念，并在定义里标出层（例如“前端结果位置”与“结果位置”）。
> 用途：把散落在代码注释里的架构词汇集中定义——新人读代码遇到词先查此表，
> 不靠 grep 反推。条目 = 术语 → 一句话定义 → 代码锚点（函数名 / 当前行号）。
> 更新纪律：改代码时若动了表中概念，顺手更新本表（与 AGENTS.md §6 的自查项同列）。

## 分层词（语言 / 模型 / 原语 / ABI / 用户态）

这些词按层级使用，互不替代：`z dialect` 是语言扩展，`z coroutine` 是这套扩展定义的执行模型，
`z primitive` 是模型对用户暴露的关键字与 builtin，`z coroutine ABI` 是围绕模型的完整 ABI 契约，
`std.co` 只是它在标准库侧的载体，`z coroutine runtime` 是用户代码承担的驱动职责。

| 词 | 定义 | 锚点 |
|---|---|---|
| `z dialect` | 本 fork 在官方 Zig 之上增加的语言扩展：新关键字、builtin 与配套类型／求值规则（`zfn`／`@spawn`／`@resume`／`@cancel`／`@yield`／`zcall`／`zfor`／`@task`／`@Task` 等）。它描述语言面，不指 lowering pass 或用户态驱动 | `docs/z-spec.md` §1；`src/AstGen.zig` 的 z token 分派 |
| `z coroutine` | 可自由挂起/恢复的执行模型（挂起点为 `zcall`／`@yield`）：由用户代码驱动、无自有栈的协程。编译器把 `zfn` lowering 为单个机器函数，状态放在显式帧中，恢复点由 pc／`switch` 分派；drive 在驱动者的普通栈上执行，挂起时不保存栈。源形态是 `zfn`，一次 `@spawn` 得到一个 task | `docs/z-spec.md` §1／§4；本表 `lowered zfn`／`frame`／`dispatch`／`z coroutine runtime` 行 |
| `z primitive` | 模型对用户暴露的关键字与 builtin 集合；前端据此发 z instruction。`drive primitive` 是其中 `z_spawn`／`z_resume`／`z_cancel` 的语义子集，按 drive/segment 语义另立词条 | `docs/z-guide.md` §4；`Air.isZFrontendTag` |
| `z coroutine ABI` | 围绕 z coroutine 的完整 ABI 契约：任务头布局与保留字段、`zfn ABI` 的隐藏参数与 `DriveStatus` 返回、`Result`／`ResumeArg` 载荷与终态，以及 root `ZContext` 的按名发现、校验与发布。`std.co` 只承载其中标准库侧的一部分 | `docs/z-spec.md` §1／§5；`Sema.getZTypes`；`TaskAbi.Head.resolve`；`lib/std/co.zig` |
| `std.co` | 标准库侧的 ABI 命名空间，承载 z coroutine ABI 的部分实现锚点：`Task`／`DefaultContext`／`DriveStatus`／`spawn_alloc`。Sema 从中按名取这些声明，lowering 按 `Task` 的字段名解析任务头并校验布局常量；用户面只经 z primitive 与 `@Task()` 方法访问 | `lib/std/std.zig` `pub const co`；`lib/std/co.zig` |
| `z coroutine runtime` | 用户态职责：发起 drive、持有 `*@Task()` 句柄、在 `.done`／`.canceled` 后释放 task。编译器与 std 只提供 ABI 类型、lowered zfn 状态机和 `Task.free`；不创建线程、不调度、不自动释放 | `docs/z-spec.md` §5；`docs/z-guide.md` §6；`Task.free` |
| `z task handle` | `@Task()` 给出任务头**类型**，`@task()` 只在 zfn 内给出 `*@Task()`。root frame 是 pass 生成的匿名 tuple，源码无法命名完整的 head+frame 类型，因此用户句柄只有这个指向分配基址的指针：`@Task()` 类型每次编译稳定，frame 布局与对齐逐 zfn 变化，释放整块分配所需的长度与对齐存在 head 里。没有值形式或变体，`free`／`from_ctx` 挂在该类型上 | `docs/z-spec.md` §3；`docs/z-guide.md` §3；`tests/task-pointer.zig` |
| `Result` / `ResumeArg` | root `ZContext` 的两个类型名，逐名回退到 `void`；分别进 `Task.state.done`／`.resuming` 载荷并跨帧边界。库内自检读 `@Task().Result`／`@Task().ResumeArg` 的口子也归这条 | `Sema.getZTypes`；`lib/std/co.zig` |
| `ZContext hooks (init / on_finish)` | `init` 是 `ZContext` 的初始化器，由 `@spawn` 在任务分配之后、首次 drive 之前调用，实参为 `(&ctx, init_args...)`；缺少该钩子时直接以 `ZContext{}` 初始化 ctx。`on_finish` 是终态钩子：pass 在每条终态路线上先提交 `.done`／`.canceled` tag 再调用它，之后不再访问 task。`Task.free` 要求任务已到终态；`on_finish` 内调用也满足这一前提，因为终态 tag 已先提交 | `docs/z-spec.md` §1.3.1／§5.1；`Task.free` |

## 流水线划分（两相 ＋ 两族展开）

| 词 | 定义 | 锚点 |
|---|---|---|
| leaf / compositor | zfn 体的两种**源码形状**（leaf 只含 `@yield`，compositor 含 `zcall` 或 `zfor`）。它们只在 AstGen 的声明检查上有意义：Sema 与 lowering 不读这个分类，只处理 `fn`、z 指令和可挂起函数的状态机变换；进入 lowering 的 AIR 可以因 comptime 裁剪而完全没有挂起点，这样的空体既非 leaf 也非 compositor。体里另有 `@spawn`/`@resume`/`@cancel` 不改变分类，分类只由 `@yield`/`zcall`/`zfor` 决定；只有驱动原语的体被 must-contain 规则拒绝。一条 zfn lowering 路吃下全部形状 | `FnLoweringRecord.is_zfn_lowered` |
| drive | 一次进入 lowered zfn 的调用（spawn 首驱、zcall callee、@resume/@cancel）；相一展开 resume/cancel 的驱动帧 | `TaskDrive.emitSequence` / `TaskDrive.expand` |
| drive primitive（驱动原语） | `z primitive` 的子集：`z_spawn` 创建并启动新 task；`z_resume`/`z_cancel` 驱动目标 task 到终态。三者在 caller 的**同一次 segment** 内完成这次创建/驱动，**不产生挂起点**（不切 segment）。所以“交给它的 `&local` 只在那次 drive 内有效”，越过 = UAF（spec §6.7 第 8 条）；`zcall` 不在此列（caller 在它上面挂起、callee 的帧内联在 caller 帧里）。与 `suspend point` 是两个词，不互换 | `expandSpawnOne` / `expandResumeOne` / `expandCancelOne` |
| driver | 执行一次 drive 的一侧；含 spawn 首驱，所以 `z_spawn`/`z_resume`/`z_cancel` 都是 driver z 指令 | `lowerFnBody` / `lowerZFnBody` |
| 执行上下文（execution context） | 承载一次求值的线程上下文：`threadlocal` 的实例、线程标识、栈地址都由它决定。它只在承载它的那次 drive 的**求值点**取样；跨挂起保存的值（含 thread id、`&tls_var`、`runtime_nav_ptr` 派生链）是显式状态里的普通 spill value，恢复后读回同一份保存值，lowering 不做重定位、修补或 replay（spec §6.9）。一个 task 的不同 drive 可以在不同线程上执行，并发 drive 同一 task 是 UB；需要当前 drive 上下文时必须在操作点实时调用线程 API／访问 TLS 变量 | `runtime_nav_ptr` / `SpillAnalysis` / `z-spec.md` §6.9 |
| 求值点（evaluation point） | 承载表达式的 AIR 指令执行的那一点，线程上下文随它固定：`zcall` 实参 = 首次到达该调用点的那次 drive，`@spawn` 实参 = spawn 点（spawner 的线程），`@resume`／`@cancel` 实参 = 发起那次 drive 的线程。值是求值点的结果；place/地址表达式也由它的 AIR 指令在发射位置求值，跨挂起保存为普通值、恢复后读回同一份地址（spec §6.9） | `appendUserParamStores` / `emitSpawnFrame` |
| spawn | 相一（展开）：z_spawn 展开（alloc size 回写 + entry store） | `expandSpawnOne` |
| decode | 把 z instruction 的 packed payload（`air_extra`）按 tag 解包成 typed record；当前 body 只读，但可能触发 callee 分析。不是字节码解码器 | `decode` / `TaskDrive.decodeDriveInput` / `SpawnSite.decode` |

## 结构概念

| 词 | 定义 | 锚点 |
|---|---|---|
| zfn | 源级函数（关键字）；它是 `z coroutine` 的源形态 | `zirZTask` |
| lowered zfn | 一个 zfn 经 z lowering 后得到的单一机器函数；使用 zfn ABI 并返回 `DriveStatus` | `lowerFnBody` |
| lowered body | lowered zfn 的函数体；普通函数被原地展开的 body 不叫此名。代码里分两段称呼：发射器正在拼的平坦序列叫 `emitted_body`，它提交后作为 AIR 表被 pass 自审时叫 `lowered_air` | `lowerFnBody` / `lowered_air` |
| task | 一次 `@spawn` 的整块分配：task head（`@Task()` 类型）+ 尾随的 root frame；zcall callee 的 child frame 内联在 caller 帧的 `child` 槽，仍是同一个 task。task 之间没有父子关系；`state` 是 root 聚合状态，不是 per-call 状态 | `Task` / `TaskAbi.Head.resolve` |
| DriveStatus | 一次 drive 的返回状态（`yielded`/`done`）；zcall 链上每个 callee 各返回自己的值 | `DriveStatus` |
| UserRet | zfn 声明的用户返回类型（进 `Task.state.done` 载荷）；与 `DriveStatus` 是两个轴：`UserRet` 是用户写的，`DriveStatus` 是 drive 的机器返回 | `zfn_user_ret_types` / `zfn_user_ret_types_by_nav` / `zUserRetTypeOf` |
| zfn ABI | lowered zfn 的机器调用约定：隐藏参数尾（task/frame/result/params）与 `DriveStatus` 返回约定；它是 `z coroutine ABI` 中机器调用约定那一面。task 参数是 allocation base/head 指针，整条 zcall 链共用同一个；第四参 `params` 是 `?*const anyopaque`，指向 caller 本次首驱的 `StackParams` tuple（无 stack 参数及 resume/cancel 时为 null） | `z_hidden_param_count` |
| hidden regions（三区间） | 前三个隐藏参数（task/frame/result）各自指向的字节区间：head（`[0, S)`）、frame（头之尾或 caller 的 `child` 槽）、result slot（root 的 `.done` 载荷或 caller 的结果槽）。ABI 的对齐／长度属性与“不声明 `noalias`”的裁定都以区间为单位：后端用这三个区间把对齐与长度重新声明到擦除后的参数上；不相交只在**访问**粒度成立，靠“状态只改 tag”与“不整块访问”两条不变量撑住。第四参 `params` 不指向任务内存，不声明任务区间属性；`StackParams` tuple 非空时后端可重述 tuple 自身的 `align` 与 `dereferenceable_or_null`（不声明 noalias、nonnull 或绝对 dereferenceable） | `assertHiddenRegionsStayTyped` |
| ZFnParamFact.PassingMode | 每个声明运行期用户参数的三档传递路径：`none`（单值，无 `.arg`／无槽）、`stack`（多值且所有 reader 都在首驱第一个挂起点前，打包进 callee 的 `StackParams` tuple 经 `params` 传入，不占帧槽）、`frame`（存在跨挂起 reader，占 `frame.params` 一个槽）。逐实例发布在 `Zcu.zfn_param_facts`，字段 `stack_params_ty` 指向按声明序排列的 `StackParams` 字段类型（无 stack 参数时为规范空元组 `.empty_tuple_type`）；`hasStackParams()` 是判断 tuple 非空的谓词 | `Zcu.ZFnParamFact.PassingMode` / `init` / `zfn_param_facts` / `Zcu.ZFnParamFact` |
| StackParams | 一个 callee 实例的 `stack` 参数 tuple 类型（字段序 = 声明序，字段类型 = 声明的参数类型）；无 `stack` 参数时是零字段规范空元组 `.empty_tuple_type`。zcall 首驱把字段写进入口区共享存储（所有非空站点按最大 `abiSize` 与最大 `abiAlignment` 分别取最大）；setup 的 `z_br(merge, tuple_opt)` 与 resume 的 `z_br(merge, null)` 汇入 `BlockParams` 物化的 merge `z_label(?*const anyopaque)`，块参数值直接作为 call 的 `params` 实参；`@spawn` 首驱由该站点自持的普通栈 `.alloc` 装自己的 tuple | `CallSite.appendUserParamStores`（`.stack`） / `Zcu.ZFnParamFact` / `BlockParams` |
| root zfn | `@spawn` 的目标 zfn；其 lowered zfn 由 `Task.entry` 指向 | `zirZSpawn` |
| z instruction（z 指令） | 前端为 `z primitive` 发出的 AIR 指令，pass 的改写对象。pass 降低五个 frontend z instructions（`z_spawn`/`z_resume`/`z_cancel`/`z_yield`/`z_call`）：drive/spawn 走 expansion 子阶段，yield/call 走 emitter；`z_task` 由 `lowerZTaskInst` 重写成 bitcast（不新增指令）；`z_task_ty` 是 ZIR 类型指令，不产生 AIR。body 里仍留下的即 unlowered z instruction（frontend z tags 由 `Air.isZFrontendTag` 判定）。不是汇编器伪操作 | `needsExpansionTag` / `Air.isZFrontendTag` / `Air.hasZTag` / `lowerZTaskInst` |
| body tree（体树） | 对 Sema 原始体的递归扫描结果（纯读）：body 归属与挂起点表 | `BodyTree` |
| insert / inserted | pass **插入**的 `z_label`/`z_br`/`z_cond_br`/`z_switch_br`（与 frontend z tag 相对：它们是留给后端的产物） | `Air.isZInsertedTag` |
| block param / branch arg（块参数 / 分支实参） | `z_label(T)` 在 block 入口定义块参数值 ref（指令 index 就是该值；`payload.id` 是分支目标 label 号），`z_br(label, arg)` 在分支边携带类型与目标 `T` 精确相等的分支实参（void 为 `.void_value`，零宽为唯一值常量）；`z_cond_br`/`z_switch_br` 只作控制分裂、目标为精确 void label。所有物化块参数（源容器 join、loop-switch head、stack 参数 merge）统一登记在 `BlockParams`；LLVM 后端只为有运行期位/`fn` 表示的 `T` 在 label 处建 `phi`；跨挂起块参数值走通用 `SpillAnalysis`/`SlotLoads`，独立记账为 `block-param-placement`/`block-param-load` | `Air.ZLabel` / `AirWriter.appendZLabel` / `AirWriter.appendZBr` / `BlockParams` / `FuncGen.airZLabel` |
| segment（段） | 放置判据的单位：发射序 CFG 上**不穿任何挂起点**的一条执行路径。一个 drive 可以执行多个 segment（`zcall` callee 同步完成时），同一个 segment 也可以被循环执行多次。读与定义同 segment ⇔ **每一条** def→read 路径都不穿挂起点（即值不在任何挂起边上活跃）；定义在挂起点上时可用点是它的续点（它自己那次挂起不算），绕回定义重新执行的路径送的是新值、不算跨挂起。挂起点是**潜在**挂起：`zcall` 即使 callee 同步完成也切 segment；`@yield` 同时结束 segment 与 drive，`zcall` 只在 callee 返回 `yielded` 时结束 drive。与 drive 的分工：drive 是调用/频率单位，segment 是存活/放置单位 | `SuspensionGraph.classifyCrossing` / `SuspendCrossing.none` |
| segment number（段号，已退役） | 旧判据的线性近似：段号 = 一条指令之前有几个挂起点；seg_of 表随判据一起退役。现在的 segment（上一行）是它在发射序 CFG 上的正确形式；different_segment／loop_carried 两个理由词也已退役，只作历史词 | `SuspensionGraph` |
| body | AIR block/loop/cond 臂等指令体（成员表由 body tree 记录；种类统一为 `BodyKind`） | `BodyTree.BodyInfo` / `BodyKind` |
| suspend point | `z_yield`/`z_call` 挂起点（跨它 def→use 需 spill 或经帧）；集合的唯一权威是 `TagSets.suspend_point`，plan/发射序/图三处都问它 | `TagSets.suspend_point` / `LabelTables.suspend_points` / `EmissionOrder.suspend_points` |
| cancel cleanup（取消清理） | `@cancel` 时执行的那段 defer 体的清理（产物 **defer cleanup body**）：Sema 把它的成员当一段 `air_extra` 表记下，并把 `{off, len}` 写进拥有它的 `zcall` 站自己的 `Air.ZCall` payload；pass 把它当普通 terminal child body 打标签、排序、铺下；借 LLVM coroutine lowering 的 cleanup block，不是“排空队列”。分层：ZIR 侧的范围都长在站点自己的 payload 上——direct `zcall` 的 `Zir.Inst.ZCall`、field 形式 `.z_field_call` 的 `Zir.Inst.ZFieldCall`，以及 `for_cond` 的 `{cleanup_index, cleanup_len}`（`zfor` 条件站，克隆在循环头取一次）；三者都经 `zCallCleanupBody` 解码，由 `expandZCall` 在站点建好后调 `attachZCallCleanup` 分析并写进站点自己的 `Air.ZCall`。lowering 侧 `InstView.childBodies` 把它作为 `z_call` 的 child slot 解码，`BodyTree` 在正常 walk 中登记，`InstLoc` 经 `singleBodyWindow` 读写，`EmissionOrder` 在站点后递归，`SuspensionGraph` 增加 `z_call -> cleanup entry` 的 cancel edge，`Emitter.emitZCall` 在 guard 之后铺下 cleanup；guard 省略时仍把无运行期 cleanup 铺成不可达终止块；执行由站点 done path 的 `task.canceling` 门控。它不是普通 join arm（fall-through 仍为 `no_node`），也不在 `body_container` 里；`body_host` 是 body 走查的集合 | `Air.ZCall` / `zCallCleanupBody` / `attachZCallCleanup` / `InstWriter.setZCallCleanup` / `TagSets.body_host` |
| cancel guard（取消门） | zcall done 路在 caller 继续前读 `task.canceling` 并切断**tail**（该站点之后的 caller 代码）的分支；cleanup body 含运行期指令时先执行该站点的 cancel cleanup。纯 return（cleanup body 无运行期指令，且 continuation 只含不落运行期代码的记录并以不产生 store 的返回结束：caller-result 委托或零宽结果；零宽 `.ret_load` 仅在 caller ret location 为 `.none` 时放行）的站点省略，判据在 `collectCallTails`；drive tail 仍是终态 `.canceled` 的唯一翻译点。分支把 cancel prong 标成 `.cold`（该站点有 cleanup body 时，标记落在 cleanup 块入口）或 `.unlikely`（无 cleanup 时目标是共享的 done 出口，只能以边权表达） | `emitCancelGuard` / `collectCallTails` |
| cancel arm（取消臂） | cancel guard 的 then 侧：站点 done 路上一条 `z_cond_br` 的取消目标，落到 cleanup body 的 label（没有 cleanup 则落 `done_label`）。cleanup 以 `z_br(done_label)` 收尾，所以这条臂**不执行站点之后的 tail，也不执行本帧自己的 `ret` 投递**。臂上的 frame 完好——frame 没有“被切断”这个动作，被切断的只是代码路径。只有含 `zcall` 的 body 拥有它：`emitCancelGuard` 的唯一调用点是 `emitChildCall`，`@yield` 没有 guard | `emitCancelGuard` / `emitChildCall` / `done_label` |
| call tail（调用点尾巴） | 一个 `zcall` 站点之后、到函数出口之间由 caller 自己执行的代码。取消时被切断的就是它；`CallTailShape` 的两种形状（`.delegated_direct_return` 归 caller-result 委托、`.zero_width_direct_return` 归不产生 store 的零宽返回）加上 `callContinuationIsPureReturn` 的无运行期记录/返回扫描就是“没有任何东西可切断”的判别式，命中的站点省略取消门；零宽返回的 ret 操作数不必是站点本身，但 `.ret_load` 只在 caller ret location 为 `.none` 时视为空操作。源 store/ret/br 投递不再有 direct 省列，均保留 guard | `SessionTables.CallTailShape` / `SessionTables.callContinuationIsPureReturn` |
| site inline（站点内联） | Sema 在 `zcall` 站点把 callee body 并入 caller、替换该站点；不发射 AIR `z_call`，该站点没有 child frame、参数副本或那次 call。与 lowering 的 cancel guard 省列是两条独立的决定轴；当前准入形状见 `pure-tail shape` | `Sema.analyzeCall` / `expandZCall` |
| inline candidate（内联候选） | AstGen 写进站点 `ZCall`/`ZFieldCall` payload 的 `inline_candidate` 形状判决：只表示源码形状允许 Sema 继续检查，不是最终 `z_inline`，也不是函数级 bit | `Zir.Inst.ZCall.inline_candidate` / `AstGen.fnDeclInner` |
| pure-tail shape（纯尾形状） | 站点内联的当前源码准入形状：body 只有一条挂起类 `zcall`、该站点是最终 `ret` 的操作数本身、站点实参前缀之后到最终 `ret` 的指令区间除 compiler-generated 指令外没有 caller-authored 指令、站点处无 live plain defer/errdefer。它是当前判据的名字，不是所有安全内联的必要条件 | `z-spec.md` §5.2 / `AstGen.fnDeclInner` / `AstGen.zTailIntervalIsBookkeeping` |
| caller-authored 指令 | 为源码中 caller 自己写的操作生成的 ZIR/AIR 指令：store/load/call/算术/分支/容器/挂起点/defer 等。纯尾判据的站点到最终 `ret` 区间里，除 compiler-generated 指令外不得出现它 | `AstGen.ret` / `z-spec.md` §5.2 |
| compiler-generated 指令 | AstGen/Sema 为 debug、error trace、`validate_const` 等生成的指令/记录，不是 caller-authored 指令。它们可以留成 ZIR 记录，也可以按配置落 AIR（例如 error tracing 的 restore）；“不是 caller 代码”不等于“一定不落代码” | `AstGen.ret` / `z-spec.md` §5.2 |
| 前端结果位置（frontend result location，RL） | AstGen 给表达式算出的“结果写到哪”：`ResultInfo.Loc` 的标签 —— `.ptr`（写穿到给定指针）／`.ty` 与 `.coerced_ty`（只有类型，按 rvalue 求值）／`.ref` 与 `.ref_coerced_ty`（要一个指针，带／不带强制目标类型）／`.inferred_ptr`（推断分配的槽，类型未知）／`.discard`／`.none`。AstGen 决定（`assign` 给左值指针、typed `var`/`const` 给分配槽、`ret` 给 `ret_ptr`；控制流把 RL 转发到每条产生值的路径：`break` 操作数、`if`/`switch` 的各 prong、循环的 `else`、`orelse`/`catch` 的 RHS），Sema 消费。转发由 `AstRlAnnotate` 的 `nodes_need_rl` 门控：没有 provider 消费指针时 `.ptr` 降级 `.ty`，整条表达式按值求值、在消费端写一次。`.{}` 在 `.ptr` 上逐字段直写目标，`T{...}` 不把指针传给字段。**不要与本表“结果位置（result location）”混用**：那条是 pass 的 call result site（callee 终态投递的目标），这条是源码表达式的 RL | `AstGen.ResultInfo.Loc` / `AstRlAnnotate.nodes_need_rl` / `AstGen.structInitExprPtr` / `AstGen.setBreakResultInfo` |
| 结果位置（result location） | 一个 callee 的终态投递所写的地方：caller 的隐藏结果位置（`.caller_result`，root 是 `task.state.done` 载荷、嵌套是 caller 侧结果槽或上游隐藏位置）或该站点自己的 caller-side 结果槽（`.stack`/`.frame`）。仅当唯一 laid-down reader 是紧接着站点的 `.ret`/`.ret_safe`、两侧 UserRet 经 `resolveInferredErrorSetUnion` 解析后精确相同且 caller 有运行时结果位置时，才把 caller 隐藏结果指针直接交给 callee（`call_result_delegated`）；其余站点 callee 写 caller-side 槽（读者同段 `.stack`、跨挂起 `.frame`），caller 读者按 `SlotLoads` 分组读回。每个 zfn 自己的 `ret_ptr` 占位由 `PointerFlow` 判定，决策记为 `SessionTables.RetLocation` / `ret_location`：无跨挂起访问、无逃逸且所有访问都在 terminal 段时直接重定向到隐藏 `result`；否则本 zfn 在 `frame.locals` 开 `ret_slot` 槽，终态 `.ret_load` 复制到隐藏 `result`。`.stack` 共享槽与 `.frame` 槽都随源 store 复制，源码/cleanup 不能寻址 caller 的隐藏结果位置；取消路径上可见的目的地只由 caller 的普通尾代码写，因而保持调用前最后一次写入 | `SessionTables.call_result_delegated` / `SessionTables.RetLocation` / `Storage.Placement.callResult` / `Emitter.emitRet` |
| call site（调用点） | 识别期 `zcall` 记录（`CallSite`）：callee/child frame；`user_args` 为 `[]CallArg`（实参与其 `param_ty` 及 callee 发布的 `passing_mode` 配对）；站点另复制 callee 的 `passing_modes` 表与 `stack_params_ty`；运行期每个 call site 有一个恢复点与一处结果投递 | `CallSite` / `call_site_of` |
| callee / child frame | `zcall` 的目标 zfn 叫 **callee**；它的帧叫 **child frame**，内联在 caller 帧的 `child` 槽。站点内联（`z-spec.md` §5.2；当前纯尾判据）的 callee body 直接跑在 caller 帧里，该站点没有 child frame、没有参数副本。两者都不创建新 task：整条 zcall 链仍在同一个 task 里。`@spawn` 的目标也是被调函数（root zfn），其结果类型同记在 `callee_result_ty`；但它创建**新 task**、帧是 root frame，不叫 child frame（task 之间没有父子关系） | `CallSite` / `FrameLayout` |
| def / use / user | 数据流三词：**def** 产生值；**use** 是值作为操作数的一次出现（def-use 的边，LLVM `Use`）；**user** 是持有该 use 的指令（LLVM `User`）。`UsersIndex` 是 def→user 的反向索引，按指令记录；逐操作数的 use 边由 `Operands` 走查。`WritableWalker` 走的就是 use 边。load 事件的日志 `readers` 数的是 reader（每个 user 一次），不是操作数出现次数：`x + x` 是 1 个 reader、2 次操作数出现，事件报 `readers=1` | `UsersIndex` / `Operands.WritableWalker` |
| reader | **读位置上的 user**：消费槽值的指令。reader 是角色，不是 IR 实体；`UsersIndex` 的 user 经 `isEmittedRead` 过滤后才是 reader（`emitsNothing`、容器投递 `br` 不是读）。`ReaderGroup`/`ReaderGroups` 是一组 reader 与组表，`groupReaders` 按 anchor 建组。reader 不一定由 load 服务：zero-width 命名唯一值；caller-result 委托的 `.ret` 直接返回隐藏结果位置。`ReadOnlyWalker` 是只读操作数走查器，不是本行的 reader；走查器局部量叫 `walker` | `SlotLoads.groupReaders` / `SlotLoads.isEmittedRead` |
| load（访存指令） | 读一个指针指向的内存并**产生**一个 AIR 值（`Air.Inst.Index`，`toRef()` 后成为 reader 可命名的 `Air.Inst.Ref`）。load 自己是 loaded value 的 **def**，同时是 slot pointer 的 **use**；一条 load 可服务多个 reader（`readers/loads` 的差是共享掉的条数）。不是“从内存取出一个已有 ref” | `AirWriter.appendLoad` / `SlotLoads.insertSlotLoads` |
| container（容器）两个含义 | 跨作用域名字必须带语义限定，短作用域内无歧义的局部变量才可保留裸 `container`。**body container**（body 容器）指 `TagSets.body_container` 那组拥有子 body 与 join 位置的控制流 tag：`block`／`loop`／`cond_br`／`try` 族／`switch_br`／`loop_switch_br`／`dbg_inline_block`；问“谁拥有这个 body”时用 `body_*` 名。**cycle container**（环容器）指 `EmissionOrder.cycleContainer` 沿属主链选出的最外层 `.loop`／`.loop_switch_br`，是 preheader load 的锚点，日志 token 为 `anchor_kind=cycle_container`；问“load 挂在哪条指令、每 drive 跑几次”时用它。block/inline 的值结果由物化 `z_label(T)` 定义块参数值、`z_br(label, arg)` 携带分支实参，不再有值容器槽概念；块参数的源容器集合是 `TagSets.block_param_container`（`block`／`dbg_inline_block`，`body_container` 的子集；`loop` 恒为 `noreturn` 不物化 join），运行时 `loop_switch_br` 的 head label 与 stack 参数 merge label 是 `BlockParams` 另外两类合成来源。两者不是同义词：同一个 `loop` 指令可以同时是 body container 与 cycle container，名字只表达当前问题的那一面 | `TagSets.body_container` / `TagSets.block_param_container` / `SlotLoads.LoadAnchorKind.cycle_container` / `BlockParams` |
| load insertion（load 插入） | 决定一条 load 在哪个 **anchor** 发出。`LoadAnchor` 只有两个物理落点：`.entry` 序言、`.inst` 指令前；`LoadAnchorKind` 的枚举全集是 `def_reader`／`continuation`／`body_first`／`cycle_container`／`entry`／`branch`／`delivery`，每个 `*_load` 事件只报自己可产生的子集（见 `failure-handling.md`）。`def_reader` 与 `continuation` 都是未共享回退，后者按续点命名（帧槽 save 或 direct ret_location 快照）；`body_first` 是覆盖一组 reader 的最早 reader，`cycle_container`／`branch`／`delivery` 是 preheader／条件分支／恢复点合成锚点，`entry` 是 drive 入口。与 `placement`（存储在哪）分开；事件报 `anchor`／`anchor_kind`，`anchor` 是第一条 load 所在组的落点：指令类报那条 AIR 指令，`entry` 没有指令、用 def 作哨兵。cleanup reader 与普通 reader 走同一套分组；cleanup 不再有独立 anchor kind，也不再补 `body_id != 0` 的行。`insertSlotLoads` 是共享插入，`serve<reader>Reads` 把每个 reader 接到它的值上（load 或零宽单值），per-reader 回退可能不产生 load | `SlotLoads.insertSlotLoads` / `SlotLoads.serveReads` / `block-param-load` / `alloc-load` |
| 投递放置（placement） | 一个值在生产者与消费者之间**放在哪**：判据是它的 live range 与 segment 边界（挂起），取能覆盖该范围的最小存储。五个词不互换：`delivery` = 怎么到、`placement` = 放在哪、`insertion` = load 插在哪（见 load insertion 行）、`location` = 放置解析出的地址（`callResultLocation` 返回的就是它）、`place`／`value` = 那个地址是当场派生的还是求值点取样的（下两行）。每类值只拥有其放置子集 | `PlacementAudit.report` / `Storage.Placement.zInstResultStaysInSegment` |
| place（地点表达式） | 一个**地址表达式**，不是地址的值：zcall 结果位置、store 目的地、参数指针都可以是 place。它由承载它的 AIR 指令在其发射位置求值；当该地址（含 `runtime_nav_ptr` 及其投影链）跨越挂起时，它和普通值一样被 spill 到 `frame.locals`，恢复后读回保存的地址，lowering 不重定位、修补或 replay（spec §6.9）。需要写当前 drive 的 `threadlocal` 实例时，必须让访问指令在操作点实时派生地址。与 `placement` 不是一件事（那是存储分类），与 `location` 也不是（那是解析出的地址）。作动词时 `place<值>` 表示决定并记录放置；把 reader 接到值上是另一动作，叫 `serve<reader>Reads` | `SpillAnalysis` / `Storage.Placement.callResult` / `z-spec.md` §6.9 |
| value（值） | 一次**求值**的结果：求值点是承载它的 AIR 指令执行的那一点（`zcall` 实参 = 首次到达调用点的那次 drive，`@spawn` 实参 = spawn 点，`@resume`／`@cancel` 实参 = 发起 drive 的线程），取样后写进任务存储就只是值——后续 drive 读它不重新求值、也不重新取样线程上下文。指向 `threadlocal` 的指针值就是该求值点线程的实例；跨越挂起时按普通 spill value 保存，不随 drive 的线程重定位。被**折进使用点**的 `const` 绑定同样由其 AIR 指令的发射位置决定求值点，不存在按使用点重新派生的例外（spec §6.9） | `appendUserParamStores` / `emitSpawnFrame` / `SpillAnalysis` |
| call result 放置（三个来源） | 调用结果的三个来源：**caller_result**（日志里的 `direct`；唯一 immediate reader 是 `.ret`/`.ret_safe`、类型解析后精确相同、caller 有运行期结果位置 ⇒ 直接写 caller 隐藏结果位置，0 槽 0 load 0 store；callee 只终态写由结果位置契约保证；不是独立放置挡位）/ **stack**（`call_result_stack`：单个共享 entry-zone alloca，每站点按其结果类型 bitcast 指针；判据 = 读全在产生结果的同一 segment 内，所有 `.stack` 站点共享同一槽，reader 不重叠由 segment 判据保证）/ **frame**（`call_result_frame`，读者跨挂起时必须）。日志 `call-result-placement:` 尾附 `stack_alloca_count`/`stack_alloca_bytes`/`stack_alloca_align` 区分站点数和共享槽实体。读回的 load 不在放置里：stack 与 frame 都走 `SlotLoads.groupReaders` 的通用证明（`call-result-load`）；无 reader 站点仍有合法对齐 `.stack` 槽但不装 load。`.stack` 与 `.frame` 的结果都只由 callee 终态写槽，源码 store 在 caller 尾代码复制 | `SessionTables.call_result_delegated` / `Storage.Placement.callResult` / `BodyPrologue.serveCallResultReads` / `PlacementAudit.callResult` |
| 块参数放置（block-param-placement） | `BlockParams` 物化的块参数标签在有运行期位时独立记账：源容器 join、合成 loop-switch head 与 stack 参数 merge 都计入分母。**direct**（读者直接读 label/SSA 值，无槽）/ **frame**（跨挂起读者通过 spill 记录的 `FrameSlotSource.block_param` 槽与按组分组的 load 读写）；loop-switch head 和 stack merge 没有源读者，必为 `direct`，不产生 load 行或帧槽。不再有 entry-zone 容器 alloca；`z_br` 携带分支实参而不再写容器槽 | `BlockParams` / `PlacementAudit.blockParam` / `block-param-placement` |
| resume_arg（caller/drive 视角） | `ZContext.ResumeArg` 声明的恢复参数类型（缺省 `void`）及其值通道：drive 在 `@resume`／`@cancel` 进入时把实参写入 `task.state.resuming` 载荷，该载荷在整个 drive 内有效；`@yield()` 的返回类型和 `@resume`／`@cancel` 的实参类型都按它校验。它是调用方注入的参数（参数类型是 `ResumeArg`），不是 lowering 的结果槽、负载槽或放置表名 | `ResumeArg` / `task.state.resuming` |
| resume_value（callee/leaf 视角） | callee 在 `@yield()` 表达式处读到的值，来源是当前 drive 的 `.resuming` 载荷；lowering 把它作为独立来源 `FrameSlotSource.resume_value`：`SessionTables.resume_value_requests` 中的每个 yield 按 `Storage.resume_value_direct`（不占槽，读者就地读 payload；caller `ret_location == .direct` 时在续点先做快照）或 `SessionTables.resume_value_frame`（续点在 save 写帧槽；同段读者由 `SessionTables.resume_value_save_readers` 指向 save 的 payload load，其余跨挂起读者走槽 load）放置。日志事件为 `resume-value-placement`／`resume-value-load`；零宽 `ResumeArg` 的 yield 进 `zero_width_yields`，不进入此表。与 resume_arg 的区别：driver 注入的是 arg，callee 在 `@yield()` 拿到并参与放置的是 value | `SessionTables.resume_value_requests` / `Storage.resume_value_direct` / `SessionTables.resume_value_frame` / `SessionTables.resume_value_save_readers` / `FrameSlotSource.resume_value` / `PlacementAudit.resumeValue` |
| resume_value 放置（两个） | `resume_value` 走同一放置：**direct**（`resume_value_direct`，不占槽；驱动把 arg 写进 `task.state.resuming` 载荷，读全在同一个 segment 内 ⇒ 就地读载荷）/ **frame**（`resume_value_frame`，跨挂起 ⇒ **resume value save** 在续点把值写入槽）。判据同调用结果/容器（`Storage.Placement.zInstResultStaysInSegment`）；**保存只有 frame 放置需要** ✓（下一次 resume 会覆盖载荷 ⇒ 跨挂起直读 = 静默错值 ✗）。读回的 load 不在放置里：两个半边通常按 `groupReaders` 分组（覆盖 reader 的最早 anchor／环 preheader／没有覆盖锚点时每 reader 一条；frame 与 direct 两个半边都报 `resume-value-load`，该事件按来源命名，两种放置共用）；例外是 `ret_location == .direct` 的 zfn 在 yield 续点先做一次直投快照 load（防 `.done`/`.resuming` 共享载荷被结果写覆盖，仍不占帧槽；续点快照无法安装是不变量破坏并 abort，不回落普通分组）；无 emitted reader 时 `serveResumeValueReads` 不发 state access、payload／slot 指针与 load，placement 仍按空 reader 集计 direct，`ResumeArg = void` 进 `zero_width_yields` 同样无 payload 材料 | `emitYieldResumeSave` / `Storage.Placement.zInstResultStaysInSegment` / `BodyPrologue.serveResumeValueReads` / `BodyPrologue.serveDirectResumeValueReads` |
| site | 识别期静态记录：`CallSite`（`zcall`）/ `YieldSite` / `SpawnSite`；运行期挂起位置叫 suspend point | `CallSite` 族 |
| yield/done exit pair | yield/done 出口对（ret.yielded / ret.done）：lowered body 里唯一的两条 native `ret`，分别在 done / yield 标签之后 | `EmittedBody.check` |
| ZContext | 源语声明钩子（root 里声明）：`Result`/`ResumeArg` 类型 + 运行时载荷字段 + 可选 `init`/`on_finish` 钩子；结构体本体内联进 `Task.ctx`，按名发现的完整名单与签名见 `z-spec.md` §1.3.1 | `Sema.getZContract` |
| 任务头按名寻址 | pass 不信任声明位置：按**字段名**解析 `entry`/`alloc_align`/`alloc_size`/`state`/`canceling`，与 `TaskAbi.Layout.*` 常量比对，校验类型形状，并证明 state 变体序；不符即**响亮拒降** | `TaskAbi.Head.resolve` |
| 任务头（task head） | 一次分配里**位于帧之前的那一段**（TCB + 内联 `ctx`）；不承诺“纯控制块”——含用户载荷故不等同于行业 TCB；亦不用 `header`（生态义偏“描述性元数据”） | `lib/std/co.zig` `Task` |

## 帧 / 值流

| 词 | 定义 | 锚点 |
|---|---|---|
| frame | lowered zfn 帧（尾随 task head 的匿名 tuple）：字段扁平排列为 pc、params、locals、child；root frame 尾随 head，child frame 内联在 caller 的 `child` 槽。`params` 只装 `frame` 档用户参数（`stack` 走 `params` 指针指向的首驱 tuple，`none` 无路径），`locals`／`child` 是另两个组。`params`／`locals`／`child` 只是 `FrameLayout` 的逻辑分组窗口（`start_of`／`GroupWindow`），不形成嵌套结构；组序 = `FrameLayout` 的 rank | `FrameLayout` / `zfn_frame_types` |
| slot | 帧/栈/task 的 `.done`/`.resuming` 载荷中的存储单元（字段或编号）；AIR 操作数字段、实参列表元素、输出参数不叫 slot | `FrameLayout.appendSlot` / `*_slot` |
| locals（帧内局部组） | 帧里需要跨挂起保持身份的局部存储：用户 `var`（promotion 进来的 alloc）、编译器生成的局部（调用结果、spill 的块参数值、`@yield` resume 值），以及被 spill 的寄存器值；loop-switch 的 head 与 stack 参数 merge 都是合成块参数 `z_label(T)`，不进帧也不占 entry-zone 槽。“局部”指**存储角色**（栈帧局部区的帧内对应物，编译器临时量与源码 `var` 同等对待），不是“只装用户变量”——同构于 `params`（只装需槽的参数）。每个槽由唯一一个判决产出，该判决就是 `FrameSlotSource`（`alloc`／`call_result`／`resume_value`／`block_param`／`ret_slot`／`register_value`），所以组内字段数 = 六个来源计数之和。与 `alloc_stack`（保住栈籍的那些）是 promotion 的两个结局 | `appendLocalSlot` / `FrameSlotSource` / `locals` |
| prologue | 帧头派生：frame_ptr（bitcast 后的帧指针）/pc_ptr/base/result，以及按 reader 插入的 param field_ptr/load | zfn 体装配头 |
| spill（溢出） | 一个寄存器值因定义与某个读之间隔着挂起而经帧槽传递（帧的 `locals` 组里 `FrameSlotSource.register_value` 那些槽；一写多读、不可寻址）；local 进帧不叫 spill（见 promotion 行）。词源是协程 lowering 的 spill：跨挂起把寄存器值落到协程帧。判据在 `SpillAnalysis.analyze`，**放置**在 `Storage.init`，帧里不另设组；槽的**读回**不在 `Storage`：load 按 reader 的执行位置分组（同段 reader 共享一条、通过 drive-root 与同段证明的结构环组用环容器 preheader），规则在 docs/maintenance.md §1.2.9，计数是 `register-value-load:` 事件 | `SpillAnalysis.analyze` / `SpillRecord` / `FrameSlotSource.register_value` / `SlotLoads.groupReaders` / `register-value-load:` |
| `PointerFlow`（指针派生闭包） | 一个指针根能否留在当前 segment 的全部判据：`State`（值携带地址的形状）／`UseRole`（一次 use 做什么，tagged union 而非一组 bool）／`Flow`（派生闭包走查与 `FlowInput`）／`Placement`（答案）／`PromotionReason`（理由闭集）／`RootKind`（`.alloc` 与合并的 `.ret_ptr` 结果位置根）。`.alloc` 根的建立锚点由 `allocEstablishmentAnchor` 判定（初始化 store 支配其余 use 时为该 store，否则 `.alloc` 自身）；`Storage.promoteAllocs` 消费 `.alloc` 根并把事件与锚点记入 `Storage.alloc_anchor`；`SessionTables.retLocationDecision` 消费 `.ret_ptr` 根。收拢的理由是两种根共用同一份投影、观察、增量与逃逸定义 | `PointerFlow.State` / `PointerFlow.UseRole` / `PointerFlow.Flow` / `Storage.allocAnchor` |
| 一次 use 的判决 | `PointerFlow.UseRole`：`access`／`borrow`／`observe`／`carrier_field`／`silent`／`escape`／`derive(state, target)`。纯函数 `PointerFlow.useRole(tag)` 返回 `?UseRole`，`null` 表示判决取决于被跟踪值的 `State`、交给 `Flow.classify` 的逐 tag 表。**call 族的判决属于 site 而不是 tag**：表里一律 `escape`，`@spawn` 首驱由 `Flow.classify` 查 `EmissionOrder.SpawnFirstCalls` 先判成 `borrow`。`Flow.noteCrossesSuspend` 对 `.alloc` 根问建立锚点（`.alloc` 或支配其余 use 的初始化 store）到 use 的跨挂起，对 `.ret_ptr` 根问 use 是否还能到达挂起；`.ret_load` 在 `.ret_ptr` 根上是终态标记，不算访问 | `PointerFlow.useRole` / `PointerFlow.Flow.classify` |
| promotion（提升 / 帧内提升） | `alloc` 局部因跨挂起存储访问、跨 segment 派生观察或地址逃逸而把存储放进帧：`Storage.promoteAllocs` 调用 `PointerFlow.analyze` 并返回 `.frame(reason)` 的那些，占 `locals` 组的槽；与存储同一个 segment 的派生访问可以留栈。与值级 spill 分工（值走 spill，局部走 promotion）。词源是 LLVM `coro.outside.frame`（“promoted to the coroutine frame”）与 GCC coroutines.cc；退役的 demote 不用于这个方向（LLVM 的 DemoteRegToStack 是 register→stack） | `Storage.promoteAllocs` / `PointerFlow.PromotionReason` / `alloc-promotion:` / `appendLocalSlot` |
| 存储建立锚点（establishment anchor） | `.alloc` 根的 segment 问句所用的定义侧：默认是 `.alloc` 自身；最早非 silent use 是直接写该 alloc 的初始化 store 且该 store 支配其余非 silent use 时改为该 store。`Storage.allocAnchor` 供放置复验与帧展开证明共用；这类栈局部的 AIR `.alloc` 定义由 `Storage.allocEmission` 指向 prologue entry zone，支配所有 debug record | `PointerFlow.allocEstablishmentAnchor` / `Storage.allocAnchor` / `Storage.allocEmission` |
| suspend_ordinal | 挂起点在挂起点表里的零基序号。第 k 个挂起点的 continuation label 的逻辑地址 = k+1，entry label 的逻辑地址 = 0，pc 存的就是这个地址。表名按后缀速查（见 conventions.md §8.3）带查询词后缀：`suspend_ordinal_of` 读作“指令 → 序号” | `LabelTables.suspend_ordinal_of` / `LabelTables.suspend_points` |
| entry | 首入口：pc=0（entry label 的逻辑地址）经 dispatch 直达的第一个恢复点 | `emitEntryDispatch` |
| resume 1..N | 挂起点恢复点；**resume block** = resume block head（续点 label）＋ 把跨挂起态还原为帧内可读态，随后是调用点自己的 call 或 yield 的继续 | `emitBody` |
| resume block（续点块） | 恢复点的前半段（**代码段视角**）：resume block head（续点 label）+ 把跨挂起态还原为帧内可读态（child frame 指针/值重派生；yield 的 resume 值由 resume value save 从 `.resuming` payload 装入帧槽）。与 **materialize（物化）** 是**同一张 `resume_value_frame` 表的两个视角**——**materialize（物化）** 是**规划视角**（哪些值需要进槽），**resume block** 是**发射视角**（那段代码长什么样）；两术语并存，不合并 | `emitChildCall` / `emitYieldResumeSave` |
| dispatch（派发） | `switch_dispatch` 是 loop switch 的 AIR tag，不叫 dispatch；`emitSwitchDispatch` 发射的是它，不是 entry 的 pc 派发。entry 的 [pc load, `z_switch_br`] 动态分派：pc 是 **entry/continuation label 的逻辑地址**（见下条），case 值 = 0..N（0 = 入口，1..N = N 个挂起点的续点）、case/else 直接命名恢复点的 `z_label`；**不取 blockaddress、不含 indirectbr**（这两样正是 LLVM 的 never-inline 理由 ✓ 故派发形状直接决定 lowered zfn 能不能被内联）；LLVM 自己可能把稠密 switch 降成 rodata 跳表 ✓ 不影响可内联性 ✓ 函数内除 entry 与用户 `switch`（`z_switch_br`）外**全静态** `z_br`/`z_cond_br` | `FrameLayout.emitEntryDispatch` / `appendZSwitchBr` |
| pc | 程序计数器：帧首槽存放 **entry label 与各 continuation label 的逻辑地址** —— 地址空间是稠密标签编号，0 = entry label ✓ k+1 = 第 k 个挂起点（`suspend_points` 顺序）的续点 label。挂起点把地址写成**常量**（一条 store ✓）；entry 用 **`z_switch_br`** 把地址解码到对应 `z_label`（LLVM 层是稠密 `switch`，case 直接命名 label）。宽度由 `LabelTables.pc_ty` 按最大地址（挂起点数）自适应取 `u8`/`u16`/`u32`。`zcall` 只在 yielded 边的 site-local 块写，done 路不写 | `FrameLayout.pc` / `LabelTables.pc_ty` / `suspend_ordinal` / `resumePcRef` / `appendZSwitchBr` / `flushYieldEdges` |
| dispatch 表 | 派发 switch 的目标 label 表 = [入口 label 0, 第 1..N 个挂起点的续点 label]；`done`/`yield` 是出口 tail 的静态标签，不进派发 case | `Session.emit` / `LabelTables.continuation_label_of` |
| loop-switch head block parameter（loop-switch 头块参数） | 非零宽 `loop_switch_br` 的 dispatch key 由 head `z_label(T)` 定义的块参数承载：初入边与每个 `switch_dispatch` 回边都以 `z_br(head, value)` 给出分支实参，head 的块参数值直接作为 `z_switch_br` 的操作数，无专用存储槽；零宽/折叠 switch 不建参数。该标签由 `BlockParams` 物化并计入 `block-param-placement` 的 `direct` 分母，没有独立 placement 事件 | `BlockParams` / `Emitter.emitSwitch` / `Emitter.emitSwitchDispatch` / `block-param-placement` |
| setup 段 | 每个调用点首次进入段 | `emitChildCall` |
| materialize（物化） | 跨挂起值出处物化（materialize）；值 → 帧槽 → **resume 点 load**（从帧槽读回；与 resume block 的“装入帧槽”反向）的映射 | `SessionTables.resume_value_frame` |
| origin mark（发射位置标记） | emitter 在每条 lowering 起点写一个 mark，`OriginMarks.resolve` 把它变成按发射位置索引的归属表；`EmittedBody.assertGraphEdges` 用它把发射体的图边归到 AIR 指令，没有来源的位置是 `no_origin`。它不是挂起点标记，也不回答值放在哪 | `OriginMarks.Table.at` / `EmittedBody.assertGraphEdges` / `OriginMarks.no_origin` |

## 形状词汇

| 词 | 定义 | 锚点 |
|---|---|---|
| plain-arm | 双臂形状、无主干挂起点（`suspend_points` 空）：每臂独立尾 | 装配 gate 注释 |
| sink shape | 双臂汇入单一收尾恢复点（post 只执行一次 → done 出口）；现由扁平平铺 + 汇入标号表达，无独立标号 | `plan.label_tables.join_label_of` |
| join shape | 双臂 + 尾部恢复点（双臂汇入尾 tail；汇入点处 spill stores 一次） | `plan.label_tables.join_label_of` |
| straight（直线） | 无臂、无 cond 的平直线形状（扁平计划天然覆盖，无独立识别器） | `BodyTree` / `LabelTables.build` |
| flat | 主干挂起点平铺（外层右嵌套重排） | flat 装配注释 |

## 出口与汇入点

| 词 | 定义 | 锚点 |
|---|---|---|
| yield | 一次 drive 的挂起出口：lowered zfn 返回 `DriveStatus.yielded`（驱动侧看到挂起） | `Emitter.yield_label` |
| done | 一次 drive 的完成出口：lowered zfn 返回 `DriveStatus.done` | `Emitter.done_label` |
| join | 双臂 → 尾部恢复点汇入点（join shape；pc 永不取） | `plan.label_tables.join_label_of` |
| sink | 双臂完成汇入点（sink shape 单一恢复点；pc 永不取） | `plan.label_tables.join_label_of` |
| 条件臂 / 臂恢复点 | loop/switch 体内的恢复点 | `emitBody` |
| cont | 继续点（cond 展开的 continuation 游标；switch 臂尾跳回点 / 段流展开指针） | `plan.label_tables.continuation_label_of` |

## 机制 / 纪律

| 词 | 定义 | 锚点 |
|---|---|---|
| gate（门） | 形状校验（`if (!cond) return false`）；结构门由 `./work/gates.sh` 声明，数量以 `--list` 为准 | 全文件 |
| 首个失败 | 多个嵌套步骤拒绝时只保留第一个 `Failure`；终端检查一次，unlowered z 指令只是无首因时的 fallback | `FailureSink` / `fail` |
| Failure / FailureSink.first | 失败只分 `shape`（用户能改）与 `internal`（编译器自己的产出没过检查）；`internal` 含 `check` 与普通函数的 `unlowered_z_inst`；阶段与 debug origin 是 payload。`FailureSink.first` 是 body 边界唯一的 `?Failure` 槽，`fail` 只在槽空时写入（sticky），边界用 `absorb` 收下 `error.ZLoweringFail` 并报告这一个 | `Failure` / `FailureSink` / `fail` / `absorb` |
| 拒绝通道 | 步骤返回 `error.ZLoweringFail`，原因由 `FailureSink.fail` 记进 body 边界的 `first` 槽；`.failure` 值返回与 `FailureOr(T)` 均已退役，真正 absence 仍用 `?T`；`OutOfMemory`/`AnalysisFail` 原样传播，边界断言“返回了 tag 必有原因” | `Error` / `FailureSink` / `absorb` |
| assert* / check* / require* | `assert*` = 高层具名必真断言，失败经 `abortCompilation`（`assertBodyShape`、`assertMatches`）；原语是 `alwaysAssert`（always-on 语句位置，签名 `(ok, why, args)`，`args` 与 `abortCompilation` 同形）、`requirePresent`（always-on 值位置：查表想必命中的 optional 解包，是 `.?` 的**唯一**替代）；`check*` = 判定，自身拥有失败时经 `fail` 返回 `error.ZLoweringFail`，否则由调用方把 bool/原因转成 `Failure` 或回滚 | `alwaysAssert` 的 doc / `requirePresent` 的 doc |
| arity | 参数个数/元数；只作为代码规则名保留（`checkZCallArity`），注释、测试文件名与用户报文用 `argument count` | `checkZCallArity` |
| 快照回滚 | 非成功即 restore + 流水线丢弃已发布事实（frame 类型与参数事实，孤儿不外泄） | `AirSnapshot` / `dropPublication` |
| live-fetch | 读时现取纪律：appends 会重分配 extra，借用切片不跨 append；owned copy / 现取 | `tagOf` / `InstView.dataAs` / helpers 区 |
| deliveness | 含 z tag 的 body 全量发射（不跑 `Air.Liveness`）+ LLVM DCE 兜底；无 z tag 的 body 走上游 liveness | `Air.hasZTag`（codegen 的 wantsLiveness 决策） |
| InstLoc / splice | 定位 AIR 指令所在 body 并原位改写（写回整 body；也定位普通 alloc/call） | `locateBody` / `spliceAtLoc` |
| WritableWalker | def→use 引用遍历器（spill 边收集 / 纯读检查） | `WritableWalker` |
| hidden args | 调用实参表末尾的隐藏实参区：`(task, frame, result, params)`（`z_hidden_param_count`） | `AirWriter.appendCall` |
| shape zoo（形状动物园） | 形状识别器 + 逐形状豁免的累积形态 ⇒ **统一扁平发射器已消解** ✓ | `BodyTree`；旧形状识别器与逐形状豁免随统一发射器删除 |

## 历史代号处理规则

活文档、代码与新写内容一律用本表的实名；`conventions.md` §8 禁止新造代号，也不维护解码表。
遇到旧代号说明该档还没跟上当前树，按现行实名改掉；过程查 git log。
章节号是导航，不算代号；用例文件名、脚本名、函数名与分支名里的描述性单词也是实名。
`UserRet` 是返回类型的唯一拼法；`z-spec.md` §2.1 的 `S`／`R` 是那段数据流证明的局部记号，
只在定义处出现，不用于返回类型。
