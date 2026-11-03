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

**状态**：open（2026-10-29 派发形状审查；表内两项与 §1.1 都不影响正确性）。

审查结论：派发形状本身是对的（入口 = `load pc` + dense `switch`，无 `blockaddress`/`indirectbr`；
`zcall` 与 `@spawn` 首驱都是直接调用，同 module 内可被 LLVM 内联）。表内两项是同一份审查里
落在优化面的缺口，按修法风险从低到高排；§1.1 另列一项代码走查发现的冗余。

| 缺口 | 症状与机理 | 修法 | 验收 |
|---|---|---|---|
| 循环内挂起让 loop 多入口 | resume 的 switch case 直接跳进循环体，loop header 不再支配 latch ⇒ `print<loops>` 报不到 natural loop，`LoopInfo` 依赖的 LICM/unroll/vectorize/loop-idiom 都不作用于该循环。**只影响“多轮才挂起一次”的循环**：每轮都挂起的循环在单次 drive 内本来没有回边 | 先量：真实语料里有多少 zfn 循环是“多轮才挂起”；收益成立才设计 loop-aware lowering | 先出 `print<loops>` 统计读数，再谈实现 |
| hidden params 无 `noalias`/TBAA | task/frame/result 是 `*anyopaque`/`?*anyopaque`（align 1）且无 `noalias` ⇒ LLVM 不能证明 `zcall` 子调用不碰 caller frame 的其他槽，跨调用的帧槽 load 不能转发；`task.entry` 的 load 也不能在 resume 循环里 hoist | 先证别名契约再加：`@spawn` 的 result 指向 `task.state.done` **内部**，task 与 result 重叠 ⇒ 不能对两者都加 `noalias`；更稳的一步是把“entry 不可变”表达成 LLVM 可读的属性 | 跨 module、未内联的 `zcall` 上，caller store → callee → caller reload 的往返消失（探针形状见 `docs/discussions/2026-10-29-zfn-lowering-dispatch-and-optimization-review.md` §5.3） |

**复现**：`work/tools/gates/check-dispatch-shape.py`（派发形状）＋上表两处引用的探针形状。

**非目标**：帧版式 padding 重排（`docs/perf-baseline.md` 已论证收益 ≤4%）；头部大小随 `Result`/`ResumeArg` 增长（设计取舍）。

### 1.1 zcall 恢复点的 user args 重载（open，性能/ABI）

**状态**：open（2026-11-03 代码走查；不影响正确性，暂无探针）。

`emitChildCall` 在 continuation label 之后从 child frame 重新 load 每个 user arg，再交给
`appendChildCall`。参数实际不是靠 call 的 user args 传递：caller setup 已把参数写进
`child.params`，callee prologue 又把每个 user `.arg` 的 use 改成从 frame load。因此就 lowered
callee 的参数读取而言，这些 call args 是死的；重载不是参数传递。

重载仍存在，是因为 direct zcall 的 `.call` 按 callee 的完整函数类型构造（user params + hidden
triple）；resume 的 dispatch 边不支配 label 之前的 SSA args，只能用 child frame 里的同类型值填满
这些位置。

影响：每次进入这个 call site（首入和 resume）多 N 条 frame load；callee 被内联后 LLVM 可能 DCE，
不内联就是真实开销。候选修法：direct zcall 也走 hidden-triple-only 的 erased ABI（`emitDriveCall`
已如此），或证明 callee 不读这些位置后传 undef 或其它不依赖 frame load 的值。前者是 ABI 改动，
后者是跨函数不变量；两者都不与命名清理混做。

**验收**：resume 后不再为每个 user arg 发 frame load，或给出必须保留的判词；若改 ABI，补一个
resume 后参数位置的形状钉与性能读数。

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

**状态**：open。剩余五项：road（纯注释）、`expand` 的 glossary 措辞、§4.1 的 abstain、
§4.2 的 survey/census、§4.4 的 cleanup 指令名。已完工批次与保留项的判词见 `closed-issues.md` 的
术语收口行。目标：把 pass 的本地隐喻换成编译器／PL 的标准词，
一个概念一个词；**活代码、日志 key/token、门、测试名、活文档**全部收口。
`docs/sessions/**`、历史 `docs/discussions/**` 是 dated 记录，按
`conventions.md` §8 的 frozen-record 规则保留旧名，`--verify-sweep` 对这两处显式 `--except`；
除这两处外不允许旧名残留。每批动手前先读懂该词的代码与逻辑现状，改完读一遍新名字
（英文是否准确、优雅，是否和实际行为一致），不要机械替换，也不要做一半。

**剩余批次**

| 项 | 内容 | 状态 |
|---|---|---|
| road | 控制流路径（done/cancel/error/out-of-range）→ 注释统一 **path** | 待施工 |
| expand | 只修 glossary 的“待展开的五个”措辞，不做批量改名 | 待施工 |
| abstain | §4.1 | 待拍板 |
| survey / census | §4.2 | 待拍板 |
| cleanup 指令名 | §4.4：保留 `z_defer_cleanup` vs 统一 `z_cancel_cleanup`/`z_cleanup` | 待拍板 |

`road` 的面：`z_lowering.zig` 47 处、`Sema.zig` 3 处，另有 `Compilation.zig`、`codegen/llvm.zig`、
`lib/std/ztask.zig` 的零散命中；纯注释，不混提交。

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
  归属、挂起点、段号、cleanup 表；是**结构索引**。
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

### 4.3 `expand` 的 glossary 措辞（待施工）

`expand` 不是 `lower` 的同义词，至少四类：

- **lowering**：整个 z lowering pass；`lowerFnBody`/`lowerZFnBody`/`lowered` 等；
- **expansion**：lowering 的子阶段，把一个 z 指令展开成普通 AIR / driver 序列；
  `expandDrive`、`expandResumeOne`、`expandCancelOne`、`expandSpawn`、`expandSpawnOne`、
  `ExpansionKind`、`needsExpansionTag`、`isSpawnExpansionInst`；
- **Sema 的 `expandZCall`**：前端把 `zcall` 语法展开成 inner call + z_call 包装；
- **Legalize/upstream 的 `expand_*`**：与 z 无关，不动。

`needsExpansionTag` 只覆盖 drive/spawn 子阶段：`.drive` → `z_resume`/`z_cancel`，`.spawn` →
`z_spawn`；`z_yield`/`z_call` 由 emitter 处理，`z_task` 由 `lowerZTaskInst` 重写。把它改成
`needsLoweringTag` 会变成错误的全集谓词，所以不改。

需要修的是 glossary 的“待展开的五个”：应写成“pass 降低五个 frontend z instructions；其中
drive/spawn 走 expansion 子阶段，yield/call 走 emitter，z_task 由 `lowerZTaskInst` 重写”。除此之外不做
`expand` 的批量改名。

### 4.4 `cancel cleanup` 的指令名（待拍板）

**状态**：open（2026-11-03 语义审查；只涉及命名，不改行为）。待拍板的问题：ZIR tag 及同族标识符
是否由 `z_defer_cleanup` 统一改成 `z_cancel_cleanup`，或省略 cancel 改成 `z_cleanup`。
**未拍板前不动任何标识符**；本项只登记语义事实、候选与建议。

**现状（按角色分层，不是多套拼法）**

| 层 | 名字 | 回答的问题 |
|---|---|---|
| 行为/概念 | cancel cleanup | 何时/为何跑（`docs/glossary.md`、`tests/cancel-cleanup-*.zig`） |
| ZIR 指令 | `z_defer_cleanup` / `emitZDeferCleanup` / `zirZDeferCleanup` / `writeZDeferCleanup` | 携带什么：live plain defers 的克隆体 |
| Zcu 表 | `z_cleanup_ranges` / `ZCleanupKey` / `ZCleanupRange` | cleanup body 的 `air_extra` range |
| pass | `CleanupBody` / `CleanupBodies` / `FuncCleanup` / `BodyKind.cleanup_body` / `cleanup_*` | body 的产物类别 |

`docs/glossary.md` 已把概念定为 **cancel cleanup**、把产物定为 **defer cleanup body**；ZIR tag 与
`.@"defer"` 共享 `{index, len}` body-range 布局。

**语义事实**

- `emitZDeferCleanup` 在**每个有 live plain defer 的 `zcall` 站**发出（errdefer 排除，用
  `genDefers(..., .normal_only)`）；它克隆的是该点作用域栈上的普通 defer。
- 执行位置是 `emitCancelGuard` 的 `zcall` 续点，不是 `yield` 点，也不是 `@cancel` 站：
  `z_cancel` 在取消者 frame，cleanup 在被取消任务的 zcall 站。
- 判据是 sticky 的 `task.canceling`，不是“这次 drive 由 `@cancel` 发起”。标志置位后，后续由
  `@resume` 发起的 drive 只要走到下一个 zcall 续点也会执行 cleanup；drive 收尾把 `.done` 翻译成
  `.canceled`。因此“正常 resume 永远不触发”只对从未被 cancel 请求过的 task 成立。
- AstGen 不知道未来是否 cancel，有 live plain defer 就发；只有执行是条件性的。AstGen/Sema/print
  需要的是 payload 是什么，触发条件是 guard 的事。

**候选与判词**

| 候选 | 判词 |
|---|---|
| 保留 `z_defer_cleanup`（建议） | tag 按 payload 命名：`defer` 说明克隆来源，`cleanup` 说明用途；与 `.@"defer"` 的布局关系一眼可见。触发面由 `emitCancelGuard` 和 doc 承担。不需要改任何标识符 |
| `z_cancel_cleanup` | 按触发面命名。风险：读成 `z_cancel`/`@cancel` 的附属物（实际在 zcall 站，跨 frame）；不说明 body 是 defer；英文可读成“取消 cleanup”。要成体系需把 Zcu/pass/日志一并改成 `CancelCleanup*`，并处理 `order-walk-cleanup` 这类不含 cancel 的 token |
| `z_cleanup` | 更差：在全局 ZIR tag 枚举里是裸上位词，丢掉“live plain defers 克隆”这个事实；与 error/temporary/arena cleanup 等通用词冲突；未来出现第二种 cleanup 就要再改名；测试仍需 `cancel-cleanup-*`，并不能真正统一 |

**建议**：保留 `z_defer_cleanup`，不改 Zcu/pass 的裸 `cleanup`（它们的上下文已由模块/doc 限定）；
只补两处 doc，把分层钉死：

- `lib/std/zig/Zir.zig` 的 `z_defer_cleanup` doc：写明它在每个有 live plain defer 的 zcall 站发出，
  执行由续点的 `task.canceling` 门控，不由发起 drive 的原语决定。
- `docs/glossary.md` 的 cancel cleanup 行：写明 ZIR tag 按 payload 命名（defer clone），cancel 是
  消费者/触发面；`z_cleanup_ranges`/`CleanupBody` 是产物类别。

排序：`z_defer_cleanup`（现状）> `z_cancel_cleanup` > `z_cleanup`。

**若拍板统一**：先定案是 `cancel_cleanup` 还是 `cleanup`，再列概念表；用
`work/tools/rename-identifiers.py` 改 ZIR 族（`AstGen.zig`、`Zir.zig`、`Sema.zig`、`print_zir.zig`）、
Zcu 族、pass 族、`docs/conventions.md` §8.11 的 canonical tag 顺序、glossary、日志/schema/门与
`--verify-sweep`；`tests/cancel-cleanup-*` 是行为名，不随标识符机械改。改完按 §4 的批次纪律跑
build、定向测试、全量矩阵＋`run-unit`＋`gates.sh` 并更新 §6 水线。

**批次与顺序**：road → expand glossary；abstain、survey/census 与 §4.4 等拍板后做。新项与 road 不混提交；
施工顺序按用户指定。每批：先读代码与逻辑现状；用 `work/tools/rename-identifiers.py`；
`--verify-sweep` 带 frozen 两前缀；build；定向测试；收口跑全量矩阵＋`run-unit`＋`gates.sh`；
更新 §6 水线；commit＋push。

**完成判据**：活树 `git grep` 旧词为空（frozen 两处除外）；新名字在英文里读得通、与实际行为一致；
日志 token／事件名／schema／门／测试／活文档全部同步；glossary 与 failure-handling 已更新；
全量矩阵绿。road 批另需 `git grep -nE '\broad\b'` 在活表面为空（`lib/libc`、`src/libs/musl.zig`
等上游命中不在此列）。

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

指纹 `d1eab069cdb77cd2870e8e572a2e6dd3ae6c3e3aeaecc532f31633cba0108b0b`
（`cat build/stage3/.source-stamp`；内容指纹，`LC_ALL=C`，跨机可比）。
本指纹上的定向验证（2026-11-03，Debug）：**BUILD OK**；`./work/run-unit.sh` **75/75**；
`./work/run-tests.sh cleanup cancel defer` **45/45**；
`./work/gates.sh --only zir-lockstep,log-schema,failure-origins,glossary,walk,air-data,annot,dup,z-unlowered,work-tree,source-doc-refs,teeth`
**12/12 pass / 0 red / 0 skip**（filtered=21，其余门未跑）。

**全量矩阵未在本指纹上重跑**：本轮术语收口批次只做定向验证，更早的全量读数属于更早的指纹，不能
当成本指纹的水线。下次收口必须在本指纹（或其继任）上跑全量 `./work/run-tests.sh`、
`./work/run-reject.sh`、`./work/run-unit.sh`、`./work/gates.sh` 后再报水线，并替换本节读数；
未跑的模式（`-OReleaseFast`／`-OReleaseSmall`）不隐含通过。

指纹与读数只代表**该次构建**；改动编译器源码后必须重建并重测（stale 守卫是权威判据），不拿旧指纹对账。
更早的水线与每轮的读数在 `git log -p -- docs/open-issues.md docs/zpass-open-issues.md` 里。
