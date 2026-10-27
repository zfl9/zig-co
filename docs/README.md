# docs 文档索引

> **收纳规则（2026-09-19 整理 ✓）**：**当前活跃**的主线档放 `docs/` 根 ✓，便于检索与维护；
> **历史**记录按类型归档 —— `sessions/`（会话交接与当轮记录 ✓）、`discussions/`（讨论、设计与实施记录 ✓）、
> `archive/`（已被推翻或一次性完成 ✓）；一律 `YYYY-MM-DD-主题.md` 命名 ✓。
> 本次移动 ✓：`progress.md` → `archive/2026-08-13-progress-stage1-log.md` ✓、
> `zpass-test-migration.md` → `archive/2026-09-10-test-migration.md` ✓
> （更早的会话档里仍写旧路径 ✗ —— **历史档不改写** ✓，需要时按“主题同名”在 `archive/` 找 ✓）。

## 权威层级（判据有冲突时，以序号小者为谁 ✓）

| # | 档 | 地位 |
|---|---|---|
| 1 | `zpass-final.md` | **spec（最高）**：语言语义、ABI、帧版式、窄拒绝清单、验收线（§5.1 第 7 条 = 出厂判据） |
| 2 | `zpass-open-issues.md` | **活台账**：任何条目的状态**以它为准** ✓（其余档只是索引与结论 ✓） |
| 3 | `zpass-roadmap.md` | **路线图**：功能完整度现状与剩余工作；只保留活状态，历史过程不进本文 ✓ |
| 4 | `conventions.md` | **工作规范（强制）**：文件收纳、脚本纪律、测试与报数口径、提交纪律、Agent 执行纪律；§9 编译器源码不变式 |

## 活文档（`docs/` 根）

| 文档 | 内容 |
|---|---|
| `zpass-final.md` ★ | **spec**：z 语言定义（`z_fn`/`@yield`/`z_call`/`@spawn`/`@resume`/`@cancel`/`@Task`/`@task`）、`ZTaskContext` 声明钩子、帧与 ABI、错误面、验收口径 |
| `zpass-open-issues.md` ★ | **活台账**：待办事项、现行契约、复现命令（历史过程不进本文） |
| `zpass-roadmap.md` ★ | **路线图**：现状与剩余工作索引（状态以台账为准） |
| `conventions.md` ★ | 工作规范：一次 bash 只做一种任务、kw-filter 口径、模式频率（日常 Debug / 里程碑 Release*）、合成 AIR 硬规则、ZIR 锁步、Agent 执行纪律 |
| `zpass-policy.md` | 拒因政策（`false`/`.rejected`/`todo`/`assert*`/`gateFail` 何时用）＋ fail-fast 原语＋构建模式＋**诊断行保留政策** |
| `zpass-glossary.md` | 术语表（域/结构/帧值流/R 系词汇）；锚点由 `work/tools/check-glossary-anchors.py` 守护 ✓（挂在 `run-reject.sh` ✓） |
| `z-guide.md` ★ | **用户向指南**：怎么用、什么会被拒（全部有钉子 ✓）、运行期行为、不承诺项 |
| `zpass-perf-baseline.md` | **性能基线**（帧字节 / 分配对齐 / 发射指令数）：两个仪器的口径与复现命令、当前数字、历史、诚实边界；**凡动帧版式/投递必追一行** ✓ |
| `zpass-port-checklist.md` | **上游拉取/rebase 必走**：`z_lower` 的隐式假设清单（顶层布局 pin + 人肉项） |
| `build-guide.md` | 构建与环境：`./work/build.sh` 单入口（全量/增量自动判定） |
| `review-zlower.md` | **现行 review 台账**（`z_lower.zig` 逐行精读）：覆盖表（24 单元）、发现索引（连续编号，随单元推进）、疑点 Q1/Q2、逐单元记录；新发现与疑点只进这里（裁定后另开修法提交） |
| `zlower-alloc-promotion.md` | **按需提升机制**：段的定义、`AllocDemote` 七条规则（判据/理由/伪代码例子）、判定顺序、实测分布与复现命令；回答“locals/spills 是不是无脑全量提到 frame” |
| `review-report.md` | **历史 review 报告**（冻结）：R2/R3 两轮的结论与处置；2026-10-18 起不再追加，新发现走 `review-zlower.md` |

> ★ = 长期档（跨会话引用）；其余为工具性/流程性档 ✓。

## 历史（按需检索，**不作判据** ✗）

| 目录 | 规模 | 内容 |
|---|---|---|
| `sessions/` | 159 篇（= `ls docs/sessions/*.md \| wc -l` ✓） | 会话交接与当轮记录 ✓。阶段分组：08-23～08-31（原语与前端）→ 09-04～09-10（z-pass 各阶段、phase-1 关账）→ 09-11～09-14（port 审计、G 系列、D1 迁移、矩阵与 spike）→ 09-15～09-17（S0/统一发射器、decline 归零、清池、cancel-drain、ZIR 锁步）→ 09-18～09-20（帧成本账与 ROI、帧最小化结项、文档收口、**`Result` 改名、旧痕清理、投递三档阶梯落地、std↔pass 契约面、加固轮（tripwire 门 / IR 实测 / 值容器槽阶梯）、`spawning` 改名 + yield direct 档、派发改稠密 switch ✓ + `z_labeladdr`/`z_indirectbr` 退役 ✓、pc 位宽自适应 ✓、tuple 声明对齐（帧槽对齐闭环 ✓）+ 对齐钉子 ×2 ✓、活账本刷新 ✓、**环回携带判据（方案 B：线性段 ∨ 环回携带 ✓）+ raw-word 兜底退役 ✗（净 −38 行 ✓、帧字节反降 ✓）+ 三处同类盲区收口 ✓ + 判据火线常驻 ✓ + 四形状钉子与**正向见证**  ✓（同形双任务交替 ✓）+ 屏障不变量入代码 ✓ + 溢出/环携带判据「已达但无见证」✗（三注入全绿 ✓）+ 深夜交接档 ✓**）→ 09-21～09-22（**走查覆盖弧线** ✓：前置位图 ✓（`62c2d6d7` ✓）+ 对照自检：对上游打印器比对操作数 ✓（`dacd719b` ✓）+ **接线成门** ✓（`b91ad20c` ✓）+ 帧分组边界审计 ✓（`8e512fb9` ✓）+ 越界渲染记账 ✓（`6e304419` ✓）+ 帧 `padding` 归属测量 ✓（`8770813a` ✓）+ **交接档** ✓）→ 09-23～09-30（R2 收口与 P2 批次、tuple 对齐三项、`z_yield` 改 must-lower、深夜交接档 ✓）→ 10-12～10-15（**R2-01..42 全部处置 ✓**、**R3 精读 R3-01..13 全部处置/入账 ✓**：P0 R3-06/07 per-site relink + dispatch 建边 ✓（三例毕业）、批 B + R3-10 锁竞争 ✓、R3-02 包线常量 ✓、**方案 B 包线 64→256 + 专属报文 ✓**、R3-12/13 内联 pseudo-instruction + tripwire 收敛 ✓（两例回归）、R3-11 超线性定位 ✓（修法未实施）、晚间交接档 ✓、**Pass C `z_lower` 行 1–1713 逐行** ✓（R3-14..19：arity 无关的 prologue 覆盖检查、残标点名、恒开布局守卫、死指针；新钉 `manyarg-64-cross` ✓）、**Pass D Part 15/16 逐行 + 探针** ✓（四类发现全部入账：`z_spawn` 的 `.none` 槽 abort、`switch … continue` 合法形状被拒、`z_call` 尾字三方契约、宽度代价实测；**零源码改动** ✓）、**Pass D 交接档** ✓）→ 10-16（**R3-22 契约对齐 ✓、try_ptr 覆盖实测结项 ✓、R3-23 决定与两步规划入档 ✓、G3/台账/roadmap 记账收口 ✓、pseudo 改名弧收尾 ✓、晚间交接档 ✓、**`switch ... continue :label` 诊断口径落地** ✓（`bc760254`：walk abstain 点名构造 + 12 处现场全标 + 报文表↔锁步门交叉校验 + reject 钉 + 7 个 staged 探针））→ 10-17（**`switch ... continue :label` 真支持落地** ✓（`loop_switch_br` 进帧槽：头部分派载槽、`switch_dispatch` 存槽回跳；7 探针转正 + 4 新用例（嵌套 / 站结果操作数 / case 内挂起 + cancel / `break` 混用）；`ACK_ABSTAIN` 与 reject 钉退休 ✓；水线 538 · 63 · 64 · 83-5-0，指纹 `f49c0853`）、**宽体代价修法** ✓（`useIsLoopCarried` 先问廉价半 + `commonLoopBody` 改「每体预计算 loop-祖先链」的锁步比较；`perf-wide-arms-400` 72s→5.0s、`perf-wide-sequence-400` 133s→5.7s；4 个计时探针入 staging；同轮修 `emitPlan` 两处跨 append 的 `view.typeOf` ⇒ 借出审计回到 0 findings；水线 538 · 63 · 64 · 83-5-0，指纹 `2f239bc2`）、**深层轴复测** ✓（`work/tools/gen-deep-shape.py` 重建同形三档 + 临时抬包线构建：400 层埋站 78.2s→5.8s、顶层站 106.0s→5.7s（13.4×/18.6× 并收拢到同一条线）；包线内 100 层埋站 2.967s vs 顶层站 2.966s；探针 7/7 PASS；抬包线的前置已满足，包线取值仍为独立决策；**溢出配对代价普查** ✓（`docs/sessions/2026-10-18-spill-cost-census.md`：临时计量构建（旧值已回退、指纹 `2f239bc2`）给出实测常数 —— 一次哈希查找 ≈130–150ns、配对循环每对 7 次；arms-400 的 1.15s 配对循环里 `stationRunsAfterUse` 595ms、`useIsLoopCarried` 自身 350ms；**站点密集形状的 24s 里 23.4s 是屏障扫描** ⇒ ③ 的旧口径被实测否决（2.6%）、新增 **⑥ 屏障 O(1)** 与 **④ 反向边索引**（1.15M 对里只有 1628 对真使用者 ⇒ 5.03s → ≈2.9s）两项；包线 400 层 rc=0 ⇒ 正确性风险排除，真正的笼子是两个 walker 的 ~4N² ⇒ 取值宜千级；四项已按实测重排优先级；**② 稠密化落地** ✓（`0cf73c9b`：`body_of`/`seg_of`/`pos_of` 改按 AIR 索引稠密数组（`InstTable`）⇒ arms 5.03→4.11s、seq 5.71→4.00s、站点密集 26.84→5.68s（4.72×）；水线 538·63·64·8，指纹 `27cedc5b`；形状转正为 `work/tools/gen-station-shape.py` + `perf-station-dense-100`）；**⑥ 屏障的 value 半边落地** ✓（`6a21d857`：站点密集 5.68→2.89s）与 **④ 反向边索引落地** ✓（`b047167e`：arms 4.08→3.97s、seq 4.02→3.84s，pass 不再含 O(defs × insts) 项；借出审计抓到过 `usersOf` 返回切片一例并改用游标）⇒ 对 ① 之前累计 18.1× / 34.7× / 9.6×；水线 538·63·64·8，指纹 `49db2513`）；**pass 余量普查与包线取值** ✓（`docs/sessions/2026-10-18-pass-residual-and-envelope.md`：临时相位计量（已回退、指纹复原 `49db2513`）⇒ pass 残余只有 `verifyEmittedBody`（arms-400 **884/907ms**、seq-400 1042/1052ms，其余八相位 ≤3ms）⇒ 无第二个二次项；宽 × 深矩阵（生成器加 `--width`，全在包线内）pass 总时长 17–366ms 且均以 verify 为主；**③ / ⑥ 的 `.local` 半边 / 降级扫描三项按实测 ≤2.5ms 关闭**；包线换算比 **2 体层/源级** ⇒ `max_body_nesting` **256 → 1024**（≈512 源级；129/400 源级 rc=0（400 层跑通 `ok 7`）、520 干净拒绝），常量理由按实测重写；新开项：verify 的支配检查改支配树 DFS（随后已落地 ✓）；水线 538·63·64·8，指纹 `a5fd8c08`；**验证器支配检查重写** ✓（`1fc4a77b`：边表建一次 + 一次支配树（Cooper/Harvey/Kennedy）+ 前序区间 + 可见性谓词，替掉「逐块割边可达性 + 逐块物化定义集合」；对照自检零分歧（先以反转参照侧的阳性对照证明它确实在跑）⇒ 538 语料 + 5 热点形状；arms-400 3.97→2.79/3.16s、seq-400 3.84→2.82/2.88s；**宽分派形状悬崖修复** ✓（`e0ab7769`：`assertLowered` 的 BFS 曾带 `max_bodies = 1024` 上界，而发射体入口分派每站一臂 ⇒ 站数 ≥1023 的合法 z_fn 被拒（1100 个 `@yield()` 实测 `emit_shape` ✗）；上界删除（体嵌套 ⇒ 走查线性），新增钉 `tests/many-stations-wide-dispatch.zig`；水线 539·63·64·8，指纹 `919f54d9`）与 **`dead-decl-scan.py` 自指死码盲区修复** ✓（`f98f72de`：自指不算引用 + extent 误判修正；`1fd83afb^` 上旧 0 → 新 15（含 `PlantSurvey`），本树两者同为 0）；**B 组文档账清收** ✓（perf-baseline §2.6/§2.7 与 review-report 的 R3-11 / `slot` / switch-continue 三处旧“未实施”改为“已落地/已关闭”并附提交号）；**`z_lower` 逐行精读弧开轮** ✓（按 24 个固定单元全文精读 `z_lower.zig`（8535 行 / 122 顶层 fn），唯一记录处 = `docs/review-zlower.md`：覆盖表 + 发现索引（D1–D30）+ 疑点（Q1/Q2）+ 逐单元记录；U1–U16/24 已读 ✓（`3a1ee53a`…`a06afff0`）、期间两批 staged 探针（comptime 剪枝对、switch 臂 drive/search 边界）；发现先入账、裁定统一批次待启；深夜交接档 ✓）→ 10-19（**精读收尾：覆盖表 24/24 ✓**（U17–U24 逐单元记账）；**审定批次全部落地**：Batch A 注释/文案（3 笔）、Batch B 代码清理（3 笔）、审计/诊断三笔（D6 `verifyBody` 走 `assertChildren` / D19 drive 拒绝具名日志 / D32 `planAudit` 具名 reason / D34 per-site cont_label）、数据模型/防御三批（D36(a)/D10(a)/D20/D22/D27/D30 → D35(b)/D15③ → D13② `RefReader` / D31 `golden`→baseline 全族改名）；**D15 全清** ✓（① `.z_spawn` 解码搬进 `extra()` ＋门加 `ZSpawn` 行）；**D40 全清** ✓（drain 收集改按 survey 体枚举 ＋ drain 内伪指令搜索与写回：`PseudoLoc.drain_site`、`writeDrainBody`、`ZSnapshot.drains`、`verifyLoweredAir` 增根；5 例探针转正 `tests/` 带取消臂可观测断言）；水线 544·63·64·8（指纹 `043ffdf3`）；**D41（零宽 `loop_switch_br`）与 D17（switch 臂搜索）待启**；傍晚交接档 ✓）→ 10-19 深夜（**D41 零宽 `loop_switch_br` 操作数 support** ✓（零宽操作数不占帧槽、头部不发 store/load、`switch_dispatch` 只回跳；普通函数对照留 staged 作上游致命证据；探针三轮加强转正）、**D38** ✓（`resolveIesUnion` 改 `Allocator.Error!?Type`，两处上升 OOM）、**D17 switch 臂搜索＋回写 support** ✓（`Arm`/`PseudoLoc.case_idx`、`switchArmOf`、`writeSwitchBody` 载荷整段重建、`setPayload` 增两个 switch 标签；三例加强转正；**D42 视图窗口**入账）、**D8 裁定材料**（临时补丁已回退、指纹复原；选项 1 全绿但未落地）、水线 548·63·64·8（指纹 `4e8bb88e`）；深夜交接档 ✓）→ 10-20（**D8 落地** ✓（剪枝剪空的 z_fn 体由 leaf 路认领 ＋ 收尾兜底按已记 decline 在声明处报错；两探针加强转正 `tests/zfn-pruned-yield{,-actor}.zig`）、**路由 → 两相流水线** ✓（相一展开任何函数的驱动伪指令、相二 z_fn 一律 lower；三个 `lowered_*` 标志并一（D3 全清）、混用守卫改 `ice` 并修正 `@spawn` 内建 `z_call` 的误判、`pseudos_none` 特例被吸收；术语表“五域” → “两相 ＋ 两族展开”）、**Q2 关闭** ✓（spawn-meta 横切结论无缺口 ⇒ `Zcu.z_ctx_validated` ＋ 三处 `ice`；`on_finish` 首钉 `tests/ctx-on-finish.zig` 三终态）、**Q1 关闭** ✓（按“谁能修”分桶写进 `zpass-policy.md`；四类出口逐站普查；`TaskHead.resolve` 三处错桶改 `ice`、两个 decline 标签与 `variantMatches` 删除）、**D43** ✓（已失败编译的残余行降 `log.debug`）、两条 `z_resume` 记账了结（`tests/leaf-drives-tasks.zig` 补钉）＋活文档两句改真话、水线 553·63·64·8（指纹 `e896741e`）；晚间交接档 ✓）→ 10-20 夜间（**spec 节号棘轮闭环** ✓（62 处改实述 ＋ 新门 `check-spec-refs.py`（17 闸）→ 余 45 处一并改实述、allowlist 排空，基线 0 ⇒ 新引用首次即 FAIL）、**台账收口核查** ✓（D1–D43 全处置、Q1/Q2 关）、**第二轮（处置增量复核，档位 C）开章** ✓（+934/−511、187 hunk、58 声明；五问方法；处置↔提交对照表 18 行）、**U25/U26/U27 复核** ✓（TaskHead 族 / 终端序列与视图窗口 / 帧布局族＋`zLowerFnBody` 两相＋残留；混用守卫 `call < spawn` 不可达的根据、D8 认领条件随两相消解）、**D44** ✓（源码注释又指路 doc：两条改实述；源码侧指针门留裁）、**跨模块 ctx 探针** ✓（两模块各声明 `ZTaskContext` ⇒ `hook=A` ×2，Q2 前件实测）、水线 553·63·64·8（指纹 `1d397fa0`）；夜间交接档 ✓）→ 10-21（**U25–U30 复核续** ✓（U25–U29 已读；**U30** ✓ 伪指令定位/回写族、四处跨层核对 ＋ `switch` else 臂实测；**D49–D53 入账** ✓（`118a9d95`）；**标签清单按因果排序** ✓（10 处清单统一为 `z_yield` → `z_call` → …、超长守卫折行；`3e63feb1`）；**D49–D53 处置** ✓（三处注释改实述、`abiSizeSema` 的 OOM/`AnalysisFail` 改上抛、`spliceAtLoc` 落空断言；`fa65779d`）；**switch else 锚点转正** ✓（`tests/resume-in-switch-else.zig`，正例 556→557；`80b59fed`）；水线 557·63·66·8（指纹 `c52bc608`，本指纹按抽样纪律测量）；交接档 ✓；**U35/U36/U37 复核** ✓（发射后自检族 / 计划层可重建 / `emitPlan` 前半；**D59** ✓ 支配区间三单测（单元 66→69，变异验证有牙）、**D60** ✓ 栈档扫描的分工写明、**D61** ✓ 两处标记把"第一次 AIR 增长"说错位；水线 557·63·69·8（指纹 `dd20e838`）；深夜交接档 ✓）→ 10-26（**发射后验证层精读** ✓（`docs/sessions/2026-10-26-emitted-body-verifier-reading.md`：5 条关系 ＋ 4 个盲点（含 `label_block.put` 重复 id 缺口）＋ 上游验证器实测（LLVM 7,758 / Swift 7,162 / V8 2,297 / Cranelift 1,963 / rustc 1,565 / Go 631）＋ `CoroSplit` 的自白 ＋ P1 注入闸计划；源码零改动，指纹 `0ed17c17…` 不变）＋ **晚交接档** ✓（`docs/sessions/2026-10-26-handoff-home.md`：两个提案落地（含 `-O4` 归一化实测后撤销）、上游基线 recipe ＋ pin（实测 39 文件 / +3,759 / −142）、验证层精读（D166）与 P3 记录（D167）、判别性腿的口径、P1 → `dup-label-id` → P3 → P2 的下一步））→ 10-27（**水线与台账语义收口** ✓（补 D168／D174 两条水线、四个指纹从 detached worktree 复算、台账首列三义写明；`zpass-policy.md` 补“`--debug-log z_lower` 才能看到 debug 行”）＋ **13 道闸逐个证明会红** ✓（污染一个输入 ⇒ 非零退出 ＋ 报文点名 ⇒ 还原；`work/tools/gate-teeth-sweep.sh`，D175）＋ **spills 按需比率** ✓（D176：8,365 候选 → 207 槽 2.5%）＋ **locals 按需比率** ✓（D177：926 → 537，58.0%；两次修正来自与阶梯行对账）＋ **槽位复用上界 ⇒ 不做** ✓（D178：全语料 942 B、0.95 B/帧、80.6% body 只有 0/1 槽；三处对账入 `frame-bytes-census.py`）＋ **验证器弧线结案** ✓（D179：P2 纯函数抽取与语义 oracle 均按判据不做，各留重开判据 ⇒ §8 四个决定点全有结论）
＋ 本段档 ✓） |
| `discussions/` | 40 篇 | 讨论/设计/实施记录（现行参考但非判据 ✓），如 `2026-09-13-container-admission-frontier`（D 家族施工图）、`2026-09-14-flat-cfg-spike`、`2026-09-14-shape-matrix-baseline`、`2026-09-14-unified-frame-and-lowering`（架构指令，已落地归档 ✓）、`2026-09-19-indirectbr-vs-switch-dispatch`（派发机制调研：定案 = **改稠密 switch** ✓，已落地 ✓）、`2026-09-25-result-location-semantics`（`.{}` vs `T{}` 拷贝差别的上游源码考据 ✓）、`2026-10-26-self-referential-locals-across-suspend`（自引用局部对象跨挂起：alloc 提升而非值 spill，值拷贝与生命周期边界）、`2026-10-27-cross-compile-probe-and-macho-x86_64`（LLVM 交叉编译探针矩阵与 x86_64-macos MachO relaxation 回归调研） |
| `archive/` | 8 篇 | 已被推翻或一次性完成 ✓：早期 design/execution-model（被语法重构与计算 goto 推翻）、环境与工作流备忘、compiler-perf 实验、`progress.md`（阶段史）、`zpass-test-migration.md`、pseudo-instruction 生命周期（plant 管线时代） |
| `patches/` | 2 个 | 补丁备份（E4/E5 自研后端根治、快照守卫 WIP） |

## 参考材料（`ref/`，非文档）

* `ref/llvm/`：LLVM 协程文档 + 01–06 号 IR 原型（备选路线验证记录）
* `ref/rust/`：Rust 协程布局参考（coroutine_drop/layout）
* `ref/zig-0.10.1/`、`ref/zig-history/`、`ref/gcc/`：历史源码考古材料

## 维护约定

1. **新档落位** ✓：会话交接 → `sessions/YYYY-MM-DD-时段-主题.md` ✓；讨论/设计 → `discussions/` ✓；
   被推翻或完成的 → `archive/` ✓（用 `git mv` ✓）；只有**当前活跃**的主线档才进 `docs/` 根 ✓。
2. **状态以台账为准** ✓：改条目状态只改 `zpass-open-issues.md` ✓，其余档只做索引与结论 ✓。
3. **历史档不改写** ✗：用词、路径、结论如实保留当时状态 ✓；需要澄清时**加注** ✓（例：已归档的 pseudo-instruction 生命周期档 §4 的退役标注 ✓）。
4. **退役要标** ✓：某机制/路径被删后，在描述它的**现行档**里加“已退役 ⇒ 现行是 X” ✓，避免读者按旧路找代码 ✗。
