# z-dialect 待办（open issues）

> 本文件只放两样：**当前 open 的事项**与**当前水线**。
> 已关闭实现的判词写在承载该规则的文档、源码注释与测试里；“不做”的裁定与重开判据在 `closed-issues.md`；
> 语义、窄拒绝与良构条件以 `z-spec.md` 为准；命令、报数口径、取证纪律与测量方法在 `conventions.md`
> （§2 命令，§4 取证）；失败与诊断在 `failure-handling.md`。过程与旧读数用 `git log` 查。

## 1. 当前 open 条目

新症状先登记为条目再动手，写明症状（可复现的命令或用例）、机理（哪张表／哪条边／哪段代码）、
修法、验收（钉子）与回归钉。准入以 `z-spec.md` §5.2 的窄拒绝清单为唯一的语义性拒绝；其余
“只准入 X”按 **NYI** 登记。结果位置与任务字段的良构条件见 `z-spec.md` §1.1、§5.2。

### lowering pass 长尾过程体的拆分点

**症状**：整文件与函数级拆分均已完成。读数 2026-11-27（`source-metrics.py`；long-body 判据是
code > 80 行，位置按当前树）：`lowerZFnBodyInner` 125 / 69 已退出长尾，`SlotLayout.init` 的四组决策
已拆成 `LayoutBuild` 的相位方法（25 / 25，嵌套 0），余下十一条长函数全部判了 no-split：

| 函数 | 位置 | own / code | 标签行 | 嵌套 | 判词 |
|---|---|---|---|---|---|
| `OperandWalker.visit` | `src/z_lowering/Operands.zig:327` | 348 / 274 | 226 | 1 | no-split：payload 形状目录 |
| `AllocStorage.useRole` | `src/z_lowering/AllocStorage.zig:174` | 135 / 103 | 99 | 1 | no-split：tag 角色目录 |
| `Flow.classify` | `src/z_lowering/AllocStorage.zig:454` | 191 / 165 | 41 | 4 | no-split：tag 角色目录 |
| `SpawnSite.decode` | `src/z_lowering/TaskSpawn.zig:193` | 199 / 131 | 3 | 2 | no-split：guard 序列 |
| `expandSpawnOne` | `src/z_lowering/TaskSpawn.zig:463` | 141 / 92 | 0 | 3 | no-split：spawn 发射序 |
| `Emitter.emitBody` | `src/z_lowering/Emitter.zig:828` | 148 / 96 | 28 | 4 | no-split：tag 发射目录 |
| `Emitter.emitChildCall` | `src/z_lowering/Emitter.zig:504` | 118 / 91 | 0 | 1 | no-split：线性发射序 |
| `BodyTree.walkBody` | `src/z_lowering/BodyTree.zig:285` | 132 / 126 | 8 | 3 | no-split：容器种类目录 |
| `EmissionOrder.recordBody` | `src/z_lowering/EmissionOrder.zig:308` | 124 / 109 | 7 | 3 | no-split：容器种类目录 |
| `SuspensionGraph.build` | `src/z_lowering/SuspensionGraph.zig:823` | 190 / 140 | 12 | 5 | no-split：控制流边目录 |
| `TaskHead.resolve` | `src/z_lowering/TaskHead.zig:195` | 109 / 83 | 0 | 2 | no-split：head 字段对表 |

**机理**：`lowerZFnBodyInner` 的 emission 半段已收进 `BodyEmission`，driver 仍按
`layout`→`publish`→`expand`→`prologue`→`emit`→`verify` 的顺序调用，顺序契约不变；方法各自
<80 code。`SlotLayout.init` 现在是同一形状的相位脚本：`appendPreambleSlots`（pc/param 槽）、
`placeLoopSwitchOperands`、`placeValueContainers`、`promoteLocals`、`settleDeliveryPolicy`、
`placeCallResults`、`placeResumeValues`、`placeSpilledValues`、`appendChildSlot`；私有的
`LayoutBuild` 只携带已解析的输入，`init` 的调用顺序就是契约。

**修法（每项一个提交，均为纯重构）**，四处 split 已落地：

- `lowerZFnBodyInner`：emission 半段收进 `BodyEmission`（`src/z_lowering/BodyPipeline.zig`），
  plan 输出仍由 driver 持有并传入，没有 `BodyPlan` bag。
- `SlotLayout.init`：四组决策按决策拆成上列相位方法；`init` 只剩调用序，每个 helper 在 doc 注释里
  写明它消费的前置条件。
- `dominatorIntervals`：按四段纯算法 split。
- `Emitter.emitSwitch`：只读收集段拆成 `collectSwitchPlan`，发射半段原位，
  `dispatch-shape`/`body-containers` 钉子照旧。

**`BodyEmission` 的前置依赖**：无硬前置，已按此结论落地；`emitSwitch` 的只读收集段先落地，
`BodyEmission` 随后。全量验收仍按收尾/里程碑口径（build、`run-tests`、`run-reject`、`gates`、
`perf-baseline`）。

**不拆清单**（十一条长函数不是坏味道，理由随行）：

- `OperandWalker.visit`（`src/z_lowering/Operands.zig:327`）：`Air.Inst.Tag` 的 payload 形状目录，226 行标签、
  25 个 arm；`walk` 门按 arm 与上游 `Liveness.analyzeInst` 逐条对表。要动只动复合 arm
  （`aggregate_init`、`assembly`、`atomic_rmw`、`vector_store_elem`、`shuffle_*`），switch 本身保持
  纯分派。
- `AllocStorage.useRole`（`src/z_lowering/AllocStorage.zig:174`）、`Flow.classify`（`src/z_lowering/AllocStorage.zig:454`）：tag 角色目录；`else => .escape`
  是 `maintenance.md` §1.1 写明的 fail-closed，不是漏写。
- `Emitter.emitBody`（`src/z_lowering/Emitter.zig:828`）：tag 发射目录，由 `tag-placement` 钉住。
- `SpawnSite.decode`（`src/z_lowering/TaskSpawn.zig:193`）：30 条 guard 拒绝，线性可读，拆开反而要跳转。
- `BodyTree.walkBody`（`src/z_lowering/BodyTree.zig:285`）：容器种类目录（`.block`/`.loop`、`.cond_br`、
  `.try`/`.try_cold`、`.try_ptr`/`.try_ptr_cold`、`.switch_br`/`.loop_switch_br`、`.dbg_inline_block`、
  `.z_call`），8 行标签就是容器种类，每个 arm 借子 body 后调 `addBody`；按 arm 拆是 8 个一臂函数。
  `body-containers` 按 arm 对表。
- `EmissionOrder.recordBody`（`src/z_lowering/EmissionOrder.zig:308`）：容器种类目录（`.block`、
  `.dbg_inline_block`、`.loop`、条件分支、try、switch 各一臂），每臂先 `recordMember` 再递归
  `recordBody(child)`；与 `BodyTree.walkBody` 同形，按 arm 拆只是把 switch 摊成一臂一个函数。
- `expandSpawnOne`（`src/z_lowering/TaskSpawn.zig:463`）：spawn 发射相位；decode、head/ctx/frame、
  result operand 已各自成函数，余下是 prologue coverage、回填、first drive 与 splice 的顺序契约。
  拆 splice 需要把 `site`/`head`/`frame`/两条 inst 列表装进上下文结构，随 spawn 主题再动。
- `Emitter.emitChildCall`（`src/z_lowering/Emitter.zig:504`）：线性发射序，嵌套 1；每一步都是按序
  append，抽函数只会把顺序藏起来。
- `SuspensionGraph.build`（`src/z_lowering/SuspensionGraph.zig:823`）：控制流边目录，12 个 arm 对应
  tag；按 arm 拆只是把 switch 摊成 12 个一臂函数，`suspension-graph-arms` 按 arm 对表。
- `TaskHead.resolve`（`src/z_lowering/TaskHead.zig:195`）：head 字段逐条对表（索引常量、字段类型、
  state union 的 variant 顺序），每行一条独立断言；拆开会把同一张 ABI 表摊到多个函数，
  读的人反而要跨函数核对。

**整文件拆分已完成**：`src/z_lowering.zig` 是 53 行门面，内部实现是 `src/z_lowering/*.zig` 的 34 个
模块；`import-boundaries` 守 `foo.zig` + `foo/` 的模块边界，`test-registration` 守门面登记的 `test` 块。
上面各条函数级判词仍然逐条适用。

**判词的分组**：这十一项不能套用同一条判据。`OperandWalker.visit`、`useRole`/`Flow.classify`、
`BodyTree.walkBody`/`EmissionOrder.recordBody`、`SuspensionGraph.build`、`TaskHead.resolve` 是目录
（payload 形状、tag 角色、容器种类、控制流边、head 字段）；`expandSpawnOne` 与 `emitChildCall` 是
spawn/zcall 的发射相位；`SpawnSite.decode` 是线性 guard 序列。目录型按 arm 拆只得到一臂一函数，
各自的钉子按 arm 对表。

**处置（判词与落地状态）**：`BodyEmission`、`SlotLayout.init` 的相位方法、`dominatorIntervals`
与 `emitSwitch` 的 `collectSwitchPlan` 都已 split 落地（读数与门见 §2 水线与 `run-unit.sh`）；
其余十一条 no-split，理由已进上方“不拆清单”。另外四条随各自主题复核：`expandSpawnOne`/
`emitChildCall` 随 spawn/zcall，`SuspensionGraph.build` 随 suspension graph，
`BodyTree.walkBody`/`EmissionOrder.recordBody` 随 body-containers。本条目的 long-body 账 =
十一条 no-split，没有 deferred 项。

**回归钉（按判词取）**：`Emitter.emitSwitch` 的 `dispatch-shape`/`body-containers`；no-split 各项
各自的钉子保留（`BodyTree.walkBody` 的 `body-containers`、`SuspensionGraph.build` 的
`suspension-graph-arms` 与 `SuspendCrossingFixture` 单测、`expandSpawnOne` 的
`run-tests.sh spawn`、`Emitter.emitChildCall` 的 `run-tests.sh zcall` 与
`zcall-frame-transfer`/`zcall-pc-store`/`zcall-tail-cancel`），改动它们时仍按这些钉复验。

**本节的 `文件:行` 是测量产物的随行坐标，不是锚点。** 行号用 `source-metrics.py` 的读数刷新（上文
表的行号取自当前树的该工具输出），而重构会在一日内就把它们全部推走：它们只保证写下时能
定位到那个函数。要重取读数就用工具本身，不要从本节的数字反推行号。函数名才是判词的主语。

**同一工具的 deep-nesting 读数（2026-11-27；不在本条的 long-body 账内）**：
`locateNextExpansionRec`（`src/z_lowering/InstLoc.zig:127`，68/55，6 层）、`locateInstRec`
（`src/z_lowering/InstLoc.zig:215`，63/49，6 层）、`splitBodyParams`（`src/z_lowering/BodyPipeline.zig:60`，
29/27，5 层）、`AirChecks.checkLowered`（`src/z_lowering/AirChecks.zig:127`，77/67，5 层）、
`SuspensionGraph.build`（190/140，5 层）。前两条是同一条容器分派递归的两半（查找与定位各一臂），
`splitBodyParams` 是 `else if` 链，`checkLowered` 是 worklist→member→container 三层再加 switch 臂的
逐臂入队（与 `checkEmitOrder`、`assertBodyShape` 同形，三处各按自己的动作处理臂），
`SuspensionGraph.build` 的边目录本身就有 5 层嵌套。长尾里没有需要压平的读数项。

**验收**：重建 stage3 后，`perf-baseline.md` 的帧／指令读数与 §2 水线相等（指纹会变），
`./work/run-tests.sh`、`./work/run-reject.sh`、`./work/run-unit.sh z_lowering`、`./work/gates.sh`
四条全绿。拆分若改变发射序或放置计数，那是行为改动，不是重构。

**回归钉**：`BodyEmission`（`lowerZFnBodyInner` 的 emission 半段）动 `air-data`、`body-containers`、
`suspension-graph-arms`、`dispatch-shape` 与 `zcall-frame-transfer`、`zcall-pc-store`、
`zcall-tail-cancel`。`assertAllocPlacements` 的拆分保持同一批 abort 报文与同一 walk 顺序，
放置钉子取 `alloc-storage-reach`。

### 普通 spill 的 load 尚未按 segment 共享

**定性**：不是缺陷，是一条**已确认的优化缺口**，排期执行。跨挂起点的 register value 现在按
“每个需要 load 的 crossing user 一条 load”落；`ParamReaders` 的“每个 reader root 一条 load”只服务
形参。两条路共用 `loads_before`/`redirectRead`，差别在分组与锚点证明，不在发射能力。

**排期**：lowering pass 优化队列的下一项，随下一批 lowering pass 改动启动；顺序是“读数与门 →
分组发射 → 审计与验收”，不与语义或拒绝面同批。先有读数，才能证明共享确实发生，也才能把“漏了
一个 use”与“优化了但没人看见”分开。

**现状与机理**：

- `SpillAnalysis.analyze` 只回答“这个 def 要不要帧槽”，不记录 load 的锚点；
- `BodyPrologue.emitSpills` 为每个 spill def 在 prologue 发一次 field pointer、在 def 的发射点发一次
  `store`，然后遍历 users：对每个 `SuspensionGraph.liveAcrossSuspend` 的 user 调 `loadRedirect`；
  后者 `appendLoad`，并以**该 user** 为键把 load 登记进 `loads_before`；
- `Emitter.emitLoadsFor` 在 user 前发出登记给它的 load。于是同一 segment 内 N 个需要 load 的
  crossing user 就是 N 条 load；循环体里的一条 user 每轮执行，load 也每轮执行。users index 对一
  条指令内重复出现的同一个 def 只算一个 user，所以 `x + x` 是 1 条 load、2 次使用，不是 2 条 load。
- `ParamReaders` 是现成的对照：它按 cleanup entry / cycle preheader / prologue 分组，每组一条 load，
  `redirectRead` 全组 reader，并由 `redirectUses`/`auditUses` 证明没有漏掉的 use。spill 路径没有这层
  分组。

**边界（不能简单把 load 提到循环外）**：

- load 必须在 def 的 spill store 之后，且在每个被服务 user 之前的最后一个挂起点之后。把 load 放到
  `zfor` 条件之前（循环 preheader）会让加载出来的 register 值自己跨过条件的 zcall；这个值之后又
  需要帧槽，优化不成立。
- 两个 use 之间若隔了 `@yield`/`zcall`，它们不在同一 segment，不能共用一条 load；分组判据是
  `SuspensionGraph.isSameSegment`（`classifyReadToRead`），不是“同一个 body”。`SlotLayout` 已经用
  这条判据比较容器 reader 的 segment，可以直接沿用。
- 共用 load 的锚点必须支配组内所有 user，且在 store 之后；use 分散在不同分支时，要么选 common
  dominator（`EmissionOrder`/`DefinitionVisibility` 的支配区间），要么退回 per-user load。
- 每轮只有一条 use 时，现状已经是最小值：值必须在挂起之后重新从帧里读，不能省成“循环外一条”。

**落地步骤**：

- 先加读数与牙齿：在现有语料上记录 `spill-load`（def / anchor / uses / loads），并补一个两 use 同
  segment 的正例、一个跨 `@yield`/`zcall` 的负例；读数与门先落地，避免“优化了但没人能看见”。
- 在 `SpillAnalysis`/`BodyPrologue` 之间加一层 `SpillReaders` 式分组（或把 `ParamReaders` 的分组
  抽成共用形状）：收集 crossing user，按 `(segment, common dominator)` 分组，每组在锚点发一条 load，
  组内 user 全部 `redirectRead` 到它；无法证明支配、或组内被挂起点分开的，保留 per-user load。
- 保持 `store_by_def`/slot pointer 不变；锚点 load 必须在 store 之后；支配与 segment 的证明来自
  `EmissionOrder`/`DefinitionVisibility` 与 `SuspensionGraph`。
- 加一个与 `param-load` 同形的审计/读数（例如 `spill-load: def=… anchor=… uses=… loads=…`），否则
  “共享了”和“漏了一个 use”都无法从现有 `register-value-placement` 看出来；现有计数的是放置，不是
  load。
- 门：`placement-reach`/`frame-bytes` 不含 load 计数，共享 load 的读数需要新门或扩展现有门的精确
  计数；语义不变，改动面在 AIR 的 load 数与发射序。

**验收与回归钉**：

- 一个 def 在同一 segment 里有两个 crossing user（两条指令）：现状 AIR 2 条 load，优化后 1 条、
  两处读同一条；
- 负向一例：两个 use 之间夹 `@yield`/`zcall`，必须保持 2 条 load；
- 分支一例：use 分散在不同臂，要么由 common dominator 共享一条，要么各自 load；由支配证明决定，
  不能只看“同一个 body”；
- `run-unit.sh z_lowering`；新门；按改动面取 `run-tests.sh` keyword；收口时全量；
- 若 load 共享不改变帧槽（应当不），`frame-bytes`/`placement-reach` 读数不变；若改变发射序，更新
  对应精确计数与水线。

**现状与代价（为什么值得排期）**：每个需要 load 的 crossing user 一条 frame load，重复 use 的 load
数随 use 数线性增长；换来的是判据只有一条（user × crossing），`loads_before` 的 per-user 映射本身
就是“每个 use 都被覆盖”的证明结构，不需要新的支配/segment 分组分析。参数路径已经证明这条优化可
做，但形参的 store 固定在入口、只写一次；普通 spill 的 def 可以在任意位置，分组证明的面更大。

### `for`/`zfor` 迭代器协议：提案 §9.3 的后续项

**状态**：v1 与 `zfor` 已落地，2026-11-17 的 value/pointer 操作数规则同批落地。本条目只做
跨文档台账入口，不重复判据。普通 `for` 的迭代器协议不在
`docs/z-guide.md`/`docs/z-spec.md` 登记（与 z 方言无关）；可挂起的 `zfor` 是 z 方言循环，
已登记在 `docs/z-guide.md` §4.1 与 `docs/z-spec.md` §1.1/§1.2，设计与重开条件见下文。

- **自举**：`stage1/zig1.wasm` 重建后，`lib/std` 与编译器自身才能使用 `for (iterator)`
  （以及 `zfor`）。
- **操作数规则（2026-11-17 修订）**：只分 **value operand / pointer operand**：
  值操作数（含 `for (it)`、`for (make().it)`、`for (getArray()[0])`、`for (@field(...))`、`for (p.*)`）
  复制进 `iterator_slot`；指针操作数（`*It`/`*const It`，含 `&place`、`p`、返回指针的 call）
  借用 pointee。`for (it)` 是快照，`for (&it)` 是借用；没有值类型 place 拒绝，也不再依赖
  `ForOperandForm`/`operand_is_place`。`Self` 只 load copy，`*Self`/`*const Self` 传
  `iterator_ptr`；`*const` 指针操作数配 `*Self` 报 mutable receiver（不复制 pointee），值操作数
  复制进 mutable 槽，源 const 性不进入接收者。indexable 操作数先按既有值语义处理。
- **操作数 RL（已调研，不采用）**：`for`/`zfor` 操作数没有声明类型，只能给 `.inferred_ptr`；
  匿名 init、显式 `T{...}` 初始化、call、`@as` 都不直写，新增 inferred slot 只移动 store，
  不消除；`Self` 仍每次 copy。入口零拷贝用 typed local + `for (&it)`；将来若追求，先实现
  call result location 与 typed 操作数，再另行评估。源码依据见 v1 §3.3.1。
- **操作数判定**：只看 `typeOf(operand)`：非指针 -> value，复制进 `iterator_slot`；指向迭代器的
  指针 -> pointer，借用。不按 AST place 判定、不追踪来源；实现仍只接受指向迭代器值的指针。
  见 v1 §3.2。
- **zfor（可挂起 `next`）**：普通 `for` 拒绝 zfn `next` 并提示 `zfor`；反方向 `zfor` 只接受
  zfn `next`。用户裁定 2026-11-17 采用 `zfor` 作为 z 方言的循环形式，设计与判据见
  `docs/discussions/2026-11-17-zfn-iterator-next.md`。`deinit` 不进协议：资源拥有型迭代器写
  显式块作用域 + `defer`，取消由站点 cleanup 执行。zfn 内的普通 `next` 仍由
  `tests/iterator-zfn-suspend.zig` 覆盖。
- **反例注解门禁**：`annot`/`dup` 同读 `work/log/run-reject` 与 `work/log/run-iterator-reject`；
  侧套件反例用同一套 `// error:` / `// note:` 注解钉住报文。
- **§8.2 重开项**：zip/多迭代器/`!?T`/完整存储判据仍不在 v1。

**验收**：逐项按提案 §9.3 的判据；本条目不改变当前 v1 语义。**回归钉**：提案 §9.3 列出的
`tests-probe/iterator{,-reject}/`（19/18 例）、`tests/zfor-*.zig`／`tests-reject/rej-zfor-*.zig`
（14/17 例）、`tests/iterator-zfn-suspend.zig`、`zfor-pointer-operand-cross-suspend` 的
`placement-reach` 放置读数与对应套件入口。

### lowering pass 模块边界与 API 组织复审（余项记录）

**来源**：2026-11-20 按 `docs/conventions.md` §2.2 对 `src/z_lowering/*.zig` 的只读盘点；可落地的
修正已落到源码与门（`PlanTables` 类型 doc、`SpillRecord` 的 record 语义与 `resetPreservingSlots`
的结构化重置、跨文件 token 的 `pub` 与调用方类型注解、`FailureChannel` 的 `@ptrCast` 布局 pin、
users 索引收归 `EmissionOrder` 与 spill 分析拆到 `SpillAnalysis`），下面只留未排期的判断。

**余项（记录，不排期）**：

- 低优先级命名／归属疑点经判断不值得单独改动：`AirChecks` 的 snapshot 事务、`AirWriter.logAllocStore`
  的 `*Sema` 形参、`FrameLayout` 的文件头、`Diagnostics` 对 `BodyTree.max_body_nesting` 的反向
  依赖、`Failure.Internal.Check` 的自由文本。
- 容器下降的多处复制按 `body-containers`／`walk`／`suspension-graph-arms` 门维护，不合并；
  `SlotLayout` 与 `FrameLayout` 的术语边界已在 `glossary.md` 的两行里，不因文件名相似合并。

**验收**：余项均不改变语义；任何触及放置归属的改动按放置类回归钉取
`call-result-placement`／`locals-placement`／`frame-bytes`／`placement-reach`，并重测
`run-unit.sh z_lowering`。

### 存量语料的内存回收（`tests/` 已收口）

**现状（2026-11-27 读数）**：`tests/` 718 例、`tests-probe/` 92 个源文件（14 例 run-probe
语料 + 手工夹具）、`tests-bug/` 为空（不含 `tests/lib/`）。`tests/` 的 659 例持有 `Heap`
并在退出时检查；706 例 `@spawn` 中 704 例显式 `free`／`settle_and_free`，余下 2 例是 OOM
用例（spawn 预期失败，不产生任务可释放），12 例没有 `spawn`。仍直接持有 GPA 的 41 例中只有
3 例检查 `deinit`，其余按需转 `Heap`，属于回收面余量。`tests-probe/` 的 14 例 run-probe 语料
已同步回收：`tests-probe/lib` symlink 到 `../tests/lib`，探针直接 import 同一个 `Heap`
（`defer deinit` 在任务 `defer free` 之前声明，因此最后执行），task 逐个 `free`；余下 6 例
spawn 没有 `free`、2 例旧 GPA 没有 `deinit`，都是 `multi-module-context/`／
`cross-module-inline/`／`cross-targets/` 的手工测量或交叉编译夹具，不进 `run-probe.sh`。
`tests-bug/` 中的 `void` caller 直投 ICE 转正到 `tests/zcall-void-caller-local-store.zig`
时已按用例纪律持有 `Heap` 并释放任务句柄。

短进程让泄漏不可见，代价是语料从不执行 `free`／`deinit` 这两条路径，那里的 lowering 缺陷没有
用例能报。持有 `Heap` 的用例都在退出时检查，泄漏会打印分配栈并让该例失败；直接持有 GPA 的
用例仍有不检查 `deinit` 的余量，见现状。

**为什么不能一次机械替换**：`task.free` 在 Debug 下断言 `state == .done or .canceled`
（`lib/std/ztask.zig`），defer 只在用例保证终态时成立。迁移时分拣：567 例的每一次 `@resume`
都在 `while (… == .yielded)` 里（循环只在终态退出，可以安全 defer）；其余 138 例按显式
resume 序列、取消路径或立即 `.done` 逐例处理；其中没有用户驱动循环、只需清理停放句柄的用例
统一改用 `tests/lib/task.zig` 的 `settle_and_free`，它在释放前先取消并驱动到终态；带语义化
resume 值的少数用例保留自己的驱动序列。句柄存进结构体、数组或 cond/switch 分支的例子按各自
的写入点回收。OOM 用例的 spawn 从未成功，不产生任务可释放。

**验收**：全量矩阵 718/718；在持有 `Heap` 的用例里抽掉任一用例的 `free`，`Heap.deinit`
会报出该 `@spawn` 的分配栈并失败。`spawn-align-request` 用自定义计数分配器，它的 `free`
走同一个分配器（并复用头里保存的长度与对齐），不受 `Heap` 的泄漏检查覆盖。`tests-probe/`
与 `tests-bug/` 不进 `run-tests.sh`，其回收另排。

## 2. 当前水线（唯一基准）

指纹 `234f4620ac1c2858b6b2e7c35307bdd1f7c6b78b4b52e34e40d745b1f914ec43`
（`cat build/stage3/.source-stamp`；内容指纹，`LC_ALL=C`，跨机可比）。

本指纹上的读数（2026-11-27）：`./work/build.sh` **BUILD OK**（增量）。Debug 批量口径：
全量 `./work/run-tests.sh` **718/718 PASS**；`./work/run-reject.sh` **123/123 REJECT**；
`./work/suites/run-iterator.sh` **19/19 PASS**；`./work/suites/run-iterator-reject.sh`
**18/18 REJECT**；`./work/run-unit.sh` **120/120**（`z_lowering` 过滤 **71/71**）；
`./work/gates.sh` **pass=48 red=0 skip=0 (total=48)**；牙齿 `./work/tools/gates/sweep-gate-teeth.sh`
**138/138**；形状矩阵 `./work/run-shape.sh` **156/156 PASS**。

发布档（stage3 固定 Debug，`ZIG_CO_ZFLAGS` 加在测试程序上）：本指纹未复跑。发布档读数所在的
指纹 `b8c6c7959de166c4345c3b81f4217e03f423ce0c3a390606515895561b297a61` 的读数为
ReleaseSafe 全量 **716/716 PASS**、ReleaseFast 全量 **715/716**（唯一
`resume-after-done-panics` 是用例头标注的 safety-only 形状）、ReleaseSmall 全量 **715/716**
（同一 safety-only 用例）；三档的 iterator 均为 **19/19 PASS**。两份拒绝语料只在 Debug 跑过；
发布档不隐含本指纹或拒绝组通过。

门的全集是 `./work/gates.sh --list` 的声明顺序，数量以
`grep -cE '^[[:space:]]*gate ' work/gates.sh` 为准，本指纹是 48：`teeth` 与两条 IR 钉
（`zfn-hidden-debug`、`branch-hints`）已改为按需工具、不再在默认集合里；`test-scope` 与
`source-set-rebase` 在集合内。`annot` 与 `dup` 同时读主拒绝语料和 iterator 拒绝语料两份
transcript，缺后者即红。`--quick` 只是迭代档，不计入收口口径。任何文档里引用的门数都只对应
自己那条水线；门集合变了就整套重测后重写本段，不拿旧读数加新增项去算一个总数。

十六例 store-delivery 钉子由门 `placement-reach` 逐例钉住，本指纹上通过：`prologue-stable`／
`global-target`／`global-field`／`param-target`／`param-target-loop`／`derived-field`／
`derived-param-cast`／`threadlocal-target`／`threadlocal-field` 与三条线程投递
（`threadlocal-folded-const`、`threadlocal-cross-thread`、`threadlocal-frozen-arg`）均
**`direct=1`**；目的地底部是 load 的四例退回 caller-side slot——`derived-param-field`
**`direct=0 stack=2`**、`derived-index` **`direct=0 stack=1`**，反向对照 `rewritten-cell`
**`direct=0 stack=2`**、`derived-index-runtime` **`direct=0 stack=1`**。

逐例帧字节、`max_slot_bytes` 与语料级聚合（`call-result-placement`、`frame-bytes`）不在本节的报数口径内：
它们随仪器重取，落在 `perf-baseline.md`。`ZIG_CO_NO_BATCH=1` 同理**不是第二遍水线**（用户裁定 2026-11-09），
只是逐例取证手段。

失败运输口径：拒绝走 `error.ZLoweringFail` + body 边界的 `FailureSink.first`（`refuse` 记录、`absorb` 收下并断言原因在），
`OutOfMemory`／`AnalysisFail` 原样传播；`.failure` 值返回与 `FailureOr(T)` 已退役，判据与门的纪律在
`failure-handling.md` 的“拒绝通道”“回滚边界”与 `work/tools/gates/check-failure-origins.py`。
本指纹的失败分类：`EmittedBody.check` 的重复 `z_label` id、`SpillAnalysis.analyze` 的零宽定义与
`emitChildCall` 的缺 task 类型都走调用链已有的 `Failure`（`.check.emitted_body.label_id_duplicate`、
`.decode.air("spill-zero-width")`、`.decode.air("task-ty")`），失败可回滚并由 body 边界报告定位的
ICE；panic 只留给带不回去的站点，判据在 `failure-handling.md` 的“进程内失败”与“判定流程”。

指纹与读数只代表**该次构建**；改动编译器源码后必须重建并重测（stale 守卫是权威判据），
不拿旧指纹对账。更早的水线与每轮读数在 git 历史里。
