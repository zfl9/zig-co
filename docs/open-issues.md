# z-dialect 待办（open issues）

> 本文件只放两样：**当前 open 的事项**与**当前水线**。
> 已关闭实现的判词写在承载该规则的文档、源码注释与测试里；“不做”的裁定与重开判据在 `closed-issues.md`；
> 语义、窄拒绝与良构条件以 `z-spec.md` 为准；命令、报数口径、取证纪律与测量方法在 `conventions.md`
> （§2 命令，§4 取证）；失败与诊断在 `failure-handling.md`。过程与旧读数用 `git log` 查。

## 1. 当前 open 条目

本节记录当前 open 事项。load 放置评估留下的事项已收口；运行时调试信息一条单列，通用 load 引擎的
边界保留作参考。

**当前处理顺序（用户裁定 2026-12-01；2026-12-03 用户指定先落地 AIR 类型安全视图）**：
AIR 类型安全视图（前五刀已落地：只读 `InstSchema` + `Data`，Data + fixed extra 的合并
`Payload`，trailing Ref/mask 窗口，简单 body index 窗口，以及 switch case 窗口；后续按设计档
顺序推进），收口后
进入 zfn 调试信息。计数口径的只读仪器、preheader 之后的二次收口、`value_container` 的 `.stack`／`.frame`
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
  | value_container | 投递 `br`／call-result 投递 | **每路径单写，多个静态投递点** | 一般否 | 否 | 是（投递都在 cleanup body 之外时；`deliveries_outside_cleanup`） |
  | alloc（单 store） | 用户 store | 是 | 否 | 否 | 否（直接 load 转发，不经引擎） |
  | alloc（多 store） | 用户 store，任意多个 | **否** | 否 | 否 | 否（多 store；cleanup 体内 store 也不可） |
  | loop-switch operand | head store + dispatch store | **否** | 否 | 否 | 否 |

- **不在单写引擎里的**：`value_container` 是“每路径单写、多个静态投递点”，要按投递点分组；它的
  cleanup reader 走独立的 `deliveries_outside_cleanup` 证明，不套单写引擎。`call_result` 的 `.direct`
  loop-switch 槽在环内被重写，不能提到环前；`alloc` 的单 store 形状已由 `forwardAllocLoads` 做同段
  load 转发，多 store 仍需要 reaching-definition／别名分析；loop-switch operand 的 head load 是多写槽
  的当前值，不是单写槽的共享 load。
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
  value_container 是“每路径单写”的扩展（同 body 共同锚点 + cleanup entry 投递证明）；`alloc` 的单
  store 形状另走一条不共享、只前向替换的窄规则；其余来源先要有新的写点模型，不能按单一 def 硬套。

已排除、不列入本节的方向：`.direct` call result 的 loop-switch head load 不能替代 case body 的
reader load（head load 是调用前的 dispatch 操作数，不是刚写入槽的 call result）；兄弟臂 per-arm
在动态次数上已经最优。cleanup body 的帧槽 reader 共享已收口：单写槽用 `write_dominates_site`，
`value_container` 用 `deliveries_outside_cleanup`；规则在 `maintenance.md` §1.2.9 与源码注释，
`alloc` 多 store 的判词仍在 `closed-issues.md`。

### load 落点后续讨论项

以下是后续讨论项，不是已决定方案，也不重开 `closed-issues.md` 已裁定的方向。判据沿用
**动态执行次数优先、live range 次之**；每项落地前都要给出同机配对读数、pre-opt IR 正反钉与
受影响门的同步。register value、resume value、call result 三个来源未发现动态次数层面的明显缺口；
register value 的余量只有 cleanup entry 落点偏早，并入下面的 cleanup 讨论项。

- **value container 缺 preheader／branch 合并**：`SlotLoads.serveSlotReads` 的普通 reader 目前只走
  “同一 body 且所有投递在最早 reader 之前”的窄规则，其余形状退回 per-reader；它既不问
  `preheaderFor`，也不调 `mergeBranchGroups`／`mergeForwardGroups`，`SlotWrite.deliveries` 在
  `preheaderFor` 与 `writeReaches` 中直接被拒。于是投递在循环前、reader 在无挂起循环体内的形状
  每迭代付一条 load，arm + join 的两个 reader 也不能共享分支前的 load。讨论方向是在同段、
  投递不落在候选锚点之后的形状上补“投递覆盖”证明：每条到达锚点的路径都经过某个投递，且
  锚点到组员之间没有后一次投递；然后让 value container 复用 `cycle_container` 与 `branch`
  锚点。跨 segment 多投递、投递在环内、环内有挂起点仍按现有判词不共享。
- **cleanup entry 从“可用即前置”改为“按收益落点”**：`appendCleanupGroup` 当前只要
  `cleanupEntryAdmissible` 成立，就把该 cleanup body 的全部 reader 并到首成员的一条
  `cleanup_entry`。源码注释已写明这是位置选择而非频率测量；它只证明槽在该入口持有本 drive 的值，
  没有证明入口是动态次数或 live range 最优的锚点。单 reader、互斥两臂各读一次、arm + join 等
  形状可以把 load 放到 reader／臂内／分支点，动态次数不增而 live range 更短。
  **已核实的前提**：cleanup body 由 pass 从 Sema 记录的 `z_defer_cleanup` 片段表为独立 body
  （`src/z_lowering/BodyTree.zig`），`Emitter.emitCancelGuard` 的 cancel 分支是唯一入口，
  `EmittedBody.cancelArmEnters` 的 always-on 断言把“cancel arm 之外没有进入边”钉在发射后图上；
  join 是 `done_label`，跑完逐级退、不回 zcall 站点（`z-spec.md` §5.5「取消切断边界」）。
  每个 zcall site 的该 cleanup body 在任务中至多进入一次，进入后任务终结；三个站点只跑被取消
  站点的 live set、`post-call defer` 不跑由 `tests/cancel-cleanup-two-sites.zig` 钉住。cleanup
  body 内不可能有挂起点：`lib/std/zig/AstGen.zig` 的 `z_defer_depth` 拒绝 defer／errdefer 内的
  `@yield`／`zcall`／`zfor`，`tests-reject/rej-defer-suspend.zig`、
  `tests-reject/rej-defer-zcall.zig`、`tests-reject/rej-zfor-in-defer.zig` 等是复核钉。
  因此 cleanup body 内的循环与分支应按常规 body 的策略在**同一 cleanup 域内**选
  `groupByBody`／`preheaderFor`／`mergeBranchGroups` 锚点，包括 `cycle_container` 与 `branch`，
  不必无条件提到 cleanup entry；只有重复读者或同路径多组确实因入口合并而减少动态次数时才保留
  entry。仍需改造的是查询入口而不是语义：`SuspensionGraph` 故意没有 cancel arm 边，cleanup
  body 没有常规 drive root（`fallOffBody` 对它返回 `no_node`），`anchorDominatesReader` 按 cleanup
  域拒绝跨域支配。cleanup 域内的 preheader 证明要把 drive root 换成该 body 的首成员，并让
  `cycleContainer` 停在 cleanup 边界而不是 abort；单写来源的 `writeReaches` 需经 `cleanupSite`
  的 owning zcall 代理，不能让 cleanup 外的锚点覆盖 cleanup reader。
  现有 `cancel-cleanup-*` 与 `zfn-param-cleanup-outside` 钉子需要同步，门不能只数静态 load。
- **alloc 单 store 跨 body 与 preheader**：`BodyPrologue.allocForwardShape` 要求所有 load 与唯一
  store 在同一 ordinary body；store 在父体、直接 load 在无挂起循环体内时被整体拒绝，回到
  per-load。窄规则已有的别名与写干扰证明（地址不逃逸、store 支配首 load、首 load 支配后 load、
  区间内无 call／未建模写／第二次 store）足以支持把同 body 限制放宽为跨 body 支配，并把存活的
  首 load 在可证明时移到循环 `preheader`。这一改动要同时处理 `PlanTables.alloc_forwarded_loads`
  与 emitter 的 moved-load 发射，并用“store 在环内”“环内有 call／原子写”等反例钉住边界。
- **param entry 拆分**：`insertSlotLoads` 的 entry 吸收通常保证动态次数最少，且
  `PlanTables.param_entry_load` 让 store-delivery 的 param 根复用同一条 load。若某参数没有
  `DeliveryRoot.param`／delivery-root 消费者，且普通 reader 只形成一个组，可以保留普通 body
  load，并让 cleanup reader 使用自己的 `cleanup_entry`：普通路径与 cancel 路径仍各一条 load，
  live range 更短。存在 delivery-root 时必须保留 entry，否则续点会重新读槽，第一指标反而变差。

### zfn 运行时调试信息：断点和 bt 可用，参数/局部不可打印

- **顺序（用户裁定 2026-12-01）**：load 主线收口后做；load 主线已收口，本项是当前下一项。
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

### AIR 操作数载荷视图：单点 schema 与 Data/extra 漏参考审计

- **现状**：`Air.Inst` 的 `tag`、`Data`、`extra` 是分离的表示；`Data` 是无标签 union，`extra` 是共享的
  `u32` 池，`tag → Data 成员`、`Data.payload → extra 记录`、extra 内部 Ref/长度/trailing 布局都靠约定。
  `try_ptr` 这类“操作数只在 extra 里”的形状，若 walker arm 读错或漏读，`scanMissedRefs` /
  `findRefPayloadOffset` 只扫 `Data` 看不出残留。
- **方向**：在 pass 内加只读 `InstSchema` + `InstView` 投影，不改 `Air.zig`：schema 是唯一的
  tag→payload 表，`payloadAs`/`dataAs` 返回合并的 typed `Payload` 或 schema 校验的 `Data` 成员，
  `rawData()`/`rawExtra()` 只留给 schema/审计/gate；所有 consumer 按 form 读，tag 目录只留在
  `InstSchema`。四模块边界（`AirView`/`AirWriter`/`InstView`/`InstWriter`）见设计档 §3.6。
- **可增强**：漏参考审计已从 Data-only 扩展为“Data 有效载荷窗口 + schema 声明的 extra 头/trailing
  窗口”，并带 region 区分；`PayloadWindow` 已被 schema 吸收（窗口宽度从行推导），operand walk 的
  tag 目录也已退役（两半都按 form 读，见下）；载荷消费者已全部迁 `payloadAs`（清单见下）。
  收尾（用户 2026-12-04）：`Data` 成员读迁 `dataAs`、switch 全 typed、z 三头进 `PayloadForm`、
  软解码搬 `InstView`、最小 `InstWriter`、`AirWriter` 硬化。
- **边界**：不改上游存储模型，不把 `extra` 改成 per-instruction slice，不盲扫整个共享 `extra` 池；
  视图只保证 consumer 层类型安全，schema 与 writer 的对账靠 gate（不引入生成器）；Ref 支配、类型、
  body 范围等 IR 语义仍由现有检查负责。
- **验收**：schema 覆盖每个 tag；新增 tag/字段要么编译失败、要么 gate 变红；`try_ptr`、`UnionInit`、
  `Call`、`ZSpawn`、`Asm`、`Shuffle` 等 extra 形状有正反钉；审计的负例能命中 Data 与 extra；现有
  语料、`run-unit`、`gates`、`release-lowering`（触及 `Air.Inst.Data` 读写面时）行为不变。
- **详细设计**：`docs/discussions/2026-12-03-air-inst-view-schema.md`（目标/非目标、schema 形状、
  单点边界、漏参考审计的覆盖与不能覆盖项、现有逻辑增强清单、实施顺序与开放问题）。
- **状态**：open，收尾实施中（用户 2026-12-03 裁定先落地，2026-12-04 裁定上层全部走 typed）。已落地：只读 `InstSchema`（tag →
  `Air.Inst.Data` 成员的唯一表，含 `PayloadForm`）与 `InstView.Data`/`Payload`（Data、固定 extra、
  trailing Ref/mask、简单 body index、switch case/else 与 `Window`/`SwitchCase` handle），
  `InstView.fieldPtrOf` 已切到该投影；视图层拆为 `AirView.zig` raw 读取与 `InstView.zig` typed
  投影（文件根类型 `InstView`）。门已同批对账：`check-air-data-lockstep.py` 的 `schema_agreement`
  对 `Air.zig` 文档、`InstSchema.rows` 与 walker；`check-walk-lockstep.py` 的
  `schema_payload_agreement` 对固定 extra、trailing Ref/mask、简单 body index 与 switch case 行。
  漏参考审计已接入只读窗口枚举（Data、固定 extra 头、trailing Ref/body/switch/mask；`InstView`
  单测覆盖）：`scanMissedRefs`/`findRefPayloadOffset`/`findPayloadRefIn` 的 Data 窗口改由
  `InstView.dataMemberBytes` 按 `InstSchema.rows` 定界（旧表的 `inferred_alloc` 整 payload 窗口随之
  收窄到成员的 2 字节），extra 窗口仍由 schema 枚举，日志带 `payload_kind=data|extra` 与 `u32` word
  offset。`PayloadWindow` 的 narrow/code_cited 两表已退役：窗口宽度从 schema 行推导，8 条未文档化
  窄成员行的 writer citation 随行迁入 `InstSchema.rows`；`air-data` 现在对账上游文档、schema 行、
  walker 的 form 解码与 citation 四项（原窗口表的 doc/cited 两表检查随之退役），牙齿改为 doctored
  schema 行、缺失 citation 与错成员 form arm 三例。
  `Operands.visit` 的 tag 目录也已退役：Data 半边按 `InstSchema.dataForm` 的 18 个 form 各一臂
  （9 个 reflect、9 个 skip，`ty_pl` 不读——预留 block 槽的 `Data` 还是 `undefined`），extra 半边按
  `PayloadForm` 的 23 个 form 各一臂；tag 只在 `visit` 里读一次做两次 schema 查询，新增 tag 是
  schema 行而不是 walker 编辑。`visitExtra`/`leadingRefCount` 的 tag 表随之消失（`visitRefs`/
  `visitFixedRefs` 仍是窗口的唯一索引点）。四个上游 builtin（`wasm_memory_size`、`work_item_id`、
  `work_group_size`、`work_group_id`）原先被走查拒绝，现在按 schema 照常解码：Sema 给它们写
  `operand = .none`，liveness 也不读该成员，走查多读一个空槽是安全方向（多读只会让值活得更久），
  `walk` 门用 `LIVENESS_SILENT` 从 `Sema.zig` 的 writer 证明槽为空。`Shape.instruction` 因此失去
  唯一由程序形状产生的来源，改归 `internal.check.operand_walk`（走查覆盖自检的 ICE note）。
  载荷消费者已迁移（`InstView.payloadAs`）：`LoweredTry`、`Delivery`、`TaskDrive`、
  `EmissionOrder`（spawn first call）、`Emitter`（cond 提示）、`EmittedBody`（struct field）、
  `AllocStorage`（bin 与两种 field-pointer）、`CallSite`/`TaskSpawn`（实参表走窗口与按位读，
  不再绑定 `air_extra` 切片）、`InstLoc`（两条镜像体走查、cond/try/switch 臂、cleanup 与
  单体容器）、`BodyTree`（注册、按 id 回读、switch 臂）。`z_call` 头成为 `ty_pl_z_call` 载荷
  形式（5 处 cleanup 区间解码收口，空区间用 null 表达 `cleanup_len == 0` 的契约），
  `SwitchCase` 带 case 下标。`BodyTree.walkBody` 仍走 raw 层：它先对 live 表证明窗口再解码，
  这样 Sema 写坏的载荷是具名审计而不是视图内 panic。`air-data` 新增 `payload_readers`：schema
  建模的记录只经 `payloadAs` 读取，`air_extra` 的词表只在拥有它的层被取（白名单：
  `InstView`/`AirView`/`Operands` 三个 raw 层文件、`AirWriter` 与 rollback，以及
  `BodyTree.walkBody`（审计取表）、`AirChecks.checkLowered`（主头解码）两个函数）；直接 `len` 读不触及词故豁免，别名在“取表”
  处就被拦下，保留位原地写走 `AirWriter.setExtraWord`。牙齿：raw `headerOf`、`air_extra` 切片、
  `air_extra` 别名与白名单失效四例红，只有 `len` 读的绿侧钉住豁免边界。
  仍走 raw 读取的两类（收尾项）：switch 派发（`unwrapSwitch` 的 case 项/提示权重是语义比较，
  不是载荷窗口）与 `ZLabel`/`ZBr`/`ZCondBr` 三个只带 id 的头（schema 未建模，`headerOf` 即其
  类型化读取）。收尾把它们都迁 typed：switch 走 `payloadAs(.pl_op_switch)` + `caseCursor`，
  z 三头进 `PayloadForm`。
  验证（2026-12-03，build 指纹
  `cd57de9a726134fa27a3736c2cc94e104953e0ff8e881e22f6e0910a1f7cd754`）：全量 `run-tests`
  773/773、`run-reject` 124/124；`run-unit` 144/144（`z_lowering` 过滤 95/95；新增 2 例：
  “空操作数槽的 builtin 按 modeled 走”和 `z_call` 清理窗口的空/非空解码）；`gates` pass=54
  red=0 skip=0；牙齿 168/168；`run-cross-targets --suite wasm` 16/16（`zprobe` 的 zfn 体现在含
  `@wasmMemorySize`）。
  取表规则与 `AirWriter.setExtraWord` 落地后（build 指纹
  `ccd6e190d1025ed79d9ee28ee1ab4cdac77f3aeb96e2dd3467bbb9cfdc26b499`）：`run-tests` 773/773、
  `run-reject` 124/124、`run-unit` 144/144、`gates` pass=54 red=0 skip=0、牙齿 171/171、
  `run-cross-targets --suite wasm` 16/16。
  读侧收口：Data 表覆盖全部 221 个 tag，`PayloadForm` 覆盖全部带操作数/窗口的 extra，
  消费者只经 `InstView.payloadAs` 读取，`air-data` 的 `payload_readers` 把边界钉住。收尾
  （用户 2026-12-04）把最后两类也收口：三个 z 头进 `PayloadForm`（见下方条目）；83 处 `Data`
  成员标量读迁 `InstView.dataAs` 并设门——`dataAs` 用 `InstSchema.dataForm` 校验 tag→成员，
  错成员在此 ICE；上线后上层禁止 `AirView.dataOf`（`air-data` 的 `data_readers` 规则）。
  设计档 §3.6 记录四模块边界，§9 记录收尾清单。
  同步面见 `docs/maintenance.md` §1.0/§1.2.3/§1.2.4。

### 三个只带 id 的 z 头：是否进 `PayloadForm`

- **现状**：`z_label`/`z_br`/`z_cond_br` 在 `InstSchema` 的 Data 表里（分别 `.ty_pl`/`.ty_pl`/
  `.pl_op`，221/221 无遗漏），缺的只是 `PayloadForm`：`Air.ZLabel{id}`（`ZBr` 是它的别名）与
  `Air.ZCondBr{then_label, else_label, branch_hints}` 没有 Ref、没有窗口，而 `PayloadForm` 的
  语义一直是“操作数词 + 尾随表 + body/switch 窗口”，walker 与漏参考审计对它们无事可做。因此
  `EmittedBody` 的 4 处（`z_br.id`、`z_cond_br` 两个 label 与提示、`z_label.id` ×2）仍用
  `AirView.headerOf`，`air-data` 的 `payload_readers` 因此保留“记录未建模即可 raw 读”的口子。
- **裁定（用户 2026-12-04）**：建模。收益是**均匀性**而非新增安全（字段名本来就由 Zig 检查，
  纯标量 form 不增加窗口防护）：边界规则从“除这三个记录外不得 raw 读”变成无例外，schema 对
  “每个 tag 的完整载荷形状”不再需要 caveat。
- **成本**：3 个 `PayloadForm` 成员 + 3 行 schema 改动（`payload_form`）+ 3 个 `Payload` variant
  + 3 个 `payload()` 臂 + `visitExtraHalf` 3 个 skip 臂 + `hasExtraOperandRef`/`forEachAuditWindow`/
  `InstSchema` 的 comptime `expected`（DataForm ↔ payload form）各加一项；walk 门不加
  `EXTRA_TABLE` 行（skip 臂无 Ref），但 form 覆盖检查要求 3 个 skip 臂。运行时零成本（按需解码）。
  原条目写的 `PAYLOAD_DATA_FORMS` 不存在；`air-data` 打印的 `modeled=` 数的是记录名，所以是
  +2（`Air.ZLabel`/`Air.ZCondBr`；`ZBr` 是 `ZLabel` 的别名），不是 +3。
- **验收**：`EmittedBody` 四处改读 `payloadAs`；`check-walk-lockstep.py`、`check-air-data-lockstep.py`
  仍绿（`modeled` 记录数 +2）；`air-data` 删除“未建模记录可 raw 读”的口子，白名单缩到 raw 层
  文件与 `InstWriter`（软解码搬走后没有函数例外）；`run-tests` 773、`run-unit`、牙齿全绿。

### AIR 写路径：`InstWriter` 的最小面与 `AirWriter` 硬化

- **裁定（用户 2026-12-04）**：做**最小** `InstWriter`，与 `InstView` 分开；不做全量 schema 派生
  的 append/re-point writer。四模块边界（`AirView`/`AirWriter`/`InstView`/`InstWriter`）的职责、
  API 归属、使用时机与依赖方向见设计档 §3.6。方向是单向的：`InstWriter → InstView + AirWriter`，
  `AirWriter → AirView`；`AirWriter` 不 import `InstView`/`InstSchema`，`AirView` 不 import 其它三个。

- **现状（谁在写）**：
  - `AirWriter`：`appendInst` 与类型化 appender（`appendZCondBr`/`appendSwitchBr`/`appendZLabel`/
    `appendZBr`/`appendCall`…）追加新指令；`setTag`/`setPayload`/`setBlockBody`/`setMainBody`/
    `dataPtrOf`/`setExtraWord` 原地改 tag、payload 指针、body 指针与保留位。
  - `Operands.RefRewriter`（`writableRef`/`writableExtra`）：原地改 Ref 字段，是 `walk` replace
    模式的唯一写入口（保留，不归 `InstWriter`）。
  - `InstLoc`：`writeBodyAt`/`spliceAtLoc` 拼装，加 4 个重序列化（`writeValueContainerBody`/
    `writeCondArmBody`/`writeSwitchBody`/`writeCleanupBody`），加 `replaceZWithNoOp`
    （`dataPtrOf(...).* = .{ .no_op = {} }`）与 `Air.setZCallCleanupRange`。
  - `BodyPipeline`：z_task→形参改写（`dataPtrOf(...).* = .{ .ty_op = ... }`）与 `setTag`。
  - 触发者：spawn 展开（`TaskSpawn`）、drive 展开（`TaskDrive`）、try 下降（`LoweredTry`）、
    挂起点拼接（`SuspensionGraph`/`EmissionOrder`/`InstLoc`）、cleanup 重指（`BodyTree`）、
    emitter 发射与追加（`Emitter`）、形参 store/load 插入（`BodyPrologue`）。

- **边界（AirWriter vs InstWriter）**：
  - `AirWriter` = raw 写层：知道上游 `Air` 的 word 布局、reservation、无 gap、hint 打包；负责
    append 整条指令/整条记录、`setBlockBody`/`setMainBody`（整条 `Air.Block`，不解旧载荷）、
    switch payload 编码。构造面（typed appender/`setBlockBody`/`setMainBody`）是可给上层的 API；
    storage 原语（`dataPtrOf`/`setTag`/`setExtraWord`/`setPayload`/`appendSwitchPayload`）只给
    `InstWriter` 与自身。
  - `InstWriter` = typed 写层：先经 `InstView.payloadAs` 读懂旧载荷，再写新记录/新臂；不直接碰
    `sema.air_instructions`/`air_extra`；不重复布局算术。最小面：`setDataAs`/`setTagAs`、
    `replaceInlineBody`、`replaceCondArm`、`replaceSwitchArm`、`setZCallCleanup`。
  - 判据：**“append 一条新记录”归 `AirWriter`；“先按 schema 读懂旧载荷再改写”归 `InstWriter`。**
    `setBlockBody` 看着像重写，但它只是 append 一条新 `Air.Block` 再指过去，不读旧载荷，所以留在
    `AirWriter`。

- **本轮落地（最小面）**：
  - `setDataAs(sema, inst, comptime form, value)`：校验 `InstSchema.dataForm(tag) == form`，写入
    `Data` 成员；替换 `BodyPipeline.lowerZTaskInst` 与 `InstLoc.replaceZWithNoOp` 的
    `dataPtrOf(...).* = ...`。`setTagAs(sema, inst, tag, comptime form, value)` 把 tag 与 `Data`
    一起改，并校验**新** tag 的 form（两个改 tag 的站点都不再直接调 `AirWriter.setTag`）。
  - `replaceInlineBody`：替换 `writeValueContainerBody` 的 inline 分支（保留 `func`，reserve
    header+body，`setPayload`）；block 分支继续走 `AirWriter.setBlockBody`。
  - `replaceCondArm`：替换 `writeCondArmBody`（`payloadAs(.pl_op_cond_br)` 读旧臂/提示，reserve
    header+both arms，append，`setPayload`）。
  - `replaceSwitchArm`：替换 `writeSwitchBody`（typed `Switch` 迭代，组装 `CaseRecord`，调
    `AirWriter.appendSwitchPayload`，`setPayload`）。
  - `setZCallCleanup`：替换 `Air.setZCallCleanupRange`（校验 `ty_pl_z_call`，写 cleanup 区间）。

- **switch 编码收口**：从 `AirWriter.appendSwitchBr` 抽出
  `appendSwitchPayload(sema, records: []const CaseRecord, else_body, else_hint) -> offset`
  （reserve 一次、写 header/hints/cases/else、gap 断言）；`appendSwitchBr`（新建）与
  `replaceSwitchArm`（重写）共用。`InstView.Switch` 只解码；`InstLoc.writeSwitchBody` 的
  `rebuilt_words` 账消失。`Switch` 导出 case 窗口（`caseCursor`/`elseBody`）与逐 prong hint
  （`hint(idx)`/`elseHint`）；`InstWriter` 在 reserve 前把 case 窗口拷成自有列表（见下条）。

- **`AirWriter` 残留风险与硬化（一并做）**：
  1. **借用切片**：`appendCall`/`appendCondBr`/`appendSwitchBr` 都是先 reserve 再读调用方切片；
     切片若指向 `air_extra`（`BodyRef.get()`/`Switch` 窗口）会在 reservation 后悬空。今天的调用方
     都传自有列表/栈字面量，`appendBodyWords` 也写了这条契约，但另外三个没写。加 `assertOwned`
     （对比 `air_extra` base/len，命中即 ICE），三个 appender 各调一次；负例用单测与牙齿钉住。
  2. **in-place 无 form 校验**：`dataPtrOf`/`setTag`/`setPayload` 靠调用点手工配对。`setDataAs`/
     `setTagAs` 收掉 `Data` 成员与“改 tag + 写 Data”的形状；`setPayload` 仍在 `InstWriter` 内部
     配对；gate 把 storage 原语限制在 `AirWriter`/`InstWriter`。
  3. **switch layout 三份**：`appendSwitchBr`、`writeSwitchBody`、`InstView.Switch` 各一套。抽
     `appendSwitchPayload` 后编码一份；`check-walk-lockstep.py` 的 composite switch 行扩成对账
     case/hint/else 顺序与 `Air.SwitchBr` 常量。
  4. **`appendInst` 字面量与 `setMainBody` 边界**：上层还有 14 处 `appendInst(.{ .tag, .data })`
     字面量，tag/member 写错是静默类 -> `air-data` 检查字面量的 `.tag` 与 `.data` 成员等于
     `dataForm(tag)`；`setMainBody` 直写 `air_extra[main_block]` 加两行 bounds abort。

- **不做全量 writer**：全量 schema 派生的 append/re-point 原语没有第二个消费者；`AirWriter` 的
  typed appender 已覆盖指令创建。重开判据：出现第二种需要“form ↔ 整条记录”配对的写形态，或
  `InstWriter` 需要 `InstView` 的大部分私有面时，再考虑合并/扩展。

- **验收**：switch 编解码只有一处 layout 算术；`dataAs` 覆盖 83 处且 gate 变红；`childBodies`
  软解码接管 `BodyTree.walkBody`；`assertOwned`/`setMainBody`/`appendInst` 门/审计红侧各有测试或
  牙齿；`check-borrow-lifetimes.py` 覆盖新句柄；`assertLowered` 与 body tree 审计不变；
  `run-tests` 773、`run-unit`、`gates` 54、牙齿全绿。

- **顺序**：docs -> `dataAs` + 83 处 -> switch/软解码/z 三头 -> `InstWriter` + `AirWriter` 硬化
  -> gate/牙齿/单测 -> 全量水线；之后进 zfn 调试信息。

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
  `installGroupedLoads`。差别是参数路径多了 entry fallback 和 summary reason。参数特例本身由
  “通用 load 引擎：单写槽的边界”记录，不在这里重开；重复的是步骤顺序，新增合并步时要在两处
  同步。
- **现状**：`groupByBody` 对传入的 readers 切片原地排序，签名没有表现这个副作用。当前调用方传的
  都是临时列表，因此没有踩到别名形状。
- **现状**：`ReaderGroup.members` 的所有权在多处靠 `appendSlice` 后把源置 `.empty` 手工移交
  （`appendCleanupGroup`、`appendValueContainerOrdinaryGroups`、`insertSlotLoads` 的 entry 组）。
  逻辑正确，但新增路径漏一次移交就会 double-free 或 leak。
- **现状**：公开入口用私有参数类型（`SlotWrite`、`CleanupProof`、`LoadAnchorKind`、`ReadSource`），
  调用方靠推断字面量传入。目前只有 `BodyPrologue` 一个消费者，契约实际写在注释里。
- **方向**：把两条路径的步骤顺序收进一个内部 pipeline，policy 只决定拒绝 preheader 后是否建
  entry 组；把原地排序写进 `groupByBody` 的文档（或改为内部复制）；把成员移交收成一个 helper
  或写成 `ReaderGroup.members` 的字段不变量；在模块 doc 加一张“入口 → 允许的字面量组合”表。
- **边界**：不拆文件，不改判定或事件 token，不为假想的第二消费者提前公开私有类型；文件职责见
  `docs/maintenance.md` §1.0。已关的合并方向见
  `closed-issues.md` 的“同段兄弟 body 的帧槽 reader 互斥合并”“同一 frame 槽跨 segment 的容器
  load 共享”与“在发射序阶段建指令级 dominator 树”。分组与合并的图查询成本沿用上一节的缓存
  条目，不在这里另立性能事项。
- **验收**：新增合并步骤只在共享 pipeline 中出现一次，两条路径的次序仍一致；`pub-visibility`
  对本文件无多余 `pub`；`pub-visibility`、`placement-reach`、`alloc-storage-reach`、`param-load`、
  `register-value-load`、`call-result-load`、`resume-value-load`、`value-container-load` 与
  `live-across-suspend-reach` 保持绿。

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

### gates.sh 并发运行裁剪掉在跑的运行目录

- **现象**：两个 `gates.sh` 并发时，后启动的一次在 `zig_co_trim_all` 等 cache 锁之前已经执行
  `zig_co_run_dir` + `zig_co_run_prune`。默认 keep=1，于是先启动、仍在写的 `run-gates-<stamp>/`
  被整目录删除。先启动那次的 gate 子进程随后写 `gate-*.log`／`gate-*.meta` 报
  `No such file or directory`，汇总读不到 meta 后 `read -r rc ms` 得到空值，报 `ms: unbound
  variable`。现场只剩后启动那次的运行目录。
- **根因**：`work/gates.sh` 在取得任何锁之前先创建并裁剪本套件运行目录；全组 flock
  （`zig_co_trim_all`）虽然在后面会让两次 gates 串行，但裁剪窗口已经过去。`work/run.sh` 是先
  `zig_co_lock` 再 `zig_co_run_dir`／`zig_co_run_prune`，同一 suite 的矩阵没有这个窗口。
- **候选修法（未实施）**：把 `zig_co_trim_all || exit 2` 提到 `zig_co_run_dir`／
  `zig_co_run_prune` 之前，复用已有全组锁覆盖运行目录裁剪；或按 `docs/conventions.md` §4.1 的
  锁口径，在 gates 自己的 `RUN_ROOT` 旁用 `zig_co_lock "$RUN_ROOT/run-gates.pid" "gates run"`，
  取得后再建目录与裁剪。两者都做也可，但先确认嵌套 gate 的 `ZIG_CO_RUN_ROOT` 不会让 pid 锁误判。
- **边界**：不改 `dir.sh` 的保留规则（按计数、当前运行按路径排除、每套件独立根）；不因这次
  现象调大默认 keep；不改 cache 组锁的继承语义。
- **验收**：并发启动两次 `gates.sh`，先启动的一次必须完整产出摘要，后启动的一次要么等待且不
  剪前者目录、要么按锁口径 rc=2 退出；`work-tree` 门仍绿；复现至少覆盖一次 `--quick` 或
  `--only` 与默认并发。

### pub 可见性门的盲区：逃逸出文件但不可命名的类型

- **现象**：`src/z_lowering/InstView.zig` 的 `Window(comptime T: type) type` 是私有工厂，返回的
  struct 里 `get`／`cursor`／`range`／`WindowCursor.next` 带 `pub`，消费者在别的文件里
  `call.args.cursor()`、`arg_cursor.next()`、`switch_case.body.get()` 真实调用它们；
  `check-pub-visibility.py` 仍判 “named by no other file”，`audit-pub-visibility.py --apply`
  会把四个 `pub` 删掉并让构建失败。当前绕法是把读取入口提到文件根
  （`windowWords`／`windowAt`），见 `InstView.zig` 的同名函数。
- **根因**：门的既有规则是两条互相覆盖的判据。一条是“方法调用只凭名字保守保留”（首参是
  `@This()` 时接收者类型不可推断）；另一条是“`pub` 属于一个没有任何公开声明能暴露的容器时，
  无论裸名出现多少次都算多余”。这里第二条压过第一条：容器是一个**私有泛型工厂体**里的
  `return struct`，并且它逃逸的方式是 `payloadAs` 的返回类型 `@FieldType(Payload, form)`
  （私有 union 的字段类型）——门解析“公开签名／字段／根别名”时看不到这条逃逸路径，于是把容器
  判成不可达。可实际可达：消费者不命名类型，只持有值。
- **反向证据面**：门的文档声称“a red row is a real surplus”，这一行反例说明该断言对
  “值可达、名字不可写”的类型不成立。`--apply` 是改写器，误判会直接破坏构建，而不是多留一个
  `pub`。
- **候选修法（未实施）**：把“容器是否离开文件”的判据放宽到“有公开声明返回它、或返回一个
  含它作为字段的私有类型”，即解析 `@FieldType`／`@TypeOf` 这类内建派生返回类型并跟踪其字段；
  另一条更保守、更小的修法是把“容器不可暴露”从“该删除”降级为“无证据”，此时方法的裸名规则
  会把真实调用算作证据（这正是门文档里已经写下的第一条保守形状）。两条都需要先给出牙齿：
  一个 `return struct` 私有工厂 + 跨文件方法调用必须绿，一个真正没有人调用的嵌套 `pub` 必须红。
- **边界**：不改“方法裸名保守”与“`const`/`var` 类型不可解析时按名保留”两条既有保守规则；
  不放宽“静态函数、容器、命名空间级 `const` 必须经命名空间选择”的严格面；不改
  `--apply` 的改写范围。
- **验收**：`InstView` 的窗口方法恢复成 `pub` 方法后门仍绿；一个把私有工厂返回值当接收者调用的
  牙齿绿；一个无人调用的嵌套 `pub` 牙齿红；`check-pub-visibility.py` 与
  `audit-pub-visibility.py --apply` 对同一棵树结论一致。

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
  保持绿；新增 tag 时相应门或语料先变红再恢复。本轮因 `gates.sh` 并发竞态未复跑这些门，不作为
  本轮通过结论。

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
  `log-schema` 保持绿。工作区里 `InstView` 审计切换尚未收口，本轮不作为通过结论。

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
  signature proof 能挡住外来 frame 输入。本轮未跑这些门，不作为通过结论。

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
  `placement-reach` 保持绿；新增 store delivery 形状时相应语料先红再恢复。本轮未跑，不作为通过
  结论。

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
  `role-coverage` 红，再补同段/跨段用例恢复。本轮未跑，不作为通过结论。

### 类型查询 builtin 的值操作数：调研完成，暂不实施

- **裁定（用户裁定 2026-12-04）**：先调研记档，后续再处理；本条不改变文首的当前处理顺序。动机是去掉
  `@sizeOf(@TypeOf(x))`、`@typeInfo(@TypeOf(x))` 这类只说明“问的是哪个类型”的嵌套，像 C/C++ 的
  `sizeof expr` 一样直接按值提问。
- **现状（2026-12-04 探针，stage3 指纹 `cd57de9a726134fa27a3736c2cc94e104953e0ff8e881e22f6e0910a1f7cd754`）**：
  `lib/std/zig/BuiltinFn.zig` 只登记 builtin 名字与参数个数，不记“参数必须是 type”。限制来自
  `lib/std/zig/AstGen.zig` 的 `builtinCall`：`simpleUnOpType`、`hasDeclOrField`、`offsetOf` 和 `.FieldType`
  臂调 `typeExpr`，后者经 `coerced_type_ri` 把实参强制成 `type_type`，因此非 type 值在 AstGen 就被拒
  （`@sizeOf(value)` 实测报 `expected type 'type', found 'u32'`）。`@typeName` 是例外：它走 `simpleUnOp`
  的 `.rl = .none`，实参原样进 ZIR，由 `src/Sema.zig` 的 `zirTypeName` 用 `resolveType` 拒绝。
  其余九个 handler 同样以 `resolveType` 取操作数。`@field(lhs: anytype, ...)` 已经接受值（实测编译通过），
  是本改动的现成先例。
- **纳入范围（10 个纯查询）**：

  | builtin | 当前 AstGen 入口 | 当前 Sema handler | 值操作数的等价写法 |
  |---|---|---|---|
  | `@typeInfo` | `simpleUnOpType` → `typeExpr` | `zirTypeInfo` | `@typeInfo(@TypeOf(x))` |
  | `@sizeOf` | `simpleUnOpType` → `typeExpr` | `zirSizeOf` | `@sizeOf(@TypeOf(x))` |
  | `@bitSizeOf` | `simpleUnOpType` → `typeExpr` | `zirBitSizeOf` | `@bitSizeOf(@TypeOf(x))` |
  | `@alignOf` | `simpleUnOpType` → `typeExpr` | `zirAlignOf` | `@alignOf(@TypeOf(x))` |
  | `@typeName` | `simpleUnOp`（已是原样操作数） | `zirTypeName` | `@typeName(@TypeOf(x))` |
  | `@FieldType` | `.FieldType` 臂 → `typeExpr` | `zirFieldTypeRef` | `@FieldType(@TypeOf(x), "f")` |
  | `@hasField` | `hasDeclOrField` → `typeExpr` | `zirHasField` | `@hasField(@TypeOf(x), "f")` |
  | `@hasDecl` | `hasDeclOrField` → `typeExpr` | `zirHasDecl` | `@hasDecl(@TypeOf(x), "f")` |
  | `@offsetOf` | `offsetOf` → `typeExpr` | `zirOffsetOf` | `@offsetOf(@TypeOf(x), "f")` |
  | `@bitOffsetOf` | `offsetOf` → `typeExpr` | `zirBitOffsetOf` | `@bitOffsetOf(@TypeOf(x), "f")` |

  后五个的第二参数仍是 comptime 字段名，形状与参数个数都不变。
- **统一判词**：操作数是 type 值时保持现有语义（`const T: type = u32; @sizeOf(T)` 仍是 4，而不是问
  `@sizeOf(type)`）；否则取该值的静态类型（`sema.typeOf`），等价于在调用点手写 `@TypeOf(value)`。
  不做解引用、peer type coercion、optional/error-union 拆包：指针值问到的就是指针类型；`anytype`
  实例化带来的 generic poison 要走现有诊断，不得变成 unwrap panic。这条规则只放宽上述 10 个 builtin
  的操作数，不放宽普通 `comptime T: type` 形参，也不改全局 `typeExpr`——
  `test/cases/compile_errors/struct_init_passed_to_type_param.zig` 钉住的“结构体值不能进 type 形参”仍在。
- **不纳入**：`@TypeOf` 本身已是 value→type；`@field` 已接受值；`@Type`／`@This`／`@Frame` 不是“对类型提问”
  （`@Frame` 收的是函数值）。`@as`、cast/`@bitCast`／`@ptrCast` 族、`@Vector`、`@atomicLoad`／
  `@atomicStore`／`@atomicRmw`、`@cmpxchg*`、`@select`、`@shuffle`、`@mulAdd`、`@cVaArg`、`@extern`、
  `@unionInit`、`@splat`、`@fieldParentPtr`、`@errorCast` 的 type 参数决定结果类型、实参 coercion 或 ABI；
  在那里放一个值会产生“它是操作数还是只用来提供类型”的第二套约定。想少写那些类型是“推断/省略参数”的
  另一个议题，不借本次人体工学夹带。
- **候选实现（未实施）**：
  1. AstGen：把 `simpleUnOpType`（四个消费者）、`hasDeclOrField`（两个）、`offsetOf`（两个）和 `.FieldType`
     臂的 `typeExpr` 改成 `.rl = .none` 的 `expr`；`@typeName` 无需改 AstGen。保留实参诊断位置，尤其
     `zirTypeInfo` 当前用调用节点，要改用 `builtinCallArgSrc(inst_data.src_node, 0)` 指向第一个实参。
  2. Sema：加一个共享 resolver（实现时定名），先 `resolveInst`；静态类型是 `type` 时走现有 `analyzeAsType`
     路径，否则返回 `sema.typeOf(inst)`；generic poison 复用 `resolveDestType` 的 `genericPoisonReason`
     说明。十个 handler 统一用它取代各自的 `resolveType`。
  3. ZIR/AIR 不新增 tag 或 payload，只放宽这十个操作数的含义；`zir-lockstep` 与 `air-data` 应保持绿。
- **文档与账同步（实现时）**：`doc/langref.html.in` 的十个签名要从 `type` 改成值或类型的描述；
  `docs/fork-divergence.md` 按非 z 语言面差异的口径新增一行（与 `for` 迭代器协议同域），
  `docs/port-checklist.md` 同步上游合并检查点；用户向描述若需要，进 `z-guide.md`。
- **验收（实现时）**：每个 builtin 都有值形式与现有 `@TypeOf` 包裹形式的等价断言，并覆盖运行期值（静态类型
  已知）、编译期容器、`const T: type` 的旧语义、指针值不解引用、`anytype` generic poison 的良构拒绝；
  诊断指到第一个实参。`run-tests`、`run-reject`、`run-unit`、`gates.sh` 与 `zir-lockstep` 保持绿；
  上游 `test/cases/compile_errors` 里钉“类型位置不是 type”的 fixture 逐条复核，只有经确认的新语义才同步
  钉子，禁止为让实现变绿而改测试期望（测试纪律见 `conventions.md` §3）。本条只有调研，未跑全量，不构成
  新水线。

## 2. 当前水线（唯一基准）

指纹 `09664d3ecd78ad6c362f35ea3cd52af601ff3e69f54e0c790233da9d324dc5df`
（该次测量时的 `cat build/stage3/.source-stamp`；内容指纹，`LC_ALL=C`，跨机可比）。
这是**最后一次全量套件水线**：下面每个读数都在这一指纹上取得，不混入其它树的数字。

编译器源码后来的前进（AIR 操作数载荷视图）在 `52b0af39e9d25c1a55013bd0c97e5e7cc9cc1419c8ba3290fc46b9bf861b6c2c`
上重跑过全量 `./work/run-tests.sh` **773/773 PASS**、`./work/run-reject.sh` **124/124 REJECT**
与 `./work/gates.sh` **pass=54 red=0 skip=0 (total=54)**，另有 `run-unit.sh z_lowering` **94/94**
与 `gates.sh --quick` **36/36**；iterator 两套、unit 全量、牙齿与形状矩阵未在该指纹重跑，
读数仍是上面这份水线的。当前树的指纹以 `build/stage3/.source-stamp` 为准（`docs/` 不在指纹
范围内；任何 `src/` 编辑都会前进它），下一次全量套件运行替换本节。

本水线的读数（2026-12-03）：`./work/build.sh` **BUILD OK**（增量）。Debug 批量口径：
全量 `./work/run-tests.sh` **773/773 PASS**；`./work/run-reject.sh` **124/124 REJECT**；
`./work/suites/run-iterator.sh` **19/19 PASS**；`./work/suites/run-iterator-reject.sh`
**18/18 REJECT**；`./work/run-unit.sh` **130/130**（`z_lowering` 过滤 **81/81**）；
`./work/gates.sh` **pass=54 red=0 skip=0 (total=54)**；牙齿 `./work/tools/gates/sweep-gate-teeth.sh`
**162/162**；形状矩阵 `./work/run-shape.sh` **156/156 PASS**。本水线的 load 事件 reader 计数 key 为 `readers=`；`uses=` 是旧水线的拼写，历史读数按各自水线保留。
本水线的 preheader 锚点日志 token 是 `anchor_kind=cycle_container`（源码 field 同名）；`anchor_kind=container` 是旧水线的拼写，历史读数按各自水线保留。三类 `container` 的含义与命名规则见 `glossary.md` 的 container 条与 `conventions.md` §8.1。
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
`call-result-load`、`param-load`、`value-container-load` 与 `alloc-load` 是六条 load 路径各一道门，
resume 门同时管 frame 与 direct 两个 gear（含 `@yield` 后接 `switch` 的 `delivery` pin），param 门管
entry／body／cycle_container／cleanup／branch 五个锚点（`two-loops` 由前向合并收口，`two-loops-skippable`
由沿属主链找到的 branch 收口），call-result 门管前向收口一例（`two_loops`）、两个合成锚点各一例
（`two-loops-skippable` 的 branch 与 `labeled-block-break` 的 delivery）与 cleanup 两例，
container 门管 `.stack`／`.frame` 同 body 的共同锚点与 cleanup entry／refusal，alloc 门管单 store
同段直接 access 的转发；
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
