# z_lower 命名审查：术语体系、准确性与一致性

> **落档（2026-10-28）**：只读审查。**未改任何源码、测试或构建配置**；本文只记录结论与改名候选。
> **性质**：参考记录，不作判据。可执行项若要转正，按 `docs/README.md` 的层级只改
> `docs/open-issues.md`；语义/契约以 `docs/z-spec.md` 为准。
> **基线**：仓 HEAD `9bf8eb1475650edbf3d76210ac3be239dda167df`（记录前工作树干净；本文写完后仅本文为 untracked）；
> `work/zig-src/src/z_lower.zig` 的 sha256 为
> `201b8308a0d25bcac73f49e717d9978258ff995ebc9d7ca274aadd258ccda105`，`wc -l` 为 **10820**；
> 该文件最后一次改动是 `391d2c1d`。行号均对应当前树。
> **取证说明**：文中出现的 `EXP-A`、`EXP-B`、`Plan-B`、`spawn0`、`v6`、`ar` 等，是**待清理对象的原文引用**，
> 不是新造代号，也不作为导航标签使用。本文不引入新的字母＋序号标签。

---

## 0. 审查范围与方法

- 对象：`work/zig-src/src/z_lower.zig`（z 方言 lowering pass，单文件闭环）。
- 范围：声明面全量（298 个 `fn`、69 个 `struct`/`enum`/`union`、16 个 `test`、全部字段与常量），
  加上高频局部名家族（`site`、`station`、`slot`、`result`、`child`、`block`、`alloc`、`local`、
  `verify`/`audit` 等）。未逐条点评每个 `i`/`j`/`k` 循环变量。
- 方法：
  1. 通读全文，按 17 个 section banner 建立结构图；
  2. 用脚本抽取全部声明与单次出现标识符，检查缩写、同义、反义、单复数、后缀；
  3. 对每个可疑名回到调用点，确认它实际装的是什么（`Air.Inst.Index`、`Air.Inst.Ref`、`Type`、
     `u32` label、`u32` slot、`usize` offset）；
  4. 与 `docs/glossary.md`、`docs/z-spec.md`、`Air.zig`、`Zcu.zig`、`Sema.zig` 的现有术语对照；
  5. 与上游 Zig 0.15.2、stage1 `resume_index`、GCC `_Coro_resume_index` 的通行协程词汇对照。
- 原则：以“成熟编译器工程”的命名标准看**准确、成体系、可安全维护**，不以个人偏好改写已定义术语。
- 本轮**不做**：不改代码、不改测试、不改 `open-issues.md`、不改 spec、不提交 commit。

### 复现基线

```sh
git rev-parse HEAD
# 9bf8eb1475650edbf3d76210ac3be239dda167df
sha256sum work/zig-src/src/z_lower.zig
# 201b8308a0d25bcac73f49e717d9978258ff995ebc9d7ca274aadd258ccda105
wc -l work/zig-src/src/z_lower.zig
# 10820
git status --porcelain=v1 | wc -l
# 0（记录时工作树干净）
```

高价值取证命令（改名前复核可直接重跑）：

```sh
# 历史代号/死名字
grep -nE 'EXP-A|EXP-B|Plan-B|spawn0|the v6|frame_off|cur_body|ar value' \
  work/zig-src/src/z_lower.zig work/zig-src/src/Air.zig work/zig-src/src/Sema.zig

# site / station 的用量与分布
grep -noE '\b[A-Za-z_]*site[A-Za-z_]*\b' work/zig-src/src/z_lower.zig \
  | awk -F: '{print $2}' | sort | uniq -c | sort -rn
grep -noE '\b[A-Za-z_]*station[A-Za-z_]*\b' work/zig-src/src/z_lower.zig \
  | awk -F: '{print $2}' | sort | uniq -c | sort -rn

# 后缀家族
grep -noE '\b[A-Za-z_]*_(idx|ptr|ref|ty|id|pos|label|slot|inst|insts|count|len)\b' \
  work/zig-src/src/z_lower.zig | awk -F: '{print $2}' | sort | uniq -c
```

---

## 1. 结论

这个 pass 的命名在“机制/局部”层很扎实：`BodyRef`/`BodyCursor`、`StoreByDef`/`LoadsByUser`、
`FrameLayout`、`TaskHead.resolve`、`emit*` 族都清楚且有契约感。真正的问题在**跨阶段概念层**，
归为三类：

1. **一个概念多个词**：`site` / `station` / `suspend point`；`result` / `ret` / `r`；
   `child` / `callee` / `inner` / `recall`；`block` / `container`。
2. **一个词多个概念**：`slot` 至少有四义；`local` 既指帧组又指 `.alloc` 局部；
   `users` 既指调用实参又指 def-use 消费者。
3. **名不副实或名不达意**：`param_pos`、`body_loc`、`error_union`、`casted_idx`、
   `LivenessSubject`、`countZPseudos`、`with_canceling` 等。

这些不只是“优雅”问题：文件里大量 `u32` 同时表示 label、body id、frame slot、site rank、offset，
类型系统抓不住互换；后缀是唯一的契约。`Air.Inst.Ref` 与 `Air.Inst.Index` 虽是不同的 enum，
但 `Air.Inst.Ref` 内部还分“类型 ref”和“值 ref”，二者同型，写反同样不报错
（现有 ledger 里 `pc_ptr_ref` 一名的教训同族）。命名审查在这个文件里是安全性工作，不是美化。

---

## 2. 先改：活源码里的历史代号

这些直接违反 `AGENTS.md` §2 与 `conventions.md` §8，且不只在 `z_lower.zig`：

| 现名 | 位置 | 问题 | 建议 |
|---|---|---|---|
| `EXP-A` / `EXP-B` | `z_lower.zig:5026`、`5085`；`Sema.zig:8222` | 不透明阶段代号 | 写机制名：`task head + ctx + frame + result`、`first-call state branch` |
| `Plan-B` / `plan A` | `z_lower.zig:4767`、`4786`、`4882`、`5027`；`Air.zig:1321` | 设计选项代号 | 写形状：`allocator try-unwrap join` |
| `the v6 case` | `z_lower.zig:5114` | 版本/事故代号 | 写症状＋机理，或用例名 |
| `the spawn0 case` | `z_lower.zig:4965`、`5088`；`Sema.zig:8137` | 用例代号 | 写实际形状或用例文件名 |
| `ar value` | `z_lower.zig:5085` | 未定义缩写（actor result） | `actor_result` |
| `frame_off` | `z_lower.zig:4876` | 已删除字段，注释仍引用 | 删掉历史括注 |
| `cur_body` | `z_lower.zig:5113` | 已不存在的标识符 | 改为 `the body handle` / `owner_body` |
| 文件头 “parts 4 through 8…” | `z_lower.zig:10-14` | 迁移史，`conventions.md` §10 明确禁止 | 只留当前导航图；历史归 git |
| `Phase one` / `Phase two` | `z_lower.zig:1478`、`1486`、`1496`、`1499` | 字面 phase 标记 | 用 `emitPlan` 已有的命名阶段：`plan layer`、`layout`、`publish`、`expand`、`prologue`、`emission`、`verification` |

### 2.1 用户可见的内部标签

- `reportDeclineAtSource` 的 `else` 分支（`z_lower.zig:1679-1685`）直接 `@tagName(decline)`，
  用户会看到 `z pass could not lower z_call: spawn_shape` / `drive_shape`。
- `emit_shape` 携带的 `body-walk-switch-case`、`emit-verify-dominance` 等步骤名会原样进入诊断
  （`z_lower.zig:1653-1662`）。这些是给 `--debug-log z_lower` 的，不该成为用户文案。

建议把 `DeclineReason` 的变体按**载荷**命名，而不是按“shape”：

| 现名 | 载荷 | 建议 |
|---|---|---|
| `survey` | `Survey.Reason` | `survey_reason` |
| `plan_audit` | `[]const u8` | `plan_reason` |
| `emit_shape` | `[]const u8` | `emit_step` |
| `spawn_shape` | `[]const u8` | `spawn_step` |
| `drive_shape` | `[]const u8` | `drive_step` |
| `walk_unsupported` | `Air.Inst.Tag` | `walk_tag` |

然后 `reportDeclineAtSource` 按变体写人类可读消息，不泄露 `@tagName`。

### 2.2 `walkAbstainNote` 名不副实

`walkAbstainNote`（`z_lower.zig:1411`）对所有承认的 abstain tag 都返回 `null`，
所以 `reportDeclineAtSource` 里的 `if (walkAbstainNote(...)) |note|` 永远不成立；
但 `DeclineReason.walk_unsupported` 的文档（`z_lower.zig:90-93`）说它“turns it into wording”。
要么补 wording，要么删掉函数并改文档/门禁，不要让名字继续许诺不存在的输出。

---

## 3. 术语体系：一个概念多个词

### 3.1 `site` / `station` / `suspend point`

这是最严重的体系问题。`docs/glossary.md` 定义得很清楚：

- `station` = 运行期挂起槽位；
- `site` = 识别期容器记录。

但代码里 `site` 至少承担了六种角色：

| 名称 | 行 | 实际含义 | 问题 |
|---|---|---|---|
| `ZSite` | 2013 | 一个 `z_call` station 的解码记录 | 类型是 station 记录，却叫 `Site`；与 `SpawnSite` 不成族 |
| `plan.sites` | 5768 | **所有**挂起点（`z_yield` + `z_call`）的指令表 | 不是“记录”，而是挂起点；`ZSite` 只是其中 `z_call` 的子集 |
| `site_rank` | 5774 | 挂起点在 `plan.sites` 中的序号 | 与 `resume_id`、`resume_rank`、`pc` 同义，四名一物 |
| `site_of` | 9383 | `pseudo → ZSite` 的映射 | 只装 station，不装 yield；`site` 在这里又等于 station |
| `drain_sites` | 3349 | 拥有 drain 的 `z_call` ref 列表 | 不是 site，是 owner |
| `site_users` | 1939 | 内层 call 的用户实参 | “users”在别处是 def-use 消费者 |
| `prologue_site` | 375 | `"spawn"` / `"call station"` 字符串 | 不是位置，是 kind |
| `spawn_sites` | 10633 | `z_spawn` 计数 | 复数名词装计数 |

同时 `station` 本身是自造词（铁路/站点隐喻），而标准协程术语是
**suspend point / resume point / resume index / continuation**；stage1 用 `resume_index`，
GCC 用 `_Coro_resume_index`。如果保留 `station`，就必须让它成为运行期概念的**唯一**词，
不能再让 `site` 兼指；如果做长期清理，建议 `station → resume_point`。

最小、可落地的修正（保留 `station`，把 `site` 收窄为“解码记录”）：

| 现名 | 建议 |
|---|---|
| `ZSite` | `CallSite`（或 `StationSite`） |
| `plan.sites` | `suspend_sites` / `suspend_points` |
| `site_rank` | `suspend_ordinal`（或 `resume_index`） |
| `site_of` | `station_of` |
| `drain_sites` | `drain_owners` |
| `site_users` | `user_args` |
| `prologue_site` | `prologue_kind` |
| `spawn_sites` | `spawn_site_count` |

这样 `CallSite` / `YieldSite` / `SpawnSite` 成族，`station` 只出现在运行期，`site` 只出现在记录。

另外，`docs/glossary.md:29` 的 `site` 定义本身已经过期：它仍写 `sites＝主干容器表，arm_sites＝臂内容器表，
loop/switch_site＝容器描述`，而 `arm_sites` / `loop_site` / `switch_site` 在当前 `z_lower.zig` 中不存在
（`grep` 为 0）。`check-glossary-anchors.py` 只检查锚点存在，不检查定义是否过时；改名时必须一并更新。

### 3.2 `result` / `ret` / `r` / `Result`

同一个“结果”在文件与跨文件层有五种拼法：

| 概念 | 现名 |
|---|---|
| z_fn 用户返回类型 | `result_ty`、`user_ret`、`zUserRetTypeOf`、`z_fn_user_ret_types`、`zUserRetTyOfCallee`、`zRecordUserRetTy` |
| task `.done` payload | `TaskHead.result_ty`、`DriveDecode.result_ty` |
| child 结果 | `ZSite.child_r_ty`、`SpawnSite.result_ty`、`station_ty` |
| actor ABI 返回枚举 | `ActorRet`、`actor_ty`、`actor_ret_ty`、`actorRetTyOf`、`zGetActorRetTy` |
| 结果指针 | `ResultPointer`、`result_ptr`（结构体）、`result_ptr`（`Air.Inst.Index`）、`result_ptr_idx`、`result_ptr_ref` |

建议统一为：

- `fn_result_ty`（z_fn 用户返回）
- `task_result_ty`（`.done` payload）
- `child_result_ty`（被调方结果）
- `actor_ret_ty`（`ActorRet` 枚举）
- `ResultPointer` 保留；索引叫 `result_ptr_inst`，类型 ref 叫 `result_ptr_ty_ref`

`r_ty` 这种单字母缩写没有先例，`child_r_ty` 出现约 40 次，值得一次机械替换。

### 3.3 `child` / `callee` / `inner` / `recall`

| 概念 | 现名 | 问题 |
|---|---|---|
| 调用目标函数 | `callee_ref`、`callee_value`、`callee_ty`、`callee_info` | 合理 |
| 子帧/子结果 | `child_ty`、`child_r_ty`、`child_frame_ref`、`child_slot` | 合理，但 `child_ty` 在 `ZSite` 是子帧，在 `Emitter` 是“所有子帧的共享槽类型”，两个层级 |
| 内层 `.call` | `inner_idx`、`inner_call`、`zcall_idx` | 合理，但注释里 `zcall` 与 `z_call` 混写 |
| 再调用 | `recall_idx`、`RecallOperands`、`emitDriveRecall` | `recall` 英文是“回忆”，不是“re-call”；易误读 |
| 调用实参 | `args`、`user_args`、`site_users`、`users`、`ptypes`、`arg_tys` | 六名一物，且 `users` 与 def-use 冲突 |

建议：

- `recall` → `resume_call` / `actor_call`（`ResumeCallOperands`、`emitResumeCall`）。
- 实参统一 `user_args`；`ptypes` → `param_tys`；`arg_tys` → `user_arg_tys`。
- `appendChildCall(..., users: []const Air.Inst.Ref)`（1841）的 `users` 最危险，直接改 `user_args`。
- `ZSite.args` 与 `ZSite.ptypes` 是并行数组；`SpawnSite.user_args` 与 `arg_tys` 也是。
  建议至少同名同序，最好合成 `CallArg { value, param_ty }`，让配对关系结构化。

### 3.4 `block` / `container`

`PlanTables.value_blocks`（9386 字段，9577 收集点）收集的是 `.block`、`.loop`、`.dbg_inline_block` 三类有值容器
（`9524`），但名字只写 `block`。同族还有：

- `block_slot`、`block_stack`、`blockPtr`、`blockStaysOnStack`、`PseudoTarget.block`。

它们都可能接收 `loop` / `inline_block`，所以 `block` 是**错误的**；真正的 `block` 只应指
`.block` tag 或 CFG block（`blockTargets`/`branchTargetBlock` 那类）。

建议：

- `value_blocks` → `value_containers`
- `block_slot` / `block_stack` → `container_slot` / `container_stack`
- `blockPtr` → `valueContainerPtr`
- `blockStaysOnStack` → `valueContainerStaysOnStack`
- `PseudoTarget.block` → `.container`

保留 `blockTargets`/`branchTargetBlock` 里的 `block`，因为那是真 block。

### 3.5 `slot` 的四义

`slot` 是文件里最过载的词：

| 含义 | 例子 |
|---|---|
| 帧/存储槽 | `FrameLayout.appendSlot`、`station_slot`、`alloc_slot`、`yield_slot`、`max_slot` |
| 输出参数 | `declineMark(slot: *DeclineReason)`（107）、`appendTerminalHookSlot(..., slot_out)`（729）、`hook_slot`（830） |
| body 种类 | `Survey.Slot`（3325） |
| 泛存储位置 | `SlotPtr`、`ChildSlot` |

建议：

- `slot` 只保留“存储槽”。
- `Survey.Slot` → `BodyKind`（或 `BodyRole`）。
- `declineMark` 的输出参数改 `out`；`slot_out` → `out_slots`；`hook_slot` → `hook_insts`。
- `Survey.Slot` 与 `Arm`（4109）几乎重复，见下条。

### 3.6 三套 body-kind 枚举

| 枚举 | 行 | 变体 |
|---|---|---|
| `Survey.Slot` | 3325 | `main, block_body, loop_body, then_body, else_body, try_body, case_body, switch_else, inline_body, drain_body` |
| `Arm` | 4109 | `body, then_body, else_body, case_body, switch_else, drain_body` |
| `CondArm` | 4128 | `then_body, else_body` |

这是同一个域的三套拼法：`body` vs `block_body`、`switch_else` vs `else_body`，且 `Arm.body`
实际上包含 main body / 单 body 容器的 own body，根本不是“arm”。新增一种 body 要改 2–3 处。

建议合成一个 `BodyKind`：

```
own, block, loop, then, else, try_body, case, switch_else, inline, drain
```

`CondArm` 可以作为 `BodyKind` 的子集检查函数保留，或直接用 `switch` 窄化。

### 3.7 `assert` / `check` / `verify` / `audit`

文件在 `assertAlways` 的文档（584-592）里明确写了两个类：`assert*` = 必真否则 ICE；
`check*` = 判定，调用方 decline。但实际有五种：

| 动词 | 例子 | 失败通道 |
|---|---|---|
| `assert*` | `assertAlways`、`assertPrologueSeeded`、`assertHookIsLastTouch` | panic |
| `check*` | `checkLowered`、`checkEmitOrder` | 返回 bool，调用方 decline |
| `verify*` | `verifyLoweredAir`、`verifyBody`（panic）；`verifyEmittedBody`、`verifySlotAlign`（bool） | **混合** |
| `audit*` | `FrameLayout.audit`（panic）、`planAudit`（返回字符串）、`auditTagSet`（`@compileError`）、`auditSkips`（谓词）、`auditPrintedOperands`（日志） | **五种** |
| `report*` | `reportDeclineAtSource`、`reportMissedRef`、`reportFrameBytes` | 诊断 |

结果是最该一眼看出的“失败通道”反而藏在词里。建议：

- `assert*`：不变式，panic。
- `check*`：判定，返回 bool/原因，调用方 decline。
- `report*`：只报告。
- `verify*`：只用于“对已生成结构做后置验证”，并在文档里说清是 panic 还是 bool；
  否则合并进 `check*`。
- `audit*`：只用于可选诊断/环境开关；`FrameLayout.audit` → `assertLayout`，
  `auditTagSet` → `assertTagSet`，`planAudit` → `checkPlan`，`auditSkips` → `skipsOperandAudit`。

### 3.8 `local` 与 `promotion`

`FrameLayout.appendLocal`（1114）文档说它装的是“a local that cannot stay on the stack,
a station result slot, a yield result slot”。实际调用点：

- `Layout.init` 用它装 loop-switch 操作数（9706）、value container（9729）、`.alloc` 局部（9765）、
  station 结果（9803）、yield 结果（9825）。

也就是说帧里的 **local 组 = 所有 body 临时槽**，不只是用户局部。而 `local promotion`（10024）
把 station 结果、value container、`.alloc`、yield、loop-switch 全算作“candidates”。`local` 一词同时指：

- 帧组（所有 body 槽）
- `.alloc` 指令（用户局部）
- census 的候选集合（所有槽）

建议：

- 帧组改名 `body_slot`：`appendBodySlot`、`body_slot_start`、`bodySlotBase`、`has_body_slots`。
- `AllocDemote` → `LocalDemote`；`allocStaysOnStack` → `localStaysOnStack`
  （`.alloc` 是上游 tag，语义上是 local）。
- `local promotion` 日志 → `slot placement`；`alloc promotion` → `local stack residency`；
  `spill promotion` → `spill census` / `spill slots`。

`spill promotion` 尤其刺眼：spill 是“把值写到内存”，promotion 是“把值提升出来”，
两个词方向相反。`spill.candidates` 与 `spill.defs` 的比只是在统计“多少定义需要槽”，
不是 promotion。这个日志还是 `frame-bytes-census.py` 的解析接口（`SPILL_RE`），
改名要同步工具和文档。

### 3.9 `users` 的双重含义

`appendChildCall(..., users: []const Air.Inst.Ref)`（1841）里的 `users` 是**调用实参**；
而 `UsersIndex`、`UsersCursor`、`countReads` 里的 `user` 是 **def-use 消费者**。
同一个词在同一文件里指两个完全不同的东西。

建议：调用实参一律 `user_args`；`site_users` → `user_arg_refs`。`UsersIndex` 保留，
因为它是真正的 def-use 索引。

### 3.10 `actor`

代码把 z_fn 体叫 actor（`actor body`、`actor ABI`、`actor_ret_ty`）。但这是栈式协程/状态机，
不是 actor 模型（没有 mailbox、没有消息）。`ActorRet` 是 `std.ztask` 的公开 ABI，不建议现在改；
但新名字不要再扩展 actor 隐喻，或至少在术语表里说明“这里的 actor = z_fn 状态机实例，
不是 actor model”。

---

## 4. 名不副实（准确性）

下面这些不是风格问题，是读名字会得出错误结论：

| 现名（行） | 实际含义 | 建议 |
|---|---|---|
| `casted_idx`（1329/1339/1354） | bitcast 后的帧指针指令 | `frame_ptr_inst`；`casted` 不是英语 |
| `SpawnSite.param_pos`（4808） | 内层 `.call` 的位置，不是参数位置 | `first_call_pos` / `inner_call_pos` |
| `SpawnSite.error_union`（4779） | 一个 `Type`，同级字段都带 `_ty` | `error_union_ty` |
| `SpawnSite.body_loc`（4806） | 一个 `PseudoLoc`，全文其它地方叫 `pseudo_loc` | `pseudo_loc` |
| `actor_ty`（930 等） | 实际是 `ActorRet` 枚举类型，不是 actor 的类型 | `actor_ret_ty` |
| `tag_ty`（227/3673/4785） | state union 的 tag 类型 | `state_tag_ty` |
| `child_ty`（2017 vs 7530） | `ZSite` 里是子帧类型；`Emitter` 里是所有子帧的共享槽类型 | `child_frame_ty` / `child_slot_ty` |
| `result_ty`（三处） | 函数结果 / task done payload / child 结果 | 见上，拆成三个名字 |
| `state_ptr`（7711） vs `state_ptr_idx`（3849） | 同一类 `Air.Inst.Index`，后缀时有时无 | 统一 `_inst` 或 `_idx` |
| `result_ptr`（7528 vs 8792） | 一处是 `?ResultPointer` 结构体，一处是 `?Air.Inst.Index` | 结构体 `result_ptrs`；索引 `result_ptr_inst` |
| `arg_ref`（1358） | 是参数**类型**的 ref，不是参数值 | `arg_ty_ref` |
| `appendZSwitchBr(..., case_ty)`（5633） | 是 pc/操作数类型，不是 case 类型 | `pc_ty` / `operand_ty` |
| `appendZCondBr(then_id, else_id)`（5694） | 写入 payload 的 `t_id`/`f_id` | `then_label` / `else_label` |
| `Survey.Reason.fits_tryptr`（3359） | 上游 tag 是 `try_ptr` | `fits_try_ptr` |
| `AllocDemote.visitor`（6529） | 原因是 operand walk abstain，不是“visitor” | `walk_abstained` |
| `LivenessSubject`（6267） | 这个 pass 不跑 liveness（`deliveness` 设计） | `CrossSuspendSubject` / `SlotSubject` |
| `countZPseudos`（1700） | 只数 residue tag，不含 planted `z_label`/`z_br`/`z_condbr` | `countResidualPseudos` |
| `with_canceling`（664） | 是否发射 canceling 检查，不是“canceling 为真” | `checks_canceling` |
| `value_free_yields`（9406） | 无运行时位的 yield | `bitless_yields` / `zero_width_yields` |
| `maxUnionTy`（1864）+ “child union”（1034） | 不是 union，是取最大子帧类型的共享槽 | `widerChildFrameTy` / `child_slot_ty` |
| `RecallOperands` / `emitDriveRecall`（3956/4068） | re-call，不是 recall | `ResumeCallOperands` / `emitResumeCall` |
| `walkUser`（7436） | 遍历一条指令的操作数，不是遍历 def-use user | `walkInstruction` |
| `noteAllocStore`（6169） | 只在 debug 日志里报告 store of alloc；参数 `site` 还是字符串 | `logAllocStore`；`site` → `reason` |
| `clobberPseudo`（4580） | 把伪指令替换成 `dbg_empty_stmt`，不是 clobber 寄存器 | `replacePseudoWithNoOp` |
| `claimed` / `unclaimed_*`（1569） | 实际状态是 `record.lowered`；“claim”是路线拥有 body 的隐喻 | 直接用 `lowered` / `not_lowered_*` |
| `reportDeclineAtSource(..., kind)`（1628） | `kind` 是残留伪指令 tag | `residual_tag` |
| `PrologueSlots.prologue_site`（375） | 是 `"spawn"` / `"call station"` 字符串 | `prologue_kind` |
| `SpawnSite.spawn_sites`（10633） | 是计数 | `spawn_site_count` |
| `DriveDecode.entry_ty` 注释（3675） | 写“task field 3”，实际 `z_task_field_entry = 1` | 改成 `entry` / field 1 |
| `setFresh`（3218） | 断言未设置后写入；不是“fresh value” | `setOnce` / `setExclusive` |
| `reportMissedRef(..., word)`（7006） | 是 payload 内字节偏移 | `offset` |
| `fieldIsNamedContainer`（2700） | 谓词，`Is` 在中间 | `isNamedContainerField` |
| `FrameLayout.audit`（1158） | 一组必真断言，失败 panic | `assertLayout` |
| `FrameLayout.pc_end`（1058） | 实际是 params 组的起始 | `params_start` |
| `appendChildCall(..., users)`（1841） | 调用实参 | `user_args` |
| `ZChildren`（3020） | 与 z 无关，是 AIR 容器的子 body | `ChildBodies` |
| `Layout`（9665） | 与 `FrameLayout`/`LayoutSignature` 并列，过于泛化 | `SlotLayout` / `FramePlan` |
| `LayoutSignature`（9221） | 捕获的是 frame 的输入事实 | `FrameSignature` |
| `planBegin`（9175） | 实际做 survey + build + audit，不是“begin” | `buildPlan` |
| `surveyBodyMembers`（1780） | 返回 `BodyRef`，不是 members | `surveyBodyRefFor` |
| `ownerBodyOf` / `ownBodyOf`（4389/4346） | 只差一个字母，含义不同 | `bodyContaining` / `ownedBody` |
| `singleBodyWindow` / `OwnBodyWindow`（4331） | `Own` / `single` 混用 | 统一 `SingleBodyWindow` |
| `BaseRefs.null_opt`（928） | 限定词顺序反了 | `opt_null_ref` |
| `optional_anyopaque_ty`（5389） vs `opt_anyopaque_ty`（926） | 同一概念两种缩写 | 统一 `opt_anyopaque_ty` |
| `value_blocks`（9386/9577） | 含 loop / inline block | `value_containers` |
| `blockPtr` / `blockStaysOnStack` | 可接收 loop / inline block | `valueContainerPtr` / `valueContainerStaysOnStack` |
| `UsersCursor.at`（3284） | 与 `BodyCursor.pos` 同义 | `pos` |
| `Arm` / `Survey.Slot` | 见上，`arm.body` 不是 arm | `BodyKind` |
| `PseudoLoc.arm`（4112） | 是 body 种类 | `body_kind` |
| `declineMark(slot, ...)`（107） | `slot` 是输出参数 | `out` |

同类还有：`appendTerminalHookSlot` 的 `slot_out`、`hook_slot`；`PseudoTarget.block` 的 `block`；
`SpawnFrame.typed/erased`（建议 `typed_ptr`/`erased_ptr`）；`ZFnRecord.lowered`（建议 `is_lowered`）。

---

## 5. 后缀与词法一致性

### 5.1 `_idx` / `_ptr` / 裸名

同一类 `Air.Inst.Index` 有三种写法：

- `state_ptr_idx`（3849） vs `state_ptr`（7711）
- `pc_ptr_idx`（1340） vs `pc_field`（7845） vs `pc_field_ptr`（1395）
- `cont_id`（7748） vs `cont_label`（7754，同一函数内）

建议：**局部变量不必强制后缀**，但一旦用后缀，就按表示法统一：`_inst` 或 `_idx` 选一个；
`_ref` 只给 `Air.Inst.Ref`；`_label` 只给 label id。

### 5.2 `_id` vs `_label`

`done_id`、`yield_id`、`cont_id`、`target_id`、`dispatch_ids`（10721）用的是 `id`；
`body_label`、`cont_label`、`after_label`、`next_label` 用的是 `label`。同一物两名。

建议：label 一律 `_label`；`Air.ZLabel.id` 作为 payload 字段可以保留 `id`，
因为它是结构体字段且上游风格如此。

### 5.3 `_ty_ref` vs `_ref`

`BaseRefs.pc_ptr_ty_ref`（921）明确表示“指向类型的 ref”；但 `anyopaque_ptr_ref`（925）、
`opt_anyopaque_ref`（927）、`bool_ptr_ref`（5189）、`u8_ptr_ref`（5187）、`state_ptr_ref`（5190）
也都是类型 ref，却没有 `_ty`。`arg_ref`（1358）甚至是类型 ref 但看起来像值 ref。

这正是 ledger 里 `pc_ptr_ref` 一类事故的同族：两个 `Air.Inst.Ref` 类型相同，写反不报错。
建议统一：

- `_ty_ref`：类型值的 ref
- `_ref`：值 ref
- `_inst`：指令索引
- `_label`：label id
- `_slot`：帧槽
- `_pos`：位置

### 5.4 `_req`

`station_slot_req`（9399）、`yield_slot_req`（9407）里的 `req` 是 request 的缩写，不规范。
建议 `_requests` 或 `_pending`；更建议用 `station_slots_pending` / `yield_slots_pending`。

### 5.5 `ptypes` / `r_ty` / `aux_data` / `seq` / `hint_bag` / `zcall`

- `ptypes`（2016）→ `param_tys`
- `child_r_ty`（2020）→ `child_result_ty`
- `aux_data`（3333）→ 明确用途：`case_idx` 或 `drain_ordinal`，最好用 union 消除双义
- `TerminalSeq`（648）→ `TerminalSequence`（如果不想缩写）
- `hint_bag_count`（4447）/`hint_bags`（5650）→ `hint_word_count` / `hint_words`；
  `bag` 是自造隐喻
- 注释里的 `zcall`（5113）→ 代码标识符是 `z_call` / `zcall_idx`，统一 `z_call`

### 5.6 `_insts` / `_inst` / `_slot`

`alloc_insts`（9402）是列表，循环变量 `alloc_inst` 是单条；这本身没问题。
但 `alloc_slot` 是 map、`alloc_stack` 是 set、`alloc_insts` 是 list，三者的“alloc”语义不同：
前者是帧槽，中者是栈档，后者是 `.alloc` 指令。建议在文档里一次性说明，或改成 `local_*`。

### 5.7 谓词命名

当前谓词形式不统一：

- `containerTag`（5950）——名词
- `registerValue`（5964）——名词
- `spawnExpansionTag`（5416）——名词
- `structuralRefTag`（3083）——名词
- `fieldIsNamedContainer`（2700）——`Is` 在中间
- `auditSkips`（7072）——动词
- `emitsNothing` / `readsNothing`——动词
- `tagIn`——动词

建议统一为 `is*` / `has*` / `needs*`：

`isContainerTag`、`isRegisterValue`、`isSpawnExpansionTag`、`isStructuralRefTag`、
`isNamedContainerField`、`skipsOperandAudit`。

---

## 6. 跨文件的 z 命名体系

`z_lower.zig` 不是孤岛；它的名字和 `Zcu`/`Sema`/`Air` 的 z 名字必须成体系。当前：

| 层 | 现名 | 问题 |
|---|---|---|
| Sema getter | `zGetTaskInfo`、`zGetTaskTypes`、`zGetActorRetTy` | C 风格 `Get` 前缀，与 Zig 风格不一致 |
| Zcu getter | `zUserRetTypeOf` | `...TypeOf` 后缀 |
| Sema getter | `zUserRetTyOfCallee`、`zUserRetTyOfInnerCall` | `Ty` 缩写 + `Of` 混用 |
| z_lower | `zFnTaskType` | 动词/名词顺序又不同 |
| Zcu table | `z_frame_ty_of`、`z_fn_task_types`、`z_fn_user_ret_types` | 三个表三种构词 |
| Sema recorder | `zRecordUserRetTy` | `RetTy` 又是一种拼法 |

建议统一成“名词 + Of（带 key 时）”：

- `z_actor_ret_ty` 保留
- `z_task_ty`（全局）；表 `z_task_ty_of_fn`
- `z_user_result_ty_of_fn`
- `z_frame_ty_of`（保留）
- getter：`actorRetType`、`taskTypeOfFn`、`userResultTypeOf`、`userResultTypeOfCallee`

`zGet...` 这种 C 风格可以整体退役；Zig 上游的 getter 通常是名词（`funcInfo`、`fileRootType`），
不是 `getFoo`。

另外 `Z` 前缀现在至少有四种含义：

1. 源语言/ABI：`ZTaskContext`、`ZTaskInfo`
2. AIR tag：`ZLabel`、`ZBr`、`ZCondBr`
3. pass 内部：`ZSite`、`ZSnapshot`、`ZChildren`、`ZFnRecord`
4. 公共 API：`zLowerFnBody`、`zGetTaskInfo`

建议：`Z` 只留给 1/2；pass 内部改成普通名字（`CallSite`、`AirSnapshot`、`ChildBodies`、
`FnLoweringRecord`），或明确写一条“Z = z_lower 内部”的规则并严格执行。当前 `ZSite` 与
`SpawnSite` 同为 site 记录，一个带 Z 一个不带，就是规则不成立的证据。

`Air.zig` 还有两个跨文件命名问题：

- tag `z_condbr`（`Air.zig:966`）应与上游 `cond_br` 对齐，写成 `z_cond_br`；
  类型名 `ZCondBr` 保持 PascalCase 没问题。
- `Air.ZCondBr.t_id` / `f_id`（`Air.zig:1357`）应为 `then_id` / `else_id`
  （或 `t_label` / `f_label`）；`t`/`f` 太隐晦。
- `Air.ZSpawn` 的 `allocator` / `call` / `alloc`（`Air.zig:1331`）也偏隐晦：
  `call` 是 z_call wrapper，`alloc` 是 allocator try ref，不是 allocation。
  建议 `allocator`、`z_call`、`alloc_try`。

最后，pass 自身的名字有四种拼法：`z_lower`（文件/日志 scope）、`z-pass`（注释）、
`z pass`（诊断）、`zlower`（工具/文档文件名）。建议在散文里统一为
“the z lowering pass (`z_lower`)”；`z-pass` 如果作为项目名保留，就只在术语表定义一次，
不要和 `z pass` 混用。

---

## 7. 建议的命名宪章

| 类别 | 规则 | 例子 |
|---|---|---|
| 类型 | PascalCase 名词；`Z` 只给方言/ABI | `FrameLayout`、`TaskHead` |
| 函数 | 动词开头；查询用 `...Of` | `emitStation`、`childFrameTypeOf` |
| 谓词 | `is*` / `has*` / `needs*` | `isContainerTag`、`hasChild` |
| 不变量 | `assert*` 必须成立（panic） | `assertPrologueSeeded` |
| 判定 | `check*` 返回 bool/原因，调用方 decline | `checkEmitOrder` |
| 诊断 | `report*` 只报告 | `reportMissedRef` |
| 拒绝 | `decline*` 一个动词 | `declineMark` |
| 表示法 | `_ty` Type；`_ty_ref` 类型值；`_ref` 值；`_inst` 指令；`_label` 标签；`_slot` 帧槽；`_pos` 位置；`_body` body id | |
| 缩写 | 只用上游已用的 `ty/ref/idx/inst/ptr/len/off`；禁 `r/req/aux/ptypes/seq/zcall` | |
| 概念 | 一个概念一个词；跨结构复用必须同名 | `user_args` 处处相同 |
| 历史 | 不写 stage/version/incident/plan 标签 | 不写 `EXP-A`/`Plan-B`/`v6` |

再加两条这个项目特有的：

- **`station` 与 `site` 的分工必须写进类型声明**：`station` = 运行期挂起槽位；
  `site` = 识别期/解码记录。任何 `site` 指运行期或 `station` 指记录的地方都算违规。
- **`block` 只给真 block**：值容器一律 `container`；`local` 只给 `.alloc` 局部，
  帧组用 `body_slot`。

---

## 8. 落地顺序

### 第一批：机械、低风险（同文件，不动语义）

**A. 可直接整文件批量（16 项；dry-run 为 107 处替换）**

| 旧名 | 新名 | 位置 | 备注 |
|---|---|---|---|
| `param_pos` | `first_call_pos` | 4808 | 字段与局部；内层 actor 调用位置 |
| `body_loc` | `spawn_pseudo_loc` | 4806 | 不要用 `pseudo_loc`：该名已被 19 处占用 |
| `casted_idx` | `frame_ptr_inst` | 1329 | bitcast 后的帧指针指令 |
| `fits_tryptr` | `fits_try_ptr` | 3359 | 上游 tag 是 `try_ptr` |
| `ptypes` | `param_tys` | 2016 | 展开缩写 |
| `child_r_ty` | `child_result_ty` | 2020 | 子帧结果类型 |
| `with_canceling` | `checks_canceling` | 664 | 是否发射 canceling 检查 |
| `case_ty` | `switch_pc_ty` | 5633 | 不要用 `pc_ty`：该名已被 18 处占用 |
| `countZPseudos` | `countResidualPseudos` | 1700 | 只数 residue tag |
| `setFresh` | `setOnce` | 3218 | 断言未设置后写入；同步 `docs/perf-baseline.md:203` |
| `clobberPseudo` | `replacePseudoWithNoOp` | 4580 | 实际改成 `dbg_empty_stmt` |
| `prologue_site` | `prologue_kind` | 375 | 是 `"spawn"` / `"call station"` 字符串 |
| `spawn_sites` | `spawn_site_count` | 10633 | 是计数 |
| `fieldIsNamedContainer` | `isNamedContainerField` | 2700 | 谓词词序 |
| `pc_end` | `params_start` | 1058 | 实为 params 组起点；sweep 需例外 `Dwarf.zig` 的同名局部 |
| `site_users` | `user_arg_refs` | 1939 | 不要用 `user_args`：`SpawnSite` 已有同名字段 |

**B. 同批但必须限定作用域（6 项，不能整文件批量）**

| 现名（位置） | 新名 | 改动点 | 不能批量原因 |
|---|---|---|---|
| `SpawnSite.error_union`（4779） | `error_union_ty` | 4779/4931/5150/5191 | `.error_union` 同时是 AIR/type tag |
| `emitParamLoad` 的 `arg_ref`（1359） | `arg_ty_ref` | 1359/1362 | 其余 `arg_ref` 是值 ref |
| `FrameLayout.audit`（1158） | `assertLayout` | 1158/1247/1255/1264/1275/10606 | `audit` 同时是 plan/self-audit |
| `reportMissedRef` 的 `word`（7010） | `payload_offset` | 7010/7012/7013 | `word` 在别处指 AIR word |
| `reportDeclineAtSource` 的 `kind`（1632） | `residual_tag` | 1607/1612/1623/1632/1634 | `kind` 是通用词，日志也用它 |
| `appendChildCall` 的 `users`（1841） | `user_arg_refs` | 1841/1847/1850 | `users` 在别处指 def-use 消费者 |

**C. 原建议的三处冲突修正**

- `body_loc → pseudo_loc` 不可行：`pseudo_loc` 已被 `DriveDecode.pseudo_loc` 等 19 处占用；
  改 `spawn_pseudo_loc`。
- `case_ty → pc_ty` 不可行：`pc_ty` 已被 18 处占用；改 `switch_pc_ty`。
- `site_users → user_args` 不可行：`SpawnSite.user_args` 已存在；改 `user_arg_refs`。
- `error_union`、`arg_ref` 也因同名异义不能整文件批量，已移入 B。

**D. 落地注意**

- A 组已用 `--allow-undeclared --dry-run` 验证：16 个旧名、107 处替换、无碰撞。
  字段和枚举变体不是 `const` 声明，所以需要 `--allow-undeclared`；边界与回写校验仍然生效。
- `setFresh` 在 live 文档 `docs/perf-baseline.md:203` 出现一次，改名时同步更新；
  `pc_end` 在 `work/zig-src/lib/std/debug/Dwarf.zig` 是无关局部，sweep 需 `--except`。
- 历史档（`docs/archive/`、`docs/sessions/`、相关 `docs/discussions/`）和本文按
  `--except` 处理；不要把历史叙述当成活引用。
- `AllocDemote.visitor`（日志 `reason=visitor`，census 工具接口）、`tag_ty`（与上游多文件同名）、
  `state_ptr` / `child_ty` / `result_ty`（多义）不放进第一批。

### 第二批：概念层（需要同步文档/工具）

- `ZSite` → `CallSite`；`plan.sites` → `suspend_sites`；`site_rank` → `suspend_ordinal`；
  `site_of` → `station_of`；`drain_sites` → `drain_owners`。
- `Survey.Slot` / `Arm` → `BodyKind`；`PseudoLoc.arm` → `body_kind`。
- `value_blocks` / `block_*` → `value_container_*`。
- `local` 帧组 → `body_slot`；`AllocDemote` → `LocalDemote`。
- `verify*`/`audit*` 收敛为 3–4 个明确动词。
- `done_id`/`yield_id`/`cont_id` → `done_label`/`yield_label`/`cont_label`。

同步点：

- `docs/glossary.md` 的锚点与定义；锚点由 `check-glossary-anchors.py` 检查。
- `work/tools/frame-bytes-census.py` 的 `DEMOTE_RE`、`SPILL_RE`、`LOCAL_RE`
  （日志字符串是接口）。
- `docs/discussions/2026-10-26-alloc-promotion-on-demand.md`、`docs/perf-baseline.md` 里引用的日志名。
- `tests-reject/` 的 `// error:` 注解（如果用户文案改了，`check-reject-annotations.sh` 会抓）。
- `check-walk-lockstep.py` 的 `ACK_ABSTAIN`（如果 `walkAbstainNote` 的 tag 集变了）。

### 第三批：设计/API 层（需要用户裁定）

- `station` → `resume_point`（大范围，但最符合成熟协程命名；stage1/GCC 都用 `resume_index`）。
- `result/ret/r` 全链路统一。
- `Z` 前缀含义收窄；`zGet...` 退役。
- `Air.zig` 的 `z_condbr`/`ZCondBr.t_id/f_id`/`ZSpawn.alloc`。
- `ActorRet` 是否保留（公开 ABI，不建议轻易动）。

不要改的：`z_fn`、`z_call`、`@yield`、`@spawn`、`@resume`、`@cancel`、`@Task`、`@task`、
`std.ztask` 的 `Task` 字段与 `ActorRet` 变体名——这些是语言/ABI 面，改动成本远高于命名收益。

---

## 9. 值得保留的好命名

- `BodyRef` / `BodyCursor`：偏移句柄 + 每次 `get()` 重算 base，名字和契约一致；
  文档里的 `bound_get` / `cursorless_loop` / `live_rewrite` / `held_slice` 是教科书级的借用纪律。
- `StoreByDef` / `LoadsByUser`：key 就是名字里的关系，几乎不可能误用。
- `FrameLayout` / `PrologueSlots` / `ChildSlot` / `FrameAccess` / `ResultPointer`：
  名词准确，分组清楚。
- `TaskHead.resolve`：动词 + 对象，且把“按名寻址 + 类型校验 + 变体序证明”的职责说全了。
- `emit*` / `append*` / `write*` 的分工：`emit` 生成语义指令，`append` 追加列表/extra，
  `write` 替换回 body；这是成熟编译器代码该有的层次。
- `assertPrologueSeeded` / `assertHookIsLastTouch`：不变量直接在名字里。
- `DeclineReason` 的“首因 sticky”设计：类型名很好（变体名需要按上面的表修）。
- `deliveryPtr` / `directDeliveryOk` / `storeDeliveryOk`：tier + 判定，读起来就是决策树。
- `ZSnapshot.capture` / `restore` / `release`：三个动作边界清楚。
- 测试名全部是描述性英文，且带断言；注释里的“为什么”写得很好。
  这次审查的结论不是“注释不够”，而是“词汇漂移”。

---

## 10. 压缩后的恢复点

如果后续会话只看到本文，按以下顺序恢复：

1. **当前状态**：只读命名审查已完成；本轮唯一改动是新增本文（docs-only，未改代码）；仓 HEAD 是 `9bf8eb14`，
   `z_lower.zig` sha256 见档头。行号只对这份文件有效；动手前先重算 sha 并重跑档头的 grep。
2. **本轮结论**：命名问题集中在四组——`site/station`、`result/ret/r`、`block/container`、
   `slot/local`；另有 `verify/audit/assert/check` 动词族和一批名不副实的字段名。
3. **下一步（若用户批准）**：先做第一批机械改名（同文件、无日志接口变化），再做第二批概念改名
   （同步 glossary、census 工具、reject 注解），最后才讨论 `station → resume_point`、
   `Z` 前缀收窄、`Air.zig` tag 改名。
4. **工具纪律**：任何批量标识符改名为 `work/tools/rename-identifiers.py`，用 `--verify-sweep`
   收口；禁止 `sed -i`。改完 `./zig fmt`、`./work/run-unit.sh`、`./work/run-tests.sh`、
   `./work/run-reject.sh`，并跑 `check-glossary-anchors.py`、`check-walk-lockstep.py`、
   `check-section-map.sh`。
5. **判据层级**：本文是 `discussions/` 参考记录，不是判据；语义以 `docs/z-spec.md` 为准，
   状态以 `docs/open-issues.md` 为准。若要转成任务，只改 `open-issues.md`，不要在本文里
   维护“已完成/待办”状态。
6. **不要丢的负面清单**：不引新代号；不把 `EXP-A`/`Plan-B`/`spawn0`/`v6` 这类历史标签
   复制到新代码；不为了“统一”去改公开 z 语法或 `std.ztask` ABI。
