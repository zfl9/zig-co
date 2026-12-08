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

### 把 `std.co.Task` 收成纯实例化模板并公开 `Result`／`ResumeArg`

**现状与冗余：** Sema 在 `src/Sema.zig:8023`／`:8027` 从 root `ZContext` 逐名推导 `Result`、`ResumeArg`，
回退 `void` 并校验 pub／可持有，然后 `:8046` 只把 `Context` 传给 `std.co.Task`。模板又在
`lib/std/co.zig:92-93` 用 `@hasDecl` 做一遍同样的逐名回退。两处目前读同一声明、结果一致，
但派生逻辑写了两遍；模板返回的结构体也没有这两个 decl，用户态拿不到
`@Task().Result`／`@Task().ResumeArg`。

**方案：** 模板改成 `pub fn Task(comptime Context: type, comptime ResultType: type, comptime
ResumeArgType: type) type`，内部不再有 `@hasDecl`／`DefaultContext` 读取、root import 或状态检测，
只负责 `return struct { ... }`；结构体里导出 `pub const Result = ResultType;`、
`pub const ResumeArg = ResumeArgType;`，字段与 state payload 继续写 `Result`／`ResumeArg`。
只把模板参数改名为 `ResultType`／`ResumeArgType`，不要叫 `Result`／`ResumeArg`，否则与结构体里的
同名 decl 自指。Sema 在 `:8046` 把已推导并校验过的三个
类型一起传入，`:8042` 的注释同步。`DefaultContext` 可简化为 `pub const DefaultContext = struct {};`——
它仍是按名查找的缺省 context 类型，但两个类型 decl 不再有读者。

**模板为何留在 std：** `from_ctx`（`lib/std/co.zig:177`）与 `free`（`:186`）是普通 Zig 方法，
`@fieldParentPtr`／契约型 `@constCast`／`rawFree` 都写在语言里；Sema 自己造类型就得手写 AIR，
或重走一遍 AST→AstGen→Sema。字段布局同样交给 Zig，pass 只按名验 `TaskHead.resolve`。
Sema 仍独占发现、pub 校验、逐名回退、类型合法性、hook 签名、类型槽发布与重入顺序；
`std.co` 只承载标准库侧的锚点。

**边界：** 新 decl 只反映已推导出的类型，不变成新钩子、不参与 `@hasDecl` 回退；私有 root decl
仍由 Sema 硬错，不能让模板的 `@hasDecl` 把“存在但私有”误判为“不存在”。当前模块注释写的是
“instantiating `Task` with the compiled context”，只有完成上述重构后才可以改成
`Task(ZContext, ResumeArg, Result)`。

**动机：** 一个编译只有一个 root `ZContext`，库只能约定 root 写
`pub const ZContext = struct { pub const ResumeArg = xx_lib.ResumeArg; };`。库的 leaf zfn 又必须按
自己的 callback 参数类型写 `@yield()` 的返回值；公开 `@Task().ResumeArg` 后，库内可写
`comptime` 自检（例如 `@Task().ResumeArg == CallbackArg`，不一致就 `@compileError`），不必假定
root 一定照约定写。`Result` 同理，便于库核对回调结果类型。

**验收：** 加 `tests/co-task-type-decls.zig`，断言 `@Task().Result == ZContext.Result`、
`@Task().ResumeArg == xx_lib.ResumeArg`，并 pin 一条不一致即 `@compileError` 的自检；
`pub-visibility` 门要求别的文件真的引用这两个新 `pub`，所以该 pin 必须读它们。同步更新
`tests-probe/coroutine-cost/head-ctx-growth.zig` 的直接实例化、`docs/z-guide.md` §3 与任务句柄边界段、
`docs/z-spec.md:106`／`:110`、`tests-reject/rej-zcontext-result-not-pub.zig:4` 与 `lib/std/co.zig`
模块注释。跑 `run-tests.sh` 的相应关键字子集与 `gates.sh` 全量。移入结构体的 decl 形状已用
`work/tmp/scratch/task-decls-shape-probe.zig` 在 stage3 构建指纹
`07f25890cba90c4b3dda57c4b3efb6bc9956e593eaa19dd2ab49f689711b0a91` 上验过（rc=0）；
尚未改 `lib/std/co.zig`。

## 2. 当前水线（唯一基准）

指纹 `4cabff5ea9a99ba2c8b3923efec6380efae6423f1b479527f4cf132973e162ab`
（`build/stage3/.source-stamp`；内容指纹，`LC_ALL=C`，跨机可比）。
本水线（2026-12-07 收口）：全量读数在指纹 `07f25890` 上取得；`4cabff5e` 相对它只前进了一处
`lib/std/zig/Zir.zig` 注释修正，按 `conventions.md` §2 的改动面匹配复跑了下面第二组，全量
`run-tests`、`run-shape` 与发布档矩阵仍以 `07f25890` 的读数为准。
当前树的指纹以 `build/stage3/.source-stamp` 为准（`docs/`、`tests/`、`work/` 不在指纹范围内；
任何 `src/`、`lib/std/` 编辑都会前进它）。

**指纹 `07f25890`（全量读数）**

- `./work/build.sh` **BUILD OK**（增量，stage3 Debug；`gates.sh --preflight` 24/24）。
- Debug 批量口径：全量 `./work/run-tests.sh` **813/813 PASS**；
  `./work/run-reject.sh` **147/147 REJECT**；`./work/run-unit.sh` **151/151 PASS**。
- 结构门：`./work/gates.sh` **pass=60 red=0 skip=0**。门集合是 `./work/gates.sh --list` 的声明顺序；
  `branch-hints` 与 `zfn-debug-info`（pre-opt IR 上的两道钉子）现在是默认成员。
- 门牙齿：`./work/gates/sweep.sh` **pass=189 fail=0 skip=0**。
- 形状矩阵：`./work/run-shape.sh` **156/156 PASS**。
- 发布档全量：`-OReleaseFast` **812/812 PASS**、`-OReleaseSmall` **812/812 PASS**，`timeout=0`；
  safety-only 的 `resume-after-done-panics` 按 `// mode-scope: safety-only` 整例移出 plan（plan 头行
  与矩阵日志都列出该排除）；per-unit 编译预算按优化档推导（Debug 60 s，三档 Release 120 s）。
- 未在本指纹复跑的面：`probe-zfn-debug.sh`（需要 gdb 的端到端探针）、帧字节与放置仪器
  （`frame-bytes.py` 等；最近一次读数在指纹 `36f10d75`，口径见 `perf-baseline.md` §2.62）、
  以及按需的 `check-c-opt-flags.sh`（上游合并后跑）。本主题不改变帧版式与放置计数。

**指纹 `4cabff5e`（注释修正后的复跑）**

- `./work/build.sh` **BUILD OK**（增量；`gates.sh --preflight` 24/24）。
- `./work/run-reject.sh` **147/147 REJECT**；`./work/run-unit.sh` **151/151 PASS**；
  `./work/gates.sh` **pass=60 red=0 skip=0**。
- `./work/run-bug.sh` **crash=4/4**；`./work/run-probe.sh void-switch-ordinary` 空池 rc=2。
- `./work/run-tests.sh type-query iterator zfor` **40/40 PASS**（keyword 子集，按改动面匹配；
  全量见上组）。

适用范围：每条读数在它标注的指纹上测得；未跑的模式不隐含通过。内存与墙钟读数跨机不可比。
