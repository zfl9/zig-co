# z-dialect 待办（open issues）

> 本文件只放两样：**当前 open 的事项**与**当前水线**。
> 已关闭实现的判词写在承载该规则的文档、源码注释与测试里；“不做”的裁定与重开判据在 `closed-issues.md`；
> 语义、窄拒绝与良构条件以 `z-spec.md` 为准；命令、报数口径、取证纪律与测量方法在 `conventions.md`
> （§2 命令，§4 取证）；失败与诊断在 `failure-handling.md`。过程与旧读数用 `git log` 查。

## 1. 当前 open 条目

已评估、决定不做的方向连同重开判据在 `closed-issues.md`；已落地的规则在 `maintenance.md` 对应小节、
源码注释与测试里。

### direct/`.stack` 的 reader 锚点缺 body 与环两挡（单 reader 在环内每迭代一条）

**症状**：`tests-probe/zdirect-one-reader-loop.zig`（一个 reader 在循环体内）报 `payload-load: … anchor_kind=
def_reader uses=1 loads=1`，`zcall-result-one-reader-loop.zig` 对 `.stack` 报同样的行，两条 load 都落在环内
block——每迭代执行一次。`tests-probe/zcall-result-entry-early-exit.zig`（同 body 两 reader，都在
`if (flag == 0) return 0;` 之后）报 `segment_entry uses=2 loads=1`，load 在 `flag` 测试之前：早退的 drive
白跑一条。复现：`ZIG_CO_IR=pre ZIG_CO_ZFLAGS="--debug-log z_lowering" ./work/run-probe.sh -j2 zdirect- zcall-result-`。

**机理**：两个 direct 半边（`BodyPrologue.placeDirectYieldReads` 与 `placeCallResultReads` 的
`layout.call_result_stack` 分支）走 `BodyPrologue.directAnchor`：单 reader → 该 reader，多 reader →
`segmentEntryServing` 的段入口。落槽半边与形参半边的两挡没有接进来——`groupByBody`（同 body 最早 reader
＝线性 body 的最近支配点）与 `preheaderFor`（环容器 preheader）。于是同 body 多 reader 用了比最近支配点
更早的段入口（静态相同、动态与 live range 更差），单 reader 在环内又用了比段入口更晚的 reader 锚点
（每迭代一条）。

**修法**：两处改调 `groupReaders(def_node, readers, .def_reader, entry_root)`（`.stack` 的 `def_node` 取
zcall、payload 取 `@yield`；`placeDirectYieldReads` 要把 `entry_root` 传进来），删掉 `directAnchor`／
`DirectAnchor`／`segmentEntryServing`，`ReadAnchorKind.segment_entry` 与 `check-log-schema.py`／
`failure-handling.md` 的闭集同步删除。`preheaderFor` 的三道证明对 direct 存储正好成立：环在续点段内时
preheader 也在段内（drive 从续点进入必先经过它），`def_node < container_node` 排除“环里有挂起点”的形状
（那种形状里 payload 每次 dispatch 重写，留在每 reader 是**强制**的）。

**验收**：`zfn-call-result-load-same-segment` 的 `(2,1) segment_entry` → `body_first`；
`zfn-call-result-load-if-arms` 与 `zfn-payload-load-if-arms` 的 `(2,1) segment_entry` → `(2,2) def_reader`
（兄弟臂回到 `closed-issues.md` 判词的那一端）；两个 loop 探针 → `container (1,1)` 且 load 在 preheader
block；`zcall-result-entry-early-exit` 的 load 落到 `flag` 测试之后（门补一条“load 不在早退分支之前”）。
语料 `anchor_kind` 分布：`call-result-load` 的 `segment_entry` 93 与 `payload-load` 的 5 清零，`loads` 只在
兄弟臂形状 +1，`frame-bytes` Δ0。

**回归钉**：两个 `one-reader` pin 保持 `def_reader`（懒锚点不能回退）；兄弟臂的 `(2,2)` 与判词一致，
不要为了回到 1 条重新引入段入口。

新症状先登记为条目再动手，写明症状（可复现的命令或用例）、机理（哪张表／哪条边／哪段代码）、
修法、验收（钉子）与回归钉。准入以 `z-spec.md` §5.2 的窄拒绝清单为唯一的语义性拒绝；其余
“只准入 X”按 **NYI** 登记。结果位置与任务字段的良构条件见 `z-spec.md` §1.1、§5.2。

## 2. 当前水线（唯一基准）

指纹 `168bed68614b35cacbef9406e81a7eb0bf53af38bfc2c78db7dbfaa52182d1ac`
（`cat build/stage3/.source-stamp`；内容指纹，`LC_ALL=C`，跨机可比）。

本指纹上的读数（2026-11-28）：`./work/build.sh` **BUILD OK**（增量）。Debug 批量口径：
全量 `./work/run-tests.sh` **739/739 PASS**；`./work/run-reject.sh` **124/124 REJECT**；
`./work/suites/run-iterator.sh` **19/19 PASS**；`./work/suites/run-iterator-reject.sh`
**18/18 REJECT**；`./work/run-unit.sh` **121/121**（`z_lowering` 过滤 **72/72**）；
`./work/gates.sh` **pass=51 red=0 skip=0 (total=51)**；牙齿 `./work/tools/gates/sweep-gate-teeth.sh`
**144/144**；形状矩阵 `./work/run-shape.sh` **156/156 PASS**。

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
