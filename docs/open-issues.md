# z-dialect 待办（open issues）

> 本文件只放两样：**当前 open 的事项**与**当前水线**。
> 已关闭实现的判词写在承载该规则的文档、源码注释与测试里；“不做”的裁定与重开判据在 `closed-issues.md`；
> 语义、窄拒绝与良构条件以 `z-spec.md` 为准；命令、报数口径、取证纪律与测量方法在 `conventions.md`
> （§2 命令，§4 取证）；失败与诊断在 `failure-handling.md`。过程与旧读数用 `git log` 查。

## 1. 当前 open 条目

本节记录当前 open 事项。load 放置评估留下的事项待逐条讨论判据与处理顺序，共同背景如下；
运行时调试信息一条在 load 条目之后单列。

**当前处理顺序（用户裁定 2026-12-01）**：zfn 调试信息。计数口径的只读仪器、preheader 之后的二次
收口、`value_container` 的 `.stack`／`.frame` 共同锚点分组、`alloc` 的同段单 store load 转发、通用
`cleanup_entry` 锚点（单写槽的写点支配 owning zcall 证明）与非 reader 锚点（条件分支的 `branch`、
交付恢复点的 `delivery`）已落地；`cancel cleanup 去特殊化` 暂不实施，只作为后续重开方向。

- pass 的 load 共享引擎覆盖 `FrameSlotSource.register_value`、`resume_value`、`call_result` 三个来源
  （`SlotLoads.groupReaders`／`installGroupedLoads`／`preheaderFor`／`mergeForwardGroups`／
  `mergeBranchGroups`／`mergeDeliveryGroups`），以及 `frame.params`（`SlotLoads.insertSlotLoads`：
  `SlotWrite`／`SlotAvailability` 模型，body／container／entry／cleanup_entry／branch 五个锚点）。
  两条路径共用 `partitionReaders`、`appendCleanupGroup` 与两个合成锚点的判据：
  cleanup body 的 reader 不与域外 reader 共组，可用性由来源的 `CleanupProof` 给出（形参
  `unconditional`、单写点来源 `write_dominates_site`、resume value `none`）。`value_container` 的同
  body 共同锚点走 `serveSlotReads`，两个挡位共用：`.stack` 读 alloca，`.frame` 读帧字段；它的 cleanup
  reader 仍 per-reader。`alloc` 的用户 load 走 `BodyPrologue.forwardAllocLoads` 的窄 store-load 转发，
  不经过组表。
- 用户确认的目标是：**动态执行次数优先，live range 次之**；`preheader` 是允许用 live
  range 换动态次数的例外。下面的“候选修法”按这个目标写，是否采纳仍待逐条讨论。
- `param-load` 现在覆盖参数的全部 reader（含 cleanup），container 的读回 load 与 `alloc` 的用户
  load 不在事件口径内；两者的 load 数由 pre-opt IR 门钉住（`zfn-container-load`／`alloc-load`），
  事件化仍单独记在最后一节。

### `anchor_kind=container` 更名为 `cycle_container`（container 词汇清点）

- **状态**：open，只记录方向与判据，暂不实施；改名不改 lowering 判据，只改日志 token、读它的门与
  文档命名。
- **现状**：`anchor_kind=container` 指 `SlotLoads.preheaderFor` 经 `EmissionOrder.cycleContainer`
  选出的 `.loop`／`.loop_switch_br`；load 挂在该容器指令之前（文档里的 preheader），既不是
  `value_container` 的槽，也不是 `TagSets.isContainer` 那组 block／loop／cond／try／switch 容器的统称。
  `src/z_lowering/` 里 bare `container` 同时承载这三类含义（2026-12-02 读数：
  `rg -n "container|Container" src/z_lowering` 命中 452 行），值容器路径里还有
  `serveContainerReads`／`containerSlotPtr`／`CallResultTarget.container` 等同名缩写。
- **建议**：枚举 field 与日志 token 取 `cycle_container`，与 `cycleContainer`、`hasCycleWithinDrive`
  同族，并沿用 `branch`／`delivery` 那种“命名承载 load 的锚点指令”的一致性。`cycle_preheader`
  是次选（描述落点，但 `anchor` 字段仍报容器指令，loop-switch 头也不是典型 preheader）；不要用
  裸 `cycle`／`preheader`／`loop`，分别失之于太泛、与 `preheaderFor` 证明混淆、漏掉 `.loop_switch_br`。
- **同步面**：`SlotLoads.LoadAnchorKind.token()`、四个 `check-*load.py` 的期望集合与
  `sweep-gate-teeth.sh` 的 token 改写案例；`failure-handling.md`／`maintenance.md`／`glossary.md`
  与 perf baseline／discussions 里作为当前锚点名出现的引用按改名工具规则同步，dated reading 保留其
  测量口径。枚举标识符用 `work/tools/rename-identifiers.py` 改，字符串与 prose 定点同步，禁止
  `sed -i` 全仓替换。
- **词汇清点**：上一条的三类含义在 `src/z_lowering/` 都有稳定用法，不是大范围语义滥用：
  - 通用 body container：`TagSets.container`／`isContainer`、`BodyKind.containerToken`、`FlatPlan`
    join label、`EmittedBody` head／framing；这组定义清楚，保持原义。
  - 值容器槽：`value_container*`、`serveContainerReads`、`containerSlotPtr`、
    `PlacementAudit.valueContainer`、`CallResultTarget.container`、`ResultReader.container`；这组也站得住，
    但局部常缩写成 bare `container`，要靠上下文区分。
  - cycle container：`cycleContainer`、`preheaderFor`、`anchor_kind=container`；唯一暴露成日志 token 的
    bare 词，是改名的主要对象。
- **局部热点**：`SlotLoads.zig` 三类同文件（`LoadAnchorKind.container`／`ZeroWidthOrigin.container`／
  “`block` container inside arm”）；`BodyPrologue.zig` 的 `container preheaders` 与
  `serveContainerReads`／`containerSlotPtr` 相邻；`PlanTables.zig` 的 `ResultReader.container`／
  `CallResultTarget.container` 与通用 body 注释同文件；`SlotLayout.zig` 的局部 `container` 变量基本都是
  值容器 tally。整理只把确实造成误读的局部名与注释改成限定名，不批量重排，也不改
  `TagSets.isContainer`／`BodyKind` 的既有语义。
- **命名约定**：后续统一为“跨作用域名字不用裸 `container`”，覆盖类型名、enum field、函数名／API 与
  日志 token；这里的问题不是把长词截短，而是省略了 `value`／`cycle`／`body` 这类限定词。唯一豁免是
  无歧义的 local 变量在短作用域内可继续叫 `container`。值容器路径的
  `serveContainerReads`／`containerSlotPtr`／`collectContainerWrites`／`CallResultTarget.container`／
  `ResultReader.container` 都在统一集里：函数名写成带 `ValueContainer` 的名字，enum field 按所属类型
  改成 `value_container`。`TagSets.isContainer`／`BodyKind.containerToken` 的通用 body container 语义保留，
  名字在清点时按同一规则决定是否加 `Body` 限定。
- **验收**：改名后 pre-opt IR 的 load 位置、`(readers, loads, anchor_kind)` pin 与运行结果不变；
  门 `glossary`／`log-schema`／`register-value-load`／`resume-value-load`／`call-result-load`／
  `zfn-param-load` 全绿，仓库里没有作为当前锚点名的 `anchor_kind=container`。

### cleanup body 的帧槽 reader 共享：`value_container` 与多 store `alloc`

- **现状**：单写槽的 cleanup 读已落地：`register_value` 与 `call_result` 的 `.stack`／`.frame` 挡位
  在“写点支配 owning zcall”成立时，整个 cleanup body 的 reader（含 `if` 两臂与 body 内循环）共读
  首成员的一条 `cleanup_entry` load；形参仍走 `unconditional` 与 entry load 复用。**仍 open 的是**
  `value_container`：它的 cleanup reader 继续 per-reader（`serveSlotReads` 只接受“全部 reader 在同一个
  普通 body、全部投递在最早 reader 之前”），`alloc` 的多 store 形状也不在这个枚举里（单 store alloc
  走 `forwardAllocLoads` 的同段转发，cleanup 体内不在其判据内）。
- **机理**：`value_container` 的槽是“每路径单写、多个静态投递点”，cleanup 的可用性因此不是一条写点
  支配查询，而是“每个能到达投递点的路径都在 owning zcall 之前投递过，且 cleanup 体内没有第二次
  投递”。cancel arm 不在共享图里（`SuspensionGraph` 故意没有 cancel 边），现有 `serveSlotReads` 的
  段证明无法覆盖跨域的组合；`alloc` 多 store 需要 reaching-definition 分析，判断 cleanup entry 时
  哪一次 store 的值仍在槽里。
- **候选修法**：沿用已落地的 `partitionReaders` + `appendCleanupGroup`，只把 `CleanupProof` 扩成
  `value_container` 的投递证明（例如“最早读者所在的普通 body 的每个驱动前驱都经过一次投递，且
  owning zcall 支配该 body 的入口”），不新建 overlay 图。`alloc` 多 store 先不纳入，除非出现成对
  读数说明值得做 reaching-definition。
- **验收与钉子**：正例：`const c = ...` 投递在 defer 之前、cleanup 读 `c` 两次 → cleanup entry 一条
  load；反例：cleanup 体内投递（写点在入口之后）仍 per-reader。门要同时读 pre-opt IR 与 load 事件；
  `zfn-container-load` 现有形状只覆盖普通 body，新增 cleanup 形状时要按 cancel target 块定位。
  语义钉子已转正：`tests/cancel-cleanup-value-container-read.zig`（运行时值），load 数钉待实现时补。
- **边界**：形 cleanup 行已并入 `param-load` 的 `anchor_kind=cleanup_entry`；`resume_value` 的 cleanup reader 不可构造。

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
  | value_container | 投递 `br`／call-result 投递 | **每路径单写，多个静态投递点** | 一般否 | 否 | 否（仍 per-reader；见上一条） |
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
- **合法锚点**：direct（同段直接引用 `Air.Inst.Ref`）、reader、entry、cleanup_entry、preheader（容器），
  以及两个**合成**点：branch（包住组员的条件体的 `cond_br`，沿 owner 链穿过臂内的 `block`／`loop` body
  找到，到 cleanup body 截止）与 delivery（来源写点恢复到的指令）。branch／delivery 都按名字取
  （body tree 属主链／`SuspensionGraph.resumeOf`），判据仍是 `anchorDominatesReader` +
  `anchorReachesInSegment`，并且只在“换掉至少两条 load、且某条路径确实读到两个组的读者”时成立
  （`groupsReadTwice`）；没有路径读到两组的形状仍各留一条（兄弟臂判词）。
  只有 preheader 是主动的频率例外，entry 是 params 在无更晚锚点时的 fallback，不是无条件最优。
- **结论**：最小单写引擎覆盖 params、register_value、resume frame、call_result `.stack`／`.frame`；
  value_container 是“每路径单写”的扩展；`alloc` 的单 store 形状另走一条不共享、只前向替换的窄规则；
  其余来源先要有新的写点模型，不能按单一 def 硬套。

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

## 2. 当前水线（唯一基准）

指纹 `313cde84a5497e9b8166ccded684a96ab59dad53f10bfcca912f260ffbfa0cfa`
（`cat build/stage3/.source-stamp`；内容指纹，`LC_ALL=C`，跨机可比）。

本水线的读数（2026-12-02）：`./work/build.sh` **BUILD OK**（增量）。Debug 批量口径：
全量 `./work/run-tests.sh` **771/771 PASS**；`./work/run-reject.sh` **124/124 REJECT**；
`./work/suites/run-iterator.sh` **19/19 PASS**；`./work/suites/run-iterator-reject.sh`
**18/18 REJECT**；`./work/run-unit.sh` **130/130**（`z_lowering` 过滤 **81/81**）；
`./work/gates.sh` **pass=54 red=0 skip=0 (total=54)**；牙齿 `./work/tools/gates/sweep-gate-teeth.sh`
**160/160**；形状矩阵 `./work/run-shape.sh` **156/156 PASS**。本指纹起 load 事件的 reader 计数 key 为 `readers=`；`uses=` 是旧水线的拼写，历史读数按各自水线保留。
load 事件覆盖 `param-load`（含 `cleanup_entry` 行）、`register-value-load`、`call-result-load`、
`resume-value-load`、`value-container-load` 与 `alloc-load`；`.direct` call result 没有 pass load，
不报 load 事件。`param-cleanup-load` 已并入 `param-load`。

发射后边集断言（`EmittedBody.assertGraphEdges`）在本指纹上全程在跑：上面每一个读数都是在它开着的
编译器上取得的。它的自证方式是临时把一个现有 tag 的臂故意连错一个后继
（`.br` 臂改读 `fallThrough`）：`suspension-graph-arms` 仍绿（tag 集合未变），全量语料在该断言处
报 ICE（`run-tests.sh zcall` 94/98 崩溃），回退后恢复全绿（取证时语料 750 例）。该尾巴不在本水线里，
只是这条判据的一次性取证（读数归 git）。

发布档（stage3 固定 Debug，`ZIG_CO_ZFLAGS` 加在测试程序上）：本指纹的全量未复跑，只跑了门
`release-lowering`（在 `gates.sh` 全跑里通过：`-fstrip` 与 `-OReleaseFast` 下各编一遍四个钉住的
形状——零宽 loop-switch fold 三种拼写、cleanup 首成员为 `block` 的 canceled labeled switch）。
下面这次运行时抽样与全量读数是在指纹
`b8c6c7959de166c4345c3b81f4217e03f423ce0c3a390606515895561b297a61` 上取的：ReleaseSafe 全量
**716/716 PASS**、ReleaseFast 全量 **715/716**（唯一 `resume-after-done-panics` 是用例头标注的
safety-only 形状）、ReleaseSmall 全量 **715/716**（同一 safety-only 用例）；三档的 iterator 均为
**19/19 PASS**。两份拒绝语料只在 Debug 跑过；发布档不隐含本指纹或拒绝组通过，抽样也不隐含全量。

门的全集是 `./work/gates.sh --list` 的声明顺序，数量以
`grep -cE '^[[:space:]]*gate ' work/gates.sh` 为准，本指纹是 54（`register-value-load`、`resume-value-load`、
`call-result-load`、`zfn-param-load`、`zfn-container-load` 与 `alloc-load` 是六条 load 路径各一道门，
resume 门同时管 frame 与 direct 两个 gear（含 `@yield` 后接 `switch` 的 `delivery` pin），param 门管
entry／body／container／cleanup／branch 五个锚点（`two-loops` 由前向合并收口，`two-loops-skippable`
由沿属主链找到的 branch 收口），call-result 门管前向收口一例（`two_loops`）、两个合成锚点各一例
（`two-loops-skippable` 的 branch 与 `labeled-block-break` 的 delivery）与 cleanup 两例，
container 门管 `.stack`／`.frame` 同 body 的共同锚点，alloc 门管单 store 同段直接 access 的转发；
`release-lowering` 是发布档／剥离符号这一个轴的门，不在这六条里）：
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
