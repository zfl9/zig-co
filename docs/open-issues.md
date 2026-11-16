# z-dialect 待办（open issues）

> 本文件只放两样：**当前 open 的事项**与**当前水线**。
> 已关闭实现的判词写在承载该规则的文档、源码注释与测试里；“不做”的裁定与重开判据在 `closed-issues.md`；
> 语义、窄拒绝与良构条件以 `z-spec.md` 为准；命令、报数口径、取证纪律与测量方法在 `conventions.md`
> （§2 命令，§4 取证）；失败与诊断在 `failure-handling.md`。过程与旧读数用 `git log` 查。

## 1. 当前 open 条目

新症状先登记为条目再动手，写明症状（可复现的命令或用例）、机理（哪张表／哪条边／哪段代码）、
修法、验收（钉子）与回归钉。准入以 `z-spec.md` §5.2 的窄拒绝清单为唯一的语义性拒绝；其余
“只准入 X”按 **NYI** 登记。结果位置与任务字段的良构条件见 `z-spec.md` §1.1、§5.2。

### `z_lowering.zig` 长尾过程体的拆分点

**症状**：体量分布本身不坏（`python3 work/tools/instruments/source-metrics.py`；读数 2026-11-15，树 `567b7e7f`：
399 个函数，own 中位 9 行、p90 61、p99 251、max 358），但默认阈值下 18 条 long-body（>80 code
行）与 7 条 deep-nesting（≥5 层）集中在几个过程体上，且它们的长度不是注释或标签堆出来的：

| 函数 | 位置 | own / code | 标签行 | 嵌套 |
|---|---|---|---|---|
| `BodyPrologue.rewriteStorage` | `src/z_lowering.zig:14242` | 251 / 208 | 9 | 5 |
| `checkEmittedBody` | `:11983` | 205 / 164 | 5 | 6 |
| `reportPlacementCounts` | `:13802` | 296 / 226 | 0 | 2 |
| `emitPlan` | `:15114` | 338 / 230 | 4 | 3 |
| `SlotLayout.init` | `:13314` | 198 / 123 | 11 | 2 |

**机理**：这几处是过程体量的长尾，不是目录型长尾——同一份读数里 `OperandWalker.visit` 的 358
行有 226 行是 switch 标签（见下方不拆清单），而上面五个的标签行都不到 12 行。具体到各自的成因：
`rewriteStorage` 把一个参数的四类读者（prologue、cleanup group、container preheader、plain）连同
分组、发射与重定向写在一个循环体里（`:14249–14454`，206 行）；`checkEmittedBody` 把五段互不共享
状态的步骤串成一条流水线（建表、双出口、重复定义、对齐、可见性），最内层还在失败路径上线性扫描
候选指令（`for (0..sema.air_instructions.len)`）；
`reportPlacementCounts` 把七个放置组的统计与断言顺序摊开，各组的 tally 互不共享、只在末尾汇总；
`emitPlan` 的顺序本身就是契约（read-only 半段 → 第一个 append → mutation 点），每个相位都带一段
说明，长度来自「相位多」而不是「单步绕」。

**修法**（每项一个提交，均为纯重构）：

- `rewriteStorage`：把参数循环体抽成 `rewriteParamReaders(arg_inst, slot_pos)`，`rewriteStorage`
  退化成 param / local / ret_ptr 三个循环。循环里的 7 个临时 list（含两个 group 表）收进一个
  `ParamReaders`（带 `deinit`）；每个参数的收尾是 7 条 `defer`。五项里单块最大（206 行），收益最大。
- `checkEmittedBody`：拆成建 block 表、双出口前提、重复定义、slot 对齐、逐指令可见性五个函数；
  形参收进一个 `EmittedBody`（`sema`、`body`、`frame_base`、`result_ptr`、`done_label`、
  `yield_label`、`missed_refs`、`gpa`）。失败消息字面量原样搬——`guard` 门按消息文本钉钉子。
- `reportPlacementCounts`：按放置组拆成返回 tally 的函数，末尾求和；11 个 `alwaysAssert` 跟着
  各自的组走，跨组一致性断言留在调用点。它只写日志、不动 AIR，是五项里风险最低的。
- `emitPlan`：只按它自己的相位切——读-only 半段与 mutation 之后的半段各成一个函数，driver 保留
  完整相位序列。判据：读 driver 的人仍能按顺序看到每个会 append 的相位；把顺序拆散到互相看不见的
  函数里，比这 338 行更糟。
- `SlotLayout.init`：四组决策彼此独立（pc/param 槽、loop-switch alloca、value container、局部
  提升），顺手改到它时再拆，不单独排期。

**不拆清单**（这些长函数不是坏味道，理由随行）：

- `OperandWalker.visit`（`:2975`）：216/221 个 `Air.Inst.Tag` 的 payload 形状目录，226 行标签、
  25 个 arm；`walk` 门按 arm 与上游 `Liveness.analyzeInst` 逐条对表。要动只动复合 arm
  （`aggregate_init`、`assembly`、`atomic_rmw`、`vector_store_elem`、`shuffle_*`），switch 本身保持
  纯分派。
- `LocalAddress.useRole`（`:8839`）、`Flow.classify`（`:9161`）：tag 角色目录；`else => .escape`
  是 `maintenance.md` §1.1 写明的 fail-closed，不是漏写。
- `Emitter.emitBody`（`:11246`）、`OperandWalker.visitExtra`（`:2820`）：同一形状，分别由
  `tag-placement` 与 `walk` 钉住。
- `SpawnSite.decode`（`:5572`）：31 条 guard 拒绝，线性可读，拆开反而要跳转。
- `lowerFnBody`（`:2050`）：own 179 行里 code 只有 82 行，长度来自 rationale，正是仓库要求的写法。
- **整文件拆成多个 `.zig`**：15 个门脚本（含 `teeth` 的取证脚本）硬编码 `src/z_lowering.zig` 这个
  路径（`walk`、`borrows`、`view-liveness`、`tag-placement`、`air-data`、`body-containers`、
  `section-map` 等），`section-map` 还钉住 banner 与顺序；拆文件的代价远大于收益，要减负就在文件内
  收敛。

**待排期：五条未判词的 long-body**（读数 2026-11-16，树 `f41e0276`；上表保持 2026-11-15 的水线）：
拆分表只覆盖五条“相位多/分支多”的过程体，不拆清单只覆盖七条有明确形状理由的长函数，另有
`buildSuspensionGraph` 由条目 2 的 `initFields` 收敛；`source-metrics.py` 仍报告五条 long-body
两边都没有归属：

| 函数 | 位置 | own / code | 标签行 | 嵌套 |
|---|---|---|---|---|
| `expandSpawnOne` | `src/z_lowering.zig:5830` | 148 / 100 | 2 | 3 |
| `Emitter.emitSwitch` | `:11436` | 132 / 99 | 0 | 4 |
| `dominatorIntervals` | `:12110` | 125 / 117 | 0 | 4 |
| `Emitter.emitChildCall` | `:11297` | 119 / 92 | 0 | 2 |
| `BodyTree.walkBody` | `:4150` | 101 / 95 | 8 | 3 |

这五条不能套用同一条判据：`dominatorIntervals` 无标签、无 arm，是纯算法；`Emitter.emitSwitch`
无标签、4 层嵌套，是发射相位；`BodyTree.walkBody` 的 8 行标签是容器种类分派；`expandSpawnOne`
与 `emitChildCall` 是 spawn/zcall 的发射相位。`emitChildCall` 在条目 3 的失败运输修复里被触及，
但那次只改通道，不改体量。

**处置（排期评估，不在本条的五项拆分提交内）**：逐条用 `source-metrics.py` 的 own/code、标签行、
arm、嵌套读数判断 split 或 no-split；split 按本条“修法”的验收（纯重构、四条水线命令、
`perf-baseline.md` 读数不变），no-split 把理由写进上方“不拆清单”。优先级：
`dominatorIntervals`（120+ code、无标签，最像可拆的纯算法）与 `BodyTree.walkBody`（先确认它是否
只是容器目录）先评估；`expandSpawnOne`/`emitChildCall` 随 spawn/zcall 主题；`Emitter.emitSwitch`
最后（发射序敏感）。五条都有判词后，18 条 long-body 的账才闭合。

**回归钉（候选，按最终判词取）**：`dominatorIntervals` 的三条单测与 `run-unit.sh z_lowering`；
`BodyTree.walkBody` 的 `body-containers`；`Emitter.emitSwitch` 的 `dispatch-shape`/`body-containers`；
`expandSpawnOne` 的 `run-tests.sh spawn`；`Emitter.emitChildCall` 的 `run-tests.sh zcall` 与
`zcall-frame-transfer`/`zcall-pc-store`/`zcall-tail-cancel`。

**验收**：重建 stage3 后，`perf-baseline.md` 的帧／指令读数与 §2 水线相等（指纹会变），
`./work/run-tests.sh`、`./work/run-reject.sh`、`./work/run-unit.sh z_lowering`、`./work/gates.sh`
四条全绿。拆分若改变发射序或放置计数，那是行为改动，不是重构。

**回归钉**：`rewriteStorage` 动 `zfn-param-load`、`local-address-reach`、`placement-reach`、
`borrows`、`view-liveness`；`checkEmittedBody` 动 `failure-origins`、`guard`、`placement-reach`；
`reportPlacementCounts` 动 `log-schema`、`placement-reach`；`emitPlan` 动 `air-data`、
`body-containers`、`suspension-graph-arms`、`dispatch-shape` 与 `zcall-frame-transfer`、
`zcall-pc-store`、`zcall-tail-cancel`。

### `z_lowering.zig` 的两处结构性重复：`SuspensionGraph` 零初始化与 `air_extra` 引用串

**症状**：

- `SuspensionGraph` 的 11 个字段（`resume_of`、`suspend_bit`、`suspend_nodes`、`is_yield`、
  `is_continuation`、`query_seen`、`query_stack`、`can_reach_suspend`、`reach`、`cut_rows`、
  `cut_queued`）在 `buildSuspensionGraph`（`:8244`）与 `SuspendCrossingFixture.init`（`:7559`）
  各写一遍 `alloc` + `@memset`。生产 builder 与单测夹具的字段集必须一致，一致性靠两处逐行相像维持；
  加一个字段漏一处，夹具就带着未初始化字段跑（`deinit` 逐个 `free`，读到野指针就崩）。
- “走一段 `air_extra` Ref”的循环在 `OperandWalker` 里出现五次：`.call` 参数表（`:2891`）、
  `.z_spawn` 的固定 5 个 Ref（`:2921`）、`.z_spawn` 的尾部 init args（`:2929`）、`.assembly` 的
  outputs+inputs（`:3229`）、`.aggregate_init` 的逐元素（`:3100`）。五份都重复同一句调用形状
  `visitOperand(@as(Air.Inst.Ref, @enumFromInt(x.*)), walker.writableExtra(x), ctx)`，而
  `writableExtra` 的指针约定是这几处唯一的出错点——`walk` 门钉的是偏移表，不是这个写法。

**机理**：两处都是同一件事按字段／按 arm 抄了多份。零初始化块缺一个共享构造入口；引用串循环缺一个
按 `(start, count)` 调用的入口，因为 `writableExtra` 要求拿到 `*u32`。

**修法**：

- `SuspensionGraph.initFields(gpa, node_count, suspension_count)`：返回已零初始化的图，builder 再填
  `offsets`，fixture 再 `dupe` 自己的 `offsets`／`succ`；`deinit` 与字段清单保持一处对应。
- `OperandWalker.visitRefRun(start, count, ctx)`：五个 arm 各留一行调用；`.z_spawn` 的固定 5 个与
  `.aggregate_init` 的元素起点都落在同一入口上。

**验收**：行为零变化，四条水线命令全绿，`perf-baseline.md` 的读数与 §2 相等；`source-metrics.py`
里 `visit` 的 arm 数（25）与标签行（226）不变，`buildSuspensionGraph` 的 code 行下降。

**回归钉**：`walk`、`borrows`、`view-liveness`、`log-schema`、`failure-origins` 全绿；
`SuspendCrossingFixture` 的图仍与生产 builder 同形。

### `z_lowering.zig` 的失败运输错位：能返回 `Failure` 的步骤在 panic

**症状**：同一个事实在两处走了不同通道：一处返回已分类的 `Failure`，另一处 `abortCompilation`。
行号取自 `f7e162e9`，改动后按函数名重定位。

| 事实 | 返回 `Failure` 的一侧 | panic 的一侧 |
|---|---|---|
| `zcu.typeToFunc(callee_func_ty)` 读不到 | `SpawnSite.decode` → `spawnRefusal("callee-func-type-unavailable")`（`.decode.spawn`） | `SpawnSite.decode` → `abortCompilation("spawn callee lost its function type between decode steps")` |
| body tree 少一个容器子体 | `Emitter.emitSwitch` → `.decode.air("body-walk-switch-*")` | `buildSuspensionGraph` 的 `a laid-down … owns no … body` 一族 |

**机理**：`Failure.Internal` 与 `abortCompilation`/`alwaysAssert` 不是严重性两级，而是同一个判断
（编译器自己的错）的两种运输方式：能带回 body 边界、能回滚、能定位报错的走 `Failure`；带不回去的
（没有 `Failure` 成员或措辞、调用点没有函数级定位、返回会泄漏或留下半套状态）才 panic。上面两处都在能带回
`Failure` 的调用链上（`buildSuspensionGraph` 需要先抬 helper 签名），所以是运输选错，不是分类选错。

各自的成因不同：

- `SpawnSite.decode` 是清理约束：`site` 已经 `errdefer site.deinit(...)`，而 `.failure` 返回
  不触发 `errdefer`，直接返回会泄漏两个 list。它需要的是显式 `deinit`，不是 panic。
- `buildSuspensionGraph` 的四个 helper（`bodyEntry`、`fallThrough`、`containerEntry`、`fallOffBody`）
  返回裸 `u32`，没有失败可以带；图构造又跑在 `buildPlan` 里，先于发射器，所以 `emitSwitch` 同事实的
  `.decode.air` 实际上够不到。

文档现在写了两条轴（`docs/failure-handling.md` 的“进程内失败”与“判定流程”），代码里这两处仍
按各自的承载能力各判一次，于是同一事实漂移成了两种通道。本条的修法是让代码跟上那条规范。

**修法**（每项独立提交；`SpawnSite.decode` 不改变分类，只改运输）：

- `SpawnSite.decode`：`site.deinit(zcu.gpa)` 后返回与 `:5643` 相同的
  `spawnRefusal(SpawnSite, "callee-func-type-unavailable", null)`。`errdefer` 不随 `.failure` 返回
  执行，这一步不能省。
- `buildSuspensionGraph`：先做决定再动。A）抬签名：返回 `FailureOr(SuspensionGraph)`，四个 helper
  改成 `?u32` 或 `Zcu.SemaError!u32`，把同一类 panic 全部消掉；B）写边界：声明“派生图构造 panic，
  发射阶段的读取才报告”，并在两处注释里说清 `emitSwitch` 那两条是防御还是死分支。不动之前不要先用
  “统一”的名义改发射器——图先跑，改它不会改变实际行为。

**验收**：`./work/run-unit.sh z_lowering` 全绿；`./work/gates.sh --only failure-origins,guard,log-schema`
全绿（新增的 `failure:` 行必须出自助手；`internal` note 不在 `guard` 的钉子清单里）；panic 改
failure 后，用户看到的是定位的 `internal compiler error`（note 随成员措辞），不再是崩溃；
`SpawnSite.decode` 的显式 `deinit` 必须让 `spawn` 家族无泄漏地跑完；这些路径没有外部可触发的用例，
验收靠单测与门。

**回归钉**：`./work/run-tests.sh spawn`；`buildSuspensionGraph` 若抬签名，
`suspension-graph-arms` 与 `SuspendCrossingFixture` 的单测必须同步。

**不动清单**（不是错位）：`decodeCallSite` 的阶段级 `decode` origin（文档允许）；其余
`spawnRefusal` 的 `.decode.spawn`（Sema 已产出的部件）；`internal.unlowered_z_inst`（终端 fallback）；
`emitPlan:15576`、`:15821` 的两个 panic（顺序/记账矛盾，没有成员能装）；`lowerFnBody` 的前置 panic
（ctx 类型未验证、zcall 与 `@yield` 混用、缺 snapshot、unlowered 无 tag、报告无 first cause）；frame layout 与 task head 的 `alwaysAssert`（没有失败成员、没有函数级定位）；
`shape.instruction` 只对四个 builtin 有措辞（`walkUnsupportedNote:2044` 的 `else` 由 `walk` 门挡着），
不要为它加第二个 panic 面。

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
`deliveryCellOf`；`markDeliveryCells` 同步收窄：只有确定会走读回路的单元才标进帧（否则白占槽）。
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

> 2026-11-16 的 for iterator 合并（`22cc8a4c`）改了 Sema，源指纹已变化；本节的 `375fe…`
> 指纹与 700/700 读数早于该合并。合并后已验证全量 701/701、反例 100/100、单元 91/91、
> gates 44/44，但 z-lowering 专用放置/帧读数尚未在新指纹上重取；重取前不要把本节当现行基准。

指纹 `375fe90c2b2bd30ae42ed37877c79dae06730022cca72ddb37d8754289d470c0`
（`cat build/stage3/.source-stamp`；内容指纹，`LC_ALL=C`，跨机可比）。

本指纹上的读数（2026-11-16）：`./work/build.sh` **BUILD OK**（增量 4m24s）；
全量 `./work/run-tests.sh` **700/700 PASS**（Debug，批量，`ZIG_CO_ZFLAGS="--debug-log z_lowering"`）；
`./work/run-reject.sh` **100/100 REJECT**；`./work/run-unit.sh z_lowering` **42/42**；
`./work/gates.sh` **pass=44 red=0 skip=0 (total=44)**。
十六例 store-delivery 钉子（`check-placement-reach.py`）：`prologue-stable`／`global-target`／
`global-field`／`param-target`／`param-target-loop`／`derived-field`／`derived-param-cast`／
`derived-param-field`（**`direct=2`**，两个 zfn）／`derived-index`（**`direct=1`**）／
`threadlocal-target`／`threadlocal-field` 与三条线程投递（`threadlocal-folded-const`、
`threadlocal-cross-thread`、`threadlocal-frozen-arg`）均 **`direct=1`**；反向对照 `rewritten-cell`
（单元写两次）**`direct=0 stack=2`**，`derived-index-runtime`（运行期索引）**`direct=0 stack=1`**。
语料级聚合（同一批量日志求和）：`call-result-placement total=364 direct=85 stack=211 frame=68`。

帧字节与 placement 的逐例读数不算水线：`conventions.md` §2 已裁定 `ZIG_CO_NO_BATCH=1` **不是第二遍水线**
（用户裁定 2026-11-09），它是逐例仪器的取证手段。那类读数属于 `perf-baseline.md`，按需重取。
本指纹的失败运输口径：`checkEmittedBody` 的重复 `z_label` id、`analyzeSpills` 的零宽定义与
`emitChildCall` 的缺 task 类型都走调用链已有的 `Failure`（`.check.emitted_body.label_id_duplicate`、
`.decode.air("spill-zero-width")`、`.decode.air("task-ty")`），失败可回滚并由 body 边界报告定位的
ICE；panic 只留给带不回去的站点，判据在 `failure-handling.md` 的“进程内失败”与“判定流程”。

ReleaseSafe / ReleaseFast / ReleaseSmall **未在本指纹复跑**（同日裁定：不复跑），不隐含通过。

指纹与读数只代表**该次构建**；改动编译器源码后必须重建并重测（stale 守卫是权威判据），
不拿旧指纹对账。更早的水线与每轮读数在 git 历史里。
