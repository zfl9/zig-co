# z_lowering 命名审查（第二轮）：mark/decode 与改名后的接缝

> **落档（2026-10-31）**：只读审查。**未改任何源码、测试或构建配置**；本文只新增此档。
> **性质**：参考记录，不作判据。可执行项若要转正，按 `docs/README.md` 的层级只改
> `docs/open-issues.md`；语义/契约以 `docs/z-spec.md` 为准。
> **基线**：仓 HEAD `df0c03f82052`；审查时工作树已有 23 项未提交改动（其中包含
> `src/z_lowering.zig`），本文行号只对该工作树快照有效。`src/z_lowering.zig` 的 sha256 为
> `d06465dc22f4a445701e20c0bf6453ab08addc97f8c00ec3bb1935dccd370f81`，`wc -l` 为 **11483**。
> 落档后工作树与 HEAD 已继续前进；下文行号是**审查快照**，不是当前树，动手前用函数名 grep
> 定位，不要按行号直接改。
> 第一轮审查见 `docs/discussions/2026-10-28-zlower-naming-review.md`。
> **取证说明**：文中引用旧名时保留原文；不引入新的字母＋序号标签。本文使用“上一期 / 本期”
> 指两次审查，不把它们当作代码或阶段代号。
> **对齐更新（2026-10-31）**：本文已并入与用户的认知对齐结论；与初次审查口述不同处，
> 以本版为准。对齐只改此档，未动代码。
> **失效项（2026-10-31，诊断分族之后）**：本文关于 `Survey.Reason.fits_*` 的条目（§4 表、
> §6 的"会动日志/诊断 key 的改名"、§7 待办清单、§8 结论、§9 已同意表）**不再可执行**：那五个
> 成员已随 survey 自审分族迁出 `Reason`，现名为 `Survey.Audit.air_table_*`（外加
> `yield_table`），并且 `fits` 只剩内部谓词一处用法——"失败原因用成功谓词的名字"这个批评因此
> 消解于改名之外的结构调整。其余条目不受影响。
> **落地更新（2026-10-31）**：§2/§3/§4/§5/§6 的“改为/候选”列已经落地；活代码与活文档使用新名，
> 本文表格里的“现名/原指控”保留为审查快照，不再指向活代码。边界词按 §6.6 分层：`checkZCallArity`
> 保留，注释、skip key、测试文件名与用户报文改用 `argument count`；含 `arity` 的五个 reject 用例
> 都改成了 `*-arg-count.zig`（不止 §8 列出的两例）。`Survey.Reason.fits_*` 仍按上面的失效说明处理。

---

## 0. 范围与方法

- 对象：`src/z_lowering.zig`（z 方言 lowering pass，单文件闭环）。
- 范围：声明面、字段、枚举变体、常量，以及高频局部名家族；不逐条点评 `i`/`j`/`k`。
  本轮特别关注：
  1. 最近改动引入或放大的名字：`mark*`、`decode*`、`zero_width_*`、`paramNeedsSlot`、
     `singleValueRef`、`FrameSignature` 等；
  2. 上一期改名后留下的接缝：`suspend_sites` / `suspend_points`、`unreported_ref` /
     `missed_ref`、`user_args` 的多种载荷；
  3. 近名异义：`planBuild` / `buildPlan`、`lowerBody` / `lowerFnBody`、
     `driveStatusTy` / `driveStatusTyOf` 等。
- 方法：通读全文，回溯每个可疑名到实际载荷（`Air.Inst.Index`、`Air.Inst.Ref`、`Type`、
  `u32` label、`u32` slot、`usize` offset），并对照：
  `docs/conventions.md` §8、`docs/glossary.md`、上一期审查、`Air.zig` / `Zcu.zig` / `Sema.zig`
  的现有术语。
- 本轮**不做**：不改代码、不改测试、不改 `open-issues.md`、不改 spec、不提交 commit。

### 复现基线

```sh
git rev-parse HEAD
# df0c03f82052
sha256sum src/z_lowering.zig
# d06465dc22f4a445701e20c0bf6453ab08addc97f8c00ec3bb1935dccd370f81
wc -l src/z_lowering.zig
# 11483
git status --porcelain=v1 | wc -l
# 23（审查时工作树不干净，包含本文之外的未提交改动）
```

---

## 1. 总判断

这个 pass 在“机制/局部”层的命名仍然扎实：`BodyRef` / `BodyCursor`、`StoreByDef` /
`LoadsByUser`、`FrameLayout`、`TaskHead.resolve`、`emit*` / `append*` / `write*` 的分工都清楚。
上一期的主线成果也已落地：`station` 退役、`recall` 消失、`value_blocks` → `value_containers`、
`BodyKind` 合并、`_ty_ref` / `_inst` 大体统一、`setOnce` / `replacePseudoWithNoOp` 等。

本轮的问题集中在三类：

1. **同词异载**：`user_args`、`site`、`decode`、`mark`、`seg`；
2. **近名异义**：`planBuild` / `buildPlan`、`lowerBody` / `lowerFnBody`、
   `driveStatusTy` / `driveStatusTyOf`；
3. **族内后缀不成体系**：`mark*`、`decode*`、`suspend_*`、`missed/unreported`。

最值得先处理的五处：

1. `suspend_sites` / `suspend_points` / `Survey.yields` 三套词统一为 **suspend point**；
2. `user_args` 只留给 `[]CallArg`，callee 侧改成 `user_param_insts`，`CallArg.ty` 改 `param_ty`；
3. `planBuild` → `buildFlatPlan`，消除与 `buildPlan` 的词序反转；
4. `isSpawnExpansionTag` → `isSpawnExpansionInst`（它接收 instruction，不是 tag）；
5. `mark*` 族改为 `decline*`（把“拒降记录”的目的写进名字）；`markVerify` / `VerifyKind` →
   `declineSelfCheck` / `SelfCheck.Kind`。

---

## 2. `mark*`：动作清楚，但目的没有进入名字

**结论：已对齐，直接改 `decline*`。`decline` 不是新词：`conventions.md` §8.4 早就把
`decline*` 定义为“记录拒降理由”（例子就是 `declineStep` / `declineMark`），
`failure-handling.md`、`decline step=` 日志和 `check-decline-marks.py` 也都在用这个词。
这次只是把代码里的 `mark*` 拉回既有规范，不是另造术语。**

先确认事实：本文件的 `mark*` 都与 decline/诊断有关：

- `markWalkStep*` / `markDriveStep` / `markDriveSkip` 写 `DeclineReason.body_walk` /
  `drive_step`，并写 `decline step=` 日志；
- `markVerify` 写 `DeclineReason.self_check`；
- `markWalkUnsupported` 写 `DeclineReason.operand_walk`；
- `Survey.markShape` / `markAudit` 只写 Survey 的 first-failure 状态（`reason` / `audit` +
  `complete=false`），最终经 `survey_reason` / `self_check.plan` 进入 decline。

没有 `mark*` 是“标记任意元数据”的。问题不在 `mark` 的英文，而在于**族名只叙述动作，
不叙述对象/目的**。`markLive` / `markReachable` 还能从宾语看出目的；`markWalkStep` 的宾语是
“walk step”，读者不知道 mark 它是为了拒绝、为了日志，还是为了覆盖。`check-decline-marks.py`
的文档能补充这个信息，但名字本身补不了。

采用 `decline*`，与 `DeclineReason`、`decline step=`、`check-decline-marks.py`、
`conventions.md` §8.4 的 `decline*` 收敛到同一个词。`record*` 不再作为备选；
`decline` 在本仓库已经是稳定术语，不需要再引入第二个动词。

| 现名 | 改为 | 说明 |
|---|---|---|
| `markWalkStep`（168） | `declineAtWalkStep` | 在 body-walk step 记录拒降 |
| `markWalkStepDetail`（176） | `declineAtWalkStepWithFields` | `Detail` 改为说清“字段” |
| `markWalkStepTag`（188） | `declineAtWalkStepWithTag` | 与 WithFields 成对 |
| `markDriveStep`（196） | `declineAtDriveStep` | drive 步骤拒降 |
| `markDriveSkip`（208） | `declineAtDriveSkip` | drive-skip 特例 |
| `markVerify`（223） | `declineSelfCheck` | 对应 `DeclineReason.self_check` |
| `markWalkUnsupported`（239） | `declineOperandWalk` | 对应 `operand_walk`，不是 step |
| `declineMark`（215） | `declineFirstCause` | first cause sticky，语义入名 |
| `Survey.markShape`（3754） | `Survey.declineShape` | 只置 Survey 状态，不写日志 |
| `Survey.markAudit`（3760） | `Survey.declineAudit` | 同上 |
| `Emitter.declineStep`（8495） | 删除 | 直接调用 `declineAtWalkStep` |
| `Emitter.declineStepTag`（8502） | 删除 | 直接调用 `declineAtWalkStepWithTag` |

三者职责不同，名字也应不同：`declineFirstCause` 是 primitive（只在 `.none` 时写入，保持
first-cause sticky）；`declineAt*` 是 step helper（写日志 + 记录）；
`Survey.declineShape` / `declineAudit` 只把 Survey 标成不完整，不写日志。

如果只想最小 churn，保留 `mark` 也可以，但必须在 §8.4 写死：“`mark*` 只用于软拒漏斗，
且必须写 decline 记录。”不过本条已经对齐为直接改 `decline*`，不再走这个折中。

`markWalkStep` 的注释现在写“marking helpers”；改成 `decline*` 族后，注释也应写成
“`declineAt*` helpers”，否则函数名和注释仍停在旧词上。`failure-handling.md` 里
“多数站点经 `mark*Step*` 助手写”这句话也要跟着改成 `declineAt*`。

**落地注意**：`decline step=` 日志格式和 step 字符串是接口，不要和函数改名一起动。
`work/tools/gates/check-decline-marks.py` 的 `MARKERS` 按函数名列出允许写日志的 helper，
改名时必须同步；`declineMark(` 也是它检查的字符串，改成 `declineFirstCause(` 后，gate 的
检查条件也要同步。

---

## 3. `decodeXxx`：是行业词，动词可留，名词类型要改

**结论：`decode` 不是自造行话；保留 `decodeCallSite`、`decodeDriveChain`、`SpawnSite.decode`
是合理的。但 `DriveDecode`、`SpawnDecode` 这种“动词作名词”的类型名不合格。**

`decode` 在编译器/体系结构领域是标准术语：instruction decode、bytecode decoder、DWARF decode、
LLVM MC 的 Decoder 都是这个用法。本文件里 `air_extra` 是 packed word array，各 tag 有自己的载荷
布局，`decodeCallSite` / `decodeDriveChain` / `SpawnSite.decode` 做的正是“按 tag 解包成 typed
record 并校验”。它比 `read`（会与 `tagOf` / `dataOf` 的 raw read 混）、`parse`（暗示文本）、
`resolve`（已被 `TaskHead.resolve` / `resolveIesUnion` 占用）更准确。

但有三处不整齐：

| 现名 | 问题 | 候选 |
|---|---|---|
| `decodeCallSite` → `CallSite` | 结果类型是名词，最干净 | 保留 |
| `decodeDriveChain` → `DriveDecode` | `DriveDecode` 是动词作名词；`decode.task_ref` 读起来像“decode 的 task_ref” | `DriveInputs`（首选；`DriveFacts` 次选；`DriveChain` 不推荐，见下） |
| `SpawnSite.decode` → `SpawnDecode` | 同上；且与 `SpawnOutcome` 并列时层级不清 | `SpawnAdmission`（已对齐） |
| 变量 `decode` | 与类型同名，`emitDriveSequence(..., decode)` 读起来别扭 | `drive` / `inputs` / `admission` |

`ChildFrameLookup` 是正面例子：名词、说明查到了什么，应该成为这一族的模板。

**关于 `DriveChain`**：整齐不等于让类型名复刻函数名。`decodeDriveChain` 的结果不是一条
chain，而是 `emitDriveSequence` 消费的字段袋；`DriveChain` 会另造一个“链”名词，和
`drive chain` 的语义重叠。`ChildFrameLookup` 的先例说明：`resolveChildFrameType` 返回
`ChildFrameLookup`，类型名命名“查到了什么”，不是动词。`DriveInputs` 更准确，也不会引入
第二套“chain”表述。

建议在 `docs/glossary.md` 增加一行：

> **decode**：把 pseudo-instruction 的 packed payload（`air_extra`）按 tag 解包成 typed record；
> 不向当前 body append，但可能触发 callee 分析（`ensureFuncBodyUpToDate`）。不是字节码解码器。

最后一句很重要：`decodeCallSite` / `SpawnSite.decode` 并不是纯读，它们会
`ensureFuncBodyUpToDate`。名字可以保留，但契约要写清“当前 body 只读；可能确保 callee 已分析”。

---

## 4. 优先落地的发现

| 名称 / 位置 | 现状与问题 | 建议 |
|---|---|---|
| `FlatPlan.suspend_sites`（6208） vs `OrderWalk.suspend_points`（6456） vs `Survey.yields`（3681） | 同一个“挂起点”三种词。`site` 在 `conventions.md` §8.1 已收窄为“识别期记录”，而 `suspend_sites` 是挂起点**指令表**，不是记录；`pcSlotType(site_count)`（1252）和 `planBuild` 注释里的 “site ranks” 也是旧词 | 统一 `suspend_points`；`Survey.yields` → `yield_sites`（它装的是 `YieldSite`）；`site_count` → `suspend_point_count`；`resume_rank` 局部名 → `suspend_ordinal`；注释/错误串里的 “suspend site” → “suspend point” |
| `unreported_ref`（6238）/ `scanUnreportedRefs`（7465） vs `missed_ref`（146）/ `reportMissedRef`（7447） | 同一个“walk 漏报引用”两种词 | 统一为 `missed_refs` + `scanMissedRefs`（保留 `reportMissedRef`），或统一为 `unreported_*`；`unreported_ref` 是 `[]bool`，建议用复数 |
| `user_args`：`CallSite` / `SpawnSite` 是 `[]CallArg`（2354 / 5201）；`BodyParams` 是 `[]Air.Inst.Index`（10983）；`SpawnSite.decode` 局部是 `[]Ref`（5239）；`SlotLayout.init` 参数是 `[]Index`（10184） | 一个词三种载荷。调用侧实参与 callee 侧 `.arg` 序列不是同一层；上一期“统一 `user_args`”在这里被过度应用 | `BodyParams.user_args` → `user_param_insts`；`SlotLayout.init` 参数同名；`SpawnSite.decode` 局部 → `user_arg_refs`；`user_args` 只留给 `[]CallArg`。同时 `CallArg.ty` → `param_ty`（它装的是 callee 声明的参数类型，不是实参自身类型） |
| `planBuild`（7695） vs `buildPlan`（9672）；`planWalk`（9833）、`planTables`（10125） | `buildPlan` 调用 `planBuild`，词序相反、层级相反；`planWalk` / `planTables` 也是名词在前，与全文件 verb-first 的动作名不一致 | `planBuild` → `buildFlatPlan`（它返回 `FlatPlan`）；`planWalk` → `buildOrderWalk`；`planTables` → `buildPlanTables`；`buildPlan` 保留为总入口 |
| `lowerBody`（9554） vs `lowerFnBody`（1685） | `lowerFnBody` 是公共 API，输入普通 fn 和 zfn：先展开两类 body 里的 spawn/resume/cancel 伪指令，第二道才只对 zfn 做 frame 生成与 lowering。内部 `lowerBody` 只处理 zfn，名字分不出这层 | 保留 `lowerFnBody`；`lowerBody` → `lowerZFnBody` |
| `isSpawnExpansionTag`（5845） | 名字说 tag，实际参数是 `inst: Air.Inst.Index`，还读 `dataOf` 判断 `.block` 类型；`_tag` 在本项目是硬后缀契约 | `isSpawnExpansionInst` |
| `markVerify`（223）/ `VerifyKind`（144） | 记录的是 `self_check`；与 `conventions.md` §8.4 “`verify*` 不再开新名字”冲突；`markVerify` 是活的新 helper | 按 §2 的 `decline*` 族：`declineSelfCheck`；`VerifyKind` → `SelfCheck.Kind`；`SelfCheck.verify` → `.emitted_body`；日志 token `emit-verify-*` 不要动，teeth gate 按它钉 |
| `Survey.Reason.fits_*`（3696）**（已失效，见档头）** | 失败原因用了“成功谓词”的名字：`if (!fits(...)) self.mark(.fits_block)` 读起来像“block 适配成功”；`fits` 是 guard，`Reason` 应装失败 | ~~`block_overflow` / `cond_overflow` / `try_overflow` / `try_ptr_overflow` / `inline_overflow`；`nest_depth` 可改 `nest_too_deep`~~ → 成员已迁入 `Survey.Audit.air_table_*`／`yield_table`，`Reason` 只剩 `nest_depth` |

---

## 5. 随后落地的准确性/一致性项

| 名称 / 位置 | 问题 | 建议 |
|---|---|---|
| `EntryDispatch.pc_inst`（1653） | 它是 `appendLoad` 的 **pc 值**，不是 pc 槽；和 `FrameAccess.pc_ptr_inst` 极易混 | `pc_load_inst` / `pc_value_inst` |
| `caseExtraItems`（6058） | 返回的是 `Air.SwitchBr.Case` 的 header 字段（`items_len` / `ranges_len` / `body_len`），不是 case 的 items；调用点 `const case_items` 同样误导 | `caseHeaderWords` / `caseHeaderFields`；局部名 `case_header_words` |
| `appendChildCall` 的 `task_ref_arg` / `result_ref_arg`（2177 / 2179） | 后缀顺序与 `emitResultPointer` 的 `result_arg_ref`、`emitFrameAccess` 的 `frame_arg_ref` 相反 | `task_arg_ref` / `result_arg_ref` |
| `seg_of` 及 `def_seg` / `use_seg` / `user_seg` / `run_seg` / `common_seg` 等（6460 起） | `seg` 不在 §8.6 的 allowlist；但它不是自造词，是很常见的 `segment` 缩写。用户观感可以接受 | 不强制改全名；保留 `seg` 的话，把 `seg = segment` 写进 §8.6 allowlist。全名 `segment_of` 也可，二选一，不要两套混用 |
| `z_main`（31 处，11248 等） | `Z` 前缀应只给方言/ABI；`z_main` 是 pass 自己的输出 body，不是 z 方言对象 | `lowered_body` / `emitted_body`；原 `main` 保留为 source body |
| `driveStatusTy`（4133） vs `driveStatusTyOf`（1172） | `Of` 版本是原始 getter，非 `Of` 版本反而带 decline 参数；读者会以为 `Of` 才是带 key 的查询 | `driveStatusTy`（带 decline）→ `driveStatusTyOrDecline`；`driveStatusTyOf`（原始 getter）→ `publishedDriveStatusTy` |
| `FrameLayout.appendChild`（1360） | 同族 `appendPc` / `appendParam` / `appendBodySlot` / `appendSpill`，只有它没写 `Slot`；它实际追加的是 child slot | `appendChildSlot` |
| `driver_pseudos`（1787） | 上一轮误以为 `z_spawn` 不属于 drive；实际 glossary 明确 `drive` 含 spawn 首驱，spawn/resume/cancel 都在 drive 侧。`driver_pseudos` 作为“drive 侧伪指令”是成立的；只是 `driver` 未在 glossary 定义 | 保留；在 glossary 定义 `driver` = 执行一次 drive 的一侧（含 spawn 首驱）。若想和 `drive` 名词完全同词，可选 `drive_pseudos`，但非必须 |

顺手可修但不急：

- `BodyInfo.key` → `body_key`（`BodyKey` 类型已经限定）；
- `YieldSite.body` → `body_id`（它是 body 编号，不是 body 本身）；
- `BodyKind.switch_else` → `switch_else_body`（其余 body 变体都带 `_body`）；
- `SpawnHead.task` → `task_inst`（同结构里已有 `state_ptr_inst`）；
- `PlanRun.orderWalk` 方法 → `makeOrderWalk`（避免与字段 `order_walk` 混淆）；
- `appendOr` → `appendBitOr`（对照 `appendBoolOr` 与 AIR tag `.bit_or`）；
- `setMainBody` → `writeMainBody`（它替换 main body，不是设字段）；
- `mentions` → `typeContains`（现在像“文本提及”）；
- `spawnSkipSiteCause` → `spawnSkipSiteWithCause`；
- `sameBody` → `isSameBody`。

---

## 6. 规则与术语层

### 6.1 谓词规则 §8.5 与实际代码已经不一致

代码里有 `subjectRedefinedBefore`、`brNamesContainer`、`sameBody`、`emitsNothing`、
`readsNothing`、`localStaysOnStack`、`pseudoReadsStayInRun` 等“完整命题谓词”。它们大多比
`is*` 更好读。建议把 §8.5 改成：

- 属性谓词用 `is*` / `has*` / `needs*`；
- 关系/命题谓词允许第三人称动词短语（`staysOnStack`、`readsStayInRun`），但禁止裸名词短语
  和 `fieldIsX` 这种 `Is` 夹中间。

只把最别扭的 `subjectRedefinedBefore` 改成 `isSubjectRedefinedBefore` 即可，不必全扫。

### 6.2 `verify*`：已对齐，完成收敛

`checkEmittedBody` / `checkSlotAlign` 已经改成 `check*`，但 `markVerify`、`VerifyKind`、
`VisitContext.verify`、`VerifyScope` 还在。对齐结论是**完成收敛，不留半状态**：

- 按 §2 的 `decline*` 族，`markVerify` → `declineSelfCheck`；
- `VerifyKind` → `SelfCheck.Kind`；
- `SelfCheck.verify` → `.emitted_body`（避免 `SelfCheck.verify` 的同义反复）；
- `VisitContext.verify` → `.check`；`VerifyScope` → `CheckScope`；
- `emit-verify-*` token 保持不动（teeth gate 按它钉）。

最终已选 `decline*` 族，因此落为 `declineSelfCheck`；不再保留 `markSelfCheck` 这个备选，
`markVerify` / `VerifyKind` 两个半旧名也一并消失。

### 6.3 `zcall` / `z_call`、`site`、`driver`、`decode` 的边界

- `zcall` / `z_call` **已经有专门定义**：`conventions.md` §8 的方言专名组写明“`zcall` 是源级
  构造名；只有 tag 及其数据字段使用 `z_call_*`”；`z-spec.md` 也写了关键字与 tag 的拼法。
  本轮不再建议“补定义”，只建议在 `glossary.md` 加一条交叉引用。保留区分，不要机械式全改。
- `site` 只给 `CallSite` / `SpawnSite` / `YieldSite` 这类记录；注释里的 “decline site”
  建议写 “decline point / refusal point”。
- `decode` 和 `driver` 各加一行定义。`driver` = 执行一次 drive 的一侧（含 spawn 首驱）；
  这与 glossary 的 `drive` 条目一致，`driver_pseudos` 因此不需要改。
- `seg` 是常见缩写，用户观感可接受；保留则写进 §8.6 allowlist，不保留则统一 `segment_*`。
  `ctx`、`pt`、`ip`、`gpa` 是上游/局部惯用缩写，可以保留。

### 6.4 `Z` 前缀

上一期建议 `Z` 只给方言/ABI。当前 `Z` 类型前缀基本收敛，但局部输出体 `z_main` 仍是
pass 内部对象。它不是 `z_call` / `z_label` 那样的 AIR tag，建议改名 `lowered_body`。

### 6.5 值得保留的好名字

- `BodyRef` / `BodyCursor`：偏移句柄 + 每次 `get()` 重算 base，名字和契约一致；
- `StoreByDef` / `LoadsByUser`：key 就是名字里的关系；
- `FrameLayout` / `TaskHead.resolve` / `ChildSlot` / `ResultPointer`；
- `checkLowered` / `assertLoweredAir` / `assertLayout` 的 check/assert 分工；
- `isContainerTag` / `isRegisterValue` / `valueContainerStaysOnStack` / `localStaysOnStack` /
  `pseudoReadsStayInRun`；
- `decodeCallSite` / `decodeDriveChain` / `SpawnSite.decode` 这三个动词。

### 6.6 `arity`：代码里可留，边界用直白词

**结论：不做“全面消除”。`arity` 是标准术语；`checkZCallArity` 这种代码标识符是专业且规范的，
保留。但注释、测试文件名、用户诊断和 log key 用更直白的 `argument count` / `parameter count`。**

分层规则：

- **代码标识符**：`checkZCallArity` 保留；`arity` 只用来命名“规则/检查”，不用来命名一个计数值。
  计数值用 `arg_count` / `param_count` / `declared_param_count`，不要新造 `arity` 变量。
- **注释**：`z_lowering.zig` 的 539 / 905 / 2264 / 2953 等改成 `argument count` /
  `parameter count`；`Sema.zig` 的注释可另开一次 sweep，不混在本轮。
- **skip key / log**：`user-arg-arity` / `alloc-call-arity` 改成 `user-arg-count` /
  `alloc-call-arg-count`；它们是 log-only，改前 grep 工具。
- **测试文件名**：`rej-spawn-ctx-init-arity.zig` / `rej-spawn-ctx-on-finish-arity.zig` 改成
  `...-arg-count.zig`；测试注释里的“wrong arity”也改成“wrong argument count”。
- **用户诊断**：现有报文已经是 “expected N arguments”，保持；不要把 `arity` 写进用户可见文本。
- **文档/glossary**：如果代码保留 `checkZCallArity`，在 glossary 加一条“arity = 参数个数；
  只用于代码规则名，用户报文用 argument count”，否则不新增。

为什么不全量消除：`arity` 在 PL/编译器语境里比 `argument count` 更短、更精确地指“元数/参数个数”
这个规则概念；`checkZCallArity` 读起来就是编译器里常见的 check 名。全改成
`checkZCallArgumentCount` 只会变长，不会更清楚。真正需要改的是**边界上的行话泄漏**：
skip key、测试文件名、注释和用户文本。

---

## 7. 已对齐的执行范围

本轮已没有需要再确认的命名分歧：

1. **`mark*` 全族改 `decline*`**：已定。`decline` 在 `conventions.md` §8.4、
   `failure-handling.md`、`decline step=` 日志和 `check-decline-marks.py` 里已经是稳定词。
2. **`arity` 采用分层策略**：代码标识符保留 `checkZCallArity`；注释、测试文件名、skip key、
   用户诊断改用 `argument count`；不做全面消除。
3. **会动日志/诊断 key 的改名同批做**：~~`Survey.Reason.fits_*`~~（已失效，见档头）、`suspend_points` 错误串、
   `z_main` 的 census 字段、两个 `arity` skip key 与代码标识符同批改，gate/工具同步更新。

已经对齐的其余项：`suspend_points` / `yield_sites`、`missed_refs`、
`user_param_insts` / `param_ty`、`buildFlatPlan` 系列、`isSpawnExpansionInst`、
`fits_*` 失败名、`pc_load_inst`、`caseHeaderWords`、`appendChildCall` 的 `_arg_ref` 顺序、
`lowered_body`、`driveStatusTyOrDecline` / `publishedDriveStatusTy`、`appendChildSlot`、
`DriveInputs` / `SpawnAdmission`；`zcall` / `z_call` 已有定义，保留；`driver_pseudos` 保留；
`seg` 保留并写入 §8.6 allowlist；`verify*` 完成收敛；`lowerFnBody` 保留，内部
`lowerBody` → `lowerZFnBody`。

---

## 8. 落地顺序与同步点

### 同一批：代码标识符 + gate/日志 key

按用户决定，不再拆成“纯改名 / 日志改名”两轮，全部合并为一轮代码改动：

- `suspend_points`、`yield_sites`、`suspend_point_count`、`missed_refs` / `scanMissedRefs`、
  `user_param_insts`、`CallArg.param_ty`、`isSpawnExpansionInst`、`buildFlatPlan` /
  `buildOrderWalk` / `buildPlanTables`、`lowerZFnBody`、`caseHeaderWords`、
  `pc_load_inst`、`appendChildCall` 的 `_arg_ref` 顺序、`appendChildSlot`、`lowered_body`；
- `mark*` → `decline*` 族（§2 表），以及 `declineSelfCheck` / `SelfCheck.Kind` /
  `SelfCheck.emitted_body` / `VisitContext.check` / `CheckScope` 的完整 verify 收敛；
- ~~`Survey.Reason.fits_*` → 失败名；~~（已失效，见档头：成员已迁入 `Survey.Audit`）
- `user-arg-arity` / `alloc-call-arity` → `user-arg-count` / `alloc-call-arg-count`；
- `driveStatusTy` / `driveStatusTyOf` → `driveStatusTyOrDecline` / `publishedDriveStatusTy`（带 decline 的 wrapper / 原始 getter）；
- `z_main` 的 census 字段 → `lowered_body`；
- 测试文件名 `rej-spawn-ctx-init-arity.zig` / `rej-spawn-ctx-on-finish-arity.zig` →
  `...-arg-count.zig`（`git mv` + 更新引用，不用标识符改名工具）；
- `z_lowering.zig` / 测试注释里的 `arity` 改成 `argument count` / `parameter count`；
  `checkZCallArity` 保留；`Sema.zig` 的注释可同批或另开。

`lowerFnBody` **不改**：它是公共 API，普通 fn 和 zfn 都走第一道展开；内部 `lowerBody` 改成
`lowerZFnBody`，只描述第二道。

同步：

- `work/tools/gates/check-decline-marks.py` 的 `MARKERS`，以及 `declineMark(` 的检查字符串；
- `work/tools/gates/check-zverifier-teeth.sh` 钉的 `emit-verify-*` token（token 本身不动）；
- `work/tools/frame-bytes-census.py` 的 `local demote` / `spill placement` /
  `local stack residency` 正则；
- `docs/failure-handling.md` 里 “`mark*Step*` 助手” → “`declineAt*` 助手”；
- `docs/conventions.md` §8.4 的示例 `declineStep` / `declineMark` →
  `declineAtWalkStep` / `declineFirstCause`；
- `docs/glossary.md` 的 `declineMark` / `suspend_sites` 等锚点；
- `check-glossary-anchors.py`、`check-walk-lockstep.py`、`check-section-map.sh`。

### 文档/规则（紧随代码批）

`docs/conventions.md`：

- §8.1：`site` / `suspend point` / `user_args` 的载荷边界；
- §8.4：完成 `decline*` 收敛；`verify*` 不再开新名；
- §8.5：命题谓词；
- §8.6：`seg = segment` 写进 allowlist；
- 补一条 `arity` 分层规则（代码规则名可留，用户文本用 argument count）。

`docs/glossary.md`：

- 增加 `decode`、`driver`、`suspend point` 的边界；
- 给 `zcall` / `z_call` 加一条交叉引用，指向 `conventions.md` 的既有定义；
- 更新 `site` 的定义，确认不再被 `suspend_sites` 之类使用；
- 增加 `arity = 参数个数` 的代码级定义，注明用户报文不用它。

### 不要改的

- `decodeCallSite` / `decodeDriveChain` / `SpawnSite.decode` 这三个动词；
- `lowerFnBody`（公共 API，普通 fn + zfn）；
- `driver_pseudos`（spawn 是首驱，属于 drive 侧）；
- `seg`（若按用户观感保留，只补 allowlist，不做代码 sweep）；
- `emit*` / `append*` 的分工；
- `BodyRef` / `BodyCursor`、`StoreByDef` / `LoadsByUser`、`FrameLayout`、`TaskHead.resolve`、
  `checkLowered` / `assertLoweredAir`；
- 公开 z 语法、`std.ztask` ABI、`ActorRet` 等语言/ABI 面。

### 工具纪律

任何批量改名为 `work/tools/rename-identifiers.py`，字段/枚举变体用 `--allow-undeclared`，
全部改完跑 `--verify-sweep`；禁止 `sed -i`。改完按 `AGENTS.md` 跑
`./zig fmt`、`./work/run-unit.sh`、`./work/run-tests.sh`、`./work/run-reject.sh`，
并跑 `./work/gates.sh`。

---

## 9. 压缩后的恢复点

如果后续会话只看到本文，按以下顺序恢复：

1. **当前状态**：审查结论已落地；活代码与活文档使用“改为”列的新名，本文旧名只作审查快照。
   审查基线 HEAD `df0c03f8`，`src/z_lowering.zig` sha256 见档头；行号只对该快照有效，
   后续改动仍按函数名 grep 定位，不按行号直接改。
2. **本轮结论**：命名问题集中在四组——`suspend_*` 三套词、`user_args` 三种载荷、
   `planBuild` / `buildPlan` 词序反转、`mark*` / `decode*` 族后缀不成体系；另有
   `isSpawnExpansionTag`、~~`Survey.Reason.fits_*`~~（已失效，见档头）、`unreported_ref` / `missed_ref`、
   `arity` 边界行话等名不副实或未定义项。
3. **直接回答**：
   - `mark*` 全族都是 decline/诊断记录；已决定改 `decline*`（`declineAtWalkStep` /
     `declineSelfCheck` / `declineOperandWalk` 等），因为 `decline` 已是仓库既有术语。
   - `decode` 是行业词，动词保留；`DriveDecode` / `SpawnDecode` 改成
     `DriveInputs` / `SpawnAdmission`，不用 `DriveChain`（类型不是 chain）。
   - `lowerFnBody` 是公共 API，普通 fn 和 zfn 都走；只把内部 `lowerBody` 改
     `lowerZFnBody`。
   - `arity` 不全量消除：`checkZCallArity` 这类代码规则名保留；注释、测试文件名、skip key、
     用户文本改成 `argument count` / `parameter count`。
   - `zcall` / `z_call` 已在 `conventions.md` 定义，保留区分；`driver_pseudos` 保留
     （spawn 是首驱）；`seg` 可保留并补 allowlist。
4. **落地顺序**：同一轮做代码标识符 + gate/日志 key（两个 `arity` skip key 也包括），
   然后紧跟文档/规则；任何会动 `decline step=`、`emit-verify-*`、census 日志的改名，必须
   先更新 gate/工具。
5. **判据层级**：本文是 `discussions/` 参考记录，不是判据；语义以 `docs/z-spec.md` 为准，
   状态以 `docs/open-issues.md` 为准。若要转成任务，只改 `open-issues.md`，不要在本档里
   维护“已完成/待办”状态。
6. **负面清单**：不引入新的字母＋序号标签；不把 `mark` / `decode` / `arity` 当自造词
   一棍子打死（`arity` 是标准术语，只是本仓库没定义）；不为了“统一”改公开 z 语法或
   `std.ztask` ABI；不在没有工具同步的情况下改日志 key。

---

## 10. 认知对齐记录（2026-10-31）

| 议题 | 对齐结论 |
|---|---|
| `mark*` 的目的 | `mark` 只叙述动作；本文件所有 `mark*` 都写 decline/诊断。已定：整族改 `decline*` |
| `decline` 这个词 | 已在 `conventions.md` §8.4、`failure-handling.md`、`decline step=`、`check-decline-marks.py` 中稳定使用，不是新词 |
| `Emitter.declineStep` / `declineStepTag` | 删除别名，直接调用全局 helper；已同意 |
| `decode*` 动词 | 保留 `decodeCallSite` / `decodeDriveChain` / `SpawnSite.decode`；已同意 |
| `DriveDecode` / `SpawnDecode` | 改 `DriveInputs` / `SpawnAdmission`；`DriveChain` 不推荐，类型不是 chain |
| `suspend_sites` / `suspend_points` / `yields` | 统一 `suspend_points`，`Survey.yields` → `yield_sites`；已同意 |
| `unreported_ref` / `missed_ref` | 统一 `missed_refs`；已同意 |
| `user_args` 载荷 | callee 侧改 `user_param_insts`，`CallArg.ty` → `param_ty`；已同意 |
| `planBuild` / `buildPlan` | `buildFlatPlan` / `buildOrderWalk` / `buildPlanTables`；已同意 |
| `lowerBody` / `lowerFnBody` | `lowerFnBody` 是公共 API，保留；内部 `lowerBody` → `lowerZFnBody` |
| `isSpawnExpansionTag` | 改 `isSpawnExpansionInst`；已同意 |
| `markVerify` / `VerifyKind` | 完成 verify 收敛；按 `decline*` 族为 `declineSelfCheck` / `SelfCheck.Kind` |
| ~~`Survey.Reason.fits_*`~~（已失效，见档头） | ~~改失败名 `block_overflow` 等~~；成员已迁入 `Survey.Audit`，无需再改 |
| `EntryDispatch.pc_inst` | 改 `pc_load_inst`；已同意 |
| `caseExtraItems` | 改 `caseHeaderWords`；已同意 |
| `appendChildCall` 参数后缀 | `task_arg_ref` / `result_arg_ref`；已同意 |
| `seg` | 保留；补进 §8.6 allowlist，不强制全名 |
| `z_main` | 改 `lowered_body`；已同意 |
| `driveStatusTy` / `driveStatusTyOf` | 带 decline 的 `driveStatusTy` → `driveStatusTyOrDecline`；原始 getter `driveStatusTyOf` → `publishedDriveStatusTy`；已同意 |
| `FrameLayout.appendChild` | 改 `appendChildSlot`；已同意 |
| `driver_pseudos` | spawn 是首驱，属于 drive；保留，补 glossary 定义 `driver` |
| `zcall` / `z_call` | 已在 `conventions.md` 定义；保留区分，不机械改 |
| `arity` | 不全量消除：`checkZCallArity` 等代码规则名保留；注释、测试文件名、skip key、用户文本用 `argument count`；两个 skip key 改 `user-arg-count` / `alloc-call-arg-count` |
| 测试文件名 | `rej-spawn-ctx-init-arity.zig` / `rej-spawn-ctx-on-finish-arity.zig` → `...-arg-count.zig` |
| 谓词 §8.5 | 允许 `staysOnStack` 这类命题谓词；只改 `subjectRedefinedBefore` 为 `isSubjectRedefinedBefore` |
| glossary | 增加 `decode` / `driver` / `suspend point`；`zcall` 加交叉引用 |
| 本轮改动范围 | 审查轮只改此档；落地轮另改代码、测试与活文档，未改构建配置 |
| 落地批次 | 用户已定：代码标识符 + gate/日志 key 同一轮，文档/规则紧随其后 |
