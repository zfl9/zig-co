# z-dialect 待办（open issues）

> 本文件只放两样：**当前 open 的事项**与**当前水线**。
> 已关闭实现的判词写在承载该规则的文档、源码注释与测试里；“不做”的裁定与重开判据在 `closed-issues.md`；
> 语义、窄拒绝与良构条件以 `z-spec.md` 为准；命令、报数口径、取证纪律与测量方法在 `conventions.md`
> （§2 命令，§4 取证）；失败与诊断在 `failure-handling.md`。过程与旧读数用 `git log` 查。

## 1. 当前 open 条目

新症状先登记为条目再动手，写明症状（可复现的命令或用例）、机理（哪张表／哪条边／哪段代码）、
修法、验收（钉子）与回归钉。准入以 `z-spec.md` §5.2 的窄拒绝清单为唯一的语义性拒绝；其余
“只准入 X”按 **NYI** 登记。结果位置与任务字段的良构条件见 `z-spec.md` §1.1、§5.2。

### 同段兄弟 body 的帧槽 reader 仍各付一条 load（段入口可直接服务）

**症状**：`tests-probe/zcall-result-frame-if-arms.zig` 里同一个函数两个值、同样两个 reader 分居 `if`
两臂——`.stack` 的 call result 报 `segment_entry uses=2 loads=1`，跨挂起的那个报
`continuation uses=2 loads=2`（每条 load 读同一个帧槽）。`tests/zfn-spill-load-if-arms.zig` 是
register value 的同形状反向钉（2 条，门 `spill-load` 的期望值就是 2）。复现：
`ZIG_CO_IR=pre ZIG_CO_ZFLAGS="--debug-log z_lowering" ./work/run-probe.sh -j1 zcall-result-frame-if-arms`。

**机理**：`BodyPrologue.groupReaders` 按 `readerBodyId` 分 body 组，`if` 两臂是两个 body，于是每组只有
一个 reader、各付一条 load。改锚点的三道证明（`anchorReachesInSegment`、`preheaderFor`）都只认
“组内最早 reader”或“环容器 preheader”，没有“段入口”这一档——而段入口恰恰是唯一一个不需要支配分析
就能支配兄弟 body 的位置。

**为什么可做**：一个段（续点之后的那段）由 emitter 在续点处唯一打开，段入口支配段内全部节点；帧槽的
store 在更早的段（callee 交付或 resume value save），到段入口时该存储已持有本次的值。所以对每个 body
组只需再问三条，判据与 direct 半边同形：组内 reader 全在同一个段、段入口在 store 之后
（`entry_node > def_node`）、`crossesSuspend(entry, member)` 对每个成员为假。三条都过就把该组锚点从
“最早 reader”换成段入口，报 `segment_entry`；否则保持现状。**不需要** `closed-issues.md` 里规则 C 的
指令级支配树——那条判词说的是“没有支配分析可选共同支配点”，段入口是结构事实。

**修法**：在 `groupReaders` 的 body 分组之后、`preheaderFor` 之前（或之后，二者互斥）加一步
“段入口替代”，复用 `BodyPrologue.segmentEntryServing` 的判据形状（它现在按 def 取续点段，这里要按组
取成员所在段的入口——`SuspensionGraph` 需要一条“节点所在段的入口”查询，或按最近的支配挂起点反推）。

**收益只有静态条数**：两臂互斥，运行时每次进段只执行**一条** load——换成段入口之后仍然是一条
（若只有其中一条臂读这个值，段入口反而会多执行一次）。所以这个形状的差别是：

| 维度 | 现状（每臂一条） | 段入口（一条） |
|---|---|---|
| 静态条数 | 2 | **1** |
| 运行时执行次数 | 每次进段 1 次 | 每次进段 1 次（只有一条臂读时 **更多**） |
| 值的 live range | 在臂内，短 | **跨分支**，多一个活跃值（可能多寄存器／多 spill） |
| 帧字节／放置读数 | — | Δ0 |

**为什么它可能不值得做**：`groupReaders` 把 load 放在**最早的 reader** 上，这本身就是“尽量晚、尽量
短 live range”的做法，和 spill 半边“同体多 reader 共享”不是同一件事——后者的 reader 在同一条执行
路径上，共享是纯赚（动态次数不变、静态更少、live range 不变）；兄弟臂则是互斥路径，共享只省静态条数，
还付 live range。要真正改善（既省条数又不延长 live range）需要“支配全部读者的**最晚**位置”，那是
`closed-issues.md` 里规则 C 的指令级支配分析；段入口只是最保守的那个支配点，等价于把 load 提前。

**验收（若做）**：`zfn-spill-load-if-arms` 从 `def_reader` 2 条变 `segment_entry` 1 条，门 `spill-load`
的期望值随之翻转（那条钉本来就是“这一形状不共享”的反向钉，翻转要同时改它的注释与门）；
`zcall-result-frame-if-arms` 的 `continuation` 行变 `segment_entry uses=2 loads=1`。语料级静态上限：§2.39
的 `continuation` 65 个 def 里 6 个是 `uses=2 loads=2`，即最多省 6 条（337 的 1.8%）。

**倾向判词：不做**——收益只剩静态条数，动态次数不变或更差，还付 live range；单独为它引入“节点所在
段入口”查询换不到运行时收益。条目留在这里等裁定：若关闭，写进 `closed-issues.md` 并注明“规则 C 的支配
分析若因别的理由重新开工，最晚共同支配点顺手覆盖此形状”。

### 同一 body 的多条形参 load 没有合并（逐 reader 一条）

**症状**：一个形参在同一个 body 里被读 k 次，就有 k 条 load，落点就是那 k 个 reader 各自的位置。
`tests-probe/zparam-read-three-times.zig`（一次挂起之后 `p + p * 2 + p * 3`）在 `pre` 与 `opt` 两个模块里
都是 **3 条** `load i32, ptr %5`；语料里同形状更小：`catch-min.leaf` 的 `ZLabel1` 对同一帧字段
（`{ i8, [3 x i8], i32, i32 }` 的字段 3）连读两次，两条 load 同块。复现：
`ZIG_CO_IR=pre ZIG_CO_ZFLAGS="--debug-log z_lowering" ./work/run-probe.sh -j1 zparam-read-three-times`。
两个模块里都是 3 条：本仓库的 `opt` 就是 Debug 档优化后的模块，它没有把这三条合并掉，所以这个形状在
Debug 口径下是实打实地多两条 load。

**机理**：`BodyPrologue.ParamReaders.emit`（`plain_readers` 那一支，`BodyPrologue.zig` 的 `loadRedirect`）
对每个 reader 各铺一条 load。四态放置里“reader 旁”这一态是**逐 reader** 的，不做同 body 合并；同 body
合并是帧槽半边 `BodyPrologue.groupReaders` 的 `body_first` 规则，形参半边没有对应的一步。

**为什么它可以合并**：形参槽在 spawn 侧写一次，body 里没有 store（门
`check-zfn-param-load.py` 每例都断言“参数槽只读”），所以 load 的位置只取决于“哪条 reader 在它之后”，
不取决于挂在哪个段。同一 body 的成员按发射序线性执行（这正是 `groupReaders` 用 `readerBodyId` 分组
的安全前提，`tests-probe/zspill-arm-and-join.zig` 反向钉住了它的边界：`if` 两臂分属两个 body，所以
`continuation uses=2 loads=2`），因此把 load 放在该 body 最早的 reader 上，动态执行次数不变、静态条数
从 k 降到 1；同 block 的情形更进一步——现在一条 block 执行两次 load，合并后只执行一次。

**读数面**：语料（`ZIG_CO_IR=pre` 全量 738 例，85 个 batch 模块）静态清点：0 store 的帧字段 752 个、
共 965 条 load，其中 133 个字段带 >1 条 load（346 条）；**17 个字段出现“同一个 block 里两条 load”**
（66 条 load）——这是只有形参（或 `value_container`，见下）能出现的形状，分组生效的家族在同一个 block
里不会有第二条。`spill-load` 的 `body_first` 22 个 def 说明帧槽半边已经在做这件事。

**修法**：形参四态里只改“reader 旁”一态的粒度——按 `readerBodyId` 分组、组内锚在该 body 最早的 reader
（与 `groupReaders` 的 body 分组同一条规则，不需要 `preheaderFor`／`segmentEntryServing` 的任何证明，
也不需要 `def_node` 守卫：形参槽没有 def store）。`cycle_readers`／`cleanup_groups`／序言三态不动；
`fallback_to_prologue` 的粗粒度也不动（一旦序言 load 存在，所有 ordinary reader 都用它，动态次数不变、
静态更少）。

**不做/不混进来的**：兄弟 body（`if` 两臂）不合并——那是上一条目的静态-only 取舍；`value_container`
仍按 `closed-issues.md` 的判词逐 reader（它的存储在同一段里会被多个互斥投递点改写）。

**验收**：新 pin `tests/zfn-param-two-reads-one-block.zig`（挂起后 `p + p`），门 `check-zfn-param-load.py`
新增形状项（1 条 load、落在两个 reader 所在的那个 block），并保持 `both_mut`（两臂各一条）、
`late_done`（单 reader 在臂内）、循环/cleanup 五例的期望不变；语料里 17 个同 block 重复字段应清零，
`loads` 面下降、`frame-bytes` Δ0（`value_container` 的逐 reader 判词不变，它仍可能同块重复）。

**回退判据**：若合并后某个 pin 的 block 从“reader 所在块”变成别处（例如有人把整组 anchor 挪到段入口），
那是把“最近 reader”换成了“最保守支配点”，动态次数不再有保证，应回退而不是改期望。

## 2. 当前水线（唯一基准）

指纹 `887eb9b78933548ebd6961d7525e680ec288456fb7c78917b3c838754efca3e2`
（`cat build/stage3/.source-stamp`；内容指纹，`LC_ALL=C`，跨机可比）。

本指纹上的读数（2026-11-28）：`./work/build.sh` **BUILD OK**（增量）。Debug 批量口径：
全量 `./work/run-tests.sh` **738/738 PASS**；`./work/run-reject.sh` **124/124 REJECT**；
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
