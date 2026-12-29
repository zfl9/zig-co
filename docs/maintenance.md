# z-dialect fork 维护事项

> 本档只记跨轮维护需要的**变更面**：改某类东西时必须同时同步哪些 owner、gate 与测试。机制正文在
> 各源码文件注释；源码注释必须自足，不得把规则指向本档（`check-source-doc-refs.py` 守）。
>
> 每条按“触发条件 → 必须同步的对象 → 验证方式”组织。不记录过程、测量值、旧基线、已关闭判词与待办；
> 代码中显而易见的实现细节不在此重复。

## 1. lowering pass 扩展契约

### 1.0 模块边界与新增文件

模块分层与依赖方向见 `docs/discussions/2026-11-23-z-lowering-architecture.md` §1。维护侧需要守住：

- 外部只经 `src/z_lowering.zig` 这个 facade 导入；新增 `src/z_lowering/` 内部文件时在 facade 的 `test` 块
  登记 `@import`，否则 inline test 不进 `test-unit`。gate：`import-boundaries`、`test-registration`。
- `AirView`／`InstView`／`AirWriter`／`InstWriter` 四模块的依赖方向由 `air-data` gate 的
  `module_dependencies` 对账，不得引入反向 import 或模块环；`FailureChannel` 不得反向依赖 pass 模块。

### 1.1 通用不变式

新增 AIR tag、挂起点或容器时，必须同时被三处看见：`EmissionOrder` 记录发射序节点、`SuspensionGraph`
派生图边、`PointerFlow`／`TagSets` 给出操作数或 tag 分类。漏节点或漏边会把真实跨挂起读成同 segment
或逃逸；三处的查表 miss 都是内部不变量（`abortCompilation`／`alwaysAssert`），没有默认 fallback。

`EmissionOrder`、图与 emitter 的一致性由 `body-containers`、`walk`、`air-data`、
`suspension-graph-arms` gate 守；运行时 `EmittedBody.assertGraphEdges` 用 origin mark 对拍 emitter
实际转移，`release-lowering` 覆盖 `-fstrip` 与 safety-off 下的形状。新增能力先让对应 gate 红，再补同步面。

### 1.2 按变更面

#### 1.2.1 新增 caller suspend point

- 同步：`TagSets.suspend_point`（唯一集合，plan／`EmissionOrder`／图共用）、`LabelTables.build`
  的 continuation label 与序号、`EmissionOrder.recordBody`、`SuspensionGraph` 的 `resume_of`／`suspend_bit`／
  drive-root 判据，以及 emitter 的切分与 dispatch 表项。
- 新增挂起点要明确是硬 drive 边界（如 `@yield`）还是软边界（如 `zcall`）；`SuspensionGraph.build`
  的 `is_yield` 与 `driveRootsAtOrBefore` 依赖这个区分。
- 验证：`suspension-graph-arms` gate 从 `TagSets.suspend_point` 读集合；`SuspendCrossingFixture` 单测
  覆盖不可达读、witness、continuation 定义与回边剪枝；补一条跨挂起正例与一条负例。

#### 1.2.2 新增 container 或 control-flow tag

- 同步：`TagSets.body_container`／`body_host`、`InstView.childBodies`、`Emitter` 的 child／switch
  发射臂、`InstLoc` 的 body 定位链、`EmissionOrder` 的成员记录与 body 归属、`SuspensionGraph` 的
  后继边；gate `body-containers`、`suspension-graph-arms`、`tag-placement`、`terminator-arms`。
- 发射转移的 origin mark 必须归到对应 AIR 节点；新增边形状时让 `EmittedBody.assertGraphEdges`
  可见（容器节点、容器入口分支、try 替身与 `z_label` framing 的归属不能混）。`release-lowering`
  gate 覆盖 safety-off／`-fstrip` 下分支折叠后的形状。
- 值携带标签 `z_label(T)`／`z_br(label, arg)` 的边校验在 `EmittedBody.checkFlatBranchArgs`；LLVM
  后端的 phi 预扫与回填在 `codegen/llvm.zig` 的 `z_label`／`z_br` 路径。新增此类边形状时补前向、
  回边、零宽与 by-ref 用例。
- cleanup body 属于 `z_call` 的 body host，不在 `body_container` 集合中；通用扫描器走
  `InstView.childBodies`／`TagSets.body_host`，不为 `z_call` 另加独立臂。
- 验证：容器形状至少一条值断言加一条检查放置／计数的回归用例；纯控制流 tag 补一条能区分“边接上”与“边漏掉”的
  `local-*` 或 `live-across-suspend` 用例。

#### 1.2.3 新增 z 原语、隐藏操作数或载荷布局

- 操作数走查：隐藏操作数要么进入 `UsersIndex`，要么由专用扫描覆盖并在函数注释说明为什么索引看不见
  它；放置消费者用 `EmissionOrder.readersOf`／`branches_of`／`SpawnFirstCalls`，不另开定义扫描。
- 读取点晚于定义点：跨挂起值走普通 spill／slot load（`SlotLoads`）；不要在 `rewriteStorage` 后
  重新解码旧 AIR，也不要引入 reader 侧重放。
- 载荷布局：同步 `Air.zig`、`InstSchema.rows`、`InstView` 与 walker，并过 `air-data`、`walk`、
  `zir-lockstep` gate；完整新增原语还同步 `AstGen`／`Zir`／`Sema`／`Air`／`Air/print`／
  `Air/types_resolved` 与 `zir-lockstep` gate。`LIVENESS_SILENT` 只接收 writer 证明为空的槽。
- `TaskSpawn.isExpansionInst` 是 `FrameSignature` 的展开后证明白名单：新增展开会 append 的 tag 时
  同步它并用 frame-signature 用例验证。
- 验证：补“地址进入新操作数必须进帧”的负例与“同一操作数不跨挂起可留栈”的正例。

#### 1.2.4 新增或修改 access／observe／carrier_field／derive tag

- 同步：`PointerFlow.useRole` 是分类权威，`Flow.classify` 只补依赖状态的 `null` 判决；两表与
  `allowlist-role-coverage.txt` 由 `role-coverage` gate 双向对账，allowlist 只缩不增。
- 保持角色边界：指针形式与值形式分开；`observe`（读地址值）、`carrier_field`（读聚合内其他字段）
  与 `silent`（无读取点）不能合并；call 族在表里为 `.escape`，`@spawn` 首驱由
  `EmissionOrder.SpawnFirstCalls` 在站点判为 `.borrow`。
- `PointerFlow.State` 的合并走 `joinState`；cell 与非 cell 冲突记 `address_escape` 并打
  `alloc-state-join` 事件。载荷字段超出 `Operands` 已知窗口时先同步 `InstSchema.rows` 与 `air-data` gate。
- 验证：`alloc-placement-reach` 的精确计数随改动更新；补同段留栈／跨挂起进帧两侧的用例，并覆盖
  `observe` 与 `carrier_field` 的跨段形态（如 `alloc-observe-cross-suspend`）。

#### 1.2.5 修改 carrier／cell

- 维持安全方向：读不懂时按 carrier 已发布处理，宁可进帧；扩成字段位图时未知、动态与超宽字段饱和
  到整值逃逸。
- cell 只跟直接 `alloc` 的一层内容；`memcpy`／`memmove`、二级 cell 与把 cell 地址再次发布保持
  `escape`。
- 验证：新增 cell 形状同时补“同 segment 留栈”和“跨 segment 进帧”两侧（现有正控
  `alloc-derived-address-cross-segment`）。

#### 1.2.6 修改 integer roundtrip

- 只支持直接 `bitcast` 形状；Debug 与 ReleaseFast 的 `@ptrFromInt` 对齐检查可能不同，不要断言跨模式
  放置结果一致。
- 验证用 `alloc-placement-reach` 的计数确认行为，不用跨模式逐字节比较。

#### 1.2.7 修改 reason 或日志

- `PointerFlow.PromotionReason`、`log-schema` 的 `PROMOTION_REASONS`、`alloc-promotion` 事件格式、
  相关读日志工具与 `failure-handling.md` 的诊断清单同批改。
- 新日志 helper 若自拼 `fmt`，同步 `check-log-schema.py` 的 `FMT_HELPERS`／`FMT_FIRST_HELPERS`；
  事件或字段改名先改 gate 与解析器，再改生产代码。`log-schema` 反向检查词表仍有生产者且文档清单相等。
- 验证：先跑 `log-schema` 与 `live-across-suspend-reach`，再跑受影响矩阵。

#### 1.2.8 改形参 load 插入

- 同步面：`ParamFact`（frame／stack 分类与 `Zcu.zfn_param_facts`）、`BodyPrologue.rewriteStorage`
  与 `rewriteStackParamReaders`、`SlotLoads` 形参来源（`SlotReadSpec`）、`Storage` entry-zone 共享
  存储、`CallSite`／`TaskSpawn` 的 caller 侧 tuple 写入、`Emitter.emitChildCall` 的 setup／resume
  分支实参、`FrameSignature` 的展开后证明。
- 所有来源走同一 `SlotLoads` 分组引擎；新增来源提供 `SlotReadSpec` 与 reader 集，不按来源分支。
  cleanup reader 是普通 reader：cancel arm 由 `SuspensionGraph` 的边表示，站点前锚点不能服务它。
- stack 参数不占帧槽：`ParamFact` 归为 stack 后由 `SlotLoads.groupReaders` 在首驱锚点读 tuple 字段，
  不做 entry 回退；`@spawn` 的每站点栈 `.alloc` 归 `SpawnAllocs`，`FrameSignature` 只放行已登记项。
- 同步 gate 与测试：`param-load`（`anchor_kind` 闭集）、`param-crossing`、`param-stack`；形参 cleanup
  形状由 `zfn-param-cleanup-*` 与 `check-param-load.py` 覆盖；日志事件 `param-load` 改字段时同步
  `log-schema` 与 `failure-handling.md`。

#### 1.2.9 改帧槽 load 插入

- 同步面：`BodyPrologue` 的 `emitSpills`／`serveCallResultReads`／`serveGroupedResumeValueReads`／
  `serveDirectResumeValueReads`／`forwardAllocLoads`，`SlotLoads` 的分组与 preheader 规则，
  `SuspensionGraph` 的 `anchorReachesInSegment`／`driveRootsAtOrBefore`，`EmissionOrder.readersOf`／
  `InstView.isEmittedRead`，以及 `FlatBody` 的 save／forward 记录。
- 判据方向与唯一入口：`anchorReachesInSegment` 是单向的，锚点跨挂起或不可达按 crossing 付 load；
  reader 过滤只改 `EmissionOrder.readersOf`／`InstView.isEmittedRead`；cleanup 与普通 reader 同组，
  没有独立证明或域。
- resume value：`resume_value_frame_slots` 与 register value 共用引擎；`ret_location == .direct`
  走 `SlotLoads.installContinuationSnapshot` 的 continuation 快照，不建帧槽；无 emitted reader 的 yield 不建
  slot 指针、不发 load 事件。
- call result：`.stack`／`.frame` 走 `groupReaders`，委托站点不进分组；loop-switch head 是块参数，
  不占操作数槽。block param：label 是单写点，经 `SpillAnalysis`／`SpillRecord.block_param_defs` 与
  `BodyPrologue.emitSpills` 落槽，事件 `block-param-placement`／`block-param-load`。
- alloc：`forwardAllocLoads` 只做同段单 store 转发或环 preheader 提升，证据不足退回 per-load；
  `alloc_forwarded_loads` 记录被丢的 load，`check-alloc-load.py` 检查正反例与 preheader 位置。
- 日志契约：`register-value-load`／`resume-value-load`／`call-result-load`／`block-param-load`／
  `alloc-load` 与 `anchor_kind` 闭集同 `check-log-schema.py`、`failure-handling.md` 同步；改发射
  条件时同步 gate 与文档清单。
- 验证：对应 gate `register-value-load`、`resume-value-load`、`call-result-load`、`block-param-load`、
  `alloc-load` 与 `alloc-placement-reach`／`live-across-suspend-reach`；各来源保留正反成对用例，改
  锚点或合并规则时补相应落点形状（同段、分支、环 preheader、continuation 快照、无 reader）。

## 2. zfn 调试记录变更面

触发：改 zfn 参数／局部调试信息、`dbg_param_ptr`、`airDbgVarPtr`／`airDbgVarVal`、
`lowerDebugType` 的 zfn 分支，或调试 gate `check-zfn-debug-info.py`。

### 2.1 硬约束

- **只加元数据**：不新增帧 slot、栈 alloca、load、store 或运行期指令；`-fstrip` 与 `ReleaseSmall`
  构建必须与基线 AIR／LLVM IR／机器码逐字节一致。用改前／改后编译器比较 pre-opt IR、`.text` 与
  `.eh_frame`；比较 strip 与非 strip 的 `.text` 时同时加 `-fno-error-tracing`，否则差异来自上游
  `root_error_tracing`。
- **单一开关**：是否生成记录只看 `mod.strip`；Debug／ReleaseSafe／ReleaseFast 是正例，`ReleaseSmall`
  与 `-fstrip` 是负例。
- **home 规则**：`var` 用已有栈 alloca 或帧槽；`const` 按“常量 → load 的存储 → spill slot →
  同段已发射 def”选，无 home 丢弃并计数。记录不参与放置（`TagSets.isDebugRecord`）；帧槽上的
  `var`／有存储的 `const` 在 prologue 复用同一条 AIR 记录，原位置进 `debug_dropped`。
- **zfn 值记录不走 Debug alloca**：`airDbgVarVal` 对 `is_zfn` 一律 `dbg.value`。

### 2.2 DWARF 形状

- `frame` 参数：lowering 追加 `dbg_param_ptr`，后端用 `debugParameter`＋
  `dbg.value(slot pointer, DW_OP_deref)`；`arg_no` 按 ZIR 运行期参数序（跳过 comptime 与无运行期位
  参数）计算，不按记录发射顺序。
- `stack` 参数：没有持久帧槽，不在序言生成指向 tuple 字段的 `dbg_param_ptr`（resume 时 `params`
  为 null）；在每个非 absorbed 组的字段 load 锚点登记首驱值记录（`dbg_var_val`，local `arg` 为 0），
  保证每条首驱读取路径有位置记录；resume continuation 不可用。
- `lowerDebugType` 的 zfn 分支只把源码用户参数放进 `DISubroutineType`；hidden 四参不作为源码参数。
  hidden `z_task`／`z_frame`／`z_result` 是具名 local（`arg` 为 0），`params` 不生成记录；`z_task`
  的 debug 类型按 hidden 参数位置修正为真实 `*Task`，不按名字判断。
- hidden 名字冲突：按实际发射的 source debug 记录检查实际发射的 hidden 子集（`z_task`／`z_frame`
  必有，`z_result` 仅在返回位时），冲突时给整个 hidden 子集加 `_` 后缀直到全部空闲；用户记录被
  drop、内联参数与 cleanup 克隆不参与。用户自己的 `z_task` 等保留原名。
- `z_task` 未被源码使用时 LLVM 可能不给未使用实参保留 location，不为它新增 slot 或真实 use；内联
  参数、cleanup 克隆记录丢弃；词法作用域扁平化，不承诺 block 级生命周期。

### 2.3 同步面

| 位置 | 同步内容 |
|---|---|
| `src/Air.zig`、`InstSchema.zig`、`TagSets.zig` | 新 tag 及类型／载荷表；debug record 集合与镜像表 |
| `src/z_lowering/BodyPrologue.zig`、`FlatBody.zig` | `emitDebugInfo` 的 home／提升／drop 计数；`param_frame_field_ptr`／`param_stack_load_sites` 与 `debug_dropped`／`alloc_forwarded_loads`／`resume_value_save_readers` 的归口 |
| `Session.zig`、`Emitter.zig` | `mod.strip` 下不调用 `emitDebugInfo`；debug 记录保留／丢弃臂 |
| `PointerFlow.zig`、`ValueRequests.zig`、`Storage.zig` | debug 记录在角色表保持 `silent`；`Storage.allocEmission == .prologue` 决定 hoisted alloc 的 home |
| `src/codegen/llvm.zig` | `airDbgParamPtr`、`airDbgVarVal` 的 `is_zfn` 分支、`lowerDebugType` 的 zfn 参数表与 task 类型 |
| `src/Air/*`、`src/arch/*`、`src/codegen/{c,spirv}`、`aarch64/Select.zig` | 新 tag 的穷举 switch |
| gate 与测试 | `tag-placement` 的 debug 臂镜像；`zfn-debug-info` 三正例；`zfn-debug-info-strip` 两负例；`probe-zfn-debug.sh`；`tests/zfn-debug-vars.zig`、`tests/zfn-debug-shadow.zig` |

### 2.4 验证

`./work/build.sh`；`./work/run-tests.sh`（全量）、`./work/run-reject.sh`、`./work/run-unit.sh`；
`gates.sh --only zfn-debug-info,zfn-debug-info-strip`；`./work/probe-zfn-debug.sh`（需要 gdb）。
放置 gate（`param-load`、`register-value-load`、`call-result-load`、`resume-value-load`、
`block-param-load`、`alloc-load`）的测量值保持不变；`work-tree` 干净。
