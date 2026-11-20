# z-dialect 待办（open issues）

> 本文件只放两样：**当前 open 的事项**与**当前水线**。
> 已关闭实现的判词写在承载该规则的文档、源码注释与测试里；“不做”的裁定与重开判据在 `closed-issues.md`；
> 语义、窄拒绝与良构条件以 `z-spec.md` 为准；命令、报数口径、取证纪律与测量方法在 `conventions.md`
> （§2 命令，§4 取证）；失败与诊断在 `failure-handling.md`。过程与旧读数用 `git log` 查。

## 1. 当前 open 条目

新症状先登记为条目再动手，写明症状（可复现的命令或用例）、机理（哪张表／哪条边／哪段代码）、
修法、验收（钉子）与回归钉。准入以 `z-spec.md` §5.2 的窄拒绝清单为唯一的语义性拒绝；其余
“只准入 X”按 **NYI** 登记。结果位置与任务字段的良构条件见 `z-spec.md` §1.1、§5.2。

### drive 展开收进 zfn 事务边界

**症状**：`src/z_lowering/Pass.zig` 的 `lowerFnBody` 把三类 driver z 指令放在同一个
`driver_z_insts` 守卫里：`TaskDrive.expand` 对两种 body 都跑，随后 `if (!is_zfn)` 才给普通函数跑
`TaskSpawn.expand`；zfn 的 spawn 则由 `BodyPipeline.lowerZFnBody` 在帧发布后展开。读起来像 drive
阶段对 zfn 的 spawn 开了特例，而守卫又把不消费的 `z_spawn` 算进去（spawn-only 的 zfn 空跑一趟
drive 循环）。zfn 同时有两层 snapshot：Pass 的一层与 `lowerZFnBody` 外层的一层。

**机理**：`TaskDrive.expand` 只扫 `.drive`（`z_resume`/`z_cancel`），解码只依赖任务头的 `*@Task()`
类型、state union、result type 和 `entry` 字段，不依赖目标帧，所以可以在帧发布前展开。
`TaskSpawn.expand` 要在 `SpawnSite.decode` 里读目标 zfn 已发布的帧类型（`resolveChildFrameType`
查 `zcu.zfn_frame_types`，miss 则 `ensureFuncBodyUpToDate` 再查），自 spawn 与互 spawn 环都靠
“先发布、后展开”才成立；帧发布、spawn 展开、plan 重建与 `FrameSignature` 校验因此留在
`BodyPipeline` 内。展开是 append + splice，必须早于 plan 与发射：晚于发射会撞 `Emitter.emitBody`
的 `body-walk-tag` 拒绝臂和 `AirChecks.checkLowered` 的 `unlowered_z_inst`，也会破坏
`lowerZFnBodyInner` 的 `entry_air_len`／read-only plan 层断言。所以“先 `lowerZFnBody`、后展开三类”
不成立；可行的只是把 drive 展开挪进 zfn 事务内部、仍在 plan 之前。

**修法（用户裁定 2026-11-20，选中此重排）**：

1. `Pass.zig`：删掉 `driver_z_insts` 混合块、zfn 的 snapshot 及其 `defer`，并移除不再使用的
   `AirSnapshot`/`BodyTree` import。改成按 body 种类分两支：zfn 只调 `BodyPipeline.lowerZFnBody`，
   失败时仅 `try failures.absorb(err)`（回滚与 `dropFrameKeys` 已由 wrapper 完成）；普通函数按
   `z_resume + z_cancel` 与 `z_spawn` 两个守卫分别调 `TaskDrive.expand` / `TaskSpawn.expand`，
   各自 `catch |err| try failures.absorb(err)`。重写“Two steps, in this order”长注释；
   zcall/yield 冲突检查、`AirChecks.assertLowered` 与出口报告逻辑不动。
2. `BodyPipeline.zig`：import `TaskDrive`；在 `lowerZFnBody` 的 `AirSnapshot.capture` 之后、
   `lowerZFnBodyInner` 之前扫 tag 统计 `z_resume`/`z_cancel`，非零则调 `TaskDrive.expand`。
   失败路径与 inner 的 catch 同形：`sink.absorb(err)` → `snapshot.restore(sema)` →
   `BodyTree.dropFrameKeys(pt, func_index)` → `return error.ZLoweringFail`；`absorb` 抛出的 OOM
   按现有语义不 restore。更新 wrapper 的 doc comment，说明 snapshot 现在从 drive 展开覆盖到 check；
   `lowerZFnBodyInner`、帧发布与 spawn 展开的 `FrameSignature` 校验均保持原位不动。
3. 文档：`docs/glossary.md` 的 driver 行删掉 `driver_z_insts` 锚点，保留“driver 含 spawn 首驱”的
   概念并把落点改指 `lowerFnBody` / `lowerZFnBody`；`docs/failure-handling.md` 的 expansion 段补明
   zfn 的 drive 展开由 `lowerZFnBody` 外层 snapshot 包住、失败同形回滚。`docs/z-spec.md` 无阶段
   顺序契约，不改。

**验收**：结构判据是 `Pass.zig` 不再有 `driver_z_insts`、不再有夹在 drive 调用后的 `if (!is_zfn)`，
且 zfn snapshot 只剩 `lowerZFnBody` 一处；失败语义判据是最早拒绝仍留在 `failures.first`，`restore`
回到 drive 展开之前，`not_lowered_without_z_inst` 出口仍能报告、不重复诊断，`AirChecks.assertLowered`
仍通过。落地按结构重构收口：`git diff` → `ast-check` → `work/build.sh` → `run-unit.sh z_lowering`
→ `run-tests.sh`（全量）→ `run-reject.sh` → `gates.sh`；门红时更新源码事实/锚点，不放宽断言。

**回归钉**：`tests/spawn-self-recursive.zig`、`tests/spawn-mutual-recursive.zig` 钉住帧发布与
spawn 展开的环；`run-reject.sh` 的 resume/cancel 用例钉住报文不变成第二条诊断；门 `z-unlowered`、
`failure-origins`、`unused-imports`、`glossary`、`source-doc-refs` 最容易受结构移动影响。

**不做**：不要把 `TaskSpawn.expand` 一并搬出 `BodyPipeline`；不要把 drive 展开放到 plan 之后或
`lowerZFnBody` 之后（发射器拒绝臂、checkLowered、`entry_air_len` 三处都会挡）。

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
