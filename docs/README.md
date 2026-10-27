# docs 文档索引

> **收纳规则**：**当前活跃**的主线档放 `docs/` 根；**历史**记录按类型归档 —— `sessions/`（会话交接与当轮记录）、
> `discussions/`（讨论、设计与实施记录，只作参考、**不作判据**）、`archive/`（已被推翻或一次性完成）。
> 文档一律 `YYYY-MM-DD-主题.md` 命名。历史档只作记录、不作判据；检索用 `ls` / `grep` / `git log`，
> 本文不维护子目录清单与计数。
> 历史档里的旧路径不回改；**活文档里的指针必须可达**。

## 权威层级（判据有冲突时，以序号小者为谁）

| # | 档 | 地位 |
|---|---|---|
| 1 | `zpass-final.md` | **spec（最高）**：语言语义、ABI、帧版式、窄拒绝清单、出厂判据（“收尾施工单”的验收条 = 零拒绝（窄清单除外）＋ 三档行为一致） |
| 2 | `zpass-open-issues.md` | **活台账**：任何条目的状态**以它为准**（其余档只是索引与结论） |
| 3 | `conventions.md` | **工作规范（强制）**：文件收纳、脚本纪律、测试与报数口径、提交纪律、Agent 执行纪律；编译器源码不变式（ZIR 锁步） |

## 活文档（`docs/` 根）

| 文档 | 内容 |
|---|---|
| `zpass-final.md` ★ | **spec**：z 语言定义（`z_fn`/`@yield`/`z_call`/`@spawn`/`@resume`/`@cancel`/`@Task`/`@task`）、`ZTaskContext` 声明钩子、帧与 ABI、错误面、验收口径 |
| `zpass-open-issues.md` ★ | **活台账**：待办事项、现行契约、复现命令、当前水线（历史过程不进本文） |
| `conventions.md` ★ | 工作规范：一次 bash 只做一种任务、kw-filter 口径、模式频率（日常 Debug / 里程碑 Release*）、合成 AIR 硬规则、ZIR 锁步、Agent 执行纪律 |
| `zpass-policy.md` | 拒因政策（`false`/`.rejected`/`todo`/`assert*`/`gateFail` 何时用）＋ fail-fast 原语＋构建模式＋**诊断行保留政策** |
| `zpass-glossary.md` | 术语表（域/结构/帧值流/R 系词汇）；锚点由 `work/tools/check-glossary-anchors.py` 守护（挂在 `run-reject.sh`） |
| `z-guide.md` ★ | **用户向指南**：怎么用、什么会被拒（全部有钉子）、运行期行为、不承诺项 |
| `zpass-perf-baseline.md` | **性能基线**（帧字节 / 分配对齐 / 发射指令数）：两个仪器的口径与复现命令、当前读数索引、历史快照、诚实边界；**凡动帧版式/投递必追一行** |
| `zpass-port-checklist.md` | **上游拉取/rebase 必走**：本仓触碰的上游文件与每处钉子（顶层布局 pin + 人肉项） |
| `build-guide.md` | 构建与环境：`./work/build.sh` 单入口（全量/增量自动判定） |
| `review-zlower.md` | **现行 review 台账**（`z_lower.zig` 逐行精读）：覆盖表 62/62（U1–U61）、发现索引（D 编号只作稳定锚点，正文以症状命名）、疑点 Q1/Q2 已关闭；新发现只进这里（裁定后另开修法提交） |
| `zlower-alloc-promotion.md` | **按需提升机制**：段的定义、`AllocDemote` 七条规则（判据/理由/伪代码例子）、判定顺序、实测分布与复现命令；回答“locals/spills 是不是无脑全量提到 frame” |
| `upstream-diff-review.md` ★ | **fork 差异账本**：相对上游 0.15.2 的逐文件 diff、六轮 review 结论、新增差异的处置；基线 recipe 与 pin |

> ★ = 长期档（跨会话引用）；其余为工具性/流程性档。
>
> **冻结/重定向**：`review-report.md` 已移入 `docs/archive/2026-10-18-review-report.md`；根目录同名文件只保留重定向说明。
> 历史 `sessions/`、`discussions/`、`archive/` 不在此表；需要时用 `ls` / `grep` / `git log` 检索。

## 参考材料（`ref/`，非文档）

* `ref/llvm/`：LLVM 协程文档 + 01–06 号 IR 原型（备选路线验证记录）
* `ref/rust/`：Rust 协程布局参考（coroutine_drop/layout）
* `ref/zig-0.10.1/`、`ref/zig-history/`、`ref/gcc/`：历史源码考古材料

## 维护约定

1. **新档落位**：会话交接 → `sessions/YYYY-MM-DD-时段-主题.md`；讨论/设计 → `discussions/`；
   被推翻或完成的 → `archive/`（用 `git mv`）；只有**当前活跃**的主线档才进 `docs/` 根。
2. **状态以台账为准**：改条目状态只改 `zpass-open-issues.md`，其余档只做索引与结论。
3. **历史档不回改**：用词、路径、结论如实保留当时状态；需要澄清时在历史档加 dated 注记。
   **活文档**里的路径与计数必须跟着当前树走。
4. **退役要标**：某机制/路径被删后，在描述它的**现行档**里加“已退役 ⇒ 现行是 X”，避免读者按旧路找代码。
