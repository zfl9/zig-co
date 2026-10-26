# `Layout.init` 切分与 `emitPlan` 顺序：先读数，再决定动谁

日期：2026-10-26（办公室机）。两个候选来自 D150 的风险排序与结构清单：① `Layout.init` 按槽组切分；
② `emitPlan` 十段顺序的显式文档化（顺序即语义、无门可钉）。本文只做读与量的结论，**不改代码**；
每一处"该动"都写明动它的理由和它换来的东西，每一处"不该动"都写明不动的根据。

---

## 1. 结论先行

| 候选 | 裁定 | 理由（一句话） |
| --- | --- | --- |
| `Layout.init` 按槽组切分 | **只抽诊断，不抽阶梯** | 四条阶梯形状相同、**原因各不相同**，抽出来是包一层壳；而三条普查是纯读诊断，却夹在阶梯中间，把帧序切碎 |
| `Layout.init` 参数 11 → 9 | **做**（与上一条同一笔） | `plan`／`order_walk`／`spill` 本来就是 `PlanRun` 的三个字段，D107 已有"该拿 run 就拿 run"的先例 |
| `emitPlan` 顺序文档化 | **做** | 强制顺序确实存在且**大部分已被机制钉住**，缺的是一张把"谁钉住谁"写全的图；不新增 banner |
| `emitPlan` 再切段 | **不做** | 段与段之间是直线流程，切点只能落在"顺序"上；D150 已裁定顺序即语义 |

另外查清一件被误解的事：三条普查**不是**白算的（初稿的"编译期门掉"是错修法），原因见 §2.4。

---

## 2. 候选 ①：`Layout.init`

### 2.1 现状度量

`z_lower.zig:9553–9772`，**220 行**（含签名 11 行），一次调用（`emitPlan:10358`），11 个参数：

```
pt, sema, tables, plan, order_walk, spill, user_args, loop_switch_insts, child, writer, z_main
```

按段落的行数账（行号以当前树为准）：

| 段 | 行 | 做什么 | 产出 |
| --- | --- | --- | --- |
| pc ＋ params | 9573–9587 | 前两组槽 | `frame` |
| loop-switch 操作数槽 | 9575–9587 | 每个非零宽 loop switch 一槽 | `tables.loop_switch_slot` |
| 值容器阶梯 | 9588–9611 | 判定 + 两种档位 | `layout.block_stack` / `tables.block_slot` (+`z_main`) |
| alloc 提升阶梯 | 9612–9654 | 判定 + 两种档位 ＋ 声明对齐 | `layout.alloc_stack` / `tables.alloc_slot` |
| 站结果阶梯 | 9655–9684 | 判定 + 两种档位 | `layout.station_stack` / `tables.station_slot` (+`z_main`) |
| 站结果普查 | 9685–9702 | 纯读诊断 | `log.debug` |
| 值容器普查 | 9703–9720 | 纯读诊断 | `log.debug` |
| yield 阶梯 | 9721–9743 | 判定 + 两种档位 | `layout.yield_direct` / `tables.yield_slot` |
| yield 普查 | 9744–9761 | 纯读诊断 | `log.debug` |
| 溢出槽 ＋ 子帧槽 ＋ 收口 | 9762–9771 | 后两组槽 + `tupleType` | `spill.slot_of` / `frame.frame_ty` |

合计：阶梯 **120 行**、普查 **54 行**、帧骨架与收口 **46 行**。

### 2.2 四条阶梯：同形，不同因

这是"不要为拆而拆"的核心证据。四条阶梯的外壳一模一样（`for 请求表 → if 判定 → 栈档 else 帧档`），
但每一格的取值来源都不同：

| | 值容器 | alloc（局部） | 站结果 | yield 恢复值 |
| --- | --- | --- | --- | --- |
| 判定 | `blockStaysOnStack` | `allocStaysOnStack`（另产 `AllocDemote` 原因） | `pseudoReadsStayInRun` | `pseudoReadsStayInRun` |
| 请求表 | `tables.value_blocks` | `tables.alloc_insts` | `tables.station_slot_req` | `tables.yield_slot_req` |
| 栈档的产物 | 合成 alloca ＋ 进 `z_main` | **无产物**（AIR 里那条 `alloc` 留着就是它） | 合成 alloca ＋ 进 `z_main` | **无产物**（payload 本身就是槽） |
| 帧档的槽类型 | `ty_pl.ty` | `alloc.ty.childType` | `site.child_r_ty` | `ty_op.ty` |
| 额外规则 | — | 声明对齐只在与类型自身对齐不同时记录 | — | — |

四格里没有两格完全相同；把它们交给一个 comptime 闭包封装的"通用阶梯"，被藏起来的正好是这些差异
（为什么这一档要合成 alloca、那一档不能、为什么只有 alloc 带对齐）。而且每条阶梯本体只有 15–25 行，
判定函数各自另有 doc —— 抽出来的函数会变成"if 判定 → put，else append 槽"的壳。

### 2.3 帧序是结构，不是排版

`pc → params → locals(loop-switch, 值容器, alloc, 站结果, yield) → spills → child`。
跨组顺序由 `FrameLayout.group_rank` **恒常**检查（只许前进），边界由 `frame.audit()` 恒常检查
（空组零宽、组起点等于上组终点）。组**内**顺序不承载语义，但可观测稳定（槽号进 AIR、进 debug 日志、
进代码生成），所以重构时不该随手调换 —— 这一点目前没有门，只有 diff 能看出来。

结论：把阶梯留在 `init` 里、"组序"一眼可见，是这套结构的价值；切掉它换来的只是更短的函数。

### 2.4 三条普查：不是白算，但位置不对

初稿的假设（`log.debug` 在发布构建里被编译掉 ⇒ 普查白算 ⇒ 用 `logEnabled` 门掉）**是错的**，
而且错得值得记下来：`work/build.sh` 第 39 行写明 *stage3 恒为 Debug*（`ZIG_STAGE3_OPTIMIZE=Debug`，
理由是自己的 panic 不许被优化成 unreachable），于是 `std.options.log_level = .debug`、
`logEnabled(.debug, .z_lower)` 为真，**`log.debug` 的实参真的会被求值**。门掉它等于删掉诊断，
与"先测量、再论证"的政策相反。

真正的理由是**归类**：三条普查是纯读、对布局零影响、和 `reportFrameBytes` 完全同种（诊断），却夹在
阶梯之间，把"组 N 追加完 → 组 N+1 追加"的直线读法割成六段。而 `reportFrameBytes` 已经住在
`emitPlan` 里、`Layout.init` 外 —— 归类标准在文件里已经存在，只是这三条没跟上。

日志顺序要求（改动必须保持）：现有顺序是 `alloc promotion`（阶梯内）→ 站普查 → 值容器普查 → yield 普查；
抽成一组、按同样次序调用即可逐行不变。

### 2.5 建议（一笔，两件事）

1. 抽 `reportTierCensus(pt, sema, tables, layout)`，放在 `reportFrameBytes` 旁；`init` 里在 yield 阶梯
   之后调用一次。`init` 220 → **约 170 行**，少 3 个内嵌块，四条阶梯连成一段。
2. 签名 `(pt, sema, run: *PlanRun, tables, user_args, loop_switch_insts, child, writer, z_main)`：
   `plan`／`order_walk`／`spill` 换成 `run`（D107 先例："该拿 run 就拿 run"），11 → 9 个参数；
   调用点同时也是 `run` 的所有者，读起来更直。

不做：抽四条阶梯（§2.2）；把 `tables.*_slot` 与 `layout.*_stack` 合并成"槽表"结构（两者归属不同：
前者是 `PlanTables` 的表、后者是帧的判定结果，合并会移动数据所有权）。

---

## 3. 候选 ②：`emitPlan` 的十一段

### 3.1 现状

`z_lower.zig:10253–10587`，335 行，只有四条 banner（`Plan layer` / `Scope gate` /
`Cross-suspend analysis` / `Mutation point`），其后各段靠散文注释起头。D150 记的是"八步"；
按代码里真实存在的阶段数，是**十一段**（下表）。这个差不是错误，是提醒：这张契约要**按名字**写，
不要按步数写 —— 步数会随代码变，名字不会。

### 3.2 顺序契约（每行：依赖什么 / 挪动会坏什么 / 谁钉住）

| 段 | 依赖 | 挪动会坏什么 | 谁钉住 |
| --- | --- | --- | --- |
| 1. 顶部 `view` 快照 ＋ `main_owned` 拷贝 | 无 | 任何 append 之后再拷贝 ⇒ 从活 `air_extra` 切出悬垂切片 | 顶部注释；Debug 构建越界会 panic |
| 2. `PlanRun.init` / `planBegin`（调查 ＋ 平面计划 ＋ 审计） | 体未改动 | 表里记的是 Sema 期的索引与形状，体改动后它们描述的是另一个体 | `Survey` 自身边界检查 ＋ `planAudit` |
| 3. 作用域闸（actor 返回类型、用户返回类型、IES 求解） | 前面不许 append | 这里的花费本该是"拒绝零成本"：在首次增长之前就能拒，不必依赖调用方的回滚 | 注释（**无门**，见 §3.3） |
| 4. `splitBodyParams` / `lowerTaskPseudo` / `planTables` | 体仍是 Sema 期形状（`@task` 就地改写，不增长） | 表建在增长之后 ⇒ 站点/存储表对不上首次增长前的索引基准 | `ice` ＋ 表自身的 `.?,` 取值 |
| 5. `lowerTries`（**首次增长**）→ `planWalk` | 增长必须在走查前 | 替身不在 AIR 里，走查就无法给"降级后的 try"排序；溢出计划也缺这两条 | 走查自身的成员可见性 ＋ `spill.ty_of` 的 `.?.` |
| 6. `BaseRefs` / `childSlotSummary` / `Layout.init` | 需要 `run.plan`、`run.order_walk`、`run.spill` | 在走查之前建帧 ⇒ 溢出槽为空，跨挂起值没有槽可去 | `Emitter` 的 `storeByDef`／`loadsByUser` 查不到即拒绝 |
| 7. 发布帧（func 键 ＋ owner-nav 键） | 且在扩展之前 | 扩展时子体要按 `z_frame_ty_of` 定任务分配大小；先扩展 ⇒ 自 spawn／互相 spawn 拿不到帧 | `tests/spawn-self-recursive.zig`、`spawn-mutual-recursive.zig`、`zfn-loop-spawn-pool.zig` |
| 8. `LayoutSignature.capture` → `expandSpawn` → 重建 → `verify` | 在发布之后 | 不重建就发射 ⇒ 标签/站点来自扩展前的计划；不校验就重建 ⇒ 帧被悄悄换版式 | `LayoutSignature.verify`（D149 补了类型保持前提） |
| 9. prologue（`.arg` → `emitFrameAccess` → `emitResultPointer` → `rewriteStorage` → `emitSpills` → 槽/读放置 → 入口分派） | 在扩展之后、发射之前 | `.arg` 与帧访问若排在其使用者之后 ⇒ 定义晚于使用；prologue 的指令是体里被引用的定义 | 成功路的 `checkLowered` → `checkEmitOrder`（定义先于使用） |
| 10. `Emitter.emitBody` 然后双尾 | 在 prologue 之后 | 双尾若不在最后：函数体**直接落进**紧随其后的块（`Emitter` 自己的注释），落错块就是错控制流 | `checkEmitOrder` ＋ 发射器那条注释 |
| 11. `auditPrintedOperands` / `verifyEmittedBody` / `setMainBody` / 排水契约 | 在发射之后 | 提交放在校验之前 ⇒ 拒绝时 AIR 已被改写，回滚假设被破坏；排水契约要读发射期填的 `drains_used` | `verifyEmittedBody` ＋ 契约的 `ice` |

### 3.3 缺口：只有一句话没有机器检查

第 3 段那句 "no appends before this point" 是**唯一**没有钉住的强制项：其余各段的顺序都被上面
"谁钉住"列的机制抓得住，而"首次增长之前不许 append"目前只写在 banner 上。它一旦被违反，
坏的不是性能而是**悬垂切片**（`main_owned`、`view`、以及 `planTables` 里按 Sema 期索引建的表），
也就是这个文件里最常被引用的一类事故。

建议加一枚恒常钉（2 行）：进入时取 `air_len`，在 `lowerTries` 之前比一次，不等则 `ice` 并点名契约。
成本：每个 z_fn 体一次整数比较。它同时把"拒绝零成本"这条设计意图变成可执行断言 —— 有人以后在
建表阶段顺手 append 一条辅助指令，会立刻在那里失败，而不是在发射期出现一个看不懂的悬垂。

### 3.4 文档化方式

在 `fn emitPlan` 上加**顺序契约** doc：按 §3.2 的名字列段，每段一句"依赖／坏什么／谁钉"。
不新增 banner（九段的散文开句已经在讲同一件事，再加一层标签只是噪音），不引入 stage 枚举
（没有一种运行期断言能验证"顺序"，枚举只会造出一个假门）。

---

## 4. 明确不做的事

- **不切 `emitPlan`**：段间是直线流程，切点只能落在顺序上；D150 已裁定顺序即语义，且两处最重的
  准备（`Layout.init`、`Emitter` 构造）已经在函数外成形。
- **不造通用阶梯**：§2.2 的四格差异就是设计本身。
- **不把普查编译期门掉**：§2.4 证明那等于删诊断。
- **不给 `Layout.init` 的输出造结构体**：五个输出分属 `FrameLayout`、`Layout` 与 `PlanTables` 三个归属，
  打包只会把所有权改成第四种。

---

## 5. 复现

```
grep -n 'fn emitPlan(' work/zig-src/src/z_lower.zig          # 10253
grep -n 'Layout.init(' work/zig-src/src/z_lower.zig          # 唯一调用点 10358
sed -n '9553,9772p' work/zig-src/src/z_lower.zig             # Layout.init 全文
grep -n 'ZIG_STAGE3_OPTIMIZE' work/build.sh                  # 第 39/292/300 行：stage3 恒 Debug
grep -n 'fn checkLowered(' work/zig-src/src/z_lower.zig      # 成功路顺序检查，1540 调用
awk 'NR>=9553 && NR<=9772' work/zig-src/src/z_lower.zig | grep -c census   # 三条普查
```
