# placement 家族的所有权现状：谁已经有 `Placement`，谁还只有两张 map

> 记录日期 2026-11-13；对照 stage3 指纹 `fed6f1acb5…` 那一版 `src/z_lowering/`。
> **哪几节按当前树维护**：§1 的对照表与 §3 各条目后的状态词跟着代码走；§0 的结论与 §3 第 1–3 条
> 的问题陈述保留记录当日的形状，它们落地后的样子写在 §4。
> 本文是**只读调研记录**，只作参考、**不作判据**；语义权威是 `docs/z-spec.md` §3.1，
> 现行机制在所有者的源码注释里，纪律与命名在 `docs/conventions.md`，待办在 `docs/open-issues.md`。
> 放置家族的分类、计数口径与零宽边界仍以
> `docs/discussions/2026-11-04-placement-family.md` 为准；跨挂起判据本身以
> `docs/discussions/2026-11-09-cfg-reachability-placement.md` §4 为准。本文只回答一个问题：
> 那五条按需提升路径里，**哪一条已经收进一个带类型答案的命名空间，其余四条离它有多远**。

## 0. 结论

`LocalAddress` 那种收拢目前只有 `alloc` 局部一条做到了：它有自己的 `Placement` union 与
`PromotionReason` 闭集，`SlotLayout` 用一个穷尽 `switch` 消费它。**其余四条（`zcall` 结果、
value container、`@yield` resume 值、SSA spill）共享的分类器是一条，但共享的“决策答案”不是**：
它们的答案是散在 `PlanTables`、`SlotLayout`、`SpillRecord` 三个 struct 里的八张表的
`contains`/`get` 组合，没有一处类型说“这四条是同一个家族”。

因此“整理逻辑”有必要，但要分开两件事：

* **不该动**：分类器 `SuspensionGraph.classifySuspendCrossing`。它已经是单一来源，四条值路径与
  `alloc` 都直接调它，重复的只有前置的 reader 过滤与日志行。
* **值得整理**：把“一个值被放到哪里”从“两张表谁 `contains` 谁”提升成一个有所有者的答案
  （`direct` / `stack` / `frame`），让五类放置的表成为该答案的实例，让 `PlacementCounts.report`
  按它分类累加，而不是手写五遍字节和。

收益主要在可读性与可扩展性，**不在正确性**：今天的实现没有因为这份不统一而错值或漏提升。

## 1. 五条路径的现状对照

| 面 | `alloc` 局部 | `zcall` 结果 | value container | `@yield` resume 值 | SSA spill |
|---|---|---|---|---|---|
| 判据 | `LocalAddress.Flow`（地址闭包）→ `decidePlacement` | `PlacementChecks.zInstResultStaysInSegment` | `PlacementChecks.valueContainerStaysInSegment` | **复用** `PlacementChecks.zInstResultStaysInSegment` | `SpillAnalysis.analyze` 内联 |
| 最终分类器 | `classifySuspendCrossing` | 同左 | 同左（锚在投递） | 同左 | `crossesSuspend` |
| 决策答案 | `LocalAddress.Placement`（union）+ `PromotionReason`（闭集） | `ValuePlacement`（union `direct` / `stack` / `frame`），来自 `ValuePlacementDecision.callResult` | 同左，来自 `valueContainer`（`.direct` 那支是 ICE） | 同左，来自 `resumeValue` | `SpillRecord.defs` / `slot_of` / `ty_of`（无决策函数：答案就是计划本身） |
| 决策写在 | `SlotLayout.init` 一段匿名块（`switch (decidePlacement)`） | 同函数 `switch (try ValuePlacementDecision.callResult(…))`，两支各写自己的表 | 同函数 `switch (try ValuePlacementDecision.valueContainer(…))` | 同函数 `switch (ValuePlacementDecision.resumeValue(…))` | `SpillAnalysis.analyze`（集合）+ `SlotLayout.init`（分配） |
| 表的所有者 | `SlotLayout.local_stack` + `PlanTables.local_slot` | `SlotLayout`（stack）+ `PlanTables`（frame/target/dispatch/store_filled） | `SlotLayout`（stack）+ `PlanTables`（frame） | `SlotLayout`（direct）+ `PlanTables`（frame） | `SpillRecord`（两张都在会话里） |
| 发射侧 | `Emitter.emitBody` 的 `contains` 跳过 + `rewriteStorage` 排序言重定向 | `Emitter.callResultLocation` + `placeCallResultReads` | `Emitter.valueContainerPtr` + `placeContainerReads` | `emitYield` / `emitYieldResumeSave` / `placeYieldReads` / `payloadStatePointer` | `BodyPrologue.emitSpills`（store-at-def + load-at-use） |
| 计数事件 | `alloc-placement` | `call-result-placement` | `value-container-placement` | `resume-value-placement` | `register-value-placement` |
| 零宽规则 | **例外**：零宽仍占帧槽（地址可观察） | 无运行期位 → `zero_width_calls`，另走值路径 | 无运行期位 → 不进容器列表 | 无运行期位 → `zero_width_yields` | 进不了 `defs`：`resolveValue` 折叠掉全部消费者 ⇒ 无 reader ⇒ `needs_slot` 恒假，越界由准入断言抓；`total` 只数有运行期位的定义 |
| `direct` 有无 | 无 | 有（`CallResultTarget` 四种投递形状 + `dispatch`） | 无 | 有（`.resuming` payload） | 无（没槽的值不构成放置） |
| 失败通道 | `abortCompilation`（ICE，未落盘/缺状态） | `decodeAirFailure("call-site")` 一族 | `abortCompilation("container slot in neither…")` | `decodeAirFailure("yield-*")` 一族 | `decodeAirFailure("spill-type")` |
| `emitsNothing` 过滤 | 不需要（地址面） | 有 | 有 | 有（复用 zcall 判据） | 有 |

行号（指纹 `fed6f1acb5…` 那一版的读数，只作取证；上表按当前树，重构后新增的类型按名字查）：`SpillRecord` `:6751`、`SuspensionGraph` `:7019`、
`SpillAnalysis.analyze` `:8160`、`LocalAddress` `:8253`、`PlacementChecks.zInstResultStaysInSegment` `:9084`、
`PlacementChecks.valueContainerStaysInSegment` `:9177`、`CallResultTarget` `:9574`、
`targetAcceptsCalleeResult` `:9612`、`callResultLocation` `:9960`、`PlanTables` `:12000`、
`SlotLayout` `:12342`（`init` 的放置段 `:12395–12521`）、`PlacementCounts.report` `:12628`、
`ReadShape` `:12831`（此后由 `ReadSource` 取代）、`emitSpills` `:13412`、`placeReads` `:13483`、
`placeContainerReads` `:13531`、`placeCallResultReads` `:13556`、`placeYieldReads` `:13588`。

## 2. 已经统一的部分（不用再动）

* **一张 def-use 图**：`buildUsersIndex` 建 `UsersIndex`（操作数反向边）；走不出来的指令与
  `missed_refs` 在放置前拒绝整个 body。容器另需 `EmissionOrder.branches_of` 补投递边——
  `UsersIndex` 看不见 `br → block_inst` 这条目标边，这是投递与读的语义差，不是缺陷。
* **一条判据**：定义侧是 `classifySuspendCrossing`，读/读侧是 `classifyReadToRead`。`local`
  （`Flow.noteCrossesSuspend`）、`z_inst`（`PlacementChecks.zInstResultStaysInSegment`）、`container`
  （`PlacementChecks.valueContainerStaysInSegment`；无投递时退 `isSameSegment`，走读/读侧）、`spill`
  （`SpillAnalysis.analyze` / `emitSpills`）四个调用点；`FrameSignature.assertMatches` 在 spawn 展开后
  用同一个定义侧查询复验 off-frame 值。
* **一套 segment 语义，两侧各自的起算规则**：定义侧 `availabilityPoint`（定义在挂起点上从续点
  起活）、`own_suspend_bit`（自己那次挂起不算）、`cut_rows`（绕回定义的路径不送旧值）；读/读侧
  从读本身起算，不剪回边、不扣自身 suspend bit（读不产生新值）。
* **一个审计**：`assertLocalPlacements`（栈籍局部的最终体复验）。

`docs/maintenance.md` §1.3 与旧讨论档里“五条路径共用一条判据”在**分类器**这一层成立；
前置的 reader 过滤从来不在它的射程内。

## 3. 实质不统一的地方

1. **“最小存储”这个判据在五处各写一遍，只有一处有名字。** `alloc` 得到
   `LocalAddress.Placement`；其余四条得到的是“两张表谁 `contains` 谁”。`locals-placement`
   的聚合（`PlacementCounts.report`）因此成了这五类放置的唯一权威表达——它用约两百行
   `if/else` 累加字节，改一条规则必须同时改那里的分支。
2. **决策散在 `SlotLayout.init` 的三段匿名块里。** loop-switch、容器、alloc、投递、yield 依次
   写 `layout.*_stack.put` 与 `frame.appendLocalSlot`。只有 alloc 那段是
   `switch (decidePlacement)`，看起来像“唯一有判据函数”的一条，其余读起来像顺手 put。
3. **`direct` 没有名字。** call result 的 direct 是
   `call_result_target.count() + dispatch_delivery.count()` 两表相加；resume direct 是
   `yield_direct`。三种表形状（`void` / `Air.Inst.Index` alloca / `Air.Inst.Index` dispatch /
   `u32` slot）混在 `SlotLayout`、`PlanTables`、`SpillRecord` 三个 struct 里。
4. ~~**零宽四条形状四种写法，理由分散。**~~ —— **已裁定：不是缺陷**（`c617a2b0`）。四条不是同一个
   决策的四种写法，而是四个发生在不同位置的排除：零宽 local 进帧（地址就是值）；零宽 zcall /
   yield 走 `placeZeroWidthReads` + `zero_width_*`（指令仍然驱动或停泊，只有值不再是存储）；零宽
   容器被 `hasRuntimeBits` 跳过；零宽 spill 则根本进不了 `SpillRecord.defs`（`resolveValue` 折叠掉
   全部消费者 ⇒ 没有 reader ⇒ `needs_slot` 恒假）。所以 `ZeroWidthOrigin` 只剩两个来源
   （`container` / `z_inst`）：零宽 spill 分支已删，不变量由 `SpillAnalysis.analyze` 准入处的断言钉住。
5. ~~**`emitsNothing` 过滤在五站点不一致**~~ —— **已落地**。`PlacementChecks.zInstResultStaysInSegment` 与
   `PlacementChecks.valueContainerStaysInSegment` 现在也先问它，六个站点对“什么是一个 reader”给出同一个集合。
   同一处还修掉了兜底的越权：`PlacementChecks.valueContainerStaysInSegment` 的“读之间互相比”那段注释写着
   前提（容器没有投递写入），代码却没写成条件，于是在有投递的容器上也跑，并用 `reads.items[0]`
   这个任意读当锚覆盖投递的答案。加守卫后全语料逐字段 Δ0。
6. ~~**`live-across-suspend: kind=…` 四个生产者各手写一份。**~~ —— **已落地**（`233c8e1b`）。
   `liveAcrossSuspend` 是唯一的 reporter，四种 kind 走同一次 `back_edge` 判断与同一条日志，`local`
   那份也不再嵌在 `noteCrossesSuspend` 里。
7. ~~**`ReadShape` 枚举泄漏了同一份家族清单的一部分。**~~ —— **已落地**（`3bc669c8`）。`ReadShape`
   已由 `ReadSource` 取代：它按类型区分“有槽 / 无槽”，`ZeroWidthOrigin` 只剩两个来源
   （`container` / `z_inst`，token `container-reads` / `zero-width-reads`）。
8. ~~**全仓没有一处类型表达“这五条是一个家族”。**~~ —— **已裁定：不需要**。`LocalAddress` 是
   alloc 专属命名空间，`SpillRecord` 是独立的 leaf 记录（`SpillAnalysis.analyze`），
   `CallResultTarget` 在 `Delivery`（`callResultLocation` 旁）、`SlotLayout` 在后部，这个分布保留。理由是 §4.2 那条：五条共享的是
   **问题与词汇**，不是存储 —— 五条各有自己的锚点（下一节开头列了这四条），一个共同所有者要么
   把它们抄一遍，要么把它们抽象掉，两种都比今天难读。共用的三样已经各有所有者：答案词汇
   `Placement`（六个事件按它索引 `Placed`）、帧组记账 `FrameSlotSource`（五个来源）、以及
   “往哪放”这一个问题 `ValuePlacementDecision`（三条值路径共用）。`SpillRecord` 故意在家族之外：
   它的答案是“哪些定义要停车 + 各自的槽”，不是三选一。

## 4. 判断与整理边界

**判据不动。** 把五条统一进一个分类器会掩盖它们本来就不同的锚点：容器的锚是投递
（`br` 或投递进容器的 call result），`zcall`/`@yield` 的锚是续点（`availabilityPoint` 已经处理），
spill 的锚是定义指令，`alloc` 的锚是 `alloc` 本身加地址闭包。`docs/z-spec.md` §3.1 把判据权威
只给了 `alloc` 的两条反向条件，其余四条在 spec 里是散文式的“按需放置”。

**建议的整理边界（按收益/风险排序）：**

1. **给 `direct`/`stack`/`frame` 一个所有者的词汇表** —— **已落地**。`Placement` 命名三种答案，
   `Placed` 按它索引一个事件的三个 tally，`PlacementTally.add` 让累加只有一种写法。六类不再各自
   `var xxx_direct = PlacementTally{}`，而是 `Placed{ .frame = frame_by_source.xxx }` 之后
   `of(.stack)` 填自己那一格。聚合改成按 `Placement` 全枚举求和，而不是三行手写加法；
   `register_value.direct` 是唯一不在成员里的余量（它没有表可走，是计划留下的残余），在循环之后
   单独加一次。帧那一半现在有**两个独立读数**（逐类之和 vs
   `FrameSlotSource` 记录的组内字段），新增的 `alwaysAssert` 把“两者相等”从注释变成检查。
   事件名与字段一个没动。
2. **每条路径一个决策对象** —— **已落地**。`ValuePlacementDecision` 收 `callResult` /
   `valueContainer` / `resumeValue`，各自返回 `ValuePlacement`；`SlotLayout.init` 从“两张表的
   `contains`/`get` 组合”变成 `switch` 一个答案。决策函数只读表、不写表：调用方把答案记到那条路径自己的
   两张表里，因为 call result / container / resume value 各有自己的 alloca、槽表与 direct 标记 ——
   四条路径共享的是**问题与词汇**，不是存储。

   词汇共用但类型分开，正是原先那句“共用词汇但不共用一个 enum”的落地：`LocalAddress.Placement`
   答“storage 去哪”（答案改写每个地址 use），`Placement` 答“live range 被哪块存储覆盖”。两者
   同名、不同容器：外层与内层各有一个 `Placement` 是允许的，代价是 `LocalAddress` 内部引用自己
   那个必须写成 `LocalAddress.Placement` —— 不加限定 Zig 报 `ambiguous reference`。这条限定不是
   负担而是判据：`ValuePlacement` 与 `LocalAddress.Placement` 是各自问题的具体答案，`Placement`
   是照它们分档的词汇表，一个概念一个词，读到哪里由容器指明。

   `ValuePlacement.direct` 带一个可选 `Air.Inst.Index`，指向被这次投递取代了 store 的那个
   `switch_dispatch`。这是放置答案唯一需要携带的状态，放进答案里就不必让调用方就同一个值再问
   `dispatch_delivery` 一次。

   `loopSwitch` 与 `registerValue` 故意没有决策函数：前者无条件 stack，后者是 `SpillRecord` 的答案
   而不是这里要问的问题；给它们各写一个空函数会声称“这条路在决策”。
3. **四份 `live-across-suspend` 收成一个 helper** —— **已落地**。`liveAcrossSuspend` 收
   `LiveAcrossSuspendKind`（`local` / `z_inst` / `container` / `register_value`，闭集），四个生产者
   各传一个 tag。原来四份 `classifySuspendCrossing` + `back_edge` + log 的复制，漏一份就是一处
   静默停止计数的读数，而第五种拼写无从与打字错误区分。
4. ~~**先决问题**：`emitsNothing` 是否统一~~ —— **已答并已落地**（统一，见 §3.5）。第 1、2 步的
   前置已解除：统一后的 reader 集合是六个站点共用的那一个，结构不会再把它固化进不一致。
5. **在账的阻断项也属于这个家族**：`zcall` 直投 store 的目标指针是隐藏 use。
   `store_filled` 是“这条 store 不发射”，被当成了“这条 store 不读任何操作数”。若按第 2 条
   动结构，顺手把 per-instruction / per-operand 的区分写进新的决策对象，比单独修一遍更省。

**明确不做（本次判断，不作为判据）**：不为五条路径引入统一的状态机或支配树；不改 `frames` 组秩、
槽分配顺序、`redirectUses`/`emitSpills` 的发射顺序。

**已落地的前置**（帧组合并）：`frame.spills` 并入 `frame.locals`，`locals` 组按
`FrameSlotSource` 记账（五个成员），`spills-placement` 改为家族同形的 `register-value-placement`
（`total` / `direct` / `frame` / `*_bytes`），`off_frame` 这个伪放置消失。它不改变任何放置判决、也不
改变帧版式（append 序列与字段编号逐例不变），只是让第 1 步的分区干净：家族总数里不再有一类
“没有槽的放置”。

随后两件收尾也在同一方向：`FrameSlotSource.loop_switch` 删除（它的槽是 entry-zone alloca，永不进
帧，留着只会让“组内字段数 = 各来源之和”多一个恒 0 项），`locals-placement` 的 `frame_slots` 删除
（它与 `frame` 是同一个参数喂同一个值，脚本里那条“对不上就退出”的校验因此恒真）。

**进度**：三步全部落地（`233c8e1b`），先决问题已答。验收是全语料 674 例在六个
`*-placement`、`live-across-suspend`、`frame-bytes`、`frame-padding` 上**逐字段 Δ0** ——
`frame-bytes` / `frame-padding` 两行是第 2 步的验收判据：决策对象一旦改动 append 顺序，即便每个
计数仍然加得通，字段偏移也会变。

§3 的八条现已全部落地或裁定（账本在 `open-issues.md`）。第 4 条是裁定而非修复：它确认四条零宽
排除是四个独立决策，各自在发生的位置排除；其余七条都已按上表统一。

## 5. 源码锚点

* `src/z_lowering/`：`SpillRecord`、`SpillAnalysis.analyze`、`LocalAddress`（`Placement` /
  `PromotionReason` / `Flow.decide` / `decidePlacement`）、`PlacementChecks.zInstResultStaysInSegment`、
  `PlacementChecks.valueContainerStaysInSegment`、`CallResultTarget`、`storeAcceptsCalleeResult`、
  `targetAcceptsCalleeResult`、`Emitter.callResultLocation`、`Emitter.valueContainerPtr`、
  `Emitter.loopSwitchSlot`、`Emitter.emitYieldResumeSave`、`PlanTables.collectSites` /
  `collectStorage` / `collectCallResults`、`SlotLayout.init`、`PlacementCounts.report`、`ReadSource`、
  `BodyPrologue.emitSpills` / `placeReads` / `placeContainerReads` / `placeCallResultReads` /
  `placeYieldReads` / `placeZeroWidthReads` / `payloadStatePointer`、
  `FrameSignature.assertMatches`、`assertLocalPlacements`。
* `docs/z-spec.md` §3.1（按需提升判据与帧版式不变量）。
* `docs/discussions/2026-11-04-placement-family.md`（家族分类、计数等式、零宽边界）；
  `docs/discussions/2026-11-09-cfg-reachability-placement.md` §4（判据）；
  `docs/discussions/2026-11-11-cfg-infrastructure-review.md` §6（前置过滤与隐藏 use）。
