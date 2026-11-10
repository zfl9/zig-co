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
> **类型合法性拒绝不列该清单**：结果位置与任务字段要求“能持有值”（`comptime-only`、无值类型如
> `noreturn`／`error{}`），任务头保留字段禁写，都是声明处的良构条件，不是被禁的构造；判据见
> `z-spec.md` §1、§5.2。

## 1. 当前 open 条目

当前 open 条目见 §1.1–§1.9（§1.10 是已核对保留清单，不列为 open）。2026-11-10 上一轮对
`src/z_lowering.zig` 的日志／schema／分类审计所发现的条目已全部关闭：序言 all-uses sweep、
promotion 分类、`log-schema` 的双向 membership、
`UsersIndex` 的放置消费者，以及历史叙事注释与 `%{d}` 格式规则；判词见 `closed-issues.md` 的同名
条目。审计基线指纹 `e1b9750e` 与当时的读数属于历史，当前水线见 §5。

本轮（2026-11-10）对 `src/z_lowering.zig` 的静默兜底做了一次盘点：156 处 `orelse`、34 处 `.?`、
57 个 `else` 分支、37 处 `alwaysAssert`、110 处 `abortCompilation` 逐类过了一遍。源码未改，基线
指纹仍是 `70564e08`；下文的行号以该指纹为准，条目实施后行号会漂，按函数名和锚点重新定位。这些
条目尚未实施，§5 的水线不代表已修复。

§2–§3 是留空的旧编号（每一项的判词都在 `closed-issues.md`），§4／§5 的引用因此不漂移。

### 1.1 `buildSuspensionGraph` 的缺边静默落空

- **位置**：`src/z_lowering.zig` 的 `buildSuspensionGraph`：`try_lowered` 的 flag／payload／try body
  （7672／7673／7675）、block／inline／loop 子体（7706）、cond 的 then／else（7711／7714）、switch
  的 case／else（7724／7728）、`repeat` 的 loop body（7742）、`switch_dispatch` 的 head（7751）、
  suspend point（7769）；以及 `fallOffBody` 的 child body owner（7558）、`containerContinuation` 的
  lowered-try payload（7572／7573）、`bodyEntry` 的越界 body id（7522）。
- **症状**：查找失败走 `continue`、`if` 无 `else` 或 `orelse no_node`，graph 少一个节点或一条边。
  `separation` 会因此把实际跨 suspend 的读答成 `one_run`，该 spill／放置的值没有拿到应有 slot。
  这不是“少一个优化”，而是放置判据读了一张不完整的 CFG。
- **机理**：`buildSuspensionGraph` 只在 `OrderWalk.walk` 成功后构建；成功的 walk 已记录每个 try 的
  flag／payload／try body、每个容器子体、每个 switch head 和每个 suspend point。miss 只能是
  body tree、plan、walk 三者不一致，程序形状造不出来。
- **修法**：这些位置改为 `abortCompilation`（bool 位置用 `alwaysAssert`）。`bodyEntry` 保留空 body
  的 `no_node`，只对非 `no_node` 的越界 body id abort；`appendEdge(no_node)` 是合法的空体和终结符，
  不动。
- **验收／回归钉**：`buildOrderWalk` 的成功路径＋全量语料；`SeparationFixture` 的 `.unknown`
  单测不变；`placement-reach`／`live-across-suspend-reach` 的每例计数逐项不变。新 abort 不应在
  语料命中；命中即说明“body 必在 walk 中”的证明有洞，先补证明或定义放置规则，不恢复静默缺边。

### 1.2 地址流丢失 tracked state

- **位置**：`LocalAddressFlow.classify`，`src/z_lowering.zig:8273`。
- **症状**：`self.states.get(tracked) orelse return .{}`。`.{}` 表示这条 use 不 access、不 escape、
  不 derive，也就是直接忽略。真实地址访问可能因此没被看到，local 留在 stack 上，resume 后读到
  旧 stack 地址。
- **机理**：`worklist` 只在 `init`（先 `states.put(local_inst, .address)`）和 `merge`（先
  `states.put(result, state)` 再 append）增长；`classify` 的 `tracked` 只来自 `worklist`。miss 只能是
  内部表丢了条目。注意 `.{}` 不是保守方向：真正的保守答案是 `.escape = true`（进 frame）。
- **修法**：`abortCompilation("local address flow lost the state of a tracked use: inst=...")`。如果
  将来真出现合法 miss，第一版兜底必须是 `.escape = true` 并附形状说明，不能继续返回 `.{}`。
- **验收／回归钉**：`local-address-reach` 的每例计数逐项不变；全量 Debug＋单测＋reject＋门。若新
  abort 在语料命中，先检查 `worklist`／`states` 的写入协议，不能把 abort 改回忽略。

### 1.3 `zInstResultReadsStayInRun` 的 pos miss

- **位置**：`src/z_lowering.zig:8606`。
- **症状**：`if (!order_walk.pos_of.contains(z_inst)) return false;`。`false` 会走 frame slot；方向是
  安全的，但静默掩盖了“z 指令不在 order walk”这个模型不一致。
- **机理**：调用者只传两类指令：`call_result_slot_requests`（`collectSites` 扫全部 body tree）和
  `yield_slot_requests`（`collectStorage` 扫全部 body tree）。`OrderWalk.walk` 覆盖 main、每个 cleanup
  及其递归子体，所以 `z_inst` 必在 `pos_of`。
- **修法**：`abortCompilation("a z instruction carrying a placement request is outside the order walk")`。
- **验收／回归钉**：`call-result-placement`／`resume-value-placement` 的每例计数不变；全量套件。
  若命中，先修 `collectStorage`／`collectSites` 与 walk 的覆盖关系，不恢复 `false`。

### 1.4 `analyzeSpills` 的 void definition

- **位置**：`src/z_lowering.zig:8041-8042`。
- **症状**：注释说 void definition 的 use 是 invariant break，代码却 `continue`。`continue` 对 void
  本身是正确结果（void 没有存储），但它把“本不该存在的 use”吞掉了。
- **机理／待证明**：users index 包含 `dbg_var_val`／`dbg_var_ptr`，而 `Walker.visit` 会读这两个 tag
  的 operand；因此“void def 的 use”可能只是 debug record，不是真正的值读。先确认 Sema 是否会给
  void definition 发 debug record：若不会，直接 abort；若会，先在 `analyzeSpills` 跳过
  `readsNothing` 的 user，再对剩余的 void use abort。
- **修法**：按上一句的证据选择“直接 abort”或“跳过 debug record 后 abort”；不要用 `continue` 同时
  承担两种解释。
- **验收／回归钉**：`spills-placement` 的每例计数不变；若存在“void call ＋ debug record”的合法
  形状，补一条用例证明它不会触发 abort，再固化跳过规则；否则用全量套件覆盖。

### 1.5 中风险：前置检查已证明不可达的静默跳过

这些位置即使改成 abort，也不会改变现有语料的结果；目的只是把“不可达”从注释变成机制。表中
“处置”一列区分本轮要收口的与已确认安全、保留原状的。

| 位置 | 当前行为 | 前面的证明 | 处置 |
|---|---|---|---|
| 11527／11584 | `collectSites` 第二／第三循环 `bodyRefFor(...) orelse continue` | 首循环 11471 已对不可读 body 返回 `decodeAirFailure("body-members")` | 收口为 `alwaysAssert`／abort |
| 11648 | `collectStorage` 的 `bodyRefFor(...) orelse continue` | `buildPlan` 的 `checkPlan` 已拒绝不可读 body（`"tabled body without readable members"`） | 同上 |
| 9292 | `collectBodyTagged` 的 `bodyRefFor(...) orelse continue` | 调用前 `checkPlan` 已通过 | 同上 |
| 8025 | `analyzeSpills` 的 `!pos_of.contains(def)` | `def` 直接来自 `order_walk.order` | 收口为 `alwaysAssert` |
| 8034 | `analyzeSpills` 的 `!pos_of.contains(user)` | `user` 来自 users index，index 只收 laid-down user（7971） | 同上 |
| 12818 | `emitSpills` 的同一检查 | 同上 | 同上 |
| 9174／9175 | `callContinuationIsPureReturn` 缺 body／site → `false` | `false` 是保留 cancel guard，方向安全；但 site 来自 body tree，缺 body 仍是内部不一致 | 保留 `false`（安全方向）；如收口，先 assert body 存在 |
| 8450／8461 | `trackedOperandState` 找不到 state → `.escape = true` | users index 报告的 tracked user 至少一个 operand 有 state；escape 是安全方向 | 保留 `.escape`（安全方向） |
| 1408 | `assertBodyShape` 的 `depth > max_body_nesting` 直接 `return` | body tree 的 nesting cap 应当先拒绝；这是自检在深层静默截断 | 保留；若要让自检不可截断，再改 abort |
| 10335 | `collectBlockTargets` 的非终止 tag `else => {}` 继续扫 | 前置条件是 emitter 已把 source `br`／`cond_br`／`repeat`／`switch_dispatch` 全部改写；残留会静默少一条边 | 待定：建议对 source control tag 单独 abort |
| 9257 | `relinkSiteArgs` 的 `getPtr orelse return` | 非 `z_call` 的 user 本来就没有调用参数表可 relink；只有 `z_call` 缺表才是 bug | 保留；当前 map 完整 |

前六行是同一批严格化，修复后的验收：全量套件＋`spills-placement`／`local-address-reach` 计数不变；
新 abort 不在语料命中。后五行中，9174／9175、8450／8461、1408、9257 本轮保留原状（安全方向或正常
分支）；10335 的 source control tag 守卫作为低优先待定项，若实施则加一个按 tag 名报出的 abort。

### 1.6 `Walker.collect` 的 OOM 被折叠成 `ok = false`

- **位置**：`src/z_lowering.zig:2637-2644` 的 `Walker.visitOperand` `.collect`；三条 caller：
  `buildUsersIndex`（7978）、`LocalAddressFlow.trackedOperandState`（8245）、
  `FrameSignature.assertFrameSignature`（11293）。
- **症状**：`list.append(gpa, operand_inst) catch return .{ .ok = false, .found = false };`。
  `VisitResult.ok` 同时表示“walker 无法枚举这个 tag”“dangling operand”“替换落在只读 walker 上”
  和“分配失败”，三条 caller 对 `ok = false` 的处理并不一致：
  - `buildUsersIndex` 转成 `instructionFailure("operand-walk", tag)`，即 `Failure.Shape.instruction`；
    用户看到的是“这个指令不支持”，不是 OOM。若 tag 不是四个已承认的 builtin，
    `walkUnsupportedNote` 还会直接 abort，OOM 变成 ICE。
  - `trackedOperandState` 直接 `abortCompilation("operand walk refused a reader the users index
    reported: tag=...")`，OOM 变成 ICE。
  - `assertFrameSignature` 直接 `abortCompilation("spawn expansion built a ... instruction the
    operand walk does not read")`，OOM 变成 ICE。
- **机理**：OOM 是环境失败，不是程序形状，也不是 pass 的不变量。它应当沿 `Zcu.SemaError` 上抛，
  最终走编译器自己的 out-of-memory 处理；当前 `VisitResult` 没有 error 通道，`.collect` 只能把
  它折叠进 `ok = false`。`visitOperand` 的注释把“caller refuses”当成 safe direction，但 safe 只
  针对“缺边不要放行”这个放置问题，不针对“把 OOM 说成 shape/ICE”这个诊断分类。
- **修法**：
  1. 首选：让 `visitOperand`／`memberOperands`／`extra`／`visitCallArgs` 返回
     `Zcu.SemaError!VisitResult`，`.collect` 用 `try list.append(...)` 传播；三条 caller 在判断
     `ok` 之前先处理 OOM，返回 `error.OutOfMemory`。`visit` 本身已经是
     `Zcu.SemaError!VisitResult`，但内层 helper 不是，改动面要覆盖所有 `walker.visitOperand(...)`
     的 `return` 和 AND 组合，不能只在 `.collect` 一个点加分支。
  2. 退路：给 `VisitResult` 加 `oom: bool`，组合处 OR，三处 caller 显式转 `error.OutOfMemory`。
     无论走哪条，都不要把 OOM 交给 `abortCompilation`。
- **验收／回归钉**：全量套件；`failure-origins`／`log-schema` 不新增事件；三条 caller 的 OOM
  分支各有明确走向。若能用 `std.testing.failing_allocator` 驱动 walker（当前没有 Sema 级
  fixture），补一条“分配失败 → `error.OutOfMemory`”的单测；若构造不出，至少把三条路径的
  `ok = false` 分支改成显式 OOM，并把“无 fixture”记为验收缺口。
- **优先级**：这是**可达**的环境失败，不是不可达路径；优先于 §1.5 的严格化，低于 §1.1–§1.3
  的放置正确性。它与“用户造不出的内部不变量”不同：触发者可以是任何一次 malloc 失败。

### 1.7 `singleValueRef` 的 comptime abort（待确认的反向风险）

- **位置**：`src/z_lowering.zig:839-843` 的 `singleValueRef`；`typeHasOnePossibleValue` 的
  `error.ComptimeReturn`／`error.ComptimeBreak` 被转成
  `abortCompilation("asked for a single value inside a comptime frame")`。
- **症状**：这是反向风险，不是静默兜底：它可能让**用户可构造的 comptime 形状**触发 abort。`singleValueRef`
  由 `paramNeedsSlot`（帧参数、spawn／call 参数、`assertParamSlotSequence`）和 `placeReads`
  （零宽 spill／container／call result／yield／zero-width reads）调用；如果 zfn lowering 在 comptime
  frame 内发生，这两个 error 会走到 abort，用户看到的是 ICE，而不是 spec 的“comptime 内原语”拒绝。
- **机理／现状**：函数注释假设“the pass asks about resolved types outside a comptime frame”，但
  这个假设只写在注释里，没有在本函数处强制。`z-spec.md` §5.2 的窄拒绝清单包含“comptime 内原语”；
  `tests-reject/rej-{zcall,spawn,resume,cancel,yield,task}-in-comptime.zig` 已覆盖各原语，但还缺
  一条“普通 zfn 调用／最短能触达 zfn body 的 comptime 形状是否在 `lowerFnBody` 前被拒绝”的确认。
  因此本条是**待确认**，不是已确认漏洞。
- **待确认／修法**：先补一个最小 reject 用例：在 `comptime` 块里调用 `zfn`（或最小能触达该 zfn body
  的 comptime 形状），确认 Sema 在 lowering 前给出 §5.2 的拒绝。若已经拒绝，保留 abort 并把注释改成
  “前端已拒绝，本条是断言”；若未拒绝，把 abort 改成正常诊断（comptime 原语拒绝），不要留 ICE。
- **验收／回归钉**：`tests-reject` 的新例（或确认现有例覆盖）；`run-reject.sh` 在 99/99 基础上加一例；
  全量套件不出现 `asked for a single value inside a comptime frame`。若保留 abort，注释必须引用
  这条前端拒绝；若改成诊断，按 `failure-handling.md` 的措辞规则命名。
- **重开／优先级**：任何新路径让 zfn body 在 comptime 分析，都应先命中 spec 的 comptime 拒绝，而不是
  本条 abort。它是低优先的“反向风险确认”，不阻塞 §1.1–§1.3 的放置修复。

### 1.8 `InstLoc.owner` 的裸 `.?`

- **位置**：共 10 处，全部在已排除 `.main` 的 arm 里：
  - `bodyContaining`：`.block_body`／`.loop_body`／`.inline_body`（5008）、`.then_body`（5009）、
    `.else_body`（5010）、`.case_body`（5011）、`.switch_else`（5013）、`.cleanup_body`（5015）。
  - `writeInstBody`：`.cleanup_body`（5122）、`.case_body`／`.switch_else`（5126）、
    `.block_body`／`.loop_body`／`.inline_body`（5134）、`.then_body`／`.else_body`（5143）。
  - `.main` 由各自的 arm 直接返回，`.try_body` 走既有的 `abortCompilation`，两者不经过 `.?`。
- **症状**：对非 main body 直接 `inst_loc.owner.?`；`InstLoc` 的文档只保证 main 的 owner 为 null。
  如果定位器或调用者将来破坏这个合同，ReleaseFast 下是未定义行为，而不是明确的 ICE。
- **机理**：`InstLoc` 的每个非 main 分支都由 `locateInstRec` 构造并带 owner；这些 arm 又都排除了
  `.main`，所以 null 只能是内部模型破损。
- **修法**：提取 `ownerOf(loc)`（或同类 helper），null 时
  `abortCompilation("located {s} body without an owner", ...)`；10 处统一走 helper。helper 的
  契约可以直接写成“`InstLoc.owner` 只在 `.main` 为 null；调用者已经排除 `.main`，所以 null 是
  定位器或调用者的内部破损”，这样 `.?` 不再需要注释解释。
- **验收／回归钉**：全量套件；`bodyContaining`／`writeInstBody` 的现有 locator 用例。其余 24 处
  `.?`（含 2 处测试断言）都是同一作用域刚 `get`／`contains` 过的局部解包，本轮不改。

### 1.9 已定待实施：promotion 判定返回 `LocalPlacement`

用户已决定（2026-11-10）：**不使用 bool + out-param，也不继续保留
`?LocalPromotionReason` 的隐式 null；用显式 union 返回结果。** 参数归参数，返回值归返回值，
调用者只接一个返回值。

- **现状**：当前树上没有 out-param：`LocalAddressFlow.decide`（8549）和
  `localPromotionReason`（8568）返回 `?LocalPromotionReason`；`null` = 留栈，`some(reason)` = 进
  frame。`SlotLayout.init`（约 11816）用 `if (try localPromotionReason(...)) |reason|` 分支，
  `null` 时把 local 放进 `local_stack`。`first_reason`／`fired` 是 flow 内部状态，不跨调用边界。
- **决定**：改成显式 union，reason 只存在于 `.frame`：

  ```zig
  const LocalPlacement = union(enum) {
      stack,
      frame: LocalPromotionReason,
  };
  ```

  `decide` 返回 `LocalPlacement`（`first_reason orelse return .stack`，有 reason 时
  `return .{ .frame = reason }`）；`localPromotionReason` 原样转交。唯一调用点
  `SlotLayout.init` 改成 `switch`：`.stack` 放 `local_stack`，`.frame` 记
  `local-promotion` 日志。没有 bool，没有 out-param，也不需要每条路径 `alwaysAssert`。
- **理由**：`?T` 虽然已经是返回值，但 `null` 的“留栈”含义只靠约定；显式 union 让
  “进帧但没 reason”“留栈却有 reason”在类型上不可表示，调用者的 `switch` 也天然穷尽。bool 方案
  要把 reason 另走 out-param／第二个返回值，正是本次要避免的范式。
- **改动面**：`LocalAddressFlow.decide`、`localPromotionReason`、`SlotLayout.init` 三处；
  `LocalAddressFlow.first_reason` 仍是内部 `?LocalPromotionReason`，保持不变；
  `PROMOTION_REASONS` 仍只 pin 两条可达 reason。
- **验收**：重建后全量 Debug／单测／reject／门；`local-promotion`／`local-promotion-also` 的
  reason 文本与计数不变；`local-address-reach` 每例计数不变。本条只记录决定，实施时按上述三处收口，
  不先改代码。

### 1.10 已核对、保留的兜底（不列为 open）

以下按当前证据是真实缺失或安全方向，不能为了“全部 abort”而改：

- `separation` 的 `.unknown`：cleanup body 的读、walk 之外的指令、suspend 没有 continuation
  （`runStart` 返回 null）；`.unknown` 已按“分离”处理。
- `readerIsEmitted` 跳过 `emitsNothing`／`store_filled`：它们不是会执行的 reader。
- `BodyPrologue.rewriteStorage` 的 `fallback_to_prologue`：drive root 多根／无根、container 在 root
  之前、同 container 的 root 不一致；这是图上的真实选择。
- main body 的 `bodyRefFromOwner` owner null、空 body／空 arm 的 `bodyEntry no_node`、body 结束的
  `fallThrough`、main body 的 `emitBody join == null`。
- `singleValueRef` 返回 null（多个可能值）、`resolveTerminalHook` 找不到 `on_finish`、
  `widerChildFrameType` 的 null 累加器、`taskTypeOfZFn`／`publishedDriveStatusTy` 的 null（调用者会
  显式转 failure）、`callTailShape` 返回 null（不是纯 return 尾）。
- `classify` 的 `else => escape`、`valueContainerStaysOnStack` 无 delivery 时比较 reads、
  `ensureScratch` 的 `runStart` null。
- `findNextExpansionInstRec`／`locateInstRec` 的 nesting cap、`assertHiddenRegionsStayTyped` 对用户
  `@memcpy` 的排除（用户可构造，不能 abort）、`reportFrameBytes` 的 `abiAlignment orelse 0`
  （诊断日志）。

所有 `Failure.Internal` 的 `decode`／`check` 路径已经是报告型 ICE：`OrderWalk.walk` 失败、
`buildPlan` 的 body-tree／plan audit、emitter 的 child／join／continuation 缺失、`decodeCallSite`、
`decodeDriveInputs`、`splitBodyParams`、`placeReads` 的 single-value、`checkLowered`／
`checkEmitOrder`／`checkEmittedBody`；`abortCompilation`／`alwaysAssert` 已经是 panic 型 ICE。
本轮没有发现“用户能造出来却被 abort”的确认问题；`walkUnsupportedNote` 的 `else => abort` 由
`check-walk-lockstep` 和 `check-tag-placement` 在构建期守住。

各条修复后的共同验收：重建后 `BUILD OK`；Debug 677/677、`./work/run-unit.sh` 82/82、
`./work/run-reject.sh` 99/99、`./work/gates.sh` 41/41；对应 `*-placement`／`*-reach` 事件逐项不变；
新 abort 不在语料命中。先做会改变放置判据的三条（`buildSuspensionGraph`、`LocalAddressFlow.classify`、
`zInstResultReadsStayInRun`），再做严格化（collect、冗余 contains、owner helper），
`analyzeSpills` 的 void definition 先取证再定。

## 4. 复现命令

```bash
./work/run-tests.sh            # 正向全量（研发期用关键词过滤）
./work/run-reject.sh           # 拒绝全量（只跑这一套语料）
./work/gates.sh                # 结构门全跑（guard 覆盖、借用审计、锁步门…；需先有 reject transcript）
./work/gates.sh --only a,b     # 迭代期只跑点名的门（与全量同一命令行、同一缓存角色与证据位置；
                               #   全量留在收口，且抽样要能看见改动面）
./work/run-probe.sh            # 探针矩阵（triage，绿即毕业）
./work/run-bug.sh              # 缺陷池（语料在 tests-bug/）
```

崩溃签名速查（当前应无输出）：

```bash
d=$(ls -td work/log/run-tests-* | head -1)
grep -m1 -oE 'z_lowering\.zig:[0-9]+|InternPool\.zig:[0-9]+|Sema\.zig:[0-9]+' "$d"/t_*.log
```

**优化面取证**（属性、循环结构、内联、跨调用转发；**不能用 `--verbose-llvm-ir`**，它是未优化 IR）：
```bash
# 优化后的模块（读数用这个）
./zig build-exe -fllvm -OReleaseFast -femit-llvm-ir=<out.ll> <case.zig>
# natural loop 读数（`print<loops>` 只打印，`-disable-output` 不落盘）
opt -passes='print<loops>' -disable-output <out.ll>
# 隔离的 LLVM 实验：手改“未优化 IR”的副本后重跑 O3，两边都过 opt，差异只能来自手改
./zig build-exe -fllvm -OReleaseFast --verbose-llvm-ir=<pre.ll> <case.zig>
cp <pre.ll> <variant.ll>                       # 手改 variant：例如给 hidden params 加 noalias
opt -passes='default<O3>' -S <pre.ll> -o <base-opt.ll>
opt -passes='default<O3>' -S <variant.ll> -o <variant-opt.ll>
```

`opt` 是系统 LLVM（本仓不附带，与 stage3 同一代：`opt-20`），只用于对**手改的** IR 做隔离实验；
它不是编译路径（“拿系统工具试一下 fork 源码”不成立，那必须走 `./work/build.sh`）。

**语料级 CFG 读数**（循环形状普查）：

```bash
ZIG_CO_NO_BATCH=1 ZIG_CO_IR=pre ./work/run-tests.sh  # 每例的 pass 产物落运行目录（约 8 GB，随目录剪）
python3 work/tools/instruments/loop-census.py  # print<cycles> + print<loops> 逐 zfn 分类，-jN 改并发
```

不叠 `ZIG_CO_NO_BATCH=1` 时模块按 batch unit 分组，`case` 列是 unit id，不是用例名。

`ZIG_CO_IR=opt` 留的是**矩阵自己那个优化级**的流水线之后，而矩阵编 Debug ⇒ 它与 `pre` 同形。
要读“优化后还剩什么”必须点名优化级，并把 pre 的 lost 逐个跟过去：

```bash
ZIG_CO_NO_BATCH=1 ZIG_CO_ZFLAGS='-OReleaseFast' ZIG_CO_IR=opt ./work/run-tests.sh <关键词...>
python3 work/tools/instruments/loop-census.py --lost-from <pre 运行目录> <opt 运行目录>
```

pre 的 lost 只有一部分是真损失：每轮都挂起的循环在 pre-IR 里有环（子调用的返回边），内联后没有。
判词与读数在 `closed-issues.md` 的「含挂起点的 zfn 循环改单入口」。

测量形状照针形存档：`tests/zcall-noinline-frame-local.zig`（未内联 `zcall` 前后的帧槽 store/reload）、
`tests/frame-addr-taken-cross-suspend.zig`（地址发布四形状）、`tests/zcall-result-placement.zig`
（结果投递三个 placement）。

## 5. 当前水线（唯一基准）

指纹 `70564e08bfda9ca3eb856ecfa7c7efbfc932f70809ffe5ad723abd92625a62a7`
（`cat build/stage3/.source-stamp`；内容指纹，`LC_ALL=C`，跨机可比）。
本指纹上的验证：**BUILD OK**；Debug **677/677 PASS**（批量 unit；`ZIG_CO_NO_BATCH=1` 不作为水线，
只用于逐例日志仪器与 keyword 隔离排障）；`./work/run-unit.sh` **82/82**；
`./work/run-reject.sh` **99/99 REJECT**；`./work/gates.sh` **41/41 pass / 0 red / 0 skip**。
本指纹上的门 `zfn-param-load` 有 15 个 pin（含 `zfn-param-cleanup-two-params`），每个 pin 的每条
形参 load 都必须有使用者（死 load 即红）；序言 all-uses sweep 排在全部放置之后。promotion 分类
收敛为两条可达理由（`crosses_suspend`／`address_outlives_run`）；alloc 或使用不在 order walk 是
内部不变量（`abortCompilation`），不是 reason；`log-schema`
同时正向与反向检查事件／字段，并把 `failure-handling.md` 的「诊断」段与 `EVENTS` 对账，
`logLoweredAirViolation` 的 call-site `fmt` 也受检；`sweep-gate-teeth.sh` 32/32（含 helper fmt 与
文档表两条新 mutation）。`no_segment`／`not_laid_down` 判据删除（不在走查 → `abortCompilation`），
`local-no-segment` 事件删除（详见
`closed-issues.md` 的「序言 all-uses sweep 排在全部放置之后」「promotion 分类收口」与
「log-schema 双向 membership 与文档表对账」，以及 `perf-baseline.md` §2.25）。
`zInstResultReadsStayInRun` 与 `valueContainerStaysOnStack` 的读侧改读 `UsersIndex`，容器投递侧读
`OrderWalk.br_targets`；`countReads` 仍是 order walk 之前的逐定义扫描（call-result 表，注释已写明）。
`placement-reach`／`local-address-reach`／`live-across-suspend-reach` 的每例计数逐项不变。
形参 reader 分类中的 body／cleanup owner／首成员／cycle container 缺项是内部不变量（abort），
序言回退只剩多根、容器在 root 之前与同 container 的 root 不一致。
历史叙事注释已改为现在时；`%{d}` 只保留给直接打印 `Air.Inst.Index` 的两条 `self-check` 行，
`@intFromEnum`／整数路径统一 `{d}`。
这些改动不改变帧版式、ABI 或放置判据本身，不落在“只有 Release* 才现形”的危险类，所以 ReleaseSafe／
ReleaseFast／ReleaseSmall **未在本指纹复跑**，不隐含通过。

语料 **677 例**、reject **99 例**、单测 **82 例**。

指纹与读数只代表**该次构建**；改动编译器源码后必须重建并重测（stale 守卫是权威判据），不拿旧指纹对账。
更早的水线与每轮的读数在 `git log -p -- docs/open-issues.md docs/zpass-open-issues.md` 里。
