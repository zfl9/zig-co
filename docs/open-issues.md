# z-dialect 待办（open issues）

> 本文件只放两样：**当前 open 的事项**与**当前水线**。
> 已关闭实现的判词写在承载该规则的文档、源码注释与测试里；“不做”的裁定与重开判据在 `closed-issues.md`；
> 语义、窄拒绝与良构条件以 `z-spec.md` 为准；命令、报数口径、取证纪律与测量方法在 `conventions.md`
> （§2 命令，§4 取证）；失败与诊断在 `failure-handling.md`。过程与旧读数用 `git log` 查。

## 1. 当前 open 条目

### `@bitCast` 对元素无布局的数组漏拒，comptime 值触发编译器断言

**当前状态：** 在指纹 `4cabff5ea9a99ba2c8b3923efec6380efae6423f1b479527f4cf132973e162ab` 上，
`tests-bug/bug-bitcast-array-auto-struct-layout-crash.zig`、`...-optional-layout-crash.zig`、
`...-error-set-layout-crash.zig` 三份 exhibit 稳定复现编译器中止：auto-layout struct、非
ptr-like optional、`anyerror` 作数组元素时，`[1]T → [1]u16` 的 `@bitCast` 都是 `rc=134`
（SIGABRT）；第一份在 `-OReleaseFast` 下同样中止。`./zig ast-check` 返回 0，必须走到 Sema
才现形。同一 auto-struct 数组改成运行期未知值反而编译通过，comptime 与 runtime 两条路径
判决不一致。本条只登记，未改 `src/`。

**机理：** `zirBitcast` 的拒绝分支覆盖顶层的 `.error_set`、`.optional`、auto layout 的
`.struct`／`.union`（`src/Sema.zig:12403`、`:12467`、`:12450`、`:12513`），但 `.array`／`.vector`
在两个 switch 里都是无条件放行分支（`:12455-12459`、`:12518-12522`），没有检查元素布局。`resolveLayout` 对数组只递归解析元素
布局、不拒绝（`src/Type.zig:3644`），而 `Type.hasWellDefinedLayout` 对数组恰恰按元素判定
（`:698`），对 auto struct、非 ptr-like optional、error set 都是 false。comptime 值进入
`sema.bitCastVal`（`src/Sema.zig:33222`），撞上 `src/Sema/bitcast.zig:85` 的
`assert(val_ty.hasWellDefinedLayout(zcu))`，把非法输入变成 SIGABRT。

**边界：** 上游 0.15.2 基线有同一断言（`git --git-dir=.git-upstream` 的
`src/Sema/bitcast.zig:85`），不是本 fork 引入；但本仓 `tests-reject/` 的契约是“优雅拒绝，
不得崩溃”。本条只管布局漏拒，与 error set／enum 的 note 缺口、float↔int 的数值转换语义是
三件事，后两者另行决策。

**候选修法与验收：** 在 `zirBitcast` 对 `.array`／`.vector` 的 dest 与 operand 各查一次元素
类型的 `hasWellDefinedLayout`，沿用现有 “does not have a guaranteed in-memory layout” 诊断
优雅拒绝；不要把 `bitCastInner` 的断言改成兜底返回错误，那会让前端继续放行非法类型。修后
三份 exhibit 转成 `tests-reject/rej-bitcast-array-<variant>-no-layout.zig`，用 `// error:`
钉住诊断，`run-reject.sh` 全绿、`annot` 门 mismatch=0，`run-bug.sh` 空池（rc=2），
`gates.sh` 默认全量绿；comptime 与 runtime 两条路径都不得再接受该形状。

### 普通函数的零位 switch 操作数在后端 jump table 规划处崩溃

**当前状态：** `tests-bug/void-switch-ordinary.zig` 从 `tests-probe/` 移入；在 stage3 构建指纹
`4cabff5ea9a99ba2c8b3923efec6380efae6423f1b479527f4cf132973e162ab` 上 `CRASH rc=134`，栈首是
`src/codegen/llvm.zig:6818 airSwitchBr` 的 tag 白名单 `else => unreachable`（移动前
`run-probe.sh void-switch-ordinary` 的 1/1 读数见 `work/log/run-probe-1207-145810`）。
`tests/zst-loop-switch-*` 钉的是 z pass 内已折叠的同形状，两者仍可对照。

**机理：** 带 `continue :sw` 的 switch 使操作数留在运行期；0.15.2 Sema 只拦 comptime-only 类型，
零位运行期类型（`void`、`u0`、单变体 enum）照样发 `loop_switch_br`。后端 `airSwitchBr` 的 jump
table 规划假定操作数有运行位且 case 列表非空：tag 白名单落到 `unreachable`，`lowerValue` 走到
`Builder.intType(0)`，`switchCaseItemRange` 解包 null。上游自 0.16.0 起在 Sema 按
`onePossibleValue` 折叠成 `loop`/`block`（`continue` 发 `repeat`），并让 `switchCaseItemRange` 返回
`?[2]Value`（`docs/port-checklist.md` §9）。

**边界：** z pass 的零位 loop switch 折叠（`singleValueRef`）本来就覆盖 zfn 体内这类操作数；
本条是后端／上游形状，不是 pass 引入，不靠改测试期望消掉。`tests/zst-loop-switch-*` 继续作为
pass 内正例。

**候选修法与验收：** 把上游两处形状拉进来，或在本仓后端做等价折叠；不要把 `unreachable` 改成
吞掉错误的兜底。修后该文件的 `machine()` 应返回 1（自带 `@panic` 断言），转正到
`tests/void-switch-ordinary.zig` 并从 `tests-bug/` 删除；`run-bug.sh` 不再包含该 exhibit，
`gates.sh` 默认全量绿，且按 `port-checklist.md` §9 复核 pass 的折叠是否已冗余。

### 在 `zcall` 站点无条件内联只含 `@yield` 的 callee

**现状：** `lib/std/zig/AstGen.zig:4316` 对 `inline zfn` 硬错；`src/z_lowering/Pass.zig:96-100`
依赖这条保证：z 指令只能出现在 zfn body，pass 按 body 建 frame、dispatch、continuation 与
cancel guard，并用 `alwaysAssert(is_zfn, ...)` 自审。设想中的内联发生在 **Sema**：把 callee 的
AIR 并入调用者 body。pass 在 Sema 发射 AIR 之后运行，只消费 AIR，看不到 inline 标记，也不需要
理解 inline；内联策略、收益与合法性都必须在合并后的 AIR 上判定。要证明的是这份 AIR 满足 pass
既有不变量（z tags 的 owner、call-site／result／cancel payload、单 body 的 frame 布局与 segment
分类），而不是给 pass 增加新能力。

**提议（未证）：** 内联发生在 `zcall` 站点（`zcall` 只能出现在 zfn 内）：调用者把该站点的 callee
body 展开进自己并消除这条 `zcall`，不需要用户声明 `inline zfn`。例：`foo -> helper -> inner`
中，对 `helper` 里的 `inner` 站点，把 `inner` body 展开到 `helper`，`zcall` 消失。起步限制：被
展开的 `inner` body **只含 `@yield`，不含 `zcall`**，避免把嵌套 child frame 与 dispatch 带进
调用者。最保守起点还把 `helper` 限定为只有一个 `zcall` 站点；`inner` 在其他站点的调用只影响
body 复制规模，是否一并限制待后续界定。单站点也不等于零语义影响：`@yield` 仍是一次真实挂起，
结果位置与 cancel guard 仍在；是否安全、是否真省内存都待考证。

**最保守起点：** 同时要求 ① `helper` 很短且只有一个 `zcall` 站点；② 该站点没有 live defer /
cleanup body；③ 最好是 `return zcall inner(args...);` 这类尾调用；④ callee 是 leaf zfn（body 只
含 `@yield`）。这组条件把多站点分支、cleanup 顺序、嵌套 child frame 三类风险同时挡在外面，
剩下的核心问题是合并后的 AIR 是否让 `@yield` 合法成为调用者的挂起点，以及语义是否等价。
`return zcall inner(args...).sub_field;` 仍是待证变体：投影读调用结果，结果位置与 cancel guard
要单独核对。带 cleanup body 的站点不先放宽：cancel 路要执行 defer cleanup 并切断 tail
（`docs/glossary.md` 的 cancel cleanup 行、`PlanTables.collectCallTails`），搬错归属或顺序就是
语义变化，而不只是形状不同。

**收益：** 这类 helper 型 zfn 每层 child frame 的 `frame.params` 都是独立副本：zcall 的用户实参
首入一次性 store 到该站点 child frame 的 params 槽（`docs/z-spec.md:461`），之后续点都按帧槽读；
只有 `typeHasOnePossibleValue` 的参数不占槽（`:257`／`:310`）。pass 不能消除这些 store/load——
它们是跨 drive 恢复所需的持久状态，params 槽首入后永不重写（`:624`）。LLVM 侧 lowered zfn 虽
因无 blockaddress／indirectbr 而可 inline（`src/z_lowering/AirWriter.zig:306`），但经隐藏 frame
指针的 store/load 与 pc dispatch 仍由 ABI 固定，不能承诺把每层副本消掉。单站点内联若成立，
直接收益是去掉这一层 child frame 的 params 槽及其带来的 frame size／align 增量；短 helper 场景
下这是主要内存浪费。

**未决语义：**

- 展开后 `inner` 的 `@yield` 成为调用者 body 的挂起点：调用者的 pc 表、segment 分类、resume
  value 放置与 cancel guard tail 都要重算；`inner` 的 params／locals 变成调用者 frame 的
  locals／spill。要证明合并后的 AIR 在一个 body 内自洽；child frame.params 消失的同时，调用者
  frame 可能增长，净收益要实测。
- 内联到普通 `fn` 会让 z 指令离开 zfn body，直接撞上 pass 断言；要说明 frame 归谁、pc／dispatch
  归谁、结果位置与 cancel guard 如何落到调用者。
- `inner` 若含 `zcall`，展开会把嵌套 child frame、continuation、结果投递、cancel tail 与
  cleanup 一并带进调用者；起步明确排除。更宽放开时，多站点会改变 spill、`defer` cleanup 顺序、
  cancel 可见性与 `task.state`，这是判断能否放开 `inline zfn` 语法限制的主要门槛。
- 源码级 `inline` 还牵动 comptime／调用 ABI；若只放宽语法，至少应限定调用者也必须是 zfn，且
  pass 能把 inlined 的 z tags 当作调用者 body 的一部分消化。

**候选方向与验收：** 先在 `tests-probe/` 对“只含 `@yield`、无 cleanup body 的 `inner`”做只读
对照，用 pre-opt AIR／门事实检查合并后的 AIR 是否仍是合法 zfn body：z tag owner、call-site 解码、result location、cancel cleanup、segment／
spill、frame-bytes、`*@Task()` 身份；同时比较 `frame-bytes`、`call-result-placement`、
`resume-value-load` 的读数。**核心判据是 AIR 形状对 pass 合法且语义等价**，不是“pass 支持 inline”。
再决定是只做“无 z 指令 callee 的普通 inline”、允许 `inline zfn → zfn caller`，还是更宽。
实现前不改 `tests-reject/rej-zfn-inline.zig`；实现后按新口径转正/改钉，`gates.sh` 默认全量绿。

### cancel cleanup body 的块级冷标记（cold label）

**现状：** 取消路径的冷信息只有边级权重：`Emitter.emitCancelGuard` 把 cancel 臂标成 `.unlikely`，展平后
`airZCondBr` 把它折成 `!prof` 权重。块级 `cold` 由 `WipFunction.callIntrinsicAssumeCold()` 发射
（`call void @llvm.assume(i1 true) ["cold"]`），只出现在“该分支自己拥有目标块”的位置：plain `cond_br` 的
冷臂（`airCondBr` 新建 Then/Else 块）、`switch_br` 的冷 case/else（case 块由 switch 新建）、`try` 的错误
路径（`try_cold` tag）。`z_cond_br`/`z_br` 的目标是可能被多条边共享的 `z_label`，所以只折成权重。

**为什么 cleanup body 可标：** ① 静态单入口——只由该站点自己的 cancel guard 命名（pc 派发只跳续点，
`Emitter.emitCancelGuard` 是 `bodyLabel(cleanup_body)` 的唯一读者）；② 运行期至多进一个——`canceling`
latch 只允许一次 cancel drive，cleanup 尾部落到本 body 的 done 出口后即进入 `.canceled` 终态，正常完成
路径永不执行；③ defer 的 clone 彼此独立——每个 `zcall` 站点的 live-defer 范围在 Sema 侧就克隆成旁路
sub-block 写进该站点自己的 `z_call` payload（`Sema.attachZCallCleanup`），`BodyTree.addBody` 按出现建表，
每个 clone 一个 body id、一个 label、一个基本块，标冷只影响自己那块，不波及同名 defer 的其他 clone。

**作用域（原理）：** 标记是块内的一条 `llvm.assume` 调用。LLVM 的布局与频率单位是 basic block：从 label
（或函数入口）到 terminator（`br`/`ret`/`unreachable`/`switch`…）为止；LangRef 说 assume 的 operand bundle
断言的是 **call location** 的属性。下一个 `z_label` 开新块，标记不延续、不污染后续块。

**前提在本工具链（LLVM 20.1.8）上未成立：** 该版本不消费 `llvm.assume` 的 `"cold"` bundle。
- 源码：`lib/Analysis/BranchProbabilityInfo.cpp` 的冷块判据是“块内存在带 `cold` 函数／callsite 属性的
  调用”；LLVM 20 里 `"cold"` bundle 的唯一去处是 `lib/Transforms/Utils/AssumeBundleBuilder.cpp` 的
  `isUsefullToPreserve`（知识保留清单），没有布局消费者。
- 实测块频：`opt-20 -passes='print<block-freq>'` 下 bundle 不改变块频（冷块 0.5）；把同一条 assume 改成
  `call void @llvm.assume(i1 true) #0`（`#0 = { cold }`）后，热块 0.94、冷块 **0.059**。
- 实测布局：两份只差 `@branchHint(.cold)` 的 Zig 函数在 `-OReleaseFast` 下被 ICF 折成同一份机器码
  （`plain_loop: jmp cold_loop`），即分支级 cold 当前对布局无影响。
- panic 块被外提来自 panic 函数自身的函数属性（`lib/std/debug.zig` 顶部 `@branchHint(.cold)` →
  `func.setBranchHint` → LLVM fn attr `cold` → cold-call 判据），不是 assume。上游同样受影响，本 fork 继承。

**判据（不按“谁造的 label”分类）：** 冷目标必须只有一个入口且该入口就是这条冷边，等价于“per-occurrence
AIR body label 且不是 loop body”。
- label 来源不止 continuation：`FlatPlan.build` 给每个 AIR body 出现一个 label（`:124`）、每个 body
  container 一个 join label（`:145`）、每个挂起点一个 continuation label（`:151`）；emitter 另有
  done/yield（`:220/222`）、每站点 yielded-edge（`:671`）、loop-switch head（`:786`）、局部续点（`:1143`），
  以及 guard/gate 自己追加的臂 body。所以“上游 body vs pass 造”读不出来。
- 但 pass 目前发 `.cold` 只有三处，目标全是 per-occurrence body：`emitCondBrArm`（源码 hint，含
  if/and/or/orelse/catch/while/for 的臂）、`emitTryArm`（`try_cold` 的 else 臂）、`emitDriveGuard`（失败
  臂）。`BodyTree.addBody` 每次出现一个新 id → 单入口由构造保证。cancel guard 用 `.unlikely`，目标可能
  是 cleanup body 也可能是共享 `done_label`。所以先加断言即可，不需要剥离逻辑；loop body 不满足（`repeat`
  回边）。
- **switch 缺口：** zfn body 内的 user `switch` 被展平成 `switch_br` + 每条 case 一个单跳 trampoline，
  `airSwitchBr` 的 cold 标记落在 trampoline 块而不是真正的 case body；要覆盖它需要 label 级编码或
  `z_br` 带 hint（AIR 变化），本条目先不纳入。

**提议（两步；第 1 步独立有价值）：**
1. **让标记生效：** `lib/std/zig/llvm/Builder.zig` 的 `callIntrinsicAssumeCold` 改成给 assume 调用带
   callsite `cold` 属性（`callInner(..., .{ .cold = true }, ...)`），去掉 `Instruction.Call` 的
   `has_op_bundle_cold` 写出路径；`src/codegen/llvm.zig` 的 `airCondBr`／`airSwitchBr`／`lowerTry` 调用点不
   变。验证：`print<block-freq>` 块频、`llc` 汇编块序、产物尺寸；`work/gates/check-branch-hint.py` 现在
   数的是 bundle（并钉着“展平后的 cold 只剩权重”），要改成数 callsite 属性，`tests/zfn-branch-hint.zig`
   的 lowered cold 期望同步。这是对**上游文件**的首次改动：按 `port-checklist.md` 加
   `lib/std/zig/llvm/Builder.zig` 一行（改动面＋钉子），并更新 `fork-divergence.md` §2 的计数。
2. **让 cold 落到 label（`z_cond_br` 冷 prong）：** 不需要 AIR schema 变化——`airZCondBr` 遇 cold prong 把
   目标 label 记进 `FuncGen` 的集合，`airZLabel` 进入该块时发标记；自托管 x86_64 忽略。emitter 加
   “cold 目标必须是 per-occurrence body 且非 loop body”断言；cleanup body 的冷边若要利用，就把它的
   `.unlikely` 升成 `.cold`（同样单入口）。覆盖：cleanup body、zfn 内 if/and/or/orelse/catch/while/for 的
   cold 臂、`try_cold` 错误臂、drive guard 失败臂（safe 档）。

**边界：** 无 cleanup 的站点（含 `cancel_guard_elided`）冷臂目标是共享的 `done_label`——正常完成也从这里
退出，除了多入口，它本身就是热块，不得标冷（冷边只能以权重表达）。drive guard 的臂按 build mode 分开：
无 safety 时臂内只有 `unreach`，取边即 UB，优化器可证边死并整块删掉（ReleaseFast 下
`if (x == 7) unreachable;` 的 cmp 与臂一起消失），没有可放置的代码；有 safety 时臂是 `call panic;
unreach`，是真实的冷调用，普通函数体里已被 panic 的函数属性外提，zfn body 内只剩权重——若要统一形状，
它是同一个冷标记的第二个候选，但收益小于 cleanup body。loop body 与共享 label（continuation／join／
yielded-edge／done／yield）一律不标。

**收益与验收：** 块级 cold 影响 `BlockFrequencyInfo`／`MachineBlockPlacement`（冷区放置、块内调用的内联
成本）；即使标记生效，1:2000 的边权已给出低块频，增量仍属二阶，必须用读数支撑：`print<block-freq>` 块频
对比、汇编块序、产物尺寸（`llvm-size` 或构建产物字节）在 `perf-baseline.md` 追一行；帧版式不变，帧字节
仪器不受影响。IR 形状钉子（cleanup 块与冷臂块带 `cold` 属性，共享 `done_label` 与无 cleanup 站点没有）。
复跑面：`air-data-lockstep`、`tag-placement`、`walk`、`branch-hints`、`dispatch-shape`。

**替代编码：** 若需要 label 级 cold（例如覆盖上面 switch 的 case body），可把 `Air.ZLabel` 载荷从
`{ id }` 扩为 `{ id, cold }`（`InstView` 的 `ty_pl_z_label` 解码同步）；那是 AIR schema 变化，只在
“edge 记冷”表达不了同一信息时才值得做。

## 2. 当前水线（唯一基准）

指纹 `84311afbece90e250195970b6b2245c296c8c64d7ed2953a2f8485d65b2cb2e6`
（`build/stage3/.source-stamp`；内容指纹，`LC_ALL=C`，跨机可比）。
本水线（2026-12-08 收口）：drive guard 的失败臂改按 safety mode 定型（`call panic; unreach`；
后端无 `.panic_fn` 或 panic 声明缺失时退 `.trap`，与 `Sema.safetyPanic` 同路；无 safety 时裸
`unreach`），三行决定表由 `test-unit` 的 `guardFailureArm` 表钉住，panic/trap 臂带 cold 提示；
`pc` 派发的越界臂仍是裸 `unreach`，注释写清它是编译器不变量而非 caller 可触发的 misuse。
新增 `tests/resume-after-done-setrt.zig` 钉 `@setRuntimeSafety` 对该 guard 不生效。
当前树的指纹以 `build/stage3/.source-stamp` 为准（`docs/`、`tests/`、`work/` 不在指纹范围内；
任何 `src/`、`lib/std/` 编辑都会前进它）。

- `./work/build.sh` **BUILD OK**（增量，stage3 Debug；`gates.sh --preflight` 24/24）。
- Debug 全量：`./work/run-tests.sh` **815/815 PASS**；`./work/run-reject.sh` **147/147 REJECT**；
  `./work/run-unit.sh` **152/152 PASS**。
- 结构门：`./work/gates.sh` **pass=60 red=0 skip=0**。其中 `mode-scope` 把两条 safety-only 用例
  双向验过（Debug PASS、`-OReleaseFast` RUNFAIL），`branch-hints` 与 `dispatch-shape` 仍绿。

上一指纹 `b69687c88742fcbf6b14cfc238e6f3be6655b711ba1befbd80333dac7ed3fa1f`（纯实例化模板落地）
的全量读数：`run-tests` **814/814 PASS**、`run-reject` **147/147 REJECT**、`run-unit` **151/151 PASS**、
`gates.sh` **pass=60 red=0 skip=0**、`run-coroutine-cost.sh head-ctx-growth` **ran=1 failed=0**
（`root @Task()=24 template=24`）。

未跑的面：`run-shape.sh`、`-OReleaseFast`／`-OReleaseSmall` 全量、`gates/sweep.sh`、
`probe-zfn-debug.sh`、`run-bug.sh`、`run-probe.sh`、帧字节与放置仪器，以及按需的
`check-c-opt-flags.sh`。本主题不改变帧版式与放置计数；这些模式的最近读数在指纹
`07f25890`／`4cabff5e`，用 git 历史查。

适用范围：每条读数在它标注的指纹上测得；未跑的模式不隐含通过。内存与墙钟读数跨机不可比。
