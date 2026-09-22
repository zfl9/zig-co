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
| 3 | `zpass-roadmap.md` | **路线图**：功能完整度现状与剩余工作；**只追加 dated 更新行** ✓，不重写历史结论 ✓ |
| 4 | `conventions.md` | **工作规范（强制）**：文件收纳、脚本纪律、测试与报数口径、提交纪律；§9 编译器源码不变式 |
| 5 | `agent-discipline.md` | **Agent 纪律（强制）**：违反即返工 |

## 活文档（`docs/` 根）

| 文档 | 内容 |
|---|---|
| `zpass-final.md` ★ | **spec**：z 语言定义（`z_fn`/`@yield`/`z_call`/`@spawn`/`@resume`/`@cancel`/`@Task`/`@task`）、`ztask_traits` 声明钩子、帧与 ABI、错误面、验收口径 |
| `zpass-open-issues.md` ★ | **活台账**：水位、待办排期、item 条目史、G/D 系列分拣、复现命令 |
| `zpass-roadmap.md` ★ | **路线图**：A/B/C 剩余清单、成本账与 ROI、dated 更新（§17 = 离出厂对账 ✓） |
| `conventions.md` ★ | 工作规范：一次 bash 只做一种任务、kw-filter 口径、模式频率（日常 Debug / 里程碑 ReleaseFast）、合成 AIR 硬规则、ZIR 锁步 |
| `agent-discipline.md` ★ | Agent 纪律：禁 `/tmp`、不手造 `zig` 命令、测试即规约、借用铁律 R1–R5 等 |
| `zpass-policy.md` | 拒因政策（`false`/`.rejected`/`todo`/`assert*`/`gateFail` 何时用）＋ fail-fast 原语＋构建模式＋**诊断行保留政策** |
| `zpass-glossary.md` | 术语表（域/结构/帧值流/R 系词汇）；锚点由 `work/tools/check-glossary-anchors.py` 守护 ✓（挂在 `run-reject.sh` ✓） |
| `zpass-marker-lifecycle.md` | marker 五态状态机＋排障速查＋加新形状检查单（§4 装配已标**已退役** ✓ —— 现行只有 flat CFG 一条路 ✓） |
| `z-guide.md` ★ | **用户向指南**：怎么用、什么会被拒（全部有钉子 ✓）、运行期行为、不承诺项 |
| `zpass-perf-baseline.md` | **性能基线**（帧字节 / 分配对齐 / 发射指令数）：两个仪器的口径与复现命令、当前数字、历史、诚实边界；**凡动帧版式/投递必追一行** ✓ |
| `zpass-port-checklist.md` | **上游拉取/rebase 必走**：`z_lower` 的隐式假设清单（顶层布局 pin + 人肉项） |
| `build-guide.md` | 构建与环境：`./work/build.sh` 单入口（全量/增量自动判定） |
| `review-report.md` | 唯一可**自动追加**的 review 落档（防止对话中遗忘的问题/建议） |
| `unified-frame-and-lowering.md` ★ | **架构指令（长期）**：comp/leaf 的帧与 lowering 强制统一；`z_call` 结果＝普通 local ⇒ 交付机制整套删除；S0′/S1′ 阶段顺序；§200 的“省略层”判据 |
| `uniform-lowering-study.md` ★ | **研究（长期）**：降层错误的形状组合爆炸（D9 根因），LLVM/GCC/Rust/zig-0.10.1 四实现对照 |
| `zlower-architecture-review.md` ★ | **审查（长期）**：`z_lower.zig` 结构实测与优化选项（D1–D6；D6“无质量度量”已由矩阵 `metrics` 解药 ✓） |

> ★ = 长期档（跨会话引用）；其余为工具性/流程性档 ✓。

## 历史（按需检索，**不作判据** ✗）

| 目录 | 规模 | 内容 |
|---|---|---|
| `sessions/` | 122 篇（= `ls docs/sessions/*.md \| wc -l` ✓） | 会话交接与当轮记录 ✓。阶段分组：08-23～08-31（原语与前端）→ 09-04～09-10（z-pass 各阶段、phase-1 关账）→ 09-11～09-14（port 审计、G 系列、D1 迁移、矩阵与 spike）→ 09-15～09-17（S0/统一发射器、decline 归零、清池、cancel-drain、ZIR 锁步）→ 09-18～09-20（帧成本账与 ROI、帧最小化结项、文档收口、**`Result` 改名、旧痕清理、投递三档阶梯落地、std↔pass 契约面、加固轮（tripwire 门 / IR 实测 / 值容器槽阶梯）、`spawning` 改名 + yield direct 档、派发改稠密 switch ✓ + `z_labeladdr`/`z_indirectbr` 退役 ✓、pc 位宽自适应 ✓、tuple 声明对齐（帧槽对齐闭环 ✓）+ 对齐钉子 ×2 ✓、活账本刷新 ✓、**环回携带判据（方案 B：线性段 ∨ 环回携带 ✓）+ raw-word 兜底退役 ✗（净 −38 行 ✓、帧字节反降 ✓）+ 三处同类盲区收口 ✓ + 判据火线常驻 ✓ + 四形状钉子与**正向见证**  ✓（同形双任务交替 ✓）+ 屏障不变量入代码 ✓ + 溢出/环携带判据「已达但无见证」✗（三注入全绿 ✓）+ 深夜交接档 ✓**）→ 09-21～09-22（**走查覆盖弧线** ✓：前置位图 ✓（`62c2d6d7` ✓）+ 差分 oracle：对上游打印器比对操作数 ✓（`dacd719b` ✓）+ **接线成门** ✓（`b91ad20c` ✓）+ 帧分组边界审计 ✓（`8e512fb9` ✓）+ 越界渲染记账 ✓（`6e304419` ✓）+ 帧 `padding` 归属测量 ✓（`8770813a` ✓）+ **交接档** ✓） |
| `discussions/` | 31 篇 | 讨论/设计/实施记录（现行参考但非判据 ✓），如 `2026-09-13-container-admission-frontier`（D 家族施工图）、`2026-09-14-flat-cfg-spike`、`2026-09-14-shape-matrix-baseline`、`2026-09-19-indirectbr-vs-switch-dispatch`（派发机制调研：定案 = **改稠密 switch** ✓，已落地 ✓） |
| `archive/` | 7 篇 | 已被推翻或一次性完成 ✓：早期 design/execution-model（被语法重构与计算 goto 推翻）、环境与工作流备忘、compiler-perf 实验、`progress.md`（阶段史）、`zpass-test-migration.md` |
| `patches/` | 2 个 | 补丁备份（E4/E5 自研后端根治、快照守卫 WIP） |

## 参考材料（`ref/`，非文档）

* `ref/llvm/`：LLVM 协程文档 + 01–06 号 IR 原型（备选路线验证记录）
* `ref/rust/`：Rust 协程布局参考（coroutine_drop/layout）
* `ref/zig-0.10.1/`、`ref/zig-history/`、`ref/gcc/`：历史源码考古材料

## 维护约定

1. **新档落位** ✓：会话交接 → `sessions/YYYY-MM-DD-时段-主题.md` ✓；讨论/设计 → `discussions/` ✓；
   被推翻或完成的 → `archive/` ✓（用 `git mv` ✓）；只有**当前活跃**的主线档才进 `docs/` 根 ✓。
2. **状态以台账为准** ✓：改条目状态只改 `zpass-open-issues.md` ✓，其余档只做索引与结论 ✓。
3. **历史档不改写** ✗：用词、路径、结论如实保留当时状态 ✓；需要澄清时**加注** ✓（例：`zpass-marker-lifecycle.md` §4 的退役标注 ✓）。
4. **退役要标** ✓：某机制/路径被删后，在描述它的**现行档**里加“已退役 ⇒ 现行是 X” ✓，避免读者按旧路找代码 ✗。
