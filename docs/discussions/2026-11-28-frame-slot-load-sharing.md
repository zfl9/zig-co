# 帧槽 load 共享：把 per-reader load 收成 per-group load

> 记录日期 2026-11-28。对象是 `src/z_lowering/` 的 `BodyPrologue.emitSpills`／`ParamReaders`、
> `SuspensionGraph.isSameSegment`／`hasCycleWithinDrive`／`driveRootSet`、`SpliceTables.LoadsBefore`、
> `Emitter.emitLoadsFor`。**设计记录，不作判据**：落地后机制进源码注释，规则进 `docs/maintenance.md`，
> 读数进 `docs/perf-baseline.md`；现行规则以 `z-spec.md` 与源码注释为准。
>
> 相关：`docs/discussions/2026-11-09-param-load-placement-on-the-cfg.md`（形参 load 的四态放置，
> 本文复用其判据与发射骨架）、`docs/discussions/2026-11-04-placement-family.md`（放置家族与计数形）、
> `docs/failure-handling.md`（`spill-load` 事件要加进诊断行清单）、
> `work/tools/gates/check-zfn-param-load.py`（新门 `check-spill-load.py` 的形状模板）。

## 1. 结论摘要

- **优化缺口不是缺陷**：跨挂起的 register value 目前按“每个需要 load 的 crossing user 一条 frame
  load”落，同一 segment 内 N 个 use ＝ N 条 load。这个数是可观测的、线性于 use 数的缺口。
- **后端不能代劳**：zfn ABI 的三个隐藏指针（task／frame／result）指向同一块分配的三个区间，ABI
  **刻意不声明 `noalias`**（理由在 `EmittedBody.assertHiddenRegionsStayTyped` 的 doc），且相邻 use 之间
  常隔 `zcall`、cancel 门、`zspawn` 这类调用与 store。多读一次帧槽 LLVM 既不能证明同址也不能跨调用
  保活，所以共享必须由 pass 自己做，不能指望 GVN。
- **形参是特例**：`ParamReaders` 的四态放置（reader／cleanup entry／容器 preheader／序言）已经证明
  这套“按执行位置分组、每组一条 load、组内全部重定向”是可行的。spill 路径与它的差别不在发射能力
  （两者共用 `LoadsBefore`／`redirectRead`／`assertSplicesLaid`），而在**分组判据**：形参槽在 body
  跑第一句之前就由调用者写好，spill 槽的写点在 body 内部。后者并不比前者难：槽的地址从不出现在
  AIR 操作数里，所以没有指针别名、逃逸或“第二个写者”的形状，见 §6.0。
- **判据比条目里写的多一条**：`@yield`／`zcall` 的续点是 drive 的**重新进入点**，挂在锚点上的 load 在
  resume 驱动里不执行，所以“组员必须能从锚点一次到达而不穿挂起点”是硬条件，不是优化。条目里“两个 use
  之间夹 `@yield`／`zcall` 保持 2 条”这句话因此是**正确性**要求，不仅是保守选择（见 §6.1）。
- 本次落 **两级规则**（同体分组、容器 preheader），两级都只在“能证明”的分组上共享，证明不出来一律
  回退到 per-user load。回退是恒等变换，不是次优解。
- 覆盖面：本次把 `register_value` 与 `resume_value` 两个帧槽来源一起纳入（用户裁定 2026-11-28）。
  `alloc`／`call_result`／`value_container` 三个来源不做，判词与重开判据在 `docs/closed-issues.md`。

## 2. 现状与机理

- `SpillAnalysis.analyze` 只回答“这个 def 要不要帧槽”，不记录 load 的锚点。
- `BodyPrologue.emitSpills` 为每个 spill def 在序言发一次 field pointer、在 def 的发射点发一次
  `store`（`store_by_def`），然后遍历 users：对每个 `liveAcrossSuspend` 为真的 user 调
  `loadRedirect`，后者 `appendLoad` 并以**该 user**为键登记进 `loads_before`。
- `Emitter.emitLoadsFor` 在 user 之前发出登记给它的 load。于是同一 segment 内 N 个需要 load 的
  crossing user 就是 N 条 load；循环体里的一条 user 每轮执行，load 也每轮执行。
- users index 对一条指令内重复出现的同一个 def 只算一个 user，所以 `x + x` 是 1 条 load、2 次使用，
  不是 2 条 load。**收益只来自跨不同 user 的共享**，验收时不要拿 `x + x` 当正例。
- `ParamReaders` 是现成的对照：它按 cleanup entry／cycle preheader／prologue 分组，每组一条 load，
  `redirectRead` 全组 reader，并由 `redirectUses`／`auditUses` 证明没有漏掉的 use。

## 3. 三个单位与唯一不变量

三个单位各答一件事，不能互换：

| 单位 | 查询 | 回答 |
|---|---|---|
| segment | `SuspensionGraph.isSameSegment`（`classifyReadToRead`） | 两条**读**之间有没有挂起点：决定两个 use 能不能共用一条 load |
| drive | `hasCycleWithinDrive`／`driveRootSet` | 同一个 drive 内会不会重复执行：决定 load 放这里会不会每轮多付 |
| store 支配 | 无现成查询，本次只用 body 内成员序 | 载荷有没有可能读到“还没写”或“上一轮写的”字节 |

整个改动的全部正确性内容只有一句：

> **每条共享 load 的锚点，从 def 的 `store` 出发到被服务的每一个 use 都必须经过，且经过的次数不多于
> 把这一组拆成 per-user load 时的次数。**

“经过”由发射序给出（`EmissionOrder.order`／`body_of`／`next_in_body`：同一 body 的成员按发射序执行，
容器子体夹在中间但不会让某个成员被跳过）；“次数”由 `hasCycleWithinDrive` 与 def 所在的环上下文给出。

注意 `isSameSegment` 与 `classifySuspendCrossing` 的分工：前者两侧都是读，起点是本读、不剪回边；
后者以**定义**为锚点，live range 从挂起点的续点开始。选锚点时问的是前者，不要拿后者当“两个 use 同
segment”的判据。

## 4. 与形参路径的三处本质差别

1. **cleanup entry 不能抄**。形参在 cleanup body 入口的 load 安全，是因为槽在 body 跑第一句之前已经
   被调用者写好。spill 槽不是：cancel arm 进入 cleanup 时 def 很可能从未执行，入口那条 load 读到的是
   未写的帧字节。而且共享的 `SuspensionGraph` **故意没有 cancel arm → cleanup body 的边**
   （`classifySuspendCrossing` 的 `reachable=false` 一档就靠这个），给它补边会翻转 spill 判据。所以
   cleanup 体里的 spill user 保持 per-user load，作为**判据缺失**记录（不做理由见 §12）。
2. **def 侧多一条约束**。形参只需问 reader 侧的频率；spill 还要问 def 侧：锚点必须与 def 处在同一个
   环上下文里。反例：def 在循环体内、use 在循环之后 —— store 在环里，锚点若被提到 preheader 或任何
   “读之前”的位置，读到的是上一轮或未初始化的字节。所以“锚点比 store 靠后”不够，还要“锚点不在 store
   的外层”。
3. **可以整段借用的**：`hasCycleWithinDrive`、`cycleContainer`、`firstBodyMember`，以及
   `Emitter.emitLoadsFor` 的落点顺序（挂起点自己的发射器先写 continuation label，下一个成员的
   `loads_before` 在其后发出——preheader load 与 cleanup entry load 的正确性都建立在这条顺序上）。

## 5. 分组规则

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

- `driveRootSet` 单根，容器在该根之后（判据同形参：严格不等式 `container_node < root_node`）；
- **def 在容器之外**（§6.2 的位置守卫：容器在 def 之前即拒绝，若 def 本就在容器 body 内则这些
  user 属规则 A，不归这里）；
- **锚点到组员无挂起点**（同规则 A 的第一条守卫，容器到组员）。

则锚点取最外层 cycle 容器（`loads_before[container]`）。多根／根在容器内／同容器 root 不一致／def
在容器内 → 回退规则 A（若组内还有非环 user）或 per-user load。

规则 B 是唯一会改变执行频率的一级，也是收益的主要来源（省掉“不进入该 cycle 的 drive”的序言 load，
与形参同源）。

**锚点的频率不得变差**（代价判据，不是正确性判据）：锚点每轮执行、而某个组员只执行一次时，共享把
一次 load 换成了多次。这条在规则 B 上成立的理由是位置而不是频率：锚点是容器、组员在容器 body 内，
两者的迭代次数由同一个容器决定；规则 A 同理（锚点与组员同一个 body）。它的作用是给规则扩展设一道
栅：任何新锚点都必须先回答“它的迭代次数是否不多于每个被服务的 user”，而本轮的两种规则不需要这道
检查（证明形式见 §6.2）。

### 规则 C —— 分支汇合的共同支配点：不做

user 分散在不同臂时，需要“发射前的指令级支配”才能选出共同支配点。今天唯一的支配信息是
`EmittedBody.dominatorIntervals`，它建在**发射后**的 block 图上，发射前拿不到；另建一套指令级支配
是本次最大的一块新分析，而规则 A 已经吃掉“同体”这一最常见形状。判词与重开判据在
`docs/closed-issues.md`。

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
内外被读的只有 `var`（`alloc`，走 promotion）与形参（走 `ParamReaders`），一个寄存器值的作用域不会
越过它所在的 body。所以规则 A／B 下锚点与组员处在同一迭代层次，`hasCycleWithinDrive(def)` 的真假不
改变共享的正确性——它只可能影响代价，而迭代次数相同使代价也相同。

这条守卫必须有自己的负钉子：**def 在容器 body 内、user 也在容器 body 内时走规则 A（锚点是 user，
不是容器）**；一个把这两种情况混在一起、对容器内 def 也挂容器锚点的实现，会在第二次迭代读到上一轮的
值。

## 7. 复用顺序与可用的对照

三级规则里，“证明与谁共用”是策略，“怎么铺”是引擎。落点建议：

- 策略按 source 分，写在 `BodyPrologue` 内：`register_value` 与 `resume_value` 各有自己的 collect 与
  位置守卫（两者的判据差异见 §9，守卫本身见 §6），**不合并成一个内部 `switch (source)` 的大函数**。
- 引擎抽一份（`Group` 表 ＋ 每锚点一条 load ＋ 全组 `redirectRead` ＋ 每锚点审计行 ＋ 每个组员
  断言），`ParamReaders` 与新的 spill 分组共用。`ParamReaders` 的 cleanup／cycle 分类**不进**引擎：
  它回答的“reader 的执行上下文”两种 source 的证据不同。
- 复用 `loads_before`／`redirectRead`／`assertSplicesLaid` 一行都不新加机制。锚点必须是
  `emission_order.order` 里的指令（规则 A 的锚点是 user，规则 B 的是容器，两者都在）；若将来引入
  “pass 自建指令当锚点”，`assertSplicesLaid` 与 `emitLoadsFor` 的假设会被打破，需要重新设计。

**图上的新增查询**：`SuspensionGraph` 需要一个单向判据“从 `anchor` 到 `user` 的每条路径都不经过挂起点”，
实现上就是 `classifyReadToRead(pos_of, anchor, user).crossing == .none`（两侧都是读，起点取 `anchor` 本身、
不剪回边），**不需要新分析**；但它必须是一个命名查询（例如 `anchorReachesInSegment`），因为
`isSameSegment` 的对称语义不是这个问题 —— 直接拿 `isSameSegment` 会把“user 在锚点之前”和“只有反向
无挂起点”两种形状读成可服务。

## 8. 读数与门（先读数，后优化）

顺序不可换：先只加读数、不动发射，才能把“优化发生了”和“漏了一个 use”分开。

**事件**：`spill-load: def=… anchor=… anchor_kind=… uses=… loads=…`，per-def 一行，只在至少一条
load 时打印（缺行即零，与现有 placement 事件同约定）。`anchor_kind` 取闭集
`def_reader`（per-user 回退）／`body_first`（规则 A）／`container`（规则 B）／`continuation`
（`resume_value` 的续点锚），回退形态也要报——否则“没共享”与“没读数”分不开。需要同步：
`work/tools/gates/check-log-schema.py` 的 `EVENTS` 与 `FIELD_KEYS`、`docs/failure-handling.md` 的
诊断行清单。

**口径**：每个 def 的 `uses/loads` 比值，聚合到语料级；这是唯一的收益观测面。
`register-value-placement` 数的是**放置**不是 load，不能拿来当验收。

**门**：新建 `work/tools/gates/check-spill-load.py`（挂 `work/gates.sh`），形状照
`check-zfn-param-load.py`：读 pre-opt IR ＋ 读 `spill-load` 计数行，并保留它已经踩出来的两条要求 ——
每条 spill load 的结果必须被读（死 load 即红）、同一锚点上的 load 数精确。`sweep-gate-teeth.sh` 加一个
red-path 案例（它覆盖能注入输入的源-reading 门，新门正在其中）。

**钉子**（正反成对）：

1. 同一 body、锚点与组员之间无挂起点的两个 crossing user → 现状 2 条，规则 A 之后 1 条；
2. 两个 use 之间夹 `@yield`／`zcall`（同 body）→ **保持 2 条**（§6.1 进入点守卫，这是错码线）；
3. use 分散在两个 `if` 臂 → 保持 2 条（规则 A／B 都不覆盖，作为“不硬凑共享”的反向钉）；
4. 循环内一个 use、每轮一遍 → 保持 1 条（防把它提到环外或拆成多条）；
5. def 在容器 body 内、use 也在容器 body 内 → 走规则 A 的 user 锚点，**不挂容器锚点**（§6.2 位置守卫
   的负钉子：挂到容器上会在第二次迭代读到上一轮的值）；
6. def 在容器内、user 在容器之外（能走到容器 join 的形状）→ 不得挂容器锚点（同一守卫的另一侧）；
7. 每个组员的 `redirectRead` 必须替换到引用（`alwaysAssert` 已内置），门再断言每条 load 都有使用者。

`resume_value` 纳入后追加：resume save 是 `Emitter.emitYield` 在 continuation label 之后发的
`payload load → slot store`（`emitYieldResumeSave`），所以它的写点是**续点**，“store 支配锚点”由构造
直接成立（每 drive 一次），§6.2 的位置判据对它没有可失败的形状；§6.1 仍然适用——组员必须与紧邻的
那个 yield 处在同一段。钉子取“同一续点后的两个 use 共享一条 load”与“两个 use 分居两个 yield
两侧 → 各一条”。

**收口**（`docs/maintenance.md` §1.4 的“改放置判据”档）：全量 `run-tests` ＋ `run-reject` ＋
`run-unit` ＋ `gates`，逐项对照 `alloc-placement`／`register-value-placement`／`locals-placement`／
`frame-bytes` 读数（预期 Δ0；若变了要解释），收口前补 ReleaseSafe／ReleaseFast。

## 9. 两个 source 的判据差异

| | `register_value`（本次） | `resume_value`（本次一起纳入） |
|---|---|---|
| 槽由谁写 | `BodyPrologue.emitSpills` 在 def 的发射点发 `store`（`store_by_def`） | `Emitter.emitYield` 在 continuation label 之后发 `payload load → slot store`（`emitYieldResumeSave`） |
| 每 drive 写几次 | def 在环内则每轮一次 | 每 drive 一次（该 yield 被驱动时） |
| 锚点约束 | store 支配锚点（§6.2）＋ 锚点→组员无挂起点（§6.1） | 写点在续点，§6.2 由构造成立；§6.1 仍适用 |
| 与形参的关系 | 写点在 body 内，形参在 body 前 | 写点在 drive 入口，**与形参同形** |
| 是否可共用引擎 | 是 | 是 |

`resume_value` 的 slot 指针目前由 `placeYieldReads` 每 yield 发一次（`yield_frame` 分支）；共享 load
需要一条**跨 use 复用**的 slot 指针，而不是每个 reader 一条。这是本次唯一需要扩展现有 `placeReads`
调用形状的地方 —— `placeReads` 现在按 source 走两条路径（`.slot` / `.single`），共享落地后 `.slot`
一侧要能接受“一组 use 共用一条 load”，不是每个 use 一条。

## 10. 推进顺序（每步可独立停在绿色状态）

1. **读数**：`spill-load` 事件 ＋ 聚合口径 ＋ 现有语料上的基线（多少 def、多少 uses、多少 loads，
   以及其中多少组的锚点与组员之间有挂起点而必须拆开）。零语义改动。
2. **规则 A**（`register_value`）：同体分组。频率中性，正／负钉子 ＋ 门 pin。落完重测四条放置读数，
   预期 `frame-bytes` Δ0。
3. **规则 A**（`resume_value`）：判据比 spill 简单（§9），复用同一引擎，验证引擎抽象站得住。
4. **规则 B**：容器 preheader ＋ 位置守卫。这一级才动执行频率，先在读数上确认“规则 A 之后还有多少
   def 是多 load 且落在环上”，再决定值不值得做。
5. **收口**：`docs/maintenance.md` 加一节（同 §1.2.8 的格式，条目名是改帧槽 load 放置）、`glossary`
   的 `spill` 行补一句 load 共享、`perf-baseline.md` 记一行读数、`open-issues.md` 清条目。

## 11. 早期信号（“做到半路发现行不通”的判据）

- **信号 1**：规则 A 的正例（同 body 两 user）在现有语料里一个都找不到。那说明“同一 segment 多
  use”不是真实形状，条目价值只落在规则 B，应重新排期而不是硬做。**第一步的读数必须先跑。**
- **信号 2**：规则 A 之后 `frame-bytes` 或任一条放置计数变化。说明锚点动到了发射序，回退。
- **信号 3**：需要给 `loads_before` 引入“锚点不在 `emission_order.order` 里”的新形状。那超出
  `assertSplicesLaid` 与 `emitLoadsFor` 的现有假设，停下来重新设计。
- **信号 4**：锚点与组员之间夹了挂起点仍被共享，或对容器 body 内的 def 挂了容器锚点。这两条都是
  错码而不是慢，所以 §8 的钉子 2 与 5 是硬门。
- **信号 5**：语料里“同 body crossing user”绝大多数成对跨挂起点。那规则 A 的收益接近零（每组只剩一条
  use），应按读数重新排期，而不是放宽 §6.1。

## 12. cleanup body 的 spill user：判据缺失（本次不做）

cleanup body 由 cancel arm 进入，不在共享图的射程内（§4 第 1 条）。给它做共享需要一条只服务放置的
overlay 图（cancel 边 ＋ 每任务至多一次的入口语义），本次不做：把 overlay 加进共享图会翻转
`classifySuspendCrossing` 的判据，而独立 overlay 又是一份与主图并行维护的控制流模型。cleanup 体里的
spill user 保持 per-user load，`spill-load` 事件据实报 `anchor_kind=def_reader` 与多 load。

## 13. 与 `open-issues.md` 的关系

本条目的症状、机理与验收在本文；`open-issues.md` 只留一个入口锚点（条目标题 ＋ 一段“现状与判据在
这里 ＋ 本次裁定”的摘要，指向本文）。落地后按 `docs/README.md` 的关闭规则处理：规则进
`docs/maintenance.md` 与源码注释，读数进 `perf-baseline.md`，机制叙述留在本文（本文随当前树更新，
不是冻结快照）。
