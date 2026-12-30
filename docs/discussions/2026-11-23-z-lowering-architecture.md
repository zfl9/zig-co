# `src/z_lowering` 架构与阅读指南

> 记录日期 2026-12-22；结构测量值取自当前树：`src/z_lowering.zig` facade 65 行，
> `src/z_lowering/` 46 个内部文件、27,229 行（含 inline test）。
> 性质：**架构设计记录与代码阅读指南**；只作参考、不作判据。
> 本文回答打开一个文件之前该知道的事：它服务流水线的哪一段、上游是谁、下游是谁、
> 改它会牵动哪些 gate 与锁定用例、哪些地方读起来像缺陷其实是别处的契约。
> 行号、函数规模与计数会随重构漂移；重取用 `work/instruments/source-metrics.py` 等现有仪器，
> 不从本文的数字反推行号。

---

## 0. 一句话模型

`src/z_lowering` 把 **Sema 发出的、带 z 指令的 AIR 体**，就地改写成 **普通 AIR 体**：
一个 zfn 变成一个使用 zfn ABI 的普通机器函数，一个含 `@spawn`／`@resume`／`@cancel` 的
普通函数被就地展开。改写分五段，**一条 zfn 体走全部阶段，普通函数只展开 drive/spawn**：

```
        ┌── 识别（只读） ──┐   ┌── 规划（只读） ──┐   ┌──── 变异/布局 ────┐   ┌── 发射 ──┐   ┌── 自检 ──┐
Sema ──►│ Pass 计数/分类    │──►│ Plan: BodyTree    │──►│ BlockParams 物化   │──►│ 序言 +  │──►│ EmittedBody │──► codegen
AIR     │ 普通函数: drive/  │   │ LabelTables       │   │ frame layout/槽分配      │   │ 平坦走查 │   │ AirChecks   │
        │ spawn 原地展开    │   │ EmissionOrder     │   │ spawn 展开/重建    │   │ 两条出口 │   │             │
        └──────────────────┘   │ SuspensionGraph   │   └────────────────────┘   └──────────┘   └─────────────┘
                               │ SpillAnalysis     │
                               │ CallSites         │
                               │ ValueRequests     │
                               └───────────────────┘
```

一条不变量贯穿五段：**只读相位不增长 AIR，增长之后的读不再用旧视图**。`Session.assertNoAirGrowth`
把这条线写成可断言的边界：相位 1–2 结束时表长必须与入口相等，否则 `abortCompilation` 报
`plan layer appended AIR tables before the first growth`。线的一侧是"可以持有切片"，另一侧是
"每次读都要重新取视图或按索引"（`docs/code-rules.md` §11 的 `air_extra` 借用纪律）。
**阅读一个文件时，先判断它在线的哪一侧。**

扁平 CFG 发射器的完整设计记录见 `docs/discussions/2026-12-17-flat-cfg-emitter.md`；
块参数（`z_label(T)`／`z_br` 分支实参）的设计与落地见 `docs/discussions/2026-12-18-block-params.md`；
zcall 结果放置收敛与 `.stack` 共享槽见 `docs/discussions/2026-12-18-zcall-result-placement.md`。

---

## 1. 层与依赖

依赖是契约（`maintenance.md` §1.0），不是观察。按"能被谁 import"排：

| 层 | 文件 | 一句话职责 |
|---|---|---|
| 叶子 | `FailureChannel` | 失败类型、断言原语、日志 scope |
| 叶子 | `TagSets` | tag 集合与编译期审计（`count=223`） |
| 叶子 | `AirView` | AIR 视图、`BodyRef`/`BodyCursor`、extra 区间边界检查 |
| 叶子 | `InstSchema` | tag → `DataForm`/`PayloadForm` 单表 |
| 叶子 | `TypeFacts` | Sema 类型问答与类型派生 ref |
| 叶子 | `InstTable`/`UsersIndex`/`SpillRecord`/`SpliceTables`/`OriginMarks` | 稠密表、def→users 反向边、spill 记录、两张 splice 表、发射归属标记 |
| 叶子 | `ZFnAbi` | zfn ABI 常量、隐藏参数类型、`BaseRefs` 派生 |
| 读取 | `InstView` | typed AIR/payload 解码、`Window` 读取、`switchFold`/`childBodies`/`isEmittedRead` |
| 读取 | `AirWriter` | AIR append 与原地写原语工厂 |
| 读取 | `InstWriter` | 先解码旧载荷再重写 tag/data/body/cleanup slot |
| 读取 | `Operands` | 操作数走查（find/replace/check/collect）与 `DefinitionVisibility` |
| 读取 | `BodyTree` | body 树扫描与成员/父链/switch arm 查询 |
| 记录 | `LabelTables` | 标签、挂起点、continuation 编号、pc slot 类型 |
| 记录 | `LoweredTry` | try 替身表与 producer |
| 记录 | `EmissionOrder` | 发射序、users 索引与 `readersOf`、成员链、body 归属、spawn 首驱集合 |
| 记录 | `SuspensionGraph` | 发射序 CFG、挂起位集、四态跨挂起分类与 `zInstResultStaysInSegment` |
| 记录 | `SpillAnalysis` | 跨挂起寄存器值/块参数集合与计数 |
| 记录 | `BlockParams` | 物化 `z_label(T)` 表（源容器 join、loop-switch head、stack-merge） |
| 记录 | `PointerFlow` | 共享指针派生闭包：`.alloc` 根与 `.ret_ptr` 根 |
| 布局 | `FrameLayout` | 帧槽列、`GroupWindow`、对齐、`frame_ty` 与序言发射原语 |
| 布局 | `CallSite` | 一个 `.z_call` 的解码结果与子帧参数区写入 |
| 布局 | `ParamFact` | 每参数传递事实（`none`/`stack`/`frame`）与 `StackParams` 类型 |
| 布局 | `CallSites` | `z_call` 解码、stack merge 站点、call-result 策略与帧槽、stack/frame 分类与 ABI summary、取消/零宽调用策略 |
| 布局 | `ValueRequests` | body 派生的 alloc/ret_ptr/resume 请求、零宽分类，以及 ret-location / alloc / resume 的放置判决与槽表 |
| 布局 | `SpawnAllocs` | spawn 展开追加的 per-site `StackParams` 栈 alloc 集合（独立于源 alloc 请求） |
| 布局 | `Storage` | 存储查询视图与有序布局构造：借用 `FrameLayout` 及各值族 owner，`Storage.build` 只分配帧槽并返回只读 facade |
| 布局 | `SlotLoads` | 帧槽 load 的分组、preheader、entry fallback、continuation 快照与重定向 |
| 布局 | `FrameSignature` | spawn 展开后的帧重证明 |
| 发射 | `BodyPrologue` | `emitEntryStorage`（共享 entry-zone 栈材料）、参数/alloc/ret_ptr 重写、spill、call-result、resume-value、零宽、debug |
| 发射 | `Emitter` | 平坦体递归走查（容器、调用点、开关、try、yield、出口） |
| 发射 | `FlatBody` | 发射态：writer、输出体、marks、frame/result 指针、splice 表、prologue→emitter 映射、`ret_frame_slot_ptr`、`zcall_stack_params_alloc`、`call_result_stack_alloc` 与 `call_result_stack` |
| 装配 | `EmittedBody` | 提交前自检：成员/支配/槽对齐/出口对/图边/隐藏区间 |
| 装配 | `PlacementAudit` | 六个值族放置事件与 `locals-placement` 两半对账 |
| 装配 | `InstLoc` | 任意 AIR 指令定位与原位改写（含 drive/spawn 展开搜索） |
| 装配 | `TaskDrive` | `@resume`/`@cancel` 展开 |
| 装配 | `TaskSpawn` | `@spawn` 展开 |
| 装配 | `TaskAbi` | task head 解析、状态/取消/终态原语 |
| 装配 | `Session` | per-zfn 事务根：snapshot、阶段驱动、发布/回滚、pipeline |
| 装配 | `AirChecks` | lowered AIR 自检与 `checkLoweredAir`/`checkEmitOrder`/`assertOrdinaryBodyClean` |
| 装配 | `Diagnostics` | 失败成文与 unlowered 扫描 |
| 入口 | `Pass` | 计数、分类、普通函数展开、zfn 分派、终局报告 |

`CallSites`、`ValueRequests`、`SpawnAllocs`、`Storage` 与 `SpillAnalysis`/`BodyPrologue` 单向分层：值族 owner 收集输入并作出自己的放置判决，`Storage.build` 只把已定判决落成帧槽，`Storage` 视图把存储查询归口给一个只读 facade，发射 owner 铺下材料；pass 内没有文件环。

### fan-in 测量值（2026-12-21，按 `@import("./X.zig")` 的次数）

| 被依赖 | 次数 | 含义 |
|---|---|---|
| `FailureChannel` | 38 | 唯一基础层：失败、断言、日志。改公开面等于改全 pass |
| `InstView` / `AirView` | 26 / 24 | typed 视图 / raw 视图；读纪律分别在解码与边界 |
| `BodyTree` / `TypeFacts` / `TagSets` / `AirWriter` | 16 / 16 / 15 / 15 | 结构、类型、分类、写入口 |
| `Operands` | 13 | 操作数走查与可见性 |
| `EmissionOrder` / `SuspensionGraph` / `ZFnAbi` | 11 / 10 / 10 | 发射序、跨挂起判据、ABI |

fan-in 高不是问题，**fan-in 高且语义混杂才是**。`FailureChannel` 的 38 是因为它承担失败类型、
断言原语与 log scope；`InstView`/`AirView` 是读入口；它们是设计使然。

---

## 2. 流水线：相位与顺序契约

`Session.runPipeline` 顶部的注释声明顺序本身；下表是展开与理由。**移动相位前先回答"前一步产出的
表由谁消费"**：

| 相位 | 调用 | 为什么必须在这一步 | 移动它会怎样 |
|---|---|---|---|
| 0. drive expansion | `TaskDrive.expand`（`@resume`/`@cancel`） | 驱动重写先于体树与站点解码；在 `Session.init` 捕获的 snapshot 下运行 | 体树/站点表看到未展开的 z_resume/z_cancel |
| 1. plan layer（只读） | `Plan.build`（`BodyTree`/`LabelTables`/`missed_refs`） | 体树与标签表描述 append 之前的原体 | 复用 append 后的索引 → 悬垂 |
| 2. scope gate（无 lowering append） | `proveTaskHead`、`resolveResultType`、`captureMainBody`、`initParamInsts`、`lowerZTaskInst`（原地改 tag）、`CallSites.build` → `ValueRequests.build`、`assertNoAirGrowth` | 拒绝时只有可回滚的 drive 展开改写，尚未进入 lowering append；`proveTaskHead` 开头统一证明全局 Task head 布局（缺失或失配拒绝），`CallSites.collectSites` 要在 try 替身出现前解出站点，`ValueRequests` 同时一次收集 body 请求 | 拒绝需回滚；站点解码会看见替身；Task head 布局失配未被证明 |
| 3. first growth | `LoweredTry.lower` | try 替身先于块参数物化与发射表；它们必须被后续走查看见 | try 替身缺节点 |
| 4. emission tables | `Plan.prepareEmission`（**写 AIR**：开头 `BlockParams.materialize`（second growth）→ `EmissionOrder` → `SuspensionGraph` → `SpillAnalysis`） | 块参数物化是第二次增长，必须在录制前完成；走查只覆盖体成员，替身/标签靠 `stand_in_body_of`；图与 spill 都读这份记录 | 块参数标签缺失或旧读者未重指；图少边、跨挂起判据 `unknown`、spill 集合漏项 |
| 5. parameter facts | `ParamFact.init` | 参数档位读 `crossesSuspend` | 档位错位 |
| 6. owner settlement | `ValueRequests.settle` → `CallSites.settle`（前者内部跑 ret-location/alloc/resume，后者内部跑 call-result 策略与 cancel tail） | 各值族 owner 在发射序与图就绪后自行作出放置判决；`ValueRequests` 负责返回位置/alloc/resume，`CallSites` 负责 call-result 与 cancel policy | 判决仍在布局/发射里重做；跨 owner 查询和相位依赖回流 |
| 7. layout | `Storage.build`（顺序脚本：pc → frame 参数 → alloc 帧请求 → call-result 帧请求 → resume-value 帧请求 → spill 帧请求 → ret 槽请求 → child 槽 → frame tuple → layout 断言） | 判决与 spill 齐了才能分配槽；布局只消费各 owner 的显式 frame 请求，写 `FrameLayout` 与槽表，并构造只读 `Storage` 视图 | 半套证据定尺寸，帧与发射体不符；或把判决重新塞进布局 |
| 8. publish | `Session.publish`（同时预留两表容量） | spawn 站点按目标帧尺寸分配；worker 可 spawn 自己的类型 | spawn 拿不到帧，或失败后留下半发布 |
| 9. expandSpawn | `FrameSignature.capture` → `TaskSpawn.expand` → 登记 `SpawnAllocs` → `Plan.rebuild` → `assertMatches` | 展开改体，所以重建；签名证明重建仍要同一份帧；`SpawnAllocs` 持有 expansion 新增 alloc 集合 | 重建后的 plan 与已分配尺寸不符；spill 槽号被重编 |
| 10. prologue | `Session.prologue`（先 `BodyPrologue.emitEntryStorage` 发射共享 entry-zone storage，再铺 frame access / args / storage rewrites / loads / debug） | 序言必须描述展开后的最终体，且先于任何体；entry-zone storage 的 handle 是后续审计的实际发射证据 | 序言读到被替换前的操作数；审计无实际发射 handle 可读 |
| 11. placement audit | `PlacementAudit.report`（先 placement 计数，再 frame 字节） | register-value/block-param 分母取重建后的 spill；帧槽表由签名证明未变；entry-zone alloca 的存在/指针数/AIR 形状读 `FlatBody` 实际发射结果，frame bytes 与 placement 同入口按序打印 | 审计数字描述展开前的体，或只能自证 summary 而看不见实际发射 |
| 12. emission / verification | `emit` → `verify`（`EmittedBody.*`、`setMainBody`、cleanup 计数、`AirChecks.checkLoweredAir`） | `verify` 先查发射体结构与清理契约，再以 `checkLoweredAir` 自检整张 lowered AIR | 自检缺位时带着半套 AIR 提交 |

### 2.1 `LoweredTry.lower` 与 `BlockParams.materialize`：两次增长

- Sema 的 `try` 在 AIR 里是"载荷值 ＋ 必 `ret` 的错误路径"；`LoweredTry.lower` 追加
  `is_non_err[_ptr]` 与 `unwrap_errunion_payload[_ptr]` 两条替身，把消费者重指到载荷。
  替身不是体成员，发射序走查通过 `stand_in_body_of` / `lowered_try_of` 找回它们；`try`
  指令本身留着给 `BodyTree` 找错误体。
- 源 `.block`/`.dbg_inline_block` 的 join 结果现在是块参数：`BlockParams.materialize` 为每个
  可物化容器追加 `z_label(T)`，把源容器值读者重指到 label；runtime-bit `loop_switch_br` 追加
  合成 head 参数；有非空 stack 参数的 `z_call` 追加 merge 参数。它在 `LoweredTry.lower` 之后，
  由 `Plan.prepareEmission` 开头调用（初始构建传入 `CallSites.stackParamMergeSites()`，rebuild 传
  `null`），仍在 snapshot 事务内，失败整体回滚。
- 这些追加会改变 AIR 长度与 `air_extra`，因此**之前的只读视图全部失效**；之后的每次读取按
  index 或通过 `BodyRef`/`InstView` 重新取。

### 2.2 `SpillAnalysis` 与 `Storage.build` 的阶段分工

`SpillAnalysis.analyze` 是 `prepareEmission` 里的**纯派生**：输入是 `EmissionOrder.users`、
`pos_of`、`SuspensionGraph`、`BlockParams`，输出是 `SpillRecord.defs`（`Def` 列表）/`ty_of` 以及
`register_count`/`block_param_count` 等分母；它不分配槽（`slot_of` 由 `Storage.build` 通过
`SpillRecord` 的方法填写），也不重定位或重发值。它和 `SuspensionGraph` 同批重建，这样
`Plan.rebuild` 后（spawn 展开改体）能重新得到一致的 spill 集合，而帧槽号由
`SpillRecord.resetPreservingSlots` 保留、由 `FrameSignature` 证明未变。

投放判决在 `ParamFact.init` 之后的 settle 相位由各值族 owner 的单一入口完成：
`ValueRequests.settle` 内部依次跑 ret-location/alloc/resume，再由 `CallSites.settle` 消费已定
ret-location 并内部依次跑 call-result 策略与 cancel tail。各 owner 同时产出显式 frame 请求列表，`Storage.build` 是**纯布局阶段**：它只按固定顺序消费这些请求，把槽号写回 owner 的槽表并完成 `FrameLayout`；`spill_record.frameRequests()` 的每个 `Def` 同时给出 spill 的 `DefSource`，布局不再重读 AIR tag。`Storage` 返回值是借用各 owner 的只读查询视图，不持有帧槽表。call-result 的 delegated/stack/frame 分类与 stack size/align summary 归 `CallSites.collectCallResults`，共享 entry-zone AIR 材料由 `BodyPrologue.emitEntryStorage` 发射并存入 `FlatBody`。`Storage.build` 的顺序脚本本身就是布局契约。详见 `maintenance.md` §1.0 与 §1.2.9。

---

## 3. 概念地图（一件事一个文件）

### 3.1 体结构：`BodyTree` ↔ `EmissionOrder`

| 问题 | 谁回答 | 不回答什么 |
|---|---|---|
| 有哪些 body、每个 body 有哪些成员、父子关系与 kind | `BodyTree`（含 `max_body_nesting=1024`、`yield_sites`） | 发射顺序 |
| 发射器按什么顺序铺下、每条指令的 node/position、谁读某个定义 | `EmissionOrder`（`order`/`pos_of`/`first_of`/`next_in_body`/`body_of_node`/`stand_in_body_of`/`users`/`branches_of`） | 体的成员范围 |
| 源容器 join 的 `z_label(T)` 是谁 | `BlockParams`（`label_of_owner`、`kind_of_label`、`label_by_id`） | 发射顺序；它按 body 扫描顺序物化 |

两者必须同步下降（`check-body-container-lockstep.py`）：`EmissionOrder.recordBody`、`Emitter.emitBody`、
`InstView.childBodies` 与 `TagSets.body_container` 的集合必须一致；`recordBody` 还要把物化 join label
记录成 child body 之后的 parent 成员节点。漏一边的后果都是静默的（多走 tag 生成无主节点，少走 tag
让发出的指令没有节点），靠 gate 而不是靠小心。

### 3.2 跨挂起判据：`SuspensionGraph`

放置判据在代码里的唯一形式是 `SuspensionGraph.classifyCrossing`：`.none` / `.forward` / `.back_edge` /
`.unknown`，只有 `.none` 保住栈籍。挂起点是**潜在挂起**：`zcall` 即使同步完成也切 segment；`z_yield`
结束当前 drive。定义在挂起点上时从 continuation 起算（`availabilityPoint`）。绕回定义的路径无条件剪掉：
重跑定义送的是新值。`unknown` 是保守答案且算作跨挂起。图的边由 `build` 按 `EmissionOrder` 与
`BodyTree` 派生，必须覆盖所有控制流 tag、lowered-try 替身、switch fold/loop-switch head、
cleanup cancel edge 与 `repeat` 回边；`EmittedBody.assertGraphEdges` 在提交前把它与发射体实际
转移双向对拍。

### 3.3 放置判据的三层

| 对象 | 判什么 | 输出 | 落在哪 |
|---|---|---|---|
| `PointerFlow` + `ValueRequests.classifyAllocs` / `decideRetLocation` | `.alloc` 局部的地址流（跨挂起/逃逸）与 `.ret_ptr` 根 | alloc 的 `Placement`/`Result.anchor`/事件、`RetLocation` | `ValueRequests`（`alloc_stack`/`alloc_frame_slots`/`alloc_anchor`/`ret_location`/`ret_frame_slot`） |
| `SpillAnalysis` | 跨挂起的寄存器值与物化块参数 | `SpillRecord.defs`/`ty_of` | `SpillRecord.slot_of` 与 `FrameLayout` locals 槽（`FrameSlotSource.register_value`/`block_param`） |
| `SuspensionGraph.zInstResultStaysInSegment` + `CallSites.collectCallResults` | 非委托 call result 的读者段判据 | `call_result_stack_sites`/`call_result_stack_summary` 与 `call_result_requests` | `CallSites.call_result_frame_slots` 槽 / `FlatBody.call_result_stack`（共享 entry-zone alloca 指针） |
| `ValueRequests.classifyResumeValues` | resume value 的读者段判据 | `resume_value_direct` 与帧请求 | `.resuming` payload 直读（`resume_value_direct`）/ `ValueRequests.resume_value_frame_slots` 帧槽 |

三条判据都读 `SuspensionGraph`，但互不换算；`FrameSlotSource` 六来源
（`alloc`/`call_result`/`resume_value`/`block_param`/`register_value`/`ret_slot`）覆盖 locals 组，
`PlacementAudit` 逐组对账。

### 3.4 frame layout 与序言：`FrameLayout` ↔ `Storage` ↔ `BodyPrologue`

`FrameLayout` 拥有槽列（`types`/`values`/`aligns`/`local_sources`）、组起点、`frame_ty` 与
`append*Slot` 家族、`assertLayout` 及序言发射原语（`emitFrameAccess`/`emitParamFieldPtr`/
`emitResultPointer`/`emitEntryDispatch`/`assertPrologueSlotsWritten`/`findPrologueStoreTarget` 等）。
`Storage.build` 按固定顺序执行布局脚本，把槽号写回 `ValueRequests`/`CallSites`/`SpillRecord`
并完成 `FrameLayout`；返回的 `Storage` 是只读查询 facade（`isOutsideFrame`/槽号/`allocEmission` 等），
由 `Session.runPipeline` 在各 owner 生命周期稳定后构造。`BodyPrologue` 在发射前重写操作数、铺
store/load 与 debug 记录。`Storage.allocEmission` 决定 `.alloc` 的 AIR 定义放在 prologue entry 区
（有 establishment anchor）还是原 body 成员位置，`Emitter` 与 `BodyPrologue` 共用这一判定。

### 3.5 失败通道：`FailureChannel`

- `Failure` 分 `shape`（用户可改）与 `internal`（编译器自检/解码失败）；`internal.check`/`internal.decode`
  是归咎对象，不是运输方式。
- `FailureSink.first` 是唯一 sticky `?Failure` 槽；`fail` 只在槽空时写，`absorb` 在边界传播；
  `error.ZLoweringFail` 是拒绝运输通道，`errdefer`/snapshot 回滚覆盖每条失败路径。
- `abortCompilation` 是唯一 always-on `noreturn` 出口；`alwaysAssert`/`requirePresent` 失败转给它。
  本 pass 禁止 `unreachable`/`.?`（gate `unwrap`）。
- `Diagnostics` 只负责成文（shape 与 internal 两族措辞不混用）；`AirChecks` 只在提交前自检。

---

## 4. 数据所有权与生命周期

### 4.1 AIR 表与借用纪律

`AirView.BodyRef`/`BodyCursor` 用 `(offset,len)` 句柄，每次 `get()`/`next()` 从 live 表重算基址；
`AirView.airOf(sema)` 是文件内私有的视图构造，外部调用点只能走 `AirView` 的公开 live
查询（`tagOf`/`tagNameOf`/`typeOf`/`typeOfIndex`/`valueOf`/`mustLower`/`extraData`/`stringSlice`），
每次查询在内部临时取视图；`InstView` 从 live 表按 index 解码。禁止把 `get()` 结果绑定成
局部切片后继续 append；禁止跨 `resolveValue`/`ensureFuncBodyUpToDate` 等 Sema 重入持有切片或视图
（`CallSite.decode` 是典型：先存偏移，重入后再取表）。`air_extra` 在 lowering 期间只追加（唯一收缩是
`AirSnapshot.restore`）。

### 4.2 事务边界（`Session`）

`AirSnapshot` 拷贝 `air_instructions` 的 tag/data 两列与整个 `air_extra`；`AirSnapshot.restore`
恢复前缀、收缩 extra。`Session` 同时持有 `plan`（`BodyTree`/`LabelTables`/`BlockParams`/
`EmissionOrder`/`SpillRecord`/`SuspensionGraph`/`LoweredTry.Table`/`missed_refs`）、
`call_sites`（`CallSites`）、`value_requests`（`ValueRequests`）、`param_fact`、
`storage`、`flat_body`（`FlatBody`）。
`zfn_frame_types`/`zfn_param_facts` 的发布由 `Session.publish` 在同一 mutex 下配容量写入；
失败回滚由 `dropPublication` 删除键。`AirSnapshot` 不恢复这两张 Zcu 表，也不动 ABI 表。

### 4.3 发射态与 splice

`FlatBody` 保存发射材料：`base_refs`、`writer`、`emitted_body`、`member_marks`、
`frame_access`、`result_ptr`、`ret_frame_slot_ptr`、`loads_before`、`store_by_def`、`cleanup_bodies_emitted`、
`zcall_stack_params_alloc`、`call_result_stack_alloc` 与 `call_result_stack`。
`SpliceTables.LoadsBefore`（anchor → 指令列表）与 `StoreByDef`（def → store）由 `BodyPrologue`
写入、`Emitter` 铺下；`Emitter.assertSplicesLaid` 对账总数。`OriginMarks` 把发射位置映射到
AIR 指令，供 `assertGraphEdges` 对拍；无主 run（label、出口尾、yield edge）归 `no_origin`。

---

## 5. 四处容易读错的契约

1. **`alwaysAssert`/`abortCompilation` 用得多**：这些检查失败意味着编译器自身表不一致
   （用户程序改不掉），所以走 panic 而不是返回错误。`PointerFlow`/`FrameLayout`/`PlacementAudit`/
   `EmittedBody` 里的断言都是这种自检。
2. **`else => .escape` / `else => {}` / `return false`**：`PointerFlow.useRole` 的 fallback 是
   fail-closed（读不懂的 use 让局部进帧，代价是帧字节不是错码）；`TagSets.non_register` 的补集
   与 `SpillAnalysis` 的类型表有编译期审计；普通谓词不匹配返回 `false`。
3. **读取点晚于定义点的隐藏操作数**：`UsersIndex` 只回答"哪条指令的 operands 读某个定义"，并把
   读记在指令自己的发射位置；`z_call` 的实参表在 inner `.call` 的 extra 里，必须走
   `Operands.find`/`collect`/`check`/`replace` 而不是只走 `checkOwnPayload`/`replaceOwnPayload`；
   `SlotLoads` 负责把跨挂起读回接到读者锚点。
4. **顺序敏感的"空表"**：`ValueRequests.settle` 先在 `ParamFact.init` 后的 settle 相位运行（内部先 ret-location，再 alloc/resume），随后 `CallSites.settle` 消费已定 ret-location（内部先 call-result 策略，再 cancel tail）；它们要等 `EmissionOrder.readersOf` 与发射图就绪；`collectCallTails` 等 `ret_location` 与 call-result 策略定稿后运行；`FrameSignature.capture`
   必须在 `TaskSpawn.expand` 前；`PlacementAudit.report` 必须在 `Plan.rebuild` 与 `Session.prologue`（entry-zone 发射）之后。空表通常答 `null`
   而不报错，方向安全但会静默丢掉优化或漏项，因此依赖检查放在表的 owner/入口。

---

## 6. gate 与锁定用例的分配

`work/gates.sh` 默认全量 65 gate；本文只列直接读 lowering 源码形状或产物的关键 gate：

| 漂移面 | gate | 判定口径 |
|---|---|---|
| 容器枚举四副本 | `body-containers` | `TagSets.body_container` / `InstView.childBodies` / `Emitter.emitBody` / `EmissionOrder.recordBody` 同集合 |
| 操作数走查与上游 liveness 不一致 | `walk` | `InstSchema` form 表与上游 `Air/Liveness` 逐 tag 对表 |
| AIR 载荷表漂移 | `air-data` | `InstSchema.rows` 与上游文档/写入点/走查三方 |
| tag 角色表遗漏 | `role-coverage` | `TagSets` 与 `PointerFlow` 角色表双向对账 |
| emitter 不认识的 tag | `tag-placement`/`terminator-arms` | 每个 tag 有臂或在拒降名单 |
| 控制流边漏接 | `suspension-graph-arms` | 图臂集合 = (container − lowered try) + branch + terminator + 挂起点 |
| 帧槽 load 落点 | `param-load`/`block-param-load`/`register-value-load`/`resume-value-load`/`call-result-load`/`alloc-load` | pre-opt IR 与计数事件、锚点形状 |
| 放置计数/共享槽/字节 | `placement-reach`/`alloc-placement-reach` | 各值族 partition 与 `FrameLayout.local_sources` 对账 |
| zcall 尾取消/帧传递/pc 存储 | `zcall-tail-cancel`/`zcall-frame-transfer`/`zcall-pc-store`/`zcall-inline` | 各站点 IR 形状与 guard/协议 |
| 形参与 stack tuple | `param-crossing`/`param-stack`/`zfn-abi-attrs` | 参数分档、tuple 布局与 ABI 属性 |
| 发射序/分支提示 | `dispatch-shape`/`branch-hints` | z_switch_br 形态与 hints |
| 发布档与剥离 | `release-lowering`/`mode-scope` | `-fstrip`/`-OReleaseFast` 的自检与用例范围 |
| 事件/字段 schema | `log-schema` | 事件闭集、字段 snake_case、日志 schema 与文档同步 |
| 失败原点 | `failure-origins` | 日志与返回值同源 |
| `unreachable`/`.?` | `unwrap` | pass 源码注释外无两者 |
| 模块边界与导出面 | `import-boundaries`/`pub-visibility` | 外部只 import facade；每个 `pub` 有跨文件使用 |
| 单测注册与作用域 | `test-registration`/`test-scope` | facade 的 `test` 块登记 import；test 必须在文件根作用域 |
| 合并源集 span | `source-set-rebase` | lowering_sources 的 span 全部为绝对偏移 |
| fence/语法/形状 | `format`/`ast`/`source-layout`/`unused-decls`/`literal-types`/`borrows`/`view-liveness` | 由 `gates.sh --preflight` 并行反馈 |

快速迭代最小 gate 集：`./work/gates.sh --only unused-decls,source-layout,pub-visibility,unwrap`；
主题改动按表取对应 gate；核心 lowering 改动收口仍需全量 gate。

### 6.1 单测的定位

inline `test` 块只锁定纯逻辑与边界形状（`SuspensionGraph` 的四态/剪枝、`InstView` 的解码区间、
`Operands` 的可见性与走查、`EmittedBody` 的支配/块扫描、`FrameLayout` 的组序、`FailureChannel`
的失败词表、`InstSchema` 的覆盖、`InstTable`/`OriginMarks`/`SpliceTables` 的数据结构等）。
运行期语义、AIR 遍历/发射与放置的最终证据仍归 `run-tests`/`run-reject`/`run-unit` 与各 gate。

---

## 7. 逐文件卡片

每张卡片固定：**职责 / 不做 / 牵动 / 第一处**。文件按层分组；同层相邻文件的共同点写在组首。

### 7.1 基础层（叶子）

**`FailureChannel.zig`**
- 职责：`Failure`（shape/internal）、`FailureSink`（sticky first）、`abortCompilation`/`alwaysAssert`/
  `requirePresent`、`log` scope、六个 `Failure` 解码声明（`.decodeAir`/`.decodeAirFmt`/`.decodeCallee`/
  `.operandWalk`/`.decodeDrive`/`.emittedBody`）。
- 不做：诊断成文（`Diagnostics`）、AIR 回滚（`Session`）、分类决策。
- 牵动：`failure-origins`、`log-schema`、`failure-handling.md`。
- 第一处：`Failure` 的 doc 与 `FailureSink.first`。

**`AirView.zig`**
- 职责：唯一 raw AIR 只读入口（私有 `airOf`，公开 `tagOf`/`tagNameOf` 以及从 live 表取类型/值/
  `mustLower` 的薄包装 `typeOf`/`typeOfIndex`/`valueOf`/`mustLower`）、`windowFits`/`headerOf`/
  `assertExtraWindowFits`/`extraData`/`stringSlice`、`BodyRef`/`BodyCursor`（偏移句柄与循环游标）、
  `borrowBody`/`mainBodyRef`。
- 不做：判据；只回答指令/体长什么样。
- 牵动：借用 gate `borrows`/`view-liveness`、`body-containers`、`air-data`。
- 第一处：`airOf` 与 `BodyRef` 两段 doc。

**`InstSchema.zig`**
- 职责：`DataForm`（与 `Air.Inst.Data` 成员同名同数）、`PayloadForm`、`rows` 表、`dataForm`/`payloadForm`；
  comptime 审计覆盖所有 tag/Data 成员。
- 不做：解码（`InstView`）、走查（`Operands`）。
- 牵动：`air-data`、`check-air-data-lockstep.py`。
- 第一处：`rows` 与 comptime 审计块。

**`TagSets.zig`**
- 职责：`body_container`、`block_param_container`、`body_host`、`suspend_point`、`non_register`、
  `debug_record`、`emitted_debug_record`、`kept_void` 与镜像集合；
  谓词 `isBodyContainer`/`isBlockParamContainer`/`isSwitchTag`/`isStructuralRefTag`/`isSourceControl`/
  `isFlatTerminator`/`isRegisterValue`/`isSuspendPoint`/`isDebugRecord`/`laysNoRuntimeInstruction`；
  `count=223` 编译期锁定上游 tag 数。
- 不做：判据本身；集合是问题的名字，回答在各 consumer。
- 牵动：`tag-placement`、`role-coverage`、`body-containers`、`suspension-graph-arms`。
- 第一处：`comptime` 审计块与 `isRegisterValue` 的补集 doc。

**`TypeFacts.zig`**
- 职责：Sema 类型问答与派生 ref：`singleValueRef`、`paramNeedsSlot`、`enumFieldRef`、
  `naturalPtrType`/`naturalConstPtrType` 与对应的 ref 形态 `naturalPtrRef`/`naturalConstPtrRef`、
  `ptrTypeRef`/`nullValueRef`、`resolveInferredErrorSetUnion`。
- 不做：读 AIR。
- 第一处：`singleValueRef` 的零宽/一值 doc 与 `resolveInferredErrorSetUnion`。

**`InstTable.zig`**
- 职责：稠密 `Air.Inst.Index` 索引表；`no_value` 表示缺失；`get` 越界答缺席，`set`/`setOnce` 越界/重复
  走 always-on 断言；`reset`/`len`/`contains`。
- 不做：拥有表；由 `EmissionOrder`/`BodyTree`/`EmittedBody` 建表。

**`UsersIndex.zig`**
- 职责：def→users 反向边（每个 `(def,user)` 一条边，`add`/`cursor`/`reset`/`contains`）。
- 不做：它由 `EmissionOrder.buildUsersIndex` 填充；查询只答"谁读"，不答"读在哪个执行点"。

**`SpillRecord.zig`**
- 职责：`defs`（`Def` 列表）/`register_defs`/`block_param_defs`、`register_count`/`bytes`、
  `block_param_count`/`bytes`、`ty_of`、`slot_of`；`resetPreservingSlots` 保留槽号、清派生字段。
- 不做：分析（`SpillAnalysis`）、槽分配（`Storage`）。

**`SpliceTables.zig`**
- 职责：`LoadsBefore`（anchor → 有序 load 列表，`add`/`get`/`totalLoads`/`anchorOf`）与
  `StoreByDef`（def → store，`set` 拒绝重复、`get`/`totalStores`）。
- 不做：决定谁需要 splice；只有 `BodyPrologue` 写、`Emitter` 读。

**`OriginMarks.zig`**
- 职责：`no_origin`、`Mark`（pos+inst）、`Table`/`resolve`：把 emitter 的 mark 序列解析成每个
  emitted 位置的 origin 指令；mark 必须上升且在 body 内。
- 不做：判据；只供 `assertGraphEdges`/边检查归属。

**`ZFnAbi.zig`**
- 职责：`z_hidden_param_count`/`ZHiddenParam` 从 `AstGen` 重导出、`ParamInsts`、
  `hiddenParamType`、`DriveStatusIndex`、`publishedDriveStatusType`、`BaseRefs.derive`、
  `nullParamsRef`。
- 不做：task 字段读取（`TaskAbi`）。
- 第一处：`hiddenParamType` 与 `BaseRefs.derive`。

### 7.2 读取层

**`InstView.zig`**
- 职责：typed AIR 解码：`dataAs`/`payloadAs`（`DataForm`/`PayloadForm` 驱动）、typed windows
  (`Window.get`/`windowAt`)、`childBodies`（含 `z_call` cleanup slot）软解码、`switchPayloadFits`/
  `switchFold`、`containerIsNoreturn`、`isEmittedRead`、`fieldPtrOf`、`forEachExtraOperandRef`、
  `dataMemberBytes`/`PayloadLocation`。
- 不做：写 AIR（`InstWriter`）、决定操作数走查（`Operands`）。
- 牵动：`air-data`、`walk`、`body-containers`。
- 第一处：模块 doc 与 `payloadAs`/`childBodies`。

**`AirWriter.zig`**
- 职责：AIR append 与原地写工厂：`appendInst`、`appendStructFieldPtr`/`appendPtrAdd`/
  `appendSliceElemPtr`、`appendStore(_safe)`、`appendCall`、`appendBitcast`、`appendLoad`、
  `appendAlloc`、`appendRet`/`appendUnreach`、`appendBr`/`appendCmpEq`/`appendBoolOr`/`appendSub`/
  `appendBitOr`/`appendAdd`/`appendSetUnionTag`/`appendWrapOptional`/`appendIntcast`/
  `appendOptionalPayload`、`appendZLabel(id, ty)`、`appendZBr(id, arg)`、`appendZCondBr`、
  `appendSwitchBr`/`appendZSwitchBr`、`setTag`/`setData`/`setPayload`/`setExtraWord`、
  `setBlockBody`/`setInlineBlockBody`/`setTryBody`/`setTryPtrBody`/`setZCallCleanup`/`setMainBody`。
- 不做：顺序与决策；它只保证一次 append 的载荷写全。`SwitchCasePlan`/`ZSwitchCasePlan` 保证 switch
  载荷字节布局。
- 牵动：`air-data`、`dispatch-shape`、`body-containers`、`borrows`。
- 第一处：`appendZLabel`/`appendZBr` 与 `appendSwitchPayload`/`appendZSwitchPayload`。

**`InstWriter.zig`**
- 职责：typed 原地写回：`setTag`/`setData`/`setZLabelId`/`setBody`/`setCondBr`/`setSwitchBr`/
  `setPayload`/`setZCallCleanup`/`replaceTryBody` 等；先解码旧载荷、保留未改部分、经 `AirWriter` 预留/追加。
- 不做：判断是否该改写（调用方决定）。

**`Operands.zig`**
- 职责：按模式分派的走查入口 `find`/`collect`/`check`/`replace`（含 `z_call` 内层 call 的实参表）
  与只走自身载荷的 `checkOwnPayload`/`replaceOwnPayload`、`ReadOnlyWalker`/`WritableWalker`、
  `DefinitionVisibility`、`scanMissedRefs`、`findRefPayloadOffset`/`findPayloadRefIn`。
- 不做：决定一个 use 的角色（`PointerFlow`）；走查按 `InstSchema` 的 form 而非 tag 分派。
- 牵动：`walk`、`air-data`、`role-coverage`、`borrows`。
- 第一处：`visit`/`visitExtraHalf` 与 `DefinitionVisibility.contains`。

**`BodyTree.zig`**
- 职责：`bodies`（`BodyInfo{owner,kind,key}`，`bodyInfos()` 暴露为公开数据切片）、`body_of`、`yield_sites`（`yieldInsts()`）；`scanBodies`/`walkBody`、
  `childBodyId`/`parentBody`/`bodyKind`/`ownerOf`、`bodyCount`/`bodyIdOf`/`verdict`/`yieldInsts`、`bodyRefById`/`tabledBodyRef`、
  `switchArmOf`/`collectTaggedMembers`、`max_body_nesting=1024`。
- 不做：发射顺序（`EmissionOrder`）、标签分配（`LabelTables`）。
- 牵动：`body-containers`、`test-scope`、`suspension-graph-arms`。
- 第一处：`walkBody` 的容器臂与 `resetForScan` 的审计字段清理。

### 7.3 记录层

**`LabelTables.zig`**
- 职责：`body_label_of`、`join_label_of`、`continuation_label_of`、`loop_body_of`、`label_count`、
  `suspend_points`、`suspend_ordinal_of`、`pc_ty`；查询接口 `bodyLabel`/`bodyLabelCount`/
  `continuationLabel`/`suspendOrdinal`/`joinLabel`/`loopBody`/`suspendPoints`；
  `doneLabel`/`yieldLabel`/`missLabel`/`localLabelStart`；`build` 扫描 body 分配标签与 pc 宽度
  （`pcSlotType` 在 256/65536 边界加宽）。
- 不做：控制流走查、发射序、放置判据。顺序不是发射序，标签是名字。

**`LoweredTry.zig`**
- 职责：`StandIn{flag_inst,payload_inst}`、`Table`（try→stand-in）、`lower`：
  追加 flag/payload 替身、重指消费者。
- 不做：把清理写回体里（替身不是成员）；`Plan` 保留表跨 rebuild。

**`EmissionOrder.zig`**
- 职责：`order`、`suspend_points`、`pos_of`、`users`、`branches_of`、`first_of`/`next_in_body`、
  `body_of_node`、`stand_in_body_of`、`entered_bodies`、`spawn_first_calls`；查询接口 `nodeOf`/`hasNode`/`hasNodes`/
  `bodyOfNode`/`readersOf`/`orderedInsts`/`suspendPoints`/`instAt`/`spawnFirstCalls`；`build`/`prepare`/`recordBody`/
  `recordStandInBodies`/`buildUsersIndex`、`buildSpawnFirstCalls`、`bodyOfInst`、
  `anchorDominatesReader`、`cycleContainer`。
- 不做：判定谁跨挂起（`SpillAnalysis`）；但 users/pos 是全部放置查询的基础。
- 牵动：`body-containers`、`walk`、`borrows`、`live-across-suspend-reach`。
- 第一处：`recordBody` 的 switch 臂与 `buildUsersIndex` 的两道拒绝。

**`SuspensionGraph.zig`**
- 职责：CFG 邻接/逆邻接、`can_reach_suspend`/`resume_reachable`/`suspend_bit`/`resume_of`/
  `is_yield`/`is_continuation`；`classifyCrossing`/`classifySuspendCrossing`/`classifyReadToRead`、
  `crossesSuspend`/`isSameSegment`/`anchorReachesInSegment`/`resumeSaveReachesReader`、
  `inCycle`/`driveRootsAtOrBefore`、`liveAcrossSuspend`（唯一 back-edge 事件记录点）、
  `zInstResultStaysInSegment`（call result 与 resume value 共用的同段判据）、`build`
  （含 lowered-try 替身边、z_call cancel edge、switch fold/else、容器/分支/回边）。
- 不做：值级放置决策（`SpillAnalysis`/`CallSites.collectCallResults`/`ValueRequests.classifyResumeValues`/`ValueRequests.classifyAllocs`/`ValueRequests.decideRetLocation`）；只回答关系。
- 牵动：`suspension-graph-arms`、`live-across-suspend-reach`、四态单测。
- 第一处：模块 doc 与 `build` 的边臂。

**`SpillAnalysis.zig`**
- 职责：`frame_slot_type_ids`/`refused_type_ids` 的双向审计；`analyze` 遍历 emission order 的
  块参数与寄存器值候选，跳过零宽/无运行期位，按 graph crossing 决定 `SpillRecord.defs`/`ty_of`
  与计数；拒绝 `spill-type`/`spill-zero-width`。
- 不做：槽号分配（`Storage.build` 的 spill 布局段）、放置重定位/重发。
- 牵动：`register-value-placement`/`block-param-placement` 计数、`placement-reach`。

**`BlockParams.zig`**
- 职责：`Entry{owner,label,kind}`（`container`/`loop_switch`/`call_merge`）、`entries`/
  `label_of_owner`/`kind_of_label`/`label_by_id`/`first_free_label`；
  `materialize`（由 `Plan.prepareEmission` 开头调用：按 body 扫描追加 `z_label(T)`、重指源容器值读者、刷新 id、计算 `firstFreeLabel`）、
  `fallthroughArg`（void/零宽/运行期位不同答案）、`labelOf`/`materializedEntries`/`isLabel`/
  `isJoinLabel`。
- 不做：发射 label（`Emitter` 在 child body 后或 owner run 内铺下）；不分配帧槽（由 `SpillAnalysis`
  决定跨挂起后 `Storage` 给槽）。
- 牵动：`block-param-placement`/`block-param-load`、`body-containers`、`FrameSignature` 的新 label 准入。
- 第一处：`materialize` 与 `refreshLabelIds`。

**`PointerFlow.zig`**
- 职责：`State`（address/carrier/cell 四态）、`UseRole`（access/borrow/observe/carrier_field/
  silent/derive/escape）、`Flow`（worklist/merge/classify/solve/decide）、`RootKind`（`.alloc`/
  `.ret_ptr`）、`FlowInput`/`Result`/`Placement`/`PromotionReason`；`allocEstablishmentAnchor`
  （最早非 silent use 是直接初始化 store 且支配其余 use 时以 store 为锚点，否则 alloc 自身）、
  `analyze`。
- 不做：分配帧槽（`Storage`）；日志事件由 consumer 按 `Result.events` 记录。
- 牵动：`alloc-placement-reach`、`placement-reach`、`ret-location`、`alloc-load`。
- 第一处：`Flow.init` 与 `useRole`/`classify`；`Flow.init` 自建 `ReadOnlyWalker` 并从发射序读取 spawn 首驱集合；`.alloc` 根的 `flow.anchor` 同时服务 `Storage.allocAnchor` 与 `ValueRequests.alloc_anchor`。

**`CallSites.zig`**
- 职责：`call_site_of`、`stack_param_merge_sites`、`call_result_delegated`/`call_result_requests`/
  `call_result_stack_sites`/`call_result_stack_summary`、`call_result_zero_width`/`call_result_frame_requests`/`call_result_frame_slots`、`cancel_guard_elided`、`child_slot_summary`（无站点时 `null`；跨站点汇总 child 槽的 max frame 类型与最严对齐）、
  `stack_params_summary`（无非空 stack tuple 站点时 `null`；跨站点汇总 stack tuple 的 max size 与最严对齐）；查询接口 `siteOf`/`sitePtrOf`/`hasSite`/
  `childSlotSummary`/`stackParamsSummary`/`stackParamMergeSites`/`callResultRequests`/`callResultStackSummary`/
  `isCallResultOnStack`/`callResultFrameSlot`/`callResultDelegatedCount`/`callResultDelegatedSites`/`callResultZeroWidthSites`/
  `isCallResultDelegated`/`isCancelGuardElided`；`build`（解码站点、收集 stack merge 站点/`call_result_zero_width` 与各 summary）、
  `collectCallResults`（委托/请求/stack/frame 分类与 stack size/align summary；直接写入事务私有策略表，失败由 `Session.deinit` 释放）、`collectCallTails`、
  `callResultFrameRequests`/`putCallResultFrameSlot`、`CallTailShape`/`callContinuationIsPureReturn`/cleanup 扫描。跨 `Plan.rebuild` 存活。
- 不做：body 扫描/请求收集（`ValueRequests`）；帧槽分配（`Storage.build`）；发射 load/store（`BodyPrologue`/`Emitter`）。
- 牵动：`call-result-load`、`resume-value-load`、`zcall-tail-cancel`、`placement-reach`。
- 第一处：文件头的相位 finality 表与 `collectCallResults`/`collectCallTails`。

**`ValueRequests.zig`**
- 职责：`alloc_insts`、`ret_ptr_insts`、`resume_value_requests`、`resume_value_zero_width`；
  `settle` 入口（内部 `decideRetLocation`/`classifyAllocs`/`classifyResumeValues`）的判决与槽表
  （`alloc_stack`/`alloc_anchor`/`alloc_frame_requests`/`alloc_frame_slots`、`resume_value_direct`/`resume_value_frame_requests`/`resume_value_frame_slots`、`ret_location`/`ret_frame_slot`）；查询接口
  `allocInsts`/`retPtrInsts`/`resumeValueRequests`/`isResumeValueZeroWidth`/`resumeValueZeroWidthSites`/
  `allocAnchor`/`isAllocOnStack`/`allocFrameSlot`/`isResumeValueDirect`/`resumeValueFrameSlot`/`hasResumeValuePlacement`/
  `retLocation`/`retFrameSlot` 及槽表写入方法；`build` 一次扫描 body tree。跨 `Plan.rebuild` 保留；
  spawn 展开新增的 `.alloc` 归 `SpawnAllocs`。
- 不做：帧槽号生成（`Storage.build`）；站点解码（`CallSites`）；它只决定值族放置类别并持有槽表。
- 牵动：`placement-reach`、`alloc-placement-reach`、`resume-value-load`、`ret-location`。
- 第一处：`build` 的 body 扫描与 `settle` 入口。

**`SpawnAllocs.zig`**
- 职责：spawn 展开追加的 per-site `StackParams` `.alloc` 集合（`add`/`contains`/`deinit`）；由
  `Session.expandSpawn` 写入，由 `Storage.isSpawnStackAlloc`/`isOutsideFrame` 和 `FrameSignature` 读取。
- 不做：源 alloc 请求（`ValueRequests.alloc_insts`）或帧槽分配（`Storage.build`）；独立于
  `Plan.rebuild` 的派生表生命周期。
- 牵动：`alloc-load`、`zcall-stack-param`、`spill` 相关验证。


**`Plan.zig`**
- 职责：规划层 owner：`body_tree`/`label_tables`/`block_params`/`emission_order`/`spill_record`/
  `graph`/`lowered_try_of`/`missed_refs`；`build`（纯扫描与 `checkPlan` 审计）、`prepareEmission`
  （先 `BlockParams.materialize`，再发射序/图/spill；初始传入 stack-merge sites，rebuild 传 `null`）、
  `rebuild`（spawn 展开后保留 `lowered_try_of`/块参数/槽号，重派生其余表）、`reset`/`resetLabelTables`。
- 不做：frame layout 与发射；`checkPlan` 只检查标签/continuation/分支/回边结构。
- 第一处：`checkPlan` 的逐组对账与 `rebuild` doc。

### 7.4 布局层

**`FrameLayout.zig`**
- 职责：槽列（`types`/`values`/`aligns`/`local_sources`）、`Group{locals,child}`、
  `FrameSlotSource` 六来源、`AppendRank` 顺序、`appendPcSlot`/`appendParamSlot`/`appendLocalSlot`/
  `appendChildSlot`、`requireSlotAlign`/`assertLayout`/`tupleType`/`finish`/`window`/`childSlot`；
  序言发射原语：`emitFrameAccess`/`emitParamFieldPtr`/`emitResultPointer`/`emitEntryDispatch`/
  `assertPrologueSlotsWritten`/`assertStackParamFieldsWritten`/`findPrologueStoreTarget`。
- 不做：决定哪个值占哪个槽（各值族 owner 的显式 frame 请求与 `Storage.build` 的全局顺序）；它拥有槽列与 `frame_ty`。
- 牵动：`frame-bytes`/`placement-reach`/`param-load`/`param-stack`/`borrows`。
- 第一处：`appendLocalSlot` 的 `FrameSlotSource` 与 `finish`/`assertLayout`。

**`CallSite.zig`**
- 职责：`CallSite{user_args,frame_ty,param_fact,callee_result_ty}`、
  `UserArg{param_ty,passing_mode}`、`CallArg{ref,param_ty,passing_mode}`；`decode`（解 callee/参数计数/发布帧与 param fact/保存参数元数据）、
  `loadLiveOperands`（发射时从 live inner `.call` 读实参 ref 与 callee ref）、
  `appendUserParamStores`（`.frame`/`.stack` 两区的唯一写者）。
- 不做：结果投递策略（`CallSites`）、帧槽汇总（`CallSites.child_slot_summary`）与落槽（`Storage.build`）。
- 第一处：`UserArg`/`CallArg` doc 与 `appendUserParamStores` 的 `written` 游标。

**`ParamFact.zig`**
- 职责：`passing_modes`/`entries`（`arg_inst`/`passing_mode`/`stack_field`）/
  `stack_params_ty`；`init`（按 `paramNeedsSlot` + `argCrossesSuspend` 分 `.frame`/`.stack`/
  `.none`，建 `StackParams` tuple 类型）、`frameParamRequests`（按声明序产出 frame 参数指令，
  槽位由 `Storage.build` 追加 `FrameLayout.appendParamSlot` 决定）、`assertArgSequence`、
  `publishLocked`、`stackParamsType`。
- 不做：写参数存储（`BodyPrologue`/`CallSite`）；只发布事实。
- 牵动：`param-crossing`、`param-stack`、`param-load`、`zfn-abi-attrs`。

**`Storage.zig`**
- 职责：只读存储查询视图：借用 `frame_layout`/`value_requests`/`call_sites`/`spill_record`/`spawn_allocs`，
  统一回答 `isAllocOnStack`/`allocStackCount`/`allocFrameSlot`/`allocAnchor`/`callResultFrameSlot`/
  `isCallResultOnStack`/`isResumeValueDirect`/`resumeValueFrameSlot`/`hasResumeValuePlacement`/
  `isResumeValueZeroWidth`/`isSpawnStackAlloc`/`spillSlotOf`/`spillTypeOf`/`isSpilled`/
  `spilledDefinitionCount`/`spilledDefinitionAt`（返回最终数据记录 `SpillRecord.Def`）/`isOutsideFrame`/`allocEmission` 及 `frameType`/
  `retLocation`/`retFrameSlot`；不暴露 owner 指针、策略表或 owner 迭代器（纯数据记录可直接返回值），需要
  策略或独立审计来源的消费者直接持有对应 owner（例如 `PlacementAudit.report` 的 `ReportInput`）。`Storage.build`
  直接按固定脚本消费各 owner 的显式 frame 请求
  （pc → frame 参数 → alloc → call-result → resume-value → spill → ret → child → `FrameLayout.finish`），
  把槽号写回对应 owner 并完成 `FrameLayout`，再返回借用 owner 的视图。
- 不做：跨挂起/策略判决（`ValueRequests`/`CallSites`/`SpillAnalysis`/`ParamFact`）、帧数据所有权、AIR 发射；
  不拥有集合、无 `deinit`。视图指针指向 `Session` 的稳定字段，在 `runPipeline` 中 owner 就绪后构造，
  `Session` 此后不得整体搬移。
- 牵动：`placement-reach`、`alloc-placement-reach`、`call-result-load`、`resume-value-load`、`frame-bytes`。
- 第一处：文件头的视图/布局分工、`build` 的调用序与查询方法。

**`SlotLoads.zig`**
- 职责：slot load 引擎：`groupReaders`/`groupByBody`/`preheaderFor`/`mergeForwardGroups`/
  `mergeBranchGroups`/`mergeDeliveryGroups`/`installGroupedLoads`/`installContinuationSnapshot`/
  `installStackParamLoads`/`serveReads`/`collectEmittedReaders`（消费 `EmissionOrder.readersOf`）；`LoadAnchorKind` token
  闭集（`def_reader`/`continuation`/`body_first`/`cycle_container`/`entry`/`branch`/`delivery`）。
- 不做：决定某个源是否需要槽；只消费 `SlotWrite`/`SlotReadSpec` 并把读者重定向到 load。
- 牵动：`param-load`/`block-param-load`/`register-value-load`/`resume-value-load`/`call-result-load`。
- 第一处：文件头入口组合表与 `groupReaders`/`preheaderFor`。

**`FrameSignature.zig`**
- 职责：`capture`（air_len、pc_ty、suspend_points、spill_defs、`ValueRequests.RetLocation`）与
  `assertMatches`（比较重建后的 pc_ty/suspend_points/spill_defs/ret_location；扫描新增指令只允许
  `TaskSpawn.isExpansionInst` 或 `non-runtime` 块参数 label；`SpawnAllocs` 单独准入；重扫
  `rewritten_insts` 与新增指令的 off-frame operand crossing，off-frame 判定只问 `Storage.isOutsideFrame`）；
  纯重算入口是 `ValueRequests.RetLocation.decide`。
- 前提：重算 ret-location 复用捕获前的 `ValueRequests.ret_ptr_insts`（`MatchInput.ret_ptr_insts` 切片）与 Session 解析后的 `result_ty`（`MatchInput.result_ty`），因为 spawn 展开不产生 `.ret_ptr` 且不改变结果类型；
  新增该能力时必须先刷新根列表。
- 不做：修改 plan/storage；证明来自比较，失败即 `abortCompilation`。

**`PlacementAudit.zig`**
- 职责：单一 `report` 入口先输出六个值族事件（`alloc`/`callResult`/`retLocation`/`resumeValue`/`blockParam`/
  `registerValue`，均作为 `Placements.PlacementCounts` 的构造器）＋ `locals-placement` 帧组视图，再输出
  `frame-bytes`/`frame-padding`（`FrameSlotCounts.init` 经 `FrameLayout.localSources()` 读取）；每事件与帧源两半对账；入口接收 `ReportInput`，显式携带 lowering 上下文、独立 owner、`FrameLayout` 与 `FlatBody`，不经 `Storage` 合成查询。
- 不做：判决（`PointerFlow`/`CallSites.collectCallResults`/`ValueRequests.classifyAllocs`/`ValueRequests.classifyResumeValues`/`SpillAnalysis`）；它把已定结论变成可读计数与断言。
- 时机：唯一入口在 `Plan.rebuild` 与 `Session.prologue` 之后调用；placement 分母取重建后的 spill，frame 部分只读 `FrameSignature` 证明未变的 frame layout，call-result/StackParams 共享存储存在性/指针数/AIR 形状读 `FlatBody` 实际发射结果。
- 牵动：`placement-reach`、`log-schema`、`frame-bytes.py`。

### 7.5 发射层

**`BodyPrologue.zig`**
- 职责：序言阶段：`emitEntryStorage`（按 `CallSites` 的 `StackParamsSummary`／`CallResultStackSummary` 发射共享 `StackParams` alloca、共享 call-result alloca 与逐站点 typed pointer，存入 `FlatBody`）、`rewriteStorage`（参数 frame/stack 读、`forwardAllocLoads`、提升局部重指、
  `ret_ptr` 重指/scratch）、`emitSpills`（spill 槽指针/store/load 分组）、`serveCallResultReads`、
  `serveResumeValueReads`（含 `serveGroupedResumeValueReads`/`serveDirectResumeValueReads`）、
  `serveZeroWidthReads`、`emitDebugInfo`；`redirectUses`/`auditUses`、`slotLoads`。
- 不做：放置判决；执行已定判决并记录 splice。
- 牵动：`param-load`/`alloc-load`/`register-value-load`/`resume-value-load`/`call-result-load`/
  `zfn-debug-info`/`borrows`。
- 第一处：文件头阶段表、`rewriteStorage` 与 `emitSpills`。

**`Emitter.zig`**
- 职责：平坦体递归发射：`finish`/`emitBody`/`emitBodyExit`、`emitChild`/`emitMaterializedLabel`、
  `emitChildCall`、`emitCancelGuard`、`emitSwitch`/`collectSwitchPlan`/`emitSwitchDispatch`、
  `emitTryArm`、`emitYield`/`emitResumeValueSave`、`emitBr`/`emitRet`/`emitRepeat`、`emitExitTail`/
  `flushYieldEdges`；`mark`/`markFraming`、`assertLabelCanEnter`/`assertColdLabelTarget`、
  `assertSplicesLaid`、`cleanupBodiesEmitted`。
- 不做：决定放置（问表）；每个 member 必须显式终结，容器 child 的 fallthrough 必须显式分支。
- 牵动：`tag-placement`/`terminator-arms`/`body-containers`/`dispatch-shape`/`zcall-*`/`branch-hints`。
- 第一处：`emitBody` 成员循环与 `emitChildCall`。

**`FlatBody.zig`**
- 职责：发射态 pack：`base_refs`、`writer`、`emitted_body`、`member_marks`、
  `frame_access`、`result_ptr`、`loads_before`、`store_by_def`、`cleanup_bodies_emitted`、`zcall_stack_params_alloc`、
  `call_result_stack`、`call_result_stack_alloc` 与查询/登记接口（`zcallStackParamsAlloc`/`callResultStackAlloc`/`callResultStackPtrCount`/`addCallResultStackPtr`/`callResultStackPtr`）；`init`/`deinit`。
- 不做：阶段顺序与决策；由 `Session` 在序言/发射前填充。

### 7.6 装配与验证层

**`EmittedBody.zig`**
- 职责：提交前验证：`check`（exit pair、flat block shape、flat branch args、members 唯一、label id
  唯一、可见性/支配、slot align）、`assertZFnFlatControl`、`assertAllocPlacements`
  （`assertStackUsesOf`/`assertLaidDownStackUse`/`assertAppendedStackUse`）、
  `assertHiddenRegionsStayTyped`、`assertGraphEdges`（OriginMarks + blocks + CFG 双向对拍，含 try
  替身/容器/挂起 continuation/不可达块规则）；内部 dominator intervals/DFS。
- 不做：修改 AIR；失败经 `FailureSink` 或 `abortCompilation` 返回。
- 牵动：`failure-origins`/`air-data`/`live-across-suspend-reach`/`placement-reach`。
- 第一处：`check` 的调用表与 `assertGraphEdges` 的 EdgeCheck。

**`InstLoc.zig`**
- 职责：任意 AIR 指令定位与原位写回：`locateBody`/`bodyContaining`/`writeBodyAt`/`spliceAtLoc`、
  `locateNextExpansion`（`.drive`/`.spawn`；`LocatedExpansion`）、`replaceZWithNoOp`、
  cleanup/switch/cond arm/try body 写回；可定位体集合 = `TagSets.body_host`。
- 不做：判定该不该改写；只回答在哪及怎么写回。

**`TaskDrive.zig`**
- 职责：`@resume`/`@cancel` 展开（普通函数与 zfn 共用）：`decodeDriveInput`、`emitSequence`/
  `emitDriveGuard`/`emitDriveResumeStore`/`emitDriveCalleeOperands`/`emitDriveCall`、
  `TaskAbi.emitTerminalSequence`、`expand`/`expandResume`/`expandCancel`。
- 不做：zcall 调用点（`Emitter.emitChildCall`）、spawn。
- 第一处：`decodeDriveInput` 与 `emitSequence` 的步骤 doc。

**`TaskSpawn.zig`**
- 职责：`@spawn` 展开：`Expansion{count,rewritten_insts,stack_allocs}`、`SpawnSite.decode`、
  `expand`（逐站点循环、失败集）、`expandSpawn`、`emitSpawnHead`/`Ctx`/
  `Frame`/`Params`/`ResultOperand`、`isExpansionInst`、`assertSpawnHeadFieldsWritten`。
- 不做：frame layout（读 `zfn_frame_types` 已发布类型）；spawn 自身的 alloca 由 caller 登记。
- 牵动：`spawn-*`、`zfn-abi-attrs`、`FrameSignature`。
- 第一处：`expandSpawn` 的相位注释与 `isExpansionInst`。

**`TaskAbi.zig`**
- 职责：task head ABI：`Layout` 常量、`Head.resolve`（按字段名解析、state 变体校验）、
  `StateIndex`、`emitStateAccess`/`emitResumingPayloadPtr`/
  `emitCancelPtr`/`emitCancelAccess`、`emitTerminalSequence`、`publishedType`。
- 不做：spawn/drive 相位；不自己查 `on_finish` 声明（读 `zfn` 发布事实）。
- 第一处：`Head.resolve` doc。

**`Session.zig`**
- 职责：`AirSnapshot`、`Session` 字段、`init`/`deinit`、`lowerZFnBody`（`errdefer rollback`）/`rollback`/
  `dropPublication`、`runPipeline`（阶段表）、`resolveResultType`/`captureMainBody`/`initParamInsts`/
  `proveTaskHead`/`assertNoAirGrowth`/`publish`/`expandSpawn`/`prologue`/`emit`/`verify`
  （含末步 `AirChecks.checkLoweredAir`）。
- 不做：具体布局与发射（都在被调方）；它拥有事务边界与顺序。
- 第一处：`runPipeline` 阶段表与 `prologue`。

**`AirChecks.zig`**
- 职责：`checkLoweredAir`（main body 解码、可达 body 收集、unlowered z 扫描、`checkEmitOrder`）、
  `assertOrdinaryBodyClean`（普通函数 expansion 出口检查 inserted z tag 与 body 成员边界；无
  frontend z tag 的普通体在入口 fast path 返回，不经过该检查）与 `logViolation`。
- 不做：发射体语义检查（`EmittedBody`）、回滚（`Session`）。
- 第一处：`checkLoweredAir` 与 `assertOrdinaryBodyClean` 的 doc。

**`Diagnostics.zig`**
- 职责：`reportFailure`（shape/internal 两族措辞不混）、`reportShapeFailure`/
  `reportInternalFailure`/`reportDecodeNote`、`scanUnlowered`（`UnloweredScan{count,subject_tag}`）。
- 不做：分类；`first_failure` 优先于 unlowered tag。

**`Pass.zig`**
- 职责：pass 入口：计数、混合 z_yield/z_call 检查、zfn/普通分派、普通函数 drive/spawn 展开、
  `exitVerdict`/最终报告、普通函数出口的 `AirChecks.assertOrdinaryBodyClean`；无 frontend z tag 的
  普通函数在入口扫描后直接返回（无 expansion，无需经过出口检查）。
- 不做：任何具体改写；`lowerFnBody` 的注释是把"为什么普通函数只展开 drive/spawn 而 zfn 全在事务里"
  写成契约的位置。

---

## 8. 横切问题与常见误读

1. **tag 集合的副本**：`TagSets.body_container` / `InstView.childBodies` / `Emitter.emitBody` /
   `EmissionOrder.recordBody` 必须同集合；`TagSets.suspend_point` 必须等于 `EmissionOrder`/`LabelTables`/
   `SuspensionGraph` 的挂起点集合；`TagSets.non_register` / `PointerFlow.useRole` / `Flow.classify`
   的 null 臂集合由 `role-coverage` 对账。
2. **`InstSchema` 与走查**：`DataForm` 的成员表必须与 `Air.Inst.Data` 同序同数（编译期审计）；
   `PayloadForm` 驱动 `Operands.visitExtraHalf` 与 `InstView` 的 typed `Window`；新增 tag 先填 schema 行，
   再补 walker/视图的 form 臂（若有）。
3. **失败通道**：shape（程序可改）与 internal（编译器失败）两族措辞绝不共用；`first_failure` sticky；
   `error.ZLoweringFail` 是拒绝运输，`abortCompilation` 是 always-on 出口。
4. **日志词汇**：事件名 kebab-case、字段 snake_case；`placement` 六事件（`alloc-placement`/
   `call-result-placement`/`ret-location-placement`/`resume-value-placement`/`block-param-placement`/
   `register-value-placement`）＋ `locals-placement`；load 事件（`param-load`/`alloc-load`/
   `register-value-load`/`block-param-load`/`resume-value-load`/`call-result-load`）与锚点闭集
   `anchor_kind`。改事件名要同步 `check-log-schema.py`、`failure-handling.md` 与探针。
5. **上限值**：`max_body_nesting = 1024`、`TagSets.count = 223`、`z_hidden_param_count` 来自
   `std.zig.AstGen` 的 `ZHiddenParam` 长度；`alloc_size: u32`/`alloc_align: u16` 是 spawn refusal 的
   shape 档，不是实现限制。
6. **块参数与不可达块**：
   - `z_label(T)` 定义块参数值；`z_br(label, arg)` 必须带与目标 `T` 精确相等的实参；`z_cond_br`/
     `z_switch_br` 只指向投影为 void 的 label。
   - `Emitter` 对每个 flat block 强制显式终结符；`assertFlatBlockShape` 拒绝相邻 label、label 前
     非终结符与终结符后仍有指令。
   - 不可达块仍会被发射（如全部 case 被折叠的 switch 臂、elided cancel guard 对应的 runtime-free
     cleanup 体）；`assertGraphEdges.checkDerived` 对入口不可达块豁免推导边，这是 over-approximation
     的既定口径，不是漏查。
7. **`SpillAnalysis` 与 `Storage` 的分工**：Spill 是 plan 层的派生集合与分母；槽号由 `Storage.build` 写入
   `SpillRecord.slot_of`，`Plan.rebuild` 只重派生集合、保留槽号，由 `FrameSignature` 证明一致。不要在
   `Storage` 里重新分析，也不要让 `SpillAnalysis` 分配槽。

### 建议阅读路径

1. 先读 §0/§2 确认相位，再按 §7 的卡片打开目标文件。
2. 沿"线"读：这个文件在哪个相位被调用？之前/之后是什么？顺序错会怎样？
3. 沿"通道"读：每个 `fail`/`abortCompilation`/`alwaysAssert` 问"用户能改吗、能带回去吗"。
4. 沿"对表"读 tag 相关 switch：它属于 §8.1 的哪组副本？
5. 沿"借用"读循环与长函数：循环里是否 append？`BodyRef.get()` 是否被绑定成局部？
6. 初读常见位置：
   - `Pass.zig`：终局 `exitVerdict` 三分支；
   - `Session.zig`：`runPipeline` 阶段表与 `AirSnapshot`；
   - `EmissionOrder.zig`：`recordBody` 的 switch 与 `buildUsersIndex`；
   - `SuspensionGraph.zig`：模块 doc、四态分类、`build` 的边臂；
   - `Storage.zig`：`Storage.build` 的布局脚本顺序与查询 facade；
   - `BodyPrologue.zig`：阶段表与 `rewriteStorage`/`emitSpills`；
   - `Emitter.zig`：`emitBody` 成员循环与 `emitChildCall`；
   - `EmittedBody.zig`：`check`、`assertGraphEdges`；
   - `BlockParams.zig`：`materialize`/`refreshLabelIds`/`fallthroughArg`。

### 已裁定的设计与边界

- **`alwaysAssert` 不是缺错误处理**：它检查编译器内部事实；`FrameLayout`/`PlacementAudit`/
  `PointerFlow` 的常量与表由构建期/运行期自检锁定。
- **`else => .escape` 是 fail-closed**：读不懂的地址 use 进帧，代价是帧字节而不是静默错值。
- **单测只锁定纯逻辑与边界形状**：运行期语义与发射面由语料与公开 gate 负责；不要为"分支没有单测"
  强加不存在的运行期单测。
- **`Storage.build` 是布局相位入口脚本**：调用序就是契约，函数内按固定顺序消费各 owner 的显式
  frame 请求并返回借用 owner 的只读视图。判决在 settle 相位由
  `ValueRequests`/`CallSites`/`ParamFact`/`SpillAnalysis` 完成，布局只做 `appendPcSlot`/
  `appendParamSlot`/`appendLocalSlot`/`appendChildSlot` 与槽号写回。
- **构造与分类用穷尽 switch 或单点表**：`TagSets`/`InstSchema`/`FrameSlotSource`/`Placement` 的
  成员变化应在编译期或自检中显式决策，不写静默 else fallback。

---

## 9. 一句话总结

`src/z_lowering` 的 46 个内部文件读起来像 46 个模块，实际是**一条按固定顺序驱动的流水线 ＋ 几组跨文件对表**：
流水线顺序只在 `Session.runPipeline` 声明一次；对表成员由 `TagSets`、`InstSchema`、`Air/Liveness.zig`
与 `Air.zig` 派生，由自检与 gate 守着。理解这套 pass 的关键不在"某个函数写得长不长"，在**每个文件是否仍然
只回答它该回答的问题**——判据是 §3 与 §7 的"不做"一栏与各组 gate。

> 用法：每次阅读取一个文件，先读本文 §7 对应卡片与 §8 的跨切面，再打开源码。
> 发现本文与源码不一致时，以源码和活文档为准，并在同一改动里修正本文（`docs/naming.md` §8）。
