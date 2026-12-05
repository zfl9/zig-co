# z-dialect 待办（open issues）

> 本文件只放两样：**当前 open 的事项**与**当前水线**。
> 已关闭实现的判词写在承载该规则的文档、源码注释与测试里；“不做”的裁定与重开判据在 `closed-issues.md`；
> 语义、窄拒绝与良构条件以 `z-spec.md` 为准；命令、报数口径、取证纪律与测量方法在 `conventions.md`
> （§2 命令，§4 取证）；失败与诊断在 `failure-handling.md`。过程与旧读数用 `git log` 查。

## 1. 当前 open 条目

本节记录当前 open 事项。load 放置评估已全部收口：`alloc` 跨 body／preheader、cleanup entry
的收益判据、param entry 的两条方向（拆分与 fallback 推迟）都已评估，判词与重开判据在
`closed-issues.md`；load 引擎的写模型、分组规则与证明整理在
`docs/discussions/2026-11-28-load-sharing.md`。zfn 运行时调试信息也已收口：维护规则在
`docs/maintenance.md` §2，设计记录在 `docs/discussions/2026-12-05-zfn-debug-info.md`，
行为由 `tests/zfn-debug-vars.zig`／`tests/zfn-debug-shadow.zig`、IR 门和 gdb 探针钉住。

**当前处理顺序（用户裁定 2026-12-01；2026-12-03 用户指定先落地 AIR 类型安全视图）**：
AIR 类型安全视图已收口（用户 2026-12-04 的收尾清单全部落地：审计红侧单测、全量迭代与形状、
水线、`tagOf` 归属裁定；判词在设计档 §8/§9 与 `maintenance.md` §1.0/§1.2.3/§1.2.4），zfn
调试信息也已收口（§2 水线）。计数口径的只读仪器、preheader 之后的二次收口、`value_container` 的 `.stack`／`.frame`
共同锚点分组与 cleanup reader 共享、`alloc` 的同段单 store load 转发、通用 `cleanup_entry` 锚点
（单写槽的写点支配 owning zcall 证明）与非 reader 锚点（条件分支的 `branch`、交付恢复点的
`delivery`）已落地；`cancel cleanup 去特殊化` 暂不实施，只作为后续重开方向。

- pass 的 load 共享引擎覆盖 `FrameSlotSource.register_value`、`resume_value`、`call_result` 三个来源
  （`SlotLoads.groupReaders`／`installGroupedLoads`／`preheaderFor`／`mergeForwardGroups`／
  `mergeBranchGroups`／`mergeDeliveryGroups`），以及 `frame.params`（`SlotLoads.insertSlotLoads`：
  `SlotWrite`／`SlotAvailability` 模型，body／cycle_container／entry／cleanup_entry／branch 五个锚点）。
  两条路径共用 `partitionReaders`、`appendCleanupGroup` 与两个合成锚点的判据：
  cleanup body 的 reader 不与域外 reader 共组，可用性由来源的 `CleanupProof` 给出（形参
  `unconditional`、单写点来源 `write_dominates_site`、`value_container` 的
  `deliveries_outside_cleanup`、resume value `none`）。`value_container` 的同 body 共同锚点走
  `serveSlotReads`，两个挡位共用：`.stack` 读 alloca，`.frame` 读帧字段；cleanup reader 在投递都在
  cleanup body 之外时共读 cleanup entry 一条 load。`alloc` 的用户 load 走
  `BodyPrologue.forwardAllocLoads` 的窄 store-load 转发，不经过组表。
- 用户确认的目标是：**动态执行次数优先，live range 次之**；`preheader` 是允许用 live
  range 换动态次数的例外。
- `param-load` 现在覆盖参数的全部 reader（含 cleanup）；值容器的读回 load 与 `alloc` 的用户
  load 也已事件化（`value-container-load` 报 `(readers, loads, anchor_kind)`，`alloc-load` 报
  `(readers, loads)`），两个门同时读 pre-opt IR 与事件：IR 钉住槽上的 load 条数与使用者。

### cancel cleanup 去特殊化：作为常规 body 前移

- **想法**：把 cancel cleanup 从 `Air.ZCall.cleanup_off`／`cleanup_len`、`.cleanup_body`、cancel arm
  拼接这一套，前移到 Sema，作为 zcall 后的常规控制流 body（`canceling` 判断 + 普通 body／exit），
  使它和普通 exit 路径的 defer／errdefer 同形。
- **动机**：可以消掉 `EmissionOrder.cleanupOwner`／`EmissionOrder.firstMember`、
  `sameCleanupDomain`、`preheaderFor` 的 cleanup 拒绝、`EmissionOrder`／`InstLoc`／BodyPipeline／
  Emitter 的 cleanup 特殊路径；cleanup load 共享也能直接走通用 body 分组。
- **待分析**：`canceling` 条件能否由 Sema 生成（它现在是 ABI／lowering 概念）；cancel 边是否仍需
  专用 kind，避免翻转 `SuspensionGraph.classifyCrossing`；body id／emission order／frame signature；
  cleanup 在 cancel 路径至多一次、正常路径不执行；现有 `cancel-*` 与 `cancel-cleanup-*` 钉子。
- **状态**：只记录方向，待逐条分析；不是已决定方案。
- **裁定（用户裁定 2026-12-01）**：暂不实施；通用 `entry`／`cleanup_entry` 与 cleanup reader 共享已
  按窄查询收口。重开时按上面的待分析项逐条举证。

### SuspensionGraph 查询接口的表示边界

- **现状**：查询入口分两个 ID 域。`hasCycleWithinDrive`、`driveRootsAtOrBefore`、`resumeOf` 收
  emission node id，放置面查询收 `(Air.Inst.Index, *const InstTable)`；两者语义不同，名字没有标出
  域。`liveAcrossSuspend` 是自由函数，因为事件 kind 是私有枚举，这也让它与其余方法不同形。
- **现状**：除 `resumeOf` 外，逻辑上只读的查询都拿 `*SuspensionGraph`，会在 `cache`、`query_seen`、
  `query_stack` 上做一次性工作。缓存键是当前 `(start, cut)`，不同 anchor 交错查询会重建 reach
  行；`SlotLoads.mergeForwardGroups` 与 `SlotLoads.groupsReadTwice` 就是这种交错形状。判定与调用
  顺序无关，性能与调用顺序有关。
- **现状**：`EmittedBody.resumeNames` 直接读 `graph.suspend_bit[node]` 与 `graph.resume_of[node]`，
  绕过模块已有的 `no_suspend_bit` 与 `resumeOf`。字段是公开的，表示层没有边界。
- **方向**：给外部审计补 `const` 访问器（例如 `isSuspendPoint(node)` 与 `continuationOf(node)`，或直接
  复用 `resumeOf`），让 `EmittedBody` 不再按下标读表；在文件头列出 node 域与 inst 域的入口表，
  必要时用 `Node` 后缀标出前者；把查询使用可变缓存这件事写进 API 文档，避免调用方把它当纯函数。
- **边界**：不因行数拆 `build`，不改挂起点的单节点表示，也不为缓存另造一张并行图；判词见
  `closed-issues.md` 的“拆分 lowering pass 的长函数与深层嵌套”与“挂起点拆成挂起前／恢复后两个
  节点”。缓存改造只有在同机配对读数显示交错查询成为编译时间热点时才做，选项是小 LRU 或由调用
  方持有的 query session。
- **验收**：`EmittedBody` 不再直接下标 `SuspensionGraph` 的表；`pub-visibility` 对该文件仍无多余
  `pub`；`run-unit.sh SuspensionGraph`、`suspension-graph-arms` 与 `live-across-suspend-reach`
  保持绿。缓存若改动，先给出交错查询的配对读数，再谈收益门槛。

### SlotLoads 分组流水线的接口契约

- **现状**：`insertSlotLoads` 与 `groupReaders` 各自跑同一串步骤：拆 cleanup 域、`groupByBody`、
  `preheaderFor`、`mergeForwardGroups`、`mergeBranchGroups`、`mergeDeliveryGroups`、cleanup 组、
  `installGroupedLoads`。差别是参数路径多了 entry fallback 和 summary reason。参数写模型与来源
  边界在 `docs/discussions/2026-11-28-load-sharing.md`，不在这里重开；重复的是步骤顺序，新增
  合并步时要在两处同步。
- **现状**：`groupByBody` 对传入的 readers 切片原地排序，签名没有表现这个副作用。当前调用方传的
  都是临时列表，因此没有踩到别名形状。
- **现状**：`ReaderGroup.members` 的所有权在多处靠 `appendSlice` 后把源置 `.empty` 手工移交
  （`appendCleanupGroup`、`appendValueContainerOrdinaryGroups`、`insertSlotLoads` 的 entry 组）。
  逻辑正确，但新增路径漏一次移交就会 double-free 或 leak。
- **现状**：公开入口用私有参数类型（`SlotWrite`、`CleanupProof`、`LoadAnchorKind`、`ReadSource`），
  调用方靠推断字面量传入。目前只有 `BodyPrologue` 一个消费者，契约实际写在注释里。
- **现状**：每个来源各写一遍“遍历 `users` + `isEmittedRead`”的读者收集
  （`rewriteParamReaders`、`emitSpills`、`serveCallResultReads`、`serveGroupedYieldReads`、
  `serveDirectYieldReads`、`serveSlotReads`）。过滤条件一致，但新增来源时容易漏掉某个排除
  （`emitsNothing`、`store_filled`、`br` delivery）。
- **方向**：把两条路径的步骤顺序收进一个内部 pipeline，policy 只决定拒绝 preheader 后是否建
  entry 组；把读者收集收成 `collectEmittedReaders` 辅助函数（返回临时列表），各来源只保留自己的
  证据与摘要；把原地排序写进 `groupByBody` 的文档（或改为内部复制）；把成员移交收成一个 helper
  或写成 `ReaderGroup.members` 的字段不变量；在模块 doc 加一张“入口 → 允许的字面量组合”表。
- **边界**：不拆文件，不改判定或事件 token，不为假想的第二消费者提前公开私有类型；文件职责见
  `docs/maintenance.md` §1.0。已关的合并方向见
  `closed-issues.md` 的“同段兄弟 body 的帧槽 reader 互斥合并”“同一 frame 槽跨 segment 的容器
  load 共享”与“在发射序阶段建指令级 dominator 树”。分组与合并的图查询成本沿用上一节的缓存
  条目，不在这里另立性能事项。
- **验收**：新增合并步骤只在共享 pipeline 中出现一次，两条路径的次序仍一致；读者收集只保留
  `isEmittedRead` 一个过滤；`pub-visibility` 对本文件无多余 `pub`；`pub-visibility`、
  `placement-reach`、`alloc-storage-reach`、`param-load`、`register-value-load`、
  `call-result-load`、`resume-value-load`、`value-container-load` 与 `live-across-suspend-reach`
  保持绿。

### EmittedBody 验证入口的调用契约

- **现状**：`check` 收 9 个位置参数，唯一调用方是 `BodyEmission.verify`，实参都来自同一组字段；
  参数名在调用点不可见。
- **现状**：文件根单测钉 dominator 区间与空体拒绝；`assertGraphEdges` 的双向边对拍没有文件级单测，
  牙齿靠语料（见本节水线的图边取证）。新增控制流形状时只加单测不会碰到这条对拍。
- **现状**：同一次 `BodyEmission.verify` 里，`check` 与 `assertGraphEdges` 各自对同一 body 做一次
  `scanBlocks` + `buildBlockEdges`。两处调用同一个推导函数，不会得出不同答案，但建表做了两遍。
- **方向**：给 `check` 用具名 options struct；把“新边形状要配语料”的约束写进入口文档或
  `maintenance.md`；只有配对读数显示重复建表成为编译时间热点时，才让两份检查共用一次内部
  scan/edges，并保持 `check` 的 sink 通道与 `assert*` 的 abort 通道分离。
- **边界**：不与 `AirChecks` 合并，不把 dominator 区间拆成 `Dominators.zig`，不改失败分类；归属见
  `docs/maintenance.md` §1.0，长度判词见 `closed-issues.md` 的“拆分 lowering pass 的长函数与深层嵌套”。
  `EdgeCheck.resumeNames` 裸读 `SuspensionGraph` 字段已记在“SuspensionGraph 查询接口的表示边界”，这里不重复。
- **验收**：`run-unit.sh EmittedBody` 与 `pub-visibility`、`test-scope`、`test-registration`、
  `failure-origins`、`log-schema`、`source-ast`、`source-parsing`、`walk`、`body-containers`、
  `suspension-graph-arms`、`terminator-arms`、`release-lowering` 保持绿；故意连错一条已有边的牙齿
  仍能变 ICE。共享 scan 若改动，先给出同机配对读数。

### Emitter 发射相位的调用契约

- **现状**：`emitBody(0, null)` 后必须调用 `emitExitTail()`。分开是对的：per-site yield edge 要等
  body walk 结束才能 flush；但两步的先后没有静态保证。漏调会被 `EmittedBody.checkExitPair` 以
  body-boundary failure 抓住，不会静默到后端。
- **现状**：文件内没有 `test` 块。tag 与控制流边界靠 `tag-placement`、`body-containers`、
  `terminator-arms`、`zcall-*` 与语料覆盖；新增 tag 或边形状时只加单测碰不到发射目录。
- **方向**：用一个 `finish` wrapper 把 emit body 与 exit tail 绑成一次调用（优先级低）；把“新 tag／
  边形状要同步发射面门或语料”写进入口文档或 `maintenance.md`。
- **边界**：不拆 `emitBody` 与 `emitChildCall`，判词见 `closed-issues.md` 的“拆分 lowering pass 的
  长函数与深层嵌套”。`emitBody` fallback 里重复调用 `AirView.tagOf` 是 `check-tag-placement.py`
  的精确文本锚点，不当冗余清掉；不与 `BodyPrologue` 合并，归属见 `docs/maintenance.md` §1.0。
- **验收**：`tag-placement`、`body-containers`、`terminator-arms`、`zcall-frame-transfer`、
  `zcall-pc-store`、`zcall-tail-cancel`、`release-lowering`、`failure-origins` 与 `log-schema`
  保持绿；新增 tag 时相应门或语料先变红再恢复。水线 `35fcdcdd` 的全量 `gates.sh` 覆盖了这些门：
  pass=54 red=0（2026-12-04）。

### BodyPrologue 相位顺序与操作数入口

- **现状**：六个公开相位只由 `BodyPipeline` 的六行调用顺序绑定，`BodyPrologue` 自己没有
  `runAll`。这个顺序是内容（先改指针，再铺 spill，再按来源读回），不是可重排的脚本。
- **现状**：`redirectUses` 用 `visitOwnPayload`（逐指令扫全 AIR，`z_call` 的内层 call 会被单独
  访问），`auditUses` 用 `walk`（补 `z_call` 的参数表）。这是正确性差异，但只写在 `Operands.walk`
  的文档里。
- **方向**：在模块头列一张“相位 → operand 入口 → 是否补 `z_call` 参数”的表；是否增加 `runAll`
  wrapper 由 `BodyPipeline` 的归属决定，不把装配层搬进这个文件。
- **边界**：不与 `Emitter` 合并，不拆六个相位，不改事件 token；文件归属见
  `docs/maintenance.md` §1.0。它与 Emitter 的二段式调用同属
  调用方契约，但各自记录，不另起新机制。
- **验收**：`param-load`、`register-value-load`、`value-container-load`、`call-result-load`、
  `resume-value-load`、`alloc-load`、`alloc-storage-reach`、`placement-reach`、`failure-origins` 与
  `log-schema` 保持绿。`InstView` 审计切换已收口；水线 `35fcdcdd` 的全量 `gates.sh` 覆盖了这些
  门：pass=54 red=0（2026-12-04）。

### TaskSpawn 展开契约的两处文档面

- **现状**：`expandSpawnOne` 的注释说“non-zero count 也意味着 AIR grew，`BodyEmission.expand`
  relies on that”，但 `BodyPipeline` 实际直接用 `expansion.count != 0` 触发 plan rebuild，没有再
  检查指令数。当前行为一致，但 count 的契约被写成了代理量。
- **现状**：`isExpansionInst` 是 `FrameSignature.assertMatches` 依赖的闭集 tag 白名单；新增展开
  会 append 的 tag 时必须同步它，否则 frame proof 会把新指令当成外来 frame 输入。本轮没找到
  专门盯这张表的门。
- **方向**：把 `expandSpawnOne` 的注释改成“count 是 plan rebuild trigger；每次成功展开至少 append
  task head 是另一条事实”，不在调用点另加 instruction-count 判断；为 `isExpansionInst` 的白名单
  写明维护验收：新增 tag 时 frame signature 用例先红再恢复。若以后有稳定结构事实再考虑加门。
- **边界**：不拆 `SpawnSite.decode` 与 `expandSpawnOne`，判词见 `closed-issues.md` 的“拆分 lowering
  pass 的长函数与深层嵌套”；不改 `spawnRefusal` token 与 frame proof 语义；不与 `TaskDrive` 合并，
  文件归属见 `docs/maintenance.md` §1.0。
- **验收**：`run-tests.sh spawn`、`zcall` 与 `zcall-frame-transfer` 保持绿；新增展开 tag 时 frame
  signature proof 能挡住外来 frame 输入。水线 `35fcdcdd` 的全量 `gates.sh` 覆盖了这些门：
  pass=54 red=0（2026-12-04）。

### PlanTables 相位 finality 与投递准入覆盖

- **现状**：公开字段的相位有效性分散在各字段注释：`call_result_target` 在 settle 前可能带
  `.undecided`，`loop_switch_delivery` 还会被 `SlotLayout` 后删，`zero_width_calls` 与
  `call_result_frame_requests` 是互补分区。没有一张“phase → 表 final 状态”总表。
- **现状**：文件级单测只有两道（call tail 只读 settled state、result reader 的 tag 闭集）。
  `compileStoreDestination` 的 step range 不变量与 `collectCallResults` 的 reader 计数靠
  `zcall-store-delivery-*` 与语料覆盖；新增 store delivery 形状时只加单测碰不到 admission。
- **方向**：在模块头加相位 finality 表；把 admission 的覆盖边界写进入口文档或 `maintenance.md`，
  明确“新 store delivery 形状要同步语料/门”。
- **边界**：不把 `Delivery` 合回来，不按字段数量拆表，也不用单测替代语料门；职责与单向依赖见
  `docs/maintenance.md` §1.0。
- **验收**：`zcall-frame-transfer`、`zcall-pc-store`、`zcall-tail-cancel`、`call-result-load` 与
  `placement-reach` 保持绿；新增 store delivery 形状时相应语料先红再恢复。水线 `35fcdcdd` 的
  全量 `gates.sh` 覆盖了这些门：pass=54 red=0（2026-12-04）。

### AllocStorage 两半角色表的覆盖契约

- **现状**：一个 tag 的放置角色由 `useRole` 的 tag-only fail-closed 表和 `Flow.classify` 的
  state-dependent 细化表共同决定；两张表是同一判据的两半，`role-coverage` 门对账它们。
- **现状**：`classify` 的注释要求新 arm 配“同段 pin + 跨段 pin”：只读错操作数会把方向倒置，
  而语料和 reason 计数仍可能全绿。新 tag 只进其中一半时，要么门红，要么在 post-emission 断言
  里走 fail-closed `escape`。
- **方向**：把“新 tag 同时改两表 + 配两种 pin”写进入口文档或 `maintenance.md`，并以
  `role-coverage` 先红再恢复为新增 tag 的门槛。
- **边界**：不拆 `useRole` 与 `Flow.classify`——两张大表是同一个论证，判词见 `closed-issues.md`
  的“拆分 lowering pass 的长函数与深层嵌套”；不把 spawn first-drive 的
  站点判据搬进 tag 表。
- **验收**：`role-coverage`、`alloc-storage-reach` 与 `alloc-load` 保持绿；新增 tag 时先看
  `role-coverage` 红，再补同段/跨段用例恢复。水线 `35fcdcdd` 的全量 `gates.sh` 覆盖了这些门：
  pass=54 red=0（2026-12-04）。

## 2. 当前水线（唯一基准）

指纹 `d254d1bb4cc95d099287964c8369b657e4c64ab3664e854788ede728aab6dd18`
（该次测量时的 `cat build/stage3/.source-stamp`；内容指纹，`LC_ALL=C`，跨机可比）。
这是**最后一次全量套件水线**（2026-12-05）：下面每个读数都在这一指纹上取得，不混入其它树的数字。
当前树的指纹以 `build/stage3/.source-stamp` 为准（`docs/` 不在指纹范围内；任何 `src/` 编辑
都会前进它），下一次全量套件运行替换本节。

本水线读数：

- `./work/build.sh` **BUILD OK**（增量，stage3 Debug）。
- Debug 批量口径：全量 `./work/run-tests.sh` **806/806 PASS**；
  `./work/run-reject.sh` **143/143 REJECT**；`./work/run-unit.sh` **149/149 PASS**。
- 结构门：`./work/gates.sh` **pass=54 red=0 skip=0**。门集合是 `./work/gates.sh --list` 的
  声明顺序；`zfn-debug-info`（原 `zfn-hidden-debug`）与 `branch-hints` 是按需工具，不在默认 54 门里。
- 门牙齿：`./work/gates/sweep.sh` **pass=180 fail=0 skip=0**。
- 形状矩阵：`./work/run-shape.sh` **156/156 PASS**。
- zfn 调试信息：`python3 work/gates/check-zfn-debug-info.py` 在 Debug／ReleaseSafe／ReleaseFast
  三档正例与 `-fstrip`／ReleaseSmall 两档负例全部通过；hidden 是固定的 `z_task`／`z_frame`／
  `z_result`，`tests/zfn-debug-shadow.zig` 的用户 `z_task`/参数冲突把整组后缀成 `_`；
  `./work/probe-zfn-debug.sh` 的 gdb 探针在 yield 前后读出 `a`／`b`／`total`／`fixed`／`z_task`，
  普通函数对照读出 `seed`／`doubled`／`result`。
- strip 一致性：用改动前（`09adb62b`）与改动后的编译器各编一次 `tests/zfn-debug-vars.zig`，
  `-fstrip` 与 `-OReleaseSmall` 的 pre-opt LLVM IR 与整个二进制逐字节相同；Debug／ReleaseSafe／
  ReleaseFast 的 `.text` 与 `.eh_frame` 逐字节相同。AIR 由构造保证：strip 下前端不发记录、
  lowering 不追加新 tag/指针。

发布档说明：本指纹只把 zfn 调试语料在 Debug／ReleaseSafe／ReleaseFast 各编了一遍（IR 门与 gdb
探针），**没有**复跑三个发布档的全量套件；本水线不隐含发布档全量通过。两份拒绝语料只在 Debug
跑过。`ZIG_CO_NO_BATCH=1` 不是第二遍水线；逐例帧字节/放置读数仍按需由仪器重取，落在
`perf-baseline.md`。

更早的水线、发布档抽样与逐门 load 细节在 git 历史里；本节的计数只对应这一指纹。
