# 形参 load 放置：CFG 判环与单入口 cycle 的边界

> 记录日期 2026-11-09；对象是 `src/z_lowering/` 的 `BodyPrologue.rewriteStorage`、
> `SuspensionGraph.hasCycleWithinDrive`/`driveRootsAtOrBefore`、`readerRepeatsWithinDrive`/`cycleContainer`/
> `cleanupOwner`/`firstBodyMember`，以及形参 load 的容器 preheader 与 cleanup entry。**已落地**；
> 本文是设计记录，只作参考、**不作判据**：机制进源码注释，现行规则见
> `docs/maintenance.md` 的形参 load 条目，
> 读数进 `docs/perf-baseline.md` §2.23（普通 reader）与 §2.24（cleanup entry）。
>
> 相关：`docs/discussions/2026-11-09-cfg-reachability-placement.md`（CFG 判据的总体设计）、
> `tests/zfn-param-*.zig`、`work/tools/gates/check-zfn-param-load.py`、
> `tests-probe/param-load-natural-loop.zig`。

## 1. 结论摘要

- 旧的 `readerInLoop`/`bodyIsInLoop` 用的是 `BodyTree` 的**词法**环信息，已删除；CFG 是发射
  拓扑的权威，项目自己的 CFG 讨论档已声明词法环信息“足够当交叉检查的对照，不足以当判据”。
- 放置要问的是“把 load 放在 reader 旁边，它在**同一次 drive** 内会不会执行多次”。正确的
  谓词是 **同 drive 环**（`hasCycleWithinDrive`），不是“节点在不在任意环上”。
- `@yield` 是硬边界：它的续点只在下次 drive 到达，查询时切掉它的出边。`zcall` 是**条件**
  挂起：callee `done` 时调用者在同一 drive 落到续点，查询时**保留**它的出边。把 `zcall`
  当边界切掉，会把序言的复用变成每次迭代一条。
- cleanup 是 CFG 的**独立入口域**：图里没有 cancel arm 到 cleanup body 的边。它每任务至多进入
  一次，所以 cleanup reader 不参与环查询：`cleanupOwner` 沿 body-tree 属主链拿出 cleanup body id，
  按该 id 分组后在首成员前挂一条共享 load；一个 body 读到几个参数就发几条（同一首成员前，按声明
  顺序），入口仍只进一次。不要给共享图加这条边，否则 `classifySuspendCrossing` 的
  “cleanup 读不在普通控制流射程内”会变。
- 单入口 cycle 可以由同一张图回答：计算 reader 的 **drive 入口根集合**（首驱入口 + 各续点），
  沿同一个“切 yield、留 zcall”的图做反向可达。单根 ⇒ 根支配 reader，load 可以放在根或根之后
  的 cycle preheader；多根 ⇒ 仍用序言。
- 单入口的落点可以在**最外层 cycle 容器**上、且容器位于该根之后时，通过现成的
  `loads_before` 落成 preheader load（`emitBody` 的成员钩子在 `.loop`/`.loop_switch_br`
  之前发射，容器的 body label 在它之后；dispatch 回边跳到 head label，不会重跑这条 load），
  不必为每条 continuation 新造 label 钩子。
- 单入口 placement 的收益只在“不进入该 cycle 的 drive”：序言每次 drive 一条，容器 preheader
  只在到达该容器的 drive 一条。用户裁定不做先导 census，直接实现；落地后的 `param-root-set`
  （今名 `param-load-placement`）计数见 `perf-baseline.md` §2.23。
- `BodyTree.loop_depth`/`enclosing_loop` 已随旧谓词删除，`body_kind == .loop_body` 仍保留。

## 2. 环信息：谁回答什么

| 来源 | 粒度 | 现在的消费者 | 能不能当放置判据 |
|---|---|---|---|
| `BodyTree.loop_depth`/`enclosing_loop` | 词法 body（`.loop` 祖先） | **已退役**（无生产者、无消费者） | 曾经只能当交叉检查的对照；现在不再存在 |
| `SuspensionGraph.hasCycleWithinDrive` | 发射 CFG 的指令节点 | 形参 load 的频率判定 | 是；`@yield` 切出边、`zcall` 保留 |
| `SuspensionGraph.driveRootsAtOrBefore` | 同一张图 + 反向边 | 容器 preheader 的位置判据 | 是；每个能到达容器的 drive 入口都在它之前即可，不要求只有一个根 |
| `SuspensionGraph.classifySuspendCrossing` 等 | 同一张图 | `crossesSuspend`／五个跨挂起站点 | 是；回答值是否需要帧 |
| `dominatorIntervals` | **发射后**的 block 图 | `DefinitionVisibility`/`checkEmitOrder` | 当前只在发射后使用，且按单入口 0 号 block 写；不是发射前的指令图 |

`SuspensionGraph` 已经具备的形态：

- 节点 = `EmissionOrder.order` 的下标（一条指令一个节点）；边是 emitter 真正会落下的分支：
  `loop` body 末尾/`repeat` → body 头，`switch_dispatch` → loop-switch head，
  `cond_br`/`switch_br`/`block`/`inline`/`try`/`br` 的 join；
- `z_yield`/`z_call` 是挂起点，有一条到 `continuation_label_of` 的“跨挂起边”；
- `resume_of`/`suspend_bit`/`suspend_nodes` 给出每个挂起点的续点与序号；
- `can_reach_suspend`（节点能到达哪些挂起点），以及 `classifySuspendCrossing` 的 per-definition scratch
  （`reach` / `cut_rows`；`cut_rows` 从续点播种，剪掉绕回定义的路径）；
- `is_yield`/`is_continuation`、反向 `pred` 边与 `query_seen`/`query_stack` scratch 支撑
  `hasCycleWithinDrive` 与 `driveRootsAtOrBefore`。

图在 `PlanSession.build` 的 `buildEmissionAnalysis` 之后、`SpillAnalysis.analyze` 与帧版式之前构建；`BodyPrologue`
已经持有 `graph`，放置决策不需要新增 pass 遍历或新的图。

关键术语要分开：

- **segment**（glossary 的定义）：值存活/放置的单位，发射序 CFG 上不穿挂起点的一段执行。
- **drive**：一次对 lowered 函数的调用，也就是放置频率的单位。

`z_yield` 同时结束 segment 和 drive；`z_call` 结束 segment（值判据要按挂起点处理），但**不一定结束
drive**（callee 同步完成时调用者继续）。所以本文的谓词叫“同 drive 环”，不是“同 segment 环”。

## 3. 放置问题：同一次 drive 内会不会重复

序言 load 是每 drive 一条。把 load 放到 reader 旁边后，它的执行次数就是 reader 的执行次数：

- reader 不在同 drive 环上 ⇒ 一次 drive 最多执行一次，per-reader load 与序言同为一次/驱动，
  但只在本次 drive 真的到达 reader 时才付；
- reader 在同 drive 环上 ⇒ 一次 drive 可能执行多次，per-reader load 会按迭代重复，必须取一个
  在环外、又支配 reader 的位置（序言，或单入口 cycle 的根/preheader）。

“全图环”是一个安全但更粗的近似：任何同 drive 环当然也是全图环；全图环可能包含 `@yield`
的跨 drive 边（这类环里 per-reader 本来安全），也可能包含 `zcall` 的条件边（保守地当作
同 drive 可走，per-reader 可能不安全）。全图环适合做迁移期的保守版本，但既然要动，最好
一次问对：**切 yield、留 zcall 的同 drive 环**。现行查询是 `hasCycleWithinDrive`：从 reader 节点出发，沿发射边能回到自己，且路径不经过
`.z_yield` 的出边；`.z_call` 的出边保留（见 §4.1）。

现有四个形状的落点：

| 形状 | 词法旧谓词（已删除） | 全图环 | 同 drive 环 | 放置 |
|---|---|---|---|---|
| `late_done`（读完在循环之后） | false | false | false | 每 reader 一条 |
| `both_mut`（挂起两侧各读一次） | false | false | false | 每 reader 一条 |
| `sparse_read`（循环内读，每四轮挂起） | true | true | true（非 yield 臂可回边） | 序言一条（根集合多根） |
| `loop_switch`（dispatch 在 yield 之前） | true | true | true | 容器 preheader |

## 4. 判环：只切 `@yield`

### 4.1 `zcall` 是条件挂起

`emitChildCall` 把 callee 的 `DriveStatus` 与 `yielded` 比较：

- callee `done` ⇒ 调用者落到 continuation，**同一次 drive** 继续；
- callee `yielded` ⇒ 调用者返回 `yielded`，下次 drive 才进 continuation。

所以 `zcall` 站点在一个 drive 内可以执行多次。反例：

```zig
zfn worker(k: u32) u32 {
    var acc: u32 = 0;
    var i: u32 = 0;
    while (i < 4) : (i += 1) {
        const v = zcall leaf(k); // k 在这里作为实参读
        acc +%= v;
    }
    return acc;
}
```

`leaf` 立即完成时，`zcall` 站点在首驱执行 4 次。序言 load 是 1 条；若切掉 `zcall` 边把 load
沉到站点，就变成 4 条，直接回退。

因此查询的边规则是：

- **跳过 `.z_yield` 的出边**：续点属于下一次 drive；
- **保留 `.z_call` 的出边**：callee 可能同步完成，保守当作同 drive 可走；
- 其他边照常（`repeat`/`switch_dispatch`/`cond_br`/`switch`/`br`/`try`）。

`@yield` 的硬边界是 emitter 的事实：`emitYield` 在 `z_yield` 处把 pc 写好后 `ret` 到
`yielded`，driver 再次调用才进 continuation。`zcall` 不是这个形状。

### 4.2 cleanup 是图的独立入口域

`SuspensionGraph.build` 不建“cancel arm → cleanup body”的边（`BodyTree` 把 cleanup 体作为
独立 body；图的注释和 CFG 讨论档都说明它是独立入口域）。`classifySuspendCrossing` 的第一半依赖这一点：
cleanup 读不在普通控制流的射程内，读到的是上一次 segment 留下的存储，所以必须进帧。

对放置的影响：

- cleanup body 每任务至多进入一次：cancel guard 进入后 cleanup 以 done 收尾，任务终态
  `.canceled`。cleanup 内部循环只重复这一次入口内的执行，回边只回到内层 head，不重新经过
  body 首成员。
- 因此 cleanup reader 不参与同 drive 环查询：`cleanupOwner` 沿 body-tree 属主链返回 cleanup
  body id，`rewriteStorage` 按 body id 分组，在首成员前挂一条共享 load
  （`loads_before[first_inst]`，`emitBody` 的成员钩子发射），重定向该 body 的全部 reader。
  owning zcall site 是否在环上、cleanup 内部是否有循环，都不改变这个落点。
- cleanup body 与首成员是分类不变量；属主链断/环是内部不变量（abort），不是序言回退。
  `readerRepeatsWithinDrive` 只服务非 cleanup reader。
- lowered-try 的 stand-in 没有 `body_of`，`readerBodyId` 反查 `plan.lowered_try_of` 找到 try 的
  body，再判 cleanup。
- `cycleContainer` 只在非 cleanup reader 上调用；cleanup reader 在分类时已离开这条路径，若仍到达则是内部不变量破（`abortCompilation`）。

放置诊断分两行：普通环形 reader 走 `param-load-placement`，cleanup body 走
`param-cleanup-load`（`body_id`/`param_inst`/`first_inst`/`reader_count`/`placement`）。

**序言 load 的 all-uses sweep 在全部放置之后才跑。** 它只为收住 users index 没报出来的引用；
放在放置中间时，cleanup 组与容器 preheader 的 reader 会被它先改到序言 load 上，随后各自的
重定向找不到引用、静默 no-op，load 变死而事件仍报 `cleanup-entry`/`preheader`。`redirectRead` 因此
要求“确实替换到一个引用”（`alwaysAssert`），门对每个 pin 的每条形参 load 都要求有使用者。
同参数同时有“多根环 reader（退回序言）”与 cleanup reader 的形状由
`tests/zfn-param-cleanup-multi-root.zig` 钉住。

**不要**给共享 `SuspensionGraph` 加 cancel 边。那会让 cleanup 读变成 reachable，可能把
`classifySuspendCrossing` 的 `forward`/`back_edge` 翻成 `none`，改变 spill 判据。要纯图就另建
placement-only 的 overlay。cleanup reader 的放置只需要 cleanup body id，不需要改图。

### 4.3 查询形态

最小实现是每个 reader 一次 DFS，带 generation stamp 的 visited 数组：

```text
hasCycleWithinDrive(node):
    if node 是 .z_yield: return false       // 它的出边全切
    stack = successors(node)
    visited = {}
    while stack:
        n = pop
        if n == node: return true
        if visited[n]: continue
        visited[n] = true
        if tagOf(order[n]) == .z_yield: continue   // 不展开 yield 的出边
        push successors(n)
    return false
```

图只有几百个节点（CFG 讨论档的实测），reader 数也不大；O(R·(N+E)) 足够。若以后其他放置站点
也复用这个谓词，再做一次 SCC（Tarjan/Kosaraju）存 `component`/`cyclic`，查询 O(1)。

实现要点：

- 在 `SuspensionGraph.build` 里顺手存一个 `is_yield: []bool`（或 bitset），比查询时反复
  `tagOf` 干净；
- visited scratch 用 `cycle_visit`/`cycle_gen` 新字段，**不要复用** `reach`/`cut_rows`
  （它们属于 `classifySuspendCrossing` 的 per-definition 状态）；
- 查询的是**原始 reader 节点**（`emission_order.pos_of`），不是 `loadRedirect` 插入的 load——
  那个 load 不在 `emission_order.order` 里，没有图节点；它的执行频率等于 reader 的频率；
- 不要用 `classifySuspendCrossing(reader, reader)` 当自环查询：`ensureScratch` 在 `cut_rows` 里故意剪掉
  绕回定义节点的路径（“定义自己重新执行送新值”），它答不了自环。

### 4.4 替换面（已落地）

- `readerInLoop` → `readerRepeatsWithinDrive`：只问 `hasCycleWithinDrive(reader)`；cleanup
  reader 在进入这个谓词之前已由 `cleanupOwner` 分类到 cleanup body；
- `bodyIsInLoop` 删除；`readerInLoop` 里 `tag == .loop_switch_br` 的特判删除（head 节点是否在
  环上由图判；`cycleContainer` 只在没有外层 cycle 时把 switch 自己当容器）；
- `readerBodyId` 保留，用于 cleanup 归属与容器查询，不再爬环；
- `BodyTree.loop_depth`/`enclosing_loop` 已删除；`body_kind == .loop_body` 仍被 emitter 的
  fallthrough 使用，保留。

### 4.5 坑与非目标

- 不要把 `zcall` 当硬边界切掉；同 drive 完成是正常路径。
- 不要给共享图加 cleanup cancel 边；用 owner 查表或 placement-only overlay。
- 不要用 `classifySuspendCrossing(reader, reader)` 判自环。
- 不要用上游 LoopInfo/`print<loops>` 当判据：pass 在每个 z tag 处切开控制流，上游 liveness
  把 z tag 当 `unreachable`，建模方向相反；`loop-census` 只是取证。
- 不要按普通 body 首合并 load：body 内的 reader 可能分处不同分支臂。cleanup body 是唯一
  例外：它每任务只进入一次，首成员支配该 body 的全部 reader（§4.2）。
- 图只有指令粒度：`loop_switch_br` 的 head 是**一个**节点，但 emitter 把 head 的初始
  store 放在 head label **之前**，dispatch 回边跳过它。一个“reader 是 loop switch 操作数”
  的形状，图的同 drive 环会说“在环上”，而 head 的 param 读实际上只发生一次（首次进入该
  switch 的 store）；这是保守方向的多留一条序言 load，不是错码。要更精确就得把 head 的
  pre-label store 建模成独立节点；不在本次范围。

## 5. 单入口 cycle：CFG 能回答到哪一步

### 5.1 目标

单入口增量的原始表述是“单入口循环（yield 之后才进入的循环）”。用 CFG 的语言，它可以推广成：

> reader 在**同 drive 环**上，但它的 drive 入口根集合只有**一个**根。

根可以是首驱入口（label 0 / entry body 首节点），也可以是某个挂起点的 continuation。
单根 ⇒ 根支配 reader 的每次执行；把 load 放在根、或根之后、环之外的一个 preheader，就得到
“每个到达该 cycle 的 drive 一条 load”，而不是“每个 drive 一条序言 load”。

本节的根集合是**主图**（首驱入口 + continuations）的 drive 入口；cleanup body 是独立入口域
（§4.2），cleanup reader 在首成员共享一条 load，不参与这里的根集合与容器 preheader。

### 5.2 根集合怎么算

- 根 = entry body 的首节点（首驱入口） ∪ 每个挂起点的 `resume_of`（续点）；
- reader 自身就是根时先记它（续点后的第一条 reader 可以是根）；
- 边用同一个“切 `@yield`、留 `z_call`”的图（同 drive 可达）；
- 对 reader 做反向 BFS，遇到根就记，但**不要一遇到根就停止遍历**：`zcall` 的续点还有边回到
  前面的入口，停在这里会把一个多根形状误判成单根；找到两个根即可提前退出；
- 反向 BFS 需要一张反向边表（或正向从每个根扫，根数小时也行；图只有几百个节点）；
- 或者正向数据流，给每个节点维护根 bitset（根数多时内存更大，反向 BFS 更省）。

**不能直接复用现有的挂起可达行集**：`can_reach_suspend` / `cut_rows` 回答的是“哪些挂起点能截断
一个 segment”，种子在挂起点或其续点上、沿所有边传播，会跨 drive 累计；而且它们没有首驱入口这一位。
拿它们当根集合会把“从 C1 出发、先经过 yield2 才到 reader”误算成 C1 的贡献，也会漏掉首驱入口。
这条问句由 `SuspensionGraph.driveRootsAtOrBefore` 回答：反向边 ＋ 同一张切 yield、留 zcall 的图，
遇到第一个位置在节点之后的根就返回假。

### 5.3 单根 ⇒ 根支配，落点可以在 cycle 容器

> 已被更弱的判据取代：现行规则只要求**每个能到达容器的 drive 入口都站在它之前**
> （`driveRootsAtOrBefore`），单根是它的特例而不是前提。§5.3–§5.4 保留当时的推导，读
> “多根退回序言”一类结论时以 `docs/maintenance.md` 的形参 load 条目为准。

如果 reader 的根集合只有一个元素 R，那么从任何到达 reader 的 drive 出发，路径都从 R 开始；
R 支配 reader。于是：

- **放在 R 本身**总是合法（首驱入口的 body 首节点；它的 load 实际在 dispatch 之后发射，
  仍然只在该 drive 执行；continuation 则在 label 之后）；
- **放在 R 之后的 cycle preheader** 更紧：对 `.loop`，容器 `.loop` 指令在 body label 之前；
  对 `loop_switch_br`，`emitSwitch` 先写 head 的初始 store，再开 head label，dispatch 回边
  跳到 head label；因此把 load 挂在**容器指令**上，用现成的 `loads_before[container]`，
  emitter 会在容器之前发射它；`.loop` 的 body label 和 `loop_switch_br` 的 head label 都在
  它之后。它就是 preheader，dispatch 不会重跑。
- 这条路径不需要新的 continuation label 钩子，也不需要 `dominatorIntervals`；容器的成员钩子
  已经存在，load 的 `field_ptr` 由序言提供，容器 body 的 reader 由它支配。

这里的前提是**容器在 R 之后**。若容器在 R 之前（例如 R 是循环内部的续点），容器 load 不在
从 R 到 reader 的路径上；这种形状如果仍是单根同 drive 环，要退回 R 本身的标签钩子或序言。
`R` 恰为容器节点本身时仍允许（判据是严格不等式 `container_node < root_node`）：续点 label 由
挂起点自己的发射器写在下一个成员的 `loads_before` **之前**（`Emitter.emitLoadsFor` 的文档记的
是同一句），所以从该 label 进入的 drive 仍会执行挂在容器上的 load。这条顺序是发射器的不变量
而不是本文件的判据——把它挪到 label 之前，等号就会和“根在容器内”一样不安全。
单根同 drive 环通常意味着容器在 R 之后：容器之前的挂起点会把它的续点变成第二个根；census
要按实际根集合验证这个推断，不要把“容器”当成无条件的落点。

如果 reader 在嵌套 cycle 里，取**最外层**、支配全部 reader 的那个容器；内层容器的 load 会在
外层每次迭代重跑。若读者分处不同的 cycle、没有共同的最外层容器，按根分组分别处理；若任一组
多根，退回序言。同一个 param 的非环 reader 仍走 per-reader；根 load 只负责环 reader。若根 load
也支配某个非环 reader，可以复用它省一条静态 load，但 per-reader 只在 reader 执行时付，执行
次数不差，按体积读数取舍。

### 5.4 多根、以及“环内有挂起点”的边界

> 现行规则下“多根”本身不再是拒绝理由，见 §5.3 的提示；本节剩下的判据是**根的位置**，
> 以及“锚点到 reader 之间有没有挂起点”。

多根时，本节的简单判据直接退回序言：R1 的 load 不支配从 R2 进入的路径，R2 同理；AIR
没有 phi，不能把两个定义在 loop header 合并。**多根不绝对意味着没有更紧的共同支配点**
（两条 continuation 可能在一个 join 汇合后再进入 cycle），但找它需要在“虚拟入口（所有根）
+ 指令图”上建 dominator tree；现有 `dominatorIntervals` 是发射后 block 图、单入口 0 号
block 的形状，不能直接复用。本节不声称这一点，直接保留序言。

“环内有挂起点”正是多根的常见来源：循环里有一个 `@yield`，续点在循环内部，它是一条新的
drive 入口；在 reader 仍处于同 drive 环的前提下，进入该循环的那个入口（首驱，或外层
continuation）也能沿非 yield 路径到达 reader（条件 yield 的非 yield 臂，或循环头到 reader
的路径），于是根集合有多个。即使循环容器在入口之前，容器 load 也不支配 resume 路径。此时
序言。

反过来，如果循环里的 `@yield` 在 reader **之后**、且续点回不到 reader（例如续点直接 break/
return，或条件的非 yield 臂不回到 reader），根集合可能仍是单根；容器 load 合法。census 要
按 reader 的实际根集合数，而不是按“循环里有没有 yield”猜；落地后的计数见 `perf-baseline.md` §2.23。

`zcall` 的续点按当前规则保留边：如果首驱/外层入口能沿它到达 reader，根集合就会算多根，
保持序言；只有它前面的路径已经被切掉（例如前一个 `@yield`）时，它才可能是单根。即使 callee
实际会 yield，这个保守方向也不会造成回退。想做“确定会 yield 的 zcall”需要 callee 摘要，
属于跨过程分析，不在本次。

### 5.5 收益、成本与测量

收益：

- 序言 load 每 drive 一条；容器 preheader load 只在**到达该容器**的 drive 一条；
- 首驱入口的 cycle（循环在首个 drive 跑完，之后多次 yield/resume）：省掉后续每次 resume 的
  序言 load；`param-load-natural-loop.zig` 是这种形状，但只有一个 resume，省掉每个形参在
  resume 上的那一条（该探针两个形参）；
- continuation 入口的 cycle（`@yield(); while (...) { use k; }`）：省掉首个 drive 的那条；
- 如果每个 drive 都进入该 cycle，两者都是一条/drive，没有收益，也没有回退。

成本：

- 一个新的根集合查询（反向 BFS 或根 bitset），只对“同 drive 环”的 reader 跑；
- 放置侧复用 `loads_before[container]`，不需要新的 emitter label 钩子（前提是容器在 R 之后）；
  需要把该 param 的 cycle readers 重定向到这条共享 load，`loadRedirect`/`redirectRead`/
  `relinkArg` 的现有路径可以承担；
- 多条 cycle、多个根时，按组放置；如果任一组多根，序言一条就够，其他组的 per-reader/root
  load 可以让位给序言（序言支配全部）。

测量：

- Debug-only census：对每个“同 drive 环”的 reader/container 记录
  `param-root-set: container=<id> reader=<id> roots=<single|multiple|none> entry=<bool> placement=<preheader|prologue> reason=<...>`；
  记录当日的语料（673 例）读数 **35** 个环 reader：**17** preheader（3 个首驱根、14 个续点根）＋
  **18** 退回序言，**10** 例命中；该行是当时的事件名与字段，今名 `param-load-placement`，只报
  `container`／`reader`／`placement`／`reason`，现行读法见 `docs/failure-handling.md` 的日志表。
- `tests-probe/param-load-natural-loop.zig` 是首驱入口测量夹具；`tests/zfn-param-natural-loop.zig`
  是“首驱跑完循环、之后两次 resume”的正式钉子；`tests/zfn-param-yield-before-loop.zig` 是续点
  入口的正式钉子（yield 之后的循环，续点根站在容器之前，门断言 `param-load-placement` 的
  `placement=preheader reason=admissible`）；
- `bench-late-param` 是“循环每轮挂起、reader 在循环之后”的形状，不是本项；
- 读数进 `docs/perf-baseline.md`，并与 `bench-resume` 的噪声对比。

### 5.6 落地顺序与测量

单入口 placement 的分析和放置逻辑比谓词替换大，收益上限是“不进入 cycle 的 drive 的序言
load”。用户裁定 2026-11-09：不做先导 census，谓词替换与容器 preheader 直接实现；不命中时
退回序言，所以没有语料证据也不会错码，census 改为落地后的 `param-root-set`（今名
`param-load-placement`）Debug 计数，
0 命中不阻塞落地。先做谓词替换，因为它把手工 body-kind 爬环换成图判，并且不影响四个现有
形状。

## 6. 推进顺序（全部落地）

1. **交叉检查**：未保留临时 shadow 日志；由四个旧形状 ＋ 十一个新钉子（dispatch-after-yield、
   自然环 preheader、yield-before-loop 的 continuation-root preheader、yield-tail、break、loop 内
   zcall、cleanup 五例）承担，门 `zfn-param-load` 直接读 pre-opt IR。`param-load-placement` 记录普通
   环形 reader 的分布，`param-cleanup-load` 记录 cleanup body 的共享 load。
2. **谓词替换**：`hasCycleWithinDrive` + `cleanupOwner` 已替换 `bodyIsInLoop`；旧 `loop_switch`
   特判已删除；`@yield` 切边、`zcall` 保边的单测已加。
3. **容器 preheader**：位置判据 `driveRootsAtOrBefore` + 最外层 cycle 容器已放置
   `loads_before[container]`；根在容器之后、锚点到 reader 之间跨挂起点退回序言，cleanup reader
   由 §4.2 单独放置。
   Debug 全量 census：35 个环 reader 决策 = 17 preheader（3 个首驱根、14 个续点根）＋ 18 多根
   序言，10 例命中；该读数是 cleanup reader 分离之前的水线，读数见 `perf-baseline.md` §2.23。
4. **词法字段退役**：`BodyTree.loop_depth`/`enclosing_loop` 已删除；`body_kind == .loop_body`
   保留。

## 7. 指针与验算

- 源码：`SuspensionGraph`/`SuspensionGraph.build`（图的节点、边、挂起集，以及
  `hasCycleWithinDrive`/`driveRootsAtOrBefore`）、`BodyPrologue.rewriteStorage`（放置入口）、
  `readerRepeatsWithinDrive`/`cycleContainer`/`cleanupOwner`/`firstBodyMember`、`emitChildCall`
  （`zcall` 的条件续点）、`emitYield`（`@yield` 的硬边界）、`emitSwitch`（loop-switch head
  label 在初始 store 之后）、`emitBody` 的 `loads_before` 成员钩子（preheader 与 cleanup
  entry load 的落点）。
- 测试与门：`tests/zfn-param-{late-done,sparse-read,loop-switch,both-mut}.zig` 与十一个新钉子
  （含 `yield-before-loop` 的 continuation-root preheader、cleanup 五例）；
  `work/tools/gates/check-zfn-param-load.py`（pre-opt IR ＋ callee params 组无 store，pin 数随语料
  增加，见 `docs/perf-baseline.md`）；`SuspensionGraph` 的环/drive 根单测。
- 现行规则：`docs/maintenance.md` 的形参 load 条目；本项替换的是放置机制，不改变其语义边界。
- 相关设计记录：`docs/discussions/2026-11-09-cfg-reachability-placement.md`（CFG 取代段号、
  cleanup 独立入口域、`z_yield`/`z_call` 都是挂起点但控制流不合并）。

### 验算表

| 形状 | 词法旧谓词（已删除） | 全图环 | 同 drive 环 | 落地后放置 |
|---|---|---|---|---|
| `late_done` | false | false | false | 每 reader 一条 |
| `both_mut` | false | false | false | 每 reader 一条 |
| `sparse_read` | true | true | true | 序言（容器到 reader 之间跨挂起点） |
| `loop_switch` dispatch 在 yield 前 | true | true | true | 容器 preheader |
| `loop_switch` dispatch 在 yield 后 | true | true | false | 每 reader 一条 |
| `while (...) { use k; }` 然后 yield | true | true | true | 容器 preheader（单根） |
| `@yield(); while (...) { use k; }` | true | true | true | 容器 preheader（续点单根） |
| `while (...) { use k; @yield(); }` | true | true | false | 每 reader 一条 |
| `while (...) { @yield(); use k; }` | true | true | false | 每 reader 一条 |
| `while (...) { use k; if (c) @yield(); }` | true | true | true | 序言（续点在环内，容器到 reader 跨挂起点） |
| `while (...) { zcall leaf(); use k; }` | true | true | true（zcall 边保留） | 序言（防回退钉，续点在环内） |
| `while (i < n) { use k; break; }` | true | false | false | 每 reader 一条 |
| cleanup（owner 在环上，cleanup 无内部环） | true | cleanup 节点 false，owner true | owner true | cleanup entry 一条 |
| cleanup（owner 不在环上，cleanup 无内部环） | false | false | false | cleanup entry 一条 |
| cleanup（cleanup 内部循环） | true | cleanup 节点 true | cleanup 节点 true | cleanup entry 一条 |

根落在容器之后、或锚点到 reader 之间跨挂起点时退回序言；两问都成立的形状走容器 preheader（根数不限）。cleanup 域不参与
这两条：它由 §4.2 的 cleanup entry 放置，且它是**按参数**计数的——cleanup body 读到几个参数就
几条 load，与 body 内循环无关。
