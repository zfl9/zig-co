# z-dialect 待办（open issues）

> 本文件只放两样：**当前 open 的事项**与**当前水线**。
> 已关闭实现的判词写在承载该规则的文档、源码注释与测试里；“不做”的裁定与重开判据在 `closed-issues.md`；
> 语义、窄拒绝与良构条件以 `z-spec.md` 为准；命令、报数口径、取证纪律与测量方法在 `conventions.md`
> （§2 命令，§4 取证）；失败与诊断在 `failure-handling.md`。过程与旧读数用 `git log` 查。

## 1. 当前 open 条目

已评估、决定不做的方向连同重开判据在 `closed-issues.md`；已落地的规则在 `maintenance.md` 对应小节、
源码注释与测试里。

### 发射后边集同构断言未实现（已定向：always-on 断言）

**现状**：`SuspensionGraph.build` 从 `EmissionOrder` 记录的成员链派生控制流边，节点是
`EmissionOrder.order` 的索引；发射后没有任何代码把这张派生图的边集与 `EmittedBody` 的 block
successor 集比较。`EmittedBody.check` 走发射后的 body，做的是 operand 可见性／支配（`checkVisibility`
与 `dominatorIntervals`），只回答“这个 use 的定义是否支配它”，不回答“派生图里这条边是否真的存在”。
`docs/discussions/2026-11-09-cfg-suspend-crossing.md` §3.5 仍把这件事写成“真值校验”，同一档
的落地清单已注明未实现，两处需要一致。

**背景**：两张图的粒度不同——派生的 `SuspensionGraph` 是指令节点图，`EmittedBody` 的 block 由
`z_label` 分隔。缺一条边是静默的：`can_reach_suspend` 与 `cut_rows` 会少走一条路径，
`classifyCrossing` 的 `.crossing` 可能回答 `.none`，值留在寄存器／栈上，resume 后读到旧存储；
`EmittedBody.check` 也救不了，因为没有生成 load 就没有东西可检查。现行机械保证是静态的
`suspension-graph-arms` 门（每个控制流 tag 必须被分类，期望集由上游 `Liveness.analyzeInst` 派生）
加语料钉子；门检查“tag 有没有臂”，不检查“臂连到的后继是否与 emitter 一致”。三条 load 共享路径
（`register-value-load` 与 `resume-value-load` 的共享锚点、`call-result-load` 的 `.stack`/`.frame`
分组）现在都把 `.crossing == .none` 当作共用 load 的前提，所以漏边这一面比只有 spill 一档时更大：
漏一条边会让一条共用 load 站到 resume 之后。

**定向（用户裁定 2026-11-30）**：做 always-on 断言，选项 2（判定不做）不再保留。断言**不按构建模式
分叉**：安全网不能取决于编译器自己是怎么构建的（`failure-handling.md` 的“fail-fast 原语与编译器的
构建模式”），而 `debugAssert` 的例外条件（release 下另有 always-on 守卫兜底）在这里恰好不成立——
这道守卫就是要补的那个缺口。

1. 断言站点在 `EmittedBody.check` 已有的 block 扫描旁，判据从**发射出来的指令**读（`z_label` 的 id、
   `br`／`switch_dispatch`／`loop_switch_br` 的目标操作数、`zcall`／`z_yield` 的续点标签），与派生
   successor 在**同一对指令**上比较。不要用 plan 表把 node 映射到 block 再比：那是拿同一张表自证，
   断言恒真。
2. 不一致落内部不变量桶：`alwaysAssert`／`abortCompilation`，不做 `sink.refuse`。两侧都是 pass 自己
   造的表，录与发射又都按 tag 下降，用户形状改不了任一侧的分支选择；拒绝会把 ICE 报文读成“你这个
   形状不支持”，把读者引向自己的程序（同 `EmittedBody.assertAllocPlacements` 的定档）。

**验收**：给 `SuspensionGraph.build` 某个现有 tag 的臂故意连错一个后继（不改 tag 集合，
`suspension-graph-arms` 仍绿），stage3 必须在该断言处报错；该站点还不得由 `debugAssert` 或
`builtin.mode` 分支承担——代码面没有编译期消失的路径。stage3 由 `build.sh` 钉 Debug
（`-DZIG_STAGE3_OPTIMIZE=Debug`），所以“在 ReleaseFast stage3 上复跑”不在本条验收内：能证的是判据
不随模式增删，不是某一档二进制里跑过一遍。全量 `run-tests` 与门集合不回归。
**回归钉**：`suspension-graph-arms`、`emit-verify-dominance`、`tests/zcall-store-delivery-*`、
三条 load 门（`register-value-load`、`resume-value-load`、`call-result-load`）。

### 支配措辞与记录归属待回写

**现状**：`src/z_lowering/EmissionOrder.zig` 的模块注释仍写 “the order in which the emitter lays its
members down is the only order in which a definition dominates its uses”。实际的支配不变量来自合法
SSA AIR，发射序只用于定位与线性检查。`docs/discussions/2026-11-09-cfg-suspend-crossing.md`
§4.3 与拓扑图落地清单里把支配自检归给 `AirChecks.checkEmitOrder` 的那一条仍这样写；它用单调
`seen` 集合，是 use-before-def 的线性检查，真正的支配检查是发射后的 `EmittedBody.check`
（`checkVisibility` 用 `dominatorIntervals` 建在 `z_label` block 图上）。

**修法**：`EmissionOrder` 的注释改成“支配由 SSA 不变量保证；发射序用于定位与线性 use-before-def
检查”；`2026-11-09` 的两处归属改成 `EmittedBody.check`／`dominatorIntervals`，并说明
`checkEmitOrder` 不是支配。`AirChecks.checkEmitOrder` 自己的注释已经写着 “true dominance violations
go to the verifier”，不需要改。

**验收**：`git grep` 不再有把发射序／`checkEmitOrder` 说成支配的句子；两处记录与源码注释一致。
**回归钉**：无代码行为变化；`run-unit` 的 `EmittedBody` dominance 单测与 `run-tests` 不回归。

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

指纹 `81bafa5ccd687ce9bf5a8b9acc76edbca6f8f05032b3588dba207bfb545e0b94`
（`cat build/stage3/.source-stamp`；内容指纹，`LC_ALL=C`，跨机可比）。

本指纹上的读数（2026-11-30）：`./work/build.sh` **BUILD OK**（增量）。Debug 批量口径：
全量 `./work/run-tests.sh` **750/750 PASS**；`./work/run-reject.sh` **124/124 REJECT**；
`./work/suites/run-iterator.sh` **19/19 PASS**；`./work/suites/run-iterator-reject.sh`
**18/18 REJECT**；`./work/run-unit.sh` **123/123**（`z_lowering` 过滤 **74/74**）；
`./work/gates.sh` **pass=51 red=0 skip=0 (total=51)**；牙齿 `./work/tools/gates/sweep-gate-teeth.sh`
**148/148**；形状矩阵 `./work/run-shape.sh` **156/156 PASS**。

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
