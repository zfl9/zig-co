# z-dialect 待办（open issues）

> 本文件只放两样：**当前 open 的事项**与**当前水线**。
> 已关闭实现的判词写在承载该规则的文档、源码注释与测试里；“不做”的裁定与重开判据在 `closed-issues.md`；
> 语义、窄拒绝与良构条件以 `z-spec.md` 为准；命令、报数口径、取证纪律与测量方法在 `conventions.md`
> （§2 命令，§4 取证）；失败与诊断在 `failure-handling.md`。过程与旧读数用 `git log` 查。

## 1. 当前 open 条目

已评估、决定不做的方向连同重开判据在 `closed-issues.md`；已落地的规则在 `maintenance.md` 对应小节、
源码注释与测试里。

### 同段跨 body 的 reader 不共享（labeled block 自成 body）

**症状**：`tests-probe/zcall-result-labeled-block.zig`（`zcall` 结果在带标签的 block 内读一次、block
之后读一次；block 无条件进入，reader 在唯一的 `break` 之前）报
`call-result-load: ... anchor_kind=def_reader uses=2 loads=2`。两条 reader 都在 callee 写结果的同一
segment 内，block reader 支配 block 之后的 reader，一条 load 就够。对照
`tests-probe/zcall-result-block-and-parent.zig`（匿名 `{}` block 的同一形状）报
`body_first uses=2 loads=1`：匿名 block 不单独成 body，带标签的 block 成 body。复现：`ZIG_CO_IR=pre
ZIG_CO_ZFLAGS="--debug-log z_lowering" ./work/run-probe.sh -j2 zcall-result-labeled-block
zcall-result-block-and-parent`。

**机理**：`BodyPrologue.groupByBody` 只把新 reader 并进“同一 body 的最近组”（`latest_of_body` 以
`readerBodyId` 为键），跨 body 从不问 `anchorReachesInSegment`；而 `anchorReachesInSegment` 回答的是段
（挂起）问题，不是支配问题。block body 可以有 `break` 提前退出，锚点只有在它之前才支配后面的 reader，
所以合并需要一条支配证明，不是段查询。

**修法**：给 `groupByBody` 加一条“锚点 body 是 block/inline body、且锚点支配该 reader”的证明（发射前
的位置规则：锚点在 block 的 reader 链上，且它到 block 结束之间没有 `break`/`return`；或发射后的支配树
查询），通过则把 reader 并入锚点组，不通过保持两组。

**验收**：`zcall-result-labeled-block` 的 `uses=2 loads=2` → `body_first 2/1`（load 在 block 的 reader，
block 之后的 reader 读同一条）；锚点之前就有 `break` 的反向形状保持 `2/2`。

**回归钉**：`tests/zfn-param-two-reads-one-block.zig`（同 body 合并）与
`tests/zfn-call-result-load-same-segment.zig`（同段同 body `body_first 2/1`）；反向形状需要一条新钉，
钉住“锚点不支配时不合并”。

### loop-switch 头 reader 的 root 判据可能是保守的（待验证）

**症状（已观测）**：`tests/zfn-param-loop-switch-zcall.zig` 报
`param-load-placement: container=<id> reader=<同一 id> placement=prologue reason=root-not-before`；同一条
读放进臂内会得到同样两问都拒的结果，而同一形状去掉臂内 `zcall`（`tests/zfn-param-loop-switch.zig`）
就取容器 preheader（门 `switch-preheader`）。该钉的 pre IR 里，参数读是 head 之前的初始 store
（`store i32 %8, ptr %5`，在 `ZLabel2`），head 读的是 loop-switch 槽（`%17 = load i32, ptr %5`），
`zcall` 续点把槽写成 6 后跳回 head label（`ZLabel10: store i32 6, ptr %5; br label %ZLabel3`）——
续点路径既不经过初始 store，也不重读参数。复现：`ZIG_CO_IR=pre
ZIG_CO_ZFLAGS="--debug-log z_lowering" ./work/run-tests.sh zfn-param-loop-switch-zcall`（读 `.c.log`）。

**机理（待验证）**：`preheaderFor` 的 root 判据要求“每个能到达容器的 drive 入口都站在它之前”。对
**非头** reader，一个站在容器之后的根就是环内某个挂起点的续点；该挂起点落在容器到 reader 的路径上
（续点能到 reader），`anchorReachesInSegment` 已经会拒——root 判据的拒绝看起来被 anchor 判据覆盖。
对**头** reader，`user == container` 跳过 anchor 判据，而参数／槽的读实际是 head 之前的初始 store
（dispatch 只写槽、跳到 head label，不重读操作数），所以 root 判据的拒绝可能是保守的。若两点都成立，
`SuspensionGraph.driveRootsAtOrBefore` 在 `preheaderFor`／`ParamReaders.classify` 里没有独立工作可做。

**修法（待验证）**：去掉 `preheaderFor` 与 `classify` 的 `driveRootsAtOrBefore` 调用（保留
`def_node` 守卫、`anchorReachesInSegment`、头 reader 的第二问跳过）；`driveRootsAtOrBefore` 失去
消费者后删除；`PlacementReason.root_not_before` 与 `param-load-placement` 的 `root-not-before` 词表
随之退役（`log-schema`、`failure-handling.md`、`maintenance.md`、`perf-baseline.md` 同步）；
`zfn-param-loop-switch-zcall` 改成“preheader 在初始 store 之前且被它读”的正面钉，不再钉拒绝。

**验证（做在改规则之前）**：全量 `ZIG_CO_ZFLAGS="--debug-log z_lowering" ./work/run-tests.sh` 对比
`param-load-placement` census。预期只有头钉移动：23→24 preheader、1→0 `root-not-before`；
`zfn-param-sparse-read`／`zfn-param-zcall-loop` 仍 `anchor-crosses-suspend` 序言；
`spill-load`／`payload-load`／`call-result-load` 的 `anchor_kind` 与 `uses/loads` 逐项不变；
`spill-load` 门的容器 pins 不变。若任何**非头**形状的落点变化，逐例检查那条根：若它能在容器到
reader 之间不跨挂起点地到达 reader，则 anchor 判据没有覆盖它，本条的“root 判据冗余”结论被推翻，
应保留 root 判据并把该形状记为反例。

**验收**：头钉的 load 落在初始 store 之前、store 是它的使用者，prologue load 消失，census 的
`root-not-before` 为 0。**回归钉**：`zfn-param-sparse-read`／`zfn-param-zcall-loop` 的 anchor 拒绝、
`spill-load` 门的容器 pins、`param-load-placement` 的 census；反例形状（若有）必须新增为钉，并在同一
提交重开本条。

新症状先登记为条目再动手，写明症状（可复现的命令或用例）、机理（哪张表／哪条边／哪段代码）、
修法、验收（钉子）与回归钉。准入以 `z-spec.md` §5.2 的窄拒绝清单为唯一的语义性拒绝；其余
“只准入 X”按 **NYI** 登记。结果位置与任务字段的良构条件见 `z-spec.md` §1.1、§5.2。

## 2. 当前水线（唯一基准）

指纹 `e6a5ed7db20c8f77124389300ddc5a77066a6c5cbe96df17b4cb91141443cdc7`
（`cat build/stage3/.source-stamp`；内容指纹，`LC_ALL=C`，跨机可比）。

本指纹上的读数（2026-11-29）：`./work/build.sh` **BUILD OK**（增量）。Debug 批量口径：
全量 `./work/run-tests.sh` **745/745 PASS**；`./work/run-reject.sh` **124/124 REJECT**；
`./work/suites/run-iterator.sh` **19/19 PASS**；`./work/suites/run-iterator-reject.sh`
**18/18 REJECT**；`./work/run-unit.sh` **123/123**（`z_lowering` 过滤 **74/74**）；
`./work/gates.sh` **pass=51 red=0 skip=0 (total=51)**；牙齿 `./work/tools/gates/sweep-gate-teeth.sh`
**146/146**；形状矩阵 `./work/run-shape.sh` **156/156 PASS**。

发布档（stage3 固定 Debug，`ZIG_CO_ZFLAGS` 加在测试程序上）：本指纹未复跑。发布档读数所在的
指纹 `b8c6c7959de166c4345c3b81f4217e03f423ce0c3a390606515895561b297a61` 的读数为
ReleaseSafe 全量 **716/716 PASS**、ReleaseFast 全量 **715/716**（唯一
`resume-after-done-panics` 是用例头标注的 safety-only 形状）、ReleaseSmall 全量 **715/716**
（同一 safety-only 用例）；三档的 iterator 均为 **19/19 PASS**。两份拒绝语料只在 Debug 跑过；
发布档不隐含本指纹或拒绝组通过。

门的全集是 `./work/gates.sh --list` 的声明顺序，数量以
`grep -cE '^[[:space:]]*gate ' work/gates.sh` 为准，本指纹是 51（`spill-load`、`payload-load` 与
`call-result-load` 是三个存储各一道门）：`teeth` 与两条 IR 钉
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
