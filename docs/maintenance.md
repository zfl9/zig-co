# z-dialect fork 维护事项

> **地位**：本 fork 值得长期保留的维护事项。每条回答“改这里时必须同时改什么、查什么”，
> 不记录过程、读数与待办——那些归 git、`perf-baseline.md` 与 `open-issues.md`。
> 语义权威是 `z-spec.md`，“不做”的方向与重开判据在 `closed-issues.md`，纪律与命名在
> `conventions.md`。源码注释必须自足，不能把规则指向本档（`check-source-doc-refs.py` 守）。
>
> **收录判据**：跨轮仍需遵守，且只靠源码注释不足以让维护者找全的变更面。每条按
> “触发条件 → 必须同步的表／注释／门／测试 → 验证方式”组织；一次性的修复、已关闭的判词、
> 读数、旧水线与待办不进来。
>
> **当前条目**：§1 lowering pass 扩展契约。其它维护面按同一格式追加同级章节。上游拉取见
> `port-checklist.md`，相对上游的差异见 `fork-divergence.md`；本档不复制它们。

## 1. lowering pass 扩展契约

> 本契约回答“新增或修改 lowering 时必须同步哪些表、注释、门和测试”，不改语言语义，
> 也不复制判词。

### 1.0 源码布局

`src/z_lowering.zig` 是唯一门面，只重导 `lowerFnBody`；实现全部位于 `src/z_lowering/`。
门面加内部目录算一个 pass：源码读取门通过 `lowering_sources` 把两者合并索引，
`import-boundaries` 禁止外部直接 import 内部文件。

内部文件按职责落位：`FailureChannel.zig`（失败通道、日志与断言基础层）、`AirView.zig`（raw AIR/extra 视图：私有 `airOf` 构造、公开 tag/类型/值/`mustLower`/extra record/string 薄包装、header/bounds、body 读取）、`InstView.zig`（顶层 Index/Ref u32 词布局 pin；typed AIR 视图：`Data`/`Payload`（Data + fixed extra + trailing Ref/mask + body index + switch case 窗口；消费入口 `payloadAs`，`Payload` 的 variant 名与 `InstSchema.PayloadForm` 同枚举）、typed windows（`Window.get` 的借用切片与文件根 `windowAt`）、switch 校验、`childBodies`（含 `z_call` cleanup slot）软解码、`switchFold`、`fieldPtrOf` 与用于漏参考审计的 `PayloadLocation`/`forEachExtraOperandRef`）、`InstSchema.zig`（tag → Data/Payload 形式的唯一表；`InstView` 消费）、`AirWriter.zig`（AIR 原地写与 body 追加的唯一归口）、`InstWriter.zig`（先读旧载荷再重写：`setTag`/`setData`、inline body、cond/switch arm、`z_call` cleanup；`InstLoc` 的写回委托它）、`TypeFacts.zig`（共享类型事实与类型派生值）、
`Operands.zig`（操作数与载荷窗口走查）、`BodyTree.zig`（body 树与 body 读取）、
`InstTable.zig`（dense 指令索引表）、`UsersIndex.zig`（def→users 反向边与游标）、
`TagSets.zig`（tag 分类）、`LabelTables.zig`（标签与续点）、`BlockParams.zig`（统一块参数表：源容器 join、loop-switch head 与 stack 参数 merge 的物化、`owner→label` 映射、label id 分配与刷新）、`LoweredTry.zig`（try 替身的类型、表与生产者）、`FrameSignature.zig`（spawn 展开后的重建证明）、`SpillRecord.zig`（spill 数据记录，不含分析）、
`SpillAnalysis.zig`（spill 集合判据与 `DefSource` 分类，不含放置）、`EmissionOrder.zig`、`SuspensionGraph.zig`、
`ParamFact.zig`（每参数传递事实：三档 `PassingMode` 与 `StackParams` tuple 类型）、
`FrameLayout.zig`（帧槽列、组边界、`frame_ty`、`finish` 与序言发射原语）、`Storage.zig`（借用各值族 owner 的只读存储查询视图；`Storage.build` 直接编排布局脚本，消费各 owner 的显式 frame 请求并写槽表，不拥有数据集合）、`SlotLoads.zig`、`CallSite.zig`、`CallSites.zig`（call-site 解码与策略：`call_site_of`/`stack_param_merge_sites`/`call_result_zero_width`/`call_result_delegated`/`call_result_requests`/`call_result_stack_sites`/`call_result_frame_requests`/`call_result_stack_summary`/`call_result_frame_slots`/`cancel_guard_elided`，跨 `Plan.rebuild` 存活）、`ValueRequests.zig`（body 派生的 `alloc_insts`/`ret_ptr_insts`/`resume_value_requests`/`resume_value_zero_width`，以及 ret-location/alloc/resume 的判决、显式 frame 请求与槽表 `alloc_stack`/`alloc_anchor`/`alloc_frame_requests`/`alloc_frame_slots`/`resume_value_direct`/`resume_value_frame_requests`/`resume_value_frame_slots`/`ret_location`/`ret_frame_slot`）、`SpawnAllocs.zig`（spawn 展开追加的 per-site `StackParams` 栈 alloc 集合）、`Plan.zig`（规划层 owner：`label_tables/body_tree/block_params/emission_order/spill_record/graph/lowered_try_of/missed_refs`）、`FlatBody.zig`（发射态：writer/emitted_body/marks/splices/frame access，以及 `alloc_forwarded_loads`/`resume_value_save_readers`/`debug_dropped`/`ret_frame_slot_ptr`/`zcall_stack_params_alloc`/`call_result_stack_alloc`/`call_result_stack`）、
`PointerFlow.zig`、`PlacementAudit.zig`、`SpliceTables.zig`、`BodyPrologue.zig`、`Emitter.zig`、
`OriginMarks.zig`（发射位置的归属标记）、`EmittedBody.zig`、`AirChecks.zig`、`TaskAbi.zig`（task ABI 与尺寸测量）、`ZFnAbi.zig`（zfn ABI 常量与基类型派生）、`Session.zig`（per-zfn lowering 事务根与阶段驱动：snapshot、发布、回滚与 `plan/call_sites/value_requests/spawn_allocs/param_fact/frame_layout/storage/flat_body`）、`Pass.zig`、`Diagnostics.zig`、
`TaskDrive.zig`、`TaskSpawn.zig`、`InstLoc.zig`（构建计划与发射）。
新增实现文件沿用 `docs/conventions.md` §7 的命名规则，并让门面可达。以 struct 为主角的文件把文件根当作该类型：
顶层写 `const Foo = @This();`（不写 `pub`），字段与 decl 直接写在文件根，`InstView.zig`／`Storage.zig` 即此形状。
以纯过程集合为主角的文件不套 `pub const ... = struct`：文件根就是 namespace，import 方用文件 stem 作模块名，
再写 `Module.member`，`FailureChannel.zig`／`AirView.zig`／`Operands.zig`／`Pass.zig` 都是这个形状。判据是文件的主角，
不是一份文件清单；新增文件还要在门面 `test` 块里加一行 `@import`，否则它的 inline test 不进 `test-unit`
（`test-registration` 门守这条），而源码读取门按目录自动发现整个集合，不需要另行登记。

依赖方向是契约：`SlotLoads.zig` 依赖 `EmissionOrder.zig`／`SuspensionGraph.zig`／`SpliceTables.zig` 与发射态 `FlatBody.zig`（entry load 追加），由 `BodyPrologue.zig` 调用；`CallSites.zig` 依赖 `Plan.zig`／`CallSite.zig`／`EmissionOrder.zig`，`ValueRequests.zig` 依赖 `Plan.zig`／`BodyTree.zig`，两者由 `Session` 拥有并传入 `Storage`／`BodyPrologue`／`Emitter`，`PlacementAudit` 经显式 `ReportInput` 从各 owner／`FrameLayout` 取得独立对账来源；`FailureChannel.zig` 是叶（只依赖上游），`InstSchema.zig` 是叶（`Air.zig` + `TagSets.zig`），`AirView.zig` 只依赖 `FailureChannel.zig` 及上游，`InstView.zig` 依赖 `AirView.zig`、`InstSchema.zig`、`TypeFacts.zig` 与 `FailureChannel.zig`；`TagSets.zig`、
`SpillRecord.zig`、`InstTable.zig`、`UsersIndex.zig`、`SpliceTables.zig` 也是叶（后三者只向 `FailureChannel.zig` 取断言原语），它们不依赖任何 body／plan 模块。
`Operands.zig` 只向 `AirView.zig`／`InstView.zig`／`InstSchema.zig`／`InstTable.zig`／`TagSets.zig`／`FailureChannel.zig` 取依赖，
`BodyTree.zig` 只向 `AirView.zig`／`InstView.zig`／`FailureChannel.zig`／`InstTable.zig` 取依赖；`EmissionOrder.zig` 拥有 `users` 索引的**实例**并负责建表，
并提供 `readersOf`（经 `InstView.isEmittedRead` 过滤掉 debug record 与容器 `br` 的统一 reader 查询）；
因此它向 `Operands.zig` 取依赖来填表，类型则直接来自 `UsersIndex.zig`；`SpillAnalysis.zig` 只向 `AirView.zig`／
`EmissionOrder.zig`／`FailureChannel.zig`／`SuspensionGraph.zig`／`TagSets.zig`／`SpillRecord.zig`／`UsersIndex.zig` 取依赖。
`InstTable.zig` 的实例由拥有发射序的上层建表（`EmissionOrder.zig` 的三张表、`BodyTree.zig` 的 `body_of`），
读侧是 `SuspensionGraph.zig`（`pos_of` 的节点位置）、`EmittedBody.zig`（提交门的定义可见性）、`Operands.zig`
（`DefinitionVisibility`）与 `SlotLoads.zig`；读侧只查不建表，所以不因这一步获得 body／plan 层的任何依赖。
新增模块不得让 `FailureChannel.zig` 反向 import pass 模块，也不得把 body／操作数读取塞回更低的层。
`ZFnAbi.zig` 是叶（只向 `TypeFacts.zig` 与上游类型取值），`TaskAbi.zig` 依赖 `ZFnAbi.zig`（`entry` 字段签名校验与隐藏参数类型共用 `ZFnAbi` 的定义）：`EmittedBody.zig` 只取 `TaskAbi`，`CallSite.zig`／`ParamFact.zig` 只取 `ZFnAbi`；`Session.zig`／`BodyPrologue.zig`／`Emitter.zig`／`TaskDrive.zig`／`TaskSpawn.zig` 两者都取。

读/写 × raw/typed 的四模块目标边界（`AirView`/`AirWriter`/`InstView`/`InstWriter` 的职责、API
归属、使用时机与依赖方向）见 `docs/discussions/2026-12-03-air-inst-view-schema.md` §3.6。`InstWriter.zig`
依赖 `InstView`（旧载荷解码）、`AirWriter`（预留/追加/原地写）、`InstSchema`（Data 成员校验）与
`FailureChannel`；`AirWriter` 仍不 import `InstView`/`InstSchema`，`AirView` 不 import 其余三个。
`SpliceTables.zig` 是叶模块（`std`／`Air.zig`，断言原语取 `FailureChannel.zig`）：两张表的写侧（`LoadsBefore.add` 追加、`StoreByDef.set` 拒绝同一 def 的第二个 store）、查询（`get`）与释放（`deinit` 连同内层 list）归类型所有；`FlatBody` 持有，prologue 写入，emitter 逐条铺下，`Emitter.assertSplicesLaid` 用登记总数对账已铺下的条数。
`PointerFlow.zig` 拥有共享指针派生闭包（`State`／`UseRole`／`Flow`／`Placement`／`PromotionReason`），同时服务 `.alloc` 根与合并的 `.ret_ptr` 结果位置根；`.alloc` 根的建立锚点也在这里判定（`allocEstablishmentAnchor`：最早非 silent use 是支配其余 use 的直接初始化 store 时以该 store 为锚点，否则保持 `.alloc` 自身），并随 `Result.anchor` 返回。`ValueRequests.classifyAllocs` 消费 `.alloc` 根、把该锚点记入 `alloc_anchor` 并把 alloc 事件与提升理由集中记录在同一相位；`ValueRequests.RetLocation.decide`（由 `decideRetLocation` 调用）消费 `.ret_ptr` 根并记录 `ret_location`，`Storage.build` 的 ret-slot 步骤在 `retFrameSlotRequest` 存在时预留 `ret_frame_slot`；`ValueRequests.classifyResumeValues` 用 `SuspensionGraph.zInstResultStaysInSegment` 标记 `resume_value_direct` 并把其余值记入 `resume_value_frame_requests`，布局阶段再为这些请求分配 `resume_value_frame_slots` 槽。`Storage` 视图统一提供存储查询：`allocAnchor`/`allocEmission`/`isOutsideFrame`/`isAllocOnStack`/槽号与 spill 查询；`allocEmission` 决定 `.alloc` 的 AIR 定义落在 prologue（entry-zone 提升）还是原 body 成员位置，hoisted alloc 的定义支配全部 debug record（含初始化 store 之前的记录）。`CallSites.zig` 拥有 call-result 策略表（`call_result_delegated`／`call_result_requests`／`call_result_stack_sites`／`call_result_frame_requests`／`call_result_stack_summary`／`call_result_frame_slots`）与取消尾判据；结果同段判据 `SuspensionGraph.zInstResultStaysInSegment` 由 `CallSites.collectCallResults` 与 `ValueRequests.classifyResumeValues` 共用，reader 集合统一取 `EmissionOrder.readersOf`。`Session.runPipeline` 在 `ParamFact.init` 后的 settle 相位依次调用 `value_requests.settle`（内部先 ret-location 再 alloc/resume）与 `call_sites.settle`（内部先 call-result 策略再 cancel tail），随后 `Storage.build` 只做帧槽分配并由 `Storage` 视图对外查询；`ValueRequests` 拥有 ret-location/alloc/resume 判决与槽表，`CallSites` 拥有 `call_result_frame_slots`，`SpillRecord` 拥有 `slot_of`，`FrameLayout` 拥有帧槽列与 `frame_ty`，`SpawnAllocs` 拥有 spawn 展开追加的 per-site `StackParams` alloc 集合，prologue 填写的 ret slot 指针与共享 entry-zone 存储材料（`zcall_stack_params_alloc`／`call_result_stack`）分别在 `FlatBody.ret_frame_slot_ptr` 与 `FlatBody` 的对应字段；`BodyPrologue.emitEntryStorage` 消费 `CallSites` 的 `StackParamsSummary`／`CallResultStackSummary` 并发射共享 entry-zone 材料、在 `FlatBody` 记录实际 alloca handle；`PlacementAudit.report` 在序言之后读取这些实际发射的 handle 与 AIR 形状对账。`SpillAnalysis.zig` 只判定跨挂起寄存器值并记录 `SpillRecord.defs`（每项带 `DefSource` 的 `Def`），布局与序言都消费记录的 `DefSource`，不重新按 AIR tag 分类；不做任何 place 重定位或重发：跨挂起的 thread id、TLS 指针、`runtime_nav_ptr` 派生链与普通值一样进帧槽（用户裁定，2026-12-18；`z-spec.md` §6.9）。`FrameSignature.zig` 只向 `Storage` 视图取 off-frame 集合（`Storage.isOutsideFrame` 已合并 call-result stack 与 spawn alloc），向 `TaskSpawn` 只问 `isExpansionInst`，并要求调用方传入捕获前的 `ret_ptr_insts` 切片与解析后的 `result_ty`。`AirSnapshot` 随事务留在 `Session`，`AirChecks` 做提交前自检与普通函数出口的 inserted z tag/body 成员边界检查。取消守卫的尾形判定随 `collectCallTails` 留在 `CallSites`：`CallTailShape`、`callContinuationIsPureReturn` 与 cleanup body 的运行期指令扫描只读已落定的委托表、零宽表、ret-location 决定和 body 序列；无运行期指令的统一分类来自 `TagSets.laysNoRuntimeInstruction`。`BlockParams.zig` 依赖 `BodyTree`／`LabelTables`／`Operands`／`AirWriter`／`InstWriter`，由 `Plan.prepareEmission` 开头调用 `materialize`，在 `LoweredTry.lower` 后为源容器 join、runtime-bit loop-switch head 与 stack 参数 merge 物化 `z_label(T)` 并重指容器值读者；`Plan` 持有其生命周期，`EmissionOrder` 把源容器 join label 记为 child body 后的 parent 成员，`Emitter` 用映射找目标与 fallthrough 类型并铺下所有物化 label，`EmittedBody` 校验每个物化 label 的 id/指令身份与入边。`BlockParams` 统一分配合成 label id 并从 rebuilt plan 刷新全部 id；`SpillAnalysis` 只在体含挂起点时统计，以表内全部有运行期位条目作为 `block-param-placement` 分母并与 `register-value-placement` 同步；无挂起点体两者都早退为零，只有发射序中的源容器 label 会进入跨挂起 spill。

### 1.1 总则：新形状必须同时被三处看见

pass 的每个新 AIR tag、挂起点或容器，都要回答三个问题。少答一个就会留下静默缺口：

1. **走查看见了吗？** `EmissionOrder` 的成员链（`first_of` / `next_in_body` / `body_of_node`）与
   `order` 记录发射序；没被记录的指令没有节点，`classifyCrossing` 只能回答 `.unknown`。
2. **图看见了吗？** `SuspensionGraph.build` 的边规则决定哪些挂起点能截断一个 segment。漏一条边，
   前向/反向 sweep 都会少走一条路径，错误方向是“看起来同 segment，实际跨挂起”。
3. **放置分类看见了吗？** `PointerFlow.Flow.classify` 给一个地址 use 一个 `PointerFlow.UseRole`：
   access、borrow、observe、carrier_field、silent、derive 或 escape。`else => escape` 只保证“看见了但读不懂”的 use 安全；如果 `UsersIndex`、
   专用扫描或图根本没看见这个 use，fallback 不会触发，结果是真实的漏提。

三处的查表 miss 都是内部不变量（`abortCompilation`／`alwaysAssert`），没有“缺了就往安全方向倒”
的默认答案：缺一条边或漏一个节点会把真实的跨挂起读答成同 segment，而静默跳过只把这个错误留在
后面。安全方向只留给“真存在两种合法结局”的判断（如 `classify` 的 `else => escape`、
`bodyContainerContinuation` 之外的 `.unknown`）。

`EmissionOrder` 与 emitter 的下降面必须一致：`EmissionOrder` 多走一个 tag 会造出 emitter 不发的节点，
少走一个 tag 会让 emitter 发出的指令没有节点。`check-body-container-lockstep.py`、`check-walk-lockstep.py`
与 `check-air-data-lockstep.py` 分别从容器枚举、schema 的 form 表与上游 liveness、AIR 载荷行与
上游文档三个方向守这条一致性。
运行期还有第四道：`EmittedBody.assertGraphEdges` 在提交门前把派生边集与发射体实际做的转移按 run 对拍
（每个 position 的归属来自 emitter 的 origin mark），不一致即 `abortCompilation`。静态门回答“臂与 tag 集合
是否一致”，这道断言回答“臂连到的后继是否与 emitter 真发出的一致”——两者都缺一不可，因为前者对
“集合不变、目标连错”完全无感。它开在所有构建模式上。

这道断言成立的前提有两条，都不是“门已经保证”而是它自己的判据：

- **图必须建模语义性省略，并与 emitter 共用同一份判定。** 零宽 switch 的 fold 是 case 列表的省略：操作数
  无运行期位、只有一个可能值时，第一条带 item／range 的 case 就是全部执行路径。emitter 只发一条分支；
  图若仍按 case 列表派生每条 prong 与 else 的边，就描述了没有 drive 会走的控制流，而关安全检查时 Sema
  的穷尽 switch 用的是**空 else 体**（`wantSafety()` 为假时 `else_body = &.{}`），`bodyContainerEntry` 把空体
  拼成 fall-through，那条派生边会落到可达的 join 上，“目标不可达即豁免”因此失去落点。判定只有
  `InstView.switchFold` 一处，`Emitter.emitSwitch` 与 `SuspensionGraph` 的 switch 臂同读。
- **cancel edge 与“进入”判断已在图上统一。** `SuspensionGraph` 为 `z_call` 建 `z_call -> cleanup entry`
  的真实 cancel 边，发射出的 cancel guard 分支就是这条边的 witness。清理体首成员若是 emitter 不发
  run 的容器（包住 labeled switch 的 `block`），
  `entryNode` 会沿标签链走进它的子 body；`collectTargets` 同样穿过无 run 的节点，所以边检查看到的是
  同一条转移。剥离调试信息后 `Sema.zirDbgStmt` 一条 `dbg_stmt` 都不发（`-fstrip`，`-OReleaseSmall`
  默认带），原本挡住压缩的 mark 消失，这个形状只在剥离构建里到达断言。

这两类形状都只在矩阵不构建的模式里出现，门 `release-lowering` 是它们的自动面：
用两种模式各编一遍钉住的形状（含 valued loop-switch 的 runtime-bit join 在 safety-off 空 else
臂下的 `unreach` 收尾），见 `work/gates/check-release-lowering.sh`。

### 1.2 按变更面

#### 1.2.1 新增 caller suspend point

挂起点是“这次 drive 在这里切开，resume 从 pc dispatch 重入”的指令，不是普通控制流。

必须同步：

- `TagSets.suspend_point`：挂起点的**唯一**集合。plan 用它决定谁拿续点标签、`EmissionOrder` 用它决定谁进
  自己的挂起点表、图用它给边，三处都不再各自枚举 `z_yield` / `z_call`。新原语先加进这一组
  （`assertSubset(&suspend_point, &non_register)` 会要求它同时被登记为非寄存器值）。
- `LabelTables.build`：把指令记入挂起点表，分配 `continuationLabel` 与 `suspendOrdinal`；
  `LabelTables.audit` 核对表内计数、每个续点标签/序号与 `label_count` 的对账；
  `Plan.build` 另行扫描 `Operands.scanMissedRefs` 写入 `plan.missed_refs`（每次
  build 重扫），`lowered_try_of` 由 `Plan` 自身持有、跨 rebuild 保留；`Plan.checkPlan` 用
  `LabelTables` 的公开查询与 `BodyTree` API 核对跨 owner 关系（挂起点有归属体、yield 有续点、
  分支/落空目标有 join/loop 标签）。
- `EmissionOrder.recordBody`：把 body 的成员按发射序记入 `order`，挂起点同时记入 `suspend_points`；
  续点标签从 `plan.label_tables.continuationLabel(...)` 取。
- `work/gates/check-suspension-graph-arms.py` 从这份源码表读出挂起集合（不再自己写一份字面量），
  所以"图少一条跨挂起边"这件事由集合本身而不是由门的常量决定。
- `SuspensionGraph`：`resume_of`、`suspend_bit`、`suspend_nodes` 与 `classifyCrossing` 的“定义自己那次挂起
  不算”都依赖这两个表；新挂起点必须能被 `availabilityPoint` 找到续点。
- emitter：挂起点必须切在同一个位置，并让 done 路继续走到下一个成员；续点必须成为 dispatch 表的一项。
- 测试：至少一条“读写在挂起之前、回边把它带到挂起之后”的 `live-across-suspend` 形状，以及一条
  “挂起之后才定义、挂起之前读不到”的负例。只有普通直线形状的用例证明不了这份契约。
  图的四条边界另有 `SuspendCrossingFixture` 的单测直接钉住（不可达读、witness 位置、续点上的定义、
  回卷剪枝）；新挂起点若改变其中一条，同一批改动里更新那份夹具。

不要只加 `suspend_points.append`：`continuation_label_of` 缺失时 `checkPlan` 会拒绝整个 body，而不是只丢一个续点。

#### 1.2.2 新增 container 或 control-flow tag

容器拥有子 body 与 join；控制流 tag 决定边。两者都会改变发射序图。

必须同步：

- `TagSets.body_container`、`InstView.childBodies` 的成员链、`emitBody` 的 `emitChild` / `emitSwitch` 臂三处同时登记；
  `check-body-container-lockstep.py` 把“三个枚举必须同集合”做成门。
- `InstLoc.locateNextExpansionRec` / `locateInstRec` 也必须到达同一组 body-hosting tag：
  `TagSets.body_host`（含 `try`/`try_cold`/`try_ptr`/`try_ptr_cold` 的 try error body，写回走
  `InstWriter.replaceTryBody`/`AirWriter.setTryBody`/`setTryPtrBody`；cleanup body 由 `z_call` 站点承载）；
  同一门把这两条 if/else 链与 `singleBodyWindow` 的 switch 一起对表。
- `EmissionOrder`：`recordMember` 的链要跨过子 body，`body_of_node` 记录 stand-in 节点所属的 body，
  `stand_in_body_of` 给按指令查询的同一答案；`recordBody` 必须下降到 emitter 会下降的每一个子体。
- `SuspensionGraph.build`：为 tag 写后继边（body 首位、`join_label_of`、`repeat` 回边、`switch_dispatch`
  回 head 等）。没有边的 tag 会静默终止路径，而不是报错。`check-suspension-graph-arms.py` 从上游
  `Air/Liveness.zig` 的 `analyzeInst` 臂派生控制流集合（container/branch/terminator 三类 helper）：
  未知 helper 直接红，派生 body container 集必须等于 `TagSets.body_container`，图的臂必须恰好是
  （container − lowered try）+ branch + terminator + 两个挂起点，且每个 tag 只能被一条臂回答。
- 新增携带 Ref 操作数的 tag 时再看两张角色表：`PointerFlow.useRole` 与 `Flow.classify`。两表都不
  命中的 tag 落到 `useRole` 的 `else => .escape`：局部进帧，只是多费帧字节。`check-role-coverage.py`
  把“上游 tag 集里两表都不命名”的差额与 `role-coverage-allowlist.txt` 双向对账（走查按 schema form
  解码全部 tag，所以参考集就是上游 tag 集），新 tag 必须被分类或带理由进 allowlist；基线只缩不增。
- `z_label(T)`/`z_br(label, arg)` 的表示：`z_label` 的 `ty_pl.ty` 是块参数类型 `T`（含 void/零宽，
  `Air.typeOfIndex` 返回它），`z_br` 是 `pl_op` 加 `.pl_op_z_br` payload（`operand` 是分支实参，
  类型必须与目标 `T` 精确相等；void 是 `.void_value`）；`z_cond_br`/`z_switch_br` 只指向精确 void
  label。`EmittedBody.checkFlatBranchArgs` 在提交门做目标存在/类型/void 实参检查（形状违规
  `abortCompilation`）；LLVM `FuncGen` 预扫 flat main body 得到 value-carrying label 的入边计数，
  `airZLabel` 在切换 cursor 后、marker 前创建 `WipPhi`，`airZBr` 收集分支实参，`finishZLabelPhis`
  在 `wip.finish` 前延迟回填。新增此类边形状的语料要覆盖前向边、回边、零宽（无 phi）与 by-ref（指针 phi）。
- `check-tag-placement.py` 与 `TagSets.non_register`：emitter 不当作寄存器值的 tag 必须有专属臂或进入
  拒降名单；`TagSets` 里两条 debug 臂的镜像表必须与对应集合相等，否则编译期钉子会被静默拆掉；
  `check-terminator-arms.py` 管 no-return 臂是否补了平坦主 body 的续行检查。12 个 consult 里只有平坦主
  body 能携带的六个（`z_br`/`z_cond_br`/`z_switch_br`/`ret`/`trap`/`unreach`）真正决定继续或停；另六个
  （`cond_br`/`switch_br`/`loop_switch_br`/`loop`/`ret_safe`/`ret_load`）是 source control 或 lowered
  body 不携带的出口，调用是惰性的。判据是 `isFlatMainBody(body)`（其定义内含 `is_zfn` 守卫）：普通函数的主 body 不是
  pass 的平坦布局，`Air.Legalize` 在 pass 之后追加的嵌套 source body 有 `is_zfn` 但不是主 body，二者都
  走上游 return 规则；平坦主 body 自己每个 block 以显式 terminator 结束、terminator 后紧跟下一 block 的
  `z_label`，循环走完后正常 `return`。形状不变量归 `EmittedBody.assertFlatBlockShape`，后端 `airZLabel`
  只作已终止断言，不再隐式补边。
- emitter 的 origin mark：新臂只要 append 一个**转移**（`z_br`/`z_cond_br`/`z_switch_br`）就必须让那个位置
  归属到写出它的 AIR 指令。成员循环、容器入口分支与 `emitTryArm` 的 stand-in 各自开 run；body 标签与
  join 标签是 framing（`markFraming`），因为它们的前驱是“哪条臂跳进来”加 drive 的 dispatch，不是发射在
  它们前面的那条 run。`.block`/`.loop`/`.dbg_inline_block` 的入口显式分支归容器节点（图对容器节点派生
  “进入子体”边）；降低后的 try 容器没有 run，由替身节点承载边。归属错了不会静默：`assertGraphEdges`
  会把那条转移配到错的派生边上而 ICE。
- `Emitter.finish` 是发射入口：`emitBody(0, .done)` 与 `emitExitTail()` 的顺序由它绑定，调用方不再分两步。
  新增发射面 tag/边形状时同步 `tag-placement`/`body-containers` 与语料；`emitBody` fallback 里的重复
  `AirView.tagOf` 是 `check-tag-placement.py` 的文本锚点，不当冗余删。
- 测试：容器形状至少一条值断言 + 一条放置/计数钉；如果新 tag 只改变控制流，还要一条能区分
  “边接上了”与“边漏了”的 `local-*` 或 `live-across-suspend` 用例。

**cleanup 不是 container，但也是 body host。** `BodyKind.cleanup_body` 的 owner 是拥有它的 `z_call`，
成员范围是 `Air.ZCall.cleanup_{off,len}` 里的一对原位词：`Air.setZCallCleanupRange` 是唯一写入原语，
写入点是 Sema 的 `attachZCallCleanup`（首次登记）与 `InstWriter.setZCallCleanup`（展开后重指）。
`InstView.childBodies` 把 `z_call` 与 block/loop/inline 一样当 body host：空范围返回 `none`，坏窗口
返回 `malformed`；`BodyTree` 在正常 walk 中登记它，`InstLoc.singleBodyWindow` 经同一入口读写，
`EmissionOrder` 在站点后递归。`z_call` 不是 `body_container`（没有普通 join），但属于
`TagSets.body_host`；body 走查、locator、emitter 下降读 `body_host`，join/source-control 仍读
`body_container`。新增“从 main body 递归”的扫描器应走 `childBodies`，不要再为 `z_call` 加独立臂。

#### 1.2.3 新增 z 原语或隐藏操作数

pass 看到的 AIR 操作数必须覆盖该原语的全部真实操作数；`UsersIndex` 只走它认识的载荷。

必须同步：

- `UsersIndex` / 操作数走查：新原语的隐藏操作数要么进入 `UsersIndex`，要么有专用扫描并在函数
  注释里写明为什么索引看不见它。前例是 `Air.ZSpawn` 的首驱 `.call`：它**是** body member（`expandSpawn`
  用 `locateBody` 要求 `alloc < first call < z instruction`），所以实参走普通 users 边；
  `EmissionOrder.SpawnFirstCalls` 只负责把该 `.call` 认成首驱，使实参按 borrow 而不是普通调用实参处理。
- 放置消费者优先读索引：`SuspensionGraph.zInstResultStaysInSegment` 与 `ValueRequests.classifyResumeValues` 的读侧用
  `emission_order.readersOf`，容器投递侧用 `EmissionOrder.branches_of`（`EmissionOrder.record` 填）；
  call-result 的投递策略（`collectCallResults`）同样读这个 reader 集。不要在发射序之前按定义扫 body；
  确有需要的消费者必须在函数注释里写明为什么索引看不见它。
- **读取点晚于定义点的隐藏操作数**：两个事实不同——一条指令读某个操作数，与它在**哪一点**读。
  `UsersIndex` 只回答前者，并把读记在指令自己的发射位置上。现行语义只允许值在产生它的指令处定义：
  * 任何跨挂起保存的值——含 thread id、`&tls_var`、`runtime_nav_ptr` 派生链——都是普通的 spill value：
    `SpillAnalysis` 在定义点开 frame slot 存它，恢复后按普通 slot load 读回同一份保存值；lowering
    不做重定位、修补或在后续 drive 上 replay（`z-spec.md` §6.9，用户裁定 2026-12-18）。
  * call-result 的结果位置：`ret_ptr` 的派生/访问/逃逸与 `.alloc` 共用 `PointerFlow` 的指针派生闭包；
    访问可到达挂起或指针逃逸时由 callee 自己在 `frame.locals` 开 `ret_frame_slot` 槽，终态由
    `.ret_load` 复制到隐藏 `result`；否则 uses 直接重定向到 caller 隐藏结果位置。`collectCallResults`
    不再有 callee terminal 特判，`.stack`／`.frame` 只按读者是否跨挂起选择。
  新增任何在续点之后才读取存储的形状时，要么改成在指令自己的发射位置读取（`SlotLoads`），要么把该值
  作为显式状态保存进 frame；不要在 `rewriteStorage` 后重新解码旧 AIR，也不要引入 reader 侧重放。
- `Air.Call` / `Air.ZSpawn` 等载荷布局：与 `check-air-data-lockstep.py`、`check-walk-lockstep.py`
  的窗口/行表同批更新；新引用字段必须能被 walker 读到，否则 `PointerFlow.Flow` 会把它当未知。
  新增 tag 或改变 tag 的 `Data` 成员时同步 `InstSchema.rows`：`air-data` 门对账 `Air.zig`
  文档、`InstSchema` 的 Data 表与 walker 的 form 解码（每个 reflect 臂读的成员必须就是 form 的
  名字），`walk` 门再把 schema 的 form 与上游 liveness 逐 tag 对账，并覆盖固定 extra、
  trailing Ref/mask、简单 body index 与 switch case 窗口的 `PayloadForm` 行同
  walker/`InstView.childBodies`/`InstView.payload` 的关系。Air.zig 没有文档的 tag 若其成员比整个
  payload 窄（`no_op`/`un_op`/`ty`/`repeat`），`InstSchema` 的行尾必须带 `// writer:` 引用：
  这时行是窗口宽度的唯一声明，`air-data` 在缺引用时变红；有文档的行不允许再带引用。
  `walk` 门另有一条空槽例外：上游 liveness 不读成员、writer 又把它写成 `.none` 的 tag
  （`wasm_memory_size` 与三个 work-group builtin）列在 `LIVENESS_SILENT`，门从
  `Sema.zig` 读 writer 证明槽为空；writer 开始填这个槽时门变红。
- 前端到 pass 的链：`AstGen` / `Zir` / `Sema` / `Air` / `Air/print` / `Air/types_resolved` 的新增面
  与 `check-zir-data-lockstep.py`、`check-air-data-lockstep.py` 同步；这是完整新增原语时的上游层清单，
  pass 侧只负责消费。
- `TaskSpawn.isExpansionInst`：这张闭集白名单是 `FrameSignature.assertMatches` 的证明——展开捕捉之后的
  范围里只允许这些 tag。新增展开会 append 的 tag 时先让 frame signature 用例红，再补白名单恢复；
  没有专门门读这张表，红例就是检查。`expandSpawn` 的注释写的是 `Expansion.count` 的契约
  （plan rebuild trigger），不是“AIR 一定增长”的代理量。
- 测试：一条把地址放进新操作数的负例（必须进帧），一条同一操作数不跨挂起的正例（留栈）。
  只有“能编译”的用例证明不了扫描面。

#### 1.2.4 新增 access / observe / carrier_field / derive AIR tag

`PointerFlow.useRole` 的判决表是分类的第一权威；`PointerFlow.Flow.classify` 的逐 tag 表只补
`null`（判决依赖状态的 tag），其 `else` 是 ICE。新增 tag 时先把它放进表里
（`access`／`borrow`／`observe`／`carrier_field`／`silent`／`escape`／`null`），再决定它是否需要
逐 tag 的细节：

必须同步：

- `PointerFlow.useRole`：明确该 tag 的角色。**指针形式与值形式分开**：比如 `is_null_ptr` 读操作数指向的
  tag，是 access；`is_null` 读寄存器里的值，是 observe。把两者混在一张表里是漏提升的
  经典来源（`alloc-placement-reach` 的语料可能被兄弟 payload-pointer 指令掩盖，所以行为钉不一定
  能发现）。
- **观察类的三种拼写要齐全**：`cmp_*` 的严格与 `_optimized` 是**不同的 AIR tag**
  （`Air.Inst.Tag.fromCmpOp` 按 float mode 选，与操作数类型无关），标量与向量也是不同的 tag
  （`cmp_vector`／`cmp_vector_optimized`），四种组合都落在 `observe`。漏一种就会被 `else`
  归为 `escape`：程序仍然正确（fail-closed 进帧），但 `alloc-promotion: func=... inst=... reason=...` 会把一次跨段
  观察错记成逃逸，污染 `frame-bytes.py` 的理由分布。
- **`observe`、`carrier_field` 与 `silent` 三者不要合并**：`observe` 读的是地址**值**（比较、
  指针值形式谓词、`@prefetch`），`carrier_field` 读的是承载地址的聚合里**另一个字段**
  （`slice_len` 的 len、`get_union_tag` 的 tag），两者都不触碰地址命名的存储、但都读到了声明段
  产生的那份值，所以都过跨挂起判据；`silent` 是发射器根本不落指令的记录（`debug_record`
  中的 debug 记录，特别是被丢弃的 `dbg_arg_inline`），没有任何读取点。三条合并成一条“ignore”会让“挂起后 `p == &x`”这类合法程序静默
  留栈或报 `emit-verify-dominance` ICE；把 `carrier_field` 并进 `observe` 则会让规则声称读了
  地址的位，而它读的是长度或 tag。
- `PointerFlow.useRole` 是唯一的判决表：一次 use 只有一个 `PointerFlow.UseRole` 成员，不是一组可以
  互相矛盾的 bool。它返回 `?PointerFlow.UseRole`，`null` 恰好表示"判决取决于被跟踪值的状态"，
  由 `PointerFlow.Flow.classify` 的逐 tag 表回答（状态、目标操作数与状态相关的 escape）。逐 tag
  表对同一个需要状态的 tag 没有答案（缺 arm）会 abort，不是回退成 escape；两张表的 tag 集合由
  `role-coverage` 门直接对账，不能只靠运行期 ICE 发现缺臂。
- **call 族的判决属于 site 而不属于 tag**：普通调用逃逸，`@spawn` 首驱只同步借用（`borrow`）。表里
  四个 `.call*` tag 一律 `.escape`（只有 tag 时唯一安全的答案），`Flow.classify` 在查表**之前**用
  `EmissionOrder.SpawnFirstCalls` 把首驱判成 `.borrow`。`assertAllocPlacements` 因此在最终体上只读
  表就能拒整个 call 族：展开已把所有首驱换成擦除入口调用，留在体里的 call 都是普通调用。这条
  成立性由单测 `the call family is an escape in the table and a borrow only at a spawn's first drive`
  钉住（整族必须是 `.escape`，状态相关的 tag 必须是 `null`）。
- `PointerFlow.State` 的合并：显式 `PointerFlow.joinState`；cell 与任何非 cell 是冲突，冲突记
  `address_escape` 并用 `alloc-state-join` 事件点名。新状态若有“任意字段”语义，必须吸收其它
  状态而不是随机取一个。
- 正反钉：一条同 segment 用例保持栈籍，一条跨挂起用例进帧；`check-alloc-placement-reach.py` 的精确计数
  随改动更新。只加分类、不加正反钉，等于没有证明方向。`observe` 与 `carrier_field` 两侧的形状在
  `alloc-observe-cross-suspend`（跨段观察进帧 + 同段对照留栈），其中切片长度与 union tag 两条
  覆盖 `carrier_field` 的跨段一侧。
- **门槛顺序**：新增 tag 先让 `role-coverage` 红（未分类），再补两表与正反钉恢复；门绿而语料红是
  两表对上了但方向错了，不能靠改语料收口。
- 如果 tag 的载荷字段超出 `Operands.walk` 已知的窗口，先更新 `InstSchema.rows`（walker 按 form
  读，不另加 tag arm）与 `check-air-data-lockstep.py`；
  漏参考审计的 extra 扫描只对 `InstView` 标为 operand 的 payload form 做类型化解码；无标签块的
  `data = undefined` 预留槽位不能进入 `Data` 联合体读取。
  否则 `classify` 看到的是别的字节。tag 的 `Data` 成员变化时同步 `InstSchema.rows`；固定
  extra 记录、trailing Ref/mask、简单 body index 或 switch case 窗口变化时同时同步该行的
  `payload` 形式（`walk` 门对账 walker/`InstView.childBodies`/`InstView.payload`）；
  `useRole`／`Flow.classify` 的逐 tag 表仍按语义角色维护，不由 schema 替代。

#### 1.2.5 改 carrier / cell

`PointerFlow.State` 的 carrier 是一位状态，不是字段位图；cell 只跟直接 `alloc` 的一层内容。

必须同步：

- 保持 carrier 的**安全方向**：读不懂时按 carrier 已发布处理，宁可进帧。
- 若扩成字段位图，未知字段、动态字段与超宽字段必须饱和到“整值逃逸”，不能只标记已知位。
- cell 只跟“存进直接 `alloc`、再从同一 cell 读回”这一层；`memcpy` / `memmove`、二级 cell、
  把 cell 地址再发布出去，保持 `escape`。
- 测试：`alloc-derived-address-cross-segment` 的两个 cell 形状是正控；新增 cell 形状必须同时有
  “同 segment 留栈”和“跨 segment 进帧”两侧。

#### 1.2.6 改 integer roundtrip

整数往返只在直接 `bitcast` 形状上可追。检查构建里 `@ptrFromInt` 的对齐检查是 `bit_and`，
所以：

- 改动这条路径后，先看当前构建下 `@ptrFromInt` 是否多出 `bit_and`；
- 不要断言 Debug 与 ReleaseFast 的放置结果一致——检查构建可能把直接往返变成“丢了来源”的整数运算；
- 需要固定行为时，用 `check-alloc-placement-reach.py` 的计数钉，不要用跨模式逐字节比较。

#### 1.2.7 改 reason / log

`PointerFlow.PromotionReason` 有两条：`crosses_suspend`、`address_escape`，两者都只由 `Flow`
的用户走查产生。主理由按严重度选取：`address_escape` > `crosses_suspend`，其余已触发的后续理由仍以同一 `alloc-promotion` 事件、`inst=... also_reason=...` 格式逐行列在首行之后。漏参考与读不懂的操作数不是 reason：
`buildUsersIndex` 在放置前就拒绝整个 body（`emit-verify-missed-ref` / `operand-walk`）。
`alloc` 或它的使用不在发射序里也不是 reason：那是 body 收集与走查不一致的内部不变量，
`abortCompilation` 报 ICE。理由与词表由 `log-schema` 的 `PROMOTION_REASONS` 锁定：enum 成员、
每个成员至少一处 `.note` 生产者与词表三者相等。

必须同步：

- 新 reason 不得为了日志方便而增加；先证明现有两条无法表达，再改 `log-schema`、门与所有读日志的工具。
- `alloc-promotion:` 的字段（含 `func=`）、首行 `reason=` / 后续行 `also_reason=` 主次约定与 `alloc-placement` 计数同批改；
  `live-across-suspend: func=... kind=...` 仍只记“发射序看不出的那一种”（`classifyCrossing` 的
  `.back_edge` 且 `reachable`；锚点根本到不了的读不进这一行）。`kind=z_value` 指一条 z 指令
  的产出（调用结果或 `@yield` resume 值）；`z_inst` 只指 `Air.Inst.Index` 的局部量
  （`conventions.md` §8.1）。
- 改事件名或字段前先改 gate 与解析器，再改代码；否则门会以“解析不到”而不是“行为变了”报红。
- 新 helper 若自己的 `fmt` 写成 `log.debug("<event>: {s} " ++ fmt, ...)`，把 helper 名加进
  `check-log-schema.py` 的 `FMT_HELPERS`；第一个字面量就是字段格式时同时加进 `FMT_FIRST_HELPERS`，
  否则门读不到它的 call-site 字段。
- `log-schema` 也反向检查：`EVENTS`／`FIELD_KEYS` 的每个名字都必须仍有生产者，
  `failure-handling.md` 的「诊断」段必须与 `EVENTS` 相等。删事件／字段时同批删词表与文档行；确需
  保留的空名字要在门里写带理由的例外，而不是让它静默留在词表里。


#### 1.2.8 改形参 load 插入

有槽形参的 load 不是帧版式的一部分：它由 `BodyPrologue.rewriteStorage` 按 reader 的执行位置插入。
形参是 `SlotLoads.insertSlotLoads` 的第一个来源：引擎只读 `SlotReadSpec`（`def`／`ty`／`ptr`／
`write`／`availability`／`unshared`）与 reader 集，不按来源分支。`write = .before_body` 表示槽在首驱
之前已由调用者写好；`availability = .{ .at_entry = true }` 表示每个 drive 的 entry 都持有该值。
帧槽来源走 `groupReaders`，形参走同一份 `groupByBody`／`preheaderFor`。

cleanup body 不再有独立的 reader 域：它的 reader 与普通 reader 一起排序、分组。站点之前的 anchor
不能服务 cleanup reader，这条由 `SuspensionGraph` 回答：cancel arm 是 `z_call` 的远侧 successor，
`fillCutRows` 在每个 successor 上播种站点 bit，`anchorReachesInSegment` 因此把跨站点的 reader 判成
crossing。`SlotLoads` 只按普通 body/edge 规则分组；cleanup reader 没有专用 proof、domain 或
anchor。

改这条规则时同步：

- `SuspensionGraph.inCycle`：结构 CFG 环查询，展开所有边（`@yield` 与 `zcall` 的 continuation 都算）；
  drive 频率与跨挂起安全由 `driveRootsAtOrBefore`／`anchorReachesInSegment` 另行证明。`is_yield` 由
  `SuspensionGraph.build` 按 tag 填，只服务 drive-root 证明；新增 caller suspend point 时确认它是否是
  硬 drive 边界（`@yield` 是、`zcall` 否）以及续点是否进 `resume_of`。
- `SuspensionGraph.driveRootsAtOrBefore`：`is_continuation` 与反向 `pred` 边由 builder 维护；新增
  挂起点时续点必须进 `resume_of`，否则根集合会漏一个 drive 入口。它回答“每个能到达该节点的 drive
  入口都站在它之前吗”：多个根只要都符合即可，`zcall` 续点同时从发起它的 entry 可达，按根数判定会
  把这种环全部挡掉。`preheaderAdmissible` 是它唯一的调用点（`preheaderFor` 的每个组员都经它）：
  preheader 的充要条件是“每个能到达容器的 drive 入口都在它之前”，不是“只有一个根”。
  `preheaderAdmissible` 在同一处回答第二问（`anchorReachesInSegment`），并在进查询之前豁免头
  reader（`user == container`）：头的读是 head label 之前的初始 store，dispatch 跳到 head label
  不重跑该 store，臂内的续点也不重执行 head，所以 preheader load 在每条读参数的路径上都已执行。
- `SlotLoads.runGroupPipeline`：
  1. 按发射序排序 reader（`UsersIndex` 给的是指令序，不是发射序），走 `groupByBody`
     （`anchorDominatesReader` + `anchorReachesInSegment`；同一 body 的最早 reader 是基本情形，
     ancestor body 的 anchor 覆盖子 body）；
  2. 对每个 anchor 在结构环上的组调 `preheaderFor`：`chosen` 把锚点换成容器；`refused` 且
     `availability.at_entry` 时把组员并入一条 **entry** load，并把其余所有组（包括已经取到
     容器 preheader 的）一并并入：entry load 在 entry dispatch 之前、每个 drive 都执行，
     `at_entry` 的证明就是“读到它的 reader 都已在槽里看到本 drive 的值”；`ineligible` 或来源
     没有 entry 可用时保留 body anchor；
  3. `mergeForwardGroups` 按最终锚点再收口一次，只允许前向合并；
  4. `mergeBranchGroups`／`mergeDeliveryGroups` 把合成锚点能覆盖的组并成一条，要求
     `groupsReadTwice`（互斥两臂、join 不读的形状保持各一条）；
  5. `mergeSameAnchorGroups` 把最终锚点相同的未吸收组并到索引较小的组：`preheaderFor` 会把
     循环内两臂的组提升到同一个容器锚点，合成 branch/delivery 锚点也可能正好落在已有 reader
     组的锚点上；`mergeForwardGroups` 只接受**更早**锚点，因此这些等锚点组需要单独收口。
     吸收前逐组员问 `anchorCoversSameAnchorGroup`（支配性与同段证明；组员等于锚点本身时免除
     位置先后，因为 load 就铺在锚点指令前）；
  6. `installGroupedLoads` 每非 absorbed 组一条 load；entry 组 append 到 `emitted_body`，
     指令锚点走 `loads_before.add`。
- `SlotLoads.readerInCycle`：对组的 anchor 提问，不对每个 reader 提问。anchor 不在结构环上的
  组已经每 drive 至多执行一次，它覆盖的环内 reader 不需要 preheader；只有 anchor 在结构环上的组
  才有频率可换，且仍须过 `preheaderFor` 的容器、写点、drive-root 与同段证明。`cycleContainer`
  取最外层 `.loop`／`.loop_switch_br`；缺 body、属主链断/环都是内部不变量（`abortCompilation`）。
- `SuspensionGraph` 的 `fillCutRows` 与 `closeResumeReachable` 都从挂起点的**全部 successor** 播种，
  不只 `resume_of`。这是 cleanup 普通化的关键：cancel arm 是远侧边，值在站点前定义、cleanup 内读取
  时必须判 crossing，否则 spill slot pointer 会在 resume 路径上不支配。`resume_of`、`is_continuation`
  与 drive-root 语义不变。
- 事件：`param-load` 仍按 def 一行，`body_id` 是形参自己的 body（0），不再有 cleanup 补充行。
  `anchor_kind` 是七项闭集；cleanup reader 的落点就是它所在组的普通锚点。
- 钉子：`zfn-param-cleanup-*` 读普通落点（`def_reader`／`body_first`／`cycle_container`／`entry`）；
  cleanup reader 在站点前的写点不再有单独的“写点支配站点”证明，跨站点由 graph 判 crossing。
  `check-param-load.py` 的 cleanup 形状按普通 `plain`／`entry-reuse` 更新；`tests/zfn-param-cleanup-*`
  的注释同步。
- **stack 参数分支**：`ParamFact.init` 把每个多值参数判为 `frame` 或 `stack` 并发布在
  `Zcu.zfn_param_facts`。`stack` 参数不占 `frame.params` 槽，读它的 reader 由
  `BodyPrologue.rewriteStackParamReaders` 走 `SlotLoads.groupReaders`（**不做** entry 回退）；
  每个非 absorbed 组在它的 anchor 处登记有序前置片段
  `[optional_payload, bitcast, struct_field_ptr, load]`（`LoadsBefore` 的列表按注册序铺下），
  debug 的首驱值记录随后也在每个组的同一锚点各登记一条（`param_stack_load_sites` 记录 anchor/load 对），
  保证所有首驱读取路径都有位置记录。`stack` load 的 `param-load` 事件没有 `entry` 锚点；
  字段指针和 load 不得落在 `Entry`（序言）里，resume 路径 `params` 为 null，不执行字段偏移。
  `CallSite.appendUserParamStores`（`.stack`）／`TaskSpawn.emitSpawnParams` 在 caller 侧写 tuple 字段；
  `Storage` 在 entry zone 为 zcall 只建共享存储（site 最大 `abiSize` 与最大 `abiAlignment`
  各自取最大）；`Emitter.emitChildCall` 的 setup 与 resume 边分别把 tuple 指针与 typed null 作为
  分支实参送入 merge `z_label(?*const anyopaque)`，merge 的块参数值直接作为 call 第四参，只发一条 call；
  `@spawn` 每个站点自持普通栈 `.alloc`，登记在 `SpawnAllocs`（源 alloc 的
  `alloc_stack` 仍只归 `ValueRequests.classifyAllocs` 与 `assertAllocPlacements` 管），flat emitter 在 body 位置
  铺下它，`FrameSignature` 的展开后证明只放行这些已登记的 `.alloc` 并检查其使用不跨挂起段；
  LLVM 后端 `buildAllocaInner` 把所有 AIR `.alloc` 统一发到函数入口块，循环内 spawn 只占静态槽。

#### 1.2.9 改帧槽 load 插入

跨挂起值的帧槽 load 不归帧版式管，它按 **reader 的执行位置**分组：一个 anchor 覆盖它支配的 reader
（同一 body 的最早 reader 是基本情形；`block`/`inline` body 的 reader 在块内没有先于它的、回到
该容器的 branch 时也覆盖父 body；祖先 body 的 reader 覆盖其子 body 的 reader），结构环上且共享
环容器并通过 drive-root／同段证明的组改用容器 preheader，证明不出来的组退回每 reader 一条
（参数源在 preheader 被拒时走 entry fallback）。改动范围是 `FrameSlotSource.register_value`（`BodyPrologue.emitSpills`）、
`resume_value`（`BodyPrologue.serveGroupedResumeValueReads` 与 `serveDirectResumeValueReads`）与 `call_result`
（`BodyPrologue.serveCallResultReads`）；块参数 spill 走同一套分组，写模型是 label 处的单写点，
`.stack` 与 `.frame` 两个挡位共用判据（见下）；`alloc` 的用户 load 另走一条窄的 store-load 转发（见下）。
改这条规则时同步：

- `SuspensionGraph.anchorReachesInSegment`：单向判据（`classifyReadToRead(pos_of, anchor, reader)
  .crossing == .none`），回答“锚点到组员之间有没有挂起点”。**不要**用对称的 `isSameSegment` 替代：
  它答的是“两条读能不能同段”，第二个方向对“load 压在锚点上”这件事没有意义。`unknown` 与
  “锚点到不了 reader”都算跨挂起（各付一条 load）。单测钉方向、挂起点上的 reader 与不可达 reader。
- `SlotLoads.groupReaders`：按 `pos_of` 排序（`UsersIndex` 给的是指令序，不是发射序），对每个
  reader 选**最近的、能覆盖它的已有组**：`anchorDominatesReader(anchor, reader)` 为真（同 body 按发射
  序；block/inline body 的锚点须先于所有回到该容器的 branch；祖先 body 的锚点天然在子 body 之前；
  两个 sibling 子 body 的锚点须在无分支的 block 链上），再要求
  `anchorReachesInSegment(anchor, reader)` 只回答锚点到 reader 的这条单向前提（中间没有挂起点）。
  覆盖不到才开新组。跨 body 的支配证明由 `anchorDominatesReader` 给出，细节在它的注释。
- cleanup reader 没有独立分组：它进入上面的 `groupByBody`／`preheaderFor`／三个 merge，与普通 reader
  同一套证明。站点之前的 anchor 之所以不能服务 cleanup reader，是 `SuspensionGraph` 的 crossing 判据
  （cancel arm 是远侧 successor，站点 bit 在 cleanup entry 上播种），不是 `SlotLoads` 的专用 proof。
  cleanup 内的两个互斥臂因此按普通分支合并判据处理：没有路径读到两组的，各留一条 load（不再是
  “cleanup entry 一条”）；同 block 的两读仍由 `body_first` 共享；环内 reader 仍可走
  `cycle_container`。形参已有 entry load 时，它照常吸收 cleanup reader；没有 entry load 时 cleanup
  reader 就是普通组，没有独立的证明或站点查询。

- `SlotLoads.mergeForwardGroups`：`preheaderFor` 把锚点换成容器之后，按**最终**锚点再收口一次。
  两个无条件顺序循环、同一值各读一次，在 `groupByBody` 看来是两个组（第一个环的体 reader 不支配
  第二个环的 reader），移到容器 preheader 之后第一个容器就支配了第二个组的 reader：不回头合并就
  是每个环一条 load。合并判据是把 `groupByBody` 的询价原样用到整组上（`anchorCoversGroup`：先比
  发射序，再 `anchorDominatesReader` + `anchorReachesInSegment`），并只允许并入**更早锚点**的组：
  往后移会让一条每 drive 一次的 load 变成每轮一次，而 preheader 的全部理由就是反方向。目标取最近的
  此类锚点，并重复到不动（链上中间锚点收进来的组员能跟着继续前移）。目标并不限于**创建更早**的组：
  组按 reader 位置创建，preheader 会把后建组的锚点移到更早的位置，所以搜索覆盖所有其他组，只由
  “锚点更早”这一条判据过滤。只处理指令锚点：entry 组自己吸收普通组；cleanup 组也是普通组，
  没有单独的复用规则。第一个环在条件里（不支配第二个环）时 `anchorDominatesReader`
  拒绕，前向合并留两条——但 `mergeBranchGroups` 随后会把两组并到条件分支前的同一条 load，见下条与
  `zfn-param-two-loops-skippable`。
- `SlotLoads.mergeBranchGroups`／`mergeDeliveryGroups`：两个**合成**锚点，都只按名字取、不搜索。
  `mergeBranchGroups` 从某个组的锚点出发，沿 `EmissionOrder.parentBody` 上溯整条属主链，每经过一个
  `then_body`／`else_body` 就问一次它的属主 `cond_br`（内层先试）；`block`／`loop`／case body 不是
  条件体，但要**穿过它们继续上溯**：带花括号的 `if` 臂在 AIR 里是 `block` 容器，环体又在 `loop` 之下，
  停在第一个非条件体上会让这两种形状永远找不到分支（`zfn-param-two-loops-skippable` 与
  `zfn-call-result-load-two-loops-skippable` 钉住两个来源的同一形状）。cleanup body 不再截断上溯；
  跨站点的分支候选取不到 reader 时，`anchorReachesInSegment` 与 `anchorDominatesReader` 会拒绝。`mergeDeliveryGroups` 的候选是
  `SuspensionGraph.resumeOf(site)` 给出的恢复指令（站点必须是 `TagSets.isSuspendPoint`，且
  `EmissionOrder.instAt` 落回同一个发射序；resume value 的 `@yield` 也走这里，`@yield` 后接 `switch`
  的 pin 报 `delivery`）。判据仍是 `groupByBody` 对 reader 问的那两条：`anchorCoversGroup`
  （先比发射序，再 `anchorDominatesReader` + `anchorReachesInSegment`）对每个被并组员成立，外加
  候选早于每个被并组的锚点（否则是把 load 往后移）、写点支配候选（`writeReaches`：load 在候选处读槽，
  写点不在候选之前就会读到未写的槽；多投递容器的写模型走 `valueContainerReaches`，不套单写点）、
  以及交付点特有的“站点支配恢复点”（`fallOffBody` 让块末尾的挂起点落到 join 或环头，那条路不经过
  站点）。`anchorReachesInSegment` 同时是 drive-root 证明：续点
  站在候选与组员之间就意味着有一个挂起点在候选到组员的路径上，查询会拒。
  **两条都要求“某条路径读到两个组的读者”**（`groupsReadTwice`，同组的两条读者只算一条 load）。
  没有这一条，两臂互斥的形状也满足支配证明：每次进 `if` 本来就只执行一条 load，合并后仍是 1 条，
  只赔 live range（`closed-issues.md` 的兄弟臂判词）。有了它，分支形状才是有读者的路径上 2→1、
  其余路径不变；交付点形状（block 的 `break` 绕过块内 reader、`@yield` 后接 `switch` 的 case reader
  与 join reader）同理。
  成本边界：从臂里提前退出、或两个环都不执行的路径仍要执行这一条（有界的一次），与 preheader 在
  环体不执行时的取舍同类。**这不是指令级支配分析**：候选由 body tree／`resume_of` 指名，问题仍由
  现有的 body 级查询回答，`closed-issues.md` 拒绝的“为所有指令建 dominator 树”没有做，也不需要。
- `SlotLoads.preheaderFor`：这几条证明同时在手才允许把组锚点换成容器——每个组员
  `inCycle`（结构环；cleanup 内的环同样是环，跨挂起的环由下面的 root／同段证明拒绝）、所有组员
  `cycleContainer` 相同（最外层环）、写点在容器指令之前（`SlotWrite.at` 的 node <
  `container_node`；`before_body` 直接通过；多投递容器的 `valueContainerReaches` 要求容器支配
  容器指令、投递都在它之前且锚点不在容器 body 内，容器体内的 def 因此被拒）、
  `driveRootsAtOrBefore(entry_root, container_node)`（每个能到达容器的 drive 入口都站在容器之前），
  以及 `anchorReachesInSegment(container, member)` 对每个非容器自身组员成立。
  `loop_switch_br` 自己是容器时该组员跳过这两条查询：head 的 reader 是初入分支实参（`switch (n)`
  在 head 前读 `n`），而物化 head `z_label(T)` 由 emitter 在 `loads_before` 的 load **之后**铺下，
  dispatch 以 `z_br(head, next)` 回边只把新值送入 phi incoming，不重跑初始 reader 或 preheader load；
  臂内的续点同样不重执行 head，所以 preheader load 在每条读该值的路径上都已执行。非头 reader 的
  root 判据仍由 `zfn-register-value-load-root-in-loop` 钉住。
- `SlotLoads.installGroupedLoads`：所有分组来源共用这一份发射——每个非 absorbed 组一条
  `appendLoad`，`entry` 组 append 到 `emitted_body`（在 field pointer 之后、dispatch 之前），
  指令 anchor 走 `loads_before.add`，再对全组 `redirectRead`；返回
  `LoadSummary` 供调用方打印自己的计数行（事件名的字面量必须留在 `log` 调用处，
  `check-log-schema.py` 只认字面格式串）。`installContinuationSnapshot` 是直投 resume value 在
  `ret_location == .direct` 时的单点快照入口：只发一条续点 load 并重定向全部 reader，不建帧槽；
  续点不存在、锚点不在挂起之后、锚点不支配 reader 或两者不在同一段都是内部不变量破坏，
  `abortCompilation` 直接报 ICE，不退回 per-reader 分组（那会重新打开共享载荷覆盖窗口）。
  `redirectRead` 内置“必须替换到引用”的 `alwaysAssert`，所以 load 不可能没使用者；
  `assertSplicesLaid` 仍对“登记的总数 == 铺下的条数”兜底。
- reader 过滤只有一份：`EmissionOrder.readersOf`（`InstView.isEmittedRead`，排除 debug record 与容器投放的
  `br`）。各放置/跨挂起路径都从它取得 reader；新增一种“不是 reader”的形状时改 `InstView.isEmittedRead`，
  不要在各消费方分别手写过滤。
- `resume_value` 的 frame 半边（`resume_value_frame_slots`）与 register value 共用引擎，未共享的锚点报 `continuation`
  （槽的唯一写点是 yield 续点）。与 save 同段、且在 yield 之后发射的 reader 不铺槽 load：
  `BodyPrologue.serveGroupedResumeValueReads` 把它们记进 `FlatBody.resume_value_save_readers`，
  `Emitter.emitResumeValueSave` 发出 payload load 后把它们指过去；只有跨下一个挂起点的 reader 才进
  槽分组。事件 `readers` 数全部 reader，`loads` 只数槽 load。
- `resume_value` 的 direct 半边（`resume_value_direct`）与 `resume_value_frame_slots` 共用同一套分组
  （`BodyPrologue.serveDirectResumeValueReads` → `groupReaders`）：存储是 driver 每次 dispatch 重写的
  payload，`SuspensionGraph.zInstResultStaysInSegment` 保证每个 reader 都在 driver 为它写的那一段里，所以 load 可以
  站在 reader 旁的任意支配点——覆盖该 reader 的最早 anchor（`body_first`，同 body 以及被它支配的
  block/父体 reader 都算）、通过 preheader 证明的环组取环容器 preheader（`cycle_container`）、没有覆盖锚点时每
  reader 一条（`def_reader`）。当 `value_requests.retLocation() == .direct` 时，`serveDirectResumeValueReads`
  改走 `SlotLoads.installContinuationSnapshot`：在 yield 续点（continuation label 后、任何 body 指令
  前）发一条 payload load 并重定向全部 reader（`anchor_kind=continuation`），避免 direct `ret_ptr`
  写落到 root 的 `.done`/`.resuming` 共享载荷时被结果字段写提前覆盖；direct 放置保证 reader 全在同
  一段，快照是普通值，不建帧槽。快照安装失败是不变量破坏并直接 abort，不回退到普通分组。
  `write = .at(inst)` 的位置是 `@yield`：yield 结束循环体时容器指令早于 yield，preheader 因此被拒
  （payload 每次 dispatch 重写，环外的 load 会读到上一次的值），这一形状的 per-reader 是强制的。单独的段入口
  锚点（原 `segmentEntryServing`）已退役：同 body 的最早 reader 是更晚的共同支配点（静态相同、动态
  只减不增、live range 更短）；没有已有支配 reader 的兄弟 body 之间没有可省的**合成**共同支配点
  （`closed-issues.md` 的兄弟臂判词），有则沿用它的 load。
- 无 emitted reader 的 yield 不进分组：`BodyPrologue.serveResumeValueReads` 先收集 emitted reader，0 reader
  的 yield 不建 frame slot 指针、不建 payload 指针也不发 load；全部 yield 都无 reader 时连
  `payloadStatePointer` 的 task/state access 都不发。它的 placement 仍由空 reader 集判为 direct；
  `ResumeArg = void` 的 yield 走 `resume_value_zero_width`，同样无 payload 材料。
- `call_result`（`BodyPrologue.serveCallResultReads`）是第三个存储：`.stack`（共享 entry-zone alloca
  中按站点类型 bitcast 的指针，读全在同段）与 `.frame`（`call_result` 帧槽，读跨挂起）走
  `groupReaders(.{ .at = z_inst })`，与落槽 register value 同一套分组与 preheader 证明（覆盖 reader 的最早
  anchor、环容器 preheader、没有覆盖锚点时每 reader 一条；`.frame` 的未共享锚点报 `continuation`，
  `.stack` 报 `def_reader`）。caller-result 委托站点不进这里（无槽无 load）；loop-switch dispatch
  是普通 reader，load 成值后直接作为 `z_br(head, value)` 的分支实参送回 head 块参数 phi，没有
  loop-switch 操作数槽（head 是 `BlockParams` 块参数）。无 reader 站点仍保留合法 `.stack`/`.frame` 槽但不装 load（ABI 要求）。
- `block_param`（`AirWriter.appendZLabel(T)` 定义的块参数值，经 `SpillAnalysis`/`SpillRecord.block_param_defs`）：
  块参数的定义点是物化的 `z_label(T)`，读者直接引用 label 指令 index；需要槽时由 `BodyPrologue.emitSpills`
  在 label 处铺 store（`StoreByDef`），并按 `groupReaders(.{ .at = def })` 把读者分组到 label／preheader／
  分支锚点，load 通过 `block-param-load` 事件报告（`def` 是 label 指令，字段与 `register-value-load` 相同）。
  放置事件 `block-param-placement` 报 `total`（有运行期位的物化 label 数，包含源容器 join、
  合成 loop-switch head 与 stack 参数 merge）、`direct`（无槽）、`frame`（`FrameSlotSource.block_param`
  槽数）及 `direct_bytes`/`frame_bytes`；loop-switch head 与 stack merge 没有源读者，必为 `direct`，
  不产生 `block-param-load`；零宽/void 块参数不进分母、不建槽。
  门 `work/gates/check-block-param-load.py` 读九个语料 case 的放置/load 事件与 pre-opt IR：direct 组要求
  LLVM `phi` 存在且 phi 结果不写入帧槽，frame 组要求 phi 结果在 label 处 store 到帧字段，且该字段的 load
  数与 use 数分别匹配事件 `loads`/`readers`；cleanup 内定义的块参数按克隆数得到两个 phi、不占帧槽。
  钉子：`zfn-block-param-two-reads`、`zfn-block-param-frame-two-reads`、`zfn-block-param-loop`、
  `zfn-block-param-branch`、`zfn-block-param-branch-frame`、`zfn-block-param-loop-inner`、
  `zfn-block-param-sibling-arms`、`cancel-cleanup-block-param-two-reads`、
  `cancel-cleanup-block-param-inner-delivery`；live-across-suspend 额外由 `zfn-block-param-loop-carried`
  命中 `kind=block_param`。
- `alloc` 的用户 load（`BodyPrologue.forwardAllocLoads`，在 `rewriteStorage` 把 alloc 的 uses
  改到帧槽之前运行）：用户的 load 不是 pass 铺的读回，组表不适用，窄规则只做同段内的 store-load
  转发或 preheader 提升。准入同时要求：
  - alloc 的每个 use 都是直接的 `load` 或 `store`／`store_safe`（`dbg_var_ptr`／`dbg_var_val`／
    `dbg_arg_inline` 不发射，忽略；派生指针、切片、指针比较等任一 use 让整个 alloc 退回）；
  - 恰好一条 store、至少两条 load；store 支配首 load，首 load 支配每条后 load，且 store→首、
    首→后都过 `SuspensionGraph.anchorReachesInSegment`（`.stack` 与 `.frame` 共用这一判据）。
    首 load 不必与 store 同 body：store 在一个祖先 body、`anchorDominatesReader` 能证明它支配
    单入口子体（带花括号的 `if` 臂、`block` 子体）时也成立，存活 load 留在首 load 的位置；
  - store 与最后一条 load 之间只允许目标不是该 alloc 的 store（地址从未逃逸，别的 alloc／帧字段
    不能命名它）；call、inline asm、z 驱动原语、`memset`／`memcpy`／原子写等未建模写一律拒绝。
  转发成立时把后 load 的每个 use 改到首 load，并把 key（被丢的 load）→首 load 记进
  `FlatBody.alloc_forwarded_loads`；`Emitter.emitBody` 的 `.load` 臂跳过被丢的 load，但仍为
  未被丢的 spill def 铺 `store_by_def`。被 spill 的 load 不转发：它的 `store_by_def` store 会命名
  一个不再发射的指令。`.frame` 档的正例通常要求某个 access 跨挂起，而同段条件会拒绝，因此现行
  pin 是 `.stack`；证据不足一律退回 per-load。
- `alloc` 的 preheader 提升（`BodyPrologue.allocPreheaderShape`）：循环体不是单入口，
  `anchorDominatesReader` 无法让循环外的 store 支配循环内的首 load，因此这条形状先问 preheader。
  准入要求所有 load 共享同一个 `cycleContainer`、每个 load `inCycle`（结构环；跨挂起的环由下面的
  root／同段证明拒绝）、所有到达容器的 drive root 在容器处或更早
  （`driveRootsAtOrBefore`）、store 支配容器且与容器同段、容器到每条 load 同段，并复用上面的
  区间写检查。通过后把**存活的首 load 本身**登记进 `LoadsBefore`（容器指令之前发射），再把它的
  节点加入 `alloc_forwarded_loads`（原地跳过）；后 load 的 use 改到首 load，同样记入
  `alloc_forwarded_loads`。首 load 保留发射节点，`EmittedBody.assertAllocPlacements` 才能对
  `.stack` 的地址问同段问题；pass 新插入的无节点 load 不能命名栈局部（该断言只允许它作为
  地址值的 store 源）。一次循环入口一条 load 取代每次迭代每个 reader 一条。
  store 在环体内（节点晚于容器）时提升被拒，存活 load 留在环体；区间内出现 call／未建模写时
  转发与提升都拒绝。
- `alloc` 的测试与门：`tests/alloc-two-reads-same-segment.zig`（同 body）的 local alloca 由两条
  load 降为一条，load 结果服务两个 reader；`tests/alloc-two-reads-child-block.zig`（store 在
  `block` 子体外、两读在子体内）同样一条；`tests/alloc-two-reads-store-before-loop.zig`（store 在
  环前、两读在环内两次）把存活 load 移到 preheader；反例 `alloc-two-reads-store-between.zig`
  （第二条 store 夹在两读之间）、`alloc-two-reads-call-between.zig` 与
  `alloc-two-reads-loop-call.zig`（普通 call 夹在两读之间）、`alloc-two-reads-store-in-loop.zig`
  （store 在环体内）必须保留保守形状；`zcall-alloc-load-arg.zig` 把第二条 load 作为 zcall 实参，
  调用点 setup 必须从保留的那条 load 取实参。`work/gates/check-alloc-load.py`（门 `alloc-load`）读九例
  的 pre-opt IR 与 `alloc-load` 事件，按 store 计数定位被测局部，断言正例报
  `readers=2 loads=1`、反例没有事件（或保留两条 load），preheader 例的 load 块必须是回边目标、
  环内 store 例的 load 块必须不是回边目标，并确认每例 `alloc-placement` 的
  `(total, stack, frame)` 仍是表里的值。
- 日志：`register-value-load` 逐寄存器值 def 一行（`def`/`anchor`/`anchor_kind`/`readers`/`loads`），
  只在至少一条 load 时打印；`resume-value-load` 同形，逐 `@yield` 一行，frame 与 direct 两种放置
  共用这个事件（同一个 `@yield` 只出现在其中一行）；`call-result-load` 同形，服务 `call_result`
  的读回，三个挡位都报。`anchor_kind` 是闭集
  `def_reader`／`continuation`／`body_first`／`cycle_container`／`branch`／`delivery`，
  一个 def 的 load 分处多个锚点时报最早的
  那条（所以 `continuation` 也可能带着 `readers > loads` 的行：那是该 def 的第二个组共享了）。发射条件改了就同时改 `check-log-schema.py` 与
  `failure-handling.md` 的清单。
- 测试与门：`work/gates/check-block-param-load.py`（门 `block-param-load`）读九个 case，覆盖 direct/frame 块参数 phi 与帧槽 load（见上）。
  旧容器槽语料已更名并改写为块参数用例；不再存在容器 alloca／delivery store／read load。
  `work/gates/check-register-value-load.py`（门 `register-value-load`）读 10 个
  pin 的 pre-opt IR 与 `register-value-load` 计数行，断言“每条 frame-slot load 都被读”“IR 的静态
  load 数 == 计数行”“组锚点在 def 之后”以及每个 pin 的 `(readers, loads, anchor_kind)` 与落点
  （reader／preheader／branch：后者要求 load 站在条件分支自己的块里，读者分处该分支
  两块）；`tests/zfn-register-value-load-*` 是正反成对的语料（同段、夹 `@yield`、
  夹 `zcall`、两 `if` 臂、循环内、循环内两臂同容器锚点合并、容器内 def，以及
  `zfn-register-value-load-root-in-loop`：
  loop-switch 另一个 case 的 `zcall` 续点经 dispatch 回到 head，root 判据独自拒绝 preheader，load
  留在 reader）。“def 在容器内、user 在容器外”对寄存器值构造不出来（操作数只能引用更早的指令、
  body 指令连续、作用域不离开 body），位置判据因此没有自己的红例；同侧由“容器内 def 的 load 留在
  容器内”那条 pin 钉住。
- `work/gates/check-resume-value-load.py`（门 `resume-value-load`）读 9 个有 reader pin 与 2 个无 reader pin 的 pre-opt IR
  与 `resume-value-load` 计数行，两种放置共用这个事件：6 个 direct pin（同 body 两读
  `body_first`、兄弟臂各一条 `def_reader` 且分处两个 block、单 reader 在 `if` 臂内
  `def_reader`、环内单 reader `cycle_container` 且 load 的 block 是 preheader、`@yield` 后接
  `switch` 的 `delivery`、`ret_location == .direct` 的续点快照 `continuation`）与 3 个 frame pin（同 body、夹 `@yield`、环 preheader；未共享锚点报
  `continuation`）。夹 `@yield` 的 frame pin 是
  `readers=2 loads=1`：第一个 reader 在 save 段内，直接用 save 的 payload load；第二个 reader 跨下一个
  yield，保留槽 load。direct 半边按“task 参数 → `.resuming` union 字段 0”的 GEP 链定位 payload
  指针；frame 半边按“存一次、读至少一次”的帧字段定位槽（程序计数器按身份排除）。两半都断言 IR 的
  load 数 == 计数行、每条 load 都被读、`anchor > def`、`anchor_kind` 与落点形状。9 个有 reader pin 是
  `tests/zfn-resume-value-load-{direct-same-segment,direct-if-arms,direct-one-reader,direct-loop,direct-switch,frame-body-first,frame-yield-between,frame-loop-body}.zig`
  与 `tests/ret-location-direct-resume-snapshot.zig`。
  两个无 reader pin 是 `tests/zfn-resume-value-no-reader.zig`（有运行期位 `_ = @yield()`，
  `resume-value-placement` 记 `total=1 direct=1 frame=0 direct_bytes=4 frame_bytes=0`，无
  `resume-value-load` 行，IR 无 task-field／payload 指针）与 `tests/zfn-resume-value-void.zig`
  （`ResumeArg = void`，无任何 placement 或 load 行，IR 无 task-field／payload 指针）；两者都断言
  `frame-bytes locals=0`。
- `work/gates/check-call-result-load.py`（门 `call-result-load`）读 15 个 load pin 与 1 个 no-reader pin 的 pre-opt IR 与
  `call-result-load` 计数行：结果指针按“child 调用的实参里，被 caller load 的那一个”定位，**按指针命
  名的存储比较**而不是 LLVM IR 的 SSA 名（共享 stack alloca 或帧槽地址在每次 drive 里重派生/共享，
  读者与 callee 拿到的是同一存储名），断言 IR 里通过它的 load 数 == 计数行、每条 load 都被读、每条
  reader 都铺在 load 之后、`anchor_kind` 与 `(readers, loads)` 对得上。pin 按形状断言落点：单 reader
  的 pin 要 load 落在分支之后的 block 内，环 pin 要 load 的 block 是 preheader，兄弟臂 pin 要两条
  load 分处两个 block，环内续点 pin 要每条 load 落在包含其读者的最内层回边区间里；dispatch pin
  的调用结果（共享 stack alloca）被三个读者各自在自己的锚点读（`(3,3)` `def_reader`，环回边经过
  `zcall` 暂停点故通用 proof 不合并），dispatch load 作为回边实参进入 switch head 的块参数 phi
  （phi incoming 在文本序上可出现在 load 之前，但消费发生在 load 所在前驱块的 branch）；labeled-block
  的正例要求 block reader 的 load 同时服务父 body，反例要求两条 load 分处两个 block（`split_body`），
  parent-arm／parent-loop 要求祖先 reader 的 load 服务子 body 的 reader；`branch` 形状
  （`two-loops-skippable`）要求 load 不在 preheader 上、站在 `br i1` 所在 block、读者分处它打开的两个
  环；`delivery` 形状（`labeled-block-break`）要求 load 不在 preheader 上、被两个 block 读、且从
  自己的 block 能达到它们。no-reader pin 断言无 load 行、worker IR 有 8 字节 align 8 共享槽、callee
  实参确实指向它且 callee 以 align 8 写入。十五个 load pin 是
  `tests/zfn-call-result-load-{same-segment,if-arms,frame,one-reader,loop,loop-resume,dispatch,labeled-block,labeled-block-break,parent-arm,parent-loop,two-loops,two-loops-skippable}.zig`
  与两个 `cancel-cleanup-call-result-*`；no-reader pin 是 `tests/zcall-result-no-reader.zig`。

### 1.3 旧名遇到即改

旧设计稿里的名字已随实现退役；按旧名写同步点会指向不存在的代码。活文档、源码注释与新写内容
只用现行实名，遇到旧名就地改成对应的现行机制，过程查 git log。现行判据见 §1.2 各节与源码注释；
这里不再维护退役名对照表（`conventions.md` §8.7）。

### 1.4 收口清单

按改动面选最小充分集，不把“跑过全量”当进度条：

- **只改文档或注释**：`glossary`、`spec-refs`、`source-doc-refs` 全绿。
- **改 lowering pass（`src/z_lowering.zig` + `src/z_lowering/`）**：`./work/run-unit.sh`，再按关键词跑受影响的 `run-tests` 子集；
  主题收口时跑一次全量 `run-tests`、`run-reject`、`gates`。
- **改放置判据或帧版式**：全量 `run-tests` + `run-reject` + `run-unit` + `gates`；收口前补
  ReleaseSafe / ReleaseFast，并逐项对照 `alloc-placement`、`register-value-placement`、
  `locals-placement`、`frame-bytes` 的读数。
- **改 reason / 日志字段**：先跑 `log-schema` 与读该日志的门，再跑行为矩阵。
- **报告水线**：写明模式、指纹与计数；未跑的模式不隐含通过。

### 1.5 门与钉子地图

`work/gates.sh` 默认全量是收口判据；`--quick` 只跑低成本源码形状档，成员由 `--list --quick`
给出。核心 lowering、上游合并、gate 自身或 profile 成员变更时，收口必须跑默认全量。

| 漂移面 | 门 / 钉子 |
|---|---|
| 容器枚举三处不同步 | `check-body-container-lockstep.py` |
| 操作数走查与上游 AIR 载荷不一致 | `check-walk-lockstep.py`、`check-air-data-lockstep.py`（`InstSchema.rows` vs `Air.zig` 文档；schema 的 `DataForm` vs 上游 liveness、`PayloadForm` vs walker 的 form 臂与 `InstView.childBodies`/`InstView.payload`；`LIVENESS_SILENT` 从 `Sema.zig` 读 writer 的空槽） |
| 消费者绕过载荷视图自解码 | `check-air-data-lockstep.py` 的 `payload_readers`（schema 建模的记录只经 `InstView.payloadAs` 读取；未建模记录的 raw 读同样是红；`air_extra` 的词表只在拥有它的层被取——视图、`AirWriter`、rollback 与 `AirChecks.checkLoweredAir` 的 `main_block` 头（两向对账：停止取表即红），直接 `len` 读不触及词故豁免，别名在“取表”处就红；保留位原地写经 `AirWriter.setExtraWord`）、`data_readers`（`Data` 列只在 `InstView`/`AirWriter`/`Operands`/`Session` 四层被取）、`writer_ownership`（storage 原语只在 `AirWriter`/`InstWriter`，预留位回填按函数钉在 `TaskSpawn.expandSpawn`）、`module_dependencies`（四模块 import 方向双向对账）、`switch_readers`（switch 只经 `payloadAs(.pl_op_switch)` 解码，重写走 `AirWriter.appendSwitchPayload`，不再有 `unwrapSwitch` 例外）、`append_inst_literals`（直接 `appendInst` 的字面 tag 与 Data 成员必须与 schema 行一致） |
| emitter 把不认识的 tag 当叶子透传 | `check-tag-placement.py`、`check-terminator-arms.py` |
| 新挂起点/边漏接 | `alloc-placement-reach`、`live-across-suspend-reach` 的精确计数；`alloc-*` 钉子 |
| 地址分类方向写反 | `check-alloc-placement-reach.py` 的正反例与 `address_escape` 断言 |
| `.alloc` 建立锚点漂移（初始化 store 锚点／entry-zone 提升／复验不一致） | `alloc-placement-reach` 的 `alloc-init-*` 精确计数、`debug-drop` 缺席与 `resume-value-placement direct` 断言；`alloc-init-zcall-branch-init` 钉住多初始化路径的 fail-closed crossing |
| reason / 日志字段漂移 | `log-schema`、`check-live-across-suspend-reach.py` |
| 源码注释引用文档 | `check-source-doc-refs.py` |
| release 下 UB 的拼法（`unreachable`／`.?`）与 eager 类型查询（`abiSize`／`abiAlignment`／`hasRuntimeBits`） | `check-optional-unwraps.py`（门 `unwrap`）：整份 pass 源码，注释与字面量先抹空，`test` 声明按源码索引的 span 豁免；解包固定用 `FailureChannel.requirePresent`，其余失败用 `abortCompilation`/`alwaysAssert`，尺寸/对齐/值语义查询走 `abiSizeSema`/`abiAlignmentSema`/`hasRuntimeBitsSema` |
| 形参 load 落点漂移 | `param-load`、`SuspensionGraph` 环/drive 根单测 |
| 放置来源与共享槽计数漂移 | `check-placement-reach.py` 的精确计数组：委托正例（`zcall-result-placement`）、共享 stack 两站点与风险嵌套/循环、`ret_ptr` 条件性结果位置槽（早写、tagged union、跨挂起字段指针、取消前复制、terminal-only direct 与 direct resume 续点快照两例，均保持 `direct=1 frame=0`）、store 目的地形状转为 stack/frame 的计数、`threadlocal` 目的地的保存值放置以及 packed/vector/under-aligned 结果尺寸；`call-result-placement` 尾部的 `alloca_*` 字段与 `ret-location-placement` 计数由该门逐条校验 |
| 帧槽 load 的分组与锚点漂移 | `register-value-load` 门（`check-register-value-load.py`，十个 pin 的 `(readers, loads, anchor_kind)` 与 IR 静态 load 数，含 `branch` 锚点的落点）＋ `tests/zfn-register-value-load-*`；`SlotLoads.groupByBody`／`EmissionOrder.anchorDominatesReader` 与 `SuspensionGraph.anchorReachesInSegment` 单测 |
| resume value 的 load 落点漂移 | `resume-value-load` 门（`check-resume-value-load.py`：十一个 pin，direct 6 ＋ frame 3 ＋ 无 reader 2；IR load 数、读者归属、每个 pin 的 `anchor_kind` 与落点形状；direct 快照 pin 钉 `ret-location-direct-resume-snapshot` 的 `continuation` 锚点；无 reader 两个断言 IR 无 task-field／payload 指针、无 load 行、`frame-bytes locals=0`）＋ `tests/zfn-resume-value-load-*`、`tests/ret-location-direct-resume-snapshot.zig`、`tests/zfn-resume-value-no-reader.zig`、`tests/zfn-resume-value-void.zig`；`BodyPrologue.serveResumeValueReads` 的 emitted-reader 门控、`serveGroupedResumeValueReads`／`serveDirectResumeValueReads` → `groupReaders`／`preheaderFor` 与 `SlotLoads.installContinuationSnapshot` 的判据 |
| call result 的读回 load 落点漂移 | `call-result-load` 门（`check-call-result-load.py`：十五个 load pin 的 IR load 数、读者归属与 `(readers, loads, anchor_kind)`，dispatch pin 为三个普通 reader 各自 load；按 preheader／兄弟臂／单 reader／block 与父体的覆盖与拒绝／恢复点（`delivery`）形状钉住；另加一个 no-reader pin 验证共享 `.stack` 槽的 8 字节 align 8 ABI 指针且无 load；结果指针按存储而非 LLVM IR 的 SSA 名匹配）＋ `tests/zfn-call-result-load-*`、`tests/zcall-result-no-reader.zig`；`BodyPrologue.serveCallResultReads` 与 `SlotLoads.groupReaders`／`EmissionOrder.anchorDominatesReader`／`SlotLoads.preheaderFor` 的判据 |
| 块参数／`alloc` 的读回 load 落点漂移 | `block-param-load` 门读自身事件与 direct/frame IR；`alloc-load` 门读 `alloc-load` 与九例 IR（同 body、子体、环 preheader、环内 store、两处 call 反例、zcall 实参转发）；两者与 `block-param-placement`／`alloc-placement` 成对 |

## 2. 改调试记录

> 触发条件：动 zfn 的参数/局部调试信息、`dbg_param_ptr`、`airDbgVarPtr`／`airDbgVarVal`、
> `lowerDebugType` 的 zfn 分支，或调试门 `check-zfn-debug-info.py`。

### 2.1 硬约束

- **只加元数据**：不新增帧 slot、栈 alloca、load、store 或运行时指令；`-fstrip` 与
  `ReleaseSmall` 构建必须与加这套信息之前的 AIR／LLVM IR／机器码逐字节一致。改调试记录时先用
  改前/改后编译器各编一次 `-fstrip`，比较 pre-opt IR、`.text` 与 `.eh_frame`；任何差异先归因到
  具体记录/指针，不能改基线。
- **单一开关**：是否生成记录只看 `mod.strip`；Debug／ReleaseSafe／ReleaseFast 是正例，
  ReleaseSmall 与 `-fstrip` 是负例。`Config.resolve` 的 `root_error_tracing` 在 strip 时为 false，
  所以比较 strip 与非 strip 的 `.text` 时必须同时加 `-fno-error-tracing`，否则差异来自上游的
  trace 策略，不是调试信息。
- **home 规则**：`var` 用已有栈 alloca 或帧槽；`const` 按常量 → load 的存储 → spill slot →
  同段已发射 def 顺序选；无 home 丢弃并计数。记录不参与放置（`TagSets.isDebugRecord`），槽与
  load 的读者集合不能因记录改变。
- **帧槽 home 提升**：帧槽上的 `var`／有存储的 `const` 记录在 prologue 复用同一条 AIR 记录
  （原位置进 `debug_dropped`）。resume 从 continuation 进入，声明处的 location range 不覆盖第二次
  drive；栈 alloca home 仍留在声明处。
- **zfn 值记录不走 Debug alloca**：`airDbgVarVal` 对 `is_zfn` 一律 `dbg.value`；否则 Debug
  构建会给值建 `alloca`＋`store`，直接违反上面的存储约束。

### 2.2 DWARF 形状

- 用户参数分两档：
  - `frame` 参数：lowering 追加 `dbg_param_ptr`，backend 用 `debugParameter`＋
    `dbg.value(slot pointer, DW_OP_deref)`。LLVM 会丢弃非 alloca 地址上的 formal `dbg.declare`；
    `DW_OP_deref` 让 gdb 读槽里的值。`arg_no` 由 `airDbgParamPtr` 按函数 ZIR 运行期参数序
    （跳过 comptime 与无运行期位参数，与 `lowerDebugType` 同过滤）计算，不按记录发射顺序。
  - `stack` 参数：没有持久帧槽，**不能**在序言生成指向 tuple 字段的 `dbg_param_ptr`（resume 时
    `params` 为 null，位置表达式会解引用 null）。LLVM 只收集入口块里的 formal `dbg.value`，
    非入口块的 formal 记录会被丢掉；因此 lowering 在每个非 absorbed 组的字段 load 锚点各登记
    一条首驱值记录（`dbg_var_val`，`arg` 为 0 的 local），与字段指针／load 同在一个前置片段里。
    每条首驱读取路径都有记录覆盖，resume 续点不在任何这样的 location range 内，gdb 报
    unavailable／optimized-out。
- `lowerDebugType` 的 zfn 分支把**源码用户参数**放进 `DISubroutineType`，hidden 四参不作为源码
  参数；否则 formal `arg` 与机器实参错位，LLVM 会丢掉用户参数。
- hidden `z_task`／`z_frame`／`z_result` 是具名 local（`arg` 为 0），不是 formal parameter；
  第四隐藏参数 `params` 不生成 debug 记录。
  `z_task` 的 debug 类型由 hidden task 的 ABI 参数位置识别并修正为真实 `*Task`（不能按名字判断，
  否则组后缀名会退回 `*anyopaque`）；`z_frame` 用 `p (*z_frame)`／`p z_frame[0]` 按 slot 位置
  读字段。
- hidden 名字冲突：以本 pass 实际发射的 source debug 记录为集合，对实际发射的 hidden 子集
  （`z_task`／`z_frame` 必有，`z_result` 仅有返回位时）检查；任一冲突则给**整个子集**同时加
  `_` 后缀，直到全部空闲。用户记录被 drop、内联参数、cleanup 克隆都不参与，因为它们没有
  DWARF 记录。用户自己的 `z_task` 等保留原名。
- `z_task` 若在源码里从未被使用，LLVM 可能不给这个未使用实参保留 location，`p z_task` 报
  `No symbol`；这是边界，不为了它新增 slot 或真实 use。写了 `@task()` 的 zfn 正常。
- 内联参数 `dbg_arg_inline` 仍丢；cleanup 克隆记录丢弃；词法作用域扁平化，不承诺 block 级
  生命周期。

### 2.3 同步面

| 位置 | 同步内容 |
|---|---|
| `src/Air.zig` | 新 tag；`typeOfIndex`／`mustLower` 的分组 |
| `src/z_lowering/InstSchema.zig` | 新 tag 的 `.pl_op` 行 |
| `src/z_lowering/TagSets.zig` | `count`；`debug_record`／`emitted_debug_record`／`emits_nothing`／`non_register`；镜像表与 comptime 审计 |
| `src/z_lowering/BodyPrologue.zig`／`FlatBody.zig` | `param_frame_field_ptr`、`param_stack_load_sites`、`spill_slot_ptr` 归 `BodyPrologue` 局部并在 prologue 结束释放；`debug_dropped`、`alloc_forwarded_loads`、`resume_value_save_readers` 归 `FlatBody`，由 prologue 填充、emitter 消费 |
| `src/z_lowering/BodyPrologue.zig` | `emitDebugInfo`、home 选择、提升、drop 计数 |
| `src/z_lowering/Session.zig` | `mod.strip` 下不调用 `emitDebugInfo` |
| `src/z_lowering/Emitter.zig` | debug 记录的保留/丢弃臂 |
| `src/z_lowering/PointerFlow.zig` / `ValueRequests.zig` / `Storage.zig` | 新记录在 `PointerFlow` 角色表保持 `silent`；`ValueRequests.classifyAllocs` 消费 `.alloc` 根并记录 alloc 事件与 `alloc_anchor`；hoisted stack alloc 的 debug record home 由 `Storage.allocEmission == .prologue` 直接判定 |
| `src/codegen/llvm.zig` | `airDbgParamPtr`（源码序 `arg_no`）、`airDbgVarVal` 的 `is_zfn` 分支、`lowerDebugType` 的 zfn 参数表（跳过 comptime）、task 类型 |
| `src/Air/*`、`src/arch/*`、`src/codegen/{c,spirv}`、`aarch64/Select.zig` | 新 tag 的穷举 switch |
| `work/gates/check-tag-placement.py` | `no_op_debug_arm`／`emitted_debug_arm`／`kept_void_debug_arm` 镜像 |
| `work/gates/check-zfn-debug-info.py` | 三种正例；frame formal 的序言 home、stack 参数首驱值记录的位置、local/hidden、组后缀与 `z_task` 类型的断言 |
| `work/gates/check-zfn-debug-info-strip.py` | 两种去记录模式（`-fstrip`/ReleaseSmall）；pin 的 zfn 体内不得留 `llvm.dbg` 记录 |
| `work/probe-zfn-debug.sh` | gdb 端到端：首驱 stack 参数可读、resume 后 unavailable、frame 对照可读 |
| `tests/zfn-debug-vars.zig` | stack 参数（首驱可读、resume 后 unavailable）、frame 参数对照、`var`、`const`、`@task()` 与普通函数对照 |
| `tests/zfn-debug-shadow.zig` | 用户 `z_task` 冲突时整组 hidden 后缀与运行时值 |

### 2.4 验证

`./work/build.sh`；`./work/run-tests.sh`（全量）、`run-reject`、`run-unit`；`gates.sh` 的 `zfn-debug-info`
与 `zfn-debug-info-strip` 两门（默认全量成员；单跑用 `python3 work/gates/check-zfn-debug-info.py`
或 `python3 work/gates/check-zfn-debug-info-strip.py`）；`./work/probe-zfn-debug.sh`
（需要 gdb）。放置门
（`param-load`、`register-value-load`、`call-result-load`、`resume-value-load`、
`block-param-load`、`alloc-load`）的读数必须不变；`zig fmt --check` 与 `work-tree` 干净。
