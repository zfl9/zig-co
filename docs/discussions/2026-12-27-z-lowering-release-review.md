# `src/z_lowering` 发布前全文 review

> 日期 2026-12-27。性质：review 工作记录与待裁定清单（草稿，逐模块补充中）。
> 语义权威是 `z-spec.md`，纪律与命名在 `conventions.md`，失败分档在 `failure-handling.md`，
> lowering 维护面在 `maintenance.md`。详细问题与修复内容记在本档，`open-issues.md` 只挂入口。
>
> 状态图例：**已修** = 已落地并通过 build/test/gates 验证；**待修** = 高置信、尚未落地；**待确认** = 需要人工裁定方向。
> 本轮验证（2026-12-27）：`./work/build.sh` BUILD OK（`0.15.2+co.83a166ee...`）、`run-unit` 162/162、`run-tests` 883/883（含新增同锚点回归 pin）、`run-reject` 152/152、`gates` pass=65 red=0 skip=0、`gates/sweep` pass=214 fail=0 skip=0。
> 复核日期 2026-12-28：§2.1 已裁定取消 `SpillAnalysis` 早退、保留完整 placement 分母，Graph 暂不加无 crossing 快路径；§1.3 的重复 label abort 死路径已删除；复核后 `./work/build.sh` BUILD OK（`0.15.2+co.358b7a93...`）、`run-unit` 162/162、`run-tests` 883/883、`run-reject` 152/152、`gates` pass=65 red=0 skip=0、`gates/sweep` pass=217 fail=0 skip=0。
> 收口验证（2026-12-28，fingerprint `78a7f9bd37a394d32aa7a36858ae5c49fd4e47132d7696bb6db7a172235527bc`）：`./work/build.sh` BUILD OK（`0.15.2+co.78a7f9bd...`）、`run-unit` 163/163（含新增 flat-yield 审计单测）、`run-tests` 888/888、`run-reject` 154/154、`gates` pass=66 red=0 skip=0、`gates/sweep` pass=220 fail=0 skip=0。

## 0. 范围与顺序

按模块/领域分 8 组逐个 review，覆盖 `src/z_lowering.zig` 与 `src/z_lowering/` 全部 47 个文件：

1. 失败与基础契约：`FailureChannel`、`Diagnostics`、`TagSets`、`TypeFacts`、`ZFnAbi`
2. AIR 读写与 schema：`AirView`、`InstSchema`、`InstView`、`AirWriter`、`InstWriter`、`Operands`、`InstTable`、`UsersIndex`
3. 控制流图与派生表：`BodyTree`、`LabelTables`、`BlockParams`、`EmissionOrder`、`SuspensionGraph`
4. 指针流与放置：`PointerFlow`、`SpillRecord`、`SpillAnalysis`、`SlotLoads`、`SpliceTables`、`OriginMarks`
5. 值族 owner 与查询视图：`ValueRequests`、`CallSite`、`CallSites`、`ParamFact`、`SpawnAllocs`、`FrameLayout`、`Storage`
6. ABI 与展开：`TaskAbi`、`TaskDrive`、`TaskSpawn`、`FrameSignature`
7. 发射、序言与提交检查：`BodyPrologue`、`FlatBody`、`Emitter`、`InstLoc`、`LoweredTry`、`EmittedBody`、`AirChecks`、`PlacementAudit`
8. 事务与入口：`Plan`、`Session`、`Pass`、`src/z_lowering.zig` 门面

## 1. 已确认问题

### 1.1 `SlotLoads` 同锚点分组未合并，导致同一指令锚点上发射重复 load（已修，已验证）

- **位置**：`src/z_lowering/SlotLoads.zig` `runGroupPipeline` / `mergeForwardGroups` / `mergeBranchGroups` / `mergeDeliveryGroups`。
- **状态**：已修（`4138ecfd fix(z_lowering): merge same-anchor slot-load groups`），已通过 `./work/build.sh`（BUILD OK）、`run-unit` 162/162、`run-tests` 883/883、`run-reject` 152/152、`gates` 65/65、`sweep` 214/214；新增 `mergeSameAnchorGroups` + `anchorCoversSameAnchorGroup`，在 branch/delivery 合并后收口同锚点组。另加回归 pin `tests/zfn-register-value-load-loop-arms.zig` 并接入 `register-value-load` 门：pre-opt IR 中 `%21 = load i32, ptr %10` 位于循环 preheader，两臂分别用 `%21` 读值；`register-value-load` 行报 `readers=2 loads=1 anchor_kind=cycle_container`。
- **现象**：多个组在 `preheaderFor` 中被提升到同一个循环容器锚点（例如循环体内 `if/else` 两臂各读一次同一寄存器值：`groupByBody` 形成两个 reader 锚点组，两者都通过 `preheaderFor` 改锚点为同一 `cycle_container`），`mergeForwardGroups` 只允许目标锚点**严格早于**源锚点（`earlier_node >= anchor_node` 跳过），同节点锚点的两个组永不合并，`installGroupedLoads` 会在同一容器前各铺一条 load，`load_count=2`、`readers=2`，而同位置共享一条 load 即可。
- **同源形态**：`branchMergeAt` / `mergeDeliveryGroups` 新追加的合成锚点组若恰好与已有 reader 锚点组同一锚点，也会产生同锚点重复组。
- **修复**：完成现有合并后增加同锚点合并：对同一指令锚点的未吸收组，若该锚点覆盖源组每个成员（成员等于锚点自身时不要求 `anchor_node < member_node`：load 本身就在锚点指令前发射），合并到确定的一个目标（按索引 tie-break 保证无环），然后才安装 load。吸收后保持 `load_count` 一致，不改变其他锚点/placement 计数。
- **验证**：新增的 `tests/zfn-register-value-load-loop-arms.zig` 与 `check-register-value-load.py` pin 钉住“`if` 两臂均在循环内、v 跨 `@yield` 后两臂各读一次”：pre-opt IR 在循环 preheader 只有一条 `load i32, ptr %10`，两臂共用；日志为 `register-value-load ... readers=2 loads=1 anchor_kind=cycle_container`，同锚点合并由门逐轮验证。
- **备注**：该修复不改变语义，只减少重复 load；若现有 gate 对某 shape 的精确 `loads` 计数发生预期变化，以本档记录逐条对账。

### 1.2 `Operands.walk` 的 `ok=false` 在 `.collect` 与可写 `.replace` 上不可达（已修，Option B）

- **位置/形态**：`Operands.VisitResult.ok` 只有在 `.check` 发现不可见操作数、或 `.replace` 遇到只读 walker（`dest_ptr == null`）时才可能为 `false`。生产代码中以下调用使用 `.collect` 或 `WritableWalker` 的 `.replace`，随后仍写 `if (!outcome.ok) fail(...)` / `abortCompilation`，这类分支按当前 `Operands` 实现不可能到达：
  - `.collect`：`EmissionOrder.buildUsersIndex`、`LoweredTry.lower`（首个 collect）、`PointerFlow.trackedOperandState`、`FrameSignature.UseCheck.check`、`BodyPrologue` 与 `SlotLoads` 的 collect 路径等。
  - `WritableWalker + .replace`：`BlockParams.replaceRefs`、`LoweredTry.lower`（replace）、`SlotLoads.redirectRead`、`Emitter.redirectSaveReaders`、`BodyPrologue.redirectUses`。
  - 只读 `.find`：`Operands.MissedRefScan.record` 的 `!found.ok`、`BodyPrologue.auditUses` 的 `!outcome.ok`。
  另 `Failure.Internal.Check.operand_walk` 仍有真实可达来源（`EmittedBody` 的 `.check` 路径，以及 `AirChecks` 的 `.check` 路径），不能整体删除该失败类。
- **性质**：用户明确要求清理“不可能失败的自证代码/过度防御分支”；但这些分支同时承载 `failure-origins` 的 origin 词表与 `operand-walk`/`Failure.operandWalk` 的封闭集合语义，直接删可能触发 `log-schema`/`failure-origins` 对未使用 origin 或错误措辞的检查。
- **候选处理**（待确认选一）：
  - A. 保留现状作为防御性 fail-closed 守卫，并在 review 账本注明“按契约不可达”，不改代码；
  - B. 收缩 `VisitResult` 契约：`.collect`/`.find` 不再返回 `ok`（或类型层面区分），删除这些死分支与对应 origin；同步收窄 `failure-origins`/`log-schema` 文档与门。
- **处理（用户裁定，2026-12-28）**：选择 B，按模式收缩契约：公开入口改为 `find`/`collect`/`check`/`replace`
  （含 `z_call` 实参表）与 `checkOwnPayload`/`replaceOwnPayload`（只走自身载荷）；`check` 返回可见性
  `SemaError!bool`，`find`/`replace` 返回是否命中，`collect` 返回 `SemaError!void`（OOM 只走 error
  通道）；`replace` 只接受 `WritableWalker`，只读 walker 在类型上不能请求写。删除 `.collect`/`.find`/
  可写 `.replace` 调用点的不可达 `!ok` 分支，以及 `replace-on-read-only-walker`、`rewrite-unmodeled`、
  `walk-unmodeled`、`spill-rewrite` 日志/失败路径与 `SlotLoads` 的 `on_refuse` hook；同步
  `failure-handling.md`/`maintenance.md`/`conventions.md`/架构讨论档与 `log-schema`/`walk-lockstep` 门。
- **状态**：已落地（`aa2f879c refactor(z_lowering): split operand walk results by mode`，类型修正
  `6d225dd0`），已通过本轮 build/unit/tests/reject/gates/sweep（见头部读数）。
- **备注**：不建议只删个别分支，否则 `Failure`/origin 封闭集合仍留死名字。

### 1.3 `EmittedBody.verify` 检查顺序使 `label_id_duplicate` 失败通道不可达（已修，已验证）

- **位置**：`src/z_lowering/EmittedBody.zig` `verify` / `checkFlatBranchArgs` / `buildBlocks`。
- **状态**：已修（`7635a0a3 fix(z_lowering): report duplicate label ids through the failure channel`），已通过 build/unit/tests/reject/gates/sweep（同上）。
- **现象**：`verify` 先调用 `checkFlatBranchArgs`，其中遇到重复 `z_label` id 直接 `abortCompilation`；它在 `buildBlocks` 的 `emittedBody(.label_id_duplicate, ...)` 失败通道之前就终止了进程，导致 `Failure.Internal.Check.EmittedBodyViolation.label_id_duplicate` 这个 commit-gate 判词永远不可达（`failure-handling.md` 明确把它列为六项裁决之一）。
- **修复**：把 `buildBlocks`（以及 `buildDefinitions`）挪到 `checkFlatBranchArgs` 之前，使重复 label id 通过 `failure_sink.fail(.emittedBody(.label_id_duplicate, ...))` 返回并由 `Session` 回滚报告；`checkFlatBranchArgs` 内不可能到达的重复 id `abortCompilation` 已删除；无重复时后续检查照旧。
- **验证**：build + `run-unit` + `run-tests`/`run-reject`/`gates`/`sweep` 全绿（见头部读数）；该项只改变错误通道而不改变合法体发射。

## 2. 待确认/观察项

### 2.1 `SpillAnalysis.analyze` 无挂起点时的放置分母（已裁定）

- **位置**：`src/z_lowering/SpillAnalysis.zig` `analyze` 中原来的
  `if (emission_order.suspendPoints().len == 0) return;`。
- **决定（用户裁定，2026-12-28）**：取消该无挂起点早退。`block-param-placement` 与
  `register-value-placement` 两个 spill 放置分母在所有体上按定义完整统计（无挂起点体全部为
  `direct`、`frame=0`，但仍打印事件）；`SpillAnalysis` 仍只在 `needs_slot` 为真时写 spill 记录。
  `SuspensionGraph` 的 no-crossing 快路径暂不引入；`failure-handling.md`、`maintenance.md`、
  `glossary.md`、`z-spec.md` 与 placement 家族档保持“分母覆盖全部有运行期位定义”的口径。

### 2.2 frame 槽 call-result 指针在 prologue 与 call-site 各派生一次（观察，已记录到 open-issues）

- **处理**：已在 `docs/open-issues.md` 记录为独立候选条目（`frame call-result 帧槽指针在 prologue 与 call-site 各派生一次`），等待确认复用或补注释关闭。
- **位置**：`BodyPrologue.serveCallResultReads` 为 frame call-result 发射一次 `struct_field_ptr` 供 reader load 使用；`Emitter.callResultLocation` 又在 call-site 重新发射一次同型 `struct_field_ptr` 作为 callee 的 result 指针参数。
- **性质**：两个指针地址相同且都由 `frame_ptr_inst` 派生；prologue 的那个在 entry dispatch 前已定义，理论上可复用（不过复用会让一个指针值跨挂起存活，当前 no-slot 放置依赖 prologue 每次 drive 重新执行，代码未把该派生结果存入 `FlatBody`）。可能是为了不增加跨挂起寄存器值而刻意重算；是否收口需与 `SlotLoads`/`FlatBody` 生命周期一起确认。
- **建议**：若确认可复用，在 `FlatBody` 记录 frame slot pointer 后由 `callResultLocation` 复用；否则保留并在注释说明这是有意避免跨挂起值。

### 2.3 `BodyTree.scanBodies` 末尾 yield_sites 自审为 O(yields²)（已修）

- **位置**：`BodyTree.scanBodies` 逐 `z_yield` 线性搜索 `yield_sites`。
- **性质**：可用 `body_of.get(yield_inst)` + 访问计数（或临时位图）降为线性；只在大体量/多 yield 时才有成本，非正确性问题。
- **处理**：已修（`cd08f76a perf(z_lowering): audit flat yields in linear time`）：新增 `auditFlatYields`，以 `DynamicBitSetUnmanaged` 标记 `yield_sites` 后单遍扫描 tag 表，保留 `complete` 守卫与一次 `.yield_table` downgrade；补 inline 单测覆盖完整表与缺失 yield 两项。已通过本轮 build/unit/tests/reject/gates/sweep（见头部读数）。

## 3. 已核对无问题（摘要）

- 组 1（`FailureChannel`/`Diagnostics`/`TagSets`/`TypeFacts`/`ZFnAbi`）：失败分档与封闭 switch、tag 集合 comptime 审计、类型派生 helper 未见正确性问题。
- 组 2（`AirView`/`InstSchema`/`InstView`/`AirWriter`/`InstWriter`/`Operands`/`InstTable`/`UsersIndex`）：schema 锁步表、窗口边界检查、switch 解码/重写、操作数走查的模型一致；§1.2 的不可达 `ok` 分支族已按 Option B 收口。
- 组 3（`BodyTree`/`LabelTables`/`BlockParams`/`EmissionOrder`/`SuspensionGraph`）：图构造/边覆盖、标签编号、块参数物化、用户索引与静态图边检查逻辑核对，暂未发现确定性缺陷；`BodyTree.scanBodies` 的 yield_sites 自审已在 §2.3 改为线性审计。
- 组 4（`PointerFlow`/`SpillRecord`/`SpillAnalysis`/`SlotLoads`/`SpliceTables`/`OriginMarks`）：除 §1.1/§2.1 外，指针状态格 join/fail-closed 规则、spill 记录与布局接口核对无确定性问题。
- 组 5（`ValueRequests`/`CallSite`/`CallSites`/`ParamFact`/`SpawnAllocs`/`FrameLayout`/`Storage`）：值族判决/slot 表、call-site 解码与委托策略、参数事实、帧布局组序与对齐断言核对无确定性问题。
- 组 6（`TaskAbi`/`TaskDrive`/`TaskSpawn`/`FrameSignature`）：ABI 字段按名解析、drive/spawn 展开、发布前拒绝与重建签名证明核对无确定性问题。

> 组 7/8 已在代码层完成 review（`BodyPrologue`/`Emitter`/`EmittedBody`/`AirChecks`/`PlacementAudit`/`InstLoc`/`LoweredTry`/`Plan`/`Session`/`Pass`），除 §1.3 外未发现新的确定性问题；`BodyPrologue`/`Emitter` 的重复 IR 派生记录在 §2.2。
