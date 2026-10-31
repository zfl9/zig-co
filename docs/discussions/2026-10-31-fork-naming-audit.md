# fork 以来的命名复审：术语边界、残留旧词与矫枉过正

## 0. 范围与基线

- 基线：`43673ed7`（`refactor(z-lowering): apply the naming review follow-up`），工作树干净。
- 上游基线：`.git-upstream` 的 `0.15.2`（`e4cbd752`），即 `docs/fork-divergence.md` 记录的 pin。
- 范围：
  - 上游侵入面：`git --git-dir=.git-upstream --work-tree=. diff 0.15.2` 的 40 个代码文件；
  - 新增源码：`src/z_lowering.zig`、`lib/std/ztask.zig`；
  - z 相关的 Sema、Air、Zcu、InternPool、Type、AST/ZIR、LLVM 代码；
  - 活文档、reject 用例文件名、结构门与工具脚本。
- 方法：先按概念列出现有拼法，再用 `rg` 检查声明、字段、局部量与工具名；审查列出的“建议”只记录，不在本轮改源码。
- 判据：`docs/conventions.md` §8（名要副实、一个概念一个词、限定词只为消除歧义）以及上游同名邻居的既有写法。

## 1. 总判断

fork 的命名体系总体成立，且上一轮的两项纠偏（`mark*` → `decline*`、`suspend_sites` → `suspend_points`）已经把最危险的“动作说了、目的没说”和“同一挂起点的三套词”消掉。上游侵入面的 `airZ*` / `writeZ*` / `zirZ*` 同构、`isZ*` / `hasZ*` / `getZ*` / `recordZ*` 的动词前置、以及 `_ty` / `_ty_ref` / `_ref` / `_inst` / `_idx` 的后缀纪律，均未发现新的大面积破坏。

本轮剩下的问题不是“再换一套大词”，而是三类接缝：

1. **改名后的旧词还留在工具、测试名、局部量和注释里**，读起来仍像活约定；
2. **同一个词仍被不同层借用**（尤其是 `site`、`rank`、`owner`、`block_inst`）；
3. **个别名字是在上一轮“统一 arity”时被机械带过去的**，与实际断言不符。

因此本轮建议只做小批、可证明的收尾；不启动全仓同义词替换。

## 2. 已经成立、不要重新造的体系

以下边界经逐项复核，保留原样：

| 概念 | 采用 | 说明 |
|---|---|---|
| 识别期记录 / 运行期位置 | `site` / `suspend point` | `CallSite`、`SpawnSite`、`YieldSite` 是记录；运行期挂起位置不叫 site。 |
| 调用侧实参 / callee 侧形参 | `user_args: []CallArg` / `user_param_insts` | `CallArg.param_ty` 是 callee 声明的形参类型，不是实参自身的类型。 |
| 用户返回类型 / 机器返回 | `UserRet` / `DriveStatus` | `result_ty` 仍是结构体内由所有者限定角色的字段名。 |
| 识别期记录 / 解码结果 | `CallSite` / `DriveInputs`、`SpawnAdmission` | 类型是名词，`decode*` 是动词；不要回到 `DriveDecode` / `SpawnDecode`。 |
| drive 的执行侧 | `driver_pseudos` | spawn 是首驱，driver 覆盖 `z_spawn` / `z_resume` / `z_cancel`。 |
| 拒绝通道 | `decline*` | `declineAtWalkStep*`、`declineAtDriveStep`、`declineSelfCheck`、`declineFirstCause` 均已就位。 |
| 方言前缀 | `z_` / `Z` 只给方言、ABI、AIR tag 与阶段记录 | `z_lowering` 的输出 body 用 `lowered_body`，不再用 `z_main`。 |
| zcall 拼法 | `zcall`（源关键字/概念）/ `z_call`（ZIR/AIR tag） | 两者是不同层，保留区分；机械统一会破坏源码与 tag 的对应。 |
| `arity` | 只作为代码规则名 | `checkZCallArity` 保留；注释、测试名、用户文本用 `argument count` / `parameter count`。 |
| `seg` | segment 的允许缩写 | 帧槽组/段号语境保留；不要再造 `segment_of` 与 `seg_of` 两套。 |

## 3. 需要收尾的发现

### 3.1 工具与文件名仍在使用旧动词

**证据**

- `work/tools/gates/check-decline-marks.py`：
  - 文件名和门名仍是 `decline-marks`；
  - 常量名 `MARKERS`、docstring 里的 “marking helper”、输出 `decline marks`；
  - 实际检查对象已经是 `declineAt*` / `declineSelfCheck` / `declineFirstCause`。
- `work/tools/gates/sweep-gate-teeth.sh` 的注入标签仍是 `declmark`。
- `docs/conventions.md` 的工具表原有“拒绝步骤的日志与 mark 同源（…只能由 mark 助手写，助手必须 mark）”；本轮已把措辞改为 decline 记录，但路径与门名仍是旧名。
- `docs/failure-handling.md`、`work/tools/README.md` 仍沿用该门名与 “marking helper” 措辞。
- `src/z_lowering.zig` 的注释里仍有 “funnels below mark it”“needs the mark here”“the reason is the one marked”，以及 `scanMissedRefs` 的局部量 `marked`。

**判断**

这是上一轮 `mark*` → `decline*` 没有扫到的工具/注释接缝。它不是“另一个合理词”，而是旧实现的名字。门本身的行为正确，建议把门和文件一起改成描述其职责的名字：

- `check-decline-helpers.py`，门 `decline-helpers`；
- `MARKERS` → `DECLINE_HELPERS`；
- “marking helper” → “decline helper”或“recording helper”；
- `declmark` → `decline_helpers`（注入标签只用于测试输出，不与用户可见日志绑定）。

若想保留一个稳定门名，至少应把文件内的 `MARKERS` / “marking helper” 与 `conventions.md` 的旧句改掉，并在门名旁注明它检查的是 decline 记录；但这样仍会留下“mark”这个旧词，不推荐。

### 3.2 `rej-spawn-*` 的 arity 机械改名留下了错名与近名

**证据**

- `tests-reject/rej-spawn-plain-arg-count.zig` 的断言是 `@spawn target must be a zfn`，正文明确说“target 检查先于 argument-count 算术”；它**不测试**参数个数。这个名字是 `rej-spawn-plain-arity.zig` 机械改成 `...arg-count` 的结果。
- 同时存在：
  - `rej-spawn-arg-count.zig`（`@spawn` 本身 3/4 个 operand）；
  - `rej-spawn-args-count.zig`（第三个 operand 的 tuple 元素个数）。
  两个文件名只差一个 `s`，在矩阵输出和 grep 里很难读。

**建议**

- `rej-spawn-plain-arg-count.zig` → `rej-spawn-plain-many-params.zig`，与既有 `rej-zcall-plain-many-params.zig` 成对；它钉的是“普通函数先被认成非 zfn”，不是 count。
- 若要进一步消除近名：
  - `rej-spawn-arg-count.zig` → `rej-spawn-operand-count.zig`；
  - `rej-spawn-args-count.zig` → `rej-spawn-args-tuple-count.zig`。
  第二组是可选；即使保留，至少不要再用 `arg` / `args` 的单复数来承担区分。

### 3.3 局部量还在使用被收窄前的词

**证据（`src/z_lowering.zig`）**

- `checkPlan` 遍历 `plan.suspend_points` 时用 `|site, rank|`，错误串仍写 “continuation rank”；这里的概念已经是 `suspend point` 与 `suspend_ordinal`。
- 同一文件末尾遍历 `run.plan.suspend_points` 时用 `|owner|`，再把 `owner.toRef()` 当 drain key 的 `owner` 用；`owner` 在这里是 suspend point，不是容器。
- `resumePcRef(self, rank: u32)` 的 `rank` 也是 `suspend_ordinal`；`FrameLayout.group_rank` 是另一个概念，不能一起改。
- `valueContainerPtr`、`brNamesContainerLive`、`brNamesContainer`、`valueContainerStaysOnStack` 的参数仍叫 `block_inst`，而值容器现在包含 `loop` / `dbg_inline_block`；参数和 `for (value_containers) |block_inst|` 应叫 `container_inst`。`br.block_inst` 这个 AIR 字段名本身保留。
- `PlanTables` 的注释仍说 “Suspend sites”，`FrameSignature` 的 ICE 仍说 “call-site/yield point list”。

**判断**

这些是纯局部名/注释，不改行为；但它们是“一个概念一个词”的唯一剩余硬伤。建议与 §3.1 的门名一起做一次小批，不要扩散到 AIR 字段名 `br.block_inst`。

### 3.4 `checkZCallArity` 的计数参数名不符合后缀规则

**证据**

`src/Sema.zig`：

```zig
fn checkZCallArity(
    ...
    user_args: usize,
) CompileError!void
```

调用点传入的是 `total_args` / `args_len`，即计数，不是 `[]CallArg`；而 `user_args` 在仓库里已经专指调用侧实参记录。这个名字同时违反“一个概念一个词”和 `_count` 后缀规则。

**建议**

`user_args` → `user_arg_count`；`want` → `expected_user_arg_count`（或保留 `want`，但至少参数名必须表明它是数量）。这是纯局部改名，不影响诊断文本。

### 3.5 活文档的锚点与旧名

**证据（本轮已修正）**

- `docs/glossary.md`：
  - `suspend point` 的锚点原写 `Survey.YieldSite`，但 `YieldSite` 只登记 `z_yield`；已改为 `FlatPlan.suspend_points` / `OrderWalk.suspend_points`。
  - `mat` 的锚点原写 `Emitter.yield_slot`，实际字段已迁到 `PlanTables.yield_slot`；已改。
- `docs/open-issues.md` 的当前实现描述里原有旧名：
  - `CallSite.args`（现为 `CallSite.user_args`）；
  - `CallArg.ty`（现为 `param_ty`）；
  - `decline*` 被注成“标记”；
  - `zCallExpand`（现为 `expandZCall`）；
  - `Key.TupleType.aligns` 的拼写错误（现为 `Key.TypeTuple.aligns`）。
  这些已修正。`§7` 与 `§6.6.3` 的历史对照行仍保留 `CallSite.args` 作为 old side，用来解释改名，不当作活锚点。
- `docs/conventions.md` 的工具表原有 §3.1 的 “mark” 旧句，已改为 decline 记录；门名/路径的旧词见 §3.1。

`docs/archive/**`、`docs/sessions/**` 与 `docs/discussions/**` 中的旧名是 dated 记录，不追溯改写。

### 3.6 两个低置信度候选（先记录，不自动改）

- `src/codegen/llvm.zig` 的 `zPseudoResidue` 是一个返回错误的函数，名字只有名词，没有动作；读作“残留物”而不是“报告残留物”。若要统一函数动词，候选是 `failZPseudoResidue` / `reportZPseudoResidue`。但同一文件的 `currentBlockTerminated`、`fgIsUnused` 等裸命题名已被前一轮明确接受，不能因为“函数必须以动词开头”而全量加 `is`/`report`，所以这条需要单独判断。
- `decodeDriveChain` 解码的结果类型已经叫 `DriveInputs`，而 “drive chain” 未在 glossary 定义；如果保留这个名字，应在 glossary 定义 chain，否则候选 `decodeDriveInputs`。上一轮已决定保留 `decode*` 动词，本轮不把它当硬错误。

## 4. 矫枉过正的边界（本轮确认不应改）

| 看起来“不整齐” | 结论 | 理由 |
|---|---|---|
| `FrameLayout.appendChildSlot` 有 `Slot`，`appendPc` / `appendParam` / `appendSpill` 没有 | 保留 | `child` 单独出现时角色不明；`pc` / `param` / `spill` 在帧布局语境里已经是槽角色。为了对称给其它三个都加 `Slot` 只会增加噪音。 |
| `Key.TypeTuple.aligns`、`TupleTypeInit.field_aligns`、`FrameLayout.aligns` 三种拼法 | 保留 | 三者分别是 key 字段、构造入参、帧槽元数据；所有者已经限定角色。统一成 `field_aligns` 会把“tuple key”和“帧槽”混成同一个词，且会改到已有 API/测试。 |
| `currentBlockTerminated`、`fgIsUnused`、`wantsLiveness`、`failIfComptime` | 保留 | 主语不是方言概念；前一轮已把它们列为“裸名正确”的例子。谓词规则允许 `staysOnStack` / `readsStayInRun` 这类命题名。 |
| `ZTaskInfo` 与 `ZTaskTypes` 两个结构 | 保留 | `ZTaskTypes` 只做纯类型派生；`ZTaskInfo` 还携带 hook 与 spawn 返回类型。两者的角色不同，不是同一件事的两个拼法。 |
| `Air.ZSpawn` 与 `Zir.Inst.ZSpawn` 同名 | 保留 | 同名的是不同阶段的 spawn payload；两侧注释都明确说明“不同 stage 的 payload”，命名空间已提供限定。 |
| `checkZCallArity` 保留 `arity` | 保留 | `arity` 是 PL 标准术语且只用于规则名；用户文本与文件名已分层。 |
| `zcall` / `z_call` | 保留 | 前者是源级概念，后者是 ZIR/AIR tag；两者不是同一层的两个拼法。 |
| `sameBody`、`fits`、`mentions` 等裸谓词 | 保留 | 返回 bool 的局部/辅助谓词不必一律加 `is`；强制加会制造 `isSameBody` / `isFits` 这类更差的英文。 |

## 5. 建议的后续批次

如果要继续落地，建议按以下顺序，且仍然“同一批改完再跑矩阵”：

1. **工具/命名边界（低风险）**
   - `check-decline-marks.py` → `check-decline-helpers.py`，门 `decline-marks` → `decline-helpers`；
   - 同步 `work/gates.sh`、`sweep-gate-teeth.sh`、`work/tools/README.md`、`docs/conventions.md`、`docs/failure-handling.md`、`docs/open-issues.md`、`src/z_lowering.zig` 的门名注释。
2. **测试文件名（低风险）**
   - `rej-spawn-plain-arg-count.zig` → `rej-spawn-plain-many-params.zig`；
   - 如需消歧，再改 `rej-spawn-arg-count` / `rej-spawn-args-count` 为 `operand-count` / `args-tuple-count`，并同步所有引用。
3. **局部来源名（低风险，但需重编）**
   - `checkZCallArity.user_args` → `user_arg_count`；
   - `checkPlan` / `resumePcRef` 的 `site` / `rank` / `owner` 改为 `suspend_point` / `suspend_ordinal`；
   - `valueContainer*` 的 `block_inst` 局部量改为 `container_inst`；
   - 顺带清理 `mark` 注释与 `PlanTables` 的 “Suspend sites”。
4. **需要再判定的候选**
   - `zPseudoResidue` 的函数动词；
   - `decodeDriveChain` 是否补 glossary 的 “drive chain” 定义，或改 `decodeDriveInputs`。

不要在同一批里改上游已有词、公开 z 语法/ABI、`zcall`/`z_call` 区分，或把 `aligns` 家族强行统一；这些都属于上一轮已经确认过的“不要为了整齐而改”。

## 6. 结论

本轮没有发现新的不透明代号、自造缩写或成体系的大词；核心问题集中在“改名后的旧接口名”和“局部量的旧角色词”。`docs/conventions.md` §8.8–§8.10 已把这两轮 review 的复发模式和矫枉过正的边界写成检查表；源码与工具的实际改名留给下一批按上面的顺序执行。

## 7. 对齐记录（2026-10-31）

- **已同意，下一批执行**：
  - `check-decline-marks.py` → `check-decline-helpers.py`，门 `decline-marks` → `decline-helpers`；同步 `MARKERS`、docstring、teeth 注入标签、`work/gates.sh`、`work/tools/README.md`、`docs/failure-handling.md`、`docs/open-issues.md` 与 `z_lowering.zig` 注释。
  - `rej-spawn-plain-arg-count.zig` → `rej-spawn-plain-many-params.zig`。
  - `rej-spawn-arg-count.zig` → `rej-spawn-operand-count.zig`；`rej-spawn-args-count.zig` → `rej-spawn-args-tuple-count.zig`（消歧，不按单复数承担区分）。
  - 局部量收尾：`checkZCallArity.user_args` → `user_arg_count`；`checkPlan` / `resumePcRef` 的 `site` / `rank` / `owner` 改为 `suspend_point` / `suspend_ordinal`；`valueContainer*` 的 `block_inst` 改为 `container_inst`；`scanMissedRefs` 的 `marked` 改为 `missed_ref_flags` 一类描述；清理 `PlanTables` 的 “Suspend sites”、`FrameSignature` 的 “call-site/yield point list” 与 `z_lowering.zig` 里残留的 `mark` 注释。
  - `docs/conventions.md` 的工具表、`docs/glossary.md` 与 `docs/open-issues.md` 的当前描述随代码批同步；历史对照的 old side 保留。
- **待你定**：
  - `FrameLayout.appendChildSlot`：我的意见是**保留**。`FrameLayout` 只说明“方法属于帧布局”，不说明“append 的是 slot 还是 child frame/body”；`appendBodySlot` 已经表明 body/child 这类组名词需要 `Slot`，`appendPc`/`appendParam`/`appendSpill` 的宾语本身就是存储角色。若坚持家族一致，应该同时决定 `appendBodySlot` 去留，不要只回退 child。若你更看重“所有方法都不带 Slot”，可选 `appendBody`/`appendChild`，但我认为歧义会回来，不推荐。
  - `zPseudoResidue`：候选 `failZPseudoResidue`。它是返回 `CodegenFail` 的函数，名字现在只有名词；但同文件的裸命题名已明确保留，所以不把它当硬错误，单独决定。
  - `decodeDriveChain`：候选 `decodeDriveInputs`。`DriveInputs` 是它填充的记录，而 “drive chain” 未在 glossary 定义；如果不想再改已同意的 `decode*` 家族，就先在 glossary 定义 chain，否则建议改为 `decodeDriveInputs`。

### 7.1 对齐补充（2026-10-31）

- `Body` / `body_slot`：`body` 指 lowered zfn 的函数体，不是 `BodyId` 指向的嵌套 body；`body_slot` 是该函数体自己拥有的帧槽组（跨挂起仍需稳定身份的值），与 `params`（入参）、`spills`（跨段停车）、`child`（callee 帧）相对。名字在孤立看时有轻微歧义，但它是 spec/glossary 已定义的组名，且不是“body 里面的槽”。建议补一条 glossary/`FrameLayout` 说明，不在本轮改名。
- `FrameLayout` 的 `append*Slot` 家族：保留 `appendChildSlot` 的结论不变；是否把 `appendPc` / `appendParam` / `appendSpill` 一并补成 `*Slot` 仍待用户决定。若统一，应五个一起改，并同步 `conventions.md` §8.9 的例子；不能只回退 `appendChild`。
- `zPseudoResidue`：选 `failZPseudoResidue`，不用 `failIf*`。`Sema.failIfComptime*` 是“条件成立才失败”，而该函数被调用时已经由 `Air.isZResidueTag` 确认，属于无条件失败。
- `decodeDriveChain` → `decodeDriveInputs`，与它填充的 `DriveInputs` 对齐。
- `checkZCallArity` 的短名建议：`user_args` → `arg_count`，`declared` → `param_count`，`want` → `expected`；函数很短，不需要 `expected_user_arg_count` / `declared_param_count` 这种长名。

## 8. `pseudo` → `z_inst` 盘点（2026-10-31）

### 8.1 现状

`pseudo` 在仓库里不是一套词，而是三层不同用法：

- **上游/后端伪指令**：`src/arch/x86_64/**`、`src/arch/riscv64/**`、`src/arch/sparc64/**` 的 `pseudo_*` 是汇编/MIR 伪操作；`src/clang*`、`src/libs/mingw.zig` 的 `Pseudo` 是 C++/Windows 概念。这些不是 fork 的 z 指令，不能动。
- **fork 的 z AIR 指令**：`src/z_lowering.zig` 约 309 行出现 `pseudo`（`pseudo`、`pseudos`、`pseudo_payload`、`PseudoKind`、`PseudoLoc`、`PseudoTarget`、`driver_pseudos` 等）；`src/Sema.zig` 约 58 行（主要是 `z_call`/`z_spawn` 的局部量与 `pseudo_user_ret*`）；`src/Air.zig` 17 处注释加 `ZSpawn.call_pseudo`；`llvm.zig` 的 `zPseudoResidue`；`Air/*`、`Zcu/PerThread.zig`、工具、测试、活文档还有若干。
- **需要按实际角色改名的误名**：`PseudoLoc`/`locatePseudoBody` 实际也定位普通 `alloc`、inner `.call`、用户实参（spawn decode 的四处调用），不是只定位 z 伪指令；`PseudoTarget`/`pseudo_target` 是调用结果投递目标，也不是“伪指令目标”。

### 8.2 为什么不能全局替换

`z` 只说明方言，不说明“必须展开”。`z_label`/`z_br` 也是 z tag，但它们是 pass 留给 codegen 的 planted 指令，不是 residue。把所有 `pseudo` 换成 `z_inst` 会：

- 把 `PseudoLoc` 错改成 `ZInstLoc`，而它实际定位普通指令；
- 把 `PseudoTarget` 错改成 `ZInstTarget`，而它实际是 call result 的投递目标；
- 把 `isZResidueTag` 错并成 `isZTag`，后者会把 planted `z_label` 也当成 residue；
- 波及后端汇编伪指令和上游 C++ 概念。

### 8.3 建议映射

| 现状 | 含义 | 建议 |
|---|---|---|
| `pseudo` / `pseudo_payload` / `pseudos` | 具体 z AIR 指令 | `z_inst` / `z_inst_payload` / `z_insts` |
| `driver_pseudos` | driver 覆盖的 z_spawn/resume/cancel 数 | `driver_z_insts` |
| `PseudoKind` / `wantPseudoTag` | drive/spawn 两个展开族 | `ExpansionKind` / `wantsExpansionTag` |
| `PseudoLoc` / `locatePseudoBody` / `locatePseudoRec` | 任意 AIR 指令的 body 位置 | `InstLoc` / `locateInstBody` / `locateInstRec` |
| `PseudoTarget` / `pseudo_target` | 调用结果投递目标 | `CallResultTarget` / `call_result_target` |
| `call_pseudo` | `ZSpawn` 里的 z_call Ref | `z_call_ref`（不要用 `z_call_inst`，它是 Index） |
| `pseudo_user_ret*` | z_call 的 UserRet | `z_call_user_ret*` |
| `zPseudoResidue` | 未展开 z 指令的后端兜底 | `failZResidue`（`failIf*` 不合适，调用点已判定 residue） |
| `countResidualPseudos` | 数 residue tag | `countResidualZInsts` |
| `replacePseudoWithNoOp` | 把已展开的 z 指令改成 no-op | `replaceZInstWithNoOp` |
| `lowerTaskPseudo` | 改写 z_task | `lowerZTaskInst` |
| `pseudoReadsStayInRun` | z_call/@yield 结果的读取判据 | `zInstReadsStayInRun`（或保留到单独判定） |
| `tests/pseudo-slot-loop-carried.zig` | z 指令结果槽的 loop-carried 钉子 | `tests/z-inst-slot-loop-carried.zig` |
| `check-pseudo-residue.sh` / 门 `pseudo` | 残留 z 指令门 | `check-z-residue.sh` / 门 `z-residue` |

### 8.4 结论

- **可以引入 `z_inst` 作为“具体的 z AIR 指令”名词**；这比在所有地方继续用裸 `pseudo` 更贴近 fork 的方言命名。
- **不做全局 `pseudo` → `z_inst` 替换**：保留后端/上游汇编 pseudo；`PseudoLoc`/`PseudoTarget` 按角色改成 `InstLoc`/`CallResultTarget`；residue 继续用 `residue`，不要用 `z_inst` 覆盖 planted tag。
- 这是一次**词汇迁移**，不是当前 gate/test/local 清理的顺带项：它触及 `ZSpawn.call_pseudo`、日志 key（`pseudos=`/`pseudo=`/`pseudo residue`/carrier `kind=pseudo`）、gate 名和测试文件名，应单独成批并跑完整矩阵。

### 8.5 落地更新（2026-10-31）

- 第 1 批已提交 `8bb3c2a3`：decline gate、三个 spawn reject 测试名、`append*Slot` 全族、body-slot 术语、`checkZCallArity` 短名、`decodeDriveInputs`。
- 第 2 批按 §8.3 落地：`PseudoLoc` → `InstLoc`、`locatePseudoBody` → `locateInstBody`、`PseudoTarget` → `CallResultTarget`、`PseudoKind` → `ExpansionKind`、`call_pseudo` → `z_call_ref`、`zPseudoResidue` → `failZResidue`，以及 `pseudo` → `z_inst` 的具体指令/日志/工具链。`Air.isZResidueTag`、`z_label`/`z_br` 的 planted 区分和后端/上游汇编 pseudo 未动。
- 工具与测试名同步：`check-z-residue.sh` / 门 `z-residue`、`tests/z-inst-slot-loop-carried.zig`、carrier `kind=z_inst`。
- 第 2 批验证：build OK、单元 **72/72**、正例 **627/627**、拒降 **81/81**、形状 **156/156**、结构门 **32/32**。源指纹 `1c951480…`。
