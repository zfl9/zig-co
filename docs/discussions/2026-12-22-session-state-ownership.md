# Session 状态所有权与阶段编排收口

> 日期 2026-12-22；结构记录更新 2026-12-24。性质：架构设计记录与实施说明，只作参考、不作判据；
> 语义权威是 `z-spec.md`，维护面契约是 `maintenance.md` §1，失败分档是 `failure-handling.md`，
> 命名是 `conventions.md` §8。源码结构以当前树为准，本文随实施同步。

## 1. 目标与规则

`Session` 同时承担两件正交职责：

1. **所有权根**：持有整个 lowering 会话的状态和对象；
2. **组合根／编排脚本**：把阶段顺序写成读者可顺序读完的主体逻辑，阶段内部细节点进 owner 看。

采用的规则：

- `Session` 是第 1 层：事务根，持有 snapshot、发布状态、scope facts 和第 2 层域对象。
- `session.xxx` 是第 2 层域对象：按生命周期、写入/定稿阶段、消费者分组；每个字段组只按一个
  主要生命周期归属，不在容器里再嵌一个拥有独立生命周期/消费者的容器。
- 叶对象内部仍可封装 `ArrayList`/`HashMap`/值记录/内部索引（如 `FrameLayout`、`UsersIndex`、
  splice 表）；这些是表示细节，不算又一层 ownership 容器。
- call-scoped worker/view（`BodyPrologue`、`Emitter`、`SlotLoads`）不拥有
  Session 状态，不计入 ownership 深度。
- `Session.lowerZFnBody` 只保留事务外壳：`Session.init`/`deinit`（`errdefer rollback` 在 `deinit`
  之后注册，所以出错先回滚再释放）与单次 `try runPipeline`；末段自检 `AirChecks.checkLoweredAir`
  归 `verify`。
- `Session.runPipeline` 是阶段级脚本；阶段内部子脚本（如 `Storage.build` 的布局顺序）只在本 owner
  文件内展开。单跳转/单赋值 wrapper 不保留；顺序说明只在脚本入口写一处。

架构约束：**不改变 lowering pass 的语义、相位顺序、拒绝 tag、日志事件与计数、构建结果**。
所有调整都保持原写入点、读取方和收尾清理。

## 2. 当前对象图

```text
Session
├─ snapshot / published / scope facts（main_body、param_insts、result_ty）
├─ plan: Plan                     （body_tree、label_tables、block_params、emission_order,
│                                   spill_record、graph、lowered_try_of、missed_refs）
├─ call_sites: CallSites          （z_call 解码/策略、call-result 帧槽、零宽、stack/frame 分类与 summary）
├─ value_requests: ValueRequests  （alloc/ret_ptr/resume 请求与零宽分类、ret-location/alloc/resume 判决与槽表）
├─ spawn_allocs: SpawnAllocs      （spawn 展开追加的 per-site StackParams 栈 alloc）
├─ param_fact: ParamFact          （参数 frame/stack/none 事实与 StackParams 类型）
├─ frame_layout: FrameLayout      （帧槽列、组边界、frame_ty 与序言发射原语）
├─ storage: Storage               （借用上述 owner 的只读存储查询门面）
└─ flat_body: FlatBody            （prologue 产出、emitter 消费的发射材料）
```

### 2.1 各值族的判决归位

跨挂起判定由值族 owner 自己做，`Storage` 不再做分析或策略判决：

- `ParamFact`：`init` 读 `crossesSuspend` 决定参数 `frame`/`stack`；
- `SpillAnalysis`：`analyze` 读 `graph.crossesSuspend` 决定 `SpillRecord.defs`；
- `ValueRequests`：
  - `build`（首次 AIR 增长前）收集源请求与零宽分类；
  - `settle`（单一入口）依次分发：`decideRetLocation` 运行 `ValueRequests.RetLocation.decide`，
    消费 `ret_ptr_insts` 与 `result_ty` 给出 `.none`/`.direct`/`.frame`；`classifyAllocs` 运行
    `PointerFlow.analyze` 判定每个源 `.alloc` 的栈/帧去向并记录 `alloc_stack`/`alloc_anchor`
    与 `alloc-*` 事件；`classifyResumeValues` 用 `SuspensionGraph.zInstResultStaysInSegment`
    标记 `resume_value_direct` 并把其余值记入 `resume_value_frame_requests`（由布局分配槽）；
- `CallSites`：`settle`（单一入口）先由 `collectCallResults` 用 `zInstResultStaysInSegment`
  分 `call_result_stack_sites` 与 `call_result_frame_requests`，再由 `collectCallTails` 在
  `ret_location` 定稿后决定取消门省略；
- `SpawnAllocs`：`Session.expandSpawn` 把 spawn 展开追加的 `.alloc` 登记进来；它既不是
  `ValueRequests` 首次收集的源请求，也不属于布局产物。

对应到保存数据的 owner：

| 数据 | owner | 说明 |
|---|---|---|
| `call_result_delegated`/`call_result_requests`/`call_result_stack_sites`/`call_result_frame_requests`/`call_result_stack_summary`/`call_result_zero_width`/`call_result_frame_slots`/`cancel_guard_elided`/`stack_param_merge_sites`/`child_slot_summary`/`stack_params_summary` | `CallSites` | 站点域策略与最终槽表；`settle` 在 post-emission storage-decision 相位分发 `collectCallResults`/`collectCallTails` |
| `alloc_insts`/`ret_ptr_insts`/`resume_value_requests`/`resume_value_zero_width`/`alloc_stack`/`alloc_anchor`/`alloc_frame_requests`/`alloc_frame_slots`/`resume_value_direct`/`resume_value_frame_requests`/`resume_value_frame_slots`/`ret_location`/`RetLocation`/`ret_frame_slot` | `ValueRequests` | 源请求、分类判决与槽表；`build` 在首次 AIR 增长前，`settle` 入口在 emission 表之后分发三个分类步骤 |
| `alloc_insts`（spawn 追加 `.alloc` 集合） | `SpawnAllocs` | expansion 生命周期，独立 Session 叶子；写操作在 owner，`Storage` 只读查询 |
| `SpillRecord.defs`（`FrameRequest` 列表）/`ty_of`/`slot_of` 与计数 | `SpillRecord`（`Plan` 持有） | `SpillAnalysis` 产出带 `DefSource` 的请求，布局遍历 `frameRequests()` 并用 `reserveSlot`/`putSlot` 填槽 |
| 帧槽列、组边界、`frame_ty` | `FrameLayout` | `FrameLayout.finish` 写入 `frame_ty` 并校验槽组 |
| `alloc_forwarded_loads`/`debug_dropped`/`resume_value_save_readers`/`ret_frame_slot_ptr`/共享 entry-zone 指针 | `FlatBody` | prologue 产出、emitter 消费的发射材料 |
| `param_frame_field_ptr`/`param_stack_load_sites`/`spill_slot_ptr` | `BodyPrologue` 临时字段 | 只在 prologue 内部读写，由 `BodyPrologue.deinit` 释放 |

`Storage` 是**只读查询门面**，不拥有集合、无 `deinit`：

- `Storage.build` 按固定脚本消费各 owner 的显式 frame 请求：pc → frame 参数 → alloc →
  call-result → resume-value → spill → ret → child → `FrameLayout.finish`，把槽号写回对应
  owner 后返回借用视图；
- 查询 API 统一回答“值在哪”：`isOutsideFrame` 合并 `alloc_stack`、`spawn_allocs`、
  `resume_value_direct`、`call_result_stack_sites`；`allocEmission`、`allocAnchor`、各 frame slot
  查询、spill 查询、`frameType`/`retLocation`/`retFrameSlot` 都从这里进入；`Storage` 不返回
  owner 指针、策略表、请求/来源列表或 owner 迭代器；
- `FrameSignature.UseCheck` 因此只问 `storage.isOutsideFrame(operand)`，不再知道 call-result
  stack 属于 `CallSites`；`BodyPrologue`/`Emitter`/`EmittedBody` 的存储查询走该视图；需要某个
  owner 的策略或独立对账来源的消费者直接持有该 owner（`PlacementAudit.report` 通过显式
  `ReportInput` 取得 `frame_layout`/`value_requests`/`call_sites`/`spill_record`/`flat_body`，
  不经过 `Storage` 的合成查询）。

### 2.2 借用视图的生命周期

`storage` 字段在 `Session.runPipeline` 中、owner 表就绪后由 `Storage.build` 构造，内部保存
`&self.frame_layout`、`&self.value_requests`、`&self.call_sites`、`&self.plan.spill_record`、
`&self.spawn_allocs` 等指针。`spawn_allocs` 在 `Storage.build` 期间为空：布局发生在 publish 与
`expandSpawn` 之前，`Session.expandSpawn` 随后就地填充同一个 Session 字段，返回的视图通过同一
借用指针在重建证明、序言、发射与审计中看到这些条目。`Session.init` 已按值返回并赋给
`lowerZFnBody` 的局部变量，此时 `session` 在栈上的地址已经稳定；`runPipeline` 接收 `*Session`，
在之后的生命周期内不再移动或拷贝 `Session`，字段内容变更也不改变字段地址，因此这些借用指针有效。约束是：

- 不要在 `Session.init` 的返回值字面量里提前建立指向自身字段的指针；
- 视图建立后不得按值返回/拷贝/搬移整个 `Session`；
- 视图不持有指向 `Storage.build` 临时局部对象的指针，只指向 `Session` 的稳定兄弟字段。

`Storage` 视图在 `Session.deinit` 中不需要释放；`Session.deinit` 释放 `frame_layout`、各值族
owner、`spawn_allocs`、`plan` 和 `flat_body`。

### 2.3 命名约定

零宽站点字段统一按值族前缀命名：

- `ValueRequests.resume_value_zero_width`，访问器 `isResumeValueZeroWidth` /
  `resumeValueZeroWidthKeys`；
- `CallSites.call_result_zero_width`，访问器 `callResultZeroWidthKeys` /
  `collectCallResultZeroWidth`。

`CallTailShape` 的枚举值保留 `.delegated_direct_return` / `.zero_width_direct_return`，保持尾形名的
简洁对称。

## 3. 流水线中的位置

```text
scope gate:
  CallSites.build(plan)             // 解码站点、stack merge、零宽、summary
  ValueRequests.build(plan)         // 首次增长前收集源请求与零宽 yield
  assertNoAirGrowth
first growth:
  LoweredTry.lower
emission tables:
  Plan.prepareEmission(call_sites.stackParamMergeSites())  // materialize + order + graph + spill
parameter facts:
  ParamFact.init
storage decisions:
  value_requests.settle(plan, result_ty)       // ret-location, alloc, resume internally
  call_sites.settle(plan, result_ty, value_requests.retLocation() == .none)
layout:
  Storage.build(frame_layout, owners...)  // pure slot allocation; returns Storage view
publish -> expandSpawn (registers SpawnAllocs) -> prologue -> placement audit -> emit -> verify
```

`CallSites.build` 必须在 `LoweredTry.lower` 前（站点解码先于 try 替身）且在 `prepareEmission` 前
（提供 stack-param merge 站点）；`ValueRequests.build` 保持在首次增长前，收集源 body 请求；
`value_requests.settle`/`call_sites.settle` 必须在 `prepareEmission` 后（需要 `EmissionOrder.readersOf`、`SuspensionGraph`、`PointerFlow`）且在
`Storage.build` 前（布局只消费已定判决）。

## 4. 取舍与未采纳方案

- **判决与布局分离**：`ValueRequests`/`CallSites`/`ParamFact`/`SpillAnalysis` 各自决定“是否需要帧
  槽/放在哪类”；`Storage.build` 只分配槽号并落表。`Storage` 视图不再承载放置判决或图查询。
- **`Storage` 做只读视图而不是数据 owner**：数据留在值族 owner 与 `FrameLayout`，普通调用点只面对
  最终存储/帧形状查询面；需要策略表或独立对账来源的消费者直接持有对应 owner 或布局（如
  `PlacementAudit.report` 的 `ReportInput`）；`isOutsideFrame` 一行取代 FrameSignature 等处的
  跨 owner 组合。
- **`SpawnAllocs` 独立 owner**：展开期写入、重建后存活的生命周期与预增长 `ValueRequests` 不同，
  也不属于 `FrameLayout` 输出；放进 `Plan` 会把 expansion 产物混进规划派生表。独立叶子最窄，
  `Plan.rebuild` 不需要保留它的特例字段，`Storage` 视图只借用查询。
- **槽表归值族 owner**：`ValueRequests` 持 `alloc_frame_slots`/`resume_value_frame_slots`/`ret_frame_slot`，
  `CallSites` 持 `call_result_frame_slots`，`SpillRecord` 持 `slot_of`；各 owner 在判决阶段预留槽表容量并产出显式 frame 请求列表，布局只做 `appendLocalSlot` + `putAllocFrameSlot`/`putResumeValueFrameSlot`/`putCallResultFrameSlot`/`putSlot`（`SpillRecord` 在布局阶段逐项 `reserveSlot`/`putSlot`，其 `defs`/`slot_of` 由 `resetPreservingSlots` 跨 `Plan.rebuild` 保留），保留失败顺序。
- **保留 `Plan` 不摊平**：它是下层模块共享规划上下文的依赖边界；`Plan` 只持有规划派生表与
  `spill_record`，不再挂 expansion 追加的 `.alloc` 集合。
- **未采纳**：
  - 把 `Storage` 做成持有兄弟字段指针、在 `Session.init` 返回值字面量里初始化的视图：`Session`
    按值返回/拷贝会使指针悬垂；当前只在 `runPipeline` 中 owner 稳定后构造。
  - 把 expansion 追加的 `.alloc` 集合放进 `ValueRequests`：与首次收集/不随 expansion 变化的请求生命周期
    冲突，源 alloc 分母会被污染。
  - 把 expansion 追加的 `.alloc` 集合放进 `Plan`：`Plan` 是重派生规划层，expansion 实际新增的是 AIR 指令
    集合；独立 `SpawnAllocs` 更窄且不要求 `Plan.rebuild` 理解它。
  - 把 `RetLocation`/`alloc`/`resume` 判决留在布局层：会让布局依赖 `EmissionOrder`/
    `SuspensionGraph`/`PointerFlow` 并重复跨挂起查询；各值族 owner 已经拥有同类判据。
  - 保留 `zero_width_*` 字段名：字段前缀不统一；全局改为 `resume_value_zero_width` /
    `call_result_zero_width`，枚举尾形名保持简洁。

## 5. 验证记录

最终验证（2026-12-25）：

- `./work/build.sh`：**BUILD OK**，stage3 `0.15.2+co.693ab930b5b5264e983de234bf05a4265364960e650dca84583f5af5e17807b5`；
- `./work/run-unit.sh`：**163/163 PASS**；
- `./work/run-tests.sh`：**880/880 PASS**；
- `./work/run-reject.sh`：**150/150 REJECT**；
- `./work/gates.sh`：**pass=65 red=0 skip=0**。

## 6. 需要过目的点

- `SpawnAllocs` 独立叶子的边界是否合意（替代放进 `Plan` 或 `ValueRequests`）。
- `Storage` 视图的查询面：只保留跨 owner 聚合与最终存储事实查询，不暴露 owner 指针、策略表或
  独立审计来源；`PlacementAudit.report` 接收显式 `ReportInput`，各源经 owner/布局接口读取。
- `ValueRequests` 同时持有请求、判决和槽表；后续是否值得再拆“请求 vs 判决”两个对象，或保持
  当前按值族聚合。
- `BodyPrologue`/`Emitter` 仍通过多个指针字段借用 Plan/FlatBody/owner 子表；后续是否进一步收成
  窄 worker 输入对象，但不应引入新的通用 bag。
