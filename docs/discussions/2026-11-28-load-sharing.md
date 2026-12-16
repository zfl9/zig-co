# load 共享引擎（`SlotLoads`）：写模型、锚点与证明

> 记录日期 2026-11-28；按当前树维护。2026-12-13 起 cleanup body 是普通 child body，本文中
> `CleanupProof`／`partitionReaders`／`cleanup_entry` 的段落描述的是旧形，现行机制见
> `2026-12-13-cleanup-child-body.md`；其余 load 共享规则仍按本文。
>
> 本文说明 load 共享的写模型、分组规则、锚点判据与正确性
> 证明，是设计记录，**不作判据**。现行规则在 `docs/maintenance.md` §1.2.8／§1.2.9、
> `src/z_lowering/SlotLoads.zig` 与 `BodyPrologue.zig` 的注释；行为由 `tests/` 与
> `work/gates/check-*-load.py` 钉住；读数在 `docs/perf-baseline.md`；不做的方向与重开判据在
> `docs/closed-issues.md`。
>
> 相关：`docs/discussions/2026-11-09-cfg-suspend-crossing.md`（段与挂起分类）、
> `2026-11-28-frame-noalias.md`（后端为什么不能代劳）、`docs/failure-handling.md`（load 事件）、
> `work/README.md`（门表）。

## 1. 目标与结论

目标：同一个槽的多个 reader 尽量共用一条 load；**动态执行次数优先，live range 次之**。
`preheader` 是允许在零迭代/条件路径上多执行一次的例外（§4.2），`entry` 是参数在更晚锚点被拒时的
fallback（§4.6），不是无条件最优。

结论：

- **核心共享**。分组、preheader、三个 merge、cleanup 组、安装与读分类都由
  `SlotLoads.zig` 的同一份实现回答；来源只提供 `SlotReadSpec`（写点、可用性、清理证明、reader 集）。
- **不是所有来源一个模型**。params 走 `insertSlotLoads`（带 entry fallback）；spilled defs、
  resume value、call result 走 `groupReaders`；value container 是同一引擎的 `.deliveries` 扩展；
  `alloc` 单 store 是独立的 store-load 转发，不是 load 共享。
- **正确性不靠“单写点 + 多 readers”的口号**，而靠锚点可用性：锚点必须在每个到达 reader 的
  drive 上执行过、与 reader 同段、处在该值写入/投递之后；cleanup 另有入口证明（§5）。
- **证明不出来就 per-reader**。回退是恒等变换，不是次优的占位；结构环上的组才尝试 preheader，
  是否真的能在同一 drive 重复及其续点安全由 drive-root 与同段证明约束；合成锚点只在确实减少
  动态 load 时成立。
- **后端不能代劳**。zfn ABI 的前三个隐藏指针（task／frame／result）指向同一块分配，第四参
  `params` 指向 caller 首驱栈上的 `StackParams` tuple（不属于该分配，不声明任务区间属性；有 tuple
  时只重述 tuple 自身的 `align` 与 `dereferenceable_or_null`）；
  前三个刻意不声明 `noalias`，相邻 use 之间又常隔 `zcall`、cancel 门、`zspawn` 这类调用与
  store；LLVM 既不能证明同址也不能跨调用保活，所以共享必须由 pass 在发射前完成
  （`2026-11-28-frame-noalias.md`）。

## 2. 三个单位与不变量

| 单位 | 判据 | 回答 |
|---|---|---|
| segment | `SuspensionGraph.anchorReachesInSegment`（`classifyReadToRead`） | 锚点到 reader 之间有没有挂起点：决定这条 load 在恢复驱动的路径上是否已经执行 |
| drive | `SuspensionGraph.inCycle`／`driveRootsAtOrBefore` 与 `EmissionOrder.cycleContainer` | 节点是否在结构 CFG 环上；每个能到达容器的 drive 入口是否都在它之前 |
| 写点/可用性 | `anchorDominatesReader`、`writeReaches`、`valueContainerReaches`、`cleanupEntryAdmissible` | 锚点处槽里是否已经是该 reader 要读的值 |

**唯一不变量**：

> 一条共享 load 的锚点 A 服务读者 R，当且仅当：A 在每个能到达 R 的 drive 上都执行过，A 到 R
> 之间没有挂起点，A 处槽里已经是 R 要读的值；并且 A 的执行次数不高于把这一组拆成 per-reader
> load 时的次数（`preheader`／`entry` 的例外见 §4）。

三点展开：

- **segment 是单向的**。`isSameSegment` 是对称的“两条读能不能同段”，第二个方向对“load 压在
  锚点上”没有意义；选锚点时问的是 `anchorReachesInSegment(anchor, reader)`。
- **续点是 drive 的重新进入点**。`@yield` 必然结束 drive，`zcall` 可能同步返回也可能在续点
  重启 drive；一条 load 若挂在续点之前的锚点上，从续点进入的 drive 没有执行它，reader 就会读到
  一条没铺下的指令。`x = g; @yield(); use(x)` 是错码形状，不是保守选择。因此“同 body”不够，
  锚点到每个成员都必须无挂起点，drive root 也都必须站在锚点之前。
- **preheader 的根判据是 drive 入口判据**。`driveRootsAtOrBefore(entry_root, container)` 要求
  每个能到达容器的 drive 入口都站在它之前；多个根只要都符合即可，根数不限。头 reader
  （`user == container`）豁免：它的读是 head label 之前的初始 store，dispatch 跳到 head label 不
  重跑该 store，臂内续点也不重执行 head。

## 3. 写模型：引擎对来源唯一的要求

### 3.1 接口

`SlotLoads.insertSlotLoads`／`groupReaders` 只读 `SlotReadSpec` 与 reader 集，从不按来源分支：

```zig
SlotReadSpec{
    def, ty, ptr,
    write: SlotWrite,
    availability: SlotAvailability,
    unshared: LoadAnchorKind,
}
```

- `SlotWrite` 有三种，对应三种“值在哪里被写”：
  - `.before_body`：caller 在首驱前写，body 不写（参数）；
  - `.at(inst)`：单一写点（def 的 store、resume save、call 的 `z_inst`）；
  - `.deliveries{container, writes}`：value container 的多静态投递点，证明是“容器执行过”，
    不是“某一条投递支配”。
- `SlotAvailability`：
  - `at_entry`：每个 drive 的 entry 都已经持有本 drive 的值，entry load 可服务所有普通组；
  - `at_cleanup`：cleanup body 入口能读到什么，取 `CleanupProof`。
- `CleanupProof`：
  - `none`：cleanup reader 留在自己的 body 分组；
  - `unconditional`：参数，槽在首驱前写好且不会被 body 写；
  - `write_dominates_site`：单写点来源的写点支配 cleanup 克隆自的那个 `z_call` 站点；
  - `deliveries_outside_cleanup`：所有投递都在 cleanup body 之外；cleanup 内一旦有投递，
    入口 load 可能读到别的投递，证明拒绝。

引擎只接受能给出 `SlotWrite` 的来源：单一写点（params／def／save／call），或 value container
的“每路径单写、多个静态投递点”。用户 `alloc` 的地址可见、可逃逸，loop-switch operand 的槽每次
dispatch 重写，两者都没有这组证明，留在引擎外；这不是“忘了接”，是模型不成立。

### 3.2 来源分类

| 来源 | 写点 | 单写？ | 同段直接值 | entry | cleanup 证明 |
|---|---|---|---|---|---|
| user param | caller 首驱前 | 是 | 否（槽） | 是 | `unconditional` |
| register_value | def 处的 store | 是 | 是（def） | 否 | `write_dominates_site` |
| resume frame | continuation 的 save store | 每次 resume 一次 | 是（save 的 payload load） | 否 | 不适用（zfn 不能混用 `zcall` 与 `@yield`） |
| resume direct | driver 写 payload | 每次 dispatch 一次 | 否（payload 读） | 否（只对该 yield 的 drive 有效） | 不适用（同上） |
| call_result `.stack`／`.frame` | callee 在 `ret` 写 | 每次调用一次 | 否 | 否 | `write_dominates_site` |
| call_result `.direct`（loop-switch） | callee `ret` + 每次 `switch_dispatch` 重写 | **否** | 否 | 否 | 否 |
| value container | 投递 `br`／call-result 投递 | **每路径单写，多个静态投递点** | 一般否 | 否 | `deliveries_outside_cleanup` |
| alloc（单 store） | 用户 store | 是 | 否 | 否 | 否（直接 load 转发，不经引擎） |
| alloc（多 store） | 用户 store，任意多个 | **否** | 否 | 否 | 否（需 reaching-def／别名） |
| loop-switch operand | head store + dispatch store | **否** | 否 | 否 | 否 |

“同段直接值”是 `Air.Inst.Ref`：要么是 InternPool 的编译期常量，要么是 AIR 指令结果；它只是
操作数引用，没有 phi／重命名概念。有直接值的来源（如 register value 的 def）可以在同段直接
复用该值，不必再铺 load；没有的才走槽读回。

### 3.3 引擎外的 load

- `TaskDrive`／`TaskHead` 的 state／entry／alloc_align／cancel load 是可变外部字段，每 drive
  或每检查一次，不进这个引擎。
- delivery 目的地的 param 重读属于 param 源，只有 entry/prologue load 能可靠复用；body／preheader
  load 在 resume 驱动上可能没执行。
- yield save 的 payload load 属于 resume 源，可服务同段 reader（`PlanTables.yield_save_readers`）。
- 用户从 alloc、指针或 global 的 load 不是 pass 铺的，另算。

### 3.4 合法锚点

`def_reader`（per-reader 回退）、`continuation`（resume frame 的续点回退）、`body_first`
（组内最早 reader）、`cycle_container`（preheader）、`entry`、`cleanup_entry`，以及两个**合成**
锚点：

- `branch`：包住组员的条件体的 `cond_br`，沿 `EmissionOrder.parentBody` 的属主链穿过臂内的
  `block`／`loop`／case body 找到，到 cleanup body 截止；
- `delivery`：来源写点恢复到的指令，由 `SuspensionGraph.resumeOf(site)` 按名字给出。

两个合成锚点都不搜索：候选由 body tree 属主链／恢复表**指名**，是否覆盖一个组仍由
`anchorDominatesReader` + `anchorReachesInSegment` 回答，且只在“换掉至少两条 load、且某条路径
确实读到两个组的读者”时成立（`groupsReadTwice`）。没有路径读到两组的形状各留一条（§4.3）。

## 4. 分组与锚点规则

### 4.1 规则 A：body 分组（频率中性）

`groupByBody` 按发射序排序 reader，对每个 reader 选**最近的、能覆盖它的已有组**：

- `anchorDominatesReader(anchor, reader)`：同 body 按发射序；`block`／`inline` body 的锚点在
  块内没有先于它的、回到该容器的 branch 时覆盖父 body；祖先 body 的锚点天然在子 body 之前；
  两个 sibling 子 body 的锚点须在无分支的 block 链上；
- `anchorReachesInSegment(anchor, reader)`：锚点到 reader 之间没有挂起点。

覆盖不到才开新组，`unshared` 是这类组的锚点种类。同 body 的最早 reader 是基本情形；频率中性
的理由是同一 body 的成员按发射序执行、迭代次数相同（分支的两臂是子 body，不是本 body 的成员）。
`block`／`inline` 的载体与祖先 body 的锚点只是把同一个“成员序”证明扩到跨 body，不改变频率。

反向钉子：两个 reader 之间夹 `@yield`／`zcall` → 保持两条（§2 的续点守卫）；两个 `if` 臂各读
一次 → 保持两条（§4.3）。

### 4.2 规则 B：cycle 容器 preheader（会改变频率）

组的所有成员都在结构 CFG 环上（`inCycle`），共享同一个 `cycleContainer`，并且还要通过下面的
drive-root 与同段证明（跨挂起的环由这些证明拒绝；参数源随后走 entry fallback）：

- `driveRootsAtOrBefore(entry_root, container)`：每个能到达容器的 drive 入口都站在它之前；
- `preheaderAdmissible` 的第二问：容器到每个成员都无挂起点；
- 写点在容器之前：`.before_body` 直接通过；`.at` 必须在容器之前且支配容器；`.deliveries`
  由 `valueContainerReaches(container)` 回答；
- 容器是写点的**外层**：def/写点在容器 body 内时，preheader 在写点之前，必须拒绝。

锚点取最外层 `.loop`／`.loop_switch_br`，`loads_before[container]`。频率论证是位置性的：一条
load 每循环入口一次，而不是每 reader 每迭代一次。零迭代路径上它可能多执行一次（循环体没跑，
preheader 还是跑了），这是文档写明的例外；没有 profile 的 pass 不能预知，用循环入口换每迭代是
这里的取舍。

`refused` 的两种理由是 `root-not-before`（有 drive 入口站在容器之后）与 `anchor-crosses-suspend`
（容器到成员之间有挂起点）；`ineligible` 覆盖“不重复、两个容器、cleanup 成员、写点在容器内”等
没有 fallback 的形状。只有 params 在 `refused` 且 `at_entry` 时落 entry（§4.6）。

反向钉子：def 在容器 body 内、reader 也在同一 body → 锚点是组内最早 reader，不挂容器；挂到
容器上会在第二次迭代读到上一轮的值（`zfn-register-value-load-container-def`）。

### 4.3 规则 C：条件分支锚点

`mergeBranchGroups` 从组的锚点沿属主链上溯，每经过一个 `then_body`／`else_body` 就问一次它的
属主 `cond_br`；内层先试。候选必须早于每个被并组的锚点，`anchorCoversGroup` 对整组证明
`anchorDominatesReader` + `anchorReachesInSegment`，并且 `groupsReadTwice` 为真：某条路径确实
读到两个不同组的读者。

理由：两臂互斥、没有路径读到两组的形状，分支锚点把“每路径一条”换成“每路径一条”，动态次数不变，
live range 反而更长；所以不合并（`zfn-register-value-load-if-arms`／`zfn-call-result-load-if-arms`
的反例）。有“臂 + join”或“臂里的环 + 环后 reader”的路径时，一条分支 load 在同一路径上把两条
换成一条，才成立（`zfn-register-value-load-branch-merge`）。

### 4.4 规则 D：交付恢复点锚点

交付类来源（`.stack`／`.frame` call result、resume value）在挂起点的恢复处才持有本 drive 的值；
`resumeOf(site)` 给出恢复指令，`anchorCoversGroup` + `groupsReadTwice` 与规则 C 相同。`.direct`
call result 的 loop-switch 槽不走这两个 merge（§5.2）。它接住没有分支可用的形状：
`labeled-block-break` 的 block reader 与父体 reader（`delivery`），以及 `@yield` 后接 `switch`
的 case reader 与 join reader。单个组不用它（reader 锚点更近、preheader 更便宜），两臂互斥也
不用它。

### 4.5 cleanup 组：证明先于收益

cleanup reader 不能与域外 reader 共组：cancel arm 是独立 drive，普通 body 的锚点不覆盖它，
`partitionReaders` 先按 `cleanupOwner` 拆开。每个 body 单独回答：

1. 若已有 entry 组（params），cleanup reader 并入它——只有 entry load 能跨 cancel arm 复用；
   body／preheader load 都站在某个 drive root 之后，从 continuation 进入的 drive 可能没执行它。
2. 否则 `cleanupEntryAdmissible` 先证明“槽在 body 首成员处已持有本 drive 的值”。
3. 证明成立后按收益定落点：
   - body 内 `groupByBody` 只有一个组，且没有 reader 落在 cleanup 自己的环里 → 把 load 挂在
     该组锚点（`def_reader`／`body_first`）。cancel arm 只进入 body 一次，无环时该锚点至多执行
     一次，与 entry 同次数，live range 更短，还能跳过条件臂之外的路径；
   - 需要多个锚点（两个 `if` 臂、臂 + join）或 reader 在环里 → 首成员一条 `cleanup_entry`：
     前者一条 entry 比每路径两条少，后者一条 entry 比每轮一条少。
4. 证明不成立 → 在 cleanup 域内按 `groupByBody` 各锚点铺一条；这仍是“能证明的共享”，不是
   漏插入。

params 真正铺下 load 的 cleanup body 在 `param-load` 里报一行，`body_id` 是该 body、`anchor_kind`
是真实落点；复用 entry 的 body 没有这一行。普通行 `body_id=0`，用于区分。其余来源的 cleanup
load 计入该来源的 `loads`，没有单独的 body 行。

### 4.6 entry fallback（params）

`insertSlotLoads` 在某个重复组被 `preheaderFor` 拒绝且 `at_entry` 时，把这些组员并入一条 **entry**
load；一旦 entry 存在，它吸收**所有**普通组（包括已经取到 preheader 的）。理由：entry load 在
entry dispatch 之前、每个 drive 都执行，`at_entry` 的证明就是“读到它的 reader 都已经在槽里看到
本 drive 的值”；再铺一条只会把同一个值读两次。

entry 的 `reason` 是 `root-not-before` 或 `anchor-crosses-suspend`；`PlanTables.param_entry_load`
记录它，`Emitter` 在 store 目的地重读参数根时复用它。`auditUses` 必须在所有插入与重定向之后跑，
否则“users index 没报出来的引用”会被漏掉。

entry 是 fallback，不是默认最优：它可能在某个 drive 没人读参数时也执行。但在 preheader 被拒的
形状里，环体 load 是每迭代一条、会被 resume 驱动跳过；把 fallback 推迟到 merge 之后也没有安全
目标（§8）。所以这里的“每 drive 一次”是证明约束下的选择，不是全局最少。

## 5. 正确性证明

### 5.1 私有槽与单一写者

先证明“槽在一组 reader 之间只被一个写者、在一个可见的点上写过”：

- **地址不出现在 AIR 操作数里**。`spill.slot_of` 由 `SlotLayout` 写，`BodyPrologue` 只把槽号变成
  field pointer 用于 `appendStore`／`appendLoad`，`PlacementAudit` 只读计数。`redirectRead` 改写
  的是 reader 对 **def** 的引用，不是把槽指针交给用户。所以“用户经另一个指针写这个槽”不是分析
  出来不发生，是结构上没有命名它的路径。
- **register value 的槽有一个写点**。`StoreByDef.set` 用 `alwaysAssert` 拒绝同一 def 的第二个
  store；`emitSpills` 是唯一写者，每个 def 访问一次。槽里放的是该 def 那次求值的快照，不是被
  跟踪的存储。resume save、call result 的槽也各只有一个静态写点（§3.2 的表），不是同一段存储的
  多次改写。
- **两个 def 的槽不重叠**。`FrameLayout.appendLocalSlot` 给每个 def 独立偏移，帧内槽位复用当前
  不做（判词在 `closed-issues.md` 的“帧内槽位复用”）；若将来启用复用，本节第一条论证失效，
  必须重新审视。
- **params**：caller 在首驱前写，Sema 不允许 body 写参数；`before_body` 的 `writeReaches` 直接
  为真，“槽里是本次的值”由调用约定给出。
- **value container**：不是单写，是“每条离开 body 的路径都投递一次”。Sema 拒绝 fall-through
  （`incompatible types: 'T' and 'void'`），所以“容器执行过”与“某个投递写过槽”是同一事实。
- **用户 `alloc` 的对照**：`&local` 是用户可见地址，`rewriteStorage` 把它的每个 use 重定向到
  槽指针，用户可以把它存进全局、传给函数、放进 slice，任意路径写它。那属于 `AllocStorage` 的
  逃逸／跨挂起分析，不是本引擎；alloc 转发只接受直接 load/store，任何其他 use（派生指针、
  调用实参、指针比较）都拒绝（§5.5）。

边界：`@task()` 被 lower 成 hidden task arg 的 bitcast，frame 是同一块分配的尾随部分；用户若做
指针算术可以摸到 frame，但这已经在 `z-spec.md` §4.1 的 hidden-regions 契约之外，不是本引擎要防
的形状。

### 5.2 锚点在每个到达 reader 的 drive 上都执行

- **entry**：load 在 prologue material 里、entry dispatch 之前；每个 drive 从函数入口开始都会
  执行它。`at_entry` 再证明槽里已经是本 drive 的值。
- **body／block／祖先 reader**：`anchorDominatesReader` 给出成员序（同 body 按发射序；block/inline
  的载体越过 `break`；祖先 reader 在子容器之前），`anchorReachesInSegment` 排除锚点到 reader
  之间的挂起点。若中间有挂起点，从续点进入的 drive 会跳过锚点，load 没铺下——所以这条是正确性，
  不是启发式。
- **preheader**：`driveRootsAtOrBefore` 保证每个能到达容器的 drive 入口都在容器之前；容器到每个
  成员同段；写点在容器之前。三者合起来，任何到达成员的 drive 都在本 drive 里执行过 preheader
  load。`inCycle` 说明读者在结构 CFG 环上，preheader 才作为候选；是否真的能在同 drive 重复由
  上面的 drive-root 与同段证明约束。
- **cleanup_entry**：cancel arm 每个 task 至多进入 body 一次，body 内没有挂起点；证明给出入口处
  槽里的值。reader 在 cleanup 自己的环里时，入口一条仍优于每轮一条。
- **branch／delivery**：不是容器，锚点在一条路径上至多执行一次；`anchorCoversGroup` 给出覆盖，
  `groupsReadTwice` 给出“这条路径原本读两个组”的证据，所以合并只减少动态 load，不增加。
- **`.direct`（loop-switch）**：槽在重入时被 `switch_dispatch` 重写，重入是回边不是挂起点；
  同一 case body 的成员按发射序执行，重入会先重跑最早 reader 及其 load，所以只在 body 内共享，
  不提到环前。

### 5.3 锚点处槽里是 reader 要读的值

- `.before_body`：调用约定保证。
- `.at`：写点必须在锚点之前并支配它（`writeReaches`：位置比较 + `anchorDominatesReader`）；
  单写点意味着没有第二个写者改写槽。
- `.deliveries`：`valueContainerReaches` 三问——容器和所有投递都在锚点之前、容器支配锚点、
  锚点在容器 body 之外。容器执行过 ⇒ 某个投递发生过；所有投递在锚点之前 ⇒ 锚点之后到 reader
  之间没有新的投递；锚点在容器 body 之外 ⇒ 它不是容器内部的半途位置。
- cleanup：§5.4 的证明。

位置守卫的反例：def 在容器 body 内、reader 也在同一 body → 若把锚点挂到容器，preheader 在写点
之前，第二次迭代读到上一轮的值。所以规则 A 只取组内最早 reader，不取容器。

### 5.4 cleanup 入口

`cleanupEntryAdmissible` 的三条证明：

- `unconditional`：参数槽在首驱前写好，body 不写；
- `write_dominates_site`：写点支配 body 克隆自的 `z_call` 站点。cancel arm 只在该站点已经
  挂起后进入，所以槽里是站点暂停时的值；写点在另一个 cleanup body 或站点之后，位置/域检查拒绝；
- `deliveries_outside_cleanup`：任何投递都不在 cleanup body 里。cleanup body 没有挂起点、cancel
  arm 至多进入一次，所以从 body 入口到 reader 之间槽不会改变；cleanup 内一旦有投递，入口 load
  可能读到别的投递，证明拒绝。

证明成立只说明“能在入口读”，不说明入口是收益最好的落点；落点由 §4.5 的收益判据决定。证明不
成立时 body 内按覆盖锚点各一条，绝不跨 cleanup 域并入普通组。

### 5.5 合并与 entry 的语义

- `mergeForwardGroups` 只并入**更早**锚点的组，且目标必须覆盖全部成员；一条每 drive 一次的
  load 不会因此变成每轮一次，只是把已经在后面的组员接到更早的 load 上。
- `mergeBranchGroups`／`mergeDeliveryGroups` 额外要求 `groupsReadTwice`；没有路径读到两组时
  不合并（动态次数不变，live range 变长）。
- entry 吸收所有普通组的前提是 `at_entry`：entry load 在 dispatch 前每个 drive 执行，另一条
  load 只会读同一个值；absorbed 组不发射。
- cleanup 只复用 entry（params），不能复用普通 body／preheader load：cancel arm 是独立 drive，
  后者可能没执行。

### 5.6 alloc 的独立证明

用户 `alloc` 不是“一个 def 的多个 reader”，而是“一个存储上的多次 load”。`forwardAllocLoads`
只在以下条件成立时把后 load 前向到首 load：

- `collectDirectAllocUses` 只接受直接 load/store；debug record 忽略；任何其他 use（派生指针、
  调用实参、指针比较、slice）都让整个局部退出；
- 恰好一条 store、至少两条 load；任一 load 被 spill（`spill.ty_of` 命中）就整个跳过，因为
  `store_by_def` 会命名这条 load，删掉它就留下一条指向未发射指令的 store；
- store 支配首 load（`anchorDominatesReader` + `anchorReachesInSegment`），首 load 支配后续 load；
- `allocIntervalClean` 扫描 store 到末 load：第二条写该 alloc 的 store 拒绝；普通调用、inline asm、
  z drive 原语、memset/memcpy/memmove、原子写与 RMW、vector store 等拒绝；写别的局部/帧字段
  允许，因为地址从未逃逸，不可能别名这块存储。

preheader 形式（`allocPreheaderShape`）再加：每条 load 都在同一环内重复、同一个容器；store 在
容器之前并支配它；`driveRootsAtOrBefore`；store→容器、容器→每条 load 都同段；区间干净。它移动
存活的 `loads[0]`（保留 AIR 节点与 emission node，`LoadsBefore` 在容器前铺，`alloc_forwarded_loads`
让 emitter 跳过原地），不是 append 新 load——pass 追加的指令没有 emission node，
`EmittedBody.assertAllocPlacements` 只允许它作为栈局部的地址值 store。

语义：load 读的是同一块字节；store 在它之前；区间内没有可能写这块存储的站点；地址没有逃逸；
所以前向后的值与原来逐 reader load 相同。alloc 是唯一会删除用户 load 的路径；其余引擎的共享
只是把 reader 重定向到一条已证明可用的 load。

### 5.7 “不是单写点 + 多 readers”

`SlotWrite` 的三个 arm 已经说明：引擎的契约是“锚点处值可用”，不是“一个写点”。具体地：

- 参数是 `before_body`（body 内没有写点）；
- value container 是 `.deliveries`（多个静态投递点，每路径单写）；
- `call_result .direct` 的 loop-switch 槽在重入时被重写（多写），所以只做 body 内分组；
- `alloc` 多 store、loop-switch operand 根本不在引擎里。

“多 readers”也不是必要条件：单个 reader 在环内也可以用 preheader（每迭代一条变每入口一条）；
branch／delivery 才要求“两个组”的证据。引擎的选择是局部的：最近覆盖锚点、重复则 preheader、
能合并则合并，没有全局搜索；因此它是“在现有证明下接近最少”，不是全局最优。

## 6. 发射与接口

- `ReaderGroup`／`ReaderGroups`：组表 + `totalMembers`／`firstGroup`；每锚点一条 load + 全组
  `redirectRead`，由 `installGroupedLoads` 统一发射并返回 `LoadSummary`。entry 组 append 到
  `emitted_body`（field pointer 之后、dispatch 之前）；`cleanup_entry` 与指令锚点走
  `loads_before.add`；`Emitter.emitLoadsFor` 在锚点前发出。
- `isEmittedRead` 是唯一的读过滤：`emitsNothing`（debug record 等不发射的指令）、
  `store_filled`（callee 已写完的 store，操作数仍命名 z 指令）、`br` 的目标就是容器（那是投递，
  不是读）。参数收集与 `auditUses` 用同一问法，避免新增“不是 reader”的形状只改一处。
- 每个来源各写一遍“遍历 `users` + `isEmittedRead`”的读者收集（`rewriteParamReaders`、
  `emitSpills`、`serveCallResultReads`、`serveGroupedYieldReads`、`serveDirectYieldReads`、
  `serveSlotReads`）；过滤条件一致，是重复的收集代码，不是判据重复。收成辅助函数的方向在
  `open-issues.md` 的 SlotLoads 接口契约里。
- `insertSlotLoads` 与 `groupReaders` 的步骤顺序目前各写一遍：`partitionReaders` →
  `groupByBody` → `preheaderFor` → `mergeForwardGroups` → `mergeBranchGroups` →
  `mergeDeliveryGroups` → cleanup 组 → `installGroupedLoads`。差别只有“preheader 被拒后是否建
  entry 组”；收进共享 pipeline 的方向也在 `open-issues.md`。
- 新 load 的 def 不会跨挂起点：entry load 在 dispatch 前、每个 drive 重执行；preheader 与其
  reader 同段；所以引擎不需要为新增 load 再跑一遍 spill 分析。`alloc` 被 spill 的 load 不转发
  （§5.6）；`param_entry_load` 只做 store 目的地的参数根复用。
- 事件与门：`param-load`（含 cleanup 行）、`register-value-load`、`resume-value-load`、
  `call-result-load`、`value-container-load`、`alloc-load`；字段 `readers`、`loads`、`anchor`、
  `anchor_kind`，参数另有 `reason`。缺行即零，与 placement 事件同约定。

## 7. 最优性：动态次数优先的边界

引擎的判据是动态次数，不是静态条数：

- 同 body 一条、preheader 每循环入口一条、entry 每 drive 一条、cleanup_entry 每 cancel 一次；
  `live range` 只在同一次数下比较，preheader 是唯一主动用 live range 换动态次数的例外。
- 两臂互斥不合并：每路径本来就只读一条，合并动态次数不变、live range 变长。
- `groupsReadTwice` 不成立就不合并；没有路径读到两组时，分支/交付锚点只会多付 live range。
- 证明不出来就 per-reader：这不是“次优解”，是恒等变换；引擎没有在证明之外硬凑共享。

在**现有证明能覆盖的锚点集合内**，语料上的每个组都落在最早的安全锚点，没有已知的“安全但更少”
的落点；但这不是全局最优，也没有全局最优证明。已知的动态次数高于理论下界的形状，原因都是证明
不够，而不是漏了 merge：

- 参数 entry fallback：preheader 被根/挂起拒绝，entry 每 drive 一条；body 每迭代一条更差，
  推迟 fallback 也没有安全目标（§8）；
- cleanup 多锚点/环内 reader：entry 一条是每路径/每轮的最小；
- 跨段 value container：没有段内到达定值，只能 per-reader（§8）；
- alloc 多 store：没有单一值，合并会读到某一版（§8）；
- alloc 被 spill 的 load：`store_by_def` 命名它，不能删；
- loop-switch operand、`call_result .direct`：多写/重入重写，不能提前；
- resume direct 在环尾：payload 每次 dispatch 重写，环外 load 会读上一次的值；
- entry 在某 drive 没人读参数时仍执行：这是 fallback 的安全代价，不是遗漏。

## 8. 边界与判词

以下是 load 相关、已经评估为“不做”的方向。详细判词与**重开判据**在 `closed-issues.md` 的
对应行；这里只记录它们对引擎形状的影响。

| 方向 | 设计结论 | 影响 |
|---|---|---|
| 同段兄弟 body 的帧槽 reader 互斥合并 | 两臂互斥、没有路径读到两组；分支锚点动态次数不变、live range 更长，所以 `mergeBranchGroups` 要求 `groupsReadTwice`。 | 兄弟臂各一条；有“臂 + join”才合并。 |
| 同一 frame 槽跨 segment 的容器 load 共享 | 容器槽在不同 segment 可能是不同投递写的值；要共享必须先证明每个 reader 之前最近一次投递，这是段内到达定值。 | 跨段容器退回 per-reader；同 body 共同锚点仍共享。 |
| alloc 多 store 的 load 共享 | 多个 store 之间没有可证明的单一值；合并只能读到其中某一版，需 reaching-def／别名分析。 | 只有单 store 的直接 load 转发；多 store 保持原样。 |
| 把 root 判据（`SuspensionGraph.driveRootsAtOrBefore`）整体退役 | 非头 reader 需要它：去掉后一个非头帧槽 load 分组会从 `def_reader` 移到 `cycle_container`，而 preheader 在 resume 驱动的路径上被跳过。 | 保留 `driveRootsAtOrBefore`；只豁免 loop-switch 头 reader。 |
| 把 param 的 entry load 拆给各普通组／cleanup 组 | entry 只在结构环组 preheader 被拒时出现；该组挂回读者是每迭代一条，entry 每 drive 一条；cleanup 侧拆出仍是 +1（entry 仍在每个 drive 执行）。 | 没有 entry 时已是目标形态：单锚点 cleanup 用 body anchor，多锚点/环内用 entry。 |
| 把 entry fallback 推迟到 `mergeForwardGroups`／`mergeBranchGroups` 之后 | 没有目标同时满足覆盖、频率与续点安全：环外锚点被 `anchor-crosses-suspend` 或 `root-not-before` 挡住（后者是反向 root 查询的盲区，合并函数不问根），环内锚点每轮执行。 | 需要新增“每个 drive root 正向到 reader 都过 target”的证明；即便有，`anchor-crosses-suspend` 仍无解。 |
| 帧内槽位复用 | 当前每个 def 独立槽；复用会让“槽私有”的证明失效（两个 def 的字节重叠），必须重新审视 §5.1。 | 不启用；`FrameLayout.appendLocalSlot` 保持独占。 |
| 在发射序阶段建指令级 dominator 树 | 合成锚点由属主链/恢复表**指名**，不需要在所有指令里搜索；建树只可能降低 live range，不影响动态次数。 | `branch`／`delivery` 按名字取；没有搜索消费者。 |
| 挂起点拆成挂起前／恢复后两个节点 | 一个节点加两个分类器（`classifyCrossing` 的定义侧、`isSameSegment`/`anchorReachesInSegment` 的读侧）已经回答两侧；拆节点只增边，不改变判决。 | 段与 drive 的查询保持单节点表示。 |

这些行不是“待办”；它们是当前引擎的边界。重开时按 `closed-issues.md` 的判据举证，并把新形状的
读数与门一起更新。

## 9. 覆盖与验收

六道门同时读 pre-opt IR 与事件，形状覆盖如下（细节在 `work/README.md` 的门表与各门 docstring）：

| 门 | 覆盖 |
|---|---|
| `check-param-load.py` | entry／body／cycle_container／cleanup／branch；cleanup 行的真实 anchor kind、`body_id`、entry 的 `reason` |
| `check-register-value-load.py` | body_first／cycle_container／cleanup_entry／branch；`@yield`／`zcall` 夹在两个 reader 之间保持两条的反例 |
| `check-resume-value-load.py` | frame 与 direct 两个挡位；body_first／cycle_container／delivery；cleanup 不适用 |
| `check-call-result-load.py` | `.stack`／`.frame`／`.direct`；body_first／cycle_container／branch／delivery／cleanup_entry；`.direct` 的 per-body 形状 |
| `check-value-container-load.py` | `.stack`／`.frame` 共同锚点；preheader；cleanup 的 `cleanup_entry` 与 proof 拒绝时的 body 分组（投递在 cleanup 内）； |
| `check-alloc-load.py` | 单 store 的 forwarding 与 preheader；区间拒绝；存活 load 的移动；IR 钉 load 条数与使用者 |

口径：六个事件都报 `readers`（这个槽服务的 reader 数）与 `loads`（真正铺下的条数），两者相等是
per-reader 回退，差额是共享规模；除 `alloc-load` 外都报 `anchor_kind`（闭集），缺行即零。读数按
语料与 unit 的配对口径记在 `perf-baseline.md`；门本身的 red path（删计数行、补一条 load、把
cleanup 行改回 entry 等）由 `work/gates/sweep/case-names.txt` 与 `work/gates/sweep.sh` 覆盖。
收口时跑全量 `run-tests`、`run-reject`、`run-unit` 与 `gates.sh`；改 `src/` 后先重建，stale 守卫
是权威判据。
