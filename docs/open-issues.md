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

**症状**：整文件拆分已完成；`BodyEmission` 落地后 `lowerZFnBodyInner` 的 long-body 读数退出
（123 / 67），函数级长尾只剩 `SlotLayout.init`。读数 2026-11-20（`source-metrics.py`；`SlotLayout.init`
取树 `0dc779f8`，`BodyEmission` 落地后复测 `lowerZFnBodyInner`）：

| 函数 | 位置 | own / code | 标签行 | 嵌套 |
|---|---|---|---|---|
| `SlotLayout.init` | `src/z_lowering/SlotLayout.zig:214` | 203 / 124 | 11 | 2 |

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

- `OperandWalker.visit`（`src/z_lowering/Operands.zig:314`）：217/221 个 `Air.Inst.Tag` 的 payload 形状目录，226 行标签、
  25 个 arm；`walk` 门按 arm 与上游 `Liveness.analyzeInst` 逐条对表。要动只动复合 arm
  （`aggregate_init`、`assembly`、`atomic_rmw`、`vector_store_elem`、`shuffle_*`），switch 本身保持
  纯分派。
- `LocalAddress.useRole`（`src/z_lowering/LocalAddress.zig:347`）、`Flow.classify`（`src/z_lowering/LocalAddress.zig:669`）：tag 角色目录；`else => .escape`
  是 `maintenance.md` §1.1 写明的 fail-closed，不是漏写。
- `Emitter.emitBody`（`src/z_lowering/Emitter.zig:773`）、`OperandWalker.visitExtra`（`src/z_lowering/Operands.zig:185`）：同一形状，分别由
  `tag-placement` 与 `walk` 钉住。
- `SpawnSite.decode`（`src/z_lowering/TaskSpawn.zig:150`）：31 条 guard 拒绝，线性可读，拆开反而要跳转。
- `lowerFnBody`（`src/z_lowering/Pass.zig:28`）：own 175 行里 code 只有 77 行（读数 2026-11-20），长度来自 rationale，正是仓库要求的写法。
- `BodyTree.walkBody`（`src/z_lowering/BodyTree.zig:379`）：容器种类目录（`.block`/`.loop`、`.cond_br`、
  `.try`/`.try_cold`、`.try_ptr`/`.try_ptr_cold`、`.switch_br`/`.loop_switch_br`、`.dbg_inline_block`、
  `.z_call`），8 行标签就是容器种类，每个 arm 借子 body 后调 `addBody`；按 arm 拆是 8 个一臂函数。
  `body-containers` 按 arm 对表。
- `expandSpawnOne`（`src/z_lowering/TaskSpawn.zig:389`）：spawn 发射相位；decode、head/ctx/frame、
  result operand 已各自成函数，余下是 prologue coverage、回填、first drive 与 splice 的顺序契约。
  拆 splice 需要把 `site`/`head`/`frame`/两条 inst 列表装进上下文结构，随 spawn 主题再动。
- `Emitter.emitChildCall`（`src/z_lowering/Emitter.zig:476`）：线性发射序，嵌套 1；每一步都是按序
  append，抽函数只会把顺序藏起来。
- `SuspensionGraph.build`（`src/z_lowering/SuspensionGraph.zig:884`）：控制流边目录，12 个 arm 对应
  tag；按 arm 拆只是把 switch 摊成 12 个一臂函数，`suspension-graph-arms` 按 arm 对表。

**整文件拆分已完成**：`src/z_lowering.zig` 是 49 行门面，内部实现是 `src/z_lowering/*.zig` 的 30 个
模块；`section-map` 逐文件校验 banner，`import-boundaries` 守 `foo.zig` + `foo/` 的模块边界，
`test-registration` 守门面登记的 `test` 块。上面各条函数级判词仍然逐条适用。

**四条 long-body 的判词**（读数 2026-11-20，树 `0dc779f8`；位置按当前树重定位）：
不拆清单覆盖十一条有明确形状理由的长函数；原先六条未判词的 long-body 中，`dominatorIntervals`
与 `emitSwitch` 已 split 落地；余下四条都是 no-split：

| 函数 | 位置 | own / code | 标签行 | 嵌套 | 判词 |
|---|---|---|---|---|---|
| `SuspensionGraph.build` | `src/z_lowering/SuspensionGraph.zig:884` | 169 / 127 | 12 | 5 | no-split：控制流边目录 |
| `expandSpawnOne` | `src/z_lowering/TaskSpawn.zig:389` | 144 / 96 | 0 | 3 | no-split：spawn 发射序 |
| `Emitter.emitChildCall` | `src/z_lowering/Emitter.zig:476` | 118 / 91 | 0 | 1 | no-split：线性发射序 |
| `BodyTree.walkBody` | `src/z_lowering/BodyTree.zig:379` | 101 / 95 | 8 | 3 | no-split：容器种类目录 |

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

**同一工具的 deep-nesting 读数（2026-11-20，树 `0dc779f8`；不在本条的 long-body 账内）**：
`findNextExpansionInstRec`（`src/z_lowering/InstLoc.zig:63`，54/44，6 层）、`locateInstRec`
（`InstLoc.zig:135`，84/76，5 层）、`splitBodyParams`（`BodyPipeline.zig:45`，29/27，5 层）、
`assertLocalPlacements`（`EmittedBody.zig:686`，59/49，5 层）、`SuspensionGraph.build`（5 层）。
前两条是容器分派/递归，`splitBodyParams` 是 `else if` 链；只有 `assertLocalPlacements` 的
body→operand→contains→pos_of→switch 是可顺手压平的小项，不排期。

**验收**：重建 stage3 后，`perf-baseline.md` 的帧／指令读数与 §2 水线相等（指纹会变），
`./work/run-tests.sh`、`./work/run-reject.sh`、`./work/run-unit.sh z_lowering`、`./work/gates.sh`
四条全绿。拆分若改变发射序或放置计数，那是行为改动，不是重构。

**回归钉**：`BodyEmission`（`lowerZFnBodyInner` 的 emission 半段）动 `air-data`、`body-containers`、
`suspension-graph-arms`、`dispatch-shape` 与 `zcall-frame-transfer`、`zcall-pc-store`、
`zcall-tail-cancel`。

### 投放点读回的单元可以由“重放写者”省掉帧槽

**定性**：不是缺陷，是一条**已量到成本**的替代判据，只登记、不排期。当前实现按“读回单元”修
（`DeliveryStep.load` + `singleWrittenCell` + `PromotionReason.delivery_cell`），代价是每个这样的单元
一个帧槽；实测：`derived-index` 的 zfn `40 → 56` B（`[]u32` 临时量一个 16 B 槽）、`bump_plain`
`32 → 40`（`*Counter` 临时量一个 8 B 槽），而 `bump_loop`（`64 → 64`）与负向对照（`56 → 56`）都是 `0`
——它们的单元原本就被 `crosses_suspend` 提升了。读数与测法在 `perf-baseline.md` §2.33（2026-11-16，改前 `ef756ea4`／改后 `8c2f1048`）。

**机理**：这些单元都是 Sema 为形参建的一次性临时量，写者是**一条把形参值拷进临时量**的 `store`
（`p_temp = p`、`arr_temp = arr`），右值就是形参本身的值。所以目的地不必读回单元，而是在投放点把
形参的值重新取出来，再走同一条投影链：

* `*Counter` 那一例，形参的值是一个指针，落在 `.arg`（隐藏或用户形参）上，`compileDeliveryPlace`
  已经把它编成 `bitcast(param_slot)`；目的地变成 `field_ptr(bitcast(param_slot), 场)`，两步，零帧槽。
* `[]u32` 那一例，形参的值是 ABI 写进形参槽的 16 B 切片聚合，不是一条可重发的指针步骤。要省掉临时量
  的槽，就得让读回判据接受**形参槽**作为单元（序言写一次、此后只读，稳定性比“单写单元”更强），
  即 `bitcast(param_slot)` + `load` + `slice_elem_ptr`。这条分支现在没有：`deliveryCellOf` 只认
  `local_slot` 里的 `.alloc`，形参槽不在 `local_slot`。

**边界（这条判据真正的难点，不是“取右值”这一步）**：重放写者等于假定右值在写点与读点之间不变，
而单元里的那份是**拷贝**，拷贝天然抗改写。因此写者重放只能接“值不可变”的根：`held`（interned 常量
地址）与 `param`（序言写一次、此后只读）。`local`／`nav` 根的写者不行——`q = 别的; p_temp = q;` 之后
重放 `q` 的 place 会读到新值，而读回单元读到的是写点那一刻的拷贝；`nav` 根还要再叠线程问题。不满足
就退回读回判据，也就是现在的路径。

**若做，改动面**：`compileDeliveryPlace` 的 `.load` 分支先试“写者的右值 place + 受限根集合”（指针
那例），再试“单元是形参槽”（切片那例，`deliveryCellOf` 增加形参槽分支），最后才走现在的
`deliveryCellOf`；`markCells` 同步收窄：只有确定会走读回路的单元才标进帧（否则白占槽）。
三条判据互补——右值是 call 结果或运行期算术时只有读回成立；右值是不可变 place 时重放更省。

**若做的验收**：`derived-index` 与 `bump_plain` 的 `frame-bytes` 回到改前（`40`／`32`），`direct` 读数
不变（`derived-index direct=1`、`derived-param-field direct=2`）；`delivery_cell` 因此在现有语料里
**不再可达**，必须同批补一例正向形状让读回判据仍有语料（例如单元装的是 main body 里一次 call 的结果），
外加一例负向对照证明 `local`／`nav` 根的写者**不**走重放；`check-placement-reach.py` 的精确计数与
§2 水线、`perf-baseline.md` 同批更新；全新水线，语料数随新增用例走。

**不做的代价（即现状）**：每个这样的单元一个帧槽（8／16 B 级），随 task 常驻；换来的是判据只有一条
（任意单写值），且 16 例精确计数（含写两次与运行期索引两例反向对照）已经把它钉住。边界也写在
`maintenance.md` §1.2.3 与 `perf-baseline.md` §2.33，读者不会以为“读回”是唯一写法。

### `for` 迭代器协议：提案 §9.3 的后续项

**状态**：v1 已合并，本条目只做跨文档台账入口，不重复判据。详细的重开条件、诊断打磨与
验收语料在 `docs/discussions/2026-11-16-for-iterator-protocol.md` §9.3；该提案不在
`docs/z-guide.md`/`docs/z-spec.md` 登记（本特性与 z 方言无关）。

- **自举**：`stage1/zig1.wasm` 重建后，`lib/std` 与编译器自身才能使用 `for (iterator)`。
- **存储身份与包装表达式**：字段/数组元素/全局值迭代器、`it.?`/`@as(...)` 目前按 owned copy
  处理且不触发复制诊断；扩展需要 Sema 侧的可变性/存储身份判据。
- **zfn `next`**：仍是 v1 拒绝；支持需要 `for` 生成 zcall（站点锚点、子帧、结果位置、cancel
  cleanup）并补 live plain defer 克隆。zfn 内的普通 `next` 已由
  `tests/for-iterator-zfn-suspend.zig` 覆盖。
- **反例注解门禁**：`annot`/`dup` 尚未读取 `tests-probe/for-iterator-reject/` 的第二个 transcript。
- **诊断打磨**：not-pub 类型名、mutable receiver note、混用错误的 input 指向、`inline for` +
  私有 `next` 的报错顺序。
- **§8.2 重开项**：zip/多迭代器/`!?T`/完整存储判据仍不在 v1。

**验收**：逐项按提案 §9.3 的判据；本条目不改变当前 v1 语义。**回归钉**：提案 §9.3 列出的
`tests-probe/for-iterator{,-reject}/`、`tests/for-iterator-zfn-suspend.zig` 与对应套件入口。

### lowering pass 模块边界与 API 组织复审（只读发现，待处置）

**来源与范围**：本次只读复审按 `docs/conventions.md` §2.2 用 `source-ast` 桥与
`source-metrics.py` 逐个盘点 `src/z_lowering/*.zig` 的 30 个文件；未编辑源码、未构建、未跑矩阵。
只读跑过 `python3 -B work/tools/gates/check-pub-visibility.py`（`files=31 declarations=311`，OK）与
`python3 -B work/tools/tidy-zig-layout.py --unused-imports`（OK）。复审期间观察到其他 agent 同时修改
`src/z_lowering/BodyPipeline.zig`（`BodyEmission` 在途重构）；落笔时另有 `src/z_lowering/Pass.zig`、
`docs/failure-handling.md`、`docs/glossary.md` 的未提交改动。本条**不评判这些在途形态**；下列行号、
函数形态与读数均按本会话读到的快照，处置前需重定位／重测。

**已核对的事实（处置时不用重查）**：

- `src/z_lowering.zig` 是 49 行门面，只重导 `lowerFnBody`；AST 桥取到的内部 import 图里
  **唯一的环是 `PlanTables ↔ Delivery`**，与 `docs/maintenance.md` §1.0 的解释一致。
- 依赖方向符合维护契约：`FailureChannel` 是叶；`AirView` 只依赖 `FailureChannel`；
  `TagSets`／`SpillPlan` 是叶；`SlotLayout` 依赖面最广（16 个内部模块），是耦合热点。
- 未发现 `@constCast`、`catch/orelse unreachable`、裸 `@panic` 或块体 `for` 后的分号；
  `pub-visibility` 与 `unused-imports` 两门只读运行均为绿。门面边界与 section-map 未在本轮重跑。
- 长函数／深度嵌套读数与上方“lowering pass 长尾过程体的拆分点”条目一致；本条**不重判**那份
  no-split 判词，只补模块边界、命名与 API 组织面的发现。

**高优先级：错位文档与封装泄漏**

- `src/z_lowering/PlanTables.zig:25` 的类型 doc 开头是“Emit one function from its plan: the
  prologue … then the recursive walk …”，描述的是发射流程而不是表；真正的表说明从下一句才开始。
  这是整文件拆分后残留的错锚点，读者会按它判断模块职责。修法：把这三行移到
  `BodyPipeline` 的相应方法或删除，只保留表自身说明；不要改代码语义。
- `src/z_lowering/SpillPlan.zig`（32 行）只有字段与 `deinit`（:28），算法在
  `LocalAddress.analyzeSpills`（`LocalAddress.zig:79`）；`PlanSession.reset`（`PlanSession.zig:103`）
  为了保留 `slot_of` 手工初始化 `SpillPlan` 的其余字段。这是两件事：文件名/归属让人以为有
  “计划”逻辑却只有数据袋；且 `SpillPlan` 新增字段时 `reset` 会静默保留旧值。修法：把
  “保留 slot 编号的 reset”收成 `SpillPlan` 自己的方法（例如 `resetPreservingSlots`），由
  `PlanSession.reset` 调用；命名层面再决定是否把数据袋改名或并入 owner。验收：reset 后
  `defs`／`ty_of`／计数清零而 `slot_of` 保留，spawn 后重建 plan 的既有语料不变。

**中优先级：跨文件使用的私有 token 类型**

多个跨文件调用的 `pub` 签名使用了文件内非 `pub` 的类型。Zig 靠枚举字面量推断可以编译，
但外部无法命名这些类型、无法写带类型的局部／辅助函数；`pub-visibility` 门只看已 `pub` 的声明，
看不到这种“根本不 pub”的契约。已定位的站点：

- `AirView.zig:21` 的 `FieldPtr` 由 `fieldPtrOf`（:27）返回，读方在 `TaskHead`／`FrameLayout`／
  `Delivery`；`AirView.zig:275` 的 `AbiSizeSite` 由 `abiSizeOrFail`（:299）接参，调用点在
  `TaskDrive`／`TaskSpawn`。
- `InstLoc.zig:40` 的 `ExpansionKind` 由 `findNextExpansion`（:54）接参，调用点在 `TaskDrive`／
  `TaskSpawn`；`SuspensionGraph.zig:1070` 的 `LiveAcrossSuspendKind` 由 `liveAcrossSuspend`（:35）
  接参，`SuspensionGraph.zig:88` 的 `DriveRootSet` 由 `driveRootSet` 返回。
- `Delivery.zig:157` 的 `ResultConsumer` 由 `resultConsumerOf`（:161）返回给 `PlanTables`；
  `SlotLayout.zig:38` 的 `ChildSlot` 由 `childSlotSummary`（:43）返回。
- `BodyTree.UsersIndex.usersCursor` 返回私有 `UsersCursor`、`AirView.BodyRef.cursor/range` 返回私有
  `BodyCursor`，同属这一类，但调用方目前都只用推断。

修法：先定策略再批量改——凡跨文件以字面量／返回值形式使用的 token 与结构，显式 `pub`；
只在本文件内出现的保持私有。不要为“让门绿”把所有私有类型公开。验收：`ast-check` +
`run-unit.sh z_lowering` + `gates.sh` 的 `pub-visibility`／`import-boundaries`。

**中优先级：`@ptrCast` 的布局 pin 不完整**

`FailureChannel.zig:16` 的 comptime pin 只断言 `@sizeOf(Air.Inst.Index) == 4` 与
`@sizeOf(Air.Inst.Ref) == 4`，但 pass 里多处把 `[]Index`／`[]Ref`／`[2]Ref` 与 `[]u32` 互转：
`AirView.zig:141,201`、`AirWriter.zig:296,297,358,359`、`InstLoc.zig:292,337,412,415,483,484`、
`AirChecks.zig:86`、`CallSite.zig:67`、`TaskSpawn.zig:164,175`、`Operands.zig:95`。
尺寸相等不保证对齐与步长相等；若枚举改成 align 1 的 4 字节表示，`@ptrCast` 到 `[]u32` 会静默错读。
修法：在 pin 旁补 `@alignOf` 与 `@sizeOf([2]Ref) == @sizeOf([2]u32)` 一类断言；只在确有
`@ptrCast` 的表示上 pin，不新增运行时成本。验收：`ast-check` + `run-unit.sh z_lowering`。

**中优先级：`LocalAddress` 的职责与命名疑点**

`LocalAddress.zig`（1036 行）实际包含 `buildUsersIndex`（users 边构建）、`analyzeSpills`（ spill 分析）、
`useRole`／`Flow.classify`（tag 角色与地址流）、`SpawnFirstCalls` 与 `decidePlacement`。文件名只说
“local address decisions”，读者会低估其内容；`UsersIndex` 的构建尤其更像 `BodyTree`／`Operands`
的职责。修法：先只记录，不动语义；可选方向是改名为更宽的 placement/flow 名，或把 users index
构建与 spill 分析外迁。约束：`analyzeSpills` 复用 `EmissionOrder.users`，迁移时保持
`check-walk-lockstep`／`frame-bytes` 的读数口径不变。

**低优先级：其余命名／归属疑点（逐条判断是否值得动）**

- `AirChecks.zig` 除 `checkLowered`／`assertLowered` 还拥有 `AirSnapshot` 事务；名字未覆盖回滚。
- `AirView.of(sema)` 返回持有 `air_instructions.slice()` 的 `Air` 值：注释说明视图每次重建、不可跨
  append 持有，但类型本身不阻止调用方绑定后增长；当前靠借用纪律与门守护，属可接受的 footgun，
  不是已见 bug。
- `AirWriter.zig` 的 `setMainBody` 与 `logAllocStore`（:393）收 `*Sema` 而非统一的 `*AirWriter`
  接收者，后者是 writer 文件里的诊断 helper。
- `BodyTree.dropFrameKeys`（frame key 撤回入口）与 body 扫描／索引同处一文件；模块名 body tree
  未覆盖 frame 注册生命周期，但依赖方向无害。
- `FrameLayout.zig` 的文件头自称 “Frame layout and prologue emission”，除布局还发
  `emitFrameAccess`／`emitResultPointer`／`emitEntryDispatch`；因共享组下标拆开成本高，倾向保留。
- `Diagnostics.zig` 为 `BodyTree.max_body_nesting` 反向依赖 `BodyTree`，只是取一个常量；可接受。
- `Failure.Internal.Check` 的 `.plan_audit`／`.body_tree_audit` 携带自由文本而非闭合 token，与
  “token 一处定义”的纪律略张力（源码注释已说明原因，不必急改）。
- `SuspensionGraph.liveAcrossSuspend`（`SuspensionGraph.zig:35`）既做查询，又在 back_edge 时写
  debug 事件；调用方传 `LiveAcrossSuspendKind` 只为给事件命名，`PlacementChecks` 则把它当查询参数。
  查询与计量关注点混在一起。`PlacementCounts` 名为“计数”却同时承担分区不变量断言。
- 容器下降逻辑在 `BodyTree.scanBodies`／`EmissionOrder.recordBody`／`InstLoc` 的三个递归／
  `EmittedBody`／`Emitter.emitBody` 多处复制；这是被 `body-containers`／`walk`／
  `suspension-graph-arms` 等门钉住的已知债，**不要顺手合并**，新增容器 tag 时按这些门同步。

**逐文件盘点结论（本会话；只记判断，不重抄已有判词）**

- 基础层：`FailureChannel` 失败分类／sink 集中且为叶，好；`TagSets` 编译期 tag 审计，好；
  `AirView` 的 `BodyRef` 偏移句柄文档充分，`of()` 的切片 footgun 与私有类型问题见上；
  `AirWriter` 的预容量 + `AssumeCapacity` 写法正确，`setMainBody`／`logAllocStore` 略异质；
  `SpillPlan` 见高优先级；`Diagnostics` 可接受。
- 读取/图层：`BodyTree` 的稠密表与容器目录集中；`Operands` 的反射式 walk + const/可写双实例化是
  正确抽象；`EmissionOrder` 的表归属清楚；`FlatPlan` 的借用切片生命周期已写明；`SuspensionGraph`
  是最大文件但函数中位数 8 行，`build` 是边目录；`InstLoc` 的定位+回写合理，递归重复见低优先级；
  `FrameLayout` 的组序 pin 严谨；`CallSite.decode` 是 guard 目录；`TaskHead` 范围略宽但围绕同一 ABI。
- 计划层：`PlanSession` 的 session 归属清楚，reset 问题见上；`PlanTables` 错位注释见上；
  `Delivery` 的联合让发射端 switch 穷尽，好；`LocalAddress` 见中优先级；`PlacementChecks`／
  `PlacementCounts`／`SlotLayout` 职责见上。
- 发射/入口层：`BodyPrologue` 的 `ReadSource` 联合消除了不可达组合，好；`Emitter` 的
  `emitBody`／`emitChildCall` 属目录与线性序，保持；`EmittedBody` 的 check/assert 分工清楚，
  `assertLocalPlacements` 5 层压平项已记在既有 deep-nesting 读数条目，不重复排期；
  `TaskDrive`／`TaskSpawn` 两个扩张器时序不同，**不要合并**，`SpawnSite.decode` 的 guard 目录
  判词已在既有不拆清单；`Pass.lowerFnBody` 是薄边界，175 own 行里 code 77 行，保留。

**术语澄清（防误合并，不是缺陷）**：需澄清的是 `FrameLayout` 与 `SlotLayout` 的区别，以及
“slot 是否就是 frame 的一个 field”。结论：在 frame 语境里是的（`appendLocalSlot` 返回字段下标），
但 `docs/glossary.md` 的 slot 外延更宽，还包括入口区 alloca 与 task `.done`／`.resuming` 载荷中的
存储单元。`FrameLayout` 输出 `frame_ty`、字段下标与 `emitFrameAccess`／`emitEntryDispatch`；
`SlotLayout` 输出“值 → 放置结果”的映射，写入 `local_stack`／`call_result_stack`／
`value_container_slot`／`local_slot` 等表，其中只有 `.frame` 分支调 `FrameLayout.appendLocalSlot`。

具体链路：`Delivery` 判消费者形状 → `PlacementChecks.zInstResultStaysInSegment` 判读是否跨挂起
→ `SlotLayout.ValuePlacementDecision.callResult` 给 `.direct`／`.stack`／`.frame` → 仅 `.frame` 调
`frame.appendLocalSlot(..., .call_result)` 写 `tables.call_result_slot`。`SlotLayout.init` 的五步
顺序契约（容器/loop-switch 放置 → local slot → store delivery 准入 → call tail → 交付放置）全在
高分析层；`FrameLayout` 只有组序单调与 group rank 的表示层约束。两者变更原因不同：字段顺序／
ABI 对齐属于表示约束，值是否占帧属于语义分析结果。**不要因为文件名相似就合并两个文件**；
可讨论的只是 `SlotLayout` 这个名字是否过宽，其 `init` 过长已由既有 deferred 条目覆盖。

**验收（处置时按改动面取，不强制一次全量）**：文档锚点改动跑 `ast-check` 与相应结构门；
涉及源码／日志／schema 的改动按 `docs/conventions.md` §2 的收口口径补 `run-unit.sh z_lowering`、
相关 `run-tests.sh` 关键词子集与 `gates.sh`；`BodyPipeline` 在途重构落地后须重取水线，不拿本条
的读数对账。回归钉：放置类改动看 `call-result-placement`／`locals-placement`／`frame-bytes`
与 `placement-reach`；失败与日志改动看 `failure-origins`／`log-schema`；模块边界看
`import-boundaries`／`pub-visibility`／`unused-imports`／`section-map`。

## 2. 当前水线（唯一基准）

指纹 `319522e4d7fc92a24652f861cf75d4f789b8b4a2427e2ddcf2f4ad988eeb58fc`
（`cat build/stage3/.source-stamp`；内容指纹，`LC_ALL=C`，跨机可比）。

本指纹上的读数（2026-11-20，Debug，批量）：`./work/build.sh` **BUILD OK**；
全量 `./work/run-tests.sh` **701/701 PASS**；`./work/run-reject.sh` **100/100 REJECT**；
`./work/run-unit.sh z_lowering` **44/44**；`./work/gates.sh` **pass=48 red=0 skip=0 (total=48)**。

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
本指纹的失败分类不变：`EmittedBody.check` 的重复 `z_label` id、`analyzeSpills` 的零宽定义与
`emitChildCall` 的缺 task 类型都走调用链已有的 `Failure`（`.check.emitted_body.label_id_duplicate`、
`.decode.air("spill-zero-width")`、`.decode.air("task-ty")`），失败可回滚并由 body 边界报告定位的
ICE；panic 只留给带不回去的站点，判据在 `failure-handling.md` 的“进程内失败”与“判定流程”。

ReleaseSafe / ReleaseFast / ReleaseSmall **未在本指纹复跑**（不复跑，不隐含通过）。

指纹与读数只代表**该次构建**；改动编译器源码后必须重建并重测（stale 守卫是权威判据），
不拿旧指纹对账。更早的水线与每轮读数在 git 历史里。
