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
| tuple 的 declared align 是下界 | 它与 struct field 的 `align` **不是同一种语义**：后者可降低自然对齐，tuple 的 declared 只升不降。`Key.TypeTuple.aligns`、`TupleTypeInit.field_aligns`、`FrameLayout.aligns` 的注释按 floor 陈述；照 struct 语义去实现或描述，写出的代码与 `Type.zig` 三处实现相反 | 文档项，无运行时钉子；布局语义钉在 `Type.abiAlignmentInner`/`fieldAlignmentInner`/`structFieldOffset` |
| 上游文件里 fork 标识符的 `z` 标记位置 | 标记挂在**名词**上、动词在前（`getZTaskInfo`/`noteZYield`/`recordZCallEdge`），纯名词短语可以 `z<名词>` 开头（`zCallExpr`）；判据是**主语是不是方言概念**，不是代码属不属于 fork（通用 helper 不带，如 `currentBlockTerminated`/`fgIsUnused`）；`zir<Tag>`/`air<Tag>`/`write<Tag>` 这套拼法只给 tag handler | 规则在 `conventions.md` 命名节；`check-glossary-anchors.py` 与 `check-guard-coverage.sh` 随 `gates.sh` 跑 |
| 单值运行期形参的帧槽 | 帧参数槽 = **声明运行期参数中不止一个可能值**的那些，与 `Zcu/PerThread.analyzeFnBodyInner` 发 `.arg` 的判据同源（`paramNeedsSlot`）；站点用槽游标而非声明实参位置写/读帧，调用实参数组仍保持完整（codegen 靠 `param_types.len - 3` 定位隐藏三元组）；`singleValueRef` 给无槽参数提供 OPV 常量。callee 侧 `assertParamSlotSequence` 钉“`.arg` 序列 == 声明参数过滤后的序列”，站点侧 `assertFrameParamsSeeded` 钉“槽号在帧内且写入指针的类型就是帧声明的类型” | `tests/zfn-param-*`（13 例：首/中/末位置、`void`/`struct {}`/`[0]u8`/单变体 enum、union、指针、泛型、`anytype`、comptime 控制，spawn 与 zcall 双路） |
| 零位值的存储与结果位置 | 存储看 `hasRuntimeBits`：零位值不建容器/调用结果/spill 槽（读者取 OPV 常量），不发射 store（`isValueCarrier` 按它判，`emitRetArm`/`emitSpills` 按操作数类型判，`appendStore` 对零位 pointee 直接 ICE 钉住漏判）；零位 local 仍留槽，因为地址本身可观察。结果位置三态：有位用 `*UserRet`；零位且单值传 typed null，callee 不建 `ResultPointer`、`ret_ptr` 改指零位 `alloc`；无值类型拒绝。零位 store 只可能由本 pass 造出（Sema 对单值 pointee 的 store 直接丢弃），所以上面的 ICE 就是漏判的哨兵 | `tests/zst-*.zig`（42 例：`u0`／单变体 enum|union／`[N]u0`／packed／零位数组的 Result、容器、local、slice、ctx 字段，literal 与 runtime 两档，spawn 与 zcall 双路） |
| 零位 yield/zcall 值的使用点 | 值语义看 `typeHasOnePossibleValue`：零位挂起值的每个读者（普通调用实参、容器交付、可选包装、volatile store、br）改写为该类型的 OPV 常量（`placeZeroWidthReads` → `placeReads(..., null)`），不再按 `uses` 猜交付形状；无值类型（`noreturn`／空 enum）落回拒绝 | `tests/zst-yield-empty-use.zig`、`zst-zcall-empty-two-uses.zig`、`zst-consumer-{single-call,br-two}.zig`、`zst-yield-enum-call.zig` |
| 零位 loop switch 的 case 选择 | 零位操作数没有可比的值，单值类型也不需要比较：case item 与 range 端点都必须 coerce 成操作数类型，因此全都等于操作数，**第一个带 item 或 range 的 case 就是命中的那个**。`Emitter.emitSwitch` 把它折叠成一条 `z_br`（链一条不发），`switch_dispatch` 无槽只回跳；同源的普通 `switch` 由 Sema 按类型解析掉，运行期只剩 loop switch。无值类型（`noreturn`／空 enum）带 item 的形状到不了这里（Sema 拒绝无法 coerce 的 item），拒绝时 debug origin 是 `body-walk-switch-zero-width`，报文只说这是本 pass 尚不支持的控制流形状 | `tests/zst-loop-switch-*.zig`（3 例：item、case 内挂起后重派、range） |
| 诊断措辞按“谁能修”分族 | `Failure` 的顶层分类决定报文措辞：`shape`（`nesting_limit`／`instruction`／`spawn{FrameTooLarge}`）点名用户写的构造——origin 只进 debug log，报文用 tag（`unsupported instruction <tag>`）或一句点名构造的措辞；`internal.check`（`emitted_body`／`lowered_air`／`plan_audit`／`survey_audit`）与 `internal.decode`（`air`／`callee`／`spawn`／`drive`）说 `internal compiler error`，token 与 plan 短语进 note（token 按 `EmittedBodyViolation.token()`／`LoweredAirViolation.token()`／`Survey.Audit.token()` 拼写）。`survey` 形状只剩 `nesting_limit`（唯一由程序形状造成的 survey 降级）；五个 `fits_*` 表容量与平铺 `z_yield` 普查改挂 `internal.check.survey_audit`，token 是 `survey-air-table-{block,cond,try,try-ptr,inline}`／`survey-yield-table`——它们此前混在形状族里，一旦触发会读成"这个 zfn 形状不支持"，而用户写什么都造不出来。平铺普查只在 walk **走完了** 时才跑：`nest_depth` 降级会让层号之下的体一个也没走，未入表的 `z_yield` 是设计使然而不是表错，否则最深的合法形状会被报成编译器 bug（`rej-zfn-nesting-cap.zig` 当场抓到了这一版）。让一个字符串通道同时背两个受众（origin 进用户报文）正是把编译器 bug 说成“形状不支持”的入口；`instructionFailure` 的 tag 随 `Failure` 走，不再只留日志 | `tests-reject/rej-spawn-frame-too-large-ctx-none.zig`、`rej-zfn-nesting-cap.zig`、`tests/drain-*.zig` |
| 位置守卫与 `@spawn` 报文的措辞 | 同一类“这里不允许”有三种说法（`outside zfn`／`inside defer or errdefer`／`cannot be used in comptime blocks`）；`@spawn args must be a tuple`、`expected 1 argument(s), found 2` 不给“找到什么”、也不带主语；`recursive zfn is not supported` 不解释原因。统一成 “is not allowed in/outside …”；`@spawn` 的 args/target 补 found 类型；参数数目报文带主语并正确单复数（`@spawn args: expected 1 argument, found 2`、`zcall: …`）；递归拒绝补 note（子帧按值内联进父帧，环需要无限帧类型）。`zFnScopeTopOrFail` 改为逐字传整句，守卫清点门因此看得见这三个守卫（原先拼接出来的消息它读不到） | `tests-reject/`（注解同步）、`rej-spawn-args-tuple-count.zig`（新钉子）、`check-guard-coverage.sh`、`check-reject-annotations.sh` |
| 隐藏三参不进用户侧 argument count | `zcall`／`@spawn` 先判"callee／target 必须是 zfn"，再按**用户侧**计数：zfn 的机器签名尾部三个隐藏参数（task/frame/result）由 pass 回填，报文的 want 与 found 都只算用户写的那些（方法调用的 receiver 两边都算）。原先 field 路径在 `isZFn` 之前就调 `checkCallArgumentCount(… + 3)`，直接路径的 `declared − 3` 又不看 callee 是否 zfn：`zcall ns.leaf(1)` 报 `expected 3 argument(s), found 4`，五参普通函数经 `zcall`／`@spawn` 报 `expected 2 arguments, found 0`。三条路径现在共用 `checkZCallArity`，消息在两条 call 路径上逐字一致，边界取 `Type.zAbiHiddenStart`（该减法只有这一个定义，三个 LLVM 代码生成点用的是同一个） | `tests-reject/rej-zcall-{field-arg-count,field-plain-callee,plain-many-params}.zig`、`rej-spawn-plain-many-params.zig`、`rej-spawn-args-tuple-count.zig` |
| comptime-only 的结果与恢复值 | zfn 的 user 返回值、`ZTaskContext.Result`、`ResumeArg` 都跨帧边界，必须有运行期表示：`… must not be comptime-only, found '<ty>'`（zfn 那条带 note：会让整个体进编译期，这正是 comptime block 禁用 z 原语的理由；`Result`／`ResumeArg` 那条带 `declared here` note 指向 context 里的声明——拒绝点在 zfn、`@spawn` 或 `@task()`，都不是写错类型的地方）。在三处注册点即拒（`recordZUserRetTy`／`evalZFnUserRetTy`／`getZTaskTypes`），零位的运行期类型（`void`／`u0`／单变体 enum）照常接受。此前没有这道门，`zfn f() type` 经 zcall 会走到 pass 的零位路径，用户读到没有失败原点的 `internal compiler error` | `tests-reject/rej-zfn-result-{comptime-only,comptime-int,generic-comptime-only}.zig`、`rej-ztask-{resume-arg,result}-comptime-only.zig`、`docs/z-spec.md` §1.3 |
| decoder 的 null 兼表拒绝 | `?T` 只该表示 absence；decoder 用失败返回 null 后，调用方再补一个泛化 origin，会让“没有对象”和“已经拒绝”混在一起。现在 decoder／expansion／plan 全部返回 `FailureOr(T)`，失败带 `Failure`；真正 absence 仍用 `?T` | `decodeCallSite`、`splitBodyParams`、`buildPlanTables`、`countReads`、`emitDriveSequence`、`SpawnSite.decode`、`resolveChildFrameType`、`expandSpawnOne`、`expandDrive`、`expandSpawn`；`first_failure` 只在 body 边界和 expansion 循环本地保留 | `docs/failure-handling.md` 返回约定 |
| 失败原点的日志与返回值同源 | `failure: <origin>` 只由失败助手写出（`decodeFailure`／`decodeFailureFmt`／`instructionFailure`／`driveFailure`／`checkFailure`；`spawnRefusal` 写 `spawn-refusal: <origin>`），每个助手返回已分类 `Failure`；`first_failure` 只在 `lowerFnBody` 的 body 边界和 `expandDrive`/`expandSpawn` 的循环本地保留。原先约 30 处只 `log.debug` 不返回原因，用户面孔就是没有原点的 ICE；`redirectUses`／`checkEmittedBody` 的细节行改名 `rewrite-abstain`／`verify-operand`／`verify-place`，不再冒充 origin | `work/tools/gates/check-failure-origins.py`（门 `failure-origins`，teeth 有注入） |
| note 与 error 一样要对账 | `check-reject-annotations.sh` 的语法扩成 `// error:` ＋ `// note:`：每条注解必须被**同类**的一条日志行认领（distinct 匹配），所以 note 被删掉或改写都会亮红。递归拒绝与 comptime-only 拒绝的 note 各有用例钉住 | `tests-reject/rej-zfn-recursive*.zig`、`rej-zfn-result-*.zig`、`check-reject-annotations.sh`（`sweep-gate-teeth.sh` 的 `annot` 注入） |
| `Failure.Internal.Check` 的成员名与 token | 两个毛病合成一条：四个成员里三个没做到“名字与自己的 note 同形”（`plan` 对 “the plan audit”），`Kind` 是空名；而 `.lowered` 把八条不动量压成一个 `bool`、token 只写 `check-lowered`（把阶段名再说一遍），于是唯一那条 ICE note 只能并列三种可能——check 已经知道是哪一条，报文却让排查人自己猜。现在四个成员按自己检查的产出命名（`emitted_body`／`lowered_air`／`plan_audit`／`survey_audit`，note 同词；第二个不叫 `lowered_body`：发射器拼的那条平坦体与提交后的 AIR 是两个对象，前者就叫 `emitted_body`），`lowered_air` 的八条不动量各有一个 token，且 token 就是该不动量在 `self-check:` 行里的**同一个字符串**（`lowered-` 族前缀 + 本名），所以日志行、ICE note 与 `failure_detail=` 一个 grep 命中。裁定（用户，2026-11-02）：改名与拆 token 同批、note 跟成员名同词、前缀用 `lowered-`（`verify*` 不再开新名字，§8.4）、token 与日志词同拼法、原本沉默的五条不变量补日志行；`plan_audit` 保留 18 句自由文本 verdict（§8.9）。落地记录见 §6.15 | 单测「every lowered AIR invariant has its own family token」（八个 token 的族前缀、唯一性、`debugDetail` 就是 note 拿到的那个）；门 `log-schema` 守着 subject/字段词表 |
| zfn 内的 `@branchHint` | hint 挂在 `Air.CondBr`/`Air.SwitchBr` 的 prong 上，改写时必须跟着走：`ZCondBr.BranchHints` 存 then/else 两个 prong（不含 coverage 点：扁平化不重建 arm 的探针点），`emitCondBrArm` 从原 `cond_br` 取；常规 `switch_br` 现在原样保留成 master switch，每个 prong（含 else）的 hint 装进 `Air.SwitchBr` 的 hint bags，只有 `loop_switch_br` 的比较链把 case hint 放在测它的边上。入口 dispatch 与 pass 自造的 guard 保持默认。普通函数与 zfn 的同一分支因此带同一组 `!prof` 权重；残留只剩 `cond_br` 冷 prong 的 `llvm.assume(cold)`（label 与其它跳转共享入口块，不能把 assume 放进共享块）和 `loop_switch_br` 比较链没有独立 else 边（链尾是 `z_br`）；常规 switch 的冷 prong 由 `airSwitchBr` 自己的 case 块发 assume，已随 master switch 恢复 | `tests/zfn-branch-hint.zig`（plain 孪生 = 正控；if、item/多 item/range switch）、门 `branch-hints`（`check-branch-hint.py`，读 pre-opt IR；zfn 的 cond/switch 权重与 plain 孪生逐项相等，删掉 zfn 侧 hint 时实测亮红） |
| 用户 `switch` 保留 master `switch_br` | `emitSwitch` 曾把 `switch_br`/`loop_switch_br` 统一降成 item 级 `cmp` + `z_cond_br` 链；常规 switch 的 case 值、range 和 hint 因此要靠 LLVM 从 O(N) 比较链里再认出来，不保证所有形状都能恢复。现在常规 `switch_br` 直接发一个 `switch_br`（与入口 dispatch 共用 `appendZSwitchBr` 这一个 payload 写点），case 体是 `z_br` 到该 case 的 body label，items/ranges/hints 原样进 payload；只有 `loop_switch_br` 保留比较链＋帧槽（它会被 `continue` 重新进入，操作数不能只读一次）。零 case 的 switch 直接 `z_br` 到 else；零位操作数仍按单值折叠。未优化 IR 的形状与普通函数一致 | `tests/zfn-branch-hint.zig`（switch 的 item/多 item/range 与 IR 权重）、`./work/run-tests.sh switch`（46 例）、`./work/run-tests.sh loop-switch`（9 例）；门 `branch-hints` 的 switch 权重 parity |

### 2.1 现行否决与重开判据

下面四条是**现在**的裁定，不是待办。重开只认"重开判据"一栏写的证据；"顺手做一下更干净"不是理由。

| 主题 | 裁定 | 理由 | 重开判据 |
|---|---|---|---|
| 参考扫描窗口改类型派生 | 不做 | 假命中要求解码值过 `toIndexAllowNone`，而它只收 bit 31 置位的值；最常见的 `ty_pl` 两字段 bit31=0 ⇒ 结构上不可能。四个代表用例命中 0；扫描是 O(zfn 数 × air_len)，远在噪声之下。收益≈0，代价是 221 行 tag→成员映射表及其守卫 | 实测到一例真假命中（成员尾部遗留字节被当成 ref），且该 failure 可归因到这一层 |
| 槽位复用（body_slots／spills 共享槽） | 不做 | 全语料上界 **942 B**（494 body，0.95 B/帧），且 **80.6% 的 body 只有 0 或 1 个 body 槽**，共享对它们无意义 | 语料形状改变：出现大宗"多槽且槽宽差异大"的 body（新应用面带来的常态形状，不是更细的读数） |
| 无关半边抽成纯函数 ＋ 手写坏体单测 | 不做 | 这半边没有已知缺陷；抽取只买到可测性，而端到端语料 ＋ 验证器 ＋ 注入闸已经在压它；抽取还要维护第二套计划形状（手写坏体必须与真实计划同形） | 在 CFG／支配／可见性里发现一个语料抓不到的缺陷，且成因是这半边不能独立调用 |
| 语义 oracle（解释 plan 对照发射体） | 不做 | 1–2k 行 ＝ 计划语义的第二实现；它能抓的四类（丢标签／形状不符／支配／对齐）已由验证器 ＋ 四种注入 ＋ 13 道闸的红路径实证覆盖，且没有它独有的错误类被命名 | 先点出一个编译期 ＋ 执行测试都抓不到、只有独立解释器能抓的错误类 |

判词的完整论证与实测读数在 `docs/archive/2026-10-28-zlower-review-ledger.md`，按标题检索：
参考扫描窗口的类型派生、槽位复用的上界、验证器弧线的两项否决。

---

## 3. 待办事项

### zfn 内的优化面缺口（open，优化质量）

**状态**：open（2026-10-29 派发形状审查记录；两项都不影响正确性）。

审查结论：派发形状本身是对的（入口 = `load pc` + dense `switch`，无 `blockaddress`/`indirectbr`；
`zcall` 与 `@spawn` 首驱都是直接调用，同 module 内可被 LLVM 内联）。下面两项是同一份审查里
落在优化面的缺口，按修法风险从低到高排：

| 缺口 | 症状与机理 | 修法 | 验收 |
|---|---|---|---|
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

---

## 5. 当前水线（唯一基准）

指纹 `d3daccf181bd3b569c57dd8802dee76524befa3393a32147af3af98575b976e4`
（`cat build/stage3/.source-stamp`；内容指纹，`LC_ALL=C`，跨机可比）。
最近一次验证（2026-11-02，常规 `switch_br` 保留 master switch；`loop_switch_br` 仍为比较链＋帧槽）：**BUILD OK**；
`./work/run-tests.sh` **630/630**（`tests/zfn-branch-hint.zig` 扩到 item/多 item/range/else）、`./work/run-reject.sh` **81/81**、
`./work/gates.sh` **33/33 pass / 0 red / 0 skip**、`./work/run-unit.sh` **74/74**、`teeth` **30/30**、
`check-guard-coverage.sh` `guards=56 covered=41 gaps=0 pins=20`、`log-schema` **42 行 / 32 事件**、
`failure-origins` 6 helpers ＋ `spawnRefusal`、`walk-lockstep` `abstain=4`。
上一条读数（2026-11-02，zfn 内 `@branchHint` 透传；`z_cond_br` 带 prong hints，新增门 `branch-hints`；指纹 `cb54a3e0…`）：**BUILD OK**；
`./work/run-tests.sh` **630/630**（新增 `tests/zfn-branch-hint.zig`）、`./work/run-reject.sh` **81/81**、
`./work/gates.sh` **33/33 pass / 0 red / 0 skip**、`./work/run-unit.sh` **74/74**、`teeth` **30/30**、
`check-guard-coverage.sh` `guards=56 covered=41 gaps=0 pins=20`、`log-schema` **42 行 / 32 事件**、
`failure-origins` 6 helpers ＋ `spawnRefusal`、`walk-lockstep` `abstain=4`。
上一条读数（2026-11-02，`Failure.Internal.Check` 成员与 token 收口，含复审追问后的三处更正；指纹 `a80aa4c2…`）：**BUILD OK**；
`./work/run-tests.sh` **629/629**、`./work/run-reject.sh` **81/81**、`./work/gates.sh`
**32/32 pass / 0 red / 0 skip**、`run-unit z_lowering` **26/26**（新增 token 族单测）、`teeth` **30/30**、
`check-guard-coverage.sh` `guards=56 covered=41 gaps=0 pins=20`、`log-schema` **42 行 / 32 事件**
（三个自检站点并进一个助手，事件行数因此从 44 降到 42）、`failure-origins` 6 helpers ＋ `spawnRefusal`、
`walk-lockstep` `abstain=4`（与措辞表相等）。
上一条读数（2026-11-02，词汇收口与内部漂移归族；指纹 `9c34a18c…`）：`run-tests.sh` **629/629**、
`run-reject.sh` **81/81**、`gates.sh` **32/32**、`run-unit z_lowering` **25/25**、`teeth` **30/30**、
`log-schema` 44 行。
上一条读数（2026-11-02，失败模型收敛；指纹 `1fba3e04…`）：`run-tests.sh` **629/629**（新增
`zcall-result-{cond,switch-operand}`，并证明那两条回退不可达）、
`./work/run-reject.sh` **81/81**、`./work/gates.sh` **32/32**（冷缓存：编译器指纹换代后
`build-config` 与 `cache-isolation` 各 36s 重编 runner，其余门仍是秒级）、`run-unit z_lowering` **25/25**、
standalone `sweep-gate-teeth.sh` **30/30**、`check-guard-coverage.sh` **guards=56 covered=41 gaps=0**。
上一条读数（2026-11-02，pull 74 提交后的全量 + 日志词汇收口；指纹 `7db18997…`）：627/627（416s）、
81/81、32/32（暖 14.3s / 15.7s）、`teeth` 29/29；工作区三棵树全绿（含树根无缓存、模式位与 shebang 一致）、
`~/.cache/zig` 与树根 `.zig-cache`/`.zig-global-cache` 均不存在、`work/cache` 619M 全在预算内。
日志词汇收口（`b1c21ae9` 与 `cd0cf954`）：internal 家族统一开场句、载体事件定为 `live-across-suspend:`、
`residue` 去掉恒真字段；那两轮只改措辞与日志，按报数口径未重跑矩阵——当时只做 BUILD OK、
`run-unit z_lowering` **25/25**、`log-schema` 与 `live-across-suspend-reach`（5.2s，证明改名端到端接线）。
更早的水线指纹：`d33b367b7a2707ab9660581ef17d8a4258a664c3e4fe72725c780ec2b2a4f210`
（`cat build/stage3/.source-stamp`；内容指纹，`LC_ALL=C`，跨机可比）。
spawn 拒绝只有 `spawnRefusal(T, origin, ?FrameTooLarge)` 一个构造器：带尺寸的那一档进 `shape.spawn`，
其余进 `internal.decode.spawn`（前端造好的部件读不回来）；helper 自己写 `spawn-refusal: <origin>`。
操作数走查直接使用 `instructionFailure("operand-walk", tagOf(...))`，
日志与 `shape.instruction` 构造仍同源；首因仍是局部 `?Failure`，失败助手仍是
`decodeFailure` / `decodeFailureFmt` / `instructionFailure` / `driveFailure` /
`checkFailure`。日志 key 是 `failure: <origin>` / `spawn-refusal: <origin>`；全部事件统一为
kebab-case + subject/`key=value`，门 `log-schema` 守着词法、字段表和“不得再长回 `getenv`/`ZIG_CO_*`”。
最近一次验证见本节首段。上一条（2026-11-01，失败/自检 subject 语法、def/use 字段与缓存组锁；指纹 `d33b367b…`）：构建 **BUILD OK**、
`z_lowering` 单测 **25/25**、正例抽样 **65/65**（keyword `zcall`，runfail/crash/timeout 全 0）、
拒降 **81/81**（`./work/run-reject.sh`）、结构门 **32/32 pass / 0 red / 0 skip**
（`./work/gates.sh` exit 0，含 `log-schema`、`failure-origins`、`cache-lock` 的覆盖）。
并发复验：`run-unit` 与 `run-tests` 同时启动时，后者打印 `cache group 'global' is busy` 并等待，
两者均通过，未再出现 `rm: Directory not empty`。按用户裁定未跑全量矩阵：本次只改日志事件/
字段名、方法名、缓存锁与文档，未改发射逻辑；`live-across-suspend-reach` 与 `delivery-ladder` 两道读新事件名
的门已在结构门内通过。
上一条读数（`d8af6d…`，日志 schema 与调试开关收口）：构建 **BUILD OK**、单元 **25/25**、正例抽样
**156/156**（`zcall spawn drain yield`，另复跑 6 例格式化后 smoke）、拒降 **81/81**、结构门
**31/31 pass / 0 red / 0 skip**。
上一条读数（`c98489…`，spawn 拒绝 helper 收敛之后）：全量正例 **627/627**
（runfail 0、crash 0、timeout 0）、编译器源码全量单元 **73/73**、拒降 **81/81**
（`./work/run-reject.sh`）、形状矩阵 **156/156**（`SHAPE OK`）、结构门 **32/32 pass / 0 red /
0 skip**（`./work/gates.sh` exit 0）、注解门 `errors=82/82 notes=7/7`。
上一条读数（`f9c7f5…`，操作数走查 wrapper 删除之后）：正例 627/627、单元 73/73、拒降 81/81、
形状 156/156、结构门 32/32、注解 `errors=82/82 notes=7/7`。
上一条读数（`4deb4c…`，失败助手按 Failure 分类命名之后）：正例 627/627、单元 73/73、拒降 81/81、
形状 156/156、结构门 32/32、注解 `errors=82/82 notes=7/7`。
上一条读数（`471ba80a…`，结果模型收敛收尾后）：正例 627/627、单元 73/73、拒降 81/81、
形状 156/156、结构门 32/32、注解 `errors=82/82 notes=7/7`。
上一条读数（`ee870034…`，同一结果模型的注释收尾后）：正例 627/627、单元 73/73、拒降 81/81、
形状 156/156、结构门 32/32、注解 `errors=82/82 notes=7/7`。
上一条读数（`de712a0f…`，结果模型收敛的同一批注释收尾前）：正例 627/627、单元 73/73、拒降 81/81、
形状 156/156、结构门 32/32、注解 `errors=82/82 notes=7/7`。
上一条读数（`4ce4fce6…`，结果联合收敛之后）：正例 627/627、单元 73/73、拒降 81/81、
形状 156/156、结构门 32/32、注解 `errors=82/82 notes=7/7`。
上一条读数（`ab719cff…`，失败处理第二批之后）：正例 627/627、单元 73/73、拒降 81/81、
形状 156/156、结构门 32/32、注解 `errors=82/82 notes=7/7`。
上一条读数（`e4fa653c…`，失败处理第一批之后）：正例 627/627、单元 72/72、拒降 81/81、
形状 156/156、结构门 32/32、注解 `errors=82/82 notes=7/7`。
上一条读数（`fd729e92…`，命名审查收尾之后）：正例 627/627、单元 72/72、拒降 81/81、
形状 156/156、结构门 32/32、注解 `errors=82/82 notes=7/7`。
上一条读数（`1c951480…`，`pseudo` → `z_inst` 词汇迁移之后）：正例 627/627、单元 72/72、
拒降 81/81、形状 156/156、结构门 32/32、注解 `errors=82/82 notes=7/7`。
上一条读数（`7abcaba1…`，第二轮命名 review 落地、`Sema` 注释尚未改词）：正例 627/627、单元 72/72、
拒降 81/81、形状 156/156、结构门 32/32、注解 `errors=82/82 notes=7/7`。
上一条读数（`e07b6c76…`，诊断专题只读 review 的发现全部落地之后）：正例 627/627、单元 72/72、
拒降 81/81、形状 156/156、结构门 32/32、注解 `errors=82/82 notes=7/7`。
上一条读数（`852a19fe…`，survey 自审分族之后；该指纹只比它多了 `zig fmt` 的对齐，读数未重跑）：
正例 627/627、单元 72/72、拒降 81/81、形状 156/156、结构门 32/32、注解 `errors=82/82 notes=5/5`。
`rej-zfn-nesting-cap.zig` 在这一轮抓到过一次真回归：平铺普查在 `nest_depth` 降级之后仍跑，
把没走到的 `z_yield` 报成 `survey-yield-table`（ICE），而不是 "nesting deeper than 1024"。
上一条读数（`9c7a7af5…`，诊断覆盖收口之后）：正例 627/627、单元 71/71、拒降 81/81、形状 156/156、
结构门 32/32（新增失败原点门；注解语法扩到 `// note:`，读数已在上一行并入）。
诊断侧抽查：三条 argument-count 路径现在逐字一致（`zcall: expected 0 arguments, found 1`），
`zfn f() type`／`comptime_int`／generic 实例／`ResumeArg=type`／`Result=type` 都在 Sema 注册点被拒并带族措辞，
`z_lowering` 的 6 个 failure 助手（`decodeFailure`／`decodeFailureFmt`／`decodeCalleeFailure`／
`instructionFailure`／`driveFailure`／`checkFailure`）加 `spawnRefusal`（写自己的 `spawn-refusal:` 事件）
是唯一写失败原点日志的地方（失败原点门 + teeth 注入）。
门禁的热跑约 14–15 秒；碰上门的缓存清空时 `cache-isolation` 与 `build-config` 各约 36 秒，这是缓存温度，
不是门的问题（见本节末段）。
上一条读数（`7ccdd60f…`，诊断按 owner 分族与 reject 报文统一之后）：正例 627/627、单元 71/71、
拒降 71/71、形状 156/156、结构门 31/31。
上一条读数（`f79bb6e7…`，零位 loop switch 折叠之后）：正例 626/626、单元 71/71、拒降 70/70、
形状 156/156、结构门 31/31；零位族探针已全部转正。
上一条读数（`4f27cc4a…`，零位值的存储与使用点收敛之后）：正例 623/623、单元 71/71、拒降 70/70、
形状 156/156、结构门 31/31；`zst-` 探针只剩 1 REJECT（零位 loop switch）。
上一条读数（同日前一指纹 `2dd830ce…`）：正例 576/576、单元 71/71、拒降 70/70、形状 156/156、
结构门 31/31；`zst-` 探针 30 PASS / 6 REJECT / 8 CRASH。
第 32 道是 `teeth`：门自己的负例扫描（30 例）现在是矩阵的一部分，因为一个只靠仪式重跑的证据
正是它要防的东西；它跑在同一个池里，被最慢的门挡住，总时间没有变化。
门禁的热跑数字随缓存温度变化：冷缓存时 `build-config` 与 `cache-isolation` 各约 36 秒（两者要编同一个
build runner 且并发跑，见 §6.11），热跑时这两道各不到 1 秒与约 4 秒。
上一条读数（2026-10-30，工作区契约收口，clean `--full` 自举）：正例 563/563、单元 71/71、
拒降 70/70、形状 156/156、结构门 30/30（21 秒）、手跑负例扫描 19/19。同一次 `--full` 顺带验证了
两件事：构建缓存真的按 export 落在 `work/cache/build`（构建链不在树根写 `.zig-cache`/`.zig-global-cache`；
手跑 `zig fmt` 留下的空 `.zig-cache/tmp` 是合法访客），以及整套矩阵跑完后 `work/tmp` 顶层为空
（用例的相对写入落在各自的运行目录里）。
上一条读数（同日工具树重组批次，同一指纹——编译器源码未动，动的是 workspace）：正例 563/563、
单元 71/71、拒降 70/70、形状 156/156、门 29/29（24 秒，含当时的 `log-hygiene`）、负例 14/14。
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

> **2026-10-28 探针池变更**：新增 13 个 `zfn-param-*` 已知失败探针（“零位形参帧槽错位”）。
> 2026-10-31 该批已修复并转正为 `tests/zfn-param-*`，探针目录不再保留；当时的读数只作历史记录。
> **2026-10-28 ZST/comptime 探针读数**：第一批 `./work/run-probe.sh zst-` 为 **18 PASS / 3 REJECT / 2 CRASH**（23 例，含一个名字匹配的 comptime 探针）；runtime/consumer 第二批为 **12 PASS / 3 REJECT / 6 CRASH**（21 例，字面量 PASS 已发现是 OPV 折叠的假阳性）；两批合并的 `./work/run-probe.sh zst-` 为 **30 PASS / 6 REJECT / 8 CRASH**（44 例）。`./work/run-probe.sh comptime-param-` 为 **5/5 PASS**。这批仍是 triage，不是新基线；形参批与 ZST 批已分别于 2026-10-31 转正，旧读数只作历史。

> **Arch 主机复核（已完成，2026-10-30）**：本条原为挂账——上面的指纹只在家侧（Ubuntu 24.04／GCC 14.2）
> 验过。现在 Arch 主机（GCC 16、glibc 2.44、binutils 2.47）上的一次 clean `./work/build.sh --full`
> 已把它跑完：① 自举链在当前树仍绿（`-DZIG_TARGET_TRIPLE` 由 `gcc -dumpversion ≥ 16` 自动选中，
> 即 x86_64-linux-gnu.2.39 显式 triple）；② 当年 `.sframe` 链接失败的触发姿势
> `stage3/bin/zig build-exe <test> -lc` 仍 exit 0（`tests/zfn-cimport.zig` 经 `run.sh` 的 `*cimport*`
> 分支带 `-lc` 跑，全量矩阵 PASS）。当时的指纹为 `fe8b5883…`（那之后编译器源码又有过改动，
> 当前值只看本节首段）。
> 三种错误措辞的分层判据（`fatal linker error` = stub linker／`error in <f> (.sframe)` = 旧 GNU ld／
> `unknown ... type` = LLD）与取证清单保留在
> `docs/discussions/2026-10-27-sframe-crt-link-failure-attribution.md` §6 —— 那次只验证了当前形状，
> 判据本身以后每次改 target/crt 选择都还用得上。

---

## 6. 交接状态（2026-10-31）

**当前结论**：2026-10-30 的工作区收口（顶层布局、`work/tools` 分组、`work/log`/`work/tmp`/`work/cache` 三棵树的契约、
脚本把目录与 cache 环境集中到 `lib/dir.sh` 一处）已落地，状态与判据在 §6.11。
2026-10-31 依次关闭了“零位值的存储与结果位置”“零位 yield/zcall 值的使用点”“零位 loop switch 的
case 选择”“诊断报文把两个受众焊在一起”“位置守卫与 `@spawn` 报文的措辞”“隐藏三参不进用户侧 argument count”
“comptime-only 的结果与恢复值”“失败原点的日志与返回值同源”“note 与 error 一样要对账”“survey 的表检查
不再冒充形状拒绝”（§2），当前：
门禁 32/32（热跑 14–15 秒，含 30 例负例扫描 `teeth`）、四套矩阵全绿（正例 627/627、拒降 81/81、形状 156/156、
单元 73/73）。矩阵与结构门是两条命令（`./work/run-reject.sh`、`./work/gates.sh`），两种 0 分别报数。

**下一步**：优化面两项（条件挂起的 loop 多入口、hidden params 的 `noalias`/TBAA）；之后跨 `-M` module 的 `zcall` 不内联（待裁定）、aligned tuple
边界收敛（fail-loud 优先）。诊断面的覆盖已收口：`tests-reject/` 逐条对账（error ＋ note），
不可达的两类写在 `docs/failure-handling.md` 的“没有夹具的守卫”——`std.ztask` 的 7 条库契约守卫（发行版
里造不出来）、`recordZUserRetTy` 里照抄上游形状的死支（`{s}return type '{f}' not allowed`，四种形状
实测都被更早的检查先拦）；`Survey.Audit` 的六个表检查现在挂在 `internal.check.survey_audit`（ICE ＋ token），
不再冒充形状拒绝。

### 6.1 已完成：AIR tag `z_cond_br`

命名审查 §6 的最后一个 tag 拼写项已落地。上游 `Air.Inst.Tag` 的复合 tag 用 snake_case
（`cond_br`、`switch_br`、`loop_switch_br`、`switch_dispatch`），本仓原 tag 是唯一缺少
词间下划线的 z tag；现在统一为 `z_cond_br`。`ZCondBr` 类型名与 `appendZCondBr` / `writeZCondBr`
函数名保持不动：它们遵循类型/函数的命名方式，不是 AIR tag 字面量。

改动覆盖 14 个源码文件、`work/tools/gates/check-operand-audit.py`（该门后来随调试开关退役，
见 §6.12），以及 `docs/z-spec.md`、
`docs/conventions.md`、`docs/glossary.md` 和本台账。AIR dump 的计数现为
`z renderings: z_yield=12 z_call=5 z_cond_br=21`；验证见 §6.6.8。

### 6.2 命名审查的处置（2026-10-28，§6.6 改判除外）

六个命名重构提交：`6dfecd34`（拒绝/日志动词）、`9aa556b6`（body 表、谓词、drive call）、`fbc6b701`
（一概念一名：slot/frame/alloc 家族、label、snapshot）、`a35ff36c`（`Air.Inst.Index` 一律 `_inst`、
偏移与序号留 `_idx`；`ZCondBr.t_id/f_id` → `then_label`/`else_label`）、`e4621b80`
（`ZSpawn.call/alloc` → `z_call_ref`/`allocation`；`Type.zAbiHiddenStart`）、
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
| `ZSpawn.call` → `zcall` | 用 `z_call_ref` | `zcall` 是关键字，但 tag `z_call` 不是，直接写 `.z_call`；且 `z_call_inst` 已被 pass 用作 `Air.Inst.Index`，Ref 字段同拼写会重演 `state_ptr`/`state_ptr_idx` 事故 |
| `BaseRefs.null_opt` → `opt_null_ref` | 用 `null_opt_anyopaque_ref` | 限定词顺序的问题让位给「说清是哪种指针」；`opt_anyopaque_ty` 组的后缀已统一 |
| 用户可见诊断前缀 | 统一为 `z lowering pass` | 诊断与 `tests-reject/` 夹具一起改；代码注释前缀用 `// z-dialect:`；活文档的总体名称用 `z dialect`（见 §6.6） |
| `z_lower` 内部类型/工具带 `Z` 前缀（如 `ZSite`、`ZSnapshot`、`ZFnRecord`） | 去掉 `Z` | 审查结论：`Z` 只给方言/ABI 与 AIR tag；内部已是 `CallSite`/`AirSnapshot`/`FnLoweringRecord`/`ChildBodies` |
| `dev.Env.llvm_only` 加 z 标记 | 保留自然拼写 | 它出现在用户可见的 `-Ddev=llvm_only` 上，fork 身份由 doc 注释标明 |

`SpawnSite.decode` 的步骤串（`"zcall-ref-not-an-index"`、`"not-a-zcall"`、`"zcall-not-located"`）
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
- `rename-identifiers.py --scope-lines` 使用 1-based 行号，行号只在当次文件状态下有效；后续文件增长时不要复用旧范围。
- `check-walk-lockstep.py` 的 `ZSpawn` 行钉的是五个 Ref 字段与 `init_args_len` 的**位置和数量**，
  字段改名（`z_call_ref`/`allocation`）不影响它；改动顺序或数量才会红。

### 6.5 接续状态

1. 命名审查、零位三案（§2「零位值的存储与结果位置」「零位 yield/zcall 值的使用点」「零位 loop switch
   的 case 选择」）、日志 schema 与缓存组锁均已收口；零位用例已转正为 `tests/zst-*.zig`，不再跑
   `./work/run-probe.sh zst-`，旧探针读数只作历史（见 §5 的 2026-10-28 注）。
2. 当前待办按 §3 顺序：优化面两项 → 跨 `-M` module 的 `zcall` 内联裁定 → aligned tuple 边界收敛；
   诊断面的覆盖已收口（§6「下一步」）。
3. 不要为了通过测试弱化验证器：自检失败仍要点名具体检查（`internal.check` 的 note），
   不是删验证器名。（2026-11-01：`check-zverifier-teeth.sh` 与它的注入开关已退役；这条要求现在落在
   源码检查与 note 的 token 上。）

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
- `z_lowering.zig` 的唯一 public 入口是 **`lowerFnBody`**：它对每个已分析函数体运行（普通函数也要展开 `@spawn`/`@resume`/`@cancel` z 指令），不只是 zfn；模块 namespace 已经限定 z，函数名不再重复 z 前缀。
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
    param_ty: Type,
};
```

- `CallSite.user_args: []CallArg`：`param_ty` 是 callee 的形参类型，用于子帧参数槽。
- `SpawnSite.user_args: []CallArg`：`param_ty` 同样是 callee 声明参数的类型，用于 spawn frame 的参数槽。
- `SpawnSite.user_args` 与 `CallSite.user_args` 现均为 `[]CallArg`；`init_args` 仍是单独的 ref 列表，不参与配对。
- 执行后同步 `PlanTables.deinit`、`relinkSiteArgs`、`localUseIsPlainAccess`、`emitChildCall`、
  `BodyPrologue.redirectUses` 等读取点。

#### 6.6.4 `verify*` 家族按失败通道拆分（已完成）

| 现名 | 失败通道 | 目标名 |
|---|---|---|
| `verifyLoweredAir` | panic/ICE | `assertLoweredAir` |
| `verifyBody` | panic/ICE | `assertBodyShape` |
| `verifyEmittedBody` | `FailureOr` | `checkEmittedBody` |
| `verifySlotAlign` | `FailureOr` | `checkSlotAlign` |
| `FrameSignature.verify` | panic/ICE | `assertFrameSignature` |
| `VerifyVisibility` | 辅助类型 | `DefinitionVisibility` |

规则：`assert*` 失败 panic；`check*` 返回判定或已分类的 `FailureOr`，调用方传播或回滚；`report*` 只报告。
`z_lowering.zig` 内不再用 `verify*` 作为动词。`check-zverifier-teeth.sh` 的脚本名当时暂时保留，避免把 gate 名和函数名绑死；该门现已随调试开关退役。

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
12. AIR/ZIR tag 声明与列举按逻辑序重排；tag 数据字段统一为 `z_call_*`，源级 `zcall_edges` 与 `SpawnSite.decode` 的日志键保留。
13. 验证见 §6.6.8。

#### 6.6.8 验证读数（顺序/命名批次）

- `./work/build.sh`：OK（2026-10-29 18:08，stage3 `f209f58e…`）。
- `./work/run-unit.sh z_lowering`：22/22（2026-10-29 18:09）。
- `./work/run-tests.sh`：563/563 PASS（2026-10-29 18:09）。
- `./work/run-reject.sh`：70/70 全拒，机内门 exit 0（2026-10-29 18:15）；`rej-spawn-frame-too-large-ctx-none` 已钉住 `z lowering pass could not lower`。
- `work/tools/gates/check-guard-coverage.sh`：guards=49 covered=37 gaps=0 allowlisted=12 pins=16；`tests/drive-status-encoding.zig` PASS。
- `z renderings: z_yield=12 z_call=5 z_cond_br=21`；`check-zverifier-teeth.sh` 4 个注入仍被点名；glossary anchors=101 stale=0。
- 日志 scope 同步为 `z_lowering`：`--debug-log z_lowering`，工具与文档已一起切换。

#### 6.6.9 命名审查的逐节盘点（已收口）

审查文档 `docs/discussions/2026-10-28-zlower-naming-review.md` 是参考记录，状态以本节为准。
盘点口径：旧名要从活跃树（`src`、`lib/std`）消失还不够，替换名必须真的存在且语义对得上；
跨文件项另核门禁（`check-walk-lockstep.py`、`check-operand-audit.py`（已退役）、`check-glossary-anchors.py`、
`check-source-doc-refs.py`）与 `census-frame-bytes.py` 的日志接口。

| 章节 | 原指控 | 现状与取证 |
|---|---|---|
| §2 历史代号 | `EXP-A`/`Plan-B`/`v6`/`spawn0`/`ar value`/`frame_off`/`cur_body`/`parts 4 through 8`/`Phase one`/`Phase two` | 活跃树 0 处。文件头改为具名导航图并配 `check-section-map.sh` 双向校验（比原建议的"只留当前导航图"多一道闸） |
| §2.1 诊断标签 | `@tagName` 变量名泄到用户文案；变体按 `shape` 命名 | `Failure.Shape` 的三个成员（`nesting_limit`/`instruction`/`spawn{FrameTooLarge}`）；不是形状的读取失败进 `internal.decode{air,callee,spawn,drive}`。`Shape.spawn` 带三个可行动的字节数；`debugTag`/`debugDetail` 只出现在 debug 日志 |
| §2.2 `walkAbstainNote` | 对所有 abstain tag 返回 `null`，名字许诺不存在的措辞 | 选了"补措辞"：4 个 abstain tag（wasm 1、GPU 3）各有人话，说的是"zfn 体不能用这条指令"（它们只在拥有它的目标上被 Sema 放行，而 zfn 体由本 pass 发射）；`check-walk-lockstep.py` 报 `abstain=4`，与实现覆盖的 tag 数一致 |
| §3.1 `site`/`station` | `site` 兼指六种角色，`station` 是自造隐喻 | `station` 全仓 0 处，族名 `CallSite`/`YieldSite`/`SpawnSite`；`plan.sites`→`suspend_points`、`site_rank`→`suspend_ordinal`、`drain_sites`→`drain_owners`、`site_users`→`user_arg_refs`、`prologue_site`→`prologue_kind`、`spawn_sites`→`spawn_site_count`。`site_of` 没按原建议改 `station_of`（`station` 已退役），实际是 `call_site_of`。glossary 的 `site` 定义重写为"识别期静态记录"，过期的 `arm_sites`/`loop_site`/`switch_site` 一并删除 |
| §3.2 `result`/`ret`/`r` | 五种拼法 | 三组采纳（`child_result_ty`、`result_ptr_inst`、`ActorRet`→`DriveStatus`），两组否决，见下 |
| §3.3 `child`/`recall`/实参 | `recall` 是"回忆"；实参六名一物 | `recall`→`drive_call`（`DriveCallOperands`/`emitDriveCall`）；平行数组合成 `CallArg{ ref, param_ty }`，`ptypes` 因此不再需要存在；`users`→`user_arg_refs` |
| §3.4 `block`/`container` | `value_blocks` 装 loop/inline block | `value_containers`/`valueContainerPtr`/`valueContainerStaysOnStack`/`CallResultTarget.container`；`block_stack` 只剩上游 SPIR-V 的真 block stack |
| §3.5 `slot` 四义 | `Survey.Slot`、输出参数、`hook_slot` | `Slot`→`BodyKind`；`first_failure` 局部量（无独立类型）；`hook_slot`→`hook_insts`；`slot` 只剩帧/存储槽义 |
| §3.6 三套 body-kind | `Survey.Slot`/`Arm`/`CondArm` 同域三拼 | 合成 `BodyKind`（`main`/`block_body`/…/`switch_else`/`drain_body`），`Arm`/`CondArm` 计数 0，`InstLoc.body_kind` |
| §3.7 动词族 | `verify*` 混合 panic/bool，`audit*` 五种通道 | `fn verify*` 计数 0：`assert*`（panic）/`check*`（返回判定）/`decodeFailure`·`decodeFailureFmt`·`instructionFailure`·`driveFailure`·`checkFailure`·`spawnRefusal`（返回已分类 `Failure`）/`report*`（诊断）/`audit*`（只剩三个可选诊断） |
| §3.8 `local`/`promotion` | 帧组叫 local；`spill promotion` 方向矛盾 | 帧组 `appendBodySlot`/`bodySlotBase`/`has_body_slots`；`LocalDemote`/`localStaysOnStack`；日志改 `local-demote:`/`spill-placement:`/`body-slot-placement:`，`census-frame-bytes.py` 三个正则同步 |
| §3.9 `users` 双义 | 调用实参 vs def-use | 调用侧实参用 `user_args`/`user_arg_refs`，callee 侧 `.arg` 序列用 `user_param_insts`；`UsersIndex`/`UsersCursor` 保留（真 def-use） |
| §3.10 `actor` | z_fn 体叫 actor | `actor` 在 `src` 与 `lib/std/ztask.zig` 计数 0；公开 ABI 枚举改 `DriveStatus`（强于原建议的"先别动"） |
| §4 名不副实 | 整表 | 逐项核对：旧名 0 且替换名存在（`frame_ptr_inst`/`params_start`/`buildPlan`/`surveyBodyRefFor`/`bodyContaining`/`ownedBody`/`SlotLayout`/`FrameSignature`/`CrossSuspendSubject`/`walkInstruction`/`logAllocStore`/`isNamedContainerField`/`fits_try_ptr`/`state_tag_ty`/`error_union_ty`/`payload_offset`/`residual_tag`/`prologue_kind`/`typed_ptr`/`widerChildFrameTy` 等）。其中 `fits_try_ptr` 之后随 survey 自审分族改为 `Survey.Audit.air_table_try_ptr`，此处只记该批次核对通过的替换名 |
| §5.1–5.4、§5.6、§5.7 | `_idx`/`_id`/`_ty_ref`/`_req`/`alloc_*`/谓词 | `state_ptr_inst`、`pc_load_inst`、`*_label` 族、`_ty_ref` 族（`BaseRefs` 已无裸 `_ref` 的类型 ref）、`yield_slot_requests`、`local_insts`/`local_slot`/`local_stack`、`isContainerTag` 一族与 `skipsOperandAudit` |
| §5.5 缩写与隐喻 | `ptypes`/`r_ty`/`aux_data`/`TerminalSeq`/`hint_bag`/`zcall` | 前四项已消（`TerminalSeq` 原名即完整拼写）；`zcall` 已随关键字重定名转正；`hint_bag*` 见下 |
| §6 跨文件 z 命名 | `zGet*`、`...TypeOf`、`Z` 前缀四义、`Air.zig` 三项 | `getZTaskInfo`/`getZTaskTypes`/`getZDriveStatusTy`；`taskTypeOfZFn`；`z_cond_br`＋`then_label`/`else_label`＋`ZSpawn.allocation`/`z_call_ref`；`Z` 只留给方言/ABI 与 AIR tag（内部 `CallSite`/`AirSnapshot`/`FnLoweringRecord`/`ChildBodies`） |
| §7 命名宪章 | 规则表 | 成立；点名的两处违反（`CallSite.args`、`Ty`/`Type`）已在下方修掉 |
| §8 落地项（机械组／概念层组） | 机械项、概念项、三处冲突修正 | 全部落地，含三处冲突修正（`spawn_inst_loc`/`switch_pc_ty`/`user_arg_refs`）；`setFresh` 在 `docs/perf-baseline.md` 的引用同步 |
| §9、§10 | — | 无动作项 |

**设计/API 组的裁定**（原文档 §8 最后一组五项，全部有结论）：

| 项 | 处置 | 依据 |
|---|---|---|
| `Air.zig` 的 `z_condbr`、`ZCondBr.t_id/f_id`、`ZSpawn.alloc` | 已改：`z_cond_br`、`then_label`/`else_label`、`allocation` | §6.1、§6.2 |
| `Z` 前缀含义收窄；`zGet...` 退役 | 已改：`Z` 只给方言/ABI 与 AIR tag；跨文件 helper 用 `verb + Z + Noun`（`getZTaskInfo`、`recordZUserRetTy`、`taskTypeOfZFn`），`zUserRetTyOfCallee` 一类原名保留 | §6.6.1 |
| `ActorRet` 是否保留 | 已改：公开 ABI 类型改为 `DriveStatus`（用户裁定），`Task.fromCtx` → `from_ctx` | §6.6.6 |
| `station` → `resume_point` | **不做**：`station` 已随 `CallSite`/`suspend_points`/`suspend_ordinal` 这组改名整体退役，仓内 0 处。现行词是"挂起点（suspend point）"＋`suspend_ordinal`；再引入 `resume_point` 会与 `ResumeArg` 及 resume 恢复点混淆 | §6.6.6 |
| `result`/`ret`/`r` 全链路统一 | **维持否决**：`TaskHead.result_ty` 一类保留（结构体名已限定角色，前缀是冗余）；子结果侧已统一为 `child_result_ty`；`user_ret` 轴保留（它区分的是 user payload vs `DriveStatus`，不是"哪个结果"） | §6.2 |

这两组否决否的是"统一"这件事本身，不是某个具体方案，所以不进 §2.1 的重开判据表：
要重开得先举出一个结构体里并排住着两个语义不同的 result、且 `child_` 这类限定词不够用。

**盘点发现的六处遗留，处置如下**：

| 项 | 处置 |
|---|---|
| `CallSite.args` 与 `SpawnSite.user_args` 同类型同义异名（宪章"跨结构复用必须同名"） | 改 `user_args`：字段声明与全部读取点，`decodeCallSite` 的局部变量、`appendChildCall` 的形参、字段现在同名；callee 侧的 `.arg` 序列另名 `user_param_insts`，不混用 |
| `zUserRetTypeOf` 与 `zUserRetTyOfCallee`/`getZDriveStatusTy` 同族两种拼法 | 改 `zUserRetTyOf`（Zcu 声明、Sema 调用点、`PerThread`、`z_lowering` 同步） |
| `Survey.Reason.audit`：动词当原因标签 | 改 `table_incomplete`，与 `Survey.complete` 成对，措辞仍是"the body survey missed a z_yield"。**已被取代**：`table_incomplete` 现名 `Survey.Audit.yield_table`，与五个 `fits_*` 一起迁出 `Reason` 到自检族（见 §2「诊断措辞按谁能修分族」），本条只记当时的处置 |
| `for (user_arg_refs) \|user\|`：`user` 在本文件只指 def-use 消费者 | 改 `\|arg\|` |
| `hint_bag_count`/`hint_bags` 是否换 `hint_word*` | **不改**：`bag` 是上游 `Air.UnwrappedSwitch.getHintInner` 对同一个打包字的称呼（`branch_hints_start` 按 `idx / 10` 索引），换词会让读同一版式的两处代码用两个词；在计数点写明出处，免得下一轮审查再改一次 |
| `SpawnSite.alloc_ref` 是否改 `allocation_ref`；`checkSlotAlign` 与 `requireSlotAlign` 同名不同事 | **都不改**：`alloc_align`/`alloc_size` 是 `Task` 头字段名（`TaskHead.resolve` 按名证），`SpawnSite` 的 `alloc_*` 族沿用 ABI 的词；`checkSlotAlign` 校验的正是"帧派生指针恰好声称帧保证的对齐"，与 `requireSlotAlign` 是同一承诺的判定侧与记录侧。两处各补一句交叉引用 |

**仍保留的同族字符串**：`SpawnSite.decode` 的步骤串（`"zcall-ref-not-an-index"`、`"not-a-zcall"`、`"inner-not-a-call"`）。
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
| z 标记两种位置：22 个 `z<Verb>` 与 20 个 `verb+Z+Noun`，同一文件里并存（Sema 的 `expandZCall` 与 `getZTaskInfo`） | `conventions.md` 命名节改写：标记挂在**名词**上、动词在前，判据是"主语是不是方言概念"而不是"代码属不属于 fork"；15 个函数按新规则重拼，2 个纯名词短语保留 |
| `zirZFieldCall` 不是 tag handler（没有 `.z_field_call`，是 `.field_call` + `is_zcall`） | 改 `zirZCallFromField`，档注首段写明"不是 tag handler"；规则节补一条"非 handler 不得套用 `zir<Tag>` 拼法" |
| `z_label_bbs`：`bbs` 不在许可缩写表里，且注释自称上游 master 叫 `z_label_blocks` | 改 `z_label_blocks`；删掉"Upstream counterpart: master …)"整句（指移动目标、多余右括号），`BB` 也展开为 "LLVM basic block" |
| 注释里的 `R` 有三义：返回类型（`*R`）、resume 块（`store pc=R`）、与 label 无关的残留（llvm 的 "R label"） | 返回类型一律写 `UserRet`，resume 块写 words（"a top-level resume block"），llvm 那处删除；spec 侧 3 处"返回类型 R"改 `UserRet`，并在 §5.3 的 `S`/`R` 定义处注明"此 `R` 是 resume 块，与已退役的返回类型记号无关" |
| `ZDrainKey.site` / `InstLoc.drain_site` 与 glossary 的 `site`（识别期记录族）矛盾，而 `z_lowering` 早把这批 ref 叫 `drain_owners` | 改 `ZDrainKey.owner` / `InstLoc.drain_owner`；`drainRangeOf`/`writeDrainBody` 的形参与一处循环变量同步为 `owner`（日志串里的 "zcall site" 保留，它描述的正是那个站） |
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
| | `Air/print.zig` 的 z_call 打印函数：兄弟 `writeZSpawn`/`writeZLabelId`/`writeZCondBr` 都按 tag 1:1，tag 是 `z_call` | 已改 `writeZCall` |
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
- 三道读 transcript 的门（注解对账、重复诊断、z 指令残留）跟着门走，仍读 `work/log/run-reject`；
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
- `work/tools/` 按"读者运行前需要知道什么"分四个目录：`gates/`（一门一文件，与 `gates.sh` 一一对应）、
  `lib/`（被 source/import 的共享件，永不执行）、`source-ast/`（AST 桥自成一包）、`census/`（只读仪器）；
  根上是四个手跑工具，按"写到哪里"区分（`.git-upstream`、源码、`tests-probe/`）。产线之外的套件是**入口**
  而不是工具，因此放在 `work/suites/`（与 `work/run-*.sh` 同为入口层）。条目 66 → 9。
- 命名统一到已有的动词前缀族：`audit-borrows.py` → `check-borrow-lifetimes.py`、
  `gate-teeth-sweep.sh` → `sweep-gate-teeth.sh`、census 一族动词前置（`census-frame-bytes.py` 等）。
- 删 11 个零引用且任务已完成的一次性工具（注释译本轮、混合体拆分、分派测量、5 个无人引用的维护普查），
  `check-air-view-liveness.py` 反而升为第 28 道门（它守的 `-OReleaseFast` 崩溃类本来就便宜到该常跑）。
- 深度耦合修根：8 个用 `parents[N]` / `../..` 数层数的工具改走 `lib/repo.py`（向上找 `.git`）；
  `sweep-gate-teeth.sh` 里覆盖计算值的硬编码 `ROOT=/root/zig-co` 与本文件内重复的 `set -uo pipefail` 删除。
- 日志树：布局契约在 `conventions.md` §4.1，实现收在 `lib/dir.sh` 一处（引擎、单测、交叉矩阵、门的池共用；
  它后来连同缓存与临时树一起并入了同一个库，见 §6.11），`run-unit.sh` 从"散文件"改为同形运行目录并接受
  同一剪枝。判据是 `work-tree` 门（它取代了只查日志树的 `log-hygiene` 并把 `work/tmp`、`work/cache` 一并纳入）。

**验收**：`gates.sh` 29/29（负例扫描 14/14）、`run-tests.sh` 563/563、`run-reject.sh` 70/70、
`run-shape.sh` 156/156（`SHAPE OK`）、`run-unit.sh` 71/71、`work/log` 26 项 ≈ 30M。

### 6.10 门禁提速与调度器丢判决（2026-10-30，已落地）

> 本节保留当时的提速记录；`check-zverifier-teeth.sh` 与 `zverifier` 注入后来已随调试开关退役，
> 见 §6.12。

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

### 6.11 工作区目录契约（2026-10-30，已落地）

**现状**：`work/log`、`work/tmp`、`work/cache` 三棵树各有一份契约，实现在 `work/tools/lib/dir.sh`
一处（旧的 `cache.sh` 与 `log-run.sh` 已并入），判据是 `work-tree` 门；树、预算与旋钮写进
`conventions.md` §1.1（缓存树）、§4.1（日志树）、§4.2（临时树）、§4.3（`ZIG_CO_*` 全表）、§2.3（脚本公约）。
门禁 32/32（热跑 14–15 秒，其中 `teeth` 就是 30 例负例扫描），四套矩阵全绿。（2026-11-01：移除
`operand-audit` 与 `zverifier`、加入 `log-schema` 后为 31/31；再加入 `cache-lock` 后为 32/32，
当时负例 26 例；此后新增模式位、树根缓存、散缓纠正与 allowlist pin 四例，现为 30 例；见 §6.12、§6.13、§6.14。）

**缓存树**：`work/cache/{local, global, build/{local,global}, tests/local, unit/local, gates/<gate>/{local,global},
cross/{local,global}, probes/local, source-ast/{local,global}}`；`{local,global}` 是手跑默认对（唯一不表示
角色的两个目录，脚本引用它会被 `work-tree` 门的静态检查判红）。分组依据是**什么使它失效**而不是谁读它：
stage3 的消费者共享一个 global（编译的确实是同一批产物），自举链与 AST 桥各有一份（三者报同一个版本串，
manifest 以版本串为键）；local 按消费者分离，因为清理事件不同且每次都是整删。预算 = 该组一次冷构建实测 ×2，
当前值见 `conventions.md` §1.1。

**四条并发约束（都是实测踩出来的，括号里是违反时的读数；第 1 条已随 `zverifier` 退役，现行缓存组锁见 §6.13）**：

1. **注入式编译器的 ZIR 不能与 stage3 共用 global cache。** `ZIG_CO_ZVERIFY_MUTATE` 改的是每个 zfn body 的
   发射结果，而模块 ZIR 的 cache key 只哈希源文件与 flag，不含该环境变量。共用 global 时，注入式编译把打了
   补丁的 `std.ztask` ZIR 写在 stage3 的同一个键下，此后**每个导入 std 的编译都要重新分析整个模块**
   （同一 pin 的 user 时间 3.1s → 11.9s，四道引擎门被一起拖到 40s 以上，看起来像锁争用）。
   因此 `check-zverifier-teeth.sh` 用 `zig_co_use_cache gates/zverifier/local gates/zverifier/global`，
   两道 cache 都私有。**2026-11-01 退役**：该注入与 `zverifier` 门已随调试开关移除，这条约束不再有活消费者；
   保留这段作为当时的 cache 隔离依据。
2. **整棵树的裁剪只能由池的所有者做一次。** `zig_co_cache` 的裁剪是"每进程每组一次"，而门是**兄弟进程**：
   晚启动的门会清空兄弟门正在编译的共享组（`work/cache/gates` 曾被从 347M 清空，
   `build-config` 与 `cache-isolation` 各 38s，因为要重编 build runner）。`gates.sh` 因此用
   `zig_co_trim_all` 把整棵树裁一遍并 export `ZIG_CO_CACHE_TRIMMED`，子进程（含嵌套跑的引擎与门）看到标记
   就不再裁。"只在开工前整删"于是是**整个运行**的性质，不是单个进程的性质。
3. **嵌套跑的引擎不得做 cache 维护。** `run.sh` 在编译器指纹换代时整组清空 `work/cache/global`
   （戳是二进制的 sha256，`build.sh --full` 每次都会让它变），而门的 pin 会在 gates 池里再起一次引擎
   （`lib/pins.py` 跑 `run-tests.sh`）：清空正好落在兄弟门链接 `compiler_rt` 的瞬间，`c-opt` 与
   `cache-isolation` 以"cannot open …/libcompiler_rt.a"假红，且**只在 `--full` 之后的那一次**复现。
   判据是 `ZIG_CO_CACHE_KEEP=1`：嵌套运行既不清空也不更新戳，留给下一个真正拥有 cache 的顶层运行
   （`pins.py` 与 `cache-isolation` 的内层 gates 都带这个变量）。
4. **启动别人的 run owner 的包装自己必须是 owner。** 锁的继承规则是“嵌套进程只能用父进程已持有的组”，
   所以 `gates.sh`、`sweep-gate-teeth.sh`、`check-cache-isolation.sh` 这三个“会去启动别人”的入口都先
   `zig_co_trim_all` 拿下整棵树。只锁自己那一组再拉子 runner，子进程要 `source-ast`（AST 桥有自己的编译代）
   或 `build` 时就被拒绝：`sweep` 改前的两道 lockstep 例报的是“nested cache user needs 'source-ast',
   but the owner holds: gates global”，`cache-isolation` 改前则是内层 `gates.sh` 的 `zig_co_trim_all` 失败
   而外层不看返回值（锁失败 = 无锁运行，正是锁要防的状态）。两个工具都只在池里跑得到，所以从没人见过它们
   单独失败；现在 `gates.sh` 对 trim 失败 `exit 2`，standalone 的 `sweep` 27/27、`cache-isolation` 均绿。

**指针只落在它那次运行所在的根里。** `run-<suite>` 软链由 `zig_co_run_dir` 在运行目录旁边创建，
私有根（`ZIG_CO_RUN_ROOT`，门与 `pins.py` 用它把嵌套运行挪出共享日志）得到自己的指针，
`work/log/run-<suite>` 不再被嵌套运行改指。此前共享指针跟着私有根走：一次池运行之后
`work/log/run-gates` 解析到 `work/tmp` 里某道门的 scratch（日志指针指进一次性树），
`work/log/run-tests` 解析到某道门的 pin 运行（当时叫 `gate-operand-audit/`；该门已随调试开关移除）。
现在越界由 `work-tree` 门的指针检查点名（目标必须是本套件自己的 `run-<suite>-<stamp>`），
负例见 `sweep-gate-teeth.sh` 的 `hyg-link`。

**仍然存在的成本（不是缺陷）**：冷缓存下 `build-config` 与 `cache-isolation`（后者嵌套跑一次
`gates.sh --only build-config`）会同时编同一个 build runner，同键并发编译被 zig 的 manifest 锁串行化，
于是各约 30s；热跑是 0.3s 与 3.6s。要再快就得让两者不编同一个键（例如把嵌套探针换成另一道"会编译但不编
runner"的门），收益只落在一次冷启动上，故记为已知成本。

**另外五处形状（同一个契约的边角，括号里是违反时的症状）**：

- **树根不是缓存的家**（契约在 `conventions.md` §1.1）：`<root>/.zig-global-cache` 一概不许存在
  （local 缓存有“源码旁边的默认值”，global 没有，所以这个名字出现只能是 `ZIG_GLOBAL_CACHE_DIR` 没传到）；
  `<root>/.zig-cache` 只允许手跑 `zig fmt`/`ast-check` 留下的空壳（空目录或只有 `tmp/`）。
  判据只有一份：`lib/dir.sh` 的 `zig_co_root_cache_strays`，`build.sh` 拿它出 WARNING、`work-tree` 拿它出判决。
  不只看 `--full` 末尾的原因：手跑 `./zig build` 或某个入口的 export 回归以前要到一次全量构建才显形
  （两个陈旧树根缓存 495M + 72M 就是那样留到被手删的）。
- **模式位说明用法**（契约在 `conventions.md` §2.3）：有 shebang 的是入口（755），没有的是被 import 的模块（644）。
  `work-tree` 按首两字节与模式位断言；曾有一个门是 31 个里唯一 644 的（能跑只因为 runner 写死了 `python3`），
  而丢位的是 `rename-identifiers.py` 的 `mkstemp` + `os.replace`。
- `check-source-doc-refs.py` 的锚（`ANCHOR`、`EXTRA_FILES`）相对**扫描根**：写成 `REPO_ROOT` 绝对路径时，
  `--root` 指到草稿树的调用会因为锚落在真仓里而必红（`sweep-gate-teeth.sh` 的 docref 例）。
  锚的作用（扫描集非空且含真文件）因此对任何根都成立。
- **用例二进制的 cwd 是它自己的运行目录**（`run.sh` 在启动前 `cd "$RUN_DIR"`）：用例写相对路径时落在本次运行
  的证据目录里；两个 fs 用例因此用裸文件名（`fs-write-zfn.txt`、`r2-fs-test.txt`），
  否则文件滴到 `work/tmp` 顶层，而那里没有 owner 会删它。
- `sweep-gate-teeth.sh` 覆盖 `work-tree` 的十四个形状（log 顶层散件、log 顶层未注册目录、孤儿 suite 名、
  `work/tmp` 顶层散件、`work/tmp` 里名字像 cache 的目录、`work/tmp` 顶层未注册目录、cache 顶层散件、
  cache 未注册组、cache 组超预算、指针指向别的套件、`work/tools` 里出现字节码、shebang 与模式位不一致、
  树根 `.zig-global-cache`、树根 `.zig-cache` 带已编译条目，外加“脚本引用默认缓存对”的静态检查），
  超预算的夹具把它自己的预算旋钮压到 1M 而不是造一个大文件；连同 docref、annot、log-schema、guard pin 等，
  负例共 30 例。

**判据**：一条命令 `./work/gates.sh`（32 道，含 `work-tree`、`cache-isolation`、`cache-lock`，以及 `teeth`：
它把 30 例负例跑成门的一部分，因为只靠仪式重跑的证据正是它要防的东西）。`work/log`、`work/tmp`、
`work/cache` 的整洁不再需要人肉维护——越界由门点名，清理由各自的 owner 在开工时做。

### 6.12 日志 schema 与调试开关收口（2026-11-01，已落地）

**现状**：`z_lowering.zig` 的调试输出只有一个 scoped log（`std.log.scoped(.z_lowering)`），不再有
`getenv` 调试开关。事件头统一为行首小写 kebab-case + `:`，失败/自检事件先给一个 subject，随后字段统一为小写 snake_case + `key=value`；
失败记录也使用普通事件语法：`failure: <origin>` 与 `spawn-refusal: <origin>`，不再保留精确
前缀例外。自检失败改用 `self-check: <violation>`，回滚改用 `rollback: func=...`；数据流字段用
`def`/`use` 命名（`def_pos`、`use_inst`、`use_tag`、`use_pos`），代码里的 AIR `user` 保留。`zassert`
与 `assert-lowered` 这两个带 assert 语义的日志词已从源码、门和活文档退场。词法与每个事件的用途写在
`docs/failure-handling.md` 的“诊断：哪些日志行必须保留”节，判据是门 `log-schema`
（`work/tools/gates/check-log-schema.py`）：它检查事件名、字段名，并断言
`getenv`/`ZIG_CO_*` 不再出现在本文件。

**已退役**：

- `ZIG_CO_AUDIT_AIR_OPERANDS` 与 `auditPrintedOperands`（操作数差分审计）整体删除；门 `operand-audit`
  一并删除。操作数走查的静态覆盖仍在 `check-walk-lockstep.py` 与 `check-air-data-lockstep.py`。
- `ZIG_CO_ZVERIFY_MUTATE` 与 `mutateEmittedBody`（发射体验证器故障注入）整体删除；门 `zverifier`
  一并删除。`checkEmittedBody` 的四个拒绝路径不再有动态注入证据，只剩源码检查与语料覆盖。
- 失败记录原先保留的 `failure origin=` / `spawn refusal: origin=` 精确前缀已并入普通事件语法：
  `failure: <origin>` 与 `spawn-refusal: <origin>`；`check-failure-origins.py` 的匹配常量、
  teeth 注入、测试注释和活文档同批更新。
- 自检日志从 `zassert: detail=...` 改为 `self-check: <violation>`；`checkLowered` 的回滚行从
  `zassert: detail=rollback` 改为 `rollback: func=...`；`Failure.Internal.Check` 的 `.lowered` token
  从 `assert-lowered` 改为 `check-lowered`。这些日志不 panic，因此不再使用 assert 字样。
  （2026-11-02 取代：`check-lowered` 现为 `lowered-<invariant>` 的八条具名 token，成员名也从 `.lowered`
  收窄到 `.lowered_air`，见 §6.15。）
- 数据流日志字段统一为 `def`/`use` 名称：`user`、`user_tag`、`user_pos` 改为 `use_inst`、`use_tag`、
  `use_pos`；`local-no-segment` 的 `role=definition` 改为 `role=def`；局部量 `user_seg` 并入
  `use_seg`。代码里的 AIR 使用指令仍叫 `user`（`UsersIndex`、`user` 参数），注释里的英文
  `definition` 保留全词，只有标识符/日志值使用标准缩写 `def`。
- census/审计事件名改为 kebab-case：`frame-bytes:`、`frame-padding:`、`body-slot-placement:`、
  `spill-placement:`、`call-result-delivery:`、`value-container-placement:`、`yield-value-placement:`、
  `local-demote:`、`local-demote-also:`、`local-no-segment:`、`local-stack-residency:`、
  `operand-walk-miss:`、`plan-audit-fail:`、`drive-skip:`、`store-of-alloc:`、`z-census:`、`plan:`、
  `emit:`、`residue:`。四个 Python 消费者与 `work/tools/README.md`、`docs/perf-baseline.md` 同批更新；
  `census-frame-bytes.py` 与 `census-corpus-footprint.py` 的旧组名 `locals` 兼容分支已删。

**理由**：旧日志的 34 种行首写法与 65 个字段 key 让 `grep '^event:'` 失效，`func={}` 还会把
`InternPool.Index` 打成枚举成员名。失败记录的两个精确前缀虽然能工作，但让“所有 log 行同一种语法”
留下两条例外；它们没有外部消费者，统一后 `grep '^[a-z][a-z0-9-]*:'` 能覆盖全部日志。`zassert`
则把“自检失败记录”说成“断言失败”，而 `abortCompilation` 才是 panic 通道。调试开关已无活消费者，
保留只会把 `std.posix.getenv` 的宿主限制、未知值静默失效和每次 body 重读带进生产路径。盘点与取舍
记录见 `docs/discussions/2026-11-01-zlower-logging-review.md`。

**验证（2026-11-01，指纹 `d33b367b…`）**：`./work/build.sh` **BUILD OK**；`./work/run-unit.sh z_lowering`
**25/25**；正例抽样 **65/65**（keyword `zcall`，runfail/crash/timeout 全 0）；`./work/run-reject.sh`
**81/81**；`./work/gates.sh` **32/32 pass / 0 red / 0 skip**；`teeth` 负例 **26/26**。按用户裁定
未跑全量矩阵：本次只改日志事件/字段/方法名、缓存锁与文档，未改发射逻辑。

### 6.13 缓存组锁（2026-11-01，已落地）

**事故**：`run-unit.sh` 与 `run-tests.sh` 并行启动时，两者都认为自己是顶层 cache owner；编译器指纹
变化后都执行整组 `rm -rf work/cache/global`，`rm` 竞态留下半清空的 cache，`run-unit` 的
`unit.log` 为空并卡到工具超时。单跑 `run-unit` 只需约 43 秒，证明不是测试回归。

**实现**：`work/tools/lib/dir.sh` 新增 `zig_co_cache_lock [group...]`，在
`work/tmp/locks/<group>.lock` 上取 `flock`；无参数锁全部组，多组按字典序获取。锁文件放在
`work/tmp` 而不是 `work/cache`，整组 `rm -rf` 不会删掉别的进程正持有的锁；`flock` 在进程退出
（包括被 kill）时自动释放。冲突默认打印组名并等待，`ZIG_CO_CACHE_LOCK_WAIT=0` 改为立即失败。

接线不是每个入口手写，而是放在 cache 工厂里：

- `zig_co_use_cache <local> [global]` 在导出路径前自动锁 local/global 两组；
  `run.sh`（`tests` + `global`）、`run-unit.sh`（`unit` + `global`）、`build.sh`（`build`）、
  `run-coroutine-cost.sh`（`probes` + `global`）、`source-ast/run.sh`（`source-ast`）因此自动覆盖；
- `zig_co_trim_all` 锁全部组；`gates.sh` 因此持有全组锁，门池子进程通过
  `ZIG_CO_CACHE_LOCKED_GROUPS` 继承，池的并发不变；
- `run-cross-targets.sh` 直接调用 `zig_co_cache`，显式加 `zig_co_cache_lock cross`；
- 嵌套进程请求父进程没持有的组时直接报错，避免半套锁。

**门**：新增 `work/tools/gates/check-cache-lock.sh`（门 `cache-lock`），用私有 `TMP_ROOT` 验证
互斥、`ZIG_CO_CACHE_LOCK_WAIT=0`、释放后重取和嵌套继承；它不触碰真实 cache，也不和门池的锁
冲突。`check-work-tree-hygiene.sh` 把 `work/tmp/locks/` 登记为固定目录。

**验证（2026-11-01，指纹 `d33b367b…`）**：并发启动 `./work/run-unit.sh z_lowering` 与
`./work/run-tests.sh zcall`，后者打印 `cache group 'global' is busy` 并等待，两者分别 **25/25**、
**65/65**，未出现 `rm: Directory not empty`；`./work/run-reject.sh` **81/81**；
`./work/gates.sh` **32/32 pass / 0 red / 0 skip**（含 `cache-lock` 与 `teeth` 26 例）。

### 6.14 日志词汇复审与工作区三处补齐（2026-11-02，已落地）

**背景**：拉取上游 74 个提交后做了一次全量验收（正例 627/627、拒降 81/81、结构门 32/32），随后按要求
复审 `src/z_lowering.zig` 的调试面：有无残留调试代码、措辞是否成体系、日志是否有缺有滥。

**结论一：没有残留调试代码。** 无 `getenv`/`ZIG_CO_*` 开关（`log-schema` 门也断言其为 0）、无
`std.debug.print`（唯一 `std.debug.panic` 在 `abortCompilation`，是设计好的 ICE 通道）、无
`TODO`/临时标记；`debugAssert`/`alwaysAssert` 都有活调用者（2 / 29）。

**结论二：事件集合是封闭且成体系的。** 43 个站点 / 28 个事件，与 `docs/failure-handling.md` 的表逐个对得上，
33 个 origin 全 kebab-case，字段全在 `check-log-schema.py` 的词表内，8 个 `Failure` 变体各有一条相邻解释行。

**落地四条（措辞与日志，不改发射路径）**：

1. **internal 家族统一开场**：原来两族各写一句——自检族 `z lowering pass: internal compiler error while
   lowering this zfn`，residue 族 `... internal compiler error: {s} was not expanded`。现在只有一个开场
   `z lowering pass: internal compiler error` ＋固定的 bug 声明 note，**每个案例把细节放进紧随其后的
   note**（`the emitted body failed \`…\``、`\`z_call\` was not expanded` 等）。理由：开场句里带主体就会
   在"plain function 的残留"上撒谎（side exit 对普通函数也跑），而把案例名放进 note 后，“token 进 note”
   这条规则对 internal 全族一致，`beginSelfCheck` 也随之改名 `beginInternalError`。
2. **跨挂起点事件定为 `live-across-suspend:`**：原先叫 `carried:`，读起来与标准术语 `loop-carried`（回边携带
   的值）同形，而两件事毫不相干；中间一版曾叫 `carrier:`，但 `carrier` 在本仓已被借用检查的 `wrapper_slice`
   （原 `carrier_slice`，指承载切片的那种类型）与一条 AIR 注释（“byte-arithmetic carriers”）占用，再加一义只会更乱。
   最终取**性质**名：`live across a suspend point`（与寄存器分配里的 `live across a call` 同构），本 pass
   只有 `@yield` 与 `zcall` 两个挂起原语，且 `z-spec.md` §3.1 的原话就是“跨挂起存活”。`kind` 仍说明值**活在哪**
   （z 指令槽／容器／溢出槽）。`loop_carried`／`useIsLoopCarried`／`tests/*loop-carried*` 保持原样（标准术语），
   两个 python 读者的正则与常量同步改名，门跟着改叫 `live-across-suspend-reach`。现在
   `grep live-across-suspend` 与 `grep loop_carried` 各查各的。
3. **删掉 `residue:` 的 `already_failing` 字段**：它恒为 `true`——干净那条分支不写这行、走 ICE 诊断。
   恒真布尔只会让读者以为还有一个假分支；真要两条分支都写，差别在“哪条分支”，是新增一行的决定，不是
   预先留一个永远相等的字段。
4. **自检与降级行按同族补齐**：`dangling-operand` 去掉了 `@intFromEnum` + `%{d}` 的双重转换（并按它的语义
   写明为何不打 `tag=`——读一个被怀疑悬垂的索引正是该检查不能做的动作）；`replace-on-read-only-walker`
   补上 `inst=`；`local-no-segment: role=def` 补上 `is_member=`（与 use 行、与文档的形状一致；`is_member=false`
   区分“不在任何走查过的体里”与“走查跳过了它”）。

**同轮补齐的 workspace 三处**（判据都在门上，契约在 `conventions.md` §1.1／§2.3）：

- **树根缓存**：`zig_co_root_cache_strays` 一份判据，`build.sh` 出警告、`work-tree` 出判决；
  `.zig-global-cache` 概不允许，`.zig-cache` 只允许手跑 `fmt`/`ast-check` 的空壳。
- **模式位**：shebang ⟺ 755，`work-tree` 断言；清理掉 31 个门里唯一那个 644 与四个带无用 shebang 的模块。
- **包装器自己必须是 owner**：`sweep-gate-teeth.sh` 与 `check-cache-isolation.sh` 先 `zig_co_trim_all`，
  `gates.sh` 对 trim 失败 `exit 2`；它们是“只在池里能跑”的工具，standalone 时曾被锁拒绝。

**验证（2026-11-02，指纹 `7db18997…`）**：BUILD OK；`run-unit z_lowering` **25/25**；`log-schema`
**43 行 / 32 事件**；`live-across-suspend-reach` **5.2s 通过**（证明事件改名端到端接线，否则它会报
"loop-carried criterion unreachable"）；`work-tree` 全绿；standalone `sweep-gate-teeth.sh` **29/29**；
`gates.sh` **32/32**。因只改措辞与日志，按报数口径未重跑矩阵。

**分类收敛（2026-11-02，已落地）**：上节列的“②前端已校验、pass 只做解码复核”的 20 余条 origin，
判据上属于 `internal`，报文却写成"the spawn shape was not recognized"/"a control-flow shape this
pass does not support yet"——把编译器 bug 说成用户的写法问题。现在 `Failure` 只有三个 shape 成员
（`nesting_limit`、`instruction{tag}`、`spawn{FrameTooLarge}`），其余读不回来的步进入
`internal.decode{air,callee,spawn,drive}`；`SpawnRefusal` 类型整个消失，所以“形状失败且没有任何结构化原因”
这种状态不再可表示。三处曾经像“还没支持的控制流形状”的构造用探针判了可达性：
`switch (zcall …)` 与 `if (zcall …)` 都编译运行通过（走查拿到的已是寄存器值，回退为
`tests/zcall-result-{switch-operand,cond}.zig`），零宽操作数带 case item 的第三种要
`hasRuntimeBits == false` 且 `singleValueRef == null` 还要有 item，而这种类型没有可写的 item——
三条都不可达，于是整族进 `.decode`，`shape.control_flow`／`shape.drive` 两个成员删除。
abstain 的 4 条 note 同时改了措辞（它们只在**拥有该指令的目标**上可达，旧句子在那个目标上是假话），
改成“a zfn body cannot use …”。验证：BUILD OK、`run-unit z_lowering` 25/25、正例 **629/629**
（含 2 条新用例）、拒降 **81/81**、门 **32/32**、指纹变为 `1fba3e04…`。

**守卫清点纳入 pass（同轮，已落地）**：`GUARD_SOURCES` 加 `src/z_lowering.zig`，`guard_literals` 的
awk 补认 `.errMsg(`／`.errNote(`（pass 的调用把参数按行摊开，所以格式串要从助手行往后找第一个带引号的行），
并单独扫 `walkAbstainNote` 的表（那四条 note 就是指令拒绝的整句报文，且 `check-walk-lockstep.py` 把
这张表当作 abstain 决策记录）。`internal` 家族不入清点靠一个性质而不是一个名单：内部 note 只说
“哪一步读不动”（`could not read this body`、`the emitted body failed \`{s}\``），从不说构造，
所以 z-surface 过滤自然筛掉它们；哪天内部 note 开始点名构造，那就是它改了受众，门报 GAP 是正确答案。
结果：guards **56**（新增 4：nesting、spawn frame、2 条 abstain note）、covered **41**、gaps **0**、
allowlisted **15**、pins **20**；两条新 allowlist 条目带机器可检的 pin（Sema 只在 wasm/GPU 目标放行该内建；
wasm 的交叉用例期望成功而非拒绝，所以拒绝无处可钉）。`teeth` 增加 `guard_pins` 例（把一条 pin 改到不存在的
用例上，断言门报 `allowlist pin: FAIL`），sweep 由 **29 → 30** 例；顺手证明 `--allowlist` 这个开关
不是死路——它此前从未被跑过。

**词汇收口与剩下的内部漂移（2026-11-02，已落地）**：复审上节时还有四处要收，都在措辞与分族的边缘。

- **最后一条“把内部漂移报成形状”的路径**：`body-walk-container`／`body-walk-tag` 两处原来走
  `instructionFailure`，于是用户看到 `unsupported instruction <tag>`。按本节自己的判据（shape = 程序能改的），
  它们都是“计划/走查与自己刚读的体对不上”：`z_task` 残留说明 prologue 的原地重写漏了、container 落到叶子位
  说明 plan 与走查分叉，没有任何源码能触发。现在两处改为 `.decode.air`，`tag=` 仍进日志
  （`failure: body-walk-tag tag=z_spawn`，`tests/drain-*.zig` 的注释本来就这么写）。剩下唯一的
  `shape.instruction` 来源是操作数走查的 abstain，`walkAbstainNote` 因此改成非可选：一个没有措辞的 tag
  在 `ACK_ABSTAIN` 相等的前提下不可达（`check-walk-lockstep.py` 守着），遇到就是走查覆盖漂移，用
  `abortCompilation` 响亮失败，而不是给用户编一句话。顺手补的教训：这条通用报文是**唯一**同时逃出夹具与
  守卫清点的用户可见报文——它的字面没有 z 词元，z-surface 过滤直接丢掉，`grep unsupported instruction
  tests-reject/` 为 0，所以 `gaps=0` 只对“过滤后剩下的”成立；分族正确之后它就不存在了。
- **`.decode` 多一个 callee 主语**：46 个 origin 里恰有两个不是“读 this body”——`call-ensure` 是去 ensure
  **callee** 的体，`ies-unresolved` 是它的推断错误集还开着。新增 `decode.callee` 成员（note 的主语
  `the callee of this zcall`）与 `decodeCalleeFailure` 助手，两条 origin 同时改成 `callee-analysis` /
  `callee-ies-unresolved`：origin 在 transcript 里是裸的 `failure: <origin>`，必须自己说清是谁。
- **`spawnRefusal` 保留、参数改名**：它拥有自己的事件（`spawn-refusal:`，一个 writer 一条日志）并决定
  shape/internal 的分档，所以按事件命名而不是按类命名——这条例外写进了 `conventions.md` §8 的表格，
  免得下一次命名清扫把它“修”成 `spawnFailure`。第三个参数 `frame` 改名 `too_large` 并写明它是分类开关：
  `shape.spawn` 要求三个字节数，null 只能是 `.decode.spawn`；“坏状态不可表示”保在类型上，不在这个助手上。
- **计数与 note 形状**：`failure-handling.md` 两处 decode origin 计数自相矛盾（45／41+6），实际是 41 种
  字面拼写（含 `body-walk-` 一个前缀）按 3 种容器 × 2 个后缀展开成 **46** 个运行期 token；那段“三个 internal
  家族的 note 形状相同”也只对 2/4 条 check 成立（`lowered` 与 `plan` 各是一句话），改成按成员列出三种形状。

同一批还清了 `carrier` 的另外两处占用：借用检查的 `carrier_slice`／`collect_carriers` 改为
`wrapper_slice`／`collect_wrappers`（报文 “body borrow returned inside wrapper type '…' (return a BodyRef
handle)”），AIR 注释 “Byte-arithmetic carriers” 改为 “A pointer used for byte arithmetic”。现在活树里
`carrier` 只剩 `live-across-suspend` 的历史说明，`loop_carried` 仍是唯一的标准术语用法。

验证（指纹 `9c34a18c…`）：**BUILD OK**、正例 **629/629**、拒降 **81/81**、门 **32/32**、单测 **25/25**、
`teeth` **30/30**（顺带修了两个夹具：`failure_origins` 的注入锚点原来只认 `log.debug("failure: {s}"…)` 一行，
多一个同形助手就不再唯一，改为锚整段；`tag-placement` 的 arm 解析把 `zig fmt` 折到行首的 `.{…}` 当成
arm 标签，读到 `tagOf(self.sema, …)` 里的 `sema`）。

### 6.15 `Failure.Internal.Check` 的成员与 token 收口（2026-11-02，已落地）

**动机**：`internal.check` 的四个成员回答“pass 的哪个产出没过验证”，但三个成员与自己的 note 不同拼法，
`Kind` 是空名，而 `.lowered` 把 `checkLowered`/`checkEmitOrder` 的八条不动量压成一个 `bool`、token 只写
`check-lowered`——check 已经知道是哪一条，ICE note 却让排查人从“索引悬垂、体读不回、使用先于定义”里猜。
判定与概念表见 `docs/discussions/2026-11-02-check-member-naming-review.md`；裁定（用户，2026-11-02）：
改名与拆 token 同批、note 跟成员名同词、前缀用 `lowered-`、token 与既有日志词同拼法、原本沉默的五条
不变量补日志行。

**现状**：

- 四个成员按自己检查的产出命名：`emitted_body`／`lowered_air`／`plan_audit`／`survey_audit`，note 与
  成员名同词（`the emitted body`／`the lowered AIR`／`the plan audit`／`the survey audit`）。第二个不叫
  `lowered_body`：发射器拼的平坦体与提交后的 AIR 是两个对象，前者在代码里叫 `emitted_body`
  （`Emitter` 的字段与 `emitPlan` 的局部量），一个拼法不许指两个对象。
- 两个 token 枚举各自封闭：`EmittedBodyViolation`（`emit-verify-*`，原 `Kind`）与
  `LoweredAirViolation`（`lowered-*`，八条不动量）。后者的 `token()` 就是该不动量在 `self-check:` 行里的
  **同一个字符串**，所以日志行、ICE note、`residue:` 的 `failure_detail=` 三处一个 grep 命中。
- 八个 token：`lowered-main-body-unreadable`、`lowered-dangling-inst`、`lowered-nested-body-unreadable`、
  `lowered-structural-ref-absent`、`lowered-nesting-beyond-cap`、`lowered-residual-z-inst`、
  `lowered-operand-walk-missed-ref`、`lowered-dangling-or-out-of-order-use`。
- `checkLowered`／`checkEmitOrder` 由 `bool` 改 `?LoweredAirViolation`；十一处拒绝（八种不动量，其中三种
  各有两处站）统一经 `loweredAirViolation` 写日志并返回值——日志与返回值同源，与 `checkFailure` 同一形态，
  因此事件行数从 44 降到 42 而不是涨到 48。
- `plan_audit` 保持自由文本：十八句 verdict 已是可行动的话，换 token 只买到 grep 形状（`conventions.md` §8.9）。

**命名上顺带定下的两处**：`nesting_deeper` 取 `nesting_beyond_cap`（“deeper” 没说比什么深，字段
`depth=`／`cap=` 给出两个量）；`EmitViolation` 取与 `emitted_body` 对称的 `EmittedBodyViolation`。

**复审追问后的三处更正**：`emitted_body` 不是“逐体一次”——`checkEmittedBody` 只对发射器交出的那条平坦体
跑一次（`missed_ref` 还会从用户索引与前导重写发出）；`lowered_body` 这一个拼法原先同时指 union 成员与发射器
正在拼的平坦体，现在成员收窄成 `lowered_air`（它读的就是 `air_*` 表），平坦体统一叫 `emitted_body`
（`Emitter` 字段、`emitPlan` 局部量、`checkEmittedBody` 的实参），`conventions.md` §8.1 的“输出体”一行拆成
两条概念；两句“牙齿门钉住这些 token”也是旧话（注入式验证器退役后没有任何门钉它们），改成按日志/报文陈述。

**验证（指纹 `a80aa4c2…`）**：**BUILD OK**；`run-tests.sh` **629/629**、`run-reject.sh` **81/81**、
`gates.sh` **32/32 pass / 0 red / 0 skip**、`run-unit z_lowering` **26/26**（新增「every lowered AIR
invariant has its own family token」：八个 token 的族前缀、唯一性，以及 `debugDetail` 就是 note 拿到的那个）、
`teeth` **30/30**、`guard coverage` 56/41/0 pins 20、`log-schema` 42 行 / 32 事件、`failure-origins` 6+1 助手。

**token 族的取舍（用户裁定，2026-11-02：保持现状）**：三条前缀定为 `emit-verify-*`／`lowered-*`／
`survey-*`，不改成"每条前缀词数一致"。评估过的两条替代都有实病：按产出轴统一成 `emitted-*` 会让
`emitted-dominance` 读成"被发射的支配性"（`dominance` 是性质不是东西，四个 token 里只有三个能用这个
构词）；把前缀改成成员名的连字符化（`emitted-body-*`／`lowered-air-*`／`survey-audit-*`）会让 note 的
主语与 token 前缀在同一行重复（note 说 `the survey audit failed`，token 又以 `survey-audit-` 开头），
正是审查档判 `check-lowered` 时说的“把阶段名再说一遍”，最长 token 也从 39 字符涨到 44。收益（前缀可由规则推出）
已由 `docs/failure-handling.md` 的 token 段那句话给出，不需要 18 个字面量加一次重建验证。这条记在这里
是为了下次命名清扫先读它，不要再来一遍。
