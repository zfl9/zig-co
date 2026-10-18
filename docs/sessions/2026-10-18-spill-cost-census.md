# 溢出配对代价普查（2026-10-18）

上一轮把 `spillAnalyze` 的配对循环从 70s 级压到 1s 级（`31775c83`），并复测了深层轴（`b5401326`）。
这一轮问的是「剩下那 1s 级在哪、还能压多少」，以及记录里那三项残余（②稠密化、③站点子树最大位置、包线取值）
各自值多少、多难、有什么风险。

## 方法

给配对循环装一次临时计量：`spillAnalyze` / `useIsLoopCarried` / `stationRunsAfterUse` 内加计数器与相位计时
（`std.time.nanoTimestamp`），用既有的 `ZIG_CO_AUDIT_*` 惯例门控打印（`ZIG_CO_AUDIT_SPILL_COST`）；
同一个构建顺手把 `max_body_nesting` 抬到 1e6，以便核对深层形状的退出码。读数取完即回退（`git checkout HEAD --`），
指纹复原到 `2f239bc2` —— 与水线所跑的产物同一，工作树无残留。每个形状一个全新 cache、`-fno-emit-bin`。

（引导这段计量的构建号为 `faac9848`；站点密集形状 `work/tmp/cost/station-dense-100.zig` 是 scratch：
一个循环里 100 个站点、每站之前一个值定义。若 ⑥ 落地，它应转为正式探针。）

## 读数

| 形状 | pairs | loop_calls | station_iters | 配对循环总 | `useIsLoopCarried` | `stationRunsAfterUse` |
|---|---|---|---|---|---|---|
| `perf-wide-arms-400`（1 站） | 1 152 192 | 1 149 748 | 1 149 748 | 1148ms | 945ms | 595ms |
| 站点密集 100 站（scratch） | 258 324 | 130 680 | 4 737 942 | **24 142ms** | 24 027ms | 621ms |
| `perf-deep-100-buried` | 148 320 | 106 088 | 106 088 | 110ms | 77ms | 48ms |
| `deep-400-buried`（包线抬到 1e6） | — | — | — | — | — | 整轮 5.79s，**rc=0** |

配对循环总含每对一次 `nanoTimestamp` 的开销（≈50–90ms）；`station_iters/calls ≈ 36` 说明站点循环命中合格站点即早退。

两次独立读数给出同一个常数：Debug 下一次 `AutoHashMapUnmanaged` 查找 **≈130–150ns**（① 修复的 before/after 反推；
本轮用 `stationRunsAfterUse` 的 595ms 除以它内部的查找次数）。配对循环每对做的查找数：
`seg_of` 1 + `useIsLoopCarried` 2 + 重复的 use 2 + 每站 2 = **7 次**。

## 结论一：站点密集形状的钱不在站点循环

站点密集形状 24s 里 **23.4s 落在 `subjectRedefinedBefore`**（`loop_ms` 24 027 − `station_ms` 621）。原因是
`stationRunsAfterUse` 一旦命中合格站点就直接返回真，接下来要问的就是「同一 body 内、use 之前有没有重定义」——
而这一问现在是**整 body 成员扫描**，每成员 2 次哈希查找加一条 `assert`。⇒ 记录里把 ③（站点子树最大位置）
当成站点密集的主要抓手是**错的**：③ 在这条轴上只值 0.62s / 24s ≈ 2.6%。

## 结论二：屏障扫描有 O(1) 形式（记为 ⑥）

- `.value` 分支：扫描等价于 `body_of(def) == body_id and pos_of(def) < use_pos`（`member == def` 与位置比较逐位等价；
  def 不在任何 body、或无位置时，两边都答假）。
- `.local` 分支：需要「本 body 内、位置在 use 之前的 `store`/`store_safe`，且 `bin_op.lhs` 解出的是该 alloca」——
  用 per-alloca 的 store 列表（反向边索引）加位置/体检查即可；`dest == alloc` 的精确匹配语义两边一致
  （经 `&s.field` 的间接 store 在两边都不算）。
- 代价：那条 `assert` 是「成员枚举不越界到子 body」的防腐守卫，会随扫描一起消失 ⇒ 需另立一条针对性自审。

## 结论三：配对循环可以整体消失（记为 ④）

配对循环的意义只是「暴力找出真正的使用者」：arms-400 里 1.15M 对中真正需要处理的只有 **1628** 对（`forward=1628`）。
`use_segs` 在代码里只有 clear / append / `len == 0` 三处消费 ⇒ **只有成员性、没有顺序** ⇒ 用反向边索引重写可以做到
输出逐位不变。`Walker` 本来就是「按 tag 反射枚举操作数、既不漏也不编」的权威（`memberOperands`），加一个 `collect`
visit 模式、每指令跑一趟 `walkUser` 就能建 `ref → users`。要点：**必须用 `walkUser`（= `visit` + `visitStationArgs`）**，
否则站点实参里的使用者会漏；另外 `if (!result.found) dataHoldsRef(...)` 那条「walker 漏报」自审在索引下不再是顺带发现
⇒ 要改成独立形式（否则自审变成循环论证）。

## 结论四：同类扫描还有两处

`for (0..live_count)` 形式的 O(defs × insts) 扫描除配对循环外还有：发射期的 `placeReads`（每个溢出 def 一趟，
`5874`）、`emitPlan` 的段/位置预循环（`7918–7923`）。

## 成本 / 风险 / 收益

| 项 | 收益（实测 / 外推） | 复杂度 | 风险 |
|---|---|---|---|
| ② 稠密化 `body_of`/`pos_of`/`seg_of` | ≈1.0s / 5.03s（arms-400）；屏障扫描每成员 2 次查找 → 2 次数组读（站点密集 23.4s → 预计 4–6s） | 低—中：21 处用点，类型变化让编译器强制扫尾 | 低：哨兵值、三处「填表后仍会 append」的增长、`isLive`/`isBodyMember` 语义不得顺带漂移 |
| ④ 反向边索引 | 1.15s 的配对循环 → 毫秒级（arms-400 5.03s → ≈2.9s，≈1.7×）；顺带服务 `placeReads`/`emitPlan` 与 ⑥ 的 store 列表 | 低—中：`Walker` 已有反射枚举，新增 `collect` 模式加索引 | 低—中：必须走 `walkUser` 两半；漏报自审要改独立形式 |
| ⑥ 屏障 O(1) | 站点密集 23.4s → ≈0（占该形状 97%） | 中：`.local` 需要 store 列表，宜与 ④ 同做 | 中—低：需证明 + Δ0 差分 + `loop-carried-local` 钉子；`assert` 守卫要另立 |
| ③ 站点子树最大位置 | arms-400 ≈0.3s；站点密集 2.6% | 低—中：每体算「最外层循环祖先的子树内站点最大位置」，查询 O(1) | 低（可证等价），但**价值最低**，先挂账 |
| 包线取值 | 前置已满足；正确性侧无风险（rc=0 @400 层，5.79s） | 决策项 | 真正的笼子是我们自己的 ~4N²（`OrderWalk.childBodyId` + `Emitter.childBodyId` 每次容器扫全体 body）：N=256 ⇒ 26 万，1024 ⇒ 400 万，4096 ⇒ 6700 万，1e6 ⇒ ≈4×10¹² 会挂 ⇒ 取值应落在千级 |

## 排序

②（最划算的第一刀）→ ④ + ⑥（宽体与站点密集同时归零）→ ③（挂账）→ 包线（先做宽 × 深矩阵读数）。

## 落地（② 稠密化，`0cf73c9b`）

`body_of`/`seg_of`/`pos_of` 换成按 AIR 索引稠密数组（新 `InstTable`）：`unset` 就是旧有的“无条目”语义，
越界查询（发射期 append 的指令）同样答缺席；两处 sizing 各有依据并在代码里写明（survey 用它启动时捕获的
指令数；order 两张表在 lowering tries 追加完之后），记录一个未 sizing 的索引现在响亮失败。

| 形状 | 之前 | 之后 | 倍数 |
|---|---|---|---|
| `perf-wide-arms-400` | 5.03s | **4.11s** | 1.22× |
| `perf-wide-sequence-400` | 5.71s | **4.00s** | 1.43× |
| `perf-deep-100-buried` | 2.967s | **2.864s** | 1.04× |
| 站点密集 100 站 | 26.84s | **5.68s**（scratch 同形 5.79s） | **4.72×** |

水线不变：538 / 63（annotation 63·64·0·0、pseudo 无回退、guard 30·25·0·5、借出 0、air lockstep
222·35·35·8·195、walk lockstep 222·218·222·33·4、operand audit 902·6）/ 64 / 8（含转正的站点密集探针）。

形状已转正：`work/tools/gen-station-shape.py STATIONS` + `tests-probe/perf-station-dense-100.zig`
（⑥ 落地时用同一生成器换档即可）。实测常数与拆分仍以 §“读数”为准（② 把每对 7 次哈希查找换成数组读，
屏障扫描则是每成员 2 次查找→ 2 次数组读，所以站点密集形状的 O(成员数) 仍在 ⇒ ⑥ 值得做）。

## 下一步（② 之后）

排序不变：④ 反向边索引（1.15M 对里只有 1628 对真使用者）→ ⑥ 屏障 O(1) → ③ 挂账 → 包线取值（宽 × 深矩阵）。

## 落地（⑥ 的 value 半边 + ④，`6a21d857` / `b047167e`）

* **⑥**：value 主体改用 `body_of`/`pos_of` 两个读；成员枚举的性质改由 `InstTable.setFresh` 在**登记处**把关；
  Δ0 差分（`ZIG_CO_AUDIT_LOOP_BARRIER`）538 语料 + 64 单测 + 4 热点形状零分歧。站点密集 5.68 → **2.89s**。
* **④**：`Walker` 加 `collect` 模式 + `UsersIndex`（**按指令序建** ⇒ user 列表顺序 = 旧循环顺序 ⇒ 落地输出逐位不变）；
  三处逐对扫描合并；Δ0 差分（`ZIG_CO_AUDIT_USERS_INDEX`，双向 ✓）538 + 3 形状零分歧；**借出审计曾抓到一例真违反**
  （`usersOf` 返回借用切片，违反 `BodyRef` 铁律 ✓）⇒ 改用偏移游标后回到 0 findings。arms 4.08 → **3.97s**、
  seq 4.02 → **3.84s**、站点密集 2.89 → **2.79s**。
* 水线（`49db2513`）：538 / 63（各门同基线、借出 0）/ 64 / 8。
* **累计（对 ① 之前的基线）**：arms 72.04 → 3.97s（18.1×）、seq 133.32 → 3.84s（34.7×）、站点密集 26.84 → 2.79s（9.6×）、
  deep-100 2.967 → 2.82s；arms 的 pass 开销 ≈1.4s / plain 2.53s，且其中不再有 O(defs × insts) 项。
* **仍开放**：⑥ 的 `.local` 半边（需每 alloca 的 store 列表）、③（实测价值最低）、包线取值（宽 × 深矩阵）。
