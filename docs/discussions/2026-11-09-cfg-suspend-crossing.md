# 跨挂起判据：SuspensionGraph 的 CFG 可达性取代静态段号，兼谈地址逃逸的封闭世界

> 记录日期 2026-11-09；对象是 `src/z_lowering/` 的 `EmissionOrder`、改造前的 `useIsLoopCarried`、
> `suspendPointRunsAfterUse`、`isValueRedefinedBefore`（三者均已退役）、`PointerFlow.Flow`，以及
> 五个消费「跨挂起」判据的站点。本文是设计记录，只作参考、**不作判据**。
>
> **术语**：本文的 **segment** 指发射序 CFG 上不穿挂起点的一段执行（现行判据的单位）；
> **segment number（段号，`seg_of`）** 指退役的线性近似（一条指令之前有几个挂起点）。
> 两者不是同一个东西：前者由可达性回答，后者由发射序位置回答。
>
> **现行入口**：完整判定是 `SuspensionGraph.classifyCrossing`（`.crossing` 四态加 `.reachable`）；
> 放置路径经 `crossesSuspend` / `liveAcrossSuspend` 取布尔并按需记事件，load-sharing 与发射后审计
> 各用 `isSameSegment` / `crossesSuspend`。图本身见 `src/z_lowering/SuspensionGraph.zig`。

## 1. 改造前的形态：一个近似、五个所有者（已由 §4 取代，函数名不再存在）

改造前，跨挂起判据由挂起点序号（`seg_of`：一条指令之前有多少个挂起点）回答，五个站点各写一遍
语义略有不同的子句：

| 站点（现行函数名） | 旧子句 | 今天 |
|---|---|---|
| AIR 值 spill 集合 | `use_seg <= def_seg and !loop_carried_clause` ⇒ 无需槽 | `crossesSuspend` |
| spill 改写 | 同一子句 ⇒ 不改写该读 | 同一由 `crossesSuspend` 建立的 `SpillRecord` |
| `zcall` 结果 / `@yield` resume 值 | `use_seg != def_seg + 1` ⇒ frame | `liveAcrossSuspend(.z_value)` |
| block parameter | 所有读共享同一段，且挂起点不在读之后 | `SpillAnalysis.analyze` 对 label 定义的 `crossesSuspend` |
| `alloc` 局部 | `use_seg != local_seg` ⇒ `different_segment`；回边 ⇒ `loop_carried` | 层 1 + 层 2 |

段号只有一个本事：回答「a 在 b 之前的静态位置上吗」。它的缺陷不是算错，而是把**发射序**
当成了**时间序**。回边让「静态上更早」的指令在时间上跑到更晚的位置，线性序表达不了控制流，
所以每个站点都得再补一个回边子句，而各站点的补丁形状还不一样（`<=` / `!=` / 「共享同段」）。
判据本身只有一个，站点有五个 —— 改一次要改五处，这是 §4 收敛的理由。

同一近似的已知缺陷（全部偏保守，即错的方向是多付帧字节，不是错值）：

1. 循环里 `use(obj); @yield(); break;` —— 挂起后没有回到下一次 use 的路径，仍判回边携带。
   这是当初 `open-issues.md` 登记的症状，现在由 `tests/alloc-loop-exit-not-carried.zig` 锁定。
2. 子 body 里的 `store` 不算屏障：旧子句只扫读所在 body 的直接成员，而段号无法证明「这条写支配
   这条读」。代码把这一点锁定成响亮失败而不是默默放宽；图上的「绕回定义的路径」才是今天的答案。
3. 同一 natural loop 里的任意挂起点都算「读之前的挂起」，不问从它出发是否可达该读。
4. 「段号相等」被当作「同 segment」的充分条件，而它只是必要近似。
5. 误判代价是乘性的：一个挂起点在循环里，错一次就每轮付一对 store/load。

## 2. 目标判据

把「值需要帧」拆成**两层**，两层各有自己的失败代价，因此不能合并：

**层 1（五条路径共用）—— 跨挂起存活**

> 值需要帧 ⇔ 读与定义不在**同一个 segment**：读不在定义的射程内（cleanup body），或者存在一条
> 从定义到读的路径穿过挂起点。绕回定义的路径不算——定义重新执行送的是新值。

两个方向都要，各自的失效形状见 §4.1：只有“经过挂起点”会漏掉定义根本到不了的读（cleanup body），
只有“可达”会漏掉环回带到挂起之后的读（loop-carried）。

`alloc` 局部、`zcall` 结果、块参数、`@yield` resume 值、寄存器值 spill 五条按需提升路径
共用这一条判据与同一张 def-use 图（现成的 `UsersIndex`）。`loop_carried`、
`different_segment`、`suspendPointRunsAfterUse`、`isValueRedefinedBefore` 全部由它取代。

**层 2（只对 `alloc`）—— 地址捕获上界**

> 地址一旦交给 walk 之外的持有者，无论可见 use 是否跨挂起，存储都必须在帧里。

这不是第二种分析，而是同一条活跃性跑在「地址」这个值上，外加一个捕获上界：

| | 值面（四个投递面） | 地址面（`var` 的局部） |
|---|---|---|
| def-use 图 | AIR 寄存器值 | 同一个 `UsersIndex` |
| 需要帧的条件 | 层 1 | 层 1 |
| 额外上界 | 无 | 地址已逃逸给不可见持有者 |
| 漏判后果 | 读陈旧值（可测、可回归） | 悬垂栈地址（UB、崩、静默错值） |

两者「漏判代价」差一个数量级：层 1 漏判是一条可测、可回归的陈旧读，层 2 漏判是悬垂栈地址，
所以层 2 必须 fail-closed，层 1 则承受得起一次对照推进。
把层 2 并入层 1 会得到一个既不够保守（地址面）又不够激进（值面）的判据。

理论上层 1 就是经典的 **may-liveness / reaching-definition over the CFG**：一个值在某个挂起
**边**上必须同时满足「定义可达该边」与「该边可达某次 use」。这就是 `eh_state.stores`
（Clang Itanium C++ ABI 的「live across a landing pad」）与 LLVM `DominatorTree::dominates`
共用的问题形状。成熟机制里唯一需要抄的是这个，不是它们的 frame 形态：LLVM `CoroSplit` 的
frame 是一个 alloca 容器，Clang `CoroutineFrameBuilder` 与 Rust 的 coroutine layout 同理，
所以它们只需活跃性就够；本仓的 frame 是固定 layout 加 pc dispatch，不在帧里的存储是原生 alloca，
而 `buildAlloca` 把每条 alloca 都放在入口块，因此「不在帧里」与「只活一次 drive」是同一句话。

**退役的是「段号作为时间序代理」，不是 `EmissionOrder`**：`pos_of` 与 body tree 仍是 frame layout、
spill 改写顺序与验证器（如 `loadRedirect` 把 load 摆在读之前）的输入。段号表本身也已退役：
最后一个读它的地方是 spawn 展开审计（节点 4），改成问图之后它的**值**没有读者了，只剩「这条
指令被走查记录过吗」这个存在性问题——而 `pos_of` 与它同键集，于是整张表删掉，
`pos_of` 兼任「已记录」的判据。

## 3. CFG 从何处派生：拓扑表已存在，不需要扁平化也不需要两阶段发射

### 3.1 为什么 placement 不能移到扁平化之后

在扁平 AIR 上建图确实更简单（`z_label`/`z_br`/`z_cond_br`/`z_switch_br` 把控制流显式化；
lowered body 的 `z_switch_br` 直接命名 case body 的 label，未 lower 的源 `switch_br` 的 case 体
仍是内联体），但「先扁平化、再定放置」在本 IR 里有
三个硬约束，不是工程量问题：

1. **槽索引烧进了 `field_ptr` 指令。** 帧是发射前固定的 tuple 类型；promotion 进来的 local 把
   每个 use 重定向到 `field_ptr(frame, slot)`。放置后移意味着这些指令要事后创建并插进
   `emitted_body` 中部，而 AIR ref 是**有序数组里的下标**、codegen 按 index 顺序发射，插入会
   移动后面所有 index 并打断全部既有 ref。pass 没有重编号机制。
2. **就地改写不可逆。** `redirectUses` / `loadRedirect` 改的是 **Sema 自己的指令**的操作数
   （`air_instructions.items(.data)`），不是 pass 追加的副本；没有保存原值的表。因此
   「试一套布局 → 回退 → 再试」在结构上做不到，双发加回滚被这一条直接否掉。
3. **`frame_ty` 在发射前已发布并被调用方读走。** `zfn_frame_types` → caller 的 `spawn_alloc`
   取 `alloc_size`，所以帧必须在 pass 返回前定稿。

结论：扁平 AIR 是**结论**而不是输入；能前移到发射之前的只有**拓扑**，不是放置。

### 3.2 拓扑先行，但图不读标签表

设计稿注意到 `plan.label_tables.body_label_of`、`plan.label_tables.join_label_of`、
`plan.label_tables.continuation_label_of` 全部在 `Plan.build` 里分配，**早于 `EmissionOrder` 与
frame layout**，密集覆盖 `[0, label_count)`，并由 `checkPlan` 的两项断言守着（label cursor 与已发标签
一致、每个 body 的 break/continue/fall-through 都解析到目标）。发射期 `next_label` 只分配
`label_count` **之上**的块：yield edge、cancel guard、合成块参数之外的 site-local 块、`zcall`
continuation、try continuation。这些是线性拼接或在 `join_label_of` 汇合的内部块，
**不改变用户指令之间的可达性**，所以放置分析可以忽略它们。

设计稿据此把图写成：

```
CFG = f(EmissionOrder.order, BodyTree, plan.label_tables.body_label_of / join_label_of / continuation_label_of)
```

实际落地没有采用这条标签公式：`SuspensionGraph.build` 从 `EmissionOrder` 记录的成员链
（`first_of` / `next_in_body` / `body_of_node`）与挂起 continuation 派生边，不读 `LabelTables` 的任何标签。
`EmissionOrder` 已在本阶段完成记录，图随它在 `Plan` 中构建，因此仍满足“放置前拿到拓扑”，
同时与 frame layout 和 label 分配完全解耦。上面的公式只说明当时论证过拓扑前移的可行性，不是现行输入。

### 3.3 节点与边

**节点 = 指令**。理由：`pos_of` 按指令编号，frame layout 按指令序落成，挂起点是单条指令，
行活性也需要指令粒度。代价是 join 在 body 层面是隐含的（无 phi，join 由 Sema 的 block 结果承担），
实测最坏几百个节点。

下表用设计稿的 label 词汇写出 tag 级边语义；现行 builder 不读这些 label 表，而是从
`EmissionOrder` 的成员链与挂起 continuation 派生实际边，见 `SuspensionGraph.build`。表里的
`join_label_of` / loop label 应读作“边的目标语义”，不是图的输入；lowering 后的 `try` 由替身
承载。边规则（与 emitter 的展开一一对应，见 `emitBody` / `emitChild` / `emitBr` / `emitRepeat` /
`emitSwitch` / `emitSwitchDispatch` / `emitTryArm` / `emitCondBrArm`）：

| 成员 | 后继 |
|---|---|
| 普通指令 | 同 body 的下一条；body 末尾则走 `falls_to` |
| `z_yield` / `z_call`（挂起点） | **跨挂起边**：`plan.label_tables.continuation_label_of` 指向的 continuation |
| `block` / `inline` | body 首位；body 末尾 → `join_label_of[container]`（即 enclosing body 的 continuation） |
| `loop` | body 首位；body 末尾（`repeat` 或耗尽）→ **loop body 自己的 label**（回边） |
| `cond_br` | then 首位、else 首位；两臂末尾 → enclosing 的 join |
| `switch_br` / `loop_switch_br` / `z_switch_br` | 每个 case 首位、else 首位；末尾 → join |
| `switch_dispatch` | loop switch head 的块参数（下一操作数作为 `z_br(head, value)` 回边分支实参送入 head，不再写槽；见 §3.4） |
| `try` 四 tag | flag 替身 → {payload 替身（成功路，紧跟分支后的 continuation）、try body 首位（错误路）}；payload 替身与 try body 末尾 → join |
| `br` | 目标 block 的 `join_label_of`，即它所在 enclosing body 的 continuation |
| `repeat` | 对应 loop body 的 label（回边） |
| `ret` / `ret_safe` / `ret_load` / `trap` / `unreach` | 无 |
| cleanup body | 单独入口域，从拥有它的 zcall 站点进入，出口是 `ret` |

挂起点集合是现成的：`EmissionOrder.suspend_points`。环判定**不能**复用上游设施：
`Air.Liveness` 把每个 z tag 当 `unreachable`，而本 pass 自己建发射序图：segment 与 drive-root 查询
把 `z_yield`／`z_call` 当挂起点，结构环查询 `inCycle` 则展开所有边（两种挂起点的 continuation
都算边）；`src/codegen.zig` 的 `wantsLiveness` 因此对带 z tag 的 body 直接跳过上游 liveness。
本 pass 的 AIR 又没有 `label`/`br` 循环结构（全部扁平化），所以既拿不到 LoopInfo 也拿不到现成的
支配树，图与环判定都得自建。`BodyTree` 曾经提供的 `enclosing_loop` / `loop_depth` 词法环信息已随
旧形参判据退役；现行环判定由 `SuspensionGraph.inCycle`（结构 CFG 环）／`driveRootsAtOrBefore`
（drive 入口）在发射图上回答。

### 3.4 落地后的五条修正（实现期量出来的，不是设计期的猜测）

落地时发现五条语义细节，判据没有它们会给错答案。它们现在是源码注释里的事实，这里记判据：

1. **挂起点上的定义从 continuation 开始活**。`zcall` 结果与 `@yield` 的 resume 值在 resume 之后才存在，
   所以它的 live range 起点是 continuation；并且**它自己那次挂起永远不算**——值是被那次挂起送来的，不需要
   再熬过它一次。这一条在实现里是"扣除 def 的序号"，扣早了会丢掉真实回边（循环重入同一挂起点），
   扣晚了每个 `zcall` 结果都会因为 continuation 相邻的读而被判跨挂起。
2. **绕回定义的路径不送旧值**。循环里 `load; add` 相邻，而挂起点在同一环体稍后处：朴素
   "def 能到达的挂起 ∩ resume 能到达的 use" 会判跨挂起，但下一次迭代的读由**下一次的**
   `load` 供给。修法是把 def 从图的内部节点中剔除（种子也不落在 def 上）。
   **判据不是"def 在 loop body 里"**：`switch_dispatch` 循环没有 `loop` 指令，环体深度是 0；
   所以剔除是无条件做的，def 不在环上时它是空操作。
3. **种子不能在 def 上**。若 def 恰好是某个 continuation 的第一条指令（`zcall; wrap_optional` 就是），
   在 continuation 播种会把序号直接灌给 def 的所有后继。这一条与第 2 条同源：值由那次 resume 产生。
4. **dispatch 回到 head，不需要影子节点**。设计期曾给 head 造一个“带 head 后继、不带 head 本身”的
   影子节点，理由是 dispatch 回边会重入 head，所以“head 又跑了一次”为真而“head 的操作数又被读一次”
   为假。落地后这一条被剪枝顺带解决了：绕回**定义**的路径本来就不送旧值，而 loop switch 的操作数
   定义在 head 之外，dispatch 回路也不经过它——`loop-switch-head-placement` 的
   `block-param-placement: direct=1 frame=0`（head 为块参数）就是这一条的锁定用例。影子节点因此没有进代码。
5. **cleanup 体只走查一次**（`entered_bodies` 表）。见 §4.1 第 4 条——那是实现期撞出来的，不是设计期想到的。

### 3.5 为什么不选另外三种架构

| 方案 | 判定 | 理由 |
|---|---|---|
| 扁平化后建图 | ✗ | §3.1 的三个硬约束；要成立就得把 AIR 换成可重编号的 IR |
| 两阶段发射（skeleton 干跑 → 分析 → 真发射） | ✗ | 要在 emitter 每个 append 站点加模式分支（最热的函数长出模式位），而拓扑根本不依赖数据搬运 |
| 另写一套 mirror emitter 的下降逻辑 | ✗ | 这正是 `EmissionOrder` 今天的状态（其 doc 直言 “must descend into exactly the tags the emitter descends into”），靠 `check-body-container-lockstep.py` 兜 |
| **从发射序的成员链派生** | ✓ | `first_of` / `next_in_body` / `body_of_node` 与挂起 continuation 已在放置前可用；无 emitter 模式、无重复下降、无回滚 |

**真值校验已落地（always-on）**：扁平输出是真值，`EmittedBody.assertGraphEdges` 在提交 gate 前把两张图
按**run** 对拍——发射位置由 emitter 的 origin mark 归属到 AIR 指令，块后继由 `collectBlockTargets`
从发射出来的指令读，派生边则先穿过 emitter 不发射的节点压缩。两个方向都查：体里每一次转移必须是
派生边（漏边的方向，会让值留在寄存器里跨挂起），每条派生边必须有一次转移（多边的方向，只多费帧字节）。
不一致走 `abortCompilation`：两侧都是 pass 自己的表，拒绝会把 ICE 读成“形状不支持”。豁免只有三类，
都写在站点注释里：挂起点的 continuation 边由 drive 的 dispatch 进入（按 continuation label 所在块核对）、取消臂进入
cleanup body 首成员（图故意不给它入边，那正是“cleanup 里读到的是上一次 segment”的判据）、以及不可达块
（折叠 switch 的 case body 照常发射）。静态的 `suspension-graph-arms` 仍然只回答“tag 有没有臂”，
两者互补。

## 4. 层 1 的裁决（落地后的形态）

判据是两件事的合取，缺一条都会错（§4.3 记着每一条单独用时在语料上撞到的形状）：

1. **读在定义的射程内**：`u` 必须能被定义的可用点到达。cleanup body 从 cancel arm 进入、没有普通
   指令可达它，读到的是上一次 segment 留下的存储——交集对它是空的，而它恰恰最需要帧。
2. **没有挂起站在两者之间**：`canReachSuspend(可用点(d))` 与“continuation 能到达 `u`”的挂起点集合相交为空
   （扣掉 d 自己那次挂起，剪掉绕回 d 的路径）。这一步才是“值在同一个 segment 里还活着”。

```
classifyCrossing(d, u).crossing =
    | u 不在 reach(可用点(d))            → forward（u 写在 d 之后）/ back_edge（写在之前或同时）
    | ∃s: d 可达 s，cont(s) 可达 u      → back_edge（s 落在 u 之后）/ forward（落在之前）
    | 否则                               → none
```

**分类看的是挂起点落在读的前面还是后面**：`witness >= u` 就是“读写下之后才挂起、环回把它带到
挂起之后再跑一次”，也就是发射序无法表达的那一种，`live-across-suspend` 只记这一种。第一行没有挂起
可指，按发射序分。定义在挂起点上时，可用点是它的 continuation。

四个形状的验算（与 §2 的表一致）：

| 形状 | 判定 | 理由 |
|---|---|---|
| `@yield(); var x; use(x);` | 留栈 | `x` 的可用点是 continuation，读在射程里，两者之间没有挂起 |
| `obj += 1; @yield();` 且有回边 | 进帧 | 定义可达 `@yield`，而 `@yield` 的 continuation 绕回环头后到达读，绕回路径不经过定义 |
| `use(obj); @yield(); break;` | 留栈 | 定义与读同 segment；`@yield` 的 continuation 从这里出去后回不到这个读 |
| 内层循环读、外层循环体后段挂起（`loop-carried-local` 的 `nested`） | 留栈 | 绕回 `alloc` 的路径会重新执行 `alloc`，送的是新值；`loop_carried` 曾在这里误提升 |

### 4.1 四条实现期的修正

1. **可达性单独不够，交集单独也不够**。`∃s: d → s → u` 答的是“值活着的时候挂起过”；读如果**根本
   不在 d 的 segment 内**（cleanup body 由 cancel arm 直接进入，没有普通指令可达它），这个交集是空的，
   而那个读恰恰是最需要帧的一种——它读的是上一次 segment 留下的存储。两条都要：读先得在 d 能到达的
   节点集里，再看有没有挂起把两者隔开。单元锁定在 `SuspensionGraph.zig`：
   “an unreachable read is placed by emission order on either side of the start” 锁定位置回退本身，
   “a cleanup read is a crossing even though no resume reaches it” 锁定 `resume_reachable` 只是缓存
   的剪枝条件——它说“没有 continuation 到达这个读”，和当年那条交集规则读的是同一个事实，但判定仍先过可达性
   那一关，读照样进帧。
2. **绕回定义的路径要剪掉**。定义自己在环上重新执行时送的是新值：`load; add_safe` 相邻、挂起点
   在同一环体稍后处，是语料打红的第一个误报。剪法是“以每个 continuation 为种子”的同一张行集，**只是不穿过
   定义节点传播**；定义不在环上时剪枝是空操作。判据不是“def 在 loop body 里”——`switch_dispatch`
   循环没有 `loop` 指令。
3. **种子不能落在定义自己身上**。若定义恰好是某个 continuation 的第一条指令（`zcall; wrap_optional`），
   在 continuation 播种会把序号直接灌给它的所有后继。这一条与第 2 条同源。
4. **cleanup 体不能被重复走查**（见 §3.4 第 5 条）：同一条指令被记录多次时 `pos_of` 只留下最后
   一次，判据于是拿错实例去比。修在源头，不是让判据去猜实例。

### 4.2 五个消费站点怎么用同一个判定

| 站点 | 定义 | 读 | 备注 |
|---|---|---|---|
| 值级 spill（`SpillAnalysis.analyze` / `emitSpills`） | 定义指令 | user 表里的读 | 两处必须同一判定，否则漏改一条读 |
| z 指令槽（`SuspensionGraph.zInstResultStaysInSegment`） | `zcall` / `@yield` | 直接操作数里的读（`EmissionOrder.readersOf`） | z 指令本身是挂起点，可用点是 continuation |
| 块参数 spill（`SpillAnalysis.analyze` / `emitSpills` 的 `z_label` 分支） | 物化 `z_label(T)` 定义 | 跨挂起读者 | 单写点：label 处 store，读者按组 load |
| alloc 局部（`PointerFlow.Flow.noteCrossesSuspend`） | `alloc` | 派生出的存储访问 | 地址闭包（层 2）不变 |
| resume 值 | `@yield` | 直接操作数里的读 | 与 z 指令槽同一个函数 |

块参数的定义点是物化的 `z_label(T)`，与普通 single-write 定义走同一套 `crossesSuspend` 判定；
它不依赖旧的投递面锚点规则。

### 4.3 被否掉的三条简化

- **只用交集**（当时写作 `needsFrame = canReachSuspend(d) ∩ resumesCanReach(u) ≠ ∅`；
  `resumes_can_reach` 后来退役，现行由 `classifyCrossing` 读的 `cut_rows` 承担同一角色——按定义
  重建；没有 continuation 能到达该定义时与读锚点共用一张全局无剪枝表）：漏 cleanup body
  （§4.1 第 1 条）。
- **只用可达性**（“读不在 `segment(d)` 里就进帧”，`segment` 不跨挂起点）：loop-carried 全体漏判——读在
  环头、挂起在环体，读**确实**在 `segment(d)` 里（第一轮就到得了），只有环回才把它带到挂起之后。
  语料里 28 个用例立刻变红（`loop-carried-local`、`while-let-loop-suspend` 等）。
- **把全部实例两两相比**（cleanup clone 里同一指令出现多次）：clone 之间互不读取，比对只会造出
  假的跨挂起。根因是走查重复，见 §4.1 第 4 条。
- **朴素 `LiveIn(d) ∩ LiveOut(u)`**：方向相反，`@yield(); var x; use(x);` 会误报（两个集合都含
  s，但一个问“谁能到达 d”，一个问“u 能到达谁”）。

支配自检：pass 的放置不改变支配，承载它的性质是 `loadRedirect` 把每条 load 摆在读之前。
按会话决定**不新增 shadow gate**。发射后的支配由 `EmittedBody.check` 的 `checkVisibility` /
`dominatorIntervals` 验证；`checkEmitOrder`（`emit-verify-dominance`）只做发射序上的线性
use-before-def 检查，不是支配证明。cleanup 体的重复走查在落地期间由现有检查暴露（§4.1 第 4 条）。


## 5. 层 2 的现状与封闭世界

`PointerFlow.Flow` 的 `classify` 把地址的每种角色分成三类动作：`access`（存储访问）、
`borrow`（`@spawn`/`@resume`/`@cancel` 的全部操作数）、`escape`。前两类过层 1，第三类
无条件进帧。问题在于 `escape` 这一列混着两种性质完全不同的东西：

> 记录时的三种动作。此后 `observe`、`carrier_field`、`silent`、`derived` 各自成档，角色表共七态
> （机制见 `2026-11-07-alloc-storage-escape-analysis.md`）；这一节的分类问题与结论不变。

| 类别 | 成员 | 性质 | 可收窄？ |
|---|---|---|---|
| **A 真逃逸** | `.call` 族实参、`.ret` 族、`.atomic_*`、`.cmpxchg_*`、`.assembly`、`memset` 的 rhs | 接收者在 walk 之外，读它的时刻无上界 | 否（见 §7） |
| **B 建模缺口** | `.br` 的 operand、`.switch_dispatch`、`.loop_switch_br`、`.try_ptr` / `.try_ptr_cold` | 值只是经过一条 CFG 边，两侧都在同一个 walk 里 | 是，且不需要 CFG（见 §6） |

「封闭世界」这条直觉真正成立的范围是 B 类，加上一条已经成立的事实：`alloc` 在栈籍路径上
留在自己的发射位置（`runPipeline` 对 `alloc_stack` 成员 `continue`，body 照原样落下 `alloc`），
而 `buildAlloca` 把所有 alloca 放在入口块——**栈籍存储的寿命等于一次 drive，不会更长也不会更短**。
于是层 2 可以改写成一句可判定的条件：

> 一个 `alloc` 局部留栈，当且仅当：层 1 说它的每次访问都在同一次 drive 内，**并且**它的地址
> 没有逃出可以静态枚举的访问集合（`access` 与 `borrow`）。后者就是「出生世界」的精确形式：
> 世界 = 能由闭包跟到的那组指令，而不是某个词法 block。

注意嵌套 block / scope 本身不产生任何提升压力：判据不看词法作用域，只看 use 表。所以
「内层 block 里没有 suspend ⇒ 不提升」这条结论今天已经对无逃逸的形状成立；能改进的只有
escape 面。

## 6. B 类：把 `br` 投递建成派生，而不是逃逸

`br` 的 operand 是源 `.block` 的结果 ref，后续 use 引用的是 `block` 指令本身，而 `UsersIndex` 里没有
`br → block_inst` 这条边（`brNamesValueContainer` 这个 helper 的注释正是为了绕这个缺口而写：
「the use walk does not report it」）。所以「地址经过 `br`」今天被记成逃逸，其实是一条
**carrier 派生**：

```
tracked .address --br--> block_inst 成为 .carrier
```

`classify` 对 `.aggregate_init` / `.select` / `wrap_optional` / `array_to_slice` 已经是这么做的
（`derive = .carrier`），多前驱的状态冲突由 `merge` 记 `address_escape`——那已经是一个
正确的 join，fail-closed 不变。缺的只有 `br`/`switch_dispatch`/`loop_switch_br`/`try_ptr`
这四类边的派生入口。

- 收益上限：`address_escape` 42 行 / 36 例（657 例语料）。
- 风险：错误方向是**悬垂栈地址**，比多付 4 字节严重一个数量级。因此这一步带值敏感锁定用例
  （`tests/alloc-call-return-address.zig` 是 `address_escape` 的正控），`alloc-placement-reach`
  gate 的精确计数随改随更。
- 这一步**不依赖 CFG**，可以独立于 §4 落地。

## 7. 不做：A 类的跨过程逃逸摘要

```zig
{
    var x: u32 = 0;
    queue.push(&x);   // 内层 block 内没有任何 suspend point
}
```

block 内确实没有挂起点，但读 `&x` 的那条指令不在任何 body tree 里。要让「世界无 suspend」
这条论证成立，必须知道 callee 是否把指针存下来——这是跨过程逃逸分析，callee 可能是
`anytype` 实例、虚表、函数指针、`extern`。`z-spec.md` §3.1 与 §6.7 第 8 条已把「地址发布给看不见的持有者」定为
语义边界，所以 A 类维持 fail-closed，不做摘要。

## 8. 实施计划

按「收益上限 ÷ 风险」排序，两步互相独立，各自可回退。拆成可按会话推进的节点。

**四个节点全部落地**（判据侧、五条路径统一、B 类 escape、spawn 展开审计），节点 4 之后
`src/z_lowering/` 里不再有“一条指令之前有几个挂起点”这个概念。收益的分布与预期不同，值得记一笔：
节点 2 拿到全部帧字节收益（−127 B；`alloc-placement` 只动一个局部，其余来自 spill 与投递面），
节点 3 只值 4 B，节点 4 是 0 B 但删掉了一整张表——三个节点里有两个的预估在实现时被证伪，这也是“先量再改”在这个仓库里必须成立的原因。

### 节点 1：拓扑图（已落地）

1. 新增 `SuspensionGraph`：从 `EmissionOrder.order` + `BodyTree` + `plan.{body_label_of, join_label_of, continuation_label_of}`
   派生 §3.3 的边集。**不碰 emitter**、不新增发射模式、不改 `seg_of`。
2. 一张全局 `can_reach_suspend` 行集，加 `classifyCrossing` 读的 `cut_rows`（从 continuation 播种，剪掉绕回
   定义的路径；没有 continuation 能到达该定义时与读锚点共用一张全局无剪枝表）；`resumes_can_reach` 这张
   无读者的表已退役。
3. 只加一处可观测面：一条 `segment-decisions:` 日志，逐 def/use 对报 `crosses` 或 `same-segment`，
   用于跟旧判据逐句对账。**不改任何放置** —— 这一步本身就是可判定、可回退的。
4. 同构自检（§3.4 末）：发射完成后把派生边集与实际发射的 label/branch 序列比对，`alwaysAssert` 级别，
   失败走 `abortCompilation`。——**已完成**，入口是 `EmittedBody.assertGraphEdges`（`Session.verify`
   在 `EmittedBody.check` 之后调用）。它按 run 比较：emitter 的 origin mark 把每个位置归属到一条 AIR
   指令（`OriginMarks.zig`），块后继从发射出来的指令读，派生边先穿过 emitter 不发射的节点压缩。豁免与
   两方向判据见 §3.5 末。静态的 `suspension-graph-arms` 仍只回答“tag 有没有臂”，两者粒度不同（指令节点
   vs `z_label` 基本块），互补而非替代。

**落地状态：完成。** 拓扑直接从 `EmissionOrder` 记录的成员链派生（`first_of` / `next_in_body` /
`body_of_node`），**不读 `LabelTables` 的任何标签**——比设计稿更省，图与 frame layout 完全解耦。上表 §3.4 的
四条修正是实现期量出来的。

**节点 1 验收测量值**（指纹 `b913b356…`，Debug）：`run-tests` **661/661**、`run-reject` **98/98**、
`run-unit` **76/76**、`gates` **40/40**、ReleaseSafe **661/661**、ReleaseFast **660/661**
（唯一 `resume-after-done-panics` 是 safety-only 用例，与基线一致）；`tests-probe/alloc-loop-exit-not-carried.zig`
通过。

**语料级对照测量值**（同一构建，`ZIG_CO_ZFLAGS="--debug-log z_lowering"` 全量）：`segment-decisions`
**18 行 / 13 例**，且**全部是同一方向**——`segment_verdict=frame graph_verdict=off-frame`：

| 面 | 逐决策分歧 | 内容 |
|---|---|---|
| 值级 spill | 17 个定义 | 段号把相邻/兄弟分支的读当成跨挂起 |
| local 进帧 | 1 个（`loop-carried-local` 的 `inner`） | 读在内层循环、挂起在外层循环体：`loop_carried` 因"同一 natural loop 里有挂起点在后"而误提升 |
| **反向** | **0** | 全语料没有一例"段号说同 segment、可达性说跨挂起"，即新判据不会凭空多要帧槽 |

这是节点 2 的安全前提：换判据不会丢掉任何旧判据认定的跨挂起。

**节点 2 的 before 基线**（同一指纹 `b913b356…`，Debug，661 例，`frame-bytes.py` 读
`run-tests-1108-164407`；放置尚未改动，所以这就是"换判据之前"的基线）：

| 量 | 测量值 |
|---|---|
| 帧分解 | 649 例有帧 / **1,142 帧**；组和 **12,511 B**，均帧 **14.2 B**，padding 3,679 B |
| 逐组 | `pc` 1,143 / `params` 3,589 / `locals` 3,332 / `spills` 1,425 / `child` 3,022 B |
| `locals` 放置 | total 1,024：frame 508（49.6%）、off-frame 516 |
| `live-across-suspend` | spill 30 行/16 例、block_param 6/6、z_inst 2/1 |
| promotion reasons | `different_segment` 247 行/161 例、`loop_carried` 111/70、`address_escape` 42/36 |

节点 2 收口时这三张表逐行对照：组和与 `locals` 的 frame 数只降不升，`spills` 的 frame 数只降不升。

### 节点 2：五条路径统一到新判据（完成）

5. `ValueRequests.classifyAllocs` / `SuspensionGraph.zInstResultStaysInSegment` / `SpillAnalysis.analyze` /
   `emitSpills` 都改为消费同一个判定；`useIsLoopCarried`、`suspendPointRunsAfterUse`、
   `isValueRedefinedBefore`、`commonLoopBody`、`CrossSuspendValue` 与四处 `seg_of` 比较子句已删除。
   **迁移纪律**（成立）：每个站点原有的“跳过未收录 user”过滤都保留，`classifyCrossing` 对未知指令
   返回 `.unknown` 并算作跨挂起——少了这层过滤就会凭空多要帧槽。
6. `PointerFlow.PromotionReason` 收敛为两条：`crosses_suspend` / `address_escape`。
   漏参考与读不懂的操作数在 `buildUsersIndex` 放置前就拒绝整个 body，不是提升理由；alloc/使用
   不在发射序里是内部不变量（abort）。
   `segment-decisions` 事件与影子字段随两条旧判据一起退役。
   外围工具（`check-live-across-suspend-reach.py`、`check-alloc-placement-reach.py`、`frame-bytes.py`、
   `log-schema`）已改；历史测量值不重写，新测量值见 §11。
7. 支配自检没有单独进 pass：见 §4.3 末——发射后的支配由 `EmittedBody.check` /
   `dominatorIntervals` fallback；`checkEmitOrder` 只做线性 use-before-def 检查。cleanup 体的重复
   走查在落地期间由现有检查暴露（§4.1 第 4 条）。

**验收测量值**（见 §11）：`run-tests` 661/661，`alloc-placement` 只有 1 个局部换到栈、没有反向；
`frame_bytes` 组和 12,511 → 12,384；`spills` 的 `frame` 232 → 217。新增锁定用例
`tests/alloc-loop-exit-not-carried.zig` 由 `check-alloc-placement-reach.py` 精确计数。

### 节点 3：B 类 escape 建模（层 2）—— 已落地，预估被证伪

8. ✓ `classify` 的 `.br` 改判派生：分支把操作数交给块，块的结果就是后续每个消费者点的名字，
   所以地址留在闭包里；派生目标是 `br.block_inst`，读这个结果的人照常分类。**收益 = 0 B**
   （语料里一次都不命中，见下），锁定用例自己那 4 B 是全部。
9. ✓ 其余三个（`switch_dispatch` / `loop_switch_br` / `try_ptr`+`try_ptr_cold`）**保持闭合**，
   并写明理由，不进 `classify` 的派生表：
   - 两个 switch 指令的操作数是 switch 值，Zig 要求它是整数／枚举／错误集／bool ⇒ 地址与载体
     都进不去，那两条臂按构造不可达；
   - 两个 try 指令在 `LoweredTry.lower` 之后就不是 body 成员了（body 里躺的是 flag／payload 替身），
     `buildUsersIndex` 只收录 `pos_of` 命中的指令 ⇒ 它们永远不会以“user”的身份出现；地址流经
     替身，照常被判。若哪天出现新的发射形状落到这两条臂上，闭合是唯一安全答案。
10. ✓ gate 与锁定用例：`check-alloc-placement-reach.py` 加 `alloc-br-block-result`，精确计数
    `total=4 stack=1 frame=3`，并额外断言该例**不得**出现 `address_escape`（源 `.block` 的结果值不再算
    发布）。锁定用例 `tests/alloc-br-block-result.zig` 三个 zfn：读在挂起之后 ⇒ 进帧（值断言 17）、
    读全在挂起之前 ⇒ 留栈（值断言 23）、读写在挂起之前而回边把它带到挂起之后 ⇒ 进帧且报
    `live-across-suspend: func=... kind=alloc`（值断言 2）。

**预估被证伪的过程**（这条记在这里，因为它是“只降不升”纪律的一个实例）：计划里写的是
“B 类缺口 42 行／36 例”，那是 `address_escape` 的**全部**测量值，不是那四个 tag 的。加一行
`address-escape: inst=… tag=… state=…` 临时日志跑全量语料后，逃逸分类的实际构成是
普通调用（`call`）压倒多数，其次 `z_call`、`ret_safe`、`store` 到未知目标、`assembly`，以及
`@intFromPtr` 之后的整数运算（`rem`／`bit_and` —— 它们走 `bitcast` 的 `.address` 派生，转成整数
后算术就落进 `else` 的闭合臂）。这五类全是 A 类（§7），不做。四个 B 标记里只有 `br` 可命中，
而且语料里 0 次。日志已删除，没有留下第二个判据。

### 节点 4：spawn 展开审计改读跨挂起（已落地）

10. ✓ `FrameSignature.assertMatches` 的最后一个块（off-frame 值不得被更晚段读）改问
    `crossesSuspend`：不是“两者的段号相同吗”，而是“该值是否跨挂起”。图的查询就是放置 pass
    问的那一句，区别只在锚点：这里锚在**值自己的指令**上，栈 alloc 用其建立锚点。审计只会更严，
    不会漏。两边的 `pos_of` 缺失判断原样保留（未收录的指令不是“读”）。
11. ✓ 签名没有扩成“完整放置集”。做不了的原因不是成本：`storage` 是**携带**进来的，展开后不
    重建，所以“展开前后比放置集”只有一个边；要造出第二条边就得在审计里重跑一遍放置 pass，
    而那一遍对 `alloc` 给不出有意义的答案——展开**按设计**把 drive 实参变成指向新 task 内存的
    store，地址流表读它必然是 `escape`（§7 的 A 类）。层 1 的那个问题（跨挂起没有）才是这里
    能问的，也就是第 10 条做的。

**当前证明范围**：`FrameSignature` 的 operand 扫描读两个来源——捕获之后追加的指令（受
`TaskSpawn.isExpansionInst` 白名单约束）和 `TaskSpawn.expand` 报告的、原位改写 tag/payload 的
Sema 期索引。后一类不是追加物，但改写后的新操作数同样落在旧位置上，所以必须问同一句跨挂起
问题；`isExpansionInst` 的白名单只约束第一类。下面的 15 个 body／0 个 off-frame 读是当时的
测量值，不随这次范围扩展改写。

**这一块在语料里是空的，测量记录在此**（因为“guard 还在”和“guard 在起作用”不是一回事）：加一行
临时日志数出 663 例里 `assertMatches` 共审计 **15 个**发生过展开的 body，其中被展开新增的
指令读到的 off-frame 值 **0 个**；三个专门形状（`@spawn` 实参为源 `.block` 的结果值 / 为 `zcall` 结果 / 分配器
为 `zcall` 结果）也都是 0。原因是展开新增的指令只读两类东西：常量（`pc=0`、`cancel=false`、尺寸、
entry 函数指针）和"展开自己刚造出来的"指针；而实参在 Sema 侧已被装进实参 tuple、展开读的是
`struct_field_val(tuple, i)` 这个**展开前**的寄存器值，分配器更是被 Sema 自己的分配调用（也是
展开前）消费掉的。所以四张 off-frame 表里的值（`alloc`／call result／`spawn` tuple 分配／resume 值）
永远不会直接出现在展开新增指令的操作数里。

结论：按会话裁定**保留**这一块（它是非 spill 放置面唯一的 guard，展开的发射形状一旦变化就会落到
它上面，`TaskSpawn.isExpansionInst` 的 tag 白名单同时失守时它就是最后一道），但它今天是一个**不可达
的后备**，任何“改判据会让语料变红/变绿”的期待都是错的 —— 这条改动在 663 例上逐字节中性
（12,426 B / 1,146 帧 / `locals` frame 508 / `spills` 1,329，与节点 3 完全相同：这一块不发指令）。

12. ✓ **段号表退役**。`EmissionOrder.seg_of` 的最后一个读者就是第 10 条改掉的那处比较；它的值从此
    没有读者，只剩“这条指令被走查记录过吗”这个存在性问题。`pos_of` 与它同键集（两个表都在
    `record` 里同时写），于是整张表删掉，`pos_of` 兼任“已记录”的判据（`buildUsersIndex` 的那处
    跳过改成问 `pos_of`）。判据侧最后一点段号模型的残留也随之消失：代码里不再有“一条指令之前有
    几个挂起点”这个概念。随同一次清扫，源码注释里的“段号/segment”措辞也统一了：段号模型已退役，
    `segment` 现在指发射序 CFG 上的存活单位（见文首术语注）；
    `no_segment` 后来更名为 `not_laid_down`，最终删除：记录不全属于内部不变量（abort），
    不是提升理由。

**收口纪律**（每个节点做完就跑，不等全部完成）

- 改 `src/` 的节点：`run-tests` 全量 + `run-reject` + `run-unit` + `gates` 全绿；收口前 ReleaseSafe /
  ReleaseFast 复跑。中间节点可 keyword 抽样，但「全量只留给收口」不适用于**改变判据**的节点。
- 不引入 shadow / record-only 对照 gate：会话裁定「显然有收益，直接实现」。（节点 1 的那条
  `segment-decisions:` 日志不是 gate，是逐句对账手段，节点 2 完成后可删。）
- 不改 `tests/` 的既有值断言；不新增用户可见拒绝；不做 A 类跨过程摘要（§7）。

## 9. 已裁定的决策

会话（2026-11-09）已经拍板，实现时不再重开：

1. **词表**：按最新最干净的形态重构 —— `different_segment` + `loop_carried` 合并成
   `crosses_suspend`。外围 `.py` 工具与文档跟着代码改，不让代码设计迁就它们；
   历史测量值保留原样。
2. **spawn 展开审计**：改读支配 / `needsFrame`，不退役。
3. **栈籍 `alloc` 的发射位置**：若节点 2 的支配自检在「循环体里的栈籍 alloc」上报伪失败，
   授权把它挪进统一入口带；`zfn_blocks` / `zfn_insts` 测量值变化同步记录。

图的所有者已经落定：

4. **图的消费者与所有者**：`SuspensionGraph` 独立成模块，作为 `Plan.graph` 与
   `EmissionOrder` 同期构建、同生命周期持有；它不再只服务放置判据，load-sharing 与
   frame-signature 审计也查询它。上游 `Air.Liveness` 不能当这张图的基础（§3.3 末）。
   后续出现新消费者时沿用这一所有权，不再建平行控制流模型。

## 10. 三个核心组件与「能否退役」的结论

| # | 组件 | 结论 |
|---|---|---|
| 1 | CFG 可达性（层 1） | **取代**静态段号判据与 `loop_carried`；`EmissionOrder` 的 `pos_of` 与 body tree 保留 |
| 2 | `PointerFlow.Flow` 地址闭包（`PointerFlow.State` 状态机 + 派生边） | **保留**，基本不改：它服务层 2 的地址面，与活跃性叠加而非替代；改动只在 `noteCrossesSuspend` 的段子句换成层 1 的裁决 |
| 3 | `alloc` 的 escape 收窄 | **只收窄 B 类**（`br`/dispatch/try 的 CFG 边投递），A 类保持 fail-closed |

一个近似、五个所有者收敛成「一张 def-use 图 + 一条共存判据 + 一个捕获上界」。

## 11. 节点 2 的测量值（指纹 `0f32ceac…`，Debug；两列都含 661 例，新锁定用例单独列在末尾）

| 量 | 节点 1 之后（旧判据仍决定放置） | 节点 2 之后 |
|---|---|---|
| `run-tests` Debug / ReleaseSafe / ReleaseFast | 661 / 661 / 660 | 662 / 662 / 661 |
| `run-reject` / `run-unit` / `gates` | 98 / 76 / 40 | 98 / 76 / 40 |
| 帧分解 | 649 例 / 1,142 帧，组和 **12,511 B**，padding 3,679 | 649 例 / 1,142 帧，组和 **12,384 B**，padding 3,653 |
| 逐组 | `pc` 1,143 / `params` 3,589 / `locals` 3,332 / `spills` 1,425 / `child` 3,022 | `pc` 1,143 / `params` 3,589 / `locals` 3,305 / `spills` 1,325 / `child` 3,022 |
| `locals` 放置 | total 1,024，frame 508 | total 1,024，frame 502 |
| `alloc-placement` | total 494，stack 94，frame 400 | total 494，stack **95**，frame **399** |
| `spills-placement` | total 9,132，frame 232 | total **8,559**，frame **217** |
| 提升理由 | `different_segment` 247/161、`loop_carried` 111/70、`address_escape` 42/36 | `crosses_suspend` 357/205、`address_escape` 42/36 |

表里的 `spills` 列与 `spills-placement` 行是当日的测量值口径，数字保持不动：`spills` 组今天已并入
`locals` 组，`spills-placement` 事件今天叫 `register-value-placement`
（字段 `direct` / `frame` / `*_bytes`）。
读那时的逐组测量值时，`locals + spills` 才是今天的一列。

三点需要读对：

- `spills-placement: total` 变小不是判据变严，而是 §4.1 第 4 条的重复记录消失：分母从此是
  “发射的寄存器值定义数”，之前是被重复走查放大的数。`frame` 从 232 降到 217 是判据的真实收益。
- `alloc-placement` 只动了一个局部（`loop-carried-local` 的 `nested.inner`），且方向是**进帧→留栈**；
  全语料没有反向。这正是节点 1 影子对照给出的 18 条分歧里唯一属于层 1 局部的那一条。
- `locals` 的 frame 从 508 降到 502，另外 5 个来自投递面（块参数/调用结果/resume 值）：它们没有影子
  对照，只有值断言与 `check-placement-reach.py` 的精确计数兜着。

`live-across-suspend` 的当前分布（662 例）：`local` 188、`block_param` 4、`z_inst` 2、`spill` 1（今天
这一档写作 `register_value`）—— 四种
形态都还被命中，`check-live-across-suspend-reach.py` 逐个断言。**这个分布不能与节点 1 的 30/6/2 直接
相减**：事件的进入条件从“段号 `use_seg <= def_seg` 且回边子句命中”换成了“判定为 `.back_edge`”
（挂起点落在读之后），抛掉了一整类发射序上看得出、但旧判据也要走回边子句才能放行的 pair。
`spill` 那一行（`loop-switch-head-placement` 的 `anchor=13`）在节点 1 的影子对照里两侧都判 frame，
所以它的放置没有变——变的是它现在会打一行日志。

上表两列都含 661 例。新锁定用例 `tests/alloc-loop-exit-not-carried.zig` 加进来之后（**662 例**）是：
650 例有帧 / 1,144 帧、组和 **12,406 B**、均帧 14.0；`alloc-placement` total=500 stack=**97**
frame=**403**（新锁定用例自己的 6 个局部里 2 个留栈、4 个进帧）。

## 12. 节点 3 的测量值（指纹 `38e917d2…`，Debug，**663 例**）

同一语料前后对比用 stash 实验做（两次都是 663 例，只差 `.br` 那条派生），所以差值是逐例可查的：

| 量 | 源 `.block` 的结果值算逃逸 | 源 `.block` 的结果值算派生 |
|---|---|---|
| 帧组和 | 12,430 B | **12,426 B**（−4） |
| 逐例差异 | — | 只有 `alloc-br-block-result`：36 → 32 B |
| `locals` 放置 frame | 509 | **508** |

其余 662 例逐例 Δ0 —— 与逃逸普查一致：语料里 `br` 一次都没当过逃逸，「42 行／36 例」的预估
从一开始就指的是 `address_escape` 的全量，不是这四个 tag。

663 例的绝对值：651 例有帧 / 1,146 帧、组和 **12,426 B**、均帧 14.0、padding 3,671；逐组
`pc` 1,147 ／ `params` 3,591 ／ `locals` 3,337 ／ `spills` 1,329 ／ `child` 3,022；`locals` 放置
total 1,034 / frame 508；`spills-placement` total 8,617 / frame 218；提升理由
`crosses_suspend` 362/207 ＋ `address_escape` 42/36（与节点 2 同，**没有**因为这次改动变化：
那 42 个局部走的是调用／返回／未知目标存储／asm／整数运算）。语料 **663/663**（Debug ＋
ReleaseSafe）＋ ReleaseFast **662/663**（`resume-after-done-panics` safety-only）＋ reject
**98/98** ＋ 单测 **76/76** ＋ gate **40/40**。

## 13. lowering 维护契约（规则正文在 `docs/maintenance.md` §1）

本条落地时把“新增/修改 lowering 时要同步什么”收成了一份可执行清单，规则正文不在本档复制。
扩展时按变更面查那份清单：

- 新增 caller suspend point：`Plan.build` 的 `suspend_points` / `continuation_label_of` / `suspend_ordinal_of`，
  `EmissionOrder.recordBody` 的 `suspend_points`，`SuspensionGraph` 的 `resume_of` / `suspend_bit` /
  `suspend_nodes` / `classifyCrossing` / `crossesSuspend` / `liveAcrossSuspend`，emitter 的 continuation 与
  dispatch 表，以及回边形状的测试。
- 新增 body container / control-flow tag：`TagSets.body_container`、`InstView.childBodies`、`emitBody` 的下降臂，
  `EmissionOrder` 的成员链，`SuspensionGraph.build` 的边规则，以及锁步 gate 与终止符 gate。
- 新增 z 原语或隐藏操作数：`UsersIndex` 或专用扫描（`Air.ZSpawn.first_call` 的实参走
  users 索引，`EmissionOrder.SpawnFirstCalls` 只把首驱 `.call` 认成 borrow）、`Air.Call` / `Air.ZSpawn`
  布局锁步、AIR gate 与正反锁定用例。
- 新增 access / derive tag：`classify` 的显式分类、正反锁定用例；读不懂时保持 `escape`。
- 改 carrier / cell：保持 carrier 的安全方向；扩成字段位图时未知/动态/超宽必须饱和；cell 只跟
  直接 `alloc` 的一层内容，`memcpy` 与二级 cell 保持 `escape`。
- 改 integer roundtrip：先看当前构建下 `@ptrFromInt` 的 `bit_and`，不要断言 Debug/ReleaseFast 放置一致。
- 改 reason / log：只使用两条 reason，改事件或字段前先改 gate 与解析器。

旧清单的处置也写在那份契约的审计表里：`useIsLoopCarried`、`loop_carried`、
`suspendPointRunsAfterUse`、`isValueRedefinedBefore`、`seg_of`、写前屏障、“def 在 loop 里才剪”
都已退役；`record-only` / shadow 对照不作为常设 gate，`EmissionOrder` 与 emitter 同步下降这条仍然有效。
