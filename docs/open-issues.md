# z-dialect 待办（open issues）

> 本文件只放两样：**当前 open 的事项**与**当前水线**。
> 已关闭实现的判词写在承载该规则的文档、源码注释与测试里；“不做”的裁定与重开判据在 `closed-issues.md`；
> 语义、窄拒绝与良构条件以 `z-spec.md` 为准；命令、报数口径、取证纪律与测量方法在 `conventions.md`
> （§2 命令，§4 取证）；失败与诊断在 `failure-handling.md`。过程与旧读数用 `git log` 查。

## 1. 当前 open 条目

新症状先登记为条目再动手，写明症状（可复现的命令或用例）、机理（哪张表／哪条边／哪段代码）、
修法、验收（钉子）与回归钉。准入以 `z-spec.md` §5.2 的窄拒绝清单为唯一的语义性拒绝；其余
“只准入 X”按 **NYI** 登记。结果位置与任务字段的良构条件见 `z-spec.md` §1.1、§5.2。

### zcall 结果的 load 仍按 reader 各读一次（三个放置挡位都可共享）

**症状**：`tests-probe/zcall-result-two-reads.zig` 的 caller 体里对结果槽没有任何 `store`，却有两条
`load i32, ptr %4`（两个 reader，同一个 `.stack` 槽）；`tests-probe/zcall-result-across-call.zig` 是
`.frame(.call_result)` 挡位（`call-result-placement: total=2 stack=1 frame=1`）。复现：
`ZIG_CO_IR=pre ZIG_CO_ZFLAGS="--debug-log z_lowering" ./work/run-probe.sh -j2 zcall-result`。

**机理**：`BodyPrologue.placeCallResultReads` 只服务 `PlanTables.call_result_frame_requests`，对每个
结果调 `placeReads(.slot = …)`，后者每 reader 一条 `loadRedirect`（`appendLoad` +
`loads_before.add(reader, load)`）。这些站点由 `SlotLayout.Placement.callResult` 分三个挡位：
`.stack`（caller 的 entry-zone alloca，读与交付同段）、`.frame(.call_result)`（读跨挂起）、
`.direct(dispatch)`（`switch_dispatch` 的 loop-switch 槽；`call-result-placement` 的 `direct=` 把这个
挡位与四个 `CallResultTarget` 形状合计，但只有它进请求表）。

**另外四个 direct 形状不进本条目**：`Delivery.CallResultTarget` 的 `result`（`return zcall …`，没有读者）、
`container`（callee 直接写容器槽，容器的读者由 `placeContainerReads` 服务——那是 `value_container`
来源，判词在 `closed-issues.md`）、`store`（callee 直接写用户目的地，之后读到的是用户自己的 load，永不
可代合并），以及 `dispatch` 之外的普通读者（由本条目覆盖）。所以“call result 的 load 可共享”只涉及
`.stack`／`.frame`／`.direct(dispatch)` 三个挡位。

**为什么可做**（修正 `closed-issues.md` 原来的第 ② 条）：共享需要的不是“body 里一条可定位的 store”，
而是“该存储在续点之后持有本次调用的值”。交付契约给出这一点——callee 通过 spawn 时传入的结果指针写
（`ret_ptr` 被重定向到它），写发生在 callee 最后一次 drive、caller 恢复之前；caller 体里对结果槽没有
任何 store（探针 IR 可证）。于是三个挡位各有自己的锚点：

- `.stack`：与 direct resume value 的 payload 半边同形——读全在同段，锚点取续点段的段入口
  （`SuspensionGraph.resumedSegmentEntry`），一条 load 服务全部 reader（含彼此无序的 `if` 两臂）；
- `.frame(.call_result)`：与 framed resume value 同形——`groupReaders`／`preheaderFor`，位置守卫用
  `pos_of[z_call]`（交付在续点之前，所以这个界是保守的）；
- `.direct(dispatch)`：写者仍是 callee（`Emitter.callResultLocation` 把 `loopSwitchSlot` 交给它），写点在
  续点之前，与 `.stack` 相同；但这个槽同时是环的操作数槽——switch head 与 `switch_dispatch` 会在重入时
  写它，而重入是**回边不是挂起点**，`liveAcrossSuspend` 看不到。所以这一挡位要额外一条“从交付到 reader
  之间没有重入写”的证明（或把锚点限制在没有重入路径的段内）；证不出来就保持 per-reader。

**修法**：把 `placeDirectYieldReads` 的锚点部分抽成参数化过程（“段入口 + 全 reader 可达”），`.stack`
挡位复用它；`.frame` 挡位直接复用 `groupReaders`；`.direct` 挡位先给出上面那条证明或保持 per-reader。
读数面新增一行（字段同 `spill-load`：`def`/`anchor`/`anchor_kind`/`uses`/`loads`），因为现在没有任何
计数行覆盖 call result 的读回。

**验收**：`zcall-result-two-reads` 的 IR 从 2 条 load 降到 1 条；三个挡位各一条 pin（`.stack` 同段两读、
`.frame` 跨调用、`.direct` dispatch 槽）；`call-result-placement` 四项读数与 `frame-bytes` 逐项 Δ0；
`spill-load`／`payload-load` 不新增行（不同来源）。回归钉：`run-tests.sh zcall`、`zcall-frame-transfer`／
`zcall-pc-store`／`zcall-tail-cancel` 三个门，以及新增的那条计数行的门。

## 2. 当前水线（唯一基准）

指纹 `110d90524b49df39f5c602bbc8c833285f73cea313fa32d90fed261dd2d16da7`
（`cat build/stage3/.source-stamp`；内容指纹，`LC_ALL=C`，跨机可比）。

本指纹上的读数（2026-11-28）：`./work/build.sh` **BUILD OK**（增量）。Debug 批量口径：
全量 `./work/run-tests.sh` **733/733 PASS**；`./work/run-reject.sh` **124/124 REJECT**；
`./work/suites/run-iterator.sh` **19/19 PASS**；`./work/suites/run-iterator-reject.sh`
**18/18 REJECT**；`./work/run-unit.sh` **121/121**（`z_lowering` 过滤 **72/72**）；
`./work/gates.sh` **pass=50 red=0 skip=0 (total=50)**；牙齿 `./work/tools/gates/sweep-gate-teeth.sh`
**142/142**；形状矩阵 `./work/run-shape.sh` **156/156 PASS**。

发布档（stage3 固定 Debug，`ZIG_CO_ZFLAGS` 加在测试程序上）：本指纹未复跑。发布档读数所在的
指纹 `b8c6c7959de166c4345c3b81f4217e03f423ce0c3a390606515895561b297a61` 的读数为
ReleaseSafe 全量 **716/716 PASS**、ReleaseFast 全量 **715/716**（唯一
`resume-after-done-panics` 是用例头标注的 safety-only 形状）、ReleaseSmall 全量 **715/716**
（同一 safety-only 用例）；三档的 iterator 均为 **19/19 PASS**。两份拒绝语料只在 Debug 跑过；
发布档不隐含本指纹或拒绝组通过。

门的全集是 `./work/gates.sh --list` 的声明顺序，数量以
`grep -cE '^[[:space:]]*gate ' work/gates.sh` 为准，本指纹是 50（`spill-load` 与 `payload-load` 是
两个存储各一道门）：`teeth` 与两条 IR 钉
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
