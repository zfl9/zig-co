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

### `zcall` 直投 store 的目标指针是隐藏 use

**症状**：`p.* = zcall leaf();` 在当前 stage3 上静默错值，探针输出 `done=0 x=0`；
`arr[i] = zcall leaf();` 与 `s.x = zcall leaf();` 触发 `emit-verify-dominance` ICE。
探针已按 §1/§3 的纪律落进树里，由矩阵驱动：

| 形状 | 文件 | 当前判决 |
|---|---|---|
| 参数 `p: *u32` | `tests-bug/store-filled-param.zig` | RUNFAIL（`done=0 x=0`，静默错值） |
| `arr[1] = zcall ...` | `tests-bug/store-filled-cross.zig` | CRASH（`emit-verify-dominance`） |
| `s.x = zcall ...`（局部 struct 字段） | `tests-bug/store-filled-field.zig` | CRASH（`emit-verify-dominance`） |
| 普通 `var a: u32`（**正确**，对照） | `tests/zcall-store-delivery-prologue-stable.zig` | PASS（已转正） |

复现：`./work/run-bug.sh store-filled`；对照：`./work/run-tests.sh zcall-store-delivery-prologue-stable`。

**判别式（已核对 IR）**：分界线不是“store 直投”本身，而是**结果指针是否 prologue-stable**。
local 那条之所以正确，是因为 `rewriteStorage` 把 `alloc` 的 uses 重指向帧槽指针，而那条
field-pointer 指令在 **Entry** 块里（`%5 = getelementptr ... ptr %2, i32 0, i32 2`），Entry 支配
每个 continuation（每次 drive 都重新进入函数）。参数那条拿到的是 `.arg`，backend 把它降成
`undef`，子调用写向 `undef`；派生指针（数组元素、struct 字段）拿到的是真实指令，但那条指令
在挂起之前，`deliveryPtr` 在 continuation **之后**读它，于是 dominance 检查报 ICE。

**机理**：`Emitter.deliveryPtr` 的 `.store` 分支（`src/z_lowering.zig:9960` 起，`.store` 在
`:9987`）在 zcall 的 continuation label 之后读取 `store.bin_op.lhs`；`UsersIndex` 把这次读记在
store 指令上（挂起之前）；`placeReads`（`:13483`）与 `readerIsEmitted`（`:13188`）又按
`PlanTables.store_filled` 把整个 store 跳过；`LocalAddress.Flow` 因此在 store 的位置判 access，
看不到 post-resume 的访问。`store_filled` 是“这条 store 不发射”的 codegen 事实，不是“这条
store 不读任何操作数”的 def-use 事实。`checkEmittedBody` 的可见性检查也拦不住参数那一支：
`.arg` 被发射进 emitted body（backend 需要参数序号），支配意义上“可见”，但它的值对 backend
是 `undef`——**可见 ≠ 携带值**。

**修法**：二选一，优先最小修法。

1. `.store` 直投只在目标确定 prologue-stable（帧槽指针、形参 prologue load、result pointer
   等）时成立，否则退回 caller-side result slot 并保留 store；`callTailShape.store_then_ret_load`
   同步收紧。
2. 给 delivery 加一条指向 store lhs 的 post-resume 隐式 use 边，让 `UsersIndex` 与
   `LocalAddress.Flow` 看到真实读取点。

**验收**：三个在账用例转正（`tests-bug/store-filled-{param,cross,field}.zig` → `tests/`，保留
值断言），且 `tests/zcall-store-delivery-prologue-stable.zig` 必须继续 PASS —— 它就是“修复不能把
direct store 投递整体关掉”的钉子；`tests/zst-consumer-volatile-store.zig` 用 `volatile` 关掉了
direct store，不能替代；`check-local-address-reach.py` / `check-placement-reach.py` 的计数随修复
更新。

**参考**：`docs/discussions/2026-11-11-cfg-infrastructure-review.md` §2、§6.2、§6.4、§6.5。

### `emitsNothing` 过滤在放置站点间不一致

**症状**：`emitsNothing`（`:6733`）在五个消费点里只有三处被问：`analyzeSpills`
（`:8204`）、`readerIsEmitted`（`:13188`）、`placeReads`（`:13448`）；两个 z 结果的判据
`zInstResultReadsStayInSegment`（`:9084`）与 `valueContainerReadsStayInSegment`（`:9177`）
不问它。一个被 emitter 丢掉的 `dbg_var_*` 记录如果在挂起后读 zcall/容器结果，会被判成跨挂起
并多要一个 frame slot，然后 `placeReads` 又跳过它，load 不会发。

**已核实的部分**：安全方向确实成立——多算一个 dropped record 只会多付字节（判成跨挂起 ⇒ 进
帧），不会少判；所以这条是精度问题不是错值问题。`readsNothing`（`:6742`）是另一个集合，只有
`countReads` 问它，两者不要混。

**机理**：同一份“emitter 不落指令”的 tag 集合被不同站点按不同问题解释。`maintenance.md` §1.3
的退役表写着“五个站点共用 `classifySuspendCrossing`”——那句说的是**分类器**共用，前置的 tag
过滤从来不在它的射程内；实际差异就出在过滤这一步。所以要么把过滤也统一，要么把这句叙述写清
成“共用分类器，各自的 reader 集合可以不同”。

**修法**：二选一，方向要先定。
1. 统一过滤：两个 z 结果判据也先问 `emitsNothing`，五站点前置集合一致。
2. 收窄叙述：在 `zInstResultReadsStayInSegment` / `valueContainerReadsStayInSegment` 的注释里
   写明为什么这里故意把 dropped record 算作 reader（例如“槽的判据要覆盖所有声明的读者，
   以免将来某个 record 变成落代码的标签时判据悄悄变宽”），并把 `maintenance.md` §1.3 那行
   补成“共用分类器；前置 reader 过滤按站点自己的问题决定”。

**验收**：挂起后只被 `dbg_var_*` 读取的 zcall/容器结果不因 dropped record 多出 frame slot
（选 1），或两处注释说明理由且维护档措辞同步（选 2）；
`alloc-placement` / `call-result-placement` / `value-container-placement` 计数不出现该回归。

**参考**：`docs/discussions/2026-11-11-cfg-infrastructure-review.md` §6.3。

### `buildSuspensionGraph` 缺 tag→边覆盖门

**症状**：`buildSuspensionGraph` 的 `else => fallThrough`（`src/z_lowering.zig:7900`）把未显式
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

**症状**：测试夹具（`src/z_lowering.zig:7321`）自己又写了一遍 `can_reach_suspend` 的反向闭包
（7380–7392），与生产 builder（7923–7938）同构。改播种或剪枝规则时容易只改一处，让单测与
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

## 2. 当前水线（唯一基准）

指纹 `976ec878946dc18600aa694d830b3a1255fb6f583670d042d8e0743702ce608d`
（`cat build/stage3/.source-stamp`；内容指纹，`LC_ALL=C`，跨机可比）。

本指纹上的读数（2026-11-11）：`./work/build.sh` **BUILD OK**；`./work/run-tests.sh` Debug
**677/677 PASS**（批量 unit）；`./work/run-unit.sh` **82/82**；`./work/run-reject.sh`
**100/100 REJECT**；`./work/gates.sh` **41/41 pass / 0 red / 0 skip**；`./work/run-probe.sh`
**11/12**（唯一 CRASH 是 `tests-probe/void-switch-plain.zig`：零位 loop-switch 操作数在普通函数里
本来就致命，它是对照而不是回归）；`tests-bug/` 空。ReleaseSafe／ReleaseFast／ReleaseSmall
**未在本指纹复跑**，不隐含通过。

指纹与读数只代表**该次构建**；改动编译器源码后必须重建并重测（stale 守卫是权威判据），
不拿旧指纹对账。更早的水线与每轮读数在 git 历史里。
