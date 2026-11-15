# z-dialect 待办（open issues）

> 本文件只放两样：**当前 open 的事项**与**当前水线**。
> 已关闭实现的判词写在承载该规则的文档、源码注释与测试里；“不做”的裁定与重开判据在 `closed-issues.md`；
> 语义、窄拒绝与良构条件以 `z-spec.md` 为准；命令、报数口径、取证纪律与测量方法在 `conventions.md`
> （§2 命令，§4 取证）；失败与诊断在 `failure-handling.md`。过程与旧读数用 `git log` 查。

## 1. 当前 open 条目

新症状先登记为条目再动手，写明症状（可复现的命令或用例）、机理（哪张表／哪条边／哪段代码）、
修法、验收（钉子）与回归钉。准入以 `z-spec.md` §5.2 的窄拒绝清单为唯一的语义性拒绝；其余
“只准入 X”按 **NYI** 登记。结果位置与任务字段的良构条件见 `z-spec.md` §1.1、§5.2。

### const 绑定被折进使用点，跨挂起时改变了线程取样点

**症状**：`const p: *u32 = &g; p.* = zcall idx(42);`（`g` 为 `threadlocal`）由两条线程驱动时实测
`worker_g=42 main_g=0`，写的是**完成 callee 那次 drive** 的实例；同样形状让地址经过存储
（`var p: *u32 = undefined; p = &g;`，或 `const p = id(&g);`）实测 `worker_g=0 main_g=42`，写的是
**求值点**的实例。两种写法在 Zig 语义下是同一个值，跨线程 drive 下却写出不同实例。读数 2026-11-15，
指纹 `4e408b75`（scratch 变体同机配对；`call-result-placement` 分别为 `direct=1 stack=0` 与
`direct=0 stack=1`）。

**证据（改前的 AIR，不是 pass 的错判）**：在 `lowerFnBody` 入口临时打印 Sema 交出的 AIR，
`const` 变体只有三条相关指令：

```
%5  runtime_nav_ptr
%12 z_call
%13 store_safe lhs=%5 rhs=%12     <- store 的目的地操作数就是那条 nav，没有 p 的槽
```

加上 `_ = &p;` 之后多出 `%6 = alloc`、`%7 = store_safe(%6, %5)`，但 store 的 lhs **仍然是 `%5`**；
换成 `id(&g)` 才出现 `load`（`%12 store_safe lhs=%7`，`%7` 读自存储）。也就是说：**地址从未进过存储**，
store 的目的地操作数直接是入口块里那条 `runtime_nav_ptr`。准入问的是「这个 place 能不能在投放点重发」，
答案是真（`direct=1`）；看见 `load` 就不准入的那条判据没有被绕过。

**机理**：frontend 把一个从未取址的 `const` 绑定折进它的使用点（上游 AstGen 的决定；本仓 `src/` 从
Sema 起，且 `Sema.analyzeLoad` 没有 load elision，所以这一层不归本仓代码）。折进之后，**pass 在 AIR 里
已经无法区分**两种源形状：`g = zcall f()` 的 place 与 `const p = &g` 的 value 都是「入口块里的一个
`runtime_nav_ptr`，被续点之后的 store 使用」。按 §6.9 R3 它是 place ⇒ 重发 ⇒ 写完成那次 drive 的实例；
按 R2 它是求值点取的值 ⇒ 写首驱那次 drive 的实例。两条规则在这一形状上冲突，而 AIR 没有留下判据。

**修法**（未拍，任一都要先定 §6.9 的措辞）：
- **(a) 接受 + 写进 spec**：在 §6.9 加一句——被折进使用点的绑定，其取样点是使用点；材质化过的值才是
  求值点。代价：`const p` 与 `var p` 在迁移下可观察地不同，而这正是用户难以推理的那类差异。
- **(b) frontend 侧禁止这种折**：初始化器含线程上下文相关的值（`runtime_nav_ptr`）时不折进跨挂起的
  使用点。判据在 AstGen 层，而 AstGen 不在本仓（bootstrap 编译器），所以要么上游改，要么在 Sema 里
  重新材质化——后者要求 ZIR 仍保留 `load`，而它已经被折掉了。
- **(c) 把这一形状排除在契约外**：`threadlocal` 地址经 `const` 绑定跨挂起使用属于不受支持用法。

**押注**：三种写法的**运行时读数已配对**，所以这是语义问题不是编译器缺陷；但若选 (a)，就必须同时加一个
钉子把 `const` 侧的读数固定下来，否则下一个人会按 R2 把它“修”成另一个答案。

**验收**：§6.9 有一条可引用的句子覆盖“绑定的取样点”；若选 (a)，新增一个用例钉住 `const` 侧
（`worker 42／main 0`），并在注释里说明它钉的是**契约**而不是缺陷；若选 (b)，同一用例在 `const` 与显式
赋值下读数一致（`worker 0／main 42`）。
**回归钉**：`tests/zcall-threadlocal-frozen-arg.zig`、`tests/spawn-threadlocal-frozen-arg.zig`（都是
`worker 0／main 42`，介质化值这一侧），`tests/zcall-store-delivery-threadlocal-cross-thread.zig`
（place 侧 `worker 42／main 0`）。

**参考**：`src/Sema.zig:33270` 的 `analyzeLoad`（只有 comptime 指针才折，运行时 load 一律发 `.load`）、
`src/Sema.zig:33182` 的 `analyzeNavRefInner`（TLS nav 走 `runtime_nav_ptr`）、
`src/z_lowering.zig` 的 `locationRederivesAtDeliveryPoint` 与 `Emitter.rederiveLocation`。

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

### `z_lowering.zig` 的失败运输错位：能返回 `Failure` 的步骤在 panic

**症状**：同一个事实在两处走了不同通道：一处返回已分类的 `Failure`，另一处 `abortCompilation`。
行号取自 `f267f225`，改动后按函数名重定位。

| 事实 | 返回 `Failure` 的一侧 | panic 的一侧 |
|---|---|---|
| `zcu.typeToFunc(callee_func_ty)` 读不到 | `SpawnSite.decode:5609` → `spawnRefusal("callee-func-type-unavailable")`（`.decode.spawn`） | `SpawnSite.decode:5735` → `abortCompilation("spawn callee lost its function type between decode steps")` |
| 发射体里出现重复身份（指令 / label id） | `checkEmittedBody:12082` → `.check.emitted_body.duplicate`（指令重复） | `checkEmittedBody:12016` → 重复的 `z_label` id |
| 前端与走查对值的宽度不一致 | `analyzeSpills:8641`、`:8674` → `.decode.air("spill-type")` | `analyzeSpills:8648` → `alwaysAssert(has_bits, ...)` |
| body tree 少一个容器子体 | `Emitter.emitSwitch:11106`、`:11119` → `.decode.air("body-walk-switch-*")` | `buildSuspensionGraph:8326`、`:8331`、`:8334`、`:8343`、`:8349` |
| 有 call site 但没有 task 类型 | `PlanTables.collectSites:12918` → `.decode.air("task-ty")` | `Emitter.emitChildCall:11016` |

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
- `emitChildCall:11016` 与 `PlanTables.collectSites:12918` 是同一条件的两次检查，后者已经是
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
  当前行首 grep 是 **45 / 95**（2026-11-15，`f267f225`）。92 与 84 还自相矛盾。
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

最近关闭的三项不需要在这里复述：直投 store 的形参目的地（`.param` 在续点重读 param 槽）、
`threadlocal` 目的地（`.rederived` 在续点重发 place），以及跨线程 drive 的契约本身（写成 `z-spec.md`
§6.9 第 9 条：线程上下文只在求值点取样，place 在施加操作的那次 drive 里派生）。判词在那些不变量、
`storeDestinationOrigin`／`locationRederivesAtDeliveryPoint`／`rederiveLocation` 的注释，以及九个
`tests/zcall-store-delivery-*` 与三个线程钉子里。

## 2. 当前水线（唯一基准）

指纹 `d43a1a4586c58a07e43a6e8394c52352d42b2654e96ce7a014825f698e4755eb`
（`cat build/stage3/.source-stamp`；内容指纹，`LC_ALL=C`，跨机可比）。

本指纹上的读数（2026-11-15）：`./work/build.sh` **BUILD OK**（增量 3m34s）；
全量 `./work/run-tests.sh` **694/694 PASS**（Debug，批量，`ZIG_CO_ZFLAGS="--debug-log z_lowering"`；
含转正的 `zcall-store-delivery-threadlocal-cross-thread` 与新增的 `zcall-threadlocal-frozen-arg`、
`spawn-threadlocal-frozen-arg`）；`./work/run-reject.sh` **100/100 REJECT**；
`./work/run-unit.sh z_lowering` **41/41**；`./work/gates.sh` **pass=43 red=0 skip=0 (total=43)**。
八例 store-delivery 钉子的精确读数（`check-placement-reach.py`）：`prologue-stable`／`global-target`／
`param-target`／`param-target-loop`／`derived-field`／`threadlocal-target` 均 **`direct=1 stack=0`**，
`derived-param-field` **`direct=0 stack=2`**，`derived-index` **`direct=0 stack=1`**。语料级聚合
（同一批量日志求和）：`call-result-placement total=357 direct=78 stack=211 frame=68`（上一水线
`356/77/211/68`；本项只新增一例 `.result` 投递，发射未变）。

帧字节与 placement 的逐例读数不算水线：`conventions.md` §2 已裁定 `ZIG_CO_NO_BATCH=1` **不是第二遍水线**
（用户裁定 2026-11-09），它是逐例仪器的取证手段。那类读数属于 `perf-baseline.md`，按需重取。
本指纹的编译器源码改动只有注释（`z_lowering.zig` 的“child 指 callee”措辞与 `lib/std/ztask.zig` 的
drive/线程契约段），发射与帧版式未动；语料 +2 例、逐例帧字节未在本指纹重测。

ReleaseSafe / ReleaseFast / ReleaseSmall **未在本指纹复跑**，不隐含通过。

指纹与读数只代表**该次构建**；改动编译器源码后必须重建并重测（stale 守卫是权威判据），
不拿旧指纹对账。更早的水线与每轮读数在 git 历史里。
