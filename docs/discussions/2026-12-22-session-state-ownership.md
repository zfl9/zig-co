# Session 状态所有权与阶段编排收口

> 日期 2026-12-22。性质：架构讨论与实施记录，只作参考、不作判据；语义权威是 `z-spec.md`，
> 维护面契约是 `maintenance.md` §1，失败分档是 `failure-handling.md`，命名是 `conventions.md` §8。
> 源码结构以当前树为准，本文随实施进度同步。

## 1. 起点与问题

本轮开始时，`Session` 已经是 per-zfn lowering 的事务根，同时承担两件正交职责：

1. **所有权根**：持有整个 lowering 会话的状态和对象；
2. **组合根／编排脚本**：把阶段顺序写成读者可顺序读完的主体逻辑，阶段内部细节点进 owner 看。

起点结构的主要问题是已退役的 `SessionTables` 把五个生命周期的表混在一个 20 字段对象里：

- scope gate 解码的 `call_site_of`、`stack_param_merge_sites`、`zero_width_calls`；
- body 扫描出来的 `alloc_insts`、`ret_ptr_insts`、`resume_value_requests`、`zero_width_yields`；
- layout 期间才定稿的 call-result/取消策略；
- layout 写入的最终放置槽 `alloc_frame`、`call_result_frame`、`resume_value_frame`；
- prologue 期间写入的指针与 debug 表（其中三个字段只有 `BodyPrologue` 自己读写）。

起始时的结果是：

- 一个值“放在哪”要同时读 `SessionTables` 和 `Storage`；
- prologue-only 映射被延长到整个 Session 生命周期，并进入统一 deinit；
- 7 个下游文件 import 同一个 20 字段类型，各自只消费其中几项；
- 相位 finality 只能靠一张覆盖 scope gate/layout/prologue 的大表描述。

`Plan` 也容易被当作下一个消除目标，但它是下层模块（`Storage`、`FrameSignature` 等；整个 pass 内
只有 `Pass` 直接 import `Session`）共享规划上下文的依赖边界，并把 rebuild 生命周期集中在一处；
本轮保留 `Plan`，不把内部规划对象平铺到 `Session`，以免把 `Session` 变成被下层反向依赖的
god object；`Plan` 的 `Derived`/`Carried` 细分留待后续。

## 2. 采用的规则

### 2.1 状态所有权

- `Session` 是第 1 层：事务根，持有 snapshot、发布状态、scope facts 和第 2 层域对象。
- `session.xxx` 是第 2 层域对象/容器：按生命周期、写入/定稿阶段、消费者分组；
  每个字段组只按一个主要生命周期归属，不在容器里再嵌一个拥有独立生命周期/消费者的容器。
- 叶对象内部仍可封装 `ArrayList`/`HashMap`/值记录/内部索引（如 `FrameLayout`、`UsersIndex`、
  splice 表）；这些是表示细节，不算又一层 ownership 容器。
- call-scoped worker/view（`Storage.Builder`、`BodyPrologue`、`Emitter`、`SlotLoads`）不拥有
  Session 状态，不计入 ownership 深度。

### 2.2 脚本编排

- `Session.lowerZFnBody` 只保留事务外壳：`Session.init`/`deinit`（`errdefer rollback` 在 `deinit`
  之后注册，所以出错先回滚再释放）与单次 `try runPipeline`；末段自检 `AirChecks.checkLoweredAir`
  归 `verify`，不再单列提交前步骤。
- `Session.runPipeline` 是阶段级脚本：drive expansion 起头，之后每阶段一个明确调用；
  阶段内部子脚本（如 `Storage.Builder.build`）只在本 owner 文件内展开。
- 单跳转/单赋值 wrapper 不保留；顺序说明只在脚本入口写一处，阶段 helper 注释只写自己的前置条件与
  理由，不重复全局相位表。
- 借用 worker 不算脚本层。

### 2.3 本轮约束

只做架构/逻辑整理：**不改变 lowering pass 的语义、相位顺序、拒绝 tag、日志事件与计数、构建结果**。
每个字段移动都保持原写入点、读取方和收尾清理；每步跑 `gates.sh --preflight` 与相关单测，
最终跑 build + 单元 + 全量正例/拒绝 + 全量门。

## 3. 目标对象图（已落地）

```text
Session
├─ snapshot / published / scope facts（main_body、param_insts、result_ty）
├─ plan: Plan                     （保留：规划层容器）
├─ call_sites: CallSites          （z_call 解码、stack merge、结果/取消/零宽策略）
├─ value_requests: ValueRequests  （alloc/ret_ptr/resume/零宽 yield 请求，一次收集）
├─ param_fact: ParamFact
├─ storage: Storage               （最终放置槽与帧版式）
└─ flat_body: FlatBody            （prologue 产出、emitter 消费的发射材料）
```

字段迁移映射：

| 原 `SessionTables` 字段/类型 | 新归属 | 理由 |
|---|---|---|
| `call_site_of`、`stack_param_merge_sites`、`zero_width_calls`、`call_result_delegated`、`call_result_requests`、`call_result_stack_sites`、`call_result_stack_summary`、`cancel_guard_elided` | `CallSites` | 全部由 `.z_call` 站点解码/派生，同属 call-site 域；`CallSites` 拥有 `build`、`collectCallResults`、`collectCallTails` |
| `alloc_insts`、`ret_ptr_insts`、`resume_value_requests`、`zero_width_yields` | `ValueRequests` | 从 body tree 一次收集的放置输入/零宽 yield 分类；不随 `Plan.rebuild` 重收 |
| `alloc_frame`、`call_result_frame`、`resume_value_frame` | `Storage` | layout 的最终放置结果；与 `alloc_stack`、`resume_value_direct` 同属“值放在哪”的唯一答案（stack call-result 共享槽由 `BodyPrologue.emitEntryStorage` 发射、`FlatBody.call_result_stack` 持有） |
| `alloc_forwarded_loads`、`debug_dropped`、`resume_value_save_readers` | `FlatBody` | prologue 产出、emitter 消费的发射材料 |
| `param_frame_field_ptr`、`param_stack_load_sites`、`spill_slot_ptr` | `BodyPrologue` 临时字段 | 只在 prologue 内部读写，生命周期与 `BodyPrologue` 一致 |
| `SessionTables.StackParamLoadSite` | `SlotLoads.StackParamLoadSite` | 构造方是 `SlotLoads.installStackParamLoads`，`BodyPrologue` 复用同一类型 |
| `FrameSignature.MatchInput.tables` | `ret_ptr_insts: []const Air.Inst.Index` | 该参数唯一用途是读 `ret_ptr_insts`；传切片避免无谓绑定整个对象 |
| `Storage.ret_slot_ptr` | `FlatBody.ret_slot_ptr` | prologue 生成、emitter 读取的发射材料，不再回写布局产物 `Storage` |
| `SessionTables.zig` | 已删除 | 字段按上述生命周期与消费者归属完成拆分 |

`task_ty`（编译期全局唯一的 `@Task()` head 类型）不归任何 phase 对象缓存：
`BodyPrologue`、`Emitter`、`EmittedBody.assertHiddenRegionsStayTyped` 都在需要的点通过
`TaskAbi.publishedType(zcu)` 从 owner 读取；`CallSites` 与 `ValueRequests` 都不依赖 TaskAbi，也不做
task head 检查。Task head 的布局证明由 `Session.proveTaskHead` 在 scope gate 开头统一执行
（`TaskAbi.Head.resolve`），不再挂在 `CallSites` 或 `ValueRequests` 上；该调用的返回值是校验证明，
不需要被后续阶段消费。缺失已发布的 Task head 不是可跳过的分支，而是在 scope gate 拒绝 `task-ty`。

## 4. 实施顺序与取舍

实施按低风险到高风险推进，每步保持可独立编译/验证（均已完成）：

1. prologue-only 映射回到 `BodyPrologue`，`StackParamLoadSite` 归 `SlotLoads`；
2. prologue→emitter 的映射迁入 `FlatBody`；
3. layout 最终放置槽迁入 `Storage`；
4. 站点域拆出 `CallSites`（含 `build`/`collectCallResults`/`collectCallTails`）；
5. body 请求域拆出 `ValueRequests`，删除 `SessionTables.zig` 和旧引用；
6. `FlatBody` 接管 `ret_slot_ptr`，`BlockParams.materialize` 在 rebuild 不再要求 stack-merge 切片；
7. 同步活文档（`maintenance.md`、`glossary.md`、`conventions.md`、架构讨论、相关讨论档）与门/测试注释。

主要取舍：

- **不复用 `SessionTables` 改名**：名字只是表象，问题是 20 个字段跨多个生命周期；按消费者/生命周期
  拆成 `CallSites`、`ValueRequests`、`Storage`、`FlatBody`、`BodyPrologue` 后每个对象只有一个
  主要写读契约。
- **不把 `ValueRequests` 放进 `Plan`**：`Plan` 每次 spawn rebuild 会重派生一批表；`ValueRequests`
  是一次收集的事实，spawn expansion 新增的 `.alloc`（stack tuple）不能混入源 alloc 分母；
  独立对象让“只收集一次”的生命周期显式可见。
- **`CallSites` 保留 call-result 策略**：`call_result_delegated`/`call_result_requests`/
  `call_result_stack_sites`/`call_result_stack_summary`/`cancel_guard_elided` 都只从 `.z_call` 站点与
  `EmissionOrder.readersOf`／发射图派生，且 Emitter/PlacementAudit/BodyPrologue 需要与 `call_site_of`
  一起读；分开会重新制造跨对象查询。
- **`FrameSignature` 只收切片**：它不消费整个值请求域，`ret_ptr_insts` 切片与原输入语义等价且依赖更窄。
- **`BodyPrologue` 临时字段**：三个 map 不再跨出 prologue；`BodyPrologue.deinit` 负责释放，
  `Session.prologue` 在局部 worker 上 `defer` 清理。
- **`ret_slot_ptr` 归 `FlatBody`**：它是 prologue 生成、emitter 读取的指针材料，与 `frame_access`/`result_ptr` 同生命周期；
  `Storage` 只保留布局决策 `ret_location`/`ret_slot`，减少“冻结后回写”。
- **rebuild 不再转发 stack-merge 切片**：spawn 展开不产生新的 `z_call`，`BlockParams` 保留已有 `.call_merge`
  条目；`Plan.build/rebuild` 只重建自身派生表，不再承担两个 ownership 容器之间的切片转运。
- **未采纳的替代方案**：
  - 把 `Plan` 整块平铺到 `Session`：会把规划上下文散成多层参数或让下层模块反向 import `Session`；
  保留 `Plan` 作为第二层容器，`Derived`/`Carried` 细分留待后续。
  - 把 `ValueRequests` 放进 `Plan`：`Plan` 每次 spawn rebuild 会重派生表，而请求列表只在首轮收集；
  独立对象把这层生命周期差异显式化。
  - 把 call-result/取消策略拆出 `CallSites` 到 `Storage`/`Emitter`：它们与 `call_site_of` 一起被读取，
  按 call-site 域归组避免重新制造跨对象查询。
- **不改行为**：字段/方法的移动保持调用顺序、错误 tag、断言文本、事件字段和 deinit 顺序；
  任何需要改变语义的想法都不在本轮落地，只记入待议。

## 5. 验证记录

本轮实施后的最终验证（2026-12-22）：

- `./work/build.sh`：**BUILD OK**，stage3 `0.15.2+co.ae27e29646ed073fce290dfa988ef2d08e7696fddc7fb7e3134982ff14737977`；
- `./work/run-unit.sh`：**161/161 PASS**（其中 `z_lowering` 模块单测 111/111）；
- `./work/run-tests.sh`：**880/880 PASS**；
- `./work/run-reject.sh`：**150/150 REJECT**；
- `./work/gates.sh`：**pass=65 red=0 skip=0**；
- `./work/gates/sweep.sh --only airdata_data`：**pass=1 fail=0**（同步了 gate fixture 的源码路径）。

各中间提交均先过 `gates.sh --preflight`；拆分 `SessionTables` 的提交另跑 `run-unit.sh z_lowering`（111/111）。

## 6. 需要用户过目的点

- `CallSites` / `ValueRequests` 的命名与边界是否合意（尤其 `ValueRequests` 是否覆盖零宽 yield 的语义）。
- `Plan` 暂保留为第二个 ownership 容器；后续是否值得继续拆 `Derived`/`Carried`，或把 `Plan` 的
  叶对象平铺到 `Session` 并用临时 `PlanView` 传给下层。
- `Storage` 仍有 `spawn_stack_allocs` 在 expand 阶段追加（布局已定稿后的扩容记录）；本轮保持该位置，
  后续可评估是否把它作为扩张产物单独定位。
  `ret_slot_ptr` 已迁入 `FlatBody`，不再属于此待议项。
- `BodyPrologue`/`Emitter` 仍通过多个指针字段借用 Plan/FlatBody 子表；后续若继续收口，可评估
  把更多窄借用合并为明确的 worker 输入对象，但不应引入新的通用 bag。
