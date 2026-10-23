# `emitPlan` 拆分（2026-10-23）

起点：`emitPlan` **1,134 行**、184 个局部声明、36 个自然段（尺寸普查见
`docs/sessions/2026-10-23-zlower-size-census.md`）。终点（本轮）：**362 行**。每一刀都是
"整段原样搬到新函数、只改访问路径"，每刀后重建 compiler 并跑全量四条腿。

| 提交 | 切出 | 搬走 | 剩余 |
| --- | --- | --- | --- |
| `9fdbe239` | `PlanTables` + `planTables`（站位解码、交付策略、容器表、函数级存储表） | 200 行 | 957 |
| `53682685` | `Layout.init` + `childSlotSummary`（帧布局与"谁不占帧"的判定） | 207 行 | 750 |
| `df1e5f07` | `rewriteFunctionStorage`（参数 / 局部 / 返回指针的一次性重写与漏改检查） | 116 行 | 634 |
| `f4acc38d` | `CrossSuspend` + `reportFrameBytes`（跨 suspend 物化与三种交付读改写；帧字节诊断） | 205 行 | 429 |
| `47fb6e77` | `Params` + `splitParams` + `rewriteTaskPseudo`（参数切分与 `@task` 改写） | 33 行 | 396 |
| `6839758e` | `BodyPrologue` 合并 11 参自由函数 + 13 字段结构；`redirectUses`/`loadRedirect`/`payloadStatePointer` | 9 行 | 387 |
| `d576f75e` | `Emitter` 改持 `tables`/`layout` 指针（34 → 23 字段），`emitPlan` 9 个别名消失 | 25 行 | 362 |

## 每次切分的形状

- **先表后帧**：表（`PlanTables`）在帧之前建，因为帧要为表里的东西分配 slot；表又在帧之后被读回，
  所以 `emitPlan` 持指针而不是每层传 16 个集合。`PlanTables` 的两遍各回答一个问题：体内有什么
  （站位 + 容器 + 任务布局）、序言要重连什么（local / ret_ptr / yield）。
- **帧与判定同处**：`Layout.init` 既排版也决定"谁不需要帧"——容器结果/站位结果的读若留在同一
  运行段，就变成 entry-zone alloca。判定本身就是要 slot 的原因，拆开会让两边各持一半知识。
  顺带把原来提前 40 行、只为喂这个块而存在的 child-slot 汇总收进 `childSlotSummary`。
- **重写三连**：参数、局部、`ret_ptr` 的三段循环共用一个 walker、一份指令数、一个"漏改即拒"检查，
  原来在三处各写一遍；现在一处，顺序不变（参数先，因为 walker 不认尚未发射的 `z_label`）。
- **交付梯级共用一个形状**：包含容器结果、站位结果、恢复值这三个交付位置的读改写，原来是三份
  完全相同的 10 参 `placeReads` 调用（每个还各带一句 `decline step=…`）。现在 `CrossSuspend`
  持有walker、两张 map 和表，三次调用只差"槽在哪"；`placeReads` 从自由函数变成方法，10 参的
  签名随之消失。
- **参数有名字**：`Params` 把"用户参数 / task / frame / result"四个组命名，而 `splitParams`
  把"少于三个隐藏参数即不可降级"这一结构前提与计数器放在同一处（原来是一个 `undefined`
  三元组加一段内联循环）。

## 剩下的 362 行与下一刀

剩下的不再是"一段可搬的代码"，而是八步编排（读表 → 取作用域门 → 建表 → 分析 → 排版 → 发布帧 →
扩展 spawn → 发射 → 提交）。它们共享 `survey`/`plan`/`spill`/`order_walk`/`spawn_calls` 这一组
状态，也共享 `tables`/`layout`/`writer`；要再往下切，得先给这组状态一个名字（`PlanRun` 式），
然后 `planBegin`/`planWalk`/`orderWalkFor`/`planTables`/`lowerTries`/`planAudit` 六个函数的 5–8 个
位置参数才会一起消失。这是**签名级重构**，不是搬块：六个函数体共约 700 行要跟着换名，单独一批
做、单独一批跑四条腿。

优先动的是两个比 `emitPlan` 更长的函数：`expandSpawnOne`（**480** 行）和 `emitBody`（**463** 行）。
前者是"解码一个 spawn 站点 → 发射它"两半合一，适合先抽一个 `SpawnSite` 解码结构（它现在有
十多个 `const` 在函数头部分批解出，中间夹着 `spawnSkip` 早退）；后者按位点分块。**不建议**动
`Walker.visit`（362 行、222 个 tag 分支），那边的价值是单点穷尽性。

## 审查后的三批结构修（D106）

对磨出来的新区域做了一轮坏味道审查（长参数表、命名、住的错的索引），结论与处置记在
`docs/review-zlower.md` 的 D106。三批分别是：B 批 `6839758e`（`BodyPrologue` 合并重写与物化两半，
`placeReads` 10 参 → 3 参）、C1 `d576f75e`（`Emitter` 不再手抄 `PlanTables`/`Layout`）与 C2 `2c7ba4f4`
（`SpillPlan.users` → `OrderWalk.users`）。两条**记录未修**：`reportFrameBytes` 在日志关闭时仍算
size/offset，`emitSpills`(`!bool`) 与 `emitDispatchSlots`(`!void`) 的不对称缺一句 doc 理由。

## 同轮发现的另一个坏味道

`audit-borrows.py` 的 `slice_return` 规则扫的是**整个签名**，于是任何在泛型实参列表之后出现的
`main: []const Air.Inst.Index` 参数都会被当成"返回了 body slice"。这次 `rewriteFunctionStorage`
正好长成那个形状，闸报警；规则本意是"不许把借来的 body 交还出去"，参数是调用方仍持有的借用。
已改成只读**返回类型**，并用三份变异副本验证：slice 返回（报警）、carrier 返回（报警）、
slice 参数（不报警）。记作 D105。

## 规模之外还看到了什么

- `expandSpawnOne`（480 行）与 `emitBody`（463 行）是下一档；两者都没有 `emitPlan` 那种"帧/表/发射"
  三合一的结构，拆点更局部（spawn 的一站展开 vs 一具身体的逐指令发射）。
- `Walker.visit` 362 行由 222 个 AIR tag 分支堆成，属于"广而浅"，拆它只会把 switch 切成几段、
  失去单点穷尽性，不建议动。
- 本轮没有发现新的死代码：`isLive` 删掉后（`13727253`），243 个函数的全仓引用数都 ≥2。
