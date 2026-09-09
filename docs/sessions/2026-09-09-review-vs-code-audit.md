# Review ↔ 代码现状核对清单（2026-09-09，HEAD=`efc1cb91`，103/17/0/0）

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

> 注：本文件为作者侧唯一事实源；其余 open 项见下。docs/conventions.md 与
> 2026-09-07-zlower-code-review.md 的工作树脏改动属另一侧在用，保持不动。

## 二、仍 open——P0（合批门禁级）

| # | 项 | 出处 | 实测现状 | 备注 |
|---|---|---|---|---|
| 1 | ~~ReleaseFast 双绿轮~~ | §13.8 🔴 → §13.16/13.17 | ✅ 已关闭（见已关闭表 #14） | |
| 2 | **发射侧 helper 全量**（emitStore/Load/BinOp/FieldPtr/Const…~15 个，−600~800 行） | §13.3-1（ROI 最高） | `^fn emit*` 命中 = 0 | 每处发射＝addExtra 手工装载荷＋append 手工线程索引两步手工活；helper 把字段错位/孤儿引用推进构造期（P4-1/P4-2 crash 主因同类） |
| 3 | 巨兽裂解后半（6-8 个 200-500 行函数验收） | §13.3-2/3、§13.14 | plant 合成 3823 = plantSurveyShape 1724 + lowerCompPlant 2099（Step 1+2 已完，开工单在 `2026-09-09-plant-split.md`）；lowerCompLoopBodyFast 586/Loop 446 已健康 | 下一步：Y 装配区再裂（flat/arm/join/sink→S/R 段展开→else_k+双尾） |
| 4 | lowerLeaf 1329 行 | §13.10 双巨兽 | 未动 | 需 leaf 侧会话对象（PlantSurvey 同款模式） |

## 三、仍 open——P1

| # | 项 | 出处 | 实测现状 |
|---|---|---|---|
| 5 | Shape 决断 union（loop/switch/arm/erets 散 optional 互斥 → 类型不可表示，散判收敛为 switch） | §13.6 P1 | `Shape = union` 命中 0；Outcome 只是前奏 |
| 6 | 拒因政策表（return false×~333／zTodo×37／zAssert×16／unreachable×49 何时用哪个，纯文档） | §13.6 P1 | docs/ 无此文档 |
| 7 | plantEmitResumeHead 17 参 / emitSegFlow 12 参（验收 ≤5 未达） | §13.14 验收线 | 实测 17/12（3 调用点）；BodyFast 7 已达中间态——收 ctx 或并入装配拆分轮 |

## 四、仍 open——P2

| # | 项 | 出处 | 实测现状 |
|---|---|---|---|
| 8 | tagOf/dataOf 迁移不全 | §13.10（285 处→处方） | `air_instructions.items` 直碰仍 **74 处**（helper 内仅 3 处，残余 ~70 为 OOB 风险点＋惯用法噪音） |
| 9 | marker 生命周期图（挂载→识别→改写→装配→残留五阶段状态机，纯文档） | §13.6 P2 | 无 |
| 10 | survey 期 const 化（类型级强制纯读） | §13.6 P2 | zLoopSiteOf/zSwitchSiteOf/zEarlyRetOf/plantSurveyShape 全 `sema: *Sema`（可变） |
| 11 | FieldId（field_index 裸 0/2 → 命名常量，随发射 helper 收） | §13.6 P2 | 未动（101 处 field_ptr 中部分仍裸值） |
| 12 | 文件级导航横幅（只加注释不挪码，保 blame） | §13.11 | `// ={3,}` = 0 |

## 五、仍 open——P3 及零散

| # | 项 | 出处 | 实测现状 |
|---|---|---|---|
| 13 | 识别器单测（zEarlyRetOf/zSwitchSiteOf/zLoopSiteOf 3-4 个） | §13.6 P3 | 无；120 探针全 e2e，崩需二分 |
| 14 | log.debug×58 scrub（留 ~10 关键 trace） | §13.5-5 | 58 原样 |
| 15 | isomorphic 收敛（“同样地”→likewise/same as） | §13.11 | 75 处（grep -ci） |
| 16 | R 系局部缩写残余 | §13.17 | `pre_rid/frid` 局部名＋注释 spec 引用 `R2`（12 处级；术语表已毕业，此为尾差，顺手级） |
| 17 | unreachable 断言注释补全 | §13.16 ⚠️（新增 12 处须配“为何不可能”） | 代码级 24 处中 ~11 处无行内注释（:6246/:7083/:7533/:7552/:7568/:7723/:7776/:7852/:7874/:7890 等）——裸奔断言，不许合批 |
| 18 | 返回约定四制文档（?T / !?T / !bool / 谓词，10 行） | §13.11 | 无 |
| 19 | 动词家法（lower/expand/recognize/emit 四动词，杂牌机会主义改名） | §13.11 | 未动（plantEmitResumeHead 集三姓仍在） |
| 20 | 拒因机制统一（zTodo 37 全 write-only → 统一软标 UX） | §13.5-3/§13.10 | 37 原样 |
| 21 | 识别器轻量归一（10 个 z*Of 步树公共循环，−~100 行） | §13.5-4 | 未动（点到为止，防过度抽象） |
| 22 | Dispatch 一处建（emitEntryDispatch，leaf/comp 两处同构收口） | §13.5-2 | 未动 |
| 23 | var 帧化三合一（leaf/loop/comp 同构重复，−100~200 行） | §13.3-4 | 未动 |
| 24 | 旧机/R-head 删除（phase-2 既定，−~1000 行） | §13.3-5 | 未启动（**计划内，勿提前**——5b 删除与其同批） |
| 25 | 编译期性能测量（survey 多遍步树，先量再定） | §13.5-6 | 未做 |
| 26 | debugger caveat 两项（合成指令 src 归属；frame 字段匿名传 names） | §13.15 | 未动（future 小项，均有缓解） |

## 六、勿动清单（已驳回/非债，防后人重提）

- **门 154 道 return false 禁以行数为由删**（§13.3-6）——每道门是 spec 条款＋探针覆盖。
- **`if (!x) return false;` guard 惯用法不改**（§13.11 明示“考虑过，驳回”）。
- **fast-path 与通用路不合并**（§13.10）——刻意 tradeoff，共享 helper＋双路探针缓解。
- **行数收口目标 7000~7500**（英文基线，§13.9 重算；旧 5000~5500 是中文基线价作废）。
- **splice×2 存活使用中**，随阶段拆分自然归位（§13.11）。
- **物化/materialize 词合法**（标准术语），只须 `mat` 缩写进术语表（已进，§13.7 附）。
- **release 轮以外的双绿轮**：合批门禁 = Debug 矩阵＋ReleaseFast 矩阵，缺一不合批。

## 七、建议下一步（按合批收益排序）

1. ✅ ReleaseFast 双绿轮（2026-09-09，已关闭 #14）。
2. Y 装配区再裂（#P0-3 开工单已就绪）＋顺带 emitSegFlow/plantEmitResumeHead 收 ctx（#P1-7）——进行中。
3. 发射侧 helper 第一波（#P0-2：最高 ROI，zero-behavior，矩阵即证）。
4. lowerLeaf 会话化（#P0-4）。
5. P2/P3 零散项多为纯文档/纯机械，可插空；unreachable 注释补全（#17）随手做。
