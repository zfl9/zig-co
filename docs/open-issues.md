# z-dialect 待办（open issues）

> 本文件只放两样：**当前 open 的事项**与**当前水线**。
> 已关闭实现的判词写在承载该规则的文档、源码注释与测试里；“不做”的裁定与重开判据在 `closed-issues.md`；
> 语义、窄拒绝与良构条件以 `z-spec.md` 为准；命令、报数口径、取证纪律与测量方法在 `conventions.md`
> （§2 命令，§4 取证）；失败与诊断在 `failure-handling.md`。过程与旧读数用 `git log` 查。

## 1. 当前 open 条目

新症状先登记为条目再动手，写明症状（可复现的命令或用例）、机理（哪张表／哪条边／哪段代码）、
修法、验收（钉子）与回归钉。准入以 `z-spec.md` §5.2 的窄拒绝清单为唯一的语义性拒绝；其余
“只准入 X”按 **NYI** 登记。结果位置与任务字段的良构条件见 `z-spec.md` §1.1、§5.2。

### `threadlocal` 目的地在跨线程 drive 上写入错误实例

**症状**：`tests-bug/threadlocal-store-cross-thread.zig`（`./work/run-bug.sh threadlocal` → RUNFAIL，
`error.WorkerStoreLost`）。形状：`threadlocal var g` 由 zfn 里 `g = zcall idx(42)` 写入，任务在 A 线程
驱动一次停住、交给 B 线程驱动到完成；实测 `worker_g=0 main_g=42`——B 的 drive 把值写进了 A 的实例。
（读数 2026-11-15，指纹 `31826590` 上取得，指纹 `a3bfbefc` 上复跑仍 RUNFAIL；`run-tests` 不扫描本目录，所以该读数不进§2 水线。）

**机理**：三层，第二层才是错码。

1. 准入的 `.nav`-threadlocal 支是**死代码**：`Sema.analyzeNavRefInner` 对 threadlocal（以及
   dllimport、pcrel extern）不 intern 常量指针，而是发 `runtime_nav_ptr` 指令，所以这个目的地由准入的
   **指令支**拒掉，`constAddressSurvivesResume` 的 `isThreadlocalNav` 永远问不到。代码注释已写明它是
   “a rule rather than an observation”，但 `tests/zcall-store-delivery-threadlocal-target.zig` 钉的是
   指令支，不是 threadlocal 规则。
2. 退回 caller-side slot 后，那条 store 的**目的地**是一个跨挂起读：`runtime_nav_ptr` 被当成普通定义，
   `analyzeSpills` 把它的值停车进 frame 的 `locals` 槽，续点多一次 load 再用。地址因此被冻结成“算它的
   那次 drive 所在线程”的实例。IR 可直接看：`--verbose-llvm-ir` 里是
   `store ptr @…g, ptr %frame_slot` … `load ptr, ptr %frame_slot`。准入的拒绝只挡住 `direct` 路径，
   不触及这条冻结。
3. `runtime_nav_ptr` 一个 tag 承担了两种语义：**per-thread**（threadlocal）与**运行期定址但进程内
   稳定**（dllimport、`.pcrel` extern）。后者冻结只多花一个槽，不影响正确性；把两种混在一个 tag 里，
   任何“按 tag 分类”的修法都会把两者当成同一件事（它们恰好可以同档处理，但那要是写下来的结论，
   不能是标签碰巧同名）。

**先决（契约未定）**：`z-spec.md` 与 `lib/std/ztask.zig` 都没写“一个 task 的 drive 必须同线程”；
`z-guide.md` 的分配器建议里出现“任务不跨线程”，而准入的注释以“driver 可能换线程 resume”作拒绝理由。
两者矛盾，而现行实现（冻结地址）隐含假设同线程。二选一：

- **thread affinity**：冻结是对的 ⇒ 准入的 threadlocal 理由改写成“保守地损失一次优化”，spec 补一条
  契约（跨线程顺序驱动属于契约外，与“重驱终态”同性质）。只改文档与注释，不动代码。
- **任意线程可顺序驱动**：冻结是错码 ⇒ `runtime_nav_ptr` 要成为**可重算**定义：不占帧槽，读者各自
  重算（或每个 drive 在序言发一份，让所有续点都支配它）。

**押注这事的硬事实（影响怎么选，先读完再拍）**：`zcall` 的实参在**首驱**就写进 child frame 的
param 槽，之后 `参数不可变`（`z-spec.md` §6.2）。所以 `zcall f(&g)`（`g` 为 threadlocal）与任何把
`&threadlocal` 存进 frame/局部的写法，在迁移线程下**天然是冻的**，与 spill 计划无关——要让迁移合法
得改成每 drive 重求值所有用户表达式，那是 ABI 语义变更。⇒ 若选“可顺序跨线程驱动”，本条的验收
要扩到这三类（实参、存进 frame 的指针值、目的地），而不是只修 `runtime_nav_ptr` 一档。

**修法**：若选可重算，在 `analyzeSpills`／`placeReads` 给 `runtime_nav_ptr` 一档：读者前重新 append
一条同 payload 的指令（与形参 load 的重读同形），或序言发一份并重定向全部读者。

**验收**：`tests-bug/threadlocal-store-cross-thread.zig` 转正（`worker_g=42 main_g=0`）；该形状的
`register-value-placement`／`frame-bytes` 变化记进 `perf-baseline.md`（可重算档省掉那 8 B 指针槽）。
若选 affinity，这个 exhibit **删除**（契约外用法），改为在 spec 写契约、在下方钉住措辞。

**回归钉**：`tests/zcall-store-delivery-threadlocal-target.zig` 仍 `direct=0 stack=1`；其它
`runtime_nav_ptr` 形状（dllimport／pcrel，见跨编译探针档）从帧槽换成每读者重算后不得掉进新裂口——
它们没有线程依赖，同档处理即可。

**同一批要改的位置（契约定下后一次改完，不要只改一处）**：

- `src/z_lowering.zig` `storeDestinationOrigin` 的 threadlocal 段：现在把“driver 可能换线程”当下
  事实写；选 affinity 后改成“保守损失”，并保留 `.nav` 支作为“前端某天开始 intern TLS 常量”的守卫。
- `docs/z-spec.md` §6.4：现文案是“每次 drive 都当场取得、且指向同一存储的地址”。它与本条的关系要
  写清：判据不是“同一个指针值”，而是“**当场取得** + **在该 drive 的执行上下文里指对对象**”；
  affinity 成立时“同一存储”才是充分代理（TLS 是“同值反而错”的反例）。“重驱终态”那句旁边补线程契约。
- `docs/z-guide.md` 的分配器建议段与 `lib/std/ztask.zig` 的头注释：同一个契约要两处都写（现在只有前者
  有“任务不跨线程”的半句，后者一字未提）。
- `docs/maintenance.md` §1.2.3：已指向本条；契约定下后把提示改成定论。
- `tests/zcall-store-delivery-threadlocal-target.zig`：注释要说明它钉的是**指令支**（`runtime_nav_ptr`），
  不是 threadlocal 规则本身；否则下一个人会以为这条被覆盖了。
- `docs/closed-issues.md` 的“不做”栏：如果选 affinity，“让 `runtime_nav_ptr` 可重算”就成为一条不再
  做的方向，重开判据 = 契约改为允许跨线程（或 `zcall` 实参改成每 drive 重求值）。

**参考**：`src/Sema.zig:33182`（`runtime_nav_ptr` 的产生条件）、`src/codegen/llvm.zig:8601`
（`airRuntimeNavPtr` 走 `lowerNavRefValue`，返回 global 常量）、准入的 threadlocal 段；
`docs/z-guide.md` 的分配器建议段（“任务不跨线程”）。

**参考**：`src/Sema.zig:33182`（`runtime_nav_ptr` 的产生条件）、`src/codegen/llvm.zig:8601`
（`airRuntimeNavPtr` 走 `lowerNavRefValue`，返回 global 常量）、准入的 threadlocal 段；
`docs/z-guide.md` 的分配器建议段（“任务不跨线程”）。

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

最近关闭的一项（直投 store 的形参目的地）不需要在这里复述：判词在 `z-spec.md` §6.4 的“结果传递”
不变量、`storeDestinationOrigin` 的注释，以及八个 `tests/zcall-store-delivery-*` 钉子与
`check-placement-reach.py` 的精确计数里。

## 2. 当前水线（唯一基准）

指纹 `a32e8e0a18c740a54823c66f5b575cd1074eccf6d7daa28b2ee66d594afd6269`
（`cat build/stage3/.source-stamp`；内容指纹，`LC_ALL=C`，跨机可比）。

本指纹上的读数（2026-11-15）：`./work/build.sh` **BUILD OK**（增量 3m38s）；
全量 `./work/run-tests.sh` **691/691 PASS**（Debug，批量，`ZIG_CO_ZFLAGS="--debug-log z_lowering"`）；
`./work/run-reject.sh` **100/100 REJECT**；`./work/run-unit.sh z_lowering` **41/41**；
`./work/gates.sh` **pass=43 red=0 skip=0 (total=43)**。八例 store-delivery 钉子的精确读数
（`check-placement-reach.py`）：`param-target` 与 `param-target-loop` **`direct=1 stack=0`**，
`derived-param-field` **`direct=0 stack=2`**，其余五例不变（`prologue-stable`／`global-target`
`direct=1`，`derived-index`／`derived-field`／`threadlocal-target` `direct=0 stack=1`）。

帧字节与 placement 的逐例读数不算水线：`conventions.md` §2 已裁定 `ZIG_CO_NO_BATCH=1` **不是第二遍水线**
（用户裁定 2026-11-09），它是逐例仪器的取证手段。那类读数属于 `perf-baseline.md`，按需重取；
本指纹相对上一水线只改了名字（`StoreDestination` → `StoreDestinationOrigin` 一族），发射与帧版式未动，
已有读数为 679 例有帧／1,216 帧／组和 13,234 B／均帧 14.1／`padding` 3,926，`call-result-placement
total=355 direct=74 stack=213 frame=68`（本次顺带复跑一遍，逐位相同）。

ReleaseSafe / ReleaseFast / ReleaseSmall **未在本指纹复跑**，不隐含通过。

指纹与读数只代表**该次构建**；改动编译器源码后必须重建并重测（stale 守卫是权威判据），
不拿旧指纹对账。更早的水线与每轮读数在 git 历史里。
