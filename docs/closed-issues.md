# z-dialect 已关闭台账（判词 · 重开判据 · 回归钉）

> 用途：回答“这件事试过没有、凭什么定下的、重开要什么证据”。条目出现在这里 = **不再是待办**。
>
> **规则不在这里**：现在成立的规则写在拥有它的地方 —— `z-spec.md`（语义）、`conventions.md`
> （纪律与命名）、`failure-handling.md`（失败与诊断）、源码注释与测试。本表只留判词、依据的落点、
> 守护它的钉子；把规则正文再抄一份，下次改规则就会有两份账。
>
> **过程不在这里**：谁在哪个提交改的、当时跑了多少例、旧水线是多少，都在 `git log` 与
> `docs/sessions/`、`docs/discussions/`；两本账的旧读数用
> `git log -p -- docs/open-issues.md docs/closed-issues.md`（改名前叫 `docs/zpass-open-issues.md`，
> 两个路径都给才覆盖改名前后）查。
>
> 与 `open-issues.md` 的分工：一个条目只在一处。关闭 = 从 open 移到这里（同一提交）；
> 重开 = 按对应行的“重开判据”举证，移回 open 并删掉这里的副本。

## 1. 已关闭问题的判词

“关闭”包括改对、判为设计、以及把拒绝收窄成正确诊断。判词写的是**现在成立的边界**，
不是改动过程；过程看文首指的地方。

| 问题 | 判词（现在成立的规则或边界） | 钉子／判据 |
|---|---|---|
| zfn 推断错误集 | 运行时实例逐位同显式泛型（`DriveStatus` 机器返回）；每个实例另立只用于分析的影子错误集（用户 payload），经上游原生路径解析该集，双键注册同一错误集；`Air.typeOf(.call)` 动态派生 ⇒ 实例必须是机器类型，不能是用户 payload 的泛化 | `tests/zfn-inferred-errset-{comptime-type,anytype,comptime-errpath}-cross.zig`；规则见 `z-spec.md` §1.1 与源码注释 |
| `@resume` 的位置 | **禁混用的是 `zcall` ＋ `@yield`**。`@resume`／`@cancel` 在 spec 里的位置是“任意”，`@yield` ＋ `@resume` 的 leaf 一直在降。凡是把“leaf 只能用 `@yield`”读成“`@resume` 也受限”的记述都过头了；spec 的窄拒绝清单没这条 | `tests/leaf-drives-tasks.zig`（跨自身挂起持子任务句柄、两次 `@resume`、`@cancel` 读到 `.canceled`） |
| 宽分派形状悬崖 | 验证器／普查的内部容量上界不是工作量上界：`checkLowered` 不设 body 数上界（走查本就是线性的）。凡内部容量上界把合法宽度读成形状，按同一条办：删上界，或换成语义判据，并补回归钉 | `tests/many-suspend-points-wide-dispatch.zig`（`inline for` 展开 1100 个挂起点，跑对 `done=8`） |
| 隐藏三参不进用户侧 argument count | `zcall`／`@spawn` 先判 callee／target 是 zfn，再按**用户侧**计数：机器签名尾部三个隐藏参数（task/frame/result）由 pass 回填，报文的 want 与 found 都只算用户写的那些（方法调用的 receiver 两边都算）。三条路径共用 `checkZCallArity`，边界取 `Type.zAbiHiddenStart`（该减法只有这一个定义） | `tests-reject/rej-zcall-{field-arg-count,field-plain-callee,plain-many-params}.zig`、`rej-spawn-plain-many-params.zig`、`rej-spawn-args-tuple-count.zig` |
| 零位值的存储、结果位置与读者 | 零位值不建容器、调用结果或 spill 槽（读者取该类型的 OPV 常量），也不发射 store；零位 local 仍留槽，因为地址本身可观察。结果位置三态：有位走 `*UserRet`；零位且单值传 typed null（callee 不建 `ResultPointer`）；无值类型拒绝。零位 loop switch 的 case item／range 必然全部等于操作数，折叠成一条 `z_br` | `tests/zst-*.zig`（46 例：`u0`／单变体 enum 或 union／`[N]u0`／packed／零位数组的 Result、容器、local、slice、ctx 字段，literal 与 runtime 两档，spawn 与 zcall 双路） |
| 单值运行期形参的帧槽 | 帧参数槽只给“声明运行期参数中不止一个可能值”的那些（与 `.arg` 发射判据同源）；站点按槽游标读写帧，调用实参数组保持完整；无槽参数由 `singleValueRef` 提供 OPV 常量。`assertParamSlotSequence` 钉 `.arg` 序列与声明参数过滤后的序列相等，`assertFramePrologueSlotsWritten` 钉站点槽号在帧内且写入指针的类型就是帧声明的类型 | `tests/zfn-param-*`（13 例：首/中/末位置、`void`／`struct {}`／`[0]u8`／单变体 enum、union、指针、泛型、`anytype`、comptime 控制，spawn 与 zcall 双路） |
| tuple 的 declared align 是下界 | 它只为内部帧类型存在；对声明值取 floor（`max(类型自然对齐, 声明值)`），**只升不降** —— 与 struct 字段 `align` 可降低自然对齐不是同一种语义。`Key.TypeTuple.aligns`／`TupleTypeInit.field_aligns`／`FrameLayout.aligns` 的注释按 floor 陈述；照 struct 语义实现或描述，写出的代码与 `Type.zig` 的三处实现相反 | 无运行时钉子；布局语义钉在 `Type.abiAlignmentInner`／`fieldAlignmentInner`／`structFieldOffset` |
| 用户错报文的主语与说法 | 同一类“这里不允许”统一成 `is not allowed in/outside …`；报文带主语与单复数（`@spawn args: expected 1 argument, found 2`），args／target 还带 found 类型；递归拒绝补 note：子帧按值内联进父帧，环需要无限帧类型。守卫入口逐字传整句（`zFnScopeTopOrFail`），守卫清点才看得见它们 | `tests-reject/` 的 `// error:`／`// note:` 注解（`check-reject-annotations.sh` 逐条对账）、`check-guard-coverage.sh` |
| 五条语义判为设计，不是缺口 | 全局单一 `Result`、全局单一 `ResumeArg` ＋ root-only `ZTaskContext`、禁 mix、终态规则（不可重驱／挂起不可 free／关机策略）、`init`／`on_finish`／`free` 的形状：都按现行契约实现，不为“更顺手”放宽。`Result` 换成 64B 结构时 head 32 → 96 是已测代价 | `z-spec.md` §1.3、§5；逐条证据及与 C++ ztask 的差异见 `docs/sessions/2026-10-27-evening-ztask-port-gap-handoff.md` §2 |
| zfn 内的 `@branchHint` | `likely`／`unlikely`／`unpredictable` 以 `!prof` 权重保留：`cond_br` → `z_cond_br` 的两个 prong、常规 `switch_br` → master `switch_br` 的每个 case／else、`loop_switch_br` → 测该 case 的比较边。`cold` 只在 master `switch_br` 上完整：上游按 case 建块，`llvm.assume` 的 `"cold"` bundle 落在那个块里；`z_cond_br` 的边（`cond_br` arm、loop switch 比较边、`catch` 的冷路）不发这个 bundle，loop switch 的 else hint 也不保留；两处边界与重开判据见 §2 | `tests/zfn-branch-hint.zig`（plain 孪生＝正控：`if`、多 item／range switch、11 case 的第二只 hint bag、cold；`hinted_cold_if` 的零个 bundle 是刻意钉住的已知边界）；门 `branch-hints`（pre-opt IR 的权重逐项相等 ＋ `[ "cold"() ]` 计数） |
| z-lowering 术语收口（已完成批次） | 现已生效：`@cancel` 的 defer 体 = **cancel cleanup** / **defer cleanup body**；恢复侧 = **resume block** / **resume block head**，动作 = **resume value save**（`emitYieldResumeSave`）；未降 z 指令 = **unlowered**（`Failure.unlowered_z_inst`；token `unlowered-z-inst` 是 `lowered-` 族的唯一例外）；tag handler 用 `emit*`，`arm` 只给 CFG 分支臂（`emitCondBrArm`/`emitTryArm` 保留）；`rejoin` 退役；`ResumeArg`/`resume_arg` 不改；`expand` 不等于 `lower`，`needsExpansionTag` 不改；控制流路径的注释统一为 **path**；上游英文习语（`src/Compilation.zig`）与 `work/tools/gates/check-c-opt-flags.sh` 里表示构建路线的局部命名不属本批 | `docs/glossary.md`、`docs/conventions.md` §8、`docs/failure-handling.md`；`tests/cancel-cleanup-*.zig`；门 `z-unlowered`；单测 `every lowered AIR invariant has its own family token` 钉住 token 例外 |
| z-lowering 术语收口：cleanup 名字与 `z_cancel` doc | `zirZResumeOrCancel` 是 `@resume` 与 `@cancel` 的唯一 Sema handler（名字合写，两个 tag 仍是两条 AIR）；`CleanupBodyIter` 是持 `comp.mutex` 遍历单函数 cancel-cleanup 体的迭代器，条目类型仍是 `CleanupBody`；`Zir.zig` 的 `z_cancel` doc 写明取消 = 置 `Task.canceling` 并驱动任务（`canceling = true` ＋ resume），已到终态的任务不动。裸 `cleanup` 名字不加 `cancel_` 前缀：`FuncCleanup`／`CleanupBody`／`cleanup_ranges`／`BodyKind.cleanup_body`／`BodyKey.cleanup_ordinal` —— 模块与 doc 已限定“cancel cleanup”，`BodyKind` 成员要与 `block_body`／`then_body`／`try_body` 同族，`z_cleanup_ranges` 的键（`func` ＋ 拥有它的 zcall 站）已说明归属；真出现第二种 cleanup 再按“一个概念一个词”分层 | `tests-reject/rej-cancel-task-operand.zig`、`rej-resume-task-operand.zig`（两个 tag 共用同一 handler 的守卫）；门 `guard`、`walk`、`log-schema`、`borrows`；`src/z_lowering.zig` 的迭代器 doc、`lib/std/zig/Zir.zig` 的 `z_cancel` doc |
| z-lowering 术语收口：abstain / census / survey | **abstain 退役，拆成两个概念**：承认集合 = **unsupported**（`walkUnsupportedNote`、门内 `ACK_UNSUPPORTED`），走查没有 arm 的结果 = **unmodeled**（`walk-unmodeled`/`rewrite-unmodeled`、`LocalPromotionReason.unmodeled_operands`）；没有措辞的 tag 是 **coverage miss**，当场 `abortCompilation`，而不是一个可措辞的形状。**census → counts**：事件 `z-inst-counts:`、`reportTierCounts`、`local counts`/`spill counts`；`census` 是 profiler 的隐喻，而只读仪器树里还混着布局与契约扫描，故树改名 `work/tools/instruments/`、文件名去掉冗余前缀。**`Survey` → `BodyTree`**：名字指产物（bodies 表 + owner/loop 链），`body_id` 才是下标，避免 `BodyIndex` 与索引量混淆；连带 `BodyTree.Audit`、`internal.check.body_tree_audit`、token `body-tree-*`、事件 `body-tree:`、`surveyBodyRef`→`bodyRefFor`、`surveyBodyRefFor`→`bodyRefFromOwner`。**`z_defer_cleanup` 保留**：tag 按 payload 命名（live plain defers 的克隆，与 `.@"defer"` 的 `{index, len}` 布局同形），触发面归 `emitCancelGuard`（zcall 续点的 sticky `task.canceling`），Zcu/pass 的裸 `cleanup` 不改。范围：测试头部的 `Boundary survey`/`Replay-recompute survey` 是探索记录名、AST 桥 fixture 的 `survey` 与已删除的 `PlantSurvey*` 是无关/历史标识符，三者不是本概念，保留 | 门 `walk`、`log-schema`、`guard`、`borrows`、`glossary`；`docs/glossary.md` 的 body tree 与 cancel cleanup 行；`lib/std/zig/Zir.zig` 的 `z_defer_cleanup` doc；`work/tools/instruments/` |
| z-lowering 术语收口：local 进帧叫 promotion | 机制词统一为 **promotion（into the coroutine frame）**：`LocalPromotionReason` 的七个成员回答“为什么这个 local 被提升进帧”；`local-promotion:` / `local-promotion-also:` 是逐 local 的决策行，`local-stack-residency:` 仍是留在栈上的计数，`local-no-segment:` 保持为子规则诊断。词源是 LLVM 的 `coro.outside.frame`（“promoted to the coroutine frame”）与 GCC coroutines.cc（“promoted to a frame variable”）；`demote` 在这个方向无先例（LLVM 的 `DemoteRegToStack` 是 register→stack）。值级机制仍叫 **spill**（`SpillPlan`、`spills`、`spill-placement:`），不与 local 进帧共用词。delivery tier 与 spill 比率已分别改为 delivery/spill；`promotion` 剩下的另用是 perf 的帧槽→寄存器方向（标准 register promotion），需带目的地 | `tests/loop-carried-local.zig`、`tests/loop-carried-value-read.zig`；门 `log-schema`、`live-across-suspend-reach`（`loop_carried` 仍必须命中）；`src/z_lowering.zig` 的 `LocalPromotionReason` doc |
| z-lowering 术语收口：帧内局部组叫 `locals` | 帧组名为 **`locals`**：帧里需跨挂起保持身份的局部存储，包用户 `var`（promotion 进来的）与编译器生成的局部（调用结果、值容器结果、loop switch 操作数、`@yield` resume 值）。“局部”指的是**存储角色**（栈帧局部区的帧内对应物），不是“只装用户变量”：编译器临时量与源码 `var` 同等对待，与 Rust 把 MIR 临时量也计作 local 一致；同构于 `params`（只装需槽的参数）与 `spills`（只装被溢出的值）。组序仍为 `pc → params → locals → spills → child`（`FrameLayout` 的 rank）；方法名跟 append 按 `Slot` 的家族规则（`appendLocalSlot`），事件字段为 `frame-bytes: … locals= …`、`frame-padding: … locals= …`，计数事件为 `local-placement:`。与 `local_stack`（保住栈籍的那些）不矛盾：两者正是 promotion 的两个结局 | 单测 `frame layout keeps the locals base total when no local was appended`、`frame layout assert accepts the empty-group shapes and the full rank order`；门 `log-schema`（`local-placement` 与 `locals` 字段）、`glossary`、`walk`；工具 `work/tools/instruments/frame-bytes.py`、`corpus-footprint.py` |

## 2. 已评估、不做

“不做”是现在的裁定，不是待办。重开只认最后一栏写的证据；“顺手做一下更干净”不是理由。

| 方向 | 判词与依据 | 重开判据 |
|---|---|---|
| 参考扫描窗口改类型派生 | 假命中要求解码值过 `toIndexAllowNone`，而它只收 bit 31 置位的值；最常见的 `ty_pl` 两字段 bit31=0 ⇒ 结构上不可能，四个代表用例命中 0。扫描是 O(zfn 数 × air_len)，远在噪声之下；收益≈0，代价是 221 行 tag→成员映射表及其守卫 | 实测到一例真假命中（成员尾部遗留字节被当成 ref），且该 failure 可归因到这一层 |
| 槽位复用（`locals`／`spills` 共享槽） | 全语料上界 **942 B**（494 个 body，0.95 B/帧；2026-10-28 读数），且 **80.6% 的 body 只有 0 或 1 个 local 槽**，共享对它们无意义 | 语料形状改变：出现大宗“多槽且槽宽差异大”的 body（新应用面带来的常态形状，不是更细的读数） |
| 无关半边抽成纯函数 ＋ 手写坏体单测 | 这半边没有已知缺陷；抽取只买到可测性，而端到端语料、验证器与门禁已经在压它；抽取还要维护第二套计划形状（手写坏体必须与真实计划同形） | 在控制流图／支配／可见性里发现一个语料抓不到的缺陷，且成因是这半边不能独立调用 |
| 语义对照自检（用独立解释器跑 plan 对照发射体） | 1–2k 行 ＝ 计划语义的第二实现；它能抓的四类（丢标签／形状不符／支配／对齐）已由验证器与门禁的红路径实证覆盖，且没有它独有的错误类被命名 | 先点出一个编译期与执行测试都抓不到、只有独立解释器能抓的错误类 |
| LLVM 后端 `todo(` 的四族真臂 | 上游缺口，不是本 pass 引入；语料 0 命中。四族：inline asm 非法约束／重名 5 处（命中即拒非法程序）；饱和浮点 3 处、向量移位标量 rhs 5 处、bitcast 向量↔零长数组 2 处（Sema 先拒，到不了后端）。本仓只做 LLVM 目标，不为上游补后端 | 语料首次命中这些臂，或要支持对应的后端特性。复查：`grep -n "\.todo(" src/codegen/llvm.zig`（15 个真臂 ＋ 1 处转发） |
| 给 `z_cond_br` 的每条边发 `llvm.assume(cold)` | `cold` 是块级操作数 bundle（`llvm.assume(i1 true) [ "cold"() ]`），只有“仅被该边进入”的块才能承载；扁平化后 `z_cond_br` 的目标是共享的 `z_label`，backend 没有前驱证明。要正确落点就得加 per-edge thunk 块＋新增 inserted tag，或 pass 侧前驱证明＋载荷位；收益是冷块布局，不是正确性。`catch` 的 `try_cold` 与 loop switch 的比较边同属这一族 | 实测到冷 prong 的布局／性能损失（给出读数），或上游／语言让 cold prong 成为常见形状；“反正只是个提示”不算重开理由 |
| loop switch 的 else hint | `loop_switch_br` 降成比较链，else 由链尾的无条件 `z_br` 到达。把最后一条比较直接拐向 else 会与“最后 case 的 hint”抢同一条 LLVM 边（一条边只有一个权重对，`condBrHint` 只能留一个），cold 也仍然落不了地；收益只剩 else 的 `likely`／`unlikely` 权重，而 else hint 罕见，代价是链尾特判 | 某个真实 loop switch 的 else 权重被实测证明影响布局／性能（给出读数） |
| 术语保留词（`audit`／`plan`／`drive`／`slot`／`spill`／`frame`／`prologue`／`segment`／`body`／`prong`／`dispatch`／`decode`／`site`／`point`） | 要么本身是标准词（spill／frame／prologue／prong／dispatch），要么已由 glossary 钉住且无歧义（drive 是异步运行时的标准用法）；为“更像编译器”而改只会换掉读者已经在用的锚点 | 读者在真实代码或文档里按这些词得出错误结论（给出误读与原句），而不是“看着不够标准” |
