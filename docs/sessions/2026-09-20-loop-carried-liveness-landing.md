# 跨挂起存活判据：环回携带（loop-carried）落地 ✓

> 2026-09-20 夜 ✓（家里机器接续 ✓）｜接 `docs/sessions/2026-09-20-backstop-retirement-handoff.md` §4 ✓
> 用户裁定 ✓：走 **B —— 证明级判据** ✓，口径 = **正确 & 干净的架构和设计** ✓。

## 1. 缺陷（先证实，后修 ✓）

`net-poll-multi` 的 `stage`（AIR `alloc=6` ✓）**靠巧合通过** ✗，`reason=backstop` 是它**唯一**的理由 ✓：

| 事实 | 证据 |
|---|---|
| `alloc=6` = `stage` ✓ | post-pass AIR `%7 = store_safe(%87, <Ev,.read>)` ✓ 与日志 `alloc=6 user=7 tag=store_safe` 同 index ✓ |
| 它的真读全在**含 `@yield` 的环体**内 ✓ | `user=25 load`（`switch(stage)` ✓）、`user=50/57 store_safe` ✓ |
| walker **无锅** ✗，规则有锅 ✓ | typed 诊断 `visitor missed ref` = **0** ✓；`user=25 found=1 seg=0 asg=0` ✓ |
| 根因 ✓ | `seg_of` 是**线性位置** ✗ —— 环体第 2 次进入（**挂起之后** ✓）与第 1 次线性同段 ✗ ⇒ `later_segment` 对环回携带失明 ✗ |
| 同类第二处 ✗ | `flatCfgSpillAnalyze` 用同一线性判据 ✓（`use_seg > def_seg` ✓）⇒ 寄存器值同盲区 ✗ |

最小探针复现同构画像 ✓（今已转正为钉子 `tests/loop-carried-local.zig` ✓）。

## 2. 修法（B ✓）

* **新判据 `flatCfgUseIsLoopCarried`** ✓：use 与某个站在**同一 loop body** 内 ✓、且 use 在 order 位置**不晚于**该站 ✓ ⇒ 环回边会让"下一轮"在挂起**之后**执行它 ✓ ⇒ 必须落帧/落槽 ✓。
* **定值屏障** ✓（`flatCfgSubjectRedefinedBefore` ✓）：**同体、更早**的定值 ⇒ 该次执行在本轮重建了值 ✓ ⇒ 不算跨挂起 ✓（子体内的定值**不算** ✓ —— 可能被跳过 ✗）。
* **统一主体** ✓：`FlatLivenessSubject{ value, local }` ✓ —— 寄存器值的定值 = 它自己 ✓；局部存储的定值 = 经它的 `store/store_safe` ✓。
* **两条判据 OR** ✓：线性段比较（旧 ✓）∨ 环回携带（新 ✓）⇒ 严格更强、**不加粗** ✓（旧判据的收紧度不变 ✓）。
* 顺带更正 ✓：`flatCfgSpillAnalyze` 里 `def_seg >= station_count ⇒ continue` 的早退 **不健全** ✗（最后一站之后的定值可被环回读到 ✓）⇒ 删 ✓。
* 新增 `FlatOrderWalk.pos_of` ✓（order 位置 ✓；body 内成员相对次序保持 ✓）。
* `AllocDemote` 新增 `loop_carried` ✓（普查可见 ✓）。

## 3. 证据 ✓（本机 ✓，指纹 `0.15.2+ztask.0b64db35…` ✓）

| 项 | 结果 | 日志 |
|---|---|---|
| tests Debug | **499/499** ✓（含新钉子 ✓） | `run-tests-0920-193254` ✓ |
| reject + 七关 | **49/49** ✓ rc=0 ✓ | `run-reject-0920-193752` ✓ |
| 单测 | **58/58** ✓ | `run-unit-0920-193837.log` ✓ |
| 矩阵 + metrics | **156/156** ✓、`frame_bytes` 8072 ✓ / `actor_insts` 14109 ✓ / `actor_blocks` 4201 ✓ ⇒ **Δ0** ✓ | `run-gen-0920-194052` ✓ |
| census | 495 例有帧 / **888 帧** ✓、组和 12.0 / 均帧 15.3 ✓；`spills` 1.2 → **1.3** ✓（= 修掉的真溢出 ✓）；`locals` 4.0 ✓ 不变 ✓ | `run-tests-0920-193254` ✓ |
| reason 分布 ✓ | `later_segment` 111 ✓、**`loop_carried` 77** ✓、`backstop` 115 → **83** ✓（巧合份额缩小 ✓）、`use_shape` 70 ✓、`no_segment` 26 ✓、`station_arg` 2 ✓ | 同上 ✓ |
| ④ debug 交叉断言 ✓ | 已落地 ✓（typed 扫描命中 ⇒ Debug 构建 `std.debug.panic` ✓，release 记 log ✓）；语料 `visitor missed ref` = **0** ✓ ⇒ 零误报 ✓ | 同上 ✓ |

## 4. 残余 ✗（下一棒）

1. **步骤② 仍待做** ✗（删 raw-word 兜底 + 钳位 ✓）：`backstop` 仍占 **83** 条 ✓ —— 其中**巧合独任**的那些需先由真规则覆盖 ✓；口径 = 先禁用兜底重跑水线 ✓（本轮的钉子与 `net-poll-multi` 现由 `loop_carried` 承重 ✓，但**禁用兜底的整体验证**尚未做 ✗ —— 这是最强的一步证明 ✓）。
2. **同类第三、四处** ✗：`flatCfgMarkerReadsStayInRun` ✓ 与 `flatCfgBlockStaysOnStack` ✓ 仍用线性段比较 ✓ ⇒ 同一类盲区 ✓（标记结果槽 / 值容器槽 ✓）⇒ 宜改用同一主体化判据 ✓。
3. ReleaseFast 全量 ✗（本轮只跑 Debug ✓）。
4. 文档同步 ✓：`docs/zpass-roadmap.md` §17 ✓、`docs/zpass-perf-baseline.md` §3 ✓ 待补本轮行 ✓。

## 5. 步骤② 已落地 ✓（删兜底 ✓，`12d7ad90` ✓ 净 −38 行 ✓）

* **决定性证明** ✓：删掉 raw-word 兜底后 **499/499** ✓（含钉子 ✓）、reject **49/49** ✓ + 七关 ✓（`gaps=0` ✓ / `0 findings` ✓ / 锁步 ✓ / `stale=0` ✓）⇒ 巧合**从未承重** ✓。
* **验收（施工图 §4-③ 口径）** ✓：兜底桶 **= 0** ✓（reason 分布：`later_segment` **163** ✓、`loop_carried` **81** ✓、`use_shape` **73** ✓、`no_segment` 26 ✓、`station_arg` 2 ✓）；`visitor missed ref` **0** ✓。
* **帧字节反而变小** ✓（巧合原在**多降**本可留栈的局部 ✓）：组和 12.0 → **11.8** ✓、均帧 15.3 → **15.1** ✓、`locals` 4.0 → **3.8** ✓、`child` 2.8 ✓、padding 3.4 → 3.3 ✓（495 例 / 888 帧 ✓，`run-tests-0920-195614` ✓）。
* 保留 ✓：仅剩 `flatCfgDataHoldsRef` **交叉断言** ✓（命中 ⇒ Debug `panic` ✓；它回答的是另一个问题 ✓：**walker 漏引用** ✗）。
* 指纹 ✓：`0.15.2+ztask.82feac15…` ✓（`build-0920-194740.log` ✓）。
* 已记 ✓：矩阵 metrics（`run-gen-0920-205813` ✓）`frame_bytes` **8072** ✓（Δ0 ✓）/ `actor_insts` 14109 → **14105** ✓（−4 ✓ = 删兜底的真实 ROI ✓）/ `actor_blocks` 4201 ✓；census（`run-tests-0920-205219` ✓）496 例 / **889 帧** ✓、组和 **11.8** ✓、均帧 **15.2** ✓。
* 已收 ✓：ReleaseFast **500/500** ✓（`run-tests-0920-210055` ✓）、矩阵 metrics 已进台账 ✓（`actor_insts` **−4** ✓ / `frame_bytes` Δ0 ✓）、census 已进台账 ✓（496 例 / 889 帧 ✓）、`work/tools/census-demote-behind.py` **已退役** ✓（兜底桶归零 ⇒ 仪器已失目标 ✓，`git rm` 在 `e9f14923` ✓）。

## 6. 同类盲区收口 ✓（`f20f813b` ✓）与见证边界 ✗

* 拆分 ✓：`flatCfgStationRunsAfterUse`（**纯站测试** ✓，无屏障 ✓）＋ `flatCfgUseIsLoopCarried`（屏障包装 ✓）⇒ 无写可名的槽走保守侧 ✓。
* 三处落地 ✓：`flatCfgMarkerReadsStayInRun` ✓（主语 = marker ✓，屏障正当 ✓）、`flatCfgBlockStaysOnStack` ✓（**纯站测试** ✓ —— 交付是 `br`/子体交接 ✓，猜它的重写就是屏障要防的错 ✗）、溢出改写循环 ✓（与 `flatCfgSpillAnalyze` **必须同步** ✓，否则该溢出值仍以原 SSA 形式跨挂起存活 ✗）。
* 验证 ✓：Debug **500/500** ✓（`run-tests-0920-203225` ✓，含新钉子 ✓）、reject **49/49 + 七关** ✓ 且**槽阶梯钉子未位移** ✓（`value-block-slot-ladder` stack=1/frame=1 ✓、`yield-slot-ladder` direct=5/frame=2 ✓）；指纹 `0.15.2+ztask.20768b6d…` ✓。

### 见证状态 ✓（实测口径 ✓，语料 = `run-tests-0920-205219` 全量 500 例 ✓）

“**有见证**” = 有测试能区分“有这条判据”与“没有它” ✓（注入禁用后必须变红 ✗）。按此口径分三级 ✓：

| 判据 | 语料火线 ✓ | 承重性 |
|---|---|---|
| `loop_carried`（alloc ✓ `7e07d079` ✓） | **97 次 / 59 例** ✓ | **有见证** ✓：**同形双任务交替** ✓（`tests/loop-carried-local.zig` 第四形状 ✓ —— 两个任务跑同一个 `fn` ⇒ 原生帧同址 ⇒ B 的种子**确定性覆写** A 的局部槽 ✓）；禁用该子句后 A **变红** ✗（`error: Want7` ✓）⇒ 陈旧槽被真实读出 ✓；另有**反证** ✓：删掉 raw-word 兜底后全量仍 **499/499** ✓ ⇒ 那个兜底从未承重 ✓ |
| 溢出改写（`f20f813b` ✓） | **356 次 / 19 例** ✓（`control-loop-continue-label` 69 ✓、`net-poll-multi` 39 ✓） | **重度承重** ✓ ⇒ “逻辑必需” ✓ 升级为**实测活跃** ✓ |
| 容器槽 ✓ | **6 次 / 6 例** ✓（`while-let-loop-suspend` ✓、`zfn-loop-std-call` ✓、`control-while-opt-iter` ✓ 等真实用例 ✓） | **可达且活跃** ✓ ⇒ 确会改变真实决策 ✓ |
| 标记槽 ✓ | 原语料 **0 次** ✗ ⇒ 新钉子 `tests/marker-slot-loop-carried.zig` ✓ **命中** ✓（`kind=marker` ✓） | **有见证** ✓：禁用判据后 yield 例**变红** ✗（想要 3 得 6 ✓ = 陈旧载荷读 ✓） |

**钉子为何对容器判据不敏感** ✓：容器钉子那例该判据**确实在火** ✓（`user=37 block=6` ✓），但该值另由 **alloc 判据**兜住 ✓（`alloc=20/24 reason=loop_carried` ✓）⇒ 禁用容器判据后钉子仍绿 ✓ = **第二票** ✓，而不是“没被问过” ✗。这也解释了两次注入为何都是绿的 ✓。

### 假钉子教训 ✓

首版钉子（单臂 `blk` ＋ 常量 ✓）**空转** ✓：Sema 把单臂标记块折叠掉 ✗ ⇒ **根本没有槽** ✗ ⇒ 注入禁用判据它也绿 ✗。正解 = **双臂 + 运行期值** ✓（见 `tests/value-block-slot-ladder.zig` 头注 ✓）。新钉子 `tests/loop-carried-value-read.zig` ✓ 用双臂 ✓、运行期值 ✓、交付在环外 + 读在环内站前 ✓，钉住**值溢出路径**的运行结果 ✓（154 ✓）；其实际承重者是 **alloc 判据** ✓（容器判据在它里面确实在火 ✓，是第二票 ✓ —— 这正是两次注入为何都绿的原因 ✓）。

### 已定 ✓（实验②的结论 ✓，按你的口径：正确优先 ✓）

三条判据**全部保留** ✓（已各有其位 ✓）：溢出改写 = **356 次 / 19 例**触达 ✓（**但无见证** ✗ ⇒ 见下 ✓）；容器槽 = **6 例**真实可达 ✓；标记槽 = 新钉子已给出**注入见证** ✓（禁用则 yield 例变红 ✗）⇒ 由“保守侧 ✓”升为**已证明承重** ✓。

**新形状与见证边界 ✓（`794861d9` / `ab229a87` 后继 ✓）**：`tests/loop-carried-local.zig` 增到四个形状 ✓（209 + 95 ✓ + 25 ✓ + 7/1112 ✓），用例数与台账不变 ✓（501 ✓）。**教训（重要 ✓）**：形状 2（条件写 ✓）与形状 3（内环读 / 外环站 ✓）对“砍祖先走链 / 砍顺序屏障”的注入**都不敏感** ✗ —— 因为**值不敏感**：原生槽里残留的恰好还是旧值 ✓，甚至新形状里 `stack_resident` 已从 0 变 2 ✓ 而结果**依然正确** ✗。⇒ 要看到陈旧读，必须让那个槽**被确定性地覆写** ✓（第四形状用同形双任务做到 ✓）✓。故形状 2/3 的注释已改为如实口径（钉**合法程序的值** ✓，**不钉判据** ✗）✓。

**刷新读数 ✓**（`run-tests-0920-223756` ✓ 全量带日志 ✓）：497 例 / **895 帧** ✓、组和 **11.9** ✓、均帧 15.2 ✓（`locals` 3.9 ✓ / `spills` 1.2 ✓ / padding 3.3 ✓）；carriers ✓ `spill` 356/19 ✓、`container` 6/6 ✓、`marker` 2/1 ✓；理由 ✓ `later_segment` 163/94 ✓、`loop_carried` **97/59** ✓、`use_shape` 73/60 ✓、`no_segment` 26/24 ✓、`station_arg` 2/2 ✓。

### 溢出/环携带判据：**三注入全绿** ✗ ⇒ 已如实记为「已达但无见证」✗（本轮实测 ✓）

该子句有**两个承重站点** ✓：决定集 `flatCfgSpillAnalyze`（值是否因环携带进溢出集 ✓）与改写站（为环携带的读插入 load ✓）—— 二者**必须同步** ✓（否则该值仍以原 SSA 形式跨挂起存活 ✗）。三轮**独立**注入 ✓，**全部 501/501 绿** ✗：
1. 只关**改写站** ✓（跳过环携带的 load 插入 ✓）⇒ 绿 ✗；
2. 只关**分析站** ✓（值不再因环携带进溢出集 ✓）⇒ 绿 ✗；
3. **两站同关** ✓ ⇒ 绿 ✗。

**精确探针**（装在改写站、且**在确认引用之后** ✓ —— 早先装在判据内部会因“不引用该 def 的同段配对”而膨胀 ✗：报出 9185 ✗，实际仅 356 ✓）：环携带对 **356** ✓（`back=0` **201** ✓ / **`back=1` 155** ✓，后者 = 读在发射序上**早于**其定义 ✓ = 真正需要帧槽的方向 ✓）；`back=1` 的 def tag 头部 ✓ `load` 79 ✓、`optional_payload` 20 ✓、`cmp_eq` 20 ✓、`call` 13 ✓、`array_elem_val` 10 ✓、`rem` 8 ✓。

**结论 ✓**：该形状**本身常被触达** ✓（155 次 ✓），但**移除它不改变任何结果** ✗ ⇒ 按口径记为「**正确但无见证**」✓（未证伪 ✓ 也未证实 ✓），不再称“重承重 = 已证明” ✗。

**假设（尚未证实 ✗）**：那些 def 多数**另有线性用途** ⇒ 本就在溢出集里 ⇒ 槽照旧存在 ✓；且发射器对**已溢出值**可能一律经槽取值 ✓ ⇒ 显式 load 插入在**值**上是中性的 ✓（仅使 AIR 自洽 ✓）。⇒ 若要拿到见证 ✓，需一个**只被环携带读用到**的值形状 ✓（无线性用途 ✓），并检查注入下它的 IR ✗。

**处置 ✓**：判据**保留** ✓（架构论证与 alloc 判据同源 ✓：站在读与该读下一次执行之间 ⇒ 回边下一轮在站后 ✓；两站点同步 = 不变量 ✓）；台账口径改为「**已达但无见证**」✗。

若将来要删 ✗：各去掉一行调用即可 ✓（容器处 `flatCfgStationRunsAfterUse` ✓、标记处 `flatCfgUseIsLoopCarried(..., .value = marker)` ✓）；但**溢出改写那一条不应删** ✓ —— 它与 `flatCfgSpillAnalyze` 的**决定集必须同步** ✓，那是不变量 ✓，不是优化 ✗。
