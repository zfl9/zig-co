# z-dialect 待办（open issues）

> 本文件只放两样：**当前 open 的事项**与**当前水线**。
> 已关闭实现的判词写在承载该规则的文档、源码注释与测试里；“不做”的裁定与重开判据在 `closed-issues.md`；
> 语义、窄拒绝与良构条件以 `z-spec.md` 为准；命令、报数口径、取证纪律与测量方法在 `conventions.md`
> （§2 命令，§4 取证）；失败与诊断在 `failure-handling.md`。过程与旧读数用 `git log` 查。

## 1. 当前 open 条目

新症状先登记为条目再动手，写明症状（可复现的命令或用例）、机理（哪张表／哪条边／哪段代码）、
修法、验收（钉子）与回归钉。准入以 `z-spec.md` §5.2 的窄拒绝清单为唯一的语义性拒绝；其余
“只准入 X”按 **NYI** 登记。结果位置与任务字段的良构条件见 `z-spec.md` §1.1、§5.2。

### 跨线程 drive 的契约未定：per-thread 值存进任务存储

**症状**：投递目的地那一层已经治好（见本文件末尾的已关闭说明与 `z-spec.md` §6.4），留下的是
**用户自己把 per-thread 地址存进任务存储**的形状：`zcall f(&g)`（`g` 为 `threadlocal`）的实参，以及
`var p = &g;` 之后 `p.* = zcall f()` 的目的地。实参在首驱求值一次写进子帧 param 槽（`z-spec.md` §6.2
参数不可变），局部槽里的指针值同样跨挂起停在 frame；把任务交给另一条线程 drive 时，子帧／帧里的地址
仍指首驱那条线程的实例。读数依据：同一机理的投递版在转正前实测 `worker_g=0 main_g=42`（2026-11-15，
指纹 `31826590`）；`tests/zcall-store-delivery-threadlocal-cross-thread.zig` 现在钉的是修好后的那一侧。

**机理**：不是 spill 计划的选择，而是 ABI 的形状——实参与用户写下的指针值都只求值一次，存进任务的
存储，而“这个地址是否按线程稳定”不在任何判据里。投递点的重发
（`locationRederivesAtDeliveryPoint`）只重发 **place 的计算**，不重求值用户表达式，所以救不了这一层。

**先决（契约未定）**：`z-spec.md` 与 `lib/std/ztask.zig` 都没写“一个 task 的 drive 必须同线程”；
`z-guide.md` 的分配器建议段里出现“任务不跨线程”。二选一：

- **thread affinity**（写进 spec 的一行契约）：跨线程顺序驱动属于契约外，与“重驱终态”同性质。
  代码不改动；`z-guide.md` 与 `ztask.zig` 头注释同句补上，本条目转 `closed-issues.md`。
- **任意线程可顺序驱动**：`zcall` 实参要改成每 drive 重求值，与 `参数不可变` 及“实参求值一次”
  冲突，等于改语义，不是修 bug——需要先改 §6.2 再谈实现。

**修法**：选 affinity 只动文档；选迁移先改 §6.2 的参数语义。
**验收**：spec 里有一句可引用的线程契约，`z-guide.md` 与 `lib/std/ztask.zig` 同句；`closed-issues.md`
记一条“让 `zcall` 实参每 drive 重求值”的裁定与重开判据。
**回归钉**：`tests/zcall-store-delivery-threadlocal-cross-thread.zig`（目的地重发：worker 42／main 0）、
`tests/zcall-store-delivery-threadlocal-target.zig`（`direct=1 stack=0`）。

**参考**：`src/Sema.zig:33182`（`runtime_nav_ptr` 的产生条件）、`src/codegen/llvm.zig:8601`
（`airRuntimeNavPtr` → `lowerNavRefValue`，返回 global 常量的地址）、`docs/z-guide.md` 的分配器建议段。

### `z_lowering.zig` 长尾过程体的拆分点

**症状**：体量分布本身不坏（`python3 work/tools/instruments/source-metrics.py`，2026-11-15 读数：
395 个函数，own 中位 9 行、p90 61、p99 251、max 358），但默认阈值下 18 条 long-body（>80 code
行）与 7 条 deep-nesting（≥5 层）集中在几个过程体上，且它们的长度不是注释或标签堆出来的：

| 函数 | 位置 | own / code | 标签行 | 嵌套 |
|---|---|---|---|---|
| `BodyPrologue.rewriteStorage` | `src/z_lowering.zig:14101` | 251 / 208 | 9 | 5 |
| `checkEmittedBody` | `:11842` | 205 / 164 | 5 | 6 |
| `reportPlacementCounts` | `:13661` | 296 / 226 | 0 | 2 |
| `emitPlan` | `:14973` | 337 / 229 | 4 | 3 |
| `SlotLayout.init` | `:13173` | 198 / 123 | 11 | 2 |

**机理**：这几处是过程体量的长尾，不是目录型长尾——同一份读数里 `OperandWalker.visit` 的 358
行有 226 行是 switch 标签（见下方不拆清单），而上面五个的标签行都不到 12 行。具体到各自的成因：
`rewriteStorage` 把一个参数的四类读者（prologue、cleanup group、container preheader、plain）连同
分组、发射与重定向写在一个循环体里（`:14108–14313`，206 行）；`checkEmittedBody` 把五段互不共享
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
  函数里，比这 337 行更糟。
- `SlotLayout.init`：四组决策彼此独立（pc/param 槽、loop-switch alloca、value container、局部
  提升），顺手改到它时再拆，不单独排期。

**不拆清单**（这些长函数不是坏味道，理由随行）：

- `OperandWalker.visit`（`:2975`）：216/221 个 `Air.Inst.Tag` 的 payload 形状目录，226 行标签、
  25 个 arm；`walk` 门按 arm 与上游 `Liveness.analyzeInst` 逐条对表。要动只动复合 arm
  （`aggregate_init`、`assembly`、`atomic_rmw`、`vector_store_elem`、`shuffle_*`），switch 本身保持
  纯分派。
- `LocalAddress.useRole`（`:8839`）、`Flow.classify`（`:9161`）：tag 角色目录；`else => .escape`
  是 `maintenance.md` §1.1 写明的 fail-closed，不是漏写。
- `Emitter.emitBody`（`:11105`）、`OperandWalker.visitExtra`（`:2820`）：同一形状，分别由
  `tag-placement` 与 `walk` 钉住。
- `SpawnSite.decode`（`:5572`）：29 条 guard 拒绝，线性可读，拆开反而要跳转。
- `lowerFnBody`（`:2050`）：own 179 行里 code 只有 82 行，长度来自 rationale，正是仓库要求的写法。
- **整文件拆成多个 `.zig`**：15 个门脚本（含 `teeth` 的取证脚本）硬编码 `src/z_lowering.zig` 这个
  路径（`walk`、`borrows`、`view-liveness`、`tag-placement`、`air-data`、`body-containers`、
  `section-map` 等），`section-map` 还钉住 banner 与顺序；拆文件的代价远大于收益，要减负就在文件内
  收敛。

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

### `LocalAddress.useRole` 与 `Flow.classify` 的 tag 覆盖没有门看住新增

**症状**：`OperandWalker.visit` 的 arm 覆盖 216/221 个 `Air.Inst.Tag`（`source-ast` 读数，
2026-11-15）；`useRole` 列了其中 98 个，`Flow.classify` 45 个。现有与 tag 集合相关的门都不看这两份
列表：`walk` 比的是 `visit`／`visitExtra` 与上游 `Liveness.analyzeInst`，`tag-placement` 比的是
`emitBody` 与 `TagSets`。给 `visit` 加一个携带 Ref 操作数的新 tag 而忘了 `useRole`，那个 tag 落到
`else => .escape`，没有门会红。

**机理**：`else => .escape` 是 `maintenance.md` §1.1 认可的安全方向，所以那个 miss 不错码，只把那类
use 降级为逃逸，让本可留在栈上的局部进帧。行为测试看不见它（值仍然对），只有帧字节看得见；帧字节
没有逐 tag 的钉子，所以漂移既不红也不响。

**修法**：新增门（名字按现有风格，例如 `role-coverage`），判据是“新增可见”而非强制分类：从
`source-ast` 的 switch case 取三份 tag 集，把 `visit` 覆盖而 `useRole`／`classify` 都没覆盖的 tag 与
一份评审过的 allowlist 对账，每项写理由（站点相关的由 `Flow.classify` 按 site 回答、从不命名局部
地址、有意交给 fail-closed）。新 tag 因此以“未分类条目”的形式出现，要么分类，要么进 allowlist，不会
静默降级。只做 `useRole ⊆ visit` 没有意义：`visit` 的 `else` 是 `.ok = false`（拒绝该函数），漏一个
tag 会响；而它覆盖 216/221，子集关系几乎自动成立。allowlist 与 `guard-coverage-allowlist.txt`
同形；首次落地时把当日的差额作为基线，基线只缩不增（与 `spec-refs` 的 allowlist 同规矩）。登记与
其它门一致：`work/tools/gates/` 一个文件、`work/gates.sh` 一行 `gate`、`sweep-gate-teeth.sh` 一条
会红的用例。

**验收**：`./work/gates.sh` 全绿；把 `useRole` 的一个已分类 tag 删掉（不加入 allowlist）后红，且报出
该 tag 名；allowlist 里列了但没有对应 miss 的条目也应红（与 `guard` 门的双向对账同形）。

**回归钉**：`--list` 出现新门；该门与 `walk` 一样走 `source-ast` 桥，不新增 cache 组。

最近关闭的两项不需要在这里复述：直投 store 的形参目的地（`.param` 在续点重读 param 槽），与
`threadlocal` 目的地（`.rederived` 在续点重发 place）。判词在 `z-spec.md` §6.4 的“结果传递”
不变量、`storeDestinationOrigin`／`locationRederivesAtDeliveryPoint`／`rederiveLocation` 的注释，以及
九个 `tests/zcall-store-delivery-*` 钉子与 `check-placement-reach.py` 的精确计数里。

## 2. 当前水线（唯一基准）

指纹 `9c8c86ea253d94205b5354e19dea92ecac5f921713a3c3136780072e5e209b51`
（`cat build/stage3/.source-stamp`；内容指纹，`LC_ALL=C`，跨机可比）。

本指纹上的读数（2026-11-15）：`./work/build.sh` **BUILD OK**（增量 3m33s）；
全量 `./work/run-tests.sh` **692/692 PASS**（Debug，批量，`ZIG_CO_ZFLAGS="--debug-log z_lowering"`；
含新转正的 `zcall-store-delivery-threadlocal-cross-thread`）；
`./work/run-reject.sh` **100/100 REJECT**；`./work/run-unit.sh z_lowering` **41/41**；
`./work/gates.sh` **pass=43 red=0 skip=0 (total=43)**。八例 store-delivery 钉子的精确读数
（`check-placement-reach.py`）：`prologue-stable`／`global-target`／`param-target`／`param-target-loop`／
`derived-field`／`threadlocal-target` 均 **`direct=1 stack=0`**，`derived-param-field` **`direct=0 stack=2`**，
`derived-index` **`direct=0 stack=1`**。语料级聚合（同一批量日志求和）：
`call-result-placement total=356 direct=77 stack=211 frame=68`（上一水线 `355/74/213/68`：两例转 direct，
新增一例 direct）。

帧字节与 placement 的逐例读数不算水线：`conventions.md` §2 已裁定 `ZIG_CO_NO_BATCH=1` **不是第二遍水线**
（用户裁定 2026-11-09），它是逐例仪器的取证手段。那类读数属于 `perf-baseline.md`，按需重取。
本指纹改了两处发射：`.rederived` 目的地在续点上重发 place（`derived-field`、`threadlocal-target` 各
少一个 caller-side 槽与一次拷贝），新用例使语料 +1；逐例帧字节未在本指纹重测。

ReleaseSafe / ReleaseFast / ReleaseSmall **未在本指纹复跑**，不隐含通过。

指纹与读数只代表**该次构建**；改动编译器源码后必须重建并重测（stale 守卫是权威判据），
不拿旧指纹对账。更早的水线与每轮读数在 git 历史里。
