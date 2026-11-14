# z-dialect 待办（open issues）

> 本文件只放两样：**当前 open 的事项**与**当前水线**。
> 已关闭实现的判词写在承载该规则的文档、源码注释与测试里；“不做”的裁定与重开判据在 `closed-issues.md`；
> 语义、窄拒绝与良构条件以 `z-spec.md` 为准；命令、报数口径、取证纪律与测量方法在 `conventions.md`
> （§2 命令，§4 取证）；失败与诊断在 `failure-handling.md`。过程与旧读数用 `git log` 查。

## 1. 当前 open 条目

新症状先登记为条目再动手，写明症状（可复现的命令或用例）、机理（哪张表／哪条边／哪段代码）、
修法、验收（钉子）与回归钉。准入以 `z-spec.md` §5.2 的窄拒绝清单为唯一的语义性拒绝；其余
“只准入 X”按 **NYI** 登记。结果位置与任务字段的良构条件见 `z-spec.md` §1.1、§5.2。

以下条目来自 2026-11-11 的跨挂起基础设施盘点，详细机理、探针源码与对照读数见
`docs/discussions/2026-11-11-cfg-infrastructure-review.md`。盘点同时确认：跨挂起判据与
`.alloc` 地址流各自只有一个入口；`dominatorIntervals` 是发射后验证器，不是第二套放置判据；
`countReads` 是已登记的 pre-index 例外；pre-plan body 扫描器的 reach 同步归
`docs/maintenance.md` §1.2.2。这几项不单独立项。

### `emitsNothing` 过滤在放置站点间不一致

**症状**：`emitsNothing`（`:6733`）在五个消费点里只有三处被问：`analyzeSpills`
（`:8204`）、`readerIsEmitted`（`:13263`）、`placeReads`（`:13581`）；两个 z 结果的判据
`zInstResultReadsStayInSegment`（`:9084`）与 `valueContainerReadsStayInSegment`（`:9177`）
不问它。一个被 emitter 丢掉的 `dbg_var_*` 记录如果在挂起后读 zcall/容器结果，会被判成跨挂起
并多要一个 frame slot，然后 `placeReads` 又跳过它，load 不会发。

**已核实的部分**：安全方向确实成立——多算一个 dropped record 只会多付字节（判成跨挂起 ⇒ 进
帧），不会少判；所以这条是精度问题不是错值问题。`readsNothing`（`:6742`）是另一个集合，只有
`countReads` 问它，两者不要混。

**实测（2026-11-14，全语料 685 例 A/B）**：给两个判据补上 `emitsNothing` 过滤后，685 例里
**只有 1 例**的读数变化，而且方向**与上面写的相反**——`tests/zcall-shared-arg-branch-arms.zig`
的容器从 `stack` 掉进 `frame`（+4 B），其余 671 例逐字段 Δ0。原因不在过滤本身，在
`valueContainerReadsStayInSegment` 的第二段：它注释写着“A container no delivery writes has no
segment this pass can anchor on”，但**代码没有 `deliveries.items.len == 0` 守卫**，那段在投递
循环之后无条件执行，锚是 `reads.items[0]` —— 第一个读，没有任何语义依据。该例的读是
`[14 dbg_var_val, 24 z_call, 29 z_call]`、投递是 `[9 br, 13 br]`：无过滤时锚是那个 dropped
record，24 与 29 都与它同段 ⇒ `true`；有过滤时锚变成 24，而 24 与 29 是 `if`/`else` 两臂里的
互斥读者，`isSameSegment` 对互斥形状答 `false` ⇒ `false`。所以 dropped record 在这里恰好当了
一个**更好的锚**，掩盖了 `reads[0]` 当锚的任意性。

**机理**：同一份“emitter 不落指令”的 tag 集合被不同站点按不同问题解释。`maintenance.md` §1.3
的退役表写着“五个站点共用 `classifySuspendCrossing`”——那句说的是**分类器**共用，前置的 tag
过滤从来不在它的射程内；实际差异就出在过滤这一步。

同一句注释还掩盖了第二个缺陷：兜底那段的注释描述了一个前提（容器没有投递写入），代码却没有
把这个前提写成条件。注释与守卫分离时，读注释的人会以为兜底只在它描述的形状上跑，而它其实在
每个有投递的容器上都跑，并用一个任意选中的读覆盖投递的答案。

**修法（已落地 2026-11-14）**：两处一起改，实测全语料 673 个有 placement 事件的用例**逐字段
Δ0**（686 例全绿）：

1. **修锚**：`valueContainerReadsStayInSegment` 的“读之间互相比”兜底加上
   `deliveries.items.len == 0` 守卫。有投递时投递循环已经把每一对都问过，是完整的判据；兜底再
   跑一遍只会用 `reads.items[0]` 这个任意选中的读重新当锚，并覆盖投递给出的答案。
2. **统一过滤**：`zInstResultReadsStayInSegment` 与 `valueContainerReadsStayInSegment` 都先问
   `emitsNothing`，五个放置站点对“什么是一个 reader”给出同一个集合。

两步的顺序有讲究，但结论比原先预期的好：单做第 2 步会让 `zcall-shared-arg-branch-arms` 的容器
从 `stack` 掉进 `frame`（+4 B），因为兜底会把锚换成互斥臂里的 `z_call` 并答 `false`；先做第 1
步之后，那条兜底在有投递的容器上不再执行，投递循环自己答 `none`，所以第 2 步不必接受任何回归。
原先在账的“接受 +4 B”因此不需要了。

**兜底当前不可达（2026-11-14 实测）**：全语料 99 个容器**全部**有投递（1 个的 12、2 个的 82、
3 个的 4、4 个的 1），零投递的容器 0 个，兜底执行 0 次。构造上也必然如此：`value_containers`
只收集 `block` / `loop` / `dbg_inline_block`，而它们的值只能通过 `br` 或投递的 call result 送出。
所以互斥臂形状在今天的语料里到不了这条分支 —— 它留着是防御，不是观测口。若将来收集条件放宽到
能有无投递容器，才需要区分“跨挂起”与“互斥”，那时才值得给 `SuspensionGraph` 加后支配判定；
两者今天都答 `false`，而 `false` 是保守的正确方向。

**参考**：`docs/discussions/2026-11-11-cfg-infrastructure-review.md` §6.3。

### `buildSuspensionGraph` 缺 tag→边覆盖门

**症状**：`buildSuspensionGraph` 的 `else => fallThrough`（`src/z_lowering.zig:7913`）把未显式
分类的 tag 当成单后继顺序执行。新增控制流 tag 或上游新增 tag 若没人补边，会静默少一条路径，
`classifySuspendCrossing` 可能回答 `.none`，值留在栈上，resume 后读旧存储。

**机理**：图的边规则是手写 switch；`check-body-container-lockstep.py` 只锁容器集合，
`check-tag-placement.py` 只锁 emitter 的 tag 放置，`check-terminator-arms.py` 管 no-return 臂，
没有门检查“每个 `Air.Inst.Tag` 都在边规则里显式分类”。

**修法**：加 `check-suspension-graph-arms.py`，要求每个 tag 属于 fallthrough / terminator /
显式边臂之一；新增 tag 不在任何一类就构建失败。条件允许时再加发射后边集同构断言。

**验收**：门在新增 tag 未分类时红；现有图边单测与语料全绿；`repeat` / `switch_dispatch` /
lowered try 等显式臂仍被覆盖。

**参考**：`docs/discussions/2026-11-11-cfg-infrastructure-review.md` §4.1、§4.2、§8。

### 挂起点单节点模型把 use 侧按 post-suspend 算

**症状**：`availabilityPoint` 只把 def 侧移到续点；use 侧仍把挂起点本身当成“挂起之后”。
`v = ...; zcall f(v);` 中 `v` 在 zcall 操作数上的读会被判跨挂起，多拿一个 spill slot。
循环里读同一个 zcall 的操作数时又不能用“扣掉自身序号”修，因为回边仍会把读带到下一轮的
挂起之后。

**机理**：`SuspensionGraph` 把挂起点建成一个节点，def 与 use 共用同一节点语义；这是有意的
over-approximation，不是错值方向。

**修法**：把挂起点拆成 pre-suspend / post-resume 两个节点（操作数读落 pre，结果定义落 post，
pre→post 标跨挂起），或至少在 `SuspendCrossing` 文档里写明 use 侧按 post 算的契约。

**验收**：`zcall` 操作数读在同 segment 时不进 frame；循环携带形状仍被识别为 `back_edge`；
现有 `SuspendCrossingFixture` 五条边界不变。

**参考**：`docs/discussions/2026-11-11-cfg-infrastructure-review.md` §3.2、§8。

### 两个 suspend ordinal 域同名

**症状**：`FlatPlan.suspend_ordinal`（`src/z_lowering.zig:6531`）是 pc/dispatch 的序号，按
body id 扫描序；`SuspensionGraph.ordinal_of`（7034）是图的挂起点位号，按发射序。两者都叫
`ordinal`，当前没有交叉使用，但任何打印、dispatch key 或新消费者把它们当成同一域都会错。

**机理**：一个概念一个词（`docs/conventions.md` §8.1）；两个序号来源不同，名字没有限定词。

**修法**：把图侧改名（如 `graph_suspend_index` / `row_bit`），或在构造时直接用 plan 的
ordinal 并在注释写明两个序号的来源。

**验收**：代码与注释中不再有同名跨域使用；`buildFlatPlan` / `buildSuspensionGraph` /
`resumePcRef` 的读数不变。

**参考**：`docs/discussions/2026-11-11-cfg-infrastructure-review.md` §6.1。

### `SuspendCrossingFixture` 复制 `can_reach_suspend` 闭包

**症状**：测试夹具（`src/z_lowering.zig:7334`）自己又写了一遍 `can_reach_suspend` 的反向闭包
（7395–7407），与生产 builder（7940–7952）同构。改播种或剪枝规则时容易只改一处，让单测与
生产分家。

**机理**：夹具需要构造 `Sema` 与 `EmissionOrder` 不能提供的字段，于是复制了闭包；测试代码
不是生产第二套，但漂移风险真实。

**修法**：抽出共享的 `closeCanReachSuspend`（或等价函数），夹具只负责填种子与边；加随机小图
差分测试，用暴力路径枚举对拍 `classifySuspendCrossing`。

**验收**：夹具不再包含独立闭包；随机差分覆盖环、重边、孤立节点、自环；现有五条边界单测
保留。

**参考**：`docs/discussions/2026-11-11-cfg-infrastructure-review.md` §5.3、§5.4。

### `can_reach_suspend` 仍是全数组 sweep，注释过时

**症状**：`ensureScratch` 的 `reach` / `cut_rows` 已改成 worklist，但 `buildSuspensionGraph`
末尾的 `can_reach_suspend` 仍是 `while (changed)` 全数组扫描（7923–7938）；注释说
“worklist 需要 predecessor 表”（7925），而 `buildReverseEdges` 已经建好 `pred` 表，
`driveRootSet` 就在用。

**机理**：同一套 CFG 基础设施里两种迭代风格并存；长链 + 多回边时是二次方热点。

**修法**：复用 `pred` 做反向 worklist，或把注释改成“当前图规模下全扫更简单”，不要再写一个
不成立的理由。

**验收**：长链/多挂起点探针的编译时间不随节点数平方增长；`classifySuspendCrossing` 的读数
不变。

**参考**：`docs/discussions/2026-11-11-cfg-infrastructure-review.md` §5.1、§5.2、§6.7。

### 直投 store 的目的地只认「帧 `alloc`」与「interned 常量」两种形状

**症状**：`storeDestinationSurvivesResume` 放行两种目的地——帧提升的 `alloc`（`rewriteStorage`
把它的 uses 重指向序言派生的 field pointer），以及前端 interned 成常量的地址（全局的存储、
匿名声明的存储，以及从它们出发的 `field`／`eu_payload`／`opt_payload` 投影）。**有槽形参**
不在其中：`fn body(p: *T) { p.f = zcall ...; }` 里 `p` 被 `.arg` 换成形参 load（`param_rewrite`），
而该 load 的落点由 `rewriteStorage` 按 reader 的执行位置决定，可能是 reader 旁而不是序言，
于是判据看不见它、退回 caller-side slot（`direct=0 stack=1`）。

**机理**：判据问的是「这个地址在续点之后是否仍指向同一个存储」，而形参 load 的**放置四态**
（reader 旁／cleanup entry／容器 preheader／序言）里只有序言与容器 preheader 支配所有
continuation。`rewriteStorage` 跑在 `SlotLayout.init` **之后**，所以那条 load 的落点不在
准入时可得的信息里——这不是漏判 an `alloc`，是判据与放置发生在两个相反的阶段。

**修法**：把「形参 load 的落点」提到判据能问的地方，二选一。
1. 在 `SlotLayout` 里先算出序言派生的 load 集合（而不是等 `rewriteStorage` 现排），让准入读它；
提交前要把「同一 load 的落点」在两个阶段之间保持同源，否则会得到两套互相矛盾的放置。
2. 保留当前顺序，把准入改成**发射后复核**：`rewriteStorage` 排完 load 后回查每个 admitted
的 store 目的地是否确实由序言派生，不满足就撤回。代价是 `store_filled` 的写入要挪到
`BodyPrologue`，`collectCallTails` 的输入随之变化，比 1 牵动更多。

**先决**：先量出这条能拿到多少——语料里 store 形状的 `zcall` 消费者共 17 例，其中形参目标
0 例（`grep -rnE '^\s*[a-zA-Z][a-zA-Z_0-9.]*(\[[^]]*\])?\s*=\s*zcall' tests/*.zig`），
所以当前语料给不出收益读数。要先有一个真实负载形状（例如把 `*T` 形参直接写字段的 handler
型 zfn）才能判断值不值。

**验收**：形参目的地在该 load 由序言派生时得到 `direct=1`，load 落在 reader 旁时仍
`direct=0 stack=1`；两种落点各一条钉子，`check-placement-reach.py` 的精确计数随之加行；
`zcall-store-delivery-*` 六例读数不变（`prologue-stable`／`global-target` 仍 `direct=1`，
其余四条仍 `direct=0 stack=1`）。

**参考**：`docs/maintenance.md` §1.2.8（形参 load 的放置四态）；
`storeDestinationSurvivesResume` 的注释（为什么现在是这两种形状）。

以下条目来自 2026-11-13 的 placement 家族只读调研：五条按需提升路径共用一条判据，
但只有 `alloc` 一条有带类型的答案（`LocalAddress.Placement`）。逐面差异、行号与整理边界见
`docs/discussions/2026-11-13-placement-family-ownership.md`。

### placement 家族：三步整理与两条收尾已落地，无剩余

**原症状**：`zcall` 结果、value container、`@yield` resume 值、SSA spill 四条的“放到哪”没有一个
所有者的答案 —— 各自是两张表的 `contains`/`get` 组合，`direct` 没有名字，`reportPlacementCounts`
因此成了这五类放置的唯一权威表达（约两百行手写字节和，改一条规则要同时改那里的分支）。
`SlotLayout.init` 的四个决策段是匿名块，只有 alloc 那段是 `switch (decidePlacement)`。
`live-across-suspend: kind=` 有四个生产者各自手写同一个 `back_edge` 条件。

**已落地（`233c8e1b`）**：

* `PlacementKind`（`direct` / `stack` / `frame`）+ `Placed`（按它索引一个事件的三个 tally）+
  `PlacementTally.add`。六个事件同形同类型；聚合按枚举全枚举求和，帧那一半有两个独立读数并新增
  断言把“两者相等”变成检查。
* `ValuePlacementDecision`（`callResult` / `valueContainer` / `resumeValue`）各返回一个
  `ValuePlacement`，`SlotLayout.init` 从“两张表的组合”变成 `switch` 一个答案。决策函数不碰表：
  答案由调用方记到那条路径自己的表里。
* `reportBackEdge` + 闭集 `LiveAcrossSuspendKind`，四个生产者收敛成一处。

**验收**：全语料 674 例在六个 `*-placement`、`live-across-suspend`、`frame-bytes`、
`frame-padding` 上逐字段 Δ0。后两行是第 2 步的判据：决策对象一旦改动 append 顺序，即便计数仍
加得通，字段偏移也会变。

**原先在账的两条，现已关闭**：

1. ~~**零宽四条形状四种写法，理由分散**~~ —— **重新定性：它们不是同一个概念，不需要集中说明**。
   四条规则共享的只有“类型没有运行期位”这个属性，处置不同的原因是**四个不同机制各自排除了零宽
   值**，不是一个决策的四种写法：

   | 种类 | 处置 | 排除发生在哪里 |
   |---|---|---|
   | `alloc` 局部 | **仍占槽** | 不排除 —— 地址本身是值，`@intFromPtr(&x)` 要跨挂起稳定 |
   | `zcall` / `@yield` | 登记 `zero_width_*`，走 `placeZeroWidthReads` | 收集时分类（发射侧还要问同一问题） |
   | 容器 | 不占槽，不收集 | `hasRuntimeBits` 过滤 |
   | spill | 不进 `slot_of` | `analyzeSpills` 的计数已排除，`emitSpills` 再跳一次 |

   想给“为什么不同”写一处集中说明时，能写出来的只有“零宽不需要存储”——那句话对 `alloc` 那条
   恰恰是错的，对其余三条也不足以解释机制。所以本条的正确处置不是加载体，而是**承认这是四个独立
   决策**，各自注释保留自己的理由。

   **其中 spill 那条不是“形状罕见”，而是不可达**（已核，`tests/spill-zerowidth-no-reader.zig`
   钉住）：`Sema.resolveValue` 对任何“只有一个可能值”的类型直接返回那个值，所以零宽操作数的每个
   运行期消费者都在 body 构建时就被折叠掉，定义到达 `analyzeSpills` 时**没有任何 user**。没有
   user ⇒ `crossesSuspend` 从不被问 ⇒ `needs_slot` 恒假 ⇒ 零宽定义永远不进 `SpillPlan.defs`。
   `emitSpills` 的零宽分支因此不是“语料里没出现”，而是**进不去**；它作为守卫保留，注释按此写明。
   验证方式是给该分支加硬 `abortCompilation` 后跑全语料 688 例全部通过——断言从未触发。

2. ~~**`ReadShape` 的五个成员是第三份平行清单**~~ —— **已落地**（`3bc669c8`）。`ReadShape` 的
   五个成员里，`call_result_reads` 与 `yield_reads` **在类型上**就到不了它们命名的那条失败分支
   —— 两个调用点的 `slot_ptr` 声明为 `Air.Inst.Index`（非 optional），所以
   `placeReads` 的 `slot_ptr == null` 分支对它们不可达。这个结论来自读调用点，与语料无关。
   现在 `ReadDelivery` 用 union 表达“有槽 / 无槽”，`ZeroWidthOrigin` 只保留三个能到达的 origin。
   无生产者的枚举成员与 `FrameSlotSource.loop_switch` 是同一个缺陷形状。

**参考**：`docs/discussions/2026-11-13-placement-family-ownership.md` §3–§4；
`docs/discussions/2026-11-04-placement-family.md`（家族分类与计数等式）；
`docs/discussions/2026-11-09-cfg-reachability-placement.md` §4（判据）；
`docs/discussions/2026-11-11-cfg-infrastructure-review.md` §6.3。

## 2. 当前水线（唯一基准）

指纹 `a9d144e687b1b437a285b95f51d4bd7ac69af09332f9d173be86d1f081fe3508`
（`cat build/stage3/.source-stamp`；内容指纹，`LC_ALL=C`，跨机可比）。

本指纹上的读数（2026-11-14）：`./work/build.sh` **BUILD OK**；`./work/run-tests.sh` Debug
**685/685 PASS**（批量 unit）、ReleaseSafe **685/685**、ReleaseFast **684/685**
（`resume-after-done-panics` 是 safety-only 用例，与既登记一致）；`./work/run-unit.sh`
**84/84**；`./work/run-reject.sh` **100/100 REJECT**；`./work/gates.sh`
**42/42 pass / 0 red / 0 skip**；`./work/run-probe.sh` **11/12**（唯一 CRASH 是
`tests-probe/void-switch-plain.zig`：零位 loop-switch 操作数在普通函数里本来就致命，它是对照而不是
回归）；`tests-bug/` 空。ReleaseSmall **未在本指纹复跑**，不隐含通过。

本指纹上新增的两个钉子把直投 store 的准入从两侧钉住：`tests/zcall-store-delivery-global-target.zig`
（interned 常量地址 ⇒ `direct=1`）与 `…-threadlocal-target.zig`（`threadlocal` ⇒ `direct=0 stack=1`），
精确计数在 `check-placement-reach.py`；读数、反向验证与帧字节 Δ0 见 `perf-baseline.md` §2.26。

指纹与读数只代表**该次构建**；改动编译器源码后必须重建并重测（stale 守卫是权威判据），
不拿旧指纹对账。更早的水线与每轮读数在 git 历史里。
