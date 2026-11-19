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

**症状**：本条目剩余的长尾过程体（读数 2026-11-18，`source-metrics.py`；位置按函数名重定位）：

| 函数 | 位置 | own / code | 标签行 | 嵌套 |
|---|---|---|---|---|
| `lowerBody` | `src/z_lowering/BodyPipeline.zig:206` | 337 / 229 | 4 | 3 |
| `SlotLayout.init` | `src/z_lowering/SlotLayout.zig:214` | 206 / 125 | 11 | 2 |

**机理**：`lowerBody` 的顺序本身就是契约（read-only 半段 → 第一个 append → mutation 点），每个
相位都带一段说明，长度来自「相位多」而不是「单步绕」；`SlotLayout.init` 的四个决策彼此独立
（pc/param 槽、loop-switch alloca、value container、局部提升），可以按决策拆。

**修法**（每项一个提交，均为纯重构）：

- `lowerBody`：只按它自己的相位切——读-only 半段与 mutation 之后的半段各成一个函数，driver 保留
  完整相位序列。判据：读 driver 的人仍能按顺序看到每个会 append 的相位；把顺序拆散到互相看不见的
  函数里，比这 338 行更糟。
- `SlotLayout.init`：四组决策彼此独立（pc/param 槽、loop-switch alloca、value container、局部
  提升），顺手改到它时再拆，不单独排期。

**不拆清单**（这些长函数不是坏味道，理由随行）：

- `OperandWalker.visit`（`src/z_lowering/Operands.zig:314`）：216/221 个 `Air.Inst.Tag` 的 payload 形状目录，226 行标签、
  25 个 arm；`walk` 门按 arm 与上游 `Liveness.analyzeInst` 逐条对表。要动只动复合 arm
  （`aggregate_init`、`assembly`、`atomic_rmw`、`vector_store_elem`、`shuffle_*`），switch 本身保持
  纯分派。
- `LocalAddress.useRole`（`src/z_lowering/LocalAddress.zig:349`）、`Flow.classify`（`src/z_lowering/LocalAddress.zig:671`）：tag 角色目录；`else => .escape`
  是 `maintenance.md` §1.1 写明的 fail-closed，不是漏写。
- `Emitter.emitBody`（`src/z_lowering/Emitter.zig:755`）、`OperandWalker.visitExtra`（`src/z_lowering/Operands.zig:185`）：同一形状，分别由
  `tag-placement` 与 `walk` 钉住。
- `SpawnSite.decode`（`src/z_lowering/TaskSpawn.zig:146`）：31 条 guard 拒绝，线性可读，拆开反而要跳转。
- `lowerFnBody`（`src/z_lowering/Pass.zig:29`）：own 179 行里 code 只有 82 行，长度来自 rationale，正是仓库要求的写法。

**整文件拆分的前提已具备**：源码读取门统一走 pass 源码集合，`section-map` 逐文件校验 banner，
`import-boundaries` 守 `foo.zig` + `foo/` 的模块边界；按 `docs/conventions.md` §7 的文件名规则拆分即可。
上面各条长函数的拆与不拆判词仍然逐条适用。

**待排期：六条未判词的 long-body**（读数 2026-11-16，树 `f41e0276`；位置按当前树重定位）：
不拆清单覆盖七条有明确形状理由的长函数；`source-metrics.py` 仍报告六条 long-body 两边都没有归属：

| 函数 | 位置 | own / code | 标签行 | 嵌套 |
|---|---|---|---|---|
| `SuspensionGraph.build` | `src/z_lowering/SuspensionGraph.zig:885` | 171 / 131 | 12 | 5 |
| `expandSpawnOne` | `src/z_lowering/TaskSpawn.zig:376` | 148 / 100 | 2 | 3 |
| `Emitter.emitSwitch` | `src/z_lowering/Emitter.zig:595` | 132 / 99 | 0 | 4 |
| `dominatorIntervals` | `src/z_lowering/EmittedBody.zig:138` | 125 / 117 | 0 | 4 |
| `Emitter.emitChildCall` | `src/z_lowering/Emitter.zig:456` | 119 / 92 | 0 | 2 |
| `BodyTree.walkBody` | `src/z_lowering/BodyTree.zig:378` | 101 / 95 | 8 | 3 |

这六条不能套用同一条判据：`dominatorIntervals` 无标签、无 arm，是纯算法；`Emitter.emitSwitch`
无标签、4 层嵌套，是发射相位；`BodyTree.walkBody` 的 8 行标签是容器种类分派；`expandSpawnOne`
与 `emitChildCall` 是 spawn/zcall 的发射相位；`SuspensionGraph.build` 的 12 个 arm 是控制流边目录
（另有 5 层控制嵌套），与 `Emitter.emitBody` 同形，`suspension-graph-arms` 按 arm 对表。

**处置（排期评估，不在本条的拆分提交内）**：逐条用 `source-metrics.py` 的 own/code、标签行、
arm、嵌套读数判断 split 或 no-split；split 按本条“修法”的验收（纯重构、四条水线命令、
`perf-baseline.md` 读数不变），no-split 把理由写进上方“不拆清单”。优先级：
`dominatorIntervals`（120+ code、无标签，最像可拆的纯算法）与 `BodyTree.walkBody`（先确认它是否
只是容器目录）先评估；`expandSpawnOne`/`emitChildCall` 随 spawn/zcall 主题；`SuspensionGraph.build`
先确认按 arm 拆是否只是把 switch 摊成 12 个一臂函数，判词随 suspension graph 主题；
`Emitter.emitSwitch` 最后（发射序敏感）。六条都有判词后，本条目的 long-body 账才闭合。

**回归钉（候选，按最终判词取）**：`dominatorIntervals` 的三条单测与 `run-unit.sh z_lowering`；
`BodyTree.walkBody` 的 `body-containers`；`Emitter.emitSwitch` 的 `dispatch-shape`/`body-containers`；
`SuspensionGraph.build` 的 `suspension-graph-arms` 与 `SuspendCrossingFixture` 单测；
`expandSpawnOne` 的 `run-tests.sh spawn`；`Emitter.emitChildCall` 的 `run-tests.sh zcall` 与
`zcall-frame-transfer`/`zcall-pc-store`/`zcall-tail-cancel`。

**验收**：重建 stage3 后，`perf-baseline.md` 的帧／指令读数与 §2 水线相等（指纹会变），
`./work/run-tests.sh`、`./work/run-reject.sh`、`./work/run-unit.sh z_lowering`、`./work/gates.sh`
四条全绿。拆分若改变发射序或放置计数，那是行为改动，不是重构。

**回归钉**：`lowerBody` 动 `air-data`、`body-containers`、`suspension-graph-arms`、
`dispatch-shape` 与 `zcall-frame-transfer`、`zcall-pc-store`、`zcall-tail-cancel`。

### `FailureOr` 的拒绝路径不触发 `errdefer`：内部构造改原生 `E!T` + 旁路 payload

**状态**：方向已确认，未排期实现；源码保持只读。落地时同步修改 `docs/failure-handling.md`
的“判定流程”第 3 条与 `work/tools/gates/check-failure-origins.py` 的纪律说明，不改 `z-spec.md`
的语义。

**症状**：`decode`（`src/z_lowering/CallSite.zig`）在 `.user_args = .empty` 之后写
`errdefer site.user_args.deinit(gpa)`，但 `.failure` 是成功值返回，`errdefer` 不执行。当前所有
`.failure` 都在列表填充之前，故没有泄漏；该 `errdefer` 在任何路径上都不释放非空列表，是死代码。
`SpawnSite.decode`（`src/z_lowering/TaskSpawn.zig`）、`EmittedBody.buildDefinitions` 与
`SuspensionGraph.build`（均在 `src/z_lowering/`）则是先分配再可能拒绝，分别用手写 `deinit` 与
`graph_transferred` 标志补洞。

**机理**：Zig 的 `errdefer` 只绑定 error union 的错误出口；`FailureOr(T)` 把“值或已分类拒绝”
做成值返回，等于把拒绝从原生错误路径上挪走。`Failure` 自身不持有堆资源（审计原因字段是静态
token），可以安全放在栈上旁路；缺的是让构造期重新走真错误路径的机制。

**修法（当前方向）**：

- 公共契约不变：跨步骤仍返回 `Zcu.SemaError!FailureOr(T)`；body boundary 与 expansion loop
  继续保留 first cause、措辞与回滚。
- 只在“分配之后仍可能拒绝”的内部 decoder / builder 里，用失败通道模块内的错误集
  `pub const Error = Zcu.SemaError || error{ZLoweringFail}` 与边界局部 sink
  `FailureSink { first: ?Failure }`。拒绝时调用 `sink.refuse(helperReturnedFailure)`：写入
  first-cause sticky 字段，返回 `error.ZLoweringFail`；半构造对象的清理回到原生 `errdefer`。
- 命名的两层作用域要分清：类型名 `Error` 是模块词法作用域，`FailureChannel.Error` 已经点明归属，
  短名符合上游的 `Verify.Error` / `Scanner.Error` 习惯；error value 名是全局命名空间，所以 tag
  必须带 `ZLowering` 前缀，`ZLoweringFail` 与 `AnalysisFail`／`MakeFailed` 同族。裸 `error.Fail`
  或 `error.Refused` 会与其它模块的同名 error 合并。该 tag 不加入 `Zcu.SemaError`，只允许出现在
  内部 `Error` 集合，必须在边界适配器内消费，不放行到 Sema／Compilation 层。
- `FailureSink` / `sink` 描述它接住的是 `Failure` 值；方法叫 `refuse` 而非 `fail`／`record`：
  文档里 `fail*` 专指“写诊断并返回错误”，这里只暂存未措辞的原因，措辞仍在边界。
- 边界适配器把 `error.ZLoweringFail` 翻回 `.failure`（`sink.first orelse abortCompilation(...)`），
  `OutOfMemory` 与 `AnalysisFail` 原样传播。
- sink 归边界所有、沿调用链显式传入，不写 `zcu.failed_analysis`。现有 failure helper 继续
  “写 origin 日志并返回分类原因”：多数直接返回 `Failure`，`spawnRefusal` 返回 `FailureOr(T)`；
  sink 只接住其中的 `Failure`，必要时经 `failureOrNull()` 取回。
  `check-failure-origins.py` 的日志与原因同源约束不变。
- 先落 `SpawnSite.decode`、`EmittedBody.buildDefinitions`、`SuspensionGraph.build` 这三处已有人工
  清理的形状；`decode` 当前无需清理，最小处理是删掉死 `errdefer`，与范式统一时再迁。

**摩擦（落地前要认账）**：签名多一层 `catch`／适配与一个 sink 参数；`spawnRefusal` 现在返回
`FailureOr(T)` 而非裸 `Failure`，sink 路径要么加一个裸 `Failure` 伴生 helper，要么在调用点取
`failureOrNull()`，且不能破坏门对它的分类约定；first cause 的记录点从 body
boundary 下移到 leaf sink，文档与门里“只有 body boundary 记 first cause”的措辞必须同步；
`error.ZLoweringFail` 一旦漏出边界就会污染上层错误集；sink 漏写由 `refuse()` 单一入口与
`sink.first orelse abortCompilation(...)` 兜底；迁移期间两种运输形态并存，选择依据只能是
“拒绝是否发生在分配之后”，不能随意混用。OOM 仍走 `Zcu.SemaError`，不能因为 sink 存在就伪装成拒绝。

**验收**：`./work/run-tests.sh zcall spawn`、`./work/run-reject.sh`、`./work/run-unit.sh z_lowering`
与 `./work/gates.sh --only failure-origins` 全绿；`docs/failure-handling.md` 的判定流程与门的纪律
说明同批更新；不声明新水线，源码改动后按 `conventions.md` 的口径重建重测。

**回归钉**：分配后拒绝的三处调用链与已有 origin：
`src/z_lowering/TaskSpawn.zig` 的 `callee-func-type-unavailable`、
`src/z_lowering/EmittedBody.zig` 的 `duplicate`、
`src/z_lowering/SuspensionGraph.zig` 的 first cause 路径；边界适配处钉住
`error.ZLoweringFail` 不外泄。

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
本指纹的失败运输口径：`EmittedBody.check` 的重复 `z_label` id、`analyzeSpills` 的零宽定义与
`emitChildCall` 的缺 task 类型都走调用链已有的 `Failure`（`.check.emitted_body.label_id_duplicate`、
`.decode.air("spill-zero-width")`、`.decode.air("task-ty")`），失败可回滚并由 body 边界报告定位的
ICE；panic 只留给带不回去的站点，判据在 `failure-handling.md` 的“进程内失败”与“判定流程”。

ReleaseSafe / ReleaseFast / ReleaseSmall **未在本指纹复跑**（同日裁定：不复跑），不隐含通过。

指纹与读数只代表**该次构建**；改动编译器源码后必须重建并重测（stale 守卫是权威判据），
不拿旧指纹对账。更早的水线与每轮读数在 git 历史里。
