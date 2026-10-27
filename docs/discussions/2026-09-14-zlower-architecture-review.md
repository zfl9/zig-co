# `z_lower.zig` 架构审查与优化方案

> **落档注（2026-09-22）**：本审查的使命已结束，归档于此。正文是 2026-09-14 的时点记录，除本注与链路修正外不改写。
> - D1–D6 诊断全部兑现：降层错误由单 flat 发射器消解；三套发射器与判定改写同体随旧代码删除
>  （`plantSurveyShape`/`PlantSurvey`/旧发射器零命中）；`FlatPlan`/`CfgSurvey` 补上中间表示；
>   自验证族 + 差分审计 + 十道拒检门补上 verifier；矩阵 `metrics` + 性能基线补上度量。
> - §1 实测数字与 §7 锚点索引指向已删除的旧代码（13288 行时代），仅作时点证据。
> - §4 四选项全部收口：spike 与生成器落地并走通 flat 路；选项 2/3 随旧路径删除而无需再议。
> - §6 五项待拍板当时已有结论（选项 4 先行 + spike 开工），后续沿该路线落地，本注不再复述。

日期：2026-09-14（夜）。状态：**审查完成，路线兑现，归档（2026-09-22）**（本文不含任何施工）。
定位：`2026-09-14-uniform-lowering-study.md` 论证的是**根因与四实现对照**（D9）；本文是它的**代码结构实测 + 优化路线取舍**。
所有数字均为本次在 `bdcdb0ab` 上重新核对（非转抄）。

---

## 1. 实测事实（本次核对）

| 指标 | 实测 | 备注 |
|---|---|---|
| 文件规模 | **13288 行**，18 个 Part 分区 | 头部有导航图（Part 1 就是它） |
| 最大函数 | **`plantSurveyShape` 2080 行（15.7%）** | 从 7002 到 9075 |
| 次大函数 | `lowerLeaf` 1359、`lowerCompLoopBodyFast` **611**、`plantFrontAssemble` **592**、`lowerCompLoop` **549**、`expandSpawnOne` 546、`plantPrepare` 488、`plantFlatSegments` **483**、`plantElseTail` **396**、`lowerCompSwitch` **183** | 加粗 = comp 发射/组装侧 |
| 组装/发射侧合计 | **≈2631 行**（front 592 + flat 483 + else-tail 396 + loop 549 + loop-body-fast 611 + switch 183） | 与 survey 2080 行同量级 ⇒ "判定"与"发射"各占半壁 |
| `PlantSurvey` | **33 字段**（含 10 个形状族：`sites/segments/pre_code`、`arm_sites`、`loop_site`、`switch_site`、`catch_joins`、`nested_exits`、`ret_dispatch`、`early_rets`、`pure_containers`、`straight_allocs`） | 形状字段袋，不是 IR |
| 形状知识泄漏进发射器 | `survey.<shape>` 查询 **268 处**（`sites` 73、`segments` 50、`arm_sites` 44、`pre_code` 32、`loop_site` 27、`z_ret` 26、`spill_values` 24…） | 散布在 9075–11250（Part 14）与 5248–6408（Part 12） |
| 谓词 | **42 个 `*Ok/*Holds/*Of`**，其中 **≈28 个是形状族专用**（`compRematOk`/`pureFlowBodyOk`/`segFlowHolds`/`traceRestoreHolds`/`loopArm*Ok`/`nestedExit*Ok`/`loadTailRefOk`…） | 另 14 个是 AIR 读取器（`tagOf`/`dataOf`…） |
| `plantSurveyShape` 内部混杂度 | **153 行判定（verdict）** + **70 行发射味** + **49 处直接改 AIR**（`append*`/`addExtra`/`setTagOf`/`setPayload`） | ⇒ **识别、判定、改写同体** |
| 帧布局位置算术 | **至少 3 处 open-code**：`PlantCtx.child_slot/spill_base`（4938/4940，由 `plantFrontAssemble` 算）、loop 发射器（5299–5648）、Part 14 | 约定式：`var_base = 1 + user_count`、`field_base = 1 + user_count`、`spill_base = carrier_result + 1` |
| `CfgSurvey`（11882） | **body 树遍历器**：9 种 slot（`main/block_body/loop_body/then_body/else_body/try_body/case_body/switch_else/inline_body`）+ `body_of` + `yields` + `orig_inst_count` + `isLive` + 降级 `reason` | **不是 CFG**：无块/标签/边/前驱后继/续接点 |
| 动态派发面 | **仅入口一处**：`z_labeladdr` 取址 + 相对偏移 pc → entry `z_indirectbr`；其余全静态 `z_br`/`z_condbr` | ⇒ 轴 B（调度）**无需改造** |

---

## 2. 结构诊断（按"改动成本"排序，不按行数）

| # | 诊断 | 证据 | 后果 |
|---|---|---|---|
| **D1** | **降层错误**：在结构化 AIR 层做 CFG 层的协程劈分，只能靠"反推容器形状"决定值如何跨站交付 | D9 全文；同源码形式 `z_call f() catch X` 产出 3 种容器布局 | 形状动物园；组合增长的补丁成本（150–340 行/例） |
| **D2** | **三套发射器并行**：臂模型（`plantFrontAssemble`）、线性段流（`plantFlatSegments`/`plantElseTail`）、loop+switch（`lowerCompLoop*`/`lowerCompSwitch`）；共享的只有 `emitSegFlow` | 组装侧 2631 行；`has_join_station`/`has_sink_station` 把"二臂 + 站数 + 站位置"硬编码进形状判定 | 每个新形状要在 2–3 套里各加一条路 |
| **D3** | **判定与改写同体**：`plantSurveyShape` 一次调用里既出 verdict 又直接改 AIR（49 处） | §1 表 | 无法"先验证发射形状再写准入"（两次返工的机制原因）；无法单测 |
| **D4** | **无中间表示**：`PlantSurvey` 是字段袋；发射器直接查 268 处字段 | §1 表 | 加一个形状 = 去 N 处发射器加例外 |
| **D5** | **无 verifier**：发射端结构不变量只写在注释里（`appendCondBr` 的"re-entry arms always end with br to converge"） | `codegen/llvm.zig`；上轮 `Invalid instruction with no BB` 返工 | 错误延迟到 LLVM 才炸，且报错难定位 |
| **D6** | **无质量度量**：没有帧大小/指令数基线 | 全仓无基准 | "为代码质量付复杂度"的收益从未被验证；阶段 2 省略层无法判优劣 |

**一句话**：D1 是根因，D2–D4 是 D1 在代码结构上的**放大机制**，D5/D6 是我们**无法廉价验证**的原因。

---

## 3. 对 D9 研究的一处修正（其余核对一致）

D9 §4 写"**stage 0 spike：`CfgSurvey` 已具备一半**"——**这句要打折**：

- `CfgSurvey` 提供的是 **body 树 + yield 位置 + 段号 + live 判定 + 降级机制** ✓（这些确实能复用）；
- 但 spike 真正需要的 **块 / 续接标签 / 边（前驱后继）/ 站→续接点映射** **全部是新写的** ✗（估 +200–400 行）；
- 仍推荐以它作起点 ✓：它是唯一已有"体级枚举 + slot 分类 + 自审计降级"的设施，且 `isLive`（`orig_inst_count` 分界）正好解决"降层自产指令 vs Sema 遗留槽"这个坑。

其余结论我逐条核对后**一致** ✓：四实现对照（LLVM `CoroSplit` / GCC actor / rustc `StateTransform` / zig 0.10.1 `gen_suspend_begin` 都在**已展开的 CFG** 上变换）；"有界索引 + switch vs 相对偏移 + 无表 indirectbr"的轴 B 澄清；发射端 join 块不变量；量化（13288 行 / 2070 行函数 / 33 字段 / 268 查询 / 41 decline 点 / 42 谓词 / 150–340 行每例）。

---

## 4. 优化选项（代价 / 风险 / 验收）

### 选项 1 —— D9 阶段 0 **spike**（throwaway）
- **内容**：AIR→CFG flatten（扩展 `CfgSurvey`：每个 body 一个块、`cond_br`/`switch_br` 记后继、`loop` 记 repeat 边）+ **站局部续接标签**（每站一个 continuation label ⇒ "站落在哪个臂"不再是类别）+ 最小统一发射器（S 段 setup+call / R 段恢复 / 续接回臂内标签；跨站值**一律**走帧槽）。**只覆盖 if 族 4 例**，其余仍走旧路径。
- **新增**：≈400–700 行（独立文件/分支，**不走产品路径**）；**删除**：0（但产出"旧形状代码可删多少行"的实测数）
- **风险**：低 ✓（不动绿路径）；**代价**：M
- **验收（决定性数据）**：① 4 例是否**天然通过**（若仍需形状判断 ⇒ "层错误"不是唯一根因，须重估）✗判据；② 新增行数 vs 可删旧形状行数；③ 帧大小/指令数对比（`-O2`）；④ 展开机械若需重写 > ~500 行共享代码 ⇒ 停下重估
- **必须遵守**：发射端结构不变量（臂尾 `store + z_br` 必须先汇入 join 块 ✗ 否则 LLVM 报 `Invalid instruction with no BB`）；`z_indirectbr` 目标集合必须静态穷举（垃圾 pc 是 UB —— ✗ **2026-09-19 实测更正** ✓：这**不是**“正交小改进”而是**必要修复** ✓ —— LLVM 对含 `indirectbr` 或 `blockaddress` 的**被调方**一律 never-inline（remark 原话：`uninlinable pattern (indirect branch)` / `blockaddress used outside of callbr` ✓，见 `2026-09-19-indirectbr-vs-switch-dispatch.md` §3.1 ✓），而旧的 pc 写点**每处**都取 `blockaddress` ⇒ z_call 链永不可内联 ✗。已按“稠密序号 + `switch`”落地 ✓：同模块 4 actor 链折叠为 **1** ✓、模块 `indirectbr` 8 → **4** ✓）

### 选项 2 —— 直接做 C1（if 族 4 例扩臂模型）
- 单独做 = **往动物园再加一族**（D9 已论证耦合）✗；若不打算重构则可做，但成本照旧（M）且收益不解决 D1
- **仅在与选项 1 并行**（spike 结论为"继续堆"）时才有意义

### 选项 3 —— "小步结构改造"（不 throwaway 的路线）
- **内容**：先只引入**续接点抽象**（`station → cont_label`）到现有发射器，形状识别不动；然后逐族把识别器**降级为标注**
- **风险**：中高 ✗ —— 直接触及绿路径（421 例全量 + 双模式）；好处是不产生废弃代码
- **适用**：若 spike 判"CFG 展开的机械量过大"而"续接点抽象"本身仍可行 ⇒ 这是退路

### 选项 4 —— **组合式测试生成器**（D9 问题 #6/#7，性价比最高）
- **内容**：按源码形状空间（站位置 × 臂数 × 子值形状 × 臂尾码 × 嵌套深度）**生成**用例矩阵，跑正/负例
- **价值**：① 让形状组合**被覆盖**（当前 bug 以族出现 = 组合空间未覆盖）；② 成为重构的**安全网**（D9 问题 #4）；③ 顺带产出基线数据（D6）
- **代价**：S–M；**风险**：低 ✓
- **建议**：**先于 spike 做**（spike 的 4 例正好是它的第一批产出）

---

## 5. 建议路线（供拍板）

```
选项 4（组合测试生成器 + 基线度量，S–M）
   └─→ 选项 1（spike，M，throwaway，带度量）
          ├─ 结论"可重构" ⇒ D9 阶段 1：按族接管 + 每族删除旧形状代码（数日，XL）
          │                    └─→ D9 阶段 2 省略层（数据流驱动，需 D6 基线判优劣）
          └─ 结论"机械量过大/仍需形状判断" ⇒ 选项 3（续接点抽象小步走）或维持现状 + 补 D5 verifier
```

**理由**：D1 是真根因但不该盲动 —— 先花**小钱**拿到"重构可行性与收益"的数据（选项 4 + 1），再决定是否付**大钱**（阶段 1）。
这条路线与 D9 的"用数据决定重构 or 继续堆"一致，且把它拆成了两步可止损的动作。

---

## 6. 待拍板（Y/N）

1. **选项 4 先行**（组合测试生成器 + 基线度量）——建议 **Y**
2. **选项 1 spike 开工**（独立分支 `wip-flat-cfg-spike`，throwaway，不动绿路径）——建议 **Y**
3. spike 的**放弃判据**是否采用 D9 §5 的口径（展开机械 > ~500 行共享代码 / 4 例仍需专门判断 ⇒ 停）
4. D9 阶段 2 的"省略层"是否作为**验收硬门**（不允许新路径劣于旧路径）——建议**先不设为硬门**，先量化再谈
5. 旧形状代码的删除策略：**按族接管 + 每族删除**（推荐 ✓）还是**双路并行 + 开关**

---

## 7. 锚点索引

| 主题 | 位置 |
|---|---|
| 入口与阶段分发 | `z_lower.zig:543`（`zLowerFnBody`：leaf / comp / drive 三条路，各自 snapshot + `assertLowered` + 回滚） |
| comp 流水线 | `z_lower.zig:11236`（`lowerCompositor`）→ `:11141`（`plantSurveyShape`）→ `:11185`（`plantPrepare`）→ `:11196`（`plantFrontAssemble`）→ `:11201`（`lowerCompSwitch`）/`:11222`（`lowerCompLoop`）/`:11227`（`plantFlatSegments`）→ `:11231`（`plantElseTail`） |
| 形状识别+判定+改写同体 | `z_lower.zig:7002-9075`（含 49 处 AIR 改写） |
| 形状字段袋 | `z_lower.zig:6482`（`PlantSurvey`，33 字段） |
| 段流发射 | `z_lower.zig:9604`/`10439`/`10688`（`emitSegFlow` 调用点）、`:10305`/`10608`（`plantDoneSegmentGuard`）、`:11091`（`plantCancelGuard`） |
| 帧算术 open-code | `z_lower.zig:4938-4940`（`PlantCtx.child_slot/spill_base`）、`:5299-5648`（loop 发射器）、`:9113` 附近（Part 14） |
| body 树 / 段号 / live 判定 | `z_lower.zig:11882`（`CfgSurvey`）、`:737`（`surveyBodyMembers`）、`:806`（`resumePos`） |
| 发射端不变量 | `work/zig-src/src/codegen/llvm.zig`（`airCondBr` "No need to reset the insert cursor…" + `appendCondBr` 的 join 契约） |
| D9 根因与四实现对照 | `2026-09-14-uniform-lowering-study.md` |
| C 本体设计（A/B/C 与 C1–C5） | `2026-09-14-container-interior-station.md` |
| 决策台账（D1–D9） | `../open-issues.md`（旧节号已随台账重组消失） |
