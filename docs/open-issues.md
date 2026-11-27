# z-dialect 待办（open issues）

> 本文件只放两样：**当前 open 的事项**与**当前水线**。
> 已关闭实现的判词写在承载该规则的文档、源码注释与测试里；“不做”的裁定与重开判据在 `closed-issues.md`；
> 语义、窄拒绝与良构条件以 `z-spec.md` 为准；命令、报数口径、取证纪律与测量方法在 `conventions.md`
> （§2 命令，§4 取证）；失败与诊断在 `failure-handling.md`。过程与旧读数用 `git log` 查。

## 1. 当前 open 条目

新症状先登记为条目再动手，写明症状（可复现的命令或用例）、机理（哪张表／哪条边／哪段代码）、
修法、验收（钉子）与回归钉。准入以 `z-spec.md` §5.2 的窄拒绝清单为唯一的语义性拒绝；其余
“只准入 X”按 **NYI** 登记。结果位置与任务字段的良构条件见 `z-spec.md` §1.1、§5.2。

### 帧槽 load 尚未按执行位置共享（spill 与 resume value）

**定性**：不是缺陷，是一条**已确认的优化缺口**，排期执行。跨挂起点的 register value 按“每个需要 load
的 crossing user 一条 frame load”落，`@yield` resume value 同样按 reader 各一条；`ParamReaders` 的
“每组一条 load”只服务形参。三条路共用 `loads_before`／`redirectRead`／`assertSplicesLaid`，差别在
**分组判据**，不在发射能力。形参槽在 body 之前由调用者写好，spill 槽的写点在 body 内部；后者不涉及
指针别名或逃逸（槽的地址从不出现在 AIR 操作数里，`slot_of` 只有三个读者），设计记录 §6.0 逐条列出。

**本次范围与裁定**（用户裁定 2026-11-28）：纳入 `register_value` 与 `resume_value` 两个
`FrameSlotSource`；`alloc`／`call_result`／`value_container` 不做（判词与重开判据在
`closed-issues.md`）；分支汇合的共同支配点（规则 C）不做（同上）；cleanup body 里的 spill user 保持
per-user load，按判据缺失记录（不做理由在本文档）。

**设计与实现顺序、分组规则（A 同体同段／B 容器 preheader）、三条守卫（槽私有性；锚点→组员无挂起点；
store 支配锚点）、读数与门、钉子与早期信号**：
`discussions/2026-11-28-frame-slot-load-sharing.md`。落地后规则进 `maintenance.md`、读数进
`perf-baseline.md`，本条目随之关闭。

## 2. 当前水线（唯一基准）

指纹 `f4b2929a7e6fcbf34bae502caae09c1a236f6065b50bbae70c9e17ed0b75ee7f`
（`cat build/stage3/.source-stamp`；内容指纹，`LC_ALL=C`，跨机可比）。

本指纹上的读数（2026-11-27）：`./work/build.sh` **BUILD OK**（增量）。Debug 批量口径：
全量 `./work/run-tests.sh` **722/722 PASS**；`./work/run-reject.sh` **123/123 REJECT**；
`./work/suites/run-iterator.sh` **19/19 PASS**；`./work/suites/run-iterator-reject.sh`
**18/18 REJECT**；`./work/run-unit.sh` **120/120**（`z_lowering` 过滤 **71/71**）；
`./work/gates.sh` **pass=48 red=0 skip=0 (total=48)**；牙齿 `./work/tools/gates/sweep-gate-teeth.sh`
**138/138**；形状矩阵 `./work/run-shape.sh` **156/156 PASS**。

发布档（stage3 固定 Debug，`ZIG_CO_ZFLAGS` 加在测试程序上）：本指纹未复跑。发布档读数所在的
指纹 `b8c6c7959de166c4345c3b81f4217e03f423ce0c3a390606515895561b297a61` 的读数为
ReleaseSafe 全量 **716/716 PASS**、ReleaseFast 全量 **715/716**（唯一
`resume-after-done-panics` 是用例头标注的 safety-only 形状）、ReleaseSmall 全量 **715/716**
（同一 safety-only 用例）；三档的 iterator 均为 **19/19 PASS**。两份拒绝语料只在 Debug 跑过；
发布档不隐含本指纹或拒绝组通过。

门的全集是 `./work/gates.sh --list` 的声明顺序，数量以
`grep -cE '^[[:space:]]*gate ' work/gates.sh` 为准，本指纹是 48：`teeth` 与两条 IR 钉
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
