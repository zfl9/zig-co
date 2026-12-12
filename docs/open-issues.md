# z-dialect 待办（open issues）

> 本文件只放两样：**当前 open 的事项**与**当前水线**。
> 已关闭实现的判词写在承载该规则的文档、源码注释与测试里；“不做”的裁定与重开判据在 `closed-issues.md`；
> 语义、窄拒绝与良构条件以 `z-spec.md` 为准；命令、报数口径、取证纪律与测量方法在 `conventions.md`
> （§2 命令，§4 取证）；失败与诊断在 `failure-handling.md`。过程与旧读数用 `git log` 查。

## 1. 当前 open 条目

### cleanup body 的 AstGen 关联与普通 child body 化（最高优先级）

**优先级：AstGen 关联统一为最高；取消臂 / cleanup body 的普通 child body 化在它完成后立即处理。**
用户裁定（2026-12-12）。当前仍保留 `z_defer_cleanup` + Sema anchor，以及 lowering 的 cleanup
entry domain，未改 `src/`。

**当前形态。**
- 显式 `zcall`：AstGen 在站点后发射独立的 `z_defer_cleanup`，Sema 用 `last_zcall` /
  `last_zcall_func` 锚点关联；`attachZCallCleanup` 再分析 clone 并把范围写进
  `Air.ZCall.cleanup_off/len`。anchor 不存在或属于别的函数时走 `owner == .none` 的分析后丢弃。
- `zfor`：AstGen 已把 loop header 的 live plain defers 范围放进 `ForCond.cleanup_index/len`，
  `zirForCond` 在生成条件站点后直接带 owner 调 `attachZCallCleanup`；没有独立的
  `z_defer_cleanup`。但 Sema 仍保留一次“生成站点后再关联”的步骤。
- AIR/lowering：`Air.ZCall` 已带 `cleanup_off/len`；`BodyTree` / `EmissionOrder` / `InstLoc` /
  `SlotLoads` / `Emitter` 都把 cleanup 当独立 entry domain 收录，不是“未收录”。这个独立
  domain 是实现形状，不是语义必然：`try` 的错误臂同样从站点的条件边进入，却已经作为普通
  child body 参与分析。cleanup 也应走同一条路。

**现在做：统一 AstGen 关联（最高）。**
- 目标：显式 `zcall` 像 `zfor` 一样，由 AstGen 把当前 live plain defer 的范围直接放进**站点自己的
  ZIR payload**；Sema 从站点 payload 读取并分析，不再有 `z_defer_cleanup`、`last_zcall` 锚点或
  positional 关联。`zfor` 保留 `ForCond` 的已有范围，并与显式路径共用同一条“站点 payload → AIR
  cleanup range”的读取契约。
- direct/field 两条 ZIR 路径（`Zir.Inst.Call` / `FieldCall`）都要覆盖；空 live set 不写 range、
  不产生 AIR cleanup；字段调用不能靠 `last_zcall`。
- 布局候选：给 zcall 专用 payload 增加 `cleanup_index/len`（或等价的 trailing extra），不要把
  cleanup 字段塞进普通 `call`；`print_zir`、`Zir.Data` / `FieldEnum`、`check-zir-data-lockstep`
  与增量 hash 同步。保持 `Air.ZCall.cleanup_off/len`、BodyTree/EmissionOrder/SlotLoads/Emitter 不变。
- 验收：显式 zcall 与 zfor 的 cancel cleanup、live plain defer、无 live defer、方法/限定名调用、
  嵌套/链式 zcall、`tests/zfn-tail-inline.zig` 的 `live_defer` 拒绝形状全部绿；`run-tests` /
  `run-reject` / `run-unit` / `gates` 全量；`z_defer_cleanup` 无残留引用，显式路径的
  `last_zcall` 字段可删（若没有其他读者）；AIR/lowering 无 diff，或只限读取路径。
- 风险：ZIR payload 布局与打印/锁步；direct/field 双路径；`zfor` 的 `ForCond` 不要误改。这是
  “无行为变化”的内部重构，必须用现有钉子证明。

**随后做：把 cancel arm / cleanup body 纳入普通 child body。**

**模型。**
- `try` 的错误臂和 zcall 的 cancel arm 都是站点处的条件 child body。`Air.Try` 本身不是
  terminator，而是带 implied edge 的值指令；`z_call` 同理：它拥有 cleanup child body，cancel
  edge 指向 cleanup entry，cleanup 以 done exit 结束，没有普通 join。
- 对分析层来说，cleanup body 与 `try` 的错误臂完全同型：`BodyTree` 正常登记为 child，
  `EmissionOrder` 正常排序，`SlotLoads` 按普通 body/dominance/cycle 规则处理；两者都以
  terminal 路径结束（try 错误臂 return error，cleanup 走 done exit），不回到调用点的
  continuation。
- 两者只在语义来源上不同：进入条件（`is_err` vs done path 上的 `task.canceling`）、clone
  集合（defers + errdefers vs plain defers）、生产者（Sema/`Air.Try` vs Emitter 的 cancel
  guard）、cold 提示（try 默认不是 cold，只有 `try_cold`；zcall cleanup arm 是 `.cold`）。
  这些差异不进入 body/load 分析模型，因此 cleanup load 的数量变化是预期内的，不需要
  cleanup-specific 处理。
- 不需要为了分析而在 AIR 里物理合成 `z_cond_br`，也不需要把整个 zcall expansion 前移。
  `Emitter.emitCancelGuard` 继续合成真实的 `.cold` 分支和 body splice；分析层只需要一条
  `z_call -> cleanup entry` 的普通条件边，以及一个普通 child body slot。这样改动比移动
  frame/task/call expansion 小，且保留 emitter 对 ABI 细节的独占。
- 显式 `zcall` 和 `zfor` 条件站点产生的 cleanup body 共用这一模型；`zfor` 只是站点来源
  不同（loop header 的条件 `z_call`），body/edge/load 规则与显式 zcall 相同。
- `closed-issues.md` 的 2026-12-05 判词只否决“把 cleanup 前移到 Sema、由 Sema 生成普通
  `if`／exit”的旧形状，不是否决本方案。本方案保留 Emitter 的 cancel guard／done exit 和
  `PlanTables.cancel_guard_elided`，只普通化 lowering 的 body 模型；旧条目的 no-store exit／
  两套 guard 反对不适用于这里。
- 区分 `body_host` 和 `body_container`：`z_call` 拥有 child body，但没有普通 join label
  （cleanup 退出 done），不能直接并入 `TagSets.body_container`，否则 `FlatPlan` 的 join /
  source-control 语义会错。新增 `body_host = body_container ∪ {z_call}`；join 和
  source-control 继续读 `body_container`，body walk / locator / emitter 读 `body_host`。
  `z_call` 继续留在 `suspend_point` 和 `non_register`；它与 `body_container` 的“不重叠”
  约束不再适用于 `body_host`，但 `body_container` 自身的审计保留。

**可以删除的特殊处理。**
- `BodyTree` / `InstView`：把 cleanup 变成 `childBodies` 的一个普通 body slot。`BodyTree`
  在正常 walk 中 `addBody(site, .cleanup_body, ...)`，删除 `cleanup_sites`、`scanBodies` 的
  post-walk 表、`zCallCleanup` 软解码和 `cleanupBodyOf` 的独立站点路径；`InstSchema` 的
  `ty_pl_z_call` 已经承载 cleanup range，更新注释即可，不必新增 payload form。malformed
  window 仍走现有的 `air_table_cleanup` 审计，`BodyKind.cleanup_body` 保留为 body role。
- `InstLoc`：把 `singleBodyWindow` 扩为包含 `z_call`（body kind `cleanup_body`），
  `valueContainerBody`/`writeValueContainerBody` 统一读/写 cleanup body；删除两个 locator
  中的 `z_call` 分支、`bodyContaining`/`writeBodyAt` 的 cleanup 臂、`writeCleanupBody` 和
  module-level 的 `(body_container - try) ∪ {z_call}` 特例。`InstWriter.setZCallCleanup` 仍是
  该 body 的 payload writer，不是第二个 locator。
- `EmissionOrder`：`recordBody` 在 `z_call` 的 suspend 记录之后正常递归 cleanup child；删除
  `build` 的 cleanup 补扫、`cleanupOwner`、`cleanupSite`、`sameCleanupDomain`、
  `anchorDominatesReader` 的 cleanup domain 检查、`cycleContainer` 的 cleanup abort，以及
  `parentBody`/`firstMember`/`ownerOf` 里针对 cleanup 的特殊说明。cleanup 的 body id 不再
  固定排在所有入口可达 body 之后；依赖 id 顺序的测试/日志要同步。
- `SuspensionGraph` / `EmittedBody`：`build` 给 `z_call` 增加一条到 cleanup entry 的
  cancel edge；`resume_of` 仍只指 continuation，cleanup 的 fall-through 仍是 `no_node`
  （取消退出，不回到调用点）。删除“cleanup 不可达”的 crossing 特例、`EmittedBody.cancelArmEnters`
  以及对应的边界检查例外；graph 的 `expect`/`checkDerived` 现在能直接见证 guard 到 cleanup
  的转移。
- `SlotLoads`：删除 `CleanupProof`、`SlotAvailability.at_cleanup`、`CleanupReaders`、
  `partitionReaders`、`cleanupGroupFor`、`appendCleanupGroup`、`cleanupEntryAdmissible`、
  `cleanupBodyRepeats`、`LoadAnchor.cleanup_entry` / `LoadAnchorKind.cleanup_entry`、
  `SlotReadSummary.cleanups`、`CleanupLoadSummary`，以及 `cleanupOwner`/`cleanupSite` 的
  查询。`cleanup_entry` 锚点/kind 直接消失；cleanup body 的第一个成员若要放 load，就是一个
  普通 instruction anchor（或普通 `body_first` 分组），不存在新的 body-entry anchor/kind。
  读者按普通 body/edge 分组；`at_entry` 仍是参数源的普通 entry load，call-result /
  value-container / alloc 走普通 `writeReaches`、`anchorDominatesReader` 和
  `anchorReachesInSegment`。cleanup 的“至多一次 / 无挂起”是结构事实，不再需要专门的
  `CleanupProof`。
- `BodyPrologue`：删除参数源的 `.at_cleanup = .unconditional`、call-result 的
  `write_dominates_site` 选择和 cleanup 注释；`allocForwardShape` / `allocPreheaderShape`
  对 cleanup body 的提前拒绝直接删除，cleanup 就是普通 child body，由普通
  `anchorDominatesReader` / `anchorReachesInSegment` / `hasCycleWithinDrive` /
  `cycleContainer` 回答；证明不足时退回 per-load 保守形态，若仍需要额外规则，应写成通用的
  “terminal child body”规则，不能恢复 cleanup-specific 判断。
  `dropCleanupRecord` 是克隆 defer 的 debug 记录策略。AstGen 的 live set 机制两者相同，
  差异在 Sema 的分析位置：普通 `.defer` 在正常退出点直接 `analyzeBodyInner(block, defer_body)`，
  成员进入当前 AIR block，携带源 lexical scope / 正常控制流；cleanup 在
  `attachZCallCleanup` 里 `makeSubBlock()` 后把成员放进 `air_extra`，成为挂在 zcall 上的
  cancel-only side body，只有 cancel arm 进入，没有源 lexical scope。普通路径记录是权威的；
  cleanup 是对同一段 defer ZIR body 的第二次分析，同一 defer 还可在多个 zcall 站点重复
  clone，`dbg_var_*` 因此在 cleanup 副本里重复，故正常路径保留、cleanup clone 以
  `cleanup-clone` 丢弃。errdefer 不进入 cleanup clone（`normal_only`）。它只影响 debug 记录，
  不影响 load/order/guard；保留时用 body ancestor 判断（cleanup body 及其嵌套 body），不再
  依赖 `cleanupOwner`。是否给 cleanup 建立独立 lexical scope/重名处理是另一个 debug 议题。
- `AirChecks`：删除 `walkBodies` 的 `z_call` cleanup 特判，改用包含 cleanup slot 的通用
  `childBodies`；`assertLowered` 的注释同步。
- `TagSets` 与门：新增 `body_host`，`check-body-container-lockstep` 用它核对
  `childBodies`/`emitBody`/`recordBody`，`check-suspension-graph-arms` 继续把 `z_call` 当
  suspend point（cancel edge 不是 resume），`check-tag-placement` 仍把 `z_call` 当
  non-register；load 门（`check-param-load`、`check-value-container-load`、
  `check-register-value-load`）如果不再出现 `cleanup_entry`，按普通 `body_first`/
  `def_reader` 更新。cleanup 已是普通 child body，load 数量变化是预期内的，不引入
  cleanup-specific 补丁，也不为 cleanup 单独增加 body-entry load。

**保留的语义点（不是可删除的 domain）。**
- `BodyKind.cleanup_body`、`childBodyId`、`BodyTree.bodyRefById`：body role 和发射接线仍需。
- `Emitter.emitCancelGuard`、`.cold` 分支、`cleanup_bodies_spliced`：真实 cancel arm 的
  合成与接线审计。
- `PlanTables.cancel_guard_elided`、`collectCallTails` 的 cleanup child 检查：guard 是否可省
  的语义判决。cleanup child 存在时 guard 必须保留；只有无 cleanup 且 continuation 是纯
  return 的站点才省略。普通 child 化不改变这个判决；有 cleanup 的保留 guard 走 `.cold`，
  无 cleanup 的保留 guard 走 `.unlikely`，两者都不得退化。
- `PlanSession`/`FlatPlan` 的“cleanup 没有普通 join”：cleanup 走 done exit，不能伪装成
  普通 fall-through body。
- `BodyPipeline` 的 cleanup splice 计数：wiring contract；可改名/泛化，但不要在没有等价
  审计时删除。
- `InstWriter.setZCallCleanup` / `AirWriter.setZCallCleanup`：payload 写入原语。
- 结果位置可观察性：取消不切 frame、不写 undef；cleanup 读到 last write。不是 leaf/comp
  二分：leaf 的 `ret`、forwarding comp 的内层 delivery 都可能写 result location；
  computing comp 自己的终态 store 被跳过。`tests/cancel-cleanup-reads-result-location.zig`
  继续钉 forwarded=6、computed=调用前值；cleanup 里的 load 不能被提到 zcall 之前，按普通
  call effect（可能写 result location 及别名）处理。

**落地后仍保留的 cancel / cleanup 代码。**
- 表示/解码：`BodyKind.cleanup_body`、`bodyRefById`、`childBodies` 的 z_call body slot、
  single-body host 的 locator/writer、`InstWriter`/`AirWriter.setZCallCleanup`、
  `Audit.air_table_cleanup`。必要：它们说明 zcall payload 带一个 body，并把 body 读/写回来；
  不是 load/order domain。
- 控制流：`SuspensionGraph` 的 `z_call -> cleanup entry` cancel edge；cleanup 的 terminal
  fall-through / 无普通 join（`PlanSession`、`FlatPlan`）；`Emitter.emitCancelGuard` 的
  cancel flag load、`.cold` 分支和 cleanup splice。必要：这些就是 cancel arm 的真实语义。
- 优化/语义：`PlanTables.cancel_guard_elided` / `collectCallTails` 的 guard 省略判决
  （有 cleanup child 必保留，无 cleanup 且纯 return 才省略）、tail cut、cleanup splice、
  result location 可观察性。它们与本次 child-body 化正交，**不得退化**；测试/门应继续钉住。
- Wiring：`cleanup_bodies_spliced` 与 `BodyPipeline.verify` 的 tabled/spliced 计数。必要：
  防止 cleanup 未发射；可改名/泛化，但不能在没有等价审计时删除。
- Debug：`BodyPrologue.dropCleanupRecord` 的 `cleanup-clone` 丢弃。它是克隆 defer 的 debug
  记录策略，不是 load/order/guard 语义；机制本身不变，只把 `cleanupOwner` 判定换成 body
  ancestor 判断（cleanup body 及其嵌套 body），是否泛化到其他 cloned body 另行决定。
  `try` 错误臂是 source-level error path，不是 cleanup clone；它的 debug 记录不按
  `cleanup-clone` 丢弃。不要把这条 debug 策略泛化成所有 cloned body。
- 不应再保留：`cleanup_sites`、`cleanupOwner`、`sameCleanupDomain`、`cleanupSite`、
  `CleanupProof`、`cleanup_entry`、`cancelArmEnters`、zcall cleanup 的独立 discovery/locator
  分支，以及 `allocForwardShape`/`allocPreheaderShape` 对 cleanup body 的提前拒绝。后两者若
  确实需要保守处理，应写成通用的 terminal child body 规则。

**实施顺序。**
1. 引入 `body_host`，让 `InstView.childBodies` 返回 z_call cleanup slot；`BodyTree` 在正常
   walk 中登记 child；`InstLoc` 改走 `singleBodyWindow`。先保持 AIR/发射行为不变，更新
   body-host/locator 门。
2. `EmissionOrder` 正常递归 z_call child，删除 cleanup 补扫与 domain；同步 body id 顺序相关
   的测试/日志。
3. `SuspensionGraph` 加 cancel edge，cleanup fall-through 保持 terminal；删除
   `EmittedBody.cancelArmEnters`。
4. `SlotLoads`/`BodyPrologue` 去掉 cleanup proof/anchor，改普通分组；cleanup load 就是
   普通 child body 的 load，数量变化是预期内的，按普通 anchor 更新 load 门，不恢复
   cleanup-specific 的 proof/domain，也不为 cleanup 单独增加 body-entry load。
5. `AirChecks`/`TagSets`/load 门/文档同步；跑全量。

**验收。**
- `tests/cancel-cleanup-*`、`tests/cancel-*`、`tests/defer-zcall-result.zig`、显式 zcall 与
  zfor 的 cleanup 形状、`tests/zfn-tail-inline.zig` 的 `live_defer` 拒绝形状全部绿。
- `run-tests` / `run-reject` / `run-unit` / `gates` 全量；body-host 门、suspension graph 门、
  tag placement 门、load 门同步。
- 发射序中 cleanup 作为普通 child body 可见；`cleanup_sites`/`cleanupOwner`/
  `sameCleanupDomain`/`cleanupSite`/`CleanupProof`/`cleanup_entry` 等 cleanup domain 与
  special-proof 无残留引用（body role、emitter guard、wiring audit 除外）。
- 结果位置测试保持 forwarded=6、computed=调用前值；cleanup load 不跨 zcall 提升。

**风险与决策点。**
- load 分组变化是预期内的，不是需要特殊干预的回归：cleanup 已是普通 child body，按普通
  body/edge 分组；若 load 数量变化，按普通 anchor 更新 load 门即可，不引入 cleanup-specific
  补丁，也不为 cleanup 单独增加 body-entry load。cancel guard 省略、`.cold` 分支和 cleanup
  splice 不受影响。
- `z_call` 不能加入 `body_container`；`body_host` 是独立集合。否则会错误分配 join label
  或让 source-control 审计把 zcall 当成普通容器。
- cleanup body 是 terminal child，不是普通 join arm；不要为了“像 try”把它接到调用点的
  continuation。
- 结果位置的 forwarding/alias 规则属于普通 call effect，不能因为 cleanup 是 cancel 路径就
  跳过；这是 `SlotLoads` 迁移时最容易漏掉的一条。

**落地入口。** 先读 `docs/conventions.md`（构建、测试、commit 纪律）、本文件 §2 的当前水线和
`docs/z-spec.md` 的相关语义；AstGen 关联统一与 body 模型化分开 commit，先完成第一项，再动
第二项；每步按 §2 命令全量回归，不把两项捆成一个补丁。

### zfn 扁平化丢失 `CondBr` 的 coverage point

**优先级：待评估。** `@branchHint` 本体不丢；本条只涉及 `-ffuzz`/sancov 的 coverage point。

**当前状态：** `Air.CondBr.BranchHints` 除 `.true`/`.false` 外还带 `then_cov`/`else_cov`，这两个 coverage point 也是 Sema 附着在源 `CondBr` 上的判决；`Emitter.emitCondBrArm` 只把两个 branch hint 写进 `Air.ZCondBr.BranchHints`，而 `ZCondBr` 没有 coverage 字段。普通 fn 的 `airCondBr` 在 `genBodyDebugScope(..., then_cov/else_cov)` 里发 counter 与 pc；zfn 没有对应发射点。无测试。

**机理：** `CoveragePoint.poi` 的发射会在目标 block 入口读 fuzz counter，并为 sancov 取一个 pc（普通 `cond_br` 的 arm block 或 entry block 地址）。扁平化后目标变成 `z_label`，当前 `airZCondBr`/`airZLabel` 不记录也不发射 coverage point，所以 zfn 的 `if`/`cond_br` 在 `-ffuzz` 下丢失分支覆盖。`z_switch_br` 没有 coverage 字段；本条只针对 `CondBr`。

**取舍：** 可以给 `ZCondBr` 增加 `then_cov`/`else_cov`，在 `airZCondBr` 把 coverage 记到目标 label，`airZLabel` 在块入口发射与 `genBody` 相同的 fuzz 片段；但 sancov 的 pc 会用 `blockaddress`，而 zfn 路径目前刻意避免 `blockaddress`/`indirectbr` 以保留内联（`check-dispatch-shape` 也检查这一点）。因此要么只在 `-ffuzz` 下接受该构造并调整门，要么明确记录 zfn 不支持 coverage。

**验收：** 若补上，`-ffuzz` 下 zfn 的 `if` 应与普通 twin 产生同量的 counter/pc，且 `check-branch-hint`/`check-dispatch-shape` 的边界同步更新；若不支持，把边界写进 `z-spec.md` 并用门或测试固定，避免以后被误认为已保留。

### `@bitCast` 对元素无布局的数组漏拒，comptime 值触发编译器断言

**优先级：稍低（上游既有 bug，不是本 fork 引入）；修法明确，但不排在 fork 自身回归之前。**

**当前状态：** 在指纹 `4cabff5ea9a99ba2c8b3923efec6380efae6423f1b479527f4cf132973e162ab` 上，
`tests-bug/bug-bitcast-array-auto-struct-layout-crash.zig`、`...-optional-layout-crash.zig`、
`...-error-set-layout-crash.zig` 三份 exhibit 稳定复现编译器中止：auto-layout struct、非
ptr-like optional、`anyerror` 作数组元素时，`[1]T → [1]u16` 的 `@bitCast` 都是 `rc=134`
（SIGABRT）；第一份在 `-OReleaseFast` 下同样中止。`./zig ast-check` 返回 0，必须走到 Sema
才现形。同一 auto-struct 数组改成运行期未知值反而编译通过，comptime 与 runtime 两条路径
判决不一致。本条只登记，未改 `src/`。

**机理：** `zirBitcast` 的拒绝分支覆盖顶层的 `.error_set`、`.optional`、auto layout 的
`.struct`／`.union`（`src/Sema.zig:12403`、`:12467`、`:12450`、`:12513`），但 `.array`／`.vector`
在两个 switch 里都是无条件放行分支（`:12455-12459`、`:12518-12522`），没有检查元素布局。`resolveLayout` 对数组只递归解析元素
布局、不拒绝（`src/Type.zig:3644`），而 `Type.hasWellDefinedLayout` 对数组恰恰按元素判定
（`:698`），对 auto struct、非 ptr-like optional、error set 都是 false。comptime 值进入
`sema.bitCastVal`（`src/Sema.zig:33222`），撞上 `src/Sema/bitcast.zig:85` 的
`assert(val_ty.hasWellDefinedLayout(zcu))`，把非法输入变成 SIGABRT。

**边界：** 上游 0.15.2 基线有同一断言（`git --git-dir=.git-upstream` 的
`src/Sema/bitcast.zig:85`），不是本 fork 引入；但本仓 `tests-reject/` 的契约是“优雅拒绝，
不得崩溃”。本条只管布局漏拒，与 error set／enum 的 note 缺口、float↔int 的数值转换语义是
三件事，后两者另行决策。

**候选修法与验收：** 在 `zirBitcast` 对 `.array`／`.vector` 的 dest 与 operand 各查一次元素
类型的 `hasWellDefinedLayout`，沿用现有 “does not have a guaranteed in-memory layout” 诊断
优雅拒绝；不要把 `bitCastInner` 的断言改成兜底返回错误，那会让前端继续放行非法类型。修后
三份 exhibit 转成 `tests-reject/rej-bitcast-array-<variant>-no-layout.zig`，用 `// error:`
钉住诊断，`run-reject.sh` 全绿、`annot` 门 mismatch=0，`run-bug.sh` 空池（rc=2），
`gates.sh` 默认全量绿；comptime 与 runtime 两条路径都不得再接受该形状。

### 普通函数的零位 switch 操作数在后端 jump table 规划处崩溃

**优先级：稍低（上游既有 bug，不是本 pass 引入）；先按上游形状修，不为它改测试期望。**

**当前状态：** `tests-bug/void-switch-ordinary.zig` 从 `tests-probe/` 移入；在 stage3 构建指纹
`4cabff5ea9a99ba2c8b3923efec6380efae6423f1b479527f4cf132973e162ab` 上 `CRASH rc=134`，栈首是
`src/codegen/llvm.zig:6818 airSwitchBr` 的 tag 白名单 `else => unreachable`（移动前
`run-probe.sh void-switch-ordinary` 的 1/1 读数见 `work/log/run-probe-1207-145810`）。
`tests/zst-loop-switch-*` 钉的是 z pass 内已折叠的同形状，两者仍可对照。

**机理：** 带 `continue :sw` 的 switch 使操作数留在运行期；0.15.2 Sema 只拦 comptime-only 类型，
零位运行期类型（`void`、`u0`、单变体 enum）照样发 `loop_switch_br`。后端 `airSwitchBr` 的 jump
table 规划假定操作数有运行位且 case 列表非空：tag 白名单落到 `unreachable`，`lowerValue` 走到
`Builder.intType(0)`，`switchCaseItemRange` 解包 null。上游自 0.16.0 起在 Sema 按
`onePossibleValue` 折叠成 `loop`/`block`（`continue` 发 `repeat`），并让 `switchCaseItemRange` 返回
`?[2]Value`（`docs/port-checklist.md` §9）。

**边界：** z pass 的零位 loop switch 折叠（`singleValueRef`）本来就覆盖 zfn 体内这类操作数；
本条是后端／上游形状，不是 pass 引入，不靠改测试期望消掉。`tests/zst-loop-switch-*` 继续作为
pass 内正例。

**候选修法与验收：** 把上游两处形状拉进来，或在本仓后端做等价折叠；不要把 `unreachable` 改成
吞掉错误的兜底。修后该文件的 `machine()` 应返回 1（自带 `@panic` 断言），转正到
`tests/void-switch-ordinary.zig` 并从 `tests-bug/` 删除；`run-bug.sh` 不再包含该 exhibit，
`gates.sh` 默认全量绿，且按 `port-checklist.md` §9 复核 pass 的折叠是否已冗余。

### no-crossing 用户参数改走机器实参（减少每层 `frame.params` 落盘）

**主题：`frame.params` 优化面。** 本条与已落地的纯尾 `zcall` 站点合并（`z-spec.md` §5.2）互补：合并消层，本条消每层剩余的槽／store／load；两者可以叠加。

**术语：** `no-crossing` 指一个用户参数**只在 callee 的首次 drive 内被消费**（静态判据：以它的
`.arg` 定义为源，每一个 reader 与它之间都没有挂起点跨越，`SuspendCrossing.none`）。判据是**流程上的
切分**，不是文本位置：读在源码里写得早、却被循环回边重执行时，它仍跨了挂起点，不能进这一档。

命名建议（实现时按此落，避免一词多义）：事实用 `ParamPassing = enum { no_route, machine_arg, frame_arg }` 发布（与 `AllocStorage.decidePlacement`
同形，决策函数 `ParamPassing.decide`），表名 `zcu.zfn_param_passing`（func 实例 → 每参数一档，与
`zfn_frame_types` 同批）——用一个三态枚举发布，就不必再另立一个取反的布尔（`!no_crossing` 这种双重
否定在用例处很难读）。三档都是**传递路径**名：`machine_arg` 走机器实参列表，`frame_arg` 走
`frame.params` 的一个槽（槽本身仍叫 param slot，`_slot` 继续只表示版式单元）。`machine` 与本节的正文
同词；`ABI` 在本仓已指 zfn 的三个隐藏参数（`task`/`frame`/`result`），传递路径不借这个词，`native` 会与
native target 混淆；`frame_slot` 这个拼法在源码里已被 `SpillAnalysis.frame_slot_type_ids` 占用。散文里叫
“走 `frame.params` 路径”或“走机器实参路径”，不用“通道”（那个词在 `FailureChannel` 里已归失败报告）；
`no-route` 与 `no-crossing` 构成对仗：前者不占任何传递路径，后者不跨挂起。

**现状：** 未实现，候选讨论项。lowered zfn 的机器签名固定为 `(task, frame, result)`，用户实参只有帧
这一条传参路径（`z-spec.md` §3.1「隐藏参数的存储契约」），所以每层 `zcall` 都把 callee 的每个占槽实参
store 进 `children.c{k}.params`，callee 序言再按槽 load 回来（`CallSite.appendUserParamStores`、
`TypeFacts.paramNeedsSlot`）。这份副本是跨 drive 恢复的持久状态，lower 侧消不掉。

它是**参数开销的第二个杠杆**，与纯尾 `zcall` 站点合并互补而不重叠：合并改的是**层数**（整个被
内联体的传参路径消失——实参变成 caller 的 SSA 值，不再跨帧边界）；本条改的是**每层里哪些参数需要走
`frame.params` 路径**（而不是机器实参路径）。两者叠起来的效果是：链路内联到一层，那一层里
no-crossing 的参数也不再花钱。这也对应参数区（`params`）现在是帧里唯一还没被按需机制碰到的大
块：`pc`/`locals`/`child` 已有 promotion／spill／union 那一套。

**机理：** 参数槽存在的前提是“callee 在任意一次 drive 上都可能需要它”。但一个参数如果**全部读都在该
函数自己的首个挂起点（`@yield` 或 `zcall`）之前**（`tests/event-loop-task-contract.zig` 里 `request`
的 5 个、`read` 的 4 个都是），它的值只需在进入该函数的那一次 drive 里存在：caller 在调用点已经把它
拿在手上，按机器实参传即可，callee 序言直接用——**不占槽、不落盘、不需要 read-back**。

判据要按 CFG 写，不能按运行时事件或文本位置写：以 callee 的 `.arg` 定义为源，**每一个 reader 与它之间都
没有挂起点跨越**（`SuspendCrossing.none`）。

两个容易读错的地方，都以这条 CFG 判据为准：

- **`zcall` 的 setup 段在挂起点之前**：展开顺序是“子帧 pc 重置 → store args → 标定恢复点 → call”
  （`z-spec.md` §5.2），恢复点在 arg-store **之后**，所以一个参数被当作某个 `zcall` 的实参用掉，仍属于
  no-crossing，**可以走机器实参路径**；而它在 setup 里的那种 store 恰好就是本杠杆要去掉的那
  一次拷贝（值从机器实参直接落进子帧槽，caller 侧不再需要自己的槽）。
- **循环里的 `zcall` 不算**：它的 setup 在后续 drive 里会重执行（有循环回边），对参数来说就是“跨越了
  挂起点” ⇒ 仍需帧槽。这正是“首个挂起点之前”只能当直观说法、判据必须看跨越的原因；同理，循环体里
  跟在 `@yield` 之后的读也是这一类。

它和寄存器值放置跑的是同一个分析（`SuspendCrossing`／`EmissionOrder`），不需要新表；也不要退成“读在
entry body”：一个 body 里可以有挂起点，单位是 segment。与 `paramNeedsSlot` 合并成一个更大的“这个参数
怎么传”判定（同样跳过一个可能值的参数）。

判据落在 **callee 侧**，别与 caller 侧混：resume 不重跑 setup，续点只用 `(task, frame, result)` ——
三个值都从 caller 自己的机器实参、`task.alloc_align` 派生的帧地址、与 `ret_ptr`／`.rederived` 的
结果位置步骤得来，**不读 `children.c{k}.params`**。所以“值改走机器实参”不需要 caller 多留任何东西；
而子帧那些槽能不能不建，只取决于 callee 是否在后续 drive 里还读它们。反过来，若 caller 自己在站点
之后还要读自己的参数，那是 caller 自己参数的槽问题，与子帧 params 无关，值照样能走机器实参传给
callee。

**边界：** 改的是机器签名与初始化步骤，不是局部优化：`FrameSignature` 的签名形状、prologue 的参数来源、
`@spawn` 的首入存参（`z-spec.md` §5.1 步骤 4）与 `zcall` 展开的步骤 2（§5.2）都明文写的是“store
args → frame.params 槽”，要一并改；`root` 的帧同样受益（spawn 也要存 root 参数槽）。槽位游标必须把
“走机器实参”的参数像今天的零宽度参数一样跳过，否则 `paramSlotFieldAt(slot_pos)` 会整体偏位；
`assertPrologueSlotsWritten`、`param-load` 与 `check-param-load.py` 的计数口径、以及 `tests/` 与
`tests-reject/` 里钉参数槽形状的用例都要同批跟改。callee 的事实按 func 实例发布（与
`zcu.zfn_frame_types` 同批），必须是 per-参数 bit 而不是整函数开关，否则一个跨挂起读就把整层打回原状。

**站点形状必须变成两条 call。** 扁平化后的 body 里分支不携带值（`Air.ZBr = ZLabel = { id }`，跨 label
的值必须经过 storage，这就是 `FrameSlotSource.value_container` 存在的理由），而续点 label 就在 call
之前，于是单一 call 的两条前驱无法共用一个实参：带真实值的 call 在续点路径上定义不支配它（AIR 非法），
带 `undef` 的 call 在 setup 路径上丢了值。所以按路径各发一条：

```
setup:    [算实参] → [子帧 pc 重置] → [store 占槽实参] → pc = R+1
          call callee(task, frame, result, a1, a2)        ; 真实实参
          检查 DriveStatus → yielded / done（跳 continuation 或 done）
R (label): call callee(task, frame, result, undef, undef) ; setup 一律不重做
          检查 DriveStatus → 同一个 continuation / done
```

两条 call 共用同一批 `(task, frame, result)`（都来自本 body 的机器实参、`task.alloc_align` 派生的
帧地址与 `ret_ptr`／`.rederived` 的结果位置，支配两处）与同一个 continuation/done label（控制合并靠
label，合法）；只有 DriveStatus 检查需要重复。代价是每站点每次 drive 多一条 call 与一次比较，换来
N 条 store + N 条 load + N 个槽位。另一条“单 call”编码是把值放进 entry-zone stack（per-drive alloca）
让 call 从那里读——两条路径都“有定义”，但 store/load 数量不变、只省帧字节，收益退化，不建议。

**续点那条 call 填 `undef` 是唯一自洽的写法，不是退而求其次。** 同一判据沿链传递：上一层把值填进该实参
的那次读也在它自己的首个挂起点之前 ⇒ 它自己也不会保留槽。于是 callee 被 resume 时，caller 那边这个值
在寄存器、槽、SSA 里都不存在——不是“不传”，是没有东西可传。而每个 zfn 只有一个 lowered body、一份固定
签名 ⇒ 每条 call 都必须填满形参 ⇒ 拿不到值的那条路径只能填带类型的 `undef`（`pt.undefValue(param_ty)`，
与 `zirZSpawn` 给三个隐藏参数填 `undef` 同一个写法）。

但规则的根据**不是“来源没槽”，而是“来源的定义在 entry 段”**，且第二条 call **不分情况**地填 `undef`：

| 实参来源 | 续点上可不可得 | 第二条 call |
|---|---|---|
| caller 自己的机器形参（同一判据传递 ⇒ 它自己也不留槽） | 不可得 | `undef` |
| caller 自己的局部（读不跨挂起 ⇒ 不因 liveness 提升、不 spill） | 不可得 | `undef` |
| caller 的局部因别的原因被提升（地址逃逸进可挂起的 callee 等） | 可得（在 caller 的帧里） | 仍填 `undef` |
| 常量或入口段内的纯 SSA 值 | 可得 | 仍填 `undef` |

后两行的理由是判据在 **callee 侧**（它不读）：materialize 是纯浪费，而按“能不能拿到”分情况等于把可用性
变成第二个判据，与正确性无关。`undef` 按 callee 声明的形参类型构造（`CallArg.param_ty` 就是那个类型，
不需要新查表）。自洽性检查：能走这条路径的实参其地址不会逃逸进 callee 的跨挂起读——否则 callee 的读集
不满足 no-crossing，该参数本来就会保留槽，所以 spec §6.7 支持的“指针实参跨挂起使用”不受影响。

最直接的对照样本（也是 `alloc` 进不进帧的两条动因）：

```zig
var a: u32 = 0;
zcall foo(&a);   // 地址逃逸 ⇒ a 进帧（FrameSlotSource.alloc，reason=address_escape）：
                 // callee 可能挂起，指针得在后续 drive 仍指向有效字节
zcall foo(a);    // 值语义 ⇒ a 留栈（alloc_stack），只有值被 copy 进 foo 的 params 槽
```

`a` 的放置是两条独立判据的析取：地址逃逸（`AllocStorage` 的 useRole／escape）与读跨挂起
（`SuspendCrossing`）；而指针形参自己是否保留槽只看 callee 的读集。两者不在同一层，互不推导。
因此这条参数的活区间整段落在“链上各层的 entry 段”内；任何一层在自己首个挂起点之后读它，就在那一层钉
一个槽（机器实参路径对那个 callee 关闭，上一层照常传值、只是写进槽）。

**改动面（四块，缺一块就跑不起来）：**

1. **callee 发布 per-参数事实**：按 func 实例（泛型不同实例的读集可能不同）发布 `ParamPassing`
   （`no_route`／`machine_arg`／`frame_arg`），与 `zcu.zfn_frame_types` 同批发布、同一时刻可读
   （`CallSite.decode` 的 `ensureFuncBodyUpToDate` 之后）。
2. **lowered 签名**：用户参数前缀里保留走 `machine_arg` 的用户参数（按声明顺序；隐藏三参仍尾随，绝不把
   它们挪到三参之后）；`callconv(.zroot)` 的 zfn 恒不产生任何 `machine_arg`（见下文裁定）。
3. **caller 站点分两条 call**：setup 那条把所有参数按各自路径填进（`frame.params` 或机器实参，每参数
   恰好一条）；续体那条的机器参数一律 `undef`。
4. **drive 层：一行不改**。`@spawn` 首驱与 `@resume`／`@cancel` 的重驱都经 head 的 erased 3 参 `entry`
   （`TaskSpawn` 的 `appendCall(head.entry_val_inst, …)` 就是首驱），而 `.zroot` 的 zfn 永远只有隐藏三参
   （不带机器实参）⇒ `TaskHead`／`TaskSpawn`／`TaskDrive` 与 `@Task()` 的统一性全部维持原样，spec §3 的
   `(task, frame, result)` 描述也不需改。

与内联不冲突也不重叠：内联后，被内联的 callee body的参数变成 caller 的 SSA 值，根本不经过任何传参路径；而 callee
自己的 body 仍按它自己发布的读集决定签名（供其他站点与 `@spawn` 用）。

**root 侧的 `entry` 统一性：为什么触发必须是静态的。** 三条硬事实：① `TaskHead.resolve` 把
`entry` 硬校验为 `*const fn (*anyopaque, *anyopaque, ?*anyopaque) DriveStatus`，不符即
`abortCompilation`；② `@Task()` 每次编译只有一个类型（`zcu.z_ctx_ty`），所以所有 root 的入口签名必须
统一；③ spawn 的首驱**也**经这条 erased 3 参 call（不是直接调 body），所以首驱也带不了额外实参。
⇒ root zfn 一旦把参数放进机器实参列表，`head.entry` 就表达不了它。

“一旦被 `@spawn` 用过就关闭机器实参路径”这个方向是对的（zcall 只认 callee 发布的事实，head 与
drive 层零改动，对用户透明），但它把判决放到了一个**依赖发现顺序**的时刻上：一个 zcall 可以在文件 B
里先把 callee 的 body 降下来（发布 `machine_arg`），而文件 C 的 `@spawn f` 还没被分析——反过来也一样。
结果就是同一份源码在冷/热 cache 上可能得到**不同的签名与不同的代码**，与“判据不得依赖分析顺序/cache
状态”相违（`frame-bytes` 读数也会跟着漂）——所以触发必须是静态的，候选如下表。

**也不能靠“发现后重新降层、替换那份 AIR”收场。** 被改的 callee 的降层结果已被四类消费者吃掉：

1. 它自己的每个 `zcall` 站点——参数 store 的槽序号（`paramSlotFieldAt(slot_pos)`）、child call 的
   实参个数、子帧 pc 槽偏移，都要逐站点重写；
2. 每个 caller 的帧——child 槽**内嵌**该帧类型 ⇒ 帧字节/对齐改变，逐级上溯整个 zcall 反向可达集；
3. 每个 `@spawn` 站点——`alloc_size` 是**编进 spawner AIR 的常量**（`alignForward(@sizeOf(@Task()), A)
   + frame_size(f)`），跨 body 的常量重写；
4. **codegen 已处理的 body**——`ensureFuncBodyUpToDate` 在 codegen 里也会被调，lowered AIR 很可能
   已经进了 LLVM，**不可撤销**。

根本原因不是工作量：**这是一条逆向依赖**。降层的依赖方向是 callee → caller，而且靠**顺序**强制
（`CallSite.decode` 先 `ensureFuncBodyUpToDate(callee)`，然后才读 `zfn_frame_types`、定 child 槽、发
call）；“谁被 spawn 过”是一条 caller → callee 的事实，在降层序里是**回边**——与框架环判定否掉的那种
环同型。可写成一条通用判据：**降层的输入必须在降层那一刻已经完整**，任一 `lowerFnBody` 读的事实只能
来自（a）它自己的 body，或（b）拓扑序上已完成的上游（callee／已发布的 `z_ctx_ty`／实例化时登记的
UserRet）；晚发现的 caller→callee 事实不能参与机器签名的决定（运行期的形态就是
`Pass.lowerFnBody` 那句“zfn body lowered before Sema validated its context type”的自检）。所以触发必须是
**静态**的。

| 触发 | 静态？ | 代价 |
|---|---|---|
| **声明处 `callconv(.zroot)`**（仅此类 zfn 可作 task 入口） | 是 | **取此条**（裁定与代价见本节末） |
| **为 root 生成 3 参蹦床** | 是 | 不做；判词与重开判据在 `closed-issues.md` |
| 类型触发（UserRet 等于 `ZContext.Result` 就视为潜在 root） | 是 | 零语法改动，但过保守；本语料 `Result = u32` 会把 `read`／`write` 一起封掉。可当“先把杠杆跑通”的临时判据，将来换标记时只换这一处 |
| 新关键字（`root zfn`） | 是 | 语义同 `callconv(.zroot)`，但词法/解析/关键字表面更大 |
| 全模块 `@spawn` 预扫描 | 需先 AstGen 全部文件 | 贵；按名 over-approximate 会误伤同名函数 |
| 保守“任何 zfn 都可能被 spawn” | 是 | 杠杆失效 |
| 统一第 4 参 `args: ?*anyopaque`（staging 块） | 是 | head/spec 只改一次，但值仍走内存：store/load 数量不变，**只省帧槽** |

**裁定（用户裁定，2026-12-08）：取候选一，`callconv(.zroot)`。** 理由：综合改动量最小、对用户代码
起**显式标注**作用、摩擦最低；并且给 `@spawn` 增加了**第二个校验维度**——今天只判“目标 root 的 UserRet
与 `ZContext.Result` eql”，加上 cc 后是“既是 `.zroot`，UserRet 又与 Result eql”，两者都静态、都在
spawn 点报错。

名字取 `.zroot`：用户面的 z 关键字与 builtin 都连写（`zcall`／`zfn`／`@spawn`），marker 与它们
同一风格；`root` 在本仓是术语表正条（`root zfn`／`root frame`），一个含义；`entry` 已被四个活概念
占用（`Task.entry` 这个 head 里的运行期字段、entry-zone 栈区、`no-crossing` 定义里的 entry segment、
`SuspensionGraph.driveRootsAtOrBefore` 的 `entry_root`），所以 marker 不用 `entry` 系。诊断串直接用
术语表原话（`"only a root zfn can be the target of @spawn"`）。

派生的要点（实现时逐条对）：

- **AstGen**：`zfn must use auto calling convention` 改为“只接受 `auto` 或 `.zroot`”，其余仍拒；普通
  `fn` 写 `.zroot` 一律拒（只有 zfn 能用这个角色标记），报文归 `rej-*` 重钉。
- **`@spawn` 前置条件**：`callee.cc == .zroot` **且** UserRet 与 Result eql（两条各自独立诊断）；
  预期 `rej-*` 首错漂移 ⇒ `annot` 门重钉。
- **与纯尾内联正交**：`.zroot` 只标 task 入口角色，不改变 body 形状；被标记的 zfn 作为 caller 时，纯尾
  `zcall` 的判定与内联照常发生（见 `z-spec.md` §5.2）。
- **`zcall` 不看 cc**：`.zroot` 只标 task 入口资格，不限制这个 zfn 作为别的 zfn 的 callee；`zcall` 只
  按 callee 发布的 `ParamPassing` 事实决定实参走哪条通道（`.zroot` 的 callee 要有 erased 3 参入口，
  因此它的参数全是 `frame_arg`）。它的 lowered body 与帧照旧发布。
- **`ParamPassing.decide`**：`.zroot` 的 zfn 恒不产生 `machine_arg`（它的每个占槽参数都是 `frame_arg`，
  因为它只能有 3 参入口）——这条只看 cc，与它的 body 读集无关。
- **`isZFn` 仍是唯一 zfn 判别位**：cc 是正交的角色标记，不得拿 cc 当 zfn 谓词（也不另建旁表）。
- **不变的面**：`TaskHead`／`TaskSpawn`／`TaskDrive`／`@Task()` 的统一性、spec §3 的三参描述。
- **代价**：`std.builtin.CallingConvention`（上游共享文件，`port-checklist.md` 加 pin）加一成员，且它
  被 `Type.zig`／codegen／target 的 exhaustive switch 分类——修法统一是“按 `.auto` 处理”，编译器会
  点名每一处；语料迁移（所有被 spawn 的 zfn 加标记，含 `tests/lib/`）；spec §1.1（声明形式与签名措辞）、
  §4（反射：root zfn 的 `calling_convention` 不再是 `auto`）、§5.1（spawn 前置条件）、§5.2（zcall 不读
  cc，只看 callee 的参数事实）同批改；`lib/std/builtin.zig` 首次进入上游改动面 ⇒ 同批更新
  `fork-divergence.md` 的 §1 总账与 §2 分组计数。
- **保留的损失**：root 自己的参数仍走帧（本例 1–2 个），这是选本方案的已知取舍；要消掉它得走
  “为 root 生成 3 参蹦床”那条（判词与重开判据在 `closed-issues.md`）。

另一条零语法退路仍可作临时判据：类型触发（UserRet 等于 `ZContext.Result` 就视为潜在 root）。静态、
顺序无关，但本语料 `Result = u32` 会把 `read`／`write` 一起封掉；将来换标记时**只换这一处判据**。

**实现顺序（前两步先做，两条杠杆的改动面几乎不相交）：**

1. **`callconv(.zroot)`，独立可落**：`CallingConvention` 成员 + 各处按 `.auto` 分类 + AstGen 放行 +
   `@spawn` 双校验 + 语料迁移 + spec §1.1／§4／§5.1 + `rej-*` 重钉。除新增诊断外**行为不变** ⇒ 全量矩阵
   应保持绿；先做它，后面那个大 diff 就不会混进语料迁移的噪声。
2. **只读地发布 `ParamPassing`**：用现成的 `SuspendCrossing` 算每个 `.arg` 的读集 → 填 `ParamPassing`
   → 与 `zfn_frame_types` 同批发布 → 加一条 `param-crossing: func=… def=… crossing=… passing=…` 日志与
   对其计数的门（形状比照 `param-load` / `check-param-load.py`；门同时断言 `crossing=none ⇒
   passing=machine_arg`，`no_route` 除外）。此刻所有占槽参数仍是 `frame_arg`，功能零变化，
   但它**就是普查读数**（多少参数是 no-crossing、能省多少 B 与多少 store），也是回退点。
3. **签名与站点（第一次真实功能变化）**：`FrameSignature` 追加机器参数 → `FrameLayout` 与
   `paramSlotFieldAt` 跳过 `machine_arg` → `CallSite.appendUserParamStores` 跳过 → prologue 从机器实参
   取值 → `Emitter.emitChildCall` 拆 setup／续体两条 call（后者机器参数填 `undef`）→ `param-load` 与
   `check-param-load.py` 的口径跟改。这一步**不要**混进内联，失败才可归因。
4. **验收与钉子**：用步骤 2 的读数当基线，对比 `frame-bytes` 的 `params`／`child` 组与 `param-load`
   计数；钉子按本条“收益与验收”那几条（`undef` 误填、`&a` 负向对照、`.zroot` 的 root 参数仍走帧）。

**纯尾内联在这条线之外**：它的改动面是 AstGen（`is_tail_zcall` bit）与 `Sema.expandZCall`／`analyzeCall`，
不碰 `PlanTables`／`FrameSignature`／`FrameLayout`／`CallSite`／`Emitter` ——两者唯一共享的是 spec 条文与
语料。所以它可以与步骤 3／4 并行，但**读数要分步取**：内联会先让部分层的参数消失，混在一起测就分不
清收益归谁。

**内部不变量审计："lowered zfn 只有三个 LLVM 参数"这条假设的落脚点。** 整条链路只有一个所有者：
`Type.zAbiHiddenStart(is_zfn, count) = count - z_hidden_param_count`（隐藏三参**尾随**）与
`codegen/llvm.zig` 的 `iterateParamTypes` 里那句 `zig_index = hidden_start` ——那是**唯一**的窄化点，
注释写明“prototypes/args/calls 自然一致”。所以只要守住两条约束，改动就很小：

1. **机器参数不使用新位置**：它们本来就在类型用户参数前缀里（声明顺序），只是不再被窄化掉；绝不把
   它们追加到隐藏三参之后。否则 `zAbiHiddenStart` 及其全部消费者一起错（Sema 的 `checkZCallArity`、
   `analyzeCall` 的 `trailing_undefs`、`CallSite.decode` 的 `user_arg_len`、`TaskSpawn`、
   `BodyPipeline`）。
2. **类型不变**：`fn_info.param_types` 仍是“用户参数 + 三参”，所以 `@typeInfo(@TypeOf(f))."fn".params`
   的反射面、`isZFn` 判别位、以及所有 `len - 3` 的算术全部不动。变的是**机器原型窄化多少**。

按这一点逐处对（凡写“不变”的都因为它是按索引/按 zig 参数空间算的）：

| 位置 | 现状 | 改动 |
|---|---|---|
| `iterateParamTypes`（`zig_index = hidden_start`） | 丢掉全部用户参数 | 改为逐参判定：`frame_arg` 丢（同今天的 `no_bits` 臂）、`machine_arg` 留 |
| `FuncGen.airArg`（`z_arg_ordinal` 步进） | 前导用户参数 -> 造 `undef`；隐藏三参 -> 真 LLVM 实参 | 按同一谓词：`frame_arg` 仍 `undef`，`machine_arg` 取 `self.args[…]` |
| 发出的 call 的实参顺序 | `(task, frame, result)` | `(machine_arg…, task, frame, result)`（与原型同序）；`Emitter.emitChildCall` 与站点 setup 改；root 无 `machine_arg` ⇒ `TaskSpawn` 不变 |
| `z_hidden_llvm_args[]` 采集与 `assert(count == 3)` | 采集隐藏三参的 LLVM 实参序号 | 不变：它只计隐藏三参，序号自动后移 |
| `addZfnHiddenParamAttrs`／`assertHiddenRegionsStayTyped` | 接受三个 LLVM 实参序号 | 不变（全按传进来的号） |
| DWARF subroutine type（`first_param..last_param = 0..hidden_start`） | 描述**源码**签名（用户参数），三参作为局部变量 | 不变；它本来就在 zig 参数空间 |
| 前导用户参数的 debug info | 无 LLVM 实参 ⇒ `airArg` 造 `undef`，记录无实际值 | **可改进**：`machine_arg` 现在有真实实参，可以变成真正的形参 DI；`docs/discussions/2026-12-05-zfn-debug-info.md` 与相关钉子同批复核 |
| `work/gates/check-zfn-abi-attrs.py` | 按“参数表 == 隐藏三参 (+trace)” 识别 zfn | 改成“参数表**以**隐藏三参结尾（或倒数三个），从尾部取序号” |
| `TaskHead.entry` 的 3 参校验、`@Task()` 唯一性 | 硬校验三参 | 不变：root 永远无 `machine_arg`（`.zroot` 只看 cc） |

**结论（审计层面）：** 这条不变量不需要推翻，只需把“**窄化掉全部用户参数**”改成“**窄化掉
`frame_arg` 的用户参数**”——点就在 `iterateParamTypes` 与 `airArg` 两处，其余全部因为“按索引/按 zig
参数空间”而自动跟随。

**裁定（用户裁定，2026-12-08）：取窄化方案。** 三种形态放在三条轴上比：

| 形态 | 机器参数寄存器 | `frame.params` 字节 + store/load | 跨模块事实 |
|---|---|---|---|
| 固定三参（今天的基线，不是选项） | 最小（恒 3） | 最大：每个占槽参数 1 槽 + 1 store + ≥1 load | 无 |
| **窄化（取此条）** | ∝ `machine_arg` 数 | ∝ `frame_arg` 数（`no-crossing` 的参数归零） | `machine_arg` 每参一档 + 一个计数的门 |
| 全量机器实参（不窄化） | ∝ **全部用户参数**（每次 resume 那条 call 也要为它们占 `undef` 位） | 只 ∝ 跨挂起参数（store 移到 callee 的 entry 臂） | 无 |

窄化与全量在**内存轴**上等价（`no-crossing` 的参数两边都是 0 槽 0 store/load），差别在**寄存器轴**：
机器实参位置是**每次 call**都要占的，而 `frame.params` 只在首入写一次，所以把参数放进机器实参要按
“每 call × 每参数”付寄存器，而省下的槽只按“首入一次”付——全量机器实参把这条算反了。窄化只需额外一个
发布表，而那条窄化本身只有 `iterateParamTypes` + `airArg` 两处。⇒ 取窄化；全量机器实参的重开判据：若
实现中发现窄化必须
动到“`iterateParamTypes` + `airArg` + LLVM 门 + debug-info 面”之外的东西（审计漏项），再回来重算这笔账。

**收益与验收：** 每层省掉 no-crossing 参数的槽与 store/load（上述语料里每请求 9 条 store/load 全部
属于这一类）。与内联叠加时收益不重叠但互补：内联消掉一层，本条消掉剩下各层的 no-crossing 部分。落地
前先给出普查读数（多少参数是 no-crossing、省多少 B 与多少 store），用 `frame-bytes` 的 `params` 组与
`param-load` 计数；动机器签名前必须有 `z-spec.md` §3.1／§4／§5.1／§5.2 的条文改写、`tests/` 正例与
`tests-reject/` 改钉清单。钉子必须包含一条：leaf 在自己的 entry 段读参数、并至少挂起一次后仍用该值
（值必须仍是原值）——`undef` 若被误填到 setup 那条 call 上，行为是静默错值而不是报错，只有这条用例
能抽得出来。

### loop switch re-dispatch 的直接分发（候选）

**优先级：稍低（低于 `frame.params` 两条候选）。** 收益只在 loop switch 的 `continue` 重派发路径；先保留现有 `store_filled`／零位捷径。

**现状：** zfn 的 loop switch 头部用 `z_switch_br` 做初始分发；`continue` 对应的源
`switch_dispatch` 由 `Emitter.emitSwitchDispatch` 改写成 store 下一个操作数 + `z_br` 到 head，
head 从槽位 load 后重新派发。两条优化已经实现，必须保留：
- `store_filled`：callee 已把结果写进槽位，store 跳过，只发 `z_br` head；
- 零位操作数：无槽位，无 store，也无 head load/比较；只发 `z_br` head，head 只有 fold 的
  `z_br`（或零 case 的 else `z_br`）。

普通函数的 `switch_dispatch` 走 codegen 的 `airSwitchDispatch`/`lowerSwitchDispatch`，已经有 direct
dispatch：comptime 已知目标直接 `br`、jump table、`switch` 到 case blocks；z pass 目前没有用这条路径。

**候选（未实现）：** 把 `switch_dispatch` 的 `store + z_br` 回 head 改成在 dispatch 点直接发
`z_switch_br`：
- 非 `store_filled`：store 下一个操作数到槽位，用操作数（或从槽位 load）做 `z_switch_br` 的 operand；
- `store_filled`：不 store，从槽位 load 出 dispatch 值，做 `z_switch_br`；
- 零位/零 case/folded：保持 `z_br` head（或 folded case 的 `z_br`），不生成 switch，也不 load/比较；
- `switch_dispatch_info` 以 dispatch 点的 `z_switch_br` 为键，复用 `lowerSwitchDispatch`/jump table/权重；
- case 标签直接是 case body 的 `z_label`，去掉 `Case` trampoline；cold 标记落在 case body。

**不做什么：** 非 zfn body 只展开 `@spawn`/`@resume`/`@cancel`，其余 AIR 原地保留；不改普通函数的
`airSwitchDispatch`/`lowerSwitchDispatch`；不把 `switch_dispatch` 从 `Air.Inst.Tag` 删除（普通函数仍
用）；不把 zfn 的 switch 改成 `z_cond_br` 比较链（硬约束）；不移除 `store_filled`/零位操作数的现有
优化。

**验收：** `store_filled`（无 store、有 head load）/零位（无 slot/store/load/比较）路径的现有测试/
门继续绿；direct re-dispatch 的 LLVM IR 是
`switch`/jump table，不是比较链；cold marker 在 case body 的 `z_label`；`run-tests`/`run-reject`/
`run-unit`/`gates` 全绿；帧版式/行为不变。

## 2. 当前水线（唯一基准）

指纹 `7a193202cd8b099dc5b988a02f617342da122eb70b6c40aa39613e24f57b89c7`（`build/stage3/.source-stamp`；内容指纹，`LC_ALL=C`，跨机可比）。
本水线（2026-12-12 纯尾 `zcall` 站点合并）：`zcall` 站点在源码形状满足 §5.2 的纯尾判据、且
callee 的 UserRet 与 caller 返回类型 `.eql` 时，Sema 把 callee 的 body 就地并入 caller，替换掉
`z_call`：没有子帧、没有参数副本、没有那次 call。形状事实由 AstGen 的
`Zir.Inst.FuncFancy.Bits.is_tail_zcall` 携带；Sema 的站点判定额外拒绝 `noinline`、变参、推断错误集
（含显式拼写指向的推断集）、站点与 `ret` 之间有源码节点（含 identity `@as`、`+ 0`、字段访问、
`try`、`catch`、`orelse`）的形状。pass 与 AIR tag 不变，callee 自己的 lowered body 与帧定义不变。
钉子 `tests/zfn-tail-inline.zig`（leaf、链、已退出块的 defer、泛型、方法、三种 UserRet、error union、
大聚合、void；identity `@as`、后处理结果、`noinline`、live plain defer、live errdefer、类型变宽、
callee/caller 推断错误集的拒绝）、`tests/zfn-tail-inline-cancel.zig`（leaf 取消、compositor 两站点的
切断、live errdefer 的取消路径）与 `tests/zfn-tail-inline-ret-safe.zig`（合并后的结果
store 属于 caller 的 `ret`，`undefined` 的 fill 取 caller 的 safety scope）；门 `zcall-tail-inline` 读优化前 IR 的 call edge。既有
`zcall-param-frame-transfer`／`zcall-pc-store`／`zcall-tail-cancel-pure`／`zcall-result-placement`／
`zcall-threadlocal-frozen-arg`／`zcall-operand-read-direct` 用 identity `@as` 把站点留在普通路径，
继续钉 lowering 形状。判据与取舍见 `z-spec.md` §5.2 与
`docs/discussions/2026-12-08-zcall-tail-inline.md` §10。
当前树的指纹以 `build/stage3/.source-stamp` 为准（`docs/`、`tests/`、`work/` 不在指纹范围内；
任何 `src/`、`lib/std/` 编辑都会前进它）。

- `./work/build.sh` **BUILD OK**（增量，stage3 Debug）。
- Debug 全量：`./work/run-tests.sh` **821/821 PASS**；`./work/run-reject.sh` **148/148 REJECT**；
  `./work/run-unit.sh` **157/157 PASS**。
- 结构门：`./work/gates.sh` **pass=61 red=0 skip=0**（新增 `zcall-tail-inline`）。
- 形状矩阵：`./work/run-shape.sh` **156/156 PASS**；`python3 work/shape-matrix.py metrics`
  读 `frame_bytes=7132`、`zfn_insts=10590`、`zfn_blocks=3512`（pure-tail 形状整层合并）。
- 全量帧字节：`ZIG_CO_NO_BATCH=1 ZIG_CO_ZFLAGS="--debug-log z_lowering" ./work/run-tests.sh`
  ⇒ 821 例 / 789 例有帧 / 1,464 帧，四组 19,457 B + padding 4,964 B = **24,421 B**（均帧 16.7 B）。
  读数在 `perf-baseline.md` §2.0 与 §3。
- `-OReleaseFast`／`-OReleaseSmall`：本水线未跑全量；新特性与相关钉子的 9 例在两种模式下各
  **9/9 PASS**（`zfn-tail-inline`／`zfn-tail-inline-cancel`／`zfn-tail-inline-ret-safe` 与六个
  改动过的 gate 钉子）。全量 Release* 的最近一次读数在指纹 `7c9d982f`，用 git 历史查。

当前水线的编译指纹在上一指纹 `d22e4eb5926b66360969ba44a6b3afd31dd832b0f1820e9b968b2012488c6487`
上只做了标识符改名，没有行为变化；上列读数包含测试增补后的复测。
更早的水线 `3b874bb3...`（zfn 结果投递的 safety 判决与 flat-control 的 body 判据）：Debug
`818/818`、`147/147`、`157/157`；结构门 `60/0/0`；Release* 未跑。更早的过程归 git。

未跑的面：`gates/sweep.sh`、`probe-zfn-debug.sh`、`run-bug.sh`、`run-probe.sh`、放置仪器
（`call-result-placement`／`param-load`／`register-value-placement` 的全量汇总），以及按需的
`check-c-opt-flags.sh`。新钉子的 `frame-bytes` 读数在
`docs/discussions/2026-12-08-zcall-tail-inline.md` §10.7；全量帧字节已按上条重测，放置仪器的最近
读数在指纹 `07f25890`／`4cabff5e`，用 git 历史查。

适用范围：每条读数在它标注的指纹上测得；未跑的模式不隐含通过。内存与墙钟读数跨机不可比。
