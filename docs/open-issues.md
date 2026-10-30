# z-dialect 遗留问题台账（功能面 / 测试语义）

> 用途：phase-2 开工前的**功能面清零清单**。数据来源：全量 `run-tests.sh` /
> `run-reject.sh` / `run-probe.sh` / `run-bug.sh`，以及结构门 `gates.sh`。
>
> **核心目标（用户复述，一切判断的总纲）**：**普通 `fn` 直接改成 `zfn`、加 `@yield` 或 `zcall`
> 就应该能编译、能跑对**——最小惊讶原则。凡本台账里出现"只准入 X"的记述，一律读作 **NYI（暂未实现）**，
> 而不是"设计边界"。只有 spec 的窄拒绝清单（defer/errdefer 内挂起、comptime 内原语、递归）是经用户
> 决策的**语义性**拒绝；其余任何拒绝都是待办。
>
> **历史不在这里**：已关闭条目的过程记录在 git log + `docs/sessions/`；本文件只保留**活状态**
> （待办事项、现行设计依据、可复现命令）。条目编号已随引用清零全部退役
> （2026-09-29），各节以实名标识，不再新造编号。
>
> **水线历史不在这里**：本节只记**当前**水线。历史指纹用
> `git log -p -- docs/open-issues.md docs/zpass-open-issues.md` 查（两个路径都给，才覆盖改名前后），
> 单条用 `git log -S '<fingerprint>'` 反查；每次改动的读数另见
> `docs/archive/2026-10-28-zlower-review-ledger.md` 的 D 记录。

---

## 0. 现行契约

> **范围纪律（用户明确）**：本轮工作**只优化 `z_lowering.zig` 内部实现**（帧统一 / 发射器统一 /
> 扁平化 / 判定与发射分离），**不是重构或推翻 `z-spec.md` 的语义**；zfn ABI、`ZTaskContext`、
> `Result`/`ResumeArg`、两原语与禁 mix 规则、以及既有测试期望**一律不动**。判据是
> “**行为等价的实现更简单**”。

> **std ↔ pass 契约面**：`lib/std/ztask.zig` 是**人能改的源语声明** ⇒ pass 对它的依赖一律
> **按名证明、失败即响亮拒降**，不靠“记得同步”。现四条：① Task 头 5 个保留字段（`entry`/`alloc_align`/
> `alloc_size`/`state`/`canceling`）**名 → 声明 index**；② 这些字段的**类型形状**；③ `state` 的 **5 个变体序**
> （`spawning/yielded/resuming/done/canceled`）—— 以上三条在 `TaskHead.resolve`，每个 zfn 解析一次；
> ④ `DriveStatus` 的 **2 个变体序**（`yielded`/`done`）—— 在 `Sema.getZDriveStatusTy`。
> 帧侧不需要名字表：帧元组是 pass **自己造**的，无外部声明可改序。

> **2026-10-27 用户复核（解除 BLOCKED）**：`docs/sessions/2026-10-27-evening-ztask-port-gap-handoff.md`
> §2 把五条语义列为“需用户裁定（BLOCKED：不要自行改 spec / 实现）”—— 全局单一 `Result`、
> 全局单一 `ResumeArg` ＋ root-only `ZTaskContext`、禁 mix（`@yield` ＋ `zcall`）、终态规则
> （不可重驱 / 挂起不可 free / 关机策略）、`init`/`on_finish`/`free` 的形状约束。
> 用户当场确认：**这五条都是预期内的设计，不是缺口、不是待办** —— 与本节“一律不动”一致。
> 那份交接保留为**参考**（逐条写了证据、与 C++ ztask 的差异、实测的 head 成本：`Result` 换 64B
> 结构 ⇒ head 32 → 96），但**不再带阻塞含义**；port 时按现行契约实现，不要为“更顺手”去放宽。
> 冻结历史不改写，故新状态只记在这里。

### 诚实边界（原路线图，已退役）

* 曾有两处被写错的“缺口”，已改正：① `yield` 之后的尾巴**不是缺口**（leaf 协作式、comp 强制回卷 ⇒ 规格如此）；
  ② loop/if/switch 内挂起点**早已被守卫**（关卡无条件，且已有 pin 覆盖）。
* 版本串/指纹只代表**该次构建**；改动编译器源码后必须重建并重测（stale 守卫是权威判据，不拿指纹对账）。

---

## 1. 现行机制（勿删）

这三条没有"完成"的一天 —— 它们是承重结构，删掉就会静默失去一道保护。

### 守卫覆盖工具

`work/tools/gates/check-guard-coverage.sh`（守卫文案 vs `tests-reject/` 注解差集）由
`work/gates.sh` 调用；白名单见 `work/tools/gates/guard-coverage-allowlist.txt`
（源码形状到不了的兜底）。

### 函数末 drain 防御

comp 退休路上的末关卡是**防御性加固**：按构造不可达，失效条件一旦成立它就从“冗余”变“必需”。
论证与沿革见 git 历史与 2026-09-13 前后 sessions。源码注记见 `z_lowering.zig` 里 `drain` 相关的
注释（用 `grep -n 'drain' ` 定位；**本处曾写死行号，已随文件增长而错位**，故不再写）。

### LLVM 后端 NYI 看守

`codegen/llvm.zig` 的 `todo(` 真臂（1 处转发除外）属**上游缺口**，非本 pass 引入；语料 0 命中。
已定性四族：inline asm 非法约束/重名 5 处（命中即拒非法程序）；饱和浮点 3 处、向量移位标量 rhs 5 处、
bitcast 向量↔零长数组 2 处（Sema 先拒，到不了后端）。本轮不动（LLVM-only 目标）。
复查命令：`grep -n "\.todo(" src/codegen/llvm.zig`（应得真臂 + 1 转发）。

---

## 2. 已关闭问题的判词（防重犯）

这些条目不再待办，但**判词和回归钉子要留着**：它们的价值是让下一个人不重做一遍，并且知道
去跑哪个钉子。过程细节（谁在哪个提交、怎么定位的）在 git log 与
`docs/archive/2026-10-28-zlower-review-ledger.md`。

| 问题 | 判词（一句话） | 回归钉 |
|---|---|---|
| zfn 推断错误集 | 运行时实例逐位同显式泛型（DriveStatus 机器返回），每实例另立 analysis-only 影子（用户 payload）经上游原生路径解析该集，双键注册同一 EU；`Air.typeOf(.call)` 动态派生 ⇒ 实例必须是机器类型 | `tests/zfn-inferred-errset-{comptime-type,anytype,comptime-errpath}-cross.zig`；原 reject 双实例同 Result 写法按 payload-exact 语义不可满足，已删 |
| 条件恢复点族 | 旧识别器随旧发射器全删，问题自行消解，**无需实施** | `tests/zcall-arm-family.zig` |
| `@shuffle` / `@splat` 跨挂起 | walker 弃权是安全网；槽指针按自然对齐后整类收口 | `tests/vector-shuffle-splat.zig`、`tests/shuffle-const-bound.zig` |
| 非标量值跨挂起 | 普通 `optional`/`union`/`struct`/`array`/`vector`/`error_union` 值跨挂起走同一 spill 路 | `tests/erru-*-cross.zig`、`tests/nested-region-aggregate-cross.zig` |
| `z_resume` 是否受限 | **曾记错并已更正**：禁混用的是 `zcall` ＋ `@yield`，`@resume` 的位置在 spec 里是“任意” ⇒ `@yield` ＋ `@resume` 的体一直在降 | `tests/leaf-drives-tasks.zig`（跨自身挂起持子任务句柄、两次 `@resume`、`@cancel` 读到 `.canceled`） |
| 用户写 `.entry` | 保留头五字段读放行、写禁；报文按字段点名。已知边界（非漏洞）：经函数参数逃逸的指针、`@memset` 一类绕过 store 的写需要别名分析，前端没有 | `tests-reject/rej-task-head-field-store.zig`、`rej-task-head-whole-store.zig`、`rej-task-state-payload-store.zig` |
| 递归 zfn 诊断 | 直接自调用报专用诊断 ⇒ 属**语义性**拒绝，不是 NYI | `tests-reject/rej-zfn-recursive.zig` |
| `switch ... continue :label` | 真支持：`loop_switch_br` 降成可降级容器，操作数进帧槽，头部分派 `load 槽 → switch_br`，`switch_dispatch` 存槽回跳；槽随帧存续 | `tests/switch-continue-*.zig` 全族 |
| 宽分派形状悬崖 | `checkLowered` 的 `max_bodies = 1024` 被"每个挂起点一臂"的合法宽度命中；它不是工作量上界而是**形状悬崖**，走查本就线性 ⇒ **删上界**。凡再遇到"内部上界把合法宽度/深度读成形状"的写法，按本条办：删上界，或换成语义判据，并补回归钉 | `tests/many-suspend-points-wide-dispatch.zig`（`inline for` 展开 1100 个挂起点，跑对 `done=8`） |
| tuple 槽的声明对齐只在严格更高时记录 | 版式对声明值取 floor（`max(类型自然对齐, 声明值)`），因此"声明值 == 自然对齐"的写入只增元数据、不改布局。两个记录点（over-aligned local、child 槽装最严子帧）共用 `FrameLayout.requireSlotAlign`，判据只能写在它里面并带上槽类型的 natural，否则后加的调用点会重演"每个带 zcall 的帧都挂 `any_aligned_fields`" | `z_lowering` 单测「a slot records a declared alignment only when it exceeds its type's own」、`tests/frame-align-child-mixed.zig` |
| tuple 的 declared align 是下界 | 它与 struct field 的 `align` **不是同一种语义**：后者可降低自然对齐，tuple 的 declared 只升不降。`Key.TupleType.aligns`、`TupleTypeInit.field_aligns`、`FrameLayout.aligns` 的注释按 floor 陈述；照 struct 语义去实现或描述，写出的代码与 `Type.zig` 三处实现相反 | 文档项，无运行时钉子；布局语义钉在 `Type.abiAlignmentInner`/`fieldAlignmentInner`/`structFieldOffset` |
| 上游文件里 fork 标识符的 `z` 标记位置 | 标记挂在**名词**上、动词在前（`getZTaskInfo`/`noteZYield`/`recordZCallEdge`），纯名词短语可以 `z<名词>` 开头（`zCallExpr`）；判据是**主语是不是方言概念**，不是代码属不属于 fork（通用 helper 不带，如 `currentBlockTerminated`/`fgIsUnused`）；`zir<Tag>`/`air<Tag>`/`write<Tag>` 这套拼法只给 tag handler | 规则在 `conventions.md` 命名节；`check-glossary-anchors.py` 与 `check-guard-coverage.sh` 随 `gates.sh` 跑 |

### 2.1 现行否决与重开判据

下面四条是**现在**的裁定，不是待办。重开只认"重开判据"一栏写的证据；"顺手做一下更干净"不是理由。

| 主题 | 裁定 | 理由 | 重开判据 |
|---|---|---|---|
| 参考扫描窗口改类型派生 | 不做 | 假命中要求解码值过 `toIndexAllowNone`，而它只收 bit 31 置位的值；最常见的 `ty_pl` 两字段 bit31=0 ⇒ 结构上不可能。四个代表用例命中 0；扫描是 O(zfn 数 × air_len)，远在噪声之下。收益≈0，代价是 221 行 tag→成员映射表及其守卫 | 实测到一例真假命中（成员尾部遗留字节被当成 ref），且该 decline 可归因到这一层 |
| 槽位复用（body_slots／spills 共享槽） | 不做 | 全语料上界 **942 B**（494 body，0.95 B/帧），且 **80.6% 的 body 只有 0 或 1 个 body 槽**，共享对它们无意义 | 语料形状改变：出现大宗"多槽且槽宽差异大"的 body（新应用面带来的常态形状，不是更细的读数） |
| 无关半边抽成纯函数 ＋ 手写坏体单测 | 不做 | 这半边没有已知缺陷；抽取只买到可测性，而端到端语料 ＋ 验证器 ＋ 注入闸已经在压它；抽取还要维护第二套计划形状（手写坏体必须与真实计划同形） | 在 CFG／支配／可见性里发现一个语料抓不到的缺陷，且成因是这半边不能独立调用 |
| 语义 oracle（解释 plan 对照发射体） | 不做 | 1–2k 行 ＝ 计划语义的第二实现；它能抓的四类（丢标签／形状不符／支配／对齐）已由验证器 ＋ 四种注入 ＋ 13 道闸的红路径实证覆盖，且没有它独有的错误类被命名 | 先点出一个编译期 ＋ 执行测试都抓不到、只有独立解释器能抓的错误类 |

判词的完整论证与实测读数在 `docs/archive/2026-10-28-zlower-review-ledger.md`，按标题检索：
参考扫描窗口的类型派生、槽位复用的上界、验证器弧线的两项否决。

---

## 3. 待办事项

### zfn 零位运行期形参的帧槽错位（open，正确性）

**状态**：open（2026-10-28 记录；本轮未改编译器源码）。

| 项 | 内容 |
|---|---|
| 症状 | 合法的 `zfn` 带**运行期单值形参**（`void`、`struct {}`、`[0]T`、单变体 `enum`/`union(enum)`，以及 `anytype`/泛型 `T` 实例化成这些）时：`void` 与单变体 `enum`/`union` 编译期 ICE；`struct {}`/`[0]u8`/泛型 `T` 静默算错；零位参数后面跟 `*u32` 时运行时空指针崩溃。站点还会向帧外写（越界 store）。不是干净拒绝，也不在 spec 的窄拒绝清单里。 |
| 机制 | `Zcu/PerThread.zig` 的 `analyzeFnBodyInner` 只给**运行期且不止一个可能值**的参数发 `.arg`；帧布局（`SlotLayout.init`/`splitBodyParams`）和 callee 加载（`BodyPrologue.rewriteStorage`）按 `.arg` 序列建槽/取槽。站点（`emitSpawnFrame`/`emitChildCall`）却按**完整声明实参列表**的 `1 + arg_pos` 写/读帧，中间出现单值参数后槽号整体错位。`assertPrologueSeeded` 只按 `args.len` 检查“字段 1..n 有 store”，不比较帧字段类型/上界，因此没有兜住；并且它要求每个实参都有 store，反而促成了非法的 `void`/零位 store。 |
| 影响 | 合法程序静默错码/内存不安全/编译器崩溃；违反 spec “普通 fn 改 zfn 加 `@yield`/`zcall` 即应编译运行正确”与 `failure-handling.md` 的“零静默错”。正确性优先于性能工作。 |
| 复现 | `./work/run-probe.sh zfn-param`。当前读数（2026-10-28）：`pass=2 reject=0 compiled=0 runfail=7 timeout=0 crash=4 (total=13)`。最小样例：`tests-probe/zfn-param-empty-spawn.zig`（空 struct 首参，done=1，期望 11）、`tests-probe/zfn-param-void.zig`（ICE）、`tests-probe/zfn-param-empty-pointer.zig`（null 解引用）、`tests-probe/zfn-param-generic-zero-type.zig`（泛型 `T = Empty`，0，期望 10/20）。 |
| 修法 | 见 `docs/discussions/2026-10-28-zfn-param-support-review.md` §5：调用实参数组保持完整（codegen 的 `ParamTypeIterator` 用它定位隐藏三元组）；帧槽只给 `typeHasOnePossibleValue` 为 null 的参数；站点用两个游标（`arg_pos`/`slot_pos`），spawn 与 zcall 都跳过单值参数的 store/load；站点和 callee 共用同一谓词；`assertPrologueSeeded` 改传槽数并增加字段上界/类型检查；callee 的 `.arg` 序列本来就是槽序列，布局不改。 |
| 验收 | 13 个 `zfn-param-*` 探针全 PASS；新增正向用例（spawn/zcall、首/中/末、指针、泛型/anytype、comptime 控制）进 `tests/`；`./work/run-tests.sh`、`./work/run-reject.sh` 全绿；`--verbose-llvm-ir` 不再出现整帧之后的 GEP 或 void store/load；纯 comptime 参数帧仍 `params=0`。 |
| 回归钉 | 当前 `tests-probe/zfn-param-*` 是 triage 钉子；修复落地后按 `tests-probe/README.md` 转进 `tests/`，并把本条目移入 §2 的已关闭表，按现有格式写症状 + 机制 + 钉子，不新造编号。 |
| 非目标 | 普通参数“每个参数一个帧槽、未做首段寄存器/按需落帧”的优化；全局单一 `Result`/`ResumeArg`；`@typeInfo` 暴露隐藏 ABI 参数；hook 禁止 comptime 形参。均不在本条目内。 |

### zfn 零位值存储路径触发 LLVM zero-bit lower（open，正确性）

**状态**：open（2026-10-28 实测；本轮未改编译器源码）。

| 项 | 内容 |
|---|---|
| 症状 | 合法的零位值进入 z lowering pass 创建的结果/容器 store 时编译期崩溃。已确认：`zst-return-one-enum`、`zst-zcall-one-enum`（单变体 enum）、`zst-scalar-u0-return`、`zst-scalar-u0-zcall`（`u0` 标量）、`zst-scalar-union-runtime-return`、`zst-scalar-union-block`（runtime 单变体 union）、`zst-scalar-array-u0-runtime-return`（runtime `[1]u0`）、`zst-scalar-packed-u0-runtime-return`（runtime zero-bit packed struct）。字面量控件 `zst-return-one-union`、`zst-scalar-array-u0-return`、`zst-scalar-packed-u0-return` 仍 PASS，说明 PASS 可能只是 OPV/void 折叠，不是后端安全。 |
| 机制 | `airStore` 在零位 store guard 之前先 `resolveInst(rhs)`，于是 `lowerValue`/`lowerType` 先撞上零位：`u0` 标量走 `lowerBigInt -> intType(0)`；单变体 union 走 `lowerType(union) -> lowerType(enum tag) -> lowerType(.u0_type)`；`[1]u0` 走 `lowerType(array child)`；zero-bit packed struct 走 `lowerType(backing int)`。`emitRetArm` 只跳过 `.void_value`，`emitBrArm` 的 `isValueCarrier` 只排除 `void`/`noreturn`，`emitChildCall` 对非 void 子结果仍建立结果指针；`emitSpawnFrame`/`emitChildCall` 的参数槽和 `emitSpills` 也没有按零位过滤。这些 store 在 `FuncGen.store` 的 `!hasRuntimeBits` 短路之前已经触发值 lower。结果指针还有一条同层缺陷：`emitSpawnResultOperand`/`emitDriveCalleeOperands` 只在结果类型是 `.void_type` 时传 typed null，零位非 void 结果仍取 `state.done` 地址；`emitChildCall` 的 `deliveryPtr` 没有零位分支，可能回退到本层 caller 的 `result_ptr`（而不是传 null）；callee 的 `void_result` 也只判 `.void_type`，仍会创建 `ResultPointer` 并 store。 |
| 影响 | 合法程序编译崩溃，不是干净拒绝；违反 spec “普通 fn 改 zfn 加 `@yield`/`zcall` 即应编译运行正确”。字面量 PASS 还会掩盖回归，导致错误的验收结论。逐步透传父函数的 result 指针还会把子结果写进错误的层级；零位结果应传 null 而不是复用父 result 位置。 |
| 复现 | `./work/run-probe.sh zst-scalar- zst-consumer- zst-yield-enum-call zst-yield-empty-store`。当前读数（2026-10-28）：`pass=12 reject=3 crash=6 (total=21)`。崩溃探针：`zst-scalar-u0-return`、`zst-scalar-u0-zcall`、`zst-scalar-union-runtime-return`、`zst-scalar-union-block`、`zst-scalar-array-u0-runtime-return`、`zst-scalar-packed-u0-runtime-return`。 |
| 修法 | 所有 z lowering pass 创建的零位 store 都不发射，并把使用点取该类型的 OPV 常量：`emitRetArm`、`emitBrArm`、`emitChildCall` 的直写、`emitSpawnFrame`/`emitChildCall` 的参数槽、`emitSpills`。不要只在 LLVM 后端给 `intType(0)` 或 `lowerType(.u0_type)` 加守卫，因为零位值仍需要 OPV 语义；也不要只修 enum，union/array/packed/u0 都会从不同入口撞上。结果指针按三态处理：有位结果用真实指针；零位且有 OPV 的结果传 typed null，callee 不建 `ResultPointer`、不 store，所有读者取 OPV；零位且无值（`noreturn`/空 enum/空 error set）走 unreachable/拒绝。每个 `zcall` 只使用本层 caller 的投递位置（本层 result location、容器 slot、store 目标、stack/frame slot），父 `result_ptr` 回退只允许服务于本层 `.result` direct delivery，不能作为零位或无目标结果的默认值。零位 composite 的 `ret_ptr`/`ret_load` 与高对齐地址语义要单独处理，不能简单当成 void。 |
| 验收 | 上述 6 个崩溃探针 PASS；`zst-return-one-enum`、`zst-zcall-one-enum` PASS；runtime 控件 `zst-scalar-u0-local`、`zst-scalar-u0-field`、`zst-scalar-u0-volatile-store`、`zst-scalar-array-u0`、`zst-scalar-packed-u0`、`zst-scalar-enum-local-call` 不回归；零位 OPV 结果的子 `call` 第三参是 typed null，callee 不产生 result store/load；普通消费者仍得到正确 OPV；`./work/run-tests.sh`、`./work/run-reject.sh` 全绿；IR 中不出现 `i0`/void store/load 或零位数组/packed 的 lower。 |
| 回归钉 | 当前 `tests-probe/zst-return-one-enum.zig`、`zst-zcall-one-enum.zig`、`zst-scalar-u0-return.zig`、`zst-scalar-u0-zcall.zig`、`zst-scalar-union-runtime-return.zig`、`zst-scalar-union-block.zig`、`zst-scalar-array-u0-runtime-return.zig`、`zst-scalar-packed-u0-runtime-return.zig` 是 triage 钉子；字面量版本只作控制组。修复后转进 `tests/` 并移入 §2 已关闭表。 |
| 非目标 | 零位 `@yield`/`zcall` 值在普通消费者处的物化（另有条目）；零位 loop switch 的过严拒绝（另有条目）；零位运行期形参的帧槽错位（另有条目）。 |

### 零位 yield / zcall 值在普通消费者处未物化（open，NYI/正确性）

**状态**：open（2026-10-28 实测；本轮未改编译器源码）。

| 项 | 内容 |
|---|---|
| 症状 | 合法的零位值被普通消费者使用时，z lowering pass 以验证器错误拒绝：`zst-yield-empty-use`（`@yield()` 的 `Empty` 传给普通函数）、`zst-zcall-empty-two-uses`（`Empty` 结果被两个普通调用使用）、`zst-consumer-single-call`（只有一个普通调用也失败）、`zst-yield-enum-call`（单变体 enum `ResumeArg` 传给普通调用）报 `emit-verify-dominance`；`zst-consumer-br-two`（两个 `br` 消费同一零位结果）报 `emit`。`zst-consumer-optional-wrap`、`zst-consumer-volatile-store`、`zst-yield-empty-store` PASS，但分别是 Sema 折叠/空操作，不能证明消费者完整。 |
| 机制 | `PlanTables.collectStorage` 把 `!hasRuntimeBits` 的 `z_yield` 放进 `zero_width_yields`，但 `BodyPrologue.placeYieldReads` 只处理 `yield_slot_requests`，使用点没有被改写成任何值；`PlanTables.collectSites` 对 `!child_result_ty.hasRuntimeBits` 的 `z_call` 结果不建槽，`uses` 又只统计 `br`/`ret`/`store`，普通调用实参和其他消费者不进入交付决策。单次普通调用已经足以留下未定义的 `z_yield`/`z_call`；两个 `br` 则在 `uses` 上触发拒绝。 |
| 影响 | 合法程序被干净拒绝（不是静默错码），但与“普通 fn 改 zfn 即可工作”的目标冲突；如果绕过验证器，后续会出现未定义值。 |
| 复现 | `./work/run-probe.sh zst-yield-empty-use zst-zcall-empty-two-uses zst-consumer-single-call zst-consumer-br-two zst-yield-enum-call`；当前读数（2026-10-28）：`pass=0 reject=5`。 |
| 修法 | 零位值必须有物化路径：对 `!hasRuntimeBits` 且 `typeHasOnePossibleValue != null` 的 yield/call 结果，把所有读者改写成该 OPV 常量；不要只跳过 slot。`uses`/读者统计不能只覆盖 `br`/`ret`/`store`，应通过 `OrderWalk.users` 或等价索引覆盖普通调用实参、容器/可选/错误 union 包装、地址/比较等所有读者。无值类型（`noreturn`/空 enum/空 error set）走 unreachable/拒绝，不能当 OPV。 |
| 验收 | `zst-yield-empty-use`、`zst-zcall-empty-two-uses`、`zst-consumer-single-call`、`zst-consumer-br-two`、`zst-yield-enum-call` PASS；`zst-yield-one-enum`、`zst-yield-zero-array`、`zst-zcall-empty-discard`、`zst-zcall-empty-ret`、`zst-zcall-empty-store`、`zst-consumer-optional-wrap` 不回归；IR/验证器不再出现未定义的 `z_yield`/`z_call` 使用点。 |
| 回归钉 | `tests-probe/zst-yield-empty-use.zig`、`zst-zcall-empty-two-uses.zig`、`zst-consumer-single-call.zig`、`zst-consumer-br-two.zig`、`zst-yield-enum-call.zig`；修复后转进 `tests/` 并移入 §2 已关闭表。 |
| 非目标 | 零位值的结果/容器 store ICE（另有条目）；普通非零位结果的按需落帧优化。 |

### 零位 loop switch 带 case item 被拒绝（open，过严拒绝）

**状态**：open（2026-10-28 实测；本轮未改编译器源码）。

| 项 | 内容 |
|---|---|
| 症状 | `tests-probe/zst-loop-switch-one-enum.zig` 是合法程序：操作数为单变体 enum，`switch` 有一个 `.only` case 并通过 `continue :sw .only` 回边。当前报 `z lowering pass could not lower z_yield: body-walk-loop-switch-zero-width`，在进入 codegen 前被拒。同一类型的普通 `switch`（`zst-switch-one-enum.zig`）PASS。 |
| 机制 | `Emitter.emitSwitch` 对 `loop_switch_br` 的零位操作数有显式分支：有 case item/range 时直接 `declineStep("body-walk-loop-switch-zero-width")`，理由是无法对一个零位值发比较。单变体类型有唯一值，比较应折叠成常量分支，而不是拒绝。 |
| 影响 | 合法程序被拒绝；不是错码，但违反最小惊讶原则。 |
| 复现 | `./work/run-probe.sh zst-loop-switch-one-enum`；当前 `REJECT`。 |
| 修法 | 对单值零位操作数，按 OPV 折叠 case 选择/直接分支；只有无值类型才按 unreachable 处理。保留普通 `switch` 的零位路径不回归。 |
| 验收 | `zst-loop-switch-one-enum` PASS；`zst-switch-one-enum`、`tests/switch-continue-void-operand.zig` 不回归。 |
| 回归钉 | `tests-probe/zst-loop-switch-one-enum.zig`；修复后转进 `tests/` 并移入 §2 已关闭表。 |
| 非目标 | 普通 switch 的零位比较（当前实测 PASS）；零位返回/yield/zcall 的物化（另有条目）。 |

### `emit_step` 把验证器名与 body-walk 名一起送进用户报文（open，诊断质量）

**状态**：open（2026-10-28 记录；`caf4ce55` 的已知保留，本轮未改）。

| 项 | 内容 |
|---|---|
| 症状 | `DeclineReason.emit_step` 的 payload 原样进入用户报文，于是 `body-walk-*` 这类内部步骤名也会出现在源码诊断里，例如 `z lowering pass could not lower zcall: body-walk-tag`；验证器失败则显示 `emit-verify-dominance` 一类名字，读起来像“用户的形状不支持”，实际是编译器自检失败。 |
| 机制 | `emit_step` 一个字段同时承担两个受众：`Emitter.declineStep` / `declineStepTag` 写入 body-walk 步骤，`checkEmittedBody` / `checkSlotAlign` 写入验证器步骤；`reportDeclineAtSource` 对两者都直接打印 step。`work/tools/gates/check-zverifier-teeth.sh` 又要求注入失败的报文点名具体自检，四个注入里三个经 `emit_step`（`duplicate` / `dominance` / `align`），`drop-label` 走 `gateFail`。 |
| 影响 | 用户看到内部步骤而不是可行动的原因；验证器自检失败被措辞成源码形状问题。gate 的精确性因此绑住了所有 body-walk 步骤，而不只是验证器步骤。 |
| 修法 | 拆成两个 variant：`emit_verify_step`（验证器专用，保留在用户报文里，措辞明确为编译器自检失败）与 `emit_walk_step`（body-walk 专用，只进 debug log；用户报文用通用措辞，若要说得更具体则随 variant 携带 tag，而不是只带 step 名）。`assert-lowered` / `emit` 兜底也归 debug-only 或通用措辞。`check-zverifier-teeth.sh` 不需要改，因为 `emit-verify-*` 仍然可见。 |
| 验收 | 用户报文不再出现 `body-walk-*`；`emit-verify-*` 仍被四个注入点名；`run-reject.sh`、`check-zverifier-teeth.sh` 全绿；如新增 body-walk 拒绝夹具，其注解钉住人话而非内部步骤。 |
| 非目标 | 不把 gate 改成读 debug log（那会让用户报文退化成 `emit` 而 CI 仍绿）；不删除验证器名；不在本条内改 `DeclineReason` 之外的诊断结构。 |

### zfn 内的优化面缺口（open，优化质量）

**状态**：open（2026-10-29 派发形状审查记录；四项都不影响正确性）。

审查结论：派发形状本身是对的（入口 = `load pc` + dense `switch`，无 `blockaddress`/`indirectbr`；
`zcall` 与 `@spawn` 首驱都是直接调用，同 module 内可被 LLVM 内联）。下面四项是同一份审查里
落在优化面的缺口，按修法风险从低到高排：

| 缺口 | 症状与机理 | 修法 | 验收 |
|---|---|---|---|
| `@branchHint` 丢失 | `Air.CondBr` 带 `branch_hints`，`Air.ZCondBr` 只有 then/else label；`emitCondBrArm` 与 `emitSwitch` 都没把原 hint 带过去，入口 dispatch 也是零 hint ⇒ zfn 内 `@branchHint(.unlikely)` 不产生 `!prof` | `Air.ZCondBr` 加 hint 字段，`appendZCondBr` 接收并透传，两个发射点从原 AIR 取；入口 dispatch 保持 none | 同形普通函数与 zfn 的 `br` 带同样的 `!prof`（探针形状见 `docs/discussions/2026-10-29-zfn-lowering-dispatch-and-optimization-review.md` §5.4） |
| 用户 `switch` 降成比较链 | `emitSwitch` 对 `switch_br`/`loop_switch_br` 统一发 item 级 `cmp` + `z_cond_br`（range 用两条比较 + `bool_and`）⇒ 未优化 IR 是 O(N) 链，靠 LLVM 把比较链恢复成 `switch` 或 range check；审查覆盖的三个形状都恢复了，但不是所有形状有保证 | 常规 `switch_br` 直接发 master `switch_br`，case 体用 `z_br` 到标签（与入口 dispatch 的 `appendZSwitchBr` 同构）；只有 `loop_switch_br` 需要比较链 + 帧槽 | IR/汇编对照（Debug 与优化构建各一份）＋ `tests/switch-*` 全族不回归 |
| 循环内挂起让 loop 多入口 | resume 的 switch case 直接跳进循环体，loop header 不再支配 latch ⇒ `print<loops>` 报不到 natural loop，`LoopInfo` 依赖的 LICM/unroll/vectorize/loop-idiom 都不作用于该循环。**只影响"多轮才挂起一次"的循环**：每轮都挂起的循环在单次 drive 内本来没有回边 | 先量：真实语料里有多少 zfn 循环是"多轮才挂起"；收益成立才设计 loop-aware lowering | 先出 `print<loops>` 统计读数，再谈实现 |
| hidden params 无 `noalias`/TBAA | task/frame/result 是 `*anyopaque`/`?*anyopaque`（align 1）且无 `noalias` ⇒ LLVM 不能证明 `zcall` 子调用不碰 caller frame 的其他槽，跨调用的帧槽 load 不能转发；`task.entry` 的 load 也不能在 resume 循环里 hoist | 先证别名契约再加：`@spawn` 的 result 指向 `task.state.done` **内部**，task 与 result 重叠 ⇒ 不能对两者都加 `noalias`；更稳的一步是把"entry 不可变"表达成 LLVM 可读的属性 | 跨 module、未内联的 `zcall` 上，caller store → callee → caller reload 的往返消失（探针形状见同文档 §5.3） |

**复现**：`work/tools/gates/check-dispatch-shape.py`（派发形状）＋上表两处引用的探针形状。

**非目标**：帧版式 padding 重排（`docs/perf-baseline.md` 已论证收益 ≤4%）；头部大小随 `Result`/`ResumeArg` 增长（设计取舍）。

### 跨 `-M` module 的 `zcall` 不内联（open，待裁定）

**状态**：open（2026-10-29 探针记录；当前构建的行为，不是 z lowering 的语义）。

| 项 | 内容 |
|---|---|
| 症状 | 同一 Zig module 内（同 root 下的 `@import`），`zcall` 的 lowered zfn 可被内联、链可折叠成一个函数；用 `-Mdep` 分模块时，优化后 IR 仍保留 `call fastcc i1 @dep.leaf`，尽管 `dep.leaf` 与 caller 都在最终 module 里且是 `internal fastcc`、无 `noinline`。 |
| 机制 | 不在 `zcall` lowering 里：pass 发的就是直接调用。差异出在 module 边界与内联时机；本次只确认了现象，机制未定案。 |
| 影响 | 依赖 `zcall` 链折叠的热路径，跨 package/module 边界时掉出该假设。不是错码。 |
| 修法 | 先定案"为什么这个构建里 LLVM 不跨 module 内联"，再决定是否给 `zcall` 边加内联提示；后者要跟代码膨胀一起权衡。exported zfn 的形状也未测。 |
| 验收 | 跨 `-M` 的两个模块在优化构建下二选一：call 消失，或保留 call 且给出机制结论。 |
| 回归钉 | 暂无（探针未入库；形状写在同文档 §5.3）。 |
| 非目标 | 同 module 内联（已成立：`tests/zcall-result-three-tier.zig` 的优化后 IR 里 `multi_yield` 被完全内联）。 |

### aligned tuple 的边界收敛（open，潜在错码）

**状态**：open（2026-10-29 对齐审查记录）；三条**当前都不可达**，因为用户源码构造不出
"字段声明对齐超过自然对齐"的 tuple，而 frame tuple 只经指针使用。一旦内部 frame tuple
出现在下列通道上，它们是静默错位而不是响亮失败。

| 面 | 症状与机理 | 修法 |
|---|---|---|
| `lowerValue` 的 zero-bit 顺序 | tuple 常量路径在 `fieldAlignment`/`forward(offset)` **之前**就 `continue` 跳过零位字段；而 `lowerType` 是"先 forward + 插 padding，再决定是否推进 offset"，`structFieldOffset` 同构 ⇒ 带 declared align 的零位字段既不插 padding 也不计入 `big_align`，末尾 padding 可能偏小，`assert(llvm_index == llvm_len)` 在 ReleaseFast 下失去意义 | 把零位判断移到对齐与 padding 之后，与 `lowerType`/struct 的常量分支同构；退路是在该分支对 `aligns.len != 0 && 零位` fail-loud |
| 非 LLVM 布局读者 | `link/Dwarf.zig` 的 tuple 成员偏移、`codegen/c/Type.zig` 的 `alignas`、self-hosted `codegen/aarch64/Select.zig` 与 `arch/x86_64/CodeGen.zig` 的 tuple 聚合读写都仍按 `abiAlignment` 手工算 | 改为 `fieldAlignment`/`structFieldOffset`，与 LLVM 主路径共用规则；最低成本是在这些分支对 `aligns.len != 0` 显式未支持 |
| `@typeInfo` 的 tuple 分支 | `Sema` 的 `.@"struct"` → `.tuple_type` 路径用 `Type.fromInterned(field_ty).abiAlignment(zcu)` 填 `StructField.alignment`，不是 `fieldAlignment` ⇒ 反射值与布局不一致（同一行对 struct 的 `align(N)` 也一样） | 统一走 `fieldAlignment`，或在注释里写明"aligned tuple 是内部类型，不进入 `@typeInfo`" |

**复现**：三条都要先构造内部 aligned tuple 才能触达，属代码走查结论；逐行定位见
`docs/discussions/2026-10-29-task-frame-alignment-and-tuple-align-review.md` §3.3/§3.4。

**修法纪律**：fail-fast 优先 —— 能让不支持的路径响亮拒绝，就不要让它按自然对齐静默算。

**验收**：`Type.zig`/`InternPool.zig`/`z_lowering.zig` 补 aligned tuple 的单测（`getTupleType` 的 all-`none` 归一化、hash/eql、extra 回读；`abiAlignment`/`structFieldOffset`/`abiSize` 在"声明 < 自然""声明 > 自然""零位字段在中间/末尾"三种形状下的期望值）；普通 tuple 的行为与字节不变。

**回归钉**：暂无（上述单测即钉子）。

**非目标**：把 tuple 的 declared align 变成 struct 字段 `align` 那样的可降语义（spec 已定为 floor，见 §2）。

结构裁决与重开判据见 §2.1；审查过程的原始记录在
`docs/archive/2026-10-28-zlower-review-ledger.md`，差异处置批次在
`docs/archive/2026-10-28-upstream-diff-review-dispositions.md`。

---

## 4. 复现命令

```bash
./work/run-tests.sh            # 正向全量（研发期用关键词过滤）
./work/run-reject.sh           # 拒绝全量（只跑这一套语料）
./work/gates.sh                # 结构门全跑（guard 覆盖、借用审计、锁步门…；需先有 reject transcript）
./work/run-probe.sh            # 探针矩阵（triage，绿即毕业）
./work/run-probe.sh zfn-param  # 零位形参已知失败批（§3 的“zfn 零位运行期形参的帧槽错位”），修复前不应全绿
./work/run-probe.sh zst-        # 零位返回值/局部量/yield/zcall 结果批
./work/run-probe.sh comptime-param-  # comptime 形参位置批
./work/run-bug.sh              # 缺陷池（现为空）
```

崩溃签名速查（当前应无输出）：

```bash
d=$(ls -td work/log/run-tests-* | head -1)
grep -m1 -oE 'z_lowering\.zig:[0-9]+|InternPool\.zig:[0-9]+|Sema\.zig:[0-9]+' "$d"/t_*.log
```

---

## 5. 当前水线（唯一基准）

指纹 `6198f2deb5d40e0e3f8f9bec0391118a7430599020ab31ba86091d3563c7ec61`
（`cat build/stage3/.source-stamp`；内容指纹，`LC_ALL=C`，跨机可比）。
最近一次验证（2026-10-30，工具树重组之后，增量重建）：全量正例 **563/563**
（runfail 0、crash 0、timeout 0）、编译器源码全量单元 **71/71**、拒降 **70/70**
（`./work/run-reject.sh`）、形状矩阵 **156/156**（`./work/run-shape.sh`，`SHAPE OK`）、
结构门 **29/29 pass / 0 red / 0 skip**（`./work/gates.sh` exit 0，**24 秒**；含新增的 `log-hygiene`）、
门的负例扫描 **14/14**（`./work/tools/gates/sweep-gate-teeth.sh`）。同一次运行同时答复了原先挂者的问题：
Arch 主机（GCC 16 + 显式 target triple）的 `--full` 自举链当前树为绿，`-lc` 用例
（`tests/zfn-cimport.zig`，经 `run.sh` 的 `*cimport*` 分支传 `-lc`）也 PASS，故 `.sframe` 那条挂账
可关（见 §5 末的提醒，已改为完成记录）。
上一条水线 `2a5ea71e…`（命名批次）：全量正例 **563/563**、`z_lowering` 单元 **23/23**、定向正例
**132/132**、拒降 **70/70 ＋ 26 门 exit 0**，读数时点为 2026-10-30。
再上一条（`fcfeb178…`，同主题首轮）：单元 23/23、定向 128/128、拒降 70/70 ＋ 门 exit 0，全量未跑；
再上一条（`1a2af6eb…`，tuple 槽对齐批次）：正例 **563/563**、拒降 **70/70 ＋ 门 exit 0**、单元 23/23。
上一水线记录（2026-10-27 D184）：`enumFieldRef` 统一取任意 enum 的第 n 个字段（14 处：1 声明 ＋ 13 调用），参数改为 `enum_ty`；doc 按机制陈述（并去掉 9/13 这个会腐烂的计数）。**全量四腿**：正例 **563/563**
（558 ＋ 4 探针转正 ＋ 1 新钉子）、拒降 **70/70 ＋ 26 闸**、单元 **70/70**、探针 **8 ＋ 1 例文档化崩溃**。
（前一条水线 `74c2b48c…`，D183 `Task.fromCtx`；再前 `f3373619…`，D182 文档收口。
两次中间构建的读数分别为 563/563 与抽样 13/13＋12/12，完整记录见
`docs/archive/2026-10-28-zlower-review-ledger.md` 的 D182–D184。
更早的水线在 `git log -p -- docs/open-issues.md docs/zpass-open-issues.md` 里。）

> **2026-10-28 探针池变更**：新增 13 个 `zfn-param-*` 已知失败探针（§3 的“zfn 零位运行期形参的帧槽错位”），
> `./work/run-probe.sh zfn-param` 当前为 2 PASS / 7 RUNFAIL / 4 CRASH。上面的“探针 8 ＋ 1 例
> 文档化崩溃”是本次变更前的读数；正例/拒降/单元已在 2026-10-29 重测，探针仍是 triage 读数，
> 完整四腿水线待零位缺陷修复后重测。
> **2026-10-28 ZST/comptime 探针读数**：第一批 `./work/run-probe.sh zst-` 为 **18 PASS / 3 REJECT / 2 CRASH**（23 例，含一个名字匹配的 comptime 探针）；runtime/consumer 第二批为 **12 PASS / 3 REJECT / 6 CRASH**（21 例，字面量 PASS 已发现是 OPV 折叠的假阳性）；两批合并的 `./work/run-probe.sh zst-` 为 **30 PASS / 6 REJECT / 8 CRASH**（44 例）。`./work/run-probe.sh comptime-param-` 为 **5/5 PASS**。`zfn-param` 仍为 **2 PASS / 7 RUNFAIL / 4 CRASH**，参数帧槽错位尚未修复。正例/拒降/单元已在 2026-10-29 重测；探针读数仍是 triage，不是新基线。

> **Arch 主机复核（已完成，2026-10-30）**：本条原为挂账——上面的指纹只在家侧（Ubuntu 24.04／GCC 14.2）
> 验过。现在 Arch 主机（GCC 16、glibc 2.44、binutils 2.47）上的一次 clean `./work/build.sh --full`
> 已把它跑完：① 自举链在当前树仍绿（`-DZIG_TARGET_TRIPLE` 由 `gcc -dumpversion ≥ 16` 自动选中，
> 即 x86_64-linux-gnu.2.39 显式 triple）；② 当年 `.sframe` 链接失败的触发姿势
> `stage3/bin/zig build-exe <test> -lc` 仍 exit 0（`tests/zfn-cimport.zig` 经 `run.sh` 的 `*cimport*`
> 分支带 `-lc` 跑，全量矩阵 PASS）。指纹随之为 `fe8b5883…`（见本节首段）。
> 三种错误措辞的分层判据（`fatal linker error` = stub linker／`error in <f> (.sframe)` = 旧 GNU ld／
> `unknown ... type` = LLD）与取证清单保留在
> `docs/discussions/2026-10-27-sframe-crt-link-failure-attribution.md` §6 —— 那次只验证了当前形状，
> 判据本身以后每次改 target/crt 选择都还用得上。

---

## 6. 交接状态（2026-10-30）

**当前结论**：命名主题已完全收口，三份记录各管一面——§6.6.9（`z_lowering` 逐节盘点）、
§6.6.10（上游侵入面的标记规则与首轮处置）、§6.6.11（同面复核的十九项与复核通过清单）。
水线 `fe8b5883…` 现在是全绿：全量正例 563/563、拒降 70/70、结构门 27/27、单元 23/23（全量 71/71）。
矩阵与门是两条命令（`./work/run-reject.sh`、`./work/gates.sh`），门的退出码不再混进矩阵的退出码。

**下一步**（全部与命名无关）：取 §3 的第一条「zfn 零位运行期形参的帧槽错位」（正确性，13 个用例
里 pass=2 / runfail=7 / crash=4）。同一族的另外三条（零位 store 触发 LLVM zero-bit lower、
零位值在普通消费者处未物化、零位 loop switch 过严）共享用例形状，先修第一条可以把判据定下来，
再依次推进；`emit_step` 报文拆分是诊断质量问题，可独立做。三个优化/边界项排在后面：
zfn 内 `@branchHint` 等优化面缺口、跨 `-M` module 的 `zcall` 不内联（待裁定）、aligned tuple
边界收敛（fail-loud 优先）。

### 6.1 已完成：AIR tag `z_cond_br`

命名审查 §6 的最后一个 tag 拼写项已落地。上游 `Air.Inst.Tag` 的复合 tag 用 snake_case
（`cond_br`、`switch_br`、`loop_switch_br`、`switch_dispatch`），本仓原 tag 是唯一缺少
词间下划线的 z tag；现在统一为 `z_cond_br`。`ZCondBr` 类型名与 `appendZCondBr` / `writeZCondBr`
函数名保持不动：它们遵循类型/函数的命名方式，不是 AIR tag 字面量。

改动覆盖 14 个源码文件、`work/tools/gates/check-operand-audit.py`，以及 `docs/z-spec.md`、
`docs/conventions.md`、`docs/glossary.md` 和本台账。AIR dump 的计数现为
`z renderings: z_yield=12 z_call=5 z_cond_br=21`；验证见 §6.6.8。

### 6.2 命名审查的处置（2026-10-28，§6.6 改判除外）

六个命名重构提交：`6dfecd34`（拒绝/日志动词）、`9aa556b6`（body 表、谓词、drive call）、`fbc6b701`
（一概念一名：slot/frame/alloc 家族、label、snapshot）、`a35ff36c`（`Air.Inst.Index` 一律 `_inst`、
偏移与序号留 `_idx`；`ZCondBr.t_id/f_id` → `then_label`/`else_label`）、`e4621b80`
（`ZSpawn.call/alloc` → `call_pseudo`/`allocation`；`Type.zAbiHiddenStart`）、
`a3d8f890`（改名工具 `--allow-merge`）。

审查提过但 2026-10-28 **明确不采纳**的项，附理由（再次提及时先读这一节）。其中
`zGetTaskInfo` 的保留结论已在 2026-10-29 改判，见 §6.6。

| 建议 | 决定 | 理由 |
|---|---|---|
| `TaskHead.result_ty` 等拆成 `task_result_ty`/`fn_result_ty`/`payload_ty` | 保留 `result_ty` | 结构体名已经限定角色，前缀是冗余；`resolved_fn_result_ty` 只简化为 `resolved` |
| `ResultPointer.result_ptr` → `result_ptrs` | 保留 | 该字段就是「结果指针」这一个指针，复数形式反而误导；真撞名的是校验参数，已改 `result_ptr_inst` |
| `hint_bag_count`/`hint_bags` | 保留 `bag` | 上游 `Air.zig` 0.15.2 自己的词，改名会让 port diff 与上游词汇分叉 |
| 全文件 `_idx` → `_inst` 扫荡 | 按语义二分 | 指令值（`Air.Inst.Index`）用 `_inst`，偏移/序号/InternPool 索引用 `_idx`（上游同构：`block_inst` vs `field_idx`） |
| `Recall*` → `ResumeCall*` | 用 `DriveCall*` | 该发射路同时服务 resume 与 cancel |
| `ZSpawn.call` → `zcall` | 用 `call_pseudo` | `zcall` 是关键字，但 tag `z_call` 不是，直接写 `.z_call`；且 `z_call_inst` 已被 pass 用作 `Air.Inst.Index`，Ref 字段同拼写会重演 `state_ptr`/`state_ptr_idx` 事故 |
| `BaseRefs.null_opt` → `opt_null_ref` | 用 `null_opt_anyopaque_ref` | 限定词顺序的问题让位给「说清是哪种指针」；`opt_anyopaque_ty` 组的后缀已统一 |
| 用户可见诊断前缀 | 统一为 `z lowering pass` | 诊断与 `tests-reject/` 夹具一起改；代码注释前缀用 `// z-dialect:`；活文档的总体名称用 `z dialect`（见 §6.6） |
| `z_lower` 内部类型/工具带 `Z` 前缀（如 `ZSite`、`ZSnapshot`、`ZFnRecord`） | 去掉 `Z` | 审查结论：`Z` 只给方言/ABI 与 AIR tag；内部已是 `CallSite`/`AirSnapshot`/`FnLoweringRecord`/`ChildBodies` |
| `dev.Env.llvm_only` 加 z 标记 | 保留自然拼写 | 它出现在用户可见的 `-Ddev=llvm_only` 上，fork 身份由 doc 注释标明 |

`spawnSkipSite` 的步骤串（`"zcall-ref-not-an-index"`、`"not-a-zcall"`、`"zcall-not-located"`）
是日志值而不是标识符，暂留；若哪天统一，按同族写成 `z-call-*` 并把 `check-*` 工具与用例头一起改。

### 6.3 验证读数（z_cond_br 批次，历史）

- `./work/build.sh --incremental`：OK（2026-10-29 09:48，源指纹 `f8a4ca5b…`）。
- `./work/run-unit.sh z_lowering`：22/22。
- `./work/run-tests.sh`：563/563 PASS。
- `./work/run-reject.sh`：70/70 全拒，机内门 exit 0；
  `z renderings: z_yield=12 z_call=5 z_cond_br=21`。
- 静态门（随 reject 运行）：`anchors=92 stale=0`、`walk lockstep`、`body-container lockstep`、
  `tag placement`、`air-data lockstep`、`delivery ladder`（`total=4/2/7`）、`source doc refs`。
- 当前读数见 §6.6.8；本批 tag 拼写不改行为。

### 6.4 注意

- 日志键是硬接口：旧日志目录仍可读，但旧键名不再被新工具解析；重新生成 census 时必须重跑测试。
- `emit_step` 的验证器名/body-walk 名共用问题见 §3，尚未实施拆分。
- `rename-identifiers.py --scope-lines` 使用 1-based 行号，行号只在当次文件状态下有效；后续文件增长时不要复用旧范围。
- `check-walk-lockstep.py` 的 `ZSpawn` 行钉的是五个 Ref 字段与 `init_args_len` 的**位置和数量**，
  字段改名（`call_pseudo`/`allocation`）不影响它；改动顺序或数量才会红。

### 6.5 回家接续

1. 命名审查主体已收口；§6.6 的 z 命名对齐、参数配对与 tag 顺序已落地。之后按 §3 的顺序处理零位缺陷，
   起点是“zfn 零位值存储路径触发 LLVM zero-bit lower”与“零位 yield / zcall 值在普通消费者处未物化”。
2. 先跑 `./work/run-probe.sh zst-`（30 PASS / 6 REJECT / 8 CRASH，字面量 PASS 是 OPV 折叠假阳性，
   不能当验收）。
3. 不要为了通过测试弱化 `check-zverifier-teeth.sh`；`emit_step` 的修法是拆
   `emit_verify_step` / `emit_walk_step`，不是删验证器名。

### 6.6 z 命名对齐（2026-10-29，已落地）

> 本节记录 2026-10-29 的对齐结论与落地结果。`docs/discussions/` 是历史参考，不再改写；
> 验证读数见 §6.6.8。

#### 6.6.1 z 标记的位置

`z` 不是机械前缀或后缀，而是**方言限定词**：放在被限定的名词前，说明这个名词属于 z 方言。

- 跨文件 helper（Sema/Zcu）用 `verb + Z + Noun` 或 `Noun + OfZFn`：
  - `getZDriveStatusTy`：Sema 按名解析 `DriveStatus`，再证明变体序
  - `zGetTaskInfo` → `getZTaskInfo`
  - `zGetTaskInfoInner` → `getZTaskInfoInner`
  - `zGetTaskTypes` → `getZTaskTypes`
  - `zRecordUserRetTy` → `recordZUserRetTy`
- 明确保留原名，不再为了规则而改名：
  - `zUserRetTyOfCallee`、`zUserRetTyOfInnerCall`、`Zcu.zUserRetTyOf`：原名已经自然，`getZ...` 反而累赘。
- 按动词前置规则改名：`zGetLabelBlock` → `getZLabelBlock`（LLVM 私有 helper，但保持与 `getZ...` 家族一致）。
- `z_lowering.zig` 的内部 helper 按语义决定；需要保留方言限定词时用 `Noun + OfZFn`：
  - `zFnTaskType` → `taskTypeOfZFn`
- 内部字段/局部名按语义选择：源级构造用 `zfn`/`zcall` 复合词（如 `zfn_stack`、`zcall_edges`）；表示 AIR/ZIR tag 数据的名称用 tag 拼写（如 `z_call_count`、`z_call_inst`）。
- 禁止把裸 `zfn`/`zcall` 当标识符：`zfn`/`zcall` 会成为关键字；只能用作 `zfn_stack` 这类复合名。
- 关键字 `z_fn` → `zfn`、`z_call` → `zcall`；**AST/ZIR/AIR tag 仍保留 `z_xxx` 下划线形式**
  （`.z_yield`、`.z_call`、`.z_cond_br` 等）。关键字是 token，tag 是内部 IR 名，两者独立。
- z tag 一律直接写 `.z_*`，不再使用 `@""` 转义；只有关键字本身作为枚举成员/标识符时（如测试里的 `@"zcall"`）才需要引号，那是语言规则，不是 tag 拼写。
- 硬切：旧关键字立即失效，不保留兼容别名。当前仍是原型期、尚未 release，不背兼容包袱。
- 源文件 `z_lower.zig` 改为 **`z_lowering.zig`**；模块别名、工具默认路径、日志/文档中的文件路径同步。
- `z_lowering.zig` 的唯一 public 入口是 **`lowerFnBody`**：它对每个已分析函数体运行（普通函数也要展开 `@spawn`/`@resume`/`@cancel` 伪指令），不只是 zfn；模块 namespace 已经限定 z，函数名不再重复 z 前缀。
- `Type.zAbiHiddenStart`：只描述 z ABI 的隐藏尾起点，不把实现机制写进 ABI 名；`getZLabelBlock` 与 `getZ...` 家族一致。

#### 6.6.2 “z lowering pass / z-pass / zlower”的散文名称

候选：

| 候选 | 适用层级 | 评价 |
|---|---|---|
| **z dialect** | 总体 | 推荐；短，能同时涵盖语法、ABI 和运行时扩展 |
| **z extension** | 语法/功能扩展 | 可以，但比 dialect 窄 |
| **z coroutine dialect** | 需要强调协程语义时 | 精确，但偏长 |
| **z stackless coroutine extension** | 文档首次定义时 | 更精确，不适合高频重复 |
| **z lowering pass (`z_lowering.zig`)** | 编译器组件 | 只用于描述 pass，不作为整个方言名 |
| **z task runtime** | 运行时部分 | 只用于描述 task/runtime 层 |

建议规则：

- 总体名称：**`z dialect`**（中文“z 方言”）。
- 编译器组件：**`the z lowering pass (`z_lowering.zig`)`**。
- 运行时：**`z task runtime`**（需要时）。
- 用户诊断统一为 `z lowering pass`；`tests-reject/` 夹具、注释与门槛脚本已同步。
- 代码注释前缀：`// z-pass:` → `// z-dialect:`，与总体名称统一；历史文档不动。
- `zlower`：只保留在历史文件名/工具名中，不再用于新散文。
- 不再使用该旧称。

#### 6.6.3 `CallArg` 参数配对（已完成）

同意把并行数组合成一条记录，`CallSite` 与 `SpawnSite` 一起统一：

```zig
const CallArg = struct {
    ref: Air.Inst.Ref,
    ty: Type,
};
```

- `CallSite.args: []CallArg`：`ty` 是 callee 的形参类型，用于子帧参数槽。
- `SpawnSite.user_args: []CallArg`：`ty` 是实参自己的类型，用于 spawn frame 的参数槽。
- `SpawnSite.user_args` 与 `CallSite.args` 现均为 `[]CallArg`；`init_args` 仍是单独的 ref 列表，不参与配对。
- 执行后同步 `PlanTables.deinit`、`relinkSiteArgs`、`localUseIsPlainAccess`、`emitChildCall`、
  `BodyPrologue.redirectUses` 等读取点。

#### 6.6.4 `verify*` 家族按失败通道拆分（已完成）

| 现名 | 失败通道 | 目标名 |
|---|---|---|
| `verifyLoweredAir` | panic/ICE | `assertLoweredAir` |
| `verifyBody` | panic/ICE | `assertBodyShape` |
| `verifyEmittedBody` | bool / decline | `checkEmittedBody` |
| `verifySlotAlign` | bool / decline | `checkSlotAlign` |
| `FrameSignature.verify` | panic/ICE | `assertFrameSignature` |
| `VerifyVisibility` | 辅助类型 | `DefinitionVisibility` |

规则：`assert*` 失败 panic；`check*` 返回 bool/原因并允许调用方 decline；`report*` 只报告。
`z_lowering.zig` 内不再用 `verify*` 作为动词。`check-zverifier-teeth.sh` 的脚本名暂时保留，避免把 gate 名和函数名绑死。

#### 6.6.5 谓词命名保留

`emitsNothing`、`readsNothing`、`tagIn` 保留，不机械改成 `is*`：

- `emitsNothing`/`readsNothing` 描述行为结果，不是状态谓词；`isEmissionless` 之类反而不通顺。
- `tagIn` 是集合成员 helper，`isTagIn` 读起来别扭。

本项记为“已评估、明确保留”，以后不再当作命名遗漏重开。

#### 6.6.6 zfn / task / drive 术语

术语定案如下：

- `zfn`：源级函数（关键字）。
- `lowered zfn`：一个 zfn 经 z lowering 后得到的单一机器函数；它带 zfn ABI，返回 `DriveStatus`。
- `lowered body`：lowered zfn 的函数体。普通函数被原地展开的 body 不叫 lowered zfn。
- `task`：运行期实例（`@Task()`）。
- `drive`：一次进入 lowered zfn 的调用；`@spawn` 的首驱、`zcall` 的每个 callee、`@resume`/`@cancel` 都是 drive。
- `DriveStatus`：一次 drive 的返回状态，只有 `yielded`/`done`。它是 per-call 状态，不是 task 生命周期：嵌套 callee 的 `yielded` 由 caller 的 zcall 恢复点接住并继续上抛，只有 root drive 把它写成 `Task.state.yielded`；嵌套 `done` 把结果交回 caller，只有 root drive 结算 task 的 `.done`/`.canceled`。
- `zfn ABI`：lowered zfn 的隐藏参数尾（task/frame/result）与 `DriveStatus` 返回约定。
- `root zfn`：`@spawn` 的目标 zfn；其 lowered zfn 由 `Task.entry` 指向。

`resume function` 只作为 LLVM 的 ramp/resume 拆分外部概念引用，不作为本项目术语；`@resume`、resume point、`ResumeArg` 保持原名。历史文档仍可保留旧词，活跃树不再使用。

- GCC 把 lowering 后的状态机函数作为协程实现；本项目的对应词是 lowered zfn。

#### 6.6.7 执行顺序（已完成）

1. `docs/conventions.md` 的 z 标记规则与散文名称已更新。
2. `CallArg` 配对（`CallSite` + `SpawnSite`）已落地。
3. `zGet*`/`zFnTaskType` 改名已落地；`zUserRetTyOfCallee` 等保留原名。
4. 关键字 `z_fn`/`z_call` → `zfn`/`zcall` 已硬切，parser、render、ZON、测试与文档同步。
5. 内部 `is_z_fn`/`z_fn_*` 字段已改名；源级 `zcall_edges` 保留，tag 数据字段用 `z_call_*`；AIR/ZIR tag 保持 `z_*`。
6. `verify*` 家族已按 §6.6.4 拆分并同步文档/工具。
7. `z_lower.zig` → `z_lowering.zig`，路径与模块别名同步。
8. public 入口 `lowerFnBody`；ABI 隐藏尾起点 `zAbiHiddenStart`；`getZLabelBlock` 与 `getZ...` 家族一致。
9. 用户诊断 `z pass` → `z lowering pass`，源码、reject 夹具、注释与门槛脚本同步。
10. z tag 引号清零；只有关键字作为枚举成员的测试夹具保留必要的 `@"zcall"`。
11. 工具/指标/测试局部术语清理完成；公开 ABI 类型改为 `DriveStatus`，ctx 恢复 helper 改为 `from_ctx`，活跃树不再使用旧词。
12. AIR/ZIR tag 声明与列举按逻辑序重排；tag 数据字段统一为 `z_call_*`，源级 `zcall_edges` 与 `spawnSkipSite` 日志键保留。
13. 验证见 §6.6.8。

#### 6.6.8 验证读数（顺序/命名批次）

- `./work/build.sh`：OK（2026-10-29 18:08，stage3 `f209f58e…`）。
- `./work/run-unit.sh z_lowering`：22/22（2026-10-29 18:09）。
- `./work/run-tests.sh`：563/563 PASS（2026-10-29 18:09）。
- `./work/run-reject.sh`：70/70 全拒，机内门 exit 0（2026-10-29 18:15）；`rej-spawn-skip-ctx-none` 已钉住 `z lowering pass could not lower`。
- `work/tools/gates/check-guard-coverage.sh`：guards=49 covered=37 gaps=0 allowlisted=12 pins=16；`tests/drive-status-encoding.zig` PASS。
- `z renderings: z_yield=12 z_call=5 z_cond_br=21`；`check-zverifier-teeth.sh` 4 个注入仍被点名；glossary anchors=101 stale=0。
- 日志 scope 同步为 `z_lowering`：`--debug-log z_lowering`，工具与文档已一起切换。

#### 6.6.9 命名审查的逐节盘点（已收口）

审查文档 `docs/discussions/2026-10-28-zlower-naming-review.md` 是参考记录，状态以本节为准。
盘点口径：旧名要从活跃树（`src`、`lib/std`）消失还不够，替换名必须真的存在且语义对得上；
跨文件项另核门禁（`check-walk-lockstep.py`、`check-operand-audit.py`、`check-glossary-anchors.py`、
`check-source-doc-refs.py`）与 `census-frame-bytes.py` 的日志接口。

| 章节 | 原指控 | 现状与取证 |
|---|---|---|
| §2 历史代号 | `EXP-A`/`Plan-B`/`v6`/`spawn0`/`ar value`/`frame_off`/`cur_body`/`parts 4 through 8`/`Phase one`/`Phase two` | 活跃树 0 处。文件头改为具名导航图并配 `check-section-map.sh` 双向校验（比原建议的"只留当前导航图"多一道闸） |
| §2.1 诊断标签 | `@tagName(decline)` 泄到用户文案；变体按 `shape` 命名 | `survey_reason`/`plan_reason`/`walk_tag`/`emit_step`/`drive_step`；`spawn_shape` 改结构化 `spawn_skip: SpawnSkip{ step, cause }`，`cause.frame_too_large` 带三个可行动的字节数。`@tagName(decline)` 只剩 debug 日志一处 |
| §2.2 `walkAbstainNote` | 对所有 abstain tag 返回 `null`，名字许诺不存在的措辞 | 选了"补措辞"：4 个 abstain tag（wasm 1、GPU 3）各有人话；`check-walk-lockstep.py` 报 `abstain=4`，与实现覆盖的 tag 数一致 |
| §3.1 `site`/`station` | `site` 兼指六种角色，`station` 是自造隐喻 | `station` 全仓 0 处，族名 `CallSite`/`YieldSite`/`SpawnSite`；`plan.sites`→`suspend_sites`、`site_rank`→`suspend_ordinal`、`drain_sites`→`drain_owners`、`site_users`→`user_arg_refs`、`prologue_site`→`prologue_kind`、`spawn_sites`→`spawn_site_count`。`site_of` 没按原建议改 `station_of`（`station` 已退役），实际是 `call_site_of`。glossary 的 `site` 定义重写为"识别期静态记录"，过期的 `arm_sites`/`loop_site`/`switch_site` 一并删除 |
| §3.2 `result`/`ret`/`r` | 五种拼法 | 三组采纳（`child_result_ty`、`result_ptr_inst`、`ActorRet`→`DriveStatus`），两组否决，见下 |
| §3.3 `child`/`recall`/实参 | `recall` 是"回忆"；实参六名一物 | `recall`→`drive_call`（`DriveCallOperands`/`emitDriveCall`）；平行数组合成 `CallArg{ ref, ty }`，`ptypes` 因此不再需要存在；`users`→`user_arg_refs` |
| §3.4 `block`/`container` | `value_blocks` 装 loop/inline block | `value_containers`/`valueContainerPtr`/`valueContainerStaysOnStack`/`PseudoTarget.container`；`block_stack` 只剩上游 SPIR-V 的真 block stack |
| §3.5 `slot` 四义 | `Survey.Slot`、输出参数、`hook_slot` | `Slot`→`BodyKind`；`declineMark(first_reason)`；`hook_slot`→`hook_insts`；`slot` 只剩帧/存储槽义 |
| §3.6 三套 body-kind | `Survey.Slot`/`Arm`/`CondArm` 同域三拼 | 合成 `BodyKind`（`main`/`block_body`/…/`switch_else`/`drain_body`），`Arm`/`CondArm` 计数 0，`PseudoLoc.body_kind` |
| §3.7 动词族 | `verify*` 混合 panic/bool，`audit*` 五种通道 | `fn verify*` 计数 0：`assert*`（panic）/`check*`（decline）/`decline*`（标记）/`report*`（诊断）/`audit*`（只剩三个可选诊断） |
| §3.8 `local`/`promotion` | 帧组叫 local；`spill promotion` 方向矛盾 | 帧组 `appendBodySlot`/`bodySlotBase`/`has_body_slots`；`LocalDemote`/`localStaysOnStack`；日志改 `local demote:`/`spill placement:`/`body slot placement:`，`frame-bytes-census.py` 三个正则同步（并兼容旧组名 `locals`） |
| §3.9 `users` 双义 | 调用实参 vs def-use | 实参一律 `user_args`/`user_arg_refs`；`UsersIndex`/`UsersCursor` 保留（真 def-use） |
| §3.10 `actor` | z_fn 体叫 actor | `actor` 在 `src` 与 `lib/std/ztask.zig` 计数 0；公开 ABI 枚举改 `DriveStatus`（强于原建议的"先别动"） |
| §4 名不副实 | 整表 | 逐项核对：旧名 0 且替换名存在（`frame_ptr_inst`/`params_start`/`buildPlan`/`surveyBodyRefFor`/`bodyContaining`/`ownedBody`/`SlotLayout`/`FrameSignature`/`CrossSuspendSubject`/`walkInstruction`/`logAllocStore`/`isNamedContainerField`/`fits_try_ptr`/`state_tag_ty`/`error_union_ty`/`payload_offset`/`residual_tag`/`prologue_kind`/`typed_ptr`/`widerChildFrameTy` 等） |
| §5.1–5.4、§5.6、§5.7 | `_idx`/`_id`/`_ty_ref`/`_req`/`alloc_*`/谓词 | `state_ptr_inst`、`pc_inst`、`*_label` 族、`_ty_ref` 族（`BaseRefs` 已无裸 `_ref` 的类型 ref）、`yield_slot_requests`、`local_insts`/`local_slot`/`local_stack`、`isContainerTag` 一族与 `skipsOperandAudit` |
| §5.5 缩写与隐喻 | `ptypes`/`r_ty`/`aux_data`/`TerminalSeq`/`hint_bag`/`zcall` | 前四项已消（`TerminalSeq` 原名即完整拼写）；`zcall` 已随关键字重定名转正；`hint_bag*` 见下 |
| §6 跨文件 z 命名 | `zGet*`、`...TypeOf`、`Z` 前缀四义、`Air.zig` 三项 | `getZTaskInfo`/`getZTaskTypes`/`getZDriveStatusTy`；`taskTypeOfZFn`；`z_cond_br`＋`then_label`/`else_label`＋`ZSpawn.allocation`/`call_pseudo`；`Z` 只留给方言/ABI 与 AIR tag（内部 `CallSite`/`AirSnapshot`/`FnLoweringRecord`/`ChildBodies`） |
| §7 命名宪章 | 规则表 | 成立；点名的两处违反（`CallSite.args`、`Ty`/`Type`）已在下方修掉 |
| §8 落地项（机械组／概念层组） | 机械项、概念项、三处冲突修正 | 全部落地，含三处冲突修正（`spawn_pseudo_loc`/`switch_pc_ty`/`user_arg_refs`）；`setFresh` 在 `docs/perf-baseline.md` 的引用同步 |
| §9、§10 | — | 无动作项 |

**设计/API 组的裁定**（原文档 §8 最后一组五项，全部有结论）：

| 项 | 处置 | 依据 |
|---|---|---|
| `Air.zig` 的 `z_condbr`、`ZCondBr.t_id/f_id`、`ZSpawn.alloc` | 已改：`z_cond_br`、`then_label`/`else_label`、`allocation` | §6.1、§6.2 |
| `Z` 前缀含义收窄；`zGet...` 退役 | 已改：`Z` 只给方言/ABI 与 AIR tag；跨文件 helper 用 `verb + Z + Noun`（`getZTaskInfo`、`recordZUserRetTy`、`taskTypeOfZFn`），`zUserRetTyOfCallee` 一类原名保留 | §6.6.1 |
| `ActorRet` 是否保留 | 已改：公开 ABI 类型改为 `DriveStatus`（用户裁定），`Task.fromCtx` → `from_ctx` | §6.6.6 |
| `station` → `resume_point` | **不做**：`station` 已随 `CallSite`/`suspend_sites`/`suspend_ordinal` 这组改名整体退役，仓内 0 处。现行词是"挂起点（suspend point）"＋`suspend_ordinal`；再引入 `resume_point` 会与 `ResumeArg` 及 resume 恢复点混淆 | §6.6.6 |
| `result`/`ret`/`r` 全链路统一 | **维持否决**：`TaskHead.result_ty` 一类保留（结构体名已限定角色，前缀是冗余）；子结果侧已统一为 `child_result_ty`；`user_ret` 轴保留（它区分的是 user payload vs `DriveStatus`，不是"哪个结果"） | §6.2 |

这两组否决否的是"统一"这件事本身，不是某个具体方案，所以不进 §2.1 的重开判据表：
要重开得先举出一个结构体里并排住着两个语义不同的 result、且 `child_` 这类限定词不够用。

**盘点发现的六处遗留，处置如下**：

| 项 | 处置 |
|---|---|
| `CallSite.args` 与 `SpawnSite.user_args` 同类型同义异名（宪章"跨结构复用必须同名"） | 改 `user_args`：字段声明与全部读取点，`decodeCallSite` 的局部变量、`appendChildCall` 的形参、字段现在同名 |
| `zUserRetTypeOf` 与 `zUserRetTyOfCallee`/`getZDriveStatusTy` 同族两种拼法 | 改 `zUserRetTyOf`（Zcu 声明、Sema 调用点、`PerThread`、`z_lowering` 同步） |
| `Survey.Reason.audit`：动词当原因标签 | 改 `table_incomplete`，与 `Survey.complete` 成对，措辞仍是"the body survey missed a z_yield" |
| `for (user_arg_refs) \|user\|`：`user` 在本文件只指 def-use 消费者 | 改 `\|arg\|` |
| `hint_bag_count`/`hint_bags` 是否换 `hint_word*` | **不改**：`bag` 是上游 `Air.UnwrappedSwitch.getHintInner` 对同一个打包字的称呼（`branch_hints_start` 按 `idx / 10` 索引），换词会让读同一版式的两处代码用两个词；在计数点写明出处，免得下一轮审查再改一次 |
| `SpawnSite.alloc_ref` 是否改 `allocation_ref`；`checkSlotAlign` 与 `requireSlotAlign` 同名不同事 | **都不改**：`alloc_align`/`alloc_size` 是 `Task` 头字段名（`TaskHead.resolve` 按名证），`SpawnSite` 的 `alloc_*` 族沿用 ABI 的词；`checkSlotAlign` 校验的正是"帧派生指针恰好声称帧保证的对齐"，与 `requireSlotAlign` 是同一承诺的判定侧与记录侧。两处各补一句交叉引用 |

**仍保留的同族字符串**：`spawnSkipSite` 的步骤串（`"zcall-ref-not-an-index"`、`"not-a-zcall"`、`"inner-not-a-call"`）。
它们是 `--debug-log` 的值而非标识符，`check-*` 工具与用例头按原样钉住；真要统一时按同族写成
`z-call-*`，并把工具与注解一起改。

#### 6.6.10 上游文件侵入面的命名盘点（已收口）

`z_lowering.zig` 是新文件，命名可以自由收敛；**被改的上游文件不行**：那里的名字既不能与上游冲突，
又要让 fork 的侵入面一眼可查。本节是这一面的盘点。范围 = `git --git-dir=.git-upstream --work-tree=. diff 0.15.2`
的 40 个代码面改动文件（读数见 `docs/fork-divergence.md` §1；本文不复制会过期的合计）；方法 = 从 `-U0` 的新增行里抽出全部新标识符（58 个函数、13 个新类型、
`BuiltinFn`/`Air`/`Zir` 的新 tag、用户文案、注释术语），再按**上游邻居的惯例**与 `conventions.md`
命名节逐类核对。

**已经对的（不动）**：`airZ<tag>`（`airZLabel`/`airZBr`/`airZCondBr`）、`writeZ<tag>`、`zirZ<tag>`
与上游 `air<Tag>`/`write<Tag>`/`zir<Tag>` 同构；`isZ*`/`hasZ*`/`getZ*`/`recordZ*` 动词前置；
tag 集合与顺序符合 `conventions.md` 219；新结构体字段的后缀纪律成立（`_ty`/`_fn`/`_src`/`_len`/`_inst`）；
`BuiltinFn.Tag` 的 `Task`/`@"resume"` 沿用上游 `TypeOf`/`@"export"` 的写法；`GetFuncDeclIesResult`
与邻居 `GetFuncDeclIesKey` 同构；新增行里无中文、无 `phase`/`v6`/`EXP`/`spawn0` 类代号。

| 发现 | 处置 |
|---|---|
| z 标记两种位置：22 个 `z<Verb>` 与 20 个 `verb+Z+Noun`，同一文件里并存（Sema 的 `zCallExpand` 与 `getZTaskInfo`） | `conventions.md` 命名节改写：标记挂在**名词**上、动词在前，判据是"主语是不是方言概念"而不是"代码属不属于 fork"；15 个函数按新规则重拼，2 个纯名词短语保留 |
| `zirZFieldCall` 不是 tag handler（没有 `.z_field_call`，是 `.field_call` + `is_zcall`） | 改 `zirZCallFromField`，档注首段写明"不是 tag handler"；规则节补一条"非 handler 不得套用 `zir<Tag>` 拼法" |
| `z_label_bbs`：`bbs` 不在许可缩写表里，且注释自称上游 master 叫 `z_label_blocks` | 改 `z_label_blocks`；删掉"Upstream counterpart: master …)"整句（指移动目标、多余右括号），`BB` 也展开为 "LLVM basic block" |
| 注释里的 `R` 有三义：返回类型（`*R`）、resume 块（`store pc=R`）、与 label 无关的残留（llvm 的 "R label"） | 返回类型一律写 `UserRet`，resume 块写 words（"a top-level resume block"），llvm 那处删除；spec 侧 3 处"返回类型 R"改 `UserRet`，并在 §5.3 的 `S`/`R` 定义处注明"此 `R` 是 resume 块，与已退役的返回类型记号无关" |
| `ZDrainKey.site` / `PseudoLoc.drain_site` 与 glossary 的 `site`（识别期记录族）矛盾，而 `z_lowering` 早把这批 ref 叫 `drain_owners` | 改 `ZDrainKey.owner` / `PseudoLoc.drain_owner`；`drainRangeOf`/`writeDrainBody` 的形参与一处循环变量同步为 `owner`（日志串里的 "zcall site" 保留，它描述的正是那个站） |
| 三张同形表两种构词（`zfn_task_types`/`zfn_user_ret_types` vs `z_frame_ty_of`），且表名带查询函数的 `_of` 后缀 | 统一 `zfn_frame_types`（`zfn_` + 复数名词） |
| 标记覆盖三处不对齐：`writeDeferDrain` 缺标记、`zCurrentBlockTerminated` 主语通用却带标记、`fgIsUnused` 承载 deliveness 却裸名 | 改 `writeZDeferDrain` / `currentBlockTerminated`；第三处保持裸名（主语是 liveness 而非 z 构造，判据已写进规则节） |
| 两条用户文案说 "z feature"，其余 60 余条都点名构造 | 改 "the z dialect requires the standard library (std.ztask)" 与 "…a compilation root source file"；前者因此进入 guard 清单，按既有形态补 allowlist 条目（pin: `lib/std/std.zig` 含 `pub const ztask`），不写无证据的豁免 |
| glossary 两行指向已不存在的标识符（`resume_id`/`dispatch_ids`），`drain`/`UserRet`/`plant`/`R` 无定义 | 两行改 `suspend_ordinal`/`dispatch 表` 并重写定义；新增 `UserRet`、`drain`、`plant / planted`（两义分开）；`R` 移入"历史代号"节（锚点检查按设计跳过该节），写明 `S`/`R` 证明记号的例外 |

**验证**：build OK、单元 23/23、定向正例 128/128、拒降 70/70 ＋ 门 exit 0、anchors 113/0 stale、
guard coverage 50/0 gaps（新增一条 allowlist 条目带 source pin）。

#### 6.6.11 上游侵入面复核（第二轮，十九项）

§6.6.10 定下规则后，这一轮只做复核：拿同一份 diff（`git --git-dir=.git-upstream --work-tree=. diff 0.15.2`，
`z_lowering.zig` 除外）重扫一遍，重点是上一轮的两个盲区——**注释里被引用的名字**与**散文里的缩写**。
结论：函数名、类型名、tag、字段后缀、60 条用户文案无新问题；散文层有 19 项，全部是注释与局部量。

| 类别 | 发现（证据） | 处置 |
|---|---|---|
| 明文规则：自造缩写 | `zirZSpawn` 的 14 个 `sa_*`（`sa_ip`/`sa_call`/`sa_mem`…），`sa` 全仓无定义；同文件解析同一批声明的 `getZDriveStatusTy`/`getZTaskTypes` 用的是 plain 名 | 改 `file_scope`/`ip`/`str_ztask`/`str_spawn_alloc`/`std_file`/`std_ns`/`ztask_ref`/`ztask_ns`/`alloc_fn`/`alloc_args`/`alloc_call`/`alloc_call_ty`/`alloc_err`/`alloc_mem` |
| | `TCB`（`getZTaskTypes` 2 处）与上游 `lib/std/os/linux/tls.zig` 的 TCB=thread control block 撞义 | 写 `ZTaskContext`／"context type" |
| | `fgIsUnused` 的 `const l = fg.liveness`（真概念单字母） | 改 `liveness` |
| | `BB`（Air.zig 2 处、llvm.zig 1 处）与 `CFG`（7 个后端 + Liveness×2 + Verify + Legalize + z_lowering 各 1 处）——上游 `src/` 散文里两者都出现过 0 次 | 写全 "basic block" / "control flow graph"，按 100 列重排 |
| | 退役记号复活：`R` 6 处（`Air/print.zig` "only the R type"、`Zcu/PerThread.zig` 一段 5 处） | 返回类型写 `UserRet`，resume 写词；perthread 那段重写为一句 |
| | `CMakeLists.txt` "`# Upstream pitfall 1:`"——孤立事故序号 | 改成 "The obstacle: …" |
| 明文规则：跟上上游同型写法 | `z_defer_saved`（上游 save/restore 一律 `prev_<field>`） | 改 `prev_z_defer_depth` |
| | `z_token`（上游 token 局部量按关键字命名，如 `comptime_token`） | 改 `zcall_token` |
| 名字与类型不符 | `Zcu.z_ctx_validated` 是 `InternPool.Index`，却与布尔 `z_ctx_validation_failed` 并排 | 改 `z_validated_ctx_ty`（与 `z_task_ty`/`z_drive_status_ty` 同形） |
| | `Air/print.zig` `writeZCallPseudo`：兄弟 `writeZSpawn`/`writeZLabelId`/`writeZCondBr` 都按 tag 1:1，tag 是 `z_call` | 改 `writeZCall` |
| | `llvm.zig` 同一个量两名：`z_start`（2647）与 `z_skip`（12981），都来自 `Type.zAbiHiddenStart` | 两处都叫 `hidden_start` |
| 指向上游的移动目标 | "master" 引用 6 处：`Air.zig` 的 "Semantics = master `label`/`br`/`cond_br`"、`Air.zig` 与 `types_resolved.zig` 的 "isomorphic with master `label`"、`types_resolved.zig` 的 "master checks nothing"、`llvm.zig` 的 "(isomorphic with master `getZLabelBlock`)"（与自身同名） | 改写成现行语义（"Same semantics as `.label`"）；`llvm.zig` 那句整句删除，同时把 "plant-label" 统一成 "planted label"（5 处） |
| | `Type.zig` `zAbiHiddenStart` doc 的 "a subtraction the LLVM backend used to spell out at every site" | 改写为现状态："Every site that lowers a zfn argument list takes the boundary from here" |
| | `CMakeLists.txt` 头注 "ztask = a zig port of the **~/ztask** project idea"（仓外路径） | 改指 `lib/std/ztask.zig` |
| | 措辞：`Air.zig` "one fewer port alignment"、"z-dialect port note" | 改为说明现结构（一个 payload 类型服务两个 label 指令；直接删掉 "port note" 前缀） |
| 文案事实错误 | `InternPool` 两处注释称无声明对齐时 tuple 与改前 "byte for byte identical"/"exactly as they were"——但 `TypeTuple` 多了 `flags` word，每个元组的 extra 确实长 4 字节（变的只是 key 逻辑值不变） | 分别改为"key 无对齐项"与"只多一个 flags word" |
| | `getTupleType` 把上游 `@typeInfo(TypeTuple).@"struct".fields.len` 换成字面量 `2`：`TypeTuple` 再长一个字段时静默欠容量 | 恢复 `@typeInfo` 写法 |
| 机械瑕疵 | `Compilation/Config.zig` linker 注释反引号不配对、em 破折号是全仓唯一的 fork 新增非 ASCII 行 | 补齐反引号、改用逗号 |

**复核通过（未改，附证据）**：9 个 Air tag / 12 个 Zir tag / 6 个 `BuiltinFn.Tag` 拼法一致；
`airZLabel`/`airZBr`/`airZCondBr` 与 `z_label`/`z_br`/`z_cond_br` 严格 1:1；58 个新函数里 4 个裸名
（`currentBlockTerminated`/`fgIsUnused`/`wantsLiveness`/`failIfComptime`）主语确非方言概念；
字段后缀 `_ty`/`_fn`/`_src`/`_len`/`_inst`/`_ref` 无误；`bb`/`ng`/`gz`/`ip`/`pt`/`zcu`/`pl_op`/`pl_node`/`ty_pl`
都是上游既有词（逐个在 0.15.2 查过），`bare_return_type`/`field_aligns`/`ensure_result_used` 同；
60 条用户文案无 "z feature" 残留、无中文、无序号；5 条新测试名为描述式。

**验证**：build OK（`0.15.2+ztask.2a5ea71e…`）、全量正例 563/563、单元 23/23、定向正例 132/132、拒降 70/70 ＋ 门 exit 0、
`rename-identifiers.py --verify-sweep` 对 20 个旧名在 `src/` 与 `lib/std/` 归零；带 `--except` 后的剩余命中
只有三类，都不是活锚点：本台账与 `conventions.md` 的改名叙述、`docs/discussions/` 与
`docs/sessions/`/`docs/archive/` 的 dated 记录、`lib/libc` 头里的 `sa_family_t` 与 `virtio_blk.h` 的
`z_start`（无关命中）。

### 6.7 顶层布局与上游同构（2026-10-30，已落地）

**动机**：编译器树原先住在 `work/zig-src/`，于是"本仓相对上游改了什么"要靠一条路径映射才看得懂，
每次取上游差分都要 `--work-tree=` 指到子目录。现在上游 18 个顶层条目**就地**在仓库根，fork 的
增量只落在 `src/`、`lib/` 内的新文件与 10 个根条目上，差分与目录一眼对应。

**规则**（判据在 `conventions.md` §1）：同名冲突时本仓占原名、上游原件加 `-upstream`
（`.github/` ↔ `.github-upstream/`、`README.md` ↔ `README-upstream.md`，内容零改动）；`.gitignore`
不能让位（git 只读根那一个），是上游 18 条中唯一内容追加的一处；上游基线克隆改名到
`.git-upstream`（`official` → `upstream`，与全仓用语统一；随后从 `work/` 搬到根，与 `.git` 对仗）。

**发现并修掉的两处**（都与布局无关，是 clean 重建才显形的）：

1. LLVM 发现路径：本机 LLVM 20 只提供共享库，而显式 target triple（gcc ≥ 16 强制）会把
   `ZIG_USE_LLVM_CONFIG` 关掉、走逐组件 `.a` 的 `find_package(llvm)`，于是 configure 报两百个
   `LLVM_LLVM*_LIB-NOTFOUND`。`build.sh` 现在探测逐组件归档是否存在，缺则改用 `llvm-config`
   （`ZIG_SHARED_LLVM` 只对那条路生效——它此前被静默忽略）。旧 `build/` 树是唯一掩盖它东西。
2. 文件模式：`ci/x86_64-linux-debug-llvm.sh` 与 `test/standalone/cmakedefine/expected_pwd.sh`
   在 vendored 树里多了执行位（上游 100644），已恢复。"上游零改动"包括 mode。

**新增门**：`work/tools/gates/check-repo-layout.py`（`gates.sh` 的一道）。判据：每个 `*-upstream`
副本与基线**逐字节、逐 mode** 相等；没有 `*-upstream` 名字对不上上游条目；`.gitignore` 以上游字节为
前缀；`work/zig-src/` 下无 tracked 文件；基线缺失时 fail-closed（rc=2）。四个负例（改副本、改改名后的
workflow、改 `.gitignore` 上游段、放一个孤儿 `*-upstream`）各自红到点子上。

**不变式**：搬家前后用同一命令取上游差分，逐文件 `numstat` 完全相同（代码面 40 文件
`+3,784/−142`，见 `fork-divergence.md` §1）——即"只是搬家、源码未动"是被量出来的，不是被声称的。
另：`work/` 保留为工作区（入口脚本、门禁、日志、缓存），故 `work/build.sh` 等 300+ 处活引用零改动。

### 6.8 矩阵与结构门分家（2026-10-30，已落地）

**动机**：`run-reject.sh` 原先既是 suite 薄壳，又挂着 26 道门，于是「一套语料的裁决」与「树的裁决」
挤进同一个退出码：门红了和用例红了看起来一样，而门的整体读数根本不存在（26 个工具各印一行，没有汇总）。

**现状**：
- `run-reject.sh` 回到与另外三个 wrapper 同形（6 行：声明 suite + exec 引擎），退出码只回答那 70 个
  用例过没过。
- `work/gates.sh` 收全部 27 道，顺序沿用原样（便宜的先跑）；自己出 `pass/red/skip` 汇总行与会计不变量
  （`GATES-ACCOUNTING-ERROR`），退出码 0/1/2（2 = 有门跑不了，今天指缺 reject transcript，
  此时其余 24 道照跑并标 SKIP——不静默变绿，也不白等一次全跑）。
- 三道读 transcript 的门（注解对账、重复诊断、伪指令残留）跟着门走，仍读 `work/log/run-reject`；
  薄壳如果以后要追加后置检查仍可，但**读矩阵产物做判断的东西进 gates**。

**验收**：`run-reject.sh` 70/70（无门输出）→ `gates.sh` 27/27 pass / 0 red / 0 skip、exit 0；
缺 transcript 时 `pass=24 skip=3`、exit 2；会计不变量的负例（塞一道永不执行的 `gate` 行）报
`GATES-ACCOUNTING-ERROR` 并 exit 1。

### 6.9 工具树与日志树收口（2026-10-30，已落地）

**动机**：`work/tools/` 平铺 66 个条目——27 道门、它们 import 的库、一个 4 文件的 Zig 桥、3 套按需套件、
10 个只读仪器、7 个一次性写手、2 个仓级工具。README 早就分了类，文件系统没分，于是"这个脚本是判树的
还是只测量的"要靠先读表才知道。`work/log` 同时涨到 246 项 / 2.3G：`run-unit.sh` 每次运行写一个散文件且
从来没人删（166 个），手工实验想放哪放哪。

**现状**：
- `work/tools/` 按"读者运行前需要知道什么"分五个目录：`gates/`（一门一文件，与 `gates.sh` 一一对应）、
  `lib/`（被 source/import 的共享件）、`source-ast/`（AST 桥自成一包）、`suites/`（不进产线）、
  `census/`（只读仪器）、`codemod/`（写侧生成器）+ 两个仓级工具。条目 66 → 9。
- 命名统一到已有的动词前缀族：`audit-borrows.py` → `check-borrow-lifetimes.py`、
  `gate-teeth-sweep.sh` → `sweep-gate-teeth.sh`、census 一族动词前置（`census-frame-bytes.py` 等）。
- 删 11 个零引用且任务已完成的一次性工具（注释译本轮、混合体拆分、分派测量、5 个无人引用的维护普查），
  `check-air-view-liveness.py` 反而升为第 28 道门（它守的 `-OReleaseFast` 崩溃类本来就便宜到该常跑）。
- 深度耦合修根：8 个用 `parents[N]` / `../..` 数层数的工具改走 `lib/repo.py`（向上找 `.git`）；
  `sweep-gate-teeth.sh` 里覆盖计算值的硬编码 `ROOT=/root/zig-co` 与本文件内重复的 `set -uo pipefail` 删除。
- 日志树：布局契约写进 `conventions.md` §4.1，实现收成 `lib/log-run.sh` 一处（引擎、单测、交叉矩阵共用），
  `run-unit.sh` 从"散文件"改为同形运行目录并接受同一剪枝；一次性清理 186M / 229 项。
  新增第 29 道门 `log-hygiene`：断言允许清单、每套件保留数、软链不悬空；负例扫描 +1 例。

**验收**：`gates.sh` 29/29（负例扫描 14/14）、`run-tests.sh` 563/563、`run-reject.sh` 70/70、
`run-shape.sh` 156/156（`SHAPE OK`）、`run-unit.sh` 71/71、`work/log` 26 项 ≈ 30M。

### 6.10 门禁提速与调度器丢判决（2026-10-30，已落地）

**动机**：`gates.sh` 一次要 108 秒，其中 7 道门占 104.6 秒。逐门量过之后，成本分三类：22 道解析/
文档/transcript 门合计 3.4 秒；7 道门要真跑编译器。而这 7 道里有 38 秒是浪费——
`check-build-summary-default.sh` 把私有缓存只传给了 `zig build`，没传给 `zig build --help`，于是
`--help` 用默认缓存（`~/.cache/zig`，本机已 11G）冷编译了一遍 build runner。`check-zverifier-teeth.sh`
更彻底：五次 `build-exe` 一个缓存参数都没传，直接写进共享的 `.zig-cache` 和用户缓存。

**现状**：
- 缓存：会 spawn 编译器的门用 `work/cache/gates/{global,<gate>}`（global 共享、按内容键；需要冷
  local 缓存才能看见编译的门保持每次清），`gates.sh` 起跑前按 2G 预算整删；`--help` 也传缓存。
  build-summary 38.3s → 0.09s，c-opt 25.3s → 9.5s。
- 门内并行：c-opt 的四个 mode 编译与两条端到端路线、zverifier 的四次注入编译各自并行（每个用独立
  local 缓存——五次编译共享一个缓存时曾出现编译器 abort，那不是本门要测的东西）。zverifier 21.4s → 5.4s。
- 门间并行：`gates.sh` 默认 `-j` = `nproc/4` 且 ≤4（12 核上实测 `-j3` 最快且唯一稳定；`-j4`/`-j6`
  会互相拖慢并出现下面的丢失），每门一行判决 + 红门全文，日志落 `work/log/run-gates-<stamp>/`。
- CLI：`--list` 列名、`--only` 点名跑（`-j1` 保留今日的流式输出）；不设"快速档"。

**顺带修掉一个真 bug（引擎层）**：`run.sh` 的槽位调度用"手算计数器"配合 `wait -n`——机器繁忙时
`wait -n` 可能没有回收任何作业，而计数照样自减，于是计数器先到 0，收集阶段就去读还在写的
`_zjob_c*.out`，读到一个空文件，把一个通过的用例判成 `RUNFAIL ... (scheduler anomaly?)`。复现方式：
8 个矩阵并发跑 6 个用例，两轮内必现；加了诊断后确认"收集时仍有子进程在跑"。改为按 pid 记账
（`wait -n -p VAR` 只移除真正回收的那个），40 轮 × 8 并发零复现。

**验收**：`gates.sh` 23.9s（108s → 24s，×4.5），连跑 8 轮全绿；`run-tests.sh` 563/563（引擎改动后）；
`--list` 29 行、`--only` 越界报错 rc=2。

### 6.11 工作区目录契约重构（2026-10-30，WIP 交接）

**状态**：代码可跑，门禁 **30/30 绿**，四套矩阵在改动后各自全绿（tests 563/563、reject 70/70、shape 156/156、unit 71/71）。**唯一退步**：`gates.sh` 从 24s 退到 52s，原因未定（见"未完成 1"）。

**已完成**

- `work/tools/lib/dir.sh` 新增，合并了原 `cache.sh` 与 `log-run.sh`（两个文件已删）。它管**所有目录**：仓库根（向上找 `.git`，与 `repo.py` 同算法）、缓存树与预算表（8 组）、`ZIG_LOCAL_CACHE_DIR`/`ZIG_GLOBAL_CACHE_DIR` 的导出、run 目录与保留、scratch（`<tool>-<stamp>` + 软链）、稳定工作目录（`zig_co_workdir`，入口清空）、`TMPDIR` 与 2h 老化、pid 锁。
- `lib/gate-verdict.sh` 新增（门的 `OK`/`FAIL` 词表 + rc）。`lib/repo.py` 扩成路径常量 + `anchor()` + `dont_write_bytecode`。`lib/pins.py` 新增：四个引擎门共用的"跑 pin / 找 run 目录 / 求和 census"，并断言引擎摘要行（否则会读到上一次运行留下的旧证据而假绿）。
- 入口全部接上：`build.sh`（缓存指到 `work/cache/build/{local,global}` 并 export，CMake 拉起的 zig1/zig2/stage3 一起遵守；删掉私有 `trim_cache()`；`--full` 清 `work/cache/build`；结尾警告根上缓存是否长回来）、`run.sh`（缓存改由 env 传递，`--cache-dir` 全部退出）、`run-unit.sh`、`gates.sh`（另加"门继承缓存下限"`zig_co_use_cache gates/runner/local`）、`run-cross-targets.sh`（自有 `cross/{local,global}`、artifacts 进 scratch、改 pid 锁）、`run-coroutine-cost-probes.sh`、`source-ast/run.sh`（改 bash，自有 `source-ast/{local,global}`）。
- 21 个 shell 门、13 个 python 门接上 lib；4 个引擎门改用 `pins.py`。顺带修掉：全部 python 工具的 CWD 依赖（路径锚仓库根）、`__pycache__`、`dispatch-shape` 往 `work/tmp` 顶层写 13MB `.ll`（现在写进自己的 `work/log/gate-dispatch-shape/ir.ll`）。
- **缓存树定稿**：`work/cache/{global, build/{local,global}, tests/local, unit/local, gates/<gate>/…, cross/{local,global}, probes/local, source-ast/{local,global}}`；预算 = 该组一次冷构建实测 ×2：global 768 / build 768 / tests 128 / unit 768 / gates 384 / cross 512 / probes 128 / source-ast 256（MB）。
- **两道新门**（30 道）：`cache-isolation`（HOME/XDG 指到 scratch，断言 global env 被遵守、编译落在 work/cache、门继承下限后 HOME 仍零写入）、`work-tree`（取代 `log-hygiene`，一道门管三棵树：log 的允许形状 + suite/gate **闭集**、tmp 的 `<tool>-<stamp>`/`<tool>`/`transient`/`scratch` + 总量 2G、cache 的组名 + 预算）。`sweep-gate-teeth.sh` 的第 12 例已改成打新门。
- **修两个真 bug**：`run-unit.sh` 与 `source-ast` 桥只给 local 缓存（或一个都不给）→ 写 `~/.cache/zig`（宿主 11G 的来源）；`rename-identifiers.py` 用 `mkstemp`+`os.replace` 丢可执行位。
- **一次性清理**：`work/tmp` 970 项 / 2.3G → 0（清单存 `work/tmp/scratch/tmp-cleanup-2026-10-30.tsv`）；`work/log` 改名孤儿（`run-gen*`、`run-bug-1015-*`、悬空软链）；旧扁平缓存（`work/cache/local`、`unit`、`gates/global`）；`~/.cache/zig` 已由用户手删，之后未再出现。

**未完成（建议顺序）**

1. **门禁 52s 的性能回退（原 24s）**。实测：四个引擎门单独 `-j4` = 10.9s；加入 `c-opt`/`zverifier`/`build-summary` 后 `delivery-ladder`、`dispatch-shape` 各 ~40s（solo 4.8s），`-j1` 全串行 53s。峰值内存 3.4G/11.9G、无 swap，**不是内存**。首要嫌疑是"多个门同时编译时共享 `work/cache/global`"（zig 的 manifest 用 flock），其次才是 CPU 争用。排查建议：`strace -f -c` 对比 solo vs pool 的 `futex`/`flock` 计数；或先给"会编译的门"加一个 `zig_co_compile_slot`（flock 的 N 槽信号量，N≈nproc/2）验证"全局限流就能恢复"这个假设。
2. **`build.sh --full` 还没跑**：代码已把构建缓存指到 `work/cache/build/{local,global}`，但只有全量构建能验证 zig1/zig2/cmake 链路真的遵守 export、且根上不再生成 `.zig-cache`/`.zig-global-cache`。跑完确认后删掉根上那两个目录（当前 495M + 72M）。
3. **`sweep-gate-teeth.sh` 还没重跑**，且只加了 1 个负例的改名：按计划还要加 3 例（log 孤儿 suite 名 / tmp 顶层散件 / cache 超预算），14 → 17。
4. **`docs/conventions.md` 还没写**：§1 缓存树 + "根目录是上游领地"、§4.2 `work/tmp` 契约（`<tool>-<stamp>` / `<tool>` / `transient` / `scratch` / `zig_co_workdir`）、§2.x 脚本公约（入口必须 source `dir.sh`、路径一律锚 `PROJ_ROOT`、时长以秒、临时编译要给 global）、31 个 `ZIG_CO_*` 的全表。
5. 小尾巴：`work/log/run-cross.lock` 已弃用（改 `run-cross.pid`）；`ZIG_CO_CROSS_ARTIFACT_KEEP` 现在的语义是"cross-targets 的 scratch 目录保留数"（默认 2）。

**给下一次接手的最短路径**：先跑 `./work/gates.sh --only work-tree,cache-isolation` 确认交接时状态干净；再按 1→2→3→4 做；每步之后 `./work/gates.sh` + `./work/tools/gates/sweep-gate-teeth.sh`。

**交接时新暴露的一处（未修，写进待办）**：两个用例（`tests/zfn-fs-write.zig`、`tests/zfn-inferred-errset-fs-write.zig`）会留下相对路径文件 `fs-write-zfn.txt` / `r2-fs-test.txt`，18:22 那轮 shape/reject 让它们落在了 `work/tmp/` 顶层（新门当场报红）。正确的修法是让引擎以 `$RUN_DIR` 为 cwd 跑用例二进制，这样用例的相对写入落在它自己那一次运行的目录里（`work/run.sh` 现在是 `timeout "$RUN_T" "$RUN_DIR/t_$name"`，继承调用者的 cwd）。在修之前，跑完矩阵后 `work/tmp` 顶层可能再出现这两个文件。
