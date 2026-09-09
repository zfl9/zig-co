# Review ↔ 代码现状核对清单（2026-09-09，HEAD=`2f8aca57`，103/17/0/0）

> 更新志：09-09 夜批量刷新（P0-2/P0-3 部分/P1-6/P1-7 部分/P2-11/P2-12/P3-14/P3-15/P3-17/P3-18 关闭；计测全重跑）。
> 更新志2：夜 #16 关账＋site/station 术语纠正＋#9 生命周期交付；#13 记阻塞证据；修 4列表多余空列。
> 更新志3：夜 #10 关账（61560bd9，双绿）。
> 更新志4：夜坏味道普查关账（零 A 级不改码；pin bb6d24eb＋port-checklist 2f8aca57；P3 五项补理由；HEAD→2f8aca57）。

> 依据：`docs/sessions/2026-09-07-zlower-code-review.md`（854 行，含 §13.x 历次验收）逐章
> open 项提取 → 对 `src/z_lower.zig` 10345 行与 `docs/` 实测核对。目的：合批前唯一事实源。

## 一、已关闭（含本轮裂解，实测复核）

| # | 项 | 出处 | 证据 |
|---|---|---|---|
| 1 | 长参数中间层根治 | §13.14 P0 | `lowerCompLoop` = 2 参 / `lowerCompSwitch` = 2 参（ctx 携带，:3351/:3797）；`lowerCompLoopBodyFast` 7 参（df62c97a 中间态） |
| 2 | BaseRefs 单派生点（FrameLayout 落地） | §13.5-1 | d6dca7f5；:122 |
| 3 | PlantCtx/PlantSurvey/Outcome union + plant 断头台 | §13.16/13.17 | 1addff74 + 407a6aba；plant 3823 合成 = plantSurveyShape 1724 + lowerCompPlant 2099 |
| 4 | comp-whiletrue-min crash 根因修复 | §13.16 🔴/13.17 | 407a6aba（三态 union 出口修复，commit 已写根因）；矩阵恢复 103/17/0/0 |
| 5 | 术语表（含 R 系毕业表）→ §13.12 关账 | §13.6/13.12 | `docs/zpass-glossary.md`（c4014ce5） |
| 6 | 阶段标记铁律 | §13.7/13.8 | 注释残留 = **0**（grep 实测）；标识符级 1b1/is_5b 已清 |
| 7 | R 家族改名 | §13.17 | a9286b45（69 处）；残余仅局部缩写 `pre_rid/frid`（12 处级，见 P3-16） |
| 8 | 读侧 helper 落地 | §13.8 | tagOf/dataOf/dataPtrOf/setPayload（:70-96）＋ airViewOf/bodyOf/… |
| 9 | spliceAtMain 删除 | §13.8 🟡 | 0ba8c1da；死代码归零 |
| 10 | stale 注释（segs_1 等） | §13.13 ⚠️ | 已清 |
| 11 | 缩写实名（segs/erets/zres/tmp/ui/pi） | §13.7 ④ | 0（已核） |
| 12 | 隐喻/中文清零制度化 | §13.7/13.8 | AGENTS.md English-Only 门禁 |
| 13 | linker 瘦身（LLD+MachO 终态） | §12/13.8 | 对方侧 B/C 已落地验收（fc14b5ab），零文件删除 |
| 14 | **ReleaseFast 双绿轮**（合批门禁解锁） | §13.8 🔴→§13.17 | 2026-09-09 `ZIG_CO_ZFLAGS="-O ReleaseFast"` 全矩阵 = **103/17/0/0**（与 Debug 全同）；log `work/log/run-probe-0909-175050.log`；门禁规则：行为改动合批前 Debug+ReleaseFast 双跑 |

| 15 | 发射 helper 两波（14 方法／324 站／净 -357 行） | §13.3-1 P0-2 | 20da9cf6＋131c2e95；FieldPtr/Store/Bitcast/Load＋Ret/Br/BinOp×4/TyOp×4；103/17/0/0 双绿 |
| 16 | Y-split 全收官（lowerCompPlant 2099→71 行） | P0-3 | 57512aa9→c5fe33f3→0297a7d6→f3b04b7a；PlantCtx 40 字段＋5 函数；双绿 |
| 17 | emitSegFlow 收 ctx（11→4 参；resumeHead 17→16 顺带） | P1-7 | 32bcb7cb |
| 18 | 拒因政策表＋返回约定文档 | P1-6/P3-18 | docs/zpass-policy.md（五通道表＋决策梯＋六约定） |
| 19 | FieldId 裸索引清零（7 裸 0→z_frame_field_pc） | P2-11 | dd51231c，7+/7-，双绿 |
| 20 | 文件导航横幅＋TOC（17＋19 行，纯增） | P2-12 | 74c22c8b |
| 21 | log scrub（58→18，删 40＋级联 7） | P3-14 | 4b269cb0，2+/138-，双绿；保留清单见记档 |
| 22 | isomorphic 分诊（7 改 68 留）＋unreachable 补 why（16 点） | P3-15/P3-17 | 4391670c＋fc7757f2，纯注释 |
| 23 | R 缩写尾差＋识别词汇 station→site 对齐（9 处） | §13.17 | 6a7b2af0；7 改名＋9 注释；103/17/0/0 双绿 |
| 24 | survey 期 const（Walker 泛化＋签名翻转＋shadow） | §13.6 P2 | 61560bd9；170+/76-；103/17/0/0 双绿 |
| 25 | 坏味道普查关账（60 ptrCast＋35 else 全定级，零 A 级不改码） | 夜普查 | B1/B2 记局限（OOM 误诊／emit-drop 门链）；pin bb6d24eb；`docs/zpass-port-checklist.md` |
> 注：本文件为作者侧唯一事实源；其余 open 项见下。docs/conventions.md 与
> 2026-09-07-zlower-code-review.md 的工作树脏改动属另一侧在用，保持不动。

## 二、仍 open——P0（合批门禁级）

| # | 项 | 出处 | 实测现状 | 备注 |
|---|---|---|---|---|
| 1 | ~~ReleaseFast 双绿轮~~ | §13.8 🔴 → §13.16/13.17 | ✅ 已关闭（见已关闭表 #14） | |
| 2 | ✅ 发射 helper 两波已完 | §13.3-1 | 14 方法／324 站／净 -357（见已关闭 #15） | 残余 ~20 异形站（call/cond_br/block），ROI 低，随用随收 |
| 3 | 巨兽裂解后半（Y-split 已完，剩 front/flat 子裂） | §13.3-2/3、§13.14 | lowerCompPlant 71 行；plantSurveyShape 1707；front 520／flat 511；LoopBodyFast 426／Loop 408 已健康 | 下一步：front/flat 500+ 子裂（开工单 `2026-09-09-plant-split.md` 记有债务） |
| 4 | lowerLeaf 1258 行（设计已完，Step A 待开） | §13.10 双巨兽 | 设计 `2026-09-09-leaf-split.md`：32 var／37 const 全盘点，四段已定 | LeafCtx＋S1..S4 切分，照 Y-split 节奏（每步双绿） |

## 三、仍 open——P1

| # | 项 | 出处 | 实测现状 |
|---|---|---|---|
| 5 | Shape 决断 union（loop/switch/arm/erets 散 optional 互斥 → 类型不可表示，散判收敛为 switch） | §13.6 P1 | `Shape = union` 命中 0；Outcome 只是前奏 |
| 6 | ✅ 拒因政策表 | §13.6 P1 | docs/zpass-policy.md（见已关闭 #18） |
| 7 | plantEmitResumeHead 16 参 / emitSegFlow ✅4 参（验收 ≤5 未达） | §13.14 验收线 | resumeHead 17→16（helper 吸收 sema）；segFlow 11→4；BodyFast 7（resumeHead 进 ≤5 需 leaf 会话化顺带） |

## 四、仍 open——P2

| # | 项 | 出处 | 实测现状 |
|---|---|---|---|
| 8 | tagOf/dataOf 迁移不全 | §13.10（285 处→处方） | `air_instructions.items` 直碰 **72 处**（helper 波带走 2 处；残余为 OOB 风险点＋惯用法噪音） |
| 9 | ✅ marker 生命周期五阶段文档 | §13.6 P2 | docs/zpass-marker-lifecycle.md（挂载→识别→改写→装配→残留＋跃迁守卫） |
| 10 | ✅ survey 期 const 化（类型级强制纯读） | §13.6 P2 | 61560bd9：6 识别器签名 const＋3 大 root 内部 shadow（sema_mut 17 处点名：7 resolveValue＋3 兄弟调用＋1 相变分发）；Walker(SemaPtr) 单遍历零漂移＋8 find 迁 FindWalker；零 constCast；8 轮 triage 全良性；双绿 |
| 11 | ✅ FieldId（裸索引清零） | §13.6 P2 | 7 裸 0→z_frame_field_pc（见已关闭 #19） |
| 12 | ✅ 文件级导航横幅 | §13.11 | 17 横幅＋19 行 TOC，纯增（见已关闭 #20） |

## 五、仍 open——P3 及零散

| # | 项 | 出处 | 实测现状 |
|---|---|---|---|
| 13 | 识别器单测（zEarlyRetOf/zSwitchSiteOf/zLoopSiteOf 3-4 个） | §13.6 P3 | 无；Sema/Air 零 test 块（既有 harness 全管线 e2e）；单测需在进程内搭 Sema→AIR fixture（无先例，日级另立项） |
| 14 | ✅ log.debug scrub（58→18） | §13.5-5 | 删 40＋级联 7（见已关闭 #21；留 18，预算 ~10 超 8，理由记档） |
| 15 | ✅ isomorphic 分诊（7 改 68 留） | §13.11 | 真结构对应保留（见已关闭 #22） |
| 16 | ✅ R 系局部缩写残余 | §13.17 | pre_rid/frid→pre_resume_id/site_resume_id（7 处，6a7b2af0，双绿）＋识别词汇 9 处 station→site |
| 17 | ✅ unreachable 断言注释补全 | §13.16 ⚠️ | 16 裸点全配 why（见已关闭 #22）；合批门禁解除 |
| 18 | ✅ 返回约定文档 | §13.11 | docs/zpass-policy.md（见已关闭 #18） |
| 19 | 动词家法（lower/expand/recognize/emit 四动词，杂牌机会主义改名） | §13.11 | 未动（改名 pass 另立项：三姓收口需全文件 sweep，与行为改动解耦） |
| 20 | 拒因机制统一（zTodo 37 全 write-only → 统一软标 UX） | §13.5-3/§13.10 | 37 原样（诊断 UX 统一涉行为面，与坏味道 B1 同批暂不动） |
| 21 | 识别器轻量归一（10 个 z*Of 步树公共循环，−~100 行） | §13.5-4 | 未动（点到为止，防过度抽象） |
| 22 | Dispatch 一处建（emitEntryDispatch，leaf/comp 两处同构收口） | §13.5-2 | 未动（两处同构各带门上下文，硬收口省行不增安全） |
| 23 | var 帧化三合一（leaf/loop/comp 同构重复，−100~200 行） | §13.3-4 | 未动（三语境各异，硬合一增耦合） |
| 24 | 旧机/R-head 删除（phase-2 既定，−~1000 行） | §13.3-5 | 未启动（**计划内，勿提前**——5b 删除与其同批） |
| 25 | 编译期性能测量（survey 多遍步树，先量再定） | §13.5-6 | 未做（功能关账优先；关账后先量再定） |
| 26 | debugger caveat 两项（合成指令 src 归属；frame 字段匿名传 names） | §13.15 | 未动（future 小项，均有缓解） |

## 六、勿动清单（已驳回/非债，防后人重提）

- **门 154 道 return false 禁以行数为由删**（§13.3-6）——每道门是 spec 条款＋探针覆盖。
- **`if (!x) return false;` guard 惯用法不改**（§13.11 明示“考虑过，驳回”）。
- **fast-path 与通用路不合并**（§13.10）——刻意 tradeoff，共享 helper＋双路探针缓解。
- **行数收口目标 7000~7500**（英文基线，§13.9 重算；旧 5000~5500 是中文基线价作废）。
- **splice×2 存活使用中**，随阶段拆分自然归位（§13.11）。
- **物化/materialize 词合法**（标准术语），只须 `mat` 缩写进术语表（已进，§13.7 附）。
- **release 轮以外的双绿轮**：合批门禁 = Debug 矩阵＋ReleaseFast 矩阵，缺一不合批。

## 七、建议下一步（按合批收益排序，09-09 夜刷新）

1. ✅ ReleaseFast 双绿轮（已关闭 #14）。
2. ✅ Y-split＋emitSegFlow 收 ctx（#P0-3 主体／#P1-7 部分）——剩 front/flat 500+ 子裂。
3. ✅ 发射 helper 两波（#P0-2 主体，14 方法／324 站）——剩 ~20 异形站随用随收。
4. lowerLeaf 会话化（#P0-4，设计已完，Step A 待开）。
5. ✅ P2/P3 文档机械项（#6/#11/#12/#14/#15/#17/#18 全关）。
6. 下一硬仗候选：#8 直碰收敛（72 处）或 P4-3 值流；#5 Shape union 放 P4 关账后。
