# z-dialect 待办（open issues）

> 本文件只放两样：**当前 open 的事项**与**当前水线**。
> 已关闭实现的判词写在承载该规则的文档、源码注释与测试里；“不做”的裁定与重开判据在 `closed-issues.md`；
> 语义、窄拒绝与良构条件以 `z-spec.md` 为准；命令、报数口径、取证纪律与测量方法在 `conventions.md`
> （§2 命令，§4 取证）；失败与诊断在 `failure-handling.md`。过程与旧读数用 `git log` 查。

## 1. 当前 open 条目

本节记录当前 open 事项。load 放置评估留下的事项待逐条讨论判据与处理顺序，共同背景如下；
运行时调试信息一条在 load 条目之后单列。

**当前处理顺序（用户裁定 2026-12-01）**：`value_container` 的 `.frame` 同 body 尾项 → preheader
后二次收口 → cleanup 的窄可用性查询（通用 `entry`／`cleanup_entry` 与 cleanup reader 共享）→
非 reader 锚点 → zfn 调试信息。计数口径的只读仪器、`value_container` 的 `.stack` 共同锚点分组与
`alloc` 的同段单 store load 转发已落地；`cancel cleanup 去特殊化` 暂不实施，只作为后续重开方向。

- pass 的 load 共享引擎覆盖 `FrameSlotSource.register_value`、`resume_value`、`call_result` 三个来源
  （`SlotLoads.groupReaders`／`installGroupedLoads`／`preheaderFor`），以及 `frame.params`（
  `SlotLoads.insertSlotLoads`：`SlotWrite`／`SlotAvailability` 模型，body／container／entry／
  cleanup_entry 四个锚点）。`value_container` 的 `.stack` 同 body 共同锚点走 `placeSlotReads`；其
  `.frame` 档仍走 `placeReads`。`alloc` 的用户 load 走 `BodyPrologue.forwardAllocLoads` 的窄
  store-load 转发，不经过组表。
- 用户确认的目标是：**动态执行次数优先，live range 次之**；`preheader` 是允许用 live
  range 换动态次数的例外。下面的“候选修法”按这个目标写，是否采纳仍待逐条讨论。
- `param-load` 现在覆盖参数的全部 reader（含 cleanup），container 的读回 load 与 `alloc` 的用户
  load 不在事件口径内；两者的 load 数由 pre-opt IR 门钉住（`zfn-container-load`／`alloc-load`），
  事件化仍单独记在最后一节。
- 特别标记的一处：`.frame` container 的 per-reader（live range 最短、load 数最多）；对应条目在下面。

### 发布档零宽 loop-switch fold 与发射后边集断言（编译器 ICE）

- **现状**：`-OReleaseFast` 与 `-OReleaseSmall` 下，`tests/zst-loop-switch-one-enum.zig`、
  `zst-loop-switch-one-enum-suspend.zig`、`zst-loop-switch-u0-range.zig` 在 lowering 阶段触发
  `EmittedBody.assertGraphEdges` 的 ICE：
  `the graph derives an edge the emitted body never performs: from_tag=loop_switch_br to_tag=dbg_stmt`
  （ReleaseSmall 下 `to_tag` 是 `z_yield`／`load`）。Debug 与 ReleaseSafe 全绿。复现：
  `ZIG_CO_ZFLAGS='-OReleaseFast' ./work/run-tests.sh zst-loop-switch`（单独
  `./zig build-exe -OReleaseFast -fno-emit-bin tests/zst-loop-switch-one-enum.zig` 也复现）；
  该批量 unit 在发布档下整 unit 记 CRASH，所以这两个模式的全量矩阵当前不可报绿。
- **机理**（实测：Debug／ReleaseSafe 的 `loop_switch_br` `else_body_len=3`，ReleaseFast／Small 为 `0`）：
  1. Sema 对**没有 else prong 的穷尽 switch** 写
     `else_body = if (else_prong.body.len != 0 or case_block.wantSafety()) … else &.{}`：关安全检查时
     else 体为空，开时是 `dbg_stmt` + `corruptSwitch` panic 三条。
  2. `SuspensionGraph` 的 `.switch_br`／`.loop_switch_br` 臂对每个 case 体与 else 体各派生一条边；
     `containerEntry` 对空体落到 `fallThrough`（父体的下一个成员）。这对**能落到 else** 的 switch 正确。
  3. `Emitter.emitSwitch` 的零宽 fold 只发一条 `z_br` 到「第一个带 item／range 的 case」；空 else 体
     仍被发射成死块（label + 无 origin 的 `z_br` 到 join），发射体里没有任何 transfer 对应 graph 的
     switch→fallThrough 边。
  4. `EmittedBody.checkDerived` 的「目标块不可达就豁免」按**压缩后**的落点判断；空 else 体没有自己的
     run，压缩穿过它落到 join 的第一个 attributed 指令（可达块），豁免不触发 ⇒ ICE。安全检查开时
     else 体非空，其首成员在 else 体自己的块里、而该块被 fold 跳过（不可达）⇒ 豁免成立，所以只有
     发布档现形。
- **根因**：`assertGraphEdges` 的判词「recording 与 emitter 按 tag 下降，没有输入能让两者分歧」对
  **零宽 switch 的 fold** 不成立——fold 是 case 列表的语义省略，graph 没有建模；else 体为空时
  `containerEntry` 把它折成 fall-through，又让「不可达」豁免失去落点。
- **修法方向**：把 fold 判定收成一份（`AirView`），`Emitter.emitSwitch` 与 `SuspensionGraph` 的 switch
  臂共用；fold 生效时 graph 只派生被选中那一个 case 的边，不派生 else 与其余 case。这样 graph 描述的
  就是可执行控制流，`checkDerived` 的严格断言恢复为真，placement 也不再保留不可达 prong 的保守边。
- **验收与钉子**：三个用例在 Debug／ReleaseSafe／ReleaseFast／ReleaseSmall 下都编过；结构门全绿；
  需要一条发布档的自动面（现在 `gates.sh` 与矩阵默认只跑 Debug，这个类别只能靠人记得复跑）。

### preheader 之后的二次收口

- **现状**：分组先生成组，再把每组锚点移到容器 preheader，移完不再回头看新锚点能否覆盖后面的组。
  参数在两个顺序循环各读一次时，每个容器各一条 preheader load；`call-result` 的 `.stack` 在两个顺序
  循环各读一次时也一样。两个循环都无条件进入时，第一条 preheader 已经支配第二个循环，一条 load 就能
  服务两处；当前要两条。
- **机理**：`insertSlotLoads` 与 `groupReaders` 都是“先按 reader 建组、再 `preheaderFor`”，
  没有 fixpoint。`anchorDominatesReader` 只用来给 reader 找已有组，不用来给“已移动的组”重新分组。
- **候选修法**：`preheaderFor` 之后按最终锚点再跑一次合并：对每个组，若前面某组的最终锚点支配它的
  全部成员，且 `anchorReachesInSegment` 成立，则并入前一组。只允许前向合并；第一个容器可能被跳过时
  （条件循环、`break` 在容器前），支配证明不成立，保持分开。
- **验收与钉子**：形状“两个无条件顺序循环，各读同一个值一次”；pre-opt IR 只允许第一条 preheader
  load，第二条循环复用。参数与 `call-result` `.stack` 各需要一个 pin；同时保留“第一个循环可跳过”
  的反例，证明不会被错误合并。这是对 `maintenance.md` §1.2.8／§1.2.9 现行分组规则的扩展，落地时
  同一批更新两节的规则与 `param-load`／三个 load 门的落点断言。语义钉子已转正：
  `tests/zfn-param-two-loops.zig`、`tests/zfn-call-result-load-two-loops.zig`；load 数钉待实现时补。
- **live range 代价**：load 从第一个容器活到第二个循环末尾；这是 preheader 例外的延伸，动态次数下降，
  live range 变长。

### 非 reader 锚点：交付续点与服务分支

- **现状**：`SpliceTables.LoadsBefore` 的落点目前只有 reader、cleanup body 首成员、容器 preheader
  三种；交付续点与服务分支不在其中。交付类来源（`.stack` call result、`yield_direct` 的 payload）在
  交付续点后若有多个组，只能每组从自己的 reader 起一条；`groupByBody` 也不会用交付续点或分支指令当
  锚点。效果：
  - `.stack` call result 在两个顺序循环各读一次：两个 preheader load；压在调用续点后的第一条 load
    就能服务两者。
  - 同一个 spilled register value 在一个 `if` 臂内读一次、在 join 之后必读一次：taken 路径两条
    load；压在 `cond_br` 之前的一条就能服务两者，not-taken 路径次数不变。
- **机理**：`groupByBody` 的 anchor 只来自 reader；`preheaderFor` 只把组移到容器。`cond_br` 的
  owner、`zcall`/`@yield` 的 continuation 位置都在 body tree／emission order 里，但放置规则没有把它
  当作可注册的锚点。分支形状与 `closed-issues.md` 的“兄弟臂”不同：兄弟臂互斥，当前 per-arm 在动态
  次数上已经最优；这里是“条件臂 + join 后必执行 reader”，合并不会让任何路径变差。
- **候选修法**：增加“交付续点”和“服务分支”两类非 reader 锚点。交付续点要有“至少一个 reader 被它
  支配”的证明；分支点要有“该分支支配臂内 reader 与 join reader”的证明。两者都必须保留
  `anchorReachesInSegment`（锚点到每个组员无挂起点），并且对“没有 reader 的路径”说明代价：交付续点
  可能比 reader 锚点更投机，除非像本形状一样能证明 join／后续路径必读。
- **验收与钉子**：两个形状各一个 pin：`.stack` 两循环只允许一条续点 load；`if` 臂 + join 只允许一条
  分支前 load。`register-value-load`／`call-result-load` 的 `anchor_kind` 是闭集，新增锚点要同步
  `check-log-schema.py`、`failure-handling.md` 与对应门；`SpliceTables.LoadsBefore` 的落点注释也要改。
  语义钉子已转正：`tests/zfn-call-result-load-two-loops.zig`（续点）、
  `tests/zfn-register-value-load-branch-merge.zig`（分支点）；load 数钉待实现时补。
  分支锚点是对 `closed-issues.md`“分支汇合处的共同支配点（帧槽 load 的规则 C）”的补充：该行已判定
  “两臂互斥”不合并，本条是“条件臂 + join 后必执行 reader”的不同形状，不按那一行直接关闭。
- **live range 代价**：交付续点 load 从续点活到最后一个 reader，分支点 load 从分支活到 join；动态次数
  下降，live range 变长。是否采纳取决于“这条路径必读”的证明强度，不能只按静态条数合并。

### 通用 entry 与 cleanup_entry 锚点

- **现状**：params 的 entry fallback 与 cleanup entry 是 `insertSlotLoads` 的两个锚点；
  `SpliceTables.LoadsBefore` 已经能登记 cleanup body 首成员，但只有 params 使用；`LoadAnchorKind`
  已有 `entry`／`cleanup_entry`（目前由 params 产出），其余来源还没有自己的可用性证明。
- **机理**：这两个锚点不是“params 专属”，而是两个通用位置加源侧可用性证明：
  - `entry`：存储在每个 drive 的 body 入口都已持有该值，且 body 不重写它。params 由调用者在首驱前写槽，
    满足；spill／container／alloc 的写在 body 内，call result 在调用之后，resume payload 只在对应
    yield 的 drive 有效，都不能无条件使用。
  - `cleanup_entry`：存储在该 cleanup body 的 cancel 路径上已持有该值。params 无条件满足；其他单写槽
    只有在“写点支配 owning zcall site”时才安全（spill 的 store、call result 的交付等）。cleanup body
    是每个 zcall site 的 live-defer clone；defer/errdefer body 不能含 `zcall`／`@yield`，所以被 live
    defer 捕获的值在 defer 之前完成；单写点来源通常可用“写点支配 owning zcall”证明，container 按
    投递点／汇合点证明——params 只是写点在首驱前的特例。
    真正不能直接用的是在 cleanup 体内写的 value container／alloc（写点在入口之后）和多 store 的 alloc；
    resume value 的 cleanup reader 因 zfn 不能混用 `zcall` 与 `@yield` 而不可构造。
- **当前阻塞**：`SuspensionGraph` 故意没有 cancel arm → cleanup body 的边，`anchorDominatesReader` 对
  cleanup reader 也按 `sameCleanupDomain` 拒绝；所以现有分组不能把 cleanup reader 并进写点所在的组，
  `preheaderFor` 又直接拒绝 cleanup。`LoadsBefore` 的 cleanup 首成员机制本身通用，缺的是收集
  cleanup reader，以及一条“写点支配 owning zcall site”的独立可用性查询——不是把 cleanup 边加进
  共享图。
- **候选修法**：把 `entry`／`cleanup_entry` 作为通用 anchor kind：
  - `entry` 的 load 不进 `LoadsBefore`（没有锚点指令），进 prologue material list；源提供
    `available_at_entry` 谓词，params 恒真。`entry` load 已存在时，cleanup_entry 组可以直接复用它
    （见 `maintenance.md` §1.2.8 的 cleanup 复用规则）。
  - `cleanup_entry` 的 load 仍注册在 cleanup body 首成员；源提供 `available_at_cleanup` 谓词。对单写
    槽可先用现有 body-tree 支配：`anchorDominatesReader(def/store, owning zcall)` 成立即可；失败则保持
    per-reader。call result／container／alloc 需要额外的“调用完成／投递执行／用户 store”证明，先不纳入。
  - 不要先造完整 overlay 图；先做“单写槽的写点支配 owning zcall”这一窄查询，能覆盖 spill 与 resume
    save 的常见形状。若窄查询不够，再按“cleanup body 的帧槽 reader 共享”条的 overlay 方案评估。
- **验收与钉子**：正例：spill def（单 store）在 owning zcall 之前且支配它，cleanup reader 读该槽 →
  cleanup entry 一条 load；params 的 cleanup 放置不变。反例：def 在未取的 if 臂内、或 def 在 zcall 之后
  → 仍 per-reader。resume save 在 zcall 之前的同形各一条。门要同时读 IR 与 load 事件；cleanup 事件的
  `body_id`／`first_inst` 仍要能对账。
- **边界**：这会把 `param-cleanup-load` 的“params 专用”语义推广成通用 cleanup anchor，但**不是**说
  所有 slot 都能无条件落到 cleanup entry；可用性证明仍是每个来源自己的责任。`entry` 同理：只有证明
  “每个 drive 入口已初始化且不被重写”的来源才能用。

### cleanup body 的帧槽 reader 共享

- **现状**：cleanup body 里的 `register_value`／`call_result` reader 仍按 per-reader 铺 load
  （`register-value-load`／`call-result-load` 报 `def_reader`／`continuation` 与多 load）；
  `value_container` 的读回本来就没有 load 事件，`.stack` 同 body 的普通 reader 已按共同锚点共享，
  但 cleanup body 里的 reader 仍走 per-reader（`placeSlotReads` 拒绝 cleanup）。params 已经由
  `insertSlotLoads` 复用 entry load 或按 cleanup body 首成员共享一条。`SpliceTables.LoadsBefore` 的
  “首成员锚点”机制本身对任何 slot 都
  可用；差别不在 cleanup body，而在**写点是否一定在 cleanup entry 之前发生**。
- **机理**：cleanup body 由 cancel arm 进入，不在共享图里；`SuspensionGraph` 故意没有 cancel 边，
  `anchorDominatesReader` 对 cleanup reader 按 `sameCleanupDomain` 拒绝，`preheaderFor` 也直接拒绝
  cleanup。于是现有分组不能把 cleanup reader 并进写点所在的组，只能 per-reader。这个限制是**证明与
  收集**的限制，不是“值可能未写”：defer/errdefer body 不能含 `zcall`／`@yield`
  （`rej-defer-zcall`／`rej-defer-suspend`），被 live defer 捕获的寄存器值、call result、value
  container 和 param 都在 defer 声明之前完成；params 只是写点在首驱前的特例。真正不能直接用
  cleanup entry 的是在 cleanup 体内写的 value container／alloc（写点在入口之后）与 alloc 的多
  store；它们本来也不属于单写槽。resume value 的 cleanup reader 因 zfn 不能混用 `zcall` 与
  `@yield` 而不可构造。
- **候选修法**：沿用 `insertSlotLoads` 的 `partitionReaders`／`EmissionOrder.cleanupOwner`／
  `EmissionOrder.firstMember` 收集，把 cleanup body 的 reader 按 body 分组，每条 load 注册在首成员；
  可用性由源提供：
  - `register_value`：单 store，要求 `anchorDominatesReader(def/store, owning zcall)`；
  - `call_result`：要求结果在 owning zcall 之前已交付（早于 defer 的已完成调用），且槽未被重写；
  - `value_container`：按投递点／汇合点证明，不能跨过 cleanup 体内的投递；
  - `alloc`：多 store，先不纳入；需要 store-load forwarding／reaching-definition 分析。
  不需要先造整张 overlay；先用普通域的 `anchorDominatesReader` 回答“写点支配 owning zcall”。注意
  cleanup 的 cancel 克隆与 normal-exit 克隆是两个不同的读组：cleanup entry load 只服务前者，后者
  按普通 body 分组，不能混在一起。
- **验收与钉子**：正例：`const v = k *% 3; defer g +%= v; _ = zcall leaf();` 取消时 cleanup reader
  一条 load；早于 defer 的 call result 与 block result 各一条。反例：`value_container`／`alloc` 在
  cleanup body 内写点之后读，仍保持 per-reader；多 store alloc 不共享；normal-exit 克隆的 reader
  不得被 key 到 cleanup entry。门要同时读 pre-opt IR 与 load 事件，cleanup 事件的 `body_id`／
  `first_inst` 仍要能对账。语义钉子已转正：`tests/cancel-cleanup-spill-read.zig`、
  `tests/cancel-cleanup-call-result-read.zig`、`tests/cancel-cleanup-value-container-read.zig`、
  `tests/cancel-cleanup-alloc-read.zig`；load 数钉待实现时补。
- **边界**：这是从 `closed-issues.md` 移入的条目；旧判词“需要第二张控制流图”只适用于把 cleanup
  读并入环／case 分组的情形。单写槽的 cleanup entry load 只需要普通域的写点支配查询；如果该查询
  足够，不必维护 overlay。`param-cleanup-load` 的 params 放置不变；后续把它推广成通用 cleanup
  anchor，再决定是否并入 `param-load` 事件。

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
- **裁定（用户裁定 2026-12-01）**：暂不实施；先按窄查询推进通用 `entry`／`cleanup_entry` 与 cleanup
  reader 共享。重开时按上面的待分析项逐条举证。

### 通用 load 引擎：单写槽的边界

- **目标**：对“可证明的单一写点 + 多个 reader”的槽，按组选择锚点；动态执行次数优先，同次数下
  live range 最短；`preheader` 是允许在零迭代/条件路径上多执行的例外。
- **引擎输入**：storage、writes、availability、同段可直接引用的 AIR 值（`Air.Inst.Ref`）、rewrite points。
  这里的“同段直接值”是 `Air.Inst.Ref`——要么指向 InternPool 的编译期常量，要么指向 AIR 指令结果；
  它只是 AIR 操作数的引用，没有 phi／重命名概念。写点不是单一 AIR 指令，或写点不唯一的来源，先不进
  这个引擎。
- **源分类**：

  | 来源 | 写点 | 单写？ | 同段直接值 | entry | cleanup_entry |
  |---|---|---|---|---|---|
  | user param | caller 首驱前 | 是 | 否（槽） | 是 | 是（无条件） |
  | register_value | def 处的 store | 是 | 是（def） | 否 | 是（捕获值；写点支配 owning zcall） |
  | resume frame | continuation 的 save store | 每次 resume 一次 | 是（save 的 payload load） | 否 | 不适用（zfn 不能混用 zcall 与 @yield） |
  | resume direct | driver 写 payload | 每次 resume dispatch 一次 | 否（payload 读） | 否（只对该 yield 的 drive 有效） | 不适用（同上） |
  | call_result `.stack`／`.frame` | callee 在 `ret` 写 | 每次调用一次 | 否 | 否 | 是（早于 defer 的已完成调用；写点支配 owning zcall） |
  | call_result `.direct`（loop-switch） | callee `ret` + 每次 `switch_dispatch` 重写 | **否** | 否 | 否 | 否 |
  | value_container | 投递 `br`／call-result 投递 | **每路径单写，多个静态投递点** | 一般否 | 否 | 是（捕获值；按投递点；cleanup 体内投递不可） |
  | alloc（单 store） | 用户 store | 是 | 否 | 否 | 否（直接 load 转发，不经引擎） |
  | alloc（多 store） | 用户 store，任意多个 | **否** | 否 | 否 | 否（多 store；cleanup 体内 store 也不可） |
  | loop-switch operand | head store + dispatch store | **否** | 否 | 否 | 否 |

- **不在单写引擎里的**：`value_container` 是“每路径单写、多个静态投递点”，要按投递点分组；
  `call_result` 的 `.direct` loop-switch 槽在环内被重写，不能提到环前；`alloc` 的单 store 形状已由
  `forwardAllocLoads` 做同段 load 转发，多 store 仍需要 reaching-definition／别名分析；loop-switch operand
  的 head load 是多写槽的当前值，不是单写槽的共享 load。
- **其他 load**：`TaskDrive`／`TaskHead` 的 state／entry／alloc_align／cancel load 是可变外部字段，
  每 drive 或每检查一次，不进这个引擎；delivery 目的地的 param 重读属于 param 源，只有 entry/prologue
  load 能可靠复用（body／preheader load 在 resume 驱动上可能没执行）；yield save 的 payload load 属于
  resume 源，可服务同段 reader；用户从 alloc、指针或 global 的 load 不是 pass 铺的，另算。
- **合法锚点**：direct（同段直接引用 `Air.Inst.Ref`）、reader、entry、cleanup_entry、preheader、continuation／delivery、
  branch。后两类要有“每个路径至少一个 reader”或“join 必读”的证明；只有 preheader 作为主动频率
  例外，entry 是 params 在无更晚锚点时的 fallback，不是无条件最优。
- **结论**：最小单写引擎覆盖 params、register_value、resume frame、call_result `.stack`／`.frame`；
  value_container 是“每路径单写”的扩展；`alloc` 的单 store 形状另走一条不共享、只前向替换的窄规则；
  其余来源先要有新的写点模型，不能按单一 def 硬套。

### value_container 的 `.frame` 档：同 body 共同锚点尾项

- **现状**：`.stack` 档已由 `SlotLoads.placeSlotReads` 按同 body 共同锚点共享；`.frame` 档仍走
  `placeReads`，每个 reader 一条 load。`SlotLayout` 选 `.frame` 只说明至少有一对投递／读跨挂起，
  不说明这些 reader 不能共享：frame 槽跨挂起仍然持有该值。
- **同 body 形状**：所有 reader 在同一个普通 body、所有投递在最早 reader 之前时，`.stack` 的位置
  条件同样成立；`groupByBody` 还会拒绝锚点到 reader 之间的挂起。这里不需要新的“最近投递”分析，
  缺的是一个 frame 形状的 pin 与 IR 门，确认 `SlotLayout` 真的选了 `.frame`、且该帧字段只铺一条
  load。建议在 `alloc` 之后先做这一半，范围与 `.stack` 尾项同量级。
- **跨 body／segment 形状**：每个 reader 只能由它之前最近一次投递的值服务；同一个 frame 槽在不同
  segment 可能是不同投递，不能简单把 load 提到共同 reader。这需要 segment-aware 的“每个 reader
  之前最近一次投递”证明，单列，等出现常态形状与配对读数再评估。
- **验收与钉子**：建议 pin `tests/zfn-value-container-frame-two-reads.zig`：block 投递 → `@yield`
  → 两个 reader；`value-container-placement` 必须是 `frame=1`，pre-opt IR 里该帧字段只允许一条
  load，load 的结果服务两个 reader；门 `zfn-container-load` 扩成两个形状。反例：reader 分处不同
  body／segment，或投递在锚点之后，保留 per-reader。
- **依赖与状态（用户确认 2026-12-01）**：不依赖 #8 的 alloc 转发，也不阻塞任何事项；`.frame` 现在
  仍 per-reader 是未共享，不是正确性缺口。先记录同 body 尾项；跨 body 只作为后续重开方向。

### load 计数口径：uses/loads 只覆盖三个来源

- **现状**：`perf-baseline.md` 的 `uses/loads` 来自 `register-value-load`、`resume-value-load`、
  `call-result-load` 与 `param-load` 四个事件。`value_container` 只有
  `value-container-placement`，`alloc` 只有 `alloc-placement`，两者都不数读回 load。后两者的 load 数
  现在由 pre-opt IR 门 `zfn-container-load`／`alloc-load` 固定；`uses/loads` 仍不能替代它们。
- **机理**：事件是按“承载放置规则的来源”加的，不是按“所有内存读”加的；`.params` body 分组与
  `placeReads` 的 per-reader load 都没有自己的计数行。这个缺口会让“共享发生了”与“共享漏了”在读数上
  不可区分。
- **候选修法**：要么扩事件（例如 `param-body-load`、`value-container-load`、`alloc-load`），要么提供
  一个读 pre-opt IR 的只读仪器／门，按帧字段与 alloca 统计 load 数与 reader 数。新增事件必须同步
  `check-log-schema.py`、`failure-handling.md` 的诊断行清单与对应门；仪器则按 `work/tools/instruments/`
  的口径落地。
- **验收与钉子**：同一个语料、同一组 unit 上，事件合计与 IR 统计逐项相等；至少覆盖本文件里参数 body、
  container、alloc 三类形状。没有这条之前，任何“load 已最优”的结论都只能引用 IR 取证，不能引用
  `uses/loads`。
- **裁定（用户裁定 2026-12-01）**：先做只读仪器（A），不先扩事件；仪器放
  `work/tools/instruments/` 并长期保留。`value_container`／`alloc` 的稳定口径在各自落地后，再评估
  是否升级为 `value-container-load`／`alloc-load` 事件。
- **落地（2026-12-01）**：`work/tools/instruments/slot-load-census.py` 已加入：按 `frame[N]`／
  `alloca` 统计 load、非 debug use、store 与 dead load，cast/GEP 跟随，无法归因的指针进 `other`。
  首轮三例 per-case pre run 验证了 alloc 的 alloca 2 条 load、参数 worker 的 `frame[2]` 1 条 entry
  load；`value_container` 的 alloca 在 `.stack` 共同锚点分组后由 2 条降为 1 条，`alloc` 的单 store
  pin 由 2 条降为 1 条，分别由 `zfn-container-load`／`alloc-load` 门钉住。事件化待稳定后再评估。

已排除、不列入本节的方向：`.direct` call result 的 loop-switch head load 不能替代 case body 的
reader load（head load 是调用前的 dispatch 操作数，不是刚写入槽的 call result）；兄弟臂 per-arm
在动态次数上已经最优。cleanup body 的帧槽 reader 共享已从 `closed-issues.md` 移入本节，见对应条目。

### zfn 运行时调试信息：断点和 bt 可用，参数/局部不可打印

- **顺序（用户裁定 2026-12-01）**：最后做；先完成 load 主线。
- **现状（控制流）**：lowered zfn 的 DWARF 有 `DW_TAG_subprogram` 与完整行表，`b <zfn>`、
  `b file:line`、跨 `@yield` 的续点断点都能命中；一次 drive 内的 `bt` 是正常正向链
  （`leaf <- compositor <- root <- driver/main`）。`@spawn` 首驱是直接调用；
  `@resume`/`@cancel` 只在 root 处经 `t.entry` 做一次间接调用；`zcall` 是直接调用。
  gdb 实测在 leaf 的局部行断下得到 `#0 leaf`、`#1 mid`、`#2 main`，
  resume 后在 leaf 续点再断仍是同一条链。注意 `b <zfn>` 落在函数入口：每次 drive 重新进入该
  zfn 都会命中，不是每次逻辑调用一次；实测断在 leaf 入口时，初始 spawn 与下一次 `@resume`
  各命中一次。
- **现状（单步与行表）**：`finish` 在 `@yield` 上返回的是 `DriveStatus.yielded`，不是函数完成；
  `next`/`step` 跨挂起点时可能先停在 yielded-return 路径或驱动侧，源行看起来会跳回/跳前。
  `disassemble /m` 的块按发射序排列，行号不保证源码顺序（实测 `return` 块排在 `var` 块之前）；
  dispatch、zcall setup、cancel guard 没有自己的源码行，会继承最近的 `dbg_stmt`。控制流正确，
  但停点不能按普通 fn 的单步直觉解释。
- **现状（数据面）**：`info args` 报 `No arguments`，`info locals` 报 `No locals`，
  `p <param>`／`p <local>` 报 `No symbol`。三处原因：
  1. `Emitter.emitBody` 对 `.dbg_var_val`／`.dbg_var_ptr`／`.dbg_arg_inline` 全部不发射，只保留
     `.dbg_stmt`／`.dbg_empty_stmt`；lowered body 因此只有行表，没有 `DILocalVariable`
     （`src/z_lowering/Emitter.zig`）。
  2. zfn 用户参数不在机器签名里，`airArg` 对 user arg 在 `debugParameter` 之前返回 `undef`；
     hidden `(task, frame, result)` 也无名并被 backend 跳过（`src/codegen/llvm.zig` 的 `airArg`）。
  3. `frame` 是堆上匿名 tuple，参数/局部在 `frame.params`／`frame.locals`，`frame` 参数本身是
     擦除的 `*anyopaque`；没有字段名与 `DW_AT_location`。`FrameLayout` 的
     `pc`/`params`/`locals`/`child` 只存在于 pass 内部。同一原因也覆盖 zfn 内被 inline 的普通
     函数：`dbg_inline_block` 仍发射，但 `dbg_arg_inline` 被丢，内联参数同样没有名字。
- **现状（挂起）**：挂起后没有原生栈，`bt` 看不到 parked task；在普通调用者里 `p *task` 可读 head
  （`state`、`alloc_align`、`alloc_size`、`entry`、`canceling`），但在 zfn 内 `p task` 失败
  （hidden 参数无名）。帧内数据确实在 `task + alignForward(@sizeOf(@Task()), alloc_align)` 之后；
  手工按偏移能读出 `pc`、参数与 locals，但没有符号名与类型。
- **现状（多任务与路径）**：编译器和运行期没有 task 注册表；`info threads` 只有 OS 线程，
  parked task 不在任何原生栈里，`bt` 只显示当前 drive。同一线程可有多个 task，同一 task 的不同
  drive 可以在不同线程执行，所以线程也不是 task 身份；嵌套 `@spawn` 的首次 drive 会把子 task 链
  叠在父 task 链上面，没有 task 边界帧。defer/errdefer cleanup 与 cancel arm 被扁平进同一个
  lowered 函数，断在 cleanup 里 `bt` 也不能区分正常 return、cancel 回卷还是错误路径。
- **机理**：`zcall` 直接调用与挂起逐级 `return` 是 `bt` 正常的原因；drop `dbg_var_*` 是为了避免
  扁平化后记录悬挂在已删/已搬的指令上，但当前把所有变量记录都丢掉，超出 hidden triple 的范围。
  `check-zfn-hidden-debug.py` 现在把 lowered zfn body 钉成“完全没有 debug intrinsic/record”，
  它的标题只写 hidden triple，断言范围比标题大；修复前先确认这条门防的是哪一件事。
- **候选修法**：
  1. 保留仍存活的 `dbg_var_*`；对 promoted 到 frame 的本地，把记录的操作数改指帧槽指针，或用
     基于 hidden `frame` 指针的 DWARF location expression 表达槽地址；对 stack local 保留原 alloca。
  2. 为用户参数合成 `DILocalVariable`，位置指向 `frame.params[i]`；参数首入后不可变，也可以在
     Debug 下保留一份 entry 的 alloca 拷贝，但要保证每次 drive 重入时刷新。
  3. 把 `task`／`frame` 作为人工命名变量暴露（或提供 `ztask frame` 调试助手），并给帧一个具名
     调试类型，至少能 `p frame->pc`／`p frame->params`；挂起任务靠 task 指针与帧偏移检查，
     不承诺恢复成栈帧。
  4. 重新划门：hidden triple 的“无 debug home”与“用户变量无 debug info”分开；保留 control
     函数（普通 fn 的命名参数）作为不回归的对照。
  5. 给合成块一个稳定的源码归属或显式的人工标记，并把入口断点、续点断点、`finish` 的
     `yielded` 语义写进调试说明；至少让用户能区分“首次进入”和“resume 重入”。
- **验收与钉子**：一个带参数、`var`、`const`、跨 `@yield` 的 zfn，在 gdb/lldb 下断在 yield 前后，
  `info args`/`info locals`/`p` 都要给出源码名和值；`bt` 链保持 `leaf <- compositor <- root <- driver`；
  同一文件的普通 fn 仍能 `p` 参数（对照）。若用 IR 门，pre-opt IR 中这些变量要有对应的 debug
  record，而不是只断“没有 record”。挂起态至少提供一种可重复的读取方式（task 指针 + 帧版式），
  但测试不能要求 `bt` 显示 parked task。
- **边界**：这是 debug-info 生成问题，不是 zfn ABI 或运行时语义问题；优化构建的
  inline/optimized-out 变量按普通 fn 的规则处理，不作为门的对象。没有源码变量名时，`watch`/
  `set var` 对 zfn 局部不可用；经调试器直接调用 lowered zfn 或 `t.entry` 会绕过 drive/状态机，
  属于 UB。改 `check-zfn-hidden-debug.py` 和任何“无 record”断言属于测试口径变更，落地前需要
  用户确认。

### 命名一致性：def／use／user、load／read／reader、place／placement

- **背景（2026-12-01 只读审查）**：对 `src/z_lowering/**` 做了
  `def|use|user|load|read|readers|place|placement` 全量 grep，逐处核对 `conventions.md` §8、
  `glossary.md` 与 `failure-handling.md` 的日志字段约定。完整概念表、逐处证据与“保留项”在
  `docs/discussions/2026-12-01-naming-review-def-use-read-place.md`；本节只留当前 open 的改名项、
  判据、背景与验收。
- **为何先记录不改**：审查期间另有 session 在改 `BodyPrologue.zig`／`SlotLoads.zig`（容器读回
  共享），且这些改名会扫到日志/门/工具与讨论档；等那批落定后按 `conventions.md` §8.10 成批做，
  避免同一文件两个 rename 交错。
- **总判据**：每个改名都要回答“读者现在会误读成什么？改名后误读为什么消失？”（§8.9）。纯改名按
  §8.10 收口只跑 `work/build.sh` + keyword 抽样测试，不跑单测、四套矩阵与 `gates.sh`；只有改名之外
  还动语义、发射序、日志 key 或诊断文本时才按常规四条水线全跑。

**主要发现（按误读风险排序）**：

1. `user_params` → `user_param_insts`。`TaskHead.ZFnParams.user_param_insts` 是 callee 侧 `.arg`
   序列的规范名；同一列表在 `SlotLayout.SlotLayoutInputs.user_params`、
   `Delivery.StoreDeliveryAdmission.user_params` 及 `settleStoreDeliveries`／
   `compileStoreDestination`／`paramSlotField` 等处叫 `user_params`（2026-12-01 快照 22 行、3 文件）。
   误读：读者会以为 `user_params` 是类型表/逻辑参数表，`user_param_insts` 才是 `.arg` 指令表；
   `paramSlotField(user_params, arg_inst)` 尤其像“按参数类型列表查槽”。`conventions.md` §8.1 已写明
   callee 侧的 `.arg` 序列叫 `user_param_insts`。无日志 key、无文档引用，纯改名。
2. `ResultConsumer`／`resultConsumerOf` → `ResultReader`／`resultReaderOf`。`PlanTables.zig` 用
   `ResultConsumer` 分类读调用结果的指令（`container`／`ret`／`store`／`dispatch`）；`Delivery`、
   `SlotLayout`、`PlacementAudit`、`Emitter` 的注释把同一角色叫 consumer，而同一段文字的另一半叫
   reader：`PlacementAudit` 的 “direct is the consumer's own location ... so the reader loads ...”、
   `Emitter` 的 “The flag's only reader ... A store for it would have no consumer”、`PlanTables` 的
   “`delivery_uses` counts consumers ... `all_reads` counts every laid-down reader”。
   误读：consumer 与 reader 看起来像两个角色（如 Sema/工具是 consumer、AIR 指令是 reader），新增
   读形状时容易只改一张表；`glossary.md` 的 reader 行明确把“代码里把 reader 另叫 `consumer` 一套”
   列为禁止拼法。只改 AIR 读角色；`FrameLayout`、`FlatPlan` 等处的 “consumer” 指表/API 消费者，保留。
   测试名 “result consumer mapping stays closed under AIR tags” 同批改 reader。讨论档
   `2026-11-23-z-lowering-architecture.md` 的 `ResultConsumer`/`resultConsumerOf` 行同步。
3. `Emitter.appendWithReads` → `appendWithLoads`。它调 `emitLoadsFor(inst)`，把
   `SpliceTables.LoadsBefore` 里登记给 `inst` 的 load 追加到 `emitted_body`，再追加 `inst`；
   同一函数对的另一半叫 `emitLoadsFor`，表叫 `loads_before`，函数名却说 reads。
   误读：读者会以为它追加 reader 指令或读事件，实际追加 load；`conventions.md` §8.1 的 load 行明确
   禁止“用 `read` 指 load 指令”。`Emitter.zig` 4 处，纯改名。
4. `SuspensionGraph`／`AllocStorage`／`EmittedBody` 的 `use`／`use_inst` 参数 → `user`。
   `classifySuspendCrossing(pos_of, def, use)`、`classifyCrossing(pos_of, def, use)`、
   `crossesSuspend(pos_of, def, use)`、`liveAcrossSuspend(..., anchor, use_inst)`、
   `AllocStorage.Flow.noteCrossesSuspend(use_inst)`、`EmittedBody.assertLaidDownStackUse(...,
   operand, use)`／`assertAppendedStackUse(..., operand, use)` 的参数类型都是 `Air.Inst.Index`，
   装的是持有该 use 的指令。同一批数据流代码在别处叫 `user`：`UsersIndex.add(def, user)`、
   `Operands.walk(walker, user, ctx)`、`Flow.classify(tracked, user)`、`SpillAnalysis` 的
   `user_cursor`／`user`。`failure-handling.md` 也写明“代码和注释里的 `user` 仍表示 AIR 使用指令，
   不进入日志字段”。误读：`use` 在 glossary 里是操作数出现，不是指令；`liveAcrossSuspend` 的 doc
   说 “`use_inst` is the read”，但 `AllocStorage` 把 store 也走这条查询（`UseRole.access` 含
   `.store`），store 不是 read。代码参数/局部量改 `user`；日志 key `use_inst`／`use_tag`／`use_pos`
   不动（`failure-handling.md` 已把 `def`/`use` 定为日志字段词）；`classifyReadToRead`／
   `isSameSegment` 的 `a`／`b` 两侧都是 read，保持；`use_node` 是图节点，保持。
5. `SlotLayout.valueContainerStaysInSegment` 的局部量 `reads` → `readers`。它收集的是容器值的
   reader 指令（`emission_order.users.cursor` 过滤后），文件其余地方、`SlotLoads`、`BodyPrologue`
   都叫 `readers`；循环变量还叫 `read`，强化第二拼法。误读：`reads` 像读事件/读结果的列表，实际
   元素是指令索引。一个函数内 6 行，纯改名。
6. `RefReader`／`RefRewriter` 的类型名与局部量：见下面的专段（需要决定）。
7. `SlotLoads.insertSlotLoads` 的 `slot` 参数 → `spec`；`SlotReadSummary` 的 “read insertion” →
   “load insertion”；局部量 `insertion` → `outcome`。`SlotReadSpec` 的字段是
   `def`／`ty`／`ptr`／`write`／`availability`／`unshared`，是“一个来源的存储与可用性描述”，不是
   存储槽号；`conventions.md` §8.3 的 `_slot` 专指帧/存储槽。误读：`insertSlotLoads(slot:
   SlotReadSpec, ...)` 让调用者以为传的是槽号或 `u32`；`read insertion` 让读者以为插入 read 而不是
   load；`const insertion = try engine.insertSlotLoads(...)` 把 summary 叫成“插入动作”。
   `SlotReadSpec`／`SlotReadSummary` 类型名可暂留；若一并改，建议 `SlotSource`／
   `SlotLoadOutcome`，但 `SlotSource` 与 `FrameSlotSource` 有新碰撞风险，需再评估。
8. `BodyPipeline.lowerZTaskInst` 的 `task_defs` → `task_insts`。它用
   `collectTaggedMembers(..., .z_task, ...)` 收集的是 `.z_task` 指令，循环变量也是 `inst`；同类列表
   叫 `alloc_insts`、`ret_ptr_insts`。误读：在 z 方言里 “task 定义” 很容易读成 `@spawn` 的 root zfn
   或 task 声明，而不是 `@task()` 对应的 `.z_task` 指令。`spill_defs` 保持（那里确实是值定义）。
9. `place*` 家族：见下面的专段（需要决定拆法）。
10. 计数命名：`LoadSummary.uses`／`loads`、`PlanTables.delivery_uses`／`all_reads` 都是计数却没有
    `_count`；`BodyPipeline.splitBodyParams` 的 `user_count` 是“用户参数个数”，而 `user` 在本 pass
    别处指 AIR 使用指令。误读：`uses` 在 glossary 的 def/use/user 行是操作数出现次数，但日志 `uses`
    数的是 reader：users index 对一条指令内重复的同一个 def 只记一个 user（`EmissionOrder.build` 的
    去重），所以 `x + x` 是 1 个 reader、2 次操作数出现，`register-value-load: uses=...` 报 1。
    `failure-handling.md` 已说明 “`uses` 是被这个槽服务的 reader 数”，但 glossary 的两行没有互相
    指认。日志 key `uses`／`loads` 保持（measurement contract；门依赖它），源码字段/局部量按 §8.3
    用 `_count`：`LoadSummary.use_count`／`load_count`、`PlanTables.delivery_reader_count`／
    `all_reader_count`；`user_count` → `user_param_count`（`Sema.zig` 已有同拼法）。glossary 的
    def/use/user 行或 reader 行补一句“日志 `uses` 数 reader（每个 user 一次），不是操作数出现次数；
    `x+x` 的 `uses` 是 1”。
11. 小项：`UsersIndex` 的 `index`／`def_index` 两种拼法 → `def_idx`（`SuspensionGraph` 测试的
    `def_index` 循环变量同）；`docs/discussions/2026-11-28-frame-slot-load-sharing.md` 的
    `per-user load` → `per-reader load`，`docs/closed-issues.md` 的 `per-user` 同；`SlotLoads` 模块
    doc “which uses are readers” → “which users are readers”。

**`RefReader`／`RefRewriter` 的类型名与局部量（需要决定）**

- **现状**：`Operands.zig` 的 `OperandWalker(access)` 用 `access` 的 `read_only`／`writable`
  参数化：`RefRewriter = OperandWalker(.writable)` 供 `.replace`；`RefReader =
  OperandWalker(.read_only)` 供 `.find`／`.check`／`.collect`。
- **为何冲突**：glossary 的 `reader` 是“读位置上的 user”，是 AIR 指令角色；`RefReader` 是操作数
  走查器，是编译期工具。局部量 `reader` 在 `BodyPipeline.zig`／`BodyPrologue.zig` 指走查器，在
  `BodyPrologue` 同一文件又指 AIR reader（`refuseSpillRewrite(reader: Air.Inst.Index, ...)`、
  `for (readers.items) |reader|`）；其余 6 个文件反而把同类型局部量叫 `walker`。
- **建议映射**：`Operands.RefReader` → `Operands.ReadOnlyWalker`，`Operands.RefRewriter` →
  `Operands.WritableWalker`；局部量：read-only 用 `walker`，同一函数两个都有时 `walker`／
  `rewriter`，不保留 `reader`。理由：`ReadOnlyWalker`／`WritableWalker` 直接对应 `access` 的
  `read_only`／`writable`，且在 `Operands.` 限定下不会只像“读 ref 的东西”；`RefReader` 的 `Ref`
  限定不足以盖过 glossary 的 reader。
- **备选与反例**：只改局部量、类型名保留（成本最低，但 `grep RefReader`、import alias 与讨论档仍与
  reader 角色混）；或 `RefWalker`／`RefRewriter`（保留 Ref，但 `RefWalker` 不说明只读）；不推荐
  `RefFinder`（read-only 还做 check/collect，finder 太窄）。
- **影响面**：`Operands.zig` 两个 alias；`AirChecks`／`AllocStorage`／`BodyPipeline`／
  `BodyPrologue`／`EmissionOrder`／`EmittedBody`／`SlotLayout` 的 `const ... = Operands....` alias
  与约 30 处局部量；讨论档 `2026-11-23-z-lowering-architecture.md` 的 `RefReader`／`RefRewriter` 行；
  `glossary.md` 的 reader 行补一句“`RefReader` 是只读操作数走查器，不是本行的 reader；走查器局部量叫
  `walker`”。用 `rename-identifiers.py` 逐文件改，`--verify-sweep` 证明旧名消失；纯改名按 §8.10 收口。

**`place*` 家族（需要决定拆法）**

- **现状（两阶段）**：放置决定在 `SlotLayout.init`：`placeLoopSwitchOperands`／
  `placeValueContainers`／`placeCallResults`／`placeResumeValues`／`placeSpilledValues`，选
  direct/stack/frame 并填表。读服务在 `BodyPrologue`／`SlotLoads`：`placeContainerReads`／
  `placeCallResultReads`／`placeYieldReads`／`placeDirectYieldReads`／`placeGroupedYieldReads`／
  `placeZeroWidthReads`／`placeReads`（per-reader 回退；审查期间另有 `placeSlotReads` 分组路径）。
  它们把每个 reader 接到它该读的值：铺 load，或（zero-width）重定向到类型唯一值。
- **误读**：`placeCallResults` 与 `placeCallResultReads` 是最小对照：前者决定结果放哪，后者铺读回
  load；读者可能把后者当成“给结果选放置”，或把前者当成“插入结果投递”。`placeValueContainers` 与
  `placeContainerReads` 同理。glossary 已把 `placement`（放哪）与 `insertion`（load 插哪）分开，
  `place` 的名词义是地址表达式；`place*` 的动词义没有写进 §8.4 的动词表。
- **建议（干净拆法）**：阶段 A 保留 `place<值>`：`placeCallResults`／`placeResumeValues`／
  `placeSpilledValues`／`placeValueContainers`／`placeLoopSwitchOperands`。阶段 B 统一
  `serve<reader>Reads`：`placeReads`→`serveReads`，`placeSlotReads`→`serveSlotReads`，
  `placeContainerReads`→`serveContainerReads`，`placeCallResultReads`→`serveCallResultReads`，
  `placeYieldReads`→`serveYieldReads`，`placeDirectYieldReads`→`serveDirectYieldReads`，
  `placeGroupedYieldReads`→`serveGroupedYieldReads`，`placeZeroWidthReads`→`serveZeroWidthReads`。
  选 `serve` 的理由：glossary/failure-handling 已用“一条 load 服务多个 reader”；函数的产出是“每个
  reader 名字对上值”，不一定是插入一条 load（zero-width 没有 load），所以 `insert*Loads` 不能做
  统一替换；`serve*Reads` 与阶段 A 的 `place*Values` 不再是最小对照。
- **引擎/实现层**：`insertSlotLoads` 保留（glossary 的共享插入）；`installGroupedLoads` 是同一动作
  的第三个动词，落地时一并评估 `insertGroupedLoads` 或保留，不与阶段 B 混名。
- **规范与影响面**：`conventions.md` §8.4 增加一行/一句：`place<值>` = 决定并记录放置；
  `serve<reader>Reads` = 把读接到值上（load 或零宽单值）。`glossary.md` 的 load insertion 行把
  `placeReads` 改为 `serveReads`；`maintenance.md`、`closed-issues.md`、`open-issues.md`、讨论档同批
  扫旧名。源码 `SlotLayout.zig`／`BodyPrologue.zig`／`SlotLoads.zig`；事件名/字段不变，
  `check-*load*.py` 与 log schema 不动。用 rename 工具 + `--verify-sweep`；纯改名按 §8.10 收口。
- **决策点**：阶段 A 是否也改成 `decide*Placement`（更显式但更长）；阶段 B 用 `serve*` 还是保留
  `place*Reads` 只加 §8.4 说明。推荐 `place<值>` + `serve<reader>Reads`。

**落地顺序与验收**

1. 纯标识符批（不改日志/诊断）：`user_params`、`ResultConsumer`、`appendWithReads`、`reads`、
   `RefReader` 家族、`SlotReadSpec` 参数、`task_defs`、`use`→`user`、计数命名、`def_index`。每批用
   `rename-identifiers.py`，完成后 `--verify-sweep`；按 §8.10 只跑 `work/build.sh` + keyword 抽样
   测试；`git diff` 逐 hunk 自审。
2. 文档/glossary：与第 1 步同批（§7.2 外围是派生）；`--verify-sweep` 对 review 档用精确 `--except`
   （它故意保留 old→new 映射），不整目录豁免。
3. `place*` 与 `ResultConsumer` 的讨论档/glossary/§8.4 行同批改；`place*` 改名跨 `BodyPrologue`／
   `SlotLoads`／`SlotLayout`，放在容器读回那批落定之后。
4. 改日志 key/诊断文本（若最终决定改 `uses`）另开一批，先改 gate/工具/`failure-handling.md`，再改
   代码。

### 文件结构与 API／逻辑归属：五个边界与两项可选拆分

- **背景（2026-12-01 只读审查）**：对 `src/z_lowering.zig` 与 `src/z_lowering/` 的 36 个内部文件逐个读
  模块 doc、公开声明与调用点，依赖图来自 source-ast 的 `@import` 事实。完整逐文件表、fan-in 读数与
  证据在 `docs/discussions/2026-12-01-z-lowering-file-structure-review.md`；本节只留当前 open 的提案、
  判据、落地顺序与验收。命名一致性另有 `2026-12-01-naming-review-def-use-read-place.md` 的
  “命名一致性”节；两批改动会碰到同一批文件，落地时排在一起。
- **为何先记录不改**：审阅期间另有 session 在改 `BodyPrologue.zig`／`Emitter.zig`／`PlanTables.zig`
  （容器读回共享），命名审查的改名批也覆盖 `BodyPrologue`／`SlotLoads`；这些提案各自跨源码、门与
  文档，等那两批落定后再逐项做，避免同一文件两个改动交错。
- **总判据**：每项只回答“名字／API／逻辑归属是否让读者选错文件或选错来源”，不以文件长度或函数
  长度为拆分理由（长函数裁定见 `closed-issues.md`）；运行期语义不变：纯改名按 §8.10 的收口跑
  build + keyword 抽样，不跑全量矩阵；文件搬迁按各自的形状门（见落地顺序）。

**主要发现（按误读风险排序）**

1. **spawn 的 root frame 被写成 child frame**（`TaskSpawn`）：`resolveChildFrameType`、
   `"child-frame-not-registered"`、`child_pc_*`、`(task, child frame, result)`，以及
   `CallSite.appendUserParamStores` 的 doc；glossary 明确 spawn 的目标帧是 root frame，child frame
   只指 zcall callee 的帧。改为 `resolveRootFrameType`／`root-frame-not-registered`／`root_pc_*`／
   `(task, frame, result)`，doc 分清 spawn 的 root frame 与 emitter 的 child frame。无测试／日志
   schema 钉该 token；纯改名。
2. **AirView 与 AirWriter 的写入口分裂**：`setMainBody` 在 `AirWriter`，而 `setBlockBody`／
   `appendBodyWords`／`setTag`／`setPayload`／`dataPtrOf` 在 `AirView`；`AirView` 的 doc 说
   “view／read”，实际读写混合。把这五个声明移到 `AirWriter`，`AirView` 只留读与 body 句柄；
   调用方（`InstLoc`／`BodyPipeline`／`TaskDrive`／`TaskHead`）已全部 import `AirWriter`，不新增依赖边。
3. **`dispatch` 一名两义**：glossary 的 dispatch 是 entry 的 pc 派发；`PlanTables.dispatch_delivery`、
   `Delivery.dispatchAcceptsCalleeResult`、`ResultConsumer.dispatch` 指的是 `switch_dispatch`
   （loop switch）的槽。统一到 `loop_switch`：`loop_switch_delivery`、`loopSwitchAcceptsCalleeResult`、
   `ResultReader.loop_switch`（与命名审查的 `ResultConsumer → ResultReader` 同批）。无日志 key。
4. **`FrameSignature` 的归属**：它是 spawn 展开后的重建证明（相位 8），定义在 `SlotLayout`，
   调用在 `BodyPipeline`，并让 `SlotLayout` import `TaskSpawn`——pass 内唯一一条布局层 import
   装配模块的边。把 `FrameSignature`（`capture`／`deinit`／`assertMatches`／`MatchInputs`／`UseCheck`）
   搬到 `FrameSignature.zig`（或 `TaskSpawn`）；新文件 import `SlotLayout`（只为四个 off-frame 集合）
   与 `TaskSpawn`（`isExpansionInst`），不产生环；`SlotLayout` 删掉该类型与 `TaskSpawn` import
   （约 640 行）。`src/z_lowering.zig` 的 test 注册块加新文件；文档同批。
5. **`Delivery` 与 `PlanTables` 的环**：pass 内唯一文件环。`StoreDeliveryAdmission` 的 doc 说
   “private to the module that owns the step table”，而 `delivery_steps` 属于 `PlanTables`；准入
   读／写七个 `PlanTables` 字段。建议把 `CallResultTarget`／`StoreDelivery`／`StoreDestinationOrigin`／
   `StoreDeliveryAdmission`／`settleStoreDeliveries`／`compileStoreDestination`／`paramSlotField`／
   `storeAcceptsCalleeResult`／`targetAcceptsCalleeResult`／`dispatchAcceptsCalleeResult` 移到
   `PlanTables`，`Delivery` 只留 place 代数（`compileDeliveryPlace` 改收 `steps` 与 `alloc_frame`
   两个窄参数）。环消失，`SlotLayout` 改调 `PlanTables.settleStoreDeliveries`。若维持“同一张记录的
   两半”的裁定，最低限度统一 `StoreDeliveryAdmission` 的 doc 矛盾。

**可选拆分（需先判是否值得）**

- `BodyPipeline.lowerTries`＋`FlatPlan.LoweredTry`＋`PlanSession.resetPlanPreservingTries`：替身的
  类型／表／生产者／保留者／消费者分散在四个文件；新 `LoweredTry.zig` 收类型、表与生产者
  （`PlanSession` 的重置仍归 session，它重置整个 plan）；至少先让 `FlatPlan.lowered_try_of` 与
  `lowerTries` 的 doc 互指。
- `AirChecks` 的 `AirSnapshot`（约 118 行，回滚机制）与模块 doc “Self-verification asserts”
  不符：零风险先改 doc；“按 §7 单 owner”可将 snapshot 移进 `BodyPipeline` 或独立成文件，但
  `BodyPipeline` 已有 852 行，移与不移都成立，列为可选。

**不合并、不加子目录**

- 不合并的文件清单与逐条理由见 `docs/discussions/2026-12-01-z-lowering-file-structure-review.md` §4
  （`SpillAnalysis`／`SpillRecord`、`Diagnostics`／`Pass`、`AirChecks`／`EmittedBody`、三个稠密表、
  `SpliceTables`、`TypeFacts`／`AirView` 等）。
- 不给 `src/z_lowering/` 加子目录：`work/tools/lib/lowering_sources.py` 的 `pass_paths` 是平铺
  `*.zig` glob，加子目录会让新文件静默掉出所有源码门；要分层先改 `pass_paths` 并加文件数对账。

**验收与落地顺序**

1. 术语批（root frame、`dispatch` 一族）：纯改名，按 §8.10 跑 build + keyword 抽样；`dispatch` 与
   `ResultConsumer` 同批，避免两次扫同一批注释。
2. 写入口批（AirView／AirWriter）：搬 5 个声明，无新依赖；跑 `source-layout`／`unused-decls`／
   `pub-visibility`／`import-boundaries` 四个形状门，`air-data`／`body-containers` 不读这些符号的位置。
3. FrameSignature 批：新文件 + 门面 test 注册 + 文档；跑 `test-registration`／`test-scope`／
   `import-boundaries`；`SlotLayout` 不再 import `TaskSpawn` 是这条落地的判据。
4. Delivery／PlanTables 批：搬准入与目标类型，`SlotLayout` 调用点改到 `PlanTables`；跑
   `placement-reach` 一次（它读测试与日志，不读符号位置）。
5. 可选拆分与 `AirChecks` doc 按裁定的优先级排；不与前三批混。

**决定点**：五项边界的取舍与顺序；`Delivery`／`PlanTables` 是消除环还是只修 doc 矛盾；
`lowerTries` 是否拆；`AirSnapshot` 是否搬。五项都与运行期语义无关，但都会动 `maintenance.md` §1.0、
architecture 文档的卡片与 `glossary.md` 的锚点，需同一批改（§7.2）。

## 2. 当前水线（唯一基准）

指纹 `62652eac712ecbaa828f536ddb38a880d20becd1e4fc92218fb808c80c6e7bbb`
（`cat build/stage3/.source-stamp`；内容指纹，`LC_ALL=C`，跨机可比）。

本水线的读数（2026-12-02）：`./work/build.sh` **BUILD OK**（增量）。Debug 批量口径：
全量 `./work/run-tests.sh` **763/763 PASS**；`./work/run-reject.sh` **124/124 REJECT**；
`./work/suites/run-iterator.sh` **19/19 PASS**；`./work/suites/run-iterator-reject.sh`
**18/18 REJECT**；`./work/run-unit.sh` **130/130**（`z_lowering` 过滤 **81/81**）；
`./work/gates.sh` **pass=53 red=0 skip=0 (total=53)**；牙齿 `./work/tools/gates/sweep-gate-teeth.sh`
**150/150**；形状矩阵 `./work/run-shape.sh` **156/156 PASS**。

发射后边集断言（`EmittedBody.assertGraphEdges`）在本指纹上全程在跑：上面每一个读数都是在它开着的
编译器上取得的。它的自证方式是临时把一个现有 tag 的臂故意连错一个后继
（`.br` 臂改读 `fallThrough`）：`suspension-graph-arms` 仍绿（tag 集合未变），全量语料在该断言处
报 ICE（`run-tests.sh zcall` 94/98 崩溃），回退后恢复全绿（取证时语料 750 例）。该尾巴不在本水线里，
只是这条判据的一次性取证（读数归 git）。

发布档（stage3 固定 Debug，`ZIG_CO_ZFLAGS` 加在测试程序上）：本指纹未复跑。发布档读数所在的
指纹 `b8c6c7959de166c4345c3b81f4217e03f423ce0c3a390606515895561b297a61` 的读数为
ReleaseSafe 全量 **716/716 PASS**、ReleaseFast 全量 **715/716**（唯一
`resume-after-done-panics` 是用例头标注的 safety-only 形状）、ReleaseSmall 全量 **715/716**
（同一 safety-only 用例）；三档的 iterator 均为 **19/19 PASS**。两份拒绝语料只在 Debug 跑过；
发布档不隐含本指纹或拒绝组通过。

门的全集是 `./work/gates.sh --list` 的声明顺序，数量以
`grep -cE '^[[:space:]]*gate ' work/gates.sh` 为准，本指纹是 53（`register-value-load`、`resume-value-load`、
`call-result-load`、`zfn-param-load`、`zfn-container-load` 与 `alloc-load` 是六条 load 路径各一道门，
resume 门同时管 frame 与 direct 两个 gear，param 门管 entry／body／container／cleanup 四个锚点，
container 门管 `.stack` 同 body 的共同锚点，alloc 门管单 store 同段直接 access 的转发）：
`teeth` 与两条 IR 钉
（`zfn-hidden-debug`、`branch-hints`）已改为按需工具、不再在默认集合里；`test-scope` 与
`source-set-rebase` 在集合内。`annot` 与 `dup` 同时读主拒绝语料和 iterator 拒绝语料两份
transcript，缺后者即红。`--quick` 只是迭代档，不计入收口口径。任何文档里引用的门数都只对应
自己那条水线；门集合变了就整套重测后重写本段，不拿旧读数加新增项去算一个总数。

十六例 store-delivery 钉子由门 `placement-reach` 逐例钉住，本指纹上通过：`prologue-stable`／
`global-target`／`global-field`／`param-target`／`param-target-loop`／`derived-field`／
`derived-param-cast`／`threadlocal-target`／`threadlocal-field` 与三条线程投递
（`threadlocal-folded-const`、`threadlocal-cross-thread`、`threadlocal-frozen-arg`）均
**`direct=1`**；目的地底部是 load 的四例退回 caller-side slot——`derived-param-field`
**`direct=0 stack=2`**、`derived-index` **`direct=0 stack=1`**，反向对照 `rewritten-cell`
**`direct=0 stack=2`**、`derived-index-runtime` **`direct=0 stack=1`**。

逐例帧字节、`max_slot_bytes` 与语料级聚合（`call-result-placement`、`frame-bytes`）不在本节的报数口径内：
它们随仪器重取，落在 `perf-baseline.md`。`ZIG_CO_NO_BATCH=1` 同理**不是第二遍水线**（用户裁定 2026-11-09），
只是逐例取证手段。

失败运输口径：拒绝走 `error.ZLoweringFail` + body 边界的 `FailureSink.first`（`refuse` 记录、`absorb` 收下并断言原因在），
`OutOfMemory`／`AnalysisFail` 原样传播；`.failure` 值返回与 `FailureOr(T)` 已退役，判据与门的纪律在
`failure-handling.md` 的“拒绝通道”“回滚边界”与 `work/tools/gates/check-failure-origins.py`。
本指纹的失败分类：`EmittedBody.check` 的重复 `z_label` id、`SpillAnalysis.analyze` 的零宽定义与
`emitChildCall` 的缺 task 类型都走调用链已有的 `Failure`（`.check.emitted_body.label_id_duplicate`、
`.decode.air("spill-zero-width")`、`.decode.air("task-ty")`），失败可回滚并由 body 边界报告定位的
ICE；panic 只留给带不回去的站点，判据在 `failure-handling.md` 的“进程内失败”与“判定流程”。

指纹与读数只代表**该次构建**；改动编译器源码后必须重建并重测（stale 守卫是权威判据），
不拿旧指纹对账。更早的水线与每轮读数在 git 历史里。
