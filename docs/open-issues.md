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

### `z_lowering.zig` 的失败运输错位：能返回 `Failure` 的步骤在 panic

**症状**：同一个事实在两处走了不同通道：一处返回已分类的 `Failure`，另一处 `abortCompilation`。
行号取自 `567b7e7f`，改动后按函数名重定位。

| 事实 | 返回 `Failure` 的一侧 | panic 的一侧 |
|---|---|---|
| `zcu.typeToFunc(callee_func_ty)` 读不到 | `SpawnSite.decode:5609` → `spawnRefusal("callee-func-type-unavailable")`（`.decode.spawn`） | `SpawnSite.decode:5735` → `abortCompilation("spawn callee lost its function type between decode steps")` |
| 发射体里出现重复身份（指令 / label id） | `checkEmittedBody:12082` → `.check.emitted_body.duplicate`（指令重复） | `checkEmittedBody:12016` → 重复的 `z_label` id |
| 前端与走查对值的宽度不一致 | `analyzeSpills:8641`、`:8674` → `.decode.air("spill-type")` | `analyzeSpills:8648` → `alwaysAssert(has_bits, ...)` |
| body tree 少一个容器子体 | `Emitter.emitSwitch:11106`、`:11119` → `.decode.air("body-walk-switch-*")` | `buildSuspensionGraph:8326`、`:8331`、`:8334`、`:8344`、`:8350` |
| 有 call site 但没有 task 类型 | `PlanTables.collectSites:12917` → `.decode.air("task-ty")` | `Emitter.emitChildCall:11016` |

**机理**：`Failure.Internal` 与 `abortCompilation`/`alwaysAssert` 不是严重性两级，而是同一个判断
（编译器自己的错）的两种运输方式：能带回 body 边界、能回滚、能定位报错的走 `Failure`；带不回去的
（没有 `Failure` 成员或措辞、调用点没有函数级定位、返回会泄漏或留下半套状态）才 panic。上面五处都在能带回
`Failure` 的调用链上（`buildSuspensionGraph` 需要先抬 helper 签名），所以是运输选错，不是分类选错。

各自的成因不同：

- `SpawnSite.decode:5735` 是清理约束：`site` 已经 `errdefer site.deinit(...)`，而 `.failure` 返回
  不触发 `errdefer`，直接返回会泄漏两个 list。它需要的是显式 `deinit`，不是 panic。
- `checkEmittedBody:12016` 的注释写“a refusal would report it as an unsupported shape”，但
  `emittedBodyFailure` 产出的是 `internal.check`，不是 shape；`EmittedBodyViolation` 自己的注释
  又写着“one member per refusal of the body being built”。这个 panic 是 `checkEmittedBody` 里唯一
  没有 violation 成员的拒绝。
- `analyzeSpills` 同一循环里，`spill-type` 返回失败而 `has_bits` panic，两条结论都是“前端和走查
  对同一个值的说法不一致”，没有清理约束，通道应当统一。
- `buildSuspensionGraph` 的四个 helper（`bodyEntry`、`fallThrough`、`containerEntry`、`fallOffBody`）
  返回裸 `u32`，没有失败可以带；图构造又跑在 `buildPlan` 里，先于发射器，所以 `emitSwitch` 同事实的
  `.decode.air` 实际上够不到。
- `emitChildCall:11016` 与 `PlanTables.collectSites:12917` 是同一条件的两次检查，后者已经是
  decode 失败；前者只是 plan 之后重读一次的防御 guard。

文档只给了“按谁能修分档”这一个轴，没写“能不能带回”这一轴，所以每处都各自判断，漂移没有判据
（文档那一侧的修订见下一条）。

**修法**（每项独立提交；前四项不改变分类，只改运输）：

- `SpawnSite.decode:5735`：`site.deinit(zcu.gpa)` 后返回与 `:5609` 相同的
  `spawnRefusal(SpawnSite, "callee-func-type-unavailable", null)`。`errdefer` 不随 `.failure` 返回
  执行，这一步不能省。
- `checkEmittedBody:12016`：给 `EmittedBodyViolation` 加一个成员（如 `label_id_duplicate`），用
  `emittedBodyFailure` 返回。枚举的 `token()` 与 `reportInternalFailure` 的 switch 都是穷尽的，
  加成员会强制两处同步。
- `analyzeSpills:8648`：与 `spill-type` 统一。默认方向是返回 `.decode.air`（新 origin，如
  `spill-zero-width`，`decodeAirFailureFmt` 带上 `inst`/`tag`），因为 `check*` 族不 panic 是既有裁定。
- `Emitter.emitChildCall:11016`：返回与 `collectSites` 相同的 `.decode.air("task-ty")`；或者删掉
  这个 guard，并在注释里写明 `task_ty` 在 plan 之后不可变。
- `buildSuspensionGraph`：先做决定再动。A）抬签名：返回 `FailureOr(SuspensionGraph)`，四个 helper
  改成 `?u32` 或 `Zcu.SemaError!u32`，把同一类 panic 全部消掉；B）写边界：声明“派生图构造 panic，
  发射阶段的读取才报告”，并在两处注释里说清 `emitSwitch` 那两条是防御还是死分支。不动之前不要先用
  “统一”的名义改发射器——图先跑，改它不会改变实际行为。

**验收**：`./work/run-unit.sh z_lowering` 全绿；`./work/gates.sh --only failure-origins,guard,log-schema`
全绿（新增的 `failure:` 行必须出自助手；`internal` note 不在 `guard` 的钉子清单里）；panic 改
failure 后，用户看到的是定位的 `internal compiler error`（note 随成员措辞：`could not read ...` 或
`the emitted body failed ...`），不再是崩溃；这些路径没有外部可触发的用例，验收靠单测与门；
`EmittedBodyViolation` 新成员的 token 要同时出现在 `emittedBodyFailure` 的日志与 note 里。

**回归钉**：`spawn` 家族跑 `./work/run-tests.sh spawn`；`checkEmittedBody` 与 `analyzeSpills` 没有
直接用例，靠 `run-unit.sh z_lowering` 与全量语料；`buildSuspensionGraph` 若抬签名，
`suspension-graph-arms` 与 `SuspendCrossingFixture` 的单测必须同步。

**不动清单**（不是错位）：`decodeCallSite` 的阶段级 `decode` origin（文档允许）；其余
`spawnRefusal` 的 `.decode.spawn`（Sema 已产出的部件）；`internal.unlowered_z_inst`（终端 fallback）；
`emitPlan:15204`、`:15450` 的两个 panic（顺序/记账矛盾，没有成员能装）；`lowerFnBody` 的前置 panic
（ctx 类型未验证、zcall 与 `@yield` 混用、缺 snapshot、unlowered 无 tag、报告无 first cause）；frame layout 与 task head 的 `alwaysAssert`（没有失败成员、没有函数级定位）；
`shape.instruction` 只对四个 builtin 有措辞（`walkUnsupportedNote:2042` 的 `else` 由 `walk` 门挡着），
不要为它加第二个 panic 面。

### `failure-handling.md` 的失败分类：缺“承载能力”轴与三处口径漂移

**症状**（三处口径漂移，外加一条缺失的规则；行号取自本文件当前版本）：

- “内部不变量”那一行（`:69`）给 panic 的理由是“优雅拒绝会把排查引向用户的程序”，但 `internal` 的
  报文自己就带一句“this is a compiler bug, not a problem with the program”；真正决定 panic 的是
  承载能力，不是措辞会误导谁。
- `:85` 说零宽度的 `switch` 操作数“报文只说这是本 pass 尚不支持的控制流形状”，但代码
  `z_lowering.zig:11151` 返回 `.internal.decode.air("body-walk-switch-zero-width")`，报文是
  internal compiler error；代码注释（`:11131`）又说明 Sema 会拒该形状，这条分支是防 Sema 行为
  变化的哨兵。文档与代码相反。
- 计数漂移：表格写 `alwaysAssert 37` / `abortCompilation 92`，`:95` 又说 84 个，`:434` 说“80 余条”；
  当前行首 grep 是 **45 / 95**（2026-11-15，`567b7e7f`）。92 与 84 还自相矛盾。
- 没有“同一事实一个通道”的规则，所以上一条的错位表没有可用判据。

**机理**：文档把“谁能修”写成唯一的分档轴，但代码里还存在第二个轴“能不能带回”，且第二轴没有
命名。读者看到同一个读取在 `.decode` 与 panic 之间摇摆时，无法判断哪个是规范，只能逐处猜；而
计数是行首 grep 的调用点，代码一长就漂，表格却没有标读数日期。

**修法**：

- 在“裁定”段（`:43`）补第二个轴：`谁能修`（shape/internal）× `能不能带回`（Failure/panic），
  并写明 `Failure.Internal` 命名的是归咎对象，不是运输方式。
- 改写 `:69` 那一行：把 panic 的理由换成三条可检验的约束（没有 `Failure` 成员或措辞；调用点没有
  函数级定位；返回路径会泄漏或留下半套状态，且 `errdefer` 不随 `.failure` 返回执行）。
- 加一条规则：“同一个事实只允许一个通道；能带回 `Failure` 的步骤不得对同一事实 panic。”
- 改写 `:85` 那句：`body-walk-switch-zero-width` 是防 Sema 行为变化的哨兵，不是用户形状。
- 计数改成当次 `grep -cE '^[[:space:]]*(alwaysAssert|abortCompilation)\('` 的读数并标日期，或直接
  删掉具体数字（表头已写“不是契约”）。
- 源码侧：`Failure` 类型的注释补一句“`internal` 命名归咎对象（编译器自己的产出），不表示运输
  方式；能不能 panic 由调用点的承载能力决定”。注释必须自足，不指 `docs/`。

**验收**：文档 diff 自身；`./work/gates.sh --only source-doc-refs,glossary` 全绿（`glossary` 只看
锚点，`source-doc-refs` 管源码注释指向 `docs/`，本次改的是文档本身）。

**回归钉**：无代码行为变化；下次改 `failure-handling.md` 的计数时按当次 grep 重取，不沿用旧数字。

下面的条目按**执行顺序**排，四步、五节（`StoreDestinationOrigin` 那条是第三步的附件，紧跟在它后面）：

1. **名字层的 `child`／`parent` 清理**——机械，单独提交，不与逻辑混。
2. **线程钉子接进投放门**——不吃行为、不动语料，却先把三条线程投放在**放置层**看住；后面两步要改的正是
   投放代码，先把这份守卫装好。
3. **准入与发射合成一份步骤列表**，同一提交里裁定 `StoreDestinationOrigin` 的 tag 数（附件那一节）。
4. **放开底部是 load 的 place**——会改读数，放最后；它的负向对照要让门与语料各改一次。

前三步**行为零变化**：名字层只改指纹；门那步只加断言，读数与 §2 相同；步骤列表要求每条读数逐字相等，
所以它必须排在门那一步之后——那十一条断言正是“读数不变”的对照。第四步**改读数**，单独一次全水线。步骤列表与 load 重发**两项都
做，不是二选一**：前者是后者表达得出来的地基（`DeliveryStep.load` 只有在列表里才有位置），停在前者之后
也仍然干净（行为零变化），所以“先做前者”不等于“推迟后者”。语料数随步数走：第 1–3 步仍是 **695**，第 4
步加一例负向对照后是 **696**。

### `tests/` 与门里用 `child`／`parent` 指被调函数与调用方

**症状**：散文层已在 `d43a1a45` 那批里换成 `callee`，标识符层没动，于是读者在**恰好指被调函数的地方**
撞见旧词：36 个测试文件声明 `zfn child`、26 个声明 `zfn parent`（去重 41 个文件），39 处 `zcall child(`、
8 处 `child()`；文件名 `tests/zcall-child-declared-later.zig`（被调函数声明在后）与
`tests/comp-nonvoid-child-min.zig`／`-next-seg.zig`（非 void 的被调函数返回值）。两个门直接依赖这些名字：
`work/tools/gates/check-zcall-pc-store.py:159` 用 `f"@{CASE}.child("` 找调用点、`:166` 的失败报文带
`{CASE}.child`，`:4-5` 的 docstring 写 “a child that finished in this drive”；
`work/tools/gates/check-zcall-tail-cancel.py:15` 的 docstring 引 `return zcall child() + bump()`。

**机理**：`conventions.md:679` 已经写明分工——`child` 只指子帧与 `frame.child` 槽（`child frame` 是布局
关系，不创建新 task），被调函数叫 `callee`。散文改完之后，标识符层仍按旧习惯把“被调用的 zfn”叫
`child`，而测试恰好是这个词最密集的地方；门把测试里的函数名当锚点，所以改名不能只动测试。

**修法**：按 `work/tools/rename-identifiers.py` 逐文件把测试里的 `zfn child`／`zfn parent` 的**声明与
全部调用点**改成 `callee`／`caller`（同批处理 `zcall child(`、`child()` 与 `@spawn(child, …)`）；
`tests/zcall-child-declared-later.zig` → `zcall-callee-declared-later.zig`，两个 `comp-nonvoid-child-*` →
`comp-nonvoid-callee-*`；同一提交内改 `check-zcall-pc-store.py:159,166` 与两处 docstring、
`check-zcall-tail-cancel.py:15`。**保留**帧义的词与标识符：`frame-align-child-mixed.zig`、`child frame`／
`child slot`／`child zone`／`child group`／`child body`／`child union`／`child call`／`child summary`、
`emitChildCall`、`ChildSlot`、`child_slot`、`child_ptr`、`childBodyId`、`childrenOf`、
`check-borrow-lifetimes.py` 的 `child_body` 作用域名。

**验收**：`./work/run-tests.sh` **695/695**（改名不动断言；先删 `tests/.z-batch-*.zig` 这批被 ignore
的陈旧批次文件，否则 grep 与批次名会带着旧名）、`./work/run-reject.sh` **100/100**、`./work/gates.sh`
**43/43**（`zcall-pc-store`、`zcall-tail-cancel` 是本次要跟着改的两条）；`grep -rn --include='*.zig'
'zfn child\b\|zfn parent\b' tests/` 为空，`grep -rn 'child-declared-later'` 只剩 `work/` 里的日志。
指纹会变（源码与文件名都动），`perf-baseline.md` 追加一节记录 695 例与 `call-result-placement` 合计不变。

**回归钉**：`zcall-pc-store`、`zcall-tail-cancel`、`zcall-frame-transfer`、`comp-nonvoid-*` 四个用例本身。

### 线程钉子的投放计数没有进门

**症状**：`check-placement-reach.py` 钉住八个 store-delivery 形状，但没有钉线程那几条。能出门的三条是
`zcall-threadlocal-folded-const`、`zcall-store-delivery-threadlocal-cross-thread`、
`zcall-threadlocal-frozen-arg`，各一条计数行，**都是 `direct=1 stack=0 frame=0`**（2026-11-15 读数，
`work/tmp/scratch/thread-pins`）；`spawn-threadlocal-frozen-arg` 没有 `zcall`，所以没有计数行，不能进这个门。
后果：若有人把折进使用点的绑定改回“值”语义、或把 `runtime_nav_ptr` 的重发关掉，投递会掉进 caller-side
槽，而只有值断言会红——放置层的证据没有留下。

**机理**：门的精确表按“用例名 + 计数行 + 期望计数”登记，新增用例要显式加；这三条是新钉子，没跟着加。

**修法**：把三条加进 `EXACT_SHAPES`（`{"direct": 1, "stack": 0, "frame": 0}`），并在模块 docstring 的
“eight pinned store-delivery shapes”那句里改成“eleven pinned …（八例逻辑形状 + 三例线程投放）”，连同
它后面 `tests/zcall-store-delivery-*` 这个已经不完整的通配一起改掉，保持文档与表一致。

**验收**：`python3 work/tools/gates/check-placement-reach.py` 绿（本项应落在步骤列表之前，此时读数与 §2
相同，门从八条变十一条）；做一次**牙**：临时让 `locationRederivesAtDeliveryPoint` 的 `runtime_nav_ptr` 臂
返回 `false`，三条里应至少一条变红，恢复后全绿（把这次改动记进 `perf-baseline.md` 那一节，说明门确实
咬得住）。若步骤列表已经先落，变异点换成步骤构造器的 `nav` 分支——到那时 `locationRederivesAtDeliveryPoint`
已经不存在。

**回归钉**：`placement-reach` 本身；不许为了让门变绿去改期望计数。

### 投放点的准入与发射各走一遍 place，两半靠注释对齐

**症状**：`.rederived` 这条判据答两遍。准入是 `locationRederivesAtDeliveryPoint`（`src/z_lowering.zig:10254`，
递归返回 `bool`），发射是 `Emitter.rederiveLocation`（`:10781`，按同一 DAG 重发指令），后者带四条只为
“两半不一致”而存在的 `abortCompilation`：`:10784`（既不是指令也不是 interned 值）、`:10786`（常量目的地
没有一次 drive 的地址能存活）、`:10835`（`alloc` 没被重定向）、`:10836`（准入没准入的目的地走到了投放
点）。同一形状还有一份重复：形参槽的读法在 `callResultLocation` 的 `.param` 臂（`:10748-10766`）与
`rederiveLocation` 的 `.arg` 臂（`:10812-10827`）各写一遍 `emitParamFieldPtr` + `appendParamLoad`。

**机理**：place 是一张步骤 DAG（`fieldPtrOf` 的投影、`bitcast`、`runtime_nav_ptr`、形参槽读、帧 `alloc`），
准入回答“每一步能不能在投放点重发”，发射回答“怎么发”；两者各写一遍同一张 DAG，靠注释与 `abortCompilation`
维持一致。`StoreDestinationOrigin.rederived` 只带根 ref，发射端没有别的办法，只能重走。

**修法**：准入时把 DAG 编成步骤列表（`DeliveryStep = union(enum) { field_ptr, nav, bitcast, param }`，不含
`load`——它由最后一步加入），存进 pass 私有的侧表（`PlanTables.delivery_steps`，因为 `air_extra` 装不下切片，借用的纪律不变），
`.rederived` 改带步骤列表的下标；发射端只按列表逐条 append，四条拒绝臂随之消失。形参槽读抽成一个
`emitParamSlotRead(arg_inst)`，两处共用。若这一步之后 `locationRederivesAtDeliveryPoint` 只剩“能不能编成
列表”，就把它改名成编列表的构造函数，别留一个返回 `bool` 的影子判据。**顺带裁定 `StoreDestinationOrigin`
的 tag 数**（见本节「`StoreDestinationOrigin` 的四个 tag 里有两个已是 `.rederived` 的特例」：
`.param` 与 interned 的 `.operand` 都可在这次一并折掉，不要留到以后再折一次）。

**验收**：**行为零变化**是关键判据——`./work/run-tests.sh` **695/695**、`./work/run-reject.sh`
**100/100**、`./work/run-unit.sh z_lowering` **41/41**、`./work/gates.sh` **43/43**，十一条精确读数（八例逻辑形状 +
三例线程投放，前一步装好的）与 §2 水线逐字相等，聚合 `call-result-placement total=358 direct=79 stack=211 frame=68` 不变。
`failure-handling.md` 的计数要按当次 `grep -cE '^[[:space:]]*(alwaysAssert|abortCompilation)\('` 重取
（投放路径少四条）；`perf-baseline.md` 追加一节，写明“指纹变、读数不变”即重构成立的证据。

**回归钉**：`check-placement-reach.py`、`walk`、`borrows`、`view-liveness`、`failure-origins`、
`zcall-pc-store`，以及 `z_lowering` 的单测（`StoreDestinationOrigin` 的形状变了）。

### `StoreDestinationOrigin` 的四个 tag 里有两个已是 `.rederived` 的特例

**症状**：`StoreDestinationOrigin`（`src/z_lowering.zig:10032`）有四个 tag，但其中两个与 `.rederived`
指向同一段发射代码或同一个谓词，而另外两个**不能**这样表达。结果是一份"看起来是四种形状、其实是三种
分工"的枚举：发射端多出两条必须与 walk 保持一致的臂，准入端多出一个只为写 `field` 的前置分支。这与「投放点的准入与发射各走一遍 place」是同一个问题在枚举层的样子。

**证据**（2026-11-15 逐条对着代码；行号随本节所在版本）：

| tag | 准入（`storeDestinationOrigin:10205`） | 发射（`callResultLocation:10737` 的 `switch`） | 依赖的不变量 |
|---|---|---|---|
| `undecided` | 收集阶段先填（`:13004`），`settleStoreDeliveries:13203` 替换 | `abortCompilation`（`:10742`） | 帧还没定 ⇒ 没有答案；残留即阶段断裂 |
| `operand` | ① `local_slot` 里的 `alloc`（`:10213`）② interned 常量地址（`:10237`） | 零指令，直接读 `dataOf(store).bin_op.lhs`（`:10746`） | ① 序言的 `redirectUses` 把它改写成 entry zone 里的 `field_ptr`，每条 continuation 之上都跑；② 没有指令，`Ref` 即地址 |
| `param` | 用户形参的 `.arg`（`:10222`） | `field_ptr(param 槽)` + `load`（`:10751-10766`） | 形参槽由 call setup 写一次、此后不动；`.arg` 在 backend 是 `undef`，不能当指针交出 |
| `rederived` | 其余能证明是纯 DAG 的 place（`:10226` + `locationRederivesAtDeliveryPoint:10254`） | 在 label 之后按同一 DAG 重发（`:10767` → `rederiveLocation:10781`） | 源码的投影指令落在只跑首驱的 body 里，复用它们的值就指向首驱的帧/TLS 实例 |

两条冗余是可验证的，不是审美：

- **`param` ≡ `rederived` 携带 `.arg`**：`rederiveLocation` 的 `.arg` 臂（`:10818-10831`）与
  `callResultLocation` 的 `.param` 臂（`:10751-10766`）是同两条指令、同一个 `paramSlotField` 字段来源；
  准入侧 `locationRederivesAtDeliveryPoint` 对 `.arg` 返回 `true`。`.param` 只是"这个槽按构造只被写过
  一次"的**预先证明过的实例**，而通用判据还没承认 load（见「底部是 load 的 place 仍退回 caller-side 槽」）。
- **`operand` 的 interned 分支 ≡ `rederived`**：两处用同一个 `internedLocationSurvivesResume` 谓词
  （准入 `:10237`、walk 的 `:10260-10263`），`rederiveLocation` 的 interned 臂（`:10782-10789`）原样返回
  该 `Ref`。纯冗余。

两条不可合并，各有硬理由：

- **`operand` 的 promoted-alloc 分支**：payload 是**重写前**捕获的 `alloc`，而 `rederiveLocation` 遇到
  `.alloc` 是故意 `abortCompilation`（`:10835`，注释写明"说明 sweep 漏了这条使用"）。要合并就得让 walk
  把 `alloc` 翻译成 `field_ptr(frame_ptr, local_slot)`——发射端手里有 `self.tables.local_slot`
  （`:14466` 就这么用），技术上可行，代价是每个被准入的 store 多发一条 `field_ptr`（本 pass 不做 CSE，
  序言已经发过同一条），并把投放点与 `local_slot` 耦合。
- **`undecided`**：不是形状而是阶段标记；折进任何一边都等于"帧未定即当可重发"，把 fail-closed 拆掉。

**机理**：枚举记的不是"目的地长什么样"，而是"**谁派生它**"——因为准入在 `redirectUses` 之前跑、发射在
之后跑，同一份源码在两侧是两种 AIR（`locationRederivesAtDeliveryPoint` 的注释就写着这一条）。所以
`operand` 与 `rederived` 能描述同一个源码形状而不重复：一个说"序言替我做了"，一个说"我自己做"。这也解释
了 `.param` 为什么能折：它说的"我读一个按构造不可变的单元"恰好是 walk 缺的那一半属性。

**修法**（三选一，建议第二个）：

- **(a) 只写文档**：把四个 tag 各自的不变量写成 doc 注释（大部分已有），枚举不动。成本最低，但两条重复臂
  留到下次改投放判据时继续手工对齐。
- **(b) 在上一条（步骤列表）的同一次改动里折到三个 tag**：`.param` 并成 `.arg` 步骤（准入对隐藏 `.arg`
  的拒绝搬进步骤构造器），interned 的 `operand` 并进 `.rederived`；`operand` 只剩 promoted-alloc 那一半。
  发射端于是只剩三种动作：**不发**、**发一份步骤列表**、**拒绝**。
- **(c) 折到两个 tag**（`undecided` + `rederived`）：再给 walk 加 alloc→`local_slot` 的翻译。只有在实测
  证明那条多出来的 `field_ptr` 不付代价时才值得；当前它每个准入 store 多一条指令。

**必须先定的一个小口子**：折 `.param` 会改变隐藏 `.arg` 目的地的待遇——今天 `.param` 的准入对它返回
`null`（退回 caller-side 槽），而 walk 对任何 `.arg` 都准。源码目前写不出"往帧指针/结果指针/task 指针
里 store"（`.ret_ptr` 的 store 在收集阶段就被跳过），所以不可达；但折叠时要把这个差异明确写成"步骤构造器拒绝隐藏
`.arg`"（保持今天的行为，这是与"行为零变化"自洽的那一半）或"准入并在注释里说明为什么安全"（那是一次
单独的语义决定），不能让它随折叠一起消失。

**验收**：tag 数按所选方案减少，投放路径的形参槽读只剩一处（`rewriteStorage` 那边的
`emitParamFieldPtr` + 三次 `appendParamLoad` 是另一种形状：一份 field_ptr、多个落点，不算重复）；行为
零变化——语料 **695/695**、`./work/run-reject.sh` **100/100**、`./work/run-unit.sh z_lowering`
**41/41**、`./work/gates.sh` **43/43**，八例 store-delivery 精确读数逐字相等，聚合
`call-result-placement total=358 direct=79 stack=211 frame=68` 不变；`failure-handling.md` 的
`abortCompilation` 计数按当次 grep 重取（投放路径少一到两条）。若选 (c)，追加一条指令数读数。

**回归钉**：`check-placement-reach.py` 的八例恰好覆盖三种来源——`prologue-stable` 是 promoted-alloc 的
`operand`、`param-target`／`param-target-loop` 是 `param`、`derived-field`／`threadlocal-target`／
`global-target` 是 `rederived`；另有 `zfn-param-load`（形参槽读法）、`zcall-pc-store`、`borrows`，以及
`z_lowering` 的单测（`.rederived` 的 payload 形状会变）。

### 底部是 load 的 place 仍退回 caller-side 槽

**症状**：`tests/zcall-store-delivery-derived-param-field.zig` **`direct=0 stack=2`**、
`tests/zcall-store-delivery-derived-index.zig` **`direct=0 stack=1`**（§2 水线的精确读数）。两例都是“目的地
在源码里写得出来、但 AIR 的底部是一条 `load`”：形参经 Sema 的一次性临时量投影（`p.hits`）、以及
`a[i]` 的元素访问。它们各自保留一个 caller-side 槽加一次拷贝，超时/取消后这个槽里是首驱写下的地址。

**机理**：准入拒绝 load 是因为“这条槽在挂起期间可能被写过”，那确实是**别名问题**，但别名问题的答案不只
是“不知道”：Sema 为形参建的临时量恰好在序言写一次，之后没有任何写点。缺的不是能力，而是一条属性——
“这块存储只写一次、且该写点支配所有挂起点”。`analyzeSpills` 现在只按 segment 判存活，数不出写点，所以
判据退化成“底部是 load 就拒绝”。

**修法**（在「投放点的准入与发射各走一遍 place」的步骤列表之上做）：给 `alloc` 单元算 `singleWrittenCell`：到该单元的 `store` 恰好一条、
落在 entry segment（因而支配每条 continuation 标签）、没有任何 `memset`／`memcpy` 覆盖它、也没有一条
经过 `.field_ptr`／`.slice_ptr` 的地址用途到达 call 或其它有副作用的指令；满足时，把 load 编成一个
`DeliveryStep.load`（形如 `{ cell_ref, field, ty }`），在标签之后按同一条 `field_ptr` + `load` 重发。
判据必须读实际 AIR，而不是假定“形参一定先拷进临时量”——Sema 复用临时量或省掉拷贝时，形状就不同。
**负向对照不可省**：源里在挂起之后写过该单元的用例（如 `p = other; p.* = zcall f();`）必须留在
`direct=0`，否则这条判据就变成“凡 load 皆可重发”。

**验收**：两例变成 **`direct=1 stack=0 frame=0`**，同一次改动里更新 `check-placement-reach.py` 的
`EXACT_SHAPES`（这两条是精确计数，不更新就会红）与 §2 水线；语料 **696/696**（本项新增一例负向对照）、
`./work/run-reject.sh` **100/100**、`./work/gates.sh` **43/43**。新负向对照的精确计数一并进门。

**回归钉**：`check-placement-reach.py`（两条精确计数 + 新负向对照）、`zcall-param-load`、
`local-address-reach`、`borrows`、`view-liveness`（判据读地址用途，碰这三条门）。

最近关闭的四项不需要在这里复述：直投 store 的形参目的地（`.param` 在续点重读 param 槽）、
`threadlocal` 目的地（`.rederived` 在续点重发 place）、跨线程 drive 的契约本身（`z-spec.md` §6.9 第 9 条：
线程上下文只在求值点取样，place 在施加操作的那次 drive 里派生），以及被折进使用点的 `const` 绑定的取样点
（同条末段：折进去就只有使用点，本 lowering 不干预）。判词在那些不变量、`storeDestinationOrigin`／
`locationRederivesAtDeliveryPoint`／`rederiveLocation` 的注释，以及九个 `tests/zcall-store-delivery-*`
与四个线程钉子里。

## 2. 当前水线（唯一基准）

指纹 `d43a1a4586c58a07e43a6e8394c52352d42b2654e96ce7a014825f698e4755eb`
（`cat build/stage3/.source-stamp`；内容指纹，`LC_ALL=C`，跨机可比）。

本指纹上的读数（2026-11-15）：`./work/build.sh` **BUILD OK**（增量 3m34s）；
全量 `./work/run-tests.sh` **695/695 PASS**（Debug，批量，`ZIG_CO_ZFLAGS="--debug-log z_lowering"`；
含转正的 `zcall-store-delivery-threadlocal-cross-thread` 与新增的 `zcall-threadlocal-frozen-arg`、
`spawn-threadlocal-frozen-arg`、`zcall-threadlocal-folded-const`）；`./work/run-reject.sh` **100/100 REJECT**；
`./work/run-unit.sh z_lowering` **41/41**；`./work/gates.sh` **pass=43 red=0 skip=0 (total=43)**。
八例 store-delivery 钉子的精确读数（`check-placement-reach.py`）：`prologue-stable`／`global-target`／
`param-target`／`param-target-loop`／`derived-field`／`threadlocal-target` 均 **`direct=1 stack=0`**，
`derived-param-field` **`direct=0 stack=2`**，`derived-index` **`direct=0 stack=1`**。语料级聚合
（同一批量日志求和）：`call-result-placement total=358 direct=79 stack=211 frame=68`（上一水线
`357/78/211/68`；本项只新增两例 `.result` 投递，发射未变）。

帧字节与 placement 的逐例读数不算水线：`conventions.md` §2 已裁定 `ZIG_CO_NO_BATCH=1` **不是第二遍水线**
（用户裁定 2026-11-09），它是逐例仪器的取证手段。那类读数属于 `perf-baseline.md`，按需重取。
本指纹的编译器源码改动只有注释与测试（`z_lowering.zig` 的“child 指 callee”措辞、`lib/std/ztask.zig`
的 drive/线程契约段、三个线程钉子），发射与帧版式未动；语料 +3 例、逐例帧字节未在本指纹重测
（2026-11-15 裁定：本指纹不重取逐例帧字节）。

ReleaseSafe / ReleaseFast / ReleaseSmall **未在本指纹复跑**（同日裁定：不复跑），不隐含通过。

指纹与读数只代表**该次构建**；改动编译器源码后必须重建并重测（stale 守卫是权威判据），
不拿旧指纹对账。更早的水线与每轮读数在 git 历史里。
