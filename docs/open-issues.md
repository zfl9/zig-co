# z-dialect 待办（open issues）

> 本文件只放两样：**当前 open 的事项**与**当前水线**。
> 已关闭实现的判词写在承载该规则的文档、源码注释与测试里；“不做”的裁定与重开判据在 `closed-issues.md`；
> 语义、窄拒绝与良构条件以 `z-spec.md` 为准；命令、报数口径、取证纪律与测量方法在 `conventions.md`
> （§2 命令，§4 取证）；失败与诊断在 `failure-handling.md`。过程与旧读数用 `git log` 查。

## 1. 当前 open 条目

### `@bitCast` 对元素无布局的数组漏拒，comptime 值触发编译器断言

**当前状态：** 在指纹 `abd65470c59ccbda5eb85a3d0ee025c22620eeb2a500128e5383efc27f8bffdf` 上，
`tests-bug/bug-bitcast-array-auto-struct-layout-crash.zig`、`...-optional-layout-crash.zig`、
`...-error-set-layout-crash.zig` 三份 exhibit 稳定复现编译器中止：auto-layout struct、非
ptr-like optional、`anyerror` 作数组元素时，`[1]T → [1]u16` 的 `@bitCast` 都是 `rc=134`
（SIGABRT）；第一份在 `-OReleaseFast` 下同样中止。`./zig ast-check` 返回 0，必须走到 Sema
才现形。同一 auto-struct 数组改成运行期未知值反而编译通过，comptime 与 runtime 两条路径
判决不一致。`abd65470...` 是复现所用 stage3 二进制的构建指纹；当前源码树已前进到
`a546e17d2b8c6c3c3b26157630298e76b7df1e99581d946e215673994cef1cf8`（`src/Zcu.zig` 仅注释改动），
尚未重建，关条前须在新编译器上复验。本条只登记，未改 `src/`；§2 水线读数不变。

**机理：** `zirBitcast` 的拒绝分支覆盖顶层的 `.error_set`、`.optional`、auto layout 的
`.struct`／`.union`（`src/Sema.zig:12403`、`:12467`、`:12450`），但 `.array`／`.vector` 是
无条件放行分支（`:12519-12520`），没有检查元素布局。`resolveLayout` 对数组只递归解析元素
布局、不拒绝（`src/Type.zig:3642`），而 `Type.hasWellDefinedLayout` 对数组恰恰按元素判定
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
`abd65470c59ccbda5eb85a3d0ee025c22620eeb2a500128e5383efc27f8bffdf` 上 `CRASH rc=134`，栈首是
`src/codegen/llvm.zig:6817 airSwitchBr` 的 tag 白名单 `else => unreachable`（移动前
`run-probe.sh void-switch-ordinary` 的 1/1 读数见 `work/log/run-probe-1207-145810`）。当前源码树
指纹 `a546e17d2b8c6c3c3b26157630298e76b7df1e99581d946e215673994cef1cf8` 尚未重建，关条前须复验。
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

## 2. 当前水线（唯一基准）

指纹 `abd65470c59ccbda5eb85a3d0ee025c22620eeb2a500128e5383efc27f8bffdf`
（`build/stage3/.source-stamp`；内容指纹，`LC_ALL=C`，跨机可比）。
本水线（2026-12-07 收口，`std.co`／`+co` 命名契约落地后的完整读数）：全部读数在本指纹上取得。
当前树的指纹以 `build/stage3/.source-stamp` 为准（`docs/`、`tests/`、`work/` 不在指纹范围内；
任何 `src/`、`lib/std/` 编辑都会前进它）。

- `./work/build.sh` **BUILD OK**（增量，stage3 Debug；编译前 `gates.sh --preflight` 24/24）。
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

适用范围：全部读数在本指纹上测得；未跑的模式不隐含通过。内存与墙钟读数跨机不可比。
