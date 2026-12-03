# 帧槽 load 共享：把 per-reader load 收成 per-group load

> 记录日期 2026-11-28。对象是 `src/z_lowering/` 的 `BodyPrologue.emitSpills`／`SlotLoads.insertSlotLoads`、
> `SuspensionGraph.isSameSegment`／`hasCycleWithinDrive`／`driveRootsAtOrBefore`、`SpliceTables.LoadsBefore`、
> `Emitter.emitLoadsFor`。**设计记录，不作判据**：落地后机制进源码注释，规则进 `docs/maintenance.md`，
> 读数进 `docs/perf-baseline.md`；现行规则以 `z-spec.md` 与源码注释为准。
>
> 相关：`docs/maintenance.md` 的形参 load 条目（四态放置，本文复用其判据与发射骨架）、
> `docs/discussions/2026-11-04-placement-family.md`（放置家族与计数形）、
> `docs/failure-handling.md`（`register-value-load`／`resume-value-load` 事件要加进诊断行清单）、
> `work/tools/gates/check-param-load.py`（新门 `check-register-value-load.py` 的形状模板）。
>
> **事件名（2026-11-30）**：`spill-load` 拆为 `register-value-load`（寄存器值）与
> `resume-value-load`（frame 与 direct 两个 gear 共用），`payload-load` 并入后者；门名也随来源
> 改为 `register-value-load`／`resume-value-load`。本文正文的机制描述用现行名，§10 的落地步骤与
> 引用的读数保留当时的门名与读数，路径随当前树更新。
>
> **日志 key（当前树）**：load 事件的 reader 计数由 `uses=` 改为 `readers=`；本文引用的历史读数
> 保留当时的拼写，数值含义（被这个槽服务的 reader 数）不变。

## 1. 结论摘要

- **优化缺口不是缺陷**：跨挂起的 register value 曾按“每个需要 load 的 crossing reader 一条 frame
  load”落，同一 segment 内 N 个 reader ＝ N 条 load。现在同一 segment 的 reader 共用一条 load；
  配对读数是 load 438 → 403（`uses/loads` 1.000 → 1.087），见 `perf-baseline.md` §2.37。
- **后端不能代劳**：zfn ABI 的三个隐藏指针（task／frame／result）指向同一块分配的三个区间，ABI
  **刻意不声明 `noalias`**（理由在 `EmittedBody.assertHiddenRegionsStayTyped` 的 doc），且相邻 use 之间
  常隔 `zcall`、cancel 门、`zspawn` 这类调用与 store。多读一次帧槽 LLVM 既不能证明同址也不能跨调用
  保活，所以共享必须由 pass 自己做，不能指望 GVN。
- **形参是特例**：`insertSlotLoads` 的放置（body——覆盖 anchor 的最早 reader／cleanup entry／容器
  preheader／entry 回退）已经证明这套“按执行位置分组、每组一条 load、组内全部重定向”是可行的。spill 路径
  与它的差别不在发射能力（两者共用 `LoadsBefore`／`redirectRead`／`assertSplicesLaid`，body 分组
  现在也共用 `groupByBody`），而在**分组判据**：形参槽在 body 跑第一句之前就由调用者写好，spill 槽
  的写点在 body 内部，所以 preheader 一侧多一条“锚点在 store 之后、且不在 store 的外层”的判据。
  后者并不比前者难：槽的地址从不出现在 AIR 操作数里，所以没有指针别名、逃逸或“第二个写者”的形状，
  见 §6.0。
- **判据比条目里写的多一条**：`@yield`／`zcall` 的续点是 drive 的**重新进入点**，挂在锚点上的 load 在
  resume 驱动里不执行，所以“组员必须能从锚点一次到达而不穿挂起点”是硬条件，不是优化。条目里“两个
  reader 之间夹 `@yield`／`zcall` 保持 2 条”这句话因此是**正确性**要求，不仅是保守选择（见 §6.1）。
- 本次落 **两段规则**（同体分组、容器 preheader），两段都只在“能证明”的分组上共享，证明不出来一律
  回退到 per-reader load。回退是恒等变换，不是次优解。preheader 把锚点移到容器之后还有一步收口：
  按**最终**锚点再问一次“这组 reader 能不能由前面那组的 load 服务”，能就并入（`mergeForwardGroups`，
  只允许并入更早的锚点）；两个无条件顺序循环共用一条 load、第一个环在条件里则各一条，就是这步的
  两侧钉子（`tests/zfn-param-two-loops` 与 `...-skippable`）。
- 覆盖面：把 `register_value`、`resume_value` 与 `call_result` 三个来源纳入（前两个由用户裁定
  2026-11-28；`call_result` 由交付契约的论证补上，见 §9）。`alloc` 的多 store 形状不做（判词与重开判据在
  `docs/closed-issues.md`：同一段里会被多次改写，合并一条 load 会读到其中某一版，那是语义理由而非
  “锚点找不到”）；`value_container` 不走这个引擎——它的槽有多个投递点——但它同 body、所有投递在最早
  reader 之前时共享一条 load（`maintenance.md` §1.2.9），跨 segment 的形状仍按 `closed-issues.md` 的
  判词不共享。
- **第三个存储的判词修正**：原来的判词说“共享要求槽的写点能在 body 的 CFG 里定位”，并因此排除
  `call_result`（写点在 callee 里）。真实前提更弱：**该存储在续点之后持有本次调用的值**。callee 在
  `ret` 处通过调用时传入的结果指针写，这次写发生在 caller 恢复续点之前，caller 体里对该存储没有
  store——于是 `.stack` 与 `.frame` 两个挡位都用分组引擎，`.direct`（loop-switch 槽）在 case body 内及被它
  支配的 block/父体共享，但不能提到环前（见 §9）。当时的分组读数 load 474 → 337（`uses/loads`
  1.000 → 1.407）见 `perf-baseline.md` §2.39；跨 body 支配共享后的读数见 §2.47。

## 2. 现状与机理

- `SpillAnalysis.analyze` 只回答“这个 def 要不要帧槽”，不记录 load 的锚点。
- `BodyPrologue.emitSpills` 为每个 spill def 在序言发一次 field pointer、在 def 的发射点发一次
  `store`（`store_by_def`），然后把每个 `liveAcrossSuspend` 为真的 reader 收进一组：组锚点由
  `groupReaders`（覆盖 reader 的最早 anchor，见 §5 的注）与 `preheaderFor`（环容器 preheader）决定，每条 load 以**锚点**为
  键登记进 `loads_before`，组内每个成员都 `redirectRead`。
- `Emitter.emitLoadsFor` 在锚点之前发出登记给它的 load。于是同一 segment 内 N 个 reader 共用一条
  load；不共享的形态仍是一 reader 一条，`uses/loads` 的差就是共享规模。
- users index 对一条指令内重复出现的同一个 def 只算一个 user，所以 `x + x` 是 1 个 reader、2 次使用，
  不是 2 条 load。**收益只来自跨不同 user 的共享**，验收时不要拿 `x + x` 当正例。
- 形参走 `insertSlotLoads`：它按 cleanup 域分组、`groupByBody` 选 anchor、重复 anchor 提升到容器
  preheader 或 entry，每组一条 load，`redirectRead` 全组 reader，并由 `redirectUses`／`auditUses`
  证明没有漏掉的 use。它与 spill 的差别在可用性模型（`SlotWrite`／`SlotAvailability`），不在发射
  引擎：两者共用 `loads_before`／`redirectRead`／`assertSplicesLaid`。

## 3. 三个单位与唯一不变量

三个单位各答一件事，不能互换：

| 单位 | 查询 | 回答 |
|---|---|---|
| segment | `SuspensionGraph.isSameSegment`（`classifyReadToRead`） | 两条**读**之间有没有挂起点：决定两个 use 能不能共用一条 load |
| drive | `hasCycleWithinDrive`／`driveRootsAtOrBefore` | 同一个 drive 内会不会重复执行、以及每个能到达容器的 drive 入口是否都在它之前：决定 load 放这里会不会每轮多付 |
| store 支配 | 无现成查询，本次只用 body 内成员序 | 载荷有没有可能读到“还没写”或“上一轮写的”字节 |

整个改动的全部正确性内容只有一句：

> **每条共享 load 的锚点，从 def 的 `store` 出发到被服务的每一个 use 都必须经过，且经过的次数不多于
> 把这一组拆成 per-reader load 时的次数。**

“经过”由发射序给出（`EmissionOrder.order`／`body_of`／`next_in_body`：同一 body 的成员按发射序执行，
容器子体夹在中间但不会让某个成员被跳过）；“次数”由 `hasCycleWithinDrive` 与 def 所在的环上下文给出。

注意 `isSameSegment` 与 `classifyCrossing` 的分工：前者两侧都是读，起点是本读、不剪回边；
后者以**定义**为锚点，live range 从挂起点的续点开始。选锚点时问的是前者，不要拿后者当“两个 use 同
segment”的判据。

## 4. 与形参路径的三处本质差别

1. **cleanup entry 需要“写点支配 owning zcall”的证明，不是“params 特权”**。defer/errdefer 的
   body 不能包含 `zcall`／`@yield`（`rej-defer-zcall`／`rej-defer-suspend`），所以 cleanup 体
   没有当前任务的挂起点；被 live defer 捕获的寄存器值、call result、value container 和 param
   都在 defer 声明之前完成（寄存器值的 store、call result 的交付、container 的投递、param 的槽），
   而 defer 只对声明之后的 zcall site 生效，因此 cleanup entry load 是安全的；单个写点的来源通常
   可用“写点支配 owning zcall”证明，container 按投递点／汇合点证明。params 只是写点在整个 body
   之前的特例。
   真正的阻塞是**证明与收集**：共享的 `SuspensionGraph` 故意没有 cancel arm → cleanup body 的边，
   `anchorDominatesReader` 对 cleanup reader 按不同域拒绝，所以现有分组不能把 cleanup reader 并进
   写点所在的组。把 cancel 边加进主图会翻转 `classifyCrossing`；但“写点支配 owning zcall”可以在
   普通域用一次支配查询回答，不需要整张 overlay（见 `open-issues.md` 的通用 cleanup 锚点）。
   只有在 cleanup 体内写的 value container／alloc（没有挂起点，但写点在入口之后）或 alloc 的多
   store 才不能直接复用 cleanup entry；resume value 的 cleanup reader 因 zfn 不能混用 `zcall`
   与 `@yield` 而不可构造。
2. **def 侧多一条约束**。形参只需问 reader 侧的频率；spill 还要问 def 侧：锚点必须与 def 处在同一个
   环上下文里。反例：def 在循环体内、use 在循环之后 —— store 在环里，锚点若被提到 preheader 或任何
   “读之前”的位置，读到的是上一轮或未初始化的字节。所以“锚点比 store 靠后”不够，还要“锚点不在 store
   的外层”。
3. **可以整段借用的**：`hasCycleWithinDrive`、`cycleContainer`、`EmissionOrder.firstMember`，以及
   `Emitter.emitLoadsFor` 的落点顺序（挂起点自己的发射器先写 continuation label，下一个成员的
   `loads_before` 在其后发出——preheader load 与 cleanup entry load 的正确性都建立在这条顺序上）。

## 5. 分组规则

> 当前实现（`maintenance.md` §1.2.9）：`SlotLoads.groupByBody` 的锚点判据已从“同 body”扩为
> `anchorDominatesReader`——同 body 是最早 reader 的特例；`block`/`inline` body 的 reader 在块内没有
> 先于它的 branch 回到该容器时覆盖父 body；祖先 body 的 reader 覆盖子 body；没有覆盖锚点才 per-reader。
> 下文的“同 body”论证是该判据的基础情形。

按证明强度分三级，前一级永远先跑，后一级只处理前一级剩下的 user。

### 规则 A —— 同体同段分组（频率中性）

def 与若干 crossing user 同属一个 body（`emission_order.body_of` 相等，lowered-try stand-in 用
`EmissionOrder.stand_in_body_of`），锚点取**该 body 内最早的那个 user**（`pos_of` 最小），一条 load
服务全组；组内每个成员还必须满足「锚点 → 该成员不带挂起点」（见 §6 的第一条守卫）。

- 为什么同 body 是频率中性的：同一 body 的成员按发射序执行，迭代次数相同——分支的两臂是子 body，
  不是本 body 的成员。所以把 load 从“每个 user 一条”改成“body 内最早那条”，执行次数只减不增。
- 为什么还要同段：**`@yield`／`zcall` 的续点是 drive 的重新进入点**，drive 从 continuation label 进入，
  因此挂在锚点上的 load 在 resume 驱动里**不会执行**，组员读到的是一条从未铺下的 load。所以“同 body
  但中间夹挂起点”的两个 use **不得**共用，它们各自一条（这是与形参路径最容易混淆的一处：形参的
  cleanup entry 恰好利用了“每次进入都重跑”的反面）。
- 与 segment 的关系：这条判据就是“锚点与该 user 同段”的**单向**形式。现有 `isSameSegment` 是双向的
  （两个方向任一 `none` 即答真），用来回答“锚点服务该 user”时会放过“user 在锚点之前”与“只有反向
  无挂起点”的形状，所以需要新增一个单向查询（`anchor` → `user` 无挂起点，见 §7）。

### 规则 B —— 容器 preheader（会改变频率）

user 在同一 drive 内重复（`hasCycleWithinDrive`），且：

- `driveRootsAtOrBefore(entry_root, container_node)`（判据同形参：每个能到达容器的 drive 入口都站在
  它之前，根数不限）；
- **def 在容器之外**（§6.2 的位置守卫：容器在 def 之前即拒绝，若 def 本就在容器 body 内则这些
  user 属规则 A，不归这里）；
- **锚点到组员无挂起点**（同规则 A 的第一条守卫，容器到组员）。

则锚点取最外层 cycle 容器（`loads_before[container]`）。多根／根在容器内／同容器 root 不一致／def
在容器内 → 回退规则 A（若组内还有非环 user）或 per-reader load。

规则 B 是唯一会改变执行频率的一级，也是收益的主要来源（省掉“不进入该 cycle 的 drive”的序言 load，
与形参同源）。

**锚点的频率不得变差**（代价判据，不是正确性判据）：锚点每轮执行、而某个组员只执行一次时，共享把
一次 load 换成了多次。这条在规则 B 上成立的理由是位置而不是频率：锚点是容器、组员在容器 body 内，
两者的迭代次数由同一个容器决定；规则 A 同理（锚点与组员同一个 body）。规则 C／D 用的是同一道栅的
**按路径**形式：一条路径上锚点至多执行一次（它不是容器），所以代价是“这条路径执行了锚点却没读该值
时多付一次”。`mergeBranchGroups`／`mergeDeliveryGroups` 用 `groupsReadTwice` 要求“某条路径确实读到
两组读者”，把这条路径的 2 条换 1 条；其余路径至多多付一次，与 preheader 在环体不执行时的取舍同类
（见 `maintenance.md` §1.2.9）。两臂互斥、没有路径读到两组的形状不满足这条，仍按规则 A 各留一条
（`closed-issues.md` 的兄弟臂判词）。

### 规则 C —— 分支点：已落地（按名字取，不搜索）

规则 C 的原始判词是“发射前没有指令级支配，不做”。那条判词的技术前提不成立：**候选不需要被搜索出
来**。组员在条件臂里时，包住它的 `cond_br` 由 body tree 直接给出（`bodyKind`／`ownerOf` 的属主链），
而“它是否覆盖某组”就是 `groupByBody` 对 reader 问的那一对问题（`anchorDominatesReader` +
`anchorReachesInSegment`）——两者都接受任意指令作为锚点，不需要 dominator 树。属主链要一直上溯到
cleanup body 为止：带花括号的 `if` 臂是 `block` 容器，环体在 `loop` 之下，停在第一个非条件体上会
让“臂里的环 reader 与环后 reader”这种形状找不到分支。落地形状与代价判据在
`maintenance.md` §1.2.9（`mergeBranchGroups`／`groupsReadTwice`），钉子是
`tests/zfn-register-value-load-branch-merge.zig`（`uses=2 loads=1`、`anchor_kind=branch`）、
`tests/zfn-param-branch-merge.zig` 与两个 two-loops-skippable pin（第一个环在带花括号的条件臂里，
仍由分支前的一条 load 服务两个环）；反例 `zfn-register-value-load-if-arms`／
`zfn-call-result-load-if-arms`（两臂互斥，`uses=2 loads=2`）钉住“没有路径读到两组就不合并”。
“为所有指令建 dominator 树”的那份分析仍然不做：没有搜索它的消费者。

### 规则 D —— 交付恢复点：已落地

交付类来源（`.stack`／`.frame` call result、resume value）的槽在挂起点的恢复处才持有本 drive 的值，
而 `SuspensionGraph` 已经存了每个挂起点的恢复节点（`resume_of`，`resumeOf` 读出）。恢复点因此是一个
可按名字取的锚点：`anchorDominatesReader(site, point)` 保证不经站点就到不了它（块末尾的挂起点落到
join 或环头时这条不成立，规则就退回），`anchorCoversGroup` 给出“恢复点覆盖全组”的证明，而
`anchorReachesInSegment` 的“没有挂起点”同时排掉两个组员的第二次挂起。它接住的是没有分支可用的形状：
`labeled-block-break` 的 block reader 与父体 reader（`(2,1)`、`anchor_kind=delivery`），以及 `@yield`
后接 `switch` 的 case reader 与 join reader（`zfn-resume-value-load-direct-switch`）。两个环分处条件
两侧、第一个环在带花括号的臂里时，属主链上溯找到的分支比恢复点更晚，规则 C 的 branch 先生效
（`zfn-call-result-load-two-loops-skippable`，`(2,1)`、`branch`）。单个组不用它（reader 锚点更近、
preheader 更便宜），两臂互斥也不用它（`zfn-call-result-load-if-arms` 仍是 `(2,2)`）。

## 6. 三条守卫

### 6.0 槽的私有性：为什么这里没有指针别名或逃逸问题

共享一条 load 的语义前提是“槽的字节在一组 reader 之间只被一个写者、在一个可见的点上写过”。先验地这
有两个问题要问：**用户能不能拿到槽的地址**（从而通过 pass 看不见的路径改它），以及**槽会不会被第二次
写**（重执行或第二个写者）。逐项核对如下。

**一、槽的地址从不出现在 AIR 操作数里。** `spill.slot_of` 在全仓只有三个消费者：
`SlotLayout.placeSpilledValues` 是唯一写者（`frame.appendLocalSlot` ＋ `put`），
`BodyPrologue.emitSpills` 读出槽号后只做三件事——发 field pointer、`appendStore`、把指针交给
`loadRedirect` → `appendLoad`，`PlacementAudit` 只读 `count()` 做计数对账。那个 field pointer 只进
上面这两种指令，**从不进入用户可见的操作数**：`redirectRead` 改写的是 reader 对 **def** 的引用
（换成 load 的结果），不是把槽指针交给用户。所以“用户经另一个指针写这个槽”不是分析出来不发生，
是**结构上没有命名它的路径**。这条事实是 §6.1／§6.2 两个判据的基础，也是本优化与 `alloc` promotion
的分界线。

**二、`register_value` 槽承载的是值快照，不是被跟踪的存储。** `def` 是 Sema 的一条值定义，槽里放的是
它那次求值的结果。用户代码不可能持有这个槽的地址，也就不存在“某个指针别名它、从别处写它”的形状。
对照 `FrameSlotSource.alloc`（用户 `var` 被 promotion 进 `locals` 组）：`&local` 是**用户可见地址**，
`rewriteStorage` 把它的每个 use 重定向到槽指针，于是用户可以把地址存进全局、传给函数、放进 slice，
**任意路径、任意次数**写那个槽。那正是 `AllocStorage` 的逃逸／跨挂起分析要处理的问题，也与本优化
无关：那边根本没有 pass 插入的 load，读到的是用户自己的 `load`。

**三、一个 def 的槽只有一个写点。** `StoreByDef.set` 用 `alwaysAssert` 拒绝同一 def 的第二个 store，
`emitSpills` 是唯一写者、每个 def 访问一次，所以“槽在本次写之后、下一次写之前只持这一次的值”是结构
事实。因此跨挂起点共享是安全的另一个依据：挂起期间没有第二个写者能污染槽。

**四、两个 def 的槽不重叠。** `FrameLayout.appendLocalSlot` 每次都 `appendSlot` 给独立偏移，**帧内槽位
复用当前不做**（判词在 `closed-issues.md` 的“帧内槽位复用”一条），所以不存在“别人的 store 落到我的
槽上”。这条是本次不做槽位复用带来的附带保障；将来若启用复用，本节的第一条论证（槽私有）就失效，
必须重新审视。

**五、已知的契约边界（不是证明，但要知道）**：`@task()` 被 `lowerZTaskInst` 改写成 hidden task arg 的
bitcast，而 frame 是同一块分配的尾随部分。用户若拿 task 指针做指针算术可以摸到 frame，但这已在
`z-spec.md` §4.1 的 hidden-regions 契约之外（用户整块写入被类型系统拒），不属于本优化要防的形状。

**六、真正要防的不是别名，是“锚点在 store 之前”。** 没有别名问题，并不等于任何锚点都合法：两个 def 的
槽不重叠（第四条），所以“读到一个还没被写过的槽”不会得到别人的值；但槽在 body 的首部进入时可能还是
上一次执行留下的字节，所以“锚点必须被该 def 的 store 支配”仍然必要。下一节把它写成位置判据。

### 6.1 进入点守卫：锚点 → 组员无挂起点

这是本次最容易做错的一条，也是“同 body”不够的原因。组员可以由两个入口进入：body 的首部（首驱、容器
进入），或某个挂起点的 continuation label。从锚点到组员的路径无挂起点 ⇒ 任何到达组员的执行都在本次
执行里先跑过锚点（否则那条路径要么经过 body 首部而必过锚点，要么经过一个位于锚点与组员之间的续点，
与“无挂起点”矛盾）。

反面就是错码：`x = g; @yield(); use(x)` —— `x` 的 store 与锚点都在 yield 之前，resume 驱动的进入点是
yield 的续点，load 被跳过，`use` 读一条没铺下的指令。所以判据是**从锚点到每个组员**的单向、无挂起点，
不是“同 body”。

### 6.2 位置守卫：store 支配锚点（不是频率）

**判据只有一句**：锚点在 def 的 `store_by_def` store 之后。两条规则下它的证明形式不同：

- 规则 A：锚点是同 body 内 `pos_of` 最小的 user；`redirectRead` 只改 def 的**读者**，而 AIR 的操作数
  只能引用已定义的指令，所以每个 user 在发射序上都晚于 def，锚点也在 store 之后。**由构造保证，
  不需要额外检查**。
- 规则 B：锚点是容器。def 在容器 body **内**时容器在 def 之前 ⇒ **必须拒绝**（这类 user 本就该走规则
  A）；def 在容器之外时容器在 def 之后 ⇒ 通过。

值得记下的是“频率”在这里为什么**不是**正确性判据。看上去危险的形状是“def 在环内每轮重写槽、use 在环
后读到上一轮的值”，但它要求同一个值既在环内定义、又在环外被读，而这在语言层面构造不出来：能跨环
内外被读的只有 `var`（`alloc`，走 promotion）与形参（走 `insertSlotLoads`），一个寄存器值的作用域不会
越过它所在的 body。所以规则 A／B 下锚点与组员处在同一迭代层次，`hasCycleWithinDrive(def)` 的真假不
改变共享的正确性——它只可能影响代价，而迭代次数相同使代价也相同。

这条守卫必须有自己的负钉子：**def 在容器 body 内、user 也在容器 body 内时走规则 A（锚点是 user，
不是容器）**；一个把这两种情况混在一起、对容器内 def 也挂容器锚点的实现，会在第二次迭代读到上一轮的
值。

## 7. 复用形状与可用的对照

三级规则里，“证明与谁共用”是策略，“怎么铺”是引擎。落地后的分工：

- 策略按 source 分，写在 `BodyPrologue` 内：`register_value`（`emitSpills`）、`resume_value`
  （`serveGroupedYieldReads`／`serveDirectYieldReads`）与 `call_result`（`serveCallResultReads`）各有
  自己的 collect，共用 `groupReaders`／`preheaderFor`（位置判据差异见 §9，守卫本身见 §6），**没有**
  合并成一个内部 `switch (source)` 的大函数。段入口锚点退役后，“多 reader 用哪个锚点”只剩这一组
  判据（§10 第 9 步）。
- 引擎抽一份：`ReaderGroup`/`ReaderGroups`（组表 ＋ `totalMembers`/`firstGroup`）、每锚点一条 load ＋
  全组 `redirectRead`，由 `installGroupedLoads` 统一发射并返回 `LoadSummary`；每个调用方打印自己的
  计数行（`register-value-load`／`resume-value-load`／`call-result-load`），因为事件名必须是 `log` 调用处的字面量，
  `check-log-schema.py` 只认字面格式串。`redirectRead` 的 `alwaysAssert` 就是“每个组员的重定向真的
  落到了引用”那条断言。帧槽来源的 collect 仍各自做，形参从 `insertSlotLoads` 进入；两边共用
  `groupByBody`／`preheaderFor`／`installGroupedLoads`，差异只在可用性模型。
- 复用 `loads_before`／`redirectRead`／`assertSplicesLaid` 一行都没新加机制。锚点必须是
  `emission_order.order` 里的指令（规则 A 的锚点是 reader，规则 B 的是容器，两者都在）；若将来引入
  “pass 自建指令当锚点”，`assertSplicesLaid` 与 `emitLoadsFor` 的假设会被打破，需要重新设计。

**图上的新增查询**：`SuspensionGraph.anchorReachesInSegment`，实现就是
`classifyReadToRead(pos_of, anchor, reader).crossing == .none`（两侧都是读，起点取锚点本身、不剪回边），
不新增分析。它必须是一个命名查询而不是 `isSameSegment`：后者答的是“两条读能不能同段”（对称，且
第二个方向指“reader 能不能回到锚点”），而 load 只站在锚点这一侧。

## 8. 读数与门

第一步只加读数、不动发射，才能把“优化发生了”和“漏了一个 use”分开；这一步先单独落地，后续两级
各自带读数与钉子。

**事件**：`register-value-load: def=… anchor=… anchor_kind=… uses=… loads=…` 与
`resume-value-load: …`（同形），per-def 一行，只在至少一条 load 时打印（缺行即零，与现有 placement
事件同约定）。`anchor_kind` 是闭集：`def_reader`（per-reader 回退）／`continuation`（写点在续点的
per-reader 回退）／`body_first`（规则 A）／`cycle_container`（规则 B）／`branch`（条件分支）／`delivery`
（交付恢复点）；`entry` 与 `cleanup_entry` 是形参与单写槽两类 hoist 的锚点，由各自的插入路径产出。
直接存储的入口锚点已退役。回退形态也要报——否则“没共享”与“没读数”分不开。一个 def 的 load 分处多个锚点时，
这一行报最早的那条（按发射位置）。第三个存储是同形的 `call-result-load`（call result 的读回，三个
挡位都报），同一个定义只出现在属于它的那一行。同步面：
`work/tools/gates/check-log-schema.py` 的 `EVENTS` 与 `FIELD_KEYS`、`docs/failure-handling.md` 的
诊断行清单。

**口径**：每个 def 的 `uses/loads` 比值，聚合到语料级；这是唯一的收益观测面。
`register-value-placement` 数的是**放置**不是 load，不能拿来当验收。语料合计是**分析次数**口径
（批量 unit 会共享泛型实例），跨语料规模不可直接相减；判据是同一 case 集与 unit 组成的配对读数。

**门**：`work/tools/gates/check-register-value-load.py`（挂 `work/gates.sh` 的
`register-value-load`），形状照 `check-param-load.py`：读七个 pin 的 pre-opt IR ＋
`register-value-load` 计数行，保留它踩出来的两条要求（每条 frame-slot load 的结果必须被读；静态 load 数与计数行精确
相等），再加“`anchor` 在 `def` 之后”（位置判据，两个字段都是指令号，所以这条就是 `anchor > def`）
与每个 pin 的 `(uses, loads, anchor_kind)` 与落点（reader／preheader）。`sweep-gate-teeth.sh` 有两条
red-path 案例：删掉计数行，以及给 IR 里该槽补一条 load。

**钉子**（正反成对，文件名 `tests/zfn-register-value-load-*`）：

1. 同一 body、锚点与组员之间无挂起点的两个 crossing user → 1 条（`body_first`）；
2. 两个 use 之间夹 `@yield` → **保持 2 条**（§6.1 进入点守卫，这是错码线）；
3. 两个 use 之间夹 `zcall` → **保持 2 条**（同一个守卫；`zcall` 的续点也是 drive 入口）；
4. use 分散在两个 `if` 臂 → 保持 2 条（规则 A／B 都不覆盖，作为“不硬凑共享”的反向钉）；
5. 循环内两个 use、def 在环外 → 1 条 `cycle_container`（规则 B 的 preheader）；
6. def 在容器 body 内、use 也在容器 body 内 → 锚点仍是组内最早 reader，**不挂容器锚点**（§6.2 位置
   守卫的负钉子：挂到容器上会在第二次迭代读到上一轮的值）；
7. 每个组员的 `redirectRead` 必须替换到引用（`alwaysAssert` 已内置），门再断言每条 load 都有使用者。

`resume_value` 的两个钉子：同一续点后的两个 use 共享一条 load（`body_first`）；两个 use 分居两个
yield 两侧 → 各一条（`continuation`）；第三个钉子取“loop 内两个 use、yield 在环外”→ 1 条 `cycle_container`。
`yield_direct` 半边也走同一套 `groupReaders`（见 §9）。

“def 在容器内、user 在容器之外”这一形状**构造不出来**：AIR 操作数只能引用更早铺下的指令，body 的
指令连续，寄存器值的作用域不离开它的 body。位置判据因此没有自己的红例；同侧由第 6 条钉子钉住。

**收口**（`docs/maintenance.md` §1.4 的“改放置判据”档）：全量 `run-tests` ＋ `run-reject` ＋
`run-unit` ＋ `gates`，逐项对照 `alloc-placement`／`register-value-placement`／`locals-placement`／
`frame-bytes` 读数（同语料配对读数：全项 Δ0），收口前补 ReleaseSafe／ReleaseFast。

## 9. 三个 source 的判据差异

| | `register_value` | `resume_value` | `call_result` |
|---|---|---|---|
| 存储由谁写 | `BodyPrologue.emitSpills` 在 def 的发射点发 `store`（`store_by_def`） | slot 半边：`Emitter.emitYield` 在 continuation label 之后发 `payload load → slot store`（`emitYieldResumeSave`）；direct 半边：driver 写 `.resuming` 载荷 | callee 在 `ret` 处通过调用时传入的结果指针写（`Emitter.callResultLocation`） |
| 每 drive 写几次 | def 在环内则每轮一次 | 每 drive 一次（该 yield 被驱动时） | 每次调用一次，`.direct` 的 loop-switch 槽还会被重入重写 |
| 锚点约束 | store 支配锚点（§6.2）＋ 锚点→组员无挂起点（§6.1） | 两个半边同左（direct 的 `.none` 判据保证读了 payload 的 reader 都在同一段） | `.stack` 与 `.frame`：分组引擎（§6.1 ＋ §6.2 的 `def_node` 界）；`.direct`：同一 case body 内及被它支配的 block/父体共享，不能提到环前 |
| 与形参的关系 | 写点在 body 内，形参在 body 前 | 落槽半边写点在 drive 入口，**与形参同形** | 写点在 callee 里、续点之前，**与形参同形** |
| 是否可共用引擎 | 是 | 是 | 是：`.stack`／`.frame` 走 `groupReaders`（`installGroupedLoads`），`.direct` 走 `groupByBody`，交付挂起用 `anchorReachesInSegmentDelivered` |

`resume_value` 的 slot 指针由 `serveYieldReads` 每 yield 发一次（`yield_frame` 分支），分组只是把
「每个 reader 一条 load」换成「每个组一条 load」，指针仍复用。落地的形状是：`yield_frame` 走
`serveGroupedYieldReads`，与 `emitSpills` 共用 `groupReaders`／`preheaderFor` 与 `isEmittedRead`
这个 reader 过滤；`serveReads` 继续服务容器与调用结果。同段 reader 不再付槽 load：save 自己已经
`payload load → slot store`，与 save 同段、且在 yield 之后发射的 reader 直接拿那条 payload load
（`PlanTables.yield_save_readers`，由 `Emitter.emitYieldResumeSave` 在发出 save 时重定向）；只有
跨下一个挂起点的 reader 才进槽分组。事件 `uses` 数全部 reader，`loads` 只数槽 load。

`yield_direct` 半边（`resume-value-load`，`serveDirectYieldReads`）与 `yield_frame` 走同一套分组：存储是
每次 dispatch 重写的 `.resuming` payload，`zInstResultStaysInSegment` 保证每个 reader 都在 driver 为
它写的那一段里，所以锚点取该段的 reader 或环容器 preheader——覆盖 reader 的最早 anchor（`body_first`，
同 body 或被它支配的 block/父体都算）、drive 内重复的组取环容器（`cycle_container`）、没有覆盖锚点时每
reader 一条（`def_reader`）。`def_node` 是 `@yield` 的
位置，yield 结束循环体时容器早于它、preheader 被拒（payload 每次 dispatch 重写，环外的 load 会读到
上一次的值），per-reader 在这种形状是强制的。原“多 reader 用续点段段入口、单 reader 锚自己”的
`directAnchor`／`segmentEntryServing` 已退役：同 body 的最早 reader 是更晚的共同支配点；没有已有支配
reader 的兄弟 body 之间没有可省的**合成**共同支配点（`closed-issues.md` 的兄弟臂判词），有则沿用它的
load。读数见 `perf-baseline.md` §2.43。

`call_result` 的三挡位（`serveCallResultReads`，事件 `call-result-load`）共用一套读回分组：`.stack`
的存储是 caller 的 entry-zone alloca，读全在交付的那一段内，`.frame` 的存储是 `call_result` 帧槽、读
跨挂起，两者都走 `groupReaders` ＋ `preheaderFor`（覆盖 reader 的最早 anchor／环容器 preheader／
没有覆盖锚点时每 reader 一条）。`.direct` 的存储是
`switch_dispatch` 的 loop-switch 槽——它既是 callee 的交付目的地，又是环的操作数槽，`switch_dispatch`
在重入时把下一个操作数写进去，而重入是**回边不是挂起点**，`crossesSuspend` 看不见，所以这一挡位的
load 不能提到环前；但同一个 case body 的成员按发射序执行，重入会先重跑最早 reader 及其 load，因此
同 body（及被它支配的 block/父体）复用一条，别的挂起点仍分开。直投给 `ret`／容器／store 目的地的三个形状没有这个 pass 的
load（`PlanTables.CallResultTarget`），不在本节射程内；值容器的读者归 `serveValueContainerReads`。

## 10. 落地形状（每步一个提交，规则在 maintenance.md §1.2.9）

> 本节是按落地顺序保留的记录；每一步描述当时落地的形状。当前规则与最新读数以 `maintenance.md`
> §1.2.9 与 `perf-baseline.md` 的后续小节为准（`segmentEntryServing`／`directAnchor` 已退役，
> `.direct` 的 per-reader 与 `yield_direct` 不分组都已被后续步骤取代）。

1. **读数**：`register-value-load` 事件（per def 一行，`anchor_kind` 闭集；当时名 `spill-load`）＋ 门
   `register-value-load`（`work/tools/gates/check-register-value-load.py`；当时名 `spill-load`）＋ 六个
   register value 钉子。零语义改动，语料读数进
   `perf-baseline.md` §2.36。
2. **规则 A**（`register_value`）：`SlotLoads.groupReaders` 按 body 分组，锚点取组内最早 reader；
   新增单向查询 `SuspensionGraph.anchorReachesInSegment`（带单测）。频率中性，`frame-bytes` Δ0。
3. **规则 A**（`resume_value`）：`BodyPrologue.serveGroupedYieldReads` 复用同一引擎，`yield_frame`
   半边分组、`yield_direct` 半边保持 per-reader（§9）；未共享锚点报 `continuation`。三个钉子。
4. **规则 B**：`SlotLoads.preheaderFor`（三条证明 ＋ 位置守卫 ＋ 入口守卫），把重复组的锚点换成
   最外层环容器。
5. **direct 半边**（后补，条目关闭时落地）：`serveDirectYieldReads` ＋ `payload-load` ＋ 门
   `payload-load` 与两个钉子。锚点是续点段的段入口（`SuspensionGraph.resumedSegmentEntry`），读数
   28 uses → 23 loads。
6. **收口**：`maintenance.md` §1.2.9（规则与同步点）、`glossary.md` 的 `spill`／yield 恢复值放置行、
   `perf-baseline.md` §2.37／§2.38（配对读数）、`open-issues.md` 清条目。配对读数：`uses/loads`
   1.000 → 1.087（槽）与 1.000 → 1.217（payload），四条放置读数与帧字节逐项 Δ0。
7. **call result 的读回**（条目关闭时落地）：先加 `call-result-load` 事件与门
   `call-result-load`（三个 pin，零语义改动），再按挡位共享：`.stack` 复用
   `segmentEntryServing`（原 `payloadSegmentEntry` 改名，两处共用）、`.frame` 复用 `groupReaders`、
   `.direct` 保持 per-reader 并把重入的理由写进注释。读数 474 → 337 loads（`uses/loads` 1.000 →
   1.407），`spill-load`／`payload-load` 逐项不变，帧字节只随三个新 pin 增加。
8. **单 reader 的锚点**（补正）：两个 direct 半边的锚点选择收进 `BodyPrologue.directAnchor`——单 reader
   锚它自己（`def_reader`），多 reader 才用段入口（`segment_entry`），并保留“reader 在定义之后”的守卫。
   `loads` 一条不变，157 个 call-result def 与 18 个 payload def 的 `anchor_kind` 从 `segment_entry`
   移到 `def_reader`（`perf-baseline.md` §2.40）；两个门各加一个“单 reader 在条件臂内”的 pin，断言
   `def_reader` 且 load 落在分支之后的 block 内。
9. **两个 direct 半边并入分组引擎**（本条关闭时落地）：`serveDirectYieldReads` 与
   `serveCallResultReads` 的 `.stack` 分支改调 `groupReaders`，`directAnchor`／`segmentEntryServing`／
   `LoadAnchorKind.segment_entry` 与 `SuspensionGraph.resumedSegmentEntry` 退役；`preheaderFor` 的单根
   判据换成 `SuspensionGraph.driveRootsAtOrBefore`（每个根都在容器之前即可），否则 `zcall` 续点与发起
   它的 entry 同时可达会让所有“call 之后的环”都拿不到 preheader。形参 `classify` 此后也不再单独
   持有单根查询：`DriveRootSet`／`driveRootSet` 的最后一个消费者就是它，两处统一后该查询一并删除，
   两个半边对同一棵环给出同一个 `cycle_container`。验收：同 body 两读 `body_first (2,1)`、
   兄弟臂 `(2,2)`、环内单 reader `cycle_container (1,1)`；语料 `call-result-load` 的 load 338 → 437（同
   739 例，兄弟臂每条各付一条），`payload-load` 24 → 28，`spill-load` 逐项不变，`frame-bytes` 只随两
   个新钉增加（`perf-baseline.md` §2.43）。
10. **save 段的 payload load 复用**：`BodyPrologue.serveGroupedYieldReads` 把与 save 同段、且在
   yield 之后发射的 reader 记进 `PlanTables.yield_save_readers`，`Emitter.emitYieldResumeSave` 发出
   payload load 后把它们指过去；跨下一个挂起点的 reader 仍走槽分组。事件 `uses` 数全部 reader，
   `loads` 只数槽 load；`frame-yield-between` 的钉从 `(2,2)` 变为 `(2,1)`。
11. **entry 回退吸收全部普通组**：`SlotLoads.insertSlotLoads` 在任一组拒绝 preheader、落下 entry
   load 后，把其余所有普通组（已取到容器 preheader 的也包括）并入该 load：`at_entry` 的可用性证明
   覆盖它们，再铺一条只会把同一个值读两次。一个形参因此只剩一条 load，normal defer／环前 reader
   不再各铺一条；`zfn-param-cleanup-multi-root` 的 `uses=5 loads=2` 变为 `(5,1)`。
12. **非 reader 锚点沿属主链到达**：`mergeBranchGroups` 沿 `parentBody` 上溯整条属主链，穿过
   `block`／`loop`／case body，遇 cleanup body 截止（cancel arm 是独立域）；条件臂里的 read 因此
   不再需要臂体直接是 `then_body`。`zfn-param-two-loops-skippable` 与
   `zfn-call-result-load-two-loops-skippable` 从每个环一条 load 变为分支前一条（`anchor_kind=branch`）；
   `zfn-call-result-load-labeled-block-break` 仍是 `delivery`；`@yield` 后接 `switch` 的
   `zfn-resume-value-load-direct-switch` 也由恢复点服务（`delivery`）。`mergeForwardGroups` 的目标
   同时从“创建更早的组”放宽到任意锚点更早的组（判据仍是严格更早）。

## 11. 早期信号的实测结论

- **信号 1**（同 body 两 user 在语料里找不到）：语料里有（`body_first` 22 组、`cycle_container` 3 组），
  且用户的裁定是“语料盈利与否不是权威判据”：理论上存在收益且 ROI 不低就做。信号 1 因此不作为
  否决条件，只作为“收益有多大”的读数。
- **信号 2**（`frame-bytes` 或放置计数变化）：未发生；同一语料、同一 unit 组成的配对读数逐项 Δ0
  （§2.37）。
- **信号 3**（`loads_before` 需要“锚点不在发射序里”的新形状）：未发生。锚点只有两类：reader 与容器
  指令，两者都在 `emission_order.order` 里。
- **信号 4**（锚点与组员之间夹挂起点仍共享，或对容器内 def 挂容器锚点）：钉子 2（`@yield`／`zcall`
  夹在中间）与 5（容器内 def）守住，门里各有一条精确计数。
- **信号 5**（同 body crossing user 大多成对跨挂起点）：语料里同段共享 23 组、跨挂起点必须拆开的
  两组（两条 `*_between` 钉子），所以规则 A 的收益不是零。

## 12. cleanup body 的帧槽 reader：单写槽与 `value_container` 都已接入

cleanup body 由 cancel arm 进入，不在共享图的射程内：现有图没有 cancel 边，`anchorDominatesReader`
对 cleanup reader 按不同域拒绝，所以“把 cleanup 读并入写点所在的组”永远不成立——两条插入路径改成
按 cleanup 域先拆再各自回答（`SlotLoads.partitionReaders` + `appendCleanupGroup`）。

单写点来源的答案不需要 overlay 图，只需要普通域的一条位置查询：槽的唯一写点支配 body 克隆自的那个
`z_call` 站点（`EmissionOrder.cleanupSite`），于是 cancel 时槽里一定是本 drive 的值，一条 load 挂在
cleanup 首成员即可服务 body 内全部 reader（含 `if` 两臂与 body 内循环）。`CleanupProof` 把这条证明
和形参的 `unconditional` 放在同一个枚举里：`register_value` 与 `call_result` 的 `.stack`／`.frame`
挡位用 `write_dominates_site`，`resume_value` 是 `none`（zfn 不能混用 `zcall` 与 `@yield`，cleanup
reader 不可构造）。读数：`cancel-cleanup-spill-arm-reads` 与 `cancel-cleanup-call-result-arm-reads`
的 `loads` 各 4→3（一个 body 的两条臂共读首成员一条），`cancel-cleanup-call-result-inner-loop` 静态
不变、但 cleanup 那条 load 从环体移到 entry（每次任务 4 次执行变 1 次）。

`value_container` 的槽是“每路径单写、多个静态投递点”，不能套单写点的支配查询：cleanup body
没有挂起点，且每 task 至多进入一次，只要 `SlotWrite.deliveries` 里没有任何投递落在 cleanup body
内，槽从 entry 到每个 reader 之间就不会改变，一条 entry load 即可服务两臂与 body 内环
（`CleanupProof.deliveries_outside_cleanup`）。cleanup 体内有投递时 proof 拒绝，退回 body 分组。
读数：`cancel-cleanup-value-container-two-reads` 的 cleanup 两臂 `(4,3)`，反例
`cancel-cleanup-value-container-inner-delivery` 的 cancel/normal clone 各 `(2,2)`。规则在
`maintenance.md` §1.2.9 与源码注释；读数在 `perf-baseline.md` §2.57；`alloc` 多 store 的判词仍在
`closed-issues.md`。

## 13. 与 `open-issues.md` 的关系

本条目的症状、机理与验收在本文；`open-issues.md` 曾有它的入口锚点。规则已落进
`docs/maintenance.md` §1.2.9、`glossary.md` 的 `spill` 行与 `src/z_lowering/BodyPrologue.zig` /
`src/z_lowering/SuspensionGraph.zig` 的注释，读数在 `perf-baseline.md` §2.36／§2.37／§2.39／§2.43，
入口锚点随之关闭。机制叙述留在本文（本文随当前树更新，不是冻结快照）。
