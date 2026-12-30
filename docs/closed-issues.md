# 已评估、不做（判词 · 重开判据）

> 本文件只收录已经评估并决定不做的方向，回答两个问题：为什么不做，什么证据能推翻它。
> 已关闭实现的判词写在承载该规则的文档与源码注释里，行为由 `tests/`、`tests-reject/` 与 gate 验证。

## 保留规则

一条记录只有同时满足以下四条，才写入或保留在本文件：

1. **可被重新提出**：它对应一个已经作出的“不做”决定，范围包括被否决的优化、重构、诊断、契约放宽
   或上游修补。没有这条记录时，后来的人很可能重新提出同一件事，并重复同样的论证。
2. **答案不在别处**：承载该规则的文档、源码注释、测试与设计记录都没有给出同一判词与理由。
   若已在别处，本条不满足：按移除规则删除副本，并把所有引用改到承载该规则的文档。
3. **删除会造成误判**：没有它，后来的人会重做已否决的工作，或把一项刻意的边界误判为缺陷或
   冗余而删掉。仅“有点参考价值”或“以后可能想查”不构成保留理由。
4. **可被证据推翻**：每条的“重开判据”给出可观测的举证门槛：具体形状、同机测量值、上游行为变化。
   没有判据的“不做”只是意见，不写入。

写入前逐条核对；第 1–4 条缺任何一条，就不写。

## 移除规则

条目命中任一条即删除，不设归档层。

- **已关闭的实现判词**：修好的缺陷、已落地的边界、当前机制的逐步说明。现在成立的规则属于承载
  该规则的文档与源码注释，行为由测试与 gate 验证；改动过程属于 git。
- **度量与旧基线**：帧字节、指令数、事件计数、墙钟、旧指纹、旧语料规模。设计推导中的测量进
  `docs/discussions/`；本文件不复述数字。
- **变更史**：何时改的、改了哪些文件或多少处、在哪个提交、谁先做的、改名前后、上一版是什么。
  这些用 `git log` / `git blame` / `git log -S` 查。
- **指向别处的重复**：同一判词已经由承载它的文档、源码注释或测试表达。删除副本并更新引用；
  引用必须可达，但可达性不构成保留重复内容的理由。
- **待办**：尚未决定或尚未完成的工作属于 `open-issues.md`。

## 写入、关闭与重开

- **关闭一条实现条目**：把现在成立的规则写进承载该规则的文档与源码注释（同一提交）；没有合适
  归属的，写进 `docs/discussions/` 作为设计记录。本文件不承接实现条目的关闭。
- **写入一条“不做”**：从 `open-issues.md` 移入本文件（同一提交），补齐保留规则要求的可观测判据。
- **重开**：按对应条目的重开判据举证，把条目移回 `open-issues.md`，并在同一提交删除这里的副本。
- **判词只写现在成立的边界与理由**：不叙述它如何被得出。测量口径与决策归属日期只在它们是
  判词成立所必需时保留（例如“用户裁定，YYYY-MM-DD”）。

## 条目格式

每条以方向名作三级标题，正文以 `**判词与依据**：` 开头、以 `**重开判据**：` 收尾；
中间按论证分段。别处按标题引用条目。

## 分析、验证与代码形状

### 按字段类型推导 ref 扫描范围

**判词与依据**：**不做：收益接近零。**
missed-ref 审计（`scanMissedRefs`、`findRefPayloadOffset`、`findPayloadRefIn`）用来发现 operand walk
漏掉的 `Air.Inst.Ref`：漏掉的引用会让放置与重写基于不完整的 use 集。当前按窗口扫描两个半边：

- Data：`InstView.dataMemberBytes` 从 `InstSchema.dataForm` 取当前 tag 激活成员的 `@sizeOf`，
  `Operands.payloadRefs` 在 `[0, size)` 内按 4 字节对齐逐 word 解码为 `Air.Inst.Ref`。窗口内不区分
  字段类型，padding 与非 Ref 字段也参与候选；`Air.Inst.Ref` 的 size/align 均为 4，真实 Ref 字段
  都落在 word 边界上。
- extra：`InstView.forEachAuditWindow` 按 `PayloadForm` 给出窗口及 `AuditWindowRole`，只扫
  `role == .operand_ref` 的窗口，窗口内同样逐 word 解码。`air_extra` 是 u32 数组，Ref 同样按 word
  对齐。

候选 word 只有通过 `toIndexAllowNone`（bit31 置位，排除 `.none` 与 InternPool ref）且目标索引
`< live_count` 才算命中。提案针对 Data 半边：按当前激活的 `Data` 成员内的字段类型推导精确区间，
只扫类型为 `Air.Inst.Ref` 的字段，跳过 padding 与非 Ref 字段。收益接近零：假命中要求非 Ref 字段或 padding 的
遗留 word 恰好通过上述过滤；最常见的 `ty_pl` 两个字段（`ty` 为 InternPool 索引，`payload` 为数组
下标）bit31 都是 0，结构上不可能命中；含真实 Ref 字段的成员扫到的是 walk 会报告的真实引用。
扫描复杂度为 O(zfn 数 × air_len)，远低于噪声。tag→成员映射由 `InstSchema.rows` 提供并由
`air-data` gate 校验，精确区间只增加按字段的区间推导与对应校验，当前没有观测到这类假命中。

**重开判据**：实测到一例假命中（成员 padding 或非 Ref 字段的遗留字节被当成 ref），且该 failure
可归因到这一层。

### 把发射后验证器的 Sema 无关半边抽成纯函数

**判词与依据**：**不做：抽取只带来可测性，还要维护第二套体形状。**
发射后验证器（`EmittedBody.check`）中的切块、重复落位、CFG、支配与可见性检查不依赖 Sema。
提案是把这些检查抽成对体接口泛型的纯函数，再用整套手写坏体做单测，不经过真实 emit。
当前 `dominatorIntervals`／`intersectDominators`／`DefinitionVisibility` 已有基于合成数据的
单测，但整体抽取没有做。这半边没有已知缺陷；端到端语料、验证器自身与 gate 已经覆盖它。
手写坏体必须与真实发射体保持同形，等于再维护一套体形状；抽取只增加测试面，不增加判别力。

**重开判据**：在控制流图／支配／可见性里发现一个语料抓不到的缺陷，且成因是这半边不能独立调用。

### 用独立解释器对照 plan 与发射体

**判词与依据**：**不做：没有独有错误类。**
提案是再写一套独立解释器执行 lowering 的 plan 语义，并把结果与发射出的体对照，相当于维护
计划语义的第二套实现。它能抓的四类问题（丢标签、形状不符、支配、对齐）已由发射后验证器
（`EmittedBody.check`）与 gate 覆盖；当前没有点出编译期与执行测试都抓不到、只有该解释器能抓
的错误类，而维护第二套语义实现的成本很高。

**重开判据**：先点出一个编译期与执行测试都抓不到、只有独立解释器能抓的错误类。

### 拆分 lowering pass 的长函数与深层嵌套（`source-metrics.py` 的 long-body / deep-nesting 测量值）

**判词与依据**：**不做：剩下的测量值是形状，不是未完成的工作。**

长尾只剩三类形状，拆开只把同一张表摊到多个函数：

① 目录：`OperandWalker.visit`（payload 形状）、`PointerFlow.useRole`／`Flow.classify`（tag 角色）、
`BodyTree.walkBody`／`EmissionOrder.recordBody`（容器种类）、`SuspensionGraph.build`（控制流边）、
`TaskAbi.Head.resolve`（head 字段逐条对表）；
② 发射相位／线性序：`expandSpawn`（decode→head/ctx/frame→first drive→splice 的顺序契约）、
`Emitter.emitBody`（tag 发射目录）、`Emitter.emitChildCall`（按顺序追加）；
③ 线性 guard 序列：`SpawnSite.decode`（拒绝序列，拆开要跳转）。

deep-nesting 同理：`locateNextExpansionRec`／`locateInstRec` 是容器分派递归的两半，
`SuspensionGraph.build` 的边目录本身多层嵌套。阈值（code > 80 行、嵌套 ≥ 5 层）与测量值由仪器给出。

回归用例与 gate 保留在代码库中：`body-containers`、`suspension-graph-arms`、`tag-placement`、`walk`、
`run-tests.sh spawn`／`zcall` 与 `zcall-frame-transfer`／`zcall-pc-store`／`zcall-tail-cancel`。

**重开判据**：仪器报出一条不属于上述三类的 long-body 或 deep-nesting，并给出函数名与测量值：
例如一个可被单个动词命名的过程超过 80 code 行，或一条非分派逻辑嵌到 5 层；或某条目录的 arm 之间
出现共享状态（不再是一臂一动作），拆开能消掉这份共享；或读者实际把某条目录／相位读成了另一件事
（给出误读位置与它会导致的错误改动）。仅“又超阈值”或“还能再小一点”不构成重开理由。

### 回收 `tests-probe/` 子目录 fixture 的内存（spawn 句柄与 `deinit`）

**判词与依据**：**不做：没有读者。**
子目录 fixture 不是任何套件的语料：`run.sh` 只扫 `tests-probe/*.zig` 顶层，各子目录由自己的驱动
（`run-coroutine-cost.sh`、`run-cross-targets.sh`）或手工 `-M` 命令运行，没有任何一处读取泄漏判定。
三个子面各有理由：`coroutine-cost/` 的分配器与 DebugAllocator 对照行就是被测面，换分配器等于改仪器。
`cross-targets/` 用静态 `FixedBufferAllocator`，没有“泄漏”这个概念，断言在目标代码生成；
`cross-module-inline/` 与 `multi-module-context/` 是手工测量 fixture，`run-probe` 不会执行它们。

**重开判据**：某个 fixture 被升格为套件常驻语料（进入 `tests/` 或某个 `run-*.sh` 的语料目录）；
届时它按 `docs/workflow.md` §4 持有 `Heap` 并释放每个任务句柄，本条随之失效。

### 给 `src/z_lowering/` 加子目录分层

**判词与依据**：**不做：平铺文件集是源码 gate 契约。**
`work/lib/lowering_sources.py` 的 `pass_paths` 用 `*.zig` glob；子目录里的文件会静默逃过所有扫描
整个 pass 的源码 gate，gate 仍绿而文件没被读。新增文件放顶层并加进 facade 的 `test` 注册块。

**重开判据**：先把 `pass_paths` 改为递归，并给每个 gate 加“目录实际文件数 = 读到的文件数”对账；
在那之前不以分层为理由新建子目录。

### 把 cancel cleanup 前移到 Sema、作为普通控制流／退出

**判词与依据**：**不做（用户裁定，2026-12-05）：把 cancel cleanup 前移到 Sema、由 Sema 合成普通
`if`／exit。** 现行 lowering 把 cleanup 当作普通 child body（body host 由 `z_call` 拥有），机制与
取舍见 `docs/discussions/2026-12-13-cleanup-child-body.md`。前移方案有三项代价：

1. **退出不能是普通 `ret`**：`Emitter.emitRet` 对非 call-site 操作数会 store 结果；`z-spec.md` §4.2
   与 §5.5 以及 `tests/cancel-cleanup-reads-result-location.zig` 锁定取消臂不写结果位置，保留上一次
   写入（`computed` 的 caller cleanup 读到的仍是调用前的 7）。合成 `ret undefined` 会在 cleanup
   之后覆盖它；合成 `ret <call-result>` 只在结果类型恰好等于函数返回类型时成立，`zfor` 的 `next`
   站点没有这样的值。保持语义需要无 store 的退出原语（新的前端 tag 或等价物），特化仍然存在。
2. **cleanup 是图外入口**：现行 lowering 把 cleanup 当普通 child body：`SuspensionGraph` 有
   `z_call -> cleanup entry` 的 cancel edge，`fillCutRows`／`closeResumeReachable` 从挂起点的全部
   successor 播种，`SlotLoads` 不再按 cleanup 域分组，所有 reader 使用普通锚点。前移到 Sema 会
   重新引入专用入口域。
3. **guard 省略会分叉**：`CallSites.collectCallTails` 的 `cancel_guard_elided` 只对无运行期 cleanup
   的纯尾站点生效；cleanup 站点移到 Sema 后，lowering 仍要为含运行期 cleanup 的站点保留 guard，
   要统一就得把 elision 也搬进 Sema／计划层，动态次数与代码量都变差。

代价与收益：cleanup 特化面包含注释与证明，前移到 Sema 需要新的控制流合成、无 store 退出原语与
walker 维护；动态执行次数没有收益（guard 仍要 task cast + canceling load + cond_br，cleanup 仍只跑
一次）；帧放置改善没有配对测量值支持。Sema 已是相对上游最大的侵入面（见 `fork-divergence.md`），
新控制流合成与新 AIR tag 只会扩大它。

回归用例与 gate：`cancel-cleanup-*`（`cancel-cleanup-reads-result-location`、
`cancel-cleanup-two-sites`、`cancel-cleanup-block-param-*`、`zfn-param-cleanup-*` 等）、
`zfor-cancel-cleanup`、`zcall-tail-cancel-*`、`cancel-defer-unwind`；带 cleanup 预期的 gate 包括
`param-load`、`block-param-load`、`call-result-load`、`register-value-load`、`zcall-tail-cancel`、
`body-container-lockstep`、`release-lowering`、`walk` 及相应 `gates-tests` 用例。若实施，更新这些
用例与 gate 是主要成本，失败模式是静默误放置。

**重开判据（只针对上述 Sema-forward 形状）**：以下任一条成立才重开；仅“少一个 body kind”或
行数下降不构成理由：

- `z-spec.md` 裁定取消臂可以写结果位置，并更新 `cancel-cleanup-reads-result-location` 与嵌套
  last-write 用例的预期；或
- 无 store 的退出原语已因另一个消费者存在，且 cleanup 入口域与 guard 省略不再需要专用 kind；或
- 出现一个可归因到当前特化的实际损失：同机配对 IR／帧字节测量值显示 cleanup reader 的保守放置
  值得改，或一个缺陷被证明源于 `.cleanup_body` 的表示；或
- `collectCallTails` 的 guard 省略被移除或统一，使 Sema 合成全部站点的 guard 不再丢动态次数。

### 把 switch 视图的 `body`／`label` 合成 tagged union

**判词与依据**：**不做：没有跨 kind 误读，改动主要落在上游类型与后端消费者。**
`Air.UnwrappedSwitch`（及其 `Case`）与 `InstView.Switch`（及其 `SwitchCase`）把两种 switch payload
合并成同一视图：body kind（`SwitchBr.Case.body_len`，inline case body）与 label kind
（`ZSwitchBr.Case.label`，label id）。每个 case 同时带 `body` 与 `label` 字段，按 kind 只有一个是
有效值：body kind 的 `label == 0`，label kind 的 body 为空。提案是把 `body`／`label` 合成 tagged
union，使错配字段无法访问。

当前没有跨 kind 误读：payload 本身按 tag 类型安全，不同 tag 分别经 `unwrapSwitch`／`unwrapZSwitch`
与 `payloadAs` 的解码入口取得对应视图；共享的 dispatch 逻辑只读两种 kind 共有的 items／ranges，
不读取 `body` 与 `label`；`InstView.Switch.elseBody`／`elseLabel` 在 kind 不符时 abort。`InstView`
单测双向 pin 了 kind 与另一字段为空（body 载荷 `label == 0`、z 载荷 `body.len == 0`），
`Air.UnwrappedSwitch` 的同一契约写在它的文档注释里。代价则落在上游 `Air.zig`：`UnwrappedSwitch`
与 `Case` 是上游类型，读 `case.body` 的各后端 switch 臂与打印器要逐个改成带标签的读法，
`fork-divergence.md` 的 backstop 行随之扩大，上游合并时这段冲突也不再是机械重放。

**重开判据**：出现一个必须同时消费 `switch_br` 与 `z_switch_br` 的调用点：共享的走查、打印或统计，
使“按 tag 分派”不再是唯一写法；或上游给 `SwitchBr` 家族也加了 label 式载荷，两种 kind 落进同一个
上游遍历；或一次真实的跨 kind 误读被定位到 `Case` 的合成字段上（给出站点与它会造成的错误 AIR）。
仅“union 更类型安全”或“少一个恒为 0 的字段”不构成重开理由。

## 语言语义与内部契约

### 内部容量上界当成工作量上界

**判词与依据**：**不做：内部容量上界不承担工作量。**
宽度上的线性工作是 lowering 本来就欠的成本，上界只拦“装不下”，不拦“写得宽”；发射后支配检查
同属此列（答案由 dominator 树给出）。现行判据在 `src/z_lowering/BodyTree.zig` 的 `max_body_nesting`
注释，宽度用例是 `tests/many-suspend-points-wide-dispatch.zig`。

**重开判据**：出现一个新内部容量上界把合法形状读成拒绝（给出 AIR、拒绝报文与宽度），或某处上界
提供了可测的 fail-fast 收益，且结构上无法改成语义判据（给出同机测量值）。

### 在声明处标记 zfn 内联（`inline zfn`、新关键字或内置函数）

**判词与依据**：**不做：内联是站点级属性。**
同一个 callee 可以同时被两条路径调用：一条是纯尾 `zcall`（可内联），一条是普通 `zcall`
（不可内联，例如站点之后还有同步代码或另一条站点）。在声明处标记会把全部调用路径一起强制内联，
堵死后一条路径；要保留它就得再给声明加一个反向标记。于是一个函数的行为由“声明标记 × 站点形状”
两维决定，其中一维完全冗余：站点形状已经是确定性的、可量化的判据（详见 `z-spec.md` §5.2 与
`docs/discussions/2026-12-08-zcall-site-inline.md` §10）。

声明处标记还有第二个代价：Zig 的 `inline` 在函数上意味着 `cc = .inline`，即没有 runtime body；
而内联必须保留 callee 自己的 body（它仍可被 `@spawn` 与别的站点调用）。把 `inline zfn` 定义成
“只表达可内联”等于给同一个关键字两套语义，定义成 `cc = .inline` 就直接拿走 `@spawn` 的能力。

**重开判据**：给出一个必须不内联的纯尾 `zcall` 站点：判据允许内联，但内联带来可观察差异或可测的
帧字节损失（举证含源码、内联前后 `frame-bytes` 的 `params`／`child` 组与 `param-load` 测量值）；
或给出同一 callee 的两条路径必须一条内联、一条不内联，而判据无法区分的形状（那会推翻“内联是
站点级属性”这条前提）。

### 为 root zfn 生成独立入口 trampoline

**判词与依据**：**不做：为它引入的编译器接缝成本高于收益。**
统一四参 ABI 已经让 root 自己的 no-crossing 参数经 `params` 的 tuple 指针传入，`Task.entry` 的
擦除签名对全部 root 同形，`TaskSpawn` 首驱与 `TaskDrive` 重驱共用这条四参入口。再生成一份独立
entry trampoline（`head.entry → trampoline → body(task, frame, result, params, ...)`）不会带来新的
传参能力，只为“每个 root 可以有自己的机器形参表”留下自由度。代价是完整的编译器接缝：lowering
结果在本仓不落库：`analyzeFnBody` 把 `air` 直接塞进 `codegen_func` job（`analyzeFnBodyInner`
只返回它），所以投递一份合成函数的 body 需要 `InternPool.Func`（`zir_body_inst` 是 `TrackedInst`）、
`Nav`（`semantics` 靠 `funcInfo(f).owner_nav` 拿 `fqn`／linkage）与一条绕过
`ensureFuncBodyUpToDate` 的“已完成 lowering 的 body”通道，都落在 Func／Nav／AnalUnit／codegen
接缝上；此外 `@spawn` 首驱要改成直接调用 body。

**重开判据**：统一的四参擦除入口表达不了某类必须的 root 形状（例如某个 root 参数必须直接占独立
机器实参，不能经 `params` tuple 传递，且该形状有可测收益），并给出配对测量值；或编译器有了一个
与任务无关的“pass 生成函数”通道（届时 trampoline 不再是新机制，重算代价后再提）。

## 编译优化与后端

### LLVM 后端 `todo(` 的四族真臂

**判词与依据**：**不做：上游缺口在当前语料零命中。**
四族：inline asm 非法约束／重名（命中即拒非法程序）；饱和浮点、向量移位标量 rhs、bitcast 向量↔
零长数组（后三者 Sema 先拒，到不了后端）。本仓只做 LLVM 目标，不为上游补后端。

**重开判据**：语料首次命中这些臂，或需要支持对应的后端特性。复查命令：
`grep -n "\.todo(" src/codegen/llvm.zig`。

### 含挂起点的 zfn 循环改单入口（让 LoopInfo 看见环）

**判词与依据**：**不做：每轮多付派发指令，静态条数减少换不到墙钟收益。**
resume case 直接落进环体，环 SCC 有 2–N 个入口，header 不支配 latch，因此 `LoopInfo` 不报
natural loop，LICM／unroll／vectorize 不作用。要让 `LoopInfo` 看见环，只能把派发放进环头
（仍留在环内的 resume 后继必须经过它），每轮多付派发指令；语料里这些循环只跑少数几轮，
环克隆与旋转也各有代价。

复现方式：`ZIG_CO_IR=pre ./work/run-tests.sh` 配合 `work/instruments/loop-census.py`。

**重开判据**：真实负载（一次 drive 内多轮、条件挂起）测得可追的墙钟回退，并给出同机配对测量值；
或语料出现净收益 >0 且每 drive 多轮的常态形状。依据只看墙钟与配对测量值。

## 帧槽与 load 放置

### 帧内槽位复用（多个槽共享同一段帧字节）

**判词与依据**：**不做：这是可重新评估的取舍。**
现在每个需要槽的值各拿一个独立槽位；理想复用的字节上界是每个 body 的
`frame_bytes - max_slot_bytes` 之和，而多数 body 槽位数少，所以上限主要由语料形状（每体槽数与
槽宽分布）决定，分析精度影响较小。代价是生命周期重叠与大小／对齐兼容的完整分析，且它只改变
帧布局，不影响指令数或其他可观察行为。

上界由 `work/instruments/frame-bytes.py` 的 `reuse ceiling` 行打印（同一行的槽数占比就是它的分母）。

**重开判据**：要么语料形状变了（出现大宗“多槽且槽宽差异大”的 body，即新应用面的常态形状），
要么手里有真实复用实现的同机配对测量：任何一条都足以重开；重开时按新测量值重写本条。

### `alloc` 多 store 的 load 共享

**判词与依据**：**不做：单 store 已走窄转发，多 store 仍没有可证明的单一值。**
现行 `BodyPrologue.forwardAllocLoads` 只在恰好一条 store、同段、同 body、直接 access 且中间没有
别名写／调用时，把后 load 前向到首 load（规则与 gate 在 `maintenance.md` §1.2.9）。用户可写的
第二处 store 会让同一段里的两次 load 观察到两个值，合并只能读到其中某一版。

要共享必须先做 reaching-definition／别名分析，证明每对 load 之间没有可能写这块存储的站点，
并对派生地址、切片、指针比较分别给出判据。

**重开判据**：出现一个常态形状：`alloc` 有多条 store，但 CFG 能证明每条 load 只由同一最近 store
支配（给出形状与同机配对测量值）；或 LLVM 优化面之外的真实负载显示这个缺口值得第二套分析。
仅“load 数量还多”不构成重开理由。

### 同段兄弟 body 的帧槽 reader 互斥合并（没有路径读到两组）

**判词与依据**：**不做：只省静态条数，还要付出 live range 代价。**
同一段内两条 reader 分居 `if` 两臂、且分支之前没有别的 reader 时，两条臂各自成组、各给一条 load
（`def_reader`）。能同时服务两臂的锚点是 `if` 分支指令（`SlotLoads.mergeBranchGroups` 的
`branch`），它把值提前物化并跨过整个分支保持活跃；两臂互斥，运行时每次进 `if` 本来只执行一条
load，合并后仍是 1 条，动态收益为零。

`mergeBranchGroups` 因此要求“某条路径确实读到两个组的读者”（`groupsReadTwice`）；只有一臂读、
或两臂互斥而不读同一路径的形状继续各留一条。

把锚点放在分支点上是纯亏：`tests/zfn-call-result-load-if-arms.zig`（两臂各读一次，
`readers=2 loads=2`、两组各一条 `def_reader`）与 `zfn-register-value-load-if-arms`、
`zfn-resume-value-load-direct-if-arms` 覆盖这一行为。

**有共同读者（臂与 join）的形状不属于本条**：那条路径上 2 条变 1 条，规则与对应用例见
`maintenance.md` §1.2.9（`zfn-register-value-load-branch-merge`、`zfn-param-branch-merge`）。

**重开判据**：出现一个不对称形状（一臂的读者可达另一臂的读者，例如臂内的环体同时被臂外读者
沿用），使 `groupsReadTwice` 不再对应动态收益，且同机配对测量值显示多出的 live range 换到了
可测收益。仅“两臂能合成一条”不构成重开理由。

### 同一 frame 槽跨 segment 的容器 load 共享

**判词与依据**：**不做：要证明每个 reader 之前最近一次投递，这是段内到达定值。**
同 body 的容器 reader 已经共享（`maintenance.md` §1.2.9）：所有投递在最早 reader 之前时，
一条 load 在锚点处服务全部成员，`.stack` 与 `.frame` 两个档位共用这条判据。

跨段形状不同：frame 槽在不同 segment 可能由不同投递写入，把 load 提到共同 reader 会读到别的投递。
现行规则因此在 reader 跨段时整体退回 `serveReads` 的 per-reader（`groupByBody` 在锚点与 reader
之间看到挂起点就分出新组，多于一组即拒绝）。要共享必须为每个 reader 证明“它之前最近一次投递是
哪一条”，再按投递分组各铺一条，这需要段内到达定值或指令级支配。

lowering pass 只提供发射序与挂起边，证明不出来时回退到恒等变换。

**重开判据**：出现常态形状：同一容器在不同 segment 各被投递，且每段有多个 reader（给出
`value-container-placement` 与 pre-opt IR 的配对测量值，说明 per-reader 的静态 load 数占比值得
这套分析）；或 `EmissionOrder` 已经建立段内到达定值／指令级支配，并被第二个消费者需要。
仅“还能再省”不构成重开理由。

### 把 root 判据（`SuspensionGraph.driveRootsAtOrBefore`）整体移除

**判词与依据**：**不做：loop-switch 头以外的 reader 需要它。**
去掉 `preheaderFor` 与 `classify` 的调用，会把一个不在 loop-switch 头的帧槽 load 分组从
`def_reader` 移到 `container`；锚点判据在容器到 reader 的路径上没有挂起点，所以 preheader 会在
resume 驱动的路径上被跳过。

反例是 `tests/zfn-register-value-load-root-in-loop.zig`（loop-switch 另一个 case 的 `zcall`
continuation 经 dispatch 回到 head；`preheaderFor` 静默拒绝并落到 reader，参数侧的对应 reason
token 是 `root-not-before`）。保留 `preheaderFor` 与非 loop-switch 头的 `classify` 查询。

唯一豁免是 `user == container` 的 loop-switch 头（正面用例是 `tests/zfn-param-loop-switch-zcall.zig`，
`placement=preheader reason=admissible`）。

**重开判据**：出现一个反例，证明被移动的 preheader 在 resume 路径上仍然安全（例如 continuation
被证明不会到达 reader，且不是锚点判据能覆盖的形状）；或 `driveRootsAtOrBefore` 的消费者归零
（当前 `preheaderFor` 与非 loop-switch 头的 `classify` 仍在用）。

### 把 param 的 entry load 拆给各普通组

**判词与依据**：**不做：拆分只在 entry load 已存在时有意义，而 entry 是重复组 `preheaderFor`
被拒后的 fallback。** 被拒组的读者在环体里，把 load 挂回读者会在每轮迭代执行一条；entry 每
drive 一条（`zfn-param-sparse-read` 验证这个差别）。

cleanup reader 已与普通 reader 同组：没有 entry load 时它们按普通 `def_reader`／`body_first`／
`cycle_container` 落点，站点之前的锚点因 crossing 被拒（`maintenance.md` §1.2.8–§1.2.9）。

**重开判据**：出现一个形状：entry load 不再被任何重复组需要（所有组都能落在至多每 drive 一次的
body 锚点），拆分不增加动态次数；或 `at_entry` 的每 drive 语义改变，使 entry 不再是更便宜的落点。
给出 pre-opt IR 与同机配对测量值。

### 把 entry fallback 推迟到 `mergeForwardGroups`／`mergeBranchGroups` 之后

**判词与依据**：**不做：没有同时满足覆盖、频率与 continuation 安全的落点。**
结构环组被 `readerInCycle(anchor)` 拒绝后，由 preheader 创建 entry；该组锚点在环上。环外锚点会
命中拒绝原因：`anchor-crosses-suspend` 下同一个挂起也隔断 `anchorReachesInSegment`。

`root-not-before` 下，环内 continuation 会跳过环前锚点，而 `driveRootsAtOrBefore` 从候选锚点
反向走，看不到该 continuation（`SuspensionGraph.zig` 的 “a resume point inside the loop” 测试里
head 被拒、head 之前的节点被误判为合格）。合并函数也不检查根，吸收后会把读者接到该 drive 未
执行过的 load 上。

环内锚点（`branch`／`delivery`／reader）每轮执行，动态次数比 entry 的每 drive 一次更差。要成立
需新增“每个 drive root 到 reader 的路径都过 target”的正向证明与 target 不在环内的判据；即使如此
`anchor-crosses-suspend` 仍无解。

**重开判据**：出现一个形状：被 `preheaderFor` 拒绝的重复组能由某个合并锚点覆盖，且该锚点在每个
到达 reader 的 drive 上都执行过（给出 pre-opt IR 与同机配对测量值，动态次数低于 entry）；或
`SuspensionGraph` 新增正向 root 可达证明，并给此方向找到可测收益。仅“理论上合并更早”不构成
重开理由。

## 挂起图与锚点

### 挂起点拆成挂起前／恢复后两个节点

**判词与依据**：**不做：一个节点已经能回答两个方向。**
`SuspensionGraph` 把挂起点建成一个节点，两侧由种子区分：定义侧 `availabilityPoint` 把 `zcall`
结果与 `@yield` resume 值移到 continuation，`classifyCrossing` 再扣掉定义自己那次挂起；读侧不
移动，`cut_rows` 从 continuation 播种、不在挂起点播种，所以挂起点上的操作数读仍算挂起之前。

读／读由 `isSameSegment`／`classifyReadToRead` 回答，同样不移动读。现有两个分类器已经表达了
消费者需要的两侧，拆节点只新增节点与边、不改变任何判决，还要为“哪条边算跨挂起”再立一套规则。

**重开判据**：出现一个必须把“挂起前的操作数读”和“恢复后的结果定义”当成两个独立节点来问的
分析（现有 `classifyCrossing` 与 `isSameSegment` 表达不了）；或某个缺陷被证明源于单节点表示，
且两个分类器都无法修正。

### 在发射序阶段建指令级 dominator 树（用于搜索合成锚点）

**判词与依据**：**不做：命名候选已经够用，搜索没有第二个消费者。**
`SlotLoads.mergeBranchGroups`／`mergeDeliveryGroups` 的锚点都由表指名：条件臂的 `cond_br` 来自
`EmissionOrder.bodyKind`／`ownerOf` 的属主链，恢复点来自 `SuspensionGraph.resumeOf(site)`。
候选是否覆盖一个组仍由现有 body 级查询回答（`anchorDominatesReader` + `anchorReachesInSegment`），
不需要在所有指令里找支配点。现有 `EmittedBody.dominatorIntervals` 建在发射后的 block 图上，
发射序阶段仍然拿不到；只为“还能不能更晚一点”而建一套指令级支配只降低 live range，不影响动态
次数。

**重开判据**：出现一个必须由搜索给出的合成锚点（没有任何 body-tree 或 plan 表能命名它），且同机
配对测量值显示它换到可测收益；或另一个消费者需要发射序阶段的指令级支配（例如别名分析）。仅
“理论上还能更省”不构成重开理由。
