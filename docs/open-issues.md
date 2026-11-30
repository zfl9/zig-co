# z-dialect 待办（open issues）

> 本文件只放两样：**当前 open 的事项**与**当前水线**。
> 已关闭实现的判词写在承载该规则的文档、源码注释与测试里；“不做”的裁定与重开判据在 `closed-issues.md`；
> 语义、窄拒绝与良构条件以 `z-spec.md` 为准；命令、报数口径、取证纪律与测量方法在 `conventions.md`
> （§2 命令，§4 取证）；失败与诊断在 `failure-handling.md`。过程与旧读数用 `git log` 查。

## 1. 当前 open 条目

已评估、决定不做的方向连同重开判据在 `closed-issues.md`；已落地的规则在 `maintenance.md` 对应小节、
源码注释与测试里。

### 按定义重建 `cut_rows`：`resume_reach` 复用未落地

**现状**：`SuspensionGraph.QueryCache` 以 `(start, cut)` 为键，`ensureScratch` 在键变化时重建
`reach` 与 `cut_rows`。`cut_rows` 从每个有续点的挂起点播种，播种时跳过 `continuation == cut_node`，
传播时跳过 `successor == cut_node`。当没有任何续点能到达定义时（典型形状：定义在第一个挂起点之前
的直线段里），这两处剪枝都是空操作，`cut_rows` 与锚点无关，却仍按每个定义重建；定义能被某个续点
到达时，剪枝不是空操作，仍须重建（例如定义在某个挂起之后）。

**修法**：构建图时多算一张节点级 `resume_reachable` 位集（任一续点可达的节点，续点自身算可达）。
`ensureScratch` 在 `resume_reachable[cut_node] == false` 时复用一张全局“无剪枝”的 `cut_rows`，只在
定义可能被续点到达时重建；`cut_node == no_node`（读锚点）本来就不剪，可归入同一张表。`reach` 仍
按 `start` 重建，它依赖锚点的可用点。

**验收**：全量 `run-tests` 与放置 census（`alloc-storage-reach`、`frame-bytes`）逐项不变；单测给
挂起前的直线定义、挂起后的直线定义与环上定义各一例，复用路径与重建路径的
`classifyCrossing` 答案逐项相同；若加重建计数，挂起前的直线定义应为 0；随机图差分
（`SuspendCrossingFixture`）把两条路径的对拍加进去。**回归钉**：`loop-carried-local` 一类的回边
形状、`isSameSegment` 现有 fixtures、`suspension-graph-arms`。

## 2. 当前水线（唯一基准）

指纹 `669a07aa95184a92807dde0e58eea55849bb765fac6a6b9c1bba36f1a8779c95`
（`cat build/stage3/.source-stamp`；内容指纹，`LC_ALL=C`，跨机可比）。

本指纹上的读数（2026-11-30）：`./work/build.sh` **BUILD OK**（增量）。Debug 批量口径：
全量 `./work/run-tests.sh` **750/750 PASS**；`./work/run-reject.sh` **124/124 REJECT**；
`./work/suites/run-iterator.sh` **19/19 PASS**；`./work/suites/run-iterator-reject.sh`
**18/18 REJECT**；`./work/run-unit.sh` **125/125**（`z_lowering` 过滤 **76/76**）；
`./work/gates.sh` **pass=51 red=0 skip=0 (total=51)**；牙齿 `./work/tools/gates/sweep-gate-teeth.sh`
**148/148**；形状矩阵 `./work/run-shape.sh` **156/156 PASS**。

发射后边集断言（`EmittedBody.assertGraphEdges`）在本指纹上从“未实现”变为全程在跑：上面每一个读数
都是在它开着的编译器上取得的。它的自证方式是临时把一个现有 tag 的臂故意连错一个后继
（`.br` 臂改读 `fallThrough`）：`suspension-graph-arms` 仍绿（tag 集合未变），全量语料在该断言处
报 ICE（`run-tests.sh zcall` 94/98 崩溃），回退后恢复 750/750。该尾巴不在本水线里，只是这条判据的
一次性取证（读数归 git）。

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
