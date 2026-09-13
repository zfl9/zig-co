# 2026-09-13 深夜自主推进交接（G7 修复 / G4 定性 / G2 分拣）

> 本文件记录"用户睡前授权自主推进"这一段（约 01:20–02:30）的全部动作、决策与水位。所有结论均可从
> 提交历史与台账复核；凡是需要你裁定的地方都单独列在 §4。

## 1. 起点与授权

- 起点 HEAD：`7989fadc`（递归 z_fn 诊断收官，tests 343 / reject 24 / bug 107）。
- 授权：架构/方案选择可自行决定（**选择并如实记录理由**，便于次日对齐）；拿捏不定则记录后跳过，
  先做无依赖项。
- 夜间原则：**不做编译器发射层的深水改造**（静默错码风险最高），只做可验证、可回退的项。

## 2. 完成项（按提交顺序）

| 提交 | 内容 |
|---|---|
| `3bf72f7b` | **G7 修复①**：`z_lower.zig` 叶子形状门把 `.unreach`/`.trap` 当终止 tag 放进白名单（体中部仍拒），并改掉"straight-line AIR 里不可能出现发散尾"的错注释 |
| `96eb3bf1` | **G7 修复②**：`codegen/llvm.zig` `genBody` 里 `.unreach`/`.trap` 不再"终止即 return"——发散尾之后同体还有统一出口尾（`z_label`+`ret`），return 会让这些 label 块缺 terminator（LLVM `Basic Block ... does not have terminator!`）。判据与既有 `ret`/`z_indirectbr`/`z_br` 特赦一致（`if (i + 1 < body.len) continue;`） |
| `8f1b6eb9` | G7 用例转正：`tests-bug/panic-parity.zig` → **`tests/panic-zfn-noreturn.zig`**，判据改为**进程内**：`std.debug.FullPanic` 自定义 handler，只在"panic 从被 resume 的任务抵达、消息正确、尾未落空"时 `exit(0)`（abort 的进程在 harness 里与任何 runfail 无法区分，故不采用子进程退出码对比） |
| `0aea7c3f` | 台账：G7 组退役进 "Recently retired"；tests 343→344、bug 107→106 |
| `3cffc4af` | 新绿例 **`tests/zfn-fs-write.zig`**：z_fn 内真实 fs create/write/close + defer（显式 `anyerror!void`） |
| `4859cb19` | **G4 定性**：3 例（anytype / comptime-T / fs-write 的**推断错误集**形式）移入 `tests-reject/rej-*.zig` 作 tentative NYI 钉（该 suite 的 Tentative 段重新开张） |
| `129f0c70` | 台账：item 21（IES 实现方案与风险）、reject 24→27、bug 106→103 |
| `868d5f7a` | §3.1 hygiene：`rej-call-zmodifier` 驱动对齐当前 API（两参 `@resume`、`t.state.done`）+ 补 `ztask_meta` |
| `c9260550` | 台账：§3 两行失配销账、§3.1 结项 |
| `0dbac557` | **G2 分拣①**：7 例修好转绿（`basic-done`/`basic-return`/`const-deref-binding`/`nested-3level-nosusp`/`spin-handshake-poll`/`zfn-loop-plain-call`/`zfn-loop-std-call`） |
| `c15b975d` | **G2 分拣②**：8 例删除（近重复 3 + 已修 nested-generic ArrayList 崩溃的隔离探针 5） |
| `9b2aefcc` | **G2 分拣③**：9 例补齐 helper 的 marker，暴露真实首错（8 例→G1 mix，1 例→G5 spawn-in-loop） |
| `95294759` | 台账：G2 组关闭、tests 345→352、bug 103→88 |
| `17dfe73f` | **item 22**：条件站族选 **A（扩 `arm_sites` 识别器加 join 变体）** 并记录四道门与施工要点；§4.4 补记 |
| `e575a216` | 台账：G3 **z_yield 族**形状分类（8 例），并用**探针二分**把 `atomic-store-cross` 的缺口缩到 tag（`.atomic_store_*`） |
| `b44335c6` | **修复**：`RefWalker.visit` 的 `.bin_op` 白名单补四个 `.atomic_store_*`（Sema 的 `storePtr2` 对所有 store tag 都走 `addBinOp`；walker 弃权 `ok=false` 被叶子的跨界扫描当成拒绝） |
| `5aaa720e` | `tests-bug/atomic-store-cross.zig` → **`tests/atomic-store-cross.zig`**（G3 z_yield 首例转绿） |
| `9a892586` | 台账：tests 352→353、bug 88→87（双模式全量复验） |
| `b44335c6`..`9a892586` | **G3 z_yield 首例**：`atomic-store-cross`（walker 的 `.bin_op` 白名单缺四个 `.atomic_store_*` → 弃权被当拒绝） |
| *(本次)* | **G3 z_yield 第二例**：`asm-cross`（walker 缺 `.assembly` 分支，Ref 表在 extra 的 outputs/inputs；修好也让变量成帧重写能触到 asm 操作数） |

## 3. 当前水位

| 套件 | 数量 | 状态 |
|---|---|---|
| `tests/` | **354** | **双模式全量全绿**：Debug 354/0/0/0/0、ReleaseFast 354/0/0/0/0（逐项一致） |
| `tests-reject/` | **27** | 24 by-design 守卫 + 3 tentative NYI 钉（IES）；全量 27/27，注解对账 `mismatch=0` |
| `tests-bug/` | **86** | G1 62 / G3 21 / G5 2 / G6 1（85 拒绝 + 1 runfail），已全量复验 |

关键机制结论：
- **G7（panic parity）**：普通 fn 的 `@panic` 尾可编过、运行时 panic；z_fn 现在同语义，且**不是**靠放宽守卫，
  而是补齐两处真实缺口（叶子门的终止 tag + 后端发散尾的跟随者规则）。
- **G3 z_yield 族（8→6）**：这一类“marker 泄漏”的门不是形状识别器，而是 **walker 对未知 tag 的保守弃权
  （`ok = false`）被叶子的跨界扫描当成拒绝**。已修两例＝`atomic-store-cross`（`.bin_op` 白名单缺四个
  `.atomic_store_*`）与 `asm-cross`（缺 `.assembly` 分支，Ref 表在 extra）；剩余 6 例（非 void switch 尾/
  optional 指针链/向量 shuffle 的 mask 偏移/canceling 早退/错误联合多尾）仍是白名单或分支级的活。
- **定位手法（可复用）**：① 探针二分把“门”缩到“tag”（`@atomicStore` 前后都拒、原子读却绿）；② 在 `lowerLeaf`
  插 5 个检查点 + 4 个拒绝点的 `log.debug`，一次构建即读出 `visit !ok user=atomic_store_monotonic`（插桩已回滚）。

## 4. 夜间决策与你的裁定（2026-09-13 晨）

1. **G4 = 显式限制而非 bug**：`z_fn f() !T`（推断错误集）被有意拒绝（源码注释：no half-baked states），
   用户侧写法规避即可（`anyerror!T` 或显式集合）；已把 3 例钉进 tests-reject 的 **Tentative** 段。
   **裁定（用户）：本轮不做**（工作量大且有风险）；item 21 已补**机制分析**（Zig 的 IES 是沿调用图的
   需求驱动定点闭包，且必须在**体分析之后**才存在，与 z_fn 声明期定 ActorRet/task 类型的时序相冲突）。
2. **item 22 = 条件站族选 A**：扩 `arm_sites`（单臂 site / 臂内后置码 / 非 void 子结果 + JOIN/SINK），
   不选 B（放宽组合 lowering 让"条件臂即段"）。**裁定（用户）：选 A**，已锁定，可按 item 22 的施工要点开工。
3. **G2 的 8 例改归 G1**：它们原本首错是 must-contain（因为链尾 helper 缺 marker），补上 marker 后
   暴露真实首错是 **mix**。这属于"分组纠正"，不是新问题（用户已知悉）。
4. **§4.4 两个无断言用例**（`const-deref-binding`、`zfn-loop-std-call`）：**裁定（用户）：补断言**，已完成
   （两例 kw 复验 PASS）。补 `const-deref-binding` 时立刻逮到一个**期望值认知错误**：`p` 是 `*u8` 解引用
   u32，得到的是低字节 `0x34`=52（不是整个 0x1234）——该用例的主题是解引用的**类型**（一级 slot 读），
   已按 0x34 钉住并在源码注释里写明。
5. **G7 的判据选择**：用进程内 panic handler 而非"子进程退出码对比"（ledger 原计划的提法）。
   理由：harness 只看退出码，abort 与 runfail 不可区分；进程内 handler 让判据严格且免改 harness。

## 5. 未做（有依赖/夜深）与下一步建议

| 项 | 状态 | 说明 |
|---|---|---|
| ② 条件站族 3 例 | **方案 A 已裁定**，未动代码 | 发射层改造，建议你在场时做：先 `--verbose-air` 落盘三例入场 AIR 对照，再改识别器 |
| ③ 环内站 4 例 / ④ 杂项 4 例 | 未动 | 同属发射层；④ 里 `zcall-in-if-return` 与 `zEarlyRetOf` 硬禁臂内 marker 相关 |
| G1 mix 62 例 | 未动 | 需架构裁决（"条件臂即段"/多原语共存） |
| G5 spawn-in-zfn 2 例 | 未动 | drive 层缺件（z_fn 内 `@spawn`） |
| G6 / item 17｜item 18 | 未动 | cancel×defer 泄漏；被 item 18（drain 发射崩溃）阻塞，需继续二分 |
| G3 z_yield 8（现 6） / z_resume 2 | 已修 2 | `atomic-store-cross`、`asm-cross` 已转绿；剩 6 例用同一“探针 + 插桩 + 白名单/分支”手法，**优先级应高于 ②③④** |

建议顺序（你回来后）：② 条件站（item 22 方案 A）→ ③ 环内站 → ④ 杂项 → 再看 G3 剩余 marker 形状；
G1/G5 需要架构裁定，建议单独开一段讨论。

## 6. 晨间续作（2026-09-13 上午，自主模式）

| 提交 | 内容 |
|---|---|
| `27bfe513` | **纪律补丁**：一次 bash 只做一种任务；管道会吃掉 rc 使 `&&` 守卫静默失效（见 `agent-discipline.md` §7、`conventions.md` §2） |
| *(本次)* | **fix**：叶子侧 `z_task` 就地改写改用**递归体成员收集**（`collectBodyTagged`）；**test**：`cancel-basic` 转正；**docs**：item 23 + G3 重分类 + 水位 |

结果：
- **G3 z_yield 第三例转绿**：`cancel-basic`。根因不是 walker，而是叶子把 `z_task` 改写成 `bitcast(task_arg)` 时**只扫顶层 body**，
  而 `@task().canceling` 的 `z_task` 嵌在 `if` 臂的 block 里 → 叶子虽然 `plant-ok`，`assertLowered` 发现残留 marker 后回滚。
  改用递归收集后编译+运行均绿（用例终态断言按运行时 `.canceled` 对齐，spec 5.5）。
- **`vector-shuffle-splat` 判为“弃权是安全网”**（item 23）：补上 walker 的 `.shuffle_one/.shuffle_two` 后编译通过但**运行错码**
  （GP fault 在恢复后的 `w[0]`），配对探针证明同族但与 shuffle 无关的形状（向量 var / 数组 var 直接跨挂起）都是好的 → **已回退**，守住优雅拒绝。
- **三个非标量跨挂起例组成新族**（`optional-ptr-cross`、`opt-opt-ptr-cross`、`array-union-cross`）：配对探针（把 `@yield` 移到定义前，
  或把 switch 移到挂起前只让标量跨）→ PASS，证明真因是 `leafNarrowGate` 的“**只准入标量跨挂起**”值规则。
  你已裁定：这是 **NYI（实现偷懒留的窄门）**，不是设计边界，后面要补（已登 item 24）；总目标 = 普通 `fn` 加
  `@yield`/`z_call` 即变 `z_fn`，编译运行行为正确，最小惊讶原则。
- **`zfn-erru-cancel`**：与 `cancel-basic` 同一 `z_task` 缺口，**编译已过**；剩下的只是用例断言陈旧（`.done` vs `.canceled`）——
  因该用例原意是“错误值随 `.done` 返回”，与运行时终态语义相相，需你裁定是否改指（不建议：`tests/zfn-error-union.zig` 已覆盖值路径）。
- 水位：**tests 355 / tests-reject 27 / tests-bug 85**（Debug 355/0/0/0/0、ReleaseFast 355/0/0/0/0、reject 27/27、bug 83 reject + 2 runfail 全量实测）。

已裁定：① 非标量跨挂起 = **NYI**（补进文档、登 item 24，按序推进）；待裁定：② `zfn-erru-cancel` 断言如何处置。
