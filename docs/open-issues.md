# z-dialect 待办（open issues）

> 本文件只放**当前 open** 的事项：症状、机理、修法、验收、回归钉。
> 已关闭的判词与“不做”的裁定在 `closed-issues.md`；语义权威是 `z-spec.md`；纪律与命名在
> `conventions.md`；失败与诊断在 `failure-handling.md`。
>
> **过程与旧读数不在这里**：要查某次改动或某条旧水线，用
> `git log -p -- docs/open-issues.md docs/zpass-open-issues.md`（两个路径都给，才覆盖改名前后），
> 单条用 `git log -S '<fingerprint>'` 反查。
>
> **总纲（最小惊讶，用户复述）**：普通 `fn` 直接改成 `zfn`、加 `@yield` 或 `zcall` 就应该能编译、
> 能跑对。凡本文件或别处出现“只准入 X”的记述，一律读作 **NYI（暂未实现）**，而不是设计边界；
> 经用户决策的语义性拒绝只有 spec 的窄拒绝清单（defer/errdefer 内挂起、comptime 内原语、递归）。

## 1. zfn 内的优化面缺口（open，优化质量）

**状态**：open（2026-10-29 派发形状审查；两项都不影响正确性）。

审查结论：派发形状本身是对的（入口 = `load pc` + dense `switch`，无 `blockaddress`/`indirectbr`；
`zcall` 与 `@spawn` 首驱都是直接调用，同 module 内可被 LLVM 内联）。下面两项是同一份审查里
落在优化面的缺口，按修法风险从低到高排：

| 缺口 | 症状与机理 | 修法 | 验收 |
|---|---|---|---|
| 循环内挂起让 loop 多入口 | resume 的 switch case 直接跳进循环体，loop header 不再支配 latch ⇒ `print<loops>` 报不到 natural loop，`LoopInfo` 依赖的 LICM/unroll/vectorize/loop-idiom 都不作用于该循环。**只影响“多轮才挂起一次”的循环**：每轮都挂起的循环在单次 drive 内本来没有回边 | 先量：真实语料里有多少 zfn 循环是“多轮才挂起”；收益成立才设计 loop-aware lowering | 先出 `print<loops>` 统计读数，再谈实现 |
| hidden params 无 `noalias`/TBAA | task/frame/result 是 `*anyopaque`/`?*anyopaque`（align 1）且无 `noalias` ⇒ LLVM 不能证明 `zcall` 子调用不碰 caller frame 的其他槽，跨调用的帧槽 load 不能转发；`task.entry` 的 load 也不能在 resume 循环里 hoist | 先证别名契约再加：`@spawn` 的 result 指向 `task.state.done` **内部**，task 与 result 重叠 ⇒ 不能对两者都加 `noalias`；更稳的一步是把“entry 不可变”表达成 LLVM 可读的属性 | 跨 module、未内联的 `zcall` 上，caller store → callee → caller reload 的往返消失（探针形状见 `docs/discussions/2026-10-29-zfn-lowering-dispatch-and-optimization-review.md` §5.3） |

**复现**：`work/tools/gates/check-dispatch-shape.py`（派发形状）＋上表两处引用的探针形状。

**非目标**：帧版式 padding 重排（`docs/perf-baseline.md` 已论证收益 ≤4%）；头部大小随 `Result`/`ResumeArg` 增长（设计取舍）。

## 2. 跨 `-M` module 的 `zcall` 不内联（open，待裁定）

**状态**：open（2026-10-29 探针记录；当前构建的行为，不是 z lowering 的语义）。

| 项 | 内容 |
|---|---|
| 症状 | 同一 Zig module 内（同 root 下的 `@import`），`zcall` 的 lowered zfn 可被内联、链可折叠成一个函数；用 `-Mdep` 分模块时，优化后 IR 仍保留 `call fastcc i1 @dep.leaf`，尽管 `dep.leaf` 与 caller 都在最终 module 里且是 `internal fastcc`、无 `noinline`。 |
| 机制 | 不在 `zcall` lowering 里：pass 发的就是直接调用。差异出在 module 边界与内联时机；本次只确认了现象，机制未定案。 |
| 影响 | 依赖 `zcall` 链折叠的热路径，跨 package/module 边界时掉出该假设。不是错码。 |
| 修法 | 先定案“为什么这个构建里 LLVM 不跨 module 内联”，再决定是否给 `zcall` 边加内联提示；后者要跟代码膨胀一起权衡。exported zfn 的形状也未测。 |
| 验收 | 跨 `-M` 的两个模块在优化构建下二选一：call 消失，或保留 call 且给出机制结论。 |
| 回归钉 | 暂无（探针未入库；形状写在 `docs/discussions/2026-10-29-zfn-lowering-dispatch-and-optimization-review.md` §5.3）。 |
| 非目标 | 同 module 内联（已成立：`tests/zcall-result-three-tier.zig` 的优化后 IR 里 `multi_yield` 被完全内联）。 |

## 3. aligned tuple 的边界收敛（open，潜在错码）

**状态**：open（2026-10-29 对齐审查）；三条**当前都不可达**，因为用户源码构造不出
“字段声明对齐超过自然对齐”的 tuple，而 frame tuple 只经指针使用。一旦内部 frame tuple
出现在下列通道上，它们是静默错位而不是响亮失败。

| 面 | 症状与机理 | 修法 |
|---|---|---|
| `lowerValue` 的 zero-bit 顺序 | tuple 常量路径在 `fieldAlignment`/`forward(offset)` **之前**就 `continue` 跳过零位字段；而 `lowerType` 是“先 forward + 插 padding，再决定是否推进 offset”，`structFieldOffset` 同构 ⇒ 带 declared align 的零位字段既不插 padding 也不计入 `big_align`，末尾 padding 可能偏小，`assert(llvm_index == llvm_len)` 在 ReleaseFast 下失去意义 | 把零位判断移到对齐与 padding 之后，与 `lowerType`/struct 的常量分支同构；退路是在该分支对 `aligns.len != 0 && 零位` fail-loud |
| 非 LLVM 布局读者 | `link/Dwarf.zig` 的 tuple 成员偏移、`codegen/c/Type.zig` 的 `alignas`、self-hosted `codegen/aarch64/Select.zig` 与 `arch/x86_64/CodeGen.zig` 的 tuple 聚合读写都仍按 `abiAlignment` 手工算 | 改为 `fieldAlignment`/`structFieldOffset`，与 LLVM 主路径共用规则；最低成本是在这些分支对 `aligns.len != 0` 显式未支持 |
| `@typeInfo` 的 tuple 分支 | `Sema` 的 `.@"struct"` → `.tuple_type` 路径用 `Type.fromInterned(field_ty).abiAlignment(zcu)` 填 `StructField.alignment`，不是 `fieldAlignment` ⇒ 反射值与布局不一致（同一行对 struct 的 `align(N)` 也一样） | 统一走 `fieldAlignment`，或在注释里写明“aligned tuple 是内部类型，不进入 `@typeInfo`” |

**复现**：三条都要先构造内部 aligned tuple 才能触达，属代码走查结论；逐行定位见
`docs/discussions/2026-10-29-task-frame-alignment-and-tuple-align-review.md` §3.3/§3.4。

**修法纪律**：fail-fast 优先 —— 能让不支持的路径响亮拒绝，就不要让它按自然对齐静默算。

**验收**：`Type.zig`/`InternPool.zig`/`z_lowering.zig` 补 aligned tuple 的单测（`getTupleType` 的 all-`none` 归一化、hash/eql、extra 回读；`abiAlignment`/`structFieldOffset`/`abiSize` 在“声明 < 自然”“声明 > 自然”“零位字段在中间/末尾”三种形状下的期望值）；普通 tuple 的行为与字节不变。

**回归钉**：暂无（上述单测即钉子）。

**非目标**：把 tuple 的 declared align 变成 struct 字段 `align` 那样的可降语义（它是 floor，判词见 `closed-issues.md` 的「tuple 的 declared align 是下界」行）。

## 4. 术语收口：z-lowering 的标准编译器词汇（open，已裁定方向）

**状态**：open（2026-11-03 裁定；实现未开始）。目标：把 pass 的本地隐喻换成编译器／PL 的标准词，
一个概念一个词；**活代码、日志 key/token、门、测试名、活文档**全部收口。
`docs/sessions/**`、`docs/archive/**`、历史 `docs/discussions/**` 是 dated 记录，按
`conventions.md` §8 的 frozen-record 规则保留旧名，`--verify-sweep` 对这三处显式 `--except`；
除这三处外不允许旧名残留。每批动手前先读懂该词的代码与逻辑现状，改完读一遍新名字
（英文是否准确、优雅，是否和实际行为一致），不要机械替换，也不要做一半。

**裁定**

| 现名 | 所指 | 终名 | 依据／备注 |
|---|---|---|---|
| plant / planted | pass 插入的 `z_label`/`z_br`/`z_cond_br` | **insert / inserted**；谓词 **`isZInsertedTag`**；完整表述 “the lowering-inserted `z_label`/`z_br`/`z_cond_br`” | 编译器 pass 的标准动作是 insert（LLVM `IRBuilder` 的 insertion point），无源级拼写节点常称 synthesized；glossary 自己的定义已写“**插入**的”；旧 “planted mutation” 是已删除调试门的第二个所指，保留该隐喻没有收益 |
| drain | `@cancel` 时执行的 defer 体：Sema 按 `(func, owning zcall site)` 登记，pass 把它当 body 排序、splice 到该站点的 cancel arm | 概念 **cancel cleanup**，产物 **defer cleanup body** | 最近的 standard analogue 是 LLVM coroutine lowering 的 cleanup block（`coro.destroy` 的落点）；`z-spec.md` 用的是“取消回卷／子帧析构”，代码不应另造 drain；glossary 现在必须声明“不是排空队列”，正是借错域的迹象 |
| comp（glossary） | 含 `zcall` 的 zfn 形状 | **compositor** | `z-spec.md` §1.1 的正式词；`comp` 与到处出现的 `comp: *Compilation` 撞名，且是缩写 |
| wantsExpansionTag | 搜索是否要展开该 tag | **`needsExpansionTag`** | 拟人化的 wants 不是编译器术语；needs/requires 是标准用法 |
| isValueCarrier | 指令类型有 runtime bits，需要存储 | **`carriesValue`** | 函数实际就是 `hasRuntimeBits`；“carrier”是容器隐喻，且 Sema 的 `ies_carrier` 是另一个概念（error-union carrier） |
| emitYieldRejoin | resume 点把 yield 载荷复制进帧槽 | **`emitYieldResumeCopy`**；注释 “rejoin arm” → “resume copy arm” | “rejoin”与 CFG 的 join（glossary 的 join shape）撞名，且掩盖了函数实际只做 resume 值复制。glossary 的“重入（rejoin）”阶段还包含 child 指针重派生（`emitChildCall`），**不能只按函数名整体改**；该阶段英文另定（候选 “resume entry”），动手前先读全段逻辑 |
| mat（物化） | 跨挂起值物化的规划视角 | 写全 **materialize** | 代码本来就用 `materialize`/`rematerialization`；“mat”只是文档缩写，不是术语 |
| twin tails | yield/done 双尾 | **yield/done exit pair** | 拟物；“exit pair”直接说两个出口 |
| trunk | join 后的尾 | **tail** | 树／CFG 的标准词是 tail（或 merge point） |
| iron rule | 每条静态目标都走 `z_br`/`z_cond_br` 的不变量 | **invariant** | “iron rule”是口号，不是技术词 |
| mint | 创建句柄 | **create** | 仅 1 处注释，非术语 |
| residue / residual / leftover | lowering 后残留的 frontend z 指令 | 集合 = **frontend z tags**（`isZFrontendTag`）；实例 = **leftover z instruction** | 见下节；**不做一半**：日志 token、事件名、Check 成员、schema、门、测试、活文档一起改 |
| road | 控制流路径（done/cancel/error/out-of-range） | 注释统一 **path** | 同文件已经在用 path 表达同一概念（success path／return path／lowering path）；`z_lowering.zig` 59 处、`Sema.zig` 3 处，纯注释 |

**plant 的符号面**：`Air.isZPlantedTag` → **`isZInsertedTag`**（`Air.zig` 声明＋`hasZTag`＋
`Air/Legalize.zig`/`Air/Liveness.zig`/`Air/Liveness/Verify.zig`/`Air/print.zig`/`codegen/llvm.zig`/
`arch/*`/`z_lowering.zig` 的注释与测试名），`docs/glossary.md` 的 plant 行、
`docs/conventions.md` §8 的 `isZPlantedTag`/planted 行、`docs/closed-issues.md` 的 “planted tag” 行。
旧 “planted mutation” 只在冻结记录保留。

**residue 族的终态**（这一条按“全面清理”执行，不做一半）：

**回答“是否全面清理 residue/residual”**：是。活表面（代码标识符、注释、日志 token、事件名、
Check 成员、schema、门、测试、活文档）不再保留 `residue`/`residual`；只有 `conventions.md` §8
定义为 frozen 的 dated 记录例外——那是规则要求的保留，不算半成品。

- 静态集合（6 个 tag：`z_yield`/`z_call`/`z_spawn`/`z_resume`/`z_cancel`/`z_task`）：原名
  `isZResidueTag`，改为 **`Air.isZFrontendTag`**；doc 改成“frontend 发出的 z tag；lowered zfn body
  不得保留”。旧 doc 说“lowering has to expand”，但 `z_task` 由 emitter 重写、不是 expand，
  “frontend”才准确；`z_task` 仍在集合里，因为它同样是 frontend 发出的。
- 实例（body 里残留的那条）：**leftover z instruction**。
  `countResidualZInsts` → `countLeftoverZInsts`；`firstResidueTag` → `firstLeftoverTag`；
  `Failure.residue` → `Failure.leftover`；`residual_tag` → `leftover_tag`；
  `Failure.Internal.Check.residual_z_inst` → `leftover_z_inst`；
  token `lowered-residual-z-inst` → **`lowered-leftover-z-inst`**；
  日志事件 `residue:` → **`leftover:`**（字段名 `z_insts`/`failure_class`/`failure_detail` 保留）。
- 同步面：`Air.zig`、`Air/Legalize.zig`、`Air/Liveness.zig`、`Air/Liveness/Verify.zig`、
  `Air/print.zig`、`codegen/llvm.zig`（`failZResidue` → `failZLeftover`）、`arch/*` 的 unreachable
  注释、`Zcu/PerThread.zig`、`z_lowering.zig` 的全部注释与测试名、
  `tests/*.zig` 注释里的 residue/residual（含 dated conclusion 行）、
  `docs/failure-handling.md`（token、`residue:` 行、走查措辞）、`docs/glossary.md`、
  `docs/conventions.md` §8 的命名表与 §4.1 的 gate 举例、`docs/fork-divergence.md` 的符号名
  （行数另行测量），以及 **gate 名/脚本**：`work/gates.sh` 的 `z-residue` → **`z-leftover`**、
  `work/tools/gates/check-z-residue.sh` → **`check-z-leftover.sh`**（名字＋内部文案）、
  `work/tools/README.md` 门表、`check-reject-annotations.sh` 注释、
  `check-log-schema.py` 的 `FIELD_KEYS`（`"residue"` → `"leftover"`）与 token 注释、
  `docs/z-spec.md` 的 gate 路径引用（§5 的出厂判据）。
- 验收：`git grep -i 'residu'` 在活树上为空（冻结三处除外）；`--verify-sweep` 通过；
  failure schema 门、log-schema、teeth 全绿。
- 范围边界：上游无关的 “leftover” 用法（`Package/Fetch.zig`、`Sema/bitcast.zig`、`main.zig`、
  `translate_c.zig`）是别的概念，不要顺手扫。

**drain 的符号面**（改名时逐项点名，最后再读一遍语义）：

- ZIR：`z_defer_drain` → **`z_defer_cleanup`**（`lib/std/zig/Zir.zig` 的 tag 列表／Data／
  FieldEnum／formatter，`lib/std/zig/AstGen.zig` 的发射与 `unreachable`）；
  `zirZDeferDrain` → **`zirZDeferCleanup`**（`Sema.zig` 分发＋实现），
  `writeZDeferDrain` → **`writeZDeferCleanup`**（`print_zir.zig`）。
  `z_defer_drain` 是 enum 成员不是 `fn`/`const`，rename 工具对这些文件要 `--allow-undeclared`；
  ZIR dump 文本会变，缓存会失效，没有用户可见语言面。
- Zcu 表：`z_drain_ranges` → **`z_cleanup_ranges`**；`ZDrainKey`/`ZDrainRange` →
  **`ZCleanupKey`/`ZCleanupRange`**。
- pass：`DrainBody`/`DrainBodies` → **`CleanupBody`/`CleanupBodies`**；`FuncDrain` → **`FuncCleanup`**；
  `copyFuncDrains` → **`copyFuncCleanups`**；`BodyKind.drain_body` → **`cleanup_body`**；
  `drain_ordinal`/`drain_ranges`/`drain_owners`/`drain_bodies`/`drain_body_base` 等 → `cleanup_*`；
  `writeDrainBody`/`emitZDeferDrain`/`drainRangeOf` 等同族。
- 测试文件名（`git mv`，suite 按文件名发现，矩阵计数不变）：`tests/drain-cancel.zig`、
  `drain-labeled-switch.zig`、`drain-resume.zig`、`drain-spawn.zig`、`drain-task-query.zig`、
  `cancel-drain-two-sites.zig`；正文提到 drain 的 `cancel-scoped-defer.zig`、`zcall-pruned-callee.zig`
  只改正文，不改文件名。
- 活文档：`docs/glossary.md` 的 drain 行、`docs/conventions.md` 的命名示例（`z_defer_drain`）、
  `docs/fork-divergence.md` 的文字与逐文件读数（改名后行数会动，按测量刷新处理）。
  `docs/z-spec.md` 没有 “drain”，**不要**把该词引进 spec；spec 继续用“取消回卷／子帧析构”。

**其余小改的面**：`comp`→`compositor` 只动 glossary；`wantsExpansionTag` → `needsExpansionTag`
（`z_lowering.zig` 2 处 ＋ `docs/conventions.md` §8 的命名示例）；`isValueCarrier` 3 处；
`emitYieldRejoin` 的声明＋调用＋注释约 7 处；其余文字（`mat`/`twin tails`/`trunk`/`iron rule`/
`mint`）全是文档/注释。

**暂不动，等 §4.2 调研**：`survey`、`census`。**其余保留，不为了“标准化”而动**：`audit`、`plan`、
`drive`/`driver`、`slot`、`spill`、`frame`、`prologue`、`segment`、`body`、`arm`、`prong`、
`dispatch`、`decode`、`site`/`point`。理由：要么本身是标准词（spill/frame/prologue/arm/prong/
dispatch），要么是已由 glossary 钉住且无歧义的工程词（drive 是异步运行时标准用法）。

### 4.1 待调研：abstain

**现状**：`walkAbstainNote`（`z_lowering.zig`，`fn walkAbstainNote`）为 4 个 tag 写拒绝措辞：
`wasm_memory_size`、`work_group_id`、`work_group_size`、`work_item_id`；
`check-walk-lockstep.py` 的 `ACK_ABSTAIN` 说它们“upstream reads nothing; uncovered-safe”，
walk 的 else arm “refuses the function”；日志 `walk-abstain:`、`LocalDemote.walk_abstained`、
`docs/failure-handling.md` 的“走查 abstain”都用这个词。

**它是什么**：operand walk 对这 4 个 builtin 没有 arm；它们被**显式承认**，pass 拒绝一个使用
它们的 zfn body（pass 没有对应 lowering）。任何不在承认集合里的 tag 走到 else 是覆盖漂移
（内部失败），不是“abstain”。同一个词还出现在 rewrite 侧：`rewrite-abstain`（`z_lowering.zig`
的 rewrite 日志）和 `docs/failure-handling.md` 的 `rewrite-abstain`/`walk-abstain` 两条细节行；
统一时必须一起处理，否则又是一概念两词。

**候选**：

- **unsupported**：对 4 个 tag 最准确（用户写的就是一个“zfn body 不能用”的构造），编译器标准
  说法；与 `shape.instruction` 的拒绝语义一致。风险：else 还接未知 tag，那部分是“未处理/覆盖
  漂移”，不能也叫 unsupported。
- **declined**：与仓里 `decline*` 族一致（自检拒绝）；但 `decline*` 是编译器拒绝继续自检，
  不是“程序用了不支持的 builtin”，混用会把两个概念并成一个。
- **unhandled**：walk 没有 handler，标准；但听起来像遗漏，而这 4 个是刻意的、带门的集合。
- **unmodeled**：walk 不建模操作数，精确；但它同时拒绝整条指令，低估了语义。

**建议方向**（待拍板）：把两类拆开命名：

- 承认集合 = **unsupported tags**：`walkUnsupportedNote`、`ACK_UNSUPPORTED`、
  `walk-unsupported:`、`walk_unsupported`；doc 说“the walk does not support this tag in a zfn
  body; the set is acknowledged and gated”。
- 未写措辞的 tag = **coverage miss**（内部 abort），不再用 abstain。

**同步面**：`work/tools/gates/check-walk-lockstep.py`（`ACK_ABSTAIN`＋文案）、
`work/tools/gates/check-guard-coverage.sh`（`fn walkAbstainNote(` 的匹配）、
`work/tools/gates/check-log-schema.py`（`walk-abstain`/`rewrite-abstain` 两个 key）、
`work/tools/README.md` 的 `walk` 行、`docs/failure-handling.md` 的 4 处措辞（含 `rewrite-abstain`）、
`z_lowering.zig` 的 `Failure.Shape.instruction` doc、`walkAbstainNote`、`LocalDemote.walk_abstained`、
`walk-abstain`/`rewrite-abstain` 日志与注释。

动手前读 `skip_zero_ref` 门、`walkAbstainNote` 的 4 条措辞与 `failure-handling.md` 的对应行；
改后跑 `gates.sh --only walk,guard,log-schema` 并全量。

### 4.2 待调研：survey / census

**现状与区别**（两者不是同义词，用户的“很接近”是语域接近，不是所指相同）：

- **`Survey`**（`z_lowering.zig` 的 `const Survey`，约 176 处）：对 Sema 原始体的递归只读扫描，产出 body
  归属、挂起点、段号、drain 表；是**结构索引**。
- **`census`**（约 22 处）：`z-census:` 的 z 指令计数、frame-byte census、delivery tier census；
  是**数值 tally**。这个词还命名了只读仪器树：`work/tools/census/`（`census-frame-bytes.py` 等）
  以及 `docs/perf-baseline.md`/`work/tools/README.md` 的引用；若在 pass 里改成 `counts`，
  要么把仪器树一起改名（同一概念一个词），要么明确“仪器树沿用 profiler 语的 census”并把理由写进
  glossary；不能留下两个词指同一件事。

**是不是标准术语**：都不是 compiler/PL 的 term of art，都是普通英语的“清点”隐喻；“census”
在 profiler（heap census）里有使用，但不属于编译器 IR 的标准词汇。

**候选**：

- `Survey` → **`BodyIndex`**（结果）／`indexBodies`（动作），或 **`BodyScan`**。"Index"最准确：
  产出的是按 body/指令索引的表。改名面大（类型＋注释＋section banner＋glossary），除非确认
  读感明显更好，否则可以先保留。
- `census` → **`counts`**（`z-counts:`、`deliveryCounts`、"frame-byte counts"、"tier counts"）。
  面小、隐喻更少，优先做。

**建议**：先不与其他批混；`census→counts` 可单独一小批；`Survey` 需在读完 `Survey` 的字段与
section map 后再定（`BodyIndex` 是首选候选）。若 `Survey` 改名，`docs/port-checklist.md` 的
“survey 七处”与 `docs/perf-baseline.md` 的 `census` 引用同步；`work/tools/census/` 的去留
按上一条的“一个概念一个词”规则一并裁定。

**批次与顺序**（按内容命名，不设字母代号）：术语小改（glossary `comp`、`wants`、`carrier`、
`rejoin`、其余文字）→ plant → residue（全面）→ drain → road（纯注释）；abstain 与 survey/census
等调研/拍板后做。每批：先读代码与逻辑现状；用 `work/tools/rename-identifiers.py`；
`--verify-sweep` 带 frozen 三前缀；build；定向测试；收口跑全量矩阵＋`run-unit`＋`gates.sh`；
更新 §6 水线；commit＋push。

**完成判据**：活树 `git grep` 旧词为空（frozen 三处除外）；新名字在英文里读得通、与实际行为一致；
日志 token／事件名／schema／门／测试／活文档全部同步；glossary 与 failure-handling 已更新；
全量矩阵绿。

## 5. 复现命令

```bash
./work/run-tests.sh            # 正向全量（研发期用关键词过滤）
./work/run-reject.sh           # 拒绝全量（只跑这一套语料）
./work/gates.sh                # 结构门全跑（guard 覆盖、借用审计、锁步门…；需先有 reject transcript）
./work/gates.sh --only a,b     # 迭代期只跑点名的门（与全量同一命令行、同一缓存角色与证据位置；
                               #   全量留在收口，且抽样要能看见改动面）
./work/run-probe.sh            # 探针矩阵（triage，绿即毕业）
./work/run-bug.sh              # 缺陷池（现为空）
```

崩溃签名速查（当前应无输出）：

```bash
d=$(ls -td work/log/run-tests-* | head -1)
grep -m1 -oE 'z_lowering\.zig:[0-9]+|InternPool\.zig:[0-9]+|Sema\.zig:[0-9]+' "$d"/t_*.log
```

## 6. 当前水线（唯一基准）

指纹 `129e054f625e9a2ffa9ae66cd807414e3e1e5763ee3de88723e0068119ddf41a`
（`cat build/stage3/.source-stamp`；内容指纹，`LC_ALL=C`，跨机可比）。
最近一次验证（2026-11-03，Debug；`appendSwitchBr` 改名后的全量复核，覆盖 zfn 内
`@branchHint` 的全形状：`if`、多 item／range `switch`、11-case switch 的第二只 hint bag，
以及 `cold` 的块标记）：
**BUILD OK**；`./work/run-tests.sh` **630/630**、`./work/run-reject.sh` **81/81**、
`./work/gates.sh` **33/33 pass / 0 red / 0 skip**、`./work/run-unit.sh` **75/75**、`teeth` **30/30**、
`check-guard-coverage.sh` `guards=56 covered=41 gaps=0 pins=20`、`log-schema` **42 行 / 32 事件**、
`failure-origins` 6 helpers ＋ `spawnRefusal`、`walk-lockstep` `abstain=4`。

指纹与读数只代表**该次构建**；改动编译器源码后必须重建并重测（stale 守卫是权威判据），不拿旧指纹对账。
更早的水线与每轮的读数在 `git log -p -- docs/open-issues.md docs/zpass-open-issues.md` 里。
