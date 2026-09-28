# z_lower 术语表（Glossary）

> 服务对象：`work/zig-src/src/z_lower.zig`（z-pass lowering pass）。
> 用途：把散落在代码注释里的架构词汇集中定义——新人读代码遇到词先查此表，
> 不靠 grep 反推。条目 = 术语 → 一句话定义 → 代码锚点（函数名 / 当前行号）。
> 更新纪律：改代码时若动了表中概念，顺手更新本表（与 AGENTS §5 同列自查项）。

## 域划分（pass 五域）

| 词 | 定义 | 锚点 |
|---|---|---|
| leaf | 直线/简单双臂形状的 lowering 域（无嵌套子帧调用） | `lowerLeaf` |
| comp | compositor 域：含嵌套子帧调用的形状（multi-station） | `lowerCompositor` |
| **plant**（已退役 ✗） | comp 旧装配机（survey→门→分区→帧→派发→装配）；与 loop-fast 一起被**统一扁平发射器**取代 ⇒ 词条保留仅供读旧注释 | 无（退役 ✓；现行 = `Emitter`） |
| drive | resume/cancel 合成（actor 驱动帧） | `driveActorInner` / `expandDrive` |
| spawn | z_spawn 展开（alloc size 回写 + entry store） | `expandSpawnOne` |

## 结构概念

| 词 | 定义 | 锚点 |
|---|---|---|
| marker | Sema 发出的 z_* 挂起标记指令（z_yield/z_call/z_resume/z_cancel/z_spawn），pass 的改写对象 | `wantMarkTag` |
| survey | 对 Sema 原始体的递归体树扫描（纯读）：输出 body 归属 + 挂起点表 + 段号 | `CfgSurvey` |
| segment（段） | 直线切分单元；段号 = 挂起点 survey 序（suspend ordinal），与 resume id 同源 | `segOf` |
| body | AIR block/loop/cond 臂等指令体（成员表由 survey 记录） | `CfgSurvey.BodyInfo` |
| suspend point | z_yield/z_call 挂起点（跨它 def→use 需 spill 或经帧） | `CfgSurvey.YieldSite` |
| station（站点） | 运行期挂起槽位（编号执行单元；直段常一 site 对一 station；loop-cond 一 site 含 cond＋body 双站；汇入点无 site 记录） | `emitStation` / `plan.cont_label` |
| station 投递阶梯（三档） | 站结果到消费者的三条路：**直投**（0 槽；唯一消费者且形状可直写）/ **栈槽**（`station_stack`，入口区 `alloc`；判据 = 读全在同一次运行内 ⇒ 不必跨挂起）/ **帧槽**（`station_slot`，跨挂起必须） | `deliveryPtr` / `markerReadsStayInRun` |
| 值容器槽阶梯（两档） | 有值容器（`block`/`loop`/`inline_block`）的槽走同一阶梯：**栈槽**（`block_stack`，判据 = 写者与读者同段；写者 = 投递的 `br` + 投递进该容器的 station，两者都不被 use walk 上报 ⇒ 必须显式找）/ **帧槽**（`block_slot`，跨挂起） | `blockStaysOnStack` / `brNamesContainerLive` |
| yield 结果槽阶梯（两档） | `@yield` 恢复值走同一阶梯：**direct**（`yield_direct`，不占槽；驱动把 arg 写进 `task.state.resuming` 载荷，读全在同一次运行内 ⇒ 就地读载荷）/ **帧槽**（`yield_slot`，跨挂起 ⇒ 重入臂在续点复制进槽）。判据同站/容器（`markerReadsStayInRun`）；**复制只有帧档需要** ✓（下一次 resume 会覆盖载荷 ⇒ 跨挂起直读 = 静默错值 ✗） | `emitYieldRejoin` / `markerReadsStayInRun` |
| site | 识别期容器记录（*Of 识别器产物：marker＋args＋child_ty…；sites＝主干容器表，arm_sites＝臂内容器表，loop/switch_site＝容器描述） | `ZSite` 族 |
| early-exit | 首站单提前退出块（entry 求值 select(cond, done, S_1)） | `earlyRetOf` |
| carrier（已退役 ✗） | 首次进入一次性写入帧的跨重驱值（旧 comp 装配概念）；实现随死码清理删除 ✗ ⇒ 现行表达 = 帧槽 + dispatch 直跳 resume 段读旧值 | 无（退役 ✓） |
| twin tails | yield/done 双尾（ret.yielded / ret.done 出口对；原称 EXIT/DONE） | `assertLowered` 附近 |
| ztask_traits（旧名 `ztask_meta`，2026-09-18 更名） | 源语声明钩子（root 里声明）：**只声明类型**（`Result`（旧名 `ResultType`，2026-09-19 更名）/`ResumeArg` + 运行时载荷字段；取 C++ traits-class 义，无行为）；结构体本体内联进 `Task.ctx` | `Sema.getZTaskInfo` |
| 任务头按名寻址 | pass 不信任声明位置：按**字段名**解析 `entry`/`alloc_align`/`alloc_size`/`state`/`canceling`，与 `z_task_field_*` 常量比对，校验类型形状，并证明 state 变体序；不符即**响亮拒降** | `TaskHead.resolve` |
| 任务头（task head） | 一次分配里**位于帧之前的那一段**（TCB + 内联 `ctx`）；不承诺“纯控制块”——含用户载荷故不等同于行业 TCB；亦不用 `header`（生态义偏“描述性元数据”） | `lib/std/ztask.zig` `Task` |

## 帧 / 值流

| 词 | 定义 | 锚点 |
|---|---|---|
| frame | actor 帧（尾随 Task 头之后的元组）；槽区 = pc + params/locals/spills/child（组序 = `FrameLayout` 的 rank） | `FrameLayout` / `z_frame_ty_of` |
| prologue | 帧头派生：casted（bitcast 帧指针）/pc_ptr/base/param loads/result | leaf/comp 装配头 |
| spill（溢出） | 跨段值经帧槽传递（帧尾的 spills 槽区：cond 站结果 / 值溢出 / 循环跨界；SSA 式一写多读、不可寻址） | `appendSpill` / `spillAnalyze` |
| resume_id（原 rid） | 恢复站编号 = survey 序 + 1；存 pc、作跳转目标 | `plan.cont_label` |
| entry（原 R0） | 首入口：pc=0 经 dispatch 直达的第一个站 | `routeTopInst` 注释 |
| resume 1..N（原 R1..RN） | 挂起点恢复站；每站 = **重入**（rejoin：label + 值还原）+ **调用**（call） | `emitStation` |
| 重入（原 resume head / R-head，2026-09-25 结构化正名） | 恢复站的前半段（**代码段视角**）：重入点 label + 把跨挂起态还原为帧内可读态（child 指针/值重派生；yield 的 resume 值从 task payload 装入帧槽）。与 **mat（物化）** 是**同一张 `yield_slot` 表的两个视角**——**mat（物化）** 是**规划视角**（哪些值需要进槽），**重入** 是**发射视角**（那段代码长什么样）；两术语并存，不合并 | `emitStation` / `emitYieldRejoin` |
| dispatch（派发） | entry 的 [pc load, switch] 动态分派：pc 是**稠密序号**（见下条），case 值 = 0..N−1、case 体是一跳到对应恢复点的 `z_br`；**不取 blockaddress、不含 indirectbr**（这两样正是 LLVM 的 never-inline 理由 ✓ 故派发形状直接决定 actor 能不能被内联）；LLVM 自己可能把稠密 switch 降成 rodata 跳表 ✓ 不影响可内联性 ✓ 函数内除 entry 外**全静态** `z_br`/`z_condbr` | `appendZSwitchBr` 调用点 |
| pc | 帧首槽（`u32`）：**稠密序号** —— 0 = 入口 ✓ k+1 = `site_rank` 里第 k 个挂起点；挂起点写**常量**（一条 store ✓ 旧为 labeladdr/sub/trunc/store 四条），entry 读回后用 **switch** 派发（既不是地址、也不是跳表条目） | `z_frame_field_pc` / `site_rank` / `resumePcRef` / `appendZSwitchBr` |
| dispatch_ids（原 ids） | 派发表 = [0, resume 1..N, yield, done]（indirectbr 显式目标集） | `emitPlan` 表装配 |
| setup 段 / S_k | 每站首次进入段（S = setup；S_pre_j/S_1 等为表内标签） | comp 装配注释 |
| mat（物化） | 跨挂起值出处物化（materialize）；值 → 帧槽 → **resume 点 load**（从帧槽读回；与 `重入` 的“装入帧槽”反向）的映射 | `Emitter.yield_slot` |
| chunk | leaf 切分后的直线块（旧词，与 segment 混用过，现以 segment 为准） | leaf 装配注释 |
| Ra-dup | 双臂共享值每臂复制（else 臂经 Ra-dup result chain 消费 post-live 值） | `assertEmitOrder` 注释 |

## 形状词汇

| 词 | 定义 | 锚点 |
|---|---|---|
| plain-arm（原 5a） | 双臂形状、无主干站点（sites 空）：每臂独立尾 | 装配 gate 注释 |
| sink shape（原 5b） | 双臂汇入单一收尾站（post 只执行一次 → done 出口）；现由扁平平铺 + 汇入标号表达，无独立标号 | `plan.after_label` |
| join shape（原 5c） | 双臂 + 尾站（双臂汇入尾 trunk；汇入点处 spill stores 一次） | `plan.after_label` |
| straight（直线） | 无臂、无 cond 的平直线形状（扁平计划天然覆盖，无独立识别器） | `CfgSurvey` / `planBuild` |
| flat | 主干站点平铺（外层右嵌套重排） | flat 装配注释 |
| body_line / fast path（已退役 ✗） | loop 的常见形快道（曾与通用 loop 路径刻意重复）⇒ 统一扁平发射器后无此分叉 | 无（退役 ✓） |
| cond station / body station | cond-bit 消费双站（id 1 = cond 站、id 2 = body 站，各存 pc） | `R_cond` 注释族 |

## 终标签

| 词 | 定义 | 锚点 |
|---|---|---|
| yield（原 EXIT） | 挂起出口：actor 返回 `ActorRet.yielded`（驱动侧看到挂起） | `Emitter.yield_id` |
| done（原 DONE） | 完成出口：actor 返回 `ActorRet.done` | `Emitter.done_id` |
| join（原 JOIN） | 双臂 → 尾站汇入点（join shape；pc 永不取） | `plan.after_label` |
| sink（原 SINK） | 双臂完成汇入点（sink shape 单站；pc 永不取） | `plan.after_label` |
| rsel（原 RSEL） | 条件路由选择标签（condbr 直接路由；无臂时零开销；现无独立标号） | `appendZCondBr` |
| R_cond / R_arm | 条件站 / 臂站 resume 标签（loop/switch 装配） | loop/switch 装配注释 |
| cont（原 CONT） | 继续标签（cond 展开的 continuation 游标；switch 臂尾跳回点 / 段流展开指针） | `plan.cont_label` |

## 机制 / 纪律

| 词 | 定义 | 锚点 |
|---|---|---|
| gate（门） | 形状校验（`if (!cond) return false`）；154+ 道，防火墙非债 | 全文件 |
| todo | leaf 侧软拒（留 marker 保基线，带原因串） | `todo` |
| assert* | 自建结构断言（引用完整性 / 零 marker 残留 / 发射序 DFS） | `assertLowered` 等 |
| 快照回滚（原 ZSnap） | 非成功即 restore + drop frame 键（孤儿不外泄） | `dropFrameKeys` |
| live-fetch（原 F12 纪律） | 读时现取纪律：appends 会重分配 extra，借用切片不跨 append；owned copy / 现取 | `tagOf` / `dataOf` / helpers 区 |
| MarkerLoc / splice | 定位 marker 所在 body 并原位改写（写回整 body） | `locateMarkerBody` / `spliceAtLoc` |
| RefWalker | def→use 引用遍历器（spill 边收集 / 纯读检查） | `RefWalker` |
| hidden args | z_call 前的隐藏实参区（`z_hidden_param_count`） | `compChildCall` |
| shape zoo（形状动物园） | 形状识别器 + 逐形状豁免的累积形态；根因＝在结构化 AIR 层做 CFG 级协程劈分（降层错误）⇒ **统一扁平发射器已消解** ✓ | `CfgSurvey`；论证与四实现对照见 `docs/discussions/2026-09-14-uniform-lowering-study.md` |

## 旧名桥接（毕业表）

| 旧名 | 新名 | 说明 |
|---|---|---|
| 5a / 5b / 5c | plain-arm / sink shape / join shape | 形状族代号 |
| R0 | entry | 首入口 |
| R1..RN / R_k / R_1 | resume 1..N / resume k | 恢复站编号记号 |
| R-head / resume head | 重入（rejoin） | 恢复站重入段（2026-09-25 结构化正名；与 `mat` 并存不合并 ✓） |
| rid / z_rid_of | resume_id / resume_id_of | 站编号 / 站编号表 |
| ids | dispatch_ids | 派发表 |
| segs / segs_1 | segments / segments_1 | 段表缩写 |
| plant-1b* / 5a-gate 等 | plant-* / arm-* | 诊断段名前缀 |
| F12 / t7b2b / l2b-r-done | （删除）live-fetch 纪律 / 探针实名 | 修订号 / 测试代号 |
| appendZIndirectBr | appendZSwitchBr | 派发合成：计算地址 + 间接跳转 → 稠密序号 switch（2026-09-19） |
| appendZLabelAddr | （退役） | pc 不再存地址 ⇒ 取标定地址原语退出 lowering；AIR tag z_labeladdr 随后全链路删除（2026-09-19） |
| z_indirectbr | switch_br | 唯一动态跳转改由稠密序号 switch 承担（blockaddress/indirectbr 令 LLVM 拒内联，2026-09-19） |
| flatCfgStationReadsStayInRun | flatCfgMarkerReadsStayInRun | 判据被 yield 结果槽复用（2026-09-19 改名） |
| flatCfg*（57 名批量，另 flat_cfg_* 蛇形 10 名、Flat* 类型 6 名） | 去 flatCfg/flat_cfg/Flat 前缀（`markerReadsStayInRun`、`spillAnalyze`、`emitPlan` 等；三例特殊：`flatCfgBodyRef`→`surveyBodyRef`（`bodyRef` 方法已占）、`flatCfgVerifyBody`→`verifyEmittedBody`（旧 `verifyBody` 另有其职）、`flatCfgBrNamesContainer`→`brNamesContainerLive`（纯核 `brNamesContainer` 已占）） | 迁移期前缀退役（2026-09-23）；唯 `FlatPlan` 保留（裸 `Plan` 撞 Sema Plan-B 术语及注释） |
| yield_stack | yield_direct | yield 结果槽栈档退役：同运行档改为直读载荷，不占槽也不复制（2026-09-19） |
| BlockSlotPtr | SlotPtr | 栈/帧槽指针 + 是否需 append；被 yield 槽复用（2026-09-19 改名） |
| z_blockaddr / z_labeladdr | （退役） | 取标定地址原语；全链路删除（2026-09-19），入口派发改 `switch_br`，跳转拼写 = z_label/z_br/z_condbr |
| ResultType | Result | 任务结果声明（`ztask_traits`，2026-09-19 更名） |
| resume_mat | ZYieldMat / mat | 物化表 |

## 历史代号解码（只此一处；2026-09-17 起不再新造）

这些字母＋序号不携带技术信息，只有在追述旧讨论时才需要；因此集中列在此处。
**新写内容一律用实名**（见 `conventions.md` §8），不得新增代号，也不得在别处再开一份解码表。

| 家族 | 含义 | 当前仍被引用的实例 |
|---|---|---|
| `item N` | 旧问题台账（`zpass-open-issues.md`）的编号条目 | `item 17` = cancel 回卷跳过用户 defer（用例 `tests-bug/cancel-defer-unwind`）；`item 18` = 只加两个惰性 ZIR tag 即命名空间扫描崩溃（现场：`wip-drain-*` 分支）；`item 22` = 条件站非 void 子结果；`item 23` = `@shuffle`/`@splat` 跨挂起；`item 24` = 非标量值跨挂起（2026-09-18 已闭合） |
| `G1`–`G6` | `tests-bug/README.md` 的失败分组 | `G1` 一体一原语；`G3` marker NYI；`G5` AstGen must-contain 门；`G6` runfail |
| `D1`–`D9` | 待裁定设计决策表（`zpass-open-issues.md`） | `D1` 一体一原语禁令（维持）；`D2` z_fn 内 `@spawn`；`D3` cancel 回卷跳过用户 defer；`D4` 非标量值跨挂起（已闭合）；`D5` `zfn-erru-cancel` 断言处置；`D6` 条件站非 void 子结果；`D7` `@shuffle`/`@splat` 跨挂起；`D8` 用户 store `.entry` 拦截；`D9` 降层错误与形状组合爆炸。⚠️ **与下一条撞车**：`discussions/2026-09-14-zlower-architecture-review.md` 里另有一族同字母的诊断项（降层错误的成因 ✗） |
| `D1`–`D6`（诊断族 ✗） | `discussions/2026-09-14-zlower-architecture-review.md` 的**降层错误成因诊断项** —— 与上一行**完全无关** ✗ | `D1` 降层错误（在结构化 AIR 层做 CFG 级协程劈分）；`D2` 三套发射器并行；`D3` 判定与改写同体；`D4` 无中间表示；`D5` 无 verifier；`D6` 无质量度量 |
| `T1`–`T7` | 专题／任务行（同一台账） | `T4` 条件站与环内站系列；`T6` 混用迁移后的形状队列 |
| `L1` / `L2a`–`L2d` | 统一发射器推进切片 | `L1` 形状；`L2` 跨挂起 spill 与路由；`L2d` 拆旧路径 |
| `S0` / `S0′` / `S1`–`S3` | 帧布局收敛与行／列式发射器切片 | `S0` 帧布局构造器收敛；`S0′` 构造点合一 |
| `P0`–`P4` | 阶段／优先级编号 | `P0` 架构债（降层错误） |
| `B1`–`B3`、`C1`/`C2`、`D-1a`–`D-1c` | 早期审计／改造批次 | — |
| `R1`–`R7` | ⚠️ **两义**：曾为审计脚本的规则编号（2026-09-23 起改描述名，见 `audit-borrows.py` 头）；`wip-drain-bisect` 上的二分轮次（历史） | 本身即为“应当避免”的坏例 |
| `FIND-NN` / `Q-NN` / `O-N` | `review-report.md` 里的 review 发现／待审项／观察项 | 例：`FIND-12` 删除债（已由退役提交 `2db36e6d` 基本党现 ✓）；`FIND-13` 全部帧化偏离第 4 章；`Q-04` comp-legacy 取址保护链审计 |
| `slice ①`–`④` | 施工图（`discussions/2026-09-14-unified-frame-and-lowering.md`）的切片序号 | — |

**不算代号、无需改**：活文档的章节号（如 `docs/zpass-final.md` §1.1、本表上方各节）是导航；
用例文件名、脚本名、函数名、分支名里的描述性单词也都是实名。
