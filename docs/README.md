# docs 文档索引

> **收纳规则**：**当前活跃**的主线档放 `docs/` 根；跨轮仍要引用的技术结论（取证、设计、测量）写进拥有它的活文档
> （spec／台账／源码注释）；过程与一次性读数归 git，只有讨论、设计与实施记录另存 `discussions/`（只作参考、**不作判据**）。
> **被推翻或一次性完成的记录直接删除，不设归档层。**
> `discussions/` 一律 `YYYY-MM-DD-主题.md` 命名。**它不是冻结快照**：源码/机制/术语/路径变更时，
> 讨论档的机制描述、旧名与指针在同一批改动里同步更新；测量读数保留各自的水线，不把旧读数改写成
> 今天的数字。检索用 `ls` / `grep` / `git log`，本文不维护子目录清单与计数。
> **讨论档里的指针同样必须可达**；旧路径按下文换算表改成现行路径。
>
> **已退役**：`sessions/` 目录不存在；讨论档里对它的引用直接删除（不再保留死链）。

## 权威层级（判据有冲突时，以序号小者为谁）

| # | 档 | 地位 |
|---|---|---|
| 1 | `z-spec.md` | **spec（最高）**：语言语义、ABI、帧版式、窄拒绝清单、出厂判据（“收尾定案与出厂判据”章的验收条 = 零拒绝（窄清单除外）＋ 三档行为一致） |
| 2 | `open-issues.md` / `closed-issues.md` | **活台账**：open 放当前待办；closed 只放“已评估、不做”的方向与重开判据。已关闭实现的判词写在承载该规则的文档（`z-spec.md`、源码注释、测试与门） |
| 3 | `conventions.md` | **工作规范（强制）**：文件收纳、脚本纪律、测试与报数口径、提交纪律、**命名规范（§8）**、Agent 执行纪律；编译器源码不变式（ZIR 锁步） |

## 活文档（`docs/` 根）

| 文档 | 内容 |
|---|---|
| `z-spec.md` ★ | **spec**：z 语言定义（`zfn`/`@spawn`/`@resume`/`@cancel`/`@yield`/`zcall`/`@task`/`@Task`）、`ZContext` 声明钩子、帧与 ABI、错误面、验收口径 |
| `open-issues.md` ★ | **open 台账**：当前待办（症状/机理/修法/验收/回归钉）与当前水线；命令与口径见 `conventions.md` |
| `closed-issues.md` ★ | **“不做”台账**：已评估、决定不做的方向与重开判据；已关闭实现的判词在 `z-spec.md`、源码注释与测试，本文不复制 |
| `conventions.md` ★ | 工作规范：一次 bash 只做一种任务、kw-filter 口径、模式频率（日常 Debug / 里程碑 Release*）、合成 AIR 硬规则、命名规范（术语/后缀/失败通道）、ZIR 锁步、Agent 执行纪律 |
| `failure-handling.md` | 失败处理：七种机制何时用＋按“谁能修”分档＋借用纪律＋fail-fast 原语与构建模式＋**诊断行保留清单**＋返回约定 |
| `glossary.md` | 术语表（域/结构/帧值流/R 系词汇）；锚点由 `work/gates/check-glossary-anchors.py` 守护（挂在 `work/gates.sh`） |
| `z-guide.md` ★ | **用户向指南**：怎么用、什么会被拒（全部有钉子）、运行期行为、不承诺项 |
| `event-loop-example.md` | **用户向完整范例**：事件循环库 + 应用，覆盖核心 task/call 原语、`ResumeArg` 两路径、取消幂等与 `on_finish` 收尾；可执行代码是 `tests/lib/event_loop.zig` 与 `tests/event-loop-task-contract.zig` |
| `perf-baseline.md` | **性能基线**（帧字节 / 分配对齐 / 发射指令数）：仪器口径、当前读数、供引用的 §2.x 读数锚点与帧版式/投递里程碑表、诚实边界；逐次实验过程归 git；**凡动帧版式/投递必追一行** |
| `port-checklist.md` | **上游拉取/rebase 必走**：本仓触碰的上游文件与每处钉子（顶层布局 pin + 人肉项） |
| `maintenance.md` | **fork 维护事项**：跨轮仍需遵守的维护面与同步清单；当前条目是 lowering pass 扩展契约（新增 tag／挂起点／容器／z 操作数时同步哪些表、注释、门与测试），新维护面按同一格式追加 |
| `build-guide.md` | 构建与环境：`./work/build.sh` 单入口（全量/增量自动判定） |
| `fork-divergence.md` ★ | **fork 差异账本**：相对上游 0.15.2 的基线 recipe 与 pin、逐文件差异的现状读数、六处改写上游行为的位置、两处 fork 个性化默认值、十一批逐文件精读的顺序与审什么 |

> ★ = 长期档（跨会话引用）；其余为工具性/流程性档。
>
> **已删除**：早期 review 报告与 lowering pass 逐行精读账本已退役；原始记录在 git 历史，
> 现行规则在 `z-spec.md` 与源码注释。按需进帧（locals 的 promotion 与值级 spill）的旧讨论档
> 同样已删：现行判据在 `z-spec.md` §3.1 与 `maintenance.md` §1.2，放置家族与计数在
> `discussions/2026-11-04-placement-family.md`，读数在 `perf-baseline.md`；槽位复用“当前不做”
> 的判词与重开判据在 `closed-issues.md`。
> 讨论档不在此表；需要时用 `ls` / `grep` / `git log` 检索。

## 参考材料（`research/`，非文档、不作判据）

* `research/llvm/`：LLVM 协程文档 + 01–06 号 IR 原型（备选路线验证记录）；`alias/` 是隐藏参数
  `noalias` 的 LangRef／AA 摘录与帧址探针（`docs/discussions/2026-11-28-frame-noalias.md` 的材料）
* `research/rust/`：Rust 协程布局参考（coroutine_drop/layout）
* `research/zig-0.10.1/`、`research/zig-history/`、`research/gcc/`：历史源码考古材料

## 维护约定

1. **新档落位**：跨轮仍要引用的技术结论（取证、设计、测量）写进拥有它的活文档（spec／台账／源码注释）；
   讨论/设计 → `discussions/`；被推翻或完成的 → 直接删除（git 历史保留）；只有**当前活跃**的主线档才进 `docs/` 根。
   **不设归档层。**
   **纯交接/状态快照不落档**：收口状态写在提交信息与本轮台账，过程读数归 git；不另建一份会过期的交接账。
   例外：仍可能被重新提出的**“不做”裁定**（含重开判据）进 `closed-issues.md` —— 它是活台账，
   不是 dated 快照；过程与读数归 git 与 `discussions/`。
2. **关闭 = 规则进承载它的文档**：实现判词写进 `z-spec.md`／源码注释／测试（同一提交；没有归属的
   进 `discussions/`），不搬进 `closed-issues.md`；只有“不做”的方向留在那里。重开 = 按对应条目的
   重开判据举证后移回 open。
3. **讨论档跟着当前树走**：机制、术语、路径、代码引用在源码/机制变更的同一批改动里更新；
   测量读数保留各自的水线。历史过程归 git，讨论档不承担保存旧状态。
4. **退役要标**：某机制/路径被删后，在描述它的**现行档**里加“已退役 ⇒ 现行是 X”，避免读者按旧路找代码。
5. **顶层路径变更的换算表（2026-10-30）**：编译器源码树从 `work/zig-src/` 提到仓库根，与上游 0.15.2
   同构。讨论档里的旧路径同样改成现行路径；遇到尚未改到的按下表换算：

   | 旧路径 | 现行 |
   |---|---|
   | `work/zig-src/X`（`src/`、`lib/`、`build.zig`、`CMakeLists.txt` …） | `X`（仓库根） |
   | `work/zig-src/build/stage3/bin/zig` | `build/stage3/bin/zig` |
   | `work/zig-src/.git-official` | 根 `.git-upstream`（基线克隆改了名 `official` → `upstream`，也搬到根上与 `.git` 同级）|
   | `work/zig-src/.zig-cache`、`.zig-global-cache`（编译器构建缓存） | `work/cache/build/{local,global}` |
   | 测试缓存 `/.zig-cache`、`/.zig-global-cache`（旧：项目根） | `work/cache/tests/local` + 共享的 `work/cache/global`；单测 `work/cache/unit/local`；各自录见 `conventions.md` §1.1 |
   | `work/cache-local/`、`work/cache-global/`、`work/cache-unit/`（一度平铺在 `work/` 下） | 同上；树重组后统一在 `work/cache/` |
   | `.github/`、`README.md`（指上游那两份时） | `.github-upstream/`、`README-upstream.md` |

   工具树与套件的搬迁沿用同一张表（左列旧路径，右列现行路径）：
   `work/tools/suites/run-cross-targets.sh` → `work/run-cross-targets.sh`；
   `run-coroutine-cost-probes.sh` → `work/run-coroutine-cost.sh`（去掉了 `-probes`）；
   `work/tools/suites/shape-matrix.py` → `work/shape-matrix.py`（形状套件的驱动器，由
   `work/run-shape.sh` 调用）；`work/tools/gen-deep-shapes.py` /
   `gen-suspend-point-shapes.py` → `work/gen-perf-probe.py`（两条命名合并成一个入口，shape 成了
   参数；它生成 `tests-probe/perf-*`，不是 `tests-shape/`）；`work/log/run-gen-*` 与
   `work/tools/gen-shape-matrix.py` → `work/log/run-shape-*` 与 `work/shape-matrix.py`；
   `work/suites/cross-target-probes/` → `tests-probe/cross-targets/`（与
   `tests-probe/coroutine-cost/` 同理：语料跟着探针树走，驱动器在 `work/` 根）。
   `work/tools/` 与 `work/suites/` 两层后来也平铺进 `work/` 根。

   未变的：`work/build.sh`、`work/run-*.sh`、`work/gates.sh`、`work/log/`、`work/tmp/`、`tests*/`。
   改名：`ref/` → `research/`（讨论档里若有 `ref/…`，一并改成 `research/`）。
   顶层布局规则本身（让位、`.gitignore` 例外、基线派生件）在 `conventions.md` §1。
