# `src/z_lowering` 架构与阅读指南

> 记录日期 2026-11-23；结构读数取自树 `2569546c`（源码指纹 `509f4fa6…`），行为水线见 `docs/open-issues.md`。
> 对象：`src/z_lowering.zig`（53 行门面）＋ `src/z_lowering/` 的 34 个内部文件，17,729 行（2026-11-23 读数）。
> 性质：**架构设计记录与代码阅读指南**；只作参考、不作判据。语义权威是 `z-spec.md`，维护面契约是 `maintenance.md` §1，
> 失败分档是 `failure-handling.md`，命名是 `conventions.md` §8。本文只回答一件事：
> **打开一个文件之前，读者该先知道什么**——它服务流水线的哪一段、上游是谁、
> 下游是谁、改它会牵动哪些门与钉子、哪些地方读起来像缺陷其实是别处的契约。
>
> 本文的行号、函数规模与计数都是 2026-11-23 的测量产物（`work/instruments/source-metrics.py`）。
> 重构一日之内就会推走它们，函数名才是主语；要重取就重跑工具，不要从本文的数字反推行号。

---

## 0. 一句话模型

`src/z_lowering` 把 **Sema 发出的、带 z 指令的 AIR 体**，就地改写成 **普通 AIR 体**：一个 zfn 变成
一个使用 zfn ABI 的普通机器函数，一个含 `@spawn`／`@resume`／`@cancel` 的普通函数被就地展开。
改写分五段，**一条 zfn 体走全部五段，普通函数只走前两段**：

```
        ┌── 识别（只读） ──┐   ┌── 规划（只读） ──┐   ┌──── 变异 ────┐   ┌── 发射 ──┐   ┌── 自检 ──┐
Sema ──►│ Pass 计数/分类    │──►│ BodyTree        │──►│ 帧版式+槽映射 │──►│ 平坦走查 │──►│ 提交前  │──► codegen
AIR     │ drive/spawn 展开  │   │ FlatPlan        │   │ spawn 展开    │   │ 两条出口 │   │ 三道    │
        │ (普通函数在此结束)│   │ EmissionOrder   │   │ 序言重写      │   │          │   │ 检查    │
        └──────────────────┘   │ SuspensionGraph  │   └──────────────┘   └──────────┘   └─────────┘
                                │ PlanTables       │
                                │ SpillAnalysis    │
                                └──────────────────┘
```

一条不变量贯穿五段：**只读相位不增长 AIR，增长之后的读不再用旧视图**。`lowerZFnBodyInner` 把这条线
写成一条可断言的边界：相位 1–2 结束时表长必须与入口相等，否则 `abortCompilation` 报
`plan layer appended AIR tables before the first growth`。线的一侧是"可以持有切片"，另一侧是
"每次读都要重新取视图或按索引"（`conventions.md` §7.1 的 `air_extra` 借用纪律）。
**阅读一个文件时，先判断它在线的哪一侧。**

扁平 CFG 发射器的完整设计记录——结构化 body 树无法承载任意挂起续点的原因、AIR
`instructions`/`extra` 与 `main_body` 的索引模型、原地扩展与 `emitted_body` 发布方式，以及
`z_label`/`z_br`/`z_cond_br`/`z_switch_br` 的 LLVM 后端映射——见
`docs/discussions/2026-12-17-flat-cfg-emitter.md`。

---

## 1. 层与依赖

依赖是契约（`maintenance.md` §1.0），不是观察。层序按"能被谁 import"排：

| 层 | 文件 | 依赖 | 一句话职责 |
|---|---|---|---|
| 叶子 | `FailureChannel` | 只上游（`Air`/`Zcu`） | 失败类型、断言原语、日志 scope |
| 叶子 | `AirView` | `FailureChannel` | AIR 视图、body 偏移句柄、body 写原语 |
| 叶子 | `TypeFacts` | `FailureChannel` | Sema 类型问答与类型派生 ref |
| 叶子 | `TagSets` | 只上游 | 五个 tag 集合 ＋ 编译期审计 |
| 叶子 | `InstTable` / `UsersIndex` / `SpillRecord` / `SpliceTables` | 只上游（`InstTable`/`UsersIndex`/`SpliceTables` 另取 `FailureChannel` 的断言） | 稠密表、反向边、spill 记录、两张 splice 表 |
| 读取 | `Operands` | 叶子 | 操作数走查（find/replace/check/collect） |
| 读取 | `BodyTree` | 叶子 | 体树扫描（纯读） |
| 记录 | `FlatPlan` | 读取 | 标签、挂起点、续点编号 |
| 记录 | `EmissionOrder` | 读取 ＋ `Operands`/`UsersIndex` | 发射序、成员链、users 索引、`branches_of`、spawn 首驱集合 |
| 记录 | `SuspensionGraph` | 记录 | 发射序 CFG ＋ 挂起位集 ＋ 四态分类 |
| 记录 | `SpillAnalysis` | 记录 ＋ `SpillRecord` | 跨挂起寄存器值集合 |
| 布局 | `FrameLayout` | 叶子 | 帧版式数据结构与序言发射原语 |
| 布局 | `CallSite` | 叶子 ＋ `FrameLayout`/`ZFnAbi`/`TypeFacts` | 一个 `.z_call` 的解码结果（实参配对、`frame_ty`、`callee_result_ty`）与子帧形参区的唯一写者 |
| 布局 | `PlanTables` | 记录 ＋ `CallSite` | 站点、call-result 委托/槽请求、取消尾判据 |
| 布局 | `SlotLayout` | 布局 | 帧版式 ＋ 五张栈表 ＋ 放置判决的消费（含共享 `.stack` alloca） |
| 布局 | `PointerFlow` | 记录 | `alloc` 存储判决（独立命名空间） |
| 布局 | `PlanSession` | 记录 ＋ `FlatPlan` | 把上面几步合成"一次规划" |
| 发射 | `BodyPrologue` | 布局 | 序言重写（形参/`alloc`/结果/容器/挂起值） |
| 发射 | `Emitter` | 布局 | 平坦走查（体、调用点、开关、出口） |
| 发射 | `AirWriter` | 叶子 | AIR append 原语工厂（`SpliceTables` 同层，只提供两张表） |
| 装配 | `EmittedBody` | 记录 ＋ 布局 | 提交前的三道自检（成员/支配/槽对齐/出口对、放置重放、ABI 三区间） |
| 装配 | `PlacementAudit` | 布局 | 八个放置事件（七个值族 ＋ `locals-placement`）与 `FrameLayout.local_sources` 的两半对账 |
| 装配 | `BodyPipeline` | 发射 | 一条 zfn 体的驱动：snapshot ＋ 九相位 |
| 装配 | `TaskDrive` | 读取 | 两种体共用：`@resume`/`@cancel` 就地展开 |
| 装配 | `TaskSpawn` | 记录 | 两种体：`@spawn` 展开 |
| 装配 | `TaskAbi` | `ZFnAbi` | task ABI：head 解析、状态/取消字段原语与终态序列 |
| 装配 | `ZFnAbi` | 叶子 | zfn ABI：隐藏参数角色/类型、DriveStatus 与擦除类型基 ref 派生 |
| 装配 | `InstLoc` | 读取 | 指令定位与原位改写 |
| 装配 | `AirChecks` | 读取 | snapshot ＋ 自检 |
| 装配 | `Diagnostics` | 读取 | 诊断成文 |
| 装配 | `Pass` | 装配 | 入口：计数、分类、分派、终局报告 |

`PlanTables`、`SlotLayout` 与 `SpillAnalysis`/`BodyPrologue` 单向分层：前者拥有策略表，后者把判决落成
栈表/帧槽；pass 内没有文件环（`maintenance.md` §1.0）。

### fan-in 读数（谁被最多文件依赖）

| 被依赖 | 次数 | 含义 |
|---|---|---|
| `FailureChannel` | 29 | 唯一基础层：失败、断言、日志。**改它的公开面等于改全 pass** |
| `AirView` | 24 | 唯一 AIR 读入口。跨 append 的读纪律在这里成文 |
| `BodyTree` | 11 | 体结构的唯一权威 |
| `AirWriter`, `TypeFacts` | 10 | append 工厂 / 类型派生 |
| `EmissionOrder`, `FrameLayout`, `Operands`, `TagSets`, `TaskAbi`／`ZFnAbi`（2026-11-23 读数按拆分前单模块计） | 8 | 各自一个概念域 |
| `SlotLayout`, `SpillRecord`, `InstTable` | 5 | 布局结果 / spill 记录 / 稠密表 |
| `Pass`（最外层） | 0 被依赖 | 只有 `PerThread.zig` 一个外部消费者 |

fan-in 高不是问题，**fan-in 高且语义混杂才是**。`FailureChannel` 的 29 是因为它承担三件事
（失败类型 / 断言原语 / log scope）；`AirView` 的 24 是因为它是唯一读入口——两者是设计使然。

---

## 2. 流水线：九个相位与它们的顺序契约

`BodyPipeline.lowerZFnBodyInner` 顶部的注释写的是这套顺序本身，下表是它的展开而不是另立一套：
注释的 `layout` 一条在这里分成 emission order / delivery policy / layout 三行（三者的前置条件不同），
注释最后的 prologue / emission / verification 三条在这里并作一行（调用点相邻）。阅读时对照它
读调用点，而不是读自己的直觉：

| 相位（代码里的名字） | 调用 | 为什么必须在这一步 | 移动它会发生什么 |
|---|---|---|---|
| 1. plan layer（只读） | `PlanSession.init` / `PlanSession.build` | 体树与标签表描述 append 之前的体 | 复用 append 后的索引 → 悬垂 |
| 2. scope gate（无 append） | 结果类型解析、`splitBodyParamInsts`、`ParamFact.assertArgSequence`、`lowerZTaskInst`、`PlanTables.build` | 拒绝时还没写任何东西；`collectSites` 要在 try 替身出现之前解出站点 | 拒绝要附带回滚；站点解码会看见替身 |
| 3. first growth | `LoweredTry.lower` | 替身必须在该走查之前存在 | 替身没有被记录 → 没有节点 |
| 4. emission order | `PlanSession.buildEmissionAnalysis`（发射序 → 图 → spill 分析） | 走查只覆盖体成员，替身不是成员，靠 `stand_in_body_of` 兜 | 图与索引少一条边，跨挂起判据答 `unknown` |
| 5. delivery policy / ret location | `PlanTables.decideRetLocation` → `PlanTables.collectCallResults` | 结果位置决策读原始 AIR 的 `ret_ptr` 根，投递策略要问"谁读这个结果" | 决策漏掉跨挂起/逃逸访问或投递读到空 users 索引，答案退化为错误档位或恒 `null` |
| 6. layout | `SlotLayout.init`（第一条 alloca）→ `assertLayout` → `PlacementAudit.reportFrameBytes` | 帧的输入（发射序证据＋spill 集合＋四张请求表）此时才齐 | 帧按半套证据定尺寸 → 与发射出的体不符 |
| 7. publish | `zfn_frame_types.put` | spawn 站点按目标帧尺寸分配；worker 可 spawn 自己的类型 | spawn 拿不到帧 → 拒降 |
| 8. expand | `TaskSpawn.expand` ＋ 重建 plan ＋ `FrameSignature.assertMatches` ＋ `PlacementAudit.report` | 展开改体，所以重建；签名证明重建仍要同一份帧；放置账取重建后的 spill 分母 | 重建后的 plan 与已分配尺寸不符 → 静默错版式；早于重建记账 → 日志描述展开前的体 |
| 9. prologue / emission / verification | `prologue` → `emit` → `verify` | 序言必须描述最终体，且必须先于任何体 | 序言读到被替换前的操作数 |

**这条顺序是内容而不是排版。** 三条最容易被误合并的边：

- 相位 3 之后视图失效（下方 §4.1），所以相位 4–9 的每次读都必须重新取。
- 相位 5 的表在相位 4 之后才能填空，而相位 6 读它；把它挪到相位 3 会读到空表且不报错（§5.4）。
- 相位 8 的重建必须在相位 9 之前，因为序言要描述展开后的体；`FrameSignature` 是这两步之间的证明，
  不是可选的保险。放置审计也跟在重建之后：`register-value-placement` 的分母取自重建后的 spill，
  帧槽表本身则由签名证明未变。

**"第一次增长"有两个含义，别混。** 相位 3 是**只读半段**的第一次增长（try 替身），相位 6 是**发射半段**
的第一次增长（`SlotLayout.init` 发出的 alloca）。两处各有自己的文档句，说的是同一件事的两个阶段。

### 2.1 `LoweredTry.lower` 为什么是第一次增长

Sema 的 `try` 在 AIR 里是“载荷值 ＋ 一条必 `ret` 的错误路径”，而错误路径里的 `ret` 会被 zfn ABI 改写。
pass 把它拆成 `is_non_err[_ptr]` ＋ `unwrap_errunion_payload[_ptr]` 两条替身，把消费者重指到载荷，
`try` 指令本身留着给体树找回它的错误体。**替身不是体成员**，所以发射序走查必须能通过
`stand_in_body_of` 问到它属于哪个体——这就是相位 3 必须早于相位 4 的唯一原因。

配套的三个细节：

- 重指走 `Operands.walk` 的 `.replace` 上下文，`outcome.found` 同时回答“找到了吗”。一次换掉两问
  是为了不再跑一遍成员预走查；`found = false` 且 `findRefPayloadOffset` 命中 ⇒ 把 target/location
  写进 missed-ref 的 `failure:` 记录并拒绝。
- 替身的 payload 读是**新的值定义**，所以它进入发射序、获得节点，跨挂起分析看到的是普通值。
- 重建 plan 时替身表留在 session 的 `plan.lowered_try_of` 里，由 `PlanSession.rebuild()` 经
  `resetPlanPreservingTries` 保留，再由 `FlatPlan.build` 接管：替身已经在 AIR 里，不应被重新发现一遍。

---

## 3. 概念地图（按"一件事一个文件"排）

阅读时最容易犯的错，是把两个相邻但不同的问题当成一个。下面每一行都是**故意分开**的：

### 3.1 体结构：BodyTree ↔ EmissionOrder

| 问题 | 谁回答 | 不回答什么 |
|---|---|---|
| 这段 AIR 有哪些体，每个体有哪些成员 | `BodyTree`（纯读，带 `max_body_nesting` 上限） | 发射顺序（它按体 id / 扫描顺序） |
| 发射器会按什么顺序把它们写下去 | `EmissionOrder`（`order` / `first_of` / `next_in_body` / `body_of_node`） | 体的成员范围（问 `BodyTree`） |
| 每条定义被谁读 | `EmissionOrder.users`（`UsersIndex` 的唯一实例） | 在哪一点读（见 §5.3 的隐藏操作数陷阱） |
| 一个 container 的 `br` 来自哪里 | `EmissionOrder.branches_of` | 该 `br` 是否真的投放了值 |

两者必须同步下降（`check-body-container-lockstep.py` 从三个枚举对表）。少下降一个 tag 的后果不对称：
- `EmissionOrder` 多走一个 tag → emitter 不发的节点（图上有、体里没有）；
- `EmissionOrder` 少走一个 tag → emitter 发出的指令没有节点（跨挂起判据只能答 `unknown`）。

两向都是**静默**的，所以靠门而不是靠小心。

### 3.2 跨挂起判据：SuspensionGraph

放置判据（`z-spec.md` §3.1）在代码里的唯一形式是 `SuspensionGraph.classifyCrossing`：
`.crossing` 四态 `none` / `forward` / `back_edge` / `unknown`，只有 `none` 保住栈籍；
放置路径经 `crossesSuspend` / `liveAcrossSuspend` 消费它。三个易读错的地方：

1. **挂起点是潜在挂起**：`zcall` 即使 callee 同步完成也切 segment。所以 `zcall` 的 out-edge 留在同一
   drive 里（`is_yield = false`），`@yield` 的 out-edge 属于下一次 drive。
2. **定义在挂起点上时从续点起算**（`availabilityPoint`）。"它自己那次挂起不算"这条不是宽容，是语义：
   值在挂起点的另一侧才开始存在。
3. **绕回定义的路径无条件剪掉**：重跑定义送的是新值。这条曾经写作"def 在 loop 里才剪"，已退役
   （`maintenance.md` §1.3）。

`unknown` 是唯一的保守答案，且**算作跨挂起**。图答不出来（一侧不在图里、挂起点没有 emitter 写过的续点）
时不要试图补一个近似——补出来的近似只会把"看起来同 segment，实际跨挂起"留在后面。

### 3.3 放置判据的三层：PointerFlow / SlotLayout / PlanTables

放置（placement）在代码里有三个**互不重叠**的判决对象，名字相近但范围不同：

| 对象 | 判什么 | 输出 | 落在哪 |
|---|---|---|---|
| `SlotLayout.promoteLocals` | 一个 `.alloc` 局部的**存储**能否留栈 | `Placement{stack,frame}` + `PromotionReason` | `locals` 组的槽（`FrameSlotSource.alloc`） |
| `SpillAnalysis.analyze` | 一个**寄存器值**是否跨挂起 | `SpillRecord.defs` | `locals` 组的槽（`FrameSlotSource.register_value`） |
| `SlotLayout.Placement.*`（`SlotLayout`） | 非委托 call result / container / yield resume 的消费者在哪 | `stack` / `frame`（yield resume 另有 `direct`） | 共享 entry-zone `.stack` alloca 或 `locals` 组；call result 的 caller-result 委托由 `PlanTables` 决定且不建槽 |

三条判据都读 `SuspensionGraph`，但**都不互推**：局部进帧不叫 spill，值级 spill 不是一种 placement 取值，
`container` 没有 `direct`（投递进容器的 `br` 写的就是槽本身）。`conventions.md` §8.1 的"locals / slot /
promotion / spill / placement"五行就是这张表。

跨挂起保存的 thread id、TLS 指针、`runtime_nav_ptr` 派生链与普通值一样由 `SpillAnalysis` 记入
`SpillRecord.defs` 并停放在 `frame.locals` 槽，恢复后按普通 slot load 读回保存值；lowering 不做
重定位、修补或在后续 drive 上 replay（`z-spec.md` §6.9，用户裁定 2026-12-18）。其余值
（call result / container / yield resume）的放置由 `SlotLayout.Placement.*` 判成 `.stack`/`.frame`
（caller-result 委托是 `PlanTables` 的第四个来源，不建槽；loop-switch head 是合成块参数，不占槽；
`ret_ptr` 位置由 `PlanTables.decideRetLocation` 判成 direct 或 `ret_slot` 帧槽）。

### 3.4 帧版式：FrameLayout ↔ SlotLayout

| 问题 | 谁回答 |
|---|---|
| 帧有哪些槽、组秩、对齐、尾随 padding | `FrameLayout`（数据结构 + `assertLayout` + 序言发射原语） |
| 哪个值占哪个槽 | `SlotLayout`（有序布局相位 + 五张栈表） |
| 每个槽为什么存在 | `FrameSlotSource`（六成员：`alloc` / `call_result` / `resume_value` / `block_param` / `ret_slot` / `register_value`；组内字段数 = 六者之和） |

`FrameLayout` 有 22 个 `pub`（大半是 `append*Slot` 家族与序言发射原语），是本 pass 最大的导出面；
`SlotLayout` 只有 4 个 `pub`，但 `init` 把一串有序的布局相位串成一条路径（203 行 / 124 code / 11 标签行）。
`pub-visibility` 门是按"别的文件叫过这个名字吗"判的，所以 `FrameLayout` 的高导出面是**真的跨文件使用**，
不是余量。

### 3.5 失败通道：FailureChannel 是唯一出口

- `Failure` 顶层只有两类：`shape`（用户能改）与 `internal`（编译器自己的产出没过检查）。
  `internal.check` / `internal.decode` 是**归咎对象**，不是运输方式（`failure-handling.md` 裁定 2026-11-15）。
- `FailureSink.first` 是唯一的 `?Failure` 槽，`fail` 只在槽空时写（sticky，最早胜出），
  `absorb` 是 body 边界唯一的消费者。
- 拒绝走 `error.ZLoweringFail`，所以 `errdefer` 在每条拒绝路径上都生效。**这是选择 error 而不是
  值返回的全部理由**（`.failure` 值返回与 `FailureOr(T)` 已退役）。
- `abortCompilation` 是唯一的 always-on、`noreturn` 出口；`alwaysAssert` 失败时转给它。
  `unreachable` 本 pass **禁用**（release 下是 UB）。

阅读时按这张表核对每个新分支：普通谓词→`false`；嵌套 step 无法继续→`fail`；自检失败→`check*`
（回滚）；内部不变量→`alwaysAssert`/`abortCompilation`。**同一事实只能有一个通道**。

---

## 4. 数据所有权与生命周期（理解的第一判据）

### 4.1 AIR 表与借用

`lowering` 既读又增 `sema.air_instructions` / `sema.air_extra`，Zig 没有借用检查。纪律（`conventions.md`
§7.1）：**先算容量 → 一次性 `ensureUnusedCapacity` → 再借用 → 全程 `Assume*`**；体一律经 `BodyRef`
（偏移句柄）或 `BodyCursor`（循环形）持有。门 `borrows` 与 `view-liveness` 分别管"切片是否活过它的存储"
与"视图是否在 append 之后被读"。

阅读时的四个具体形状：
1. 循环体内 `const view = AirView.of(sema)`，循环体里又 append → 视图读的是已释放内存
   （`--debug` 下可能仍然"对"，`-OReleaseFast` 才炸）。
2. `BodyRef` 跨 append 是合法的（每次 `get()` 重算基址），把它的 `get()` 结果绑定到变量再 append 不合法。
3. `air_extra` 的 `appendBodyWords` 会把 header 与成员**一次预留**，因为第二次增长会移动调用方刚拿到的切片。
4. **跨调用不借**：`resolveValue`／`ensureFuncBodyUpToDate` 会重入 Sema（经它到达另一个体自己的
   `analyzeFnBodyInner`）。切片/view 不得跨过这类调用——被调体今天各自拥有 AIR 表，但那条前提在
   `PerThread` 里，而借用门对跨文件调用假定 pure。`CallSite.decode`／`TaskSpawn.SpawnSite.decode`
   是仅有的两个实例：偏移先存成值，重入之后重新取表再读。

### 4.2 谁能活过 body 边界

`PlanSession` 持有 `body_tree/plan/emission_order/spill/graph`；`BodyEmission` **借用**它们，拥有本半段的
`slot_layout/emitted_body/writer`、序言/发射状态（`base_refs`/`child_ty`/`frame_access`/`result_ptr`）
和两张 splice 表 `loads_before`/`store_by_def`。这条分工的理由写在
`BodyEmission` 的 doc 与 `SpliceTables` 的模块 doc 里：`BodyEmissionInput` 的 `defer` 必须比
`BodyEmission.deinit` 活得久，两张表由 prologue 写、emitter 读，所以类型归叶模块、实例归本半段。

`zfn_frame_types` 与 `zfn_param_facts` 是 BodyPipeline 跨函数存活的发布表，**按实例键**（不是模板键）。回滚时 `dropPublication` 负责删它们的键，
理由是"失败意味着什么都没登记"。阅读一个新增的 map 时先问：它随什么失效？谁在回滚时删它？

### 4.3 snapshot 的边界

`AirSnapshot.capture` 拷完整的 `instructions` tag/data 两列与整个 `air_extra`（包括 `main_block` 头和已被原位回填的载荷）。
它不碰 `zfn_frame_types`／`zfn_param_facts`（由 `dropPublication` 删）、不碰 `zcu.failed_analysis`。
所以"restore 之后一切复原"这句话**只对 AIR 表成立**。

---

## 5. 四处"读起来像缺陷"的契约

这一节是为了避免把已裁定的契约误读成缺陷。每一条都已在源码注释或活文档里成文，这里只做导航。

### 5.1 `alwaysAssert` 用得多的地方

`FrameLayout` 有 16 处、`PlacementAudit` 有 11 处、`EmissionOrder` 有 3 处（`InstTable`/`UsersIndex`/
`SpillAnalysis` 各 2–3 处）。它们不是"缺错误处理"：
这些检查失败意味着**编译器两层对编译器自己造的程序说法不一致**，用户的程序改不掉，所以带不回去
（`failure-handling.md` 的分桶表第 3 行）。`FrameLayout` 尤其：帧版式常量与 `lib/std/co.zig`
对齐，偏离即编译器自己的 bug。

### 5.2 `else => .escape` / `else => {}` / `return false`

`PointerFlow.useRole` 的 `else => .escape` 是 **fail-closed**：读不懂的 use 让局部进帧，
代价是帧字节，不是错码（`maintenance.md` §1.1）。同名形状的 `TagSets.non_register` 那条
`else` 才是 fail-open 面，由 `check-tag-placement.py` 与 `check-role-coverage.py` 双向对账。
`return false` 多数是普通谓词；具体分布以源码为准，不是契约；只有“普通谓词不匹配 → `false`”这条规则是契约。

### 5.3 读取点晚于定义点的隐藏操作数

`UsersIndex` 只回答"这条指令读不读某个定义"，并把读记在**指令自己的发射位置**上。现行 lowering
把跨挂起的 call-result/container/yield 读回放在 `SlotLoads` 的 reader 锚点；跨挂起保存的
thread id、TLS 指针与 `runtime_nav_ptr` 派生链按普通 spill value 存进 frame 槽后由 slot load 读回，
lowering 不做重定位、修补或 reader 侧 replay。不再有“在续点后重新解码 place”的 store 目的地准入。

### 5.4 顺序敏感的"缓存空表"形状

直接读一张还没填的表**不会失败**：它读到空表、答 `null`（方向安全），于是丢掉的只是那条优化，
而下游没有任何东西能把它和"规则真的拒了这一形状"区分开。`PlanTables.collectCallResults` 的委托表要等发射序与
users 索引建立后才填，`SlotLayout.placeCallResults` 又只在它之后读；判据与相位检查因此放在表的 owner 与布局入口，
不要留给外部调用点猜顺序。

---

## 6. 门与钉子的分配（改动时对应的门）

`work/gates.sh` 默认全量 47 门；下表只列**直接读 lowering 源码形状**的那些，以及它们各自漂移面：

| 漂移面 | 门 | 判定口径 |
|---|---|---|
| 容器枚举三处（`TagSets.body_container` / `InstView.childBodies` / `emitBody` / `recordBody`）不同步 | `body-containers` | 三个枚举必须同集合 |
| 操作数走查与上游 `Air/Liveness.zig` 不一致 | `walk` | schema 的 form 表与上游 liveness／固定记录逐 tag 对表 |
| AIR 载荷表（`InstSchema.rows`）漂移 | `air-data` | 上游 doc ＋ walker arm ＋ 窄成员行的 writer site 三方 |
| 新 tag 在两个角色表都没登记 | `role-coverage` | 与 `role-coverage-allowlist.txt` 双向对账，基线只缩不增；`useRole` 的 `null` 臂与 `Flow.classify` 的臂集合也必须相等 |
| emitter 把不认识的 tag 当叶子透传 | `tag-placement` / `terminator-arms` | 集合内每个 tag 要么有臂、要么在拒降名单 |
| 控制流边漏接 | `suspension-graph-arms` | 臂集合 = (container − lowered try) + branch + terminator + 两挂起点 |
| 形参 load 落点 | `param-load` | 五种 pin，每条 load 都必须被读 |
| call-result 来源与共享槽计数漂移 | `placement-reach` 精确计数组（含 `zcall-result-stack-shared` 共享 alloca 字节/对齐、`threadlocal` 保存值放置） |
| alloc 存储闭包 | `alloc-placement-reach` | 正反例 ＋ `address_escape` 断言 |
| `log.debug` 事件/字段漂移 | `log-schema` | 事件闭集、字段 snake_case、`PROMOTION_REASONS` 与 enum 相等 |
| 失败原点与返回值不同源 | `failure-origins` | origin log 只在 helper 内、首因只在边界 |
| 源码注释指向 `discussions/` | `source-doc-refs` | 源码注释必须自足 |
| `unreachable`／`.?` 这两种 release 下的 UB 拼法 | `unwrap` | 整份 pass 源码，注释/字面量抹空，`test` 声明按索引 span 豁免且两半都要在 |
| 门面与内部目录边界 | `import-boundaries` | 外部只 import `z_lowering.zig` |
| `pub` 余量 | `pub-visibility` | 每个 `pub` 都必须被别的文件叫过 |
| 单测注册与作用域 | `test-registration` / `test-scope` | 文件根作用域 ＋ 门面 `test` 块登记 |
| 合并源集 span 单位 | `source-set-rebase` | `lowering_sources` 每个 span 必须是绝对偏移 |

**形状自检**的最小门集：`./work/gates.sh --only unused-decls,source-layout,pub-visibility,unwrap`；主题问题按上表对应的一行取门。`--quick` 只是迭代档，核心 lowering 改动收口必须跑全量。

### 6.1 单测的定位

50 个 `test` 块（`SuspensionGraph` 12、`FrameLayout` 5、`Operands` 4、`EmittedBody` 5、`PointerFlow` 4、
`FailureChannel` 4、`AirWriter` 3，其余 1–2）。它们只钉**纯逻辑与边界形状**（空组、秩不回退、
"哪些指令算写者"），不代替语料：AIR 遍历/发射/运行期语义仍归 `run-tests`/`run-reject` 管
（`conventions.md` §2.1）。所以看到"这个新分支没有单测"时，先问它是不是一条运行期语义。

---

## 7. 逐文件卡片（阅读单位）

每张卡片的字段固定：**职责 / 上游 / 下游 / 它自己不做的事 / 改它会牵动 / 读它的第一处**。
"它自己不做的事"是这张卡片的主要价值：pass 的 34 个文件里，一半的误读来自把邻居的问题带进来。

### 基础层（叶子）

#### `FailureChannel.zig`（534 行，7 pub，4 test）
- **职责**：失败类型（`Failure`/`Error`/`FailureSink`）、断言原语（`abortCompilation`/`alwaysAssert`/
  `requirePresent`）、日志 scope（`log`）、六个 `Failure` 命名空间内的声明（`.decodeAir`/`.decodeAirFmt`/
  `.decodeCallee`/`.operandWalk`/`.decodeDrive`/`.emittedBody`，调用点按 decl literal 书写）。
  `spawnRefusal` 不在这里——它是 `TaskSpawn` 的 inline helper，拥有自己的 `spawn-refusal:` 事件；
  `logViolation` 归 `AirChecks.zig`。
- **上游**：`Air.zig`、`Zcu.zig`。
- **下游**：全 pass（29 个文件）。
- **不做**：诊断成文（`Diagnostics`）、回滚（`AirChecks`）、分类决策。
- **牵动**：`failure-origins`、`log-schema`、`failure-handling.md` 的诊断保留清单。
- **第一处**：`Failure` 的 doc——它写明"两类、内部分 check/decode"这一整套；再看 `FailureSink.first`。

#### `AirView.zig`（14 pub，0 test）
- **职责**：唯一 AIR 只读入口（`of`/`tagOf`）、偏移句柄 `BodyRef`/`BodyCursor`、
  `InstView.childBodies`、`fieldPtrOf`。原地写与 body 追加归 `AirWriter`。
- **上游**：`FailureChannel`。
- **下游**：24 个文件。
- **不做**：判据。它只回答"这条指令长什么样"。
- **牵动**：`body-containers`（`InstView.childBodies` 是四个枚举之一；`AirWriter.setPayload` 的 switch 是"本 pass 会重写
  哪些容器"的名单）、`borrows`/`view-liveness`（跨 append 纪律）、`air-data`（`Data` 列的成员选择）。
- **第一处**：`of` 与 `BodyRef` 的两段 doc——"每次重取"这条纪律的实体。

#### `TypeFacts.zig`（96 行，5 pub）
- **职责**：Sema 类型问答与类型派生 ref：`singleValueRef`（一值类型）、`paramNeedsSlot`、
  `enumFieldRef`、`naturalPtrType`、`resolveInferredErrorSetUnion`。
- **不做**：读 AIR（那是 `AirView`）。
- **第一处**：`singleValueRef` 的 doc——它把"零位"与"一值"两条路的差别写清了。

#### `TagSets.zig`（181 行，6 pub）
- **职责**：五个 tag 集合（`body_container`、`non_register`、`emits_nothing`、`reads_nothing`、`kept_void`）
  ＋ 编译期审计（`assertSubset`/`assertDisjoint`）。`count = 221` 让上游新增 tag 时 build 失败。
- **不做**：判据本身。集合是**问题的名字**，回答在 emitter/prologue 里。
- **牵动**：`tag-placement`、`role-coverage`、`body-containers`。
- **第一处**：`isRegisterValue` 的 doc——"用减法而不是枚举"的理由。

#### `InstTable.zig` / `UsersIndex.zig` / `SpillRecord.zig` / `SpliceTables.zig`
- **职责**：三个纯数据结构 ＋ 一对共享表。共同点是"**偏移/编号的稠密存储**"，都用 `no_value`/空列表
  编码"没有"。按指令索引稠密化的那两张（`InstTable`/`UsersIndex`）把越界写成显式且不对称的约定：
  查询答缺席，写入走 `alwaysAssert`，绝不静默改写答案。`SpliceTables` 的键稀疏（只有被 prologue
  切过的指令），所以用 hash map 而非稠密表；两张表的写侧（`LoadsBefore.add` 追加、`StoreByDef.set`
  拒绝同一 def 的第二个 store）、查询与释放归类型所有，覆盖由 `Emitter.assertSplicesLaid` 在 walk
  结束时对账。
- **不做**：判定。它们只存。
- **第一处**：`InstTable` 的模块 doc（为什么不用 hash map）、`UsersIndex` 的模块 doc
  （为什么它属于 `EmissionOrder` 而不属于自己）与 `SpliceTables` 的模块 doc（为什么这一对反而用 hash map）。

### 读取层

#### `Operands.zig`（1060 行，7 pub，4 test；行数为 2026-11-23 水线）
- **职责**：操作数走查的唯一实现（`OperandWalker.visit` / `visitDataHalf` / `visitExtraHalf` /
  `visitFixedRefs` / `visitMemberOperands`）、`walk`（四种上下文 find/replace/check/collect）、
  `scanMissedRefs`、`findRefPayloadOffset`。还包括发射后的定义可见性判据
  （`DefinitionVisibility`）。
- **API 边界**：`walk` 是完整走查入口，会补上 `z_call` 内层 call 的参数表；`visitOwnPayload` 只回答
  单条指令自己的 payload，供已扫完整份 AIR 或只检查已发射体的调用点使用。单目标窗口探针是
  `findRefPayloadOffset`，多目标一次扫完同一个窗口的是 `findPayloadRefIn`（`LoweredTry.lower` 的重指用它）。两个实例由工厂
  `OperandWalker` 的 `access` 参数（`enum { read_only, writable }`）参数化（`ReadOnlyWalker` /
  `WritableWalker`），**唯一**的写入口是 `writableRef`/`writableExtra`——`*const Sema`
  并不阻止写（`MultiArrayList.items` 按值取 header、`ArrayListUnmanaged.items` 是 `[]T` 字段），
  所以绕过这两个 supplier 的写不在类型检查之内。
- **走查单元**：tag 目录已退役——`visit` 只读一次 tag 做 `InstSchema.dataForm`/`payloadForm` 两次
  查询，Data 半边（`visitDataHalf`）与 extra 半边（`visitExtraHalf`）各按 form 一臂，新增 tag 是
  schema 行而不是 walker 编辑。固定版式的 extra 记录（`Air.Bin`/`Air.Cmpxchg`/`Air.StructField`/
  `Air.ZSpawn`…）由 `visitFixedRefs` 按"记录的前置 `Ref` 字段"走，窗口与计数都取自声明
  （`leadingRefCount`）；`Air.UnionInit` 的 `Ref` 不在前置位，单独写臂。尾随表（call 实参、spawn
  init 实参、aggregate、assembly、shuffle）仍逐个写在臂里，因为它们的长度来自记录里的计数词或类型。
- **上游**：`AirView`/`InstTable`/`TagSets`。
- **不做**：决定一个 use 意味着什么（那是 `PointerFlow`）。
- **牵动**：`walk`（schema 的 form 表与上游 liveness 逐 tag 对表）、`air-data`、`role-coverage`。
- **第一处**：`visit` 只剩两次 form 查询；要知道某个 tag 走哪半，读 `InstSchema.rows`，这里不会出现 tag。

#### `BodyTree.zig`（609 行，11 pub，2 test）
- **职责**：递归扫描 Sema 原始体，登记每个体的 `BodyInfo`（owner/kind/key）与 `yield_sites`；
  `max_body_nesting = 1024`；审计（`Audit`）与形状降级（`Reason`）。cleanup 在正常 walk 中作为
  `z_call` 的 child 登记，没有 post-walk 站点表。
- **不做**：发射顺序（`EmissionOrder`）、标签分配（`FlatPlan`）。
- **牵动**：`body-containers`（`walkBody` 的 body host 臂：8 种容器加 `z_call` cleanup slot）、`test-scope`。
- **第一处**：`walkBody` 的臂，每个臂借子体后调 `addBody`。

### 记录层

#### `FlatPlan.zig`（166 行，2 pub，1 test）
- **职责**：纯数据计划：每个体一个入口标签（`body_label_of`，体 0 = 标签 0）、每个容器一个
  join 标签（`join_label_of`）、每个挂起点一个续点标签（`continuation_label_of`）与稠密序号
  （`suspend_ordinal_of`）、`pc_ty` 自适应、循环的回边目标（`loop_body_of`）、try 替身归属
  （`lowered_try_of`），以及 `build` 自己扫描的操作数审计记录（`missed_refs`）。重建时替身表留在
  session 内由 `build` 接管，不重新发现替身。字段名一律带 `_of`（`_of` 前是被查出的
  值），所以"同结构里两种拼法"不再是读者要猜的事。
- **缺口不写进计划**：`build` 读不回某个体的成员时直接 `abortCompilation`（`BodyTree.tabledBodyRef`
  是同一判据的具名入口），因为体表由本 pass 自己登记，"登记了却读不回"没有任何用户可改的形状能
  造成，也不该变成计划里的一个字符串槽。
- **不做**：控制流走查、发射序和放置判据。唯一的审计扫描只产出 `missed_refs`，不回答任何
  放置问题。**它的顺序不是发射顺序，也不需要是**——标签是名字，不是位置。
- **第一处**：模块 doc 与 `build` 的 doc。

#### `EmissionOrder.zig`（483 行，5 pub）
- **职责**：`order`（发射序）、`first_of`/`next_in_body`（成员链跨子体）、`body_of_node`/
  `stand_in_body_of`、`suspend_points`、`branches_of`、`users`（唯一实例），以及 `buildUsersIndex`
  的两道拒绝（`ok = false` 与 `missed_refs`）；`SpawnFirstCalls` 也由这份发射序解码，避免 spawn
  载荷结构在放置层与装配层各有一份解码。
- **不做**：判定哪个值跨挂起（`SpillAnalysis`）、哪条边存在（`SuspensionGraph`）。
- **牵动**：`body-containers`、`walk`、`live-across-suspend-reach`。
- **第一处**：`recordBody` 的 `switch`——它必须与 `Emitter.emitBody` 下降同一组 tag。

#### `SuspensionGraph.zig`（1412 行，10 pub，12 test）
- **职责**：发射序 CFG（`offsets`/`succ`/`pred`）、挂起位集（`can_reach_suspend`/`cut_rows`）、
  `classifyCrossing`/`classifySuspendCrossing`（四态窄化）/`classifyReadToRead`、`crossesSuspend`/`isSameSegment`、
  `inCycle`/`driveRootsAtOrBefore`、`liveAcrossSuspend`（唯一的 back-edge 事件记录点）。
- **不做**：值级判定。它回答关系，不回答放置。
- **牵动**：`suspension-graph-arms`（12 个臂）、`SuspendCrossingFixture` 四条边界的单测、
  `live-across-suspend-reach`。
- **第一处**：模块 doc（segment 的定义 ＋ 两个 half 各自的反例形状）与 `build` 的 arm 目录。

#### `SpillAnalysis.zig`
- **职责**：从发射序与图推出 spill 集合；零宽定义经 `decode.air("spill-zero-width")` 拒绝。
- **不做**：分配槽（`SlotLayout`）。`SpillRecord` 只记录，分析在这里。

### 布局层

#### `CallSite.zig`（222 行，5 pub）
- **职责**：一个 `.z_call` 的解码结果（`CallArg` 配对、`frame_ty`、`callee_result_ty`）、
  `appendUserParamStores`（子帧形参区与 `StackParams` tuple 的唯一写者）、`relinkArg`（把重指后的操作数同步进站点拷贝）。
- **不做**：结果投递策略（`PlanTables`/`SlotLayout`）、帧的分配（`SlotLayout.ChildSlot`）。
- **第一处**：`CallArg` 的 doc——"用 callee 声明的类型而不是实参自己的类型"这条，是站点与 callee
  问同一个问题的全部理由；然后 `appendUserParamStores` 的 doc（`written` 游标与声明位置的区别）。
- **易误判**：`relinkArg` 只重指**单个**站点。别把它改成扫全部站点：另一个站点的读可能在
  terminator 之后或另一条臂上，写进去就是给它一个不支配它的操作数。

#### `PlanSession.zig`（262 行，6 pub）
- **职责**：把 `body_tree/plan/emission_order/spill/graph` 合成一次规划；`build`（含 `checkPlan`
  的八组对账）、`buildEmissionAnalysis`、`rebuild`（spawn 重建：保留 try 替身与 spill 槽号，
  重新派生其余表）。
- **不做**：帧、发射。
- **第一处**：模块 doc 末段——为什么叫 session 而不是 segment。

#### `PlanTables.zig`
- **职责**：站点与结果策略：`collectSites`（每个 `.z_call` 解一次 `CallSite`）、`collectCallResults`
  （仅 immediate `.ret`/`.ret_safe` + 解析后 UserRet 精确相同 + caller 有运行期结果位置 →
  `call_result_delegated`；其余 runtime-bit 站点进入 `call_result_requests`，包括无 reader 站点）、
  `collectCallTails`（cancel guard 是否冗余：`CallTailShape` + `callContinuationIsPureReturn` +
  cleanup body 无运行期指令；零宽 shape 只读到不产生 store 的返回，`.ret_load` 仅当 caller
  `ret_location == .none`）、`collectStorage`、`decideRetLocation` /
  `retLocationDecision`（`ret_ptr` 条件性 `ret_slot` 槽或 direct）。
- **两个时机**：`collectCallResults` 在 emission analysis 之后（要 users 索引与 callee fact），
  `collectCallTails` 在 `SlotLayout.init` 内缓存最终策略后调用；它们在同一个 session 上先后运行。
- **不做**：发射 load/store（`BodyPrologue`/`Emitter`）。
- **牵动**：`tests/zcall-store-delivery-*`、`zcall-result-early-write`、`zcall-result-stack-shared`、`placement-reach` 与 `zcall-tail-cancel` 门。
- **第一处**：`collectCallResults` 的 doc——"问的是已落定的读，所以它在 users 索引之后"。

#### `SlotLayout.zig`
- **职责**：帧版式 ＋ 三张栈表（`alloc_stack`/`call_result_stack`/`resume_value_direct`；zcall stack params 另有一个
  共享 storage alloca）＋ 共享 call-result stack alloca 的元数据（`call_result_stack_alloc/bytes/align`）
  ＋ `ret_slot`（本函数 `ret_ptr` 的 frame 结果槽）与 `ret_slot_ptr`（prologue 填写的字段指针）
  ＋ `alloc_anchor` 与 `allocAnchor`/`allocEmission` 的建立锚点／entry-zone 发射判定
  ＋ `FrameSignature`（重建对的证明）。
- **不做**：判决理由（`PointerFlow`/`SpillAnalysis`/`SlotLayout.Placement` 产出，这里只把判决变成槽）。
- **第一处**：`init` 的私有 helper 调用列表，按代码顺序是 pc 槽 → param 槽 → zcall stack storage →
  局部提升 (`promoteLocals`) → `placeRetSlot` → `collectCancelTails` → call-result 放置 → yield 放置 →
  spill 槽 → child 槽；`ret_location` 决策本身
  在 `PlanTables.decideRetLocation`，不在 `init` 内。
  **调用顺序本身是契约**：`collectCallTails` 读已落定的委托表；`placeRetSlot` 把前置分析决定的
  `ret_slot` 槽放进 locals；call-result 放置只按读者跨挂起选择 `.stack`/`.frame`。`FrameSignature.assertMatches`
  的 operand 扫描同时覆盖展开追加的指令和 `TaskSpawn.expand` 报告的原位改写索引，并重算 `ret_ptr`
  结果位置决定与发布时一致。

#### `FrameLayout.zig`（599 行，22 pub，5 test）
- **职责**：帧的数据结构（`types/values/aligns/local_sources`、组起点、秩）、`assertLayout`、
  序言发射原语（`emitFrameAccess`/`emitParamFieldPtr`/`appendParamLoad`/`emitResultPointer`/
  `emitEntryDispatch`）、`assertPrologueSlotsWritten`。
- **不做**：决定哪个值占哪个槽（`SlotLayout`）。
- **第一处**：`appendLocalSlot` 的签名（它带 `FrameSlotSource`，那是"为什么在这个组里"的唯一记录）。

#### `PointerFlow.zig` 与 `SlotLayout.promoteLocals`
- **职责**：`PointerFlow` 拥有共享指针派生闭包（`State`/`UseRole`/`Flow`/`FlowInput`/`Placement`/
  `PromotionReason`/`RootKind`），同时服务 `.alloc` 与合并的 `.ret_ptr` 根；`.alloc` 根的建立锚点
  由 `allocEstablishmentAnchor` 判定并随 `Result.anchor` 返回（最早非 silent use 是支配其余 use 的
  直接初始化 store 时用该 store，否则保持 `.alloc`）。`SlotLayout.promoteLocals` 消费 `.alloc` 根，
  把 anchor 记入 `alloc_anchor`，并把 `alloc-state-join`/`alloc-escape`/`alloc-promotion` 集中记录在
  同一阶段，随后保留或分配 frame 槽。`SlotLayout.allocAnchor` 是最终体复验与 `FrameSignature` 共用的锚点
  查询；`SlotLayout.allocEmission` 统一决定 `.alloc` 定义落在 prologue entry zone 还是原 body 成员位置，
  hoisted alloc 的定义也支配全部 debug record。
- **注意导出面**：`.alloc` 根日志与槽落位集中在 `SlotLayout.promoteLocals`；`PointerFlow` 只导出
  `Placement`、`PromotionReason` 与需跨文件调用的入口，闭包内部词汇保持文件私有。
#### `PlacementAudit.zig`（570 行，2 pub）
- **职责**：放置的账：`report` 跑七个值族的事件（`alloc`／`call-result`／`ret-location`／
  `resume-value`／`block-param`／`loop-switch`／`register-value`），再把它们合成 `locals-placement` 的帧组视图；
  两半对账是它自己的断言——每个事件的 placements 划分它所覆盖的值，帧那一半必须与
  `FrameLayout.local_sources` 逐组相等。`reportFrameBytes` 另出 `frame-bytes`／`frame-padding`
  两条（组分解与组间空隙），是诊断而不是判据。`reportFrameBytes` 留在布局相位；`report` 跟在 spawn
  重建之后，因为寄存器值的分母取重建后的 spill。
- **不做**：判决（放置由 `PointerFlow`／`SlotLayout.Placement`／`SpillAnalysis` 定）、发射、诊断成文。
  它只把已定的结论变成可读的计数，断言是它自己的证据链（两半不一致就不出数）。
- **牵动**：`log-schema`（`<kind>-placement:` 七条与两条帧事件）、`placement-reach` 与
  `frame-bytes.py`（读这些计数）、`FrameLayout.local_sources` 的六个来源。
- **第一处**：模块 doc 与 `report` 的两条 `alwaysAssert`（"两半一致时计数才是证据"就是它们）；
  再看 `alloc` 与 `locals-placement` 的形：一个是取值族，一个是帧组，不是同一把尺子。

### 发射层

#### `BodyPrologue.zig`（967 行，6 pub）
- **职责**：六个 `place*`/`rewrite*` 相位：`rewriteStorage`（形参 / 提升局部 / ret_ptr 的使用重指）、
  `emitSpills`（spill 槽指针 ＋ store 记录）、`serveValueContainerReads`、`serveCallResultReads`、
  `serveYieldReads`、`serveZeroWidthReads`。
- **不做**：判决。它执行 `SlotLayout` 与各分析已下的判决，并把替换记录进 `loads_before`/`store_by_def`。
- **牵动**：`param-load`（五种 pin）、序言 all-uses sweep 的**最末位置**（`redirectUses` 必须在所有
  放置之后，`maintenance.md` §1.2.8）。
- **第一处**：`rewriteStorage` 的 doc（它列出三态放置：reader 旁 / 容器 preheader / 序言；cleanup body 的 reader 走普通 body 规则，没有自己的锤点）。

#### `Emitter.zig`（1148 行，4 pub）
- **职责**：体走查（`emitBody`）＋ 每个 tag 的专属臂：`emitChildCall`（zcall 站点的完整相位）、
  `emitCancelGuard`、`emitSwitch`/`emitSwitchDispatch`、`emitTryArm`、`emitRet`。
  出口尾由 `emitExitTail` 统一追加：done/yield 出口对先于每个站点的 yielded 边，边的 flush 已收回私有。
  `deinit` 释放本文件创建的两张表，`cleanupBodiesSpliced` 是给装配层的计数读数。
- **不做**：决定放置（问表）。
- **牵动**：`tag-placement`、`terminator-arms`、`body-containers`（`emitBody` 是四个枚举之一）、
  `dispatch-shape`、`zcall-{frame-transfer,pc-store,tail-cancel}`。
- **第一处**：`emitBody` 的成员循环——它是"发射序 = 记录序"的实体；然后 `emitChildCall`。

#### `AirWriter.zig`（458 行，29 pub，3 test）
- **职责**：AIR append 原语工厂：`appendInst` 及一族具名 append（`appendStore`/`appendCall`/
  `appendSwitchBr`/`appendZCondBr`/...）、`setMainBody`。
- **不做**：决策与顺序。它只保证"一次 append 的载荷写全"。
- **第一处**：`appendSwitchBr` 与 `SwitchCasePlan`——switch 载荷是全 pass 手写字节最多的地方
  （三个单测就在钉它）。

### 装配层

#### `EmittedBody.zig`（979 行，3 pub，5 test）
- **职责**：提交前的三道自检：`check`（成员重复、`z_label` id 重复、未建模 operand、
  支配、槽对齐、出口对）、`assertAllocPlacements`（放置判据在最终体上的重放）、
  `assertHiddenRegionsStayTyped`（ABI 三区间不被跨区访问）。内部还带一套 dominator 区间
  （`dominatorIntervals`/`dfsPostorder`/`buildPredecessors`/`computeImmediateDominators`）与四个单测。
- **不做**：它是**验证者**，不改 AIR。发现的违规以 `Failure.Internal.Check` 返回（`check`）
  或 `abortCompilation`（无 `Failure` 成员可装的那两条 assert）。
- **牵动**：`failure-origins`（每条 verdict 有自己的族 token）、`air-data`、`live-across-suspend-reach`。
- **第一处**：`check` 的参数表——它把"要证明什么"列成了参数（frame ptr、result ptr、两个出口 label、
  `missed_refs`），读这张表就知道这个验证器覆盖什么、**不覆盖什么**（LLVM IR 的 SSA/支配细项归 LLVM verifier）。
- **易误判**：`assertAllocPlacements` 拆成 `assertStackUsesOf`/`assertLaidDownStackUse`/
  `assertAppendedStackUse` 三层，读起来像"又算了一遍放置"；它只重放判据（发射序的 `pos_of` 与
  `crossesSuspend`），不改 AIR，也不是缺陷。

#### `Pass.zig`（212 行，1 pub）
- **职责**：入口：数 z 指令、两条 alwaysAssert（`z_yield`/`z_task` 只能在 zfn 内）、
  zcall×yield 混用的 `abortCompilation`、分派 zfn 与普通函数两条路、`AirChecks.assertLowered`、
  终局报告三分支。
- **不做**：任何具体改写。
- **第一处**：`lowerFnBody` 的长注释——它把"为什么普通函数只展开 drive/spawn 而 zfn 全在事务里"
  写成了契约。

#### `BodyPipeline.zig`（800 行，1 pub）
- **职责**：`lowerZFnBody`（snapshot 事务边界）与 `lowerZFnBodyInner`（九相位的顺序声明）＋
  `BodyEmission`（layout/publish/expand/auditPlacement/prologue/emit/verify 七个方法）＋ `LoweredTry.lower`＋
  `splitBodyParamInsts`/`ParamFact.assertArgSequence`/`lowerZTaskInst`。
- **不做**：具体的版面与发射（都在被调方）。
- **第一处**：`lowerZFnBodyInner` 的相位注释表——它是本文件的全部内容。

#### `TaskDrive.zig`（580 行，1 pub，1 test）
- **职责**：`@resume`/`@cancel` 的展开（普通函数与 zfn 共用）：`decodeDriveInput`、`emitDriveGuard`
  （按 build mode 决定 safety）、`emitSequence`、`emitDriveCalleeOperands`。
- **不做**：zcall（那是 `Emitter.emitChildCall`）。
- **第一处**：`emitDriveGuard` 的 doc——门卫合成与否只看函数级 optimizeMode。

#### `TaskSpawn.zig`（868 行，3 pub）
- **职责**：`@spawn` 展开：`SpawnSite.decode`（30 条 guard 拒绝）、`expandSpawnOne`（head/ctx/frame/
  result/首驱/splice）、`emitSpawnResultOperand`、`assertSpawnHeadFieldsWritten`；`Expansion` 同时交出
  展开站点数与被原位改写的 z 指令索引，后者交给 `FrameSignature` 的 operand 扫描。
- **不做**：帧版式（问 `SlotLayout` 已发布的类型）。
- **牵动**：`run-tests.sh spawn`、`perf-baseline.md` §2.13、`FrameSignature` 的重建证明。
- **第一处**：`expandSpawnOne` 的相位注释——它是 spawn 的全部顺序。

#### `TaskAbi.zig` / `ZFnAbi.zig`（拆分前单模块于 2026-11-23 水线为 657 行、16 pub）
- **职责**：`TaskAbi` 拥有 task head ABI：`Head`（解析结果）与 `Head.resolve`（解析字段后按**字段名**解析、证明 state 变体序并封闭字段/变体集合）、
  `Layout` 常量、`StateIndex`、`SizeSite`／`abiSizeOrFail`、`emitStateAccess`/`emitResumingPayloadPtr`、
  `emitCancelPtr`/`emitCancelAccess`（`Task.canceling` 的指针与 load 的唯一派生处，spawn/drive/zcall guard/终态四处共用）、
  `emitTerminalSequence`（读 Sema 与 `z_ctx_ty` 一同发布的已验证 `on_finish` nav/指针类型）、`publishedType`。
  `ZFnAbi` 拥有 zfn ABI：`z_hidden_param_count`／`ZHiddenParam`、`ParamInsts`、`hiddenParamType`、
  `DriveStatusIndex`／`publishedDriveStatusType`、`BaseRefs`、`nullParamsRef`。
- **不做**：spawn 与 drive 的相位；不再自己查 `on_finish` 声明；task head 与 zfn ABI 互不越界（`TaskAbi` 只向 `ZFnAbi` 取隐藏参数签名校验）。
- **第一处**：`TaskAbi.Head.resolve` 的 doc——"不信任声明位置"这条（按名寻址）。

#### `InstLoc.zig`（717 行，9 pub，3 test）
- **职责**：任意 AIR 指令的定位与写回：`locateBody`/`bodyContaining`/`writeBodyAt`/`spliceAtLoc`、
  `locateNextExpansion`（drive/spawn 两类，返回 `LocatedExpansion` = 指令 ＋ 位置）、`replaceZWithNoOp`、
  以及 cleanup/switch/cond arm 的专用写回。
- **不做**：判据。它回答"在哪、怎么原位改写"，不回答"该不该改写某条指令"。
- **牵动**：`body-containers`（`locateNextExpansionRec`/`locateInstRec` 必须到达同一组 body-hosting tag，
  并且都委托 `singleBodyWindow`）。
- **第一处**：模块 doc 的 `(TagSets.body_container − {try*}) ∪ {z_call}` 那条集合算术，以及 `InstLoc` 字段里的
  `key: BodyKey`——第二标识与 `BodyTree.BodyInfo` 同编码，所以定位器与体树不会把同一个 arm 编成两个号。
- **易误判**：两个 walker 的遍历契约相同（都是"进入一个体、比较它的成员"，宿主字段沿递归下传），
  `locateBody` 因此不需要先单独扫一遍 main body；`findNextExpansion` 的旧名与它"只返回指令、位置靠
  `locateBody` 再走一遍"的旧形状都已退役——那是每一个站点付两遍 DFS 的来源。

#### `AirChecks.zig`（3 pub，2 test）
- **职责**：`checkLowered`（引用完整性 ＋ 零未降 z 指令）、
  `assertLowered`（每一 build mode 都跑的表自洽 tripwire）、`checkEmitOrder`（发射序 DFS），以及
  `logViolation`（写 `air-check:` 行并把 `LoweredAirViolation` 原样返回）。
- **不做**：`EmittedBody` 的语义检查（那是发射后自检）。
- **第一处**：`assertLowered` 的 doc——写"为什么每模式都跑"。回滚由 `BodyPipeline` 的 `AirSnapshot` 拥有。

#### `Diagnostics.zig`（245 行，3 pub，2 test）
- **职责**：`reportFailure`（shape 与 internal 两族措辞永不共用）、`scanUnlowered`（计数与命名同源）。
  `internal.check.operand_walk` 的 ICE note 点名走查覆盖不到 tag：每个 tag 都有 schema form，所以它
  只能由走查自己的自检产生。
- **不做**：分类（`Failure` 已在别处成形）。
- **第一处**：`reportFailure` 的 doc——"recorded failure 胜于 unlowered 指令"。

---

## 8. 横切问题（按主题读，而不是按文件）

这一节回答"同一类缺陷会出现在哪些文件"。它们都是**跨文件对表**才能发现的形状：

1. **tag 集合的四个副本**：`TagSets.body_container` / `InstView.childBodies` / `Emitter.emitBody` /
   `EmissionOrder.recordBody`。漏一处，后果按 `check-body-container-lockstep.py` 的 doc 分四档，
   最安静的一档是把 container 当叶子透传给后端。
2. **tag 角色的三个副本**：`TagSets.non_register`（emitter 不保寄存器）/ `PointerFlow.useRole`
   （一次 use 的角色）/ `PointerFlow.Flow.classify`（状态相关的那半）。第三张表只补 `null`，
   缺 arm 是 abort 而不是 escape。
3. **`payload` 形状的两个副本**：`InstSchema.rows` 与 walker 的 arm（窗口宽度由前者推导）。
   读错窗口 = 读到别的字节，而切出来的东西仍然"看起来像代码"。
4. **失败通道的四件事**：`Failure` 的类、`fail` 的 sticky、`absorb` 的边界、`decode*` 的 origin。
   改任一个都要同批改 `failure-origins` 门与 `failure-handling.md` 的表。
5. **日志词汇**：54 处 `log.debug`（当前无 `log.err`），**38 个事件名**（`check-log-schema.py` 的 `EVENTS` 与
   `failure-handling.md` 的「诊断」段必须与它相等；`FIELD_KEYS` 83 个键）。放置家族是八个
   （`alloc-placement`/`call-result-placement`/`ret-location-placement`/`locals-placement`/
   `register-value-placement`/`block-param-placement`/`resume-value-placement`），
   每个都是 `total` ＋ 该族的放置档 ＋ 该族的 `*_bytes`。**事件名是工具的接口**，先改门与解析器再改代码。
6. **`unreachable`／`.?`**：两者同一个承诺、同一个 release 行为（UB）。值位置写 `requirePresent`，
   其余写 `abortCompilation`/`alwaysAssert`；门 `unwrap` 扫整份 pass 源码并钉住两条。
7. **上限值**：`max_body_nesting = 1024`、`z_hidden_param_count = 3`、`TagSets.count = 221`、
   `alloc_size: u32`/`alloc_align: u16`。前三个是编译期断言（上游加了 tag 就红），后两个是
   `shape.spawn` 的两档拒绝（`frame_too_large`/`alignment_too_large`）——它们不是“实现限制”，
   是 ABI 字段宽度。

---

## 9. 建议阅读路径

1. **先读这张卡片**（§7）确认职责边界，再看 §3 相应行确认它不该回答什么。
2. **按“线”读**：这个文件在 §2 的哪个相位被调用？它之前/之后各是什么？顺序错会怎样（§2 表的第四列）。
3. **按"通道"读错误路径**：每个 `fail`/`abortCompilation`/`alwaysAssert` 都问一句"用户能改吗、
   能带回去吗"（§3.5）。把误读写成结论，结论本身就成了缺陷。
4. **按"对表"读 tag 相关的 switch**：它属于 §8 的哪一组副本？同组还有哪些枚举？
5. **按"借用"读循环与长函数**：循环体内是否 append？视图是否跨语句？`BodyRef.get()` 的结果是否被
   绑进了变量？（§4.1）
6. **按"读者"读注释**：本仓的注释密度是要求而不是冗余（`lowerFnBody` 的 own 行里 code 只占 77 行，
   长度来自 rationale）。**读一条长注释时不要先想删，先问它承载的那条规则还成立吗。**
7. **核对形状门集**：`--only unused-decls,source-layout,pub-visibility,unwrap`；主题问题按 §6 表取对应门。

### 9.1 每个文件的先读位置与常见误读

下表的"先看"是**第一个该打开的地方**，不是文件的开头。

| 文件 | 先看 | 最容易误判 |
|---|---|---|
| `Pass.zig` | 终局报告的三个分支（unlowered / 回滚无残留 / 正常） | 以为 `assertLowered` 能看见悬垂索引 |
| `BodyPipeline.zig` | 九相位表 ＋ `BodyEmission` 七方法 ＋ `AirSnapshot` 事务边界 | 以为 `LoweredTry.lower` 应该在布局之后 |
| `TaskDrive.zig` | `emitDriveGuard`（build mode 决定 safety） | 以为 guard 恒合成 |
| `TaskSpawn.zig` | `expandSpawnOne` 的相位注释 ＋ `spawnRefusal` 的两档 | 以为 30 条 guard 是不可拆的坏味道 |
| `TaskAbi.zig` | `TaskAbi.Head.resolve`（按字段名、不信声明位置）＋终态钩子的已验证 tuple | 以为它可以读 `@Task()` 的字段索引，或自己再查一次 `on_finish` |
| `ZFnAbi.zig` | `hiddenParamType` 与 `DriveStatus` 端点派生 | 以为隐藏参数类型在各站点各自拼装 |
| `Emitter.zig` | `emitBody` 的成员循环 ＋ `emitChildCall` | 以为 `emitBody` 自己在做放置 |
| `BodyPrologue.zig` | `rewriteStorage` 的四态 ＋ `redirectUses` 的最末位置 | 以为序言可以随时 sweep |
| `FrameLayout.zig` | `appendLocalSlot`（带 `FrameSlotSource`）＋ `assertLayout` | 以为 22 个 `pub` 是余量 |
| `SlotLayout.zig` | `init` 的私有 helper 调用列表（顺序是契约） | 以为 `collectCancelTails` 是多余包装 |
| `PointerFlow.zig` | `useRole` 表 → `Flow.classify` 表 | 把两张表当一个 |
| `PlanSession.zig` | `checkPlan` 的八组对账 | 以为标签顺序 = 发射顺序 |
| `PlanTables.zig` | `collectCallResults` → `collectCallTails` 的两个时机 | 以为 cancel guard 在解站点时就定了 |
| `EmissionOrder.zig` | `recordBody` 的 switch ＋ `buildUsersIndex` 的两道拒绝 | 以为 users 索引能回答"读在哪个点" |
| `SuspensionGraph.zig` | 模块 doc ＋ `build` 的 12 臂目录 | 以为 `forward` 与 `back_edge` 可以合并 |
| `SpillAnalysis.zig` | `analyze` 的候选过滤 | 以为它会分配槽 |
| `FlatPlan.zig` | 模块 doc（四组记录：标签 / ordinal+pc / provenance / audit） | 以为 `missed_refs` 是外部临时量，或扫描顺序需要等于发射顺序 |
| `LoweredTry.zig` | `StandIn`／`Table`／`lower` | 以为替身是体成员 |
| `FrameSignature.zig` | `capture` 与 `assertMatches` 的四个 off-frame 集合 | 以为证明属于帧布局 |
| `SlotLoads.zig` | `groupReaders` 的分组规则 ＋ `insertSlotLoads`／`installGroupedLoads` 的锚点与发射 | 以为 `serve*Reads` 自己铺 load |
| `OriginMarks.zig` | `resolve` 把 emitter 写的 mark 变成按发射位置的归属表 | 以为 `assertGraphEdges` 能凭发射序猜出 AIR 指令 |
| `BodyTree.zig` | `walkBody` 的 8 个臂 ＋ `downgradeShape`/`downgradeAudit` | 把"降级"当失败 |
| `Operands.zig` | `visit` 只做两次 form 查询；form 臂在 `visitDataHalf`/`visitExtraHalf`，窗口由 `InstSchema.rows` 推导 | 顺序读到字符串里的 `{` |
| `InstLoc.zig` | 模块 doc 的集合算术 ＋ `InstLoc.key` | 以为 `try_body` 会被定位/写回；以为两个 walker 的遍历契约不同（一个比较自己、一个只比较孩子） |
| `AirChecks.zig` | `assertLowered` | 以为 restore 也恢复 `zfn_frame_types`（restore 现在在 `BodyPipeline`） |
| `Diagnostics.zig` | `reportFailure` 的两族措辞 ＋ `operand_walk` 的 ICE note | 给新 tag 随手加一句措辞（tag 目录已退役，没有可加的措辞） |
| `FailureChannel.zig` | `Failure` 的 doc ＋ 六个 `Failure` 声明 | 把 `spawnRefusal` 拆成按 payload（它不在本文件）；把 `AirChecks.logViolation` 搬回来 |
| `AirView.zig` | `of` 与 `BodyRef` | 以为 `BodyRef.get()` 可以绑定后跨 append |
| `AirWriter.zig` | `appendSwitchBr` ＋ `setBlockBody`／`setMainBody` 与三个 switch 单测 | 以为 `AirView` 也能原地写 AIR |
| `TypeFacts.zig` | `singleValueRef` 的"零位 vs 一值" | 把两者当一个谓词 |
| `TagSets.zig` | `comptime` 审计块 ＋ `isRegisterValue` | 用枚举而不是减法加集合 |
| `InstTable.zig` | 模块 doc（为何不用 hash map）＋ `set`/`setOnce` 的写侧不变量 | 以为 `set` 与 `get` 的越界约定相同（写是 always-on 断言，读答缺席） |
| `UsersIndex.zig` | 模块 doc（为何属于 `EmissionOrder`） | 在索引建好后继续 add |
| `SpillRecord.zig` | `resetPreservingSlots` | 在重建时重编 spill 槽号 |
| `SpliceTables.zig` | 模块 doc（两张表一个契约）＋ `assertSplicesLaid`（登记数 = 铺下数） | 以为它们只是两个 map |
| `PlacementAudit.zig` | 事件与 `FrameLayout.local_sources` 的两半对账 | 以为计数是日志而非证据 |

### 9.2 已裁定的设计边界与常见误读

- 「`alwaysAssert` 应该改成返回错误」——见 §5.1。
- 「`else => .escape` 是漏写」——见 §5.2。
- 「`SlotLayout.init` 太长，应该拆」——它已是相位脚本（`appendPreambleSlots`/
  `placeZcallStackParams`/`promoteLocals`/`placeRetSlot`/
  `collectCancelTails`/`placeCallResults`/`placeResumeValues`/`placeSpilledValues`/`appendChildSlot`），`init` 只剩调用序，就是契约；
  四组决策彼此独立，不合并。
- 「`Operands.visit` / `PointerFlow.useRole` / `Flow.classify` / `SuspensionGraph.build` /
  `BodyTree.walkBody` / `EmissionOrder.recordBody` / `TaskAbi.Head.resolve` / `expandSpawnOne` /
  `Emitter.emitChildCall` / `SpawnSite.decode` / `Emitter.emitBody` 太长」「`locateNextExpansionRec` /
  `locateInstRec` / `splitBodyParamInsts` 嵌得太深」——已退役：判词、读数与重开判据在
  `closed-issues.md` 的“拆分 lowering pass 的长函数与深层嵌套”条目。
- 「这里没有单测」——先确认它不是运行期语义（§6.1）。
- 「PlanTables 与 SlotLayout 的顺序相反才是对的」——现行顺序是 `PlanTables.collectCallResults` 后 `SlotLayout.placeCallResults`；不再存在跨 `PlanTables`/旧 `Delivery` 的文件环。
- 「`TagSets.count = 221` 是手工维护的清单」——它是上游 tag 数的编译期钉，上游合并时故意红。
- 「`Placement.valueContainerStaysInSegment` 的 D×R 次 `liveAcrossSuspend`（每个 anchor 换一次
  scratch 重建）是立方级热点」——实测不是（2026-11-26，本机 Debug，临时插桩：`SlotLayout.init`
  入口计时 + 两类 scratch 重建计数，读完即删）。一个 body 的整个 `SlotLayout.init` 是 5–53 µs，其中
  挂起查询最多 63 次、每次重建约 0.3 µs（`manyarg-64-cross` 63 次重建合计 20.6 µs），同一用例的整份
  编译约 4 s。按维度拆键与无剪枝表复用已落地：前者让定义查询之后的分组读回查询少重建一次
  `reach`，后者让没有续点能到达的定义与所有读锚点共用一张只建一次的表（`ensureScratch`/
  `resumeRows`）；剪枝会改变行的锚点仍按定义重建。
- 「`Emitter.emitSwitch` 里 switch 载荷手写字节太危险」——`SwitchCasePlan` 与三个单测就是为此；
  改它要跑 `dispatch-shape` 与 `body-containers`。

---

## 10. 一句话总结

`src/z_lowering` 的 34 个文件读起来像 34 个模块，实际是**一条九个相位的流水线 ＋ 六组跨文件对表**：
流水线的顺序只在 `BodyPipeline.lowerZFnBodyInner` 声明一次，对表的成员由 `TagSets`、`Air/Liveness.zig`
与 `Air.zig` 派生、由门守着。理解这套 pass 的关键不在"这个函数写得好不好"，在**这个文件是不是仍然只回答
它该回答的那个问题**——而回答这个问题的判据全在 §3 与 §7 的"它自己不做的事"一栏里。

> 用法：每次阅读取一个文件，先读本文 §7 对应卡片与 §9.1 的先读位置，再打开源码。
> 发现本文与源码不一致时，**以源码和活文档为准**，并同批修正本文（§8.7 的"讨论档跟着当前树走"）。
