# z-dialect 待办（open issues）

> 本文件只放两样：**当前 open 的事项**与**当前水线**。
> 已关闭实现的判词写在承载该规则的文档、源码注释与测试里；“不做”的裁定与重开判据在 `closed-issues.md`；
> 语义、窄拒绝与良构条件以 `z-spec.md` 为准；命令、报数口径、取证纪律与测量方法在 `conventions.md`
> （§2 命令，§4 取证）；失败与诊断在 `failure-handling.md`。过程与旧读数用 `git log` 查。

## 1. 当前 open 条目

本节记录当前 open 事项。load 放置评估留下的事项待逐条讨论判据与处理顺序，共同背景如下；
运行时调试信息一条在 load 条目之后单列。

- pass 的 load 共享引擎目前只覆盖 `FrameSlotSource.register_value`、`resume_value`、`call_result`
  三个来源（`BodyPrologue.groupReaders`／`installGroupedLoads`／`preheaderFor`）。`.params` 仍走
  `ParamReaders` 的四态分类，`value_container` 与 `alloc` 走 `placeReads`／`rewriteStorage`，都不经过
  组表。
- 用户确认的目标是：**动态执行次数优先，live range 次之**；`preheader` 是允许用 live
  range 换动态次数的例外。下面的“候选修法”按这个目标写，是否采纳仍待逐条讨论。
- 现有 `uses/loads` 读数只覆盖三个来源，`.params` 的 body load、container 的读回 load、`alloc` 的用户
  load 都不在事件口径内；判断“是否最低”必须同时看 pre-opt IR 或帧字段 load 计数。这条口径缺口单独
  记在最后一节。
- 特别标记的三处：container／alloc 的 per-reader（live range 最短、load 数最多）、参数
  body reader 与 cycle reader 不共享、framed resume 在 save 后重复读槽；对应条目在下面。

### 参数：body reader 与 cycle reader 不共享

- **现状**：同一参数在循环前读一次（plain reader，`BodyPrologue.groupByBody` 在 reader 处发一条
  load），在循环内再读一次（cycle reader，`ParamReaders.classify` 把它放进容器 preheader），两条 load
  读同一个帧字段。两条读同段、循环前的 reader 必执行，于是一条压在 body reader 的 load 就能服务两者。
  当前 body load 不经过 `param-load-placement` 事件，只有 pre-opt IR 或帧字段 load 计数能看见。
- **机理**：`ParamReaders.collect` 先把 reader 分成 cleanup／cycle／plain；`classify` 只处理 cycle
  reader，`emit` 只对 `plain_readers` 调 `groupByBody`。四态之间没有“已有 body anchor 覆盖 cycle
  reader”这一步，尽管 `anchorDominatesReader` 与 `anchorReachesInSegment` 已经能回答该问题。
- **候选修法**：参数的非 cleanup reader 统一走 `groupByBody`（参数没有 def store，`preheaderFor` 的
  `def_node` 守卫按形参语义跳过）；不再先切 cycle/plain。`param-load-placement` 的逐 reader 决策不再
  参与放置；它的替代与退役见下一条。
- **验收与钉子**：形状“参数在循环前读一次、循环内再读一次，两者同段”；pre-opt IR 必须只有一条该帧
  字段的 load。现有 `param-load-placement` 的 preheader/prologue 计数不能单独当判据，需补 IR 钉或帧字段
  load 计数。语义钉子已转正：`tests/zfn-param-body-before-loop.zig`；load 数钉待实现时补。
- **live range 代价**：统一后 load 从 body reader 起活到循环末尾，比当前“body 一条 + preheader 一条”
  的两个短区间更长；但循环前 reader 本来必执行，动态 load 次数只减不增。

### param-load-placement：退役并替换为 param-load

- **现状**：这条事件逐 cycle reader 报 `container`／`reader`／`placement`／`reason`，是 prologue
  fallback（`root-not-before`／`anchor-crosses-suspend`）的唯一诊断，也是 `perf-baseline` 的
  `24 preheader／30 prologue` census 来源；它只覆盖 cycle reader，body group 的 load 不在里面。
  `check-zfn-param-load.py` 用它钉 prologue fallback、continuation preheader、switch-head 的
  `container == reader`，以及 `zfn-param-loop-after-zcall` 的参数/call-result 容器一致性；
  `sweep-gate-teeth.sh` 的 `zfn_param_load_pair`／`zfn_param_load_reason` 直接改这条日志。
- **机理**：这是“先给形参做四态分类、再逐 reader 报决定”时代的产物。参数分组统一后，放置结果变成
  每个 load group 一个 anchor，逐 reader 的 `preheader`／`prologue` 决定不再对应 load；参数与
  call-result 的容器一致性也会变成同一 `groupReaders`／`preheaderFor` 的同义反复。继续保留会同时误导
  census（reader 数当 load 数）和门（两半规则漂移已经由引擎消除）。
- **不能裸删的部分**：`entry`／`cleanup_entry` 不是形参语义专属，而是通用锚点加源侧可用性证明；
  当前只有 params 走 `ParamReaders` 这条收集，不是其他单写槽在语义上不能用（见“通用 entry 与
  cleanup_entry 锚点”条）。通用 `ReadAnchorKind` 目前没有这两个 token；`param-cleanup-load` 还带着
  `body_id`／`first_inst`。
  如果先删事件，`zfn-param-sparse-read`／`zfn-param-zcall-loop` 的 fallback reason、switch-head 的
  head 形状、cleanup 的入口计数都会失去现有证明。
- **候选修法**：先落参数分组统一，再加 `param-load` 事件，形状与另外三条 load 事件对齐：
  `def`／`anchor`／`anchor_kind`／`uses`／`loads`。`anchor_kind` 至少覆盖
  `body_first`／`container`／`def_reader`／`entry`／`cleanup_entry`（`entry` 是通用名，不叫 `prologue`；
  params 只是当前唯一满足 `available_at_entry` 的来源）；`reason` 只在 entry fallback 需要诊断时保留，
  或另开一条 `param-preheader-refusal`，不要塞回 placement 决策。按其他 load 事件的口径一个形参一行、
  报首个锚点与总 `loads`（含 cleanup；cleanup 的 `body_id`／`first_inst` 细节仍由 `param-cleanup-load`
  报）。这两个 token 加进共享 `ReadAnchorKind` 还是留在 `param-load` 的闭集，落地时按“是否会被其他
  来源产生”决定；若只 params 产生，先放 `param-load` 闭集，避免另外三条事件看到不可达 token。事件名与
  词表在落地时定，新增字段/事件同步 `check-log-schema.py` 与 `failure-handling.md`。
- **顺序与收口**：分组统一（同批保留旧事件做对照）→ 双发/切到 `param-load` → 重写
  `check-zfn-param-load.py` 与两条 teeth → 更新 `maintenance.md` §1.2.8、`perf-baseline.md` 的 census
  与测试注释 → 删除 `param-load-placement` 事件与 `ParamPlacementDecision`、`placement_decisions`；
  `PlacementReason` 只在 `param-load.reason` 仍需要时保留并改名，不再作为逐 reader 放置状态；
  `fallback_to_prologue` 由统一分组的 fallback 结果取代，不直接按名字删。
  `param-cleanup-load` 等 cleanup 与 prologue 复用那条决定后再考虑并入 `param-load`。
- **验收与钉子**：一个“body group + preheader group”的形参，`param-load` 的 `uses/loads` 与 pre-opt IR
  的该字段 load 数相等；一个 prologue fallback 形参仍能报出失败 reason；`param-load-placement` 不再出现在
  日志与 `check-log-schema.py` 的 `EVENTS`；`zfn-param-load` 的落点断言改读 IR + `param-load`；
  teeth 换成改 `param-load` 的 `loads` 或 `anchor_kind` 的红路径，不能删掉红路径。
- **边界**：这是参数分组统一之后的清理项，不是独立于它的性能改动；先删事件会让当前的放置证明与
  census 同时失去来源。`entry`／`cleanup_entry` 的通用化见“通用 entry 与 cleanup_entry 锚点”条；
  那一条落地后，`param-load` 只是 params 的 source 事件，不是锚点语义的来源。

### preheader 之后的二次收口

- **现状**：分组先生成组，再把每组锚点移到容器 preheader，移完不再回头看新锚点能否覆盖后面的组。
  参数在两个顺序循环各读一次时，每个容器各一条 preheader load；`call-result` 的 `.stack` 在两个顺序
  循环各读一次时也一样。两个循环都无条件进入时，第一条 preheader 已经支配第二个循环，一条 load 就能
  服务两处；当前要两条。
- **机理**：`ParamReaders.classify` 与 `groupReaders` 都是“先按 reader 建组、再 `preheaderFor`”，
  没有 fixpoint。`anchorDominatesReader` 只用来给 reader 找已有组，不用来给“已移动的组”重新分组。
- **候选修法**：`preheaderFor` 之后按最终锚点再跑一次合并：对每个组，若前面某组的最终锚点支配它的
  全部成员，且 `anchorReachesInSegment` 成立，则并入前一组。只允许前向合并；第一个容器可能被跳过时
  （条件循环、`break` 在容器前），支配证明不成立，保持分开。
- **验收与钉子**：形状“两个无条件顺序循环，各读同一个值一次”；pre-opt IR 只允许第一条 preheader
  load，第二条循环复用。参数与 `call-result` `.stack` 各需要一个 pin；同时保留“第一个循环可跳过”
  的反例，证明不会被错误合并。这是对 `maintenance.md` §1.2.8／§1.2.9 现行分组规则的扩展，落地时
  同一批更新两节的规则与 `param-load-placement`／三个 load 门的落点断言。语义钉子已转正：
  `tests/zfn-param-two-loops.zig`、`tests/zfn-call-result-load-two-loops.zig`；load 数钉待实现时补。
- **live range 代价**：load 从第一个容器活到第二个循环末尾；这是 preheader 例外的延伸，动态次数下降，
  live range 变长。

### 参数：cleanup load 与已有 prologue load 重复

- **现状**：参数因某个 cycle reader 的 preheader 证明失败而回退 prologue 时，`ParamReaders.emit` 仍然
  为每个 cleanup body 单独发一条 cleanup entry load。prologue load 每个 drive 都执行且支配 cleanup；
  取消路径上它已经执行过，cleanup load 是纯额外读。`zfn-param-cleanup-loop` 与
  `zfn-param-cleanup-multi-root` 的日志/IR 都是这个形状（prologue 一条 + 每个 cleanup body 一条）。
- **机理**：四态分类把 cleanup 当独立放置；`emit` 发 cleanup 组时没有检查 `prologue_load` 是否已存在。
  cleanup 只在 cancel arm 进入一次，所以“没有 prologue load 时在 cleanup entry 发一条”仍然正确；问题
  只在 prologue load 已经存在时。
- **候选修法**：`prologue_load` 存在时，把 cleanup reader 重定向到 prologue load，不再发 cleanup 组
  load；没有 prologue load 时保持现状。不能改用 body/preheader load：resume 驱动从 continuation 进入，
  那些 load 可能没执行，只有 prologue load 每个 drive 都执行。
- **验收与钉子**：同一参数同时有 prologue load 与 cleanup reader 时，pre-opt IR 只允许一条该帧字段的
  load。`zfn-param-cleanup-multi-root` 现在故意钉住“prologue 与 cleanup 共存”，用来证明 all-uses sweep
  的顺序；改放置必须同步改这个钉子并补一条新的 sweep-order 负例，属于需要用户确认的测试变更。

### resume_value：同段 reader 重复读取 save 刚写的槽

- **现状**：`BodyPrologue.placeGroupedYieldReads` 把 frame 半边 `@yield` 的所有 reader 都重定向到槽
  load，包括与 save 同段的 reader。`Emitter.emitYieldResumeSave` 在 continuation 先 `payload load`、
  再把这个值 store 进槽；紧随其后的同段 reader 又从槽 load 一次。pre-opt IR 是
  “payload load → slot store → slot load” 的连续序列，`zfn-resume-value-load-frame-yield-between` 就是
  这个形状（第一个 reader 在 save 段内，第二个 reader 在下一个 `@yield` 之后）。
- **机理**：prologue 阶段先铺 reader 的槽 load，emitter 阶段才生成 save 的 payload load；两者没有连接。
  同段 reader 本可以直接使用 save 的 payload load，只有跨下一个挂起点的 reader 才需要槽 load。
- **候选修法**：收集“与 save 同段”的 reader，延迟到 `emitYieldResumeSave` 时重定向到它的 payload
  load；跨挂起的 reader 仍按 segment／preheader 分组走槽 load。需要一条“延迟重定向”通道，或者让
  emitter 在发 save 时回填 reader 的引用。
- **验收与钉子**：`zfn-resume-value-load-frame-yield-between` 的 pre-opt IR 不再出现 save 后紧邻的槽
  load；`resume-value-load` 的 `loads` 只数槽 load，当前门钉住 `uses=2 loads=2`，改成 1 会动测试期望，
  属于需要用户确认的测试变更。第二个（跨挂起的）reader 必须保留自己的 load。
- **live range 代价**：payload load 从 save 活到第一个 reader，替代一条独立的槽 load；动态次数减少一条，
  live range 变长，但这条 payload load 本来就已经执行。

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

- **现状**：params 的 prologue fallback 与 cleanup entry 是 `ParamReaders` 的两条特殊放置；
  `SpliceTables.LoadsBefore` 已经能登记 cleanup body 首成员，但只有 params 使用；`ReadAnchorKind`
  只有 `def_reader`／`continuation`／`body_first`／`container`，没有 entry／cleanup。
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
    （见“参数：cleanup load 与已有 prologue load 重复”条）。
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
  `value_container` 的读回本来就没有 load 事件，仍是 `placeReads` 的 per-reader。params 则已经按
  cleanup body 首成员共享一条。`SpliceTables.LoadsBefore` 的“首成员锚点”机制本身对任何 slot 都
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
- **候选修法**：沿用 `ParamReaders` 的 `cleanupOwner`／`firstBodyMember` 收集，把 cleanup body 的
  reader 按 body 分组，每条 load 注册在首成员；可用性由源提供：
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
- **动机**：可以消掉 `cleanupOwner`／`firstBodyMember`、`sameCleanupDomain`、`preheaderFor` 的
  cleanup 拒绝、`EmissionOrder`／`InstLoc`／BodyPipeline／Emitter 的 cleanup 特殊路径；cleanup load
  共享也能直接走通用 body 分组。
- **待分析**：`canceling` 条件能否由 Sema 生成（它现在是 ABI／lowering 概念）；cancel 边是否仍需
  专用 kind，避免翻转 `SuspensionGraph.classifyCrossing`；body id／emission order／frame signature；
  cleanup 在 cancel 路径至多一次、正常路径不执行；现有 `cancel-*` 与 `cancel-cleanup-*` 钉子。
- **状态**：只记录方向，待逐条分析；不是已决定方案。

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
  | alloc | 用户 store，任意多个 | **否** | 否 | 否 | 否（多 store；cleanup 体内 store 也不可） |
  | loop-switch operand | head store + dispatch store | **否** | 否 | 否 | 否 |

- **不在单写引擎里的**：`value_container` 是“每路径单写、多个静态投递点”，要按投递点分组；
  `call_result` 的 `.direct` loop-switch 槽在环内被重写，不能提到环前；`alloc` 是用户多 store，需要
  store-load forwarding／reaching-definition 分析；loop-switch operand 的 head load 是多写槽的当前值，不是单写槽
  的共享 load。
- **其他 load**：`TaskDrive`／`TaskHead` 的 state／entry／alloc_align／cancel load 是可变外部字段，
  每 drive 或每检查一次，不进这个引擎；delivery 目的地的 param 重读属于 param 源，只有 entry/prologue
  load 能可靠复用（body／preheader load 在 resume 驱动上可能没执行）；yield save 的 payload load 属于
  resume 源，可服务同段 reader；用户从 alloc、指针或 global 的 load 不是 pass 铺的，另算。
- **合法锚点**：direct（同段直接引用 `Air.Inst.Ref`）、reader、entry、cleanup_entry、preheader、continuation／delivery、
  branch。后两类要有“每个路径至少一个 reader”或“join 必读”的证明；只有 preheader 作为主动频率
  例外，entry 是 params 在无更晚锚点时的 fallback，不是无条件最优。
- **结论**：最小单写引擎覆盖 params、register_value、resume frame、call_result `.stack`／`.frame`；
  value_container 是“每路径单写”的扩展；其余来源先要有新的写点模型，不能按单一 def 硬套。

### value_container：reader 没有分组

- **现状**：`BodyPrologue.placeContainerReads` 对每个 reader 调 `loadRedirect`，没有组表。一个
  `.stack` value container 在同一 body 内被读两次时，pre-opt IR 是该 alloca 的两条 load；两条之间没有
  对同一存储的 store，一条压在第一个 reader 的 load 就能服务两条。`.stack` 的
  `valueContainerStaysInSegment` 已经证明所有投递与读同段。
- **机理**：`placeReads` 是 per-reader 的通用读回路径；`closed-issues.md` 的“`alloc`／`value_container`
  两个帧槽来源的 load 共享”判词要求按投递点分组，但这条按投递点分组的分析没有实现。当前每个 reader
  一条属于“live range 最短、load 数最多”的一端，与“动态次数优先”相反。
- **候选修法**：按投递点分组：同一投递支配的 reader 共用一条 load，锚点取该投递后最早的 reader；
  能证明所有投递共同支配时再考虑更早的锚点。不能跨过后续投递（后续 `br`／调用会重写槽），也不能把
  load 提到尚未投递的路径。至少先做“同一 body、同一投递、无后续 store”的基本情形。
- **验收与钉子**：新 pin：一个 value container 在同一 body 内被两个 reader 读，pre-opt IR 只允许一条
  该 alloca 的 load；`value-container-placement` 的 `stack` 计数不变。container 的读回 load 没有事件，
  需要 IR 钉或新增 load 事件（见最后一节）。语义钉子已转正：`tests/zfn-value-container-two-reads.zig`；
  load 数钉待实现时补。
- **live range 代价**：load 从第一个 reader 活到最后一个被服务的 reader，替代每个 reader 一条；动态
  次数下降。

### alloc：用户 load 没有转发或合并

- **现状**：`SlotLayout.promoteLocals` 把 `alloc` 分为 `.stack` 与 `.frame`；`rewriteStorage` 对
  `.frame` 的 alloc 把 uses 重定向到帧槽指针，但用户源码的 `load` 仍按原样保留，`.stack` 的 alloc
  更是完全不动。于是同一段内对同一局部地址的两次 `p.*` 读、中间没有 store 时，pre-opt IR 仍是两条
  load。`alloc-derived-address-same-segment.zig` 附近已有同段 stack placement 的语料，但没有“两次读、
  无中间 store”的钉。
- **机理**：pass 没有对用户 load/store 做 store-load forwarding；`AllocStorage` 只回答地址是否逃逸、
  是否跨段，不回答“这一对 load 之间有没有写”。`closed-issues.md` 的判词要求“单 store 且 CFG 可建模”
  才能重开；当前逐 reader 保留属于 live range 最短、load 数最多的一端。
- **候选修法**：先做最窄的规则：`.stack`（已证明不逃逸、同段）且该 alloc 只有一个 store、两次 load
  之间没有可能别名它的写／调用时，把后一次 load 重定向到前一次（或 store 的操作数）。派生地址、切片、
  指针比较等形状需要单独的别名判据，不能按“同一个 alloc”直接合并。也可以继续交给 LLVM `opt`，但要
  明确 Debug 与 pass 计数不会受益。
- **验收与钉子**：新 pin：`.stack` alloc 上两次读、无中间 store；pre-opt IR 只允许一条 load；中间
  有 store 或未知调用的反例保留两条。`alloc-placement` 的 `stack` 计数不变；若新增事件，同步
  `check-log-schema.py` 与 `failure-handling.md`。语义钉子已转正：
  `tests/alloc-two-reads-same-segment.zig`；load 数钉待实现时补。
- **live range 代价**：保留的那条 load 从第一次读活到第二次读；动态次数下降。

### 交付目的地重读 param 槽

- **现状**：`Emitter.emitDeliveryRoot` 的 `.param` 分支在续点重新派生参数帧字段指针并 load；即使该参数
  已经有 prologue load（例如 cycle reader 触发 fallback），这里仍会再读一次。prologue load 每个 drive
  都执行并支配所有 continuation，因此这个重读在“已有 prologue load”的形状里是冗余的。
- **机理**：`DeliveryPlace` 在 `rewriteStorage` 之前编译，store 目的地的 param 根按“续点重新派生”的
  规则重放，不查 `ParamReaders` 是否已经发过 prologue load。body／preheader load 不能用于这里：resume
  驱动从 continuation 进入，那些 load 可能没执行；只有 prologue load 可以复用。
- **候选修法**：`emitDeliveryRoot` 的 `.param` 分支先查该参数的 prologue load 是否存在；存在则直接
  使用，否则保持重新派生 + load。需要把“该参数有没有 prologue load”从 `ParamReaders` 传到 emitter
  可见的表里，且不能把它和 body／preheader 的一般 load 混用。
- **验收与钉子**：形状“参数有 prologue load，且同参数是某个 zcall 的 store 目的地”；pre-opt IR 只允许
  一条该帧字段 load。现有 `zcall-store-delivery-param-target` 与 `...-param-target-loop` 的 `direct=1`
  必须保持；新增 pin 覆盖“prologue load 已存在”的那一档。
- **边界**：这是窄形状，不影响没有 prologue load 的 delivery；没有 prologue load 时重新派生是必需的。

### load 计数口径：uses/loads 只覆盖三个来源

- **现状**：`perf-baseline.md` 的 `uses/loads` 来自 `register-value-load`、`resume-value-load`、
  `call-result-load` 三个事件。`.params` 只有 `param-load-placement`（逐 cycle reader 的放置决策）与
  `param-cleanup-load`（cleanup entry），没有 body group 的 load 事件；`value_container` 只有
  `value-container-placement`，`alloc` 只有 `alloc-placement`，两者都不数读回 load。因此“load 是否
  最低”不能只看这三个 `uses/loads`，必须同时读 pre-opt IR 或帧字段 load 计数（`perf-baseline.md`
  的帧字段 load 口径是一个现成替代）。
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

已排除、不列入本节的方向：`.direct` call result 的 loop-switch head load 不能替代 case body 的
reader load（head load 是调用前的 dispatch 操作数，不是刚写入槽的 call result）；兄弟臂 per-arm
在动态次数上已经最优。cleanup body 的帧槽 reader 共享已从 `closed-issues.md` 移入本节，见对应条目。

### zfn 运行时调试信息：断点和 bt 可用，参数/局部不可打印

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

## 2. 当前水线（唯一基准）

指纹 `f0c26c96365d09671bbe419216987e87263f9183511fdb9c6c42ec5ef8fe751f`
（`cat build/stage3/.source-stamp`；内容指纹，`LC_ALL=C`，跨机可比）。

本指纹上的读数（2026-12-01）：`./work/build.sh` **BUILD OK**（增量）。Debug 批量口径：
全量 `./work/run-tests.sh` **760/760 PASS**；`./work/run-reject.sh` **124/124 REJECT**；
`./work/suites/run-iterator.sh` **19/19 PASS**；`./work/suites/run-iterator-reject.sh`
**18/18 REJECT**；`./work/run-unit.sh` **129/129**（`z_lowering` 过滤 **80/80**）；
`./work/gates.sh` **pass=51 red=0 skip=0 (total=51)**；牙齿 `./work/tools/gates/sweep-gate-teeth.sh`
**148/148**；形状矩阵 `./work/run-shape.sh` **156/156 PASS**。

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
`grep -cE '^[[:space:]]*gate ' work/gates.sh` 为准，本指纹是 51（`register-value-load`、`resume-value-load` 与
`call-result-load` 是三条 load 路径各一道门，resume 门同时管 frame 与 direct 两个 gear）：`teeth` 与两条 IR 钉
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
