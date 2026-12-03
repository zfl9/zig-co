# 命名审查：def／use／user、load／read／reader、place／placement

> 范围：`src/z_lowering/**` 的命名一致性，只读审阅，不改源码。审查期间另有 session 在改
> `BodyPrologue.zig`／`SlotLoads.zig`（容器读回共享），行号会随那些改动漂移；本文以符号名为准，
> 行号是 2026-12-01 工作树的快照。
> 规范依据：`docs/conventions.md` §8、`docs/glossary.md`、`docs/failure-handling.md` 的日志字段约定。
> 方法：对 `def|use|user|load|read|readers|place|placement` 做全量 grep，逐处读上下文；每个候选都按
> `conventions.md` §8.10 回答两个问题：读者现在会误读成什么？改名后误读为什么消失？

## 当前归口（实现后的树）

下文的结论、候选与行号是 2026-12-01 的审阅快照；当前树已按这些判据落地：
`user_param_insts`、`ResultReader`／`resultReaderOf`、`appendWithLoads`、`task_insts`、
`use_count`／`load_count`、`delivery_reader_count`／`all_reader_count`、`user_param_count` 与
`def_idx` 已在源码与活文档中统一；四态查询的参数是 `user`，日志 key `use_*`／`uses`／`loads`
保持 measurement contract；`serve<reader>Reads` 承担读服务，`place*` 只决定放置；`walker` 是
走查器局部量，`ReadOnlyWalker`／`WritableWalker` 是两个走查器类型；`SlotReadSummary` 的注释
按 load insertion 写。

用户裁定比原文的保守建议多走了一步：`RefReader`／`RefRewriter` 直接改成
`ReadOnlyWalker`／`WritableWalker`，因为 `RefReader` 与 glossary 的 reader 角色仍会撞名。
`installGroupedLoads` 保留：它是分组后逐组铺 load 的内部入口，与 `insertSlotLoads`（共享插入）
和 `serve*Reads`（把 reader 接到值上）各答一个问题，不随 `place*Reads` 一起改。

## 结论

按“读者会误读成什么”排序，不是按改动大小：

1. `user_params` 与 `user_param_insts` 同指一物：callee 侧 `.arg` 序列。规范已指定后者，前者是
   22 行／3 文件的第二拼法。
2. `ResultConsumer`／`resultConsumerOf` 与 `reader` 同指一物：读调用结果的指令。`glossary.md` 明确
   禁止把 reader 另叫一套 `consumer`，而代码与注释里两种拼法出现在同一句。
3. `Emitter.appendWithReads` 实际铺的是 `loads_before` 里的 load；`conventions.md` §8.1 明确禁止用
   `read` 指 load 指令。
4. `SuspensionGraph`／`AllocStorage`／`EmittedBody` 里类型为 `Air.Inst.Index` 的参数叫
   `use`／`use_inst`，装的是持有该 use 的 **user** 指令；同一套数据流查询的调用方与 `UsersIndex`
   都叫 `user`。
5. `SlotLayout.valueContainerStaysInSegment` 的局部量 `reads` 装的是 reader 指令，文件其余地方都叫
   `readers`。
6. `RefReader` 是只读操作数走查器，不是 glossary 定义的 reader 角色；`BodyPrologue` 同一文件里
   `reader` 既指走查器又指 AIR reader 指令，而其余文件把走查器局部量统一叫 `walker`。
7. `SlotLoads.insertSlotLoads` 的参数 `slot` 装的是 `SlotReadSpec`（def／ty／ptr／write／availability
   的描述），不是 `_slot` 后缀所指的存储槽；`SlotReadSummary` 的注释把 “load insertion” 写成
   “read insertion”。
8. `BodyPipeline.lowerZTaskInst` 的 `task_defs` 装的是 `.z_task` 指令，不是 “task 定义”；同类收集
   列表都叫 `*_insts`。
9. `place*` 动词承担两种动作：`placeCallResults` 决定放置，`placeCallResultReads` 铺读回 load。
   名字只差一个对象词，而 glossary 已把 `placement`（放哪）与 `insertion`（load 插哪）分开。
10. 计数命名：`LoadSummary.uses/loads`、`PlanTables.delivery_uses/all_reads` 都没有 `_count` 后缀；
    `user_count` 在数据流 “user” 的语境里另指“用户参数个数”。
11. 小项：`UsersIndex` 的 `def_index`／`index` 两种拼法、文档里的 `per-user` 与 `per-reader` 混用。

## 概念表（§8.10 第 1 步）

| 概念 | 规范词 | 现有拼法 | 判定 |
|---|---|---|---|
| 值定义 | `def` | `def`／`defs`／`spill_defs`；`task_defs` | `task_defs` 见后文 |
| 操作数出现（边） | `use` | `use`、`use_inst`／`use_tag`／`use_pos`（日志）、`redirectUses`／`auditUses` | 日志 `use_*` 是既定词；指令参数见后文 |
| 持有 use 的指令 | `user` | `user`／`users`／`user_cursor`；`use`／`use_inst`（代码参数）；`consumer`（调用结果） | 后两者见后文 |
| 槽值读取者 | `reader` | `reader(s)`／`groupReaders`／`isEmittedRead`；`reads`（局部量）；`ResultConsumer`；`RefReader`（走查器） | 后三者见后文 |
| 读回指令 | `load` | `load(s)`／`entry_load`／`LoadSummary`；`appendWithReads`；`read insertion`（`SlotReadSummary` 注释） | 后两者见后文 |
| 地址表达式 | `place` | `DeliveryPlace`／`compileDeliveryPlace`／`replayDeliveryPlace` | 一致，保留 |
| 存储分类 | `placement` | `Placement`／`*-placement:`／`place*Values` | 一致；`place*Reads` 是另一动作，见后文 |
| 解析出的地址 | `location` | `callResultLocation`／`result_location` | 一致，保留 |

## 需要改名的候选

### `user_params` → `user_param_insts`

**现状**：`TaskHead.ZFnParams.user_param_insts` 是 callee 侧 `.arg` 序列的规范名；同一个列表在
`SlotLayout.SlotLayoutInputs.user_params`、`Delivery.StoreDeliveryAdmission.user_params` 以及
`settleStoreDeliveries`／`compileStoreDestination`／`paramSlotField` 等处叫 `user_params`。三处声明
类型都是 `[]const Air.Inst.Index`，`BodyPipeline.layout` 直接把 `params.user_param_insts.items`
赋给 `.user_params`。

**误读**：同一概念两个名字，读者会以为 `user_params` 是类型表或逻辑参数表，而 `user_param_insts`
才是 `.arg` 指令表；`paramSlotField(user_params, arg_inst)` 尤其像“按参数类型列表查槽”。

**建议**：全部改成 `user_param_insts`，包括 `paramSlotField` 的首参。日志 key、文档引用都不受影响。

**影响面**：`SlotLayout.zig`、`Delivery.zig`、`BodyPipeline.zig`；2026-12-01 快照为 22 行。纯改名。
`conventions.md` §8.1 已写明：“callee 侧的 `.arg` 序列叫 `user_param_insts`（形参槽的来源，不是实参记录）”。

### `ResultConsumer`／`resultConsumerOf` → `ResultReader`／`resultReaderOf`

**现状**：`PlanTables.zig` 用 `ResultConsumer` 分类读调用结果的指令（`container`／`ret`／`store`／
`dispatch`）；`Delivery`、`SlotLayout`、`PlacementAudit`、`Emitter` 的注释把同一角色叫 consumer。
同一段文字里两种拼法并存：

- `PlacementAudit.zig`：“`direct` is the consumer's own location -- no storage of the pass's, so the
  reader loads the instruction that produced the value ...”
- `Emitter.zig`：“The flag's only reader is the branch built next to it ... A store for it would have
  no consumer ...”
- `PlanTables.zig`：“`delivery_uses` counts consumers that can carry the result; `all_reads` counts
  every laid-down reader.”

**误读**：consumer 与 reader 看起来像两个角色（例如“Sema/工具是 consumer，AIR 指令是 reader”），
维护者新增一种读形状时容易只改一张表；`glossary.md` 的 reader 行明确把“代码里把 reader 另叫
`consumer` 一套”列为禁止拼法。

**建议**：`ResultConsumer` → `ResultReader`，`resultConsumerOf` → `resultReaderOf`；注释里的
“consumer shape”／“consumer's own location”改成 “reader shape”／“reader's own location”；测试名
“result consumer mapping stays closed under AIR tags”改成 “result reader mapping ...”。
注意只改 AIR 读角色的语义；`FrameLayout`、`FlatPlan` 等处的 “consumer” 指表/API 的消费者，保留。

**影响面**：`PlanTables.zig`、`Delivery.zig`、`SlotLayout.zig`、`PlacementAudit.zig`、`Emitter.zig`；
`docs/discussions/2026-11-23-z-lowering-architecture.md` 的 `ResultConsumer` 行需同步。无日志 key。

### `appendWithReads` → `appendWithLoads`

**现状**：`Emitter.appendWithReads` 调 `emitLoadsFor(inst)`，后者把 `SpliceTables.LoadsBefore` 里登记给
`inst` 的 load 追加到 `emitted_body`，然后追加 `inst`。同一个函数对里的另一半叫 `emitLoadsFor`，
表叫 `loads_before`，函数名却说 reads。

**误读**：读者会以为它追加的是 reader 指令或读事件；实际追加的是 load 指令。`conventions.md` §8.1
的 load 行明确禁止“用 `read` 指 load 指令”。

**建议**：`appendWithLoads`；doc 改成 “Append an instruction together with the loads the
cross-suspend analysis placed for it.”

**影响面**：`Emitter.zig` 4 处（定义、doc、两个调用点）。纯改名。

### `SuspensionGraph`／`AllocStorage`／`EmittedBody` 的 `use`／`use_inst` 参数 → `user`

**现状**：这些参数类型都是 `Air.Inst.Index`，装的是持有该 use 的指令：

- `SuspensionGraph.classifySuspendCrossing(pos_of, def, use)`、`classifyCrossing(pos_of, def, use)`、
  `crossesSuspend(pos_of, def, use)`；
- `SuspensionGraph.liveAcrossSuspend(..., anchor, use_inst)`；
- `AllocStorage.Flow.noteCrossesSuspend(use_inst)`；
- `EmittedBody.assertLaidDownStackUse(..., operand, use)`、`assertAppendedStackUse(..., operand, use)`。

同一批数据流代码在别处叫 `user`：`UsersIndex.add(def, user)`、`Operands.walk(walker, user, ctx)`、
`Flow.classify(tracked, user)`、`SpillAnalysis` 的 `user_cursor`／`user`。`failure-handling.md` 也写明
“代码和注释里的 `user` 仍表示 AIR 使用指令（`UsersIndex`、`user` 参数），不进入日志字段”。

**误读**：`use` 在 glossary 里是“值作为操作数的一次出现”，不是指令；参数叫 `use` 会让读者以为传的是
操作数引用而不是 `Air.Inst.Index`。更具体地，`liveAcrossSuspend` 的 doc 说 “`use_inst` is the read”，
但 `AllocStorage` 把 store 也走这条查询（`UseRole.access` 含 `.store`），store 不是 read。

**建议**：代码参数与局部量改成 `user`；`liveAcrossSuspend` 的 doc 改成 “`user` is the instruction
whose storage access has to reach the anchor”。日志 key `use_inst`／`use_tag`／`use_pos` **不动**：
`failure-handling.md` 已把 `def`／`use` 定为日志字段词，日志与代码分层是有意的。

**边界**：`classifyReadToRead`／`isSameSegment` 的 `a`／`b` 两侧都是 read，保持；`use_node` 是图节点，
保持。

### `SlotLayout.valueContainerStaysInSegment` 的局部量 `reads` → `readers`

**现状**：`var reads: std.ArrayListUnmanaged(Air.Inst.Index)` 收集的是容器值的 reader 指令
（`emission_order.users.cursor` 过滤后）；文件其余地方、`SlotLoads`、`BodyPrologue` 都叫 `readers`。
循环变量还叫 `read`，强化了第二拼法。

**误读**：`reads` 像“读事件/读结果”的列表，而实际元素是指令索引；读者要在 `reads.items[0]` 处
反推它是 reader。

**建议**：`readers`，循环变量 `reader`。这是 §8.8“局部量沿用改名前的词”的典型项。

**影响面**：`SlotLayout.zig` 一个函数内 6 行。纯改名。

### `RefReader` 的局部量 `reader` → `walker`；`RefReader` 角色补注

**现状**：`Operands.RefReader` 是 `OperandWalker(.read_only)`，即只读操作数走查器，不是 glossary
定义的 reader（槽值读取者）。走查器局部量在 6 个文件里叫 `walker`，只有 `BodyPipeline.zig` 和
`BodyPrologue.zig` 叫 `reader`；`BodyPrologue` 同一文件里 `reader` 还指 AIR reader 指令
（`refuseSpillRewrite(reader: Air.Inst.Index, ...)`、`for (readers.items) |reader|`）。

**误读**：`grep reader` 会把“操作数走查器”和“槽值读取者”混在一起；`BodyPrologue.auditUses` 里
`var reader: RefReader` 与 `refuseSpillRewrite(reader: Air.Inst.Index)` 的同名不同义最明显。

**建议**：两个局部量改成 `walker`（与 `AirChecks`／`AllocStorage`／`EmittedBody`／`SlotLayout`／
`Operands` 一致）。`RefReader` 类型名本身可保留，但在 `glossary.md` 的 reader 行补一句：
“`RefReader` 是只读操作数走查器，不是本行的 reader；走查器局部量叫 `walker`。”
若日后仍觉得类型名冲突，再评估 `RefReader` → `RefScanner`；按 §8.9，类型名有 `Ref` 限定且模块
`Operands` 已限定角色，先不动。

**影响面**：`BodyPipeline.zig` 2 行、`BodyPrologue.zig` 2 行；`RefReader` 若改，另加 6 个文件的
别名与 `docs/discussions/2026-11-23-z-lowering-architecture.md`。

### `SlotLoads.insertSlotLoads` 的 `slot` 参数 → `spec`；`SlotReadSummary` 的 “read insertion” → “load insertion”

**现状**：`SlotReadSpec` 的字段是 `def`／`ty`／`ptr`／`write`／`availability`／`unshared`，是“一个
来源的存储与可用性描述”，不是存储槽号；`insertSlotLoads` 的参数却叫 `slot`。`conventions.md` §8.3
的 `_slot` 后缀专指帧/存储槽，`slot` 也是 `FrameLayout` 的版式单元。`SlotReadSummary` 的 doc 写
“What one slot's read insertion came to”，而 glossary 的规范词是 “load insertion”。

**误读**：`insertSlotLoads(slot: SlotReadSpec, ...)` 让调用者以为传的是槽号或 `u32`；`read insertion`
让读者以为插入的是 read 而不是 load。`BodyPrologue.rewriteParamReaders` 的局部量
`const insertion = try engine.insertSlotLoads(...)` 又把这个 summary 叫成“插入动作”，
`insertion.load`／`insertion.reason` 读起来像动作的字段。

**建议**：参数 `slot` → `spec`（或 `source`）；`SlotReadSummary` doc 改成 “What one slot's load
insertion came to”；局部量 `insertion` → `outcome`（与 `PreheaderOutcome` 同词）。
`SlotReadSpec`／`SlotReadSummary` 类型名可暂留；若一并改，建议 `SlotSource`／`SlotLoadOutcome`，
但 `SlotSource` 与 `FrameSlotSource` 有新碰撞风险，需再评估。

**影响面**：`SlotLoads.zig`（参数与 doc）、`BodyPrologue.zig`（局部量）、`docs/maintenance.md` 的
`SlotReadSpec` 行（若改类型名）。

### `task_defs` → `task_insts`

**现状**：`BodyPipeline.lowerZTaskInst` 用 `BodyTree.collectTaggedMembers(..., .z_task, ...)` 收集的是
`.z_task` 指令，循环变量也是 `inst`；同类的收集列表叫 `alloc_insts`、`ret_ptr_insts`。

**误读**：在 z 方言里 “task 定义” 很容易读成 `@spawn` 的 root zfn 或 task 声明，而不是 `@task()`
对应的 `.z_task` 指令。

**建议**：`task_insts`（或 `z_task_insts`）。`spill_defs` 保持：那里确实是值定义。

**影响面**：`BodyPipeline.zig` 4 行。纯改名。

### `place*` 动词的两种动作（需要决策）

**现状**：`place*` 在 lowering 里承担两种动作：

- 决定存储放哪：`placeLoopSwitchOperands`、`placeValueContainers`、`placeCallResults`、
  `placeResumeValues`、`placeSpilledValues`；
- 把读接到它的值上（铺 load 或零宽单值）：`placeReads`、`placeCallResultReads`、
  `placeContainerReads`、`placeYieldReads`、`placeDirectYieldReads`、`placeGroupedYieldReads`、
  `placeZeroWidthReads`。

`place` 的名词义在 glossary 里已定为“地址表达式”（`DeliveryPlace`／`compileDeliveryPlace`／
`replayDeliveryPlace`），`placement` 定为“存储分类”，`insertion` 定为“load 插在哪”。`place*` 的
动词义没有写进 §8.4 的动词表。同一条读服务路径还有 `SlotLoads.installGroupedLoads`：
`insertSlotLoads` 分组后调它逐组铺 load 并重定向组员；`install` 与 `insert` 也是同一动作的两个动词。
若决定拆动词，这一处一并考虑。

**误读**：`placeCallResults` 与 `placeCallResultReads` 是最小对照：前者决定结果放哪，后者铺读回 load。
读者可能把后者当成“给结果选放置”，或把前者当成“插入结果投递”。`placeValueContainers` 与
`placeContainerReads` 同理。

**建议**：两条路，需要用户裁定：

1. **保留现名**，在 `conventions.md` §8.4 增加一行：`place<值>` = 决定放置，`place<…>Reads` =
   把读接到它这次的值上（load 或零宽单值）；并说明这是动词，不与名词 `place` 混用。
2. **拆动词**：放置决定保留 `place*`；读服务改成 `serve*Reads` 或 `insert*Loads`。但 `placeReads`
   是 glossary 与 `maintenance.md` 的锚点，且零宽路径可能不产生 load，`insert*Loads` 不是统一替换，
   改名要连同讨论档与 open-issues 一起改。

按 §8.9，先给出现有拼法消除误读的写法，再决定是否改名；本文不预设改名。

**影响面**：源码若改名，`SlotLayout.zig`、`BodyPrologue.zig`、`SlotLoads.zig`；文档 `maintenance.md`、
`glossary.md`、`open-issues.md`、讨论档。

### 计数命名：`LoadSummary.uses/loads`、`PlanTables.delivery_uses/all_reads`、`user_count`

**现状**：`LoadSummary.uses`／`loads` 是计数（reader 数／load 数），没有 `_count`；`PlanTables` 的
`delivery_uses`／`all_reads` 也是计数；`BodyPipeline.splitBodyParams` 的 `user_count` 是“用户参数
个数”，而 `user` 在本 pass 的别处指 AIR 使用指令。

**误读**：`uses` 在 glossary 的 def/use/user 行是“操作数出现次数”，但日志 `uses` 数的是 reader：
users index 对一条指令内重复的同一个 def 只记一个 user（`EmissionOrder.build` 的去重），所以
`x + x` 是 1 个 reader、2 次操作数出现，而当时的 `register-value-load: uses=...` 报 1。读者若按
 Glossary 的 `use` 去算那个比值，会得到错的分母。当前树已把该日志 key 改成 `readers=`，并在
 `glossary.md`／`failure-handling.md` 写明它是 reader 数；本段保留旧拼写作为审阅水线的记录。
`user_count` 则容易被读成“定义有多少个 user”。

**建议**：

- 日志 key `uses`／`loads` 保持（measurement contract；`failure-handling.md` 与门都依赖它），但在
  `glossary.md` 的 def/use/user 行或 reader 行加一句：“日志 `uses` 数 reader（每个 user 一次），
  不是操作数出现次数；`x+x` 的 `uses` 是 1。”
- 源码字段/局部量按 §8.3 用 `_count`：`LoadSummary.use_count`／`load_count`（日志仍打印
  `uses`/`loads`），`PlanTables.delivery_reader_count`／`all_reader_count`。
- `user_count` → `user_param_count`（`Sema.zig` 已有同拼法，且与 `user_param_insts` 同族）。

**现行**：源码字段是 `LoadSummary.reader_count`／`load_count`，日志 key 是 `readers`／`loads`。字段数的是 reader（每个 user 一次），不是 use 边；上列 `use_count`／`uses` 是本段审阅水线的旧拼写，保留作 old→new 记录。

**影响面**：`SlotLoads.zig`、`BodyPrologue.zig`（日志实参）、`PlanTables.zig`、`BodyPipeline.zig`；
日志 schema 不改。若决定改日志 key，则 gate/工具/`failure-handling.md` 同批改，属于另一个决策。

### 小项

- `UsersIndex`：`add` 用 `index`，`Cursor.next` 用 `def_index`，同一量两种拼法；按 §8.3 统一
  `def_idx`（`SuspensionGraph` 测试的 `def_index` 循环变量同样）。
- 文档：`docs/discussions/2026-11-28-frame-slot-load-sharing.md` 第 79／148 行的 `per-user load`
  应作 `per-reader load`（同文其余处、`failure-handling.md`、`maintenance.md` 都用 per-reader）；
  `docs/closed-issues.md` 的 `per-user` 同理。
- `SlotLoads` 模块 doc：“which uses are readers” 应作 “which users are readers”（use 是边，不是
  持有它的指令）。

## 核对后保留的拼法

- `UsersIndex`、`EmissionOrder.build`、`Operands.walk`、`SpillAnalysis.analyze`、`AllocStorage.Flow`
  里的 `def`／`user`／`user_cursor`：一致；`def` 是产生值的指令，`user` 是持有 use 的指令。
- `SlotLoads`／`BodyPrologue` 的 `reader(s)`／`groupReaders`／`isEmittedRead`／`redirectRead`：
  角色一致；`isEmittedRead` 保留（它是“这个 user 是否执行一次发射出来的读”的谓词，glossary 与
  `maintenance.md` 已锚定）。
- `load` 族：`appendLoad`、`LoadAnchor`、`LoadAnchorKind`、`LoadSummary`、`insertSlotLoads`、
  `*-load` 事件一致；日志 `uses/loads` 的 `uses` 是 reader 计数，按上文保留。
- `placement`／`location`：`AllocStorage.Placement`、`SlotLayout.Placement`、
  `PlacementAudit.Placement`、`*-placement:` 与 `callResultLocation`／`result_location` 一致。
- `place` 名词：`DeliveryPlace`／`compileDeliveryPlace`／`replayDeliveryPlace` 是地址表达式，保留。
- 日志 `use_inst`／`use_tag`／`use_pos`：`failure-handling.md` 明确数据流日志字段用 `def`/`use`
  命名、代码用 `user`；保留。
- 非 AIR 角色的 `consumer`：`FrameLayout`／`FlatPlan` 等处的 “consumer” 指表/API 的消费者，
  不是 reader，保留。

## 术语表与规范的缺口

1. `reader` 行：补 `RefReader` 是只读操作数走查器，不是 reader 角色；走查器局部量叫 `walker`。
2. `load insertion` 行：`SlotReadSummary` 的 “read insertion” 与它不一致；要么改注释，要么把
   `SlotRead*` 族一并改名。
3. `def / use / user` 行与 `reader` 行的 `uses` 计数：补一句“日志 `uses` = reader 数（每个 user
   一次），不是操作数出现次数”，并给 `x+x` 的例子。
4. `place` 行：若保留 `place*` 动词，补一句动词的两种对象（值 vs 读）；否则按上文拆动词。
5. 若 `ResultConsumer` 改名，`docs/discussions/2026-11-23-z-lowering-architecture.md` 的
   `ResultConsumer`/`resultConsumerOf` 行同批更新（§8.11 维护纪律）。

以上缺口已按当前树补齐：`reader` 行注明 `ReadOnlyWalker` 不是 reader 角色，`load insertion` 行
区分共享插入与 `serve<reader>Reads`，`def / use / user` 行写明日志 `uses` 数 reader（`x+x` 为 1），
§8.4 的 `place<值>`／`serve<reader>Reads` 两行动词已落地，architecture 卡片已同步。

## 审阅边界与当前状态

- 本文当时没有改源码、日志 key、门或工具；后续落地见“当前归口”。
- 不覆盖上游 Sema／AIR 已有的 `read`/`uses` 拼法（那是上游 API，不是本 pass 的命名选择）。
- 审查期间其他 session 正在改的 `BodyPrologue.zig`／`SlotLoads.zig` 新增代码没有算进当时的读数；
  这批代码里的 `place*Reads` 族已随读服务一并改为 `serve*Reads`。
- 行号与行数保留 2026-12-01 的水线，按 §8.9 不追后续改动；术语、符号与代码引用按当前树维护。
