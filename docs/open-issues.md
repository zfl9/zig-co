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

### 单 `zcall` 站点的短 zfn 无条件内联

**现状：** `lib/std/zig/AstGen.zig:4316` 对 `inline zfn` 硬错；`src/z_lowering/Pass.zig:96-100`
依赖这条保证：z 指令只能出现在 zfn body，pass 按 body 建 frame、dispatch、continuation 与
cancel guard，并用 `alwaysAssert(is_zfn, ...)` 自审。设想中的内联发生在 **Sema**：把 callee 的
AIR 并入调用者 body。pass 在 Sema 发射 AIR 之后运行，只消费 AIR，看不到 inline 标记，也不需要
理解 inline；内联策略、收益与合法性都必须在合并后的 AIR 上判定。要证明的是这份 AIR 满足 pass
既有不变量（z tags 的 owner、call-site／result／cancel payload、单 body 的 frame 布局与 segment
分类），而不是给 pass 增加新能力。

**提议（未证）：** 初步设想是对一个“短”且只有一个 `zcall` 站点的 helper zfn，由 Sema 无条件
内联，不需要用户声明 `inline zfn`。先界定“一个 `zcall` 站点”指**被内联函数体内只有一个 zcall
指令**，还是**全编译只有一个调用点**——两者的 frame 与 continuation 后果不同。单站点只避免
重复展开与多分支，**不等于零语义影响**：一处 `zcall` 仍是一次真实挂起，helper 的续点要并入
调用者的 pc 表，结果位置与 cancel guard 仍在。是否安全、是否真省内存都待考证。

**保守子集：** 先从**没有 live defer / cleanup body** 的 tail-return 站点起步：`return zcall
inner(args...);`；变体 `return zcall inner(args...).sub_field;` 列为待证候选——投影仍读调用结果，
结果位置与 cancel guard 要单独核对。带 cleanup body 的站点不先放宽：cancel 路要执行 defer
cleanup 并切断 tail（`docs/glossary.md` 的 cancel cleanup 行、`PlanTables.collectCallTails`），
内联若把 cleanup 的归属或顺序搬错就是语义变化，而不只是形状不同。

**收益：** 这类 helper 型 zfn 每层 child frame 的 `frame.params` 都是独立副本：zcall 的用户实参
首入一次性 store 到该站点 child frame 的 params 槽（`docs/z-spec.md:461`），之后续点都按帧槽读；
只有 `typeHasOnePossibleValue` 的参数不占槽（`:257`／`:310`）。pass 不能消除这些 store/load——
它们是跨 drive 恢复所需的持久状态，params 槽首入后永不重写（`:624`）。LLVM 侧 lowered zfn 虽
因无 blockaddress／indirectbr 而可 inline（`src/z_lowering/AirWriter.zig:306`），但经隐藏 frame
指针的 store/load 与 pc dispatch 仍由 ABI 固定，不能承诺把每层副本消掉。单站点内联若成立，
直接收益是去掉这一层 child frame 的 params 槽及其带来的 frame size／align 增量；短 helper 场景
下这是主要内存浪费。

**未决语义：**

- 单个 `zcall` 也要并进调用者的 segment／dispatch：合并后的 AIR 里，helper 的续点、恢复值、
  跨挂起 locals 与 cancel cleanup 都成为调用者 body 的成员，pass 会按这**一个 body** 重算 frame
  与 dispatch。要证明 zcall payload、结果位置与 cancel cleanup 在该 body 中仍可解码、不冲突；
  child frame.params 消失的同时，调用者 frame 的 locals／spill 可能增长，净收益要实测。
- 内联到普通 `fn` 会让 z 指令离开 zfn body，直接撞上 pass 断言；要说明 frame 归谁、pc／dispatch
  归谁、结果位置与 cancel guard 如何落到调用者。
- 多个 `zcall` 站点各有 continuation、结果投递、cancel tail 与 cleanup；内联会把多个挂起点并进
  调用者的 segment 集合，可能改变 spill、`defer` cleanup 顺序、cancel 可见性与 `task.state`。
  这是判断能否放开 `inline zfn` 语法限制的主要门槛。
- 源码级 `inline` 还牵动 comptime／调用 ABI；若只放宽语法，至少应限定调用者也必须是 zfn，且
  pass 能把 inlined 的 z tags 当作调用者 body 的一部分消化。

**候选方向与验收：** 先在 `tests-probe/` 做只读对照，用 pre-opt AIR／门事实检查合并后的 AIR
是否仍是合法 zfn body：z tag owner、call-site 解码、result location、cancel cleanup、segment／
spill、frame-bytes、`*@Task()` 身份；同时比较 `frame-bytes`、`call-result-placement`、
`resume-value-load` 的读数。**核心判据是 AIR 形状对 pass 合法且语义等价**，不是“pass 支持 inline”。
再决定是只做“无 z 指令 callee 的普通 inline”、允许 `inline zfn → zfn caller`，还是更宽。
实现前不改 `tests-reject/rej-zfn-inline.zig`；实现后按新口径转正/改钉，`gates.sh` 默认全量绿。

## 2. 当前水线（唯一基准）

指纹 `b69687c88742fcbf6b14cfc238e6f3be6655b711ba1befbd80333dac7ed3fa1f`
（`build/stage3/.source-stamp`；内容指纹，`LC_ALL=C`，跨机可比）。
本水线（2026-12-08 收口）：`@Task()` 的头模板改为纯实例化并公开 `Result`／`ResumeArg` 后的读数。
当前树的指纹以 `build/stage3/.source-stamp` 为准（`docs/`、`tests/`、`work/` 不在指纹范围内；
任何 `src/`、`lib/std/` 编辑都会前进它）。

- `./work/build.sh` **BUILD OK**（增量，stage3 Debug；`gates.sh --preflight` 24/24）。
- Debug 批量口径：全量 `./work/run-tests.sh` **814/814 PASS**；
  `./work/run-reject.sh` **147/147 REJECT**；`./work/run-unit.sh` **151/151 PASS**。
- 本轮语料改动按 keyword 复跑：`./work/run-tests.sh event-loop-task-contract` **1/1 PASS**
  （应用与库两个视角：库的 `Loop`/`Req` 提供 `connect`/`write`/`read`/`sleep`；`Result`
  （status `ok`/`canceled`/`failed`）是 Req 唯一的执行结果、只经 callback 交付一次；
  `ResumeArg` 是 `.task_cancel`／`.req_done` 的 union；`Req.cancel()` 把 `ticks_left` 清零
  即尽力取消，task 落 `.canceled`；应用侧只 `zcall`，`on_finish` 校验终态并释放 task）。
- 结构门：`./work/gates.sh` **pass=60 red=0 skip=0**。
- 协程成本探针：`./work/run-coroutine-cost.sh head-ctx-growth` **ran=1 failed=0**
  （首行 `root @Task()=24 template=24`，模板实例与 `@Task()` 的头大小一致）。

未在本指纹复跑的面：`run-shape.sh`、`-OReleaseFast`／`-OReleaseSmall` 全量、`gates/sweep.sh`、
`probe-zfn-debug.sh`、`run-bug.sh`、`run-probe.sh`、帧字节与放置仪器，以及按需的
`check-c-opt-flags.sh`。本主题不改变帧版式与放置计数；这些模式的最近读数在指纹
`07f25890`／`4cabff5e`，用 git 历史查。

适用范围：每条读数在它标注的指纹上测得；未跑的模式不隐含通过。内存与墙钟读数跨机不可比。
