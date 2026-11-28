# z-dialect 待办（open issues）

> 本文件只放两样：**当前 open 的事项**与**当前水线**。
> 已关闭实现的判词写在承载该规则的文档、源码注释与测试里；“不做”的裁定与重开判据在 `closed-issues.md`；
> 语义、窄拒绝与良构条件以 `z-spec.md` 为准；命令、报数口径、取证纪律与测量方法在 `conventions.md`
> （§2 命令，§4 取证）；失败与诊断在 `failure-handling.md`。过程与旧读数用 `git log` 查。

## 1. 当前 open 条目

新症状先登记为条目再动手，写明症状（可复现的命令或用例）、机理（哪张表／哪条边／哪段代码）、
修法、验收（钉子）与回归钉。准入以 `z-spec.md` §5.2 的窄拒绝清单为唯一的语义性拒绝；其余
“只准入 X”按 **NYI** 登记。结果位置与任务字段的良构条件见 `z-spec.md` §1.1、§5.2。

### direct 挡位的 resume value 仍按 reader 各读一次 payload

**症状**：`tests-probe/resume-value-direct-two-records.zig`（`const v: u32 = @yield(); return add(v, v * 2);`）
的 pre-opt IR 里有两条 `load i32, ptr %.resuming payload`；同样的两条 reader 换成 framed 挡位
（`tests-probe/resume-value-call-two-records.zig`）只有一条槽 load。复现：
`ZIG_CO_IR=pre ZIG_CO_ZFLAGS="--debug-log z_lowering" ./work/run-probe.sh -j2 resume-value-direct-two-records`。

**机理**：`BodyPrologue.placeYieldReads` 的 direct 半边直接调 `placeReads(.slot)`，后者对每个 user 调
一次 `loadRedirect`（`appendLoad` + `loads_before.add(user, load)`），所以 N 个 user 就是 N 条 payload
load。帧槽半边走 `placeGroupedYieldReads`（`groupReaders`／`preheaderFor`），本次的共享只覆盖那一半。

**为什么比规则 C 简单**：`SlotLayout.zInstResultStaysInSegment` 的 `.none` 要求每个 reader 都与续点同段，
所以 direct 的 reader 全部落在同一个段里；段入口支配该段的全部 reader（含 `if` 两臂这种无先后关系的
情形），因此不需要支配点分析。cleanup body 里的读会让该值进 frame（图答 `unknown`／不可达都算 crossing），
所以 direct 的 reader 集合里没有 cleanup 读，也不必与 cancel arm 打交道。

**修法**：给 direct 半边加"段入口锚"——取续点段第一条 laid-down 指令（`emission_order.order` 里 yield
之后的第一条；若这条读不稳定，就新增一个段入口锚种类并给 `ReadAnchorKind` 加一枚 token），一条
`appendLoad` ＋ `loads_before.add(段入口, load)`，然后对每个 user 走 `redirectRead`（与 `placeReads`
共用 `isEmittedRead` 过滤和"必须替换到引用"的 `alwaysAssert`）。锚点必须是 `emission_order.order`
里的指令：pass 自建指令当锚点会打破 `assertSplicesLaid` 与 `emitLoadsFor` 的假设。

**验收**：`resume-value-direct-two-records` 的 IR 从 2 条 payload load 降到 1 条；单 reader 的
`resume-value-direct-switch` 与每轮一次的 `resume-value-loop-body` 不变；`resume-value-placement`
四项读数不变、`frame-bytes` 逐项 Δ0；`spill-load` 不新增行（direct 无槽）。回归钉：`tests-probe/` 的
十二个 `resume-value-*` 探针、`tests/zfn-spill-load-resume-*` 三例、门 `spill-load` 的九例。

**读数面**：direct 的 load 数目前没有计数行（`spill-load` 只覆盖有槽的 def，direct 无槽）。实施时一并
决定是给它加一行、还是复用 `resume-value-placement` 的字段，并顺手记下语料里 direct 值的 user 数
（`resume-value-placement` 的 `direct=` 是 59/70，user 数没有计数）。

## 2. 当前水线（唯一基准）

指纹 `4664be42e021becbdd5afd8582ad2bd0a3cd6a9fd17d62dd137b22e792ca3cf1`
（`cat build/stage3/.source-stamp`；内容指纹，`LC_ALL=C`，跨机可比）。

本指纹上的读数（2026-11-28）：`./work/build.sh` **BUILD OK**（增量）。Debug 批量口径：
全量 `./work/run-tests.sh` **731/731 PASS**；`./work/run-reject.sh` **124/124 REJECT**；
`./work/suites/run-iterator.sh` **19/19 PASS**；`./work/suites/run-iterator-reject.sh`
**18/18 REJECT**；`./work/run-unit.sh` **121/121**（`z_lowering` 过滤 **72/72**）；
`./work/gates.sh` **pass=49 red=0 skip=0 (total=49)**；牙齿 `./work/tools/gates/sweep-gate-teeth.sh`
**140/140**；形状矩阵 `./work/run-shape.sh` **156/156 PASS**。

发布档（stage3 固定 Debug，`ZIG_CO_ZFLAGS` 加在测试程序上）：本指纹未复跑。发布档读数所在的
指纹 `b8c6c7959de166c4345c3b81f4217e03f423ce0c3a390606515895561b297a61` 的读数为
ReleaseSafe 全量 **716/716 PASS**、ReleaseFast 全量 **715/716**（唯一
`resume-after-done-panics` 是用例头标注的 safety-only 形状）、ReleaseSmall 全量 **715/716**
（同一 safety-only 用例）；三档的 iterator 均为 **19/19 PASS**。两份拒绝语料只在 Debug 跑过；
发布档不隐含本指纹或拒绝组通过。

门的全集是 `./work/gates.sh --list` 的声明顺序，数量以
`grep -cE '^[[:space:]]*gate ' work/gates.sh` 为准，本指纹是 49（新增 `spill-load`）：`teeth` 与两条 IR 钉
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
