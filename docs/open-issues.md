# z-dialect 待办（open issues）

> 本文件只放两样：**当前 open 的事项**与**当前水线**。
> 已关闭实现的判词写在承载该规则的文档、源码注释与测试里；“不做”的裁定与重开判据在 `closed-issues.md`；
> 语义、窄拒绝与良构条件以 `z-spec.md` 为准；命令、报数口径、取证纪律与测量方法在 `conventions.md`
> （§2 命令，§4 取证）；失败与诊断在 `failure-handling.md`。过程与旧读数用 `git log` 查。

## 1. 当前 open 条目

新症状先登记为条目再动手，写明症状（可复现的命令或用例）、机理（哪张表／哪条边／哪段代码）、
修法、验收（钉子）与回归钉。准入以 `z-spec.md` §5.2 的窄拒绝清单为唯一的语义性拒绝；其余
“只准入 X”按 **NYI** 登记。结果位置与任务字段的良构条件见 `z-spec.md` §1.1、§5.2。

### 修复 `void` caller 的 zcall 直投 ICE（最高优先级）

**症状**：`void` 返回的 zfn 里，把非 `void` zcall 结果存进本地，编译器 abort（rc=134）：

```text
z_lowering ICE: call result delivered to the result location without one: inst=...
Emitter.callResultLocation (Emitter.zig:274) → emitChildCall → emitZCall
```

最小复现：

```zig
zfn leaf() u32 {
    _ = @yield();
    return 42;
}
zfn caller() void {
    var x: u32 = 0;
    x = zcall leaf();
    _ = x;
}
```

最小复现已作为在账铁证落在 `tests-bug/zcall-void-caller-local-store-ice.zig`。现有语料有 `void` zfn +
zcall，但没有“`void` caller + 单消费者 store 到本地”的 `.store` 直投组合，所以没抓到。

**机理**：`Emitter.callResultLocation` 在 `switch (target)` 之前无条件
`requirePresent(self.result_ptr, ...)`。`void` zfn 没有函数结果位置，`self.result_ptr == null`；
但只有 `.result` 目标需要它，`.container` 与 `.store` 都不需要。当前顺序把 `.store` 目标也
判成“缺 result location”，是 emitter 内部顺序错误，不是程序非法。

**修法**：把 `requirePresent(self.result_ptr, ...)` 移进 `.result =>` 臂（或等价惰性取值），
让 `.container` / `.store` 不读 `self.result_ptr`；`.result` 臂保留原 ICE 作为契约检查。

**铁证与验收**：`tests-bug/zcall-void-caller-local-store-ice.zig` 已登记，`run-bug.sh` 报
`CRASH`（rc=134）。修复后把该用例转正到 `tests/`（文件名写断言，如
`zcall-void-caller-local-store.zig`）并从 `tests-bug/` 删除；再跑 `build.sh`、
`run-tests.sh zcall` 与 `gates.sh`，收口/里程碑按编译器源码改动口径补全量矩阵。

### 删除 `delivery_cell` 机制（最高优先级）

**排期**：用户裁定 2026-11-27，**当前 open 条目中优先级最高**，下一批 lowering pass 改动处理。
动作是整条删除，不再按“重放写者省帧槽”的替代方案排期；若将来仍要保住这些 `direct` 站点，
按新条目重新裁定。

**现状**：`store delivery` 的目的地底部是 Sema 为形参物化的一次性 cell（`p_temp = p`、
`arr_temp = arr`）。`DeliveryStep.load` + `singleWrittenCell` + `PromotionReason.delivery_cell`
让该 cell 进帧，换得 3 个站点从 caller-side `stack` 变 `direct`（`derived-param-field` 两站点、
`derived-index` 一站点）。读数（2026-11-16，Debug，699/700 例，`perf-baseline.md` §2.33/§2.34）：
`call-result-placement total=364 direct=85 stack=211 frame=68`，这 3 个站点占 direct 的 3/85；
帧字节 `derived-index` 40→56 B、`bump_ordinary` 32→40 B、`bump_loop` Δ0。

**裁定理由**：

- 不是正确性机制：准入失败就退 caller-side slot，该路径本身由负向钉证明结果正确；删除去掉的
  是一条优化，不是一种保护。
- 帧字节方向不利：+8/+16 B 是常驻 `locals`，换掉的是每驱入口区栈槽与一次拷贝。
  `perf-baseline.md` §2.33 的“搬迁不是净增”按帧＋栈总量成立，不改变常驻帧变大的事实。
- 覆盖面太小：3/85 direct、3/364 total；全量 700 例中只有 2 个单元因此新进帧。
- 维护成本集中在最脆的一段：`singleWrittenCell` 要同时证明单写、写在所有读之前、写在所有挂起
  之前，并对未知 tag fail-closed；cleanup body 在发射序尾部还会让位置比较与执行顺序相反。
  判据与管道约 200 行源码，为 3 个站点维持这种证明不划算。
- 窄替代已写明但不另立 open 条目：`held` / `param` 根可重放写者右值而零 cell 槽，且这两个正向
  形状正是那两类；若它也不值得单独立项，直接删除更干净。

**删除后的形状**：`AllocStorage.PromotionReason` 只剩 `crosses_suspend` 与 `address_escape`，
`decidePlacement` 不再接收合成标记；`Delivery` 只剩交付准入与地点派生（`CallResultTarget`、
`StoreDestinationOrigin`、`DeliveryPlace` 的 `held`/`local`/`param`/`nav` 根及 `field_ptr`/
`bitcast`/`slice_elem_ptr` 步骤），不再证明 cell 内容稳定性，也不向局部提升输出理由。

**删除面**：

- `Delivery.zig`：`DeliveryStep.load`、`compileDeliveryPlace` 的 `.load` 分支、`admittedCellOf`、
  `structuralLoadCellOf`、`singleWrittenCell`、`markDeliveryCells` / `markDeliveryCellsOf`，以及
  `StoreDeliveryAdmission` 的相位断言中只服务该判据的部分；
- `Emitter.zig`：`replayDeliveryPlace` 的 `.load` 臂；
- `PlanTables.zig`：`delivery_cells` 表及其 deinit 与注释；
- `AllocStorage.zig`：`PromotionReason.delivery_cell`、`DecisionInput.delivery_cell`、
  `decidePlacement` 的 `.note`、主理由严重度分支中的该成员及其单测；
- `SlotLayout.zig`：`markDeliveryCells` 调用与 `.delivery_cell` 实参；
- 门与语料：`check-log-schema.py` 的 `PROMOTION_REASONS`、`check-placement-reach.py` 的 3 个正向钉
  与 2 个负向钉、`sweep-gate-teeth.sh` 的牙齿、两个 `zcall-store-delivery-*` 用例的说明；
  `maintenance.md`、`failure-handling.md`、`glossary.md`、`perf-baseline.md` 与讨论档中对该理由
  和该步骤的现行描述同批改。

**验收**：3 个正向钉改为 caller-side slot（`derived-param-field` `direct=2 stack=0` →
`direct=0 stack=2`，`derived-index` `direct=1 stack=0` → `direct=0 stack=1`）；负向两例保留为
普通 stack 钉；`alloc-promotion: reason=delivery_cell` 不再可达，词表删除一项，
`alloc-promotion-also` 的其余理由保持原样。重建后按改动面跑 `run-tests.sh zcall`、
`run-reject.sh`、`run-unit.sh z_lowering`、`gates.sh`，水线按新读数重取（Debug 口径，
Release 不隐含通过）。

### `DeliveryRoot.held` 改名并校正 `nav` 注释（最高优先级）

**排期**：用户裁定 2026-11-27，与删除 `delivery_cell` 同级最高优先级，下一批 lowering pass
改动处理；两条可以同批改，但各自成提交。

**裁定**：

- `held` → `constant_or_abi_arg`。这个根只有两个来源：链接期常量地址，以及 zfn 隐藏 ABI
  三元组；`abi_arg` 是本仓既有词（`BodyPipeline.zig:104`/`:119`、`Delivery.zig:126`、
  `docs/discussions/2026-10-28-zfn-user-params-and-abi.md`），比泛化的 `hidden arg` 更贴切，
  也不会和走 `.param` 的用户参数撞。否决 `value`：place/value 是两层（`glossary.md:51`），
  且 `Emitter.replayDeliveryPlace` 已有局部 `value`，改成它会把 place 叶子读成被交付的值。
- `nav` 不改名。`runtime_nav_ptr` 还覆盖 dllimport 与 pcrel relocation 的 extern nav
  （`Sema.zig:33845` 起），TLS 只是主案例；`tls_nav` 会漏掉这些，保留 `nav` 才副实。
- 注释校正为 runtime-nav 口径：Sema 要求运行时求地址的 nav（TLS、dllimport、pcrel）都在续点
  重发 `runtime_nav_ptr`，链接期常量 nav 则走 `constant_or_abi_arg` 的常量那一半。涉及
  `Delivery.zig` 的 `DeliveryRoot.nav` 注释、`compileStoreDestination` 的 threadlocal 段落，
  以及 `Emitter.emitDeliveryRoot` 的 `.nav` 臂；只改措辞，不改判据。

**改动面**：源码用 `work/tools/rename-identifiers.py` 做纯改名（`Delivery.zig` 直接 map，
`Emitter.zig` 带 `--allow-undeclared`）；锚点同批扫到 `glossary.md:47`、`maintenance.md:168`/`:335`、
`perf-baseline.md:45`/`:843`/`:844`/`:873`、
`docs/discussions/2026-11-11-cfg-infrastructure-review.md:156`、`docs/discussions/2026-11-23-lowering-pass-model.md:195`、
`check-placement-reach.py`、`tests/zcall-store-delivery-global-field.zig`，以及本文件上一条目里的
`held` 引用。
`--verify-sweep held` 会命中大量无关英文词，必须逐文件精确 `--except`，不得整目录豁免。

**验收**：纯改名收口按 `conventions.md` §8.10：`git diff` 逐 hunk 自审 + `work/build.sh` +
按改动面 keyword 抽样；注释校正不改语义，不触发全量水线。`rg -n 'threadlocal nav|threadlocal global'`
在 `Delivery.zig`/`Emitter.zig` 中应只剩说明 TLS 是其中一例的句子，不再把根定义成 TLS 专属。

### lowering pass 长尾过程体的拆分点

**症状**：整文件拆分已完成；`BodyEmission` 落地后 `lowerZFnBodyInner` 的 long-body 读数退出
（123 / 67），函数级长尾只剩 `SlotLayout.init`。读数 2026-11-20（`source-metrics.py`；`SlotLayout.init`
取树 `0dc779f8`，`BodyEmission` 落地后复测 `lowerZFnBodyInner`）：

| 函数 | 位置 | own / code | 标签行 | 嵌套 |
|---|---|---|---|---|
| `SlotLayout.init` | `src/z_lowering/SlotLayout.zig:126` | 203 / 124 | 11 | 2 |

**机理**：`lowerZFnBodyInner` 的 emission 半段已收进 `BodyEmission`，driver 仍按
`layout`→`publish`→`expand`→`prologue`→`emit`→`verify` 的顺序调用，顺序契约不变；方法各自
<80 code。`SlotLayout.init` 的四个决策彼此独立（pc/param 槽、loop-switch alloca、value container、
局部提升），可以按决策拆。

**修法**（每项一个提交，均为纯重构）：

- `lowerZFnBodyInner`：**已落地**——emission 半段收进 `BodyEmission`（`src/z_lowering/BodyPipeline.zig`），
  driver 123/67；方法 `layout`/`publish`/`expand`/`prologue`/`emit`/`verify` 各自 <80 code。plan 输出
  仍由 driver 持有并传入，没有 `BodyPlan` bag。抽样：`run-unit.sh z_lowering` 44/44，
  `run-tests.sh spawn zcall resume switch` 195/195；全量留到收尾/里程碑。
- `SlotLayout.init`：四组决策彼此独立（pc/param 槽、loop-switch alloca、value container、局部
  提升），顺手改到它时再拆，不单独排期。

**`BodyEmission` 的前置依赖**：无硬前置，已按此结论落地；`emitSwitch` 的只读收集段先落地，
`BodyEmission` 随后。全量验收仍按收尾/里程碑口径（build、`run-tests`、`run-reject`、`gates`、
`perf-baseline`）。

**不拆清单**（这些长函数不是坏味道，理由随行）：

- `OperandWalker.visit`（`src/z_lowering/Operands.zig:313`）：217/221 个 `Air.Inst.Tag` 的 payload 形状目录，226 行标签、
  25 个 arm；`walk` 门按 arm 与上游 `Liveness.analyzeInst` 逐条对表。要动只动复合 arm
  （`aggregate_init`、`assembly`、`atomic_rmw`、`vector_store_elem`、`shuffle_*`），switch 本身保持
  纯分派。
- `AllocStorage.useRole`（`src/z_lowering/AllocStorage.zig:182`）、`Flow.classify`（`src/z_lowering/AllocStorage.zig:462`）：tag 角色目录；`else => .escape`
  是 `maintenance.md` §1.1 写明的 fail-closed，不是漏写。
- `Emitter.emitBody`（`src/z_lowering/Emitter.zig:785`）、`OperandWalker.visitExtra`（`src/z_lowering/Operands.zig:193`）：同一形状，分别由
  `tag-placement` 与 `walk` 钉住。
- `SpawnSite.decode`（`src/z_lowering/TaskSpawn.zig:161`）：30 条 guard 拒绝，线性可读，拆开反而要跳转。
- `lowerFnBody`（`src/z_lowering/Pass.zig:26`）：own 175 行里 code 只有 77 行（读数 2026-11-20），长度来自 rationale，正是仓库要求的写法。
- `BodyTree.walkBody`（`src/z_lowering/BodyTree.zig:292`）：容器种类目录（`.block`/`.loop`、`.cond_br`、
  `.try`/`.try_cold`、`.try_ptr`/`.try_ptr_cold`、`.switch_br`/`.loop_switch_br`、`.dbg_inline_block`、
  `.z_call`），8 行标签就是容器种类，每个 arm 借子 body 后调 `addBody`；按 arm 拆是 8 个一臂函数。
  `body-containers` 按 arm 对表。
- `expandSpawnOne`（`src/z_lowering/TaskSpawn.zig:405`）：spawn 发射相位；decode、head/ctx/frame、
  result operand 已各自成函数，余下是 prologue coverage、回填、first drive 与 splice 的顺序契约。
  拆 splice 需要把 `site`/`head`/`frame`/两条 inst 列表装进上下文结构，随 spawn 主题再动。
- `Emitter.emitChildCall`（`src/z_lowering/Emitter.zig:462`）：线性发射序，嵌套 1；每一步都是按序
  append，抽函数只会把顺序藏起来。
- `SuspensionGraph.build`（`src/z_lowering/SuspensionGraph.zig:885`）：控制流边目录，12 个 arm 对应
  tag；按 arm 拆只是把 switch 摊成 12 个一臂函数，`suspension-graph-arms` 按 arm 对表。

**整文件拆分已完成**：`src/z_lowering.zig` 是 53 行门面，内部实现是 `src/z_lowering/*.zig` 的 34 个
模块；`import-boundaries` 守 `foo.zig` + `foo/` 的模块边界，`test-registration` 守门面登记的 `test` 块。
上面各条函数级判词仍然逐条适用。

**四条 long-body 的判词**（读数 2026-11-20，树 `0dc779f8`；位置按当前树重定位）：
不拆清单覆盖十一条有明确形状理由的长函数；原先六条未判词的 long-body 中，`dominatorIntervals`
与 `emitSwitch` 已 split 落地；余下四条都是 no-split：

| 函数 | 位置 | own / code | 标签行 | 嵌套 | 判词 |
|---|---|---|---|---|---|
| `SuspensionGraph.build` | `src/z_lowering/SuspensionGraph.zig:885` | 169 / 127 | 12 | 5 | no-split：控制流边目录 |
| `expandSpawnOne` | `src/z_lowering/TaskSpawn.zig:405` | 144 / 96 | 0 | 3 | no-split：spawn 发射序 |
| `Emitter.emitChildCall` | `src/z_lowering/Emitter.zig:462` | 118 / 91 | 0 | 1 | no-split：线性发射序 |
| `BodyTree.walkBody` | `src/z_lowering/BodyTree.zig:292` | 100 / 94 | 8 | 3 | no-split：容器种类目录 |

这四条不能套用同一条判据：`BodyTree.walkBody` 的 8 行标签是容器种类分派；`expandSpawnOne`
与 `emitChildCall` 是 spawn/zcall 的发射相位；`SuspensionGraph.build` 的 12 个 arm 是控制流边
目录（另有 5 层控制嵌套），与 `Emitter.emitBody` 同形，`suspension-graph-arms` 按 arm 对表。

**处置（判词与落地状态）**：`dominatorIntervals` 已按四段纯算法 split 落地
（`run-unit.sh z_lowering` 44/44）；`Emitter.emitSwitch` 的只读收集段也已 split 落地
（`emitSwitch` 97/69，`collectSwitchPlan` 31/28；`run-tests.sh switch` 53/53，发射半段保持原位，
`dispatch-shape`/`body-containers` 钉子照旧）；其余四条 no-split，理由已进上方“不拆清单”。
另外四条随各自主题复核：`expandSpawnOne`/`emitChildCall` 随 spawn/zcall，
`SuspensionGraph.build` 随 suspension graph，`BodyTree.walkBody` 随 body-containers。本条目的
long-body 账 = 一处 deferred（`SlotLayout.init`）+ 十一条 no-split；`BodyEmission` 与两处 split
已落地。

**回归钉（按判词取）**：`Emitter.emitSwitch` 的 `dispatch-shape`/`body-containers`；no-split 四条
各自的钉子保留（`BodyTree.walkBody` 的 `body-containers`、`SuspensionGraph.build` 的
`suspension-graph-arms` 与 `SuspendCrossingFixture` 单测、`expandSpawnOne` 的
`run-tests.sh spawn`、`Emitter.emitChildCall` 的 `run-tests.sh zcall` 与
`zcall-frame-transfer`/`zcall-pc-store`/`zcall-tail-cancel`），改动它们时仍按这些钉复验。

**本节的 `文件:行` 是测量产物的随行坐标，不是锚点。** 行号用 `source-metrics.py` 的读数刷新（上文
两张表的行号都取自当前树的该工具输出），而重构会在一日内就把它们全部推走：它们只保证写下时能
定位到那个函数。要重取读数就用工具本身，不要从本节的数字反推行号。函数名才是判词的主语。

**同一工具的 deep-nesting 读数（2026-11-24 复测；不在本条的 long-body 账内）**：
`locateNextExpansionRec`（`src/z_lowering/InstLoc.zig:131`，63/53，6 层）、`locateInstRec`
（`src/z_lowering/InstLoc.zig:214`，58/47，6 层）、`splitBodyParams`（`src/z_lowering/BodyPipeline.zig:61`，29/27，5 层）、
`assertAllocPlacements`（`EmittedBody.zig:687`，59/49，5 层）、`SuspensionGraph.build`（5 层）。
前两条是同一条容器分派递归的两半（查找与定位各一臂），`splitBodyParams` 是 `else if` 链；只有 `assertAllocPlacements` 的
body→operand→contains→pos_of→switch 是可顺手压平的小项，不排期。

**验收**：重建 stage3 后，`perf-baseline.md` 的帧／指令读数与 §2 水线相等（指纹会变），
`./work/run-tests.sh`、`./work/run-reject.sh`、`./work/run-unit.sh z_lowering`、`./work/gates.sh`
四条全绿。拆分若改变发射序或放置计数，那是行为改动，不是重构。

**回归钉**：`BodyEmission`（`lowerZFnBodyInner` 的 emission 半段）动 `air-data`、`body-containers`、
`suspension-graph-arms`、`dispatch-shape` 与 `zcall-frame-transfer`、`zcall-pc-store`、
`zcall-tail-cancel`。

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

**现状（2026-11-27 读数）**：`tests/`、`tests-bug/`、`tests-probe/` 共 841 例（不含
`tests/lib/`）。`tests/` 的 717 例里 657 例持有 `Heap`、659 例调用其 `deinit`（多出的两例
原本就调用 GPA 的 `deinit` 并检查返回值），705 例 `@spawn` 全部 `free`；余下 12 例没有
`spawn`。`tests-probe/` 的 14 例 run-probe 语料已同步回收：`tests-probe/lib` symlink 到
`../tests/lib`，探针直接 import 同一个 `Heap`（`defer deinit` 在任务 `defer free` 之前声明，
因此最后执行），task 逐个 `free`；余下 6 例 spawn 没有 `free`、2 例旧 GPA 没有
`deinit`，都是 `multi-module-context/`／`cross-module-inline/`／`cross-targets/` 的手工测量
或交叉编译夹具，不进 `run-probe.sh`。`tests-bug/` 的一例是 ICE 铁证，保持原样，修好转正时
再回收。

短进程让泄漏不可见，代价是语料从不执行 `free`／`deinit` 这两条路径，那里的 lowering 缺陷没有
用例能报。`tests/` 现在每条持有堆的用例都在退出时检查，泄漏会打印分配栈并让该例失败。

**为什么不能一次机械替换**：`task.free` 在 Debug 下断言 `state == .done or .canceled`
（`lib/std/ztask.zig`），defer 只在用例保证终态时成立。567 例的每一次 `@resume` 都在
`while (… == .yielded)` 里（循环只在终态退出，可以安全 defer）；其余 138 例按显式 resume
序列、取消路径或立即 `.done` 逐例处理；其中没有用户驱动循环、只需清理停放句柄的用例
统一改用 `tests/lib/task.zig` 的 `settle_and_free`，它在释放前先取消并驱动到终态；带语义化
resume 值的少数用例保留自己的驱动序列。句柄存进结构体、数组或 cond/switch 分支的例子按各自
的写入点回收。OOM 用例的 spawn 从未成功，不产生任务可释放。

**验收**：全量矩阵 717/717；抽掉任一用例的 `free` 会让 `Heap.deinit` 报出该 `@spawn` 的
分配栈并失败。`tests-probe/` 与 `tests-bug/` 不进 `run-tests.sh`，其回收另排。

## 2. 当前水线（唯一基准）

指纹 `c0b30ca66242c16bc1598d96c68588d40c5d70f8da3fbad65e0358ff86abf2e0`
（`cat build/stage3/.source-stamp`；内容指纹，`LC_ALL=C`，跨机可比）。

本指纹上的读数（2026-11-26）：`./work/build.sh` **BUILD OK**（增量）。Debug 批量口径：
全量 `./work/run-tests.sh` **716/716 PASS**；`./work/run-reject.sh` **118/118 REJECT**；
`./work/suites/run-iterator.sh` **19/19 PASS**；`./work/suites/run-iterator-reject.sh`
**18/18 REJECT**；`./work/run-unit.sh` **121/121**（`z_lowering` 过滤 **72/72**）；
`./work/gates.sh` **pass=48 red=0 skip=0 (total=48)**；牙齿 `./work/tools/gates/sweep-gate-teeth.sh`
**132/132**。

发布档（stage3 固定 Debug，`ZIG_CO_ZFLAGS` 加在测试程序上）：本指纹未复跑。上一指纹
`b8c6c7959de166c4345c3b81f4217e03f423ce0c3a390606515895561b297a61` 的读数为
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
`derived-param-cast`／`derived-param-field`（**`direct=2`**）／`derived-index`（**`direct=1`**）／
`threadlocal-target`／`threadlocal-field` 与三条线程投递（`threadlocal-folded-const`、
`threadlocal-cross-thread`、`threadlocal-frozen-arg`）均 **`direct=1`**；反向对照 `rewritten-cell`
（单元写两次）**`direct=0 stack=2`**，`derived-index-runtime`（运行期索引）**`direct=0 stack=1`**。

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
