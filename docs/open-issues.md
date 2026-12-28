# z-dialect 待办（open issues）

> 本文件只放两样：**当前 open 的事项**与**当前水线**。
> 已关闭实现的判词写在承载该规则的文档、源码注释与测试里；“不做”的裁定与重开判据在 `closed-issues.md`；
> 语义、窄拒绝与良构条件以 `z-spec.md` 为准；命令、报数口径、取证纪律与测量方法在 `conventions.md`
> （§2 命令，§4 取证）；失败与诊断在 `failure-handling.md`。过程与旧读数用 `git log` 查。

## 1. 当前 open 条目

### 删除 `resume` / `suspend` 关键字，保留 `nosuspend` 为 no-op

**优先级：中（语法清理；可最小改动完成，但需同步 parser/format 测试；`@resume` 等内置不受影响）。**

**提案（2026-12-27）：** 只从 tokenizer 关键字表删除 `resume` 与 `suspend`，让它们恢复为普通
identifier；`nosuspend` 不动（0.15.2 中已是 no-op，继续兼容 std 使用）。

**背景：**

- Zig 0.15.2 已无 async/await，但 `tokenizer.zig` 的 `Token.keywords` 仍保留 `resume` /
  `suspend` / `nosuspend`；旧 `suspend {}` 路径进入 Sema 仍报
  `async has not been implemented in the self-hosted compiler yet`。
- 保留 `resume` 关键字会妨碍把 `resume` 用作 enum tag / 字段名。chinadns-ng 迁移中
  `ResumeArg = enum { @"resume", cancel }` 就是被迫用 `@"resume"` 转义的实际案例。
- `nosuspend` 不需要改动：在 0.15.2 中它已经是 no-op，且 std 源码仍在用（例如
  `lib/std/log.zig`、`lib/std/debug.zig`、`lib/std/debug/SelfInfo.zig`、`lib/std/Io/tty.zig`），
  继续保留关键字和既有解析/格式化路径即可。

**最小改动方案：**

- 在 `lib/std/zig/tokenizer.zig` 的 `Token.keywords` 中删除 `resume` 与 `suspend` 两项；
  两者随即被 tokenize 为 `.identifier`。
- 其余 `keyword_resume` / `keyword_suspend` token tag、`Parse.zig` / `AstGen.zig` / `Ast.zig` /
  `Sema.zig` / `Render.zig` / `ZonGen.zig` 中的旧 suspend/resume 路径不再被 tokenizer 产出，
  自动成为不可达死代码；可先保留，后续再按死代码清理（也可一并删除 token tag 与分支）。
- `@resume` / `@cancel` / `@yield` / `@spawn` 是 zig-co 内置原语，按 `@name` 词法识别，
  不依赖 `keyword_resume`；删除关键字不影响它们。
- `nosuspend` 关键字与现有解析路径完全不动（兼容 std 源码；0.15.2 中已是 no-op）。

**其余旧 async 残留评估（不改）：** `anyframe` 关键字、`@frame` / `@Frame`（当前 Sema 均报
async 未实现）、`@frameAddress`（std.debug 栈回溯仍在使用，必须保留）、
`std.builtin.CallingConvention.async`、`CallModifier.no_suspend`（普通 call / no-op）、
`Type.Frame` / `AnyFrame`、`UnwindTables.async`（DWARF async unwind tables，无关）以及内部旧
AST/ZIR/AIR/InternPool/codegen 路径均不影响普通代码与 z-dialect，按“没影响就不动”保留；
`@asyncCall` / `@await` / `@frameSize` 已不存在。`@resume` 是 zig-co 任务原语，与关键字无关。

**影响与测试：**

- `lib/std/zig/parser_test.zig` 中把旧语法当合法用例的测试需更新/删除：
  `zig fmt: resume from suspend block`、`recovery: missing block after suspend`。
- `work/rename-identifiers.py` 中的 Zig 关键字清单应同步移除 `resume` / `suspend`，避免测试
  生成器仍把可用标识符当保留字。
- 新增正例：`const E = enum { resume, suspend };`、字段/变量/函数参数使用 `resume` 或
  `suspend` 均可编译；`@resume` 原语回归通过；`nosuspend` 的 std 编译、formatter/parser 测试通过。
- 旧源码若仍写 `suspend {}` / `resume @frame()` 应自然变成解析错误（该语法本已不可用）。
- 搜索确认没有其他编译器阶段在 identifier 路径上假设这两词必为 keyword；若有 tokenizer
  关键字表以外的硬编码检查，则一并移除。

### `@spawn` 第四参数显式化：有 `ZContext.init` 必传，无 `init` 禁传

**优先级：中（语言语义变更；编译器、规范/指南与测试尚未同步；ZLS 0.15.2 fork 已按本规则适配）。**

**决定（2026-12-27）：** 第四参数的位置元组完全由 root `ZContext` 是否声明有效的 `pub fn init` 决定：

- 声明有效 `pub fn init` 时，`@spawn` **必须**给出第四参数元组；即使 `init` 没有额外参数
  （`pub fn init(self: *@This()) void`），也必须显式写 `.{}`，不能用省略第四参代替。
- 未声明 `init` 时，`@spawn` **不得**给出第四参数；上下文按 `ZContext` 各字段默认值构造
  （缺默认值的字段同时按既有规则报错）。
- “有效 `init`”沿用现行校验：`pub` 普通函数、非 `zfn`、首参精确 `*@This()`（mutable）、返回
  `void`、无 `comptime`/泛型参数、非变参；无效声明按未声明处理并由既有合同校验报错。

**现状差异：** 目前 AstGen 允许 `@spawn` 写 3 或 4 个参数，Sema 只拒绝“无 `init` 却写第 4 参”；
有 `init` 时写 3 个参数会被当作零个 init 实参接受（`tests/spawn-ctx-init-noargs.zig` 明确钉住
省略与 `.{}` 等价），而 `init` 有额外参数时省略第 4 参不会报 tuple 缺字段，反而落入 codegen
`airCall` 越界 panic。`z-guide.md` 与 `z-spec.md` §5.1 的“`.{}` ≡ 省略”描述也需要按本决定反转。

**待落地：**

- **编译器**：`AstGen`/`Sema` 按 root `ZContext` 是否存在有效 `init` 决定参数个数：有 `init` 时
  3 参报错（含零尾参 `init`），4 参按 `init` 尾随参数 tuple 校验；无 `init` 时 3 参正常、4 参报错。
  零尾参 `init` 的 `.{}` 与带尾参 `init` 的完整 tuple 走同一强制规则，参数个数错误不再落到 lowering。
- **测试**：把 `tests/spawn-ctx-init-noargs.zig` 改为只保留显式 `.{}` 正例；新增省略第 4 参的
  期望拒绝用例（覆盖零尾参与有尾参 `init`），并复核既有 `rej-spawn-ctx-init-*`、`rej-spawn-operand-count`
  的报错分类与文案。
- **文档**：更新 `z-guide.md`（§3 的 `init` 分岔与第 4 参说明、§4 速查表）和 `z-spec.md`
  （§1.2、§5.1）删除“省略 ≡ `.{}` / 第 4 参可选”的旧表述，明确“有 `init` 必传 `.{}`、无 `init`
  禁传”。同步检查示例与说明中的 `@spawn` 调用。
- **ZLS 适配（已完成）**：`@spawn` 的签名、hover、签名帮助、inlay hints 与补全 snippet 在存在有效
  `init` 时始终显示必需的第四参元组（零尾参为 `init_args: struct {}`，snippet 仍带第 4 个
  placeholder），不存在 `init` 时只显示 3 个参数；静态 `langref` 签名与 `config_gen` 不再需要
  `[, ...]` 可选参数语法。
- **验收**：`./work/run-reject.sh spawn-ctx-init`、`./work/run-tests.sh spawn-ctx-init` 全绿；
  有 `init` 的 `@spawn` 省略第四参必须优雅拒绝（不得 panic），无 `init` 带第四参继续拒绝。

### `zcall` 返回 `?void` 后接 `orelse` 触发 lowering ICE

**优先级：高（本次 chinadns-ng 迁移命中；最小复现已在 `tests-bug`）。**

**当前状态：** 指纹 `83a166eeb610bc9e36798bcaa0f2bb18975885a031ad8604ec5825af402ebc9a` 上，
`tests-bug/bug-zcall-optional-void-orelse.zig` 在 Debug 构建时 `rc=134`：
`z_lowering ICE: z_br to void label N must carry .void_value`
（`src/z_lowering/EmittedBody.zig:530`，由 `Session.verify` 抛出）。同一程序把
`res orelse foo();` 改为 `if (res == null) foo();` 即编译通过。

**最小形状：** `zfn leaf() ?void`（内部含 `@yield()`），compositor 中
`const res = zcall leaf(); res orelse foo();`，其中 `foo() void`。
普通表达式 `?void` 不触发，问题落在 `zcall` 的零宽 optional 结果参与 `orelse` join 时
生成的 `z_br` 操作数/void merge label 不匹配。

**待查方向：** 检查 `zcall` 结果作为 `?void` optional payload 时的结果槽/分支实参 lowering，
`orelse` 的 else 臂/join label 是否按 void 类型发 `.void_value`；修复后把 exhibit 从
`tests-bug/` 移出，并补 `?void` 的 `orelse` 正例。迁移侧已临时改用 `if (res == null)` 规避。

### normal fn 以结构体字段默认值形式引用带 `@resume` 的函数，测试构建触发 `drive-status-missing`

**优先级：高（已最小化到 `tests-bug/bug-drive-status-field-default-resume.zig`；修复方向见下方最高优先级 `std.co.DriveStatus` 同步发布条目）。**

**现象：** `Req.callback` 字段默认值为 `on_req_done`（普通函数，内部 `@resume(task, ...)`）；
`-Dtest=true` 构建时在 `on_req_done` 报 `z lowering pass: internal compiler error` /
`could not read the @resume or @cancel drive (drive-status-missing)`，引用链经过
`Req` 的字段默认值；同配置下把默认值移到 `Req.init` 内显式赋值后构建通过。

**最小复现：** `tests-bug/bug-drive-status-field-default-resume.zig` 在普通 `build-exe` 下即可复现，
测试构建/反射路径并非必要条件：字段默认值引用 `on_req_done`，`main` 只执行 `_ = Req{};`；
在 stage3 指纹 `358b7a938284de84927e8604a538bfbac45dd1969824255550b2ff0a0c442175` 上，
`ZIG_CO_ALLOW_STALE=1 ./work/run-bug.sh bug-drive-status-field-default-resume` 报 CRASH 1/1，
错误落在 `on_req_done`，note 为 `could not read the @resume or @cancel drive (drive-status-missing)`。

**规避：** 结构体字段默认值不直接引用带 `@resume` 的函数，改由构造函数赋值。
**待查方向：** 与下方 `std.co.DriveStatus` 同步发布条目同源；DriveStatus 同步发布落地后
需用该最小复现回归，并把用例转正到 `tests/`。

### 内联体的尾 `zcall` 穿过 inline merge 省略 cancel guard

**判据与取消语义见 `z-spec.md` §5.2／§5.5 及 `2026-12-08-zcall-site-inline.md` §5.2；本条只是
lowering 的保守漏省，不改变源码判据。**

**优先级：低（纯 lowering 的漏省；块参数落地后按新形状重评）。**

**当前状态：** 外层站点内联一个 callee 后，callee body 里若还留下一个未内联的尾 `zcall`，这个内层
站点的 cancel guard 仍然是保守保留的。临时 probe（指纹 `55c6184e`）用
`outer -> zcall mid -> zcall noinline leaf`：`mid` 是纯尾体、`leaf` 是 `noinline zfn`，所以
`mid` 被 `outer` 内联、`leaf` 的内层站点留在 inline body 里。`--verbose-air` 下：

- Debug 与 `-OReleaseFast`（未 strip）：`outer` 的内层站点后面有 `load(bool)`（`task.canceling`）
  + `z_cond_br`；guard 保留。
- `-OReleaseFast -fstrip`：inline block 被摊平，`outer` 的内层站点直接汇入外层 `ret`；guard 消失。

语义上这条 guard 的取消切断是空的：内层站点的 done 路只到 inline merge，随后是外层的纯返回；没有
caller-authored 指令、结果读或 cleanup。所以这是漏省，不是正确性缺口。**当前没有 pin**，因为改前 IR 是反例。

**机理：两道门叠在一起。**

1. 内层站点的结果读者是到 inline merge 的 `br`。当前 `collectCallResults` 只把唯一 immediate
   `.ret`/`.ret_safe` 委托给 caller-result 位置，其余站点（包括这个 `br` 读者）进入 caller-side
   槽；`callTailShape` 对未委托站点返回 null，所以 `collectCallTails` 在第一道门就跳过。这里是
   内联 merge 的块参数 join，不是普通 block/loop 容器的值汇合；把 `br` 块参数尾一律放开会把
   所有容器尾都变成候选，不能这么做。
2. 即使把第一道门放开，`callContinuationIsPureReturn` 仍在**站点所属的 body**里扫 continuation：
   它只接受 `ret`/`ret_safe`/`ret_load` 以及不落代码的记录，遇到指向 inline merge 的 `br` 仍然
   返回 false。inline block 被摊平时没有这条 `br`，所以第二道门不触发；物化时它一直在。

**候选实现（推荐：受限的 inline-merge continuation，而不是无条件看穿 `br`）：**

1. **BodyTree 暴露 inline merge 关系。** 给 `BodyTree` 加只读访问器，返回一个 body 的 owner
   （inline body 的 owner 是 `dbg_inline_block`/`block` 的 AIR 指令）和父 body；或在现有
   `bodyKind` 旁边加 `inlineOwner(body_id)`。只允许沿着 inline body 的 owner 向上走，不能把任意
   block/loop 的 `br` 当 inline merge。这里有一个实现前必须确认的点：`resolveAnalyzedBlock` 在
   `need_debug_scope == false` 且多返回值时可能把 inline block 物化成普通 `.block`，而
   `BodyTree` 按 owner tag 会把它记成 `.block_body`，与源码 block 无法区分；要么给内联块保留一个
   独立标记（AIR payload 或 BodyTree 的 inline 归属表），要么先只支持 `.dbg_inline_block`
   （`.inline_body`），不要把普通 `.block_body` 放进来。
2. **给 `CallTailShape` 增加一种受限形状**，例如 `inline_merge_then_pure_exit`，携带 inline owner。
   `callTailShape` 只在结果经 inline merge 且父 continuation 通过下面的递归检查时返回它；普通
   容器尾仍然 null。这样既有委托/槽语义不变，只是把“内联 merge 的纯尾”从拒绝面里开一个口。
3. **把 continuation 检查改成携带“当前值”的递归**，而不是只扫描一个 body：
   - 从站点之后扫当前 body；允许不落代码的记录；
   - 若遇到终止成员 `br`，且目标是当前 body 的 inline owner，则在父 body 中从 owner 之后
     继续扫，携带 owner 这个值；
   - 父 body 只接受 `ret`/`ret_safe`（操作数正是携带的值），或下一个 inline-merge `br`（继续递归）；
     遇到 store、call、算术、结果读、普通容器、`z_yield`、`z_call`、cleanup 等一律拒绝；
   - `br` 必须是该 body 的终止成员；用 body 嵌套深度/访问集防环（body tree 本身 parent-first，
     深度有上限）。
4. **保留既有 veto**：站点 cleanup child 含运行期指令时 `collectCallTails` 仍然直接跳过；
   只含无运行期记录的 cleanup 不 veto。内层站点自己的
   `callTailShape` 仍必须成立（当前只有委托或零宽直接返回命中）。
5. **不要选“把 inline block 提前摊平”**：那会丢 `.dbg_inline_block` 的 debug scope，等于为了
   lowering 的省列改 Sema 的调试信息；也不要把内层站点的结果改写成外层结果指针，那会动 inline
   merge 的投递、coercion 与 safety 归属，收益不值得。

**验收：**

- 新 pin：上面的 `outer -> zcall mid -> zcall noinline leaf` 形状，在物化 inline block 的 Debug
  IR 里，内层站点**没有** `task.canceling` load；另加一个控制形状，让 inline merge 之后的父
  continuation 有 caller-authored 指令（例如内联内容之后再计算/读结果），控制形状必须保留 guard。可以扩展现有
  `check-zcall-tail-cancel.py` 的 `EXPECT`，或另开一个只读 IR 的门；门必须能区分“内层站点没有
  guard”和“别的 cancel 读”。
- 运行期取消用例：取消落在内层站点，任务终态 `.canceled`，内层站点之后的 caller-authored 指令不执行；与未
  内联对照的 `frame-bytes` 读数一致（本条只删 `load(bool)` + `z_cond_br`，不改帧字节）。
- 全量 `run-tests`/`run-reject`/`run-unit`/`gates`，以及 `zcall-inline`、`zcall-tail-cancel`、
  `zcall-frame-transfer`、`zcall-pc-store`；ReleaseFast/Small 的定向用例。
- 反例必须保留：普通块参数 merge（loop/block 容器）、父 continuation 有 caller-authored 指令、内层站点
  有 cleanup、`br` 不是终止成员，都不能省 guard。

**取舍：** 收益是每个嵌套尾站点少一次 `canceling` load 与一条条件分支，不减少帧、参数或调用层数；
实现要在 `CallSites` 里加一条跨 body 的受限递归与一个 `CallTailShape` 变体，复杂度高于一条
`br` 分支。重开判据：真实语料出现“内联 compositor 的尾站点”且 IR/尺寸读数值得，或以后把
`CallTailShape` 扩成跨 body 的尾证书；否则保持保守，guard 不影响正确性。

### loop switch re-dispatch 的直接分发（候选）

**优先级：低（候选；loop-switch head 参数化已落地，基于块参数形状重评/重设计）。** 收益只在 loop switch 的 `continue` 重派发路径；当前非零宽路径以 head 块参数 phi 重新派发，零位/折叠路径保留无参数捷径。

**现状：** zfn 的 loop switch 头部用带块参数的 head `z_label(T)` 与 `z_switch_br` 做初始分发；
`continue` 对应的源 `switch_dispatch` 由 `Emitter.emitSwitchDispatch` 改写成带下一个操作数的
`z_br` 回边到 head，head 的块参数 phi 汇合后重新派发。call-result 结果若作 dispatch operand，
先经自己的 call-result 槽 load（或来自普通值）再直接作为 `z_br(head, value)` 的分支实参；
零位/折叠 switch 不建块参数、不建槽、无分支实参，只发 `z_br` head（或 folded case 的 `z_br`）。

普通函数的 `switch_dispatch` 走 codegen 的 `airSwitchDispatch`/`lowerSwitchDispatch`，已经有 direct
dispatch：comptime 已知目标直接 `br`、jump table、`switch` 到 case blocks；z pass 目前没有用这条路径。

**候选（未实现）：** 把 `switch_dispatch` 的 `store + z_br` 回 head 改成在 dispatch 点直接发
`z_switch_br`：
- 非零位：在 dispatch 点直接以 `z_switch_br(next_operand, ...)` 派发到 case body，不再回 head phi；
- 零位/零 case/folded：保持 `z_br` head（或 folded case 的 `z_br`），不生成 switch，也不做比较；
- `switch_dispatch_info` 以 dispatch 点的 `z_switch_br` 为键，复用 `lowerSwitchDispatch`/jump table/权重；
- case 标签直接是 case body 的 `z_label`，去掉 `Case` trampoline；cold 标记落在 case body。

**不做什么：** 非 zfn body 只展开 `@spawn`/`@resume`/`@cancel`，其余 AIR 原地保留；不改普通函数的
`airSwitchDispatch`/`lowerSwitchDispatch`；不把 `switch_dispatch` 从 `Air.Inst.Tag` 删除（普通函数仍
用）；不把 zfn 的 switch 改成 `z_cond_br` 比较链（硬约束）；不移除零位操作数的现有优化。

**验收：** 非零位（head 块参数 phi）与零位（无参数/比较）路径的现有测试/门继续绿；direct re-dispatch 的 LLVM IR 是
`switch`/jump table，不是比较链；cold marker 在 case body 的 `z_label`；`run-tests`/`run-reject`/
`run-unit`/`gates` 全绿；帧版式/行为不变。

### 多个 framed yield 共用一份 task state 指针派生（候选）

**优先级：低（只去重 Debug AIR；不改变帧字节、语义与 Release 优化面）。**

**现状：** `BodyPrologue.serveResumeValueReads` 对 direct yield 已在 body 内懒共享一份
`direct_state_ptr`（`payloadStatePointer` 只发一次）；`Emitter.emitResumeValueSave` 仍对每个
framed yield 各调用一次 `TaskAbi.emitStateAccess`，重复发 `bitcast *Task` 与 `state` 字段指针。
state 指针只依赖 hidden `task` 参数，一份派生即可支配所有 resume value 的读写。

**候选：** 在 prologue/entry 按需懒发一份 task/state access（确有 direct reader 或 framed save
时），把 state 指针存入 `FlatBody` 供 `Emitter` 复用；direct payload 指针与每个 framed save 共用
该 state 指针。不改变各 payload 指针、load/store 与槽的生成位置和计数。

**验收：** Debug pre-opt AIR 中多个 framed yield 只保留一份 task/state access 派生；payload
load、slot store/load、`resume-value-placement`/`resume-value-load` 与 `frame-bytes` 读数不变；
无 reader 的 yield 仍不发任何 state/payload 材料；`run-tests`/`run-reject`/`run-unit`/`gates` 与
相关 IR 门全绿。

### `@bitCast` 对元素无布局的数组漏拒，comptime 值触发编译器断言

**优先级：最低（上游既有 bug，不是本 fork 引入；修法明确，排在所有 open 条目之后）。**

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

**优先级：最低（上游既有 bug，不是本 pass 引入；先按上游形状修，不为它改测试期望，排在所有 open 条目之后）。**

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

### `src/z_lowering` 发布前全文 review 账本待逐项对账

**优先级：中（发布前 review；已修 2 项并已 build/test/gates/sweep 验证；§1.2/§2.1 待用户裁定，§2.2/§2.3 为待确认观察）。**

**当前状态：** 按模块分 8 组完成 `src/z_lowering` 全文 review，问题与修复详情记录在
`docs/discussions/2026-12-27-z-lowering-release-review.md`。已修复并通过全量验证：
`SlotLoads` 同锚点分组重复 load 合并（`4138ecfd`）、`EmittedBody.verify` 检查顺序使
`label_id_duplicate` 失败通道可达（`7635a0a3`）；`SpillAnalysis` 的无挂起点早退已按裁定取消，
两个 spill placement 分母保持完整（见该档 §2.1）；待用户裁定事项只剩 `Operands.walk` 不可达
`ok=false` 分支是否收口（§1.2）。帧槽 load 同锚点合并另由 `tests/zfn-register-value-load-loop-arms.zig` 与
`register-value-load` 门 pin 钉住。

### 正常构建的 self-root 测试模式开关（`--test`，提案）

**优先级：中（面向 root 契约较重的应用/混合 C 构建；初版只需 CLI/Build 透传与 `src/main.zig` 改动，无需改收集核心）。**

**背景：** `zig test` 的编译根 `root_mod` 固定为 test_runner（内置 `compiler/test_runner.zig` 或 `--test-runner`），
被测试的源文件只是 `main_mod`。对于把编译根当作单一事实来源的项目，这会同时劫持/替换 root 上的契约：

- z 方言的 `ZContext`/`Result`/`ResumeArg`/`init`/`on_finish` 只在 `root_mod` 查；测试构建会退回 `DefaultContext`
  （该点另有独立提案改为按 `main_mod` 查找，见下条 `ZContext` 查找改用 `zcu.main_mod`）；
- `std_options`、`panic` 与业务里的 `@import("root")` 都解析到 test_runner，而非项目自己的 root（例如 chinadns-ng 的 `src/main.zig`）；
- `std.start` 调用 test_runner 的 `main()`，项目 `main()` 的应用初始化（分配器、事件循环、module_init 等）不会执行。

这些冲突对简单纯 Zig 库无碍，但在 root 承载 z 契约、且混编 C 对象/第三方库的项目里会破坏 root 单一事实来源。

**提案（2026-12-28）：** 新增编译器 CLI 开关 `--test`（放在 CLI 帮助的 Test Options 组末尾）：

- 仅用于正常构建/运行模式（`build-exe` / `build-lib` / `build-obj` / `run`）；不改变 `arg_mode`、`root_mod`、`main_mod`；
- 等价于把本次 `Compilation.Config.is_test` 置为 true（复用现有 `is_test` 语义，不新增独立配置字段）；
- 因此仍由用户 root（如 `src/main.zig`）作为编译根，`std.start` 调用其 `main()`；不创建 test_runner、不启用 `--listen=-` server 协议；
- test 收集沿用现有机制：Sema 在 `is_test && file.mod == main_mod` 且 namespace 被扫描时登记 `test` 声明，
  分析结束后由 `Compilation.zig` 的 `populateTestFunctions()` 填充 `builtin.test_functions` 并 `linkTestFunctionsNav`；
- 用户代码在 root 的 `main()` 中按 `builtin.is_test` 分支遍历 `builtin.test_functions` 执行测试；执行输出、
  `error.SkipZigTest` 处理、失败退出码、是否使用 `std.testing.allocator` 泄漏检查均由用户自己的测试入口实现；
- 仅收集主模块（`main_mod`）内文件（含其相对路径 import 文件）的 test decl；`std`、`builtin` 及 `-M`/`--dep` 依赖模块的 test 不收集（`file.mod != main_mod`）。

**与现有语义的一致性：** `is_test` 是 Zcu/Compilation 级编译模式标记，所有 module（含依赖库）的 `builtin.is_test` 都为 true，
依赖库可条件编译 mock/关闭真实 I/O；这与现有 `zig test` 行为一致，不构成新增副作用。`builtin.test_functions` 是只读入口表
（`[]const std.builtin.TestFn`，含 `name`/`func`），编译器保证表内测试函数 body 被分析并 codegen，不负责执行。

**初版支持范围：**

- 支持 `--test-filter [text]`（可重复，FQN 子串 OR 匹配，沿用现有 `test_filters` 管线；不匹配的 test 不登记、不分析 body；
  无名 `test {}` 不受 filter 影响）；
- 与 `--test` 组合时，Test Options 中初版**只允许** `--test-filter`（可重复）；其他 Test Options
  （`--test-name-prefix`、`--test-cmd`、`--test-cmd-bin`、`--test-no-exec`、`--test-runner`、`--test-evented-io`）
  一律显式报错拒绝（不支持/语义冲突），不静默忽略。
- 禁止范围仅限上述 `--test-*` Test Options；`-ffuzz` 与构建系统内部传给编译器的 `--listen=-`/`--seed=`/`--cache-dir=`
  等通用/协议参数不做检查（`Step.Compile` 始终会传 `--listen=-`，不能与 `--test` 冲突）。
- **`-ffuzz` 允许与 `--test` 自由组合**，编译器不做硬限制或额外检查：`-ffuzz` 是 per-module 的插桩/运行时开关，
  与 `--test`（打开 `is_test`）正交。组合后 exe/run 会正常插桩并为 exe/dynlib 链接 `lib/fuzzer.zig` 运行时；
  是否在项目自己的 root（如 `src/main.zig`）提供 `pub fn fuzz`、`fuzzer_init`/`fuzzer_set_name`/`fuzzer_start` 宿主逻辑，
  由项目自行决定。若不提供 `root.fuzz` 且测试调用 `std.testing.fuzz`，会得到普通的缺少声明编译错误；若只是编译插桩程序
  而不驱动 fuzz 运行时，则仅多出插桩与链接成本，不影响 `--test` 的基本收集/执行语义。
- `zig test` 原有行为保持不变：`zig test` 本身已是 `is_test` 且 root 为 test_runner，
  额外传 `--test` 直接报冲突错误拒绝（例如 `error: '--test' conflicts with 'zig test'` / 提示 `zig test` 已内置测试模式），
  不做 no-op。

**实现落点（最小改动）：**

1. `src/main.zig`：
   - Test Options 帮助组末尾增加 `--test`，解析为布尔开关；建议描述：
     `--test                        Enable test mode for build/run (keep main module as root)`；
   - 解析 `--test` 时若 `arg_mode` 为 `.zig_test`/`.zig_test_obj`，直接报冲突错误拒绝（如
     `error: '--test' conflicts with 'zig test'`，并提示 `zig test` 已内置测试模式）；
   - 追踪与 `--test` 不兼容的 Test Options（`--test-name-prefix`、`--test-cmd`、`--test-cmd-bin`、
     `--test-no-exec`、`--test-runner`、`--test-evented-io`），
     在解析完成后若 `--test` 同时出现则显式 fatal（提示该选项不支持与 `--test` 组合）；放行的组合是
     `--test-filter` 与 `-ffuzz`（后者以及 `--listen`/`--seed`/`--cache-dir` 等通用/协议参数不进入限制检查）；
   - 在 `create_module.opts.is_test` 的初始赋值/解析后置位处（当前按 `arg_mode` 初始化的位置）让该 flag 对
     `build-*/run` 模式也置 `is_test = true`；不改 `root_mod` 选择分支（仍仅 `zig_test`/`zig_test_obj` 使用 test_runner）；
   - 现有 `!have_zcu && is_test` 校验可保留，错误文案可泛化为非 `zig test` 专用。
2. Build API 透传（小改）：
   - 在 `std.Build.Module` 或 `Compile`/`CompileOptions` 增加 `test_mode: bool = false`（建议按编译步骤/Module 配置均可，
     语义是“本 Compilation 以测试模式编译”）；
   - `Step.Compile` 生成 `zig_args` 时若为 true 追加 `--test`；
   - `Run` 仍按普通可执行文件运行（不调用 `enableTestRunnerMode`）；
   - chinadns-ng 这类“main.zig 单独 `addObject`、C 对象各自 `addObject`、最后 link exe”的结构，开关只需加在包含
     main/root 源文件的 Zig 编译步骤上，C 对象与最终链接步骤不加。
3. 核心编译器无需改动：`Builtin.zig` 的 `test_functions` 生成、`PerThread.scanDecl`/`Zcu` 的 test 登记与过滤、
   `Compilation.queue_test_analysis`/`populateTestFunctions`/`linkTestFunctionsNav` 均已以 `config.is_test` 为开关；
   复用后自动生效。

**注意事项：**

- root 侧 `main()` 对 `builtin.test_functions` 的引用必须处于 `if (builtin.is_test)` 等编译期死分支内（普通构建下该声明不存在）；
  且该引用须被 Sema 分析到，否则 `populateTestFunctions()` 会因 builtin 声明未分析而保持空占位；
- `main_mod` 内相对路径 import 文件里的 test 只有在 namespace 被 Sema 扫描时才登记；必要时在测试入口用显式激活
  （如引用 `modules.module_list`）保证各文件 namespace 被扫描；
- 依赖模块 test 不收集，但 `builtin.is_test` 全局为 true（与 `zig test` 同）；
- `Zcu/PerThread.zig` 中 test_functions 的增量编译 TODO（filter/重扫可能重复）仍然存在；若带增量模式使用需先验证/修复，
  初版可按非增量构建验收；
- `--test` 只设置 `is_test` 全局语义，link producer string、Windows Console 子系统等少量 `is_test` 附带影响与
  `zig test` 相同，可接受。

**验收：**

- 不带 flag 的普通 build/run 产物与行为不变，且不含 `builtin.test_functions` 引用；
- `zig build-exe/run ... --test` 下：root 仍是 `src/main.zig`，`ZContext`/`std_options`/`panic`/`@import("root")` 与
  正常构建一致，应用初始化流程照常执行；`main()` 能看到并遍历 `builtin.test_functions`，测试函数 body 被 codegen，
  失败时测试入口返回非 0 退出码；
- `--test-filter` 单个/多个过滤匹配 FQN 子串、无名 test 不过滤，行为与 `zig test` 的收集期过滤一致；
- 依赖 module（`-M`/`--dep`/std/builtin）的 test 不进入列表；同 module 内相对 import 文件的 test 在 namespace 被扫描后进入列表；
- Build API 的 `test_mode` 能透传到上述编译步骤；`zig test` 原有测试运行路径与 test_runner 行为不受影响。

### 抽取 test_runner 通用纯函数到 std（待完善）

**优先级：低/待完善（后续 todo；与 `--test` 的 `-ffuzz` 复用相关；仅动 `lib/`，不动编译器 `src/` 本体）。**

**背景：** `test_runner` 位于 `lib/compiler/test_runner.zig`，不在标准库内，目前只能作为 `zig test` 的编译根（`root_mod`）使用。
它包含一些有复用价值的逻辑（尤其是 `pub fn fuzz`、`fuzzer_*` extern 包装、corpus smoke、allocator/leak/错误处理口径），
但也有 `root` 专属内容（`main`、`std_options.logFn`、`builtin.test_functions` 遍历、server 协议等）。
在 `--test` 模式下 root 是用户自己的 `main.zig`，`std.testing.fuzz` 仍通过 `@import("root").fuzz` 找 root 声明；
若用户不实现 fuzz 宿主，`--test -ffuzz` 仅编译/链接插桩运行时，无法真正 fuzz。

**决定（2026-12-28）：** 不把 `test_runner` 做成编译器特殊可 import 模块（那会新增保留导入名/模块选项继承，且与 per-module
`builtin.fuzz` 语义冲突），而是把其**纯函数/可复用代码抽取到 `lib/std`**（如 `std.testing` 下的 fuzz 宿主 helper），
按需通过正常 std 路径 import。这样无需改 `src/` 编译器本体，仅改 `lib/std` 与 `lib/compiler/test_runner.zig`。

**约束/待完善点：**

- **必须解决 per-module `builtin` 问题**：`fuzz` 依赖 `builtin.fuzz` 决定走真 fuzz 还是仅跑 corpus/smoke；`std` 模块有自己的
  `builtin`，不能直接读调用方（main）模块的 `builtin.fuzz`。方案应让调用方把 `@import("builtin").fuzz`（以及必要的
  backend/target 等 comptime 信息）作为 comptime 参数传入 helper，例如
  `std.testing.fuzzHost(comptime fuzzing: bool, context, comptime testOne, options)`；
  非 fuzz 分支不得引用 `fuzzer_*` extern 符号。
- **root 仍需薄声明**：`std.testing.fuzz` 的 `@import("root").fuzz` 查找约定保持不变；stock `test_runner` 与 `--test` 的
  用户 `main.zig` 都需要提供 `pub fn fuzz`（可仅转发到 std helper）。可考虑在 std 提供 `FuzzerSlice`/`fuzzer_init`/
  `fuzzer_set_name`/`fuzzer_init_corpus_elem`/`fuzzer_start` 的类型安全包装，避免项目重复声明 extern 与结构布局；
  这些 extern 仅在 `comptime fuzzing == true` 的实例化里引用。
- **`@disableInstrumentation` 可用性**：抽取后的 helper 若保留 `@disableInstrumentation`，需确认在 std 模块/generic 实例中可用
  且不引入对 fuzzer 的引用；如不可用则调整实现方式并记录。
- **状态/日志口径分离**：test_runner 的 `is_fuzz_test`、`log_err_count`、`fba`、`std_options.logFn` 属于 runner 状态；
  纯函数 helper 需显式接收或返回这些状态，不假设存在 root 全局；`--test` 调用方负责自己 tests loop 的日志/退出码/泄漏检查。
- **fuzzer 链接边界**：`lib/fuzzer.zig` 仍由 `Compilation` 在 exe/dynlib 且 `any_fuzz` 时链接；`build-obj` 或未开 `-ffuzz`
  不应产生 extern 引用。`test_runner.zig` 应重构为调用 std helper，消除与 `--test` 项目的两套实现。
- **兼容性**：`zig test` 与 `zig test -ffuzz` 的现有行为/输出/server 协议路径保持不变；
  `tests.main()` 仍需在 `builtin.fuzz` 时调用 `fuzzer_init(cache_dir)`、每个测试前 `fuzzer_set_name(...)` 等 runner 生命周期。

**验收：**

- `lib/std` 增加可复用 helper 后，`zig test` 与 `zig test -ffuzz` 现有测试/行为不变；`--test -ffuzz` 的项目 root 只需薄包装
  `pub fn fuzz` 并实现必要的 `fuzzer_init`/`fuzzer_set_name` 调用即可驱动 fuzz；
- 未开 `-ffuzz` 的普通构建/测试不引用任何 `fuzzer_*` 符号，开 `-ffuzz` 的 exe/run 正常链接 `lib/fuzzer.zig`；
- 仅修改 `lib/`（std/test_runner）与相关文档/测试；`src/` 编译器源码保持无需改动；caller 在不同 module options
  （不同 `builtin.fuzz`）下实例化行为正确。

### `@import("this")`：按 importer module 解析当前模块根源文件（提案）

**优先级：中（模块系统能力补全；改动集中在模块解析层；支持模块级自配置与解耦 `@import("root")` 依赖）。**

**背景：** 当前特殊导入名只有 `std`/`root`/`builtin`：

- `std` → `zcu.std_mod`；
- `root` → `zcu.root_mod`（编译根；`zig test` 下为 test_runner，build runner 编译下为 build_runner）；
- `builtin` → 按 importer module 的 Builtin 选项哈希取/生成的反射模块。

缺少“当前文件所属 module 的根源文件”这一语言级原语。项目里需要访问本模块根的声明时，只能用相对路径写死根文件名（如 `@import("main.zig")`），依赖文件名/位置，且 `@import("root")` 会解析到 test_runner/build_runner 而不是本模块根。

**提案（2026-12-28）：** 增加保留导入名 `this`：`@import("this")` 返回**发起 import 的文件所属 module 的根源文件**对应的文件根 struct/namespace。

- 同一 module 内任意文件（包含被相对路径 import 的文件）拿到同一个 module root；依赖 module 拿到它自己的根；根源文件自身 import 返回自身。
- 与 `@This()` 区分：`@This()` 是当前容器类型；`@import("this")` 是当前 module 的根源文件 namespace。
- 与 `@import("root")` 区分：`root` 仍是编译根（Zcu 级），`this` 是 importer 所属 module 的根（module 级）；普通构建中两者通常相同（`root_mod == main_mod`），标准 `zig test` 中 `root` 为 test_runner 而 `this` 为被测 module 的根；依赖 module 中 `this` 为自己的根。
- 用途：module-level 自配置（模块根导出 `module_options`/hooks/mock 开关，内部文件统一 `@import("this")` 读取，切换行为只需替换 module 根/配置）；项目代码 `EvLoop.zig` 可用 `@import("this").call_module_fn(...)` 摆脱对 `@import("root")` 的依赖。

**实现落点：**

1. `Zcu/PerThread.zig`：
   - `doImport()` 在查 `deps` 之前处理 `import_string == "this"`：取 `importer.mod.?`（`doImport` 前提已设置 `file.mod`），通过 `zcu.module_roots` 取该 module 的 root source file index；返回 `.file = root_file, .module_root = mod`；
   - 若 module 无根源文件（marker module / `root_src_path` 为空），优雅返回 `ModuleNotFound` 或明确错误，不得 panic；
   - 现有 import 路径会做 `ensureFileAnalyzed`/`fileRootType`，无需额外特判；`embedFile("this")` 按需做一致性处理。
2. 保留名/冲突：
   - 将 `this` 加入 CLI `--dep` 冲突检查（与 `root`/`builtin` 同列），必要时拒绝 `-Mthis` 或明确特殊名优先；更新帮助/文档里的保留导入名说明。
3. 可见性/语义：
   - 访问根文件声明仍遵循正常 `pub` 规则；
   - **不要**把 Zcu 级单一契约（如 `ZContext`）改为按 `this` 取，否则不同 module 会看到不同上下文；`this` 只用于 module 内部根 namespace/自配置。
4. 文档/测试：
   - 增加模块解析与使用测试：同 module 内各文件一致、根源文件自身、依赖 module 各自根、无根源文件 module 错误、保留名冲突报错、`@import("this")` 与 `@import("root")` 在不同构建模式下分别指向的对比。

**验收：**

- 普通 build/run 下 `@import("this")` 指向当前 module 根源文件；标准 `zig test` 下主模块内指向项目根（不是 test_runner）；依赖 module 指向自身根；
- `EvLoop` 类用法（`@import("this").call_module_fn`）在普通构建和标准测试构建下均可编译；
- 无根源文件的 module 不 panic；保留名不能通过 `--dep` 覆盖；现有 `std`/`root`/`builtin` 语义不变；文档同步。

### `ZContext` 查找改用 `zcu.main_mod`（提案）

**优先级：中（z 方言契约；避免 `ZContext` 被 test_runner/build_runner 劫持；普通构建行为等价）。**

**背景：** `Sema.getZTypes()` 目前用 `pt.doImport(file_scope, "root")` 找到 `zcu.root_mod` 的根源文件 namespace，再查
`ZContext`/`Result`/`ResumeArg`/`init`/`on_finish`。在 `zig test` 下 `root_mod` 是 test_runner，在编译器 build runner 编译下
`root_mod` 是 build_runner，导致位于 `main_mod` 的项目 z 代码拿不到自己的 `ZContext`（回退 `DefaultContext`，丢 `on_finish`
等 hook）；即使主模块源码本身定义了 `pub const ZContext` 也一样。

**提案（2026-12-28）：** z 方言的 root 声明查找不再写死 `@import("root")`，而是直接从 `zcu.main_mod` 取 module root
file/namespace：

- `Sema.getZTypes()`（及后续同类 root 查找）改为解析 `zcu.main_mod` 的根源文件（`zcu.module_roots` → root source file index
  → `ensureFileAnalyzed` → `fileRootType` → namespace），在该 namespace 查 `ZContext`/`Result`/`ResumeArg`/`init`/`on_finish`；
  `lookupZDecl`/签名校验逻辑保持不变。
- 效果：
  - 普通 `build-exe`/`build-lib`/`run`：`main_mod == root_mod`，行为完全等价；
  - 新的 `--test` 模式：`main_mod == root_mod == src/main.zig`，同样等价；
  - 标准 `zig test`：`main_mod` 是被测试 module，ZContext 从被测项目根取，test_runner 不再劫持；
  - build runner 编译：`main_mod` 是用户 `build.zig` module，若其中使用 z 方言也取 `build.zig` 的 ZContext（而非 build_runner）；
  - 测试 `std` 等 `main_mod` 无 `ZContext` 时仍按缺省回退 `DefaultContext`。
- **Scope：** 只改变 z 方言的 ZContext/上下文契约查找；`std_options`、`panic`、`@import("root")`、
  `@import("root").fuzz` 等 std/编译器 root 约定仍指向 `root_mod`（如需完全 self-root，仍用 `--test` 模式）。
- 始终保持每个 Zcu 只有一个生效 ZContext（来自单一 `main_mod`）；不要按 importer module 取（不要用 `@import("this")` 做
  ZContext 查找）。

**实现落点/注意：**

1. `Sema.getZTypes()` 当前 `pt.doImport(file_scope, "root")` 路径替换为 `zcu.main_mod` 根源文件获取：
   - 需先 `ensureFileAnalyzed(root_file)`，并处理 `main_mod` 无根源文件（marker/root_src_path 为空）的 fallback：
     可回退旧 root 或按缺省 `DefaultContext`；不得 panic；
   - `main_mod` 是 Zcu 全局字段，不依赖 z 站点所在文件/module。
2. 同步更新 `docs/z-spec.md` / `docs/z-guide.md` 中“只认编译根 root 模块里的 ZContext”的表述：改为 z 方言上下文取自
   `main_mod`（普通构建即 root；标准测试下为被测模块）；说明其他 root 声明（std_options/panic/fuzz）不随之改变。
3. 测试：
   - 普通 exe/obj（`main_mod == root_mod`）现有 `ZContext` 行为不变；
   - `zig test`（root=test_runner）下 `main_mod` 定义 `ZContext` 生效（`Result`/`ResumeArg`/`init`/`on_finish`），
     依赖 module 的 `ZContext` 不生效；
   - `--test` 模式下行为不变；`main_mod` 无根源文件/无 ZContext 优雅回退；
   - 编译器 build runner 编译不回归；相关 z 测试/文档 grep 更新。

**验收：**

- 普通 build/run 与 `--test` 下行为等价；标准 `zig test` 中 `ZContext` 不再被 test_runner 替换；
- `std_options`/`panic`/`@import("root")` 仍按原 `root_mod` 语义工作（未意外改变）；
- 文档与测试同步；无根源文件 fallback 不 panic。

### 无挂起点 zfn 中 `address_escape` 不再提升进帧（提案）

**优先级：低（减少无挂起点体的帧槽与帧字节；不改变挂起安全性；需同步帧版式/日志门与无挂起点用例）。**

**背景：** 目前 `PointerFlow.Flow.decide()` 把 `address_escape` 或 `crosses_suspend` 任一命中都判为
`.frame`。`address_escape` 与挂起无关：普通调用、返回、原子操作、opaque asm、未建模 tag、state join
冲突等都会把局部地址判成逃逸。没有挂起点的 zfn（例如 `tests/zfn-pruned-frame.zig` 的 `pruned` /
`pruned_call`）一次 drive 内跑完，却仍因把 `&cell` 交给普通函数得到
`alloc-promotion reason=address_escape` 与 `frame-bytes locals=4`；`.ret_ptr` 根同样可能因
`address_escape` 落到 `.frame`（生成 `ret_slot`）。

**建议规则（2026-12-28）：** 在判定为 `escape` 后追加“当前 zfn 是否有挂起点”的条件：
`address_escape` 只有在 `suspend_points` 非空时才构成进帧依据；没有挂起点时保持 `.stack` /
`.direct`，不分配 `alloc`（及 `ret_slot`）的 frame 槽。`alloc-escape` 事件可保留用于解释分析看到了什么，
但不再触发 `alloc-promotion` / frame request；`RetLocation` 在无挂起点且无真正 crossing 时走 `.direct`。
这不改变另一条独立规则：`SuspensionGraph.classifyFromStart` 对不可达/未知 reader 的 fail-closed
crossing 仍可能影响 params 或 spill（若出现）。

**依据与边界：** 无挂起点意味着该 zfn 只有一次 drive、没有跨挂起保存地址的合法需求；普通函数调用、
原子操作或 opaque holder 需要的是同步期间地址有效，栈局部在该 drive 内已经有效。把 `&local` 交给外部并在
zfn 返回后读取不是合法 Zig 生命周期，不因提升到帧获得语义保证。该规则只收紧 `PointerFlow` 的
`address_escape` 判定，不放宽 `useRole`/state join 的 fail-closed 分类本身。

**落地注意：**

- 在 `PointerFlow.Flow.decide()` 的 `address_escape` 分支加 `has_suspend_points` 条件（由 `Flow` 从
  emission order/graph 取得），或把 flag 收进 `FlowInput`，保持单一判定点；不要在 alloc、ret_ptr
  两个调用方各写一份。
- 同步更新 `docs/failure-handling.md`、`docs/maintenance.md`、`docs/glossary.md`、`docs/discussions/`
  中关于 `address_escape` 进帧的表述与 `check-alloc-placement-reach.py` 相关说明。
- `tests/zfn-pruned-frame.zig` 的预期帧布局/注释与相关精确计数 pin 需按新规则更新（`cell` 留栈，
  `params=0 child=0`，`locals` 不再为 `cell` 留槽）；新增一个无挂起点 `address_escape` 的反例 pin，
  确认 `alloc-promotion` 不出现且 `frame-bytes` 对应减少。
- 验证：`run-tests.sh zfn-pruned`、全量 `run-tests.sh`/`run-reject.sh`/`gates.sh`/`gates/sweep.sh`；
  Release 定向重跑并复核受影响的 placement/frame-bytes 读数；确保有挂起点体的 `address_escape`
  提升行为保持不变。

**补充（2026-12-28）：给暂停图的 crossing 查询加无挂起点通用 fast path（与 `address_escape` 条件互补）。**

- **规则：** zfn 没有挂起点时，定义→读 crossing 查询直接判定“没有跨”，不再走
  `classifyFromStart`/`ensureScratch` 的可达性优先路径（那条路径会把不可达/未知 reader 当作
  `.forward`/`.back_edge` crossing）。这样 `ParamFact.argCrossesSuspend`、
  `SpillAnalysis.needs_slot`、`PointerFlow` 的 `.alloc` `crosses_suspend` 在无挂起点体上统一为
  false；`reachesSuspendFrom` 也应在有效节点上同步返回 false。
- **位置与时机：** 快路径应收在 `SuspensionGraph` 的定义→读分类入口（`classifyCrossing` /
  `classifySuspendCrossing` 共用处，或 `crossesSuspend`/`liveAcrossSuspend` 的共同私有 helper），
  并且要在 `pos_of`/`availabilityPoint` 的节点校验之后生效，保留缺失节点/坏引用的 fail-closed
  `unknown` 语义；不要把判断散到 `ParamFact`、`SpillAnalysis`、`PointerFlow` 等消费者各写一遍。
  `reachesSuspendFrom` 若加速，也放在 `pos_of` 校验命中之后。
- **不要碰图的 CFG 用途：** `SuspensionGraph.build`、`initFields`、`successors`、
  `inCycle`、`driveRootsAtOrBefore`、`anchorReachesInSegment`、`isSameSegment` 仍必须构建并查询
  真实 CFG/可达性；无挂起点不能直接让 `anchorReachesInSegment` 返回 true（它还承担
  `SlotLoads`/`BodyPrologue` 的支配与可达性证明）。最多只能在这些读→读查询里跳过 suspend row
  计算，不能跳过 reach 证明；`build` 继续构造 CFG 与反向边。
- **互补关系与最终形态：** 暂停图 fast path 堵住“不可达/未知 reader 被当成 crossing”这一路，
  `address_escape` 条件堵住“无挂起点仍因地址逃逸提升”这一路；`params` 的 `.frame`、`alloc`
  的 `.frame`、`block_param`/`register_value` spill 都只会来自这两个来源；`call_result`、
  `resume_value` 需要 `z_call`/`z_yield`，`child` 需要 `z_call`，无挂起点时结构性不存在。
  两者都落地后，对合法无挂起点 zfn，frame 只剩始终存在的 `pc` 槽：`pcSlotType(0) == u8`，
  值恒为 0（入口零写入，无 yield/pc 更新），`params=0`、`locals=0`、`child=0`；`Storage.build`
  仍保留 pc 槽，不因常量 0 删除入口 dispatch 或 pc。
- **验收补充：** 增加无挂起点图的 `crossesSuspend`/`liveAcrossSuspend` 单测（含不可达节点仍保持
  校验/未知语义）以及无挂起点 zfn 的 frame pin（`pc=1 params=0 locals=0 child=0`），确认
  `zfn-pruned-frame` 的 escaping cell 留栈且 placement 日志仍完整报 direct 分母；`build`/CFG/
  edge-check 与有挂起点体的所有 crossing、placement 读数保持不变。

### `std.co.DriveStatus` 与 z 契约/任务类型同步发布（消除 `drive-status-missing` 例外）

**优先级：最高（可能直接修复 `normal fn ... drive-status-missing` bug；同时消除 lowering 的发布时序例外并简化代码）。**

**最小复现（2026-12-28）：** `tests-bug/bug-drive-status-field-default-resume.zig`；普通
`build-exe` 下，普通函数的 `@resume` 因结构体字段默认值被提前分析，在无 zfn 声明发布
`DriveStatus` 时进入 lowering，`ZIG_CO_ALLOW_STALE=1 ./work/run-bug.sh
bug-drive-status-field-default-resume` 报 CRASH 1/1（`drive-status-missing`）。

**问题（2026-12-28）：** `lib/std/co.zig` 的顶层 pub decl 中：

- `spawn_alloc` 在 Sema 的 `@spawn` 路径中按名同步查找并构造调用；
- `DefaultContext` 与 `Task` 在 Sema 的 `getZTypes` 中按名同步查找/实例化，任何需要 z 契约或 `@Task()` 类型的 z 语法都会触发；
- 只有 `DriveStatus` 的发布入口是 `Sema.getZDriveStatusType`，目前只在 `funcCommon` 分析 zfn 声明时调用。`@resume`/`@cancel` 等任务 site 走 `getZContract` → `getZTypes`，这条路径不会发布 `DriveStatus`。

因此在某个普通函数体含 `@resume`/`@cancel`（或被测提前分析的函数）先于任何 zfn 声明进入 lowering 时，`zcu.z_drive_status_ty` 仍为 `.none`：`TaskAbi.Head.resolve` 只能跳过 `entry` 返回类型与 `DriveStatus` 的核对，随后 `TaskDrive.decodeDriveInput`/`TaskSpawn.decode`/`Session` 以 `drive-status-missing` 拒绝。上方 `normal fn 以结构体字段默认值形式引用带 @resume 的函数，测试构建触发 drive-status-missing` 很可能就是这个时序缺口的真实触发；具体是否还叠加测试构建的 root `ZContext` 解析问题，需用最小复现确认。

`Task` 的 `entry` 字段虽然引用了 `DriveStatus`，但字段解析不会走 `getZDriveStatusType` 的枚举校验/发布，不能视为已同步发布。`Task.Result`/`Task.ResumeArg` 只是由 `getZTypes` 从 root `ZContext` 得到的别名，`Task.from_ctx`/`Task.free` 则和普通 std 方法一样在用户引用时按普通 Sema 路径分析；它们不需要 lowering 侧的全局发布时间点。

**方案（最小复现已落地，待实施修复）：** 在 Sema 的任务契约发布路径上同步解析/发布 `DriveStatus`，使任何会进入 lowering 的 z 任务 site 都保证它已存在：

- 首选在 `getZContractInner` 取得 `z_types` 之后（或在 `getZTypes` 发布 `Task` 类型时一并）调用 `getZDriveStatusType(block, src)`；选择一个唯一发布点，利用其已有的 mutex 缓存，避免每个 site 重复查找。`getZDriveStatusType` 不能在持有 `comp.mutex` 时调用，且要检查 std 模块分析/错误诊断与 `getZTypes`/`getZContract` 的重入和成环；`DriveStatus` 的枚举名/顺序校验语义保持不变。
- 覆盖 `@resume`/`@cancel`/`@spawn`/`@yield`/`@task` 及 `@Task()` 类型注解和 zfn 声明路径，确认没有只在 zfn 声明才会发布 `DriveStatus` 的入口。
- 发布前置完成后：`TaskAbi.Head.resolve` 不再需要可选的 `publishedDriveStatusType` 分支，统一核对 `entry` 返回类型；同时评估把 `TaskDrive.decodeDriveInput`/`TaskSpawn.decode`/`Session` 的 `drive-status-missing` 拒绝收敛为不可能状态或保留必要的 fail-closed 断言，并同步 `docs/failure-handling.md`、失败分类/日志门与相关测试。
- 不把 `TaskAbi.Head.resolve` 缓存混进本条；缓存见独立的 `TaskAbi.Head.resolve 结果缓存` 条目。

**实施提醒：** 先用现有 `tests-bug/bug-drive-status-field-default-resume.zig` 作为修复前 exhibit，再改发布点；验证普通函数含 `@resume`/`@cancel`、`@spawn`、zfn 声明/generic 实例、仅有 `@Task()` 类型注解、测试构建反射路径、`std.co.DriveStatus` 缺失或枚举顺序错误等拒绝用例；确认无重入、锁顺序、错误缓存或提前发布导致的诊断差异。修复后把该 bug 从 `tests-bug/` 转正到 `tests/` 并补回归。

### 普通函数 z expansion 的重复遍历与自检开销（优化提案）

**优先级：中低（普通函数带 `@spawn`/`@resume`/`@cancel` 时的编译期性能优化；不改语义；按下列顺序推进，先测量后落地；第 4 项默认暂不实施）。**

**定位：这是优化编译器编译普通函数时的性能，不是降低 lowering 安全网的强度；所有 always-on 自检的安全覆盖与失败语义保持不变。**

**背景（2026-12-28）：** 无 frontend z tag 的普通函数已在入口扫描后直接返回（`Pass.lowerFnBody` fast path）；剩余开销集中在含 z 指令的普通函数：`TaskDrive.expand` 与 `TaskSpawn.expand` 的定位、解码、发射、自检，以及退出扫描。Sema 产出的 AIR 指令表与容器形状合法是前提，因此可以去除对 Sema 输入的重复查找/重复验证；但 lowering 自身产出的自检（`assertSpawnHeadFieldsWritten`、`FrameLayout.assertPrologueSlotsWritten`、`AirChecks.assertOrdinaryBodyClean`、`Diagnostics.scanUnlowered`、`checkLoweredAir` 以及 `alwaysAssert`/`abortCompilation`）仍须保留，不能以性能为由静默关闭或按构建模式屏蔽。下列每一步都可能引入正确性问题，实施时按小步改动并补齐针对性回归。

**优化顺序：**

1. **`SpawnSite.decode` 的重复 `InstLoc.locateBody` 合并为 owning body 单次扫描。**
   现状：每个 spawn 分别从 main body 全树 `locateBody` 找 `alloc_unwrap_inst`、`inner_call_inst`，并对每个 user arg 再 `locateBody` 一次（`TaskSpawn.zig` 的 `SpawnSite.decode`）。
   方案：利用 `inst_loc`/`InstLoc.bodyContaining` 取 owning body，一次遍历该 body 得到 alloc、inner call 与同 body user arg 的位置并求 `task_init_pos`；跨 body 的外层参数继续按既有语义跳过。Sema 保证 alloc/inner call 与 `z_spawn` 同 body 且 `alloc < first_call < z_inst`；扫描不到时仍保留明确的 refusal/断言兜底。decode 必须保持只读，不得让借用 slice 跨后续 append；`BodyRef`/`BodyCursor` 读法遵守现有借用纪律。
   待验证：多 user arg、参数在嵌套块/外层 body、同 body 多个 spawn 的顺序与生成 AIR 不变；错误分类与日志不变。

2. **`InstLoc.locateNextExpansion` 的多 site 重复全树扫描。**
   现状：`TaskDrive.expand`/`TaskSpawn.expand` 每轮成功 expansion 后都从 main body 重新 DFS 找下一个 site；k 个 site 会重复遍历 body tree，且每次 expansion 又追加指令，放大后续扫描成本。
   方案：改为一次遍历/可恢复游标收集或按 body 分批定位，避免每个 site 从根重走；同时保持 AIR append 引起切片搬家后的安全（使用 `BodyRef`/`BodyCursor` 或稳定索引，不能持有跨 append 的裸切片）。expansion 会改写 body/插入成员，原位置会偏移；覆盖范围必须保持 main/block/loop/try/inline/cond arm/switch 各 arm 以及 cancel cleanup，并保持 site 处理顺序、失败集合跳过语义与“拒绝顺序不改变残留 tag 集合”的既有约定。
   待验证：同 body 多 site、跨嵌套 body/switch/cond、混合 spawn+drive、一个 site 拒绝后其余继续展开、单测与 IR 回归。

3. **spawn prologue 字段/参数槽自检改单次遍历。**
   现状：`assertSpawnHeadFieldsWritten` 对每个 head field 调 `findPrologueStoreTarget`，`FrameLayout.assertPrologueSlotsWritten` 对 pc/每个参数槽又各调一次并再查类型；每次都在 `prologue_insts` 上重扫，参数多时达到 O(fields × prologue)。
   方案：一次遍历 prologue 收集/匹配目标指针、字段号与字段类型，再一次性核对所有必需 head fields 与 pc/参数槽；检查仍 always-on，失败分类、诊断文本与覆盖范围不打折。
   待验证：空/多字段 ctx、多参数 spawn、自定义 `ZContext.init`、stack tuple 与 frame slots 全部覆盖；不改变生成 AIR。

4. **body 重写批处理：暂缓，默认暂不实施。**
   现状：`InstLoc.spliceAtLoc`/`writeBodyAt` 与 `TaskSpawn.expandSpawn` 的 `new_body` 每个 site 重建所属 body；cond arm 会重写两臂、switch arm 会重序列化整个 switch payload，同 body 多 site 时重复复制。
   评估：批处理需按 body/owner 收集所有 site 的编辑后统一重建，处理位置偏移与锚点重合、拒绝 site 保留、部分失败/OOM 原子性（普通函数没有 Session snapshot）、跨 append 的 extra/handle 失效、嵌套 body/共享 owner payload 更新；复杂度和正确性风险高。除非后续 profiling 证明 body 重写是普通函数 z expansion 的主要热点且收益足以覆盖风险，否则保持现状，暂不实施。

**正确性约束（实施前必读）：** 不改变无 frontend z 指令普通函数的 fast path 和 zfn 的 Session 路径；保留 `Diagnostics.scanUnlowered` 的独立全表检查（它防的是 `locateNextExpansion` 漏掉 body 类型，而不是 Sema 产出非法 AIR），也保留普通函数退出自检与所有 lowering 输出自检。失败一律走既有 `FailureSink`/诊断路径，内部不可能状态使用 `abortCompilation`/`alwaysAssert`/`requirePresent`，不要在 lowering 引入 `unreachable`/`.?`。重写 body 时不得跨 append 持有借用切片，保持位置/顺序契约（alloc < first_call < z_inst、`task_init_pos` 为同 body user arg 最大位置、拒绝 site 留在原地）；每一步补单测和精确 IR/诊断回归，最后再跑相关测试、结构门与 Release 定向验证。

### `TaskAbi.Head.resolve` 结果缓存（低优先级，测量后评估）

**优先级：低（仅当测量证明单函数多 z 任务 site 的重复解析开销显著时再做；不改变 `Head.resolve` 的归属）。**

**现状（2026-12-28）：** 每个 drive/spawn site 都重复解析同一个 compilation-wide `@Task()` head。`@Task()` 每编译只有一个类型（根 `ZContext`/Result/ResumeArg 决定），解析包含按名扫描 head 字段与 state 变体、若干类型解析/比较以及 `publishedDriveStatusType` 的互斥锁读。按操作量是小型固定开销，单 site 相对 expansion 的 AIR 构造/数组分配很小；只有单函数多 site 重复调用时才值得缓存。

**归属：** `Head.resolve` 不提前搬进 Sema：它依赖的 `TaskAbi.Layout`/`StateIndex`/`ZFnAbi` 属于 lowering ABI 契约；即使 Sema 可以更早解析，也不把 lowering ABI 的事实归属上移。`@Task()` 每编译只有一个类型，resolve 结果是 compilation-wide 固定事实，所有 zfn/普通函数 site 共用同一头形状；因此在 lowering 侧首次成功后缓存（Zcu 或 PerThread）更自然，后续 site 直接复用 `Head` 的四个类型字段与已完成校验，首次字段解析/布局核对仍需支付一次。

**边界：** 缓存必须处理 `DriveStatus` 可能尚未发布时的 entry 返回类型校验（不能把跳过校验的首次结果永久当完整校验；等其发布后补检）、`resolveFields`/union 首次解析、`z_task_ty` 发布与多线程读锁，不能跳过延迟校验或缓存失败结果。若 `std.co.DriveStatus` 同步发布条目先落地，`Head.resolve` 的这项例外可一起消除，缓存就不需要 unvalidated 标记；否则缓存需显式保存待补校验状态。不要先于普通函数 z expansion 的第 1–3 项做。

## 2. 当前水线（唯一基准）

指纹 `358b7a938284de84927e8604a538bfbac45dd1969824255550b2ff0a0c442175`（`build/stage3/.source-stamp`，取自二进制 `zig version` 的 `+co.` 之后；`build.zig` 的 `sourceFingerprint` 现算，内容指纹，跨机可比；下方构建、矩阵与门读数属于该指纹的最近一次完整水线）。
当前源码形态（2026-12-27，机制描述对应工作树）：`zcall`/`zfor` 的 cancel cleanup 克隆站点作用域链上 live 的 plain `defer` 与 `errdefer`（错误退出 cleanup 集合，内层先、同层逆声明序）；`errdefer |err|` 在 cleanup 展开绑定合成常量 `error.ZTaskCanceled`（单元素错误集 `error{ZTaskCanceled}`），由 AstGen 的 `.error_value("ZTaskCanceled")` 与 Sema 既有 `zirErrorValue` 展开（只返回 interned error 常量、不落 AIR 指令），不进入任何 UserRet/返回错误集，也不新增 ZIR/AIR tag；`inline_site_clean = cleanup.len == 0 and !defer_counts.have_err` 与 guard 保留/空体/编译期-only 捕获省略判据保持不变（`tests/zcall-tail-cleanup-noop.zig` 同时钉住空 errdefer 与只在 comptime 使用捕获的捕获 errdefer）。扁平 zfn CFG 的块参数由 `z_label(T)` 定义、`z_br(label, arg)` 携带分支实参，`BlockParams` 统一登记源容器 join、runtime-bit loop-switch head 与 stack 参数 merge，放置/load 账目为 `block-param-placement`/`block-param-load`；`Session`/`Plan`/`CallSites`/`ValueRequests`/`SpawnAllocs`/`FrameLayout`/`Storage`/`FlatBody` 组织 lowering 状态与阶段（`Session.expandSpawn`、`Plan.prepareEmission` 收纳块参数物化、`PlacementAudit.report` 在 prologue 之后读取 `FlatBody` 实际发射的 entry-zone alloca 与 AIR 形状），settle 相位由值族 owner 的单一入口自行判决（`ValueRequests.settle`，`CallSites.settle`），`Storage.build` 只做纯帧槽布局并返回借用各 owner 的只读视图（`Storage.isOutsideFrame` 合并 alloc/spawn/direct-resume/stack-call 查询，`FrameSignature` 只问该视图），返回位置由 `ValueRequests.RetLocation` + `ValueRequests.ret_frame_slot`/`FlatBody.ret_frame_slot_ptr` 表达（`ValueRequests.RetLocation.decide`/`Storage.build` 的 ret-slot 步骤）；`CallSites.collectCallResults` 直接填充事务私有 call-result 策略表（失败由 `Session.deinit` 释放），`BodyPrologue.emitEntryStorage` 发射共享 entry-zone 栈材料并存入 `FlatBody`；值语义/零宽判定与 ABI 尺寸/对齐查询统一走 Sema 路径（`hasRuntimeBitsSema`/`abiSizeSema`/`abiAlignmentSema`，eager `hasRuntimeBits`/`abiSize`/`abiAlignment` 由 `unwrap` 门禁止）；`TagSets` 以 `emits_nothing`/`no_op_debug_arm` 钉住 `dbg_arg_inline` 丢弃，`check-borrow-lifetimes.py` 以 source-ast 按所属容器/文件根作用域证明 `slice_return` 的 owned 容器 getter（source-ast schema 17 同时为匿名返回容器发布独立字段窗口，容器顺序检查覆盖成员、直接方法与嵌套容器）；`BodyPrologue.emitSpills` 消费 `SpillRecord` 记录的 `DefSource` 而不重读 AIR tag，`Storage.spilledDefinitionAt` 返回最终数据记录 `SpillRecord.Def`（`def`/`source` 字段直读），持有目标 owner 的调用方直接用 owner 接口、否则走 `Storage` 最终存储事实查询；reader 资格统一经 `EmissionOrder.readersOf`（`InstView.isEmittedRead`），call-result/resume-value 同段判据统一为 `SuspensionGraph.zInstResultStaysInSegment`；接口归口与链式访问见 `conventions.md` §7，`AirView` 以私有 `airOf` 和公开薄包装收口 AIR 读取；各 lowering owner 的字段访问经 owner API 收口（`BodyTree`/`BlockParams`/`Plan`/`FlatBody`/`EmissionOrder`/`LoweredTry`/`SuspensionGraph`/`ZFnAbi`/`InstView` 等提供只读切片或语义查询，跨 owner 测试夹具同样只走公开 API）；逐函数日志统一带 `func=`；机制与取舍见 `docs/discussions/2026-12-18-block-params.md`、`docs/discussions/2026-12-22-session-state-ownership.md`、`docs/z-spec.md` 与 `docs/maintenance.md`。

- 编译器：`./work/build.sh` **BUILD OK**，stage3 **ReleaseSafe**、`0.15.2+co.358b7a93...`（安全检查全开、panic 文本、完整调试符号；`build.sh` 另传 `-DZIG_STAGE3_DEV_DIAGNOSTICS=on`（CMakeLists 翻译成 `-Dlog -Ddebug-extensions`，单独设 optimize 不会隐式带上），`src/main.zig` 的 `log_level` 与分配器把 ReleaseSafe 划到开发档）。
- Debug 全量：`./work/run-tests.sh` **883/883 PASS**；`./work/run-reject.sh` **152/152 REJECT**；`./work/run-unit.sh` **162/162 PASS**（删除 OOM 暂存原子性单测后为 162；tests 计数含新增 `zfn-register-value-load-loop-arms`）。
- 结构门：`./work/gates.sh` **pass=65 red=0 skip=0**；全量 `./work/gates/sweep.sh` **pass=217 fail=0 skip=0**（本轮已重跑，含新增的 `eager_runtime_bits_query`／`sema_runtime_bits_query`、`slice_return_owned_map_utf8`／`slice_return_map_mutated`／`source_ast_raw_anonymous_fields` 牙齿）。
- Release 定向：本轮未重跑（最近一次读数：`-OReleaseFast` 与 `-OReleaseSmall` 各跑 61 个定向用例，关键词 `zst drive-status resume-in-defer spawn-result-errset-subset zcall-result-type-free zcall-void-result cancel-cleanup-errdefer zcall-tail-cleanup-noop zfn-inline-cancel`；各 61/61 PASS，mode-scope 排除 3 例）；完整 Release 矩阵、`run-coroutine-cost.sh bench-resume`、`run-bug.sh`、输出一致性对照、全量帧字节与参数普查、`shape-matrix.py metrics`、`run-shape.sh`、全量 `run-probe.sh`、`run-cross-targets.sh`、`slot-load-census.py` 未重跑。
- 在账 bug：`tests-bug/` 保留三份 `bug-bitcast-array-*-layout-crash` 与 `void-switch-ordinary`（`run-bug.sh` 本轮未重跑，既有 crash=4/4 记录）。

适用范围：每条读数在它标注的指纹上测得；未跑的模式不隐含通过。内存与墙钟读数跨机不可比。
