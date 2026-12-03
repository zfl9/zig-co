# `z_lowering` 文件结构与 API／逻辑归属审阅

> 记录日期 2026-12-01。对象：`src/z_lowering.zig`（55 行门面）＋ `src/z_lowering/` 的 36 个内部文件，
> 审阅开始时的读数 21,371 行（36 个内部文件的 `wc -l` 之和；`source-metrics.py` 的 file lines 同值）。
> 性质：**只读审阅与提案**；本文没有改任何源码、日志 key、门或工具。
>
> 判据：`conventions.md` §7（门面与内部目录、内部文件命名、依赖方向）、`glossary.md`（术语）、
> `maintenance.md` §1.0（文件职责与依赖契约）。命名细则（`def`／`use`／`reader`／`place`）另见
> `2026-12-01-naming-review-def-use-read-place.md`，本文不重复；两份记录同批读，覆盖面互补。
>
> 方法：逐文件读模块 doc、公开声明与调用点；`@import` 依赖图与声明面由 `work/tools/source-ast` 的索引生成；
> 规模、函数体与嵌套用 `work/tools/instruments/source-metrics.py`；结构门（`pub-visibility`、
> `unused-decls`、`source-layout`、`import-boundaries`、`test-registration`、`test-scope`、
> `body-containers`、`walk`、`air-data`、`role-coverage`、`tag-placement`、`terminator-arms`、
> `suspension-graph-arms`、`failure-origins`、`log-schema`、`zir-lockstep`、`source-set-rebase`、
> `borrows`、`view-liveness`、`glossary`、`source-doc-refs`）在审阅开始时的 clean tree 上全绿。
> 也就是说：下面没有一条是门能看见的漂移，全部是**归属与可读性**判断。
>
> 行号与行数会随并行改动漂移；`BodyPrologue.zig`、`Emitter.zig`、`PlanTables.zig` 在审阅期间有未提交改动，
> 本文以符号名为主语。读数水线是审阅开始时的树，不追那批改动。

## 当前归口（实现后的树）

本文下半部分是 2026-12-01 的只读审阅快照，读数保留当时的水线。当前树按以下归口实现：
`AirView` 只读，`AirWriter` 独占原地写与 body 追加；`FrameSignature.zig` 持有 spawn 展开的重建证明；
`PlanTables` 拥有投递表、目标与 store 准入，`Delivery` 只编译可重放的 place；`LoweredTry.zig`
持有 try 替身的类型、表与生产者，`PlanSession` 仍负责跨重建保留；`AirSnapshot` 随事务留在
`BodyPipeline`，`AirChecks` 只做提交前自检。本文件环已消失。

§5 的文档缺口也已补齐：architecture 卡片集含 `SlotLoads`／`OriginMarks`／`LoweredTry`／
`FrameSignature`，maintenance §1.0 的依赖段记录了单向的 `PlanTables → Delivery` 与装配层的
`FrameSignature`，glossary 有 `origin mark`／`loop-switch delivery` 词条，dispatch 行说明
`switch_dispatch` 是 loop switch 的 tag。§3 与 §7 中的“建议／优先级”是当时的判断，当前状态以
本节与“落地状态”节为准。

## 结论

1. **文件集合基本正确，没有需要合并的文件。** 36 个文件基本各自一个概念（例外是 `Delivery` 的“准入 + place
   代数”与 `AirChecks` 的“回滚 + 检查”，分别见 3.3／3.7）；19 个自引用类型与文件名逐字相同，
   其余 17 个是 namespace（§7 允许）；没有死声明（`unused-decls` 绿），没有多余 `pub`（`pub-visibility` 绿）。
2. **需要动的边界有五个**，按“收益／代价”排：
   - **AirView 与 AirWriter 的写入口分裂**：`setMainBody` 在 AirWriter，`setBlockBody`、
     `appendBodyWords`、`setTag`、`setPayload`、`dataPtrOf` 在 AirView。文件名与模块 doc 承诺
     “view／read”，实际是读写混合；而 AIR 变更本来已有唯一归口 AirWriter。
   - **FrameSignature 的归属**：它定义在 SlotLayout，却由 BodyPipeline 在 spawn 展开后调用，并让
     SlotLayout `@import` TaskSpawn。这是整个 pass 里**唯一一条从布局层指向装配层的边**，也是
     maintenance §1.0 的依赖段没有记录的一条。
   - **Delivery 与 PlanTables 的环**：pass 内唯一的文件环。环可以消除；即使保留，也要先统一
     `StoreDeliveryAdmission` doc 里“private to the module that owns the step table”与
     “step table 在 PlanTables”之间的自相矛盾。
   - **spawn 的 root frame 被写成 child frame**：`resolveRootFrameType`、`child-frame-not-registered`、
     `child_pc_*`、`(task, child frame, result)` 与 glossary 的 root／child 定义冲突。
   - **`dispatch` 一名两义**：glossary 的 dispatch 是 entry 的 pc 派发；
     `PlanTables.loop_switch_delivery`／`PlanTables.loopSwitchAcceptsCalleeResult` 指的是
     `switch_dispatch`（loop switch）的槽。
3. **可选拆分两项**：`LoweredTry.lower` 与替身类型的三处所有权分散；`AirChecks`
   里的 `AirSnapshot` 与文件名／模块 doc 不符。**不建议合并任何文件**，理由逐条列在“不拆、不并”节。
4. **文档缺口三项**：architecture 文档的逐文件卡片缺 `SlotLoads`／`OriginMarks`；maintenance §1.0
   的依赖段缺 `SlotLayout → TaskSpawn`；glossary 没有 `origin mark` 与 `loop-switch delivery` 的词条。
5. **不要给 `src/z_lowering/` 加子目录。** `work/tools/lib/lowering_sources.py` 的 `pass_paths` 是
   平铺 `*.zig` glob；加子目录会让新文件静默掉出所有“读整个 pass 源码”的门。详见最后一节。

---

## 1. 当前树形（按流水线层）

行数是审阅开始时的读数；`SlotLoads` 与 `OriginMarks` 是 architecture 文档（2026-11-23 水线，34 文件／17,729 行）
之后加入的两个文件，卡片集还没跟上。

| 层 | 文件（行数） | 该层的一句话 |
|---|---|---|
| 叶子 | `FailureChannel` 577、`AirView` 467、`AirWriter` 454、`TypeFacts` 103、`TagSets` 230、`InstTable` 126、`UsersIndex` 127、`SpillRecord` 68、`SpliceTables` 133、`OriginMarks` 93 | 失败／断言、AIR 访问、类型问答、tag 集合、稠密表、splice 表、发射位置标记 |
| 读取 | `Operands` 1226、`BodyTree` 645 | 操作数走查（含载荷窗口）、体树扫描 |
| 记录 | `FlatPlan` 174、`EmissionOrder` 769、`SuspensionGraph` 2034、`SpillAnalysis` 170、`PlanSession` 270 | 标签、发射序与 users 索引、CFG 与跨挂起分类、spill 集合、一次规划会话 |
| 布局 | `FrameLayout` 771、`CallSite` 223、`PlanTables` 630、`Delivery` 531、`SlotLayout` 859、`AllocStorage` 857、`SlotLoads` 976 | 帧结构、站点记录、计划表、投递准入、槽决策、alloc 存储判决、load 分组与插入 |
| 发射 | `BodyPrologue` 750、`Emitter` 1275 | 序言重写与读回放置、平坦发射 |
| 验证 | `EmittedBody` 1463、`PlacementAudit` 665、`AirChecks` 468 | 发射后自检、放置账、回滚与预提交 AIR 自检 |
| 装配 | `BodyPipeline` 852、`TaskDrive` 583、`TaskSpawn` 923、`TaskHead` 661、`InstLoc` 716、`Diagnostics` 241、`Pass` 261 | 九相位脚本、drive／spawn／task ABI、定位写回、诊断、入口 |

fan-in（被其余文件 `@import` 的次数）的前几名是 `FailureChannel` 33、`AirView` 24、`BodyTree` 11、
`TypeFacts` 11、`AirWriter` 11、`Operands` 10、`EmissionOrder` 9、`TagSets` 9。这个形状与
architecture 文档的判断一致：`FailureChannel` 与 `AirView` 是两个真正的基础层，其余是各自的领域模块。
高 fan-in 不是问题；**fan-in 高且语义混杂**才是，而这两个文件各自只有一个主题。

## 2. 逐文件判定

判定只回答“名字／API／逻辑归属是否合理”，不回答“函数长短”。长函数与深嵌套的既有裁定见
`closed-issues.md` 的“拆分 lowering pass 的长函数与深层嵌套”行，本文不以长度为拆分理由。

| 文件 | 名字与内容 | API／逻辑归属 | 判定 |
|---|---|---|---|
| `FailureChannel` | 失败类型、`FailureSink`、断言原语、日志 scope、六个 origin helper | 33 个文件依赖；不诊断成文、不回滚、不做 spawn 拒绝 | 保留 |
| `AirView` | 读（`of`／`tagOf`／`dataOf`／窗口）、body 句柄、**4 个原地写 + `appendBodyWords`** | 名字说 view，实际读写混合；`setMainBody` 又在 AirWriter | 搬迁写入口（见 3.1） |
| `AirWriter` | append 工厂、`setMainBody`、`StoreContext` | 名字说 writer；body 写有一半在 AirView | 接收写入口（见 3.1） |
| `TypeFacts` | 一值类型、参数是否需要槽、自然指针、推断错误集 | 叶子；11 文件依赖 | 保留 |
| `TagSets` | tag 集合（容器／挂起点／非寄存器／无发射／无读取等）+ comptime 审计 | 叶子；集合的唯一权威 | 保留 |
| `InstTable` | 稠密指令索引表（`no_value` 哨兵） | 叶子；6 文件依赖 | 保留 |
| `UsersIndex` | def→users 反向边与游标 | 叶子；**实例**归 `EmissionOrder` | 保留 |
| `SpillRecord` | 跨挂起寄存器值记录 | 叶子；4 文件共享（会话／序言／账本／分析） | 保留 |
| `SpliceTables` | `LoadsBefore` 与 `StoreByDef` 两张表 | 叶子；prologue 写、emitter 读 | 保留 |
| `OriginMarks` | 发射位置 → AIR 指令的 mark 表 | 叶子；emitter 写、`EmittedBody` 读 | 保留；glossary 补词条 |
| `Operands` | 操作数走查、载荷窗口、`DefinitionVisibility` | 读取层；唯一走查实现 | 保留（长表已裁定） |
| `BodyTree` | 体树扫描与体表 | 读取层；体结构的唯一权威 | 保留 |
| `FlatPlan` | 标签、续点／序号、`lowered_try_of`、`missed_refs` | 记录层；替身类型与表现在归 `LoweredTry`，生产者也在那里 | 已拆分（见 3.6） |
| `EmissionOrder` | 发射序、成员链、`users`、`branches_of`、spawn 首驱集合 | 记录层；每个表都以发射序为键 | 保留 |
| `SuspensionGraph` | 发射序 CFG、挂起位集、四态交叉分类、查询缓存 | 记录层；约 1200 行生产代码 + 约 800 行测试与夹具 | 保留（见 4） |
| `SpillAnalysis` | 跨挂起寄存器值集合 | 记录层；单消费者 `PlanSession` | 保留 |
| `PlanSession` | 体树／计划／序／图／spill 的会话 | 记录层与布局层之间的桥；重建时保留替身与槽号 | 保留 |
| `FrameLayout` | 帧数据结构、组秩、对齐、序言发射原语 | 布局层；24 个 `pub` 是真的跨文件使用 | 保留 |
| `CallSite` | 一个 `z_call` 的解码记录 + 参数区写入 | 布局层；`appendUserParamStores` 也写 spawn 的 root frame | 术语修正（见 3.4） |
| `PlanTables` | 站点、投递目标、投递步骤、alloc／yield／cancel 表 | 布局层；字段集合本身就是表集合 | 搬运准入（见 3.3） |
| `Delivery` | 可重放的投递 place 代数 | 布局层；只被 `PlanTables` 单向依赖 | 已拆分（见 3.3） |
| `SlotLayout` | 帧槽决策、五张栈表、`ChildSlot` | 布局层；不再 import 装配层 | 已搬出证明（见 3.2） |
| `AllocStorage` | `State`／`UseRole`／`Flow`／`Placement`／`PromotionReason` | 布局层；两张大表是同一个论证，已裁定不拆 | 保留 |
| `SlotLoads` | reader 分组、preheader、entry／cleanup 锚点、load 安装 | 布局层与发射层之间；8 个 `pub` 只被 `BodyPrologue` 调用 | 保留 |
| `BodyPrologue` | 序言重写 + 四个 `place*Reads` 相位（共六个公开相位） | 发射层；执行已下的判决，不改判据 | 保留；`place` 动词见命名审查 |
| `Emitter` | 平坦发射、`emitChildCall`、switch、出口尾 | 发射层；只读计划表与槽表 | 保留 |
| `EmittedBody` | 提交前自检 + dominator 区间 + 图边对拍 | 验证层；单 owner，内部算法不单独成文件（见 4） | 保留 |
| `PlacementAudit` | 七个放置事件的账与两半对账 | 验证层；单消费者 `BodyPipeline` | 保留 |
| `AirChecks` | `checkLowered`／`assertLowered`／`checkEmitOrder` | 验证层；回滚在 `BodyPipeline` | 已归位（见 3.7） |
| `BodyPipeline` | 九相位脚本、`BodyEmission`、`AirSnapshot`、参数拆分 | 装配层；相位顺序是内容 | 替身已拆出（见 3.6） |
| `TaskDrive` | `@resume`／`@cancel` 展开 | 装配层；drive 原语 | 保留 |
| `TaskSpawn` | `@spawn` 解码与展开 | 装配层；root frame 被叫成 child frame | 术语修正（见 3.4） |
| `TaskHead` | task ABI、按名解析字段、终态序列 | ABI 叶子；16 个 `pub` 是真实的跨文件接口 | 保留 |
| `InstLoc` | 指令定位与写回 | 装配层；只回答“在哪、怎么改” | 保留 |
| `Diagnostics` | 失败成文与 unlowered 措辞 | 装配层；单消费者 `Pass`，但这是主题分离而非错位（见 4） | 保留 |
| `Pass` | 计数、分类、分派、终局报告 | 装配层；只做入口 | 保留 |

## 3. 需要动的边界

### 3.1 AirView 与 AirWriter：写入口按“原地／追加”分裂，而不是按“读／写”分裂

**现状。** `AirView` 的模块 doc 是 “AIR view and body reader”，`of` 的 doc 也写 “Read-only AIR view”；
但它同时导出：

- `dataPtrOf`：`*Air.Inst.Data`（可变指针，`InstLoc` 与 `BodyPipeline` 直接写）；
- `setTag`、`setPayload`：原地改写；
- `appendBodyWords`、`setBlockBody`：把成员表写进 `air_extra`。

对照 `AirWriter`：它的 `setMainBody` 调 `AirWriter.appendBodyWords`。也就是说，“把 owner 的 body 指向一张成员表”
这一个操作，主 body 的入口在 AirWriter，容器 body 的入口在 AirView；两个入口是同一件事的两半。

**误读。** 一个读者要回答“谁写 AIR”时必须同时打开两个文件，而 §7.1 的借用纪律正是以“读入口”与
“写入口”为边界写的。`AirView` 的 doc 让他以为这里只有读；`AirWriter` 的 doc 让他以为所有写都在这里。
这正是“名字给出错误结论”的形状，而不是长度问题。

**建议。** 把下面五个声明移到 `AirWriter`，`AirView` 只保留读、窗口、`BodyRef`／`BodyCursor`、
`childrenOf`、`fieldPtrOf`、`bodyRefFromSlice`：

- `dataPtrOf`（以及基于它的 `setTag`、`setPayload`、`setBlockBody`、`appendBodyWords`）。

`AirWriter.setMainBody` 改为调用本文件的 `appendBodyWords`；`AirView` 不再有写函数。
迁移后 `AirWriter` 是 AIR 变更的唯一归口，`AirView` 才真正是“读入口”。

**影响面。** 五个声明的调用者（`InstLoc`、`BodyPipeline`、`TaskDrive`、`TaskHead`）**已经全部 import
`AirWriter`**，所以没有一条新依赖边，也没有环：`AirWriter → AirView` 保持单向。
门不钉这些符号的文件位置：`body-containers` 读的是 `childrenOf`／`emitBody`／`recordBody`／
`TagSets.body_container`，`air-data` 读的是 `InstSchema.rows`、walker 的 arm 与上游声明，都不读 `setTag`／`setPayload`
的位置；迁移时保持 `setPayload` 的 tag switch 内容不变即可。文档同批改：`maintenance.md` §1.0 的
`AirView` 行、architecture 文档的 `AirView`／`AirWriter` 卡片。`AirView.of` 的 “Read-only AIR view”
说的是 view 对象，不用改。

**判定点。** 如果不想动 `AirView` 的名字，最低成本的替代是把模块 doc 改成
“AIR table access: reads and in-place rewrites”，并在 `setMainBody` 旁注明容器 body 的写入口在
`AirView`；但写入口仍然分裂，读者仍要记两个位置。建议采用迁移。

### 3.2 FrameSignature：跨相位证明放在 SlotLayout，把布局层拉向装配层

**现状。** `SlotLayout` 里有一个约 215 行的 `pub const FrameSignature`：`capture` 从 `PlanSession`
拷出 AIR 长度、pc 类型、挂起表、spill 表；`assertMatches` 在 spawn 展开、plan 重建之后比较这些表，
并扫描展开追加的指令与 `TaskSpawn.expand` 报告的原位改写索引。它是**相位 8（expand）的证明**，
调用点在 `BodyPipeline`；`SlotLayout` 自己从不调用它。

`assertMatches` 里有一处 `TaskSpawn.isExpansionInst`，因此 `SlotLayout` 顶部 `@import("./TaskSpawn.zig")`。
按依赖方向（`maintenance.md` §1.0 的层序；`TaskHead` 虽然按阅读顺序排在装配，依赖是叶子，不算），这是整个
pass **唯一**一条布局层 import 装配模块的边：`TaskSpawn` 自己 import `AirChecks`、`InstLoc`、`FrameLayout`、
`CallSite`，所以 `SlotLayout` 的依赖闭包现在包含装配层的定位与回滚工具。

**误读。** maintenance §1.0 的依赖段把 `SlotLayout` 归在布局层，没有记这条边；一个读者按层序读，
会在 `SlotLayout` 里突然遇到 `TaskSpawn`。更实际的风险是下一步：`TaskSpawn` 若需要问一个槽的放置
（例如新增一种展开后的读回放置），它 import `SlotLayout` 就形成环；今天没成环只是因为证明放在
`SlotLayout` 一侧。

**建议。** 把 `FrameSignature` 整体搬出 `SlotLayout`，成为 `FrameSignature.zig`（或放进 `TaskSpawn`，
如果不想加文件）：

- 新文件持有 `capture`／`deinit`／`assertMatches`／`MatchInputs`／`UseCheck`；
- 它 import `PlanSession`、`EmissionOrder`、`SuspensionGraph`、`SlotLayout`（只为
  `alloc_stack`／`call_result_stack`／`value_container_stack`／`yield_direct` 四个“off-frame”集合）、
  `TaskSpawn`（`isExpansionInst`）；
- `SlotLayout` 删掉 `FrameSignature` 与 `TaskSpawn` import（约 640 行，回到纯布局）；
- `BodyPipeline` 改为 import 新文件；它本来就 import `SlotLayout` 取 `ChildSlot`，不新增方向；
- 新文件加进门面的 test 注册块（`test-registration` 要求每个内部文件被门面 import）。

这条搬迁不产生环：`FrameSignature → SlotLayout` 且 `FrameSignature → TaskSpawn`；`SlotLayout` 与
`TaskSpawn` 都不 import `FrameSignature`。搬完后 `SlotLayout` 的 `pub` 面只剩 `ChildSlot`／`init`／
`deinit`（以及内部 `Placement`），`FrameSignature` 的名字与“重建证明”一一对应。

**影响面。** `SlotLayout`、`BodyPipeline`、`src/z_lowering.zig` 的 test 块；文档
`maintenance.md` §1.0（`SlotLayout` 行与依赖段）、architecture 文档的九相位表与 `SlotLayout` 卡片。
门不钉 `FrameSignature` 的位置（`grep` 只在 docs 中出现），不需要改门。

**判定点。** 唯一反对理由是“证明与它读的槽表同文件”。但证明读的是**四个集合**，不是布局算法；
而且它真正的输入是 `PlanSession`（capture 只收 session），放在布局层反而让它看起来像布局的一部分。
建议搬出。

### 3.3 Delivery 与 PlanTables：唯一的文件环，且 doc 自己说了相反的归属原则

**现状。** `Delivery` import `PlanTables`（`StoreDeliveryAdmission` 持有 `*PlanTables`，`settleStoreDeliveries`、
`compileStoreDestination`、`compileDeliveryPlace` 都收 `*PlanTables`）；`PlanTables` import `Delivery`
（`CallResultTarget`、`DeliveryStep`、`targetAcceptsCalleeResult`、`loopSwitchAcceptsCalleeResult`）。
这是 pass 内唯一的文件环；architecture 文档与 maintenance §1.0 已裁定为“同一张记录的两半”。

但 `Delivery` 里 `StoreDeliveryAdmission` 的 doc 写的是：

> The store-delivery admission, private to the module that owns the step table.

`delivery_steps` 是 `PlanTables` 的字段，所以这句 doc 自己说准入应在 `PlanTables` 一侧。它现在却在
`Delivery` 一侧，并且为了读 `call_result_target`、`store_filled`、`call_result_frame_requests`、
`alloc_frame`、`alloc_insts`、`param_entry_load`、`delivery_steps` 七个表而反向 import。
这不是“两半”的自然形状：**准入是表操作，place 代数是纯计算**。

**误读。** 一个读者要在两文件之间来回确认“谁写 `store_filled`、谁读 `call_result_frame_requests`”，
而 doc 一边说“准入在表主人处”，一边把准入放在另一端；改准入时会先改错文件。

**建议（两条路，按成本排）。**

1. **搬迁准入到 PlanTables（推荐，两个文件，不加文件）。** 把
   `CallResultTarget`、`StoreDelivery`、`StoreDestinationOrigin`、`StoreDeliveryAdmission`、
   `settleStoreDeliveries`、`compileStoreDestination`、`paramSlotField`、`storeAcceptsCalleeResult`、
   `targetAcceptsCalleeResult`、`loopSwitchAcceptsCalleeResult` 移到 `PlanTables`；
   `Delivery` 只留 `DeliveryPlace`／`DeliveryRoot`／`DeliveryStep`／`compileDeliveryPlace` 与常量地址的
   可重放性判定。`compileDeliveryPlace` 需要两张表：`delivery_steps`（追加）与 `alloc_frame`（判断
   `alloc` 根），改成窄参数（`steps: *std.ArrayListUnmanaged(DeliveryStep)`、
   `alloc_frame: *const std.AutoHashMapUnmanaged(Air.Inst.Index, u32)`）即可，不再 import `PlanTables`。
   结果：`PlanTables → Delivery` 单向，环消失；`SlotLayout` 调 `PlanTables.settleStoreDeliveries`；
   `StoreDeliveryAdmission` 的 doc 变成事实。
2. **保留环，拆出 place 代数（三个文件）。** 把 `DeliveryPlace`／`DeliveryRoot`／`DeliveryStep` 与
   `compileDeliveryPlace` 移到 `DeliveryPlace.zig`（叶子，只 import 上游与 `AirView`）；`Delivery` 只做准入。
   这样 `PlanTables → Delivery → DeliveryPlace`，环同样消失，但多一个文件，且 `Delivery` 的名字仍要
   重新解释。

**影响面。** `Delivery.zig`、`PlanTables.zig`、`SlotLayout.zig`、`Emitter.zig`（`CallResultTarget` 的来源换成
`PlanTables`）；文档 `maintenance.md` §1.0 的“一对”段、architecture 文档 §1／§3.3／`Delivery` 与
`PlanTables` 卡片、glossary 的“结果位置”行（锚点函数名 `compileStoreDestination`／`replayDeliveryPlace`
不变）。`placement-reach` 门读测试与日志，不读符号位置；不需要改门。

**判定点。** 若维持“同一张记录的两半”的裁定，最低限度要把 `StoreDeliveryAdmission` 的 doc 改成
“the module that owns the admission tables”并把 `PlanTables` 与 `Delivery` 的职责段写成对称的两句；
但环仍在，读者仍要同时打开两个文件。建议采纳第 1 条。

### 3.4 spawn 的 root frame 被写成 child frame

**现状。** `TaskSpawn` 里这些名字描述的是 `@spawn` 目标函数的帧：

- `resolveRootFrameType`（返回 `zfn_frame_types` 里的 root frame 类型）；
- 拒绝 token `"child-frame-not-registered"`；
- 局部量 `child_pc_ty`／`child_pc_zero`／`child_pc_ptr`；
- 注释 `the ABI's triple (task, child frame, result)`。

`CallSite.appendUserParamStores` 的 doc 也说 “Both paths that build a child frame -- the spawn expansion and
the emitter's pre-call setup”。

**误读。** glossary 明确区分：`@spawn` 的目标帧是 **root frame**（尾随 task head），`zcall` 的 callee 帧才是
**child frame**（内联在 caller 帧的 `child` 槽）；task 之间没有父子关系。把 root frame 叫 child frame 会让
读者以为 spawn 创建了父任务、或以为 `SlotLayout.ChildSlot` 也服务 spawn，而实际上 `SlotLayout.ChildSlot`
只服务 zcall 站点。用户可见的拒绝 token 也带着这个错误名词。

**建议。** 在 `TaskSpawn` 内把这组名字统一到 root frame：

- `resolveRootFrameType` → `resolveRootFrameType`（或 `resolveSpawnFrameType`）；
- `"child-frame-not-registered"` → `"root-frame-not-registered"`；
- `child_pc_*` → `root_pc_*` 或 `frame_pc_*`（该函数已经在 spawn frame 的语境里，`frame_` 足够）；
- 注释改为 `(task, frame, result)` 或 `(task, root frame, result)`。

`CallSite.appendUserParamStores` 的 doc 改为：它写“帧的参数区”，两条调用路径分别是 spawn 的 root frame
与 emitter 的 child frame。函数本身不需要搬家：它的参数是 `frame_ptr_ref` 与 `CallArg`，对两种帧都成立；
`CallSite` 已经 import `FrameLayout`，没有新的依赖问题。

**影响面。** `TaskSpawn.zig`（约 8 处，含注释与局部量）、`CallSite.zig`（1 处 doc）；当前没有测试或日志 schema 钉
`child-frame-not-registered`（`grep` 只命中源码与 `work/tmp` 的旧拷贝），改名不需要动门。
文档：glossary 的 root／child 行已经是正确的，不需要改；architecture 文档的 `TaskSpawn` 卡片补一句
“root frame”即可。

**判定点。** 这是术语项的优先级最高的一条：它改变的是“这个帧是谁”的语义，而不是风格。

### 3.5 `dispatch` 一名两义

**现状。** glossary 的 `dispatch（派发）` 专指 entry 的 `[pc load, switch]` 动态分派；
`FrameLayout.emitEntryDispatch` 与 `Emitter.emitSwitchDispatch` 也按这个分工命名。但同一 pass 里还有：

- `PlanTables.loop_switch_delivery`：调用结果落到 `switch_dispatch` 的 loop-switch 槽；
- `loopSwitchAcceptsCalleeResult`：判断 `switch_dispatch` 的操作数类型；
- `ResultReader` 的 `.dispatch` 变体（命名审查已建议把类型改成 `ResultReader`）。

**误读。** 读者按 glossary 把 `dispatch` 读成 entry 的 pc 派发，会以为 `loop_switch_delivery` 与 pc 表有关，
而它实际是 `switch_dispatch`（源码 `switch` 的 loop 形式）的槽；`loopSwitchAcceptsCalleeResult` 的
“dispatch”也不是 `emitEntryDispatch` 的那个 dispatch。`switch_dispatch` 是上游 AIR tag，tag 名本身
已经足够精确，缩成 `dispatch` 才产生了第二义。

**建议。** 把“loop switch 的槽”这一族统一到 `loop_switch`：

- `PlanTables.loop_switch_delivery` → `loop_switch_delivery`；
- `loopSwitchAcceptsCalleeResult` 留在 `PlanTables`；
- `ResultReader` 的 `.dispatch` 变体 → `.loop_switch`（与命名审查同批；两处都改时不要分两次提交）；
- 注释 `dispatch-fed result` → `loop-switch-fed result`。

保留 `switch_dispatch`（上游 tag）、`emitEntryDispatch`（entry pc 派发）、`emitSwitchDispatch`（源码
`switch` 的 loop 槽发射）三个名字；它们各自的对象不同。这样 glossary 的 dispatch 只剩一个义。

**影响面。** `PlanTables.zig`、`Delivery.zig`、`SlotLayout.zig`、`Emitter.zig`（字段读取）、
`PlacementAudit.zig`（如引用）；无日志 key、无测试断言；文档同批改 glossary 的 `dispatch` 行
（注明 `switch_dispatch` 是 loop switch 的 tag，不叫 dispatch）与命名审查记录。纯改名。

### 3.6 替身归位：`LoweredTry.lower` 与 `LoweredTry` 的所有权

**现状。** 一个 `lowered try` 替身（`{flag_inst, payload_inst}`）有五个面分布在四个文件：

- **类型**：`LoweredTry.StandIn`；
- **表**：`FlatPlan.lowered_try_of`；
- **生产者**：`LoweredTry.lower`（首次增长、重指消费者、`relinkArg`、`findPayloadRefIn` 盲区检查）；
- **跨重建的保留者**：`PlanSession.resetPlanPreservingTries`；
- **消费者**：`EmissionOrder.lowered_try_of`（借用）与 `InstLoc`（定位替身）。

`FlatPlan` 的模块 doc 已经承认“Try provenance is the exception: `lowered_try_of` is owned by the session
and adopted here”；`PlanSession.build` 用 `FlatPlan.build(sema, body_tree, &plan.lowered_try_of)` 把旧表
作为参数传回。一个读者要改替身的生命周期，必须同时读 `FlatPlan`（类型／表）、`PlanSession`（保留）、
`BodyPipeline`（生产）三个文件；而 `BodyPipeline` 的模块 doc 只有“Body pipeline”，替身生产的 97 行
混在九相位脚本中间。

**建议（可选）。** 新增 `LoweredTry.zig`，把类型、表、生产者、保留动作收在一起：

- `pub const StandIn = struct { flag_inst: Air.Inst.Index, payload_inst: Air.Inst.Index };`
- `pub const Table = std.AutoHashMapUnmanaged(Air.Inst.Index, StandIn);`
- `pub fn lower(session: *PlanSession, tables: *PlanTables) FailureChannel.Error!void`（即今天的
  `LoweredTry.lower`；`tables` 是可变指针，因为重指后要经 `call_site_of.getPtr(user).relinkArg(...)` 同步站点拷贝）。

`PlanSession.resetPlanPreservingTries` **留在 PlanSession**：它重置的是整个 `FlatPlan`（类型、表、`missed_refs`
都在里面），不是这张表；新文件只拥有类型、表与生产者。`FlatPlan.lowered_try_of` 的类型改成
`LoweredTry.Table`；`FlatPlan.build` 的“接管旧表”签名不变；`EmissionOrder` 从 `LoweredTry` 取 `StandIn`；
`BodyPipeline` 调 `LoweredTry.lower`。`Operands.findPayloadRefIn` 留在 `Operands`（它是操作数窗口查询，
不随生产者搬）。

**收益。** 首次增长这一相位有了名字；替身的类型、表与生产者只在一个文件里；`BodyPipeline` 回到相位脚本
（约 −110 行）；`FlatPlan` 不再定义一个自己只负责保存的类型。

**成本。** 第 37 个文件 + 门面注册 + 文档（architecture 文档的相位 3 段与 `FlatPlan`／`BodyPipeline` 卡片、
maintenance §1.0 的 `FlatPlan` 行、glossary 的 lowered try 行）。`suspension-graph-arms` 门读的是两个
`lowered_try_of` **字段名**（`FlatPlan.lowered_try_of` 与 `EmissionOrder.lowered_try_of`），本提案只换
字段类型与生产者，字段名不变，门不受影响；没有门钉 `LoweredTry.lower` 的位置。

**判定点。** `closed-issues.md` 的“长函数不拆”只按长度判；本项不是长度，而是“一个表的类型、生产者、
保留者分散在三个文件，且 `FlatPlan` 的 doc 自己说它只是 adopted”。如果认为这个分散可接受，最低成本
的做法是在 `FlatPlan.lowered_try_of` 的 doc 与 `LoweredTry.lower` 的 doc 之间互指（今天只有 `FlatPlan` 一侧
说了 session 所有权）。建议至少补互指；是否拆由用户定。

### 3.7 可选搬迁：`AirChecks` 里的 `AirSnapshot` 与文件名不符

**现状。** `AirChecks` 的模块 doc 是 “Self-verification asserts in the lowering pass”，但它先定义
`AirSnapshot`（`capture`／`restore`，约 118 行，含 `QueuedBody`），然后才是 `checkLowered`／`assertLowered`／
`checkEmitOrder`。`AirSnapshot` 的唯一使用者是 `BodyPipeline.lowerZFnBody`（事务边界），而 `AirChecks`
的另外两个入口一个给 `BodyPipeline`、一个给 `Pass`。回滚是**变异**（restore 是 pass 里唯一的长度缩减），
不是 check。

**误读。** 要查“失败如何回滚”的读者不会先打开 `AirChecks`；反过来，打开 `AirChecks` 找“检查”的读者
会先遇到一段回滚机制。`AirSnapshot` 的 doc 本身写得很清楚，但它与文件名的承诺不一致。

**建议（低成本优先）。**

1. 模块 doc 改成 “AIR rollback and self-verification”，并在 `AirSnapshot` 上方保留“回滚边界”段；
   `AirChecks` 的名字可以解释为“AIR 完整性的检查（含失败时的回滚前提）”。这是零风险项。
2. 如果要做结构修正：把 `AirSnapshot`／`QueuedBody` 移到 `BodyPipeline`（事务的 owner），或独立成
   `AirSnapshot.zig`。按 §7“只被一个 owner 使用的小类型留在 owner 文件”这条，移进 `BodyPipeline` 更符合
   规则；但 `BodyPipeline` 已有 852 行，且 `AirSnapshot` 的 doc 引用了 `dropFrameKeys`（也在
   `BodyPipeline`），合在一起反而让事务与回滚同文件。两个方向都成立，因此列为可选。

**影响面。** `AirChecks.zig`、`BodyPipeline.zig`（若搬）；architecture 文档的 `AirChecks` 卡片、
maintenance §1.0 的 `AirChecks` 行。无门钉位置。

## 4. 不拆、不并的清单

这一节是为了避免“看起来能合并”的猜测被再次提出。每条给出现在分开的理由。

- **`SpillAnalysis` 与 `SpillRecord` 不合并。** `SpillRecord` 是叶子，被会话／序言／账本／分析四个文件共享；
  `SpillAnalysis` 依赖 `EmissionOrder`／`SuspensionGraph`／`UsersIndex`。合并会让四个消费者都拖上记录层
  与图。记录与分析的分工在 `SpillRecord` 的 doc 里已写成契约。
- **`Diagnostics` 不并入 `Pass`，也不并入 `FailureChannel`。** 它只有一个消费者（`Pass` 的终局报告），
  但它是“措辞”这一主题（shape 与 internal 两族永不共用措辞）；并入 `Pass` 会把入口的分派与诊断文本混在一起，
  并入 `FailureChannel` 会把 `Sema`／`BodyTree` 拖进 33 个依赖失败词表的文件。单消费者是“报告只发生一次”
  的结果，不是错位。
- **`AirChecks` 与 `EmittedBody` 不合并。** 前者是提交前的 AIR 表完整性与回滚，后者是发射后体的语义自检
  （支配、槽对齐、出口对、图边对拍）；失败通道与调用点都不同。合并会让“哪一层在检查什么”消失。
- **`InstTable`／`UsersIndex`／`OriginMarks` 不合并成“Tables”。** 三个都是按指令索引的稠密表，但一个是值表
  （`no_value` 哨兵）、一个是反向边 + 游标、一个是 mark → position 解析；各有自己的写侧不变量。合并成
  一个 namespace 只会得到一个“什么都能放”的表文件。
- **`SpliceTables` 不并入 `BodyPrologue` 或 `Emitter`。** 它由 prologue 写、emitter 读，两张表的契约
  （`LoadsBefore.add` 追加、`StoreByDef.set` 拒绝同 def 的第二个 store）属于表类型；并入任一侧都会让另一侧
  反向 import 或复制契约。
- **`TypeFacts` 不并入 `AirView`。** 前者回答 Sema 类型问题（不读 AIR），后者读 AIR；合并会把“类型问题”
  塞进“AIR 读入口”，并让 11 个 import `TypeFacts` 的文件多一个 AIR 依赖。
- **`FlatPlan` 与 `EmissionOrder` 不合并。** 标签是名字（body 0 = label 0、续点标签），发射序是位置；
  `FlatPlan.build` 的顺序不是发射序，两者故意不互相依赖。
- **`CallSite` 与 `TaskSpawn` 不合并。** `zcall` 站点与 `@spawn` 站点是两类记录；共享的只有 `CallArg`
  与参数区写入，这不足以合并两个解码器。
- **`TaskDrive` 与 `TaskSpawn` 不合并。** `@resume`／`@cancel` 的 drive 原语与 `@spawn` 的 head／frame／
  首驱是两组相位；它们共享 `TaskHead`，不共享控制流。
- **`SlotLayout` 与 `FrameLayout` 不合并。** 前者决定“哪个值占哪个槽”，后者是帧的数据结构与序言原语；
  `FrameLayout` 有 8 个外部消费者，合并会把放置判据塞进所有人都会 import 的帧结构。
- **`AirView` 与 `AirWriter` 不合并。** 合并会把读入口变成写入口，`view-liveness`／`borrows` 两门赖以
  成立的“读视图必须重建”边界就消失了；本条只主张按 3.1 修正写入口的分裂，不主张合并。
- **`SuspensionGraph` 不按“图／查询缓存／四态分类／测试夹具”拆。** 查询缓存是图的私有状态
  （`cache`、`cut`、`resume_reachable`），拆出去只能靠公开内部字段或 friend 模块；四态分类是图上的查询，
  与建图共享 `pos_of`／`resume_of`／`cut_rows`。测试夹具与参考实现（`SuspendCrossingFixture`、`reference*`、
  `unknownAnswer`）约 800 行，但它们与 23 个 test 块同文件，拆出去只会让“对照实现”离开它的对照对象。
  文件大是测试占的，不是生产代码占的。
- **`EmittedBody` 不把 dominator 区间拆成 `Dominators.zig`。** 它是 `EmittedBody` 单一 owner 的内部算法
  （`dominatorIntervals`／`dfsPostorder`／`buildPredecessors`／`computeImmediateDominators`／
  `writeDominatorIntervals`），按 §7“只被一个 owner 使用的小类型留在 owner 文件”这条，留在 owner 是对的；
  `EmittedBody` 只有 4 个 `pub`，拆出去会让一个 200 行的算法获得一个与 pass 无关的公开面。
- **`Operands`／`AllocStorage`／`SuspensionGraph`／`BodyTree.walkBody`／`EmissionOrder.recordBody`／
  `TaskHead.resolve` 不按长度拆。** `closed-issues.md` 的“拆分 lowering pass 的长函数与深层嵌套”行已裁定：
  这些是 tag 目录、发射相位或线性 guard 序列，拆开只把同一张表摊到多个函数。本文不以长度为拆分理由。

## 5. 文档缺口

1. **architecture 文档的逐文件卡片缺两个文件（已补）。** `docs/discussions/2026-11-23-z-lowering-architecture.md`
   的 §9.1 卡片集已补 `SlotLoads.zig` 与 `OriginMarks.zig`，连同拆分后新增的 `LoweredTry.zig`／
   `FrameSignature.zig`。两者的边界仍按当时的判断记录：前者是分组与发射引擎，后者是 emitter 写、
   `EmittedBody` 读的归属表。读数是 2026-11-23 的水线（34 文件／17,729 行），按 §8.9 不把旧读数
   改写成今天的数字。
2. **`maintenance.md` §1.0 的依赖段缺 `SlotLayout → TaskSpawn`。** 这是唯一一条向上边；要么按 3.2 搬走
   `FrameSignature` 后它自然消失，要么在依赖段明确记下“布局层为重建证明 import 装配层”的理由。
3. **glossary 缺两个词条（已补）。** `origin mark` 行以 `OriginMarks.Table.at`／
   `EmittedBody.assertGraphEdges`／`OriginMarks.no_origin` 为锚点；`loop-switch delivery` 行以
   `PlanTables.loop_switch_delivery`／`ResultReader.loop_switch`／`loopSwitchAcceptsCalleeResult`
   为锚点。glossary 的 `dispatch（派发）` 行也已写明：`switch_dispatch` 是 loop switch 的 AIR tag，
   不叫 dispatch；`emitSwitchDispatch` 发射的是它，不是 entry 的 pc 派发。
4. **`maintenance.md` §1.0 的 `AirView` 行与 3.1 的迁移同批改**；若只做 doc 修正，则把行文改成
   “AIR 读入口 + 原地写原语”。
5. **命名审查与本文的交叉项（已同批落地）**：`ResultConsumer → ResultReader` 与 `dispatch →
   loop_switch` 改的是同一批字段与注释；命名审查的 `place*Reads → serve*Reads` 决策与本文
   `BodyPrologue`／`SlotLoads` 行的判定同批落在源码、§8.4 与 `maintenance.md`，两者不冲突。

## 6. 不要给 `src/z_lowering/` 加子目录

当前 36 个文件平铺是**工具链契约**，不只是风格：

- `work/tools/lib/lowering_sources.py` 的 `pass_paths` 是 `sorted(directory.glob("*.zig"))`；
- 所有“读整个 pass 源码”的门（`source-metrics`、`tidy-zig-layout`、`pub-visibility`、
  `role-coverage`、`failure-origins`、`glossary`、`source-set-rebase`、`source-doc-refs` 等）
  都经这份 `pass_paths` 取文件；
- 加子目录会让新文件**静默**掉出这些门：门仍然绿，文件没被读。这与 §2.2 的“静默漏检”是同一类失效。

如果将来真要分层（例如 `air/`、`plan/`、`layout/`、`emit/`、`verify/`），第一步是改 `pass_paths` 支持递归
并给每道门加“文件数 = 目录实际文件数”的对账，第二步才是搬文件；在那之前，新增文件放在 `src/z_lowering/`
顶层，并加进门面的 test 注册块。按当前规模（36 文件／21k 行）没有搬的必要。

## 7. 落地状态

下表的顺序是当时的优先级（按“读者会误读什么”与“改动代价”排，不按行数）；当前各项均已落地：

| 当时的边界 | 当前状态 |
|---|---|
| spawn 的 root frame 术语（3.4） | `resolveRootFrameType`／`root-frame-not-registered`／`root_pc_*` 与 `(task, frame, result)` 已就位 |
| `AirView`／`AirWriter` 写入口（3.1） | 五个写入口归 `AirWriter`，`AirView` 只读；无新依赖边 |
| `dispatch` 一名两义（3.5） | `loop_switch_delivery`／`ResultReader.loop_switch`／`loopSwitchAcceptsCalleeResult` 已就位；glossary 只剩 entry pc 派发一个 dispatch 义 |
| `FrameSignature` 搬出 `SlotLayout`（3.2） | 独立 `FrameSignature.zig`；`SlotLayout` 不再向上 import 装配层 |
| `Delivery`／`PlanTables` 环（3.3） | 准入与目标归 `PlanTables`，`Delivery` 只编译 place；`PlanTables → Delivery` 单向 |
| `AirChecks` 的 `AirSnapshot`（3.7） | 随事务留在 `BodyPipeline`，`AirChecks` 只做提交前自检 |
| 替身拆分（3.6） | `LoweredTry` 持有类型、表与生产者，`PlanSession` 保留跨重建的表 |
| 文档缺口（5） | architecture 卡片、maintenance 依赖段、glossary 三个词条与交叉引用已补齐 |

这些改动都是归属/术语，不改运行期语义；按 `conventions.md` §2.2.1，落地时跑形状门与
`placement-reach`，逻辑重的部分仍应走工具与门。

## 8. 审阅边界与当前状态

- 本文当时没有改源码、日志 key、门或工具；后续落地见“当前归口”与“落地状态”。
- 并行 session 在 `BodyPrologue.zig`／`Emitter.zig`／`PlanTables.zig` 的未提交改动没有算进读数；
  行数是审阅开始时的水线，符号名是主语。
- 本文不覆盖命名审查已记录的 `def`／`use`／`reader`／`place`／`appendWithLoads` 等条目；两份记录互为补充，
  不互相替代。
- “文件还能更小”不是拆分理由；`closed-issues.md` 的长函数裁定仍然有效，本文只在“所有权分散”
  或“名字与内容不符”时提出拆分。
