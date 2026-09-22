# 降层错误与形状组合爆炸：均匀化变换研究

> **落档注（2026-09-22）**：本研究已用完，归档于此。正文是 2026-09-14 的时点记录，除本注与链路修正外不改写。
> - §2 四实现对照仍有效：`ref/llvm`、`ref/gcc`、`ref/rust`、`ref/zig-0.10.1` 的仓内锚点都在，它是全仓唯一的对照出处。
> - §1/§4/§8 的 `z_lower.zig` 行号锚点指向已删除的旧代码（`plantSurveyShape`/`PlantSurvey`/三套发射器零命中；
>   现行约 7444 行，单 flat 发射器 + `FlatPlan`/`CfgSurvey`），仅作时点证据。
> - §2.1 分派已有 09-19 更正注；现行是稠密序号 + `switch`（门 `work/tools/check-dispatch-shape.py`）。
> - §6 四阶段全部收口：spike → 两段式统一发射器 → 省略层（三档阶梯 + 按需提升，spec §3.1）→
>   帧单一构造器 + verifier + 组合生成器（`work/tools/gen-shape-matrix.py` + `docs/zpass-perf-baseline.md`）。
> - §7 五项待决全部关闭（第 5 项指向的统一指令档亦已归档，为本目录 `2026-09-14-unified-frame-and-lowering.md`）。

日期：2026-09-14（晚）。状态：**研究完成，结论已用，归档（2026-09-22）**。
起因：`tests-bug/` 在账 30 例中 17 例同源（"站位于容器臂/环体内"），而 `z_lower.zig` 已增长到 13288 行、
单一函数 `plantSurveyShape` 2070 行；判断"这是否是 bug 的根本原因、是否该彻底重构"。
关联：`2026-09-14-container-interior-station.md`（D 本体草案）、`2026-09-02-zig-0101-async-deepdive.md`（§10.3 语义分叉）。

---

## 1. 问题陈述（可量化）

| 指标 | 实测 |
|---|---|
| `z_lower.zig` | 13288 行 / 125 函数；单函数 `plantSurveyShape` **2070 行**（15.6%） |
| `PlantSurvey` 形状字段 | **33 个字段 = 10 个形状族**（`sites/segments`、`arm_sites`、`loop_site`、`switch_site`、`catch_joins`、`nested_exits`、`ret_dispatch`、`early_rets`、`pure_containers`、`straight_allocs`） |
| 形状知识泄漏进发射器 | `survey.<shape>` 查询 **268 处**（sites 73、segments 49、arm_sites 44、pre_code 32、loop_site 27、spill_values 24…），散布在 6500–9300 行 |
| 拒绝/降级判定点 | 41 个 decline 日志点；42 个 `*Holds/*Ok/*Of` 谓词 |
| 近期单切片体量 | +339/-10、+340/-52、+221/-6、+163/-0、+137/-19 ⇒ **每收 1–2 例 ≈ 150–340 行** |
| 交叉耦合 | 同一豁免谓词被多处门调用（`segFlowHolds(` 6、`pureFlowBodyOk(` 3、`traceRestoreHolds(` 2）；`20b3c39d` 正文自证"7 个 `z_ret` 豁免点也要豁免兄弟 ret" |
| 同源例 | inbox 30 例中 **24 例与容器内站点相关**（if·条件位 11 / 环内站 8 / switch 臂 3 / 嵌套容器 2；其中 17 例为 D 本体严格子集——环内站 8 + if·条件位 5 + switch 臂 3 + `net-retry`，必须重入容器内部）；另 2 例为 catch fallback 布局分叉，4 例为非形状缺陷 |

**关键判据不是行数，而是耦合**：加一个新形状 = 去 N 个既有门里加例外。成本随形状数**组合增长**，
而非线性增长。成因实证：同一源码形式 `z_call f() catch X`，X 取常量 / if 表达式 / switch 时，
Sema 产出**三种不同容器布局**（见 `2026-09-14-container-interior-station.md` §1 与探针 `tests-probe/cs-if-fallback.zig`）——
按形状枚举的识别器**原理上无法穷尽**。

---

## 2. 成熟实现的做法（全部为仓内源码，已核对）

| 实现 | 变换层 | 挂起点表示 | 恢复分派 | 跨挂起值 |
|---|---|---|---|---|
| **LLVM** `../../ref/llvm/Coroutines-20.x.rst:56-59,100-107,299,504-517` | **LLVM IR CFG**（`CoroSplit`） | `coro.suspend` 后接 `switch i8 %0`（`:299`） | resume 函数入口对 **suspend index** 做 `switch`（`:513-517`） | "Any state which must persist across suspensions is stored in the coroutine frame"（`:58-59`） |
| **GCC** `../../ref/gcc/coroutines.cc.gcc16:160-175,2108,2632,4085-4093` | **AST → ramp + actor + destroy stub**；actor"contains the state machine corresponding to the user's suspend/resume structure"（`:168`） | 每个挂起点 = actor 中一个 resume label；actor 从 "resume point 0"（ramp）或 "resume point N"（`resume()`）进入（`:172-174`） | 帧字段 `resume_idx`（`:2108`）+ actor 内 `switch (resume index)`（`:2632`） | 帧字段 |
| **Rust** `../../ref/rust/coroutine_layout.rs:1-4` | **MIR CFG**（`StateTransform`） | "Each yield point corresponds to a state variant"（`:1-2`） | `match state` 派发 | **活性数据流**求每挂起点需保存的 locals（`live_locals_at_suspension_points`，`:53-58`；`MaybeRequiresStorage` 等） |
| **zig 0.10.1** `../../ref/zig-0.10.1/stage1_codegen.cpp:2740-2788` | **已展开的 LLVM CFG**（发射点） | `gen_suspend_begin`：追加基本块 + `LLVMAddCase(cur_async_switch_instr, …)` + 存 index（`:2780-2788`） | 同一 switch（帧内 `cur_async_resume_index_ptr`，`:2747`） | 帧字段 |

**四点共识**：变换只做在"控制流已退化为块 + 标签"的那一层。在那里，**"站位于 if 臂 / 环体 / switch 臂内"根本不是一个类别**——
臂就是块，续接点就是标签，分派就是 index switch。于是不需要形状枚举，也不需要形状字段；跨挂起值一律进帧，
优化由上层的通用 pass/数据流回收。

两条旁证：

* LLVM 明确记载**试过并放弃**"每个挂起点一个独立 resume 函数"的路线，改用统一 index+switch，理由是
  对优化器更友好（`:540-547`）。逐形状定制交付与之同类。
* GCC 对"挂起点落在容器头"的答案是**把 await 提到临时变量、容器保持原生**（`:4085-4093`：we turn
  `switch (cond with awaits) stmt` into `switch (cond) stmt`）——与我们的 `catch-join` 前缀提升同构，
  但 GCC 把它做成**统一的 AST 变换**，我们做成了**逐形状的准入**。

### 2.1 我们的分派编码（已核实；轴 B 的事实澄清）

先前口头描述曾把它误述为“跳表 + `indirectbr`”。实际实现（已核对 `z_lower.zig` 与 `codegen/llvm.zig`）是
**无表的“基址 + 偏移”计算 goto**：

| 环节 | 实现 | 锚点 |
|---|---|---|
| 基址 | `z_labeladdr(0)` → `blockaddress` → `ptrtoint` → usize | `z_lower.zig:2751`；后端 `llvm.zig:6154 airZLabelAddr` |
| 挂起点存 pc | `[z_labeladdr(R) 取址, sub(R - base), trunc u32, store pc, z_br(exit)]` ⇒ **pc = 相对 base 的 u32 偏移** | `z_lower.zig:2809`；帧首字段确为 `u32`（`:2713`） |
| 入口派发 | `[pc load, intcast u32→usize, add base, z_indirectbr(target, [0, resume ids…])]` | `z_lower.zig:2804`、`:2871`；后端 `llvm.zig:6169 airZIndirectBr` = `inttoptr(pc)` + `indirectbr`（目标集合静态穷举） |
| 其余跳转 | **全静态** `z_br`/`z_condbr`（原生化已落地） | `../sessions/2026-09-08-zpass-native-goto-plan.md:4,20-22,66-67`：“flat label + 直接跳转，动态派发才走 indirectbr”、“唯一动态跳转是 entry pc 派发，其余全静态” |

（误述来源：`llvm.zig:4783-4798` 的 `SwitchDispatchInfo.JmpTable` 属于**源码 `switch` 语句**的手工跳表降级路径，与 pc 派发无关。）

与四大家的轴 B 差别因此收窄为一句话：**他们是“有界索引 + `switch`”，我们是“相对偏移 + 无表 `indirectbr`”**。

> ✗ **2026-09-19 更正（实测）** ✓：本节的取舍结论**已被推翻** ✗。当时的理由（“无表”比“switch”省一个 rodata 跳表）成立，但**代价被低估**：LLVM 对含 `indirectbr`（或含 `blockaddress`）的**被调方**是**硬性 never-inline** —— `-pass-remarks-missed=inline` 原话 `uninlinable pattern (indirect branch)` / `blockaddress used outside of callbr` ✓ ⇒ z_call 链**永不可内联** ✓。改成“稠密序号 + `switch`”后，同模块 4 actor 链折叠为 **1** ✓、模块 `indirectbr` 8 → **4** ✓（实测 ✓）。
> 另一条更正 ✓：本节的“无表”优点仍成立，但新形状下 **LLVM 可能自行生 rodata 跳表** ✓ ⇒ 内存账要按实测报 ✓（帧字节 **Δ0** ✓，`actor_blocks` +956 ✓ 但会被折掉 ✓）。
> 详见 `2026-09-19-indirectbr-vs-switch-dispatch.md` §3.1 ✓ / `../sessions/2026-09-19-switch-dispatch-plan.md` §5–§7 ✓。
两者都是“一个整数 + 一次多目标分派”；差别及后果：

* `blockaddress → ptrtoint → add → inttoptr` 链对优化器不透明，`indirectbr` 目标集合必须穷举且无法据 pc 值做值域推理；
  当前 ids 表还**偏宽**（含 S/pre 等非纯动态 id——`zpass-native-goto-plan.md:79` 记载“缩纯动态集需全站 pc 值审计，留待拆分时顺手做”）。
* 有界索引允许廉价校验：zig 0.10.1 `gen_assert_resume_id`（`stage1_codegen.cpp:2740-2757`）能对垃圾 index 点火；
  而垃圾 pc 在 `indirectbr` 下是 UB（无法边界检查）。
* 帧内 pc 是 **4 字节相对偏移**（非绝对地址），布局无关性优于存地址，但仍与代码布局耦合。

**对结论的影响**：轴 B 上我们其实已经“扁平”且形状无关（动态派发面仅入口一处），因此它**不是**形状 bug 的来源；
真正要改的仍然只有轴 A（变换单元与层次）。若日后做扁平化，把入口分派换成“有界索引 + `switch`”是**低风险、正交**的
局部改进（顺带获得垃圾 pc 可校验性与优化器可见性），非先决条件。

上述分派事实已同步进权威术语表（`../zpass-glossary.md` 的 `dispatch`／`pc` 条），此后以术语表为准。

---

## 3. 偏差定位：降层错误

`z_lower` 在**结构化 AIR 层**（`block`/`loop`/`cond_br`/`switch_br`）做本应在 **CFG 层**做的协程劈分，
于是必须**反推容器形状**才能决定"值如何跨站交付"，从而长出 §1 的形状动物园。
这不是实现懒惰，是变换层次选错；形状判定本质上是在**替数据流做判断**。

值得强调：我们的语言语义**比 zig 0.10.1 更简单**（compositor/leaf 二分、仅 `@yield` 挂起、
帧为值类型无分配器、`z_call` 不额外挂起而靠 yield 传递）。按 `2026-09-02-zig-0101-async-deepdive.md` §10.3，
真正需要状态机的只有 compositor 的 `z_call` 站。**更简单的语义本该让状态机变换更容易，而不是更难。**

---

## 4. 其他设计问题（按严重度）

| # | 问题 | 实证 | 级别 |
|---|---|---|---|
| 1 | 降层错误（见 §3） | 全文 | P0 |
| 2 | 准入靠形状模式匹配而非数据流：上游 `Air/Liveness.zig`（`analyze`，`:140`）在树内，却只服务 spill 计算，不作"值能否跨站直达"的判据 | `compRematOk`/`pureFlowBodyOk`/`arm_sites` 各有一套门 | P0 |
| 3 | 无自身 IR：survey struct 不是 IR；识别 + 判定 + 发射混在 `plantSurveyShape`（2070 行） | `z_lower.zig:7029+` | P1 |
| 4 | 帧布局 open-code 至少三处、各写字段序约定 + 位置算术 | `z_lower.zig:2709`、`:6123`、`:9113`；`var_base = 1 + user_count`、`child_slot = var_base + allocs`、`spill_base = carrier_result + 1` | P1 |
| 5 | 无验证器：发射端结构不变量只存在于注释（`appendCondBr`"re-entry arms always end with br to converge"）→ 上一轮两片返工的直接原因 | `codegen/llvm.zig` 相关注释 | P1 |
| 6 | 测试方法论是手写个例而非组合生成；形状组合空间未被覆盖，故 bug 以族出现（17 例同源） | 421 例手写；inbox 17/30 同源 | P1（性价比最高） |
| 7 | 缺质量度量：为"代码质量"付了复杂度，却从未量化收益（帧大小/指令数/优化后效果） | 无基准 | P2 |
| 8 | 形状发射器彼此重叠不共享（`lowerCompLoop` 533 + `lowerCompLoopBodyFast` 408 + `plantElseTail` 389…） | — | P2 |

**根因归属（防混淆）**：inbox 30 例中 **26 例受形状枚举影响**（本根因）—— 24 例容器内站点（if·条件位 11、环内站 8、
switch 臂 3、嵌套容器 2；其中 17 例为 D 本体严格子集）+ 2 例 catch fallback 布局分叉；余下 **4 例为非形状缺陷**
（spawn 语义 2、leaf `z_yield` 1、运行时缺陷 1），**不计入重构理由**。

---

## 5. 结论：是否走了弯路

**不是思路错，是顺序错**：专用优化先做，通用路径一直没建。现有资产可在新架构下保留——
帧布局、活性/spill、每站 S/R 段、投递优化（`delivery_slot`/load-tail/join 收敛）全部可退化为
**数据流驱动的省略层**；真正应删的是**准入识别器与形状豁免**。

---

## 6. 建议路径

| 阶段 | 内容 | 判据 |
|---|---|---|
| **0** | **Spike（先做）**：把 AIR flatten 成 CFG（`CfgSurvey` 已具备一半），写最小统一发射器，只覆盖 if 族 4 例；度量新增/删除行数、是否天然通过 | 用数据决定"重构 or 继续堆" |
| 1 | 正式 CFG flattening + 每站续接标签 + PC switch（照 `gen_suspend_begin` 思路）；按族接管，421 例 + inbox 30 例作验收网 | 每族切换后删旧形状代码 |
| 2 | 数据流驱动的省略层（单支配定义且不跨站存活 → 省槽） | 与旧路径比帧大小/指令数 |
| 3 | **帧布局单一构造器（已提前为阶段 1 的前置，2026-09-14 指令 ✓；且 comp/leaf 合一 ✓）** + 发射端 verifier + 组合式测试生成器（**已完成**：`work/tools/gen-shape-matrix.py` ✓） | — |

**风险如实说**：统一路径可能令现绿用例的代码质量回退；缓解靠阶段 2 省略层 + 实测。
LLVM/Rust/GCC 均接受这笔代价（"状态进帧、优化回收"）。

---

## 7. 待决问题（状态）

1. ~~是否执行阶段 0 spike？~~ **已批（2026-09-14）并已开工** ✓：分支 `wip-flat-cfg-spike` ✓，
   工作文档 `2026-09-14-flat-cfg-spike.md` ✓；侦察已完成并产出**首个硬发现**（帧层形状耦合 ⇒ 先抽层 ✓）。
2. ~~spike 通过后，是否以阶段 1 替换现有形状发射路径？替换采用“按族接管 + 全量验收”，还是“并行双路 + 开关”？~~
   **已裁（2026-09-14）：按族接管 + 每族删除旧形状代码** ✓。
3. ~~阶段 2 的省略层是否作为验收门？~~ **已裁：暂不设硬门** ✓，用 `metrics.tsv`（帧字节 / 指令数）作对照数据 ✓。
4. ~~阶段 3 的组合式测试生成器是否提前到阶段 1 之前？~~ **已完成** ✓（Option 4，2026-09-14 ✓）。
5. **新（2026-09-14 指令）**：comp 与 leaf 的 **Frame 与 lowering 强制统一** ✓，且
   **`z_call` 结果 = 普通 local（跨 suspend 才 spill）** ✓ ⇒ 交付机制整套删除，
   F1/F2/F5 三揠问题在统一规则下同时消失 ✓。见 `2026-09-14-unified-frame-and-lowering.md`（已落地归档）。

---

## 8. 源码锚点

* LLVM：`../../ref/llvm/Coroutines-20.x.rst`（`switched-resume lowering` 定义、resume switch、放弃方案的记载）。
* GCC：`../../ref/gcc/coroutines.cc.gcc16`（ramp/actor/destroy、`resume_idx`、actor 进入点、容器头 await 提升）。
* Rust：`../../ref/rust/coroutine_layout.rs`（StateTransform、per-suspension live locals）、`coroutine_drop.rs`。
* zig 0.10.1：`../../ref/zig-0.10.1/stage1_codegen.cpp`（`gen_suspend_begin`/`gen_resume`/`gen_assert_resume_id`）、
  `stage1_analyze.cpp`（帧解析）、`stage1_ir.cpp`（挂起点标记）。
* 本仓：`../../work/zig-src/src/z_lower.zig`（形状动物园与发射器）、`../../work/zig-src/src/Air/Liveness.zig`（可用而未用的数据流）、
  `../../work/zig-src/src/codegen/llvm.zig`（发射端结构不变量注释）。
